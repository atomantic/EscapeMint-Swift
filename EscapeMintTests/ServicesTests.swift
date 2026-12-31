import XCTest
import CoreSpotlight
import LocalAuthentication
import Security
import os
#if os(macOS)
import AppKit
#endif
@testable import EscapeMint

/// Records the items/identifiers handed to Spotlight so tests can assert the
/// side effects of `SpotlightIndexer` without touching the real system index.
final class SpySearchableIndex: SearchableIndexing, @unchecked Sendable {
    private let lock = NSLock()
    private var _indexedItems: [CSSearchableItem] = []
    private var _indexCallCount = 0
    private var _deletedDomains: [String] = []
    private var _deletedIdentifiers: [String] = []
    private var failNextDelete = false
    private var onIndexCall: (@Sendable ([CSSearchableItem]) -> Void)?

    func failNextIdentifierDeletion() { lock.withLock { failNextDelete = true } }
    func setOnIndexCall(_ hook: (@Sendable ([CSSearchableItem]) -> Void)?) { lock.withLock { onIndexCall = hook } }

    var indexedItems: [CSSearchableItem] { lock.withLock { _indexedItems } }
    var indexCallCount: Int { lock.withLock { _indexCallCount } }
    var deletedDomains: [String] { lock.withLock { _deletedDomains } }
    var deletedIdentifiers: [String] { lock.withLock { _deletedIdentifiers } }

    func indexSearchableItems(_ items: [CSSearchableItem], completionHandler: (@Sendable (Error?) -> Void)?) {
        let hook = lock.withLock {
            _indexCallCount += 1
            _indexedItems.append(contentsOf: items)
            return onIndexCall
        }
        hook?(items)
        completionHandler?(nil)
    }

    func deleteSearchableItems(withDomainIdentifiers identifiers: [String], completionHandler: (@Sendable (Error?) -> Void)?) {
        lock.withLock { _deletedDomains.append(contentsOf: identifiers) }
        completionHandler?(nil)
    }

    func deleteSearchableItems(withIdentifiers identifiers: [String], completionHandler: (@Sendable (Error?) -> Void)?) {
        let failed = lock.withLock {
            _deletedIdentifiers.append(contentsOf: identifiers)
            defer { failNextDelete = false }
            return failNextDelete
        }
        completionHandler?(failed ? CocoaError(.fileWriteUnknown) : nil)
    }
}

/// Suspends evaluation until the test explicitly completes it. This models the
/// system prompt returning success after the app has been backgrounded.
@MainActor
private final class DeferredAuthenticationContext: AuthenticationContext {
    var biometryType: LABiometryType = .none
    var biometricsAvailable = false
    private(set) var wasInvalidated = false
    private(set) var evaluationCount = 0
    private(set) var evaluatedPolicies: [LAPolicy] = []
    private var continuation: CheckedContinuation<Void, Error>?
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var finishedWaiter: CheckedContinuation<Void, Never>?
    private var hasFinished = false

    func canEvaluateBiometrics() -> Bool { biometricsAvailable }

    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws {
        evaluationCount += 1
        evaluatedPolicies.append(policy)
        hasFinished = false
        defer {
            hasFinished = true
            finishedWaiter?.resume()
            finishedWaiter = nil
        }
        try await withCheckedThrowingContinuation {
            continuation = $0
            startedWaiter?.resume()
            startedWaiter = nil
        }
    }

    func waitForEvaluation() async {
        guard continuation == nil else { return }
        await withCheckedContinuation { startedWaiter = $0 }
    }

    func waitForEvaluationToFinish() async {
        guard !hasFinished else { return }
        await withCheckedContinuation { finishedWaiter = $0 }
    }

    func invalidate() {
        wasInvalidated = true
    }

    func succeed() {
        continuation?.resume()
        continuation = nil
    }

    func fail(_ error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

@MainActor
private final class DeferredAuthenticationContextFactory: AuthenticationContextFactory {
    let context = DeferredAuthenticationContext()
    private(set) var makeContextCallCount = 0

    func makeContext() -> any AuthenticationContext {
        makeContextCallCount += 1
        return context
    }
}

final class ServicesTests: XCTestCase {

    /// Isolated auth manager: no Keychain, UserDefaults, Spotlight or widget side effects.
    @MainActor
    private func makeAuth(isEnabled: Bool = false) -> AuthManager {
        AuthManager(isEnabled: isEnabled, contextFactory: DeferredAuthenticationContextFactory(),
                    persistEnabled: { _ in }, externalAccessChanged: { _ in })
    }

    /// Isolated DCA manager with a fake center and a scratch UserDefaults suite.
    @MainActor
    private func makeDCAManager(isEnabled: Bool = true) -> DCANotificationManager {
        DCANotificationManager(center: FakeNotificationCenter(), isEnabled: isEnabled,
                               defaults: makeScratchDefaults())
    }

    // MARK: - AuthManager

    @MainActor
    func testAuthManagerDefaultsUnlocked() {
        // When biometric auth is not enabled, the manager should start unlocked
        let auth = makeAuth(isEnabled: false)
        XCTAssertTrue(auth.isUnlocked, "Should be unlocked when auth is disabled")
        auth.setEnabled(false)
        XCTAssertTrue(auth.isUnlocked, "Should be unlocked when auth is disabled")
    }

    @MainActor
    func testAuthManagerLockRequiresEnabled() {
        let auth = makeAuth()
        auth.setEnabled(false)
        auth.lock()
        XCTAssertTrue(auth.isUnlocked, "Lock should not work when auth is disabled")
    }

    @MainActor
    func testAuthManagerSetEnabledFalseUnlocks() {
        let auth = makeAuth()
        auth.setEnabled(false)
        XCTAssertTrue(auth.isUnlocked)
        XCTAssertFalse(auth.isEnabled)
    }

    @MainActor
    func testAuthManagerBiometryName() {
        let auth = makeAuth()
        let name = auth.biometryName
        // Should return a non-empty string regardless of hardware
        XCTAssertFalse(name.isEmpty, "biometryName should not be empty")
    }

    @MainActor
    func testAuthManagerLockInvalidatesContextAndRejectsLateSuccess() async {
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(isEnabled: true, contextFactory: factory)

        auth.authenticate()
        await factory.context.waitForEvaluation()
        XCTAssertTrue(auth.isEvaluating)

        auth.lock()
        XCTAssertTrue(factory.context.wasInvalidated, "Lock must invalidate the active LAContext")
        XCTAssertFalse(auth.isUnlocked)

        // Simulate a platform callback that reports success after cancellation.
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertFalse(auth.isUnlocked, "A late authentication success must not unlock a backgrounded app")
        XCTAssertFalse(auth.isEvaluating)
    }

    @MainActor
    func testAuthManagerLockRejectsLateBiometricFallback() async {
        let factory = DeferredAuthenticationContextFactory()
        factory.context.biometricsAvailable = true
        let auth = AuthManager(isEnabled: true, contextFactory: factory)

        auth.authenticate()
        await factory.context.waitForEvaluation()
        auth.lock()

        factory.context.fail(LAError(.biometryLockout))
        await factory.context.waitForEvaluationToFinish()

        XCTAssertEqual(factory.context.evaluationCount, 1, "Lock must prevent a late passcode fallback prompt")
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(auth.isEvaluating)
    }

    @MainActor
    func testFailedDisablingPreservesAuthenticationAndExternalLock() async {
        var externalLockChanges: [Bool] = []
        var persistAttemptCount = 0
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(
            isEnabled: true,
            contextFactory: factory,
            persistEnabled: { _ in
                persistAttemptCount += 1
                throw NSError(domain: "AuthPersistenceTests", code: 1)
            },
            externalAccessChanged: { externalLockChanges.append($0) }
        )

        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertTrue(auth.isUnlocked)

        XCTAssertFalse(auth.setEnabled(false))

        XCTAssertEqual(persistAttemptCount, 1, "Unlocked disable attempt must reach Keychain persistence")
        XCTAssertTrue(auth.isEnabled, "A rejected write must preserve the authoritative enabled setting")
        XCTAssertTrue(externalLockChanges.isEmpty, "Persistence failure must not grant external access")
        XCTAssertNotNil(auth.settingError, "Settings must explain why the toggle did not change")
    }

    @MainActor
    func testAuthenticationSettingPersistsBeforeExternalPermissionChanges() {
        var events: [String] = []
        let auth = AuthManager(
            isEnabled: false,
            contextFactory: DeferredAuthenticationContextFactory(),
            persistEnabled: { _ in events.append("persisted") },
            externalAccessChanged: { _ in events.append("sharing-updated") }
        )

        XCTAssertTrue(auth.setEnabled(true))
        XCTAssertEqual(events, ["persisted", "sharing-updated"])
        XCTAssertTrue(auth.isEnabled)
        XCTAssertTrue(auth.isUnlocked, "Enabling lock from an unlocked session must keep the session unlocked")
        XCTAssertNil(auth.settingError)
    }

    @MainActor
    func testAuthManagerCachesIsEnabledAcrossRepeatedReads() {
        var readCount = 0
        let auth = AuthManager(
            readEnabled: {
                readCount += 1
                return true
            },
            contextFactory: DeferredAuthenticationContextFactory(),
            defaults: makeScratchDefaults()
        )

        XCTAssertEqual(readCount, 1, "Initial load should read the Keychain backing store once")
        for _ in 0..<1_000 {
            XCTAssertTrue(auth.isEnabled)
        }
        XCTAssertEqual(readCount, 1, "Repeated isEnabled reads must stay in memory without re-reading Keychain")
    }

    @MainActor
    func testAuthManagerSetEnabledUpdatesCacheWithoutRereadingKeychain() async {
        var readCount = 0
        var shouldFailWrite = true
        var persistedValues: [Bool] = []
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(
            readEnabled: {
                readCount += 1
                return true
            },
            contextFactory: factory,
            persistEnabled: { value in
                if shouldFailWrite {
                    throw NSError(domain: "AuthPersistenceTests", code: 2)
                }
                persistedValues.append(value)
            },
            defaults: makeScratchDefaults()
        )

        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertTrue(auth.isUnlocked)

        XCTAssertFalse(auth.setEnabled(false))
        XCTAssertTrue(auth.isEnabled, "Failed write must leave cached isEnabled unchanged")
        XCTAssertEqual(readCount, 1)

        shouldFailWrite = false
        XCTAssertTrue(auth.setEnabled(false))
        XCTAssertFalse(auth.isEnabled, "Successful write must update cached isEnabled")
        XCTAssertTrue(auth.isUnlocked)
        XCTAssertEqual(persistedValues, [false])
        XCTAssertEqual(readCount, 1, "Updating isEnabled must not re-read Keychain")

        XCTAssertTrue(auth.setEnabled(true))
        XCTAssertTrue(auth.isEnabled)
        XCTAssertTrue(auth.isUnlocked, "Enabling lock from an unlocked session must keep the session unlocked")
        XCTAssertEqual(persistedValues, [false, true])
        XCTAssertEqual(readCount, 1)
    }

    @MainActor
    func testAuthManagerMigratesLegacyUserDefaultsOnceOnInit() {
        let defaults = makeScratchDefaults()
        defaults.set(true, forKey: AppStorageKeys.biometricAuth)
        var readCount = 0
        var migratedValues: [Bool] = []

        let auth = AuthManager(
            readEnabled: {
                readCount += 1
                return nil
            },
            contextFactory: DeferredAuthenticationContextFactory(),
            persistEnabled: { migratedValues.append($0) },
            defaults: defaults
        )

        XCTAssertTrue(auth.isEnabled)
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertEqual(migratedValues, [true], "Legacy UserDefaults value must migrate to Keychain once on init")
        XCTAssertNil(defaults.object(forKey: AppStorageKeys.biometricAuth), "Legacy key must be removed after migration")
        XCTAssertTrue(auth.isEnabled)
        XCTAssertEqual(readCount, 1)
    }

    @MainActor
    func testKeychainReadErrorFailsClosedAndUnlocksOnlyWhenConfirmedDisabled() {
        var readResult: Result<Bool?, Error> = .failure(
            KeychainHelper.KeychainError.secError(errSecInteractionNotAllowed)
        )
        var externalLockChanges: [Bool] = []
        let defaults = makeScratchDefaults()
        defaults.set(false, forKey: AppStorageKeys.biometricAuth)

        let auth = AuthManager(
            readEnabled: { try readResult.get() },
            contextFactory: DeferredAuthenticationContextFactory(),
            externalAccessChanged: { externalLockChanges.append($0) },
            defaults: defaults
        )

        XCTAssertTrue(auth.isEnabled, "Unreadable Keychain must fail closed as enabled")
        XCTAssertFalse(auth.isUnlocked, "Unreadable Keychain must not unlock the app")
        XCTAssertEqual(externalLockChanges, [true], "Unreadable Keychain must lock external portfolio access")

        // Still unreadable on active phase — must remain locked.
        auth.reconcileDeferredLockState()
        XCTAssertTrue(auth.isEnabled)
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertEqual(externalLockChanges, [true])

        // Recovery confirming disabled unlocks automatically and restores external access.
        readResult = .success(false)
        auth.reconcileDeferredLockState()
        XCTAssertFalse(auth.isEnabled)
        XCTAssertTrue(auth.isUnlocked, "Confirming disabled after Keychain recovery must unlock")
        XCTAssertEqual(externalLockChanges, [true, false])
    }

    @MainActor
    func testKeychainRecoveryConfirmingEnabledRemainsLocked() {
        var readResult: Result<Bool?, Error> = .failure(
            KeychainHelper.KeychainError.secError(errSecInteractionNotAllowed)
        )
        var externalLockChanges: [Bool] = []

        let auth = AuthManager(
            readEnabled: { try readResult.get() },
            contextFactory: DeferredAuthenticationContextFactory(),
            externalAccessChanged: { externalLockChanges.append($0) },
            defaults: makeScratchDefaults()
        )

        XCTAssertTrue(auth.isEnabled)
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertEqual(externalLockChanges, [true])

        readResult = .success(true)
        auth.reconcileDeferredLockState()
        XCTAssertTrue(auth.isEnabled)
        XCTAssertFalse(auth.isUnlocked, "Confirming enabled after Keychain recovery must keep app locked")
        XCTAssertEqual(externalLockChanges, [true], "External portfolio access must remain locked")
    }

    @MainActor
    func testAuthenticateReconcilesDeferredLockStateWithoutPromptWhenDisabled() {
        var readResult: Result<Bool?, Error> = .failure(
            KeychainHelper.KeychainError.secError(errSecInteractionNotAllowed)
        )
        var externalLockChanges: [Bool] = []
        let factory = DeferredAuthenticationContextFactory()

        let auth = AuthManager(
            readEnabled: { try readResult.get() },
            contextFactory: factory,
            externalAccessChanged: { externalLockChanges.append($0) },
            defaults: makeScratchDefaults()
        )

        XCTAssertFalse(auth.isUnlocked)
        readResult = .success(false)
        auth.authenticate()

        XCTAssertFalse(auth.isEnabled)
        XCTAssertTrue(auth.isUnlocked, "authenticate() must unlock without prompting when Keychain confirms disabled")
        XCTAssertFalse(auth.isEvaluating)
        XCTAssertEqual(factory.context.evaluationCount, 0, "Should not prompt biometrics when lock is disabled")
        XCTAssertEqual(externalLockChanges, [true, false])
    }

    @MainActor
    func testAuthManagerLockIfUnlockedLocksWhenUnlocked() async {
        var externalLockChanges: [Bool] = []
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(
            isEnabled: true,
            contextFactory: factory,
            persistEnabled: { _ in },
            externalAccessChanged: { externalLockChanges.append($0) }
        )

        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertTrue(auth.isUnlocked)

        auth.lockIfUnlocked()

        XCTAssertFalse(auth.isUnlocked, "lockIfUnlocked must re-lock an unlocked manager")
        XCTAssertEqual(externalLockChanges, [true])
    }

    @MainActor
    func testAuthManagerLockIfUnlockedPreservesInFlightEvaluationWhenLocked() async {
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(
            isEnabled: true,
            contextFactory: factory,
            persistEnabled: { _ in },
            externalAccessChanged: { _ in }
        )

        auth.authenticate()
        await factory.context.waitForEvaluation()
        XCTAssertTrue(auth.isEvaluating)
        XCTAssertFalse(auth.isUnlocked)

        // Simulates macOS applicationDidResignActive firing while the system Touch ID modal is shown.
        auth.lockIfUnlocked()

        XCTAssertFalse(factory.context.wasInvalidated, "lockIfUnlocked must not invalidate an active prompt when already locked")
        XCTAssertTrue(auth.isEvaluating, "lockIfUnlocked must leave an active evaluation intact")
        XCTAssertFalse(auth.isUnlocked)

        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertTrue(auth.isUnlocked, "Completing the preserved prompt should unlock the manager")
        XCTAssertFalse(auth.isEvaluating)
    }

    @MainActor
    func testAuthManagerLockIfUnlockedIsNoOpWhenDisabled() {
        let auth = makeAuth(isEnabled: false)
        XCTAssertTrue(auth.isUnlocked)

        auth.lockIfUnlocked()

        XCTAssertTrue(auth.isUnlocked, "lockIfUnlocked must not lock when biometric auth is disabled")
    }

    @MainActor
    func testAuthManagerExplicitLockCancelsInFlightEvaluationAfterLockIfUnlocked() async {
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(
            isEnabled: true,
            contextFactory: factory,
            persistEnabled: { _ in },
            externalAccessChanged: { _ in }
        )

        auth.authenticate()
        await factory.context.waitForEvaluation()

        // Resign-active preserves the prompt, then hide/screen-lock explicitly cancels it.
        auth.lockIfUnlocked()
        XCTAssertFalse(factory.context.wasInvalidated)
        XCTAssertTrue(auth.isEvaluating)

        auth.lock()
        XCTAssertTrue(factory.context.wasInvalidated, "Explicit lock must still invalidate an in-flight prompt on hide or screen lock")
        XCTAssertFalse(auth.isEvaluating)
        XCTAssertFalse(auth.isUnlocked)

        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertFalse(auth.isUnlocked, "A late success after explicit lock must not unlock")
    }

    @MainActor
    func testSetEnabledTruePreservesLockedStateWhenAlreadyLocked() {
        let auth = makeAuth(isEnabled: true)
        XCTAssertFalse(auth.isUnlocked)

        XCTAssertTrue(auth.setEnabled(true))
        XCTAssertTrue(auth.isEnabled)
        XCTAssertFalse(auth.isUnlocked, "Enabling lock while already locked must never unlock the session")
    }

    @MainActor
    func testAuthManagerSetsAuthErrorOnCancellationAndFailure() async {
        let factory = DeferredAuthenticationContextFactory()
        factory.context.biometricsAvailable = true
        factory.context.biometryType = .faceID
        let auth = AuthManager(isEnabled: true, contextFactory: factory)

        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.fail(LAError(.userCancel))
        await factory.context.waitForEvaluationToFinish()

        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(auth.isEvaluating)
        XCTAssertNotNil(auth.authError, "User cancellation must surface a retry message")

        factory.context.biometricsAvailable = false
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.fail(LAError(.authenticationFailed))
        await factory.context.waitForEvaluationToFinish()

        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(auth.isEvaluating)
        XCTAssertNotNil(auth.authError, "Passcode failure must surface a retry message")
    }

    @MainActor
    func testAuthManagerClearsAuthErrorOnRetryLockAndDisable() async {
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(isEnabled: true, contextFactory: factory)

        // Failure sets authError.
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.fail(LAError(.userCancel))
        await factory.context.waitForEvaluationToFinish()
        XCTAssertNotNil(auth.authError)

        // Retrying clears authError immediately while evaluating, and success keeps it cleared.
        auth.authenticate()
        await factory.context.waitForEvaluation()
        XCTAssertNil(auth.authError, "Starting a retry must clear the previous auth error")
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertTrue(auth.isUnlocked)
        XCTAssertNil(auth.authError)

        // Re-lock and fail again, then verify lock() clears authError.
        auth.lock()
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.fail(LAError(.authenticationFailed))
        await factory.context.waitForEvaluationToFinish()
        XCTAssertNotNil(auth.authError)

        auth.lock()
        XCTAssertNil(auth.authError, "lock() must clear any previous auth error")

        // Fail again, then verify setEnabled(false) is rejected while locked and unlocking permits disabling.
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.fail(LAError(.userCancel))
        await factory.context.waitForEvaluationToFinish()
        XCTAssertNotNil(auth.authError)

        XCTAssertFalse(auth.setEnabled(false), "Disabling biometric lock while locked must be rejected")
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertTrue(auth.isEnabled)
        XCTAssertNotNil(auth.authError, "Rejected disable while locked must not clear authError")

        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertTrue(auth.isUnlocked)
        XCTAssertNil(auth.authError)

        XCTAssertTrue(auth.setEnabled(false))
        XCTAssertFalse(auth.isEnabled)
        XCTAssertTrue(auth.isUnlocked)
        XCTAssertNil(auth.authError, "Disabling biometric lock must leave authError cleared")
    }

    @MainActor
    func testAuthManagerLockDoesNotSetAuthErrorOnInvalidatedAttempt() async {
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(isEnabled: true, contextFactory: factory)

        auth.authenticate()
        await factory.context.waitForEvaluation()
        auth.lock()

        factory.context.fail(LAError(.appCancel))
        await factory.context.waitForEvaluationToFinish()

        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(auth.isEvaluating)
        XCTAssertNil(auth.authError, "Background/lock invalidation must not surface a user-facing auth error")
    }

    @MainActor
    func testAuthManagerUnlockButtonTitleReflectsBiometryAvailability() {
        let factory = DeferredAuthenticationContextFactory()

        factory.context.biometricsAvailable = false
        factory.context.biometryType = .none
        let noBiometry = AuthManager(isEnabled: true, contextFactory: factory)
        XCTAssertEqual(noBiometry.unlockButtonTitle, "Unlock with Passcode")
        XCTAssertFalse(noBiometry.biometryName.isEmpty)

        factory.context.biometricsAvailable = false
        factory.context.biometryType = .faceID
        let unavailableFaceID = AuthManager(isEnabled: true, contextFactory: factory)
        XCTAssertEqual(unavailableFaceID.unlockButtonTitle, "Unlock with Passcode")

        factory.context.biometricsAvailable = true
        factory.context.biometryType = .none
        let noneType = AuthManager(isEnabled: true, contextFactory: factory)
        XCTAssertEqual(noneType.unlockButtonTitle, "Unlock with Passcode")

        factory.context.biometricsAvailable = true
        factory.context.biometryType = .faceID
        let faceID = AuthManager(isEnabled: true, contextFactory: factory)
        XCTAssertEqual(faceID.unlockButtonTitle, "Unlock with Face ID")

        factory.context.biometricsAvailable = true
        factory.context.biometryType = .touchID
        let touchID = AuthManager(isEnabled: true, contextFactory: factory)
        XCTAssertEqual(touchID.unlockButtonTitle, "Unlock with Touch ID")
    }

    @MainActor
    func testAuthManagerRefreshBiometryUpdatesStateWithoutPrompting() {
        let factory = DeferredAuthenticationContextFactory()
        factory.context.biometricsAvailable = false
        factory.context.biometryType = .none

        let auth = AuthManager(isEnabled: false, contextFactory: factory)
        XCTAssertFalse(auth.biometryAvailable)
        XCTAssertEqual(auth.biometryType, .none)
        XCTAssertEqual(auth.unlockButtonTitle, "Unlock with Passcode")
        XCTAssertEqual(factory.makeContextCallCount, 1)
        XCTAssertEqual(factory.context.evaluationCount, 0)

        // User enrolls Face ID in OS Settings and returns to EscapeMint.
        factory.context.biometricsAvailable = true
        factory.context.biometryType = .faceID
        auth.refreshBiometry()

        XCTAssertTrue(auth.biometryAvailable)
        XCTAssertEqual(auth.biometryType, .faceID)
        XCTAssertEqual(auth.biometryName, "Face ID")
        XCTAssertEqual(auth.unlockButtonTitle, "Unlock with Face ID")
        XCTAssertEqual(factory.makeContextCallCount, 2, "refreshBiometry() must evaluate a fresh context")
        XCTAssertEqual(factory.context.evaluationCount, 0, "refreshBiometry() must not trigger a biometric prompt")

        // User disables biometrics in OS Settings and returns to EscapeMint.
        factory.context.biometricsAvailable = false
        factory.context.biometryType = .none
        auth.refreshBiometry()

        XCTAssertFalse(auth.biometryAvailable)
        XCTAssertEqual(auth.biometryType, .none)
        XCTAssertEqual(auth.unlockButtonTitle, "Unlock with Passcode")
        XCTAssertEqual(factory.makeContextCallCount, 3)
        XCTAssertEqual(factory.context.evaluationCount, 0)
    }

    @MainActor
    func testAuthManagerCanDisableActiveLockWhenBiometryUnavailable() async {
        let factory = DeferredAuthenticationContextFactory()
        factory.context.biometricsAvailable = false
        factory.context.biometryType = .none
        var shouldFailPersist = false
        var persisted: [Bool] = []
        var externalLockChanges: [Bool] = []

        let auth = AuthManager(
            isEnabled: true,
            contextFactory: factory,
            persistEnabled: { value in
                if shouldFailPersist {
                    throw NSError(domain: "AuthPersistenceTests", code: 3)
                }
                persisted.append(value)
            },
            externalAccessChanged: { externalLockChanges.append($0) }
        )
        XCTAssertTrue(auth.isEnabled)
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(auth.biometryAvailable)

        // 1. Locked session must reject disabling without persisting or restoring external access.
        XCTAssertFalse(auth.setEnabled(false), "Locked session must not disable lock without authentication")
        XCTAssertTrue(auth.isEnabled)
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertTrue(persisted.isEmpty)
        XCTAssertTrue(externalLockChanges.isEmpty)
        XCTAssertNotNil(auth.settingError)

        // 2. Cancelled passcode/device-owner auth keeps the session locked and rejects disabling.
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.fail(LAError(.userCancel))
        await factory.context.waitForEvaluationToFinish()
        XCTAssertEqual(factory.context.evaluatedPolicies, [.deviceOwnerAuthentication])
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(auth.setEnabled(false), "Cancelled passcode auth must not permit disabling lock")
        XCTAssertTrue(auth.isEnabled)
        XCTAssertTrue(persisted.isEmpty)
        XCTAssertTrue(externalLockChanges.isEmpty)

        // 3. Failed passcode/device-owner auth keeps the session locked and rejects disabling.
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.fail(LAError(.authenticationFailed))
        await factory.context.waitForEvaluationToFinish()
        XCTAssertEqual(factory.context.evaluatedPolicies, [.deviceOwnerAuthentication, .deviceOwnerAuthentication])
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(auth.setEnabled(false), "Failed passcode auth must not permit disabling lock")
        XCTAssertTrue(auth.isEnabled)
        XCTAssertTrue(persisted.isEmpty)
        XCTAssertTrue(externalLockChanges.isEmpty)

        // 4. Successful passcode/device-owner auth unlocks the session.
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertEqual(
            factory.context.evaluatedPolicies,
            [.deviceOwnerAuthentication, .deviceOwnerAuthentication, .deviceOwnerAuthentication]
        )
        XCTAssertTrue(auth.isUnlocked)
        XCTAssertNil(auth.authError)
        XCTAssertNil(auth.settingError)

        // 5. Keychain write failure while unlocked still fails closed.
        shouldFailPersist = true
        XCTAssertFalse(auth.setEnabled(false), "Keychain write failure must preserve lock")
        XCTAssertTrue(auth.isEnabled)
        XCTAssertTrue(persisted.isEmpty)
        XCTAssertTrue(externalLockChanges.isEmpty)
        XCTAssertNotNil(auth.settingError)

        // 6. Unlocked session with healthy Keychain write disables lock and restores external access.
        shouldFailPersist = false
        XCTAssertTrue(auth.setEnabled(false))
        XCTAssertFalse(auth.isEnabled)
        XCTAssertTrue(auth.isUnlocked)
        XCTAssertNil(auth.settingError)
        XCTAssertEqual(persisted, [false])
        XCTAssertEqual(externalLockChanges, [false], "Disabling active lock without biometrics must restore external access")

        // 7. Re-enabling and locking again rejects any stale disable action.
        XCTAssertTrue(auth.setEnabled(true))
        auth.lock()
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(auth.setEnabled(false), "Re-locked session must reject a stale disable call")
        XCTAssertTrue(auth.isEnabled)
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertEqual(persisted, [false, true])
        XCTAssertEqual(externalLockChanges, [false, true, true])
    }

    func testSettingsViewSecurityLockControlStateExposesDisableToggleWithoutBiometrics() {
        let activeFallback = SettingsView.securityLockControlState(
            isEnabled: true,
            biometryAvailable: false,
            biometryName: "Biometric Auth"
        )
        guard case .toggle(let title, let fallbackNote) = activeFallback else {
            return XCTFail("Active lock without biometrics must expose a toggle to disable it")
        }
        #if os(macOS)
        XCTAssertEqual(title, "Require Device Password")
        XCTAssertTrue(fallbackNote?.localizedCaseInsensitiveContains("device password") == true)
        #else
        XCTAssertEqual(title, "Require Passcode")
        XCTAssertTrue(fallbackNote?.localizedCaseInsensitiveContains("device passcode") == true)
        #endif
        XCTAssertNotNil(fallbackNote)
        XCTAssertTrue(fallbackNote?.localizedCaseInsensitiveContains("biometric") == true)
        XCTAssertTrue(fallbackNote?.localizedCaseInsensitiveContains("if") == true)

        XCTAssertEqual(
            SettingsView.securityLockControlState(
                isEnabled: false,
                biometryAvailable: false,
                biometryName: "Biometric Auth"
            ),
            .unavailable,
            "Disabled lock without biometrics must continue showing the unavailable row"
        )

        XCTAssertEqual(
            SettingsView.securityLockControlState(
                isEnabled: false,
                biometryAvailable: true,
                biometryName: "Face ID"
            ),
            .toggle(title: "Require Face ID", fallbackNote: nil)
        )

        XCTAssertEqual(
            SettingsView.securityLockControlState(
                isEnabled: true,
                biometryAvailable: true,
                biometryName: "Touch ID"
            ),
            .toggle(title: "Require Touch ID", fallbackNote: nil)
        )
    }

    @MainActor
    func testSettingsViewSecurityLockControlStateTracksAuthManagerRefreshAndDisable() async {
        let factory = DeferredAuthenticationContextFactory()
        factory.context.biometricsAvailable = false
        factory.context.biometryType = .none
        var externalLockChanges: [Bool] = []

        let auth = AuthManager(
            isEnabled: true,
            contextFactory: factory,
            persistEnabled: { _ in },
            externalAccessChanged: { externalLockChanges.append($0) }
        )

        // Active lock with unavailable biometrics exposes the fallback toggle so user can turn it off once unlocked.
        let initialState = SettingsView.securityLockControlState(
            isEnabled: auth.isEnabled,
            biometryAvailable: auth.biometryAvailable,
            biometryName: auth.biometryName
        )
        if case .toggle(let title, let note) = initialState {
            #if os(macOS)
            XCTAssertEqual(title, "Require Device Password")
            #else
            XCTAssertEqual(title, "Require Passcode")
            #endif
            XCTAssertNotNil(note)
        } else {
            XCTFail("Expected active toggle when lock is enabled without biometrics")
        }

        // Before unlocking, disabling is rejected and state stays enabled.
        XCTAssertFalse(auth.setEnabled(false))
        XCTAssertTrue(externalLockChanges.isEmpty)
        XCTAssertTrue(auth.isEnabled)

        // After legitimate passcode/device-owner unlock, disabling turns off lock and returns to unavailable state.
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertTrue(auth.isUnlocked)

        XCTAssertTrue(auth.setEnabled(false))
        XCTAssertEqual(externalLockChanges, [false])
        XCTAssertEqual(
            SettingsView.securityLockControlState(
                isEnabled: auth.isEnabled,
                biometryAvailable: auth.biometryAvailable,
                biometryName: auth.biometryName
            ),
            .unavailable
        )

        // Enrolling Touch ID in OS Settings and foregrounding updates Settings without restart.
        factory.context.biometricsAvailable = true
        factory.context.biometryType = .touchID
        auth.refreshBiometry()
        XCTAssertEqual(
            SettingsView.securityLockControlState(
                isEnabled: auth.isEnabled,
                biometryAvailable: auth.biometryAvailable,
                biometryName: auth.biometryName
            ),
            .toggle(title: "Require Touch ID", fallbackNote: nil)
        )
    }

    #if os(macOS)
    // MARK: - StoreDockBadge

    @MainActor
    func testStoreDockBadgeSuppressesLabelWhenLocked() {
        var applied: [String?] = []
        let zeroLocked = StoreDockBadge.update(actionableCount: 0, locked: true) { applied.append($0) }
        let oneLocked = StoreDockBadge.update(actionableCount: 1, locked: true) { applied.append($0) }
        let manyLocked = StoreDockBadge.update(actionableCount: 5, locked: true) { applied.append($0) }

        XCTAssertNil(zeroLocked)
        XCTAssertNil(oneLocked)
        XCTAssertNil(manyLocked)
        XCTAssertEqual(applied, [nil, nil, nil])
    }

    @MainActor
    func testStoreDockBadgeOutputsCountWhenUnlockedAndPositive() {
        var applied: [String?] = []
        let negative = StoreDockBadge.update(actionableCount: -1, locked: false) { applied.append($0) }
        let zero = StoreDockBadge.update(actionableCount: 0, locked: false) { applied.append($0) }
        let one = StoreDockBadge.update(actionableCount: 1, locked: false) { applied.append($0) }
        let four = StoreDockBadge.update(actionableCount: 4, locked: false) { applied.append($0) }

        XCTAssertNil(negative)
        XCTAssertNil(zero)
        XCTAssertEqual(one, "1")
        XCTAssertEqual(four, "4")
        XCTAssertEqual(applied, [nil, nil, "1", "4"])
    }

    @MainActor
    func testAuthManagerLockClearsDockBadgeOnlyWhenEnabled() {
        var appliedLabels: [String?] = []
        let disabledAuth = AuthManager(
            isEnabled: false,
            contextFactory: DeferredAuthenticationContextFactory(),
            dockBadgeUpdate: { count, locked in
                StoreDockBadge.update(actionableCount: count, locked: locked) { appliedLabels.append($0) }
            },
            actionableCount: { 2 }
        )

        disabledAuth.lock()
        XCTAssertTrue(appliedLabels.isEmpty, "lock() must be a no-op when biometric lock is disabled")

        let enabledAuth = AuthManager(
            isEnabled: true,
            contextFactory: DeferredAuthenticationContextFactory(),
            dockBadgeUpdate: { count, locked in
                StoreDockBadge.update(actionableCount: count, locked: locked) { appliedLabels.append($0) }
            },
            actionableCount: { 2 }
        )

        enabledAuth.lock()
        XCTAssertEqual(appliedLabels, [nil], "lock() must clear the macOS Dock badge")
    }

    @MainActor
    func testAuthManagerSetEnabledClearsAndRestoresDockBadge() {
        var appliedLabels: [String?] = []
        var loadedCount: Int? = 3
        var shouldFailWrite = false
        let auth = AuthManager(
            isEnabled: false,
            contextFactory: DeferredAuthenticationContextFactory(),
            persistEnabled: { _ in
                if shouldFailWrite {
                    throw NSError(domain: "DockBadgeTests", code: 1)
                }
            },
            dockBadgeUpdate: { count, locked in
                StoreDockBadge.update(actionableCount: count, locked: locked) { appliedLabels.append($0) }
            },
            actionableCount: { loadedCount }
        )

        XCTAssertTrue(auth.setEnabled(true))
        XCTAssertEqual(appliedLabels, [nil], "Enabling biometric lock must clear the Dock badge")

        shouldFailWrite = true
        XCTAssertFalse(auth.setEnabled(false))
        XCTAssertEqual(appliedLabels, [nil], "Failed persistence must not restore the Dock badge")

        shouldFailWrite = false
        loadedCount = nil
        XCTAssertTrue(auth.setEnabled(false))
        XCTAssertEqual(appliedLabels, [nil], "Disabling lock before store loads must not write a stale badge")

        XCTAssertTrue(auth.setEnabled(true))
        XCTAssertEqual(appliedLabels, [nil, nil])

        loadedCount = 3
        XCTAssertTrue(auth.setEnabled(false))
        XCTAssertEqual(appliedLabels, [nil, nil, "3"], "Disabling biometric lock must restore the Dock badge when loaded")
    }

    @MainActor
    func testAuthManagerFailClosedInitClearsDockBadgeUntilConfirmedDisabled() {
        var readResult: Result<Bool?, Error> = .failure(
            KeychainHelper.KeychainError.secError(errSecInteractionNotAllowed)
        )
        var appliedLabels: [String?] = []

        let auth = AuthManager(
            readEnabled: { try readResult.get() },
            contextFactory: DeferredAuthenticationContextFactory(),
            defaults: makeScratchDefaults(),
            dockBadgeUpdate: { count, locked in
                StoreDockBadge.update(actionableCount: count, locked: locked) { appliedLabels.append($0) }
            },
            actionableCount: { 2 }
        )

        XCTAssertEqual(appliedLabels, [nil], "Fail-closed startup must clear the Dock badge")

        // Still unreadable — badge must remain cleared.
        auth.reconcileDeferredLockState()
        XCTAssertEqual(appliedLabels, [nil])

        // Confirmed disabled — badge must be restored.
        readResult = .success(false)
        auth.reconcileDeferredLockState()
        XCTAssertEqual(appliedLabels, [nil, "2"], "Confirming disabled after Keychain recovery must restore the Dock badge")
    }

    @MainActor
    func testStoreDockBadgeReflectsSnoozedRestoredAndRolloverAlerts() async {
        let defaults = makeScratchDefaults()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var now = DateComponents(calendar: utc, timeZone: utc.timeZone, year: 2026, month: 5, day: 11, hour: 10).date!
        let nextDay = DateComponents(calendar: utc, timeZone: utc.timeZone, year: 2026, month: 5, day: 12, hour: 1).date!
        let dismissedAlerts = DismissedAlertsStore(
            defaults: defaults,
            now: { now },
            calendar: { utc }
        )
        let alerts = [
            ActionableFund(
                id: "coinbase-btc",
                fund: FundData(platform: "coinbase", ticker: "btc", config: FundConfig(fund_type: .crypto, status: .active), entries: []),
                daysOverdue: 2,
                intervalDays: 7
            ),
            ActionableFund(
                id: "robinhood-spxl",
                fund: FundData(platform: "robinhood", ticker: "spxl", config: FundConfig(fund_type: .stock, status: .active), entries: []),
                daysOverdue: 1,
                intervalDays: 7
            )
        ]

        var appliedLabels: [String?] = []
        let refreshBadge: (Bool) -> Void = { locked in
            StoreDockBadge.update(
                actionableFunds: alerts,
                dismissedAlerts: dismissedAlerts,
                locked: locked
            ) { appliedLabels.append($0) }
        }
        dismissedAlerts.onChange = { _ in refreshBadge(false) }

        refreshBadge(false)
        XCTAssertEqual(appliedLabels, ["2"])

        // Snoozing one fund decrements the Dock badge immediately.
        dismissedAlerts.dismiss("coinbase-btc")
        XCTAssertEqual(appliedLabels, ["2", "1"])

        // Snoozing the last due fund clears the Dock badge.
        dismissedAlerts.dismiss("robinhood-spxl")
        XCTAssertEqual(appliedLabels, ["2", "1", nil])

        // Biometric lock keeps the badge suppressed even after restoring.
        dismissedAlerts.onChange = nil
        dismissedAlerts.restore("coinbase-btc")
        refreshBadge(true)
        XCTAssertEqual(appliedLabels, ["2", "1", nil, nil])

        // Toggling biometric lock off after unlocking restores the unsnoozed count (1), not raw count (2).
        let factory = DeferredAuthenticationContextFactory()
        let auth = AuthManager(
            isEnabled: true,
            contextFactory: factory,
            dockBadgeUpdate: { count, locked in
                StoreDockBadge.update(actionableCount: count, locked: locked) { appliedLabels.append($0) }
            },
            actionableCount: { dismissedAlerts.unsnoozedCount(for: alerts) }
        )
        auth.authenticate()
        await factory.context.waitForEvaluation()
        factory.context.succeed()
        await factory.context.waitForEvaluationToFinish()
        XCTAssertTrue(auth.setEnabled(false))
        XCTAssertEqual(appliedLabels, ["2", "1", nil, nil, "1"])

        // Advancing past midnight restores the full count on refresh.
        dismissedAlerts.onChange = { _ in refreshBadge(false) }
        now = nextDay
        XCTAssertTrue(dismissedAlerts.refresh())
        XCTAssertEqual(appliedLabels, ["2", "1", nil, nil, "1", "2"])
    }
    #endif

    // MARK: - DCANotificationManager

    /// A future-dated last entry (today + interval ahead of `now`) means the next DCA
    /// is the entry date + interval, NOT clamped to tomorrow. We pin the EXACT calendar
    /// day: lastEntryDate + intervalDays, at 09:00. Crypto funds skip the trading-day
    /// adjustment so the date is fully determined by the fixed input.
    @MainActor
    func testComputeNextDCADateUsesLastEntryPlusIntervalWhenFuture() {
        let manager = makeDCAManager()
        // Anchor the last entry well in the future so lastDate + interval is also future
        // (avoids the "<= now → tomorrow" clamp), making the result independent of `now`.
        let cal = Calendar.current
        let lastEntryDate = cal.date(byAdding: .day, value: 100, to: Date())!
        let lastEntryStr = isoDateFormatter.string(from: lastEntryDate)
        let interval = 7
        let fund = FundData(
            platform: "test", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, interval_days: interval),
            entries: [FundEntry(date: lastEntryStr, value: 1000)]
        )

        let date = try! XCTUnwrap(manager.computeNextDCADate(fund: fund, intervalDays: interval))

        // Expected: parse(lastEntryStr) + interval days, at 09:00 (crypto → no trading-day shift)
        let lastParsed = isoDateFormatter.date(from: lastEntryStr)!
        let expectedDay = cal.date(byAdding: .day, value: interval, to: lastParsed)!
        let got = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let want = cal.dateComponents([.year, .month, .day], from: expectedDay)
        XCTAssertEqual(got.year, want.year)
        XCTAssertEqual(got.month, want.month)
        XCTAssertEqual(got.day, want.day, "Future entry → schedules lastEntry + interval, not tomorrow")
        XCTAssertEqual(got.hour, 9, "DCA notification fires at 09:00")
        XCTAssertEqual(got.minute, 0)
    }

    /// Before 9 AM on the due day, that day's reminder is still ahead and must be kept.
    @MainActor
    func testReminderStaysOnDueDayUntilItFires() throws {
        let manager = makeDCAManager()
        let fund = FundData(
            platform: "test", ticker: "ETH", config: FundConfig(fund_type: .crypto, interval_days: 7),
            entries: [FundEntry(date: "2026-01-01", value: 1000)]
        )
        let cal = Calendar.current
        let dueDay = try XCTUnwrap(isoDateFormatter.date(from: "2026-01-08"))
        func at(_ hour: Int) throws -> Date { try XCTUnwrap(cal.date(bySettingHour: hour, minute: 0, second: 0, of: dueDay)) }

        XCTAssertEqual(manager.computeNextDCADate(fund: fund, intervalDays: 7, now: try at(7)), try at(9))
        XCTAssertEqual(manager.computeNextDCADate(fund: fund, intervalDays: 7, now: try at(10)),
                       cal.date(byAdding: .day, value: 1, to: try at(9)))
    }

    @MainActor
    func testPendingFundLinkOpensOnce() {
        PendingFundLink.open(id: "broker-vti")
        XCTAssertEqual(PendingFundLink.take(), "broker-vti")
        XCTAssertNil(PendingFundLink.take())
    }

    @MainActor
    func testPendingFundLinkActivatesMainWindowAndPostsSelectFund() {
        defer { _ = PendingFundLink.take() }

        var events: [String] = []
        PendingFundLink.open(
            id: "coinbase-btc",
            showMainWindow: { events.append("showMainWindow") },
            postSelectFund: { events.append("selectFund:\($0)") }
        )

        XCTAssertEqual(events, ["showMainWindow", "selectFund:coinbase-btc"])
        XCTAssertEqual(PendingFundLink.take(), "coinbase-btc")
        XCTAssertNil(PendingFundLink.take())

        let received = OSAllocatedUnfairLock(initialState: [String]())
        let token = NotificationCenter.default.addObserver(
            forName: .selectFund,
            object: nil,
            queue: nil
        ) { notification in
            if let id = notification.object as? String {
                received.withLock { $0.append(id) }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        var didActivate = false
        PendingFundLink.open(
            id: "fidelity-spy",
            showMainWindow: { didActivate = true }
        )

        XCTAssertTrue(didActivate)
        XCTAssertEqual(received.withLock { $0 }, ["fidelity-spy"])
        XCTAssertEqual(PendingFundLink.take(), "fidelity-spy")
        XCTAssertNil(PendingFundLink.take())
    }

    #if os(macOS)
    @MainActor
    func testMacDeepLinkActivatesMainWindowForDashboardAndFund() {
        defer { _ = PendingFundLink.take() }

        PendingFundLink.open(id: "stale-fund", showMainWindow: {}, postSelectFund: { _ in })

        var dashboardEvents: [String] = []
        ContentView.handleMacDeepLink(
            .dashboard,
            showMainWindow: { dashboardEvents.append("showMainWindow") },
            postSelectDashboard: { dashboardEvents.append("selectDashboard") },
            postSelectFund: { dashboardEvents.append("selectFund:\($0)") }
        )

        XCTAssertEqual(dashboardEvents, ["showMainWindow", "selectDashboard"])
        XCTAssertNil(PendingFundLink.take())

        var fundEvents: [String] = []
        ContentView.handleMacDeepLink(
            .fund(id: "fidelity-spy"),
            showMainWindow: { fundEvents.append("showMainWindow") },
            postSelectDashboard: { fundEvents.append("selectDashboard") },
            postSelectFund: { fundEvents.append("selectFund:\($0)") }
        )

        XCTAssertEqual(fundEvents, ["showMainWindow", "selectFund:fidelity-spy"])
        XCTAssertEqual(PendingFundLink.take(), "fidelity-spy")
        XCTAssertNil(PendingFundLink.take())
    }

    @MainActor
    func testShowOrCreateMainWindowUnhidesDeminiaturizesAndFocusesExistingPortfolioWindow() {
        let minimizedPortfolio = WindowActivationTestWindow(isVisible: false, isMiniaturized: true)
        var events: [String] = []

        AppDelegate.showOrCreateMainWindow(
            isAppHidden: { true },
            unhideApp: { events.append("unhide") },
            orderedWindows: { [] },
            trackedPortfolioWindows: { [minimizedPortfolio] },
            deminiaturizeWindow: { window in
                XCTAssertTrue(window === minimizedPortfolio)
                events.append("deminiaturize")
            },
            focusWindow: { window in
                XCTAssertTrue(window === minimizedPortfolio)
                events.append("focus")
            },
            reopen: { events.append("reopen") },
            activateApp: { events.append("activate") }
        )

        XCTAssertEqual(events, ["unhide", "deminiaturize", "focus", "activate"])
    }

    @MainActor
    func testShowOrCreateMainWindowPrefersVisiblePortfolioWindowOverSettingsAndMinimized() {
        let settingsWindow = WindowActivationTestWindow(isVisible: true, isMiniaturized: false)
        let visiblePortfolio = WindowActivationTestWindow(isVisible: true, isMiniaturized: false)
        let minimizedPortfolio = WindowActivationTestWindow(isVisible: false, isMiniaturized: true)
        var focusedWindow: NSWindow?
        var events: [String] = []

        AppDelegate.showOrCreateMainWindow(
            isAppHidden: { false },
            unhideApp: { events.append("unhide") },
            orderedWindows: { [settingsWindow, visiblePortfolio] },
            trackedPortfolioWindows: { [minimizedPortfolio, visiblePortfolio] },
            deminiaturizeWindow: { _ in events.append("deminiaturize") },
            focusWindow: { window in
                focusedWindow = window
                events.append("focus")
            },
            reopen: { events.append("reopen") },
            activateApp: { events.append("activate") }
        )

        XCTAssertTrue(focusedWindow === visiblePortfolio)
        XCTAssertEqual(events, ["focus", "activate"])
    }

    @MainActor
    func testShowOrCreateMainWindowReopensWhenOnlySettingsWindowExists() {
        let settingsWindow = WindowActivationTestWindow(isVisible: true, isMiniaturized: false)
        var events: [String] = []

        AppDelegate.showOrCreateMainWindow(
            isAppHidden: { false },
            unhideApp: { events.append("unhide") },
            orderedWindows: { [settingsWindow] },
            trackedPortfolioWindows: { [] },
            deminiaturizeWindow: { _ in events.append("deminiaturize") },
            focusWindow: { _ in events.append("focus") },
            reopen: { events.append("reopen") },
            activateApp: { events.append("activate") }
        )

        XCTAssertEqual(events, ["reopen", "activate"])
    }
    #endif

    func testPostSelectPlatformsNotification() {
        let center = NotificationCenter()
        let exp = expectation(forNotification: .selectPlatforms, object: nil, notificationCenter: center)
        center.postSelectPlatforms()
        wait(for: [exp], timeout: 1.0)
    }

    func testFundDestinationRouteEqualityAndDefaults() {
        let defaultRoute = FundDestination(fundId: "coinbase-btc")
        XCTAssertEqual(defaultRoute.fundId, "coinbase-btc")
        XCTAssertFalse(defaultRoute.autoShowAddEntry)

        let autoShowRoute = FundDestination(fundId: "coinbase-btc", autoShowAddEntry: true)
        XCTAssertNotEqual(defaultRoute, autoShowRoute)
        XCTAssertEqual(Set([defaultRoute, autoShowRoute]).count, 2)
    }

    func testPlatformDestinationRouteEqualityAndHashing() {
        let first = PlatformDestination(platform: "coinbase")
        let duplicate = PlatformDestination(platform: "coinbase")
        let other = PlatformDestination(platform: "robinhood")

        XCTAssertEqual(first.platform, "coinbase")
        XCTAssertEqual(first, duplicate)
        XCTAssertNotEqual(first, other)
        XCTAssertEqual(Set([first, duplicate, other]).count, 2)
    }

    func testIOSTabNavigationPathsPrunesDeletedFundFromDashboardAndAuditTrail() {
        let paths = IOSTabNavigationPaths(
            dashboard: [FundDestination(fundId: "coinbase-btc", autoShowAddEntry: true)],
            auditTrail: [FundDestination(fundId: "coinbase-btc")],
            platforms: [
                .platform(PlatformDestination(platform: "robinhood")),
                .fund(FundDestination(fundId: "robinhood-vti")),
            ]
        )

        let pruned = paths.pruningDeletedDestinations(
            validFundIds: ["robinhood-vti"],
            validPlatforms: ["robinhood"]
        )

        XCTAssertEqual(pruned.dashboard, [])
        XCTAssertEqual(pruned.auditTrail, [])
        XCTAssertEqual(pruned.platforms, [
            .platform(PlatformDestination(platform: "robinhood")),
            .fund(FundDestination(fundId: "robinhood-vti")),
        ])
    }

    func testIOSTabNavigationPathsMultiFundPlatformKeepsPlatformDestination() {
        let paths = IOSTabNavigationPaths(
            dashboard: [],
            auditTrail: [],
            platforms: [
                .platform(PlatformDestination(platform: "coinbase")),
                .fund(FundDestination(fundId: "coinbase-btc")),
            ]
        )

        let pruned = paths.pruningDeletedDestinations(
            validFundIds: ["coinbase-eth"],
            validPlatforms: ["coinbase"]
        )

        XCTAssertEqual(pruned.platforms, [
            .platform(PlatformDestination(platform: "coinbase")),
        ])
    }

    func testIOSTabNavigationPathsLastFundOnPlatformPopsPlatformAndFund() {
        let paths = IOSTabNavigationPaths(
            dashboard: [],
            auditTrail: [],
            platforms: [
                .platform(PlatformDestination(platform: "coinbase")),
                .fund(FundDestination(fundId: "coinbase-btc")),
            ]
        )

        let pruned = paths.pruningDeletedDestinations(
            validFundIds: ["robinhood-vti"],
            validPlatforms: ["robinhood"]
        )

        XCTAssertEqual(pruned.platforms, [])
    }

    func testIOSTabNavigationPathsCrossTabDeletionPrunesActiveAndBackgroundTabs() {
        let paths = IOSTabNavigationPaths(
            dashboard: [FundDestination(fundId: "coinbase-btc")],
            auditTrail: [FundDestination(fundId: "coinbase-btc")],
            platforms: [
                .platform(PlatformDestination(platform: "coinbase")),
                .fund(FundDestination(fundId: "coinbase-btc")),
            ]
        )

        let multiFundPruned = paths.pruningDeletedDestinations(
            validFundIds: ["coinbase-eth"],
            validPlatforms: ["coinbase"]
        )
        XCTAssertEqual(multiFundPruned.dashboard, [])
        XCTAssertEqual(multiFundPruned.auditTrail, [])
        XCTAssertEqual(multiFundPruned.platforms, [
            .platform(PlatformDestination(platform: "coinbase")),
        ])

        let lastFundPruned = paths.pruningDeletedDestinations(
            validFundIds: [],
            validPlatforms: []
        )
        XCTAssertEqual(lastFundPruned.dashboard, [])
        XCTAssertEqual(lastFundPruned.auditTrail, [])
        XCTAssertEqual(lastFundPruned.platforms, [])
    }

    func testIOSTabNavigationPathsPrunesOrphanedPlatformWithoutPushedFund() {
        let paths = IOSTabNavigationPaths(
            platforms: [.platform(PlatformDestination(platform: "coinbase"))]
        )

        let pruned = paths.pruningDeletedDestinations(
            validFundIds: ["robinhood-vti"],
            validPlatforms: ["robinhood"]
        )

        XCTAssertEqual(pruned.platforms, [])
    }

    func testIOSTabNavigationPathsPreservesInFlightRenamesAndReplacesRenamedFundId() {
        let paths = IOSTabNavigationPaths(
            dashboard: [FundDestination(fundId: "coinbase-btc", autoShowAddEntry: true)],
            auditTrail: [FundDestination(fundId: "coinbase-btc")],
            platforms: [
                .platform(PlatformDestination(platform: "coinbase")),
                .fund(FundDestination(fundId: "coinbase-btc")),
            ]
        )

        let duringRename = paths.pruningDeletedDestinations(
            validFundIds: ["coinbase-eth"],
            validPlatforms: ["kraken"],
            renamingFundIds: ["coinbase-btc"],
            renamingPlatforms: ["coinbase"]
        )
        XCTAssertEqual(duringRename, paths)

        let afterRename = paths.replacingFundId(from: "coinbase-btc", to: "coinbase-eth")
        XCTAssertEqual(afterRename.dashboard, [FundDestination(fundId: "coinbase-eth", autoShowAddEntry: false)])
        XCTAssertEqual(afterRename.auditTrail, [FundDestination(fundId: "coinbase-eth", autoShowAddEntry: false)])
        XCTAssertEqual(afterRename.platforms, [
            .platform(PlatformDestination(platform: "coinbase")),
            .fund(FundDestination(fundId: "coinbase-eth", autoShowAddEntry: false)),
        ])
    }

    func testIOSTabNavigationPathsPreservesPendingRecordsAndPlatformParentsOnReload() {
        let paths = IOSTabNavigationPaths(
            dashboard: [FundDestination(fundId: "coinbase-btc", autoShowAddEntry: true)],
            auditTrail: [FundDestination(fundId: "coinbase-btc")],
            platforms: [
                .platform(PlatformDestination(platform: "coinbase")),
                .fund(FundDestination(fundId: "coinbase-btc")),
            ]
        )

        // Pending TSV: excluded from `funds`, retained in `pendingFundIds` and `pendingFunds`.
        let withPendingTSV = paths.pruningDeletedDestinations(
            validFundIds: ["robinhood-vti"],
            validPlatforms: ["robinhood"],
            pendingFundIds: ["coinbase-btc"],
            pendingPlatforms: ["coinbase"],
            fundPlatformsById: [
                "robinhood-vti": "robinhood",
                "coinbase-btc": "coinbase",
            ]
        )
        XCTAssertEqual(withPendingTSV, paths)

        // Unavailable config ID: platform cannot be resolved, so both fund and platform parent must survive.
        let withUnavailableConfig = paths.pruningDeletedDestinations(
            validFundIds: ["robinhood-vti"],
            validPlatforms: ["robinhood"],
            pendingFundIds: ["coinbase-btc"],
            pendingPlatforms: [],
            hasUnavailableConfigs: true,
            fundPlatformsById: ["robinhood-vti": "robinhood"]
        )
        XCTAssertEqual(withUnavailableConfig, paths)

        // Unattached platform destination is also preserved while unavailable configs exist.
        let platformOnly = IOSTabNavigationPaths(
            platforms: [.platform(PlatformDestination(platform: "coinbase"))]
        )
        let platformWithUnavailableConfig = platformOnly.pruningDeletedDestinations(
            validFundIds: ["robinhood-vti"],
            validPlatforms: ["robinhood"],
            pendingFundIds: ["coinbase-btc"],
            hasUnavailableConfigs: true
        )
        XCTAssertEqual(platformWithUnavailableConfig, platformOnly)
    }

    func testIOSTabNavigationPathsSkipsDestructivePruningOnReadErrorOrIncompleteReload() {
        let paths = IOSTabNavigationPaths(
            dashboard: [FundDestination(fundId: "coinbase-btc")],
            auditTrail: [FundDestination(fundId: "robinhood-vti")],
            platforms: [
                .platform(PlatformDestination(platform: "coinbase")),
                .fund(FundDestination(fundId: "coinbase-btc")),
            ]
        )

        // Non-authoritative snapshot (e.g. read error or in-flight reload) must not drop any paths.
        let duringReadError = paths.pruningDeletedDestinations(
            validFundIds: [],
            validPlatforms: [],
            isAuthoritative: false
        )
        XCTAssertEqual(duringReadError, paths)

        // Explicit verified deletion still pops only the deleted fund while keeping platform parent when readError is active.
        let verifiedDeleteDuringReadError = paths.removingVerifiedDeletedFund(
            id: "coinbase-btc",
            validPlatforms: [],
            canPrunePlatforms: false
        )
        XCTAssertEqual(verifiedDeleteDuringReadError.dashboard, [])
        XCTAssertEqual(verifiedDeleteDuringReadError.auditTrail, [FundDestination(fundId: "robinhood-vti")])
        XCTAssertEqual(verifiedDeleteDuringReadError.platforms, [
            .platform(PlatformDestination(platform: "coinbase")),
        ])
    }

    func testIOSTabNavigationPathsReconcilesPlatformParentOnStableIDPlatformRename() {
        let paths = IOSTabNavigationPaths(
            dashboard: [FundDestination(fundId: "coinbase-btc")],
            auditTrail: [FundDestination(fundId: "coinbase-btc")],
            platforms: [
                .platform(PlatformDestination(platform: "coinbase")),
                .fund(FundDestination(fundId: "coinbase-btc")),
            ]
        )

        // Last fund on "coinbase" moves to "kraken" while preserving its stable ID "coinbase-btc".
        // Platform route must reconcile to "kraken" rather than dropping the parent and leaving an orphan .fund route.
        let afterLastFundPlatformRename = paths.pruningDeletedDestinations(
            validFundIds: ["coinbase-btc"],
            validPlatforms: ["kraken"],
            fundPlatformsById: ["coinbase-btc": "kraken"]
        )
        XCTAssertEqual(afterLastFundPlatformRename.dashboard, [FundDestination(fundId: "coinbase-btc")])
        XCTAssertEqual(afterLastFundPlatformRename.auditTrail, [FundDestination(fundId: "coinbase-btc")])
        XCTAssertEqual(afterLastFundPlatformRename.platforms, [
            .platform(PlatformDestination(platform: "kraken")),
            .fund(FundDestination(fundId: "coinbase-btc")),
        ])

        // Moving one fund off a multi-fund platform also updates its parent platform route to match.
        let afterMultiFundPlatformRename = paths.pruningDeletedDestinations(
            validFundIds: ["coinbase-btc", "coinbase-eth"],
            validPlatforms: ["coinbase", "kraken"],
            fundPlatformsById: [
                "coinbase-btc": "kraken",
                "coinbase-eth": "coinbase",
            ]
        )
        XCTAssertEqual(afterMultiFundPlatformRename.platforms, [
            .platform(PlatformDestination(platform: "kraken")),
            .fund(FundDestination(fundId: "coinbase-btc")),
        ])
    }

    /// No entries → schedule tomorrow at 09:00. Pinned relative to `now` as a fixed
    /// 1-day offset (and crypto skips trading-day shift, so it's exactly tomorrow).
    @MainActor
    func testComputeNextDCADateNoEntriesSchedulesTomorrow() {
        let manager = makeDCAManager()
        let fund = FundData(
            platform: "test", ticker: "ETH",
            config: FundConfig(fund_type: .crypto, interval_days: 14),
            entries: []
        )

        let nextDate = try! XCTUnwrap(manager.computeNextDCADate(fund: fund, intervalDays: 14))

        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: Date())!
        let got = cal.dateComponents([.year, .month, .day, .hour], from: nextDate)
        let want = cal.dateComponents([.year, .month, .day], from: tomorrow)
        XCTAssertEqual(got.year, want.year)
        XCTAssertEqual(got.month, want.month)
        XCTAssertEqual(got.day, want.day, "No entries → tomorrow")
        XCTAssertEqual(got.hour, 9)
        // Falsifiable directionality: the scheduled instant must be strictly in the future.
        XCTAssertGreaterThan(nextDate, Date(), "Next DCA date must be after now")
    }

    /// An overdue last entry (far in the past + short interval ⇒ lastDate+interval <= now)
    /// is clamped to tomorrow, NOT to the long-past lastDate + interval.
    @MainActor
    func testComputeNextDCADatePastDueClampsToTomorrow() {
        let manager = makeDCAManager()
        let fund = FundData(
            platform: "test", ticker: "SOL",
            config: FundConfig(fund_type: .crypto, interval_days: 7),
            entries: [FundEntry(date: "2020-01-01", value: 500)]
        )

        let nextDate = try! XCTUnwrap(manager.computeNextDCADate(fund: fund, intervalDays: 7))

        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: Date())!
        let got = cal.dateComponents([.year, .month, .day], from: nextDate)
        let want = cal.dateComponents([.year, .month, .day], from: tomorrow)
        XCTAssertEqual(got.year, want.year)
        XCTAssertEqual(got.month, want.month)
        XCTAssertEqual(got.day, want.day, "Overdue → clamped to tomorrow, not 2020 + interval")
        // The 2020 entry + 7 days is years in the past — the result must NOT be that.
        XCTAssertGreaterThan(nextDate, Date(), "Overdue DCA must reschedule into the future")
    }

    /// Stock funds advance the fire date to the next trading day (skipping weekends/holidays),
    /// so the scheduled date must satisfy `nextTradingDay` of the raw future entry date.
    @MainActor
    func testComputeNextDCADateStockAdvancesToTradingDay() {
        let manager = makeDCAManager()
        // Future entry so the result is lastEntry + interval (not the tomorrow clamp).
        let cal = Calendar.current
        let lastEntryDate = cal.date(byAdding: .day, value: 100, to: Date())!
        let lastEntryStr = isoDateFormatter.string(from: lastEntryDate)
        let interval = 7
        let fund = FundData(
            platform: "test", ticker: "AAPL",
            config: FundConfig(fund_type: .stock, interval_days: interval),
            entries: [FundEntry(date: lastEntryStr, value: 200)]
        )

        let nextDate = try! XCTUnwrap(manager.computeNextDCADate(fund: fund, intervalDays: interval))

        let lastParsed = isoDateFormatter.date(from: lastEntryStr)!
        let rawFire = cal.date(byAdding: .day, value: interval, to: lastParsed)!
        let expectedTradingDay = nextTradingDay(from: rawFire, fundType: .stock)
        let got = cal.dateComponents([.year, .month, .day, .hour], from: nextDate)
        let want = cal.dateComponents([.year, .month, .day], from: expectedTradingDay)
        XCTAssertEqual(got.year, want.year)
        XCTAssertEqual(got.month, want.month)
        XCTAssertEqual(got.day, want.day, "Stock fund must land on a trading day")
        XCTAssertEqual(got.hour, 9)
        // The landed day must itself be a trading day (weekday, not a US market holiday).
        let weekday = cal.component(.weekday, from: nextDate)
        XCTAssertNotEqual(weekday, 1, "Sunday is not a trading day")
        XCTAssertNotEqual(weekday, 7, "Saturday is not a trading day")
    }

    // MARK: - DCANotificationManager.cancelAll

    @MainActor
    func testDCACancelAllIsIdempotent() async {
        // Exercising the public API: disabling reminders twice in a row should
        // leave the manager in a consistent disabled state without crashing —
        // and must not rely on the in-memory `pendingIdentifiers` array having
        // been populated this session (the bug fixed 2026-04-24).
        let manager = makeDCAManager()
        await manager.setEnabled(false)
        XCTAssertFalse(manager.isEnabled)
        await manager.setEnabled(false)
        XCTAssertFalse(manager.isEnabled)
    }

    // MARK: - SpotlightIndexer

    /// With the injectable `SearchableIndexing` seam (#63) we can now assert the
    /// items handed to Spotlight directly rather than only proving the call path
    /// doesn't trap. The per-fund `uniqueIdentifier` must be exactly `FundData.id`
    /// ("platform-ticker") — if that drifts, Spotlight reconciliation targets the wrong item.
    func testSpotlightIndexerIndexesItemsWithFundIdAndDomain() {
        let spy = SpySearchableIndex()
        let indexer = SpotlightIndexer(index: spy, defaults: makeIsolatedDefaults())
        let btc = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, category: .sov),
            entries: [FundEntry(date: "2026-01-01", value: 50000)]
        )
        let tqqq = FundData(
            platform: "robinhood", ticker: "TQQQ",
            config: FundConfig(fund_type: .stock, status: .active, category: .volatility),
            entries: []
        )

        indexer.indexFunds([btc, tqqq])

        XCTAssertEqual(spy.indexedItems.count, 2, "Both funds should be indexed")
        let ids = spy.indexedItems.map(\.uniqueIdentifier)
        XCTAssertEqual(ids, ["coinbase-BTC", "robinhood-TQQQ"],
                       "uniqueIdentifier must equal FundData.id (platform-ticker)")
        // All items share the funds domain so deindexAll() can target them.
        for item in spy.indexedItems {
            XCTAssertEqual(item.domainIdentifier, "net.shadowpuppet.EscapeMint.funds")
        }
        // Title is the human-readable "TICKER — Platform"; description must NOT leak value.
        let btcItem = try! XCTUnwrap(spy.indexedItems.first { $0.uniqueIdentifier == "coinbase-BTC" })
        XCTAssertEqual(btcItem.attributeSet.title, "BTC — Coinbase")
        XCTAssertEqual(btcItem.attributeSet.contentDescription, "Active Crypto on Coinbase")
        XCTAssertFalse(btcItem.attributeSet.contentDescription?.contains("50000") ?? false,
                       "Spotlight description must not leak monetary values (PII)")
    }

    /// deindexAll() routes to the right delete API with the expected domain
    /// identifier — now observable through the injected index.
    func testSpotlightIndexerDeindexRoutesToCorrectIdentifiers() {
        let spy = SpySearchableIndex()
        let indexer = SpotlightIndexer(index: spy, defaults: makeIsolatedDefaults())

        indexer.deindexAll()

        XCTAssertEqual(spy.deletedDomains, ["net.shadowpuppet.EscapeMint.funds"],
                       "deindexAll deletes the whole funds domain")
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let name = "SpotlightTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func spotlightFund(_ platform: String, _ ticker: String) -> FundData {
        FundData(platform: platform, ticker: ticker, config: FundConfig(fund_type: .stock, status: .active), entries: [])
    }

    func testSpotlightIndexerDeletesIdsRemovedSinceLastIndex() {
        let spy = SpySearchableIndex()
        let indexer = SpotlightIndexer(index: spy, defaults: makeIsolatedDefaults())
        let a = spotlightFund("robinhood", "A")
        let b = spotlightFund("robinhood", "B")

        indexer.indexFunds([a, b])
        XCTAssertTrue(spy.deletedIdentifiers.isEmpty)
        indexer.indexFunds([a])
        XCTAssertEqual(spy.deletedIdentifiers, ["robinhood-B"])
        indexer.indexFunds([])
        XCTAssertEqual(spy.deletedIdentifiers, ["robinhood-B", "robinhood-A"])
    }

    func testSpotlightRetriesFailedDeletionAcrossLaunches() {
        let spy = SpySearchableIndex()
        let defaults = makeIsolatedDefaults()
        let indexer = SpotlightIndexer(index: spy, defaults: defaults)
        let fund = spotlightFund("broker", "A")
        indexer.indexFunds([fund])
        spy.failNextIdentifierDeletion()
        indexer.indexFunds([])
        let relaunched = SpotlightIndexer(index: spy, defaults: defaults)
        relaunched.indexFunds([])
        relaunched.indexFunds([])
        XCTAssertEqual(spy.deletedIdentifiers, [fund.id, fund.id])
    }

    func testSpotlightIndexerLockedDeletesDomainAndNeverIndexes() {
        let spy = SpySearchableIndex()
        let defaults = makeIsolatedDefaults()
        let indexer = SpotlightIndexer(index: spy, defaults: defaults)
        let a = spotlightFund("robinhood", "A")

        indexer.reconcile(funds: [a], locked: true)
        XCTAssertTrue(spy.indexedItems.isEmpty)
        XCTAssertEqual(spy.deletedDomains, ["net.shadowpuppet.EscapeMint.funds"])

        // Unlocking re-indexes; a later lock forgets the persisted ids.
        indexer.reconcile(funds: [a], locked: false)
        XCTAssertEqual(spy.indexedItems.map(\.uniqueIdentifier), ["robinhood-A"])
        indexer.reconcile(funds: [a], locked: true)
        indexer.reconcile(funds: [], locked: false)
        XCTAssertTrue(spy.deletedIdentifiers.isEmpty, "domain wipe already cleared A; nothing stale remains")
    }

    func testSpotlightIndexerEmptyFundsIndexesNothing() {
        let spy = SpySearchableIndex()
        let indexer = SpotlightIndexer(index: spy, defaults: makeIsolatedDefaults())
        // Empty array is a valid no-op — nothing is submitted to Spotlight.
        indexer.indexFunds([])
        XCTAssertTrue(spy.indexedItems.isEmpty)
        XCTAssertEqual(spy.indexCallCount, 0)
    }

    func testSpotlightIndexerSkipsUnchangedMetadataOnEntryOnlyEdit() {
        let spy = SpySearchableIndex()
        let indexer = SpotlightIndexer(index: spy, defaults: makeIsolatedDefaults())
        let btc = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, category: .sov),
            entries: [FundEntry(date: "2026-01-01", value: 50000)]
        )
        let tqqq = FundData(
            platform: "robinhood", ticker: "TQQQ",
            config: FundConfig(fund_type: .stock, status: .active, category: .volatility),
            entries: [FundEntry(date: "2026-01-01", value: 10000)]
        )

        indexer.indexFunds([btc, tqqq])
        XCTAssertEqual(spy.indexCallCount, 1)
        XCTAssertEqual(spy.indexedItems.count, 2)

        // Adding new transaction entries does not change Spotlight metadata.
        var btcEdited = btc
        btcEdited.entries.append(FundEntry(date: "2026-02-01", value: 55000, action: .BUY, amount: 500))
        indexer.indexFunds([btcEdited, tqqq])
        XCTAssertEqual(spy.indexCallCount, 1, "Entry-only edits must trigger zero second indexSearchableItems calls")
        XCTAssertEqual(spy.indexedItems.count, 2)

        // Changing a single fund's status re-indexes only that modified fund.
        var btcClosed = btcEdited
        btcClosed.config.status = .closed
        indexer.indexFunds([btcClosed, tqqq])
        XCTAssertEqual(spy.indexCallCount, 2)
        XCTAssertEqual(spy.indexedItems.count, 3)
        XCTAssertEqual(spy.indexedItems.last?.uniqueIdentifier, btcClosed.id)
        XCTAssertEqual(spy.indexedItems.last?.attributeSet.contentDescription, "Closed Crypto on Coinbase")
    }

    func testSpotlightIndexerReleasesLockBeforeIndexingDispatch() {
        let spy = SpySearchableIndex()
        let indexer = SpotlightIndexer(index: spy, defaults: makeIsolatedDefaults())
        let lockWasAvailableFromOtherThread = OSAllocatedUnfairLock(initialState: false)

        spy.setOnIndexCall { _ in
            let available = DispatchQueue.global().sync {
                indexer.tryAcquireLock()
            }
            lockWasAvailableFromOtherThread.withLock { $0 = available }
        }

        indexer.indexFunds([spotlightFund("coinbase", "BTC")])

        let result = lockWasAvailableFromOtherThread.withLock { $0 }
        XCTAssertTrue(result, "SpotlightIndexer must release NSRecursiveLock before invoking indexSearchableItems")
    }

    @MainActor
    func testSpotlightIndexerReconcileAsyncRunsOffMainActor() async {
        let spy = SpySearchableIndex()
        let indexer = SpotlightIndexer(index: spy, defaults: makeIsolatedDefaults())
        let calledOnMainThread = OSAllocatedUnfairLock(initialState: true)

        spy.setOnIndexCall { _ in
            let isMain = Thread.isMainThread
            calledOnMainThread.withLock { $0 = isMain }
        }

        await indexer.reconcileAsync(funds: [spotlightFund("coinbase", "BTC")], locked: false)

        let isMain = calledOnMainThread.withLock { $0 }
        XCTAssertFalse(isMain, "Spotlight item construction and indexing dispatch must run off MainActor")
        XCTAssertEqual(spy.indexedItems.count, 1)
    }

    func testSpotlightIndexerExcludesDemoFundsInMixedPortfolioAndDeletesStaleDemoIds() {
        let spy = SpySearchableIndex()
        let defaults = makeIsolatedDefaults()
        // Simulate a prior app launch that indexed both a real fund and a demo fund.
        defaults.set(["coinbase-BTC", "coinbasetest-BTC"], forKey: "spotlightIndexedFundIds")
        let indexer = SpotlightIndexer(index: spy, defaults: defaults)

        let realBTC = spotlightFund("coinbase", "BTC")
        let demoBTC = spotlightFund("coinbasetest", "BTC")
        let demoETH = spotlightFund("demo-exchange", "ETH")

        indexer.indexFunds([realBTC, demoBTC, demoETH])

        XCTAssertEqual(spy.indexedItems.map(\.uniqueIdentifier), ["coinbase-BTC"])
        XCTAssertEqual(spy.deletedIdentifiers, ["coinbasetest-BTC"],
                       "Previously indexed demo identifiers must be removed on reconciliation")
        XCTAssertEqual(defaults.stringArray(forKey: "spotlightIndexedFundIds"), ["coinbase-BTC"])
    }

    func testSpotlightIndexerDemoOnlyPortfolioIndexesNothingAndClearsStaleDemoIds() {
        let spy = SpySearchableIndex()
        let defaults = makeIsolatedDefaults()
        defaults.set(["coinbasetest-BTC", "testbroker-VTI"], forKey: "spotlightIndexedFundIds")
        let indexer = SpotlightIndexer(index: spy, defaults: defaults)

        let demoBTC = spotlightFund("coinbasetest", "BTC")
        let demoVTI = spotlightFund("testbroker", "VTI")

        indexer.indexFunds([demoBTC, demoVTI])

        XCTAssertTrue(spy.indexedItems.isEmpty, "Demo-only portfolio must not index any Spotlight items")
        XCTAssertEqual(spy.indexCallCount, 0)
        XCTAssertEqual(spy.deletedIdentifiers, ["coinbasetest-BTC", "testbroker-VTI"])
        XCTAssertEqual(defaults.stringArray(forKey: "spotlightIndexedFundIds"), [])
    }

    // MARK: - WidgetSnapshot

    func testWidgetSnapshotCodableRoundTrip() throws {
        let snapshot = WidgetSnapshot(
            totalValue: 12345.67,
            totalGainUsd: 1234.56,
            totalGainPct: 11.1,
            activeFunds: 5,
            actionableCount: 2,
            topFunds: [
                WidgetFundSnapshot(
                    ticker: "BTC", platform: "Coinbase",
                    value: 5000, gainPct: 15.2,
                    isDueForAction: true,
                    recommendedAction: "BUY",
                    recommendedAmount: 150
                ),
                WidgetFundSnapshot(
                    ticker: "ETH", platform: "Coinbase",
                    value: 2000, gainPct: -3.1,
                    isDueForAction: false,
                    recommendedAction: nil,
                    recommendedAmount: nil
                ),
            ],
            updatedAt: Date()
        )

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)

        XCTAssertEqual(decoded.totalValue, snapshot.totalValue, accuracy: 0.01)
        XCTAssertEqual(decoded.totalGainUsd, snapshot.totalGainUsd, accuracy: 0.01)
        XCTAssertEqual(decoded.totalGainPct, snapshot.totalGainPct, accuracy: 0.01)
        XCTAssertEqual(decoded.activeFunds, snapshot.activeFunds)
        XCTAssertEqual(decoded.actionableCount, snapshot.actionableCount)
        XCTAssertEqual(decoded.topFunds.count, 2)
        XCTAssertEqual(decoded.topFunds[0].ticker, "BTC")
        XCTAssertEqual(decoded.topFunds[0].recommendedAction, "BUY")
        XCTAssertEqual(decoded.topFunds[1].recommendedAction, nil)
    }

    func testWidgetFundSnapshotCodable() throws {
        let fund = WidgetFundSnapshot(
            ticker: "SPXL", platform: "Robinhood",
            value: 3000, gainPct: 8.5,
            isDueForAction: true,
            recommendedAction: "BUY",
            recommendedAmount: 100
        )

        let data = try JSONEncoder().encode(fund)
        let decoded = try JSONDecoder().decode(WidgetFundSnapshot.self, from: data)

        XCTAssertEqual(decoded.ticker, "SPXL")
        XCTAssertEqual(decoded.platform, "Robinhood")
        XCTAssertEqual(decoded.value, 3000, accuracy: 0.01)
        XCTAssertEqual(decoded.isDueForAction, true)
        XCTAssertEqual(decoded.recommendedAction, "BUY")
        XCTAssertEqual(decoded.recommendedAmount, 100)
    }

    func testWidgetSnapshotWithNoFunds() throws {
        let snapshot = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            actionableCount: 0,
            topFunds: [],
            updatedAt: Date()
        )

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)

        XCTAssertEqual(decoded.totalValue, 0)
        XCTAssertEqual(decoded.topFunds.count, 0)
    }

    /// Forward-compatibility (#34): a snapshot written by a NEWER app version that adds
    /// fields must still decode in an older widget extension — Swift's synthesized
    /// Decodable ignores unknown keys. If someone adds a custom decoder that rejects
    /// unknown keys, this fails and warns them they'd blank older widgets.
    func testWidgetSnapshotDecodeIgnoresUnknownFields() throws {
        let json = """
        {
          "totalValue": 2500.0,
          "totalGainUsd": 250.0,
          "totalGainPct": 11.1,
          "activeFunds": 4,
          "actionableCount": 1,
          "topFunds": [
            {
              "ticker": "BTC", "platform": "Coinbase",
              "value": 1000, "gainPct": 5.0,
              "isDueForAction": false,
              "recommendedAction": null,
              "recommendedAmount": null,
              "futureFieldFromNewerApp": "should be ignored"
            }
          ],
          "updatedAt": 762048000,
          "anotherUnknownTopLevelField": 42
        }
        """
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.totalValue, 2500.0, accuracy: 0.001)
        XCTAssertEqual(decoded.activeFunds, 4)
        XCTAssertEqual(decoded.topFunds.count, 1)
        XCTAssertEqual(decoded.topFunds[0].ticker, "BTC")
        XCTAssertNil(decoded.topFunds[0].recommendedAction)
        XCTAssertNil(decoded.topFunds[0].recommendedAmount)
    }

    /// Round-trip through the SHARED type with nil optionals preserved as nil and the
    /// non-nil twin distinguishable — pins that the app-written JSON decodes field-for-
    /// field (the contract #34 protects: app encodes, widget decodes, one shared type).
    func testWidgetSnapshotRoundTripPreservesNilAndNonNilOptionals() throws {
        let snapshot = WidgetSnapshot(
            totalValue: 9999.99,
            totalGainUsd: -123.45,
            totalGainPct: -1.2,
            activeFunds: 3,
            actionableCount: 1,
            topFunds: [
                WidgetFundSnapshot(ticker: "BTC", platform: "Coinbase", value: 100,
                                   gainPct: 1.0, isDueForAction: true,
                                   recommendedAction: "SELL", recommendedAmount: 42.5),
                WidgetFundSnapshot(ticker: "ETH", platform: "Coinbase", value: 50,
                                   gainPct: -2.0, isDueForAction: false,
                                   recommendedAction: nil, recommendedAmount: nil),
            ],
            updatedAt: Date(timeIntervalSince1970: 762_048_000)
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)

        XCTAssertEqual(decoded.totalValue, 9999.99, accuracy: 0.001)
        XCTAssertEqual(decoded.totalGainUsd, -123.45, accuracy: 0.001)
        XCTAssertEqual(decoded.actionableCount, 1)
        XCTAssertEqual(decoded.topFunds.count, 2)
        // First fund: non-nil optionals survive with exact values.
        XCTAssertEqual(decoded.topFunds[0].recommendedAction, "SELL")
        XCTAssertEqual(try XCTUnwrap(decoded.topFunds[0].recommendedAmount), 42.5, accuracy: 0.001)
        XCTAssertTrue(decoded.topFunds[0].isDueForAction)
        // Second fund: nil optionals stay nil (not coerced to 0/"").
        XCTAssertNil(decoded.topFunds[1].recommendedAction)
        XCTAssertNil(decoded.topFunds[1].recommendedAmount)
        XCTAssertFalse(decoded.topFunds[1].isDueForAction)
        XCTAssertEqual(decoded.updatedAt.timeIntervalSince1970, 762_048_000, accuracy: 1.0)
    }

    func testWidgetSnapshotNilOptionals() throws {
        let fund = WidgetFundSnapshot(
            ticker: "SOL", platform: "Phantom",
            value: 100, gainPct: -5.0,
            isDueForAction: false,
            recommendedAction: nil,
            recommendedAmount: nil
        )

        let data = try JSONEncoder().encode(fund)
        let decoded = try JSONDecoder().decode(WidgetFundSnapshot.self, from: data)

        XCTAssertNil(decoded.recommendedAction)
        XCTAssertNil(decoded.recommendedAmount)
        XCTAssertFalse(decoded.isDueForAction)
    }

    // MARK: - WidgetSnapshotTransport

    @MainActor
    func testLockedSnapshotPublicationRedactsSavedFileEvenBeforeLoading() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-redaction-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
        try Data("previous sensitive snapshot".utf8).write(to: fileURL)

        WidgetDataProvider.shared.updateSnapshot(
            store: FundDataStore(store: makeIsolatedFundStore()), containerURL: dir, externalAccessIsLocked: true
        )
        await WidgetDataProvider.shared.flush()

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
    }

    @MainActor
    func testSnapshotPublicationPreservesExistingFileUntilPortfolioIsReady() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-startup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
        let saved = WidgetSnapshot(
            totalValue: 4242.42, totalGainUsd: 424.24, totalGainPct: 11.1,
            activeFunds: 2, actionableCount: 1, topFunds: [], updatedAt: Date()
        )
        let originalData = try JSONEncoder().encode(saved)
        try originalData.write(to: fileURL)
        let store = FundDataStore(store: makeIsolatedFundStore())

        WidgetDataProvider.shared.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await WidgetDataProvider.shared.flush()
        XCTAssertEqual(try Data(contentsOf: fileURL), originalData, "Startup must preserve the complete saved snapshot")

        store.seedForPreview([], asOfDate: "2026-10-24")
        WidgetDataProvider.shared.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await WidgetDataProvider.shared.flush()
        let current = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(current.activeFunds, 0, "A fully loaded empty portfolio must replace stale saved values")
        XCTAssertEqual(current.totalValue, 0)
    }

    @MainActor
    func testSnapshotGainsAreWholePercents() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-percent-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "broker", ticker: "vti",
            config: FundConfig(fund_type: .stock, status: .active, accumulate: true),
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 1000),
                FundEntry(date: "2026-02-01", value: 1150, action: .HOLD),
            ]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        WidgetDataProvider.shared.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await WidgetDataProvider.shared.flush()

        let snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(snapshot.totalGainPct, 15, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(snapshot.topFunds.first).gainPct, 15, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(snapshot.topFunds.first).fundId, "broker-vti")
        XCTAssertTrue(PortfolioVoiceSummary.topPerformer(snapshot).contains("+15.0%"))
    }

    @MainActor
    func testSnapshotSortsDueFundsFirstBeforeSlicingTopSeven() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-due-first-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FundDataStore(store: makeIsolatedFundStore())
        let today = todayString()
        // 8 non-due funds (last entry today, 30-day interval) + 2 due funds (old entry, 7-day interval).
        var funds: [FundData] = (1...8).map { i in
            FundData(
                platform: "broker", ticker: "ND\(i)",
                config: FundConfig(fund_type: .crypto, status: .active, interval_days: 30, accumulate: true),
                entries: [FundEntry(date: today, value: 1000, action: .BUY, amount: 1000)]
            )
        }
        funds.append(FundData(
            platform: "coinbase", ticker: "DUE1",
            config: FundConfig(fund_type: .crypto, status: .active, interval_days: 7, accumulate: true),
            entries: [FundEntry(date: "2020-01-01", value: 500, action: .BUY, amount: 500)]
        ))
        funds.append(FundData(
            platform: "coinbase", ticker: "DUE2",
            config: FundConfig(fund_type: .crypto, status: .active, interval_days: 7, accumulate: true),
            entries: [FundEntry(date: "2020-01-01", value: 600, action: .BUY, amount: 600)]
        ))

        store.seedForPreview(funds, asOfDate: today)
        let provider = WidgetDataProvider()
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(snapshot.actionableCount, 2)
        XCTAssertEqual(snapshot.topFunds.count, 7)
        XCTAssertTrue(snapshot.topFunds[0].isDueForAction, "First widget row must be a due fund")
        XCTAssertTrue(snapshot.topFunds[1].isDueForAction, "Second widget row must be a due fund")
        XCTAssertEqual(Set(snapshot.topFunds.prefix(2).compactMap(\.fundId)), ["coinbase-DUE1", "coinbase-DUE2"])
        XCTAssertFalse(snapshot.topFunds[2].isDueForAction)
    }

    @MainActor
    func testSnapshotExcludesCashDerivativesAndZeroIntervalFromDueState() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-non-actionable-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FundDataStore(store: makeIsolatedFundStore())
        let dismissedAlerts = DismissedAlertsStore(defaults: makeScratchDefaults())
        let today = todayString()

        let funds: [FundData] = [
            FundData(
                platform: "fidelity", ticker: "cash",
                config: FundConfig(fund_type: .cash, status: .active, interval_days: 7, manage_cash: true, accumulate: true),
                entries: [FundEntry(date: "2020-01-01", value: 2500, cash: 2500, action: .DEPOSIT, amount: 2500)]
            ),
            FundData(
                platform: "coinbase", ticker: "PERP",
                config: FundConfig(fund_type: .derivatives, status: .active, interval_days: 7),
                entries: [FundEntry(date: "2020-01-01", value: 0, cash: 5000, action: .DEPOSIT, amount: 5000)]
            ),
            FundData(
                platform: "broker", ticker: "ZEROINT",
                config: FundConfig(fund_type: .crypto, status: .active, interval_days: 0, accumulate: true),
                entries: [FundEntry(date: "2020-01-01", value: 1000, action: .BUY, amount: 1000)]
            ),
            FundData(
                platform: "broker", ticker: "NILINT",
                config: FundConfig(fund_type: .crypto, status: .active, interval_days: nil, accumulate: true),
                entries: [FundEntry(date: "2020-01-01", value: 1000, action: .BUY, amount: 1000)]
            ),
        ]

        store.seedForPreview(funds, asOfDate: today)
        let provider = WidgetDataProvider()
        provider.updateSnapshot(
            store: store,
            dismissedAlerts: dismissedAlerts,
            containerURL: dir,
            externalAccessIsLocked: false
        )
        await provider.flush()

        let snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(snapshot.actionableCount, 0)
        XCTAssertEqual(snapshot.topFunds.count, 4)
        for fund in snapshot.topFunds {
            XCTAssertFalse(fund.isDueForAction, "\(fund.ticker) must not be marked due")
            XCTAssertFalse(
                widgetFundAccessibilityLabel(fund).localizedCaseInsensitiveContains("due"),
                "VoiceOver label for \(fund.ticker) must not announce due state"
            )
        }
        XCTAssertTrue(PortfolioVoiceSummary.morningSummary(snapshot).contains("No DCA actions are due today."))
    }

    @MainActor
    func testSnapshotFiltersSnoozedAlertsAndPreservesDueFundOrdering() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-snoozed-due-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FundDataStore(store: makeIsolatedFundStore())
        let dismissedAlerts = DismissedAlertsStore(defaults: makeScratchDefaults())
        let today = todayString()

        let btcFund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(
                fund_type: .crypto, status: .active, target_apy: 0.10, interval_days: 7,
                input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
                manage_cash: true, accumulate: true
            ),
            entries: [FundEntry(date: "2020-01-01", value: 1000, cash: 500, action: .BUY, amount: 500)]
        )
        let ethFund = FundData(
            platform: "coinbase", ticker: "ETH",
            config: FundConfig(
                fund_type: .crypto, status: .active, target_apy: 0.10, interval_days: 7,
                input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
                manage_cash: true, accumulate: true
            ),
            entries: [FundEntry(date: "2020-01-01", value: 800, cash: 500, action: .BUY, amount: 400)]
        )

        var funds: [FundData] = [
            FundData(
                platform: "fidelity", ticker: "cash",
                config: FundConfig(fund_type: .cash, status: .active, interval_days: 7, manage_cash: true, accumulate: true),
                entries: [FundEntry(date: "2020-01-01", value: 3000, cash: 3000, action: .DEPOSIT, amount: 3000)]
            ),
            FundData(
                platform: "coinbase", ticker: "PERP",
                config: FundConfig(fund_type: .derivatives, status: .active, interval_days: 7),
                entries: [FundEntry(date: "2020-01-01", value: 0, cash: 5000, action: .DEPOSIT, amount: 5000)]
            ),
            FundData(
                platform: "broker", ticker: "ZEROINT",
                config: FundConfig(fund_type: .crypto, status: .active, interval_days: 0, accumulate: true),
                entries: [FundEntry(date: "2020-01-01", value: 900, action: .BUY, amount: 900)]
            ),
        ]
        for i in 1...5 {
            funds.append(FundData(
                platform: "broker", ticker: "ND\(i)",
                config: FundConfig(fund_type: .crypto, status: .active, interval_days: 30, accumulate: true),
                entries: [FundEntry(date: today, value: 1000, action: .BUY, amount: 1000)]
            ))
        }
        funds.append(btcFund)
        funds.append(ethFund)

        store.seedForPreview(funds, asOfDate: today)
        let provider = WidgetDataProvider()

        // Both trading funds are due and must sort ahead of cash/derivatives/zero-interval/non-due funds.
        provider.updateSnapshot(store: store, dismissedAlerts: dismissedAlerts, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let initial = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(initial.actionableCount, 2)
        XCTAssertEqual(Set(initial.topFunds.prefix(2).compactMap(\.fundId)), [btcFund.id, ethFund.id])
        XCTAssertTrue(initial.topFunds[0].isDueForAction)
        XCTAssertTrue(initial.topFunds[1].isDueForAction)
        XCTAssertFalse(initial.topFunds[2].isDueForAction)
        XCTAssertTrue(PortfolioVoiceSummary.morningSummary(initial).contains("2 actions are due today."))

        // Snoozing BTC removes its due flag, drops actionableCount to 1, and omits BTC from Siri's due example.
        dismissedAlerts.dismiss(btcFund.id)
        provider.updateSnapshot(store: store, dismissedAlerts: dismissedAlerts, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let afterOneSnooze = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(afterOneSnooze.actionableCount, 1)
        XCTAssertEqual(afterOneSnooze.topFunds[0].fundId, ethFund.id)
        XCTAssertTrue(afterOneSnooze.topFunds[0].isDueForAction)
        XCTAssertFalse(afterOneSnooze.topFunds[1].isDueForAction)
        if let btcRow = afterOneSnooze.topFunds.first(where: { $0.fundId == btcFund.id }) {
            XCTAssertFalse(btcRow.isDueForAction)
        }
        let oneSnoozeSpeech = PortfolioVoiceSummary.morningSummary(afterOneSnooze)
        XCTAssertTrue(oneSnoozeSpeech.contains("1 action is due today."))
        XCTAssertTrue(oneSnoozeSpeech.contains("ETH"))
        XCTAssertFalse(oneSnoozeSpeech.contains("BTC"))

        // Snoozing ETH drops actionableCount to 0 and removes all due flags and spoken due actions.
        dismissedAlerts.dismiss(ethFund.id)
        provider.updateSnapshot(store: store, dismissedAlerts: dismissedAlerts, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let afterAllSnoozed = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(afterAllSnoozed.actionableCount, 0)
        XCTAssertTrue(afterAllSnoozed.topFunds.allSatisfy { !$0.isDueForAction })
        XCTAssertTrue(PortfolioVoiceSummary.morningSummary(afterAllSnoozed).contains("No DCA actions are due today."))

        // Restoring snoozed alerts brings both due funds back to the top of the widget snapshot.
        dismissedAlerts.restore(ids: [btcFund.id, ethFund.id])
        provider.updateSnapshot(store: store, dismissedAlerts: dismissedAlerts, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let afterRestore = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(afterRestore.actionableCount, 2)
        XCTAssertEqual(Set(afterRestore.topFunds.prefix(2).compactMap(\.fundId)), [btcFund.id, ethFund.id])
        XCTAssertTrue(afterRestore.topFunds[0].isDueForAction)
        XCTAssertTrue(afterRestore.topFunds[1].isDueForAction)
    }

    @MainActor
    func testDismissedAlertsChangeRefreshesWidgetSnapshotAndRespectsBiometricLock() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-snooze-observer-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FundDataStore(store: makeIsolatedFundStore())
        let dismissedAlerts = DismissedAlertsStore(defaults: makeScratchDefaults())
        let provider = WidgetDataProvider()
        let btcFund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, interval_days: 7, accumulate: true),
            entries: [FundEntry(date: "2020-01-01", value: 1000, action: .BUY, amount: 1000)]
        )
        store.seedForPreview([btcFund], asOfDate: todayString())

        var isLocked = false
        dismissedAlerts.onChange = { _ in
            StoreSideEffects.shared.onDismissedAlertsChange(
                store: store,
                dismissedAlerts: dismissedAlerts,
                isLocked: isLocked,
                widgetProvider: provider,
                containerURL: dir
            )
        }

        provider.updateSnapshot(store: store, dismissedAlerts: dismissedAlerts, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()
        let initial = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(initial.actionableCount, 1)
        XCTAssertEqual(initial.topFunds.first?.isDueForAction, true)

        // Snoozing fires onChange and immediately updates the widget snapshot.
        dismissedAlerts.dismiss(btcFund.id)
        await provider.flush()
        let snoozed = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(snoozed.actionableCount, 0)
        XCTAssertEqual(snoozed.topFunds.first?.isDueForAction, false)

        // Restoring fires onChange and restores the due state in the widget snapshot.
        dismissedAlerts.restore(btcFund.id)
        await provider.flush()
        let restored = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(restored.actionableCount, 1)
        XCTAssertEqual(restored.topFunds.first?.isDueForAction, true)

        // When biometric lock is enabled, dismissed alert changes redact the snapshot instead of writing values.
        isLocked = true
        dismissedAlerts.dismiss(btcFund.id)
        await provider.flush()
        XCTAssertNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
    }

    @MainActor
    func testSnapshotComputesTopPerformerAcrossAllActiveFundsBeyondTopSeven() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-top-performer-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FundDataStore(store: makeIsolatedFundStore())
        let today = todayString()
        var funds: [FundData] = []

        // 7 due funds with modest gains fill the entire 7-slot topFunds slice.
        for i in 1...7 {
            funds.append(FundData(
                platform: "coinbase", ticker: "DUE\(i)",
                config: FundConfig(fund_type: .crypto, status: .active, interval_days: 7, accumulate: true),
                entries: [
                    FundEntry(date: "2020-01-01", value: 0, action: .BUY, amount: 1000),
                    FundEntry(date: "2020-01-08", value: 1100, action: .HOLD),
                ]
            ))
        }

        // 2 non-due active funds outside topFunds: tie on gainPct (50%), tie breaks on higher value.
        funds.append(FundData(
            platform: "broker", ticker: "WINSMALL",
            config: FundConfig(fund_type: .stock, status: .active, interval_days: 30, accumulate: true),
            entries: [
                FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 1000),
                FundEntry(date: today, value: 1500, action: .HOLD),
            ]
        ))
        funds.append(FundData(
            platform: "broker", ticker: "WINBIG",
            config: FundConfig(fund_type: .stock, status: .active, interval_days: 30, accumulate: true),
            entries: [
                FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 4000),
                FundEntry(date: today, value: 6000, action: .HOLD),
            ]
        ))

        // Closed fund with an even higher gain must be ignored.
        funds.append(FundData(
            platform: "broker", ticker: "CLOSEDWIN",
            config: FundConfig(fund_type: .stock, status: .closed, interval_days: 30, accumulate: true),
            entries: [
                FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 1000),
                FundEntry(date: today, value: 3000, action: .HOLD),
            ]
        ))

        store.seedForPreview(funds, asOfDate: today)
        let provider = WidgetDataProvider()
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(snapshot.topFunds.count, 7)
        XCTAssertFalse(snapshot.topFunds.contains { $0.ticker == "WINBIG" })

        let topPerformer = try XCTUnwrap(snapshot.topPerformer)
        XCTAssertEqual(topPerformer.ticker, "WINBIG")
        XCTAssertEqual(topPerformer.gainPct, 50, accuracy: 0.001)
        XCTAssertEqual(topPerformer.value, 6000, accuracy: 0.001)
        XCTAssertEqual(PortfolioVoiceSummary.topPerformingFund(snapshot)?.ticker, "WINBIG")
        XCTAssertTrue(PortfolioVoiceSummary.topPerformer(snapshot).contains("WINBIG"))
    }

    @MainActor
    func testSnapshotWithZeroActiveFundsStoresNilTopPerformer() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-empty-top-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FundDataStore(store: makeIsolatedFundStore())
        store.seedForPreview([], asOfDate: todayString())
        let provider = WidgetDataProvider()
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertNil(snapshot.topPerformer)
        XCTAssertEqual(PortfolioVoiceSummary.topPerformer(snapshot), PortfolioVoiceSummary.noDataMessage)
    }

    @MainActor
    func testWidgetSnapshotAndVoiceSummaryExcludeDemoFundsInMixedPortfolio() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-mixed-demo-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FundDataStore(store: makeIsolatedFundStore())
        let today = "2026-02-15"

        let realActive = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, interval_days: 7, accumulate: true),
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 1000),
                FundEntry(date: "2026-02-01", value: 1200, action: .HOLD),
            ]
        )
        let realClosed = FundData(
            platform: "vanguard", ticker: "VTI",
            config: FundConfig(fund_type: .stock, status: .closed, interval_days: 30, accumulate: true),
            entries: [
                FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 500),
                FundEntry(date: "2025-06-01", value: 600, action: .SELL, amount: 600),
            ]
        )
        // Demo fund with higher gain and due action — must not leak into totals, counts, topFunds, or topPerformer.
        let demoActive = FundData(
            platform: "coinbasetest", ticker: "SOL",
            config: FundConfig(fund_type: .crypto, status: .active, interval_days: 7, accumulate: true),
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 1000),
                FundEntry(date: "2026-02-01", value: 5000, action: .HOLD),
            ]
        )
        let demoClosed = FundData(
            platform: "demo-broker", ticker: "ETH",
            config: FundConfig(fund_type: .crypto, status: .closed, interval_days: 7, accumulate: true),
            entries: [
                FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 2000),
                FundEntry(date: "2025-06-01", value: 3000, action: .SELL, amount: 3000),
            ]
        )

        store.seedForPreview([realActive, realClosed, demoActive, demoClosed], asOfDate: today)
        let realOnlyStore = FundDataStore(store: makeIsolatedFundStore())
        realOnlyStore.seedForPreview([realActive, realClosed], asOfDate: today)

        let dismissedAlerts = DismissedAlertsStore(defaults: makeScratchDefaults())
        let provider = WidgetDataProvider()
        provider.updateSnapshot(store: store, dismissedAlerts: dismissedAlerts, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertFalse(snapshot.isPortfolioEmpty)
        XCTAssertEqual(snapshot.totalValue, realOnlyStore.portfolio.totalValue, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalGainUsd, realOnlyStore.portfolio.totalGainUsd, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalGainPct, realOnlyStore.portfolio.totalGainPct * 100, accuracy: 0.001)
        XCTAssertEqual(snapshot.activeFunds, 1)
        XCTAssertEqual(snapshot.totalFunds, 2)
        XCTAssertEqual(snapshot.actionableCount, 1)
        XCTAssertEqual(snapshot.topFunds.map(\.fundId), ["coinbase-BTC"])
        XCTAssertEqual(snapshot.topPerformer?.fundId, "coinbase-BTC")

        let valuePhrase = PortfolioVoiceSummary.portfolioValue(snapshot)
        let topPhrase = PortfolioVoiceSummary.topPerformer(snapshot)
        let morningPhrase = PortfolioVoiceSummary.morningSummary(snapshot)
        XCTAssertTrue(topPhrase.contains("BTC"))
        XCTAssertTrue(topPhrase.contains("Coinbase"))
        XCTAssertFalse(topPhrase.contains("SOL"))
        XCTAssertFalse(topPhrase.localizedCaseInsensitiveContains("coinbasetest"))
        XCTAssertTrue(morningPhrase.contains("1 fund"))
        XCTAssertTrue(morningPhrase.contains("1 action is due today"))
        XCTAssertNotEqual(valuePhrase, PortfolioVoiceSummary.noDataMessage)
    }

    @MainActor
    func testWidgetSnapshotAndVoiceSummaryDemoOnlyPortfolioUsesEmptyState() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-demo-only-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = FundDataStore(store: makeIsolatedFundStore())
        let demoActive = FundData(
            platform: "coinbasetest", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, interval_days: 7, accumulate: true),
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 10_000),
                FundEntry(date: "2026-02-01", value: 15_000, action: .HOLD),
            ]
        )
        let demoClosed = FundData(
            platform: "testbroker", ticker: "VTI",
            config: FundConfig(fund_type: .stock, status: .closed, interval_days: 30, accumulate: true),
            entries: [
                FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 2_000),
                FundEntry(date: "2025-06-01", value: 2_500, action: .SELL, amount: 2_500),
            ]
        )

        store.seedForPreview([demoActive, demoClosed], asOfDate: "2026-02-15")
        let dismissedAlerts = DismissedAlertsStore(defaults: makeScratchDefaults())
        let provider = WidgetDataProvider()
        provider.updateSnapshot(store: store, dismissedAlerts: dismissedAlerts, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        let snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertTrue(snapshot.isPortfolioEmpty, "Demo-only portfolio must leave widgets in empty state")
        XCTAssertTrue(WidgetEntryState.loaded.showsEmptyState(snapshot: snapshot))
        XCTAssertEqual(snapshot.totalValue, 0)
        XCTAssertEqual(snapshot.totalGainUsd, 0)
        XCTAssertEqual(snapshot.totalGainPct, 0)
        XCTAssertEqual(snapshot.activeFunds, 0)
        XCTAssertEqual(snapshot.totalFunds, 0)
        XCTAssertEqual(snapshot.actionableCount, 0)
        XCTAssertTrue(snapshot.topFunds.isEmpty)
        XCTAssertNil(snapshot.topPerformer)

        XCTAssertEqual(PortfolioVoiceSummary.portfolioValue(snapshot), PortfolioVoiceSummary.noDataMessage)
        XCTAssertEqual(PortfolioVoiceSummary.topPerformer(snapshot), PortfolioVoiceSummary.noDataMessage)
        XCTAssertEqual(PortfolioVoiceSummary.morningSummary(snapshot), PortfolioVoiceSummary.noDataMessage)
    }

    func testWidgetSnapshotBackwardCompatibleTopPerformerDecodingAndContentComparison() throws {
        // Legacy snapshot JSON without `topPerformer` must decode with `topPerformer == nil`.
        let legacyJSON = """
        {
          "totalValue": 10000,
          "totalGainUsd": 1500,
          "totalGainPct": 17.6,
          "activeFunds": 2,
          "actionableCount": 1,
          "topFunds": [
            {
              "ticker": "BTC",
              "platform": "Coinbase",
              "value": 5000,
              "gainPct": 12.5,
              "isDueForAction": true,
              "recommendedAction": "BUY",
              "recommendedAmount": 100
            }
          ],
          "updatedAt": 0
        }
        """
        let legacy = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.topPerformer)
        XCTAssertEqual(PortfolioVoiceSummary.topPerformingFund(legacy)?.ticker, "BTC")

        let firstPerformer = WidgetFundSnapshot(
            fundId: "broker-eth",
            ticker: "ETH",
            platform: "Broker",
            value: 4000,
            gainPct: 45.0,
            isDueForAction: false,
            recommendedAction: nil,
            recommendedAmount: nil
        )
        let secondPerformer = WidgetFundSnapshot(
            fundId: "broker-sol",
            ticker: "SOL",
            platform: "Broker",
            value: 3000,
            gainPct: 60.0,
            isDueForAction: false,
            recommendedAction: nil,
            recommendedAmount: nil
        )

        let snapA = WidgetSnapshot(
            totalValue: 10000,
            totalGainUsd: 1500,
            totalGainPct: 17.6,
            activeFunds: 8,
            actionableCount: 0,
            topFunds: legacy.topFunds,
            topPerformer: firstPerformer,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let snapSame = WidgetSnapshot(
            totalValue: 10000,
            totalGainUsd: 1500,
            totalGainPct: 17.6,
            activeFunds: 8,
            actionableCount: 0,
            topFunds: legacy.topFunds,
            topPerformer: firstPerformer,
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        let snapDifferentTop = WidgetSnapshot(
            totalValue: 10000,
            totalGainUsd: 1500,
            totalGainPct: 17.6,
            activeFunds: 8,
            actionableCount: 0,
            topFunds: legacy.topFunds,
            topPerformer: secondPerformer,
            updatedAt: Date(timeIntervalSince1970: 200)
        )

        XCTAssertTrue(snapA.hasSameContent(as: snapSame))
        XCTAssertFalse(snapA.hasSameContent(as: snapDifferentTop))

        let encoded = try JSONEncoder().encode(snapA)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: encoded)
        XCTAssertEqual(decoded.topPerformer, firstPerformer)
    }

    func testWidgetFundSnapshotBackwardCompatibleFundIdDecoding() throws {
        // Legacy JSON without `fundId` must still decode cleanly.
        let legacyJSON = """
        {
          "ticker": "BTC",
          "platform": "Coinbase",
          "value": 5000,
          "gainPct": 12.5,
          "isDueForAction": true,
          "recommendedAction": "BUY",
          "recommendedAmount": 100
        }
        """
        let legacy = try JSONDecoder().decode(WidgetFundSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.fundId)
        XCTAssertEqual(legacy.ticker, "BTC")

        // New payload with `fundId` round-trips cleanly.
        let modern = WidgetFundSnapshot(
            fundId: "coinbase-btc",
            ticker: "BTC",
            platform: "Coinbase",
            value: 5000,
            gainPct: 12.5,
            isDueForAction: true,
            recommendedAction: "BUY",
            recommendedAmount: 100
        )
        let data = try JSONEncoder().encode(modern)
        let decoded = try JSONDecoder().decode(WidgetFundSnapshot.self, from: data)
        XCTAssertEqual(decoded.fundId, "coinbase-btc")
    }

    func testEscapeMintDeepLinkRoundTripAndValidation() throws {
        XCTAssertEqual(EscapeMintDeepLink(url: EscapeMintDeepLink.dashboardURL), .dashboard)
        XCTAssertEqual(
            EscapeMintDeepLink(url: EscapeMintDeepLink.fundURL(id: "coinbase-btc")),
            .fund(id: "coinbase-btc")
        )
        XCTAssertEqual(
            EscapeMintDeepLink(url: EscapeMintDeepLink.fundURL(id: "my broker-vti")),
            .fund(id: "my broker-vti")
        )
        XCTAssertNil(EscapeMintDeepLink(url: try XCTUnwrap(URL(string: "https://example.com/fund/btc"))))
        XCTAssertNil(EscapeMintDeepLink(url: try XCTUnwrap(URL(string: "escapemint://fund/"))))
        XCTAssertNil(EscapeMintDeepLink(url: try XCTUnwrap(URL(string: "escapemint://unknown/path"))))
    }

    func testSettingsFileImporterCancellationDetection() {
        XCTAssertTrue(FileExportCoordinator.isUserCancellation(CancellationError()))
        XCTAssertTrue(FileExportCoordinator.isUserCancellation(
            NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        ))
        XCTAssertFalse(FileExportCoordinator.isUserCancellation(
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        ))
    }

    func testAtomicBackupWritePreservesExistingFileOnFailure() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "atomic-backup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dest = dir.appending(path: "backup.json", directoryHint: .notDirectory)
        let original = Data("{\"version\":1,\"funds\":[\"original\"]}".utf8)
        try original.write(to: dest)

        // Missing source must fail without destroying the existing destination file.
        let missingSource = dir.appending(path: "does-not-exist.json", directoryHint: .notDirectory)
        XCTAssertThrowsError(try FileExportCoordinator.writeFileAtomically(from: missingSource, to: dest))
        XCTAssertEqual(try Data(contentsOf: dest), original, "Original backup must stay intact on failure")

        // Valid source atomically replaces the destination contents.
        let validSource = dir.appending(path: "new-backup.json", directoryHint: .notDirectory)
        let updated = Data("{\"version\":1,\"funds\":[\"updated\"]}".utf8)
        try updated.write(to: validSource)
        try FileExportCoordinator.writeFileAtomically(from: validSource, to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), updated)
    }

    @MainActor
    func testWidgetDataProviderWritesOffMainActorAndSkipsUnchangedSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-off-main-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let workerRanOnMainThread = OSAllocatedUnfairLock(initialState: true)
        let diskWriteCount = OSAllocatedUnfairLock(initialState: 0)

        let provider = WidgetDataProvider(
            onWorkerStart: {
                let isMain = Thread.isMainThread
                workerRanOnMainThread.withLock { $0 = isMain }
            },
            onDiskWrite: {
                diskWriteCount.withLock { $0 += 1 }
            }
        )

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 1000),
                FundEntry(date: "2026-02-01", value: 1200, action: .HOLD),
            ]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        XCTAssertFalse(workerRanOnMainThread.withLock { $0 },
                       "Widget JSON encoding and disk write must run off MainActor")
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 1)
        XCTAssertNotNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))

        // Second call with identical values (different updatedAt) must skip disk I/O.
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 1,
                       "Unchanged widget snapshot content must skip disk I/O")
    }

    @MainActor
    func testWidgetDataProviderDeduplicatesUnchangedSnapshotWithinSameCalendarDay() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-same-day-dedup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let morning = try XCTUnwrap(utcCalendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 8, minute: 0)))
        let lateNight = try XCTUnwrap(utcCalendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 23, minute: 59)))

        let diskWriteCount = OSAllocatedUnfairLock(initialState: 0)
        let provider = WidgetDataProvider(onDiskWrite: {
            diskWriteCount.withLock { $0 += 1 }
        })

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 1000),
                FundEntry(date: "2026-02-01", value: 1200, action: .HOLD),
            ]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        provider.updateSnapshot(
            store: store,
            containerURL: dir,
            externalAccessIsLocked: false,
            now: morning,
            calendar: utcCalendar
        )
        await provider.flush()
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 1)
        let firstRead = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(firstRead.updatedAt, morning)

        // Later recompute on the same calendar day with identical content must skip disk I/O.
        provider.updateSnapshot(
            store: store,
            containerURL: dir,
            externalAccessIsLocked: false,
            now: lateNight,
            calendar: utcCalendar
        )
        await provider.flush()
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 1,
                       "Same-day unchanged snapshot must stay deduplicated")
        let secondRead = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(secondRead.updatedAt, morning)
    }

    @MainActor
    func testWidgetDataProviderRefreshesUnchangedSnapshotOnceAcrossCalendarDayChange() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-cross-day-refresh-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let day1 = try XCTUnwrap(utcCalendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 23, minute: 59)))
        let day2Early = try XCTUnwrap(utcCalendar.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 0, minute: 1)))
        let day2Later = try XCTUnwrap(utcCalendar.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 9, minute: 0)))
        let day3 = try XCTUnwrap(utcCalendar.date(from: DateComponents(year: 2026, month: 10, day: 16, hour: 9, minute: 0)))

        let diskWriteCount = OSAllocatedUnfairLock(initialState: 0)
        let provider = WidgetDataProvider(onDiskWrite: {
            diskWriteCount.withLock { $0 += 1 }
        })

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 1000),
                FundEntry(date: "2026-02-01", value: 1200, action: .HOLD),
            ]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        // Initial ready write on day 1.
        provider.updateSnapshot(
            store: store,
            containerURL: dir,
            externalAccessIsLocked: false,
            now: day1,
            calendar: utcCalendar
        )
        await provider.flush()
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 1)
        let day1Snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(day1Snapshot.updatedAt, day1)

        // Crossing midnight with unchanged content must refresh once so updatedAt advances.
        provider.updateSnapshot(
            store: store,
            containerURL: dir,
            externalAccessIsLocked: false,
            now: day2Early,
            calendar: utcCalendar
        )
        await provider.flush()
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 2,
                       "Unchanged ready snapshot must refresh once when the calendar day changes")
        let day2Snapshot = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertEqual(day2Snapshot.updatedAt, day2Early)
        XCTAssertFalse(day2Snapshot.freshness(relativeTo: day2Later, calendar: utcCalendar).isStale)

        // Subsequent unchanged recompute on the same new day must be deduplicated again.
        provider.updateSnapshot(
            store: store,
            containerURL: dir,
            externalAccessIsLocked: false,
            now: day2Later,
            calendar: utcCalendar
        )
        await provider.flush()
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 2,
                       "Subsequent same-day unchanged recompute after cross-day refresh must skip disk I/O")

        // Fail-closed biometric lock must still block cross-day refreshes.
        let scratchDefaults = makeScratchDefaults()
        provider.setExternalPortfolioAccessLocked(true, containerURL: dir, defaults: scratchDefaults)
        await provider.flush()
        provider.updateSnapshot(
            store: store,
            containerURL: dir,
            externalAccessIsLocked: false,
            now: day3,
            calendar: utcCalendar
        )
        await provider.flush()
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 2,
                       "Authoritative lock must remain fail-closed even across a calendar day change")
        XCTAssertNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
    }

    @MainActor
    func testWidgetDataProviderLockRedactionCannotBeOverwrittenByPendingWrite() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-lock-race-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
        try Data("stale sensitive snapshot".utf8).write(to: fileURL)

        let workerEntered = DispatchSemaphore(value: 0)
        let allowWorkerToFinish = DispatchSemaphore(value: 0)

        let provider = WidgetDataProvider(onWorkerStart: {
            workerEntered.signal()
            allowWorkerToFinish.wait()
        })

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [FundEntry(date: "2026-01-01", value: 50000, action: .BUY, amount: 50000)]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        // Queue a snapshot write and wait until the background worker has started it.
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        let waitResult = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: workerEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(waitResult, .success)

        // Lock while the earlier write is still in flight. This must return immediately
        // on MainActor without waiting for the blocked background worker, while still
        // revoking extension-visible authorization before returning.
        let scratchDefaults = makeScratchDefaults()
        scratchDefaults.set(false, forKey: AppStorageKeys.externalPortfolioLocked)
        provider.setExternalPortfolioAccessLocked(true, containerURL: dir, defaults: scratchDefaults)
        XCTAssertTrue(
            WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: scratchDefaults),
            "Locking must revoke cross-process authorization before returning"
        )

        // Release the older background write and verify it cannot restore the file.
        allowWorkerToFinish.signal()
        await provider.flush()

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
                       "An earlier pending write must never overwrite a lock redaction")
        XCTAssertNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
        XCTAssertTrue(WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: scratchDefaults))
    }

    @MainActor
    func testWidgetDataProviderRedactionRunsOffMainActorAndSkipsDuplicateRedactions() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-redaction-dedup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
        try Data("sensitive snapshot".utf8).write(to: fileURL)

        let redactionRanOnMainThread = OSAllocatedUnfairLock(initialState: true)
        let redactionCount = OSAllocatedUnfairLock(initialState: 0)

        let provider = WidgetDataProvider(
            onRedaction: {
                let isMain = Thread.isMainThread
                redactionRanOnMainThread.withLock { $0 = isMain }
                redactionCount.withLock { $0 += 1 }
            }
        )

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 1000)]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        let defaults = makeScratchDefaults()
        provider.setExternalPortfolioAccessLocked(true, containerURL: dir, defaults: defaults)
        // Repeated locked recomputes must skip duplicate disk redactions and timeline reloads.
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: true)
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: true)
        await provider.flush()

        XCTAssertFalse(redactionRanOnMainThread.withLock { $0 },
                       "Widget lock redaction must run off MainActor")
        XCTAssertEqual(redactionCount.withLock { $0 }, 1,
                       "Repeated locked updates for an already-redacted container must skip duplicate redactions")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
        XCTAssertTrue(defaults.bool(forKey: AppStorageKeys.externalPortfolioLocked))

        // Unlocking and writing a new snapshot clears the redacted state so a future lock redacts again.
        provider.setExternalPortfolioAccessLocked(false, containerURL: dir, defaults: defaults)
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
        XCTAssertFalse(defaults.bool(forKey: AppStorageKeys.externalPortfolioLocked))

        provider.setExternalPortfolioAccessLocked(true, containerURL: dir, defaults: defaults)
        await provider.flush()
        XCTAssertEqual(redactionCount.withLock { $0 }, 2,
                       "Locking after a new snapshot write must redact again")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
    }

    @MainActor
    func testWidgetDataProviderUnlockFailsClosedWhenDefaultsUnavailable() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-fail-closed-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)

        let diskWriteCount = OSAllocatedUnfairLock(initialState: 0)
        let provider = WidgetDataProvider(
            onDiskWrite: {
                diskWriteCount.withLock { $0 += 1 }
            },
            defaultsProvider: { nil }
        )

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [FundEntry(date: "2026-01-01", value: 1000, action: .BUY, amount: 1000)]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        // Attempting to unlock when App Group defaults are unavailable must fail closed.
        provider.setExternalPortfolioAccessLocked(false, containerURL: dir)
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        XCTAssertEqual(diskWriteCount.withLock { $0 }, 0,
                       "Failed unlock must reject immediately queued writes")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))

        // Subsequent writes must also remain rejected until unlock succeeds.
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()
        XCTAssertEqual(diskWriteCount.withLock { $0 }, 0,
                       "Failed unlock must continue rejecting subsequent writes")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
    }

    @MainActor
    func testWidgetDataProviderLockDoesNotBlockMainActorDuringInFlightWrite() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-lock-latency-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)

        let writeInProgress = DispatchSemaphore(value: 0)
        let allowWriteToFinish = DispatchSemaphore(value: 0)

        let provider = WidgetDataProvider(
            onDiskWrite: {
                writeInProgress.signal()
                allowWriteToFinish.wait()
            }
        )

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [FundEntry(date: "2026-01-01", value: 25000, action: .BUY, amount: 25000)]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        let entered = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: writeInProgress.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(entered, .success)

        // While performWrite is stalled mid-I/O on writeQueue, locking on MainActor must
        // return without blocking on the in-flight disk write, yet still revoke
        // cross-process authorization before returning.
        let clock = ContinuousClock()
        let defaults = makeScratchDefaults()
        defaults.set(false, forKey: AppStorageKeys.externalPortfolioLocked)
        let lockDuration = clock.measure {
            provider.setExternalPortfolioAccessLocked(true, containerURL: dir, defaults: defaults)
        }
        XCTAssertLessThan(lockDuration, .milliseconds(50),
                          "MainActor lock call must not block on in-flight background disk write")
        XCTAssertTrue(
            WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: defaults),
            "Extension-visible authorization must deny access before the write queue drains"
        )

        // Release the stalled write; serial writeQueue FIFO guarantees the queued redaction
        // deletes the just-written snapshot afterwards.
        allowWriteToFinish.signal()
        await provider.flush()

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
                       "Queued redaction must delete a snapshot written by an in-flight worker")
        XCTAssertTrue(WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: defaults))
    }

    @MainActor
    func testWidgetDataProviderLockRevokesExtensionAccessBeforeWriteQueueDrainsAndBlocksStaleUnlock() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-privacy-window-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)

        // Seed a valid, extension-readable snapshot and pre-existing unlocked flag.
        let initialSnapshot = WidgetSnapshot(
            totalValue: 42_000,
            totalGainUsd: 5_000,
            totalGainPct: 13.5,
            activeFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: Date()
        )
        try JSONEncoder().encode(initialSnapshot).write(to: fileURL, options: .atomic)
        let defaults = makeScratchDefaults()
        defaults.set(false, forKey: AppStorageKeys.externalPortfolioLocked)

        XCTAssertFalse(WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: defaults))
        XCTAssertNotNil(
            WidgetSnapshotTransport.readSnapshot(
                from: dir,
                externalAccessIsLocked: WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: defaults)
            ),
            "Precondition: extension must be able to read the valid snapshot while unlocked"
        )

        let writeInProgress = DispatchSemaphore(value: 0)
        let allowWriteToFinish = DispatchSemaphore(value: 0)

        let provider = WidgetDataProvider(
            onWorkerStart: {
                writeInProgress.signal()
                allowWriteToFinish.wait()
            }
        )

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [FundEntry(date: "2026-01-01", value: 42_000, action: .BUY, amount: 37_000)]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        // Pause an in-flight write on writeQueue.
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        let entered = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: writeInProgress.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(entered, .success)

        // Queue an older unlock behind the paused write, then immediately lock.
        provider.setExternalPortfolioAccessLocked(false, containerURL: dir, defaults: defaults)
        provider.setExternalPortfolioAccessLocked(true, containerURL: dir, defaults: defaults)

        // BEFORE releasing writeQueue: extension-visible authorization must already deny access
        // even though the snapshot file has not yet been removed by the stalled worker queue.
        let lockedBeforeDrain = WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: defaults)
        XCTAssertTrue(
            lockedBeforeDrain,
            "Locking must revoke extension-visible authorization before returning, independent of a stalled writer"
        )
        XCTAssertNil(
            WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: lockedBeforeDrain),
            "WidgetSnapshotTransport must deny snapshot access immediately after lock returns"
        )

        // Release the paused write and flush the queue. The stale queued unlock must NOT
        // overwrite the newer lock state, and the queued redaction must remove the file.
        allowWriteToFinish.signal()
        await provider.flush()

        XCTAssertTrue(
            WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: defaults),
            "A queued older unlock must never overwrite a newer lock state"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
            "Deferred redaction must remove the snapshot file once the write queue drains"
        )
    }

    @MainActor
    func testWidgetDataProviderStaleUnlockedPublicationCannotUndoAuthoritativeLock() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-stale-unlock-pub-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
        try Data("existing sensitive snapshot".utf8).write(to: fileURL)

        let diskWriteCount = OSAllocatedUnfairLock(initialState: 0)
        let redactionCount = OSAllocatedUnfairLock(initialState: 0)
        let provider = WidgetDataProvider(
            onDiskWrite: {
                diskWriteCount.withLock { $0 += 1 }
            },
            onRedaction: {
                redactionCount.withLock { $0 += 1 }
            }
        )

        let store = FundDataStore(store: makeIsolatedFundStore())
        let fund = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, accumulate: true),
            entries: [FundEntry(date: "2026-01-01", value: 30_000, action: .BUY, amount: 30_000)]
        )
        store.seedForPreview([fund], asOfDate: "2026-02-01")

        let defaults = makeScratchDefaults()
        defaults.set(false, forKey: AppStorageKeys.externalPortfolioLocked)

        // Authoritatively lock, then simulate a stale caller publishing with externalAccessIsLocked: false.
        provider.setExternalPortfolioAccessLocked(true, containerURL: dir, defaults: defaults)
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: true)
        await provider.flush()

        XCTAssertEqual(diskWriteCount.withLock { $0 }, 0,
                       "A stale unlocked snapshot request must not schedule a write after an authoritative lock")
        XCTAssertEqual(redactionCount.withLock { $0 }, 1,
                       "A stale unlocked snapshot request must not clear locked/redacted worker state")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)),
                       "Snapshot file must remain redacted after a stale unlocked publication")
        XCTAssertTrue(WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: defaults))
        XCTAssertNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))

        // After an authoritative unlock, snapshot publication succeeds again.
        provider.setExternalPortfolioAccessLocked(false, containerURL: dir, defaults: defaults)
        provider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await provider.flush()

        XCTAssertEqual(diskWriteCount.withLock { $0 }, 1,
                       "An authoritative unlock must allow subsequent snapshot writes")
        XCTAssertFalse(WidgetSnapshotTransport.externalPortfolioAccessIsLocked(in: defaults))
        XCTAssertNotNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
    }

    @MainActor
    func testPostRecomputeEntryOnlyEditBenchmark50Funds() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-bench-50-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cal = Calendar.current
        let futureDate = cal.date(byAdding: .day, value: 30, to: Date())!
        let futureDateStr = isoDateFormatter.string(from: futureDate)

        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let box = FundsBox((0..<50).map { i in
            FundData(
                platform: "coinbase",
                ticker: "FUND\(i)",
                config: FundConfig(
                    fund_type: .crypto,
                    status: .active,
                    category: .sov,
                    interval_days: 7,
                    accumulate: true
                ),
                entries: [
                    FundEntry(date: futureDateStr, value: Double(1000 + i * 100), action: .BUY, amount: 500)
                ]
            )
        })

        let store = FundDataStore(store: makeIsolatedFundStore())
        store.seedForPreview(box.funds, asOfDate: futureDateStr)

        let notificationCenter = FakeNotificationCenter()
        notificationCenter.authorizationStatusValue = .authorized
        let dcaManager = DCANotificationManager(
            center: notificationCenter,
            isEnabled: true,
            fundsProvider: { box.funds },
            defaults: makeScratchDefaults()
        )
        let spotlightSpy = SpySearchableIndex()
        let spotlightIndexer = SpotlightIndexer(index: spotlightSpy, defaults: makeIsolatedDefaults())

        let widgetDiskWrites = OSAllocatedUnfairLock(initialState: 0)
        let widgetRanOnMain = OSAllocatedUnfairLock(initialState: true)
        let widgetProvider = WidgetDataProvider(
            onWorkerStart: {
                let isMain = Thread.isMainThread
                widgetRanOnMain.withLock { $0 = isMain }
            },
            onDiskWrite: {
                widgetDiskWrites.withLock { $0 += 1 }
            }
        )

        // Initial baseline reconciliation across all 50 funds.
        await dcaManager.reconcile()
        await spotlightIndexer.reconcileAsync(funds: box.funds, locked: false)
        widgetProvider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        await widgetProvider.flush()

        XCTAssertEqual(notificationCenter.removeAllCallCount, 1)
        XCTAssertEqual(notificationCenter.addCallCount, 50)
        XCTAssertEqual(spotlightSpy.indexCallCount, 1)
        XCTAssertEqual(spotlightSpy.indexedItems.count, 50)
        XCTAssertEqual(widgetDiskWrites.withLock { $0 }, 1)
        XCTAssertFalse(widgetRanOnMain.withLock { $0 })

        // Routine entry-only edit on a single fund (value changes, date & metadata unchanged).
        box.funds[0].entries[0].value = 1234.56
        store.seedForPreview(box.funds, asOfDate: futureDateStr)

        let start = ContinuousClock.now
        await dcaManager.reconcile()
        await spotlightIndexer.reconcileAsync(funds: box.funds, locked: false)
        widgetProvider.updateSnapshot(store: store, containerURL: dir, externalAccessIsLocked: false)
        let elapsed = ContinuousClock.now - start
        await widgetProvider.flush()

        // Entry-only edit must trigger zero Spotlight and zero notification IPC calls.
        XCTAssertEqual(notificationCenter.removeAllCallCount, 1, "Zero removeAll IPC on entry-only edit")
        XCTAssertEqual(notificationCenter.addCallCount, 50, "Zero notification add IPC on entry-only edit")
        XCTAssertTrue(notificationCenter.removedIdentifiers.isEmpty, "Zero targeted notification removals")
        XCTAssertEqual(spotlightSpy.indexCallCount, 1, "Zero Spotlight indexSearchableItems IPC on entry-only edit")
        XCTAssertEqual(widgetDiskWrites.withLock { $0 }, 2, "Updated portfolio value writes new widget snapshot off MainActor")
        XCTAssertFalse(widgetRanOnMain.withLock { $0 })
        // Sanity check that the 50-fund diff + handoff stays fast (well under 100ms even on loaded CI).
        XCTAssertLessThan(elapsed, .milliseconds(100))
    }

    /// `readSnapshot()` must NEVER crash — the widget extension calls this on every
    /// timeline refresh. It can legitimately return nil (no App Group, missing file,
    /// or undecodable contents) OR a fully-populated snapshot, so assert whichever
    /// branch the current environment supplies is self-consistent.
    func testReadSnapshotReturnsNilOrSelfConsistentSnapshot() {
        let snap = WidgetSnapshotTransport.readSnapshot()
        if let snap {
            XCTAssertTrue(snap.totalValue.isFinite)
            XCTAssertTrue(snap.totalGainUsd.isFinite)
            XCTAssertTrue(snap.totalGainPct.isFinite)
            XCTAssertGreaterThanOrEqual(snap.activeFunds, 0)
            XCTAssertGreaterThanOrEqual(snap.actionableCount, 0)
            // topFunds may be empty, but is bounded at 7 by `prefix(7)` in updateSnapshot.
            XCTAssertLessThanOrEqual(snap.topFunds.count, 7)
            for fund in snap.topFunds {
                XCTAssertFalse(fund.ticker.isEmpty)
                XCTAssertTrue(fund.value.isFinite)
                XCTAssertTrue(fund.gainPct.isFinite)
            }
        } else {
            // No App Group data on this run — the contract is simply "no crash, nil".
            XCTAssertNil(snap)
        }
    }

    /// The directory-injectable shared reader can decode an app-written snapshot
    /// without depending on app-only services.
    func testReadSnapshotFromDirectoryDecodesSeededSnapshot() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-seam-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let seeded = WidgetSnapshot(
            totalValue: 4242.42,
            totalGainUsd: 424.24,
            totalGainPct: 11.1,
            activeFunds: 2,
            actionableCount: 1,
            topFunds: [
                WidgetFundSnapshot(ticker: "BTC", platform: "Coinbase", value: 4000,
                                   gainPct: 12.0, isDueForAction: true,
                                   recommendedAction: "BUY", recommendedAmount: 100),
            ],
            updatedAt: Date(timeIntervalSince1970: 762_048_000)
        )
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
        try JSONEncoder().encode(seeded).write(to: fileURL)

        let read = try XCTUnwrap(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false),
                                 "Seeded snapshot must be read back from the injected directory")
        XCTAssertEqual(read.totalValue, 4242.42, accuracy: 0.001)
        XCTAssertEqual(read.actionableCount, 1)
        XCTAssertEqual(read.topFunds.count, 1)
        XCTAssertEqual(read.topFunds[0].ticker, "BTC")
        XCTAssertEqual(read.topFunds[0].recommendedAction, "BUY")
    }

    /// Missing file in the injected directory returns nil (not a crash) — mirrors a
    /// first-launch widget read before any snapshot has been written.
    func testReadSnapshotFromDirectoryReturnsNilWhenFileMissing() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-seam-empty-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false),
                     "No snapshot file → nil, no crash")
    }

    /// Garbage contents in the injected directory return nil (the production `try?`
    /// swallows decode failures) rather than crashing the widget timeline refresh.
    func testReadSnapshotFromDirectoryReturnsNilForGarbage() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-seam-garbage-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
        try Data("{\"not\":\"a snapshot\"}".utf8).write(to: fileURL)

        XCTAssertNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false),
                     "Undecodable snapshot → nil, no crash")
    }

    func testReadSnapshotFromDirectoryRejectsSensitiveDataWhenExternalAccessLocked() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "widget-seam-locked-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let seeded = WidgetSnapshot(
            totalValue: 4242.42, totalGainUsd: 424.24, totalGainPct: 11.1,
            activeFunds: 2, actionableCount: 1, topFunds: [], updatedAt: Date()
        )
        let fileURL = dir.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
        try JSONEncoder().encode(seeded).write(to: fileURL)

        XCTAssertNil(
            WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: true),
            "A lock must hide even a previously written snapshot rather than returning stale values"
        )
        XCTAssertNotNil(WidgetSnapshotTransport.readSnapshot(from: dir, externalAccessIsLocked: false))
    }

    /// Decoding must reject malformed snapshot data without crashing — the actual
    /// `try?` in the production code makes this a tolerance test for any future
    /// schema/format drift.
    func testWidgetSnapshotDecodingRejectsGarbage() throws {
        let garbage = Data("{\"not\": \"a snapshot\"}".utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WidgetSnapshot.self, from: garbage))
    }

    func testWidgetSnapshotDecodingRejectsEmptyData() {
        let empty = Data()
        XCTAssertThrowsError(try JSONDecoder().decode(WidgetSnapshot.self, from: empty))
    }

    /// Verify the JSON contract used by the widget — a successful round-trip
    /// covering all fields (positive control for `readSnapshot` — if the
    /// decoder fails on this, the widget would always show a stale state).
    func testWidgetSnapshotDecoderContract() throws {
        let json = """
        {
          "totalValue": 1000.5,
          "totalGainUsd": 100.25,
          "totalGainPct": 11.0,
          "activeFunds": 3,
          "actionableCount": 1,
          "topFunds": [
            {
              "ticker": "BTC", "platform": "Coinbase",
              "value": 500, "gainPct": 12.5,
              "isDueForAction": true,
              "recommendedAction": "BUY",
              "recommendedAmount": 100
            }
          ],
          "updatedAt": 762048000
        }
        """
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        XCTAssertEqual(decoded.totalValue, 1000.5, accuracy: 0.001)
        XCTAssertEqual(decoded.activeFunds, 3)
        XCTAssertEqual(decoded.topFunds.count, 1)
        XCTAssertEqual(decoded.topFunds[0].ticker, "BTC")
        XCTAssertEqual(decoded.topFunds[0].recommendedAction, "BUY")
    }

    // MARK: - HistoricalDataLoader

    private static func makeFallbackFund(
        ticker: String,
        fallbackEnabled: Bool = true,
        fallbackTicker: String? = nil,
        entries: [FundEntry] = []
    ) -> FundData {
        var config = FundConfig(
            fund_type: .stock, status: .active,
            target_apy: 0.10, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.25, min_profit_usd: 100,
            manage_cash: true, margin_enabled: false, accumulate: true
        )
        config.fallback_enabled = fallbackEnabled
        config.fallback_ticker = fallbackTicker
        return FundData(platform: "robinhood", ticker: ticker, config: config, entries: entries)
    }

    private static func makeFallbackState(gainPct: Double = -0.10, cash: Double = 5000) -> FundState {
        let cost = 1000.0
        let value = cost * (1 + gainPct)
        return FundState(
            cashAvailableUsd: cash,
            expectedTargetUsd: 500,
            actualValueUsd: value,
            startInputUsd: cost,
            gainUsd: value - cost,
            gainPct: gainPct,
            targetDiffUsd: value - 500,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )
    }

    /// Reference uncached implementation matching the original `loadHistoricalData()` +
    /// `fallbackContext(for:state:)` behavior for parity and benchmark comparison.
    private static func loadHistoricalDataUncached() -> [String: HistoricalData] {
        let tickers = ["btc", "tqqq", "spxl", "vti", "brgnx", "gld", "slv", "qqq", "soxx", "soxl"]
        var result: [String: HistoricalData] = [:]
        for ticker in tickers {
            guard let url = Bundle.main.url(forResource: "\(ticker)-weekly", withExtension: "json"),
                  let hist = decodeJSONFile(url, as: HistoricalData.self) else {
                continue
            }
            result[ticker.uppercased()] = hist
        }
        return result
    }

    private static func uncachedFallbackContext(for fund: FundData, state: FundState) -> FallbackContext? {
        guard fund.config.fallbackEnabled else { return nil }
        let typed = fund.config.fallback_ticker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ticker = typed.isEmpty ? LeveragedPairs.suggestedUnderlying(for: fund.ticker) : typed
        guard let ticker, !ticker.isEmpty else { return nil }
        let history = loadHistoricalDataUncached()
        let underlying = history[ticker.uppercased()]?.prices.map(\.value) ?? []
        let bundledLeveraged = history[fund.ticker.uppercased()]?.prices.map(\.value) ?? []
        let entryPrices = fund.entries.compactMap(\.price).filter { $0 > 0 }
        let leveraged = bundledLeveraged.count >= 2 ? bundledLeveraged : (entryPrices.count >= 2 ? entryPrices : [])
        let costDrawdown = state.startInputUsd > 0 && state.gainPct < 0 ? -state.gainPct : 0
        return FallbackContext(
            routeTicker: ticker.uppercased(),
            leveragedPrices: leveraged,
            underlyingCloses: underlying,
            movingAverageBars: fallbackMovingAverageBars(days: fund.config.fallbackMADays, cadence: .weekly),
            costBasisDrawdown: costDrawdown
        )
    }

    func testHistoricalDataLoaderFallbackParityForLeveragedAndCustomFunds() throws {
        resetHistoricalDataCacheForTesting()
        defer { resetHistoricalDataCacheForTesting() }

        // Ensure bundled JSON resources are present in the test host so parity checks are meaningful.
        _ = try XCTUnwrap(Bundle.main.url(forResource: "tqqq-weekly", withExtension: "json"))

        let state = Self.makeFallbackState(gainPct: -0.15)
        let customEntries = [
            FundEntry(date: "2025-01-01", value: 1000, price: 100),
            FundEntry(date: "2025-01-08", value: 850, price: 85),
        ]
        let funds: [FundData] = [
            Self.makeFallbackFund(ticker: "TQQQ"),
            Self.makeFallbackFund(ticker: "SOXL"),
            Self.makeFallbackFund(ticker: "SPXL"),
            Self.makeFallbackFund(ticker: "TQQQ", fallbackTicker: " vti "),
            Self.makeFallbackFund(ticker: "UPRO", fallbackTicker: "vti", entries: customEntries),
            Self.makeFallbackFund(ticker: "CUSTOM3X", fallbackTicker: "CUSTOM1X", entries: customEntries),
        ]

        for fund in funds {
            let expectedCtx = try XCTUnwrap(Self.uncachedFallbackContext(for: fund, state: state))
            let actualCtx = try XCTUnwrap(fallbackContext(for: fund, state: state))

            XCTAssertEqual(actualCtx.routeTicker, expectedCtx.routeTicker, "routeTicker mismatch for \(fund.ticker)")
            XCTAssertEqual(actualCtx.leveragedPrices, expectedCtx.leveragedPrices, "leveragedPrices mismatch for \(fund.ticker)")
            XCTAssertEqual(actualCtx.underlyingCloses, expectedCtx.underlyingCloses, "underlyingCloses mismatch for \(fund.ticker)")
            XCTAssertEqual(actualCtx.movingAverageBars, expectedCtx.movingAverageBars, "movingAverageBars mismatch for \(fund.ticker)")
            XCTAssertEqual(actualCtx.costBasisDrawdown, expectedCtx.costBasisDrawdown, "costBasisDrawdown mismatch for \(fund.ticker)")

            let expectedRec = try XCTUnwrap(computeRecommendation(config: fund.config, state: state, fallback: expectedCtx))
            let actualRec = try XCTUnwrap(FundSummary.recommendation(for: fund, state: state))

            XCTAssertEqual(actualRec.action, expectedRec.action, "action mismatch for \(fund.ticker)")
            XCTAssertEqual(actualRec.amount, expectedRec.amount, accuracy: 0.0001, "amount mismatch for \(fund.ticker)")
            XCTAssertEqual(actualRec.routeTicker, expectedRec.routeTicker, "rec.routeTicker mismatch for \(fund.ticker)")
            XCTAssertEqual(actualRec.reasoning, expectedRec.reasoning, "reasoning mismatch for \(fund.ticker)")
        }
    }

    func testHistoricalDataLoaderDecodesOnlyRequestedTickersOnce() throws {
        resetHistoricalDataCacheForTesting()
        defer { resetHistoricalDataCacheForTesting() }

        let state = Self.makeFallbackState(gainPct: -0.10)
        let tqqq = Self.makeFallbackFund(ticker: "TQQQ")

        for _ in 0..<10 {
            let ctx = try XCTUnwrap(fallbackContext(for: tqqq, state: state))
            XCTAssertEqual(ctx.routeTicker, "QQQ")
            XCTAssertFalse(ctx.leveragedPrices.isEmpty)
            XCTAssertFalse(ctx.underlyingCloses.isEmpty)
        }

        // Only TQQQ and QQQ should be decoded, each exactly once — zero unrequested tickers.
        XCTAssertEqual(historicalDataDecodeCountsForTesting(), ["TQQQ": 1, "QQQ": 1])

        // SPXL defaults its underlying to SPY (unbundled): only SPXL should be decoded once.
        let spxl = Self.makeFallbackFund(ticker: "SPXL")
        for _ in 0..<5 {
            let ctx = try XCTUnwrap(fallbackContext(for: spxl, state: state))
            XCTAssertEqual(ctx.routeTicker, "SPY")
            XCTAssertFalse(ctx.leveragedPrices.isEmpty)
            XCTAssertTrue(ctx.underlyingCloses.isEmpty)
        }
        XCTAssertEqual(historicalDataDecodeCountsForTesting(), ["TQQQ": 1, "QQQ": 1, "SPXL": 1])

        // loadHistoricalData() reuses cached tickers and decodes the remaining bundled tickers once.
        let allFirst = loadHistoricalData()
        let allSecond = loadHistoricalData()
        XCTAssertEqual(allFirst.count, 10)
        XCTAssertEqual(allSecond.count, 10)
        let counts = historicalDataDecodeCountsForTesting()
        XCTAssertEqual(counts.count, 10)
        for (ticker, count) in counts {
            XCTAssertEqual(count, 1, "Expected \(ticker) to be decoded once, got \(count)")
        }
    }

    func testHistoricalDataLoaderReturnsNilGracefullyWhenResourceMissing() {
        resetHistoricalDataCacheForTesting()
        defer { resetHistoricalDataCacheForTesting() }

        // The test bundle does not include EscapeMint/Resources/*-weekly.json.
        let testBundle = Bundle(for: ServicesTests.self)
        XCTAssertNil(loadHistoricalData(for: "TQQQ", bundle: testBundle))
        XCTAssertTrue(loadHistoricalCloses(for: "TQQQ", bundle: testBundle).isEmpty)
        // Unknown ticker short-circuits without touching any bundle.
        XCTAssertNil(loadHistoricalData(for: "SPY"))
        XCTAssertTrue(loadHistoricalCloses(for: "SPY").isEmpty)
        XCTAssertTrue(historicalDataDecodeCountsForTesting().isEmpty)
    }

    func testHistoricalDataLoaderIsRaceFreeUnderConcurrentTasks() async throws {
        resetHistoricalDataCacheForTesting()
        defer { resetHistoricalDataCacheForTesting() }

        let expected = Self.loadHistoricalDataUncached()
        let expectedTqqqCount = try XCTUnwrap(expected["TQQQ"]?.prices.count)
        let expectedQqqCount = try XCTUnwrap(expected["QQQ"]?.prices.count)
        let expectedSoxlCount = try XCTUnwrap(expected["SOXL"]?.prices.count)
        let expectedSoxxCount = try XCTUnwrap(expected["SOXX"]?.prices.count)
        let expectedSpxlCount = try XCTUnwrap(expected["SPXL"]?.prices.count)

        let results = await withTaskGroup(of: (String, Int, Int).self, returning: [(String, Int, Int)].self) { group in
            for i in 0..<40 {
                group.addTask {
                    let state = Self.makeFallbackState(gainPct: -0.20)
                    switch i % 4 {
                    case 0:
                        let ctx = fallbackContext(for: Self.makeFallbackFund(ticker: "TQQQ"), state: state)
                        return ("TQQQ", ctx?.leveragedPrices.count ?? -1, ctx?.underlyingCloses.count ?? -1)
                    case 1:
                        let ctx = fallbackContext(for: Self.makeFallbackFund(ticker: "SOXL"), state: state)
                        return ("SOXL", ctx?.leveragedPrices.count ?? -1, ctx?.underlyingCloses.count ?? -1)
                    case 2:
                        let ctx = fallbackContext(for: Self.makeFallbackFund(ticker: "SPXL"), state: state)
                        return ("SPXL", ctx?.leveragedPrices.count ?? -1, ctx?.underlyingCloses.count ?? -1)
                    default:
                        let all = loadHistoricalData()
                        return ("ALL", all.count, all["TQQQ"]?.prices.count ?? -1)
                    }
                }
            }
            var collected: [(String, Int, Int)] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        XCTAssertEqual(results.count, 40)
        for (kind, firstCount, secondCount) in results {
            switch kind {
            case "TQQQ":
                XCTAssertEqual(firstCount, expectedTqqqCount)
                XCTAssertEqual(secondCount, expectedQqqCount)
            case "SOXL":
                XCTAssertEqual(firstCount, expectedSoxlCount)
                XCTAssertEqual(secondCount, expectedSoxxCount)
            case "SPXL":
                XCTAssertEqual(firstCount, expectedSpxlCount)
                XCTAssertEqual(secondCount, 0)
            case "ALL":
                XCTAssertEqual(firstCount, 10)
                XCTAssertEqual(secondCount, expectedTqqqCount)
            default:
                XCTFail("Unexpected task kind \(kind)")
            }
        }
    }

    func testHistoricalDataLoaderCachedRecommendationsAreFasterThanUncached() throws {
        resetHistoricalDataCacheForTesting()
        defer { resetHistoricalDataCacheForTesting() }

        let fund = Self.makeFallbackFund(ticker: "TQQQ")
        let state = Self.makeFallbackState(gainPct: -0.20)
        let iterations = 100
        let clock = ContinuousClock()

        var uncachedLast: Recommendation?
        let uncachedElapsed = clock.measure {
            for _ in 0..<iterations {
                let ctx = Self.uncachedFallbackContext(for: fund, state: state)
                uncachedLast = computeRecommendation(config: fund.config, state: state, fallback: ctx)
            }
        }

        resetHistoricalDataCacheForTesting()
        var cachedLast: Recommendation?
        let cachedElapsed = clock.measure {
            for _ in 0..<iterations {
                cachedLast = FundSummary.recommendation(for: fund, state: state)
            }
        }

        let uncachedRec = try XCTUnwrap(uncachedLast)
        let cachedRec = try XCTUnwrap(cachedLast)
        XCTAssertEqual(cachedRec.action, uncachedRec.action)
        XCTAssertEqual(cachedRec.amount, uncachedRec.amount, accuracy: 0.0001)
        XCTAssertEqual(cachedRec.routeTicker, uncachedRec.routeTicker)
        XCTAssertEqual(historicalDataDecodeCountsForTesting(), ["TQQQ": 1, "QQQ": 1])
        XCTAssertLessThan(
            cachedElapsed,
            uncachedElapsed,
            "Cached 100-call recommendation runtime (\(cachedElapsed)) should be faster than uncached (\(uncachedElapsed))"
        )
    }

    // MARK: - StoreSideEffects

    /// A slow notification reconciliation must not block Spotlight indexing or
    /// widget snapshot updates from starting after the debounce window.
    @MainActor
    func testStoreSideEffectsOnRecomputeLaunchesSpotlightAndWidgetConcurrentlyWithNotifications() async {
        actor Gate {
            private var startedContinuation: CheckedContinuation<Void, Never>?
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var hasStarted = false
            private var isReleased = false

            func enter() async {
                hasStarted = true
                startedContinuation?.resume()
                startedContinuation = nil
                if !isReleased {
                    await withCheckedContinuation { releaseContinuation = $0 }
                }
            }

            func waitUntilStarted() async {
                guard !hasStarted else { return }
                await withCheckedContinuation { startedContinuation = $0 }
            }

            func release() {
                isReleased = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        let notificationGate = Gate()
        let spotlightGate = Gate()
        let notificationsFinished = OSAllocatedUnfairLock(initialState: false)
        let spotlightFinished = OSAllocatedUnfairLock(initialState: false)
        var widgetUpdateCount = 0
        var widgetReceivedLocked: Bool?

        let sideEffects = StoreSideEffects(
            debounceDuration: .milliseconds(10),
            precomputeCharts: { _, _ in },
            isLockedProvider: { true },
            reconcileNotifications: { _ in
                await notificationGate.enter()
                notificationsFinished.withLock { $0 = true }
            },
            reconcileSpotlight: { _, _ in
                spotlightFinished.withLock { $0 = true }
                await spotlightGate.release()
                await spotlightGate.enter()
            },
            updateWidgetSnapshot: { isLocked in
                widgetUpdateCount += 1
                widgetReceivedLocked = isLocked
            }
        )

        let fund = FundData(
            platform: "coinbase",
            ticker: "BTC",
            config: FundConfig(fund_type: .crypto, status: .active, interval_days: 7),
            entries: [FundEntry(date: "2026-01-01", value: 1000)]
        )
        sideEffects.onRecompute(
            FundDataStore.RecomputeContext(funds: [fund], actionableFunds: [], fundVersions: [fund.id: 1])
        )

        await notificationGate.waitUntilStarted()
        await spotlightGate.waitUntilStarted()

        XCTAssertTrue(spotlightFinished.withLock { $0 },
                      "Spotlight reconciliation must start and run without waiting for notification IPC")
        XCTAssertEqual(widgetUpdateCount, 1,
                       "Widget snapshot update must run without waiting for notification IPC")
        XCTAssertEqual(widgetReceivedLocked, true)
        XCTAssertFalse(notificationsFinished.withLock { $0 },
                       "Notification reconciliation should still be suspended while Spotlight and widget already ran")

        await notificationGate.release()
        await sideEffects.waitForPendingSideEffects()
        XCTAssertTrue(notificationsFinished.withLock { $0 })
    }

    /// Rapid recomputes cancel the in-flight debounce task so side effects run only once
    /// with the latest recompute snapshot.
    @MainActor
    func testStoreSideEffectsOnRecomputeCancelsStaleDebouncedWork() async {
        let notificationCount = OSAllocatedUnfairLock(initialState: 0)
        let spotlightFunds = OSAllocatedUnfairLock(initialState: [[String]]())
        var widgetCount = 0

        let sideEffects = StoreSideEffects(
            debounceDuration: .milliseconds(50),
            precomputeCharts: { _, _ in },
            isLockedProvider: { false },
            reconcileNotifications: { _ in
                notificationCount.withLock { $0 += 1 }
            },
            reconcileSpotlight: { funds, _ in
                let ids = funds.map(\.id)
                spotlightFunds.withLock { $0.append(ids) }
            },
            updateWidgetSnapshot: { _ in
                widgetCount += 1
            }
        )

        let fund1 = FundData(platform: "coinbase", ticker: "BTC", config: FundConfig(fund_type: .crypto), entries: [])
        let fund2 = FundData(platform: "coinbase", ticker: "ETH", config: FundConfig(fund_type: .crypto), entries: [])

        sideEffects.onRecompute(FundDataStore.RecomputeContext(funds: [fund1], actionableFunds: [], fundVersions: [:]))
        sideEffects.onRecompute(FundDataStore.RecomputeContext(funds: [fund1, fund2], actionableFunds: [], fundVersions: [:]))

        await sideEffects.waitForPendingSideEffects()

        XCTAssertEqual(notificationCount.withLock { $0 }, 1)
        XCTAssertEqual(spotlightFunds.withLock { $0 }, [["coinbase-BTC", "coinbase-ETH"]])
        XCTAssertEqual(widgetCount, 1)
    }
}

#if os(macOS)
@MainActor
private final class WindowActivationTestWindow: NSWindow {
    var stubVisible = false
    var stubMiniaturized = false

    override var isVisible: Bool { stubVisible }
    override var isMiniaturized: Bool { stubMiniaturized }

    convenience init(isVisible: Bool = false, isMiniaturized: Bool = false) {
        self.init(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 150),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: true
        )
        self.stubVisible = isVisible
        self.stubMiniaturized = isMiniaturized
        self.isReleasedWhenClosed = false
    }
}
#endif

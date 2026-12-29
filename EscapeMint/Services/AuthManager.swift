import Foundation
import LocalAuthentication
import os

/// A single LocalAuthentication prompt. This small seam lets AuthManager retain
/// and invalidate the exact context currently presenting system UI, while tests
/// can deterministically complete an authentication after a lock transition.
@MainActor
protocol AuthenticationContext: AnyObject {
    var biometryType: LABiometryType { get }
    func canEvaluateBiometrics() -> Bool
    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws
    func invalidate()
}

@MainActor
protocol AuthenticationContextFactory {
    func makeContext() -> any AuthenticationContext
}

@MainActor
private final class SystemAuthenticationContext: AuthenticationContext {
    private let context = LAContext()

    var biometryType: LABiometryType { context.biometryType }

    func canEvaluateBiometrics() -> Bool {
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws {
        try await context.evaluatePolicy(policy, localizedReason: localizedReason)
    }

    func invalidate() {
        context.invalidate()
    }

    func hideSystemFallback() {
        context.localizedFallbackTitle = ""
    }
}

@MainActor
private struct SystemAuthenticationContextFactory: AuthenticationContextFactory {
    func makeContext() -> any AuthenticationContext {
        SystemAuthenticationContext()
    }
}

@MainActor @Observable
final class AuthManager {
    static let shared = AuthManager()

    private(set) var isEnabled: Bool
    private(set) var isUnlocked = false
    private(set) var isEvaluating = false
    private(set) var biometryType: LABiometryType = .none
    private(set) var biometryAvailable = false
    private var authTask: Task<Void, Never>?
    private var notificationRescheduleTask: Task<Void, Never>?
    private var activeContext: (any AuthenticationContext)?
    /// Incremented for every cancellation/lock. An evaluation can still finish
    /// after `Task.cancel()`; this token prevents that late success from
    /// changing lock state.
    private var authenticationGeneration = 0
    private let contextFactory: any AuthenticationContextFactory
    private let readEnabledOverride: (() throws -> Bool?)?
    private let persistEnabledOverride: ((Bool) throws -> Void)?
    private let externalAccessChangedOverride: ((Bool) -> Void)?
    private let legacyDefaults: UserDefaults
    #if os(macOS)
    private let dockBadgeUpdateOverride: ((Int, Bool) -> Void)?
    private let actionableCountProvider: (() -> Int?)?
    #endif
    private var pendingKeychainRecheck = false
    private(set) var settingError: String?
    private(set) var authError: String?

    private enum StoredLockState {
        case enabled
        case disabled
        case unreadable
    }

    private static let logger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "AuthManager")

    // Keychain coordinates for the biometric-lock-enabled flag.
    // Storing this in the Keychain (kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    // prevents the setting from being bypassed by editing UserDefaults via a
    // filesystem tool or iCloud backup restore.
    private static let keychainService = "net.shadowpuppet.EscapeMint"
    private static let keychainAccount = "biometric-auth-enabled"

    /// Reads the enabled flag from Keychain. On first access, migrates the
    /// legacy UserDefaults value if present, then removes it.
    ///
    /// Error posture: if Keychain returns an actual error (e.g.
    /// `errSecInteractionNotAllowed` while the device is locked), we fail
    /// closed (`.unreadable` -> treated as enabled) rather than falling back
    /// to `UserDefaults`.
    private static func readStoredLockState(
        readEnabled: (() throws -> Bool?)?,
        writeEnabled: ((Bool) throws -> Void)?,
        defaults: UserDefaults
    ) -> StoredLockState {
        do {
            let stored: Bool?
            if let readEnabled {
                stored = try readEnabled()
            } else {
                stored = try KeychainHelper.readBool(
                    service: Self.keychainService,
                    account: Self.keychainAccount
                )
            }
            if let stored {
                return stored ? .enabled : .disabled
            }
            // No Keychain entry yet — perform one-time migration from UserDefaults.
            let legacy = defaults.bool(forKey: AppStorageKeys.biometricAuth)
            if let writeEnabled {
                try writeEnabled(legacy)
            } else {
                try KeychainHelper.writeBool(
                    service: Self.keychainService,
                    account: Self.keychainAccount,
                    value: legacy
                )
            }
            defaults.removeObject(forKey: AppStorageKeys.biometricAuth)
            return legacy ? .enabled : .disabled
        } catch {
            // Keychain read/write error: fail closed so biometric lock and
            // external portfolio protection stay enforced until Keychain
            // confirms the lock is disabled.
            Self.logger.error("Keychain read error — failing closed: \(error.localizedDescription)")
            return .unreadable
        }
    }

    var biometryName: String {
        switch biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        case .none: return "Biometric Auth"
        @unknown default: return "Biometric Auth"
        }
    }

    var unlockButtonTitle: String {
        guard biometryAvailable, biometryType != .none else {
            return "Unlock with Passcode"
        }
        return "Unlock with \(biometryName)"
    }

    private init() {
        self.contextFactory = SystemAuthenticationContextFactory()
        self.readEnabledOverride = nil
        self.persistEnabledOverride = nil
        self.externalAccessChangedOverride = nil
        self.legacyDefaults = .standard
        #if os(macOS)
        self.dockBadgeUpdateOverride = nil
        self.actionableCountProvider = nil
        #endif
        let state = Self.readStoredLockState(readEnabled: nil, writeEnabled: nil, defaults: .standard)
        let enabled = state != .disabled
        self.isEnabled = enabled
        self.pendingKeychainRecheck = (state == .unreadable)
        refreshBiometry()
        // Remove entries from earlier versions even if loading the portfolio fails.
        if enabled {
            SpotlightIndexer.shared.deindexAll()
            DCANotificationManager.shared.clearDeliveredNotifications()
            #if os(macOS)
            clearDockBadge()
            #endif
            notificationRescheduleTask = Task {
                await DCANotificationManager.shared.rescheduleAll(locked: true)
            }
        } else {
            isUnlocked = true
        }
        syncExternalPortfolioAccess(locked: enabled)
    }

    private struct DockBadgeHooks {
        #if os(macOS)
        let update: ((Int, Bool) -> Void)?
        let actionableCount: (() -> Int?)?

        init(
            update: ((Int, Bool) -> Void)? = nil,
            actionableCount: (() -> Int?)? = nil
        ) {
            self.update = update
            self.actionableCount = actionableCount
        }
        #endif

        static var none: Self { Self() }
    }

    private init(
        configuredIsEnabled isEnabled: Bool,
        contextFactory: any AuthenticationContextFactory,
        persistEnabled: ((Bool) throws -> Void)?,
        externalAccessChanged: ((Bool) -> Void)?,
        dockBadgeHooks: DockBadgeHooks
    ) {
        self.contextFactory = contextFactory
        self.isEnabled = isEnabled
        self.readEnabledOverride = nil
        self.persistEnabledOverride = persistEnabled
        self.externalAccessChangedOverride = externalAccessChanged
        self.legacyDefaults = .standard
        #if os(macOS)
        self.dockBadgeUpdateOverride = dockBadgeHooks.update
        self.actionableCountProvider = dockBadgeHooks.actionableCount
        #else
        _ = dockBadgeHooks
        #endif
        self.isUnlocked = !isEnabled
        refreshBiometry()
    }

    private init(
        configuredReadEnabled readEnabled: @escaping () throws -> Bool?,
        contextFactory: any AuthenticationContextFactory,
        persistEnabled: @escaping (Bool) throws -> Void,
        externalAccessChanged: ((Bool) -> Void)?,
        defaults: UserDefaults,
        dockBadgeHooks: DockBadgeHooks
    ) {
        self.contextFactory = contextFactory
        self.readEnabledOverride = readEnabled
        self.persistEnabledOverride = persistEnabled
        self.externalAccessChangedOverride = externalAccessChanged
        self.legacyDefaults = defaults
        #if os(macOS)
        self.dockBadgeUpdateOverride = dockBadgeHooks.update
        self.actionableCountProvider = dockBadgeHooks.actionableCount
        #else
        _ = dockBadgeHooks
        #endif
        let state = Self.readStoredLockState(
            readEnabled: readEnabled,
            writeEnabled: persistEnabled,
            defaults: defaults
        )
        let enabled = state != .disabled
        self.isEnabled = enabled
        self.pendingKeychainRecheck = (state == .unreadable)
        self.isUnlocked = !enabled
        refreshBiometry()
        syncExternalPortfolioAccess(locked: enabled)
        #if os(macOS)
        if enabled, dockBadgeUpdateOverride != nil {
            clearDockBadge()
        }
        #endif
    }

    /// Test-only initializer. The injected context factory avoids a real
    /// LocalAuthentication prompt and makes cancellation races reproducible.
    convenience init(
        isEnabled: Bool,
        contextFactory: any AuthenticationContextFactory,
        persistEnabled: ((Bool) throws -> Void)? = { _ in },
        externalAccessChanged: ((Bool) -> Void)? = { _ in }
    ) {
        self.init(
            configuredIsEnabled: isEnabled,
            contextFactory: contextFactory,
            persistEnabled: persistEnabled,
            externalAccessChanged: externalAccessChanged,
            dockBadgeHooks: .none
        )
    }

    /// Test-only initializer exercising initial Keychain load, UserDefaults
    /// migration, fail-closed startup, and deferred reconciliation through
    /// injectable seams without touching the real Keychain or `UserDefaults.standard`.
    convenience init(
        readEnabled: @escaping () throws -> Bool?,
        contextFactory: any AuthenticationContextFactory,
        persistEnabled: @escaping (Bool) throws -> Void = { _ in },
        externalAccessChanged: ((Bool) -> Void)? = { _ in },
        defaults: UserDefaults = .standard
    ) {
        self.init(
            configuredReadEnabled: readEnabled,
            contextFactory: contextFactory,
            persistEnabled: persistEnabled,
            externalAccessChanged: externalAccessChanged,
            defaults: defaults,
            dockBadgeHooks: .none
        )
    }

    #if os(macOS)
    /// macOS test-only initializer with injectable Dock badge sink and actionable-count provider.
    convenience init(
        isEnabled: Bool,
        contextFactory: any AuthenticationContextFactory,
        persistEnabled: ((Bool) throws -> Void)? = { _ in },
        externalAccessChanged: ((Bool) -> Void)? = { _ in },
        dockBadgeUpdate: @escaping (Int, Bool) -> Void,
        actionableCount: @escaping () -> Int? = { 0 }
    ) {
        self.init(
            configuredIsEnabled: isEnabled,
            contextFactory: contextFactory,
            persistEnabled: persistEnabled,
            externalAccessChanged: externalAccessChanged,
            dockBadgeHooks: DockBadgeHooks(
                update: dockBadgeUpdate,
                actionableCount: actionableCount
            )
        )
    }

    /// macOS test-only initializer exercising Keychain startup and deferred reconciliation
    /// with an injectable Dock badge sink and actionable-count provider.
    convenience init(
        readEnabled: @escaping () throws -> Bool?,
        contextFactory: any AuthenticationContextFactory,
        persistEnabled: @escaping (Bool) throws -> Void = { _ in },
        externalAccessChanged: ((Bool) -> Void)? = { _ in },
        defaults: UserDefaults = .standard,
        dockBadgeUpdate: @escaping (Int, Bool) -> Void,
        actionableCount: @escaping () -> Int? = { 0 }
    ) {
        self.init(
            configuredReadEnabled: readEnabled,
            contextFactory: contextFactory,
            persistEnabled: persistEnabled,
            externalAccessChanged: externalAccessChanged,
            defaults: defaults,
            dockBadgeHooks: DockBadgeHooks(
                update: dockBadgeUpdate,
                actionableCount: actionableCount
            )
        )
    }
    #endif

    /// Re-reads Keychain if an earlier check failed closed because Keychain was
    /// unreadable (e.g. during locked-device app prewarming). Unlocks
    /// automatically only if Keychain now confirms the lock is disabled.
    func reconcileDeferredLockState() {
        guard pendingKeychainRecheck else { return }
        switch Self.readStoredLockState(
            readEnabled: readEnabledOverride,
            writeEnabled: persistEnabledOverride,
            defaults: legacyDefaults
        ) {
        case .unreadable:
            return
        case .enabled:
            pendingKeychainRecheck = false
            isEnabled = true
        case .disabled:
            pendingKeychainRecheck = false
            isEnabled = false
            cancelAuthenticationAttempt()
            authError = nil
            isUnlocked = true
            syncExternalPortfolioAccess(locked: false)
            #if os(macOS)
            restoreDockBadgeIfLoaded()
            #endif
            if externalAccessChangedOverride == nil {
                if FundDataStore.shared.isLoaded {
                    let funds = FundDataStore.shared.funds
                    Task {
                        await SpotlightIndexer.shared.reconcileAsync(funds: funds, locked: false)
                    }
                }
                notificationRescheduleTask?.cancel()
                notificationRescheduleTask = Task {
                    guard !Task.isCancelled else { return }
                    await DCANotificationManager.shared.rescheduleAll(locked: false)
                }
                #if os(iOS)
                WidgetDataProvider.shared.updateSnapshot(externalAccessIsLocked: false)
                #endif
            }
        }
    }

    func authenticate() {
        reconcileDeferredLockState()
        guard isEnabled, !isUnlocked, !isEvaluating else { return }

        authError = nil
        isEvaluating = true
        let generation = authenticationGeneration
        authTask = Task {
            defer { finishAuthenticationAttempt(generation: generation) }
            await evaluateAuthentication(generation: generation)
        }
    }

    func lock() {
        guard isEnabled else { return }
        cancelAuthenticationAttempt()
        authError = nil
        isUnlocked = false
        syncExternalPortfolioAccess(locked: true)
        #if os(macOS)
        clearDockBadge()
        #endif
    }

    /// Locks only when currently unlocked, avoiding cancellation of an active
    /// authentication prompt (for example, macOS resigning active while the
    /// system Touch ID modal is presented).
    func lockIfUnlocked() {
        guard isEnabled, isUnlocked else { return }
        lock()
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        if !enabled && isEnabled && !isUnlocked {
            settingError = "Unlock EscapeMint before turning off authentication."
            return false
        }
        cancelAuthenticationAttempt()
        guard persistEnabledSetting(enabled) else { return false }
        pendingKeychainRecheck = false
        isUnlocked = enabled ? isUnlocked : true
        if !enabled {
            authError = nil
        }
        syncExternalPortfolioAccess(locked: enabled)
        #if os(macOS)
        if enabled {
            clearDockBadge()
        } else {
            restoreDockBadgeIfLoaded()
        }
        #endif
        if externalAccessChangedOverride == nil {
            // Spotlight is system-wide on both platforms: wipe it immediately as soon
            // as the lock turns on, and restore it off MainActor when the lock turns off.
            if enabled {
                SpotlightIndexer.shared.deindexAll()
                DCANotificationManager.shared.clearDeliveredNotifications()
            } else {
                let funds = FundDataStore.shared.funds
                Task {
                    await SpotlightIndexer.shared.reconcileAsync(funds: funds, locked: false)
                }
            }
            notificationRescheduleTask?.cancel()
            notificationRescheduleTask = Task {
                guard !Task.isCancelled else { return }
                await DCANotificationManager.shared.rescheduleAll(locked: enabled)
            }
            #if os(iOS)
            if !enabled {
                WidgetDataProvider.shared.updateSnapshot(externalAccessIsLocked: false)
            }
            #endif
        }
        return true
    }

    /// Permission changes commit to the authoritative store before any unlock or
    /// sharing side effect. A failed write must never grant access via defaults.
    private func persistEnabledSetting(_ enabled: Bool) -> Bool {
        do {
            if let persistEnabledOverride {
                try persistEnabledOverride(enabled)
            } else {
                try KeychainHelper.writeBool(
                    service: Self.keychainService,
                    account: Self.keychainAccount,
                    value: enabled
                )
            }
            isEnabled = enabled
            settingError = nil
            return true
        } catch {
            Self.logger.error("Keychain write error: \(error.localizedDescription)")
            settingError = "Couldn't update biometric authentication. Your security setting has not changed."
            return false
        }
    }

    private func evaluateAuthentication(generation: Int) async {
        // `lock()` can run after the unstructured Task is created but before it
        // starts. Do not present a new system prompt for that already-revoked
        // attempt.
        guard generation == authenticationGeneration,
              isEnabled,
              !Task.isCancelled else { return }

        // Skip biometrics if hardware isn't available — go straight to passcode.
        let biometricContext = contextFactory.makeContext()
        activeContext = biometricContext
        biometryType = biometricContext.biometryType
        biometryAvailable = biometricContext.canEvaluateBiometrics()

        if biometryAvailable {
            if let systemContext = biometricContext as? SystemAuthenticationContext {
                // We handle passcode fallback ourselves rather than showing the
                // system's fallback button.
                systemContext.hideSystemFallback()
            }

            do {
                try await biometricContext.evaluatePolicy(
                    .deviceOwnerAuthenticationWithBiometrics,
                    localizedReason: "Unlock EscapeMint to view your portfolio"
                )
                unlockIfCurrent(generation: generation)
                return
            } catch let error as LAError where error.code == .biometryLockout || error.code == .biometryNotAvailable || error.code == .userFallback {
                // Fall through to passcode.
            } catch {
                Self.logger.info("Auth cancelled: \(error.localizedDescription)")
                recordAuthFailure(error, generation: generation)
                return
            }
        }

        // A fallback error can arrive after lock invalidates the biometric
        // context. Recheck revocation before presenting another system prompt.
        guard generation == authenticationGeneration,
              isEnabled,
              !Task.isCancelled else { return }

        let passcodeContext = contextFactory.makeContext()
        activeContext = passcodeContext
        do {
            try await passcodeContext.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock EscapeMint with your passcode"
            )
            unlockIfCurrent(generation: generation)
        } catch {
            Self.logger.info("Auth failed: \(error.localizedDescription)")
            recordAuthFailure(error, generation: generation)
        }
    }

    private func recordAuthFailure(_ error: Error, generation: Int) {
        guard generation == authenticationGeneration,
              isEnabled,
              !Task.isCancelled else { return }
        if let laError = error as? LAError {
            switch laError.code {
            case .userCancel, .systemCancel:
                authError = "Authentication was cancelled. Try again to unlock."
            case .passcodeNotSet:
                authError = "Set a device passcode in Settings to unlock EscapeMint."
            default:
                authError = "Authentication failed. Try again to unlock."
            }
        } else {
            authError = "Authentication failed. Try again to unlock."
        }
    }

    private func unlockIfCurrent(generation: Int) {
        guard generation == authenticationGeneration,
              isEnabled,
              !Task.isCancelled else { return }
        authError = nil
        settingError = nil
        isUnlocked = true
        // A widget or App Intent cannot verify this in-app authentication event.
        // Keep the cross-process snapshot redacted for the full lifetime of an
        // enabled biometric lock; disabling the lock restores its normal data
        // sharing behavior.
    }

    private func cancelAuthenticationAttempt() {
        authenticationGeneration &+= 1
        activeContext?.invalidate()
        activeContext = nil
        authTask?.cancel()
        authTask = nil
        isEvaluating = false
    }

    private func finishAuthenticationAttempt(generation: Int) {
        // A newer lock/auth attempt owns the state now. In particular, do not
        // clear its spinner after a cancelled context returns late.
        guard generation == authenticationGeneration else { return }
        activeContext = nil
        authTask = nil
        isEvaluating = false
        refreshBiometry()
    }

    private func syncExternalPortfolioAccess(locked: Bool) {
        if let externalAccessChangedOverride {
            externalAccessChangedOverride(locked)
            return
        }
        // The App Group snapshot is an iOS widget transport. Avoid touching the
        // group container on macOS, where it has no consumer and can trigger a
        // cross-app-data TCC prompt.
        #if os(iOS)
        WidgetDataProvider.shared.setExternalPortfolioAccessLocked(locked)
        // Initialization updates permission without publishing an unloaded store.
        // The post-recompute observer publishes once loading finishes.
        #endif
    }

    #if os(macOS)
    private func clearDockBadge() {
        if let dockBadgeUpdateOverride {
            dockBadgeUpdateOverride(0, true)
            return
        }
        guard externalAccessChangedOverride == nil else { return }
        StoreDockBadge.update(actionableCount: 0, locked: true)
    }

    private func restoreDockBadgeIfLoaded() {
        if let dockBadgeUpdateOverride {
            if let provider = actionableCountProvider, let count = provider() {
                dockBadgeUpdateOverride(count, false)
            }
            return
        }
        guard externalAccessChangedOverride == nil, FundDataStore.shared.isLoaded else { return }
        DismissedAlertsStore.shared.refresh()
        StoreDockBadge.update(
            actionableFunds: FundDataStore.shared.actionableFunds,
            locked: false
        )
    }
    #endif

    func refreshBiometry() {
        let context = contextFactory.makeContext()
        biometryAvailable = context.canEvaluateBiometrics()
        biometryType = context.biometryType
    }
}

import XCTest
import UserNotifications
@testable import EscapeMint

/// In-memory fake notification center injected via the `NotificationScheduling` seam.
/// Records every call so tests can assert what `DCANotificationManager` scheduled and
/// drive the permission grant/denial branches without touching the real system center
/// (which can't be authorized or inspected from a unit test).
final class FakeNotificationCenter: NotificationScheduling, @unchecked Sendable {
    private let lock = NSLock()

    private var _authorizationGrant: Bool? = true
    private var _authorizationStatusValue: UNAuthorizationStatus = .authorized
    private var _requestAuthorizationCallCount = 0
    private var _pendingIdentifiersCallCount = 0
    private var _addError: (any Error)?
    private var _addDelay: Duration?
    private var _onAdd: (@Sendable (String) async throws -> Void)?

    private var _addedRequests: [UNNotificationRequest] = []
    private var _addCallCount = 0
    private var _currentInFlightAdds = 0
    private var _peakInFlightAdds = 0
    private var _removeAllCallCount = 0
    private var _removeAllDeliveredCallCount = 0
    private var _removedIdentifiers: [[String]] = []

    /// What `requestAuthorization` returns. `nil` makes it throw (the catch path).
    var authorizationGrant: Bool? {
        get { lock.withLock { _authorizationGrant } }
        set { lock.withLock { _authorizationGrant = newValue } }
    }
    var authorizationStatusValue: UNAuthorizationStatus {
        get { lock.withLock { _authorizationStatusValue } }
        set { lock.withLock { _authorizationStatusValue = newValue } }
    }
    var requestAuthorizationCallCount: Int {
        lock.withLock { _requestAuthorizationCallCount }
    }
    var pendingIdentifiersCallCount: Int {
        lock.withLock { _pendingIdentifiersCallCount }
    }
    /// Optional error to make `add(_:)` throw, exercising the per-request failure path.
    var addError: (any Error)? {
        get { lock.withLock { _addError } }
        set { lock.withLock { _addError = newValue } }
    }
    /// Optional artificial delay in `add(_:)` to exercise bounded concurrency.
    var addDelay: Duration? {
        get { lock.withLock { _addDelay } }
        set { lock.withLock { _addDelay = newValue } }
    }
    /// Optional async hook invoked on each `add(_:)` call with the request identifier.
    var onAdd: (@Sendable (String) async throws -> Void)? {
        get { lock.withLock { _onAdd } }
        set { lock.withLock { _onAdd = newValue } }
    }

    var addedRequests: [UNNotificationRequest] {
        lock.withLock { _addedRequests }
    }
    var addCallCount: Int {
        lock.withLock { _addCallCount }
    }
    var peakInFlightAdds: Int {
        lock.withLock { _peakInFlightAdds }
    }
    var removeAllCallCount: Int {
        lock.withLock { _removeAllCallCount }
    }
    var removeAllDeliveredCallCount: Int {
        lock.withLock { _removeAllDeliveredCallCount }
    }
    var removedIdentifiers: [[String]] {
        lock.withLock { _removedIdentifiers }
    }

    struct AuthError: Error {}

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        let grant = lock.withLock {
            _requestAuthorizationCallCount += 1
            return _authorizationGrant
        }
        guard let grant else { throw AuthError() }
        return grant
    }

    func currentAuthorizationStatus() async -> UNAuthorizationStatus {
        lock.withLock { _authorizationStatusValue }
    }

    func pendingNotificationRequestIdentifiers() async -> [String] {
        lock.withLock {
            _pendingIdentifiersCallCount += 1
            return _addedRequests.map(\.identifier)
        }
    }

    func add(_ request: UNNotificationRequest) async throws {
        let (delay, hook, error) = lock.withLock {
            _addCallCount += 1
            _currentInFlightAdds += 1
            if _currentInFlightAdds > _peakInFlightAdds {
                _peakInFlightAdds = _currentInFlightAdds
            }
            return (_addDelay, _onAdd, _addError)
        }
        defer {
            lock.withLock {
                _currentInFlightAdds -= 1
            }
        }

        if let delay {
            try await Task.sleep(for: delay)
        }
        if let hook {
            try await hook(request.identifier)
        }
        if let error {
            throw error
        }
        lock.withLock {
            _addedRequests.removeAll { $0.identifier == request.identifier }
            _addedRequests.append(request)
        }
    }

    func removeAllPendingNotificationRequests() {
        lock.withLock {
            _removeAllCallCount += 1
            _addedRequests.removeAll()
        }
    }

    func removeAllDeliveredNotifications() {
        lock.withLock {
            _removeAllDeliveredCallCount += 1
        }
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        lock.withLock {
            _removedIdentifiers.append(identifiers)
            let toRemove = Set(identifiers)
            _addedRequests.removeAll { toRemove.contains($0.identifier) }
        }
    }
}

@MainActor
final class DCANotificationSchedulingTests: XCTestCase {

    private func fund(
        platform: String,
        ticker: String,
        type: FundType,
        intervalDays: Int?,
        status: FundStatus = .active,
        lastEntryDate: String? = nil
    ) -> FundData {
        let entries: [FundEntry] = lastEntryDate.map { [FundEntry(date: $0, value: 1000)] } ?? []
        return FundData(
            platform: platform, ticker: ticker,
            config: FundConfig(fund_type: type, status: status, interval_days: intervalDays),
            entries: entries
        )
    }

    // MARK: - Permission paths

    /// Permission granted → manager enables, authorizes, persists the flag, and schedules.
    func testSetEnabledGrantedAuthorizesAndSchedules() async {
        let center = FakeNotificationCenter()
        center.authorizationGrant = true
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let defaults = makeScratchDefaults()
        let manager = DCANotificationManager(center: center, isEnabled: false,
                                             fundsProvider: { [btc] }, defaults: defaults)

        await manager.setEnabled(true)

        XCTAssertTrue(manager.isEnabled, "Granted permission enables reminders")
        XCTAssertTrue(manager.isAuthorized)
        XCTAssertNil(manager.permissionDeniedMessage, "No denial toast on grant")
        XCTAssertEqual(center.requestAuthorizationCallCount, 1)
        // rescheduleAll ran: one crypto fund with a valid interval → one scheduled request.
        XCTAssertEqual(center.addedRequests.count, 1)
        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC"])
        XCTAssertTrue(defaults.bool(forKey: AppStorageKeys.dcaNotifications),
                      "Enabled flag is persisted")
    }

    /// Permission denied → manager stays disabled, sets the toast message, persists false,
    /// and schedules nothing (the bug the `permissionDeniedMessage` seam guards against).
    func testSetEnabledDeniedSetsToastAndSchedulesNothing() async {
        let center = FakeNotificationCenter()
        center.authorizationGrant = false
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let defaults = makeScratchDefaults()
        let manager = DCANotificationManager(center: center, isEnabled: false,
                                             fundsProvider: { [btc] }, defaults: defaults)

        await manager.setEnabled(true)

        XCTAssertFalse(manager.isEnabled, "Denied permission must not enable reminders")
        XCTAssertFalse(manager.isAuthorized)
        XCTAssertNotNil(manager.permissionDeniedMessage, "Denial must surface a toast message")
        XCTAssertEqual(center.requestAuthorizationCallCount, 1)
        XCTAssertTrue(center.addedRequests.isEmpty, "Nothing scheduled when permission denied")
        XCTAssertFalse(defaults.bool(forKey: AppStorageKeys.dcaNotifications),
                       "Disabled flag is persisted on denial")
    }

    func testPlatformSpecificNotificationSettingsCopy() {
        XCTAssertEqual(DCANotificationManager.settingsAppName(isMacOS: true), "System Settings")
        XCTAssertEqual(DCANotificationManager.settingsAppName(isMacOS: false), "Settings")

        XCTAssertEqual(
            DCANotificationManager.permissionFailureMessage(status: .denied, isMacOS: true),
            "Enable notifications in System Settings to use DCA reminders."
        )
        XCTAssertEqual(
            DCANotificationManager.permissionFailureMessage(status: .denied, isMacOS: false),
            "Enable notifications in Settings to use DCA reminders."
        )
        XCTAssertEqual(
            DCANotificationManager.permissionDeniedInlineMessage(isMacOS: true),
            "Notifications are turned off in System Settings. Enable them to receive DCA reminders."
        )
        XCTAssertEqual(
            DCANotificationManager.permissionDeniedInlineMessage(isMacOS: false),
            "Notifications are turned off in Settings. Enable them to receive DCA reminders."
        )
        XCTAssertEqual(DCANotificationManager.openSettingsButtonTitle(isMacOS: true), "Open System Settings")
        XCTAssertEqual(DCANotificationManager.openSettingsButtonTitle(isMacOS: false), "Open Settings")

        let nonDeniedMac = DCANotificationManager.permissionFailureMessage(status: .notDetermined, isMacOS: true)
        let nonDeniedIOS = DCANotificationManager.permissionFailureMessage(status: .notDetermined, isMacOS: false)
        XCTAssertEqual(nonDeniedMac, nonDeniedIOS)
        XCTAssertFalse(nonDeniedMac.contains("System Settings"))
        XCTAssertFalse(nonDeniedMac.isEmpty)
    }

    func testSetEnabledThrowingPreservesNonDeniedErrorAndRoutesToBanner() async {
        let center = FakeNotificationCenter()
        center.authorizationGrant = nil // throws
        center.authorizationStatusValue = .notDetermined
        let defaults = makeScratchDefaults()
        let manager = DCANotificationManager(center: center, isEnabled: false, defaults: defaults)

        await manager.setEnabled(true)

        XCTAssertFalse(manager.isEnabled)
        XCTAssertFalse(manager.isAuthorized)
        XCTAssertEqual(manager.authorizationStatus, .notDetermined)
        XCTAssertFalse(manager.isPermissionDenied)
        XCTAssertEqual(
            manager.permissionDeniedMessage,
            DCANotificationManager.permissionFailureMessage(status: .notDetermined)
        )
        XCTAssertTrue(
            SettingsView.shouldPresentNotificationFailureBanner(
                message: manager.permissionDeniedMessage,
                isPermissionDenied: manager.isPermissionDenied
            )
        )
    }

    func testSetEnabledReturningFalseWithNotDeterminedStatusRoutesToBanner() async {
        let center = FakeNotificationCenter()
        center.authorizationGrant = false
        center.authorizationStatusValue = .notDetermined
        let defaults = makeScratchDefaults()
        let manager = DCANotificationManager(center: center, isEnabled: false, defaults: defaults)

        await manager.setEnabled(true)

        XCTAssertFalse(manager.isEnabled)
        XCTAssertEqual(manager.authorizationStatus, .notDetermined)
        XCTAssertFalse(manager.isPermissionDenied)
        XCTAssertEqual(
            manager.permissionDeniedMessage,
            DCANotificationManager.permissionFailureMessage(status: .notDetermined)
        )
        XCTAssertTrue(
            SettingsView.shouldPresentNotificationFailureBanner(
                message: manager.permissionDeniedMessage,
                isPermissionDenied: manager.isPermissionDenied
            )
        )
    }

    func testSetEnabledDeniedUsesInlineWarningRatherThanToastBanner() async {
        let center = FakeNotificationCenter()
        center.authorizationGrant = false
        center.authorizationStatusValue = .denied
        let defaults = makeScratchDefaults()
        let manager = DCANotificationManager(center: center, isEnabled: false, defaults: defaults)

        await manager.setEnabled(true)

        XCTAssertFalse(manager.isEnabled)
        XCTAssertEqual(manager.authorizationStatus, .denied)
        XCTAssertTrue(manager.isPermissionDenied)
        XCTAssertEqual(
            manager.permissionDeniedMessage,
            DCANotificationManager.permissionFailureMessage(status: .denied)
        )
        XCTAssertFalse(
            SettingsView.shouldPresentNotificationFailureBanner(
                message: manager.permissionDeniedMessage,
                isPermissionDenied: manager.isPermissionDenied
            )
        )
    }

    /// `checkAuthorization` mirrors the system status into `isAuthorized`.
    func testCheckAuthorizationReflectsSystemStatus() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .denied
        let manager = DCANotificationManager(center: center, isEnabled: true)
        await manager.checkAuthorization()
        XCTAssertFalse(manager.isAuthorized, ".denied status → not authorized")

        center.authorizationStatusValue = .authorized
        await manager.checkAuthorization()
        XCTAssertTrue(manager.isAuthorized, ".authorized status → authorized")
    }

    /// Revoking OS notification permission reconciles `isEnabled` and persisted UserDefaults
    /// to `false`, exposes `.denied` authorizationStatus, and zeroes `scheduledReminderCount`.
    func testCheckAuthorizationReconcilesEnabledStateWhenPermissionRevoked() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let defaults = makeScratchDefaults()
        defaults.set(true, forKey: AppStorageKeys.dcaNotifications)
        let manager = DCANotificationManager(
            center: center, isEnabled: true, fundsProvider: { [btc] }, defaults: defaults
        )

        await manager.rescheduleAll()
        XCTAssertEqual(manager.scheduledReminderCount, 1)

        // Simulate user revoking notification permission in System Settings.
        center.authorizationStatusValue = .denied
        await manager.checkAuthorization()

        XCTAssertFalse(manager.isAuthorized)
        XCTAssertEqual(manager.authorizationStatus, .denied)
        XCTAssertFalse(manager.isEnabled, "Revoked OS permission must turn isEnabled off")
        XCTAssertFalse(defaults.bool(forKey: AppStorageKeys.dcaNotifications),
                       "Revoked OS permission must persist false in UserDefaults")
        XCTAssertEqual(manager.scheduledReminderCount, 0)
        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty)
    }

    /// `checkAuthorization` queries pending DCA notification requests when enabled and authorized
    /// so `scheduledReminderCount` stays accurate even across launches.
    func testScheduledReminderCountReflectsPendingDCARequests() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let eth = fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14,
                       lastEntryDate: "2020-01-01")
        let defaults = makeScratchDefaults()
        let manager = DCANotificationManager(
            center: center, isEnabled: true, fundsProvider: { [btc, eth] }, defaults: defaults
        )

        await manager.rescheduleAll()
        XCTAssertEqual(manager.scheduledReminderCount, 2)

        // A fresh manager instance using the same notification center picks up the 2 pending reminders.
        let relaunched = DCANotificationManager(
            center: center, isEnabled: true, fundsProvider: { [btc, eth] }, defaults: defaults
        )
        await relaunched.checkAuthorization()
        XCTAssertEqual(relaunched.scheduledReminderCount, 2)

        await relaunched.setEnabled(false)
        XCTAssertEqual(relaunched.scheduledReminderCount, 0)
    }

    // MARK: - Scheduling correctness (identifiers, content, fire dates)

    /// Each eligible fund gets exactly one request whose identifier is `dca-<fund.id>` and
    /// whose userInfo carries the fund id (so a notification tap can deep-link to the fund).
    func testRescheduleSchedulesPerFundWithStableIdentifierAndUserInfo() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "btc", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let eth = fund(platform: "coinbase", ticker: "eth", type: .crypto, intervalDays: 30,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true,
                                             fundsProvider: { [btc, eth] })

        await manager.rescheduleAll()

        XCTAssertEqual(manager.scheduledIdentifiers.sorted(),
                       ["dca-coinbase-btc", "dca-coinbase-eth"])
        XCTAssertEqual(center.addedRequests.count, 2)

        let btcReq = try! XCTUnwrap(center.addedRequests.first { $0.identifier == "dca-coinbase-btc" })
        XCTAssertEqual(btcReq.content.title, "DCA Reminder: BTC", "Title uppercases the ticker")
        XCTAssertEqual(btcReq.content.userInfo[NotificationUserInfoKey.fundId] as? String,
                       "coinbase-btc", "userInfo carries the fund id for deep-linking")
        // PII guard: the body must not leak a dollar amount.
        XCTAssertFalse(btcReq.content.body.contains("$"),
                       "Notification body must not include a dollar amount")
        XCTAssertEqual(btcReq.content.categoryIdentifier, "DCA_REMINDER")
    }

    /// The fire date matches `computeNextDCADate` to the minute and uses a non-repeating
    /// calendar trigger — i.e. scheduling is consistent with the date the manager computes.
    func testScheduledFireDateMatchesComputedDate() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        // Future entry so the date is lastEntry + interval (not the tomorrow clamp), and
        // crypto skips the trading-day shift — fully determined by the input.
        let cal = Calendar.current
        let lastEntryDate = cal.date(byAdding: .day, value: 100, to: Date())!
        let lastEntryStr = isoDateFormatter.string(from: lastEntryDate)
        let sol = fund(platform: "coinbase", ticker: "SOL", type: .crypto, intervalDays: 14,
                       lastEntryDate: lastEntryStr)
        let manager = DCANotificationManager(center: center, isEnabled: true,
                                             fundsProvider: { [sol] })

        let expected = try! XCTUnwrap(manager.computeNextDCADate(fund: sol, intervalDays: 14))

        await manager.rescheduleAll()

        let req = try! XCTUnwrap(center.addedRequests.first)
        let trigger = try! XCTUnwrap(req.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats, "DCA reminders are one-shot")
        let fireDate = try! XCTUnwrap(trigger.nextTriggerDate())
        let got = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
        let want = cal.dateComponents([.year, .month, .day, .hour, .minute], from: expected)
        XCTAssertEqual(got.year, want.year)
        XCTAssertEqual(got.month, want.month)
        XCTAssertEqual(got.day, want.day)
        XCTAssertEqual(got.hour, 9, "Fires at 09:00")
        XCTAssertEqual(got.minute, 0)
    }

    /// Ineligible funds are skipped: closed status, cash funds, derivatives, and missing/
    /// non-positive interval all produce no scheduled request.
    func testRescheduleSkipsIneligibleFunds() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let closed = fund(platform: "coinbase", ticker: "CLOSED", type: .crypto, intervalDays: 7,
                          status: .closed, lastEntryDate: "2020-01-01")
        let cash = fund(platform: "bank", ticker: "USD", type: .cash, intervalDays: 7,
                        lastEntryDate: "2020-01-01")
        let derivatives = fund(platform: "ibkr", ticker: "ES", type: .derivatives, intervalDays: 7,
                               lastEntryDate: "2020-01-01")
        let noInterval = fund(platform: "coinbase", ticker: "NOINT", type: .crypto, intervalDays: nil,
                              lastEntryDate: "2020-01-01")
        let zeroInterval = fund(platform: "coinbase", ticker: "ZERO", type: .crypto, intervalDays: 0,
                                lastEntryDate: "2020-01-01")
        let eligible = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                            lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(
            center: center, isEnabled: true,
            fundsProvider: { [closed, cash, derivatives, noInterval, zeroInterval, eligible] }
        )

        await manager.rescheduleAll()

        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC"],
                       "Only the eligible crypto fund is scheduled")
        XCTAssertEqual(center.addedRequests.count, 1)
    }

    /// `rescheduleAll` clears prior pending requests first (cancelAll), so it's the
    /// single source of truth — re-running doesn't accumulate duplicates.
    func testRescheduleClearsBeforeSchedulingAndIsRepeatable() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true,
                                             fundsProvider: { [btc] })

        await manager.rescheduleAll()
        await manager.rescheduleAll()

        XCTAssertGreaterThanOrEqual(center.removeAllCallCount, 2,
                                    "Each reschedule clears prior requests first")
        XCTAssertEqual(center.addedRequests.count, 1, "No duplicate accumulation")
        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC"])
    }

    /// A disabled manager schedules nothing even when funds are eligible.
    func testRescheduleNoopWhenDisabled() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: false,
                                             fundsProvider: { [btc] })

        await manager.rescheduleAll()

        XCTAssertTrue(center.addedRequests.isEmpty)
        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty)
    }

    /// When authorization is missing at reschedule time, nothing is scheduled.
    func testRescheduleNoopWhenNotAuthorized() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .denied
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true,
                                             fundsProvider: { [btc] })

        await manager.rescheduleAll()

        XCTAssertTrue(center.addedRequests.isEmpty, "No schedule without authorization")
        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty)
    }

    /// If `add` throws for a request, that fund is skipped (not in scheduledIdentifiers)
    /// while sibling funds still schedule — one failure doesn't abort the batch.
    func testRescheduleSkipsFundWhenAddThrows() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.addError = FakeNotificationCenter.AuthError()
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true,
                                             fundsProvider: { [btc] })

        await manager.rescheduleAll()

        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty,
                      "A failed add must not be recorded as scheduled")
    }

    // MARK: - cancelAll

    /// `cancelAll` clears the system center and the in-memory identifier list.
    func testCancelAllClearsCenterAndIdentifiers() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true,
                                             fundsProvider: { [btc] })
        await manager.rescheduleAll()
        XCTAssertFalse(manager.scheduledIdentifiers.isEmpty)

        manager.cancelAll()

        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty)
        XCTAssertTrue(center.addedRequests.isEmpty)
    }

    // MARK: - Biometric lock redaction

    /// When biometric lock is enabled, scheduled reminders use generic copy that exposes
    /// neither ticker nor brokerage platform, and previously delivered banners are cleared.
    func testRescheduleRedactsTickerAndPlatformWhenBiometricLockEnabled() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "btc", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(
            center: center,
            isEnabled: true,
            fundsProvider: { [btc] },
            isBiometricLockEnabled: { true }
        )

        await manager.rescheduleAll()

        XCTAssertEqual(center.removeAllDeliveredCallCount, 1,
                       "Enabling lock must clear already-delivered notifications")
        let req = try! XCTUnwrap(center.addedRequests.first)
        XCTAssertEqual(req.identifier, "dca-coinbase-btc")
        XCTAssertEqual(req.content.title, "DCA Reminder")
        XCTAssertEqual(req.content.body, "You have a fund due for review")
        XCTAssertFalse(req.content.title.localizedCaseInsensitiveContains("btc"),
                       "Redacted title must not expose ticker")
        XCTAssertFalse(req.content.body.localizedCaseInsensitiveContains("btc"),
                       "Redacted body must not expose ticker")
        XCTAssertFalse(req.content.title.localizedCaseInsensitiveContains("coinbase"),
                       "Redacted title must not expose brokerage platform")
        XCTAssertFalse(req.content.body.localizedCaseInsensitiveContains("coinbase"),
                       "Redacted body must not expose brokerage platform")
        XCTAssertEqual(req.content.categoryIdentifier, "DCA_REMINDER")
        XCTAssertEqual(req.content.userInfo[NotificationUserInfoKey.fundId] as? String,
                       "coinbase-btc", "userInfo remains available for post-unlock deep linking")
    }

    /// Toggling biometric lock on clears delivered notifications and redacts pending copy;
    /// toggling it back off restores ticker and platform details.
    func testRescheduleRedactsWhenLockTurnsOnAndRestoresWhenLockTurnsOff() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let vti = fund(platform: "vanguard", ticker: "vti", type: .stock, intervalDays: 14,
                       lastEntryDate: "2020-01-01")
        final class LockBox { var isLocked = false }
        let lockBox = LockBox()
        let manager = DCANotificationManager(
            center: center,
            isEnabled: true,
            fundsProvider: { [vti] },
            isBiometricLockEnabled: { lockBox.isLocked }
        )

        // Initially unlocked: full ticker and platform details appear.
        await manager.rescheduleAll()
        let unlockedReq = try! XCTUnwrap(center.addedRequests.first)
        XCTAssertEqual(unlockedReq.content.title, "DCA Reminder: VTI")
        XCTAssertEqual(unlockedReq.content.body, "Time to review your VTI position on Vanguard")
        XCTAssertEqual(center.removeAllDeliveredCallCount, 0,
                       "Unlocked reschedule does not clear delivered notifications")

        // Biometric lock turns on: delivered notifications cleared and copy redacted.
        lockBox.isLocked = true
        await manager.rescheduleAll()
        let lockedReq = try! XCTUnwrap(center.addedRequests.first)
        XCTAssertEqual(center.removeAllDeliveredCallCount, 1,
                       "Locking clears previously delivered notifications")
        XCTAssertEqual(lockedReq.content.title, "DCA Reminder")
        XCTAssertEqual(lockedReq.content.body, "You have a fund due for review")

        // Biometric lock turns off: full ticker and platform details restored.
        lockBox.isLocked = false
        await manager.rescheduleAll()
        let restoredReq = try! XCTUnwrap(center.addedRequests.first)
        XCTAssertEqual(center.removeAllDeliveredCallCount, 1,
                       "Unlocking does not clear delivered notifications again")
        XCTAssertEqual(restoredReq.content.title, "DCA Reminder: VTI")
        XCTAssertEqual(restoredReq.content.body, "Time to review your VTI position on Vanguard")
    }

    /// Explicit `locked` flag passed by callers (such as AuthManager and StoreSideEffects)
    /// overrides the injected closure and still clears delivered notifications when disabled.
    func testRescheduleExplicitLockedFlagAndDisabledCleanup() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let enabledManager = DCANotificationManager(
            center: center,
            isEnabled: true,
            fundsProvider: { [btc] },
            isBiometricLockEnabled: { false }
        )

        await enabledManager.rescheduleAll(locked: true)
        let req = try! XCTUnwrap(center.addedRequests.first)
        XCTAssertEqual(req.content.title, "DCA Reminder")
        XCTAssertEqual(req.content.body, "You have a fund due for review")
        XCTAssertEqual(center.removeAllDeliveredCallCount, 1)

        // Even when reminders are disabled, a locked reschedule still clears stale delivered banners.
        let disabledManager = DCANotificationManager(
            center: center,
            isEnabled: false,
            fundsProvider: { [btc] },
            isBiometricLockEnabled: { true }
        )
        await disabledManager.rescheduleAll()
        XCTAssertEqual(center.removeAllDeliveredCallCount, 2)
    }

    // MARK: - Incremental reconciliation

    /// Reconciling an unchanged portfolio issues zero `removeAllPendingNotificationRequests`,
    /// zero targeted removals, and zero `add` calls.
    func testReconcileUnchangedPortfolioIssuesZeroIPC() async {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let futureStr = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: futureStr),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: futureStr),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        await manager.reconcile(now: now)
        XCTAssertEqual(center.removeAllCallCount, 1)
        XCTAssertEqual(center.addCallCount, 2)

        // Entry value edit that does not alter fire date or metadata.
        box.funds[0].entries[0].value = 9999
        await manager.reconcile(now: now)

        XCTAssertEqual(center.removeAllCallCount, 1, "Unchanged schedule must issue zero removeAll calls")
        XCTAssertEqual(center.addCallCount, 2, "Unchanged schedule must issue zero add calls")
        XCTAssertTrue(center.removedIdentifiers.isEmpty, "Unchanged schedule must issue zero targeted removals")
    }

    /// Editing one fund's last entry date updates only that fund's notification without
    /// clearing or re-adding untouched funds.
    func testReconcileSingleFundEntryDateChangeUpdatesOnlyThatFund() async {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let date1 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let date2 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 35, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: date1),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: date1),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        await manager.reconcile(now: now)
        XCTAssertEqual(center.removeAllCallCount, 1)
        XCTAssertEqual(center.addCallCount, 2)

        // Advance only BTC's last entry date.
        box.funds[0].entries[0].date = date2
        await manager.reconcile(now: now)

        XCTAssertEqual(center.removeAllCallCount, 1, "Single-fund update must not call removeAll")
        XCTAssertEqual(center.addCallCount, 3, "Only the modified fund should be re-added")
        XCTAssertTrue(center.removedIdentifiers.isEmpty)
        XCTAssertEqual(center.addedRequests.count, 2)
        XCTAssertEqual(center.addedRequests.last?.identifier, "dca-coinbase-BTC")
    }

    /// Closing or removing a fund removes only its identifier without calling `removeAll`.
    func testReconcileClosedFundRemovesOnlyThatIdentifier() async {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let futureStr = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: futureStr),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: futureStr),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        await manager.reconcile(now: now)
        XCTAssertEqual(center.removeAllCallCount, 1)
        XCTAssertEqual(center.addCallCount, 2)

        box.funds[1].config.status = .closed
        await manager.reconcile(now: now)

        XCTAssertEqual(center.removeAllCallCount, 1, "Targeted removal must not call removeAll")
        XCTAssertEqual(center.addCallCount, 2, "Closing a fund must not re-add untouched funds")
        XCTAssertEqual(center.removedIdentifiers, [["dca-coinbase-ETH"]])
        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC"])
    }

    /// Day rollovers and `cancelAll()` invalidate the cached schedule so the next
    /// reconciliation performs a full rebuild.
    func testReconcileDayRolloverAndCancelAllInvalidateCache() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let day1 = Date()
        let day2 = cal.date(byAdding: .day, value: 1, to: day1)!
        let futureStr = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: day1)!)
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: futureStr)
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { [btc] })

        await manager.reconcile(now: day1)
        XCTAssertEqual(center.removeAllCallCount, 1)
        XCTAssertEqual(center.addCallCount, 1)

        // Day rollover invalidates cached schedule and triggers a full rebuild.
        await manager.reconcile(now: day2)
        XCTAssertEqual(center.removeAllCallCount, 2, "Day rollover must invalidate cache and rebuild")
        XCTAssertEqual(center.addCallCount, 2)

        // cancelAll() also invalidates cached schedule.
        manager.cancelAll()
        XCTAssertEqual(center.removeAllCallCount, 3)

        await manager.reconcile(now: day2)
        XCTAssertEqual(center.removeAllCallCount, 4, "Post-cancelAll reconcile must rebuild")
        XCTAssertEqual(center.addCallCount, 3)
    }

    // MARK: - Schedule metadata

    /// `scheduleMetadata` exposes the 9:00 AM local fire time, stock trading-day shift,
    /// and accurate counts of eligible vs excluded ineligible funds.
    func testScheduleMetadataReportsFireTimeAndSkippedIneligibleFunds() {
        let center = FakeNotificationCenter()
        let closed = fund(platform: "coinbase", ticker: "CLOSED", type: .crypto, intervalDays: 7,
                          status: .closed, lastEntryDate: "2020-01-01")
        let cash = fund(platform: "bank", ticker: "USD", type: .cash, intervalDays: 7,
                        lastEntryDate: "2020-01-01")
        let derivatives = fund(platform: "ibkr", ticker: "ES", type: .derivatives, intervalDays: 7,
                               lastEntryDate: "2020-01-01")
        let noInterval = fund(platform: "coinbase", ticker: "NOINT", type: .crypto, intervalDays: nil,
                              lastEntryDate: "2020-01-01")
        let zeroInterval = fund(platform: "coinbase", ticker: "ZERO", type: .crypto, intervalDays: 0,
                                lastEntryDate: "2020-01-01")
        let eligible = fund(platform: "vanguard", ticker: "VTI", type: .stock, intervalDays: 14,
                            lastEntryDate: "2020-01-01")

        let manager = DCANotificationManager(
            center: center,
            isEnabled: true,
            fundsProvider: { [closed, cash, derivatives, noInterval, zeroInterval, eligible] }
        )

        let metadata = manager.scheduleMetadata
        XCTAssertEqual(metadata.reminderHour, 9)
        XCTAssertEqual(metadata.reminderMinute, 0)
        XCTAssertTrue(metadata.shiftsStocksToNextTradingDay)
        XCTAssertEqual(metadata.eligibleFundCount, 1)
        XCTAssertEqual(metadata.skippedClosedCount, 1)
        XCTAssertEqual(metadata.skippedCashCount, 1)
        XCTAssertEqual(metadata.skippedDerivativesCount, 1)
        XCTAssertEqual(metadata.skippedMissingIntervalCount, 2)
        XCTAssertEqual(metadata.skippedIneligibleFundCount, 5)
        XCTAssertTrue(metadata.scheduleDescription.contains("local time"))
        XCTAssertTrue(metadata.scheduleDescription.contains("next trading day for stocks"))
        XCTAssertEqual(
            metadata.skippedSummary,
            "5 funds excluded (cash, derivatives, closed, or missing an interval)."
        )
    }

    /// When all funds are eligible, `skippedSummary` is `nil`.
    func testScheduleMetadataOmitsSkippedSummaryWhenAllFundsEligible() {
        let center = FakeNotificationCenter()
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { [btc] })

        let metadata = manager.scheduleMetadata
        XCTAssertEqual(metadata.eligibleFundCount, 1)
        XCTAssertEqual(metadata.skippedIneligibleFundCount, 0)
        XCTAssertNil(metadata.skippedSummary)
    }

    // MARK: - Demo fund exclusion

    /// Mixed real + demo portfolios schedule reminders and report schedule metadata
    /// strictly for real funds, skipping all platforms matched by `isTestPlatform`.
    func testRescheduleAndMetadataExcludeDemoFundsInMixedPortfolio() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let realBTC = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                           lastEntryDate: "2020-01-01")
        let realCash = fund(platform: "bank", ticker: "USD", type: .cash, intervalDays: 7,
                            lastEntryDate: "2020-01-01")
        let demoSuffix = fund(platform: "coinbasetest", ticker: "BTC", type: .crypto, intervalDays: 7,
                              lastEntryDate: "2020-01-01")
        let demoPrefix = fund(platform: "demo-broker", ticker: "VTI", type: .stock, intervalDays: 14,
                              lastEntryDate: "2020-01-01")
        let testPrefixClosed = fund(platform: "testexchange", ticker: "ETH", type: .crypto, intervalDays: 7,
                                    status: .closed, lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(
            center: center,
            isEnabled: true,
            fundsProvider: { [realBTC, realCash, demoSuffix, demoPrefix, testPrefixClosed] }
        )

        let metadata = manager.scheduleMetadata
        XCTAssertEqual(metadata.eligibleFundCount, 1)
        XCTAssertEqual(metadata.skippedCashCount, 1)
        XCTAssertEqual(metadata.skippedClosedCount, 0, "Closed demo funds must not be counted in skipped metadata")
        XCTAssertEqual(metadata.skippedIneligibleFundCount, 1)

        await manager.rescheduleAll()

        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC"])
        XCTAssertEqual(manager.scheduledReminderCount, 1)
        XCTAssertEqual(center.addedRequests.map(\.identifier), ["dca-coinbase-BTC"])
    }

    /// Demo-only portfolios schedule nothing, report zero eligible/skipped counts, and
    /// clear any previously scheduled demo reminders during reconciliation.
    func testDemoOnlyPortfolioSchedulesNothingAndClearsStaleDemoNotificationsOnReconcile() async throws {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized

        // Simulate a stale demo reminder left over from an earlier app version.
        let staleContent = UNMutableNotificationContent()
        staleContent.title = "DCA Reminder: BTC"
        staleContent.body = "Time to review your BTC position on Coinbasetest"
        let staleRequest = UNNotificationRequest(
            identifier: "dca-coinbasetest-BTC",
            content: staleContent,
            trigger: nil
        )
        try await center.add(staleRequest)
        XCTAssertEqual(center.addedRequests.map(\.identifier), ["dca-coinbasetest-BTC"])

        let demoBTC = fund(platform: "coinbasetest", ticker: "BTC", type: .crypto, intervalDays: 7,
                           lastEntryDate: "2020-01-01")
        let demoVTI = fund(platform: "demobroker", ticker: "VTI", type: .stock, intervalDays: 14,
                           lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(
            center: center,
            isEnabled: true,
            fundsProvider: { [demoBTC, demoVTI] }
        )

        let metadata = manager.scheduleMetadata
        XCTAssertEqual(metadata.eligibleFundCount, 0)
        XCTAssertEqual(metadata.skippedIneligibleFundCount, 0)
        XCTAssertNil(metadata.skippedSummary)

        await manager.reconcile()

        XCTAssertTrue(center.addedRequests.isEmpty, "Reconciliation must clear stale demo reminders")
        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty)
        XCTAssertEqual(manager.scheduledReminderCount, 0)
    }

    // MARK: - Bounded concurrency & zero redundant pending-ID fetch

    /// `rescheduleAll` and `reconcile` verify authorization without calling
    /// `pendingNotificationRequestIdentifiers()`, while direct `checkAuthorization()`
    /// still fetches pending identifiers to refresh `scheduledReminderCount`.
    func testRescheduleAllAndReconcileSkipRedundantPendingIdentifiersFetch() async {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let date1 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let date2 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 35, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: date1),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: date1),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        await manager.rescheduleAll(now: now)
        XCTAssertEqual(center.pendingIdentifiersCallCount, 0,
                       "rescheduleAll must not fetch pending identifiers before cancelAll")
        XCTAssertEqual(manager.scheduledReminderCount, 2)

        box.funds[0].entries[0].date = date2
        await manager.reconcile(now: now)
        XCTAssertEqual(center.pendingIdentifiersCallCount, 0,
                       "reconcile must not fetch pending identifiers before updating reminders")
        XCTAssertEqual(manager.scheduledReminderCount, 2)

        await manager.checkAuthorization()
        XCTAssertEqual(center.pendingIdentifiersCallCount, 1,
                       "Direct checkAuthorization() must still fetch pending identifiers when enabled and authorized")
        XCTAssertEqual(manager.scheduledReminderCount, 2)
    }

    /// Scheduling 20 reminders with an async delay runs `add(_:)` concurrently up to the
    /// bounded concurrency limit and preserves `desired` identifier ordering.
    func testRescheduleAllSchedulesWithBoundedConcurrencyAndPreservesOrdering() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.addDelay = .milliseconds(25)

        let funds = (0..<20).map { index in
            fund(platform: "coinbase", ticker: "FUND\(index)", type: .crypto, intervalDays: 7,
                 lastEntryDate: "2020-01-01")
        }
        let expectedIds = funds.map { "dca-\($0.id)" }
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { funds })

        let start = ContinuousClock.now
        await manager.rescheduleAll()
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(center.addCallCount, 20)
        XCTAssertGreaterThan(center.peakInFlightAdds, 1,
                             "Scheduling multiple reminders must execute add(_:) concurrently")
        XCTAssertLessThanOrEqual(center.peakInFlightAdds, DCANotificationManager.maxConcurrentAddOperations,
                                 "In-flight add(_:) calls must respect the bounded concurrency cap")
        XCTAssertEqual(manager.scheduledReminderCount, 20)
        XCTAssertEqual(manager.scheduledIdentifiers, expectedIds,
                       "scheduledIdentifiers must preserve desired fund ordering")
        XCTAssertLessThan(elapsed, .milliseconds(400),
                          "Bounded concurrency should complete significantly faster than 20 serial 25ms hops")
    }

    /// Partial failures under concurrent `add(_:)` exclude only the failed entries while
    /// preserving `desired` order for the remaining reminders.
    func testRescheduleAllPartialFailureUnderConcurrencyPreservesOrdering() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.onAdd = { identifier in
            try await Task.sleep(for: .milliseconds(5))
            if identifier == "dca-coinbase-FUND2" || identifier == "dca-coinbase-FUND5" {
                throw FakeNotificationCenter.AuthError()
            }
        }

        let funds = (0..<8).map { index in
            fund(platform: "coinbase", ticker: "FUND\(index)", type: .crypto, intervalDays: 7,
                 lastEntryDate: "2020-01-01")
        }
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { funds })

        await manager.rescheduleAll()

        let expected = funds
            .map { "dca-\($0.id)" }
            .filter { $0 != "dca-coinbase-FUND2" && $0 != "dca-coinbase-FUND5" }
        XCTAssertEqual(manager.scheduledIdentifiers, expected)
        XCTAssertEqual(manager.scheduledReminderCount, 6)
    }

    /// Reusable async gate for suspending fake-center `add(_:)` calls in race tests.
    private actor AsyncGate {
        private var startedContinuations: [CheckedContinuation<Void, Never>] = []
        private var releaseContinuations: [CheckedContinuation<Void, Never>] = []
        private var enteredCount = 0
        private var isReleased = false

        func enter() async {
            enteredCount += 1
            let waiters = startedContinuations
            startedContinuations.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
            if !isReleased {
                await withCheckedContinuation { releaseContinuations.append($0) }
            }
        }

        func waitUntilEntered(count: Int = 1) async {
            while enteredCount < count {
                await withCheckedContinuation { startedContinuations.append($0) }
            }
        }

        func release() {
            isReleased = true
            let waiters = releaseContinuations
            releaseContinuations.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    /// A slow `rescheduleAll` generation that finishes after a newer generation with
    /// changed IDs must not overwrite manager state OR leave stale requests in `center`.
    func testStaleRescheduleAllGenerationDoesNotOverwriteNewerGeneration() async {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.onAdd = { identifier in
            if identifier == "dca-coinbase-OLD" {
                await gate.enter()
            }
        }

        let oldFund = fund(platform: "coinbase", ticker: "OLD", type: .crypto, intervalDays: 7,
                           lastEntryDate: "2020-01-01")
        let newFund = fund(platform: "coinbase", ticker: "NEW", type: .crypto, intervalDays: 14,
                           lastEntryDate: "2020-01-01")
        let box = FundsBox([oldFund])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        let staleTask = Task { await manager.rescheduleAll() }
        await gate.waitUntilEntered()

        box.funds = [newFund]
        let newerTask = Task { await manager.rescheduleAll() }
        await Task.yield()

        await gate.release()
        await staleTask.value
        await newerTask.value

        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-NEW"],
                       "Stale rescheduleAll must not overwrite newer scheduledIdentifiers")
        XCTAssertEqual(manager.scheduledReminderCount, 1,
                       "Stale rescheduleAll must not overwrite newer scheduledReminderCount")
        XCTAssertEqual(center.addedRequests.map(\.identifier), ["dca-coinbase-NEW"],
                       "Fake center must contain only the authoritative newer identifier after stale drain")
        XCTAssertEqual(center.addedRequests.first?.content.title, "DCA Reminder: NEW")
        XCTAssertEqual(center.addedRequests.first?.content.body,
                       "Time to review your NEW position on Coinbase")
    }

    /// A slow incremental `reconcile` generation that finishes after a newer generation
    /// closing a fund must not overwrite manager state OR re-add the closed fund in `center`.
    func testStaleReconcileGenerationDoesNotOverwriteNewerGeneration() async {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let date1 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let date2 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 35, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: date1),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: date1),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        // Seed initial schedule so subsequent calls use incremental reconcile.
        await manager.reconcile(now: now)
        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC", "dca-coinbase-ETH"])

        center.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                await gate.enter()
            }
        }

        // Gen 1 incremental reconcile modifies BTC and suspends inside add(_:).
        box.funds[0].entries[0].date = date2
        let staleTask = Task { await manager.reconcile(now: now) }
        await gate.waitUntilEntered()

        // Gen 2 closes BTC and keeps only ETH.
        center.onAdd = nil
        box.funds[0].config.status = .closed
        let newerTask = Task { await manager.reconcile(now: now) }
        await Task.yield()

        // Release gen 1 and ensure neither manager state nor center has the closed fund.
        await gate.release()
        await staleTask.value
        await newerTask.value

        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-ETH"],
                       "Stale reconcile must not overwrite newer scheduledIdentifiers")
        XCTAssertEqual(manager.scheduledReminderCount, 1,
                       "Stale reconcile must not overwrite newer scheduledReminderCount")
        XCTAssertEqual(center.addedRequests.map(\.identifier), ["dca-coinbase-ETH"],
                       "Fake center must not retain closed BTC after stale reconcile drains")
        XCTAssertEqual(center.addedRequests.first?.content.title, "DCA Reminder: ETH")
        XCTAssertEqual(center.addedRequests.first?.content.body,
                       "Time to review your ETH position on Coinbase")
    }

    /// An in-flight unlocked `rescheduleAll` for the same identifier must never overwrite
    /// a newer locked `rescheduleAll` with unmasked title/body, nor delete the masked request.
    func testStaleUnlockedRescheduleDoesNotOverwriteSameIDMaskedReminder() async {
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                await gate.enter()
            }
        }

        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { [btc] })

        let unlockedTask = Task { await manager.rescheduleAll(locked: false) }
        await gate.waitUntilEntered()

        center.onAdd = nil
        let lockedTask = Task { await manager.rescheduleAll(locked: true) }
        while center.removeAllDeliveredCallCount == 0 {
            await Task.yield()
        }

        await gate.release()
        await unlockedTask.value
        await lockedTask.value

        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC"])
        XCTAssertEqual(manager.scheduledReminderCount, 1)
        XCTAssertEqual(center.addedRequests.map(\.identifier), ["dca-coinbase-BTC"],
                       "Masked same-ID reminder must remain scheduled after stale unlocked drain")
        XCTAssertEqual(center.addedRequests.first?.content.title, "DCA Reminder",
                       "Final pending request title must stay masked after stale unlocked drain")
        XCTAssertEqual(center.addedRequests.first?.content.body, "You have a fund due for review",
                       "Final pending request body must stay masked after stale unlocked drain")
    }

    /// An in-flight unlocked incremental `reconcile` must never overwrite a newer locked
    /// `reconcile` for the same identifiers with unmasked content.
    func testStaleUnlockedReconcileDoesNotOverwriteSameIDMaskedReminder() async {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let date1 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let date2 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 35, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: date1),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: date1),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        await manager.reconcile(now: now, locked: false)
        XCTAssertEqual(Set(center.addedRequests.map(\.identifier)), ["dca-coinbase-BTC", "dca-coinbase-ETH"])

        center.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                await gate.enter()
            }
        }

        box.funds[0].entries[0].date = date2
        let unlockedTask = Task { await manager.reconcile(now: now, locked: false) }
        await gate.waitUntilEntered()

        center.onAdd = nil
        let lockedTask = Task { await manager.reconcile(now: now, locked: true) }
        while center.removeAllDeliveredCallCount == 0 {
            await Task.yield()
        }

        await gate.release()
        await unlockedTask.value
        await lockedTask.value

        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC", "dca-coinbase-ETH"])
        XCTAssertEqual(center.addedRequests.count, 2)
        XCTAssertEqual(Set(center.addedRequests.map(\.identifier)), ["dca-coinbase-BTC", "dca-coinbase-ETH"])
        for request in center.addedRequests {
            XCTAssertEqual(request.content.title, "DCA Reminder",
                           "Pending request \(request.identifier) title must be masked after lock")
            XCTAssertEqual(request.content.body, "You have a fund due for review",
                           "Pending request \(request.identifier) body must be masked after lock")
        }
    }

    /// Disabling notifications while a multi-wave batch is in flight stops admitting
    /// subsequent waves and clears any already-in-flight adds once they drain.
    func testDisableWhileBatchInFlightStopsStaleAdmissionsAndClearsCenter() async {
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.onAdd = { _ in
            await gate.enter()
        }

        let funds = (0..<12).map { index in
            fund(platform: "coinbase", ticker: "FUND\(index)", type: .crypto, intervalDays: 7,
                 lastEntryDate: "2020-01-01")
        }
        let defaults = makeScratchDefaults()
        let manager = DCANotificationManager(
            center: center,
            isEnabled: true,
            fundsProvider: { funds },
            defaults: defaults
        )

        let staleTask = Task { await manager.rescheduleAll() }
        await gate.waitUntilEntered(count: DCANotificationManager.maxConcurrentAddOperations)

        let disableTask = Task { await manager.setEnabled(false) }
        while manager.isEnabled {
            await Task.yield()
        }

        await gate.release()
        await staleTask.value
        await disableTask.value

        XCTAssertFalse(manager.isEnabled)
        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty)
        XCTAssertEqual(manager.scheduledReminderCount, 0)
        XCTAssertTrue(center.addedRequests.isEmpty,
                      "Fake center must remain empty after disable and stale batch drain")
        XCTAssertLessThanOrEqual(center.addCallCount, DCANotificationManager.maxConcurrentAddOperations,
                                 "Superseded batch must stop admitting waves after cancellation")
    }

    /// Synchronous `cancelAll()` while an add batch is in flight cancels further admissions
    /// and ensures the center is cleared once the already-in-flight add finishes draining.
    func testCancelAllWhileBatchInFlightClearsCenterAfterStaleDrain() async {
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                await gate.enter()
            }
        }

        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { [btc] })

        let staleTask = Task { await manager.rescheduleAll() }
        await gate.waitUntilEntered()

        manager.cancelAll()

        await gate.release()
        await staleTask.value

        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty)
        XCTAssertEqual(manager.scheduledReminderCount, 0)
        XCTAssertTrue(center.addedRequests.isEmpty,
                      "Fake center must be cleared after synchronous cancelAll() and stale drain")
    }

    /// A pre-cancelled task calling `rescheduleAll()` must not admit even the first wave
    /// of `add(_:)` operations.
    func testPreCancelledTaskAdmitsZeroAddOperations() async {
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { [btc] })

        let task = Task {
            await manager.rescheduleAll()
        }
        task.cancel()
        await task.value

        XCTAssertEqual(center.addCallCount, 0,
                       "Cancelled task must not admit any notification add operations")
        XCTAssertTrue(center.addedRequests.isEmpty)
    }

    /// Independent `checkAuthorization()` returning `.denied` while an add batch is
    /// blocked in flight must invalidate the stale generation, stop admitting later
    /// waves, drain in-flight adds, clear `center`, and leave pending identifiers and
    /// `scheduledReminderCount` empty.
    func testCheckAuthorizationDeniedWhileAddInFlightClearsCenterAndPreventsRepublish() async {
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.onAdd = { _ in
            await gate.enter()
        }

        let funds = (0..<8).map { index in
            fund(platform: "coinbase", ticker: "FUND\(index)", type: .crypto, intervalDays: 7,
                 lastEntryDate: "2020-01-01")
        }
        let defaults = makeScratchDefaults()
        defaults.set(true, forKey: AppStorageKeys.dcaNotifications)
        let manager = DCANotificationManager(
            center: center,
            isEnabled: true,
            fundsProvider: { funds },
            defaults: defaults
        )

        let staleTask = Task { await manager.rescheduleAll() }
        await gate.waitUntilEntered(count: DCANotificationManager.maxConcurrentAddOperations)

        // Revoke authorization independently while the first wave is blocked in center.add.
        center.authorizationStatusValue = .denied
        let authCheckTask = Task { await manager.checkAuthorization() }
        while manager.isEnabled {
            await Task.yield()
        }

        await gate.release()
        await staleTask.value
        await authCheckTask.value

        XCTAssertFalse(manager.isAuthorized)
        XCTAssertEqual(manager.authorizationStatus, .denied)
        XCTAssertFalse(manager.isEnabled)
        XCTAssertFalse(defaults.bool(forKey: AppStorageKeys.dcaNotifications))
        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty,
                      "Stale add completion must not republish scheduledIdentifiers after denied checkAuthorization")
        XCTAssertEqual(manager.scheduledReminderCount, 0,
                       "Stale add completion must not republish scheduledReminderCount after denied checkAuthorization")
        XCTAssertTrue(center.addedRequests.isEmpty,
                      "Fake center must be empty after denied checkAuthorization drains blocked adds")
        XCTAssertLessThanOrEqual(center.addCallCount, DCANotificationManager.maxConcurrentAddOperations,
                                 "Denied checkAuthorization must stop admitting subsequent waves")
    }

    /// When `rescheduleAll` supersedes an in-flight incremental `reconcile` (which already
    /// removed B and modified A) and the newer `rescheduleAll` is cancelled before
    /// rebuilding, `appliedSchedule` must remain invalidated so a subsequent `reconcile`
    /// restoring the original A+B state repairs actual pending requests in `center`.
    func testCancelledRescheduleAllSupersedingIncrementalMutationRepairsRestoredSchedule() async throws {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let date1 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let date2 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 35, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: date1),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: date1),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        // Seed initial A + B schedule.
        await manager.reconcile(now: now)
        let origBTC = try XCTUnwrap(center.addedRequests.first { $0.identifier == "dca-coinbase-BTC" })
        let origETH = try XCTUnwrap(center.addedRequests.first { $0.identifier == "dca-coinbase-ETH" })
        let origBTCComponents = try XCTUnwrap(origBTC.trigger as? UNCalendarNotificationTrigger).dateComponents
        let origETHComponents = try XCTUnwrap(origETH.trigger as? UNCalendarNotificationTrigger).dateComponents

        // Start incremental reconcile: remove B (ETH) immediately, suspend while adding modified A (BTC).
        center.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                await gate.enter()
            }
        }
        box.funds[0].entries[0].date = date2
        box.funds[1].config.status = .closed
        let incrementalTask = Task { await manager.reconcile(now: now) }
        await gate.waitUntilEntered()
        XCTAssertEqual(center.removedIdentifiers, [["dca-coinbase-ETH"]],
                       "Incremental reconcile must have already removed B from center")

        // Supersede with a full rescheduleAll, then cancel the successor before it rebuilds.
        center.onAdd = nil
        let cancelledRescheduleTask = Task { await manager.rescheduleAll(now: now) }
        await Task.yield()
        cancelledRescheduleTask.cancel()

        await gate.release()
        await incrementalTask.value
        await cancelledRescheduleTask.value

        // Stale in-flight writes from the superseded incremental reconcile must be
        // cleared immediately once the cancelled successor finishes draining.
        XCTAssertTrue(center.addedRequests.isEmpty,
                      "Cancelled superseding rescheduleAll must clear stale in-flight writes immediately")

        // Restore original A + B desired state; reconcile must not skip repair.
        box.funds[0].entries[0].date = date1
        box.funds[1].config.status = .active
        await manager.reconcile(now: now)

        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-BTC", "dca-coinbase-ETH"])
        XCTAssertEqual(manager.scheduledReminderCount, 2)
        XCTAssertEqual(Set(center.addedRequests.map(\.identifier)),
                       ["dca-coinbase-BTC", "dca-coinbase-ETH"],
                       "Restoring original A+B after cancelled superseding rescheduleAll must repair center")

        let repairedBTC = try XCTUnwrap(center.addedRequests.first { $0.identifier == "dca-coinbase-BTC" })
        let repairedETH = try XCTUnwrap(center.addedRequests.first { $0.identifier == "dca-coinbase-ETH" })
        XCTAssertEqual(repairedBTC.content.title, "DCA Reminder: BTC")
        XCTAssertEqual(repairedBTC.content.body, "Time to review your BTC position on Coinbase")
        XCTAssertEqual(try XCTUnwrap(repairedBTC.trigger as? UNCalendarNotificationTrigger).dateComponents,
                       origBTCComponents,
                       "BTC trigger must be restored to original fire date, not left at modified date")
        XCTAssertEqual(repairedETH.content.title, "DCA Reminder: ETH")
        XCTAssertEqual(repairedETH.content.body, "Time to review your ETH position on Coinbase")
        XCTAssertEqual(try XCTUnwrap(repairedETH.trigger as? UNCalendarNotificationTrigger).dateComponents,
                       origETHComponents,
                       "ETH reminder must be re-added with its original fire date")
    }

    /// A cancelled `rescheduleAll(locked: true)` that superseded an in-flight unlocked add
    /// must clear `center` immediately after draining so stale unmasked copy never survives.
    func testCancelledLockSupersederClearsStaleUnmaskedRequestsImmediately() async {
        let gate = AsyncGate()
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        center.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                await gate.enter()
            }
        }

        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { [btc] })

        let unlockedTask = Task { await manager.rescheduleAll(locked: false) }
        await gate.waitUntilEntered()

        center.onAdd = nil
        let cancelledLockTask = Task { await manager.rescheduleAll(locked: true) }
        while center.removeAllDeliveredCallCount == 0 {
            await Task.yield()
        }
        cancelledLockTask.cancel()

        await gate.release()
        await unlockedTask.value
        await cancelledLockTask.value

        XCTAssertTrue(center.addedRequests.isEmpty,
                      "Stale unmasked notification must be cleared immediately after cancelled lock superseder drains")
        XCTAssertTrue(manager.scheduledIdentifiers.isEmpty)
        XCTAssertEqual(manager.scheduledReminderCount, 0)
    }

    /// An unauthorized `rescheduleAll(locked: true)` superseding an in-flight unlocked add
    /// must clear `center` immediately after draining, while a cancelled lock superseder
    /// that lost ownership to a newer generation must not wipe the newer generation's masked writes.
    func testLockSupersederCleanupRespectsFailureAndExactOwnership() async throws {
        // Part 1: Failed auth on lock superseder clears stale unmasked write immediately.
        let gate1 = AsyncGate()
        let center1 = FakeNotificationCenter()
        center1.authorizationStatusValue = .authorized
        center1.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                await gate1.enter()
            }
        }

        let btc = fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7,
                       lastEntryDate: "2020-01-01")
        let manager1 = DCANotificationManager(center: center1, isEnabled: true, fundsProvider: { [btc] })

        let unlockedTask1 = Task { await manager1.rescheduleAll(locked: false) }
        await gate1.waitUntilEntered()

        center1.onAdd = nil
        center1.authorizationStatusValue = .denied
        let failedLockTask = Task { await manager1.rescheduleAll(locked: true) }
        while center1.removeAllDeliveredCallCount == 0 {
            await Task.yield()
        }

        await gate1.release()
        await unlockedTask1.value
        await failedLockTask.value

        XCTAssertTrue(center1.addedRequests.isEmpty,
                      "Unauthorized lock superseder must clear stale unmasked writes immediately")
        XCTAssertTrue(manager1.scheduledIdentifiers.isEmpty)
        XCTAssertEqual(manager1.scheduledReminderCount, 0)

        // Part 2: Exact ownership — cancelled Gen 2 superseded by Gen 3 must not wipe Gen 3.
        let gate2 = AsyncGate()
        let center2 = FakeNotificationCenter()
        center2.authorizationStatusValue = .authorized
        center2.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                await gate2.enter()
            }
        }
        let manager2 = DCANotificationManager(center: center2, isEnabled: true, fundsProvider: { [btc] })

        let unlockedTask2 = Task { await manager2.rescheduleAll(locked: false) }
        await gate2.waitUntilEntered()

        center2.onAdd = nil
        let cancelledGen2 = Task { await manager2.rescheduleAll(locked: true) }
        while center2.removeAllDeliveredCallCount < 1 {
            await Task.yield()
        }
        let authoritativeGen3 = Task { await manager2.rescheduleAll(locked: true) }
        while center2.removeAllDeliveredCallCount < 2 {
            await Task.yield()
        }
        cancelledGen2.cancel()

        await gate2.release()
        await unlockedTask2.value
        await cancelledGen2.value
        await authoritativeGen3.value

        XCTAssertEqual(center2.addedRequests.map(\.identifier), ["dca-coinbase-BTC"])
        let req = try XCTUnwrap(center2.addedRequests.first)
        XCTAssertEqual(req.content.title, "DCA Reminder")
        XCTAssertEqual(req.content.body, "You have a fund due for review")
        XCTAssertEqual(manager2.scheduledIdentifiers, ["dca-coinbase-BTC"])
        XCTAssertEqual(manager2.scheduledReminderCount, 1)
    }

    /// When an incremental replacement `add(_:)` fails for a previously scheduled fund,
    /// the surviving stale request must be explicitly removed from `center` immediately
    /// so it neither leaks stale details nor survives after the fund is later closed.
    func testFailedIncrementalReplacementRemovesStaleRequestAndDoesNotSurviveClosingFund() async {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let date1 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let date2 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 35, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: date1),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: date1),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        await manager.reconcile(now: now)
        XCTAssertEqual(Set(center.addedRequests.map(\.identifier)), ["dca-coinbase-BTC", "dca-coinbase-ETH"])

        // Fail incremental replacement for BTC.
        center.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                throw FakeNotificationCenter.AuthError()
            }
        }
        box.funds[0].entries[0].date = date2
        await manager.reconcile(now: now)

        // Immediately after failure, stale BTC request must be removed from center.
        XCTAssertEqual(center.addedRequests.map(\.identifier), ["dca-coinbase-ETH"],
                       "Failed incremental replacement must explicitly remove previous pending request")
        XCTAssertEqual(center.removedIdentifiers, [["dca-coinbase-BTC"]])
        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-ETH"])
        XCTAssertEqual(manager.scheduledReminderCount, 1)

        // Closing BTC afterward must leave only ETH pending in center.
        center.onAdd = nil
        box.funds[0].config.status = .closed
        await manager.reconcile(now: now)

        XCTAssertEqual(center.addedRequests.map(\.identifier), ["dca-coinbase-ETH"],
                       "Closed fund must not have a surviving stale notification after prior failed replacement")
        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-ETH"])
        XCTAssertEqual(manager.scheduledReminderCount, 1)
    }

    /// When a locked incremental replacement fails for a fund, its previous unmasked
    /// pending request must be explicitly removed immediately so unmasked copy never survives.
    func testFailedLockedIncrementalReplacementRemovesUnmaskedRequestImmediately() async throws {
        final class FundsBox { var funds: [FundData]; init(_ funds: [FundData]) { self.funds = funds } }
        let center = FakeNotificationCenter()
        center.authorizationStatusValue = .authorized
        let cal = Calendar.current
        let now = Date()
        let date1 = isoDateFormatter.string(from: cal.date(byAdding: .day, value: 30, to: now)!)
        let box = FundsBox([
            fund(platform: "coinbase", ticker: "BTC", type: .crypto, intervalDays: 7, lastEntryDate: date1),
            fund(platform: "coinbase", ticker: "ETH", type: .crypto, intervalDays: 14, lastEntryDate: date1),
        ])
        let manager = DCANotificationManager(center: center, isEnabled: true, fundsProvider: { box.funds })

        await manager.reconcile(now: now, locked: false)
        XCTAssertEqual(Set(center.addedRequests.map(\.identifier)), ["dca-coinbase-BTC", "dca-coinbase-ETH"])

        center.onAdd = { identifier in
            if identifier == "dca-coinbase-BTC" {
                throw FakeNotificationCenter.AuthError()
            }
        }
        await manager.reconcile(now: now, locked: true)

        XCTAssertEqual(center.addedRequests.map(\.identifier), ["dca-coinbase-ETH"],
                       "Failed locked replacement must remove previous unmasked BTC request immediately")
        let remaining = try XCTUnwrap(center.addedRequests.first)
        XCTAssertEqual(remaining.content.title, "DCA Reminder")
        XCTAssertEqual(remaining.content.body, "You have a fund due for review")
        XCTAssertEqual(manager.scheduledIdentifiers, ["dca-coinbase-ETH"])
        XCTAssertEqual(manager.scheduledReminderCount, 1)
    }
}

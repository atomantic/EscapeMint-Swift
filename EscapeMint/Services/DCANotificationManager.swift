import Foundation
import UserNotifications
import os

/// Handles notification tap responses — must be NSObject for UNUserNotificationCenterDelegate.
/// Set as delegate before any notifications can arrive (in EscapeMintApp.init).
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let fundId = userInfo[NotificationUserInfoKey.fundId] as? String
        if let fundId {
            Task { @MainActor in
                PendingFundLink.open(id: fundId)
            }
        }
        // Acknowledge delivery on the delegate callback before hopping to the
        // main actor; the non-Sendable completion must not cross actor domains.
        completionHandler()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }
}

/// Seam over the subset of `UNUserNotificationCenter` that `DCANotificationManager`
/// touches, so tests can inject a fake center (the system center can't be authorized
/// or inspected from a unit test). Production uses `SystemNotificationCenter`, a thin
/// pass-through to `UNUserNotificationCenter.current()`, so behavior is unchanged.
protocol NotificationScheduling: Sendable {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func currentAuthorizationStatus() async -> UNAuthorizationStatus
    func pendingNotificationRequestIdentifiers() async -> [String]
    func add(_ request: UNNotificationRequest) async throws
    func removeAllPendingNotificationRequests()
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
    func removeAllDeliveredNotifications()
}

/// Production seam: forwards every call to the real `UNUserNotificationCenter`.
struct SystemNotificationCenter: NotificationScheduling {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: options)
    }
    func currentAuthorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
    func pendingNotificationRequestIdentifiers() async -> [String] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier)
    }
    func add(_ request: UNNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(request)
    }
    func removeAllPendingNotificationRequests() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }
    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
    func removeAllDeliveredNotifications() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }
}

@MainActor @Observable
final class DCANotificationManager {
    static let shared = DCANotificationManager()

    /// Read-only summary of the DCA reminder schedule and ineligible funds for UI display.
    struct ScheduleMetadata: Equatable, Sendable {
        let reminderHour: Int
        let reminderMinute: Int
        let shiftsStocksToNextTradingDay: Bool
        let eligibleFundCount: Int
        let skippedClosedCount: Int
        let skippedCashCount: Int
        let skippedDerivativesCount: Int
        let skippedMissingIntervalCount: Int

        var skippedIneligibleFundCount: Int {
            skippedClosedCount + skippedCashCount + skippedDerivativesCount + skippedMissingIntervalCount
        }

        /// Localized fire time string (e.g. "9:00 AM").
        var formattedReminderTime: String {
            var components = DateComponents()
            components.hour = reminderHour
            components.minute = reminderMinute
            if let date = Calendar.current.date(from: components) {
                return date.formatted(date: .omitted, time: .shortened)
            }
            return "9:00 AM"
        }

        /// Human-readable description of the fixed local fire time and trading-day shift.
        var scheduleDescription: String {
            if shiftsStocksToNextTradingDay {
                return "Fires at \(formattedReminderTime) local time (next trading day for stocks)."
            }
            return "Fires at \(formattedReminderTime) local time."
        }

        /// Human-readable count of skipped ineligible funds, or `nil` when all funds are eligible.
        var skippedSummary: String? {
            let total = skippedIneligibleFundCount
            guard total > 0 else { return nil }
            let noun = total == 1 ? "fund" : "funds"
            return "\(total) \(noun) excluded (cash, derivatives, closed, or missing an interval)."
        }
    }

    static let defaultReminderHour = 9
    static let defaultReminderMinute = 0
    static let shiftsStocksToNextTradingDay = true
    nonisolated static let maxConcurrentAddOperations = 6

    private(set) var isAuthorized = false
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    var isPermissionDenied: Bool { authorizationStatus == .denied }
    private(set) var isEnabled: Bool
    private(set) var scheduledReminderCount = 0
    /// Set when a permission request was denied. SettingsView shows a toast
    /// and clears this to dismiss. Without it, a permission denial would
    /// leave the Toggle visually-on (optimistic binding flip) with no
    /// notifications actually scheduled.
    var permissionDeniedMessage: String?

    private nonisolated static let logger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "DCANotifications")
    private nonisolated static let categoryId = "DCA_REMINDER"

    /// Injected notification center (defaults to the real system center). Tests pass a
    /// fake to drive permission grant/denial and inspect scheduled requests.
    private let center: NotificationScheduling
    /// Source of funds for `rescheduleAll`. Defaults to the shared store; tests inject a
    /// fixed list so scheduling assertions don't depend on on-disk data.
    private let fundsProvider: @MainActor () -> [FundData]

    /// Where the "reminders on" preference persists. Tests inject a scratch suite so they
    /// never change the user's real setting.
    private let defaults: UserDefaults
    /// Reports whether biometric lock is enabled so notifications can redact sensitive
    /// fund details on the Lock Screen and Notification Center.
    private let isBiometricLockEnabled: @MainActor () -> Bool

    private init() {
        self.defaults = .standard
        self.center = SystemNotificationCenter()
        self.fundsProvider = { FundDataStore.shared.funds }
        self.isBiometricLockEnabled = { AuthManager.shared.isEnabled }
        self.isEnabled = UserDefaults.standard.bool(forKey: AppStorageKeys.dcaNotifications)
    }

    /// Test-only initializer: injects a notification-center seam and a fixed funds list.
    /// Production code always uses `shared`, which wires the real system center + store.
    init(center: NotificationScheduling,
         isEnabled: Bool = true,
         fundsProvider: @escaping @MainActor () -> [FundData] = { [] },
         defaults: UserDefaults = .standard,
         isBiometricLockEnabled: @escaping @MainActor () -> Bool = { false }) {
        self.defaults = defaults
        self.center = center
        self.fundsProvider = fundsProvider
        self.isBiometricLockEnabled = isBiometricLockEnabled
        self.isEnabled = isEnabled
    }

    #if os(macOS)
    nonisolated static let isMacOSPlatform = true
    #else
    nonisolated static let isMacOSPlatform = false
    #endif

    nonisolated static func settingsAppName(isMacOS: Bool = isMacOSPlatform) -> String {
        isMacOS ? "System Settings" : "Settings"
    }

    nonisolated static func permissionFailureMessage(
        status: UNAuthorizationStatus,
        isMacOS: Bool = isMacOSPlatform
    ) -> String {
        if status == .denied {
            return "Enable notifications in \(settingsAppName(isMacOS: isMacOS)) to use DCA reminders."
        }
        return "Couldn't enable DCA reminders right now. Please try again."
    }

    nonisolated static func permissionDeniedInlineMessage(isMacOS: Bool = isMacOSPlatform) -> String {
        "Notifications are turned off in \(settingsAppName(isMacOS: isMacOS)). Enable them to receive DCA reminders."
    }

    nonisolated static func openSettingsButtonTitle(isMacOS: Bool = isMacOSPlatform) -> String {
        "Open \(settingsAppName(isMacOS: isMacOS))"
    }

    private enum PermissionRequestOutcome {
        case granted
        case denied
        case failed
    }

    private func performPermissionRequest() async -> PermissionRequestOutcome {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .badge, .sound])
            isAuthorized = granted
            if granted {
                authorizationStatus = .authorized
                return .granted
            }
            return .denied
        } catch {
            Self.logger.error("Notification auth error: \(error.localizedDescription)")
            isAuthorized = false
            return .failed
        }
    }

    func setEnabled(_ enabled: Bool) async {
        if enabled {
            let outcome = await performPermissionRequest()
            guard outcome == .granted else {
                let status = await center.currentAuthorizationStatus()
                let resolvedStatus: UNAuthorizationStatus
                switch outcome {
                case .denied:
                    Self.logger.info("Notification permission denied")
                    resolvedStatus = status == .authorized ? .denied : status
                case .failed:
                    Self.logger.error("Notification permission request failed")
                    resolvedStatus = status == .denied ? .denied : (status == .authorized ? .notDetermined : status)
                case .granted:
                    resolvedStatus = .authorized
                }
                authorizationStatus = resolvedStatus
                isAuthorized = false
                isEnabled = false
                scheduledReminderCount = 0
                defaults.set(false, forKey: AppStorageKeys.dcaNotifications)
                permissionDeniedMessage = Self.permissionFailureMessage(status: resolvedStatus)
                return
            }
            authorizationStatus = .authorized
            isAuthorized = true
            isEnabled = true
            permissionDeniedMessage = nil
            defaults.set(true, forKey: AppStorageKeys.dcaNotifications)
            await rescheduleAll()
        } else {
            isEnabled = false
            permissionDeniedMessage = nil
            defaults.set(false, forKey: AppStorageKeys.dcaNotifications)
            cancelAll()
            let generation = rescheduleGeneration
            await drainActiveAddTask()
            guard generation == rescheduleGeneration, !isEnabled else { return }
            flushPostDrainClearIfOwned(generation: generation)
        }
    }

    func checkAuthorization(refreshPendingCount: Bool = true) async {
        let status = await center.currentAuthorizationStatus()
        authorizationStatus = status
        isAuthorized = status == .authorized
        if !isAuthorized {
            if isEnabled {
                isEnabled = false
                defaults.set(false, forKey: AppStorageKeys.dcaNotifications)
            }
            cancelAll()
            let generation = rescheduleGeneration
            await drainActiveAddTask()
            guard generation == rescheduleGeneration, !isAuthorized else { return }
            flushPostDrainClearIfOwned(generation: generation)
            return
        }
        guard refreshPendingCount else { return }
        if isEnabled {
            let ids = await center.pendingNotificationRequestIdentifiers()
            guard isEnabled, isAuthorized else {
                scheduledReminderCount = 0
                return
            }
            scheduledReminderCount = ids.filter { $0.hasPrefix("dca-") }.count
        } else {
            scheduledReminderCount = 0
        }
    }

    func cancelAll() {
        rescheduleGeneration &+= 1
        if let activeAddTask {
            activeAddTask.cancel()
            needsPostDrainClear = true
        }
        clearPendingState()
    }

    private func clearPendingState() {
        // DCA reminders are the only notifications this app schedules, so a full
        // clear is safe — and crucially this also removes requests scheduled in
        // a prior launch (the `pendingIdentifiers` in-memory array is empty on
        // a fresh launch, so the previous per-id removal would silently leak
        // stale reminders after the user toggles reminders off).
        center.removeAllPendingNotificationRequests()
        pendingIdentifiers = []
        scheduledReminderCount = 0
        appliedSchedule = nil
        appliedScheduleDay = nil
    }

    private struct ScheduledReminder: Equatable, Sendable {
        let identifier: String
        let title: String
        let body: String
        let fundId: String
        let fireDateComponents: DateComponents
    }

    func clearDeliveredNotifications() {
        center.removeAllDeliveredNotifications()
    }

    private var pendingIdentifiers: [String] = []
    private var rescheduleGeneration = 0
    /// Active in-flight `addReminders` task, if any. Cancelled whenever a newer
    /// generation supersedes it or `cancelAll()` is called, and drained before the
    /// next generation issues any `center` writes so stale in-flight XPC `add(_:)`
    /// calls cannot overwrite newer masked reminders or re-add removed/disabled ones.
    private var activeAddTask: Task<Set<String>, Never>?
    private var activeAddTaskGeneration = 0
    /// Set when stale in-flight writes (or unmasked requests during a lock transition)
    /// may exist in `center`, so if the superseding/cancelling generation exits via
    /// cancellation, disable, or authorization failure after draining under exact
    /// ownership, `center` is immediately cleared instead of waiting for later repair.
    private var needsPostDrainClear = false
    /// Last schedule successfully applied to `center` during this session. `nil` before
    /// the first full sync, after `cancelAll()`, or after a day rollover.
    private var appliedSchedule: [String: ScheduledReminder]?
    private var appliedScheduleDay: String?

    /// Identifiers of notifications scheduled in the current session. Exposed for tests
    /// to assert scheduling correctness; production code only mutates it internally.
    var scheduledIdentifiers: [String] { pendingIdentifiers }

    /// Read-only schedule metadata derived from the current portfolio snapshot:
    /// 9:00 AM local fire time, stock trading-day shift, and ineligible fund counts.
    var scheduleMetadata: ScheduleMetadata {
        Self.scheduleMetadata(for: fundsProvider())
    }

    static func scheduleMetadata(for funds: [FundData]) -> ScheduleMetadata {
        var eligible = 0
        var closed = 0
        var cash = 0
        var derivatives = 0
        var missingInterval = 0

        for fund in funds {
            if isTestPlatform(fund.platform) {
                continue
            }
            if fund.config.status == .closed {
                closed += 1
                continue
            }
            guard let fundType = fund.config.fund_type else {
                missingInterval += 1
                continue
            }
            if isCashFund(fundType) {
                cash += 1
                continue
            }
            if fundType == .derivatives {
                derivatives += 1
                continue
            }
            guard let intervalDays = fund.config.interval_days, intervalDays > 0 else {
                missingInterval += 1
                continue
            }
            eligible += 1
        }

        return ScheduleMetadata(
            reminderHour: defaultReminderHour,
            reminderMinute: defaultReminderMinute,
            shiftsStocksToNextTradingDay: shiftsStocksToNextTradingDay,
            eligibleFundCount: eligible,
            skippedClosedCount: closed,
            skippedCashCount: cash,
            skippedDerivativesCount: derivatives,
            skippedMissingIntervalCount: missingInterval
        )
    }

    /// Clears and rebuilds all pending reminders from scratch. Used when enabling
    /// reminders, after a day rollover, on biometric lock transitions, or when callers
    /// explicitly request a full reset.
    func rescheduleAll(now: Date = Date(), locked: Bool? = nil) async {
        rescheduleGeneration &+= 1
        let generation = rescheduleGeneration
        if let activeAddTask {
            activeAddTask.cancel()
            needsPostDrainClear = true
        }
        // Invalidate the cached schedule before awaiting any superseded in-flight
        // mutation so a cancelled successor can never leave dirty external state
        // falsely marked clean for the next incremental reconcile.
        appliedSchedule = nil
        appliedScheduleDay = nil

        let isLocked = locked ?? isBiometricLockEnabled()
        if isLocked {
            clearDeliveredNotifications()
            needsPostDrainClear = true
        }

        await drainActiveAddTask()
        guard generation == rescheduleGeneration else { return }
        if Task.isCancelled {
            flushPostDrainClearIfOwned(generation: generation)
            return
        }

        guard isEnabled else {
            flushPostDrainClearIfOwned(generation: generation)
            return
        }
        await checkAuthorization(refreshPendingCount: false)
        guard generation == rescheduleGeneration else { return }
        guard isAuthorized else {
            appliedSchedule = nil
            appliedScheduleDay = nil
            flushPostDrainClearIfOwned(generation: generation)
            return
        }

        if Task.isCancelled {
            flushPostDrainClearIfOwned(generation: generation)
            return
        }

        needsPostDrainClear = false
        clearPendingState()

        let desired = buildDesiredSchedule(now: now, isLocked: isLocked)
        let succeededIds = await runAddReminders(
            desired,
            generation: generation,
            successLogVerb: "Scheduled"
        )

        guard generation == rescheduleGeneration else { return }
        if Task.isCancelled {
            clearPendingState()
            return
        }
        var identifiers: [String] = []
        var applied: [String: ScheduledReminder] = [:]
        identifiers.reserveCapacity(succeededIds.count)
        applied.reserveCapacity(succeededIds.count)
        for entry in desired where succeededIds.contains(entry.identifier) {
            identifiers.append(entry.identifier)
            applied[entry.identifier] = entry
        }

        pendingIdentifiers = identifiers
        scheduledReminderCount = identifiers.count
        appliedSchedule = applied
        appliedScheduleDay = isoDateFormatter.string(from: now)
    }

    /// Post-recompute incremental reconciliation: skips notification IPC completely
    /// when the desired schedule matches the last applied schedule on the same day,
    /// and updates only added, modified, or removed identifiers when a subset changes.
    func reconcile(now: Date = Date(), locked: Bool? = nil) async {
        let isLocked = locked ?? isBiometricLockEnabled()
        if isLocked {
            clearDeliveredNotifications()
        }
        guard isEnabled else { return }

        let today = isoDateFormatter.string(from: now)
        // If another add batch is currently in flight, `center` may have diverged
        // from `appliedSchedule`. Delegate to `rescheduleAll` so the stale batch is
        // cancelled, drained, and replaced with an authoritative full sync.
        guard activeAddTask == nil, appliedScheduleDay == today, let previous = appliedSchedule else {
            await rescheduleAll(now: now, locked: isLocked)
            return
        }

        let desired = buildDesiredSchedule(now: now, isLocked: isLocked)
        let desiredMap = Dictionary(
            desired.map { ($0.identifier, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        if isAuthorized && desiredMap == previous {
            rescheduleGeneration &+= 1
            return
        }

        rescheduleGeneration &+= 1
        let generation = rescheduleGeneration

        await checkAuthorization(refreshPendingCount: false)
        guard generation == rescheduleGeneration else { return }
        guard isAuthorized else {
            appliedSchedule = nil
            appliedScheduleDay = nil
            return
        }

        if Task.isCancelled {
            if isLocked {
                clearPendingState()
            }
            return
        }
        guard desiredMap != previous else { return }

        let removedIds = previous.keys.filter { desiredMap[$0] == nil }.sorted()
        var nextApplied = previous

        // Invalidate the cached schedule before mutating `center` so an
        // interrupted or superseded incremental update can never leave
        // `appliedSchedule` falsely claiming the pre-mutation state is clean.
        appliedSchedule = nil
        appliedScheduleDay = nil

        if !removedIds.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: removedIds)
            for id in removedIds {
                nextApplied.removeValue(forKey: id)
            }
        }

        let entriesToAdd = desired.filter { previous[$0.identifier] != $0 }
        let succeededIds = await runAddReminders(
            entriesToAdd,
            generation: generation,
            successLogVerb: "Updated"
        )

        guard generation == rescheduleGeneration else { return }
        if Task.isCancelled {
            if isLocked {
                clearPendingState()
            }
            return
        }

        var failedReplacementIds: [String] = []
        for entry in entriesToAdd {
            if succeededIds.contains(entry.identifier) {
                nextApplied[entry.identifier] = entry
            } else {
                // If replacing an existing pending request failed, the previous request
                // may still survive in `center` (for example with unmasked copy or a
                // stale date for a fund that is later closed). Explicitly remove it so
                // `center` never diverges from `appliedSchedule`.
                if previous[entry.identifier] != nil {
                    failedReplacementIds.append(entry.identifier)
                }
                nextApplied.removeValue(forKey: entry.identifier)
            }
        }
        if !failedReplacementIds.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: failedReplacementIds)
        }

        appliedSchedule = nextApplied
        appliedScheduleDay = today
        pendingIdentifiers = desired.compactMap { nextApplied[$0.identifier] != nil ? $0.identifier : nil }
        scheduledReminderCount = pendingIdentifiers.count
    }

    private func flushPostDrainClearIfOwned(generation: Int) {
        guard generation == rescheduleGeneration, activeAddTask == nil, needsPostDrainClear else {
            return
        }
        needsPostDrainClear = false
        clearPendingState()
    }

    private func drainActiveAddTask() async {
        while let task = activeAddTask {
            let taskGen = activeAddTaskGeneration
            _ = await task.value
            if activeAddTaskGeneration == taskGen {
                activeAddTask = nil
            }
        }
    }

    private func runAddReminders(
        _ entries: [ScheduledReminder],
        generation: Int,
        successLogVerb: String
    ) async -> Set<String> {
        guard !entries.isEmpty, !Task.isCancelled else { return [] }
        let center = self.center
        let task = Task<Set<String>, Never> {
            await Self.addReminders(
                entries,
                using: center,
                successLogVerb: successLogVerb
            )
        }
        activeAddTask = task
        activeAddTaskGeneration = generation

        let succeededIds = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }

        if activeAddTaskGeneration == generation {
            activeAddTask = nil
        }
        if needsPostDrainClear && generation != rescheduleGeneration && activeAddTask == nil {
            needsPostDrainClear = false
            clearPendingState()
        }
        return succeededIds
    }

    private nonisolated static func addReminders(
        _ entries: [ScheduledReminder],
        using center: any NotificationScheduling,
        maxConcurrency: Int = maxConcurrentAddOperations,
        successLogVerb: String
    ) async -> Set<String> {
        guard !entries.isEmpty, !Task.isCancelled else { return [] }
        let concurrencyLimit = max(1, min(maxConcurrency, entries.count))
        var succeededIdentifiers = Set<String>()
        succeededIdentifiers.reserveCapacity(entries.count)

        await withTaskGroup(of: (String, Bool).self) { group in
            var nextIndex = 0
            while !Task.isCancelled, nextIndex < concurrencyLimit {
                let entry = entries[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard !Task.isCancelled else { return (entry.identifier, false) }
                    return await addReminder(entry, using: center, successLogVerb: successLogVerb)
                }
            }

            while let (identifier, succeeded) = await group.next() {
                if succeeded {
                    succeededIdentifiers.insert(identifier)
                }
                if !Task.isCancelled, nextIndex < entries.count {
                    let entry = entries[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        guard !Task.isCancelled else { return (entry.identifier, false) }
                        return await addReminder(entry, using: center, successLogVerb: successLogVerb)
                    }
                }
            }
        }

        return succeededIdentifiers
    }

    private nonisolated static func addReminder(
        _ entry: ScheduledReminder,
        using center: any NotificationScheduling,
        successLogVerb: String
    ) async -> (String, Bool) {
        let request = makeRequest(for: entry)
        do {
            try await center.add(request)
            logger.info("\(successLogVerb, privacy: .public) DCA notification for \(entry.fundId, privacy: .private)")
            return (entry.identifier, true)
        } catch {
            logger.error("Failed to schedule notification for \(entry.fundId, privacy: .private): \(error.localizedDescription)")
            return (entry.identifier, false)
        }
    }

    private func buildDesiredSchedule(now: Date, isLocked: Bool) -> [ScheduledReminder] {
        let funds = fundsProvider().filter {
            $0.config.status != .closed && !isTestPlatform($0.platform)
        }
        let calendar = Calendar.current
        var entries: [ScheduledReminder] = []

        for fund in funds {
            guard let intervalDays = fund.config.interval_days, intervalDays > 0 else { continue }
            guard let fundType = fund.config.fund_type, !isCashFund(fundType) else { continue }
            if fundType == .derivatives { continue }

            guard let fireDate = computeNextDCADate(fund: fund, intervalDays: intervalDays, now: now) else { continue }

            // Intentionally omit the recommended dollar amount — notification bodies render
            // on the lock screen and Notification Center without biometric auth, so leaking
            // a user's DCA size would expose PII. When biometric lock is enabled, also redact
            // ticker and brokerage platform names so system surfaces never expose holdings.
            let title = isLocked ? "DCA Reminder" : "DCA Reminder: \(fund.ticker.uppercased())"
            let body = isLocked
                ? "You have a fund due for review"
                : "Time to review your \(fund.ticker.uppercased()) position on \(fund.platform.capitalized)"
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
            entries.append(ScheduledReminder(
                identifier: "dca-\(fund.id)",
                title: title,
                body: body,
                fundId: fund.id,
                fireDateComponents: components
            ))
        }

        return entries
    }

    private nonisolated static func makeRequest(for entry: ScheduledReminder) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = entry.title
        content.body = entry.body
        content.sound = .default
        content.categoryIdentifier = Self.categoryId
        content.userInfo = [NotificationUserInfoKey.fundId: entry.fundId]

        let trigger = UNCalendarNotificationTrigger(dateMatching: entry.fireDateComponents, repeats: false)
        return UNNotificationRequest(identifier: entry.identifier, content: content, trigger: trigger)
    }

    func computeNextDCADate(fund: FundData, intervalDays: Int, now: Date = Date()) -> Date? {
        let calendar = Calendar.current
        let fundType = fund.config.fund_type

        if let lastEntry = fund.entries.last,
           let lastDate = isoDateFormatter.date(from: lastEntry.date) {
            let nextDate = calendar.date(byAdding: .day, value: intervalDays, to: lastDate) ?? now
            // The due day still counts until its 9 AM reminder has passed.
            if let reminder = reminderDate(onOrAfter: nextDate, fundType: fundType), reminder > now { return reminder }
        }
        // Overdue, or no entries: remind tomorrow.
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now
        return reminderDate(onOrAfter: tomorrow, fundType: fundType)
    }

    /// 9 AM on `date`, or for stock funds on the next trading day (skips weekends/holidays).
    private func reminderDate(onOrAfter date: Date, fundType: FundType?) -> Date? {
        atNineAM(nextTradingDay(from: date, fundType: fundType))
    }

    private func atNineAM(_ date: Date) -> Date? {
        var components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        components.hour = Self.defaultReminderHour
        components.minute = Self.defaultReminderMinute
        return Calendar.current.date(from: components)
    }
}

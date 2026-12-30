import SwiftUI

/// Persists snoozed alert IDs stamped with their local calendar date so overdue
/// reminders stay hidden for the rest of the day and automatically return the next day.
@MainActor @Observable
final class DismissedAlertsStore {
    static let shared = DismissedAlertsStore(
        notificationCenter: RuntimeEnvironment.isRunningUnitTests ? nil : .default
    )

    private(set) var dismissedIds: Set<String>
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storageKey: String
    @ObservationIgnored private let nowProvider: () -> Date
    @ObservationIgnored private let calendarProvider: () -> Calendar
    @ObservationIgnored private var dayChangeObserver: (any NSObjectProtocol)?
    @ObservationIgnored var onChange: ((Set<String>) -> Void)?

    init(
        defaults: UserDefaults = .standard,
        key: String = AppStorageKeys.dismissedAlerts,
        now: @escaping () -> Date = Date.init,
        calendar: @escaping () -> Calendar = { .current },
        notificationCenter: NotificationCenter? = nil
    ) {
        self.defaults = defaults
        self.storageKey = key
        self.nowProvider = now
        self.calendarProvider = calendar
        self.dismissedIds = Self.load(from: defaults, key: key, now: now(), calendar: calendar())

        if let notificationCenter {
            dayChangeObserver = notificationCenter.addObserver(
                forName: .NSCalendarDayChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        }
    }

    func setDismissedIds(_ ids: Set<String>) {
        guard ids != dismissedIds else { return }
        dismissedIds = ids
        Self.save(ids, to: defaults, key: storageKey, now: nowProvider(), calendar: calendarProvider())
        onChange?(dismissedIds)
    }

    @discardableResult
    func toggle(_ id: String) -> Bool {
        var updated = dismissedIds
        let snoozed = updated.insert(id).inserted
        if !snoozed {
            updated.remove(id)
        }
        setDismissedIds(updated)
        return snoozed
    }

    func dismiss(_ id: String) {
        var updated = dismissedIds
        updated.insert(id)
        setDismissedIds(updated)
    }

    func restore(_ id: String) {
        var updated = dismissedIds
        updated.remove(id)
        setDismissedIds(updated)
    }

    func restore(ids: some Sequence<String>) {
        var updated = dismissedIds
        updated.subtract(ids)
        setDismissedIds(updated)
    }

    /// Reloads snoozed IDs for the current calendar day, pruning any prior-day entries.
    /// Returns `true` when the active dismissed set changed.
    @discardableResult
    func refresh(now: Date? = nil, calendar: Calendar? = nil) -> Bool {
        let loaded = Self.load(
            from: defaults,
            key: storageKey,
            now: now ?? nowProvider(),
            calendar: calendar ?? calendarProvider()
        )
        guard loaded != dismissedIds else { return false }
        dismissedIds = loaded
        onChange?(dismissedIds)
        return true
    }

    func unsnoozedCount(for actionableFunds: [ActionableFund]) -> Int {
        Self.unsnoozedCount(for: actionableFunds, dismissedIds: dismissedIds)
    }

    nonisolated static func unsnoozedCount(
        for actionableFunds: [ActionableFund],
        dismissedIds: Set<String>
    ) -> Int {
        actionableFunds.reduce(0) { count, fund in
            count + (dismissedIds.contains(fund.id) ? 0 : 1)
        }
    }

    nonisolated static func calendarDayKey(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    nonisolated static func load(
        from defaults: UserDefaults = .standard,
        key: String = AppStorageKeys.dismissedAlerts,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Set<String> {
        guard let stored = defaults.dictionary(forKey: key) as? [String: String] else {
            return []
        }
        let today = calendarDayKey(for: now, calendar: calendar)
        let active = stored.filter { $0.value == today }
        if active.count != stored.count {
            if active.isEmpty {
                defaults.removeObject(forKey: key)
            } else {
                defaults.set(active, forKey: key)
            }
        }
        return Set(active.keys)
    }

    nonisolated static func save(
        _ ids: Set<String>,
        to defaults: UserDefaults = .standard,
        key: String = AppStorageKeys.dismissedAlerts,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        if ids.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        let today = calendarDayKey(for: now, calendar: calendar)
        var payload: [String: String] = [:]
        payload.reserveCapacity(ids.count)
        for id in ids {
            payload[id] = today
        }
        defaults.set(payload, forKey: key)
    }
}

struct ActionableFundsBanner: View {
    let actionableFunds: [ActionableFund]
    @Binding var dismissedIds: Set<String>
    @State private var showDismissed = false
    @State private var pendingStatusAnnouncement: String?
    @State private var statusAnnouncementToken = 0

    nonisolated static func visibleFunds(
        from actionableFunds: [ActionableFund],
        dismissedIds: Set<String>,
        showDismissed: Bool
    ) -> [ActionableFund] {
        showDismissed ? actionableFunds : actionableFunds.filter { !dismissedIds.contains($0.id) }
    }

    nonisolated static func headerCount(
        actionableFunds: [ActionableFund],
        dismissedIds: Set<String>,
        showDismissed: Bool
    ) -> Int {
        showDismissed
            ? actionableFunds.count
            : visibleFunds(from: actionableFunds, dismissedIds: dismissedIds, showDismissed: false).count
    }

    nonisolated static func headerTitle(count: Int) -> String {
        "\(count) fund\(count == 1 ? "" : "s") need\(count == 1 ? "s" : "") attention"
    }

    var visibleFunds: [ActionableFund] {
        Self.visibleFunds(from: actionableFunds, dismissedIds: dismissedIds, showDismissed: showDismissed)
    }

    var dismissedCount: Int {
        actionableFunds.filter { dismissedIds.contains($0.id) }.count
    }

    private var headerCount: Int {
        Self.headerCount(
            actionableFunds: actionableFunds,
            dismissedIds: dismissedIds,
            showDismissed: showDismissed
        )
    }

    private func announceStatus(_ message: String) {
        pendingStatusAnnouncement = message
        statusAnnouncementToken += 1
    }

    var body: some View {
        Group {
            if !visibleFunds.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "bell.badge.fill")
                            .foregroundStyle(.warningText)
                            .accessibilityHidden(true)
                        Text(Self.headerTitle(count: headerCount))
                            .font(.headline).foregroundStyle(.textPrimary)
                            .sectionHeading()
                        Spacer()
                        if dismissedCount > 0 {
                            Button {
                                showDismissed.toggle()
                                announceStatus(StatusAnnouncementFormatter.dismissedVisibilityChanged(
                                    showingDismissed: showDismissed,
                                    dismissedCount: dismissedCount
                                ))
                            } label: {
                                Text(showDismissed ? "Hide dismissed" : "Show \(dismissedCount) dismissed")
                                    .font(.caption2).foregroundStyle(.textSecondary)
                                    .minAccessibleTarget()
                            }
                            .buttonStyle(.accessiblePlain(enforceMinTarget: false))
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(visibleFunds) { af in
                                ActionableFundCard(actionableFund: af, isDismissed: dismissedIds.contains(af.id)) {
                                    let wasSnoozed = dismissedIds.insert(af.id).inserted
                                    if !wasSnoozed {
                                        dismissedIds.remove(af.id)
                                    }
                                    if dismissedCount == 0 { showDismissed = false }
                                    let remainingVisible = Self.visibleFunds(
                                        from: actionableFunds,
                                        dismissedIds: dismissedIds,
                                        showDismissed: false
                                    ).count
                                    announceStatus(StatusAnnouncementFormatter.alertToggled(
                                        ticker: af.fund.ticker,
                                        snoozed: wasSnoozed,
                                        remainingVisible: remainingVisible
                                    ))
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .cardStyle()
            }
        }
        .statusAnnouncement(of: statusAnnouncementToken) {
            pendingStatusAnnouncement
        }
    }
}

struct ActionableFundCard: View {
    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true
    let actionableFund: ActionableFund
    let isDismissed: Bool
    let onDismiss: () -> Void

    private var borderColor: Color {
        switch actionableFund.urgency {
        case .overdue: return .errorBorder
        case .dueToday: return .warningBorder
        case .upcoming: return .cautionBorder
        }
    }

    private var statusText: String {
        if actionableFund.needsCashDeposit { return "Deposit cash to start DCA" }
        switch actionableFund.urgency {
        case .overdue: return "\(actionableFund.daysOverdue)d overdue"
        case .dueToday: return "Due today"
        case .upcoming: return "Due in \(abs(actionableFund.daysOverdue))d"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            #if os(macOS)
            Button {
                NotificationCenter.default.postSelectFund(id: actionableFund.fund.id)
                NotificationCenter.default.postShowAddEntry(id: actionableFund.fund.id)
            } label: { cardContent }
            #else
            NavigationLink(value: FundDestination(fundId: actionableFund.fund.id, autoShowAddEntry: true)) {
                cardContent
            }
            #endif

            // Keep dismissal outside the link so it never opens the entry form.
            Button(action: onDismiss) {
                Image(systemName: isDismissed ? "arrow.uturn.backward" : "xmark")
                    .font(.caption).foregroundStyle(.textSecondary)
                    .minAccessibleTarget()
            }
            .accessibilityLabel("\(isDismissed ? "Restore" : "Dismiss") \(actionableFund.fund.ticker.uppercased()) reminder")
        }
        .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 6))
        .frame(minWidth: 160)
        .background(Color.bgCard)
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(borderColor, lineWidth: 1) }
        .clipShape(.rect(cornerRadius: 8))
    }

    @ViewBuilder
    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(actionableFund.fund.ticker.uppercased())
                    .font(.callout).fontWeight(.bold).foregroundStyle(.textPrimary)
                Text(actionableFund.fund.platform.capitalized)
                    .font(.caption).foregroundStyle(.textSecondary)
            }
            Text(statusText)
                .font(.caption.weight(.semibold)).foregroundStyle(actionableFund.needsCashDeposit ? Color.warningText : (actionableFund.daysOverdue > 0 ? .destructiveText : .textSecondary))
            if showInstruments, !actionableFund.needsCashDeposit, let last = actionableFund.fund.entries.last {
                Text("Last · \(formatTooltipDate(last.date))").font(.caption2).foregroundStyle(.textSecondary)
            }
            if !actionableFund.needsCashDeposit {
                Text("\(actionableFund.intervalDays)d interval")
                    .font(.caption2).foregroundStyle(.textSecondary)
            }
        }
        .padding([.leading, .vertical], 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

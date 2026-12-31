import os
import SwiftUI
import UniformTypeIdentifiers

struct AuditEntry: Identifiable, Sendable {
    let id: String
    let date: String
    let ticker: String
    let platform: String
    let fundId: String
    let value: Double
    let action: FundAction?
    let amount: Double?
    let dividend: Double?
    let cashInterest: Double?
    let expense: Double?
    let fee: Double?
    let notes: String?
    let fundType: FundType?

    init(
        id: String,
        date: String,
        ticker: String,
        platform: String,
        fundId: String,
        value: Double,
        action: FundAction?,
        amount: Double?,
        dividend: Double?,
        expense: Double?,
        notes: String?,
        cashInterest: Double? = nil,
        fee: Double? = nil,
        fundType: FundType? = nil
    ) {
        self.id = id
        self.date = date
        self.ticker = ticker
        self.platform = platform
        self.fundId = fundId
        self.value = value
        self.action = action
        self.amount = amount
        self.dividend = dividend
        self.cashInterest = cashInterest
        self.expense = expense
        self.fee = fee
        self.notes = notes
        self.fundType = fundType
    }

    /// Resolved interest matching the financial engine (`DerivativesAccumulator` for
    /// `.derivatives` funds; `FundAccumulator` for `.cash`, `.stock`, and `.crypto` funds)
    /// and `AuditTrailView.Report`.
    /// - `.derivatives`: only standalone `.INTEREST` `amount` contributes (nil `amount` and
    ///   inline `cashInterest` on any action return `nil`).
    /// - `.cash`, `.stock`, `.crypto`: inline `cashInterest` contributes across all actions.
    /// - `nil` (untyped legacy fixtures): `.INTEREST` uses `amount ?? cashInterest`; other
    ///   actions use `cashInterest`.
    /// Preserves negative values (e.g., margin interest charges) and returns `nil` when absent.
    var effectiveInterest: Double? {
        switch fundType {
        case .derivatives:
            return action == .INTEREST ? amount : nil
        case .cash, .stock, .crypto:
            return cashInterest
        case nil:
            return action == .INTEREST ? (amount ?? cashInterest) : cashInterest
        }
    }

    /// Resolved fee matching the financial engine (`DerivativesAccumulator` for `.derivatives`
    /// funds; `FundAccumulator` for `.cash`, `.stock`, and `.crypto` funds) and
    /// `AuditTrailView.Report`, normalized with `abs`.
    /// - `.derivatives`: `.FEE` uses `abs(amount)` (ignoring inline `fee`), `.BUY`/`.SELL` use
    ///   `abs(fee)`, and all other actions (such as `.HOLD` or `.DEPOSIT`) return `nil`.
    /// - `.cash`, `.stock`, `.crypto`: returns `nil` (`FundAccumulator` tracks `expense`).
    /// - `nil` (untyped legacy fixtures): `.FEE` uses `abs(amount)`; other actions use `abs(fee)`.
    var effectiveFee: Double? {
        switch fundType {
        case .derivatives:
            switch action {
            case .FEE:
                return amount.map(abs)
            case .BUY, .SELL:
                return fee.map(abs)
            default:
                return nil
            }
        case .cash, .stock, .crypto:
            return nil
        case nil:
            return action == .FEE ? amount.map(abs) : fee.map(abs)
        }
    }
}

struct AuditTrailView: View {
    private var store: FundDataStore { .shared }
    @State private var platformFilter: String? = nil
    @State private var actionFilter: FundAction? = nil
    @State private var searchModel = AuditTrailSearchModel()
    @State private var dateFrom: Date? = nil
    @State private var dateTo: Date? = nil
    @State private var sortColumn: SortColumn = .date
    @State private var sortDirection: SortDirection = .descending
    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true
    @State private var reportState = ReportState()
    @State private var recomputeNonce: Int = 0
    @State private var filterAnnouncementText: String? = nil
    @State private var filterAnnouncementToken: Int = 0
    @State private var csvExportCoordinator = AuditCSVExportCoordinator()
    @State private var activeBanner: BannerMessage? = nil
    @State private var auth = AuthManager.shared

    private var platforms: [String] { store.platforms }
    private var isAppLocked: Bool { auth.isEnabled && !auth.isUnlocked }

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var columnScaleMetric: CGFloat = 100

    private var columnScale: CGFloat { columnScaleMetric / 100 }

    static let tickerDebounceDelay: Duration = .milliseconds(200)

    enum SortColumn: String, CaseIterable, Identifiable, Equatable, Sendable {
        case date = "Date"
        case fund = "Fund"
        case platform = "Platform"
        case value = "Value"
        case action = "Action"
        case amount = "Amount"
        case dividend = "Dividend"
        case interest = "Interest"
        case expense = "Expense"
        case fee = "Fee"

        var id: String { rawValue }

        /// Default sort direction when switching to this column.
        var defaultDirection: SortDirection {
            switch self {
            case .date, .value, .amount, .dividend, .interest, .expense, .fee:
                return .descending
            case .fund, .platform, .action:
                return .ascending
            }
        }
    }

    enum SortDirection: String, Equatable, Sendable {
        case ascending
        case descending

        var toggled: SortDirection {
            self == .ascending ? .descending : .ascending
        }

        var accessibilityValue: String {
            self == .ascending ? "Ascending" : "Descending"
        }

        var indicatorSymbol: String {
            self == .ascending ? "\u{25B2}" : "\u{25BC}"
        }
    }

    struct FilterKey: Equatable, Sendable {
        let revision: Int
        let platform: String?
        let action: FundAction?
        let ticker: String
        let dateFrom: Date?
        let dateTo: Date?
        let sortColumn: SortColumn
        let sortDirection: SortDirection

        init(
            revision: Int,
            platform: String?,
            action: FundAction?,
            ticker: String,
            dateFrom: Date?,
            dateTo: Date?,
            sortColumn: SortColumn = .date,
            sortDirection: SortDirection = .descending
        ) {
            self.revision = revision
            self.platform = platform
            self.action = action
            self.ticker = ticker
            self.dateFrom = dateFrom
            self.dateTo = dateTo
            self.sortColumn = sortColumn
            self.sortDirection = sortDirection
        }

        func hasSameFilters(as other: FilterKey) -> Bool {
            platform == other.platform
                && action == other.action
                && ticker == other.ticker
                && dateFrom == other.dateFrom
                && dateTo == other.dateTo
        }

        func hasSameSort(as other: FilterKey) -> Bool {
            sortColumn == other.sortColumn
                && sortDirection == other.sortDirection
        }
    }

    private struct ComputeTaskID: Equatable {
        let key: FilterKey
        let nonce: Int
    }

    struct ReportState: Sendable {
        private(set) var completedKey: FilterKey?
        private(set) var completedReport: Report?

        /// Returns the completed report only when it matches the currently visible
        /// filter, sort, and store revision state.
        func currentReport(for visibleKey: FilterKey) -> Report? {
            guard completedKey == visibleKey else { return nil }
            return completedReport
        }

        /// Returns the settled report when it matches `visibleKey`, or retains the
        /// last completed report while a subsequent recomputation is pending.
        /// Returns `nil` only before the first report finishes.
        func displayedReport(for visibleKey: FilterKey) -> Report? {
            currentReport(for: visibleKey) ?? completedReport
        }

        /// Returns entries eligible for CSV export only when the completed report
        /// strictly matches `visibleKey` and contains at least one entry.
        /// Returns `nil` during initial load, while stale during debounce/recomputation,
        /// or when the settled report is empty.
        func exportableEntries(for visibleKey: FilterKey) -> [AuditEntry]? {
            guard let report = currentReport(for: visibleKey), !report.entries.isEmpty else {
                return nil
            }
            return report.entries
        }

        /// True while waiting for initial computation, ticker debounce, or off-main
        /// recomputation to settle for `visibleKey`.
        func isUpdating(for visibleKey: FilterKey) -> Bool {
            currentReport(for: visibleKey) == nil
        }

        /// True when a previously completed report is being displayed while a newer
        /// filter, sort, or store revision computation is pending.
        func isRefreshing(for visibleKey: FilterKey) -> Bool {
            hasCompletedOnce && isUpdating(for: visibleKey)
        }

        /// Distinguishes initial load from subsequent filter/revision updates.
        var hasCompletedOnce: Bool {
            completedReport != nil
        }

        /// Publishes a computed report only when its captured `key` still matches
        /// `currentVisibleKey`. Returns `true` if published, `false` if discarded.
        @discardableResult
        mutating func publish(
            _ report: Report,
            for key: FilterKey,
            currentVisibleKey: FilterKey
        ) -> Bool {
            guard key == currentVisibleKey else { return false }
            completedKey = key
            completedReport = report
            return true
        }
    }

    @MainActor
    static func makeFilterKey(
        store: FundDataStore,
        platform: String? = nil,
        action: FundAction? = nil,
        ticker: String = "",
        dateFrom: Date? = nil,
        dateTo: Date? = nil,
        sortColumn: SortColumn = .date,
        sortDirection: SortDirection = .descending
    ) -> FilterKey {
        FilterKey(
            revision: store.auditContentVersion,
            platform: platform,
            action: action,
            ticker: ticker,
            dateFrom: dateFrom,
            dateTo: dateTo,
            sortColumn: sortColumn,
            sortDirection: sortDirection
        )
    }

    private var computeFilterKey: FilterKey {
        Self.makeFilterKey(
            store: store,
            platform: platformFilter,
            action: actionFilter,
            ticker: searchModel.settledQuery,
            dateFrom: dateFrom,
            dateTo: dateTo,
            sortColumn: sortColumn,
            sortDirection: sortDirection
        )
    }

    private var computeTaskID: ComputeTaskID {
        ComputeTaskID(key: computeFilterKey, nonce: recomputeNonce)
    }

    /// Rows and totals share the same complete filter result, even when the
    /// history is longer than the number of rows rendered on screen.
    struct Report: Sendable {
        var entries: [AuditEntry] = []
        var buys = 0.0
        var sells = 0.0
        var deposits = 0.0
        var withdrawals = 0.0
        var funding = 0.0
        var fundingInflows = 0.0
        var fundingOutflows = 0.0
        var interest = 0.0
        var rebates = 0.0
        var dividends = 0.0
        var cashInterest = 0.0
        var expenses = 0.0
        var fees = 0.0

        var inflows: Double { buys + deposits + fundingInflows }
        var outflows: Double { sells + withdrawals + fundingOutflows }
        var netFlow: Double { inflows - outflows }
        var totalIncome: Double { dividends + cashInterest + interest + rebates }
        var totalCosts: Double { expenses + fees }

        init(
            _ source: [AuditEntry],
            platform: String? = nil,
            action: FundAction? = nil,
            ticker: String = "",
            from: String? = nil,
            to: String? = nil,
            sortColumn: SortColumn = .date,
            sortDirection: SortDirection = .descending
        ) {
            for entry in source {
                if let platform, entry.platform != platform { continue }
                if let action, (entry.action ?? .HOLD) != action { continue }
                if !ticker.isEmpty {
                    let matchesTicker = entry.ticker.localizedCaseInsensitiveContains(ticker)
                    let matchesNotes = entry.notes?.localizedCaseInsensitiveContains(ticker) ?? false
                    if !matchesTicker && !matchesNotes { continue }
                }
                if let from, entry.date < from { continue }
                if let to, entry.date > to { continue }
                entries.append(entry)
                let amt = entry.amount ?? 0
                switch entry.action {
                case .BUY:
                    buys += amt
                case .SELL:
                    sells += amt
                case .DEPOSIT:
                    deposits += abs(amt)
                case .WITHDRAW:
                    withdrawals += abs(amt)
                case .FUNDING:
                    funding += amt
                    if amt >= 0 {
                        fundingInflows += amt
                    } else {
                        fundingOutflows += -amt
                    }
                case .REBATE:
                    rebates += amt
                case .HOLD, .MARGIN, .INTEREST, .FEE, nil:
                    break
                }
                switch entry.fundType {
                case .derivatives:
                    if entry.action == .INTEREST {
                        interest += entry.effectiveInterest ?? 0
                    }
                case .cash, .stock, .crypto:
                    cashInterest += entry.effectiveInterest ?? 0
                case nil:
                    if entry.action == .INTEREST, entry.amount != nil {
                        interest += entry.effectiveInterest ?? 0
                    } else {
                        cashInterest += entry.effectiveInterest ?? 0
                    }
                }
                dividends += entry.dividend ?? 0
                expenses += entry.expense ?? 0
                fees += entry.effectiveFee ?? 0
            }
            Self.sortEntries(&entries, by: sortColumn, direction: sortDirection)
        }

        /// Returns a copy of this report with `entries` re-ordered for `column` and
        /// `direction` without re-filtering or re-aggregating totals.
        func resorted(by column: SortColumn, direction: SortDirection) -> Report {
            var copy = self
            Self.sortEntries(&copy.entries, by: column, direction: direction)
            return copy
        }

        /// Sorts `entries` in place using deduplicated localized collation ranks for string
        /// columns (preserving exact `localizedCaseInsensitiveCompare` ordering and tie-breaks)
        /// and skipping `O(N log N)` work when the array already satisfies the target order.
        static func sortEntries(
            _ entries: inout [AuditEntry],
            by column: SortColumn,
            direction: SortDirection
        ) {
            guard entries.count > 1 else { return }

            var alreadySorted = true
            for index in 1..<entries.count where Self.compareEntries(
                entries[index],
                entries[index - 1],
                by: column,
                direction: direction
            ) {
                alreadySorted = false
                break
            }
            guard !alreadySorted else { return }

            let ascending = direction == .ascending
            switch column {
            case .fund, .platform:
                let snapshot = entries
                let keyPath: KeyPath<AuditEntry, String> = column == .fund ? \.ticker : \.platform
                let rankMap = Self.localizedCollationRanks(for: snapshot, keyPath: keyPath)
                let ranks = snapshot.map { rankMap[$0[keyPath: keyPath]] ?? 0 }
                var indices = Array(snapshot.indices)
                indices.sort { lhsIndex, rhsIndex in
                    let lhsRank = ranks[lhsIndex]
                    let rhsRank = ranks[rhsIndex]
                    if lhsRank != rhsRank {
                        return ascending ? lhsRank < rhsRank : lhsRank > rhsRank
                    }
                    let lhs = snapshot[lhsIndex]
                    let rhs = snapshot[rhsIndex]
                    if lhs.date != rhs.date {
                        return lhs.date > rhs.date
                    }
                    return lhs.id < rhs.id
                }
                entries = indices.map { snapshot[$0] }

            case .date, .value, .action, .amount, .dividend, .interest, .expense, .fee:
                entries.sort { lhs, rhs in
                    Self.compareEntries(lhs, rhs, by: column, direction: direction)
                }
            }
        }

        /// Computes locale-aware, case-insensitive collation equivalence-class ranks for
        /// the unique strings at `keyPath`. Strings that compare `.orderedSame` under
        /// `localizedCaseInsensitiveCompare` receive identical ranks, preserving exact
        /// localized collation order and deterministic `date`/`id` tie-breaks while
        /// reducing ICU comparisons from `O(N log N)` to `O(K log K)` over unique values.
        private static func localizedCollationRanks(
            for entries: [AuditEntry],
            keyPath: KeyPath<AuditEntry, String>
        ) -> [String: Int] {
            var unique: [String] = []
            var seen: Set<String> = []
            for entry in entries {
                let value = entry[keyPath: keyPath]
                if seen.insert(value).inserted {
                    unique.append(value)
                }
            }
            guard !unique.isEmpty else { return [:] }
            unique.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            var ranks: [String: Int] = Dictionary(minimumCapacity: unique.count)
            var currentRank = 0
            ranks[unique[0]] = currentRank
            for index in 1..<unique.count {
                if unique[index - 1].localizedCaseInsensitiveCompare(unique[index]) != .orderedSame {
                    currentRank += 1
                }
                ranks[unique[index]] = currentRank
            }
            return ranks
        }

        /// Deterministic comparator across all sortable audit columns.
        /// Optional numeric columns (`amount`, `dividend`, `interest`, `expense`, `fee`)
        /// place `nil` entries last regardless of direction; ties break by date descending then `id`.
        static func compareEntries(
            _ lhs: AuditEntry,
            _ rhs: AuditEntry,
            by column: SortColumn,
            direction: SortDirection
        ) -> Bool {
            let ascending = direction == .ascending
            switch column {
            case .date:
                if lhs.date != rhs.date {
                    return ascending ? lhs.date < rhs.date : lhs.date > rhs.date
                }
            case .fund:
                if lhs.ticker != rhs.ticker {
                    let order = lhs.ticker.localizedCaseInsensitiveCompare(rhs.ticker)
                    if order != .orderedSame {
                        return ascending ? order == .orderedAscending : order == .orderedDescending
                    }
                }
            case .platform:
                if lhs.platform != rhs.platform {
                    let order = lhs.platform.localizedCaseInsensitiveCompare(rhs.platform)
                    if order != .orderedSame {
                        return ascending ? order == .orderedAscending : order == .orderedDescending
                    }
                }
            case .value:
                if lhs.value != rhs.value {
                    return ascending ? lhs.value < rhs.value : lhs.value > rhs.value
                }
            case .action:
                let lhsAction = (lhs.action ?? .HOLD).rawValue
                let rhsAction = (rhs.action ?? .HOLD).rawValue
                if lhsAction != rhsAction {
                    return ascending ? lhsAction < rhsAction : lhsAction > rhsAction
                }
            case .amount:
                if let ordered = compareOptionalDouble(lhs.amount, rhs.amount, ascending: ascending) {
                    return ordered
                }
            case .dividend:
                if let ordered = compareOptionalDouble(lhs.dividend, rhs.dividend, ascending: ascending) {
                    return ordered
                }
            case .interest:
                if let ordered = compareOptionalDouble(lhs.effectiveInterest, rhs.effectiveInterest, ascending: ascending) {
                    return ordered
                }
            case .expense:
                if let ordered = compareOptionalDouble(lhs.expense, rhs.expense, ascending: ascending) {
                    return ordered
                }
            case .fee:
                if let ordered = compareOptionalDouble(lhs.effectiveFee, rhs.effectiveFee, ascending: ascending) {
                    return ordered
                }
            }

            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            return lhs.id < rhs.id
        }

        private static func compareOptionalDouble(
            _ lhs: Double?,
            _ rhs: Double?,
            ascending: Bool
        ) -> Bool? {
            switch (lhs, rhs) {
            case let (left?, right?):
                if left != right {
                    return ascending ? left < right : left > right
                }
                return nil
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return nil
            }
        }
    }

    private var hasActiveFilters: Bool {
        platformFilter != nil
            || actionFilter != nil
            || searchModel.hasQueryText
            || !searchModel.settledQuery.isEmpty
            || dateFrom != nil
            || dateTo != nil
    }

    private var isDateRangeInverted: Bool {
        Self.isDateRangeInverted(from: dateFrom, to: dateTo)
    }

    /// Default `From` date from an already-resolved earliest entry date (or `nil` when
    /// no valid entry dates exist), falling back to 30 days before `dateTo` (or
    /// `referenceDate`) and clamped to `dateTo` when set.
    static func defaultFromDate(
        earliestEntryDate: Date?,
        dateTo: Date? = nil,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        let anchor = dateTo ?? referenceDate
        let fallback = calendar.date(byAdding: .day, value: -30, to: anchor) ?? anchor
        return clampedFromDate(earliestEntryDate ?? fallback, dateTo: dateTo)
    }

    /// True while the store has not finished initial loading so enabling the `From`
    /// filter cannot silently fall back to 30 days before fund entries are loaded.
    @MainActor
    static func isFromDateFilterDisabled(for store: FundDataStore) -> Bool {
        !store.isLoaded
    }

    /// Default `From` date using exact current store earliest-date metadata keyed by
    /// `auditContentVersion`, without materializing `[AuditEntry]` or consulting a
    /// stale/filtered report.
    @MainActor
    static func defaultFromDate(
        for store: FundDataStore,
        dateTo: Date? = nil,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        defaultFromDate(
            earliestEntryDate: store.earliestAuditEntryDate,
            dateTo: dateTo,
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    /// Default `From` date when the user enables the start-date filter: earliest valid
    /// ISO date in `entries`, falling back to 30 days before `dateTo` (or `referenceDate`),
    /// and clamped to `dateTo` when set.
    static func defaultFromDate(
        for entries: [AuditEntry],
        dateTo: Date? = nil,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        var earliestCanonical: String?
        var earliestNonCanonical: Date?

        for entry in entries {
            if parseISODateComponents(entry.date) != nil {
                if let current = earliestCanonical {
                    if entry.date < current {
                        earliestCanonical = entry.date
                    }
                } else {
                    earliestCanonical = entry.date
                }
            } else {
                let parsed = parseISODate(entry.date, fallback: .distantFuture)
                if parsed != .distantFuture {
                    if let current = earliestNonCanonical {
                        if parsed < current {
                            earliestNonCanonical = parsed
                        }
                    } else {
                        earliestNonCanonical = parsed
                    }
                }
            }
        }

        let earliest: Date?
        if let earliestCanonical {
            let canonicalDate = parseISODate(earliestCanonical, fallback: .distantFuture)
            if canonicalDate != .distantFuture {
                if let earliestNonCanonical {
                    earliest = min(canonicalDate, earliestNonCanonical)
                } else {
                    earliest = canonicalDate
                }
            } else {
                earliest = earliestNonCanonical
            }
        } else {
            earliest = earliestNonCanonical
        }

        return defaultFromDate(
            earliestEntryDate: earliest,
            dateTo: dateTo,
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    /// Default `To` date when the user enables the end-date filter, clamped so it never
    /// precedes `dateFrom`.
    static func defaultToDate(dateFrom: Date? = nil, referenceDate: Date = Date()) -> Date {
        clampedToDate(referenceDate, dateFrom: dateFrom)
    }

    static func clampedFromDate(_ date: Date, dateTo: Date?) -> Date {
        guard let dateTo else { return date }
        return min(date, dateTo)
    }

    static func clampedToDate(_ date: Date, dateFrom: Date?) -> Date {
        guard let dateFrom else { return date }
        return max(date, dateFrom)
    }

    static func isDateRangeInverted(from dateFrom: Date?, to dateTo: Date?) -> Bool {
        guard let dateFrom, let dateTo else { return false }
        return isoDateFormatter.string(from: dateFrom) > isoDateFormatter.string(from: dateTo)
    }

    /// Debounces a ticker query by `delay`, returning immediately for empty strings
    /// so clearing filters has no lag, and returning `nil` if cancelled while waiting.
    static func debouncedQuery(
        for query: String,
        delay: Duration = tickerDebounceDelay
    ) async -> String? {
        if query.isEmpty { return "" }
        do {
            try await Task.sleep(for: delay)
        } catch {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        return query
    }

    /// Filters, aggregates, and sorts audit entries off the main actor, discarding stale
    /// results if the calling task was cancelled before completion.
    static func computeReportOffMain(
        entries: [AuditEntry],
        platform: String? = nil,
        action: FundAction? = nil,
        ticker: String = "",
        from: String? = nil,
        to: String? = nil,
        sortColumn: SortColumn = .date,
        sortDirection: SortDirection = .descending
    ) async -> Report? {
        let computed = await Task.detached(priority: .userInitiated) {
            Report(
                entries,
                platform: platform,
                action: action,
                ticker: ticker,
                from: from,
                to: to,
                sortColumn: sortColumn,
                sortDirection: sortDirection
            )
        }.value
        guard !Task.isCancelled else { return nil }
        return computed
    }

    /// Re-sorts an already-filtered audit report off the main actor without re-running
    /// filtering or total aggregation, discarding stale results if cancelled.
    static func resortReportOffMain(
        _ report: Report,
        sortColumn: SortColumn,
        sortDirection: SortDirection
    ) async -> Report? {
        let resorted = await Task.detached(priority: .userInitiated) {
            report.resorted(by: sortColumn, direction: sortDirection)
        }.value
        guard !Task.isCancelled else { return nil }
        return resorted
    }

    /// Loads a version-bound audit entry snapshot from `store` and computes a report
    /// for `capturedKey`. Returns `nil` if cancelled or if `auditContentVersion` advanced
    /// away from `capturedKey.revision` before or during computation, preventing newer
    /// entries from publishing under an older key.
    @MainActor
    static func loadAndComputeReport(
        from store: FundDataStore,
        for capturedKey: FilterKey
    ) async -> Report? {
        guard let snapshot = await store.loadAuditEntriesSnapshot(),
              !Task.isCancelled,
              snapshot.version == capturedKey.revision,
              store.auditContentVersion == capturedKey.revision else {
            return nil
        }
        let fromStr = capturedKey.dateFrom.map { isoDateFormatter.string(from: $0) }
        let toStr = capturedKey.dateTo.map { isoDateFormatter.string(from: $0) }
        guard let computed = await computeReportOffMain(
            entries: snapshot.entries,
            platform: capturedKey.platform,
            action: capturedKey.action,
            ticker: capturedKey.ticker,
            from: fromStr,
            to: toStr,
            sortColumn: capturedKey.sortColumn,
            sortDirection: capturedKey.sortDirection
        ) else {
            return nil
        }
        guard !Task.isCancelled,
              store.auditContentVersion == capturedKey.revision else {
            return nil
        }
        return computed
    }

    /// Reuses `reportState.completedReport` when only sort order changed for the current
    /// `auditContentVersion` and filter set; otherwise loads a version-bound audit entry
    /// snapshot from `store` and recomputes filtering, aggregation, and sorting off-main.
    /// Returns `nil` if cancelled or if `store.auditContentVersion` advances away from
    /// `capturedKey.revision` before or during off-main work.
    @MainActor
    static func computeOrResortReport(
        from store: FundDataStore,
        reportState: ReportState,
        for capturedKey: FilterKey
    ) async -> Report? {
        guard !Task.isCancelled,
              store.auditContentVersion == capturedKey.revision else {
            return nil
        }
        if let completedKey = reportState.completedKey,
           let completedReport = reportState.completedReport,
           completedKey.revision == capturedKey.revision,
           completedKey.hasSameFilters(as: capturedKey) {
            guard let resorted = await resortReportOffMain(
                completedReport,
                sortColumn: capturedKey.sortColumn,
                sortDirection: capturedKey.sortDirection
            ) else {
                return nil
            }
            guard !Task.isCancelled,
                  store.auditContentVersion == capturedKey.revision else {
                return nil
            }
            return resorted
        }
        return await loadAndComputeReport(from: store, for: capturedKey)
    }

    // MARK: - CSV Serialization

    private nonisolated static let csvPOSIXLocale = Locale(identifier: "en_US_POSIX")

    nonisolated static let csvHeaders = [
        "Date", "Fund", "Platform", "Value", "Action",
        "Amount", "Dividend", "Expense", "Notes", "Interest", "Fee",
    ]

    /// Serializes the displayed (filtered and sorted) audit entries as RFC 4180 CSV
    /// with CRLF line endings, POSIX decimal formatting, and spreadsheet formula-injection
    /// neutralization on text cells.
    /// Raw `Amount`, `Interest` (`cashInterest`), and `Fee` (`fee`) columns are preserved
    /// verbatim alongside `Action` so existing CSV consumers aggregating `Action`/`Amount`
    /// with `Interest`/`Fee` do not double-count standalone `.INTEREST`/`.FEE` rows.
    nonisolated static func serializeCSV(_ entries: [AuditEntry]) -> String {
        var lines: [String] = []
        lines.reserveCapacity(entries.count + 1)
        lines.append(csvHeaders.joined(separator: ","))
        for entry in entries {
            let fields = [
                csvEscapeTextCell(entry.date),
                csvEscapeTextCell(entry.ticker.uppercased()),
                csvEscapeTextCell(entry.platform.capitalized),
                formatCSVNumber(entry.value),
                csvEscapeTextCell((entry.action ?? .HOLD).rawValue),
                entry.amount.map(formatCSVNumber) ?? "",
                entry.dividend.map(formatCSVNumber) ?? "",
                entry.expense.map(formatCSVNumber) ?? "",
                csvEscapeTextCell(entry.notes ?? ""),
                entry.cashInterest.map(formatCSVNumber) ?? "",
                entry.fee.map(formatCSVNumber) ?? "",
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Escapes a text cell per RFC 4180 and neutralizes spreadsheet formula injection
    /// by prefixing cells whose first non-space scalar is `=`, `+`, `-`, `@`, `\t`, or `\r`
    /// with a leading single quote.
    nonisolated static func csvEscapeTextCell(_ value: String) -> String {
        var sanitized = value
        if let firstNonSpace = sanitized.unicodeScalars.first(where: { $0 != " " }) {
            switch firstNonSpace.value {
            case 0x3D, 0x2B, 0x2D, 0x40, 0x09, 0x0D:
                sanitized = "'" + sanitized
            default:
                break
            }
        }
        let needsQuotes = sanitized.unicodeScalars.contains { scalar in
            let code = scalar.value
            return code == 0x2C // ','
                || code == 0x22 // '"'
                || code == 0x0A // '\n'
                || code == 0x0D // '\r'
        }
        guard needsQuotes else { return sanitized }
        return "\"" + sanitized.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Formats a finite numeric field using POSIX decimal notation while preserving
    /// configured up-to-8-digit dollar precision (stripping trailing zeros and normalizing `-0`).
    /// Non-finite values (`NaN`, `±infinity`) serialize as an empty cell.
    nonisolated static func formatCSVNumber(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let normalized = value == 0 ? 0.0 : value
        var formatted = String(format: "%.8f", locale: csvPOSIXLocale, normalized)
        if formatted.contains(".") {
            while formatted.last == "0" {
                formatted.removeLast()
            }
            if formatted.last == "." {
                formatted.removeLast()
            }
        }
        return formatted == "-0" ? "0" : formatted
    }

    nonisolated static func defaultCSVFilename(referenceDate: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = csvPOSIXLocale
        return "escapemint-audit-trail-\(formatter.string(from: referenceDate)).csv"
    }

    nonisolated static func writeTemporaryCSV(
        for entries: [AuditEntry],
        filename: String = defaultCSVFilename()
    ) throws -> URL {
        let csv = serializeCSV(entries)
        let url = FileManager.default.temporaryDirectory
            .appending(path: "\(UUID().uuidString)-\(filename)", directoryHint: .notDirectory)
        guard let data = csv.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    nonisolated static func writeCSVAtomically(from sourceURL: URL, to destinationURL: URL) throws {
        try FileExportCoordinator.writeFileAtomically(from: sourceURL, to: destinationURL)
    }

    var body: some View {
        let filterKey = computeFilterKey
        let displayedReport = reportState.displayedReport(for: filterKey)
        let isRefreshing = reportState.isRefreshing(for: filterKey)
            || (reportState.hasCompletedOnce && searchModel.isDebouncing)
        let isExportDisabled = searchModel.isDebouncing
            || reportState.exportableEntries(for: filterKey) == nil
            || csvExportCoordinator.isExporting
            || isAppLocked
        Group {
            #if os(macOS)
            VStack(alignment: .leading, spacing: 10) {
                // Header
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Audit Trail")
                            .font(.largeTitle).fontWeight(.bold).foregroundStyle(.textPrimary)
                            .sectionHeading()
                        Text("\(store.totalAuditEntryCount) total entries")
                            .font(.subheadline).foregroundStyle(.textSecondary)
                    }
                    Spacer()
                    updatingBadge(isVisible: isRefreshing)
                    Button {
                        exportCurrentCSV()
                    } label: {
                        Label("Export CSV", systemImage: "square.and.arrow.up")
                            .minAccessibleTarget()
                    }
                    .buttonStyle(.bordered)
                    .disabled(isExportDisabled)
                    .accessibilityHint("Exports the currently filtered and sorted audit entries as a CSV file")
                }

                // Stats Cards
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 3 : 6),
                    spacing: 8
                ) {
                    statsCards(displayedReport)
                }

                if showInstruments, let report = displayedReport, report.inflows > 0 || report.outflows > 0 {
                    ValueComparison(label: "Inflows", amount: report.inflows, referenceLabel: "Outflows", reference: report.outflows, showAmounts: false)
                        .padding(.horizontal, 6)
                }

                // Filters
                macFilters(isRefreshing: isRefreshing)

                // Entries
                if let report = displayedReport {
                    if report.entries.isEmpty {
                        emptyStateCard
                        Spacer(minLength: 0)
                    } else {
                        AuditTrailEntriesTableView(
                            completedKey: reportState.completedKey,
                            entries: report.entries,
                            sortColumn: sortColumn,
                            sortDirection: sortDirection,
                            columnScale: columnScale,
                            isAccessibilitySize: typeSize.isAccessibilitySize,
                            onToggleSort: { toggleSort($0) },
                            onSelectFund: { NotificationCenter.default.postSelectFund(id: $0) }
                        )
                        .equatable()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    loadingEntriesView
                    Spacer(minLength: 0)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            #else
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    // Stats Cards
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                        statsCards(displayedReport)
                    }

                    if showInstruments, let report = displayedReport, report.inflows > 0 || report.outflows > 0 {
                        ValueComparison(label: "Inflows", amount: report.inflows, referenceLabel: "Outflows", reference: report.outflows, showAmounts: false)
                            .padding(.horizontal, 6)
                    }

                    // Filters
                    compactFilters(isRefreshing: isRefreshing)

                    // Entries
                    if let report = displayedReport {
                        if report.entries.isEmpty {
                            emptyStateCard
                        } else {
                            AuditTrailEntriesListView(
                                completedKey: reportState.completedKey,
                                entries: report.entries,
                                isAccessibilitySize: typeSize.isAccessibilitySize
                            )
                            .equatable()
                        }
                    } else {
                        loadingEntriesView
                    }
                }
                .padding()
            }
            #endif
        }
        .background(Color.bg)
        .banner($activeBanner)
        .onChange(of: platforms) { _, available in
            if let platformFilter, !available.contains(platformFilter) { self.platformFilter = nil }
        }
        .onChange(of: isAppLocked, initial: true) { _, locked in
            csvExportCoordinator.setPresentationSuppressed(locked)
        }
        .onDisappear {
            csvExportCoordinator.invalidateActiveExport()
        }
        .statusAnnouncement(of: filterAnnouncementToken, debounce: .milliseconds(300)) {
            filterAnnouncementText
        }
        .statusAnnouncement(of: isRefreshing, debounce: .milliseconds(300)) {
            StatusAnnouncementFormatter.refreshStatus(isUpdating: isRefreshing, context: "audit trail")
        }
        .onChange(of: searchModel.settleNonce) { _, _ in
            if reportState.isUpdating(for: computeFilterKey) {
                recomputeNonce &+= 1
            }
        }
        .task(id: computeTaskID) {
            let capturedKey = computeFilterKey
            if let computed = await Self.computeOrResortReport(
                from: store,
                reportState: reportState,
                for: capturedKey
            ) {
                guard !searchModel.isDebouncing else { return }
                let previousKey = reportState.completedKey
                if reportState.publish(computed, for: capturedKey, currentVisibleKey: computeFilterKey),
                   let previousKey,
                   let announcement = Self.reportChangeAnnouncement(
                       previousKey: previousKey,
                       newKey: capturedKey,
                       matchingCount: computed.entries.count,
                       totalCount: store.totalAuditEntryCount,
                       hasActiveFilters: hasActiveFilters
                   ) {
                    filterAnnouncementText = announcement
                    filterAnnouncementToken &+= 1
                }
            }
        }
        #if os(iOS)
        .navigationTitle("Audit Trail")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    exportCurrentCSV()
                } label: {
                    Label("Export CSV", systemImage: "square.and.arrow.up")
                }
                .disabled(isExportDisabled)
                .accessibilityLabel("Export CSV")
                .accessibilityHint("Exports the currently filtered and sorted audit entries as a CSV file")
            }
        }
        .sheet(item: shareSheetBinding) { item in
            ShareSheetView(items: [item.url]) { completed, error in
                handleShareExportCompletion(for: item, completed: completed, error: error)
            }
        }
        #endif
    }

    // MARK: - Inline Updating Badge

    nonisolated static func reportChangeAnnouncement(
        previousKey: FilterKey,
        newKey: FilterKey,
        matchingCount: Int,
        totalCount: Int,
        hasActiveFilters: Bool
    ) -> String? {
        let filtersChanged = !previousKey.hasSameFilters(as: newKey)
        let sortChanged = !previousKey.hasSameSort(as: newKey)
        guard filtersChanged || sortChanged else { return nil }
        var parts: [String] = []
        if filtersChanged {
            parts.append(StatusAnnouncementFormatter.filteredCount(
                matching: matchingCount,
                total: totalCount,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: hasActiveFilters
            ))
        }
        if sortChanged {
            parts.append(StatusAnnouncementFormatter.sortChanged(
                column: newKey.sortColumn.rawValue,
                direction: newKey.sortDirection.accessibilityValue
            ))
        }
        return parts.joined(separator: ". ")
    }

    private func updatingBadge(isVisible: Bool) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
            Text("Updating")
                .font(.caption.weight(.medium))
                .foregroundStyle(.textSecondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.bgCard)
        .clipShape(.capsule)
        .opacity(isVisible ? 1 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Updating audit trail")
        .accessibilityHidden(!isVisible)
    }

    // MARK: - Stats Cards Content

    @ViewBuilder
    private func statsCards(_ s: Report?) -> some View {
        if let s {
            let inflows = s.inflows
            let outflows = s.outflows
            let netFlow = s.netFlow
            let income = s.totalIncome
            let costs = s.totalCosts
            let incomeValue = income < 0 ? formatCurrencySigned(income) : formatCurrency(income)
            let incomeColor: Color = income > 0 ? .mint : (income < 0 ? .destructiveText : .textMuted)
            let incomeTrend: MetricTrend = income > 0 ? .inflow : (income < 0 ? .outflow : .neutral)
            MetricCard(label: "Entries", value: "\(s.entries.count)")
            MetricCard(
                label: "Inflows",
                value: formatCurrency(inflows),
                color: inflows > 0 ? .mint : .textMuted,
                tooltip: "Buys, deposits, and positive funding",
                trend: inflows > 0 ? .inflow : .neutral
            )
            MetricCard(
                label: "Outflows",
                value: formatCurrency(outflows),
                color: outflows > 0 ? .destructiveText : .textMuted,
                tooltip: "Sells, withdrawals, and negative funding",
                trend: outflows > 0 ? .outflow : .neutral
            )
            MetricCard(
                label: "Net Flow",
                value: formatCurrencySigned(netFlow),
                color: Color.gain(netFlow),
                tooltip: "Inflows minus outflows",
                trend: MetricTrend.forValue(netFlow)
            )
            MetricCard(
                label: "Income",
                value: incomeValue,
                color: incomeColor,
                tooltip: "Dividends, cash interest, interest, and rebates",
                trend: incomeTrend
            )
            MetricCard(
                label: "Costs",
                value: formatCurrency(costs),
                color: costs > 0 ? .destructiveText : .textMuted,
                tooltip: "Expenses and fees",
                trend: costs > 0 ? .outflow : .neutral
            )
        } else {
            let statusText = reportState.hasCompletedOnce ? "Updating" : "Loading"
            MetricCard(label: "Entries", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Inflows", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Outflows", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Net Flow", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Income", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Costs", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
        }
    }

    private var loadingEntriesView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(reportState.hasCompletedOnce ? "Updating audit entries\u{2026}" : "Loading audit entries\u{2026}")
                .font(.subheadline)
                .foregroundStyle(.textSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 8))
    }

    // MARK: - macOS Filters

    @ViewBuilder
    private func macFilters(isRefreshing: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            macFilterRow.fixedSize(horizontal: true, vertical: false)
            compactFilters(isRefreshing: isRefreshing)
        }
    }

    private var macFilterRow: some View {
        HStack(spacing: 12) {
            Picker("Platform", selection: $platformFilter) {
                Text("All Platforms").tag(String?.none)
                ForEach(platforms, id: \.self) { p in
                    Text(p.capitalized).tag(Optional(p))
                }
            }
            .frame(maxWidth: 180)

            Picker("Action", selection: $actionFilter) {
                Text("All Actions").tag(FundAction?.none)
                ForEach(FundAction.allCases, id: \.self) { a in
                    Text(a.rawValue).tag(Optional(a))
                }
            }
            .frame(maxWidth: 180)

            AuditTrailSearchField(model: searchModel, maxFieldWidth: 220)

            fromDateFilter
            toDateFilter

            if hasActiveFilters {
                Button {
                    clearFilters()
                } label: {
                    Text("Clear")
                        .font(.caption).foregroundStyle(.mint)
                        .minAccessibleTarget()
                }
                .buttonStyle(.accessiblePlain(enforceMinTarget: false))
            }

            Spacer()
        }
        .padding(.horizontal, 4)
    }

    // MARK: - iOS Filters

    @ViewBuilder
    private func compactFilters(isRefreshing: Bool) -> some View {
        VStack(spacing: 8) {
            AuditTrailSearchField(model: searchModel, maxFieldWidth: .infinity)

            HStack(spacing: 8) {
                Picker("Platform", selection: $platformFilter) {
                    Text("All Platforms").tag(String?.none)
                    ForEach(platforms, id: \.self) { p in
                        Text(p.capitalized).tag(Optional(p))
                    }
                }
                .pickerStyle(.menu)

                Picker("Action", selection: $actionFilter) {
                    Text("All Actions").tag(FundAction?.none)
                    ForEach(FundAction.allCases, id: \.self) { a in
                        Text(a.rawValue).tag(Optional(a))
                    }
                }
                .pickerStyle(.menu)

                Spacer()

                if hasActiveFilters {
                    Button { clearFilters() } label: {
                        Text("Clear")
                            .font(.caption).foregroundStyle(.mint)
                            .minAccessibleTarget()
                    }
                }
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(SortColumn.allCases) { column in
                        Button {
                            toggleSort(column)
                        } label: {
                            if sortColumn == column {
                                Label(
                                    "\(column.rawValue) (\(sortDirection.accessibilityValue))",
                                    systemImage: sortDirection == .ascending ? "arrow.up" : "arrow.down"
                                )
                            } else {
                                Text(column.rawValue)
                            }
                        }
                    }
                } label: {
                    Label(
                        "Sort: \(sortColumn.rawValue) \(sortDirection.indicatorSymbol)",
                        systemImage: "arrow.up.arrow.down"
                    )
                    .font(.caption)
                    .minAccessibleTarget()
                }
                .accessibilityLabel("Sort entries")
                .accessibilityValue("\(sortColumn.rawValue), \(sortDirection.accessibilityValue)")
                .accessibilityHint("Changes sort column and direction")

                Spacer()

                #if os(iOS)
                updatingBadge(isVisible: isRefreshing)
                #endif
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    fromDateFilter
                    toDateFilter
                }
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 8) {
                    fromDateFilter
                    toDateFilter
                }
            }
        }
    }

    @ViewBuilder
    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            if store.totalAuditEntryCount == 0 {
                Image(systemName: "list.clipboard")
                    .font(.largeTitle).foregroundStyle(.mint)
                    .accessibilityHidden(true)
                Text("No entries yet")
                    .font(.title2).fontWeight(.semibold).foregroundStyle(.textPrimary)
                    .sectionHeading()
                Text("Add entries to your funds to see your audit trail here.")
                    .font(.subheadline).foregroundStyle(.textSecondary)
                    .multilineTextAlignment(.center)
                if hasActiveFilters {
                    Button("Clear Filters") { clearFilters() }
                        .buttonStyle(.bordered)
                }
            } else {
                Image(systemName: isDateRangeInverted ? "calendar.badge.exclamationmark" : "line.3.horizontal.decrease.circle")
                    .font(.largeTitle)
                    .foregroundStyle(isDateRangeInverted ? .warningText : .mint)
                    .accessibilityHidden(true)
                Text(isDateRangeInverted ? "Invalid date range" : "No matching entries")
                    .font(.title2).fontWeight(.semibold).foregroundStyle(.textPrimary)
                    .sectionHeading()
                Text(
                    isDateRangeInverted
                        ? "The start date is after the end date. Adjust the date range or clear filters."
                        : "No entries match your current filters."
                )
                .font(.subheadline).foregroundStyle(.textSecondary)
                .multilineTextAlignment(.center)
                if hasActiveFilters {
                    Button("Clear Filters") { clearFilters() }
                        .prominentMintButton()
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, minHeight: 200)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 8))
    }

    @ViewBuilder
    private var fromDateFilter: some View {
        dateFilter(
            "From",
            selection: $dateFrom,
            maxDate: dateTo,
            isDisabled: Self.isFromDateFilterDisabled(for: store)
        ) {
            Self.defaultFromDate(for: store, dateTo: dateTo)
        }
    }

    @ViewBuilder
    private var toDateFilter: some View {
        dateFilter("To", selection: $dateTo, minDate: dateFrom) {
            Self.defaultToDate(dateFrom: dateFrom)
        }
    }

    @ViewBuilder
    private func dateFilter(
        _ label: String,
        selection: Binding<Date?>,
        minDate: Date? = nil,
        maxDate: Date? = nil,
        isDisabled: Bool = false,
        defaultDate: @escaping () -> Date
    ) -> some View {
        if let date = selection.wrappedValue {
            let boundSelection = Binding<Date>(
                get: { selection.wrappedValue ?? date },
                set: { newDate in
                    let afterMin = Self.clampedToDate(newDate, dateFrom: minDate)
                    selection.wrappedValue = Self.clampedFromDate(afterMin, dateTo: maxDate)
                }
            )
            HStack(spacing: 8) {
                if let minDate, let maxDate {
                    DatePicker(label, selection: boundSelection, in: minDate...max(minDate, maxDate), displayedComponents: .date)
                        .fixedSize()
                } else if let minDate {
                    DatePicker(label, selection: boundSelection, in: minDate..., displayedComponents: .date)
                        .fixedSize()
                } else if let maxDate {
                    DatePicker(label, selection: boundSelection, in: ...maxDate, displayedComponents: .date)
                        .fixedSize()
                } else {
                    DatePicker(label, selection: boundSelection, displayedComponents: .date)
                        .fixedSize()
                }
                Button { selection.wrappedValue = nil } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.textSecondary)
                        .minAccessibleTarget()
                }
                .buttonStyle(.accessiblePlain(enforceMinTarget: false))
                .accessibilityLabel("Clear \(label.lowercased()) date")
            }
        } else {
            Button { selection.wrappedValue = defaultDate() } label: {
                Label("\(label) date", systemImage: "calendar")
            }
            .buttonStyle(.bordered)
            .disabled(isDisabled)
        }
    }

    // MARK: - Accessible Row Columns

    nonisolated static func auditRowColumns(for entry: AuditEntry) -> [AccessibleTableColumn] {
        var columns: [AccessibleTableColumn] = [
            AccessibleTableColumn("Date", value: entry.date),
            AccessibleTableColumn("Fund", value: entry.ticker.uppercased()),
            AccessibleTableColumn("Platform", value: entry.platform.capitalized),
            AccessibleTableColumn("Value", value: formatCurrency(entry.value)),
            AccessibleTableColumn("Action", value: (entry.action ?? .HOLD).rawValue),
            AccessibleTableColumn("Amount", value: entry.amount.map { formatCurrency($0) }),
            AccessibleTableColumn("Dividend", value: entry.dividend.map { formatCurrency($0) }),
            AccessibleTableColumn("Interest", value: entry.effectiveInterest.map { formatCurrency($0) }),
            AccessibleTableColumn("Expense", value: entry.expense.map { formatCurrency($0) }),
            AccessibleTableColumn("Fee", value: entry.effectiveFee.map { formatCurrency($0) }),
        ]
        if let notes = entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            columns.append(AccessibleTableColumn("Notes", value: notes))
        }
        return columns
    }

    // MARK: - Actions

    private func toggleSort(_ column: SortColumn) {
        if sortColumn == column {
            sortDirection = sortDirection.toggled
        } else {
            sortColumn = column
            sortDirection = column.defaultDirection
        }
    }

    private func clearFilters() {
        platformFilter = nil
        actionFilter = nil
        searchModel.clear()
        dateFrom = nil
        dateTo = nil
    }

    private func presentBanner(
        _ message: String,
        severity: BannerSeverity,
        copyText: String? = nil,
        copyLabel: String = "Copy"
    ) {
        let incoming = BannerMessage(
            message: message,
            severity: severity,
            copyText: copyText,
            copyLabel: copyLabel
        )
        if BannerMessage.shouldReplace(current: activeBanner, with: incoming) {
            activeBanner = incoming
        }
    }

    #if os(iOS)
    private var shareSheetBinding: Binding<AuditCSVShareItem?> {
        Binding(
            get: { csvExportCoordinator.activeShareItem },
            set: { newValue in
                if newValue == nil {
                    csvExportCoordinator.clearActiveShareItem()
                }
            }
        )
    }

    private func handleShareExportCompletion(
        for item: AuditCSVShareItem,
        completed: Bool,
        error: Error?
    ) {
        guard csvExportCoordinator.shouldAcceptExport(generation: item.generation) else { return }
        if let error, !SettingsView.isUserCancellation(error) {
            let message = "CSV export failed. \(error.localizedDescription)"
            presentBanner(message, severity: .error, copyText: message, copyLabel: "Copy Error")
        } else if completed {
            presentBanner("Audit trail exported", severity: .success)
        }
    }
    #endif

    private func exportCurrentCSV() {
        guard !searchModel.isDebouncing,
              let entries = reportState.exportableEntries(for: computeFilterKey),
              !csvExportCoordinator.isExporting,
              !isAppLocked else { return }
        let suggestedFilename = Self.defaultCSVFilename()
        Task {
            do {
                #if os(macOS)
                let outcome = try await csvExportCoordinator.exportCSV(
                    entries: entries,
                    suggestedFilename: suggestedFilename
                )
                if case .saved = outcome, !isAppLocked {
                    presentBanner("Audit trail exported", severity: .success)
                }
                #else
                _ = try await csvExportCoordinator.prepareShareCSV(
                    entries: entries,
                    suggestedFilename: suggestedFilename
                )
                #endif
            } catch {
                guard !isAppLocked, !(error is CancellationError) else { return }
                let message = "CSV export failed. \(error.localizedDescription)"
                presentBanner(message, severity: .error, copyText: message, copyLabel: "Copy Error")
            }
        }
    }

}

// MARK: - Isolated Audit Trail Search & Tables

/// Holds live search input separately from settled filter state so keystrokes
/// only invalidate `AuditTrailSearchField` and never re-evaluate `AuditTrailView`
/// or the entries table while the 200ms debounce is running.
@MainActor
@Observable
final class AuditTrailSearchModel {
    /// Live text bound to `AuditTrailSearchField`. Must NOT be read by `AuditTrailView.body`.
    var draftQuery: String = ""
    /// Debounced query consumed by `AuditTrailView` to trigger off-main report computation.
    private(set) var settledQuery: String = ""
    /// True while `draftQuery` differs from `settledQuery` awaiting debounce settlement.
    private(set) var isDebouncing: Bool = false
    /// True when `draftQuery` is non-empty, allowing Clear button visibility without
    /// observing every character change in `AuditTrailView.body`.
    private(set) var hasQueryText: Bool = false
    /// Incremented when typing settles back onto the already-settled query so pending
    /// report updates can resume if an earlier result was discarded mid-typing.
    private(set) var settleNonce: Int = 0

    func updateDraftQuery(_ newValue: String) {
        if draftQuery != newValue {
            draftQuery = newValue
        }
        let nonEmpty = !newValue.isEmpty
        if hasQueryText != nonEmpty {
            hasQueryText = nonEmpty
        }
        let pending = newValue != settledQuery
        if isDebouncing != pending {
            isDebouncing = pending
            if !pending {
                settleNonce &+= 1
            }
        }
    }

    func applySettledQuery(_ settled: String) {
        guard settled == draftQuery else { return }
        if settledQuery != settled {
            settledQuery = settled
        } else {
            settleNonce &+= 1
        }
        if isDebouncing {
            isDebouncing = false
        }
        let nonEmpty = !settled.isEmpty
        if hasQueryText != nonEmpty {
            hasQueryText = nonEmpty
        }
    }

    func clear() {
        let hadPendingSameKeyReset = isDebouncing && settledQuery.isEmpty
        if !draftQuery.isEmpty { draftQuery = "" }
        if !settledQuery.isEmpty { settledQuery = "" }
        if isDebouncing { isDebouncing = false }
        if hasQueryText { hasQueryText = false }
        if hadPendingSameKeyReset {
            settleNonce &+= 1
        }
    }
}

struct AuditTrailSearchField: View {
    let model: AuditTrailSearchModel
    let maxFieldWidth: CGFloat?

    private var queryBinding: Binding<String> {
        Binding(
            get: { model.draftQuery },
            set: { model.updateDraftQuery($0) }
        )
    }

    var body: some View {
        AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, horizontalSpacing: 6, verticalSpacing: 4) {
            Text("Search")
                .font(.subheadline)
                .foregroundStyle(.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)

            TextField("", text: queryBinding, prompt: Text("Search ticker or notes..."))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: maxFieldWidth)
                .autocorrectionDisabled()
                .accessibilityLabel("Search")
                .accessibilityHint("Filter audit entries by ticker symbol or notes")
        }
        .task(id: model.draftQuery) {
            let query = model.draftQuery
            guard query != model.settledQuery || model.isDebouncing else { return }
            guard let settled = await AuditTrailView.debouncedQuery(for: query) else { return }
            model.applySettledQuery(settled)
        }
    }
}

struct AuditTrailEntriesTableView: View, Equatable {
    let completedKey: AuditTrailView.FilterKey?
    let entries: [AuditEntry]
    let sortColumn: AuditTrailView.SortColumn
    let sortDirection: AuditTrailView.SortDirection
    let columnScale: CGFloat
    let isAccessibilitySize: Bool
    let onToggleSort: (AuditTrailView.SortColumn) -> Void
    let onSelectFund: (String) -> Void

    nonisolated static func == (lhs: AuditTrailEntriesTableView, rhs: AuditTrailEntriesTableView) -> Bool {
        lhs.completedKey == rhs.completedKey
            && lhs.entries.count == rhs.entries.count
            && lhs.sortColumn == rhs.sortColumn
            && lhs.sortDirection == rhs.sortDirection
            && lhs.columnScale == rhs.columnScale
            && lhs.isAccessibilitySize == rhs.isAccessibilitySize
    }

    private func scaledColumnWidth(_ base: CGFloat) -> CGFloat {
        (base * columnScale).rounded()
    }

    var body: some View {
        let dateW = scaledColumnWidth(100)
        let fundW = scaledColumnWidth(80)
        let platformW = scaledColumnWidth(100)
        let valueW = scaledColumnWidth(100)
        let actionW = scaledColumnWidth(80)
        let amountW = scaledColumnWidth(100)
        let dividendW = scaledColumnWidth(90)
        let interestW = scaledColumnWidth(90)
        let expenseW = scaledColumnWidth(90)
        let feeW = scaledColumnWidth(80)
        let notesMinW = scaledColumnWidth(140)
        let minTableWidth = dateW + fundW + platformW + valueW + actionW + amountW + dividendW + interestW + expenseW + feeW + notesMinW + 24

        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(entries) { entry in
                        Button {
                            onSelectFund(entry.fundId)
                        } label: {
                            let effectiveInterest = entry.effectiveInterest
                            let effectiveFee = entry.effectiveFee
                            HStack(spacing: 0) {
                                textCell(entry.date, width: dateW, color: .textSecondary)
                                tickerCell(entry.ticker, width: fundW)
                                textCell(entry.platform.capitalized, width: platformW, color: .textSecondary)
                                textCell(formatCurrency(entry.value), width: valueW, alignment: .trailing)
                                actionCell(entry.action, width: actionW)
                                textCell(entry.amount.map { formatCurrency($0) } ?? "-", width: amountW, alignment: .trailing)
                                textCell(entry.dividend.map { formatCurrency($0) } ?? "-", width: dividendW, alignment: .trailing, color: entry.dividend != nil ? .mint : .textMuted)
                                textCell(effectiveInterest.map { formatCurrency($0) } ?? "-", width: interestW, alignment: .trailing, color: effectiveInterest.map { $0 < 0 ? .destructiveText : .mint } ?? .textMuted)
                                textCell(entry.expense.map { formatCurrency($0) } ?? "-", width: expenseW, alignment: .trailing, color: entry.expense != nil ? .destructiveText : .textMuted)
                                textCell(effectiveFee.map { formatCurrency($0) } ?? "-", width: feeW, alignment: .trailing, color: effectiveFee != nil ? .destructiveText : .textMuted)
                                textCell(entry.notes ?? "", width: nil, minWidth: notesMinW, color: .textMuted)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 12)
                            .background(Color.bgCard)
                        }
                        .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 4))
                        .accessibleTableRow(isButton: true) {
                            AuditTrailView.auditRowColumns(for: entry)
                        }

                        Divider().opacity(0.5)
                    }
                } header: {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            sortableHeaderCell(.date, width: dateW)
                            sortableHeaderCell(.fund, width: fundW)
                            sortableHeaderCell(.platform, width: platformW)
                            sortableHeaderCell(.value, width: valueW, alignment: .trailing)
                            sortableHeaderCell(.action, width: actionW)
                            sortableHeaderCell(.amount, width: amountW, alignment: .trailing)
                            sortableHeaderCell(.dividend, width: dividendW, alignment: .trailing)
                            sortableHeaderCell(.interest, width: interestW, alignment: .trailing)
                            sortableHeaderCell(.expense, width: expenseW, alignment: .trailing)
                            sortableHeaderCell(.fee, width: feeW, alignment: .trailing)
                            headerCell("Notes", width: nil, minWidth: notesMinW)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 12)
                        .background(Color.bgCard)

                        Divider()
                    }
                }
            }
            .containerRelativeFrame(.horizontal) { width, _ in max(width, minTableWidth) }
        }
        .scrollIndicators(.visible)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 8))
    }

    private func sortableHeaderCell(
        _ column: AuditTrailView.SortColumn,
        width: CGFloat,
        alignment: Alignment = .leading
    ) -> some View {
        let isActive = sortColumn == column
        return Button {
            onToggleSort(column)
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing, isActive {
                    Text(sortDirection.indicatorSymbol)
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
                Text(column.rawValue)
                    .lineLimit(isAccessibilitySize ? nil : 1)
                if alignment != .trailing, isActive {
                    Text(sortDirection.indicatorSymbol)
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(isActive ? .textPrimary : .textMuted)
            .frame(width: width, alignment: alignment)
        }
        .buttonStyle(.accessiblePlain(alignment: alignment))
        .accessibilityLabel(column.rawValue)
        .accessibilityValue(isActive ? sortDirection.accessibilityValue : "Not sorted")
        .accessibilityHint(isActive ? "Toggles sort order" : "Sorts by \(column.rawValue.lowercased())")
    }

    private func headerCell(_ title: String, width: CGFloat?, minWidth: CGFloat? = nil, alignment: Alignment = .leading) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.textMuted)
            .frame(width: width, alignment: alignment)
            .frame(minWidth: minWidth, maxWidth: width == nil ? .infinity : nil, alignment: alignment)
    }

    private func textCell(_ text: String, width: CGFloat?, minWidth: CGFloat? = nil, alignment: Alignment = .leading, color: Color = .textPrimary) -> some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(isAccessibilitySize ? nil : 1)
            .frame(width: width, alignment: alignment)
            .frame(minWidth: minWidth, maxWidth: width == nil ? .infinity : nil, alignment: alignment)
    }

    private func tickerCell(_ ticker: String, width: CGFloat) -> some View {
        Text(ticker.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.mint)
            .lineLimit(isAccessibilitySize ? nil : 1)
            .frame(width: width, alignment: .leading)
    }

    private func actionCell(_ action: FundAction?, width: CGFloat) -> some View {
        let resolved = action ?? .HOLD
        return Text(resolved.rawValue)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.forAction(resolved))
            .frame(width: width, alignment: .leading)
    }
}

struct AuditTrailEntriesListView: View, Equatable {
    let completedKey: AuditTrailView.FilterKey?
    let entries: [AuditEntry]
    let isAccessibilitySize: Bool

    init(
        completedKey: AuditTrailView.FilterKey?,
        entries: [AuditEntry],
        isAccessibilitySize: Bool = false
    ) {
        self.completedKey = completedKey
        self.entries = entries
        self.isAccessibilitySize = isAccessibilitySize
    }

    nonisolated static func == (lhs: AuditTrailEntriesListView, rhs: AuditTrailEntriesListView) -> Bool {
        lhs.completedKey == rhs.completedKey
            && lhs.entries.count == rhs.entries.count
            && lhs.isAccessibilitySize == rhs.isAccessibilitySize
    }

    var body: some View {
        LazyVStack(spacing: 6) {
            ForEach(entries) { entry in
                NavigationLink(value: FundDestination(fundId: entry.fundId)) {
                    let resolvedAction = entry.action ?? .HOLD
                    let positiveDividend = entry.dividend.flatMap { $0 > 0 ? $0 : nil }
                    let effectiveInterest = entry.effectiveInterest
                    let effectiveFee = entry.effectiveFee
                    let hasOptionalMonetaryFields = entry.amount != nil
                        || positiveDividend != nil
                        || effectiveInterest != nil
                        || entry.expense != nil
                        || effectiveFee != nil
                    VStack(alignment: .leading, spacing: 4) {
                        AdaptiveStack(
                            horizontalAlignment: .leading,
                            verticalAlignment: .center,
                            horizontalSpacing: 6,
                            verticalSpacing: 2
                        ) {
                            Text(entry.ticker.uppercased())
                                .font(.callout).fontWeight(.semibold).foregroundStyle(.mint)
                                .dynamicTypeLineLimit()
                            Text(entry.platform.capitalized)
                                .font(.caption).foregroundStyle(.textSecondary)
                                .dynamicTypeLineLimit()
                            if !isAccessibilitySize {
                                Spacer(minLength: 4)
                            }
                            Text(entry.date)
                                .font(.caption).foregroundStyle(.textMuted)
                                .dynamicTypeLineLimit()
                        }
                        if isAccessibilitySize {
                            FlowLayout(spacing: 8, lineSpacing: 4, alignment: .leading) {
                                Text(resolvedAction.rawValue)
                                    .font(.caption).fontWeight(.medium)
                                    .foregroundStyle(Color.forAction(resolvedAction))
                                    .dynamicTypeLineLimit()
                                Text("Value \(formatCurrency(entry.value))")
                                    .font(.caption).foregroundStyle(.textPrimary)
                                    .dynamicTypeLineLimit()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            HStack(spacing: 8) {
                                Text(resolvedAction.rawValue)
                                    .font(.caption).fontWeight(.medium)
                                    .foregroundStyle(Color.forAction(resolvedAction))
                                Spacer(minLength: 8)
                                Text("Value \(formatCurrency(entry.value))")
                                    .font(.caption).foregroundStyle(.textPrimary)
                            }
                        }
                        if hasOptionalMonetaryFields {
                            FlowLayout(spacing: 10, lineSpacing: 4, alignment: .leading) {
                                if let amt = entry.amount {
                                    Text("Amount \(formatCurrency(amt))")
                                        .font(.caption).foregroundStyle(.textSecondary)
                                        .dynamicTypeLineLimit()
                                }
                                if let div = positiveDividend {
                                    Text("+\(formatCurrency(div))")
                                        .font(.caption).foregroundStyle(.mint)
                                        .dynamicTypeLineLimit()
                                }
                                if let interest = effectiveInterest {
                                    Text("Int \(formatCurrency(interest))")
                                        .font(.caption).foregroundStyle(interest < 0 ? .destructiveText : .mint)
                                        .dynamicTypeLineLimit()
                                }
                                if let exp = entry.expense {
                                    Text("Exp \(formatCurrency(exp))")
                                        .font(.caption).foregroundStyle(.destructiveText)
                                        .dynamicTypeLineLimit()
                                }
                                if let fee = effectiveFee {
                                    Text("Fee \(formatCurrency(fee))")
                                        .font(.caption).foregroundStyle(.destructiveText)
                                        .dynamicTypeLineLimit()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let notes = entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                            Text(notes)
                                .font(.caption)
                                .foregroundStyle(.textMuted)
                                .dynamicTypeLineLimit(standardLimit: 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(10)
                    .background(Color.bgCard)
                    .clipShape(.rect(cornerRadius: 8))
                }
                .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 8))
                .accessibleTableRow(isButton: true) {
                    AuditTrailView.auditRowColumns(for: entry)
                }
            }
        }
    }
}

typealias AuditCSVShareItem = ExportShareItem

/// Lock-aware coordinator for Audit Trail CSV export across macOS (`NSSavePanel`)
/// and iOS (`ShareSheetView`). Delegates state, lock gating, generation invalidation,
/// save-panel presentation, and deterministic temporary file cleanup to `FileExportCoordinator`.
@MainActor
@Observable
final class AuditCSVExportCoordinator {
    struct Operations: Sendable {
        var writeTemporaryCSV: @Sendable ([AuditEntry], String) async throws -> URL
        var writeCSVAtomically: @Sendable (URL, URL) async throws -> Void
        var removeTemporaryFile: @Sendable (URL) -> Void

        static func makeLive(
            writeTemporaryCSV: @escaping @Sendable ([AuditEntry], String) async throws -> URL = { entries, filename in
                try Task.checkCancellation()
                let writeTask = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try AuditTrailView.writeTemporaryCSV(for: entries, filename: filename)
                }
                return try await withTaskCancellationHandler {
                    try await writeTask.value
                } onCancel: {
                    writeTask.cancel()
                }
            },
            writeFile: @escaping @Sendable (URL, URL) throws -> Void = { sourceURL, destinationURL in
                try AuditTrailView.writeCSVAtomically(from: sourceURL, to: destinationURL)
            },
            removeFile: @escaping @Sendable (URL) -> Void = { url in
                try? FileManager.default.removeItem(at: url)
            }
        ) -> Operations {
            Operations(
                writeTemporaryCSV: writeTemporaryCSV,
                writeCSVAtomically: { sourceURL, destinationURL in
                    try Task.checkCancellation()
                    let writeTask = Task.detached(priority: .userInitiated) {
                        try Task.checkCancellation()
                        try writeFile(sourceURL, destinationURL)
                    }
                    try await withTaskCancellationHandler {
                        try await writeTask.value
                    } onCancel: {
                        writeTask.cancel()
                    }
                },
                removeTemporaryFile: { url in
                    Task.detached(priority: .utility) {
                        removeFile(url)
                    }
                }
            )
        }

        static let live = makeLive()
    }

    typealias ExportOutcome = FileExportOutcome

    enum ShareOutcome: Equatable, Sendable {
        case ready(AuditCSVShareItem)
        case blockedByLock
    }

    typealias SavePanelPresenter = FileExportCoordinator.SavePanelPresenter

    var isPresentationSuppressed: Bool { coordinator.isPresentationSuppressed }
    var exportGeneration: Int { coordinator.exportGeneration }
    var activeShareItem: AuditCSVShareItem? { coordinator.activeShareItem }
    var isExporting: Bool { coordinator.isExporting }

    private let operations: Operations
    private let coordinator: FileExportCoordinator

    init(
        operations: Operations = .live,
        isUnlocked: @escaping @MainActor () -> Bool = { !AuthManager.shared.isEnabled || AuthManager.shared.isUnlocked },
        presentSavePanel: SavePanelPresenter? = nil
    ) {
        self.operations = operations
        self.coordinator = FileExportCoordinator(
            savePanelTitle: "Export Audit Trail",
            allowedContentTypes: [.commaSeparatedText],
            writeFileAtomically: operations.writeCSVAtomically,
            removeTemporaryFile: operations.removeTemporaryFile,
            isUnlocked: isUnlocked,
            presentSavePanel: presentSavePanel
        )
    }

    func setPresentationSuppressed(_ suppressed: Bool) {
        coordinator.setPresentationSuppressed(suppressed)
    }

    func invalidateActiveExport() {
        coordinator.invalidateActiveExport()
    }

    func clearActiveShareItem(matching id: UUID? = nil) {
        coordinator.clearActiveShareItem(matching: id)
    }

    func shouldAcceptExport(generation: Int) -> Bool {
        coordinator.shouldAcceptExport(generation: generation)
    }

    func exportCSV(entries: [AuditEntry], suggestedFilename: String) async throws -> ExportOutcome {
        try await coordinator.exportFile(suggestedFilename: suggestedFilename) { [operations] in
            try await operations.writeTemporaryCSV(entries, suggestedFilename)
        }
    }

    func prepareShareCSV(entries: [AuditEntry], suggestedFilename: String) async throws -> ShareOutcome {
        try Task.checkCancellation()
        guard let item = try await coordinator.prepareShare(produceTemporaryFile: { [operations] in
            try await operations.writeTemporaryCSV(entries, suggestedFilename)
        }) else {
            try Task.checkCancellation()
            return .blockedByLock
        }
        return .ready(item)
    }
}

#if DEBUG
#Preview("AuditTrail") {
    PreviewData.seedStore()
    return NavigationStack {
        AuditTrailView()
            .navigationDestination(for: FundDestination.self) { destination in
                FundDetailView(
                    fundId: destination.fundId,
                    autoShowAddEntry: destination.autoShowAddEntry
                )
            }
    }
}

#Preview("AuditTrail — Dark") {
    PreviewData.seedStore()
    return NavigationStack {
        AuditTrailView()
            .navigationDestination(for: FundDestination.self) { destination in
                FundDetailView(
                    fundId: destination.fundId,
                    autoShowAddEntry: destination.autoShowAddEntry
                )
            }
    }
    .preferredColorScheme(.dark)
}
#endif

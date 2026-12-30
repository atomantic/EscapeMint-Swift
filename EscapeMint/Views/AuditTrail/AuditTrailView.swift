import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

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
        fee: Double? = nil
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
                case .INTEREST:
                    interest += amt
                case .REBATE:
                    rebates += amt
                case .FEE:
                    fees += abs(amt)
                case .HOLD, .MARGIN, nil:
                    break
                }
                dividends += entry.dividend ?? 0
                cashInterest += entry.cashInterest ?? 0
                expenses += entry.expense ?? 0
                fees += abs(entry.fee ?? 0)
            }
            entries.sort { lhs, rhs in
                Self.compareEntries(lhs, rhs, by: sortColumn, direction: sortDirection)
            }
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
                let order = lhs.ticker.localizedCaseInsensitiveCompare(rhs.ticker)
                if order != .orderedSame {
                    return ascending ? order == .orderedAscending : order == .orderedDescending
                }
            case .platform:
                let order = lhs.platform.localizedCaseInsensitiveCompare(rhs.platform)
                if order != .orderedSame {
                    return ascending ? order == .orderedAscending : order == .orderedDescending
                }
            case .value:
                if lhs.value != rhs.value {
                    return ascending ? lhs.value < rhs.value : lhs.value > rhs.value
                }
            case .action:
                let lhsAction = (lhs.action ?? .HOLD).rawValue
                let rhsAction = (rhs.action ?? .HOLD).rawValue
                let order = lhsAction.localizedCaseInsensitiveCompare(rhsAction)
                if order != .orderedSame {
                    return ascending ? order == .orderedAscending : order == .orderedDescending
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
                if let ordered = compareOptionalDouble(lhs.cashInterest, rhs.cashInterest, ascending: ascending) {
                    return ordered
                }
            case .expense:
                if let ordered = compareOptionalDouble(lhs.expense, rhs.expense, ascending: ascending) {
                    return ordered
                }
            case .fee:
                if let ordered = compareOptionalDouble(lhs.fee, rhs.fee, ascending: ascending) {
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
        let earliest = entries
            .map { parseISODate($0.date, fallback: .distantFuture) }
            .filter { $0 != .distantFuture }
            .min()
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

    // MARK: - CSV Serialization

    nonisolated static let csvHeaders = [
        "Date", "Fund", "Platform", "Value", "Action",
        "Amount", "Dividend", "Expense", "Notes", "Interest", "Fee",
    ]

    /// Serializes the displayed (filtered and sorted) audit entries as RFC 4180 CSV
    /// with CRLF line endings, POSIX decimal formatting, and spreadsheet formula-injection
    /// neutralization on text cells.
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
            let formulaTriggers: Set<UInt32> = [0x3D, 0x2B, 0x2D, 0x40, 0x09, 0x0D]
            if formulaTriggers.contains(firstNonSpace.value) {
                sanitized = "'" + sanitized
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
        var formatted = String(format: "%.8f", locale: Locale(identifier: "en_US_POSIX"), normalized)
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
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "escapemint-audit-trail-\(formatter.string(from: referenceDate)).csv"
    }

    nonisolated static func writeTemporaryCSV(
        for entries: [AuditEntry],
        filename: String = defaultCSVFilename()
    ) throws -> URL {
        let csv = serializeCSV(entries)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)-\(filename)")
        guard let data = csv.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    nonisolated static func writeCSVAtomically(from sourceURL: URL, to destinationURL: URL) throws {
        let data = try Data(contentsOf: sourceURL)
        try data.write(to: destinationURL, options: .atomic)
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
                                entries: report.entries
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
        .onChange(of: searchModel.settleNonce) { _, _ in
            if reportState.isUpdating(for: computeFilterKey) {
                recomputeNonce &+= 1
            }
        }
        .task(id: computeTaskID) {
            let capturedKey = computeFilterKey
            if let computed = await Self.loadAndComputeReport(from: store, for: capturedKey) {
                guard !searchModel.isDebouncing else { return }
                let previousKey = reportState.completedKey
                if reportState.publish(computed, for: capturedKey, currentVisibleKey: computeFilterKey),
                   let previousKey,
                   !previousKey.hasSameFilters(as: capturedKey) {
                    filterAnnouncementText = StatusAnnouncementFormatter.filteredCount(
                        matching: computed.entries.count,
                        total: store.totalAuditEntryCount,
                        singular: "entry",
                        plural: "entries",
                        hasActiveFilters: hasActiveFilters
                    )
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
                .buttonStyle(.plain) // .minAccessibleTarget() applied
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
                .buttonStyle(.plain) // .minAccessibleTarget() applied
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
            AccessibleTableColumn("Interest", value: entry.cashInterest.map { formatCurrency($0) }),
            AccessibleTableColumn("Expense", value: entry.expense.map { formatCurrency($0) }),
            AccessibleTableColumn("Fee", value: entry.fee.map { formatCurrency($0) }),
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
                if case .saved = outcome {
                    presentBanner("Audit trail exported", severity: .success)
                }
                #else
                _ = try await csvExportCoordinator.prepareShareCSV(
                    entries: entries,
                    suggestedFilename: suggestedFilename
                )
                #endif
            } catch {
                guard !isAppLocked else { return }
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
                            HStack(spacing: 0) {
                                textCell(entry.date, width: dateW, color: .textSecondary)
                                tickerCell(entry.ticker, width: fundW)
                                textCell(entry.platform.capitalized, width: platformW, color: .textSecondary)
                                textCell(formatCurrency(entry.value), width: valueW, alignment: .trailing)
                                actionCell(entry.action, width: actionW)
                                textCell(entry.amount.map { formatCurrency($0) } ?? "-", width: amountW, alignment: .trailing)
                                textCell(entry.dividend.map { formatCurrency($0) } ?? "-", width: dividendW, alignment: .trailing, color: entry.dividend != nil ? .mint : .textMuted)
                                textCell(entry.cashInterest.map { formatCurrency($0) } ?? "-", width: interestW, alignment: .trailing, color: entry.cashInterest.map { $0 < 0 ? .destructiveText : .mint } ?? .textMuted)
                                textCell(entry.expense.map { formatCurrency($0) } ?? "-", width: expenseW, alignment: .trailing, color: entry.expense != nil ? .destructiveText : .textMuted)
                                textCell(entry.fee.map { formatCurrency($0) } ?? "-", width: feeW, alignment: .trailing, color: entry.fee != nil ? .destructiveText : .textMuted)
                                textCell(entry.notes ?? "", width: nil, minWidth: notesMinW, color: .textMuted)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 12)
                            .background(Color.bgCard)
                        }
                        .buttonStyle(.plain) // Full-row audit table button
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

    nonisolated static func == (lhs: AuditTrailEntriesListView, rhs: AuditTrailEntriesListView) -> Bool {
        lhs.completedKey == rhs.completedKey
            && lhs.entries.count == rhs.entries.count
    }

    var body: some View {
        LazyVStack(spacing: 6) {
            ForEach(entries) { entry in
                NavigationLink(value: FundDestination(fundId: entry.fundId)) {
                    let resolvedAction = entry.action ?? .HOLD
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.ticker.uppercased())
                                .font(.callout).fontWeight(.semibold).foregroundStyle(.mint)
                            Text(entry.platform.capitalized)
                                .font(.caption).foregroundStyle(.textSecondary)
                            Spacer()
                            Text(entry.date)
                                .font(.caption).foregroundStyle(.textMuted)
                        }
                        HStack {
                            Text(resolvedAction.rawValue)
                                .font(.caption).fontWeight(.medium)
                                .foregroundStyle(Color.forAction(resolvedAction))
                            Text("Value \(formatCurrency(entry.value))")
                                .font(.caption).foregroundStyle(.textPrimary)
                            Spacer()
                            if let amt = entry.amount {
                                Text("Amount \(formatCurrency(amt))")
                                    .font(.caption).foregroundStyle(.textSecondary)
                            }
                            if let div = entry.dividend, div > 0 {
                                Text("+\(formatCurrency(div))")
                                    .font(.caption).foregroundStyle(.mint)
                            }
                            if let ci = entry.cashInterest {
                                Text("Int \(formatCurrency(ci))")
                                    .font(.caption).foregroundStyle(ci < 0 ? .destructiveText : .mint)
                            }
                            if let exp = entry.expense {
                                Text("Exp \(formatCurrency(exp))")
                                    .font(.caption).foregroundStyle(.destructiveText)
                            }
                            if let fee = entry.fee {
                                Text("Fee \(formatCurrency(fee))")
                                    .font(.caption).foregroundStyle(.destructiveText)
                            }
                        }
                        if let notes = entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                            Text(notes)
                                .font(.caption)
                                .foregroundStyle(.textMuted)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(10)
                    .background(Color.bgCard)
                    .clipShape(.rect(cornerRadius: 8))
                }
                .buttonStyle(.plain) // Full-surface audit card button
                .accessibleTableRow(isButton: true) {
                    AuditTrailView.auditRowColumns(for: entry)
                }
            }
        }
    }
}

struct AuditCSVShareItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let url: URL
    let generation: Int

    init(id: UUID = UUID(), url: URL, generation: Int = 0) {
        self.id = id
        self.url = url
        self.generation = generation
    }
}

/// Lock-aware coordinator for Audit Trail CSV export across macOS (`NSSavePanel`)
/// and iOS (`ShareSheetView`). Tracks active export generation and share-item identity,
/// bumps generation on lock or view disappearance so lock→unlock or teardown invalidates
/// any in-flight detached write, and cleans up temporary CSV files deterministically.
@MainActor
@Observable
final class AuditCSVExportCoordinator {
    struct Operations: Sendable {
        var writeTemporaryCSV: @Sendable ([AuditEntry], String) async throws -> URL
        var writeCSVAtomically: @Sendable (URL, URL) throws -> Void
        var removeTemporaryFile: @Sendable (URL) -> Void

        static let live = Operations(
            writeTemporaryCSV: { entries, filename in
                try await Task.detached(priority: .userInitiated) {
                    try AuditTrailView.writeTemporaryCSV(for: entries, filename: filename)
                }.value
            },
            writeCSVAtomically: { sourceURL, destinationURL in
                try AuditTrailView.writeCSVAtomically(from: sourceURL, to: destinationURL)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            }
        )
    }

    enum ExportOutcome: Equatable, Sendable {
        case saved(URL)
        case cancelled
        case blockedByLock
    }

    enum ShareOutcome: Equatable, Sendable {
        case ready(AuditCSVShareItem)
        case blockedByLock
    }

    typealias SavePanelPresenter = @MainActor (
        _ suggestedFilename: String,
        _ registerCancel: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
    ) async -> URL?

    private(set) var isPresentationSuppressed = false
    private(set) var exportGeneration = 0
    private(set) var activeShareItem: AuditCSVShareItem?
    private var activeExportGeneration: Int?
    #if os(macOS)
    private weak var activeSavePanel: NSSavePanel?
    #endif
    private var activeCancelHandler: (@MainActor () -> Void)?

    var isExporting: Bool { activeExportGeneration != nil }

    private let operations: Operations
    private let isUnlocked: @MainActor () -> Bool
    private let savePanelPresenterOverride: SavePanelPresenter?

    init(
        operations: Operations = .live,
        isUnlocked: @escaping @MainActor () -> Bool = { !AuthManager.shared.isEnabled || AuthManager.shared.isUnlocked },
        presentSavePanel: SavePanelPresenter? = nil
    ) {
        self.operations = operations
        self.isUnlocked = isUnlocked
        self.savePanelPresenterOverride = presentSavePanel
    }

    func setPresentationSuppressed(_ suppressed: Bool) {
        isPresentationSuppressed = suppressed
        if suppressed {
            invalidateActiveExport()
        }
    }

    /// Cancels any active save panel, clears any active share item (removing its temp file),
    /// and bumps the generation token to invalidate in-flight export operations.
    func invalidateActiveExport() {
        exportGeneration &+= 1
        activeExportGeneration = nil
        #if os(macOS)
        if let panel = activeSavePanel {
            activeSavePanel = nil
            panel.cancel(nil)
        }
        #endif
        if let cancel = activeCancelHandler {
            activeCancelHandler = nil
            cancel()
        }
        clearActiveShareItem()
    }

    /// Clears the active iOS share item and removes its temporary CSV file.
    /// When `id` is provided, only clears if the current item matches `id` so stale
    /// dismissal callbacks cannot remove a newer share item's file.
    func clearActiveShareItem(matching id: UUID? = nil) {
        guard let item = activeShareItem else { return }
        if let id, item.id != id { return }
        activeShareItem = nil
        operations.removeTemporaryFile(item.url)
    }

    func shouldAcceptExport(generation: Int) -> Bool {
        !isPresentationSuppressed && isUnlocked() && exportGeneration == generation
    }

    func exportCSV(entries: [AuditEntry], suggestedFilename: String) async throws -> ExportOutcome {
        guard !isPresentationSuppressed && isUnlocked() else {
            return .blockedByLock
        }

        exportGeneration &+= 1
        let generation = exportGeneration
        activeExportGeneration = generation
        defer {
            if activeExportGeneration == generation {
                activeExportGeneration = nil
            }
        }

        let tempURL: URL
        do {
            tempURL = try await operations.writeTemporaryCSV(entries, suggestedFilename)
        } catch {
            guard shouldAcceptExport(generation: generation) else {
                return .blockedByLock
            }
            throw error
        }
        defer {
            operations.removeTemporaryFile(tempURL)
        }

        guard shouldAcceptExport(generation: generation) else {
            return .blockedByLock
        }

        let destinationURL: URL?
        if let presenter = savePanelPresenterOverride {
            destinationURL = await presenter(suggestedFilename) { [weak self] cancel in
                guard let self, self.shouldAcceptExport(generation: generation) else {
                    cancel()
                    return
                }
                self.activeCancelHandler = cancel
            }
            if exportGeneration == generation {
                activeCancelHandler = nil
            }
        } else {
            #if os(macOS)
            destinationURL = await presentLiveSavePanel(suggestedFilename: suggestedFilename)
            #else
            destinationURL = nil
            #endif
        }

        guard shouldAcceptExport(generation: generation) else {
            return .blockedByLock
        }
        guard let destinationURL else {
            return .cancelled
        }

        try operations.writeCSVAtomically(tempURL, destinationURL)
        return .saved(destinationURL)
    }

    /// Prepares a temporary CSV file for iOS share-sheet presentation under the same
    /// generation and lock/suppression ownership rules as `exportCSV`.
    func prepareShareCSV(entries: [AuditEntry], suggestedFilename: String) async throws -> ShareOutcome {
        guard !isPresentationSuppressed && isUnlocked() else {
            return .blockedByLock
        }

        clearActiveShareItem()
        exportGeneration &+= 1
        let generation = exportGeneration
        activeExportGeneration = generation
        defer {
            if activeExportGeneration == generation {
                activeExportGeneration = nil
            }
        }

        let tempURL: URL
        do {
            tempURL = try await operations.writeTemporaryCSV(entries, suggestedFilename)
        } catch {
            guard shouldAcceptExport(generation: generation) else {
                return .blockedByLock
            }
            throw error
        }

        guard shouldAcceptExport(generation: generation) else {
            operations.removeTemporaryFile(tempURL)
            return .blockedByLock
        }

        clearActiveShareItem()
        let item = AuditCSVShareItem(url: tempURL, generation: generation)
        activeShareItem = item
        return .ready(item)
    }

    #if os(macOS)
    private func presentLiveSavePanel(suggestedFilename: String) async -> URL? {
        await withCheckedContinuation { continuation in
            let panel = NSSavePanel()
            panel.title = "Export Audit Trail"
            panel.nameFieldStringValue = suggestedFilename
            panel.allowedContentTypes = [.commaSeparatedText]

            activeSavePanel = panel

            let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
                if let self, self.activeSavePanel === panel {
                    self.activeSavePanel = nil
                }
                if response == .OK, let dest = panel.url {
                    continuation.resume(returning: dest)
                } else {
                    continuation.resume(returning: nil)
                }
            }

            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: handleResponse)
            } else {
                panel.begin(completionHandler: handleResponse)
            }
        }
    }
    #endif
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

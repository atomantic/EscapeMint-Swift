import SwiftUI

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
    let expense: Double?
    let notes: String?
}

struct AuditTrailView: View {
    private var store: FundDataStore { .shared }
    @State private var platformFilter: String? = nil
    @State private var actionFilter: FundAction? = nil
    @State private var tickerSearch: String = ""
    @State private var debouncedTickerSearch: String = ""
    @State private var dateFrom: Date? = nil
    @State private var dateTo: Date? = nil
    @State private var reportState = ReportState()
    @State private var recomputeNonce: Int = 0
    @State private var filterAnnouncementText: String? = nil
    @State private var filterAnnouncementToken: Int = 0

    private var allEntries: [AuditEntry] { store.auditEntries }
    private var platforms: [String] { store.platforms }

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var columnScaleMetric: CGFloat = 100

    private var columnScale: CGFloat { columnScaleMetric / 100 }

    private func scaledColumnWidth(_ base: CGFloat) -> CGFloat {
        (base * columnScale).rounded()
    }

    static let tickerDebounceDelay: Duration = .milliseconds(200)

    struct FilterKey: Equatable, Sendable {
        let revision: Int
        let platform: String?
        let action: FundAction?
        let ticker: String
        let dateFrom: Date?
        let dateTo: Date?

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
        /// filter and store revision state.
        func currentReport(for visibleKey: FilterKey) -> Report? {
            guard completedKey == visibleKey else { return nil }
            return completedReport
        }

        /// True while waiting for initial computation, ticker debounce, or off-main
        /// recomputation to settle for `visibleKey`.
        func isUpdating(for visibleKey: FilterKey) -> Bool {
            currentReport(for: visibleKey) == nil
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

    private var visibleFilterKey: FilterKey {
        FilterKey(
            revision: store.revision,
            platform: platformFilter,
            action: actionFilter,
            ticker: tickerSearch,
            dateFrom: dateFrom,
            dateTo: dateTo
        )
    }

    private var computeFilterKey: FilterKey {
        FilterKey(
            revision: store.revision,
            platform: platformFilter,
            action: actionFilter,
            ticker: debouncedTickerSearch,
            dateFrom: dateFrom,
            dateTo: dateTo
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
        var dividends = 0.0

        init(_ source: [AuditEntry], platform: String? = nil, action: FundAction? = nil,
             ticker: String = "", from: String? = nil, to: String? = nil) {
            for entry in source {
                if let platform, entry.platform != platform { continue }
                if let action, (entry.action ?? .HOLD) != action { continue }
                if !ticker.isEmpty && !entry.ticker.localizedCaseInsensitiveContains(ticker) { continue }
                if let from, entry.date < from { continue }
                if let to, entry.date > to { continue }
                entries.append(entry)
                if entry.action == .BUY { buys += entry.amount ?? 0 }
                if entry.action == .SELL { sells += entry.amount ?? 0 }
                dividends += entry.dividend ?? 0
            }
        }
    }

    private var hasActiveFilters: Bool {
        platformFilter != nil || actionFilter != nil || !tickerSearch.isEmpty || dateFrom != nil || dateTo != nil
    }

    private var isDateRangeInverted: Bool {
        Self.isDateRangeInverted(from: dateFrom, to: dateTo)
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
        let anchor = dateTo ?? referenceDate
        let fallback = calendar.date(byAdding: .day, value: -30, to: anchor) ?? anchor
        return clampedFromDate(earliest ?? fallback, dateTo: dateTo)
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

    /// Filters and aggregates audit entries off the main actor, discarding stale
    /// results if the calling task was cancelled before completion.
    static func computeReportOffMain(
        entries: [AuditEntry],
        platform: String? = nil,
        action: FundAction? = nil,
        ticker: String = "",
        from: String? = nil,
        to: String? = nil
    ) async -> Report? {
        let computed = await Task.detached(priority: .userInitiated) {
            Report(entries, platform: platform, action: action, ticker: ticker, from: from, to: to)
        }.value
        guard !Task.isCancelled else { return nil }
        return computed
    }

    var body: some View {
        let currentReport = reportState.currentReport(for: visibleFilterKey)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                #if os(macOS)
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Audit Trail")
                            .font(.largeTitle).fontWeight(.bold).foregroundStyle(.textPrimary)
                            .sectionHeading()
                        Text("\(allEntries.count) total entries")
                            .font(.subheadline).foregroundStyle(.textSecondary)
                    }
                    Spacer()
                }
                #endif

                // Stats Cards
                #if os(macOS)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                    statsCards(currentReport)
                }
                #else
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                    statsCards(currentReport)
                }
                #endif

                // Filters
                #if os(macOS)
                macFilters
                #else
                compactFilters
                #endif

                // Entries
                if let report = currentReport {
                    if report.entries.isEmpty {
                        emptyStateCard
                    } else {
                        #if os(macOS)
                        macEntriesTable(report.entries)
                        #else
                        iosEntriesList(report.entries)
                        #endif
                    }
                } else {
                    loadingEntriesView
                }
            }
            .padding()
        }
        .background(Color.bg)
        .onChange(of: platforms) { _, available in
            if let platformFilter, !available.contains(platformFilter) { self.platformFilter = nil }
        }
        .statusAnnouncement(of: filterAnnouncementToken, debounce: .milliseconds(300)) {
            filterAnnouncementText
        }
        .task(id: tickerSearch) {
            guard let settled = await Self.debouncedQuery(for: tickerSearch) else { return }
            if debouncedTickerSearch == settled {
                if reportState.isUpdating(for: visibleFilterKey) {
                    recomputeNonce &+= 1
                }
            } else {
                debouncedTickerSearch = settled
            }
        }
        .task(id: computeTaskID) {
            let capturedKey = computeFilterKey
            let fromStr = capturedKey.dateFrom.map { isoDateFormatter.string(from: $0) }
            let toStr = capturedKey.dateTo.map { isoDateFormatter.string(from: $0) }
            if let computed = await Self.computeReportOffMain(
                entries: allEntries,
                platform: capturedKey.platform,
                action: capturedKey.action,
                ticker: capturedKey.ticker,
                from: fromStr,
                to: toStr
            ) {
                let previousKey = reportState.completedKey
                if reportState.publish(computed, for: capturedKey, currentVisibleKey: visibleFilterKey),
                   let previousKey,
                   !previousKey.hasSameFilters(as: capturedKey) {
                    filterAnnouncementText = StatusAnnouncementFormatter.filteredCount(
                        matching: computed.entries.count,
                        total: allEntries.count,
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
        #endif
    }

    // MARK: - Stats Cards Content

    @ViewBuilder
    private func statsCards(_ s: Report?) -> some View {
        if let s {
            let netFlow = s.buys - s.sells
            MetricCard(label: "Entries", value: "\(s.entries.count)")
            MetricCard(label: "Buys", value: formatCurrency(s.buys), color: .mint, trend: s.buys > 0 ? .inflow : .neutral)
            MetricCard(label: "Sells", value: formatCurrency(s.sells), color: .destructiveText, trend: s.sells > 0 ? .outflow : .neutral)
            MetricCard(label: "Net Flow", value: formatCurrencySigned(netFlow), color: Color.gain(netFlow), trend: MetricTrend.forValue(netFlow))
            MetricCard(label: "Dividends", value: formatCurrency(s.dividends), color: .mint, trend: s.dividends > 0 ? .inflow : .neutral)
        } else {
            let statusText = reportState.hasCompletedOnce ? "Updating" : "Loading"
            MetricCard(label: "Entries", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Buys", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Sells", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Net Flow", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
            MetricCard(label: "Dividends", value: "\u{2014}", color: .textMuted, accessibilityDirection: statusText)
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
    private var macFilters: some View {
        ViewThatFits(in: .horizontal) {
            macFilterRow.fixedSize(horizontal: true, vertical: false)
            compactFilters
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

            tickerFilterField(maxFieldWidth: 160)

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
    private func tickerFilterField(maxFieldWidth: CGFloat? = nil) -> some View {
        AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, horizontalSpacing: 6, verticalSpacing: 4) {
            Text("Ticker")
                .font(.subheadline)
                .foregroundStyle(.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)

            TextField("", text: $tickerSearch, prompt: Text("Search ticker..."))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: maxFieldWidth)
                .autocorrectionDisabled()
                .accessibilityLabel("Ticker")
                .accessibilityHint("Filter audit entries by ticker symbol")
        }
    }

    @ViewBuilder
    private var compactFilters: some View {
        VStack(spacing: 8) {
            tickerFilterField(maxFieldWidth: .infinity)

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
            if allEntries.isEmpty {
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
        dateFilter("From", selection: $dateFrom, maxDate: dateTo) {
            Self.defaultFromDate(for: allEntries, dateTo: dateTo)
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
        }
    }

    // MARK: - macOS Entries Table

    private func macEntriesTable(_ filteredEntries: [AuditEntry]) -> some View {
        let dateW = scaledColumnWidth(100)
        let fundW = scaledColumnWidth(80)
        let platformW = scaledColumnWidth(100)
        let valueW = scaledColumnWidth(100)
        let actionW = scaledColumnWidth(80)
        let amountW = scaledColumnWidth(100)
        let dividendW = scaledColumnWidth(90)
        let notesMinW = scaledColumnWidth(140)
        let minTableWidth = dateW + fundW + platformW + valueW + actionW + amountW + dividendW + notesMinW + 24

        return ScrollView(.horizontal, showsIndicators: true) {
            LazyVStack(spacing: 0) {
                HStack(spacing: 0) {
                    headerCell("Date", width: dateW)
                    headerCell("Fund", width: fundW)
                    headerCell("Platform", width: platformW)
                    headerCell("Value", width: valueW, alignment: .trailing)
                    headerCell("Action", width: actionW)
                    headerCell("Amount", width: amountW, alignment: .trailing)
                    headerCell("Dividend", width: dividendW, alignment: .trailing)
                    headerCell("Notes", width: nil, minWidth: notesMinW)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(Color.bgCard.opacity(0.8))
                .accessibilityHidden(true)

                Divider()

                ForEach(filteredEntries) { entry in
                    Button {
                        NotificationCenter.default.postSelectFund(id: entry.fundId)
                    } label: {
                        HStack(spacing: 0) {
                            textCell(entry.date, width: dateW, color: .textSecondary)
                            tickerCell(entry.ticker, width: fundW)
                            textCell(entry.platform.capitalized, width: platformW, color: .textSecondary)
                            textCell(formatCurrency(entry.value), width: valueW, alignment: .trailing)
                            actionCell(entry.action, width: actionW)
                            textCell(entry.amount.map { formatCurrency($0) } ?? "-", width: amountW, alignment: .trailing)
                            textCell(entry.dividend.map { formatCurrency($0) } ?? "-", width: dividendW, alignment: .trailing, color: entry.dividend != nil ? .mint : .textMuted)
                            textCell(entry.notes ?? "", width: nil, minWidth: notesMinW, color: .textMuted)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 12)
                        .background(Color.bgCard)
                    }
                    .buttonStyle(.plain) // Full-row audit table button
                    .accessibleTableRow(columns: auditRowColumns(for: entry), isButton: true)

                    Divider().opacity(0.5)
                }
            }
            .frame(minWidth: minTableWidth)
        }
        .scrollIndicators(.visible)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 8))
    }

    private func auditRowColumns(for entry: AuditEntry) -> [AccessibleTableColumn] {
        var columns: [AccessibleTableColumn] = [
            AccessibleTableColumn("Date", value: entry.date),
            AccessibleTableColumn("Fund", value: entry.ticker.uppercased()),
            AccessibleTableColumn("Platform", value: entry.platform.capitalized),
            AccessibleTableColumn("Value", value: formatCurrency(entry.value)),
            AccessibleTableColumn("Action", value: (entry.action ?? .HOLD).rawValue),
            AccessibleTableColumn("Amount", value: entry.amount.map { formatCurrency($0) }),
            AccessibleTableColumn("Dividend", value: entry.dividend.map { formatCurrency($0) })
        ]
        if let notes = entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            columns.append(AccessibleTableColumn("Notes", value: notes))
        }
        return columns
    }

    // MARK: - iOS Entries List

    @ViewBuilder
    private func iosEntriesList(_ filteredEntries: [AuditEntry]) -> some View {
        LazyVStack(spacing: 6) {
            ForEach(filteredEntries) { entry in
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
                .accessibleTableRow(columns: auditRowColumns(for: entry), isButton: true)
            }
        }
    }

    // MARK: - Cell Helpers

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
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .frame(width: width, alignment: alignment)
            .frame(minWidth: minWidth, maxWidth: width == nil ? .infinity : nil, alignment: alignment)
    }

    private func tickerCell(_ ticker: String, width: CGFloat) -> some View {
        Text(ticker.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.mint)
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
    }

    private func actionCell(_ action: FundAction?, width: CGFloat) -> some View {
        let resolved = action ?? .HOLD
        return Text(resolved.rawValue)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.forAction(resolved))
            .frame(width: width, alignment: .leading)
    }

    // MARK: - Actions

    private func clearFilters() {
        platformFilter = nil
        actionFilter = nil
        tickerSearch = ""
        debouncedTickerSearch = ""
        dateFrom = nil
        dateTo = nil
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

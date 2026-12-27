import SwiftUI

struct AuditEntry: Identifiable {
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
    @State private var dateFrom: Date? = nil
    @State private var dateTo: Date? = nil

    private var allEntries: [AuditEntry] { store.auditEntries }
    private var platforms: [String] { store.platforms }

    @Environment(\.dynamicTypeSize) private var typeSize

    /// Rows and totals share the same complete filter result, even when the
    /// history is longer than the number of rows rendered on screen.
    struct Report {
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

    var body: some View {
        let report = Report(allEntries, platform: platformFilter, action: actionFilter, ticker: tickerSearch,
                            from: dateFrom.map { isoDateFormatter.string(from: $0) },
                            to: dateTo.map { isoDateFormatter.string(from: $0) })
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
                    statsCards(report)
                }
                #else
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                    statsCards(report)
                }
                #endif

                // Filters
                #if os(macOS)
                macFilters
                #else
                compactFilters
                #endif

                // Entries
                if report.entries.isEmpty {
                    emptyStateCard
                } else {
                    #if os(macOS)
                    macEntriesTable(report.entries)
                    #else
                    iosEntriesList(report.entries)
                    #endif
                }
            }
            .padding()
        }
        .background(Color.bg)
        .onChange(of: platforms) { _, available in
            if let platformFilter, !available.contains(platformFilter) { self.platformFilter = nil }
        }
        #if os(iOS)
        .navigationTitle("Audit Trail")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: - Stats Cards Content

    @ViewBuilder
    private func statsCards(_ s: Report) -> some View {
        let netFlow = s.buys - s.sells
        MetricCard(label: "Entries", value: "\(s.entries.count)")
        MetricCard(label: "Buys", value: formatCurrency(s.buys), color: .mint, trend: s.buys > 0 ? .inflow : .neutral)
        MetricCard(label: "Sells", value: formatCurrency(s.sells), color: .red, trend: s.sells > 0 ? .outflow : .neutral)
        MetricCard(label: "Net Flow", value: formatCurrencySigned(netFlow), color: Color.gain(netFlow), trend: MetricTrend.forValue(netFlow))
        MetricCard(label: "Dividends", value: formatCurrency(s.dividends), color: .mint, trend: s.dividends > 0 ? .inflow : .neutral)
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

            TextField("Search ticker...", text: $tickerSearch)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)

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
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .padding(.horizontal, 4)
    }

    // MARK: - iOS Filters

    @ViewBuilder
    private var compactFilters: some View {
        VStack(spacing: 8) {
            TextField("Search ticker...", text: $tickerSearch)
                .textFieldStyle(.roundedBorder)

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
                    .foregroundStyle(isDateRangeInverted ? .orange : .mint)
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
                        .buttonStyle(.borderedProminent)
                        .tint(.accentFill)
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
                .buttonStyle(.plain)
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
        LazyVStack(spacing: 0) {
            HStack(spacing: 0) {
                headerCell("Date", width: 100)
                headerCell("Fund", width: 80)
                headerCell("Platform", width: 100)
                headerCell("Value", width: 100, alignment: .trailing)
                headerCell("Action", width: 80)
                headerCell("Amount", width: 100, alignment: .trailing)
                headerCell("Dividend", width: 90, alignment: .trailing)
                headerCell("Notes", width: nil)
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
                        textCell(entry.date, width: 100, color: .textSecondary)
                        tickerCell(entry.ticker, width: 80)
                        textCell(entry.platform.capitalized, width: 100, color: .textSecondary)
                        textCell(formatCurrency(entry.value), width: 100, alignment: .trailing)
                        actionCell(entry.action, width: 80)
                        textCell(entry.amount.map { formatCurrency($0) } ?? "-", width: 100, alignment: .trailing)
                        textCell(entry.dividend.map { formatCurrency($0) } ?? "-", width: 90, alignment: .trailing, color: entry.dividend != nil ? .mint : .textMuted)
                        textCell(entry.notes ?? "", width: nil, color: .textMuted)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 12)
                    .background(Color.bgCard)
                }
                .buttonStyle(.plain)
                .accessibleTableRow(columns: auditRowColumns(for: entry), isButton: true)

                Divider().opacity(0.5)
            }
        }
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
                NavigationLink(destination: FundDetailView(fundId: entry.fundId)) {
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
                .buttonStyle(.plain)
                .accessibleTableRow(columns: auditRowColumns(for: entry), isButton: true)
            }
        }
    }

    // MARK: - Cell Helpers

    private func headerCell(_ title: String, width: CGFloat?, alignment: Alignment = .leading) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.textMuted)
            .frame(width: width, alignment: alignment)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
    }

    private func textCell(_ text: String, width: CGFloat?, alignment: Alignment = .leading, color: Color = .textPrimary) -> some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
            .frame(width: width, alignment: alignment)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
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
        dateFrom = nil
        dateTo = nil
    }

}

#if DEBUG
#Preview("AuditTrail") {
    PreviewData.seedStore()
    return NavigationStack { AuditTrailView() }
}

#Preview("AuditTrail — Dark") {
    PreviewData.seedStore()
    return NavigationStack { AuditTrailView() }
        .preferredColorScheme(.dark)
}
#endif

import SwiftUI
import Charts

// Portfolio time-series computation (FundMetricsCursor, computePortfolioTimeSeries,
// PortfolioTimeSeriesPoint) lives in Engine/PortfolioTimeSeries.swift.

// MARK: - Allocation Pie Charts

enum AllocationChartEmptyState {
    static let message = "No active funds hold a positive balance."

    static func accessibilityLabel(for title: String) -> String {
        "\(title). \(message)"
    }
}

private struct AllocationEmptyStatePlaceholder: View {
    let title: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "chart.pie")
                .font(.callout)
                .foregroundStyle(.textMuted)
                .accessibilityHidden(true)
            Text(AllocationChartEmptyState.message)
                .font(.caption)
                .foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AllocationChartEmptyState.accessibilityLabel(for: title))
    }
}

struct AllocationPieSlice: Identifiable, Equatable, Sendable {
    let rank: Int
    let label: String
    let value: Double
    let color: Color
    let category: FundCategory?

    var id: Int { rank }

    /// Minimum slice share (8%) required to draw an inline rank badge directly on
    /// the donut wedge so narrow wedges do not suffer overlapping text (WCAG 2.2 SC 1.4.1).
    static let inlineBadgeThreshold: Double = 0.08

    func showsInlineBadge(total: Double) -> Bool {
        guard total > 0, value.isFinite, value > 0 else { return false }
        return (value / total) >= Self.inlineBadgeThreshold
    }
}

struct FundAllocationChart: View {
    nonisolated static let maxIndividualSlices = 10
    nonisolated static let otherSliceColor: Color = .gray

    let summaries: [FundSummary]

    nonisolated static func makeSlices(from summaries: [FundSummary]) -> [AllocationPieSlice] {
        let positive = summaries
            .filter { $0.currentValue > 0 }
            .sorted {
                if $0.currentValue != $1.currentValue {
                    return $0.currentValue > $1.currentValue
                }
                return $0.fund.id < $1.fund.id
            }

        let palette = Color.fundPalette
        var result: [AllocationPieSlice] = positive
            .prefix(maxIndividualSlices)
            .enumerated()
            .map { index, summary in
                AllocationPieSlice(
                    rank: index + 1,
                    label: summary.fund.ticker.uppercased(),
                    value: summary.currentValue,
                    color: palette[index % palette.count],
                    category: summary.fund.config.category
                )
            }

        if positive.count > maxIndividualSlices {
            let otherValue = positive.dropFirst(maxIndividualSlices).reduce(0.0) { $0 + $1.currentValue }
            if otherValue > 0 {
                result.append(
                    AllocationPieSlice(
                        rank: result.count + 1,
                        label: "Other",
                        value: otherValue,
                        color: otherSliceColor,
                        category: nil
                    )
                )
            }
        }

        return result
    }

    private var slices: [AllocationPieSlice] {
        Self.makeSlices(from: summaries)
    }

    var body: some View {
        let slices = self.slices
        AllocationPieChart(
            title: "Fund Allocation",
            slices: slices,
            preserveTrailingSliceInLegend: slices.count > Self.maxIndividualSlices
        )
    }
}

struct PlatformAllocationChart: View {
    let summaries: [FundSummary]

    nonisolated static func makeSlices(from summaries: [FundSummary]) -> [AllocationPieSlice] {
        let palette = Color.platformPalette
        let grouped = Dictionary(grouping: summaries, by: { $0.fund.platform })
        return grouped.map { platform, sums in
            (platform.capitalized, sums.reduce(0.0) { $0 + $1.currentValue })
        }
        .filter { $0.1 > 0 }
        .sorted { $0.1 > $1.1 }
        .enumerated()
        .map { i, item in
            AllocationPieSlice(
                rank: i + 1,
                label: item.0,
                value: item.1,
                color: palette[i % palette.count],
                category: nil
            )
        }
    }

    private var slices: [AllocationPieSlice] {
        Self.makeSlices(from: summaries)
    }

    var body: some View {
        AllocationPieChart(title: "Platform Allocation", slices: slices)
    }
}

struct PortfolioAllocationChart: View {
    let summaries: [FundSummary]

    private static let categoryOrder: [FundCategory] = [.liquidity, .yield, .sov, .volatility]

    private var categories: [(category: FundCategory, label: String, value: Double, color: Color)] {
        let grouped = Dictionary(grouping: summaries, by: { s -> FundCategory in
            if s.isCash { return .liquidity }
            return s.fund.config.category ?? .volatility
        })
        return Self.categoryOrder.compactMap { cat in
            guard let sums = grouped[cat] else { return nil }
            let info = categoryConfig[cat]
            let value = sums.reduce(0.0) { $0 + $1.currentValue }
            guard value > 0 else { return nil }
            return (
                category: cat,
                label: info?.label ?? cat.rawValue,
                value: value,
                color: info?.color ?? .gray
            )
        }
    }

    private var marginStats: (available: Double, borrowed: Double) {
        summaries.reduce((0.0, 0.0)) { acc, s in
            let entry = s.fund.entries.last
            return (acc.0 + (entry?.margin_available ?? 0), acc.1 + (entry?.margin_borrowed ?? 0))
        }
    }

    nonisolated static func makeChartDescriptor(
        categories: [(label: String, value: Double)]
    ) -> LazyAccessibleChartDescriptor? {
        guard !categories.isEmpty else { return nil }
        let chartTitle = "Portfolio Allocation"
        let summary = AccessibleChartDescriptor.categoricalSummary(
            slices: categories,
            yFormat: .currency(decimals: 2)
        )
        let key = AccessibleChartDescriptorKey(
            title: chartTitle,
            summary: summary,
            pointCount: categories.count,
            seriesCount: 1,
            contentFingerprint: AccessibleChartContentFingerprint.categorical(slices: categories)
        )
        return LazyAccessibleChartDescriptor(key: key) {
            AccessibleChartDescriptor.categorical(
                title: chartTitle,
                summary: summary,
                categoryAxisTitle: "Category",
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                slices: categories
            )
        }
    }

    nonisolated static func categoryRowAccessibilityLabel(
        label: String,
        value: Double,
        percentage: Double
    ) -> String {
        "\(label): \(formatCurrency(value)), \(formatPercent(percentage))"
    }

    nonisolated static func marginRowAccessibilityLabel(
        available: Double,
        borrowed: Double
    ) -> String {
        var parts = ["Margin Capacity: \(formatCurrency(available)) available"]
        if borrowed > 0 {
            parts.append("\(formatCurrency(borrowed)) used")
        }
        parts.append("Borrowing capacity from holdings (not an allocation)")
        return parts.joined(separator: ", ")
    }

    nonisolated static func shouldShowEmptyState(
        categoryCount: Int,
        marginAvailable: Double,
        marginBorrowed: Double
    ) -> Bool {
        categoryCount == 0 && marginAvailable <= 0 && marginBorrowed <= 0
    }

    var body: some View {
        // Compute the category grouping once; `categories` builds a Dictionary(grouping:)
        // and was previously re-evaluated for every ForEach iteration and by `total`.
        let categories = self.categories
        let total = categories.reduce(0) { $0 + $1.value }
        let margin = marginStats
        let descriptor = Self.makeChartDescriptor(
            categories: categories.map { (label: $0.label, value: $0.value) }
        )
        let isEmpty = Self.shouldShowEmptyState(
            categoryCount: categories.count,
            marginAvailable: margin.available,
            marginBorrowed: margin.borrowed
        )
        VStack(alignment: .leading, spacing: 8) {
            Text("Portfolio Allocation")
                .font(.subheadline).fontWeight(.medium).foregroundStyle(.textPrimary)
                .accessibleChart(
                    label: descriptor?.accessibilityLabel,
                    lazyDescriptor: descriptor
                )
                .sectionHeading()

            if isEmpty {
                AllocationEmptyStatePlaceholder(title: "Portfolio Allocation")
            } else {
                ForEach(categories.indices, id: \.self) { i in
                    let cat = categories[i]
                    let pct = total > 0 ? cat.value / total : 0
                    VStack(alignment: .leading, spacing: 3) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 4) {
                                CategoryBadge(category: cat.category, size: 9)
                                Text(cat.label)
                                    .font(.caption).foregroundStyle(.textSecondary)
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 8)
                                Text(formatCurrency(cat.value))
                                    .font(.caption).fontWeight(.medium).foregroundStyle(.textPrimary)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(formatPercent(pct))
                                    .font(.caption2).foregroundStyle(.textMuted)
                                    .monospacedDigit()
                                    .fixedSize(horizontal: true, vertical: false)
                                    .frame(minWidth: 44, alignment: .trailing)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    CategoryBadge(category: cat.category, size: 9)
                                    Text(cat.label)
                                        .font(.caption).foregroundStyle(.textSecondary)
                                }
                                HStack(spacing: 8) {
                                    Text(formatCurrency(cat.value))
                                        .font(.caption).fontWeight(.medium).foregroundStyle(.textPrimary)
                                    Text(formatPercent(pct))
                                        .font(.caption2).foregroundStyle(.textMuted)
                                        .monospacedDigit()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(cat.color)
                                .frame(width: geo.size.width * pct, height: 6)
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.categoryRowAccessibilityLabel(label: cat.label, value: cat.value, percentage: pct))
                }

                if margin.available > 0 || margin.borrowed > 0 {
                    if !categories.isEmpty {
                        Divider()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text("Margin Capacity")
                                    .font(.caption).foregroundStyle(.textSecondary)
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 8)
                                Text(formatCurrency(margin.available))
                                    .font(.caption).fontWeight(.medium).foregroundStyle(.textPrimary)
                                    .fixedSize(horizontal: true, vertical: false)
                                if margin.borrowed > 0 {
                                    Text("(\(formatCurrency(margin.borrowed)) used)")
                                        .font(.caption2).foregroundStyle(.textMuted)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Margin Capacity")
                                    .font(.caption).foregroundStyle(.textSecondary)
                                FlowLayout(spacing: 6, lineSpacing: 2, alignment: .leading) {
                                    Text(formatCurrency(margin.available))
                                        .font(.caption).fontWeight(.medium).foregroundStyle(.textPrimary)
                                    if margin.borrowed > 0 {
                                        Text("(\(formatCurrency(margin.borrowed)) used)")
                                            .font(.caption2).foregroundStyle(.textMuted)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        GeometryReader { geo in
                            let totalMargin = margin.available + margin.borrowed
                            let borrowedPct = totalMargin > 0 ? margin.borrowed / totalMargin : 0
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3)
                                    .strokeBorder(Color.chartPurple, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                    .frame(height: 6)
                                if borrowedPct > 0 {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.chartPurple)
                                        .frame(width: geo.size.width * borrowedPct, height: 6)
                                }
                            }
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                        Text("Borrowing capacity from holdings (not an allocation)")
                            .font(.caption2).foregroundStyle(.textMuted)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.marginRowAccessibilityLabel(available: margin.available, borrowed: margin.borrowed))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
        .cardStyle()
    }
}

struct AllocationPieChart: View {
    nonisolated static let maxVisibleLegendSlices = 6

    let title: String
    let slices: [AllocationPieSlice]
    var preserveTrailingSliceInLegend: Bool = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var donutDiameter: CGFloat = 84

    nonisolated static func compactLegendSlices(
        from slices: [AllocationPieSlice],
        maxCount: Int = maxVisibleLegendSlices,
        preserveTrailingSlice: Bool = false
    ) -> (visible: [AllocationPieSlice], omittedCount: Int) {
        guard maxCount > 0 else { return ([], slices.count) }
        guard slices.count > maxCount else { return (slices, 0) }
        if preserveTrailingSlice, maxCount >= 2, let trailing = slices.last {
            let visible = Array(slices.prefix(maxCount - 1)) + [trailing]
            return (visible, slices.count - visible.count)
        }
        let visible = Array(slices.prefix(maxCount))
        return (visible, slices.count - visible.count)
    }

    nonisolated static func legendRowAccessibilityLabel(
        for slice: AllocationPieSlice,
        total: Double
    ) -> String {
        let pct = total > 0 ? slice.value / total : 0
        var parts = ["Rank \(slice.rank)"]
        if let category = slice.category {
            parts.append("\(category.displayName) category")
        }
        parts.append("\(slice.label): \(formatCurrency(slice.value))")
        parts.append(formatPercent(pct))
        return parts.joined(separator: ", ")
    }

    private var total: Double { slices.reduce(0) { $0 + $1.value } }

    @ViewBuilder
    private func sliceBadges(for slice: AllocationPieSlice) -> some View {
        ScaledRankBadge(
            slice.rank,
            baseDiameter: 16,
            foregroundColor: .textPrimary,
            backgroundColor: .bgInput,
            borderColor: .cardBorder,
            fontWeight: .semibold
        )
        .accessibilityHidden(true)
        if let category = slice.category {
            CategoryBadge(category: category, size: 9)
        }
    }

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard !slices.isEmpty else { return nil }
        let chartTitle = title
        let sliceData = slices.map { (label: $0.label, value: $0.value) }
        let summary = AccessibleChartDescriptor.categoricalSummary(
            slices: sliceData,
            yFormat: .currency(decimals: 2)
        )
        let key = AccessibleChartDescriptorKey(
            title: chartTitle,
            summary: summary,
            pointCount: sliceData.count,
            seriesCount: 1,
            contentFingerprint: AccessibleChartContentFingerprint.categorical(slices: sliceData)
        )
        return LazyAccessibleChartDescriptor(key: key) {
            AccessibleChartDescriptor.categorical(
                title: chartTitle,
                summary: summary,
                categoryAxisTitle: "Allocation",
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                slices: sliceData
            )
        }
    }

    var body: some View {
        let descriptor = chartDescriptor
        let chartDiameter = dynamicTypeSize.isAccessibilitySize ? min(donutDiameter, 160) : 84
        let chartTotal = total
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline).fontWeight(.medium).foregroundStyle(.textPrimary)
                .sectionHeading()

            if slices.isEmpty {
                AllocationEmptyStatePlaceholder(title: title)
            } else {
                AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, spacing: 12) {
                    Chart(slices) { slice in
                        SectorMark(
                            angle: .value(slice.label, slice.value),
                            innerRadius: .ratio(0.52),
                            angularInset: 1.5
                        )
                        .foregroundStyle(slice.color)
                        .annotation(position: .overlay) {
                            if slice.showsInlineBadge(total: chartTotal) {
                                ScaledRankBadge(
                                    slice.rank,
                                    baseDiameter: 15,
                                    maxDiameter: 24,
                                    foregroundColor: .textPrimary,
                                    backgroundColor: .bgCard,
                                    borderColor: nil,
                                    fontWeight: .bold
                                )
                                .accessibilityHidden(true)
                            }
                        }
                    }
                    .background(Color.bgCard)
                    .frame(width: chartDiameter, height: chartDiameter)
                    .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, alignment: .center)
                    .accessibleChart(
                        label: descriptor?.accessibilityLabel ?? AllocationChartEmptyState.accessibilityLabel(for: title),
                        lazyDescriptor: descriptor
                    )

                    let legend = Self.compactLegendSlices(
                        from: slices,
                        preserveTrailingSlice: preserveTrailingSliceInLegend
                    )
                    VStack(alignment: .leading, spacing: dynamicTypeSize.isAccessibilitySize ? 8 : 4) {
                        ForEach(legend.visible) { slice in
                            let pct = chartTotal > 0 ? slice.value / chartTotal : 0
                            VStack(alignment: .leading, spacing: 2) {
                                if dynamicTypeSize.isAccessibilitySize {
                                    ViewThatFits(in: .horizontal) {
                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                            HStack(spacing: 4) {
                                                sliceBadges(for: slice)
                                                Text(slice.label)
                                                    .font(.caption).foregroundStyle(.textSecondary)
                                                    .fixedSize(horizontal: true, vertical: false)
                                            }
                                            Spacer(minLength: 8)
                                            Text(formatCurrency(slice.value))
                                                .font(.caption).fontWeight(.medium).foregroundStyle(.textPrimary)
                                                .monospacedDigit()
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 4) {
                                                sliceBadges(for: slice)
                                                Text(slice.label)
                                                    .font(.caption).foregroundStyle(.textSecondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            Text(formatCurrency(slice.value))
                                                .font(.caption).fontWeight(.medium).foregroundStyle(.textPrimary)
                                                .monospacedDigit()
                                        }
                                    }
                                } else {
                                    HStack(spacing: 4) {
                                        sliceBadges(for: slice)
                                        Text(slice.label)
                                            .font(.caption).foregroundStyle(.textSecondary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(formatCurrency(slice.value))
                                            .font(.caption).fontWeight(.medium).foregroundStyle(.textPrimary)
                                    }
                                }
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(slice.color)
                                        .frame(width: geo.size.width * pct, height: 4)
                                }
                                .frame(height: 4)
                                .accessibilityHidden(true)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Self.legendRowAccessibilityLabel(for: slice, total: chartTotal))
                        }
                        if legend.omittedCount > 0 {
                            Text("+ \(legend.omittedCount) more")
                                .font(.caption2).foregroundStyle(.textMuted)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
        .cardStyle()
    }
}

// MARK: - Dashboard Time Series Charts

private struct DashboardPerformanceChart: View {
    let title: String
    let inspectionTitle: String
    let yAxisTitle: String
    let isPercent: Bool
    let seriesSuffix: String
    let points: [PortfolioTimeSeriesPoint]
    let realized: @Sendable (PortfolioTimeSeriesPoint) -> Double
    let unrealized: (@Sendable (PortfolioTimeSeriesPoint) -> Double)?
    let liquid: @Sendable (PortfolioTimeSeriesPoint) -> Double
    let formatValue: @Sendable (Double) -> String

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        var specs: [AccessibleSeriesSpec<PortfolioTimeSeriesPoint>] = [
            AccessibleSeriesSpec(name: "Realized\(seriesSuffix)", value: realized)
        ]
        if let unrealized {
            specs.append(AccessibleSeriesSpec(name: "Unrealized\(seriesSuffix)", value: unrealized))
        }
        specs.append(AccessibleSeriesSpec(name: "Liquid\(seriesSuffix)", value: liquid))
        let parts = specs.map { "\($0.name) \(formatValue($0.value(last)))" }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest \(parts.joined(separator: ", "))."
        return LazyAccessibleChartDescriptor.timeSeries(
            title: title,
            summary: summary,
            points: points,
            minPoints: 2,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: yAxisTitle,
            yFormat: isPercent ? .percent : .currency(decimals: 2),
            mode: isPercent ? "percent" : "currency",
            series: specs
        )
    }

    var body: some View {
        let data = points
        let hasNegative = data.contains { realized($0) < 0 || liquid($0) < 0 }
        let liquidStyle: ChartSeriesStyle = unrealized == nil ? .dashed : .dotted

        EMChartCard(title: title) {
            if let last = data.last {
                LegendLine(color: .mint, style: .solid, label: "Realized \(formatValue(realized(last)))")
                if let unrealized {
                    LegendLine(color: .chartOrange, style: .dashed, label: "Unrealized \(formatValue(unrealized(last)))")
                }
                LegendLine(color: .chartBlue, style: liquidStyle, label: "Liquid \(formatValue(liquid(last)))")
            }
        } chart: {
            if data.count >= 2 {
                Chart {
                    ForEach(data) { pt in
                        let d = pt.parsedDate
                        AreaMark(x: .value("Date", d), y: .value("Liquid", liquid(pt)))
                            .foregroundStyle(Color.chartBlue.opacity(0.1))
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("Realized", realized(pt)))
                            .foregroundStyle(by: .value("Type", "Realized"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        if let unrealized {
                            LineMark(x: .value("Date", d), y: .value("Unrealized", unrealized(pt)))
                                .foregroundStyle(by: .value("Type", "Unrealized"))
                                .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                                .interpolationMethod(.monotone)
                        }
                        LineMark(x: .value("Date", d), y: .value("Liquid", liquid(pt)))
                            .foregroundStyle(by: .value("Type", "Liquid"))
                            .lineStyle(liquidStyle.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if hasNegative { emZeroLine() }
                }
                .chartForegroundStyleScale(
                    unrealized == nil
                        ? ["Realized": Color.mint, "Liquid": Color.chartBlue]
                        : ["Realized": Color.mint, "Unrealized": Color.chartOrange, "Liquid": Color.chartBlue]
                )
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(data)) }
                .chartYAxis { if isPercent { emPercentAxis() } else { emCurrencyAxis() } }
                .chartLegend(.hidden)
                .scaledChartHeight(Layout.dashboardChartHeight)
                .accessibleChartInspection(title: inspectionTitle, entries: data, lazyDescriptor: chartDescriptor) { pt in
                    var lines = [ChartReadoutLine(label: "Realized", value: formatValue(realized(pt)), color: .mint, style: .solid)]
                    if let unrealized {
                        lines.append(ChartReadoutLine(label: "Unrealized", value: formatValue(unrealized(pt)), color: .chartOrange, style: .dashed))
                    }
                    lines.append(ChartReadoutLine(label: "Liquid", value: formatValue(liquid(pt)), color: .chartBlue, style: liquidStyle))
                    return lines
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

struct DashboardAPYChart: View {
    let points: [PortfolioTimeSeriesPoint]

    var body: some View {
        DashboardPerformanceChart(
            title: "APY",
            inspectionTitle: "APY (%)",
            yAxisTitle: "APY",
            isPercent: true,
            seriesSuffix: " APY",
            points: points,
            realized: \.realizedAPY,
            unrealized: nil,
            liquid: \.liquidAPY,
            formatValue: { formatPercent($0) }
        )
    }
}

struct DashboardGainChart: View {
    let points: [PortfolioTimeSeriesPoint]

    var body: some View {
        DashboardPerformanceChart(
            title: "Gain ($)",
            inspectionTitle: "Gain ($)",
            yAxisTitle: "Gain",
            isPercent: false,
            seriesSuffix: "",
            points: points,
            realized: \.realized,
            unrealized: \.unrealized,
            liquid: \.liquid,
            formatValue: { formatCurrency($0) }
        )
    }
}

struct DashboardValueChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Value \(formatCurrency(last.totalValue)), Invested \(formatCurrency(last.totalInvested))."
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Value & Allocation",
            summary: summary,
            points: points,
            minPoints: 2,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Value",
            yFormat: .currency(decimals: 2),
            series: [
                AccessibleSeriesSpec(name: "Value", value: \.totalValue),
                AccessibleSeriesSpec(name: "Invested", value: \.totalInvested),
            ]
        )
    }

    var body: some View {
        let data = points

        EMChartCard(title: "Value & Allocation") {
            if let last = data.last {
                LegendLine(color: .mint, style: .solid, label: "Value \(formatCurrency(last.totalValue))")
                LegendLine(color: .chartPurple, style: .dashed, label: "Invested \(formatCurrency(last.totalInvested))")
            }
        } chart: {
            if data.count >= 2 {
                Chart(data) { pt in
                    let d = pt.parsedDate
                    AreaMark(x: .value("Date", d), y: .value("Invested", pt.totalInvested))
                        .foregroundStyle(
                            .linearGradient(
                                colors: [Color.chartPurple.opacity(0.2), Color.chartPurple.opacity(0.0)],
                                startPoint: .top, endPoint: .bottom
                            )
                        )
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", d), y: .value("Invested", pt.totalInvested), series: .value("Series", "Invested"))
                        .foregroundStyle(Color.chartPurple)
                        .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", d), y: .value("Value", pt.totalValue), series: .value("Series", "Value"))
                        .foregroundStyle(Color.mint)
                        .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        .interpolationMethod(.monotone)
                }
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(data)) }
                .chartYAxis { emCurrencyAxis() }
                .scaledChartHeight(Layout.dashboardChartHeight)
                .accessibleChartInspection(title: "Value & Allocation", entries: data, lazyDescriptor: chartDescriptor) { pt in
                    [
                        ChartReadoutLine(label: "Value", value: formatCurrency(pt.totalValue), color: .mint, style: .solid),
                        ChartReadoutLine(label: "Invested", value: formatCurrency(pt.totalInvested), color: .chartPurple, style: .dashed),
                    ]
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

struct DashboardFundSizeChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private let fundColors = Color.fundPalette

    nonisolated static let maxVisibleTickers = 5
    nonisolated static let otherReadoutStyle = ChartSeriesStyle(dash: [2, 2], lineWidth: 1.5, symbol: .plus)

    nonisolated static func overflowTickerCount(for tickers: [String]) -> Int {
        max(0, tickers.count - maxVisibleTickers)
    }

    nonisolated static func overflowLegendLabel(for tickers: [String]) -> String? {
        let overflow = overflowTickerCount(for: tickers)
        return overflow > 0 ? "+ \(overflow) more" : nil
    }

    nonisolated static func cumulativeFundTops(
        for point: PortfolioTimeSeriesPoint,
        tickers: [String]
    ) -> [Double] {
        point.cumulativeFundTops.count == tickers.count && point.cumulativeFundTopsTickers == tickers
            ? point.cumulativeFundTops
            : computeCumulativeFundTops(for: point, tickers: tickers)
    }

    nonisolated static func readoutLines(
        for point: PortfolioTimeSeriesPoint,
        tickers: [String],
        colors: [Color] = Color.fundPalette
    ) -> [ChartReadoutLine] {
        var lines: [ChartReadoutLine] = tickers.prefix(maxVisibleTickers).enumerated().map { i, ticker in
            ChartReadoutLine(
                label: ticker,
                value: formatCurrency(point.perFundValues[ticker] ?? 0),
                color: colors[i % colors.count],
                style: ChartSeriesStyle.style(for: i)
            )
        }
        let remaining = tickers.dropFirst(maxVisibleTickers)
        if !remaining.isEmpty {
            let otherTotal = remaining.reduce(0.0) { $0 + (point.perFundValues[$1] ?? 0) }
            let unit = remaining.count == 1 ? "fund" : "funds"
            lines.append(
                ChartReadoutLine(
                    label: "Other (\(remaining.count) \(unit))",
                    value: formatCurrency(otherTotal),
                    color: .textSecondary,
                    style: otherReadoutStyle
                )
            )
        }
        return lines
    }

    private func makeChartDescriptor(data: [PortfolioTimeSeriesPoint], tickers: [String]) -> LazyAccessibleChartDescriptor? {
        guard data.count >= 2, !tickers.isEmpty, let first = data.first, let last = data.last else { return nil }
        let breakdown = tickers.map { ticker in
            "\(ticker) \(formatCurrency(last.perFundValues[ticker] ?? 0))"
        }.joined(separator: ", ")
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)) across \(tickers.count) funds totaling \(formatCurrency(last.totalFundSize)): \(breakdown)."
        let specs = tickers.map { ticker in
            AccessibleSeriesSpec<PortfolioTimeSeriesPoint>(name: ticker) { pt in
                pt.perFundValues[ticker] ?? 0
            }
        }
        return LazyAccessibleChartDescriptor.stackedArea(
            title: "Total Fund Size",
            summary: summary,
            points: data,
            minPoints: 2,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Fund Size",
            yFormat: .currency(decimals: 2),
            series: specs
        )
    }

    var body: some View {
        let data = points
        // Collect unique fund tickers across all points (ordered by final value)
        let tickers: [String] = data.last?.sortedTickers ?? []

        EMChartCard(title: "Total Fund Size") {
            ForEach(tickers.prefix(Self.maxVisibleTickers).indices, id: \.self) { i in
                LegendLine(color: fundColors[i % fundColors.count], style: ChartSeriesStyle.style(for: i), label: tickers[i])
            }
            if let overflowLabel = Self.overflowLegendLabel(for: tickers) {
                Text(overflowLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.bgInput)
                    .clipShape(Capsule())
                    .overlay {
                        Capsule().stroke(Color.cardBorder, lineWidth: 1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
            }
        } chart: {
            if data.count >= 2 && !tickers.isEmpty {
                Chart {
                    ForEach(data) { pt in
                        let cumulativeTops = Self.cumulativeFundTops(for: pt, tickers: tickers)
                        ForEach(tickers.indices, id: \.self) { i in
                            let ticker = tickers[i]
                            let cumulativeTop = cumulativeTops[i]
                            AreaMark(
                                x: .value("Date", pt.parsedDate),
                                y: .value("Value", pt.perFundValues[ticker] ?? 0),
                                stacking: .standard
                            )
                            .foregroundStyle(by: .value("Fund", ticker))
                            .interpolationMethod(.linear)
                            LineMark(
                                x: .value("Date", pt.parsedDate),
                                y: .value("Top", cumulativeTop),
                                series: .value("Boundary", ticker)
                            )
                            .foregroundStyle(fundColors[i % fundColors.count])
                            .lineStyle(ChartSeriesStyle.style(for: i).strokeStyle)
                            .interpolationMethod(.linear)
                        }
                    }
                }
                .chartForegroundStyleScale(
                    domain: tickers,
                    range: tickers.indices.map { fundColors[$0 % fundColors.count] }
                )
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(data)) }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .scaledChartHeight(Layout.dashboardChartHeight)
                .accessibleChartInspection(title: "Total Fund Size", entries: data, lazyDescriptor: makeChartDescriptor(data: data, tickers: tickers)) { pt in
                    Self.readoutLines(for: pt, tickers: tickers, colors: fundColors)
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

private func cashAssetRatios(for pt: PortfolioTimeSeriesPoint) -> (cash: Double, asset: Double) {
    let total = pt.cashBalance + pt.assetValue
    return total > 0 ? (pt.cashBalance / total, pt.assetValue / total) : (0, 0)
}

private struct DashboardCashAssetStackedChart<Legend: View>: View {
    let title: String
    let assetSeriesName: String
    let isPercent: Bool
    let points: [PortfolioTimeSeriesPoint]
    let chartDescriptor: LazyAccessibleChartDescriptor?
    let values: (PortfolioTimeSeriesPoint) -> (cash: Double, asset: Double)
    let formatValue: (Double) -> String
    @ViewBuilder let legend: () -> Legend

    var body: some View {
        let data = points
        EMChartCard(title: title) {
            legend()
        } chart: {
            if data.count >= 2 {
                let chartView = Chart(data) { pt in
                    let d = pt.parsedDate
                    let pair = values(pt)
                    AreaMark(
                        x: .value("Date", d),
                        y: .value("Value", pair.cash),
                        stacking: .standard
                    )
                    .foregroundStyle(by: .value("Type", "Cash"))
                    .interpolationMethod(.linear)
                    AreaMark(
                        x: .value("Date", d),
                        y: .value("Value", pair.asset),
                        stacking: .standard
                    )
                    .foregroundStyle(by: .value("Type", assetSeriesName))
                    .interpolationMethod(.linear)
                    LineMark(x: .value("Date", d), y: .value("Boundary", pair.cash), series: .value("Boundary", "Cash"))
                        .foregroundStyle(Color.mint)
                        .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", d), y: .value("Boundary", pair.cash + pair.asset), series: .value("Boundary", assetSeriesName))
                        .foregroundStyle(Color.chartPurple)
                        .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        .interpolationMethod(.linear)
                }
                .chartForegroundStyleScale(["Cash": Color.chartMintAreaFill, assetSeriesName: Color.chartPurpleAreaFill])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(data)) }
                .chartYAxis { if isPercent { emPercentAxis() } else { emCurrencyAxis() } }
                .chartLegend(.hidden)
                .scaledChartHeight(Layout.dashboardChartHeight)

                Group {
                    if isPercent {
                        chartView.chartYScale(domain: 0.0...1.0)
                    } else {
                        chartView
                    }
                }
                .accessibleChartInspection(title: title, entries: data, lazyDescriptor: chartDescriptor) { pt in
                    let pair = values(pt)
                    return [
                        ChartReadoutLine(label: "Cash", value: formatValue(pair.cash), color: .mint, style: .solid),
                        ChartReadoutLine(label: assetSeriesName, value: formatValue(pair.asset), color: .chartPurple, style: .dashed),
                    ]
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

struct DashboardLiquidValueChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let total = last.cashBalance + last.assetValue
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Cash \(formatCurrency(last.cashBalance)), Assets \(formatCurrency(last.assetValue)), Total \(formatCurrency(total))."
        return LazyAccessibleChartDescriptor.stackedArea(
            title: "Liquid Value",
            summary: summary,
            points: points,
            minPoints: 2,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Liquid Value",
            yFormat: .currency(decimals: 2),
            series: [
                AccessibleSeriesSpec(name: "Cash", value: \.cashBalance),
                AccessibleSeriesSpec(name: "Assets", value: \.assetValue),
            ]
        )
    }

    var body: some View {
        DashboardCashAssetStackedChart(
            title: "Liquid Value",
            assetSeriesName: "Assets",
            isPercent: false,
            points: points,
            chartDescriptor: chartDescriptor,
            values: { ($0.cashBalance, $0.assetValue) },
            formatValue: { formatCurrency($0) },
            legend: {
                LegendLine(color: .mint, style: .solid, label: "Cash")
                LegendLine(color: .chartPurple, style: .dashed, label: "Assets")
            }
        )
    }
}

struct DashboardMarginChart: View {
    let marginData: [PortfolioTimeSeriesPoint]

    init(points: [PortfolioTimeSeriesPoint]) {
        self.marginData = dashboardMarginSlice(points)
    }

    init(marginData: [PortfolioTimeSeriesPoint]) {
        self.marginData = marginData
    }

    private func makeChartDescriptor(data: [PortfolioTimeSeriesPoint]) -> LazyAccessibleChartDescriptor? {
        guard data.count >= 2, let first = data.first, let last = data.last else { return nil }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Available \(formatCurrency(last.marginAccess)), Borrowed \(formatCurrency(last.marginBorrowed))."
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Margin",
            summary: summary,
            points: data,
            minPoints: 2,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Margin",
            yFormat: .currency(decimals: 2),
            series: [
                AccessibleSeriesSpec(name: "Available", value: \.marginAccess),
                AccessibleSeriesSpec(name: "Borrowed", value: \.marginBorrowed),
            ]
        )
    }

    @ViewBuilder
    var body: some View {
        if !marginData.isEmpty {
            EMChartCard(title: "Margin") {
                if let last = marginData.last {
                    LegendLine(color: .chartGreen, style: .solid, label: "Avail: \(formatCurrency(last.marginAccess))")
                    LegendLine(color: .chartRed, style: .dashed, label: "Borrow: \(formatCurrency(last.marginBorrowed))")
                }
            } chart: {
                if marginData.count >= 2 {
                    Chart(marginData) { pt in
                        let d = pt.parsedDate
                        AreaMark(x: .value("Date", d), y: .value("Amount", pt.marginAccess), stacking: .unstacked)
                            .foregroundStyle(by: .value("Series", "Avail"))
                            .interpolationMethod(.linear)
                        AreaMark(x: .value("Date", d), y: .value("Amount", pt.marginBorrowed), stacking: .unstacked)
                            .foregroundStyle(by: .value("Series", "Borrow"))
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("Amount", pt.marginAccess), series: .value("Line", "Avail"))
                            .foregroundStyle(Color.chartGreen)
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Amount", pt.marginBorrowed), series: .value("Line", "Borrow"))
                            .foregroundStyle(Color.chartRed)
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    .chartForegroundStyleScale(["Avail": Color.chartGreenAreaFill, "Borrow": Color.chartRedAreaFill])
                    .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(marginData)) }
                    .chartYAxis { emCurrencyAxis() }
                    .chartLegend(.hidden)
                    .scaledChartHeight(Layout.dashboardChartHeight)
                    .accessibleChartInspection(title: "Margin", entries: marginData, lazyDescriptor: makeChartDescriptor(data: marginData)) { pt in
                        [
                            ChartReadoutLine(label: "Available", value: formatCurrency(pt.marginAccess), color: .chartGreen, style: .solid),
                            ChartReadoutLine(label: "Borrowed", value: formatCurrency(pt.marginBorrowed), color: .chartRed, style: .dashed),
                        ]
                    }
                } else {
                    emChartPlaceholder
                }
            }
        }
    }
}

struct DashboardCashVsAssetChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let pair = cashAssetRatios(for: last)
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Cash \(formatPercent(pair.cash)), Asset \(formatPercent(pair.asset))."
        return LazyAccessibleChartDescriptor.stackedArea(
            title: "Cash vs Asset",
            summary: summary,
            points: points,
            minPoints: 2,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Allocation",
            yFormat: .percent,
            yDomain: 0.0...1.0,
            series: [
                AccessibleSeriesSpec(name: "Cash", value: { cashAssetRatios(for: $0).cash }),
                AccessibleSeriesSpec(name: "Asset", value: { cashAssetRatios(for: $0).asset }),
            ]
        )
    }

    var body: some View {
        DashboardCashAssetStackedChart(
            title: "Cash vs Asset",
            assetSeriesName: "Asset",
            isPercent: true,
            points: points,
            chartDescriptor: chartDescriptor,
            values: cashAssetRatios(for:),
            formatValue: { formatPercent($0) },
            legend: {
                if let last = points.last {
                    let pair = cashAssetRatios(for: last)
                    LegendLine(color: .mint, style: .solid, label: "Cash \(formatPercent(pair.cash))")
                    LegendLine(color: .chartPurple, style: .dashed, label: "Asset \(formatPercent(pair.asset))")
                }
            }
        )
    }
}

// MARK: - Shared Chart Components

struct EMChartCard<Legend: View, ChartContent: View>: View {
    let title: String
    var accessibilityLabel: String? = nil
    var chartDescriptor: AccessibleChartDescriptor? = nil
    var lazyChartDescriptor: LazyAccessibleChartDescriptor? = nil
    @ViewBuilder let legend: () -> Legend
    @ViewBuilder let chart: () -> ChartContent

    init(
        title: String,
        accessibilityLabel: String? = nil,
        chartDescriptor: AccessibleChartDescriptor? = nil,
        @ViewBuilder legend: @escaping () -> Legend,
        @ViewBuilder chart: @escaping () -> ChartContent
    ) {
        self.title = title
        self.accessibilityLabel = accessibilityLabel
        self.chartDescriptor = chartDescriptor
        self.lazyChartDescriptor = nil
        self.legend = legend
        self.chart = chart
    }

    init(
        title: String,
        accessibilityLabel: String? = nil,
        lazyChartDescriptor: LazyAccessibleChartDescriptor?,
        @ViewBuilder legend: @escaping () -> Legend,
        @ViewBuilder chart: @escaping () -> ChartContent
    ) {
        self.title = title
        self.accessibilityLabel = accessibilityLabel
        self.chartDescriptor = nil
        self.lazyChartDescriptor = lazyChartDescriptor
        self.legend = legend
        self.chart = chart
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.textPrimary)
                    .sectionHeading()
                Spacer(minLength: 2)
                ChartFocusButton(title: title) { plotWithLegend }
            }
            plotWithLegend
        }
        .padding(12)
        .cardStyle()
    }

    private var plotWithLegend: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 10, lineSpacing: 4, alignment: .leading) {
                legend()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let lazyChartDescriptor {
                chart()
                    .accessibleChart(label: accessibilityLabel, lazyDescriptor: lazyChartDescriptor)
            } else {
                chart()
                    .accessibleChart(label: accessibilityLabel, descriptor: chartDescriptor)
            }
        }
    }
}

struct LegendLine: View {
    let color: Color
    let dash: [CGFloat]
    let label: String
    var lineWidth: CGFloat = 1.5
    var symbolName: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(color: Color, dash: [CGFloat] = [], label: String, lineWidth: CGFloat = 1.5, symbolName: String? = nil) {
        self.color = color
        self.dash = dash
        self.label = label
        self.lineWidth = lineWidth
        self.symbolName = symbolName
    }

    init(color: Color, style: ChartSeriesStyle, label: String) {
        self.color = color
        self.dash = style.dash
        self.label = label
        self.lineWidth = style.lineWidth
        self.symbolName = style.symbol?.sfSymbolName
    }

    var body: some View {
        HStack(spacing: 3) {
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 4))
                    path.addLine(to: CGPoint(x: 14, y: 4))
                }
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, dash: dash))
                if let symbolName {
                    Image(systemName: symbolName)
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(color)
                }
            }
            .frame(width: 14, height: 8)
            .accessibilityHidden(true)
            Text(label).font(.caption2).foregroundStyle(.textSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        }
        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
    }
}

@MainActor
private var emChartPlaceholder: some View {
    Text("Not enough data for chart")
        .font(.caption).foregroundStyle(.textMuted)
        .frame(maxWidth: .infinity)
        .scaledChartHeight(Layout.dashboardChartHeight)
}

import SwiftUI
import Charts

extension BacktestResult.BacktestEntry: DateIdentifiable {}

// MARK: - BacktestAPYEntry & Precomputed Data

struct BacktestAPYEntry: DateIdentifiable, Equatable, Sendable {
    var id: String { date }
    let date: String
    let parsedDate: Date
    var dateValue: Date { parsedDate }
    let liquidAPY: Double
    let unrealizedAPY: Double
    let realizedAPY: Double

    init(
        date: String,
        parsedDate: Date? = nil,
        liquidAPY: Double,
        unrealizedAPY: Double,
        realizedAPY: Double
    ) {
        self.date = date
        self.parsedDate = parsedDate ?? parseISODate(date, fallback: .distantPast)
        self.liquidAPY = liquidAPY
        self.unrealizedAPY = unrealizedAPY
        self.realizedAPY = realizedAPY
    }
}

struct BacktestPreparedData: Sendable, Equatable {
    let versionToken: String
    let sampledEntries: [BacktestResult.BacktestEntry]
    let apyEntries: [BacktestAPYEntry]
    let hasNegativeGain: Bool
    let hasNegativeAPY: Bool
    let apyDomain: ClosedRange<Double>
    let valueAllocationMaxY: Double
    let reversedEntries: [BacktestResult.BacktestEntry]

    nonisolated static func == (lhs: BacktestPreparedData, rhs: BacktestPreparedData) -> Bool {
        lhs.versionToken == rhs.versionToken
            && lhs.sampledEntries.count == rhs.sampledEntries.count
            && lhs.apyEntries.count == rhs.apyEntries.count
            && lhs.reversedEntries.count == rhs.reversedEntries.count
    }

    init(entries: [BacktestResult.BacktestEntry], initialCash: Double) {
        self.versionToken = UUID().uuidString
        let sampled: [BacktestResult.BacktestEntry] = sampleArray(entries, maxPoints: 120).map { entry in
            guard entry.parsedDate == nil else { return entry }
            var populated = entry
            populated.parsedDate = parseISODate(entry.date, fallback: .distantPast)
            return populated
        }
        self.sampledEntries = sampled
        self.hasNegativeGain = sampled.contains { $0.liquidPnL < 0 || $0.unrealized < 0 || $0.realized < 0 }
        self.valueAllocationMaxY = sampled.map { max($0.equity, $0.invested + $0.cash, $0.expectedTarget) }.max() ?? 1

        let firstDate = sampled.first?.date ?? ""
        let apy: [BacktestAPYEntry] = sampled.map { e in
            let daysElapsed = daysBetween(firstDate, e.date)

            let unrealized = e.unrealized
            let realized = e.realized
            let liquid = (e.equity + e.cash) - initialCash

            let lAPY = initialCash > 0 ? computeCompoundAPY(liquid / initialCash, daysElapsed) : 0
            let rAPY = initialCash > 0 ? computeCompoundAPY(realized / initialCash, daysElapsed) : 0
            let uAPY = initialCash > 0 ? computeCompoundAPY(unrealized / initialCash, daysElapsed) : 0

            return BacktestAPYEntry(
                date: e.date,
                parsedDate: e.parsedDate,
                liquidAPY: lAPY,
                unrealizedAPY: uAPY,
                realizedAPY: rAPY
            )
        }
        self.apyEntries = apy
        self.hasNegativeAPY = apy.contains {
            ($0.liquidAPY.isFinite && $0.liquidAPY < 0) ||
            ($0.unrealizedAPY.isFinite && $0.unrealizedAPY < 0) ||
            ($0.realizedAPY.isFinite && $0.realizedAPY < 0)
        }
        let allAPYValues = apy.flatMap { [$0.liquidAPY, $0.unrealizedAPY, $0.realizedAPY] }
        let autoBounds = apyAutoBounds(allAPYValues)
        self.apyDomain = chartYDomain(autoBounds, points: allAPYValues)
        self.reversedEntries = Array(entries.reversed())
    }
}

// MARK: - Responsive 2x2 Chart Layout

private struct BacktestChartQuadLayout<
    TopLeading: View,
    TopTrailing: View,
    BottomLeading: View,
    BottomTrailing: View
>: View, SizeClassAware {
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var plotMinHeight: CGFloat = 120
    #else
    @ScaledMetric(relativeTo: .body) private var widePlotMinHeight: CGFloat = 140
    @ScaledMetric(relativeTo: .body) private var compactPlotMinHeight: CGFloat = 160
    private var plotMinHeight: CGFloat { isWide ? widePlotMinHeight : compactPlotMinHeight }
    #endif

    private var useTwoColumns: Bool {
        guard !dynamicTypeSize.isAccessibilitySize else { return false }
        #if os(macOS)
        return true
        #else
        return isWide
        #endif
    }

    @ViewBuilder let topLeading: (CGFloat) -> TopLeading
    @ViewBuilder let topTrailing: (CGFloat) -> TopTrailing
    @ViewBuilder let bottomLeading: (CGFloat) -> BottomLeading
    @ViewBuilder let bottomTrailing: (CGFloat) -> BottomTrailing

    init(
        @ViewBuilder topLeading: @escaping (CGFloat) -> TopLeading,
        @ViewBuilder topTrailing: @escaping (CGFloat) -> TopTrailing,
        @ViewBuilder bottomLeading: @escaping (CGFloat) -> BottomLeading,
        @ViewBuilder bottomTrailing: @escaping (CGFloat) -> BottomTrailing
    ) {
        self.topLeading = topLeading
        self.topTrailing = topTrailing
        self.bottomLeading = bottomLeading
        self.bottomTrailing = bottomTrailing
    }

    var body: some View {
        let height = plotMinHeight
        if useTwoColumns {
            HStack(alignment: .top, spacing: 8) {
                topLeading(height)
                topTrailing(height)
            }

            HStack(alignment: .top, spacing: 8) {
                bottomLeading(height)
                bottomTrailing(height)
            }
        } else {
            topLeading(height)
            topTrailing(height)
            bottomLeading(height)
            bottomTrailing(height)
        }
    }
}

// MARK: - Charts Grid

struct BacktestChartsGrid: View, Equatable {
    @State private var chartCursor = ChartCursor()
    let prepared: BacktestPreparedData

    nonisolated static func == (lhs: BacktestChartsGrid, rhs: BacktestChartsGrid) -> Bool {
        lhs.prepared == rhs.prepared
    }

    var body: some View {
        let sampled = prepared.sampledEntries
        BacktestChartQuadLayout { plotMinHeight in
            valueAllocationChart(sampled, plotMinHeight: plotMinHeight)
                .accessibilityIdentifier("chart-value-allocation")
        } topTrailing: { plotMinHeight in
            capturedProfitChart(sampled, plotMinHeight: plotMinHeight)
                .accessibilityIdentifier("chart-captured-profit")
        } bottomLeading: { plotMinHeight in
            gainBreakdownChart(sampled, plotMinHeight: plotMinHeight)
                .accessibilityIdentifier("chart-gain-breakdown")
        } bottomTrailing: { plotMinHeight in
            apyBreakdownChart(prepared.apyEntries, plotMinHeight: plotMinHeight)
                .accessibilityIdentifier("chart-apy-breakdown")
        }
        .environment(\.chartCursor, chartCursor)
    }

    // MARK: - Value & Allocation Chart

    @ViewBuilder
    private func valueAllocationChart(_ entries: [BacktestResult.BacktestEntry], plotMinHeight: CGFloat) -> some View {
        let descriptor: LazyAccessibleChartDescriptor? = {
            guard let first = entries.first, let last = entries.last else { return nil }
            let firstDate = first.date
            let lastDate = last.date
            let lastEquity = last.equity
            let lastInvested = last.invested
            let lastCash = last.cash
            let lastTarget = last.expectedTarget
            return LazyAccessibleChartDescriptor.timeSeries(
                title: "Value & Allocation",
                summary: {
                    "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Final Value \(formatCurrency(lastEquity)), Invested \(formatCurrency(lastInvested)), Cash \(formatCurrency(lastCash)), Target \(formatCurrency(lastTarget))."
                },
                points: entries,
                date: \.dateValue,
                dateLabel: { formatTooltipDate($0.date) },
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                yDomain: sanitizedChartRange(0, prepared.valueAllocationMaxY),
                dataVersion: prepared.versionToken,
                series: [
                    AccessibleSeriesSpec(name: "Value", value: \.equity),
                    AccessibleSeriesSpec(name: "Invested", value: \.invested),
                    AccessibleSeriesSpec(name: "Cash", value: \.cash),
                    AccessibleSeriesSpec(name: "Target", value: \.expectedTarget),
                ]
            )
        }()

        EMChartCard(title: "Value & Allocation") {
            LegendLine(color: .chartOrange, style: .solid, label: "Value \(formatCurrencyCompact(entries.last?.equity ?? 0))")
            LegendLine(color: .chartPurple, style: .dotted, label: "Invested \(formatCurrencyCompact(entries.last?.invested ?? 0))")
            LegendLine(color: .chartGreen, style: .dashDot, label: "Cash \(formatCurrencyCompact(entries.last?.cash ?? 0))")
            LegendLine(color: .chartCyan, style: .dashed, label: "Target \(formatCurrencyCompact(entries.last?.expectedTarget ?? 0))")
        } chart: {
            Chart {
                ForEach(entries) { entry in
                    AreaMark(x: .value("Date", entry.dateValue), y: .value("Amount", entry.invested), stacking: .standard)
                        .foregroundStyle(by: .value("Fill", "Invested"))
                        .interpolationMethod(.linear)
                    AreaMark(x: .value("Date", entry.dateValue), y: .value("Amount", entry.cash), stacking: .standard)
                        .foregroundStyle(by: .value("Fill", "Cash"))
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", entry.dateValue), y: .value("InvestedTop", entry.invested), series: .value("Series", "InvestedBoundary"))
                        .foregroundStyle(Color.chartPurple)
                        .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", entry.dateValue), y: .value("CashTop", entry.invested + entry.cash), series: .value("Series", "CashBoundary"))
                        .foregroundStyle(Color.chartGreen)
                        .lineStyle(ChartSeriesStyle.dashDot.strokeStyle)
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", entry.dateValue), y: .value("Value", entry.equity), series: .value("Series", "Value"))
                        .foregroundStyle(Color.chartOrange)
                        .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", entry.dateValue), y: .value("Target", entry.expectedTarget), series: .value("Series", "Target"))
                        .foregroundStyle(Color.chartCyan)
                        .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        .interpolationMethod(.monotone)
                }
            }
            .chartForegroundStyleScale(["Invested": Color.chartPurpleAreaFill, "Cash": Color.chartGreenAreaFill])
            .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(entries)) }
            .chartYAxis { emCurrencyAxis() }
            .chartLegend(.hidden)
            .modifier(InstrumentPlotHeight(minimum: plotMinHeight))
            .accessibleChartInspection(
                title: "Value & Allocation",
                entries: entries,
                lazyDescriptor: descriptor
            ) { entry in
                [
                    ChartReadoutLine(label: "Value", value: formatCurrency(entry.equity), color: Color.chartOrange, style: .solid),
                    ChartReadoutLine(label: "Invested", value: formatCurrency(entry.invested), color: Color.chartPurple, style: .dotted),
                    ChartReadoutLine(label: "Cash", value: formatCurrency(entry.cash), color: Color.chartGreen, style: .dashDot),
                    ChartReadoutLine(label: "Target", value: formatCurrency(entry.expectedTarget), color: Color.chartCyan, style: .dashed),
                ]
            }
        }
    }

    // MARK: - Captured Profit Chart

    @ViewBuilder
    private func capturedProfitChart(_ entries: [BacktestResult.BacktestEntry], plotMinHeight: CGFloat) -> some View {
        let descriptor: LazyAccessibleChartDescriptor? = {
            guard let first = entries.first, let last = entries.last else { return nil }
            let firstDate = first.date
            let lastDate = last.date
            let lastExtracted = last.totalExtracted
            let lastInterest = last.sumCashInterest
            let lastDividends = last.sumDividends
            return LazyAccessibleChartDescriptor.timeSeries(
                title: "Captured Profit",
                summary: {
                    "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Final Extracted \(formatCurrency(lastExtracted)), Interest \(formatCurrency(lastInterest)), Dividends \(formatCurrency(lastDividends))."
                },
                points: entries,
                date: \.dateValue,
                dateLabel: { formatTooltipDate($0.date) },
                yAxisTitle: "Captured Profit",
                yFormat: .currency(decimals: 2),
                dataVersion: prepared.versionToken,
                series: [
                    AccessibleSeriesSpec(name: "Extracted", value: \.totalExtracted),
                    AccessibleSeriesSpec(name: "Interest", value: \.sumCashInterest),
                    AccessibleSeriesSpec(name: "Dividends", value: \.sumDividends),
                ]
            )
        }()

        EMChartCard(title: "Captured Profit") {
            LegendLine(color: .chartBlue, style: .solid, label: "Extracted \(formatCurrencyCompact(entries.last?.totalExtracted ?? 0))")
            LegendLine(color: .chartCyan, style: .dashed, label: "Interest \(formatCurrencyCompact(entries.last?.sumCashInterest ?? 0))")
            LegendLine(color: .mint, style: .dotted, label: "Dividends \(formatCurrencyCompact(entries.last?.sumDividends ?? 0))")
        } chart: {
            Chart(entries) { entry in
                AreaMark(x: .value("Date", entry.dateValue), y: .value("Extracted", entry.totalExtracted))
                    .foregroundStyle(Color.chartBlue.opacity(0.15))
                    .interpolationMethod(.linear)
                LineMark(x: .value("Date", entry.dateValue), y: .value("Extracted", entry.totalExtracted), series: .value("Series", "Extracted"))
                    .foregroundStyle(Color.chartBlue)
                    .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Date", entry.dateValue), y: .value("Interest", entry.sumCashInterest), series: .value("Series", "Interest"))
                    .foregroundStyle(Color.chartCyan)
                    .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Date", entry.dateValue), y: .value("Dividends", entry.sumDividends), series: .value("Series", "Dividends"))
                    .foregroundStyle(Color.mint)
                    .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                    .interpolationMethod(.monotone)
            }
            .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(entries)) }
            .chartYAxis { emCurrencyAxis() }
            .chartLegend(.hidden)
            .modifier(InstrumentPlotHeight(minimum: plotMinHeight))
            .accessibleChartInspection(
                title: "Captured Profit",
                entries: entries,
                lazyDescriptor: descriptor
            ) { entry in
                [
                    ChartReadoutLine(label: "Extracted", value: formatCurrency(entry.totalExtracted), color: Color.chartBlue, style: .solid),
                    ChartReadoutLine(label: "Interest", value: formatCurrency(entry.sumCashInterest), color: Color.chartCyan, style: .dashed),
                    ChartReadoutLine(label: "Dividends", value: formatCurrency(entry.sumDividends), color: Color.mint, style: .dotted),
                ]
            }
        }
    }

    // MARK: - Gain & APY Breakdown Charts

    @ViewBuilder
    private func gainBreakdownChart(_ entries: [BacktestResult.BacktestEntry], plotMinHeight: CGFloat) -> some View {
        breakdownChart(
            title: "Gain Breakdown",
            yAxisTitle: "Gain",
            entries: entries,
            isPercent: false,
            hasNegative: prepared.hasNegativeGain,
            yDomain: nil,
            seriesSuffix: "",
            plotMinHeight: plotMinHeight,
            liquid: \.liquidPnL,
            unrealized: \.unrealized,
            realized: \.realized,
            formatValue: { formatCurrency($0) }
        )
    }

    @ViewBuilder
    private func apyBreakdownChart(_ apyEntries: [BacktestAPYEntry], plotMinHeight: CGFloat) -> some View {
        breakdownChart(
            title: "APY Breakdown",
            yAxisTitle: "APY",
            entries: apyEntries,
            isPercent: true,
            hasNegative: prepared.hasNegativeAPY,
            yDomain: prepared.apyDomain,
            seriesSuffix: " APY",
            plotMinHeight: plotMinHeight,
            liquid: \.liquidAPY,
            unrealized: \.unrealizedAPY,
            realized: \.realizedAPY,
            formatValue: { formatPercent($0) }
        )
    }

    @ViewBuilder
    private func applyYDomain<Content: View>(_ content: Content, domain: ClosedRange<Double>?) -> some View {
        if let domain {
            content
                .chartYScale(domain: domain)
                .chartPlotStyle { $0.clipped() }
        } else {
            content
        }
    }

    @ViewBuilder
    private func breakdownChart<Entry: DateIdentifiable & Sendable>(
        title: String,
        yAxisTitle: String,
        entries: [Entry],
        isPercent: Bool,
        hasNegative: Bool,
        yDomain: ClosedRange<Double>?,
        seriesSuffix: String,
        plotMinHeight: CGFloat,
        liquid: @escaping @Sendable (Entry) -> Double,
        unrealized: @escaping @Sendable (Entry) -> Double,
        realized: @escaping @Sendable (Entry) -> Double,
        formatValue: @escaping @Sendable (Double) -> String
    ) -> some View {
        let descriptor: LazyAccessibleChartDescriptor? = {
            guard let first = entries.first, let last = entries.last else { return nil }
            let firstDate = first.date
            let lastDate = last.date
            let lastLiquid = liquid(last)
            let lastUnrealized = unrealized(last)
            let lastRealized = realized(last)
            return LazyAccessibleChartDescriptor.timeSeries(
                title: title,
                summary: {
                    "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Final Liquid\(seriesSuffix) \(formatValue(lastLiquid)), Unrealized\(seriesSuffix) \(formatValue(lastUnrealized)), Realized\(seriesSuffix) \(formatValue(lastRealized))."
                },
                points: entries,
                date: \.dateValue,
                dateLabel: { formatTooltipDate($0.date) },
                yAxisTitle: yAxisTitle,
                yFormat: isPercent ? .percent : .currency(decimals: 2),
                yDomain: yDomain,
                mode: isPercent ? "percent" : "currency",
                dataVersion: prepared.versionToken,
                series: [
                    AccessibleSeriesSpec(name: "Liquid\(seriesSuffix)", value: liquid),
                    AccessibleSeriesSpec(name: "Unrealized\(seriesSuffix)", value: unrealized),
                    AccessibleSeriesSpec(name: "Realized\(seriesSuffix)", value: realized),
                ]
            )
        }()

        EMChartCard(title: title) {
            LegendLine(color: .chartPurple, style: .solid, label: "Liquid")
            LegendLine(color: .chartOrange, style: .dashed, label: "Unrealized")
            LegendLine(color: .mint, style: .dotted, label: "Realized")
        } chart: {
            applyYDomain(
                Chart {
                    ForEach(entries) { e in
                        let d = e.dateValue
                        let lVal = liquid(e)
                        let uVal = unrealized(e)
                        let rVal = realized(e)
                        if lVal.isFinite {
                            LineMark(x: .value("Date", d), y: .value("Value", yDomain?.clamping(lVal) ?? lVal))
                                .foregroundStyle(by: .value("Series", "Liquid"))
                                .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                                .interpolationMethod(.monotone)
                        }
                        if uVal.isFinite {
                            LineMark(x: .value("Date", d), y: .value("Value", yDomain?.clamping(uVal) ?? uVal))
                                .foregroundStyle(by: .value("Series", "Unrealized"))
                                .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                                .interpolationMethod(.monotone)
                        }
                        if rVal.isFinite {
                            LineMark(x: .value("Date", d), y: .value("Value", yDomain?.clamping(rVal) ?? rVal))
                                .foregroundStyle(by: .value("Series", "Realized"))
                                .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                                .interpolationMethod(.monotone)
                        }
                    }
                    if hasNegative { emZeroLine() }
                }
                .chartForegroundStyleScale(["Liquid": Color.chartPurple, "Unrealized": Color.chartOrange, "Realized": Color.mint])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(entries)) }
                .chartYAxis { if isPercent { emPercentAxis() } else { emCurrencyAxis() } }
                .chartLegend(.hidden),
                domain: yDomain
            )
            .modifier(InstrumentPlotHeight(minimum: plotMinHeight))
            .accessibleChartInspection(
                title: title,
                entries: entries,
                lazyDescriptor: descriptor
            ) { entry in
                [
                    ChartReadoutLine(label: "Liquid", value: formatValue(liquid(entry)), color: Color.chartPurple, style: .solid),
                    ChartReadoutLine(label: "Unrealized", value: formatValue(unrealized(entry)), color: Color.chartOrange, style: .dashed),
                    ChartReadoutLine(label: "Realized", value: formatValue(realized(entry)), color: Color.mint, style: .dotted),
                ]
            }
        }
    }
}

// MARK: - Charts Placeholder

struct BacktestChartsPlaceholder: View {
    var body: some View {
        BacktestChartQuadLayout { plotMinHeight in
            chartPlaceholderCard("Value & Allocation", plotMinHeight: plotMinHeight)
        } topTrailing: { plotMinHeight in
            chartPlaceholderCard("Captured Profit", plotMinHeight: plotMinHeight)
        } bottomLeading: { plotMinHeight in
            chartPlaceholderCard("Gain Breakdown", plotMinHeight: plotMinHeight)
        } bottomTrailing: { plotMinHeight in
            chartPlaceholderCard("APY Breakdown", plotMinHeight: plotMinHeight)
        }
        .accessibleLoadingPlaceholder("Loading backtest charts")
    }

    private func chartPlaceholderCard(_ title: String, plotMinHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption).fontWeight(.medium).foregroundStyle(.textSecondary)
            ProgressView()
                .scaleEffect(0.8)
                .frame(maxWidth: .infinity, minHeight: plotMinHeight)
        }
        .chartCard()
    }
}

// MARK: - Chart Card Modifier

private struct ChartCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(10)
            .cardStyle()
    }
}

fileprivate extension View {
    func chartCard() -> some View {
        modifier(ChartCardModifier())
    }
}

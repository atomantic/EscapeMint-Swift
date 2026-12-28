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

struct BacktestPreparedData: Sendable {
    let sampledEntries: [BacktestResult.BacktestEntry]
    let apyEntries: [BacktestAPYEntry]
    let hasNegativeGain: Bool
    let hasNegativeAPY: Bool
    let reversedEntries: [BacktestResult.BacktestEntry]

    init(entries: [BacktestResult.BacktestEntry], initialCash: Double) {
        let sampled: [BacktestResult.BacktestEntry] = sampleArray(entries, maxPoints: 120).map { entry in
            guard entry.parsedDate == nil else { return entry }
            var populated = entry
            populated.parsedDate = parseISODate(entry.date, fallback: .distantPast)
            return populated
        }
        self.sampledEntries = sampled
        self.hasNegativeGain = sampled.contains { $0.liquidPnL < 0 || $0.unrealized < 0 || $0.realized < 0 }

        let firstDate = sampled.first?.date ?? ""
        let apy: [BacktestAPYEntry] = sampled.map { e in
            let daysElapsed = daysBetween(firstDate, e.date)
            let yearsElapsed = Double(daysElapsed) / FundMath.daysPerYear

            let unrealized = e.unrealized
            let realized = e.realized
            let liquid = (e.equity + e.cash) - initialCash

            let lAPY = yearsElapsed > 0 && initialCash > 0 ? liquid / initialCash / yearsElapsed : 0
            let rAPY = yearsElapsed > 0 && initialCash > 0 ? realized / initialCash / yearsElapsed : 0
            let uAPY = yearsElapsed > 0 && initialCash > 0 ? unrealized / initialCash / yearsElapsed : 0

            return BacktestAPYEntry(
                date: e.date,
                parsedDate: e.parsedDate,
                liquidAPY: lAPY,
                unrealizedAPY: uAPY,
                realizedAPY: rAPY
            )
        }
        self.apyEntries = apy
        self.hasNegativeAPY = apy.contains { $0.liquidAPY < 0 || $0.unrealizedAPY < 0 || $0.realizedAPY < 0 }
        self.reversedEntries = Array(entries.reversed())
    }
}

// MARK: - Charts Grid

struct BacktestChartsGrid: View, SizeClassAware {
    let prepared: BacktestPreparedData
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

    var body: some View {
        let sampled = prepared.sampledEntries

        if useTwoColumns {
            HStack(alignment: .top, spacing: 8) {
                valueAllocationChart(sampled)
                    .accessibilityIdentifier("chart-value-allocation")
                capturedProfitChart(sampled)
                    .accessibilityIdentifier("chart-captured-profit")
            }

            HStack(alignment: .top, spacing: 8) {
                gainBreakdownChart(sampled)
                    .accessibilityIdentifier("chart-gain-breakdown")
                apyBreakdownChart(prepared.apyEntries)
                    .accessibilityIdentifier("chart-apy-breakdown")
            }
        } else {
            valueAllocationChart(sampled)
                .accessibilityIdentifier("chart-value-allocation")
            capturedProfitChart(sampled)
                .accessibilityIdentifier("chart-captured-profit")
            gainBreakdownChart(sampled)
                .accessibilityIdentifier("chart-gain-breakdown")
            apyBreakdownChart(prepared.apyEntries)
                .accessibilityIdentifier("chart-apy-breakdown")
        }
    }

    @ViewBuilder
    private func chartHeader<Legend: View>(title: String, @ViewBuilder legend: () -> Legend) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title)
                    .font(.caption).fontWeight(.medium).foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                HStack(spacing: 8) { legend() }
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption).fontWeight(.medium).foregroundStyle(.textSecondary)
                FlowLayout(spacing: 8, lineSpacing: 4, alignment: .leading) {
                    legend()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Value & Allocation Chart

    @ViewBuilder
    private func valueAllocationChart(_ entries: [BacktestResult.BacktestEntry]) -> some View {
        let descriptor: LazyAccessibleChartDescriptor? = {
            guard let first = entries.first, let last = entries.last else { return nil }
            let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Final Value \(formatCurrency(last.equity)), Invested \(formatCurrency(last.invested)), Cash \(formatCurrency(last.cash)), Target \(formatCurrency(last.expectedTarget))."
            let maxY = entries.map { max($0.equity, $0.invested + $0.cash, $0.expectedTarget) }.max() ?? 1
            return LazyAccessibleChartDescriptor.timeSeries(
                title: "Value & Allocation",
                summary: summary,
                points: entries,
                date: \.dateValue,
                dateLabel: { formatTooltipDate($0.date) },
                yAxisTitle: "Value",
                yFormat: .currency(decimals: 2),
                yDomain: sanitizedChartRange(0, maxY),
                series: [
                    AccessibleSeriesSpec(name: "Value", value: \.equity),
                    AccessibleSeriesSpec(name: "Invested", value: \.invested),
                    AccessibleSeriesSpec(name: "Cash", value: \.cash),
                    AccessibleSeriesSpec(name: "Target", value: \.expectedTarget),
                ]
            )
        }()

        VStack(alignment: .leading, spacing: 4) {
            chartHeader(title: "Value & Allocation") {
                LegendLine(color: .chartOrange, style: .solid, label: "Value \(formatCurrencyCompact(entries.last?.equity ?? 0))")
                LegendLine(color: .purple, style: .dotted, label: "Invested \(formatCurrencyCompact(entries.last?.invested ?? 0))")
                LegendLine(color: .chartGreen, style: .dashDot, label: "Cash \(formatCurrencyCompact(entries.last?.cash ?? 0))")
                LegendLine(color: .chartCyan, style: .dashed, label: "Target \(formatCurrencyCompact(entries.last?.expectedTarget ?? 0))")
            }

            Chart {
                ForEach(entries) { entry in
                    AreaMark(x: .value("Date", entry.dateValue), y: .value("Amount", entry.invested), stacking: .standard)
                        .foregroundStyle(by: .value("Fill", "Invested"))
                        .interpolationMethod(.linear)
                    AreaMark(x: .value("Date", entry.dateValue), y: .value("Amount", entry.cash), stacking: .standard)
                        .foregroundStyle(by: .value("Fill", "Cash"))
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", entry.dateValue), y: .value("InvestedTop", entry.invested), series: .value("Series", "InvestedBoundary"))
                        .foregroundStyle(Color.purple)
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
            .chartForegroundStyleScale(["Invested": Color.purple, "Cash": Color.chartGreen.opacity(0.6)])
            .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(entries)) }
            .chartYAxis { emCurrencyAxis() }
            .chartLegend(.hidden)
            .frame(minHeight: plotMinHeight)
            .accessibleChartInspection(
                title: "Value & Allocation",
                entries: entries,
                lazyDescriptor: descriptor
            ) { entry in
                [
                    ChartReadoutLine(label: "Value", value: formatCurrency(entry.equity), color: Color.chartOrange, style: .solid),
                    ChartReadoutLine(label: "Invested", value: formatCurrency(entry.invested), color: Color.purple, style: .dotted),
                    ChartReadoutLine(label: "Cash", value: formatCurrency(entry.cash), color: Color.chartGreen, style: .dashDot),
                    ChartReadoutLine(label: "Target", value: formatCurrency(entry.expectedTarget), color: Color.chartCyan, style: .dashed),
                ]
            }
        }
        .chartCard()
    }

    // MARK: - Captured Profit Chart

    @ViewBuilder
    private func capturedProfitChart(_ entries: [BacktestResult.BacktestEntry]) -> some View {
        let descriptor: LazyAccessibleChartDescriptor? = {
            guard let first = entries.first, let last = entries.last else { return nil }
            let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Final Extracted \(formatCurrency(last.totalExtracted)), Interest \(formatCurrency(last.sumCashInterest)), Dividends \(formatCurrency(last.sumDividends))."
            return LazyAccessibleChartDescriptor.timeSeries(
                title: "Captured Profit",
                summary: summary,
                points: entries,
                date: \.dateValue,
                dateLabel: { formatTooltipDate($0.date) },
                yAxisTitle: "Captured Profit",
                yFormat: .currency(decimals: 2),
                series: [
                    AccessibleSeriesSpec(name: "Extracted", value: \.totalExtracted),
                    AccessibleSeriesSpec(name: "Interest", value: \.sumCashInterest),
                    AccessibleSeriesSpec(name: "Dividends", value: \.sumDividends),
                ]
            )
        }()

        VStack(alignment: .leading, spacing: 4) {
            chartHeader(title: "Captured Profit") {
                LegendLine(color: .blue, style: .solid, label: "Extracted \(formatCurrencyCompact(entries.last?.totalExtracted ?? 0))")
                LegendLine(color: .chartCyan, style: .dashed, label: "Interest \(formatCurrencyCompact(entries.last?.sumCashInterest ?? 0))")
                LegendLine(color: .mint, style: .dotted, label: "Dividends \(formatCurrencyCompact(entries.last?.sumDividends ?? 0))")
            }

            Chart(entries) { entry in
                AreaMark(x: .value("Date", entry.dateValue), y: .value("Extracted", entry.totalExtracted))
                    .foregroundStyle(Color.blue.opacity(0.15))
                    .interpolationMethod(.linear)
                LineMark(x: .value("Date", entry.dateValue), y: .value("Extracted", entry.totalExtracted), series: .value("Series", "Extracted"))
                    .foregroundStyle(Color.blue)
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
            .frame(minHeight: plotMinHeight)
            .accessibleChartInspection(
                title: "Captured Profit",
                entries: entries,
                lazyDescriptor: descriptor
            ) { entry in
                [
                    ChartReadoutLine(label: "Extracted", value: formatCurrency(entry.totalExtracted), color: Color.blue, style: .solid),
                    ChartReadoutLine(label: "Interest", value: formatCurrency(entry.sumCashInterest), color: Color.chartCyan, style: .dashed),
                    ChartReadoutLine(label: "Dividends", value: formatCurrency(entry.sumDividends), color: Color.mint, style: .dotted),
                ]
            }
        }
        .chartCard()
    }

    // MARK: - Gain & APY Breakdown Charts

    @ViewBuilder
    private func gainBreakdownChart(_ entries: [BacktestResult.BacktestEntry]) -> some View {
        breakdownChart(
            title: "Gain Breakdown",
            yAxisTitle: "Gain",
            entries: entries,
            isPercent: false,
            hasNegative: prepared.hasNegativeGain,
            seriesSuffix: "",
            liquid: \.liquidPnL,
            unrealized: \.unrealized,
            realized: \.realized,
            formatValue: { formatCurrency($0) }
        )
    }

    @ViewBuilder
    private func apyBreakdownChart(_ apyEntries: [BacktestAPYEntry]) -> some View {
        breakdownChart(
            title: "APY Breakdown",
            yAxisTitle: "APY",
            entries: apyEntries,
            isPercent: true,
            hasNegative: prepared.hasNegativeAPY,
            seriesSuffix: " APY",
            liquid: \.liquidAPY,
            unrealized: \.unrealizedAPY,
            realized: \.realizedAPY,
            formatValue: { formatPercent($0) }
        )
    }

    @ViewBuilder
    private func breakdownChart<Entry: DateIdentifiable & Sendable>(
        title: String,
        yAxisTitle: String,
        entries: [Entry],
        isPercent: Bool,
        hasNegative: Bool,
        seriesSuffix: String,
        liquid: @escaping @Sendable (Entry) -> Double,
        unrealized: @escaping @Sendable (Entry) -> Double,
        realized: @escaping @Sendable (Entry) -> Double,
        formatValue: @escaping @Sendable (Double) -> String
    ) -> some View {
        let descriptor: LazyAccessibleChartDescriptor? = {
            guard let first = entries.first, let last = entries.last else { return nil }
            let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Final Liquid\(seriesSuffix) \(formatValue(liquid(last))), Unrealized\(seriesSuffix) \(formatValue(unrealized(last))), Realized\(seriesSuffix) \(formatValue(realized(last)))."
            return LazyAccessibleChartDescriptor.timeSeries(
                title: title,
                summary: summary,
                points: entries,
                date: \.dateValue,
                dateLabel: { formatTooltipDate($0.date) },
                yAxisTitle: yAxisTitle,
                yFormat: isPercent ? .percent : .currency(decimals: 2),
                mode: isPercent ? "percent" : "currency",
                series: [
                    AccessibleSeriesSpec(name: "Liquid\(seriesSuffix)", value: liquid),
                    AccessibleSeriesSpec(name: "Unrealized\(seriesSuffix)", value: unrealized),
                    AccessibleSeriesSpec(name: "Realized\(seriesSuffix)", value: realized),
                ]
            )
        }()

        VStack(alignment: .leading, spacing: 4) {
            chartHeader(title: title) {
                LegendLine(color: .purple, style: .solid, label: "Liquid")
                LegendLine(color: .chartOrange, style: .dashed, label: "Unrealized")
                LegendLine(color: .mint, style: .dotted, label: "Realized")
            }

            Chart {
                ForEach(entries) { e in
                    LineMark(x: .value("Date", e.dateValue), y: .value("Value", liquid(e)))
                        .foregroundStyle(by: .value("Series", "Liquid"))
                        .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", e.dateValue), y: .value("Value", unrealized(e)))
                        .foregroundStyle(by: .value("Series", "Unrealized"))
                        .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", e.dateValue), y: .value("Value", realized(e)))
                        .foregroundStyle(by: .value("Series", "Realized"))
                        .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                        .interpolationMethod(.monotone)
                }
                if hasNegative { emZeroLine() }
            }
            .chartForegroundStyleScale(["Liquid": Color.purple, "Unrealized": Color.chartOrange, "Realized": Color.mint])
            .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(entries)) }
            .chartYAxis { if isPercent { emPercentAxis() } else { emCurrencyAxis() } }
            .chartLegend(.hidden)
            .frame(minHeight: plotMinHeight)
            .accessibleChartInspection(
                title: title,
                entries: entries,
                lazyDescriptor: descriptor
            ) { entry in
                [
                    ChartReadoutLine(label: "Liquid", value: formatValue(liquid(entry)), color: Color.purple, style: .solid),
                    ChartReadoutLine(label: "Unrealized", value: formatValue(unrealized(entry)), color: Color.chartOrange, style: .dashed),
                    ChartReadoutLine(label: "Realized", value: formatValue(realized(entry)), color: Color.mint, style: .dotted),
                ]
            }
        }
        .chartCard()
    }
}

// MARK: - Charts Placeholder

struct BacktestChartsPlaceholder: View, SizeClassAware {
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

    var body: some View {
        if useTwoColumns {
            HStack(alignment: .top, spacing: 8) {
                chartPlaceholderCard("Value & Allocation")
                chartPlaceholderCard("Captured Profit")
            }

            HStack(alignment: .top, spacing: 8) {
                chartPlaceholderCard("Gain Breakdown")
                chartPlaceholderCard("APY Breakdown")
            }
        } else {
            chartPlaceholderCard("Value & Allocation")
            chartPlaceholderCard("Captured Profit")
            chartPlaceholderCard("Gain Breakdown")
            chartPlaceholderCard("APY Breakdown")
        }
    }

    private func chartPlaceholderCard(_ title: String) -> some View {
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

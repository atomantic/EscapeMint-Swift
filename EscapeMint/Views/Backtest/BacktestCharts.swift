import SwiftUI
import Charts

extension BacktestResult.BacktestEntry: DateIdentifiable {}

// MARK: - BacktestAPYEntry

private struct BacktestAPYEntry: DateIdentifiable {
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

// MARK: - Charts Grid

struct BacktestChartsGrid: View, SizeClassAware {
    let result: BacktestResult
    let initialCash: Double
    @Binding var hoverVA: Int?
    @Binding var hoverCP: Int?
    @Binding var hoverGB: Int?
    @Binding var hoverAPY: Int?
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
        let sampled = sampleArray(result.entries, maxPoints: 120)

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
                apyBreakdownChart(sampled)
                    .accessibilityIdentifier("chart-apy-breakdown")
            }
        } else {
            valueAllocationChart(sampled)
                .accessibilityIdentifier("chart-value-allocation")
            capturedProfitChart(sampled)
                .accessibilityIdentifier("chart-captured-profit")
            gainBreakdownChart(sampled)
                .accessibilityIdentifier("chart-gain-breakdown")
            apyBreakdownChart(sampled)
                .accessibilityIdentifier("chart-apy-breakdown")
        }
    }

    @ViewBuilder
    private func chartHeader<Legend: View>(title: String, @ViewBuilder legend: () -> Legend) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title)
                    .font(.caption).fontWeight(.medium).foregroundColor(.textSecondary)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                HStack(spacing: 8) { legend() }
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption).fontWeight(.medium).foregroundColor(.textSecondary)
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
        VStack(alignment: .leading, spacing: 4) {
            chartHeader(title: "Value & Allocation") {
                LegendDot(color: .orange, label: "Value \(formatCurrencyCompact(entries.last?.equity ?? 0))")
                LegendDot(color: .purple, label: "Invested \(formatCurrencyCompact(entries.last?.invested ?? 0))")
                LegendDot(color: .green, label: "Cash \(formatCurrencyCompact(entries.last?.cash ?? 0))")
                LegendDot(color: .cyan, label: "Target \(formatCurrencyCompact(entries.last?.expectedTarget ?? 0))")
            }

            Chart {
                ForEach(entries) { entry in
                    AreaMark(x: .value("Date", entry.dateValue), y: .value("Amount", entry.invested), stacking: .standard)
                        .foregroundStyle(by: .value("Fill", "Invested"))
                        .interpolationMethod(.linear)
                    AreaMark(x: .value("Date", entry.dateValue), y: .value("Amount", entry.cash), stacking: .standard)
                        .foregroundStyle(by: .value("Fill", "Cash"))
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", entry.dateValue), y: .value("Value", entry.equity), series: .value("Series", "Value"))
                        .foregroundStyle(Color.orange)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", entry.dateValue), y: .value("Target", entry.expectedTarget), series: .value("Series", "Target"))
                        .foregroundStyle(Color.cyan)
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(dash: [4, 3]))
                }
            }
            .chartForegroundStyleScale(["Invested": Color.purple, "Cash": Color.green.opacity(0.6)])
            .chartXAxis { emDateAxisTemporal() }
            .chartYAxis { emCurrencyAxis() }
            .chartLegend(.hidden)
            .chartOverlay { proxy in
                chartHoverOverlay(proxy: proxy, entries: entries, hoverIndex: $hoverVA) { entry in
                    [
                        (label: "Value", value: formatCurrency(entry.equity), color: Color.orange),
                        (label: "Invested", value: formatCurrency(entry.invested), color: Color.purple),
                        (label: "Cash", value: formatCurrency(entry.cash), color: Color.green),
                        (label: "Target", value: formatCurrency(entry.expectedTarget), color: Color.cyan),
                    ]
                }
            }
            .frame(minHeight: plotMinHeight)
        }
        .chartCard()
    }

    // MARK: - Captured Profit Chart

    @ViewBuilder
    private func capturedProfitChart(_ entries: [BacktestResult.BacktestEntry]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            chartHeader(title: "Captured Profit") {
                LegendDot(color: .blue, label: "Extracted \(formatCurrencyCompact(entries.last?.totalExtracted ?? 0))")
                LegendDot(color: .cyan, label: "Interest \(formatCurrencyCompact(entries.last?.sumCashInterest ?? 0))")
                LegendDot(color: .mint, label: "Dividends \(formatCurrencyCompact(entries.last?.sumDividends ?? 0))")
            }

            Chart(entries) { entry in
                AreaMark(x: .value("Date", entry.dateValue), y: .value("Extracted", entry.totalExtracted))
                    .foregroundStyle(Color.blue.opacity(0.15))
                    .interpolationMethod(.linear)
                LineMark(x: .value("Date", entry.dateValue), y: .value("Extracted", entry.totalExtracted))
                    .foregroundStyle(Color.blue)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Date", entry.dateValue), y: .value("Interest", entry.sumCashInterest))
                    .foregroundStyle(Color.cyan)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Date", entry.dateValue), y: .value("Dividends", entry.sumDividends))
                    .foregroundStyle(Color.mint)
                    .interpolationMethod(.monotone)
            }
            .chartXAxis { emDateAxisTemporal() }
            .chartYAxis { emCurrencyAxis() }
            .chartLegend(.hidden)
            .chartOverlay { proxy in
                chartHoverOverlay(proxy: proxy, entries: entries, hoverIndex: $hoverCP) { entry in
                    [
                        (label: "Extracted", value: formatCurrency(entry.totalExtracted), color: Color.blue),
                        (label: "Interest", value: formatCurrency(entry.sumCashInterest), color: Color.cyan),
                        (label: "Dividends", value: formatCurrency(entry.sumDividends), color: Color.mint),
                    ]
                }
            }
            .frame(minHeight: plotMinHeight)
        }
        .chartCard()
    }

    // MARK: - Gain Breakdown Chart

    @ViewBuilder
    private func gainBreakdownChart(_ entries: [BacktestResult.BacktestEntry]) -> some View {
        let hasNegative = entries.contains { $0.liquidPnL < 0 || $0.unrealized < 0 || $0.realized < 0 }

        VStack(alignment: .leading, spacing: 4) {
            chartHeader(title: "Gain Breakdown") {
                LegendDot(color: .purple, label: "Liquid")
                LegendDot(color: .orange, label: "Unrealized")
                LegendDot(color: .mint, label: "Realized")
            }

            Chart {
                ForEach(entries) { e in
                    LineMark(x: .value("Date", e.dateValue), y: .value("Gain", e.liquidPnL))
                        .foregroundStyle(by: .value("Series", "Liquid"))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", e.dateValue), y: .value("Gain", e.unrealized))
                        .foregroundStyle(by: .value("Series", "Unrealized"))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", e.dateValue), y: .value("Gain", e.realized))
                        .foregroundStyle(by: .value("Series", "Realized"))
                        .interpolationMethod(.monotone)
                }
                if hasNegative { emZeroLine() }
            }
            .chartForegroundStyleScale(["Liquid": Color.purple, "Unrealized": Color.orange, "Realized": Color.mint])
            .chartXAxis { emDateAxisTemporal() }
            .chartYAxis { emCurrencyAxis() }
            .chartLegend(.hidden)
            .chartOverlay { proxy in
                chartHoverOverlay(proxy: proxy, entries: entries, hoverIndex: $hoverGB) { entry in
                    [
                        (label: "Liquid", value: formatCurrency(entry.liquidPnL), color: Color.purple),
                        (label: "Unrealized", value: formatCurrency(entry.unrealized), color: Color.orange),
                        (label: "Realized", value: formatCurrency(entry.realized), color: Color.mint),
                    ]
                }
            }
            .frame(minHeight: plotMinHeight)
        }
        .chartCard()
    }

    // MARK: - APY Breakdown Chart

    @ViewBuilder
    private func apyBreakdownChart(_ entries: [BacktestResult.BacktestEntry]) -> some View {
        let firstDate = entries.first?.date ?? ""

        let apyEntries: [BacktestAPYEntry] = entries.map { e in
            let daysElapsed = daysBetween(firstDate, e.date)
            let yearsElapsed = Double(daysElapsed) / FundMath.daysPerYear

            let unrealized = e.equity - max(0, e.invested)
            let soldCostBasis = e.totalInvested - e.invested
            let realized = (e.totalExtracted - soldCostBasis) + e.sumCashInterest + e.sumDividends
            let liquid = e.fundSize - initialCash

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

        let hasNegative = apyEntries.contains { $0.liquidAPY < 0 || $0.unrealizedAPY < 0 || $0.realizedAPY < 0 }

        VStack(alignment: .leading, spacing: 4) {
            chartHeader(title: "APY Breakdown") {
                LegendDot(color: .purple, label: "Liquid")
                LegendDot(color: .orange, label: "Unrealized")
                LegendDot(color: .mint, label: "Realized")
            }

            Chart {
                ForEach(apyEntries) { e in
                    LineMark(x: .value("Date", e.dateValue), y: .value("APY", e.liquidAPY))
                        .foregroundStyle(by: .value("Series", "Liquid"))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", e.dateValue), y: .value("APY", e.unrealizedAPY))
                        .foregroundStyle(by: .value("Series", "Unrealized"))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", e.dateValue), y: .value("APY", e.realizedAPY))
                        .foregroundStyle(by: .value("Series", "Realized"))
                        .interpolationMethod(.monotone)
                }
                if hasNegative { emZeroLine() }
            }
            .chartForegroundStyleScale(["Liquid": Color.purple, "Unrealized": Color.orange, "Realized": Color.mint])
            .chartXAxis { emDateAxisTemporal() }
            .chartYAxis { emPercentAxis() }
            .chartLegend(.hidden)
            .chartOverlay { proxy in
                chartHoverOverlay(proxy: proxy, entries: apyEntries, hoverIndex: $hoverAPY) { entry in
                    [
                        (label: "Liquid", value: formatPercent(entry.liquidAPY), color: Color.purple),
                        (label: "Unrealized", value: formatPercent(entry.unrealizedAPY), color: Color.orange),
                        (label: "Realized", value: formatPercent(entry.realizedAPY), color: Color.mint),
                    ]
                }
            }
            .frame(minHeight: plotMinHeight)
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
                .font(.caption).fontWeight(.medium).foregroundColor(.textSecondary)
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
            .cardStyle(cornerRadius: 10, borderColor: .textMuted.opacity(0.2))
    }
}

fileprivate extension View {
    func chartCard() -> some View {
        modifier(ChartCardModifier())
    }
}


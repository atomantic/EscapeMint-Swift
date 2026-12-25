import SwiftUI
import Charts

// MARK: - State Cards

private struct StateCardContainer<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Current State")
                .font(.headline).foregroundColor(.textPrimary)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .cardStyle()
    }
}

struct ClosedFundStateCard: View {
    let closedMetrics: ClosedFundMetrics
    var dollarDecimals: Int = 2

    var body: some View {
        let cm = closedMetrics
        let d = dollarDecimals
        StateCardContainer {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    StatBox(label: "Total Invested", value: formatCurrencyFull(cm.totalInvestedUsd, decimals: d), showCard: false)
                    StatBox(label: "Total Returned", value: formatCurrencyFull(cm.totalReturnedUsd, decimals: d), showCard: false)
                }
                GridRow {
                    StatBox(label: "Net Gain/Loss", value: "\(formatCurrencySigned(cm.netGainUsd, decimals: d)) (\(formatPercentSigned(cm.returnPct)))", color: Color.gain(cm.netGainUsd), showCard: false, trend: MetricTrend.forValue(cm.netGainUsd))
                    StatBox(label: "Annualized Return", value: formatPercentSigned(cm.apy), color: Color.gain(cm.apy, includingZero: false), showCard: false, trend: MetricTrend.forValue(cm.apy))
                }
                GridRow {
                    StatBox(label: "Dividends", value: formatCurrencyFull(cm.totalDividendsUsd, decimals: d), showCard: false)
                    StatBox(label: "Cash Interest", value: formatCurrencyFull(cm.totalCashInterestUsd, decimals: d), showCard: false)
                }
                GridRow {
                    StatBox(label: "Duration", value: "\(cm.durationDays) days", showCard: false)
                    StatBox(label: "Expenses", value: formatCurrencyFull(-cm.totalExpensesUsd, decimals: d), color: cm.totalExpensesUsd > 0 ? .red : .textPrimary, showCard: false, trend: cm.totalExpensesUsd > 0 ? .outflow : .neutral)
                }
            }
        }
    }
}

struct ActiveFundStateCard: View {
    let state: FundState
    let summary: FundSummary
    var dollarDecimals: Int = 2

    var body: some View {
        let d = dollarDecimals
        // In-fund cash only. For manage_cash=false funds the fund holds no cash —
        // platform cash is shown in the header chip, not here.
        let manageCash = summary.fund.config.managesOwnCash
        StateCardContainer {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    StatBox(label: "Invested", value: formatCurrencyFull(state.startInputUsd, decimals: d), showCard: false)
                    StatBox(label: "Asset Value", value: formatCurrencyFull(summary.currentValue, decimals: d), showCard: false)
                }
                GridRow {
                    StatBox(label: "Unrealized", value: "\(summary.unrealizedGains >= 0 ? "+" : "")\(formatCurrencyFull(summary.unrealizedGains, decimals: d))", color: Color.gain(summary.unrealizedGains), showCard: false, trend: MetricTrend.forValue(summary.unrealizedGains))
                    if manageCash {
                        StatBox(label: "Cash", value: formatCurrencyFull(summary.metrics.cash, decimals: d), showCard: false)
                    }
                }
                GridRow {
                    StatBox(label: "Realized", value: formatCurrencySigned(state.realizedGainsUsd, decimals: d), color: state.realizedGainsUsd > 0 ? .mint : .textPrimary, showCard: false, trend: MetricTrend.forValue(state.realizedGainsUsd))
                    StatBox(label: "Realized APY", value: formatPercentSigned(summary.realizedAPY), color: Color.gain(summary.realizedAPY, includingZero: false), showCard: false, trend: MetricTrend.forValue(summary.realizedAPY))
                }
                GridRow {
                    StatBox(label: "Liquid P&L", value: formatCurrencySigned(summary.liquidGain, decimals: d), color: Color.gain(summary.liquidGain), showCard: false, trend: MetricTrend.forValue(summary.liquidGain))
                    StatBox(label: "Liquid APY", value: formatPercentSigned(summary.liquidAPY), color: Color.gain(summary.liquidAPY, includingZero: false), showCard: false, trend: MetricTrend.forValue(summary.liquidAPY))
                }
            }
        }
    }
}

// MARK: - Chart Bounds Editor

struct ChartBoundsButton: View {
    let fundId: String
    let boundsKey: String
    let isPercent: Bool
    var bounds: ChartBounds?
    @State private var showPopover = false
    @State private var minText = ""
    @State private var maxText = ""

    private var hasCustomBounds: Bool { bounds?.yMin != nil || bounds?.yMax != nil }

    nonisolated static func boundsAccessibilityValue(bounds: ChartBounds?, isPercent: Bool) -> String {
        guard let bounds, bounds.yMin != nil || bounds.yMax != nil else {
            return "Automatic"
        }
        var parts: [String] = []
        if let yMin = bounds.yMin {
            parts.append("min \(isPercent ? formatPercent(yMin) : formatCurrency(yMin, decimals: 0))")
        }
        if let yMax = bounds.yMax {
            parts.append("max \(isPercent ? formatPercent(yMax) : formatCurrency(yMax, decimals: 0))")
        }
        return "Custom: \(parts.joined(separator: ", "))"
    }

    var body: some View {
        Button { showPopover.toggle() } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.caption)
                .foregroundColor(hasCustomBounds ? .mint : .textMuted)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Adjust Y-axis bounds")
        .accessibilityValue(Self.boundsAccessibilityValue(bounds: bounds, isPercent: isPercent))
        .popover(isPresented: $showPopover) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Y-Axis Bounds").font(.caption).fontWeight(.semibold).foregroundColor(.textMuted)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Min").font(.caption2).foregroundColor(.textMuted)
                        TextField("Auto", text: $minText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .font(.caption)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Max").font(.caption2).foregroundColor(.textMuted)
                        TextField("Auto", text: $maxText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .font(.caption)
                    }
                }
                HStack {
                    Button("Clear") {
                        saveBounds(ChartBounds())
                        showPopover = false
                    }
                    .font(.caption).foregroundColor(.red)
                    Spacer()
                    Button("Apply") {
                        let yMin = Double(minText).map { isPercent ? $0 / 100.0 : $0 }
                        let yMax = Double(maxText).map { isPercent ? $0 / 100.0 : $0 }
                        saveBounds(ChartBounds(yMin: yMin, yMax: yMax))
                        showPopover = false
                    }
                    .font(.caption).fontWeight(.medium).foregroundColor(.mint)
                }
            }
            .padding(12)
            .frame(minWidth: 220)
            .onAppear {
                if isPercent {
                    minText = bounds?.yMin.map { String(format: "%.1f", $0 * 100) } ?? ""
                    maxText = bounds?.yMax.map { String(format: "%.1f", $0 * 100) } ?? ""
                } else {
                    minText = bounds?.yMin.map { String(format: "%.0f", $0) } ?? ""
                    maxText = bounds?.yMax.map { String(format: "%.0f", $0) } ?? ""
                }
            }
        }
    }

    private func saveBounds(_ newBounds: ChartBounds) {
        let store = FundDataStore.shared
        guard var config = store.fund(byId: fundId)?.config else { return }
        var allBounds = config.chart_bounds ?? [:]
        if newBounds.isEmpty {
            allBounds.removeValue(forKey: boundsKey)
        } else {
            allBounds[boundsKey] = newBounds
        }
        config.chart_bounds = allBounds.isEmpty ? nil : allBounds
        Task { await store.updateConfig(fundId: fundId, config: config) }
    }
}

/// Compute a Y-axis domain from optional bounds, falling back to auto-range from data values
func chartYDomain(_ bounds: ChartBounds?, points values: [Double]) -> ClosedRange<Double> {
    let yMin = bounds?.yMin ?? (values.min() ?? 0)
    let yMax = bounds?.yMax ?? (values.max() ?? 1)
    guard yMin < yMax else { return 0...1 }
    return yMin...yMax
}

extension ClosedRange<Double> {
    /// Clamp a chart value into the visible domain so off-scale outliers saturate
    /// flat at the plot edge instead of drawing wild strokes outside the plot area.
    /// (Swift Charts does not clip marks to the Y domain by itself.)
    func clamping(_ value: Double) -> Double {
        Swift.min(Swift.max(value, lowerBound), upperBound)
    }
}

private struct DerivativesChartEmptyState: View {
    var message: String = "No chart data yet"

    var body: some View {
        Text(message)
            .font(.caption).foregroundColor(.textMuted)
            .frame(maxWidth: .infinity)
            .frame(height: Layout.chartFrameHeight)
    }
}

// MARK: - P&L Chart (Derivatives)

struct DerivativesPLChart: View {
    let points: [DerivativesChartPoint]
    var fundId: String = ""
    var bounds: ChartBounds?
    var dollarDecimals: Int = 2

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let dd = dollarDecimals
        let domain = chartYDomain(bounds, points: points.flatMap { [$0.liquidPL, $0.capturedProfit] })
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Liquid \(formatCurrency(last.liquidPL, decimals: dd)), Realized \(formatCurrency(last.capturedProfit, decimals: dd))."
        return AccessibleChartDescriptor.timeSeries(
            title: "P&L",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "P&L",
            yFormat: .currency(decimals: dd),
            yDomain: domain,
            series: [
                AccessibleSeriesSpec(name: "Liquid", value: \.liquidPL),
                AccessibleSeriesSpec(name: "Realized", value: \.capturedProfit),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "P&L") {
            LegendLine(color: .orange, style: .solid, label: "Liquid")
            LegendLine(color: .mint, style: .dashed, label: "Realized")
            if !fundId.isEmpty { ChartBoundsButton(fundId: fundId, boundsKey: "pnl", isPercent: false, bounds: bounds) }
        } chart: {
            if !points.isEmpty {
                let hasNeg = points.contains { $0.capturedProfit < 0 || $0.liquidPL < 0 }
                Chart {
                    ForEach(points) { pt in
                        let d = pt.dateValue
                        LineMark(x: .value("Date", d), y: .value("Liquid", pt.liquidPL))
                            .foregroundStyle(by: .value("Series", "Liquid"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Realized", pt.capturedProfit))
                            .foregroundStyle(by: .value("Series", "Realized"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if hasNeg { emZeroLine() }
                }
                .chartForegroundStyleScale(["Liquid": Color.orange, "Realized": Color.mint])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emCurrencyAxis() }
                .chartYScale(domain: chartYDomain(bounds, points: points.flatMap { [$0.liquidPL, $0.capturedProfit] }))
                .chartPlotStyle { $0.clipped() }
                .chartLegend(.hidden)
                .frame(height: Layout.chartFrameHeight)
                .accessibleChartInspection(title: "P&L", entries: points, descriptor: chartDescriptor) { pt in
                    let dd = dollarDecimals
                    return [
                        ChartReadoutLine(label: "Liquid", value: formatCurrency(pt.liquidPL, decimals: dd), color: .orange),
                        ChartReadoutLine(label: "Realized", value: formatCurrency(pt.capturedProfit, decimals: dd), color: .mint),
                    ]
                }
            } else {
                DerivativesChartEmptyState()
            }
        }
    }
}

// MARK: - APY Chart (Derivatives)

struct DerivativesAPYChart: View {
    let points: [DerivativesChartPoint]
    var fundId: String = ""
    var bounds: ChartBounds?

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let domain = chartYDomain(bounds, points: points.flatMap { [$0.liquidAPY, $0.realizedAPY] })
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Liquid APY \(formatPercent(last.liquidAPY)), Realized APY \(formatPercent(last.realizedAPY))."
        return AccessibleChartDescriptor.timeSeries(
            title: "APY",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "APY",
            yFormat: .percent,
            yDomain: domain,
            series: [
                AccessibleSeriesSpec(name: "Liquid APY", value: \.liquidAPY),
                AccessibleSeriesSpec(name: "Realized APY", value: \.realizedAPY),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "APY") {
            LegendLine(color: .orange, style: .solid, label: "Liquid")
            LegendLine(color: .mint, style: .dashed, label: "Realized")
            if !fundId.isEmpty { ChartBoundsButton(fundId: fundId, boundsKey: "apy", isPercent: true, bounds: bounds) }
        } chart: {
            if !points.isEmpty {
                let hasNeg = points.contains { $0.realizedAPY < 0 || $0.liquidAPY < 0 }
                Chart {
                    ForEach(points) { pt in
                        let d = pt.dateValue
                        LineMark(x: .value("Date", d), y: .value("L.APY", pt.liquidAPY))
                            .foregroundStyle(by: .value("Series", "Liquid"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("R.APY", pt.realizedAPY))
                            .foregroundStyle(by: .value("Series", "Realized"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if hasNeg { emZeroLine() }
                }
                .chartForegroundStyleScale(["Liquid": Color.orange, "Realized": Color.mint])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emPercentAxis() }
                .chartYScale(domain: chartYDomain(bounds, points: points.flatMap { [$0.liquidAPY, $0.realizedAPY] }))
                .chartPlotStyle { $0.clipped() }
                .chartLegend(.hidden)
                .frame(height: Layout.chartFrameHeight)
                .accessibleChartInspection(title: "APY", entries: points, descriptor: chartDescriptor) { pt in
                    [
                        ChartReadoutLine(label: "Liquid", value: formatPercent(pt.liquidAPY), color: .orange),
                        ChartReadoutLine(label: "Realized", value: formatPercent(pt.realizedAPY), color: .mint),
                    ]
                }
            } else {
                DerivativesChartEmptyState()
            }
        }
    }
}

// MARK: - Value & Allocation Chart

struct DerivativesValueChart: View {
    let points: [DerivativesChartPoint]
    var dollarDecimals: Int = 2

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let dd = dollarDecimals
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Notional \(formatCurrency(last.currentNotional, decimals: dd)), Cost Basis \(formatCurrency(last.costBasis, decimals: dd)), Position Value \(formatCurrency(last.positionValue, decimals: dd))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Value & Allocation",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Value",
            yFormat: .currency(decimals: dd),
            series: [
                AccessibleSeriesSpec(name: "Notional", value: \.currentNotional),
                AccessibleSeriesSpec(name: "Cost Basis", value: \.costBasis),
                AccessibleSeriesSpec(name: "Position Value", value: \.positionValue),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "Value & Allocation") {
            LegendLine(color: .purple, style: .solid, label: "Notional")
            LegendLine(color: .blue, style: .dashed, label: "Cost Basis")
            LegendLine(color: .mint, style: .dotted, label: "Position Value")
        } chart: {
            if !points.isEmpty {
                Chart {
                    ForEach(points) { pt in
                        let d = pt.dateValue
                        AreaMark(x: .value("Date", d), y: .value("Notional", pt.currentNotional))
                            .foregroundStyle(Color.purple.opacity(0.15))
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("Notional", pt.currentNotional))
                            .foregroundStyle(by: .value("Series", "Notional"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Cost Basis", pt.costBasis))
                            .foregroundStyle(by: .value("Series", "Cost Basis"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Position Value", pt.positionValue))
                            .foregroundStyle(by: .value("Series", "Position Value"))
                            .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                }
                .chartForegroundStyleScale(["Notional": Color.purple, "Cost Basis": Color.blue, "Position Value": Color.mint])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .frame(height: Layout.chartFrameHeight)
                .accessibleChartInspection(title: "Value & Allocation", entries: points, descriptor: chartDescriptor) { pt in
                    let dd = dollarDecimals
                    return [
                        ChartReadoutLine(label: "Notional", value: formatCurrency(pt.currentNotional, decimals: dd), color: .purple),
                        ChartReadoutLine(label: "Cost Basis", value: formatCurrency(pt.costBasis, decimals: dd), color: .blue),
                        ChartReadoutLine(label: "Position", value: formatCurrency(pt.positionValue, decimals: dd), color: .mint),
                    ]
                }
            } else {
                DerivativesChartEmptyState()
            }
        }
    }
}

// MARK: - Price & Liquidation Chart

struct DerivativesClampedPricePoint: Identifiable, Equatable {
    let id: String
    let date: String
    let dateValue: Date
    let avgEntry: Double
    let liqPrice: Double
}

struct DerivativesPriceChartData: Equatable {
    let withPosition: [DerivativesChartPoint]
    let clampedPoints: [DerivativesClampedPricePoint]
    let spanDays: Int?
    let domain: ClosedRange<Double>

    init(points: [DerivativesChartPoint], bounds: ChartBounds?) {
        let withPosition = points.filter { $0.position > 0 && $0.avgEntry > 0 }
        self.withPosition = withPosition
        // Clamp liq price: negative means over-collateralized (safe), extreme values aren't useful
        let maxReasonableLiq = (withPosition.map(\.avgEntry).max() ?? 1) * 3
        let clampedPoints = withPosition.map { pt in
            let clamped = pt.liqPrice < 0 ? 0 : min(pt.liqPrice, maxReasonableLiq)
            return DerivativesClampedPricePoint(
                id: pt.id,
                date: pt.date,
                dateValue: parseISODate(pt.date),
                avgEntry: pt.avgEntry,
                liqPrice: clamped
            )
        }
        self.clampedPoints = clampedPoints
        self.spanDays = chartSpanDays(withPosition)
        self.domain = chartYDomain(bounds, points: clampedPoints.flatMap { [$0.avgEntry, $0.liqPrice] })
    }
}

struct DerivativesPriceChart: View {
    let points: [DerivativesChartPoint]
    var fundId: String = ""
    var bounds: ChartBounds?
    var dollarDecimals: Int = 2
    @State private var prepared: DerivativesPriceChartData?

    private func makeChartDescriptor(prepared: DerivativesPriceChartData) -> AccessibleChartDescriptor? {
        let clampedPoints = prepared.clampedPoints
        guard clampedPoints.count >= 2, let first = clampedPoints.first, let last = clampedPoints.last else { return nil }
        let dd = dollarDecimals
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Average Entry \(formatCurrency(last.avgEntry, decimals: dd)), Liquidation Price \(formatCurrency(last.liqPrice, decimals: dd))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Price & Liquidation",
            summary: summary,
            points: clampedPoints,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Price",
            yFormat: .currency(decimals: dd),
            yDomain: prepared.domain,
            series: [
                AccessibleSeriesSpec(name: "Avg Entry") { $0.avgEntry },
                AccessibleSeriesSpec(name: "Liq Price") { $0.liqPrice },
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "Price & Liquidation") {
            LegendLine(color: .orange, style: .solid, label: "Avg Entry")
            LegendLine(color: .mint, style: .dashed, label: "Liq Price")
            if !fundId.isEmpty { ChartBoundsButton(fundId: fundId, boundsKey: "derivativesPrice", isPercent: false, bounds: bounds) }
        } chart: {
            if let prepared {
                if prepared.clampedPoints.count >= 2 {
                    Chart {
                        ForEach(prepared.clampedPoints) { pt in
                            LineMark(x: .value("Date", pt.dateValue), y: .value("Avg Entry", pt.avgEntry))
                                .foregroundStyle(by: .value("Series", "Avg Entry"))
                                .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                                .interpolationMethod(.monotone)
                            LineMark(x: .value("Date", pt.dateValue), y: .value("Liq Price", pt.liqPrice))
                                .foregroundStyle(by: .value("Series", "Liq Price"))
                                .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                                .interpolationMethod(.monotone)
                        }
                    }
                    .chartForegroundStyleScale(["Avg Entry": Color.orange, "Liq Price": Color.mint])
                    .chartXAxis { emDateAxisTemporal(spanDays: prepared.spanDays) }
                    .chartYAxis { emCurrencyAxis() }
                    .chartYScale(domain: prepared.domain)
                    .chartPlotStyle { $0.clipped() }
                    .chartLegend(.hidden)
                    .frame(height: Layout.chartFrameHeight)
                    .accessibleChartInspection(
                        title: "Price & Liquidation",
                        entries: prepared.withPosition,
                        descriptor: makeChartDescriptor(prepared: prepared)
                    ) { pt in
                        let dd = dollarDecimals
                        return [
                            ChartReadoutLine(label: "Avg Entry", value: formatCurrency(pt.avgEntry, decimals: dd), color: .orange),
                            ChartReadoutLine(label: "Liq Price", value: formatCurrency(max(0, pt.liqPrice), decimals: dd), color: .mint),
                        ]
                    }
                } else {
                    Text("Not enough position data")
                        .font(.caption).foregroundColor(.textMuted)
                        .frame(height: Layout.chartFrameHeight)
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .onChange(of: points, initial: true) { _, newPoints in
            prepared = DerivativesPriceChartData(points: newPoints, bounds: bounds)
        }
        .onChange(of: bounds) { _, newBounds in
            prepared = DerivativesPriceChartData(points: points, bounds: newBounds)
        }
    }
}

// MARK: - Capital & Leverage Chart

func derivativesMaxLeverage(_ points: [DerivativesChartPoint]) -> Double {
    max(5.0, (points.map(\.leverage).max() ?? 5) * 1.2)
}

struct DerivativesMarginChart: View {
    let points: [DerivativesChartPoint]
    var dollarDecimals: Int = 2
    @State private var maxLev: Double = 5.0

    private var primaryChart: some View {
        Chart {
            ForEach(points) { pt in
                let d = pt.dateValue
                AreaMark(x: .value("Date", d), y: .value("Cash", pt.marginBalance))
                    .foregroundStyle(Color.blue.opacity(0.15))
                    .interpolationMethod(.linear)
                LineMark(x: .value("Date", d), y: .value("Cash", pt.marginBalance))
                    .foregroundStyle(by: .value("Series", "Cash"))
                    .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Date", d), y: .value("Margin Locked", pt.marginLocked))
                    .foregroundStyle(by: .value("Series", "Margin Locked"))
                    .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                    .interpolationMethod(.monotone)
            }
        }
        .chartForegroundStyleScale(["Cash": Color.blue, "Margin Locked": Color.orange])
        .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
        .chartYAxis { emCurrencyAxis() }
        .chartLegend(.hidden)
    }

    private var leverageChart: some View {
        Chart {
            ForEach(points) { pt in
                let d = pt.dateValue
                LineMark(x: .value("Date", d), y: .value("Leverage", pt.leverage))
                    .foregroundStyle(Color.green)
                    .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                    .interpolationMethod(.monotone)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis { emLeverageAxis() }
        .chartYScale(domain: 0...maxLev)
        .chartLegend(.hidden)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let dd = dollarDecimals
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Cash \(formatCurrency(last.marginBalance, decimals: dd)), Margin Locked \(formatCurrency(last.marginLocked, decimals: dd)), Leverage \(String(format: "%.2fx", last.leverage))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Capital & Leverage",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Capital",
            yFormat: .currency(decimals: dd),
            additionalAxes: [
                AccessibleChartNumericAxis(
                    title: "Leverage",
                    range: sanitizedChartRange(0, maxLev),
                    format: .leverage
                )
            ],
            series: [
                AccessibleSeriesSpec(name: "Cash", value: \.marginBalance),
                AccessibleSeriesSpec(name: "Margin Locked", value: \.marginLocked),
                AccessibleSeriesSpec(
                    name: "Leverage",
                    format: .leverage,
                    usesPrimaryYAxis: false,
                    value: \.leverage
                ),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "Capital & Leverage") {
            LegendLine(color: .blue, style: .solid, label: "Cash")
            LegendLine(color: .orange, style: .dotted, label: "Margin Locked")
            LegendLine(color: .green, style: .dashed, label: "Leverage")
        } chart: {
            if !points.isEmpty {
                ZStack { primaryChart; leverageChart }
                    .frame(height: Layout.chartFrameHeight)
                    .accessibleChartInspection(
                        title: "Capital & Leverage",
                        entries: points,
                        descriptor: chartDescriptor,
                        usesChartXSelection: false
                    ) { pt in
                        let dd = dollarDecimals
                        return [
                            ChartReadoutLine(label: "Cash", value: formatCurrency(pt.marginBalance, decimals: dd), color: .blue),
                            ChartReadoutLine(label: "Locked", value: formatCurrency(pt.marginLocked, decimals: dd), color: .orange),
                            ChartReadoutLine(label: "Leverage", value: String(format: "%.2fx", pt.leverage), color: .green),
                        ]
                    }
            } else {
                DerivativesChartEmptyState()
            }
        }
        .onChange(of: points, initial: true) { _, newPoints in
            maxLev = derivativesMaxLeverage(newPoints)
        }
    }
}

// MARK: - Captured Profit Chart (Derivatives)

struct DerivativesCapturedProfitChart: View {
    let points: [DerivativesChartPoint]
    var dollarDecimals: Int = 2

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let dd = dollarDecimals
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Realized \(formatCurrency(last.sumRealized, decimals: dd)), Funding \(formatCurrency(last.sumFunding, decimals: dd)), Interest \(formatCurrency(last.sumInterest, decimals: dd)), Rebates \(formatCurrency(last.sumRebates, decimals: dd)), Fees \(formatCurrency(-last.sumFees, decimals: dd))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Captured Profit",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Captured Profit",
            yFormat: .currency(decimals: dd),
            series: [
                AccessibleSeriesSpec(name: "Realized", value: \.sumRealized),
                AccessibleSeriesSpec(name: "Funding", value: \.sumFunding),
                AccessibleSeriesSpec(name: "Interest", value: \.sumInterest),
                AccessibleSeriesSpec(name: "Rebates", value: \.sumRebates),
                AccessibleSeriesSpec(name: "Fees") { -$0.sumFees },
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "Captured Profit") {
            LegendLine(color: .green, style: ChartSeriesStyle.style(for: 0), label: "Realized")
            LegendLine(color: .blue, style: ChartSeriesStyle.style(for: 1), label: "Funding")
            LegendLine(color: .purple, style: ChartSeriesStyle.style(for: 2), label: "Interest")
            LegendLine(color: .cyan, style: ChartSeriesStyle.style(for: 3), label: "Rebates")
            LegendLine(color: .red, style: ChartSeriesStyle.style(for: 4), label: "Fees")
        } chart: {
            if !points.isEmpty {
                let hasNeg = points.contains { $0.sumFunding < 0 || $0.sumFees > 0 }
                Chart {
                    ForEach(points) { pt in
                        let d = pt.dateValue
                        LineMark(x: .value("Date", d), y: .value("Realized", pt.sumRealized))
                            .foregroundStyle(by: .value("Series", "Realized"))
                            .lineStyle(ChartSeriesStyle.style(for: 0).strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Funding", pt.sumFunding))
                            .foregroundStyle(by: .value("Series", "Funding"))
                            .lineStyle(ChartSeriesStyle.style(for: 1).strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Interest", pt.sumInterest))
                            .foregroundStyle(by: .value("Series", "Interest"))
                            .lineStyle(ChartSeriesStyle.style(for: 2).strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Rebates", pt.sumRebates))
                            .foregroundStyle(by: .value("Series", "Rebates"))
                            .lineStyle(ChartSeriesStyle.style(for: 3).strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Fees", -pt.sumFees))
                            .foregroundStyle(by: .value("Series", "Fees"))
                            .lineStyle(ChartSeriesStyle.style(for: 4).strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if hasNeg { emZeroLine() }
                }
                .chartForegroundStyleScale([
                    "Realized": Color.green, "Funding": Color.blue,
                    "Interest": Color.purple, "Rebates": Color.cyan, "Fees": Color.red
                ])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .frame(height: Layout.chartFrameHeight)
                .accessibleChartInspection(title: "Captured Profit", entries: points, descriptor: chartDescriptor) { pt in
                    let dd = dollarDecimals
                    return [
                        ChartReadoutLine(label: "Realized", value: formatCurrency(pt.sumRealized, decimals: dd), color: .green),
                        ChartReadoutLine(label: "Funding", value: formatCurrency(pt.sumFunding, decimals: dd), color: .blue),
                        ChartReadoutLine(label: "Interest", value: formatCurrency(pt.sumInterest, decimals: dd), color: .purple),
                        ChartReadoutLine(label: "Rebates", value: formatCurrency(pt.sumRebates, decimals: dd), color: .cyan),
                        ChartReadoutLine(label: "Fees", value: formatCurrency(-pt.sumFees, decimals: dd), color: .red),
                    ]
                }
            } else {
                DerivativesChartEmptyState()
            }
        }
    }
}

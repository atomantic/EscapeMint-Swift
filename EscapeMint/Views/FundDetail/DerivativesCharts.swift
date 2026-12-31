import SwiftUI
import Charts

// MARK: - State Cards

private struct StateCardContainer<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Current State")
                .font(.headline).foregroundStyle(.textPrimary)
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StatBox(label: "Total Returned", value: formatCurrencyFull(cm.totalReturnedUsd, decimals: d), showCard: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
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
                    StatBox(label: "Expenses", value: formatCurrencyFull(-cm.totalExpensesUsd, decimals: d), color: cm.totalExpensesUsd > 0 ? .destructiveText : .textPrimary, showCard: false, trend: cm.totalExpensesUsd > 0 ? .outflow : .neutral)
                }
            }
        }
    }
}

struct ActiveFundStateCard: View {
    let state: FundState
    let summary: FundSummary
    var dollarDecimals: Int = 2

    struct DisplayLabels: Equatable, Sendable {
        let basisLabel: String
        let valueLabel: String
        let cashLabel: String
    }

    nonisolated static func labels(for fundType: FundType?) -> DisplayLabels {
        if fundType == .derivatives {
            return DisplayLabels(
                basisLabel: "Cost Basis",
                valueLabel: "Equity",
                cashLabel: "Margin Balance"
            )
        }
        return DisplayLabels(
            basisLabel: "Invested",
            valueLabel: "Asset Value",
            cashLabel: "Cash"
        )
    }

    nonisolated static func cashAmount(for summary: FundSummary) -> Double? {
        if summary.fund.config.fund_type == .derivatives {
            return summary.metrics.fundSize
        }
        // In-fund cash only. For manage_cash=false funds the fund holds no cash —
        // platform cash is shown in the header chip, not here.
        guard summary.fund.config.managesOwnCash else { return nil }
        return summary.metrics.cash
    }

    nonisolated static func realizedColor(for realizedGainsUsd: Double) -> Color {
        realizedGainsUsd == 0 ? .textPrimary : Color.gain(realizedGainsUsd)
    }

    var body: some View {
        let d = dollarDecimals
        let labels = Self.labels(for: summary.fund.config.fund_type)
        let cashAmount = Self.cashAmount(for: summary)
        StateCardContainer {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    StatBox(label: labels.basisLabel, value: formatCurrencyFull(state.startInputUsd, decimals: d), showCard: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StatBox(label: labels.valueLabel, value: formatCurrencyFull(summary.currentValue, decimals: d), showCard: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow {
                    StatBox(label: "Unrealized", value: "\(summary.unrealizedGains >= 0 ? "+" : "")\(formatCurrencyFull(summary.unrealizedGains, decimals: d))", color: Color.gain(summary.unrealizedGains), showCard: false, trend: MetricTrend.forValue(summary.unrealizedGains))
                    if let cashAmount {
                        StatBox(label: labels.cashLabel, value: formatCurrencyFull(cashAmount, decimals: d), showCard: false)
                    }
                }
                GridRow {
                    StatBox(label: "Realized", value: formatCurrencySigned(state.realizedGainsUsd, decimals: d), color: Self.realizedColor(for: state.realizedGainsUsd), showCard: false, trend: MetricTrend.forValue(state.realizedGainsUsd))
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

struct CashFundStateCard: View {
    struct StatItem: Equatable {
        let label: String
        let value: String
        var color: Color = .textPrimary
        var trend: MetricTrend = .neutral
    }

    let summary: FundSummary
    var dollarDecimals: Int = 2

    nonisolated static func stats(for summary: FundSummary, dollarDecimals: Int = 2) -> [StatItem] {
        let d = dollarDecimals
        let expenses = summary.metrics.totalExpenses
        let expenseAmount = expenses > 0 ? -expenses : 0
        let apyColor: Color = if summary.realizedAPY > 0 {
            .mint
        } else if summary.realizedAPY < 0 {
            .destructiveText
        } else {
            .textMuted
        }
        return [
            StatItem(
                label: "Balance",
                value: formatCurrencyFull(summary.currentValue, decimals: d),
                color: .textPrimary,
                trend: .neutral
            ),
            StatItem(
                label: "Interest",
                value: "+\(formatCurrencyFull(summary.state.cashInterestUsd, decimals: d))",
                color: .mint,
                trend: summary.state.cashInterestUsd > 0 ? .inflow : .neutral
            ),
            StatItem(
                label: "Realized APY",
                value: formatPercent(summary.realizedAPY),
                color: apyColor,
                trend: MetricTrend.forValue(summary.realizedAPY)
            ),
            StatItem(
                label: "Expenses",
                value: formatCurrencyFull(expenseAmount, decimals: d),
                color: expenses > 0 ? .destructiveText : .textPrimary,
                trend: expenses > 0 ? .outflow : .neutral
            ),
        ]
    }

    var body: some View {
        let items = Self.stats(for: summary, dollarDecimals: dollarDecimals)
        StateCardContainer {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    StatBox(
                        label: items[0].label,
                        value: items[0].value,
                        color: items[0].color,
                        showCard: false,
                        trend: items[0].trend
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    StatBox(
                        label: items[1].label,
                        value: items[1].value,
                        color: items[1].color,
                        showCard: false,
                        trend: items[1].trend
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow {
                    StatBox(
                        label: items[2].label,
                        value: items[2].value,
                        color: items[2].color,
                        showCard: false,
                        trend: items[2].trend
                    )
                    StatBox(
                        label: items[3].label,
                        value: items[3].value,
                        color: items[3].color,
                        showCard: false,
                        trend: items[3].trend
                    )
                }
            }
        }
    }
}

// MARK: - Chart Bounds Editor

enum ChartBoundsInputError: Error, Equatable {
    case invalidMin, invalidMax, invertedRange

    var message: String {
        switch self {
        case .invalidMin: return "Min is not a number"
        case .invalidMax: return "Max is not a number"
        case .invertedRange: return "Min must be less than Max"
        }
    }
}

/// Parse the Y-axis bound fields. A blank field means automatic; percent fields are stored as fractions.
func parseChartBoundsInput(minText: String, maxText: String, isPercent: Bool,
                           locale: Locale = .current) -> Result<ChartBounds, ChartBoundsInputError> {
    func parse(_ text: String, error: ChartBoundsInputError) -> Result<Double?, ChartBoundsInputError> {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return .success(nil) }
        guard let value = parseDecimalInput(text, locale: locale) else { return .failure(error) }
        return .success(isPercent ? value / 100 : value)
    }
    return parse(minText, error: .invalidMin).flatMap { yMin in
        parse(maxText, error: .invalidMax).flatMap { yMax in
            if let yMin, let yMax, yMin >= yMax { return .failure(.invertedRange) }
            return .success(ChartBounds(yMin: yMin, yMax: yMax))
        }
    }
}

/// Field text for a stored bound. Keeps fractions so reapplying it does not round the bound.
func chartBoundsInputText(_ value: Double?, isPercent: Bool) -> String {
    value.map { formatTrimmedDecimal(isPercent ? $0 * 100 : $0) } ?? ""
}

struct ChartBoundsButton: View {
    let fundId: String
    let boundsKey: String
    let isPercent: Bool
    var bounds: ChartBounds?
    @State private var showPopover = false
    @State private var minText = ""
    @State private var maxText = ""
    @ScaledMetric(relativeTo: .caption) private var fieldMinWidth: CGFloat = 90
    @ScaledMetric(relativeTo: .body) private var popoverMinWidth: CGFloat = 220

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

    nonisolated static func boundsUnit(isPercent: Bool) -> String {
        isPercent ? "%" : "$"
    }

    nonisolated static func fieldTitle(isMin: Bool, isPercent: Bool) -> String {
        let direction = isMin ? "Min" : "Max"
        return "\(direction) (\(boundsUnit(isPercent: isPercent)))"
    }

    nonisolated static func minFieldLabel(isPercent: Bool) -> String {
        fieldTitle(isMin: true, isPercent: isPercent)
    }

    nonisolated static func maxFieldLabel(isPercent: Bool) -> String {
        fieldTitle(isMin: false, isPercent: isPercent)
    }

    nonisolated static func fieldPlaceholder(isPercent: Bool) -> String {
        "Auto (\(boundsUnit(isPercent: isPercent)))"
    }

    nonisolated static func fieldAccessibilityLabel(isMin: Bool, isPercent: Bool) -> String {
        let direction = isMin ? "Minimum" : "Maximum"
        return "\(direction) Y-axis bound (\(boundsUnit(isPercent: isPercent)))"
    }

    nonisolated static func fieldAccessibilityHint(isPercent: Bool) -> String {
        let unit = isPercent ? "percentage" : "dollar amount"
        return "Enter a \(unit), or leave blank for automatic scaling."
    }

    var body: some View {
        Button { showPopover.toggle() } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.caption)
                .foregroundStyle(hasCustomBounds ? .mint : .textMuted)
                .minAccessibleTarget()
        }
        .buttonStyle(.accessiblePlain)
        .accessibilityLabel("Adjust Y-axis bounds")
        .accessibilityValue(Self.boundsAccessibilityValue(bounds: bounds, isPercent: isPercent))
        .popover(isPresented: $showPopover) {
            let input = parseChartBoundsInput(minText: minText, maxText: maxText, isPercent: isPercent)
            let errorText: String? = if case .failure(let error) = input { error.message } else { nil }
            let unit = Self.boundsUnit(isPercent: isPercent)
            VStack(alignment: .leading, spacing: 8) {
                Text("Y-Axis Bounds (\(unit))").font(.caption).fontWeight(.semibold).foregroundStyle(.textMuted)
                AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.minFieldLabel(isPercent: isPercent))
                            .font(.caption2)
                            .foregroundStyle(.textMuted)
                            .accessibilityHidden(true)
                        TextField(Self.fieldPlaceholder(isPercent: isPercent), text: $minText)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: fieldMinWidth, minHeight: Layout.minAccessibleTargetSize)
                            .font(.caption)
                            .accessibilityLabel(Self.fieldAccessibilityLabel(isMin: true, isPercent: isPercent))
                            .accessibilityHint(Self.fieldAccessibilityHint(isPercent: isPercent))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.maxFieldLabel(isPercent: isPercent))
                            .font(.caption2)
                            .foregroundStyle(.textMuted)
                            .accessibilityHidden(true)
                        TextField(Self.fieldPlaceholder(isPercent: isPercent), text: $maxText)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: fieldMinWidth, minHeight: Layout.minAccessibleTargetSize)
                            .font(.caption)
                            .accessibilityLabel(Self.fieldAccessibilityLabel(isMin: false, isPercent: isPercent))
                            .accessibilityHint(Self.fieldAccessibilityHint(isPercent: isPercent))
                    }
                }
                if let errorText {
                    Text(errorText).font(.caption2).foregroundStyle(.destructiveText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Clear") {
                        saveBounds(ChartBounds())
                        showPopover = false
                    }
                    .font(.caption).foregroundStyle(.destructiveText)
                    .minAccessibleTarget()
                    Spacer()
                    Button("Apply") {
                        guard case .success(let newBounds) = input else { return }
                        saveBounds(newBounds)
                        showPopover = false
                    }
                    .font(.caption).fontWeight(.medium)
                    .foregroundStyle(errorText == nil ? Color.mint : Color.textMuted)
                    .disabled(errorText != nil)
                    .minAccessibleTarget()
                }
            }
            .padding(12)
            .frame(minWidth: popoverMinWidth)
            .debouncedErrorAnnouncement(errorText)
            .onAppear {
                minText = chartBoundsInputText(bounds?.yMin, isPercent: isPercent)
                maxText = chartBoundsInputText(bounds?.yMax, isPercent: isPercent)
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
    let finite = values.filter(\.isFinite)
    var yMin = bounds?.yMin ?? (finite.min() ?? 0)
    var yMax = bounds?.yMax ?? (finite.max() ?? 1)
    // A single fixed bound past the data keeps its value; move the automatic end instead.
    if let fixed = bounds?.yMin, bounds?.yMax == nil, yMax <= fixed {
        yMax = fixed + max(abs(fixed) * 0.1, 1)
    } else if let fixed = bounds?.yMax, bounds?.yMin == nil, yMin >= fixed {
        yMin = fixed - max(abs(fixed) * 0.1, 1)
    }
    guard yMin.isFinite, yMax.isFinite, yMin < yMax else { return 0...1 }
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

// MARK: - P&L & APY Charts (Derivatives)
struct DerivativesPLChart: View, Equatable {
    let points: [DerivativesChartPoint]
    var fundId: String = ""
    var bounds: ChartBounds?
    var dollarDecimals: Int = 2
    var dataVersion: String? = nil

    nonisolated static let primarySeriesLabel = "Liquid"
    nonisolated static let secondarySeriesLabel = "Captured"

    nonisolated static func == (lhs: DerivativesPLChart, rhs: DerivativesPLChart) -> Bool {
        lhs.fundId == rhs.fundId
            && lhs.bounds == rhs.bounds
            && lhs.dollarDecimals == rhs.dollarDecimals
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    var body: some View {
        let dd = dollarDecimals
        DualSeriesChartCard(
            title: "P&L",
            yAxisTitle: "P&L",
            boundsKey: "pnl",
            isPercent: false,
            yFormat: .currency(decimals: dd),
            seriesSuffix: "",
            areaMode: .none,
            fundId: fundId,
            dataVersion: dataVersion,
            bounds: bounds,
            points: points,
            primary: DualSeriesSpec(label: Self.primarySeriesLabel, color: .chartOrange, style: .solid, value: \.liquidPL),
            secondary: DualSeriesSpec(label: Self.secondarySeriesLabel, color: .mint, style: .dashed, value: \.capturedProfit),
            formatValue: { formatCurrency($0, decimals: dd) }
        )
    }
}

struct DerivativesAPYChart: View, Equatable {
    let points: [DerivativesChartPoint]
    var fundId: String = ""
    var bounds: ChartBounds?
    var dataVersion: String? = nil

    nonisolated static func == (lhs: DerivativesAPYChart, rhs: DerivativesAPYChart) -> Bool {
        lhs.fundId == rhs.fundId
            && lhs.bounds == rhs.bounds
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    var body: some View {
        DualSeriesChartCard(
            title: "APY",
            yAxisTitle: "APY",
            boundsKey: "apy",
            isPercent: true,
            yFormat: .percent,
            seriesSuffix: " APY",
            areaMode: .none,
            fundId: fundId,
            dataVersion: dataVersion,
            bounds: bounds,
            points: points,
            primary: DualSeriesSpec(label: "Liquid", color: .chartOrange, style: .solid, value: \.liquidAPY),
            secondary: DualSeriesSpec(label: "Realized", color: .mint, style: .dashed, value: \.realizedAPY),
            formatValue: { formatPercent($0) }
        )
    }
}

// MARK: - Value & Allocation Chart

struct DerivativesValueChart: View, Equatable {
    let points: [DerivativesChartPoint]
    var dollarDecimals: Int = 2
    var dataVersion: String? = nil

    nonisolated static func == (lhs: DerivativesValueChart, rhs: DerivativesValueChart) -> Bool {
        lhs.dollarDecimals == rhs.dollarDecimals
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard let first = points.first, let last = points.last else { return nil }
        let dd = dollarDecimals
        let firstDate = first.date
        let lastDate = last.date
        let lastNotional = last.currentNotional
        let lastCostBasis = last.costBasis
        let lastPositionValue = last.positionValue
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Value & Allocation",
            summary: {
                "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest Notional \(formatCurrency(lastNotional, decimals: dd)), Cost Basis \(formatCurrency(lastCostBasis, decimals: dd)), Position Value \(formatCurrency(lastPositionValue, decimals: dd))."
            },
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Value",
            yFormat: .currency(decimals: dd),
            mode: "d=\(dd)",
            dataVersion: dataVersion,
            series: [
                AccessibleSeriesSpec(name: "Notional", value: \.currentNotional),
                AccessibleSeriesSpec(name: "Cost Basis", value: \.costBasis),
                AccessibleSeriesSpec(name: "Position Value", value: \.positionValue),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "Value & Allocation") {
            LegendLine(color: .chartPurple, style: .solid, label: "Notional")
            LegendLine(color: .chartBlue, style: .dashed, label: "Cost Basis")
            LegendLine(color: .mint, style: .dotted, label: "Position Value")
        } chart: {
            if !points.isEmpty {
                Chart {
                    ForEach(points) { pt in
                        let d = pt.dateValue
                        AreaMark(x: .value("Date", d), y: .value("Notional", pt.currentNotional))
                            .foregroundStyle(Color.chartPurple.opacity(0.15))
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
                .chartForegroundStyleScale(["Notional": Color.chartPurple, "Cost Basis": Color.chartBlue, "Position Value": Color.mint])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .scaledChartHeight(Layout.chartFrameHeight)
                .accessibleChartInspection(title: "Value & Allocation", entries: points, lazyDescriptor: chartDescriptor) { pt in
                    let dd = dollarDecimals
                    return [
                        ChartReadoutLine(label: "Notional", value: formatCurrency(pt.currentNotional, decimals: dd), color: .chartPurple, style: .solid),
                        ChartReadoutLine(label: "Cost Basis", value: formatCurrency(pt.costBasis, decimals: dd), color: .chartBlue, style: .dashed),
                        ChartReadoutLine(label: "Position", value: formatCurrency(pt.positionValue, decimals: dd), color: .mint, style: .dotted),
                    ]
                }
            } else {
                EMChartEmptyState()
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
    let dataVersion: String?

    init(points: [DerivativesChartPoint], bounds: ChartBounds?, dataVersion: String? = nil) {
        let withPosition = points.filter { $0.position > 0 && $0.avgEntry > 0 }
        self.withPosition = withPosition
        // Clamp liq price: negative means over-collateralized (safe), extreme values aren't useful
        let maxReasonableLiq = (withPosition.map(\.avgEntry).max() ?? 1) * 3
        let clampedPoints = withPosition.map { pt in
            let clamped = pt.liqPrice < 0 ? 0 : min(pt.liqPrice, maxReasonableLiq)
            return DerivativesClampedPricePoint(
                id: pt.id,
                date: pt.date,
                dateValue: pt.parsedDate,
                avgEntry: pt.avgEntry,
                liqPrice: clamped
            )
        }
        self.clampedPoints = clampedPoints
        self.spanDays = chartSpanDays(withPosition)
        self.domain = chartYDomain(bounds, points: clampedPoints.flatMap { [$0.avgEntry, $0.liqPrice] })
        self.dataVersion = dataVersion
    }
}

struct DerivativesPriceChart: View, Equatable {
    let points: [DerivativesChartPoint]
    var fundId: String = ""
    var bounds: ChartBounds?
    var dollarDecimals: Int = 2
    var dataVersion: String? = nil
    @State private var prepared: DerivativesPriceChartData?

    private struct PreparedTrigger: Equatable {
        let dataVersion: String?
        let pointsCount: Int
        let bounds: ChartBounds?
        let fallbackPoints: [DerivativesChartPoint]?

        init(dataVersion: String?, points: [DerivativesChartPoint], bounds: ChartBounds?) {
            self.dataVersion = dataVersion
            self.pointsCount = points.count
            self.bounds = bounds
            self.fallbackPoints = dataVersion == nil ? points : nil
        }

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.dataVersion == rhs.dataVersion,
                  lhs.pointsCount == rhs.pointsCount,
                  lhs.bounds == rhs.bounds else {
                return false
            }
            if lhs.dataVersion == nil {
                return lhs.fallbackPoints == rhs.fallbackPoints
            }
            return true
        }
    }

    nonisolated static func == (lhs: DerivativesPriceChart, rhs: DerivativesPriceChart) -> Bool {
        lhs.fundId == rhs.fundId
            && lhs.bounds == rhs.bounds
            && lhs.dollarDecimals == rhs.dollarDecimals
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    nonisolated static func makeChartDescriptor(
        prepared: DerivativesPriceChartData,
        dollarDecimals: Int,
        bounds: ChartBounds?
    ) -> LazyAccessibleChartDescriptor? {
        let clampedPoints = prepared.clampedPoints
        guard clampedPoints.count >= 2, let first = clampedPoints.first, let last = clampedPoints.last else { return nil }
        let dd = dollarDecimals
        let firstDate = first.date
        let lastDate = last.date
        let lastAvgEntry = last.avgEntry
        let lastLiqPrice = last.liqPrice
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Price & Liquidation",
            summary: {
                "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest Average Entry \(formatCurrency(lastAvgEntry, decimals: dd)), Liquidation Price \(formatCurrency(lastLiqPrice, decimals: dd))."
            },
            points: clampedPoints,
            minPoints: 2,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Price",
            yFormat: .currency(decimals: dd),
            yDomain: prepared.domain,
            bounds: bounds,
            mode: "d=\(dd)",
            dataVersion: prepared.dataVersion,
            series: [
                AccessibleSeriesSpec(name: "Avg Entry", value: \.avgEntry),
                AccessibleSeriesSpec(name: "Liq Price", value: \.liqPrice),
            ]
        )
    }

    private func makeChartDescriptor(prepared: DerivativesPriceChartData) -> LazyAccessibleChartDescriptor? {
        Self.makeChartDescriptor(prepared: prepared, dollarDecimals: dollarDecimals, bounds: bounds)
    }

    var body: some View {
        EMChartCard(title: "Price & Liquidation") {
            LegendLine(color: .chartOrange, style: .solid, label: "Avg Entry")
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
                    .chartForegroundStyleScale(["Avg Entry": Color.chartOrange, "Liq Price": Color.mint])
                    .chartXAxis { emDateAxisTemporal(spanDays: prepared.spanDays) }
                    .chartYAxis { emCurrencyAxis() }
                    .chartYScale(domain: prepared.domain)
                    .chartPlotStyle { $0.clipped() }
                    .chartLegend(.hidden)
                    .scaledChartHeight(Layout.chartFrameHeight)
                    .accessibleChartInspection(
                        title: "Price & Liquidation",
                        entries: prepared.withPosition,
                        lazyDescriptor: makeChartDescriptor(prepared: prepared)
                    ) { pt in
                        let dd = dollarDecimals
                        return [
                            ChartReadoutLine(label: "Avg Entry", value: formatCurrency(pt.avgEntry, decimals: dd), color: .chartOrange, style: .solid),
                            ChartReadoutLine(label: "Liq Price", value: formatCurrency(max(0, pt.liqPrice), decimals: dd), color: .mint, style: .dashed),
                        ]
                    }
                } else {
                    EMChartEmptyState(message: "Not enough position data")
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .onChange(of: PreparedTrigger(dataVersion: dataVersion, points: points, bounds: bounds), initial: true) { _, _ in
            prepared = DerivativesPriceChartData(points: points, bounds: bounds, dataVersion: dataVersion)
        }
    }
}

// MARK: - Capital & Leverage Chart

func derivativesMaxLeverage(_ points: [DerivativesChartPoint]) -> Double {
    max(5.0, (points.map(\.leverage).max() ?? 5) * 1.2)
}

struct DerivativesMarginChart: View, Equatable {
    let points: [DerivativesChartPoint]
    var dollarDecimals: Int = 2
    var dataVersion: String? = nil
    @State private var maxLev: Double = 5.0

    private struct LeverageTrigger: Equatable {
        let dataVersion: String?
        let pointsCount: Int
        let fallbackPoints: [DerivativesChartPoint]?

        init(dataVersion: String?, points: [DerivativesChartPoint]) {
            self.dataVersion = dataVersion
            self.pointsCount = points.count
            self.fallbackPoints = dataVersion == nil ? points : nil
        }

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.dataVersion == rhs.dataVersion,
                  lhs.pointsCount == rhs.pointsCount else {
                return false
            }
            if lhs.dataVersion == nil {
                return lhs.fallbackPoints == rhs.fallbackPoints
            }
            return true
        }
    }

    nonisolated static func == (lhs: DerivativesMarginChart, rhs: DerivativesMarginChart) -> Bool {
        lhs.dollarDecimals == rhs.dollarDecimals
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    private var primaryChart: some View {
        Chart {
            ForEach(points) { pt in
                let d = pt.dateValue
                AreaMark(x: .value("Date", d), y: .value("Cash", pt.marginBalance))
                    .foregroundStyle(Color.chartBlue.opacity(0.15))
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
        .chartForegroundStyleScale(["Cash": Color.chartBlue, "Margin Locked": Color.chartOrange])
        .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
        .chartYAxis { emCurrencyAxis() }
        .chartLegend(.hidden)
    }

    private var leverageChart: some View {
        Chart {
            ForEach(points) { pt in
                let d = pt.dateValue
                LineMark(x: .value("Date", d), y: .value("Leverage", pt.leverage))
                    .foregroundStyle(Color.chartGreen)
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

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard let first = points.first, let last = points.last else { return nil }
        let dd = dollarDecimals
        let leverageRange = sanitizedChartRange(0, maxLev)
        let firstDate = first.date
        let lastDate = last.date
        let lastMarginBalance = last.marginBalance
        let lastMarginLocked = last.marginLocked
        let lastLeverage = last.leverage
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Capital & Leverage",
            summary: {
                "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest Cash \(formatCurrency(lastMarginBalance, decimals: dd)), Margin Locked \(formatCurrency(lastMarginLocked, decimals: dd)), Leverage \(String(format: "%.2fx", lastLeverage))."
            },
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Capital",
            yFormat: .currency(decimals: dd),
            secondaryYDomain: leverageRange,
            additionalAxes: [
                AccessibleChartNumericAxis(
                    title: "Leverage",
                    range: leverageRange,
                    format: .leverage
                )
            ],
            mode: "d=\(dd)",
            dataVersion: dataVersion,
            series: [
                AccessibleSeriesSpec(name: "Cash", value: \.marginBalance),
                AccessibleSeriesSpec(name: "Margin Locked", value: \.marginLocked),
                AccessibleSeriesSpec(
                    name: "Leverage",
                    format: .leverage,
                    usesPrimaryYAxis: false,
                    additionalAxisIndex: 0,
                    value: \.leverage
                ),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "Capital & Leverage") {
            LegendLine(color: .chartBlue, style: .solid, label: "Cash")
            LegendLine(color: .chartOrange, style: .dotted, label: "Margin Locked")
            LegendLine(color: .chartGreen, style: .dashed, label: "Leverage")
        } chart: {
            if !points.isEmpty {
                ZStack { primaryChart; leverageChart }
                    .scaledChartHeight(Layout.chartFrameHeight)
                    .accessibleChartInspection(
                        title: "Capital & Leverage",
                        entries: points,
                        lazyDescriptor: chartDescriptor,
                        usesChartXSelection: false
                    ) { pt in
                        let dd = dollarDecimals
                        return [
                            ChartReadoutLine(label: "Cash", value: formatCurrency(pt.marginBalance, decimals: dd), color: .chartBlue, style: .solid),
                            ChartReadoutLine(label: "Locked", value: formatCurrency(pt.marginLocked, decimals: dd), color: .chartOrange, style: .dotted),
                            ChartReadoutLine(label: "Leverage", value: String(format: "%.2fx", pt.leverage), color: .chartGreen, style: .dashed),
                        ]
                    }
            } else {
                EMChartEmptyState()
            }
        }
        .onChange(of: LeverageTrigger(dataVersion: dataVersion, points: points), initial: true) { _, _ in
            maxLev = derivativesMaxLeverage(points)
        }
    }
}

// MARK: - Captured Profit Chart (Derivatives)

struct DerivativesCapturedProfitChart: View, Equatable {
    let points: [DerivativesChartPoint]
    var dollarDecimals: Int = 2
    var dataVersion: String? = nil

    nonisolated static func == (lhs: DerivativesCapturedProfitChart, rhs: DerivativesCapturedProfitChart) -> Bool {
        lhs.dollarDecimals == rhs.dollarDecimals
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard let first = points.first, let last = points.last else { return nil }
        let dd = dollarDecimals
        let firstDate = first.date
        let lastDate = last.date
        let lastRealized = last.sumRealized
        let lastFunding = last.sumFunding
        let lastInterest = last.sumInterest
        let lastRebates = last.sumRebates
        let lastFees = last.sumFees
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Captured Profit",
            summary: {
                "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest Realized \(formatCurrency(lastRealized, decimals: dd)), Funding \(formatCurrency(lastFunding, decimals: dd)), Interest \(formatCurrency(lastInterest, decimals: dd)), Rebates \(formatCurrency(lastRebates, decimals: dd)), Fees \(formatCurrency(-lastFees, decimals: dd))."
            },
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Captured Profit",
            yFormat: .currency(decimals: dd),
            mode: "d=\(dd)",
            dataVersion: dataVersion,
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
            LegendLine(color: .chartGreen, style: ChartSeriesStyle.style(for: 0), label: "Realized")
            LegendLine(color: .chartBlue, style: ChartSeriesStyle.style(for: 1), label: "Funding")
            LegendLine(color: .chartPurple, style: ChartSeriesStyle.style(for: 2), label: "Interest")
            LegendLine(color: .chartCyan, style: ChartSeriesStyle.style(for: 3), label: "Rebates")
            LegendLine(color: .chartRed, style: ChartSeriesStyle.style(for: 4), label: "Fees")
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
                    "Realized": Color.chartGreen, "Funding": Color.chartBlue,
                    "Interest": Color.chartPurple, "Rebates": Color.chartCyan, "Fees": Color.chartRed
                ])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .scaledChartHeight(Layout.chartFrameHeight)
                .accessibleChartInspection(title: "Captured Profit", entries: points, lazyDescriptor: chartDescriptor) { pt in
                    let dd = dollarDecimals
                    return [
                        ChartReadoutLine(label: "Realized", value: formatCurrency(pt.sumRealized, decimals: dd), color: .chartGreen, style: ChartSeriesStyle.style(for: 0)),
                        ChartReadoutLine(label: "Funding", value: formatCurrency(pt.sumFunding, decimals: dd), color: .chartBlue, style: ChartSeriesStyle.style(for: 1)),
                        ChartReadoutLine(label: "Interest", value: formatCurrency(pt.sumInterest, decimals: dd), color: .chartPurple, style: ChartSeriesStyle.style(for: 2)),
                        ChartReadoutLine(label: "Rebates", value: formatCurrency(pt.sumRebates, decimals: dd), color: .chartCyan, style: ChartSeriesStyle.style(for: 3)),
                        ChartReadoutLine(label: "Fees", value: formatCurrency(-pt.sumFees, decimals: dd), color: .chartRed, style: ChartSeriesStyle.style(for: 4)),
                    ]
                }
            } else {
                EMChartEmptyState()
            }
        }
    }
}

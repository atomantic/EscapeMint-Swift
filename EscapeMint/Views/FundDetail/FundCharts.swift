import SwiftUI
import Charts

// MARK: - Shared Chart Placeholders

/// Loading placeholder sized to the standard chart frame. Replaces 10 inline copies of
/// `EMChartLoadingPlaceholder()` across
/// `FundCharts`, `DerivativesCharts`, and `FundDetailView`.
struct EMChartLoadingPlaceholder: View {
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .frame(height: Layout.chartFrameHeight)
    }
}

// MARK: - Async Chart Data Loading

extension View {
    /// Loads a chart series for a fund: serve from `ChartCache` if present, otherwise
    /// compute off the main actor, honor cancellation, cache the result, and publish
    /// it into `points`. Keyed by `fundId`+`version` (the store's per-fund content version) so it
    /// reloads on any committed change to the fund, not just a changed entry count; clears `points` when the fund switches. Replaces four identical
    /// `.task(id:)` blocks across the per-fund charts.
    func chartDataTask<T: Sendable>(
        fundId: String,
        version: Int,
        points: Binding<[T]?>,
        priority: TaskPriority = .utility,
        compute: @escaping @Sendable () -> [T]
    ) -> some View {
        self
            .task(id: "\(fundId)-\(version)") {
                if let cached = ChartCache.shared.cachedChartPoints(type: T.self, fundId: fundId, version: version) {
                    points.wrappedValue = cached
                } else {
                    let computed = await Task.detached(priority: priority, operation: compute).value
                    guard !Task.isCancelled else { return }
                    ChartCache.shared.cacheChartPoints(computed, type: T.self, fundId: fundId, version: version)
                    points.wrappedValue = computed
                }
            }
            .onChange(of: fundId) { _, _ in points.wrappedValue = nil }
    }
}

// MARK: - Chart Hover Overlay

struct ChartTooltipCard: View {
    let date: String
    let lines: [(label: String, value: String, color: Color)]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(formatTooltipDate(date))
                .font(.caption2).fontWeight(.medium).foregroundColor(.textPrimary)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 3) {
                    Circle().fill(line.color).frame(width: 5, height: 5)
                    Text("\(line.label):")
                        .font(.caption2).foregroundColor(.textMuted)
                    Text(line.value)
                        .font(.caption2).fontWeight(.medium).foregroundColor(line.color)
                }
            }
        }
        .padding(6)
        .background(Color.bgCard)
        .cornerRadius(6)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.textMuted.opacity(0.3), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
    }
}

/// Computes a tooltip center point clamped inside `plotFrame` so enlarged
/// Dynamic Type tooltips never clip past the chart's leading, trailing, top,
/// or bottom edges.
func clampedTooltipCenter(
    xPos: CGFloat,
    plotFrame: CGRect,
    tooltipSize: CGSize,
    horizontalGap: CGFloat = 10,
    edgePadding: CGFloat = 4
) -> CGPoint {
    let halfW = tooltipSize.width / 2
    let halfH = tooltipSize.height / 2

    let preferredX = xPos > plotFrame.midX
        ? xPos - halfW - horizontalGap
        : xPos + halfW + horizontalGap

    let minX = plotFrame.minX + halfW + edgePadding
    let maxX = plotFrame.maxX - halfW - edgePadding
    let x: CGFloat = minX <= maxX
        ? min(max(preferredX, minX), maxX)
        : plotFrame.midX

    let minY = plotFrame.minY + halfH + edgePadding
    let maxY = plotFrame.maxY - halfH - edgePadding
    let y: CGFloat = minY <= maxY
        ? minY
        : plotFrame.midY

    return CGPoint(x: x, y: y)
}

private struct ChartTooltipSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
    .accessibilityHidden(true)
}

struct ClampedChartTooltip: View {
    let date: String
    let lines: [(label: String, value: String, color: Color)]
    let xPos: CGFloat
    let plotFrame: CGRect

    @State private var tooltipSize: CGSize = .zero

    private static let edgePadding: CGFloat = 4

    var body: some View {
        let center = clampedTooltipCenter(
            xPos: xPos,
            plotFrame: plotFrame,
            tooltipSize: tooltipSize,
            edgePadding: Self.edgePadding
        )

        ChartTooltipCard(date: date, lines: lines)
            .frame(maxWidth: max(0, plotFrame.width - Self.edgePadding * 2))
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: ChartTooltipSizeKey.self, value: proxy.size)
                }
            )
            .onPreferenceChange(ChartTooltipSizeKey.self) { size in
                tooltipSize = size
            }
            .position(center)
    }
}

func chartHoverIndex(
    locationX: CGFloat,
    frameOriginX: CGFloat,
    frameWidth: CGFloat,
    count: Int
) -> Int? {
    guard count > 0, frameWidth > 0 else { return nil }
    let x = locationX - frameOriginX
    let frac = max(0, min(1, x / frameWidth))
    return Int(round(frac * Double(count - 1)))
}

// MARK: - APY Auto-Range & Chart Metadata

/// Auto-clamp APY charts when outliers would make the chart unreadable.
/// If most values fit within -100%...+100% but outliers push beyond, clamp to that range.
func apyAutoBounds(_ values: [Double]) -> ChartBounds? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    // Use 5th/95th percentile to detect outliers
    let p5 = sorted[max(0, Int(Double(sorted.count) * 0.05))]
    let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    let dataMin = sorted.first!
    let dataMax = sorted.last!
    // If the full range is within -1...1 (-100%...+100%), no clamping needed
    guard dataMin < -1.0 || dataMax > 1.0 else { return nil }
    // Clamp with 10% padding in the correct direction (toward more extreme, not toward zero)
    let clampMin = max(p5 - abs(p5) * 0.1, -1.0)
    let clampMax = min(p95 + abs(p95) * 0.1, 1.0)
    return ChartBounds(yMin: min(clampMin, -0.1), yMax: max(clampMax, 0.1))
}

struct PLChartMetadata: Equatable {
    let hasNegative: Bool
    let domain: ClosedRange<Double>

    init(points: [PLPoint], bounds: ChartBounds?) {
        self.hasNegative = points.contains { $0.realized < 0 || $0.liquid < 0 }
        let allValues = points.flatMap { [$0.realized, $0.liquid] }
        self.domain = chartYDomain(bounds, points: allValues)
    }
}

struct APYChartMetadata: Equatable {
    let hasNegative: Bool
    let effectiveBounds: ChartBounds?
    let domain: ClosedRange<Double>

    init(points: [APYPoint], bounds: ChartBounds?) {
        self.hasNegative = points.contains { $0.realizedAPY < 0 || $0.liquidAPY < 0 }
        let allValues = points.flatMap { [$0.realizedAPY, $0.liquidAPY] }
        let effective = bounds ?? apyAutoBounds(allValues)
        self.effectiveBounds = effective
        self.domain = chartYDomain(effective, points: allValues)
    }
}

// MARK: - Chart Views

struct ValueChartView: View {
    let entries: [FundEntry]
    let config: FundConfig
    let fundId: String
    let version: Int
    @State private var points: [ValuePoint]?

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard let points, !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let d = config.dollarDec
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Value \(formatCurrency(last.value, decimals: d)), Invested \(formatCurrency(last.invested, decimals: d)), Target \(formatCurrency(last.target, decimals: d))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Value & Allocation",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Value",
            yFormat: .currency(decimals: d),
            series: [
                AccessibleSeriesSpec(name: "Value", value: \.value),
                AccessibleSeriesSpec(name: "Invested", value: \.invested),
                AccessibleSeriesSpec(name: "Target", value: \.target),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "Value & Allocation") {
            if let last = points?.last {
                let d = config.dollarDec
                LegendLine(color: .mint, style: .solid, label: "Value \(formatCurrency(last.value, decimals: d))")
                LegendLine(color: .purple, style: .dotted, label: "Invested \(formatCurrency(last.invested, decimals: d))")
                LegendLine(color: .green, style: .dashed, label: "Target \(formatCurrency(last.target, decimals: d))")
            }
        } chart: {
            if let points {
                Chart {
                    ForEach(points) { pt in
                        let d = pt.dateValue
                        AreaMark(x: .value("Date", d), y: .value("Invested", pt.invested))
                            .foregroundStyle(
                                .linearGradient(
                                    colors: [Color.purple.opacity(0.2), Color.purple.opacity(0.0)],
                                    startPoint: .top, endPoint: .bottom
                                )
                            )
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("Value", pt.value))
                            .foregroundStyle(by: .value("Type", "Value"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Invested", pt.invested))
                            .foregroundStyle(by: .value("Type", "Invested"))
                            .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Target", pt.target))
                            .foregroundStyle(by: .value("Type", "Target"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                }
                .chartForegroundStyleScale(["Value": Color.mint, "Invested": Color.purple, "Target": Color.green])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .frame(height: Layout.chartFrameHeight)
                .accessibleChartInspection(title: "Value & Allocation", entries: points, descriptor: chartDescriptor) { pt in
                    let d = config.dollarDec
                    return [
                        ChartReadoutLine(label: "Value", value: formatCurrency(pt.value, decimals: d), color: .mint),
                        ChartReadoutLine(label: "Invested", value: formatCurrency(pt.invested, decimals: d), color: .purple),
                        ChartReadoutLine(label: "Target", value: formatCurrency(pt.target, decimals: d), color: .green),
                    ]
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .chartDataTask(fundId: fundId, version: version, points: $points) { [entries, config] in
            computeValuePoints(entries: entries, config: config)
        }
    }
}

struct PLChartView: View {
    let entries: [FundEntry]
    let config: FundConfig
    let fundId: String
    let version: Int
    @State private var points: [PLPoint]?
    @State private var metadata: PLChartMetadata?

    private var bounds: ChartBounds? { config.chart_bounds?["pnl"] }

    private var pointsBinding: Binding<[PLPoint]?> {
        Binding(
            get: { points },
            set: { newPoints in
                points = newPoints
                metadata = newPoints.map { PLChartMetadata(points: $0, bounds: bounds) }
            }
        )
    }

    private func makeChartDescriptor(points: [PLPoint], domain: ClosedRange<Double>) -> AccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let d = config.dollarDec
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Realized \(formatCurrency(last.realized, decimals: d)), Liquid \(formatCurrency(last.liquid, decimals: d))."
        return AccessibleChartDescriptor.timeSeries(
            title: "P&L Over Time",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "P&L",
            yFormat: .currency(decimals: d),
            yDomain: domain,
            series: [
                AccessibleSeriesSpec(name: "Realized", value: \.realized),
                AccessibleSeriesSpec(name: "Liquid", value: \.liquid),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "P&L Over Time") {
            if let last = points?.last {
                let d = config.dollarDec
                LegendLine(color: .mint, style: .solid, label: "R: \(formatCurrency(last.realized, decimals: d))")
                LegendLine(color: .blue, style: .dashed, label: "L: \(formatCurrency(last.liquid, decimals: d))")
            }
            ChartBoundsButton(fundId: fundId, boundsKey: "pnl", isPercent: false, bounds: bounds)
        } chart: {
            if let points, let metadata {
                let domain = metadata.domain
                let descriptor = makeChartDescriptor(points: points, domain: domain)
                Chart {
                    ForEach(points) { pt in
                        let d = pt.dateValue
                        AreaMark(
                            x: .value("Date", d),
                            yStart: .value("Baseline", domain.clamping(0)),
                            yEnd: .value("Liquid", domain.clamping(pt.liquid))
                        )
                            .foregroundStyle(Color.blue.opacity(0.1))
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("Realized", domain.clamping(pt.realized)))
                            .foregroundStyle(by: .value("Type", "Realized"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Liquid", domain.clamping(pt.liquid)))
                            .foregroundStyle(by: .value("Type", "Liquid"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if metadata.hasNegative { emZeroLine() }
                }
                .chartForegroundStyleScale(["Realized": Color.mint, "Liquid": Color.blue])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emCurrencyAxis() }
                .chartYScale(domain: domain)
                .chartPlotStyle { $0.clipped() }
                .chartLegend(.hidden)
                .frame(height: Layout.chartFrameHeight)
                .accessibleChartInspection(title: "P&L Over Time", entries: points, descriptor: descriptor) { pt in
                    let d = config.dollarDec
                    return [
                        ChartReadoutLine(label: "Realized", value: formatCurrency(pt.realized, decimals: d), color: .mint),
                        ChartReadoutLine(label: "Liquid", value: formatCurrency(pt.liquid, decimals: d), color: .blue),
                    ]
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .chartDataTask(fundId: fundId, version: version, points: pointsBinding, priority: .userInitiated) { [entries, config] in
            computePLPoints(entries: entries, config: config)
        }
        .onChange(of: bounds) { _, newBounds in
            metadata = points.map { PLChartMetadata(points: $0, bounds: newBounds) }
        }
    }
}

struct APYChartView: View {
    let entries: [FundEntry]
    let config: FundConfig
    let fundId: String
    let version: Int
    @State private var points: [APYPoint]?
    @State private var metadata: APYChartMetadata?

    private var bounds: ChartBounds? { config.chart_bounds?["apy"] }

    private var pointsBinding: Binding<[APYPoint]?> {
        Binding(
            get: { points },
            set: { newPoints in
                points = newPoints
                metadata = newPoints.map { APYChartMetadata(points: $0, bounds: bounds) }
            }
        )
    }

    private func makeChartDescriptor(points: [APYPoint], domain: ClosedRange<Double>) -> AccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Realized APY \(formatPercent(last.realizedAPY)), Liquid APY \(formatPercent(last.liquidAPY))."
        return AccessibleChartDescriptor.timeSeries(
            title: "APY Over Time",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "APY",
            yFormat: .percent,
            yDomain: domain,
            series: [
                AccessibleSeriesSpec(name: "Realized APY", value: \.realizedAPY),
                AccessibleSeriesSpec(name: "Liquid APY", value: \.liquidAPY),
            ]
        )
    }

    var body: some View {
        EMChartCard(title: "APY Over Time") {
            if let last = points?.last {
                LegendLine(color: .mint, style: .solid, label: "R: \(formatPercent(last.realizedAPY))")
                LegendLine(color: .blue, style: .dashed, label: "L: \(formatPercent(last.liquidAPY))")
            }
            ChartBoundsButton(fundId: fundId, boundsKey: "apy", isPercent: true, bounds: bounds)
        } chart: {
            if let points, let metadata {
                let domain = metadata.domain
                let descriptor = makeChartDescriptor(points: points, domain: domain)
                Chart {
                    ForEach(points) { pt in
                        let d = pt.dateValue
                        // Clamp into the domain: early-life APYs can annualize to
                        // absurd values; saturate at the edge (tooltip shows truth).
                        let rAPY = domain.clamping(pt.realizedAPY)
                        let lAPY = domain.clamping(pt.liquidAPY)
                        AreaMark(x: .value("Date", d), y: .value("L.APY", lAPY))
                            .foregroundStyle(Color.blue.opacity(0.1))
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("R.APY", rAPY))
                            .foregroundStyle(by: .value("Type", "Realized"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("L.APY", lAPY))
                            .foregroundStyle(by: .value("Type", "Liquid"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if metadata.hasNegative { emZeroLine() }
                }
                .chartForegroundStyleScale(["Realized": Color.mint, "Liquid": Color.blue])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emPercentAxis() }
                .chartYScale(domain: domain)
                .chartPlotStyle { $0.clipped() }
                .chartLegend(.hidden)
                .frame(height: Layout.chartFrameHeight)
                .accessibleChartInspection(title: "APY Over Time", entries: points, descriptor: descriptor) { pt in
                    [
                        ChartReadoutLine(label: "Realized", value: formatPercent(pt.realizedAPY), color: .mint),
                        ChartReadoutLine(label: "Liquid", value: formatPercent(pt.liquidAPY), color: .blue),
                    ]
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .chartDataTask(fundId: fundId, version: version, points: pointsBinding) { [entries, config] in
            computeAPYPoints(entries: entries, config: config)
        }
        .onChange(of: bounds) { _, newBounds in
            metadata = points.map { APYChartMetadata(points: $0, bounds: newBounds) }
        }
    }
}

struct CapturedProfitChartView: View {
    let entries: [FundEntry]
    let config: FundConfig
    let fundId: String
    let version: Int
    @State private var points: [ProfitPoint]?

    private func makeChartDescriptor(
        points: [ProfitPoint],
        hasExtracted: Bool,
        hasDividends: Bool,
        hasInterest: Bool
    ) -> AccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let dd = config.dollarDec
        var parts = ["Total \(formatCurrency(last.total, decimals: dd))"]
        var specs: [AccessibleSeriesSpec<ProfitPoint>] = [
            AccessibleSeriesSpec(name: "Total", value: \.total)
        ]
        if hasExtracted {
            parts.append("Extracted \(formatCurrency(last.cumExtracted, decimals: dd))")
            specs.append(AccessibleSeriesSpec(name: "Extracted", value: \.cumExtracted))
        }
        if hasDividends {
            parts.append("Dividends \(formatCurrency(last.cumDividend, decimals: dd))")
            specs.append(AccessibleSeriesSpec(name: "Dividends", value: \.cumDividend))
        }
        if hasInterest {
            parts.append("Interest \(formatCurrency(last.cumInterest, decimals: dd))")
            specs.append(AccessibleSeriesSpec(name: "Interest", value: \.cumInterest))
        }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest \(parts.joined(separator: ", "))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Captured Profit",
            summary: summary,
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Captured Profit",
            yFormat: .currency(decimals: dd),
            series: specs
        )
    }

    var body: some View {
        let pts = points ?? []
        let last = pts.last
        let hasExtracted = (last?.cumExtracted ?? 0) > 0
        let hasDividends = (last?.cumDividend ?? 0) > 0
        let hasInterest = (last?.cumInterest ?? 0) > 0
        let descriptor = points.flatMap {
            makeChartDescriptor(points: $0, hasExtracted: hasExtracted, hasDividends: hasDividends, hasInterest: hasInterest)
        }

        EMChartCard(title: "Captured Profit") {
            if let last {
                let dd = config.dollarDec
                if hasExtracted {
                    LegendLine(color: .mint, style: .solid, label: "Extracted \(formatCurrency(last.cumExtracted, decimals: dd))")
                }
                if hasDividends {
                    LegendLine(color: .green, style: .dashed, label: "Div: \(formatCurrency(last.cumDividend, decimals: dd))")
                }
                if hasInterest {
                    LegendLine(color: .yellow, style: .dotted, label: "Int: \(formatCurrency(last.cumInterest, decimals: dd))")
                }
            }
        } chart: {
            if let points {
                Chart(points) { pt in
                    let d = pt.dateValue
                    AreaMark(x: .value("Date", d), y: .value("Total", pt.total))
                        .foregroundStyle(Color.mint.opacity(0.15))
                        .interpolationMethod(.linear)
                    if hasExtracted {
                        LineMark(x: .value("Date", d), y: .value("Extracted", pt.cumExtracted))
                            .foregroundStyle(by: .value("Type", "Extracted"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if hasDividends {
                        LineMark(x: .value("Date", d), y: .value("Dividends", pt.cumDividend))
                            .foregroundStyle(by: .value("Type", "Dividends"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if hasInterest {
                        LineMark(x: .value("Date", d), y: .value("Interest", pt.cumInterest))
                            .foregroundStyle(by: .value("Type", "Interest"))
                            .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                }
                .chartForegroundStyleScale(["Extracted": Color.mint, "Dividends": Color.green, "Interest": Color.yellow])
                .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .frame(height: Layout.chartFrameHeight)
                .accessibleChartInspection(title: "Captured Profit", entries: points, descriptor: descriptor) { pt in
                    let dd = config.dollarDec
                    var lines: [ChartReadoutLine] = []
                    if hasExtracted { lines.append(ChartReadoutLine(label: "Extracted", value: formatCurrency(pt.cumExtracted, decimals: dd), color: .mint)) }
                    if hasDividends { lines.append(ChartReadoutLine(label: "Dividends", value: formatCurrency(pt.cumDividend, decimals: dd), color: .green)) }
                    if hasInterest { lines.append(ChartReadoutLine(label: "Interest", value: formatCurrency(pt.cumInterest, decimals: dd), color: .yellow)) }
                    return lines
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .chartDataTask(fundId: fundId, version: version, points: $points) { [entries, config] in
            computeProfitPoints(entries: entries, config: config)
        }
    }
}

// MARK: - Chart Axis Builders
// Date formatters (isoDateFormatter, shortDateFormatter) and format helpers
// (formatDateLabel, formatTooltipDate) are in Converters.swift

/// Date axis with span-aware labels: histories under ~6 months label ticks by day
/// ("May 18") so short ranges don't repeat the same month label on every tick;
/// longer (or unknown) spans keep month labels ("May '26").
func emDateAxisTemporal(spanDays: Int? = nil) -> some AxisContent {
    let formatter = (spanDays ?? Int.max) <= 180 ? monthDayFormatter : shortDateFormatter
    return AxisMarks(values: .automatic(desiredCount: 4)) { value in
        AxisValueLabel {
            if let date = value.as(Date.self) {
                Text(formatter.string(from: date))
                    .font(.caption2).foregroundColor(.textMuted)
            }
        }
    }
}

/// Days between the first and last point of a chart series — feeds the span-aware
/// date axis. Nil (month labels) when there are fewer than two points.
func chartSpanDays<T: DateIdentifiable>(_ points: [T]) -> Int? {
    guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
    return daysBetween(first.date, last.date)
}

@AxisContentBuilder
func emCurrencyAxis() -> some AxisContent {
    AxisMarks(position: .leading) { value in
        AxisValueLabel {
            if let v = value.as(Double.self) {
                Text(formatCurrencyCompact(v))
                    .font(.caption2).foregroundColor(.textMuted)
            }
        }
    }
}

@AxisContentBuilder
func emPercentAxis() -> some AxisContent {
    AxisMarks(position: .leading) { value in
        AxisValueLabel {
            if let v = value.as(Double.self) {
                Text(formatPercentCompact(v))
                    .font(.caption2).foregroundColor(.textMuted)
            }
        }
    }
}

/// Trailing leverage axis ("3.0x") drawn in green with cleared grid lines, for the
/// overlaid leverage scale in the Capital & Leverage chart.
@AxisContentBuilder
func emLeverageAxis() -> some AxisContent {
    AxisMarks(position: .trailing) { value in
        AxisGridLine().foregroundStyle(.clear)
        AxisValueLabel {
            if let v = value.as(Double.self) {
                Text("\(v, specifier: "%.1f")x")
                    .font(.caption2)
                    .foregroundColor(.green)
            }
        }
    }
}

// MARK: - Zero Reference Line

@ChartContentBuilder
func emZeroLine() -> some ChartContent {
    RuleMark(y: .value("Zero", 0))
        .foregroundStyle(Color.textMuted.opacity(0.4))
        .lineStyle(StrokeStyle(dash: [4, 4]))
}

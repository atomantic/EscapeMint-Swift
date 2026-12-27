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
            .scaledChartHeight(Layout.chartFrameHeight)
    }
}

/// Empty-state placeholder sized to the standard chart frame.
struct EMChartEmptyState: View {
    var message: String = "No chart data yet"

    var body: some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.textMuted)
            .frame(maxWidth: .infinity)
            .scaledChartHeight(Layout.chartFrameHeight)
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
                    ChartCache.shared.cacheChartPoints(computed, fundId: fundId, version: version)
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
                .font(.caption2).fontWeight(.medium).foregroundStyle(.textPrimary)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 3) {
                    Circle().fill(line.color).frame(width: 5, height: 5)
                    Text("\(line.label):")
                        .font(.caption2).foregroundStyle(.textMuted)
                    Text(line.value)
                        .font(.caption2).fontWeight(.medium).foregroundStyle(line.color)
                }
            }
        }
        .padding(6)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.textMuted.opacity(0.3), lineWidth: 1) }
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
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: ChartTooltipSizeKey.self, value: proxy.size)
                }
            }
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

struct DualSeriesChartMetadata: Equatable {
    let hasNegative: Bool
    let effectiveBounds: ChartBounds?
    let domain: ClosedRange<Double>

    init(values: [Double], bounds: ChartBounds?, isPercent: Bool) {
        self.hasNegative = values.contains { $0 < 0 }
        let effective = bounds ?? (isPercent ? apyAutoBounds(values) : nil)
        self.effectiveBounds = effective
        self.domain = chartYDomain(effective, points: values)
    }

    init<Point>(
        points: [Point],
        bounds: ChartBounds?,
        isPercent: Bool,
        primary: (Point) -> Double,
        secondary: (Point) -> Double
    ) {
        let allValues = points.flatMap { [primary($0), secondary($0)] }
        self.init(values: allValues, bounds: bounds, isPercent: isPercent)
    }
}

struct PLChartMetadata: Equatable {
    let hasNegative: Bool
    let domain: ClosedRange<Double>

    init(points: [PLPoint], bounds: ChartBounds?) {
        let meta = DualSeriesChartMetadata(
            points: points,
            bounds: bounds,
            isPercent: false,
            primary: \.realized,
            secondary: \.liquid
        )
        self.hasNegative = meta.hasNegative
        self.domain = meta.domain
    }
}

struct APYChartMetadata: Equatable {
    let hasNegative: Bool
    let effectiveBounds: ChartBounds?
    let domain: ClosedRange<Double>

    init(points: [APYPoint], bounds: ChartBounds?) {
        let meta = DualSeriesChartMetadata(
            points: points,
            bounds: bounds,
            isPercent: true,
            primary: \.realizedAPY,
            secondary: \.liquidAPY
        )
        self.hasNegative = meta.hasNegative
        self.effectiveBounds = meta.effectiveBounds
        self.domain = meta.domain
    }
}

// MARK: - Chart Views

struct ValueChartView: View {
    let entries: [FundEntry]
    let config: FundConfig
    let fundId: String
    let version: Int
    @State private var points: [ValuePoint]?

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard let points, !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let d = config.dollarDec
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Value \(formatCurrency(last.value, decimals: d)), Invested \(formatCurrency(last.invested, decimals: d)), Target \(formatCurrency(last.target, decimals: d))."
        let contentFingerprint = AccessibleChartContentFingerprint.timeSeries(
            points: points,
            date: \.dateValue,
            seriesNames: ["Value", "Invested", "Target"]
        ) { pt, hasher in
            hasher.combine(pt.value)
            hasher.combine(pt.invested)
            hasher.combine(pt.target)
        }
        let key = AccessibleChartDescriptorKey(
            title: "Value & Allocation",
            summary: summary,
            pointCount: points.count,
            firstDate: first.dateValue,
            lastDate: last.dateValue,
            seriesCount: 3,
            mode: "d=\(d)",
            contentFingerprint: contentFingerprint
        )
        return LazyAccessibleChartDescriptor(key: key) {
            AccessibleChartDescriptor.timeSeries(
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
                if !points.isEmpty {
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
                    .scaledChartHeight(Layout.chartFrameHeight)
                    .accessibleChartInspection(title: "Value & Allocation", entries: points, lazyDescriptor: chartDescriptor) { pt in
                        let d = config.dollarDec
                        return [
                            ChartReadoutLine(label: "Value", value: formatCurrency(pt.value, decimals: d), color: .mint),
                            ChartReadoutLine(label: "Invested", value: formatCurrency(pt.invested, decimals: d), color: .purple),
                            ChartReadoutLine(label: "Target", value: formatCurrency(pt.target, decimals: d), color: .green),
                        ]
                    }
                } else {
                    EMChartEmptyState()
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

struct DualSeriesSpec<Point: Sendable> {
    let label: String
    let color: Color
    let style: ChartSeriesStyle
    let value: @Sendable (Point) -> Double
}

enum DualSeriesAreaMode {
    case none
    case secondary
    case secondaryBaseline
}

/// Shared dual-series chart card used by both spot (`PLChartView`, `APYChartView`)
/// and derivatives (`DerivativesPLChart`, `DerivativesAPYChart`) charts.
/// Applies `apyAutoBounds` when `isPercent` is true, clamps every plotted point to
/// `domain`, displays latest formatted values in the legend, and shows consistent
/// loading/empty states.
struct DualSeriesChartCard<Point: DateIdentifiable & Sendable & Equatable>: View {
    let title: String
    let yAxisTitle: String
    let boundsKey: String
    let isPercent: Bool
    let yFormat: AccessibleChartValueFormat
    let seriesSuffix: String
    let areaMode: DualSeriesAreaMode
    let fundId: String
    let bounds: ChartBounds?
    let points: [Point]?
    let primary: DualSeriesSpec<Point>
    let secondary: DualSeriesSpec<Point>
    let formatValue: @Sendable (Double) -> String

    @State private var cachedMeta: DualSeriesChartMetadata?

    private func computeMetadata(for pts: [Point]?, bounds: ChartBounds?) -> DualSeriesChartMetadata? {
        guard let pts, !pts.isEmpty else { return nil }
        return DualSeriesChartMetadata(
            points: pts,
            bounds: bounds,
            isPercent: isPercent,
            primary: primary.value,
            secondary: secondary.value
        )
    }

    private func makeChartDescriptor(points: [Point], domain: ClosedRange<Double>) -> LazyAccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let chartTitle = title
        let axisTitle = yAxisTitle
        let format = yFormat
        let suffix = seriesSuffix
        let primaryLabel = primary.label
        let secondaryLabel = secondary.label
        let primaryFn = primary.value
        let secondaryFn = secondary.value
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest \(primaryLabel)\(suffix) \(formatValue(primaryFn(last))), \(secondaryLabel)\(suffix) \(formatValue(secondaryFn(last)))."
        let contentFingerprint = AccessibleChartContentFingerprint.timeSeries(
            points: points,
            date: \.dateValue,
            seriesNames: ["\(primaryLabel)\(suffix)", "\(secondaryLabel)\(suffix)"]
        ) { pt, hasher in
            hasher.combine(primaryFn(pt))
            hasher.combine(secondaryFn(pt))
        }
        let key = AccessibleChartDescriptorKey(
            title: chartTitle,
            summary: summary,
            pointCount: points.count,
            firstDate: first.dateValue,
            lastDate: last.dateValue,
            seriesCount: 2,
            yDomain: domain,
            bounds: bounds,
            contentFingerprint: contentFingerprint
        )
        return LazyAccessibleChartDescriptor(key: key) {
            AccessibleChartDescriptor.timeSeries(
                title: chartTitle,
                summary: summary,
                points: points,
                date: \.dateValue,
                dateLabel: { formatTooltipDate($0.date) },
                yAxisTitle: axisTitle,
                yFormat: format,
                yDomain: domain,
                series: [
                    AccessibleSeriesSpec(name: "\(primaryLabel)\(suffix)", value: primaryFn),
                    AccessibleSeriesSpec(name: "\(secondaryLabel)\(suffix)", value: secondaryFn),
                ]
            )
        }
    }

    var body: some View {
        EMChartCard(title: title) {
            if let last = points?.last {
                LegendLine(color: primary.color, style: primary.style, label: "\(primary.label) \(formatValue(primary.value(last)))")
                LegendLine(color: secondary.color, style: secondary.style, label: "\(secondary.label) \(formatValue(secondary.value(last)))")
            }
            if !fundId.isEmpty {
                ChartBoundsButton(fundId: fundId, boundsKey: boundsKey, isPercent: isPercent, bounds: bounds)
            }
        } chart: {
            if let points {
                if !points.isEmpty {
                    let meta = cachedMeta ?? DualSeriesChartMetadata(
                        points: points,
                        bounds: bounds,
                        isPercent: isPercent,
                        primary: primary.value,
                        secondary: secondary.value
                    )
                    let domain = meta.domain
                    let descriptor = makeChartDescriptor(points: points, domain: domain)
                    Chart {
                        ForEach(points) { pt in
                            let d = pt.dateValue
                            let pVal = domain.clamping(primary.value(pt))
                            let sVal = domain.clamping(secondary.value(pt))
                            if areaMode == .secondary {
                                AreaMark(x: .value("Date", d), y: .value(secondary.label, sVal))
                                    .foregroundStyle(secondary.color.opacity(0.1))
                                    .interpolationMethod(.linear)
                            } else if areaMode == .secondaryBaseline {
                                AreaMark(
                                    x: .value("Date", d),
                                    yStart: .value("Baseline", domain.clamping(0)),
                                    yEnd: .value(secondary.label, sVal)
                                )
                                    .foregroundStyle(secondary.color.opacity(0.1))
                                    .interpolationMethod(.linear)
                            }
                            LineMark(x: .value("Date", d), y: .value(primary.label, pVal))
                                .foregroundStyle(by: .value("Type", primary.label))
                                .lineStyle(primary.style.strokeStyle)
                                .interpolationMethod(.monotone)
                            LineMark(x: .value("Date", d), y: .value(secondary.label, sVal))
                                .foregroundStyle(by: .value("Type", secondary.label))
                                .lineStyle(secondary.style.strokeStyle)
                                .interpolationMethod(.monotone)
                        }
                        if meta.hasNegative { emZeroLine() }
                    }
                    .chartForegroundStyleScale([primary.label: primary.color, secondary.label: secondary.color])
                    .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                    .chartYAxis { if isPercent { emPercentAxis() } else { emCurrencyAxis() } }
                    .chartYScale(domain: domain)
                    .chartPlotStyle { $0.clipped() }
                    .chartLegend(.hidden)
                    .scaledChartHeight(Layout.chartFrameHeight)
                    .accessibleChartInspection(title: title, entries: points, lazyDescriptor: descriptor) { pt in
                        [
                            ChartReadoutLine(label: primary.label, value: formatValue(primary.value(pt)), color: primary.color),
                            ChartReadoutLine(label: secondary.label, value: formatValue(secondary.value(pt)), color: secondary.color),
                        ]
                    }
                } else {
                    EMChartEmptyState()
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .onChange(of: points, initial: true) { _, newPoints in
            cachedMeta = computeMetadata(for: newPoints, bounds: bounds)
        }
        .onChange(of: bounds) { _, newBounds in
            cachedMeta = computeMetadata(for: points, bounds: newBounds)
        }
    }
}

private struct FundDualSeriesChart<Point: DateIdentifiable & Sendable & Equatable>: View {
    let title: String
    let yAxisTitle: String
    let boundsKey: String
    let isPercent: Bool
    let yFormat: AccessibleChartValueFormat
    let seriesSuffix: String
    let areaMode: DualSeriesAreaMode
    let fundId: String
    let version: Int
    let bounds: ChartBounds?
    let priority: TaskPriority
    let compute: @Sendable () -> [Point]
    let realized: @Sendable (Point) -> Double
    let liquid: @Sendable (Point) -> Double
    let formatValue: @Sendable (Double) -> String

    @State private var points: [Point]?

    var body: some View {
        DualSeriesChartCard(
            title: title,
            yAxisTitle: yAxisTitle,
            boundsKey: boundsKey,
            isPercent: isPercent,
            yFormat: yFormat,
            seriesSuffix: seriesSuffix,
            areaMode: areaMode,
            fundId: fundId,
            bounds: bounds,
            points: points,
            primary: DualSeriesSpec(label: "Realized", color: .mint, style: .solid, value: realized),
            secondary: DualSeriesSpec(label: "Liquid", color: .blue, style: .dashed, value: liquid),
            formatValue: formatValue
        )
        .chartDataTask(fundId: fundId, version: version, points: $points, priority: priority, compute: compute)
    }
}

struct PLChartView: View {
    let entries: [FundEntry]
    let config: FundConfig
    let fundId: String
    let version: Int

    var body: some View {
        let d = config.dollarDec
        FundDualSeriesChart(
            title: "P&L Over Time",
            yAxisTitle: "P&L",
            boundsKey: "pnl",
            isPercent: false,
            yFormat: .currency(decimals: d),
            seriesSuffix: "",
            areaMode: .secondaryBaseline,
            fundId: fundId,
            version: version,
            bounds: config.chart_bounds?["pnl"],
            priority: .userInitiated,
            compute: { [entries, config] in computePLPoints(entries: entries, config: config) },
            realized: \.realized,
            liquid: \.liquid,
            formatValue: { formatCurrency($0, decimals: d) }
        )
    }
}

struct APYChartView: View {
    let entries: [FundEntry]
    let config: FundConfig
    let fundId: String
    let version: Int

    var body: some View {
        FundDualSeriesChart(
            title: "APY Over Time",
            yAxisTitle: "APY",
            boundsKey: "apy",
            isPercent: true,
            yFormat: .percent,
            seriesSuffix: " APY",
            areaMode: .secondary,
            fundId: fundId,
            version: version,
            bounds: config.chart_bounds?["apy"],
            priority: .utility,
            compute: { [entries, config] in computeAPYPoints(entries: entries, config: config) },
            realized: \.realizedAPY,
            liquid: \.liquidAPY,
            formatValue: { formatPercent($0) }
        )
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
    ) -> LazyAccessibleChartDescriptor? {
        guard !points.isEmpty, let first = points.first, let last = points.last else { return nil }
        let dd = config.dollarDec
        var parts = ["Total \(formatCurrency(last.total, decimals: dd))"]
        var seriesCount = 1
        if hasExtracted {
            parts.append("Extracted \(formatCurrency(last.cumExtracted, decimals: dd))")
            seriesCount += 1
        }
        if hasDividends {
            parts.append("Dividends \(formatCurrency(last.cumDividend, decimals: dd))")
            seriesCount += 1
        }
        if hasInterest {
            parts.append("Interest \(formatCurrency(last.cumInterest, decimals: dd))")
            seriesCount += 1
        }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest \(parts.joined(separator: ", "))."
        var seriesNames = ["Total"]
        if hasExtracted {
            seriesNames.append("Extracted")
        }
        if hasDividends {
            seriesNames.append("Dividends")
        }
        if hasInterest {
            seriesNames.append("Interest")
        }
        let contentFingerprint = AccessibleChartContentFingerprint.timeSeries(
            points: points,
            date: \.dateValue,
            seriesNames: seriesNames
        ) { pt, hasher in
            hasher.combine(pt.total)
            if hasExtracted { hasher.combine(pt.cumExtracted) }
            if hasDividends { hasher.combine(pt.cumDividend) }
            if hasInterest { hasher.combine(pt.cumInterest) }
        }
        let key = AccessibleChartDescriptorKey(
            title: "Captured Profit",
            summary: summary,
            pointCount: points.count,
            firstDate: first.dateValue,
            lastDate: last.dateValue,
            seriesCount: seriesCount,
            mode: "\(hasExtracted)-\(hasDividends)-\(hasInterest)-d\(dd)",
            contentFingerprint: contentFingerprint
        )
        return LazyAccessibleChartDescriptor(key: key) {
            var specs: [AccessibleSeriesSpec<ProfitPoint>] = [
                AccessibleSeriesSpec(name: "Total", value: \.total)
            ]
            if hasExtracted {
                specs.append(AccessibleSeriesSpec(name: "Extracted", value: \.cumExtracted))
            }
            if hasDividends {
                specs.append(AccessibleSeriesSpec(name: "Dividends", value: \.cumDividend))
            }
            if hasInterest {
                specs.append(AccessibleSeriesSpec(name: "Interest", value: \.cumInterest))
            }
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
                    LegendLine(color: .chartGreen, style: .dashed, label: "Div: \(formatCurrency(last.cumDividend, decimals: dd))")
                }
                if hasInterest {
                    LegendLine(color: .chartAmber, style: .dotted, label: "Int: \(formatCurrency(last.cumInterest, decimals: dd))")
                }
            }
        } chart: {
            if let points {
                if !points.isEmpty {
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
                    .chartForegroundStyleScale(["Extracted": Color.mint, "Dividends": Color.chartGreen, "Interest": Color.chartAmber])
                    .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                    .chartYAxis { emCurrencyAxis() }
                    .chartLegend(.hidden)
                    .scaledChartHeight(Layout.chartFrameHeight)
                    .accessibleChartInspection(title: "Captured Profit", entries: points, lazyDescriptor: descriptor) { pt in
                        let dd = config.dollarDec
                        var lines: [ChartReadoutLine] = []
                        if hasExtracted { lines.append(ChartReadoutLine(label: "Extracted", value: formatCurrency(pt.cumExtracted, decimals: dd), color: .mint, style: .solid)) }
                        if hasDividends { lines.append(ChartReadoutLine(label: "Dividends", value: formatCurrency(pt.cumDividend, decimals: dd), color: .chartGreen, style: .dashed)) }
                        if hasInterest { lines.append(ChartReadoutLine(label: "Interest", value: formatCurrency(pt.cumInterest, decimals: dd), color: .chartAmber, style: .dotted)) }
                        return lines
                    }
                } else {
                    EMChartEmptyState()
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
// (formatTooltipDate) are in Converters.swift

/// Date axis with span-aware labels: histories under ~6 months label ticks by day
/// ("May 18") so short ranges don't repeat the same month label on every tick;
/// longer (or unknown) spans keep month labels ("May '26").
func emDateAxisTemporal(spanDays: Int? = nil) -> some AxisContent {
    let formatter = (spanDays ?? Int.max) <= 180 ? monthDayFormatter : shortDateFormatter
    return AxisMarks(values: .automatic(desiredCount: 4)) { value in
        AxisValueLabel {
            if let date = value.as(Date.self) {
                Text(formatter.string(from: date))
                    .font(.caption2).foregroundStyle(.textMuted)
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
                    .font(.caption2).foregroundStyle(.textMuted)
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
                    .font(.caption2).foregroundStyle(.textMuted)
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
                    .foregroundStyle(.chartGreen)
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

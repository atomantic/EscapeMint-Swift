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

// MARK: - Versioned Chart Series

/// Pairs computed chart points with the exact version token they were computed for
/// so descriptors never bind a newer parent `fundId#version` to stale point arrays.
struct VersionedChartSeries<Point: Sendable>: Sendable {
    let points: [Point]
    let dataVersion: String
}

extension VersionedChartSeries: Equatable where Point: Equatable {}

// MARK: - APY Auto-Range & Chart Metadata

/// Auto-clamp APY charts when outliers would make the chart unreadable.
/// If most values fit within -100%...+100% but outliers push beyond, clamp to that range.
func apyAutoBounds(_ values: [Double]) -> ChartBounds? {
    let finite = values.filter(\.isFinite)
    guard !finite.isEmpty else { return nil }
    let sorted = finite.sorted()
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
        self.hasNegative = values.contains { $0.isFinite && $0 < 0 }
        let effective = bounds ?? (isPercent ? apyAutoBounds(values) : nil)
        self.effectiveBounds = effective
        self.domain = chartYDomain(effective, points: values)
    }

    init<Point>(
        points: [Point],
        bounds: ChartBounds?,
        isPercent: Bool,
        primary: (Point) -> Double,
        secondary: ((Point) -> Double)? = nil
    ) {
        let allValues = if let secondary {
            points.flatMap { [primary($0), secondary($0)] }
        } else {
            points.map(primary)
        }
        self.init(values: allValues, bounds: bounds, isPercent: isPercent)
    }
}

// MARK: - Chart Views

/// Compares optional chart point arrays in O(1) when a non-nil `dataVersion` is present,
/// distinguishing `nil` (loading) from `[]` (empty). Falls back to element-wise equality
/// only when both sides have `dataVersion == nil`.
func versionedPointsEqual<Point: Equatable>(
    lhsVersion: String?,
    lhsPoints: [Point]?,
    rhsVersion: String?,
    rhsPoints: [Point]?
) -> Bool {
    guard lhsVersion == rhsVersion, lhsPoints?.count == rhsPoints?.count else {
        return false
    }
    if lhsVersion == nil {
        return lhsPoints == rhsPoints
    }
    return true
}

/// Compares non-optional chart point arrays in O(1) when a non-nil `dataVersion` is present.
/// Falls back to element-wise equality only when both sides have `dataVersion == nil`.
func versionedPointsEqual<Point: Equatable>(
    lhsVersion: String?,
    lhsPoints: [Point],
    rhsVersion: String?,
    rhsPoints: [Point]
) -> Bool {
    guard lhsVersion == rhsVersion, lhsPoints.count == rhsPoints.count else {
        return false
    }
    if lhsVersion == nil {
        return lhsPoints == rhsPoints
    }
    return true
}

struct ValueChartView: View, Equatable {
    let points: [ValuePoint]?
    var dollarDecimals: Int = 2
    var showTarget: Bool = true
    var dataVersion: String? = nil

    nonisolated static func == (lhs: ValueChartView, rhs: ValueChartView) -> Bool {
        lhs.dollarDecimals == rhs.dollarDecimals
            && lhs.showTarget == rhs.showTarget
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    nonisolated static func readoutLines(
        for point: ValuePoint,
        dollarDecimals: Int,
        showTarget: Bool = true
    ) -> [ChartReadoutLine] {
        var lines = [
            ChartReadoutLine(label: "Value", value: formatCurrency(point.value, decimals: dollarDecimals), color: .mint, style: .solid),
            ChartReadoutLine(label: "Invested", value: formatCurrency(point.invested, decimals: dollarDecimals), color: .chartPurple, style: .dotted),
        ]
        if showTarget {
            lines.append(
                ChartReadoutLine(label: "Target", value: formatCurrency(point.target, decimals: dollarDecimals), color: .chartGreen, style: .dashed)
            )
        }
        return lines
    }

    nonisolated static func makeChartDescriptor(
        points: [ValuePoint],
        dollarDecimals: Int,
        showTarget: Bool = true,
        dataVersion: String? = nil
    ) -> LazyAccessibleChartDescriptor? {
        guard let first = points.first, let last = points.last else { return nil }
        let d = dollarDecimals
        let firstDate = first.date
        let lastDate = last.date
        let lastValue = last.value
        let lastInvested = last.invested
        let lastTarget = last.target
        var series: [AccessibleSeriesSpec<ValuePoint>] = [
            AccessibleSeriesSpec(name: "Value", value: \.value),
            AccessibleSeriesSpec(name: "Invested", value: \.invested),
        ]
        if showTarget {
            series.append(AccessibleSeriesSpec(name: "Target", value: \.target))
        }
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Value & Allocation",
            summary: {
                if showTarget {
                    return "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest Value \(formatCurrency(lastValue, decimals: d)), Invested \(formatCurrency(lastInvested, decimals: d)), Target \(formatCurrency(lastTarget, decimals: d))."
                }
                return "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest Value \(formatCurrency(lastValue, decimals: d)), Invested \(formatCurrency(lastInvested, decimals: d))."
            },
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Value",
            yFormat: .currency(decimals: d),
            mode: "d=\(d),t=\(showTarget ? 1 : 0)",
            dataVersion: dataVersion,
            series: series
        )
    }

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard let points else { return nil }
        return Self.makeChartDescriptor(
            points: points,
            dollarDecimals: dollarDecimals,
            showTarget: showTarget,
            dataVersion: dataVersion
        )
    }

    var body: some View {
        EMChartCard(title: "Value & Allocation") {
            if let last = points?.last {
                let d = dollarDecimals
                LegendLine(color: .mint, style: .solid, label: "Value \(formatCurrency(last.value, decimals: d))")
                LegendLine(color: .chartPurple, style: .dotted, label: "Invested \(formatCurrency(last.invested, decimals: d))")
                if showTarget {
                    LegendLine(color: .chartGreen, style: .dashed, label: "Target \(formatCurrency(last.target, decimals: d))")
                }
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
                                        colors: [Color.chartPurple.opacity(0.2), Color.chartPurple.opacity(0.0)],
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
                            if showTarget {
                                LineMark(x: .value("Date", d), y: .value("Target", pt.target))
                                    .foregroundStyle(by: .value("Type", "Target"))
                                    .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                                    .interpolationMethod(.monotone)
                            }
                        }
                    }
                    .chartForegroundStyleScale(
                        showTarget
                            ? ["Value": Color.mint, "Invested": Color.chartPurple, "Target": Color.chartGreen]
                            : ["Value": Color.mint, "Invested": Color.chartPurple]
                    )
                    .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                    .chartYAxis { emCurrencyAxis() }
                    .chartLegend(.hidden)
                    .scaledChartHeight(Layout.chartFrameHeight)
                    .accessibleChartInspection(title: "Value & Allocation", entries: points, lazyDescriptor: chartDescriptor) { pt in
                        Self.readoutLines(for: pt, dollarDecimals: dollarDecimals, showTarget: showTarget)
                    }
                } else {
                    EMChartEmptyState()
                }
            } else {
                EMChartLoadingPlaceholder()
            }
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
/// Supports omitting `secondary` for single-series charts (such as Cash funds).
/// Applies `apyAutoBounds` when `isPercent` is true, clamps every plotted point to
/// `domain`, displays latest formatted values in the legend, and shows consistent
/// loading/empty states.
struct DualSeriesChartCard<Point: DateIdentifiable & Sendable & Equatable>: View, Equatable {
    let title: String
    let yAxisTitle: String
    let boundsKey: String
    let isPercent: Bool
    let yFormat: AccessibleChartValueFormat
    let seriesSuffix: String
    let areaMode: DualSeriesAreaMode
    let fundId: String
    var dataVersion: String? = nil
    let bounds: ChartBounds?
    let points: [Point]?
    let primary: DualSeriesSpec<Point>
    let secondary: DualSeriesSpec<Point>?
    let formatValue: @Sendable (Double) -> String

    @State private var cachedMeta: DualSeriesChartMetadata?

    private struct MetadataTrigger: Equatable {
        let dataVersion: String?
        let pointsCount: Int?
        let bounds: ChartBounds?
        let isPercent: Bool
        let hasSecondary: Bool
        let fallbackPoints: [Point]?

        init(
            dataVersion: String?,
            points: [Point]?,
            bounds: ChartBounds?,
            isPercent: Bool,
            hasSecondary: Bool
        ) {
            self.dataVersion = dataVersion
            self.pointsCount = points?.count
            self.bounds = bounds
            self.isPercent = isPercent
            self.hasSecondary = hasSecondary
            self.fallbackPoints = dataVersion == nil ? points : nil
        }

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.dataVersion == rhs.dataVersion,
                  lhs.pointsCount == rhs.pointsCount,
                  lhs.bounds == rhs.bounds,
                  lhs.isPercent == rhs.isPercent,
                  lhs.hasSecondary == rhs.hasSecondary else {
                return false
            }
            if lhs.dataVersion == nil {
                return lhs.fallbackPoints == rhs.fallbackPoints
            }
            return true
        }
    }

    private var metadataTrigger: MetadataTrigger {
        MetadataTrigger(
            dataVersion: dataVersion,
            points: points,
            bounds: bounds,
            isPercent: isPercent,
            hasSecondary: secondary != nil
        )
    }

    private nonisolated static func seriesDisplayEqual(
        _ lhs: DualSeriesSpec<Point>?,
        _ rhs: DualSeriesSpec<Point>?
    ) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (l?, r?):
            return l.label == r.label && l.color == r.color && l.style == r.style
        default:
            return false
        }
    }

    nonisolated static func == (lhs: DualSeriesChartCard<Point>, rhs: DualSeriesChartCard<Point>) -> Bool {
        lhs.title == rhs.title
            && lhs.yAxisTitle == rhs.yAxisTitle
            && lhs.boundsKey == rhs.boundsKey
            && lhs.isPercent == rhs.isPercent
            && lhs.yFormat == rhs.yFormat
            && lhs.seriesSuffix == rhs.seriesSuffix
            && lhs.areaMode == rhs.areaMode
            && lhs.fundId == rhs.fundId
            && lhs.bounds == rhs.bounds
            && Self.seriesDisplayEqual(lhs.primary, rhs.primary)
            && Self.seriesDisplayEqual(lhs.secondary, rhs.secondary)
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    private func computeMetadata(for pts: [Point]?, bounds: ChartBounds?) -> DualSeriesChartMetadata? {
        guard let pts, !pts.isEmpty else { return nil }
        return DualSeriesChartMetadata(
            points: pts,
            bounds: bounds,
            isPercent: isPercent,
            primary: primary.value,
            secondary: secondary?.value
        )
    }

    nonisolated static func readoutLines(
        for point: Point,
        primary: DualSeriesSpec<Point>,
        secondary: DualSeriesSpec<Point>?,
        formatValue: (Double) -> String
    ) -> [ChartReadoutLine] {
        var lines = [
            ChartReadoutLine(
                label: primary.label,
                value: formatValue(primary.value(point)),
                color: primary.color,
                style: primary.style
            ),
        ]
        if let secondary {
            lines.append(
                ChartReadoutLine(
                    label: secondary.label,
                    value: formatValue(secondary.value(point)),
                    color: secondary.color,
                    style: secondary.style
                )
            )
        }
        return lines
    }

    nonisolated static func makeChartDescriptor(
        title: String,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        seriesSuffix: String,
        bounds: ChartBounds?,
        points: [Point],
        domain: ClosedRange<Double>,
        primary: DualSeriesSpec<Point>,
        secondary: DualSeriesSpec<Point>?,
        formatValue: @escaping @Sendable (Double) -> String,
        dataVersion: String? = nil
    ) -> LazyAccessibleChartDescriptor? {
        guard let first = points.first, let last = points.last else { return nil }
        let firstDate = first.date
        let lastDate = last.date
        let primaryLabel = primary.label
        let lastPrimary = primary.value(last)
        let secondarySummary: (label: String, lastValue: Double)? = secondary.map { ($0.label, $0.value(last)) }
        var series: [AccessibleSeriesSpec<Point>] = [
            AccessibleSeriesSpec(name: "\(primaryLabel)\(seriesSuffix)", value: primary.value),
        ]
        if let secondary {
            series.append(AccessibleSeriesSpec(name: "\(secondary.label)\(seriesSuffix)", value: secondary.value))
        }
        return LazyAccessibleChartDescriptor.timeSeries(
            title: title,
            summary: {
                if let secondarySummary {
                    return "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest \(primaryLabel)\(seriesSuffix) \(formatValue(lastPrimary)), \(secondarySummary.label)\(seriesSuffix) \(formatValue(secondarySummary.lastValue))."
                }
                return "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest \(primaryLabel)\(seriesSuffix) \(formatValue(lastPrimary))."
            },
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: yAxisTitle,
            yFormat: yFormat,
            yDomain: domain,
            bounds: bounds,
            dataVersion: dataVersion,
            series: series
        )
    }

    private func makeChartDescriptor(points: [Point], domain: ClosedRange<Double>) -> LazyAccessibleChartDescriptor? {
        Self.makeChartDescriptor(
            title: title,
            yAxisTitle: yAxisTitle,
            yFormat: yFormat,
            seriesSuffix: seriesSuffix,
            bounds: bounds,
            points: points,
            domain: domain,
            primary: primary,
            secondary: secondary,
            formatValue: formatValue,
            dataVersion: dataVersion
        )
    }

    var body: some View {
        EMChartCard(title: title) {
            if let last = points?.last {
                LegendLine(color: primary.color, style: primary.style, label: "\(primary.label) \(formatValue(primary.value(last)))")
                if let secondary {
                    LegendLine(color: secondary.color, style: secondary.style, label: "\(secondary.label) \(formatValue(secondary.value(last)))")
                }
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
                        secondary: secondary?.value
                    )
                    let domain = meta.domain
                    let descriptor = makeChartDescriptor(points: points, domain: domain)
                    let foregroundScale: KeyValuePairs<String, Color> = if let secondary {
                        [primary.label: primary.color, secondary.label: secondary.color]
                    } else {
                        [primary.label: primary.color]
                    }
                    Chart {
                        ForEach(points) { pt in
                            let d = pt.dateValue
                            let rawPrimary = primary.value(pt)
                            if let secondary {
                                let rawSecondary = secondary.value(pt)
                                if rawSecondary.isFinite {
                                    let sVal = domain.clamping(rawSecondary)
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
                                    LineMark(x: .value("Date", d), y: .value(secondary.label, sVal))
                                        .foregroundStyle(by: .value("Type", secondary.label))
                                        .lineStyle(secondary.style.strokeStyle)
                                        .interpolationMethod(.monotone)
                                }
                            }
                            if rawPrimary.isFinite {
                                let pVal = domain.clamping(rawPrimary)
                                if secondary == nil {
                                    if areaMode == .secondary {
                                        AreaMark(x: .value("Date", d), y: .value(primary.label, pVal))
                                            .foregroundStyle(primary.color.opacity(0.1))
                                            .interpolationMethod(.linear)
                                    } else if areaMode == .secondaryBaseline {
                                        AreaMark(
                                            x: .value("Date", d),
                                            yStart: .value("Baseline", domain.clamping(0)),
                                            yEnd: .value(primary.label, pVal)
                                        )
                                            .foregroundStyle(primary.color.opacity(0.1))
                                            .interpolationMethod(.linear)
                                    }
                                }
                                LineMark(x: .value("Date", d), y: .value(primary.label, pVal))
                                    .foregroundStyle(by: .value("Type", primary.label))
                                    .lineStyle(primary.style.strokeStyle)
                                    .interpolationMethod(.monotone)
                            }
                        }
                        if meta.hasNegative { emZeroLine() }
                    }
                    .chartForegroundStyleScale(foregroundScale)
                    .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                    .chartYAxis { if isPercent { emPercentAxis() } else { emCurrencyAxis() } }
                    .chartYScale(domain: domain)
                    .chartPlotStyle { $0.clipped() }
                    .chartLegend(.hidden)
                    .scaledChartHeight(Layout.chartFrameHeight)
                    .accessibleChartInspection(title: title, entries: points, lazyDescriptor: descriptor) { pt in
                        Self.readoutLines(for: pt, primary: primary, secondary: secondary, formatValue: formatValue)
                    }
                } else {
                    EMChartEmptyState()
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .onChange(of: metadataTrigger, initial: true) { _, _ in
            cachedMeta = computeMetadata(for: points, bounds: bounds)
        }
    }
}

struct PLChartView: View, Equatable {
    let points: [PLPoint]?
    var fundId: String = ""
    var bounds: ChartBounds?
    var dollarDecimals: Int = 2
    var isCash: Bool = false
    var dataVersion: String? = nil

    nonisolated static func == (lhs: PLChartView, rhs: PLChartView) -> Bool {
        lhs.fundId == rhs.fundId
            && lhs.bounds == rhs.bounds
            && lhs.dollarDecimals == rhs.dollarDecimals
            && lhs.isCash == rhs.isCash
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    nonisolated static func primarySeries() -> DualSeriesSpec<PLPoint> {
        DualSeriesSpec(label: "Realized", color: .mint, style: .solid, value: \.realized)
    }

    nonisolated static func secondarySeries(isCash: Bool) -> DualSeriesSpec<PLPoint>? {
        isCash ? nil : DualSeriesSpec(label: "Liquid", color: .chartBlue, style: .dashed, value: \.liquid)
    }

    nonisolated static func makeChartDescriptor(
        points: [PLPoint],
        dollarDecimals: Int = 2,
        bounds: ChartBounds? = nil,
        isCash: Bool = false,
        dataVersion: String? = nil
    ) -> LazyAccessibleChartDescriptor? {
        let primary = primarySeries()
        let secondary = secondarySeries(isCash: isCash)
        let meta = DualSeriesChartMetadata(
            points: points,
            bounds: bounds,
            isPercent: false,
            primary: primary.value,
            secondary: secondary?.value
        )
        return DualSeriesChartCard<PLPoint>.makeChartDescriptor(
            title: "P&L Over Time",
            yAxisTitle: "P&L",
            yFormat: .currency(decimals: dollarDecimals),
            seriesSuffix: "",
            bounds: bounds,
            points: points,
            domain: meta.domain,
            primary: primary,
            secondary: secondary,
            formatValue: { formatCurrency($0, decimals: dollarDecimals) },
            dataVersion: dataVersion
        )
    }

    var body: some View {
        let d = dollarDecimals
        DualSeriesChartCard(
            title: "P&L Over Time",
            yAxisTitle: "P&L",
            boundsKey: "pnl",
            isPercent: false,
            yFormat: .currency(decimals: d),
            seriesSuffix: "",
            areaMode: .secondaryBaseline,
            fundId: fundId,
            dataVersion: dataVersion,
            bounds: bounds,
            points: points,
            primary: Self.primarySeries(),
            secondary: Self.secondarySeries(isCash: isCash),
            formatValue: { formatCurrency($0, decimals: d) }
        )
    }
}

struct APYChartView: View, Equatable {
    let points: [APYPoint]?
    var fundId: String = ""
    var bounds: ChartBounds?
    var isCash: Bool = false
    var dataVersion: String? = nil

    nonisolated static func == (lhs: APYChartView, rhs: APYChartView) -> Bool {
        lhs.fundId == rhs.fundId
            && lhs.bounds == rhs.bounds
            && lhs.isCash == rhs.isCash
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    nonisolated static func primarySeries() -> DualSeriesSpec<APYPoint> {
        DualSeriesSpec(label: "Realized", color: .mint, style: .solid, value: \.realizedAPY)
    }

    nonisolated static func secondarySeries(isCash: Bool) -> DualSeriesSpec<APYPoint>? {
        isCash ? nil : DualSeriesSpec(label: "Liquid", color: .chartBlue, style: .dashed, value: \.liquidAPY)
    }

    nonisolated static func makeChartDescriptor(
        points: [APYPoint],
        bounds: ChartBounds? = nil,
        isCash: Bool = false,
        dataVersion: String? = nil
    ) -> LazyAccessibleChartDescriptor? {
        let primary = primarySeries()
        let secondary = secondarySeries(isCash: isCash)
        let meta = DualSeriesChartMetadata(
            points: points,
            bounds: bounds,
            isPercent: true,
            primary: primary.value,
            secondary: secondary?.value
        )
        return DualSeriesChartCard<APYPoint>.makeChartDescriptor(
            title: "APY Over Time",
            yAxisTitle: "APY",
            yFormat: .percent,
            seriesSuffix: " APY",
            bounds: bounds,
            points: points,
            domain: meta.domain,
            primary: primary,
            secondary: secondary,
            formatValue: { formatPercent($0) },
            dataVersion: dataVersion
        )
    }

    var body: some View {
        DualSeriesChartCard(
            title: "APY Over Time",
            yAxisTitle: "APY",
            boundsKey: "apy",
            isPercent: true,
            yFormat: .percent,
            seriesSuffix: " APY",
            areaMode: .secondary,
            fundId: fundId,
            dataVersion: dataVersion,
            bounds: bounds,
            points: points,
            primary: Self.primarySeries(),
            secondary: Self.secondarySeries(isCash: isCash),
            formatValue: { formatPercent($0) }
        )
    }
}

struct CapturedProfitChartView: View, Equatable {
    let points: [ProfitPoint]?
    var dollarDecimals: Int = 2
    var dataVersion: String? = nil

    nonisolated static func == (lhs: CapturedProfitChartView, rhs: CapturedProfitChartView) -> Bool {
        lhs.dollarDecimals == rhs.dollarDecimals
            && versionedPointsEqual(
                lhsVersion: lhs.dataVersion,
                lhsPoints: lhs.points,
                rhsVersion: rhs.dataVersion,
                rhsPoints: rhs.points
            )
    }

    nonisolated static func readoutLines(
        for point: ProfitPoint,
        dollarDecimals: Int,
        hasExtracted: Bool,
        hasDividends: Bool,
        hasInterest: Bool
    ) -> [ChartReadoutLine] {
        var lines: [ChartReadoutLine] = [
            ChartReadoutLine(label: "Total", value: formatCurrency(point.total, decimals: dollarDecimals), color: .mint, style: .solid)
        ]
        if hasExtracted {
            lines.append(ChartReadoutLine(label: "Extracted", value: formatCurrency(point.cumExtracted, decimals: dollarDecimals), color: .mint, style: .solid))
        }
        if hasDividends {
            lines.append(ChartReadoutLine(label: "Dividends", value: formatCurrency(point.cumDividend, decimals: dollarDecimals), color: .chartGreen, style: .dashed))
        }
        if hasInterest {
            lines.append(ChartReadoutLine(label: "Interest", value: formatCurrency(point.cumInterest, decimals: dollarDecimals), color: .chartAmber, style: .dotted))
        }
        return lines
    }

    nonisolated static func makeChartDescriptor(
        points: [ProfitPoint],
        dollarDecimals: Int,
        hasExtracted: Bool,
        hasDividends: Bool,
        hasInterest: Bool,
        dataVersion: String? = nil
    ) -> LazyAccessibleChartDescriptor? {
        guard let first = points.first, let last = points.last else { return nil }
        let dd = dollarDecimals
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
        let latestValues: [(name: String, value: Double)] = specs.map { ($0.name, $0.value(last)) }
        let firstDate = first.date
        let lastDate = last.date
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Captured Profit",
            summary: {
                let parts = latestValues.map { "\($0.name) \(formatCurrency($0.value, decimals: dd))" }
                return "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest \(parts.joined(separator: ", "))."
            },
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Captured Profit",
            yFormat: .currency(decimals: dd),
            mode: "\(hasExtracted)-\(hasDividends)-\(hasInterest)-d\(dd)",
            dataVersion: dataVersion,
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
            Self.makeChartDescriptor(
                points: $0,
                dollarDecimals: dollarDecimals,
                hasExtracted: hasExtracted,
                hasDividends: hasDividends,
                hasInterest: hasInterest,
                dataVersion: dataVersion
            )
        }

        EMChartCard(title: "Captured Profit") {
            if let last {
                let dd = dollarDecimals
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
                        Self.readoutLines(
                            for: pt,
                            dollarDecimals: dollarDecimals,
                            hasExtracted: hasExtracted,
                            hasDividends: hasDividends,
                            hasInterest: hasInterest
                        )
                    }
                } else {
                    EMChartEmptyState()
                }
            } else {
                EMChartLoadingPlaceholder()
            }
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
        AxisTick(length: 4).foregroundStyle(Color.controlBorder)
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
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 4])).foregroundStyle(Color.controlBorder.opacity(0.45))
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
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 4])).foregroundStyle(Color.controlBorder.opacity(0.45))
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
        .foregroundStyle(Color.chartReferenceLine)
        .lineStyle(StrokeStyle(dash: [4, 4]))
}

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

/// Pairs asynchronously computed chart points with the exact version token they were computed for
/// so descriptors never bind a newer parent `fundId#version` to stale `@State` arrays while a
/// background recomputation is in flight.
struct VersionedChartSeries<Point: Sendable>: Sendable {
    let points: [Point]
    let dataVersion: String
}

extension VersionedChartSeries: Equatable where Point: Equatable {}

extension View {
    /// Loads a chart series for a fund: serve from `ChartCache` if present, otherwise
    /// compute off the main actor, honor cancellation, cache the result, and publish
    /// it atomically with its `dataVersion` token into `series`. Keyed by `fundId`+`version`
    /// (the store's per-fund content version) so it reloads on any committed change to the fund,
    /// not just a changed entry count; clears `series` when the fund switches.
    func chartDataTask<T: Sendable>(
        fundId: String,
        version: Int,
        series: Binding<VersionedChartSeries<T>?>,
        priority: TaskPriority = .utility,
        compute: @escaping @Sendable () -> [T]
    ) -> some View {
        let versionToken = "\(fundId)#\(version)"
        return self
            .task(id: versionToken) {
                if let cached = ChartCache.shared.cachedChartPoints(type: T.self, fundId: fundId, version: version) {
                    series.wrappedValue = VersionedChartSeries(points: cached, dataVersion: versionToken)
                } else {
                    let computed = await Task.detached(priority: priority, operation: compute).value
                    guard !Task.isCancelled else { return }
                    ChartCache.shared.cacheChartPoints(computed, fundId: fundId, version: version)
                    series.wrappedValue = VersionedChartSeries(points: computed, dataVersion: versionToken)
                }
            }
            .onChange(of: fundId) { _, _ in series.wrappedValue = nil }
    }
}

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
        secondary: (Point) -> Double
    ) {
        let allValues = points.flatMap { [primary($0), secondary($0)] }
        self.init(values: allValues, bounds: bounds, isPercent: isPercent)
    }
}

// MARK: - Chart Views

struct ValueChartView: View {
    let entries: [FundEntry]
    let config: FundConfig
    let fundId: String
    let version: Int
    @State private var loadedSeries: VersionedChartSeries<ValuePoint>?

    nonisolated static func makeChartDescriptor(
        series: VersionedChartSeries<ValuePoint>,
        dollarDecimals: Int
    ) -> LazyAccessibleChartDescriptor? {
        let points = series.points
        guard let first = points.first, let last = points.last else { return nil }
        let d = dollarDecimals
        let firstDate = first.date
        let lastDate = last.date
        let lastValue = last.value
        let lastInvested = last.invested
        let lastTarget = last.target
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Value & Allocation",
            summary: {
                "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest Value \(formatCurrency(lastValue, decimals: d)), Invested \(formatCurrency(lastInvested, decimals: d)), Target \(formatCurrency(lastTarget, decimals: d))."
            },
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Value",
            yFormat: .currency(decimals: d),
            mode: "d=\(d)",
            dataVersion: series.dataVersion,
            series: [
                AccessibleSeriesSpec(name: "Value", value: \.value),
                AccessibleSeriesSpec(name: "Invested", value: \.invested),
                AccessibleSeriesSpec(name: "Target", value: \.target),
            ]
        )
    }

    private var chartDescriptor: LazyAccessibleChartDescriptor? {
        guard let loadedSeries else { return nil }
        return Self.makeChartDescriptor(series: loadedSeries, dollarDecimals: config.dollarDec)
    }

    var body: some View {
        let points = loadedSeries?.points
        EMChartCard(title: "Value & Allocation") {
            if let last = points?.last {
                let d = config.dollarDec
                LegendLine(color: .mint, style: .solid, label: "Value \(formatCurrency(last.value, decimals: d))")
                LegendLine(color: .chartPurple, style: .dotted, label: "Invested \(formatCurrency(last.invested, decimals: d))")
                LegendLine(color: .chartGreen, style: .dashed, label: "Target \(formatCurrency(last.target, decimals: d))")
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
                            LineMark(x: .value("Date", d), y: .value("Target", pt.target))
                                .foregroundStyle(by: .value("Type", "Target"))
                                .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                                .interpolationMethod(.monotone)
                        }
                    }
                    .chartForegroundStyleScale(["Value": Color.mint, "Invested": Color.chartPurple, "Target": Color.chartGreen])
                    .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
                    .chartYAxis { emCurrencyAxis() }
                    .chartLegend(.hidden)
                    .scaledChartHeight(Layout.chartFrameHeight)
                    .accessibleChartInspection(title: "Value & Allocation", entries: points, lazyDescriptor: chartDescriptor) { pt in
                        let d = config.dollarDec
                        return [
                            ChartReadoutLine(label: "Value", value: formatCurrency(pt.value, decimals: d), color: .mint, style: .solid),
                            ChartReadoutLine(label: "Invested", value: formatCurrency(pt.invested, decimals: d), color: .chartPurple, style: .dotted),
                            ChartReadoutLine(label: "Target", value: formatCurrency(pt.target, decimals: d), color: .chartGreen, style: .dashed),
                        ]
                    }
                } else {
                    EMChartEmptyState()
                }
            } else {
                EMChartLoadingPlaceholder()
            }
        }
        .chartDataTask(fundId: fundId, version: version, series: $loadedSeries) { [entries, config] in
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
    var dataVersion: String? = nil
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

    nonisolated static func makeChartDescriptor(
        title: String,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        seriesSuffix: String,
        bounds: ChartBounds?,
        points: [Point],
        domain: ClosedRange<Double>,
        primary: DualSeriesSpec<Point>,
        secondary: DualSeriesSpec<Point>,
        formatValue: @escaping @Sendable (Double) -> String,
        dataVersion: String? = nil
    ) -> LazyAccessibleChartDescriptor? {
        guard let first = points.first, let last = points.last else { return nil }
        let firstDate = first.date
        let lastDate = last.date
        let primaryLabel = primary.label
        let secondaryLabel = secondary.label
        let lastPrimary = primary.value(last)
        let lastSecondary = secondary.value(last)
        return LazyAccessibleChartDescriptor.timeSeries(
            title: title,
            summary: {
                "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest \(primaryLabel)\(seriesSuffix) \(formatValue(lastPrimary)), \(secondaryLabel)\(seriesSuffix) \(formatValue(lastSecondary))."
            },
            points: points,
            date: \.dateValue,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: yAxisTitle,
            yFormat: yFormat,
            yDomain: domain,
            bounds: bounds,
            dataVersion: dataVersion,
            series: [
                AccessibleSeriesSpec(name: "\(primaryLabel)\(seriesSuffix)", value: primary.value),
                AccessibleSeriesSpec(name: "\(secondaryLabel)\(seriesSuffix)", value: secondary.value),
            ]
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
                            let rawPrimary = primary.value(pt)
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
                            if rawPrimary.isFinite {
                                let pVal = domain.clamping(rawPrimary)
                                LineMark(x: .value("Date", d), y: .value(primary.label, pVal))
                                    .foregroundStyle(by: .value("Type", primary.label))
                                    .lineStyle(primary.style.strokeStyle)
                                    .interpolationMethod(.monotone)
                            }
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
                            ChartReadoutLine(label: primary.label, value: formatValue(primary.value(pt)), color: primary.color, style: primary.style),
                            ChartReadoutLine(label: secondary.label, value: formatValue(secondary.value(pt)), color: secondary.color, style: secondary.style),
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

    @State private var loadedSeries: VersionedChartSeries<Point>?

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
            dataVersion: loadedSeries?.dataVersion,
            bounds: bounds,
            points: loadedSeries?.points,
            primary: DualSeriesSpec(label: "Realized", color: .mint, style: .solid, value: realized),
            secondary: DualSeriesSpec(label: "Liquid", color: .chartBlue, style: .dashed, value: liquid),
            formatValue: formatValue
        )
        .chartDataTask(fundId: fundId, version: version, series: $loadedSeries, priority: priority, compute: compute)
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
    @State private var loadedSeries: VersionedChartSeries<ProfitPoint>?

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
        series: VersionedChartSeries<ProfitPoint>,
        dollarDecimals: Int,
        hasExtracted: Bool,
        hasDividends: Bool,
        hasInterest: Bool
    ) -> LazyAccessibleChartDescriptor? {
        let points = series.points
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
            dataVersion: series.dataVersion,
            series: specs
        )
    }

    var body: some View {
        let points = loadedSeries?.points
        let pts = points ?? []
        let last = pts.last
        let hasExtracted = (last?.cumExtracted ?? 0) > 0
        let hasDividends = (last?.cumDividend ?? 0) > 0
        let hasInterest = (last?.cumInterest ?? 0) > 0
        let descriptor = loadedSeries.flatMap {
            Self.makeChartDescriptor(
                series: $0,
                dollarDecimals: config.dollarDec,
                hasExtracted: hasExtracted,
                hasDividends: hasDividends,
                hasInterest: hasInterest
            )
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
                        Self.readoutLines(
                            for: pt,
                            dollarDecimals: config.dollarDec,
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
        .chartDataTask(fundId: fundId, version: version, series: $loadedSeries) { [entries, config] in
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

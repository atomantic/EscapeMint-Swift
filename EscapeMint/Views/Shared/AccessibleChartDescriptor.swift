import SwiftUI
import Accessibility

// MARK: - Value Formatting

/// Sendable, Equatable value formatter specification for accessible chart axes and points.
enum AccessibleChartValueFormat: Equatable, Sendable {
    case currency(decimals: Int = 2)
    case wholeDollar
    case percent
    case leverage
    case number(decimals: Int = 1)

    func format(_ value: Double) -> String {
        let safe = value.isFinite ? value : 0
        switch self {
        case .currency(let decimals):
            return formatCurrency(safe, decimals: decimals)
        case .wholeDollar:
            let rounded = Int(abs(safe).rounded())
            return safe < 0 ? "-$\(rounded)" : "$\(rounded)"
        case .percent:
            return formatPercent(safe)
        case .leverage:
            return String(format: "%.2fx", safe)
        case .number(let decimals):
            return String(format: "%.\(decimals)f", safe)
        }
    }
}

// MARK: - Axis & Series Value Types

enum AccessibleChartXAxis: Equatable, Sendable {
    case date(title: String = "Date", range: ClosedRange<Double>)
    case year(title: String = "Year", range: ClosedRange<Double>)
    case numeric(title: String, range: ClosedRange<Double>, decimals: Int = 0)
    case categorical(title: String, categories: [String])
}

struct AccessibleChartNumericAxis: Equatable, Sendable {
    let title: String
    let range: ClosedRange<Double>
    let format: AccessibleChartValueFormat
}

struct AccessibleChartPoint: Equatable, Sendable {
    let x: Double
    let category: String?
    let y: Double?
    let additionalValues: [Double]
    let label: String?

    init(x: Double, y: Double?, additionalValues: [Double] = [], label: String? = nil) {
        self.x = x.isFinite ? x : 0
        self.category = nil
        self.y = y.map { $0.isFinite ? $0 : 0 }
        self.additionalValues = additionalValues.map { $0.isFinite ? $0 : 0 }
        self.label = label
    }

    init(category: String, y: Double?, additionalValues: [Double] = [], label: String? = nil) {
        self.x = 0
        self.category = category
        self.y = y.map { $0.isFinite ? $0 : 0 }
        self.additionalValues = additionalValues.map { $0.isFinite ? $0 : 0 }
        self.label = label
    }
}

struct AccessibleChartSeries: Equatable, Sendable {
    let name: String
    let isContinuous: Bool
    let points: [AccessibleChartPoint]
}

// MARK: - Range & Downsampling Helpers

/// Guarantees a non-degenerate finite `ClosedRange<Double>` with `lowerBound < upperBound`.
func sanitizedChartRange(_ low: Double, _ high: Double, minimumSpan: Double = 1.0) -> ClosedRange<Double> {
    let safeSpan = minimumSpan.isFinite && minimumSpan > 0 ? minimumSpan : 1.0
    let a = low.isFinite ? low : 0
    let b = high.isFinite ? high : a + safeSpan
    let lo = min(a, b)
    let hi = max(a, b)
    if lo < hi { return lo...hi }
    let pad = max(abs(lo) * 0.1, safeSpan)
    return lo...(lo + pad)
}

/// Downsamples a high-density series for responsive Audio Graphs playback while always
/// preserving the start point, end point, and the minimum and maximum points of every series.
func downsampleForAudioGraph<T>(
    _ items: [T],
    maxPoints: Int = 60,
    values: (T) -> [Double]
) -> [T] {
    guard maxPoints > 0 else { return [] }
    guard items.count > maxPoints, items.count > 2 else { return items }

    var pinned = Set<Int>()
    pinned.insert(0)
    if maxPoints >= 2 {
        pinned.insert(items.count - 1)
    }

    let firstValues = values(items[0])
    let seriesCount = firstValues.count

    if seriesCount > 0 {
        var minVals = Array(repeating: Double.infinity, count: seriesCount)
        var maxVals = Array(repeating: -Double.infinity, count: seriesCount)
        var minIdx = Array(repeating: -1, count: seriesCount)
        var maxIdx = Array(repeating: -1, count: seriesCount)

        for (i, item) in items.enumerated() {
            let row = values(item)
            for s in 0..<min(seriesCount, row.count) {
                let v = row[s]
                guard v.isFinite else { continue }
                if v < minVals[s] {
                    minVals[s] = v
                    minIdx[s] = i
                }
                if v > maxVals[s] {
                    maxVals[s] = v
                    maxIdx[s] = i
                }
            }
        }

        for s in 0..<seriesCount {
            if pinned.count < maxPoints, minIdx[s] >= 0 { pinned.insert(minIdx[s]) }
            if pinned.count < maxPoints, maxIdx[s] >= 0 { pinned.insert(maxIdx[s]) }
        }
    }

    let remaining = maxPoints - pinned.count
    if remaining > 0 {
        let interiorCount = items.count - 2
        if interiorCount > 0 {
            for slot in 1...remaining {
                let frac = Double(slot) / Double(remaining + 1)
                let idx = max(1, min(items.count - 2, Int((frac * Double(items.count - 1)).rounded())))
                pinned.insert(idx)
            }
        }
    }

    return pinned.sorted().map { items[$0] }
}

// MARK: - AccessibleChartDescriptor

/// Shared `AXChartDescriptorRepresentable` value type used across all Swift Charts views.
/// Pure `Equatable` + `Sendable` struct with no stored closures so SwiftUI diffs cleanly
/// and pointer hover state (`hoverIndex`) or animation frames do not reset VoiceOver focus.
struct AccessibleChartDescriptor: AXChartDescriptorRepresentable, Equatable, Sendable {
    let title: String
    let summary: String
    let xAxis: AccessibleChartXAxis
    let yAxis: AccessibleChartNumericAxis
    let additionalAxes: [AccessibleChartNumericAxis]
    let series: [AccessibleChartSeries]

    init(
        title: String,
        summary: String,
        xAxis: AccessibleChartXAxis,
        yAxis: AccessibleChartNumericAxis,
        additionalAxes: [AccessibleChartNumericAxis] = [],
        series: [AccessibleChartSeries]
    ) {
        self.title = title
        self.summary = summary
        self.xAxis = xAxis
        self.yAxis = yAxis
        self.additionalAxes = additionalAxes
        self.series = series
    }

    var accessibilityLabel: String {
        summary.isEmpty ? title : "\(title). \(summary)"
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        let axXAxis: any AXDataAxisDescriptor
        let isCategorical: Bool

        switch xAxis {
        case .date(let axisTitle, let range):
            isCategorical = false
            axXAxis = AXNumericDataAxisDescriptor(
                title: axisTitle,
                range: range,
                gridlinePositions: []
            ) { value in
                Date(timeIntervalSinceReferenceDate: value).formatted(date: .abbreviated, time: .omitted)
            }

        case .year(let axisTitle, let range):
            isCategorical = false
            axXAxis = AXNumericDataAxisDescriptor(
                title: axisTitle,
                range: range,
                gridlinePositions: []
            ) { value in
                "\(Int(value.rounded()))"
            }

        case .numeric(let axisTitle, let range, let decimals):
            isCategorical = false
            axXAxis = AXNumericDataAxisDescriptor(
                title: axisTitle,
                range: range,
                gridlinePositions: []
            ) { value in
                String(format: "%.\(decimals)f", value)
            }

        case .categorical(let axisTitle, let categories):
            isCategorical = true
            axXAxis = AXCategoricalDataAxisDescriptor(
                title: axisTitle,
                categoryOrder: categories
            )
        }

        let primaryFormat = yAxis.format
        let axYAxis = AXNumericDataAxisDescriptor(
            title: yAxis.title,
            range: yAxis.range,
            gridlinePositions: []
        ) { value in
            primaryFormat.format(value)
        }

        let axAdditionalAxes: [any AXDataAxisDescriptor] = additionalAxes.map { axis in
            let fmt = axis.format
            return AXNumericDataAxisDescriptor(
                title: axis.title,
                range: axis.range,
                gridlinePositions: []
            ) { value in
                fmt.format(value)
            }
        }

        let axSeries: [AXDataSeriesDescriptor] = series.map { s in
            let dataPoints: [AXDataPoint] = s.points.map { pt in
                let axAdditional: [AXDataPoint.Value] = pt.additionalValues.map { .number($0) }
                if isCategorical {
                    return AXDataPoint(
                        x: pt.category ?? "",
                        y: pt.y,
                        additionalValues: axAdditional,
                        label: pt.label
                    )
                } else {
                    return AXDataPoint(
                        x: pt.x,
                        y: pt.y,
                        additionalValues: axAdditional,
                        label: pt.label
                    )
                }
            }
            return AXDataSeriesDescriptor(
                name: s.name,
                isContinuous: s.isContinuous,
                dataPoints: dataPoints
            )
        }

        return AXChartDescriptor(
            title: title,
            summary: summary,
            xAxis: axXAxis,
            yAxis: axYAxis,
            additionalAxes: axAdditionalAxes,
            series: axSeries
        )
    }
}

// MARK: - Descriptor Builders

struct AccessibleSeriesSpec<T>: Sendable {
    let name: String
    let isContinuous: Bool
    let format: AccessibleChartValueFormat?
    let usesPrimaryYAxis: Bool
    let additionalAxisIndex: Int?
    let value: @Sendable (T) -> Double

    init(
        name: String,
        isContinuous: Bool = true,
        format: AccessibleChartValueFormat? = nil,
        usesPrimaryYAxis: Bool = true,
        additionalAxisIndex: Int? = nil,
        value: @escaping @Sendable (T) -> Double
    ) {
        self.name = name
        self.isContinuous = isContinuous
        self.format = format
        self.usesPrimaryYAxis = additionalAxisIndex == nil ? usesPrimaryYAxis : false
        self.additionalAxisIndex = additionalAxisIndex
        self.value = value
    }

    func resolvedAdditionalAxisIndex(additionalAxesCount: Int) -> Int? {
        guard additionalAxesCount > 0 else { return nil }
        if let idx = additionalAxisIndex {
            guard idx >= 0, idx < additionalAxesCount else { return nil }
            return idx
        }
        if !usesPrimaryYAxis, additionalAxesCount == 1 {
            return 0
        }
        return nil
    }
}

extension AccessibleChartDescriptor {
    /// Builds a time-series `AccessibleChartDescriptor` with Date X-axis and automatic Audio Graphs downsampling.
    static func timeSeries<T>(
        title: String,
        summary: String,
        points: [T],
        date: (T) -> Date,
        dateLabel: (T) -> String,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        yDomain: ClosedRange<Double>? = nil,
        additionalAxes: [AccessibleChartNumericAxis] = [],
        maxPoints: Int = 60,
        series specs: [AccessibleSeriesSpec<T>]
    ) -> AccessibleChartDescriptor? {
        guard !points.isEmpty, !specs.isEmpty else { return nil }

        let sampled = downsampleForAudioGraph(points, maxPoints: maxPoints) { pt in
            specs.map { $0.value(pt) }
        }

        let xValues = sampled.map { date($0).timeIntervalSinceReferenceDate }
        let xRange = sanitizedChartRange(
            xValues.min() ?? 0,
            xValues.max() ?? 86_400,
            minimumSpan: 86_400
        )

        let yRange: ClosedRange<Double>
        if let explicit = yDomain {
            yRange = sanitizedChartRange(explicit.lowerBound, explicit.upperBound, minimumSpan: defaultMinSpan(for: yFormat))
        } else {
            let primarySpecs = specs.filter(\.usesPrimaryYAxis)
            let rangeSpecs = primarySpecs.isEmpty ? specs : primarySpecs
            let allY = sampled.flatMap { pt in rangeSpecs.map { $0.value(pt) } }.filter(\.isFinite)
            yRange = sanitizedChartRange(
                allY.min() ?? 0,
                allY.max() ?? defaultMinSpan(for: yFormat),
                minimumSpan: defaultMinSpan(for: yFormat)
            )
        }

        let dateLabels = sampled.map(dateLabel)

        let builtSeries: [AccessibleChartSeries] = specs.compactMap { spec in
            let fmt = spec.format ?? yFormat
            let axisIndex = spec.resolvedAdditionalAxisIndex(additionalAxesCount: additionalAxes.count)
            let pts: [AccessibleChartPoint] = sampled.indices.compactMap { i in
                let pt = sampled[i]
                let xVal = xValues[i]
                let val = spec.value(pt)
                guard xVal.isFinite, val.isFinite else { return nil }
                let label = "\(dateLabels[i]): \(fmt.format(val))"
                if let axisIndex {
                    var extras = Array(repeating: 0.0, count: axisIndex + 1)
                    extras[axisIndex] = val
                    return AccessibleChartPoint(
                        x: xVal,
                        y: nil,
                        additionalValues: extras,
                        label: label
                    )
                }
                if !spec.usesPrimaryYAxis {
                    return AccessibleChartPoint(
                        x: xVal,
                        y: nil,
                        additionalValues: [],
                        label: label
                    )
                }
                return AccessibleChartPoint(
                    x: xVal,
                    y: val,
                    label: label
                )
            }
            guard !pts.isEmpty else { return nil }
            return AccessibleChartSeries(name: spec.name, isContinuous: spec.isContinuous, points: pts)
        }

        return AccessibleChartDescriptor(
            title: title,
            summary: summary,
            xAxis: .date(title: "Date", range: xRange),
            yAxis: AccessibleChartNumericAxis(title: yAxisTitle, range: yRange, format: yFormat),
            additionalAxes: additionalAxes,
            series: builtSeries
        )
    }

    /// Builds a stacked-area `AccessibleChartDescriptor` with Date X-axis and Y-range spanning the stacked total.
    static func stackedArea<T>(
        title: String,
        summary: String,
        points: [T],
        date: (T) -> Date,
        dateLabel: (T) -> String,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        yDomain: ClosedRange<Double>? = nil,
        maxPoints: Int = 60,
        series specs: [AccessibleSeriesSpec<T>]
    ) -> AccessibleChartDescriptor? {
        guard !points.isEmpty, !specs.isEmpty else { return nil }

        let resolvedDomain: ClosedRange<Double>
        if let explicit = yDomain {
            resolvedDomain = explicit
        } else {
            let totals = points.map { pt in
                specs.reduce(0.0) { acc, spec in
                    let v = spec.value(pt)
                    return acc + (v.isFinite ? v : 0)
                }
            }
            let minY = min(0, totals.min() ?? 0)
            let maxY = totals.max() ?? defaultMinSpan(for: yFormat)
            resolvedDomain = sanitizedChartRange(minY, maxY, minimumSpan: defaultMinSpan(for: yFormat))
        }

        return timeSeries(
            title: title,
            summary: summary,
            points: points,
            date: date,
            dateLabel: dateLabel,
            yAxisTitle: yAxisTitle,
            yFormat: yFormat,
            yDomain: resolvedDomain,
            maxPoints: maxPoints,
            series: specs
        )
    }

    /// Builds a numeric or year X-axis `AccessibleChartDescriptor`, optionally appending discrete signal series.
    static func numericSeries<T>(
        title: String,
        summary: String,
        points: [T],
        xAxisTitle: String,
        xIsYear: Bool = false,
        xDecimals: Int = 0,
        x: (T) -> Double,
        xLabel: (T) -> String,
        xDomain: ClosedRange<Double>? = nil,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        yDomain: ClosedRange<Double>? = nil,
        maxPoints: Int = 60,
        series specs: [AccessibleSeriesSpec<T>],
        discreteSeries: [AccessibleChartSeries] = []
    ) -> AccessibleChartDescriptor? {
        guard !points.isEmpty, !specs.isEmpty else { return nil }

        let sampled = downsampleForAudioGraph(points, maxPoints: maxPoints) { pt in
            specs.map { $0.value(pt) }
        }

        let sampledX = sampled.map(x)
        let xVals = sampledX.filter(\.isFinite)
        let xRange: ClosedRange<Double>
        if let explicitX = xDomain {
            xRange = sanitizedChartRange(explicitX.lowerBound, explicitX.upperBound, minimumSpan: 1)
        } else {
            xRange = sanitizedChartRange(xVals.min() ?? 0, xVals.max() ?? 1, minimumSpan: 1)
        }

        let yRange: ClosedRange<Double>
        if let explicitY = yDomain {
            yRange = sanitizedChartRange(explicitY.lowerBound, explicitY.upperBound, minimumSpan: defaultMinSpan(for: yFormat))
        } else {
            let allY = sampled.flatMap { pt in specs.map { $0.value(pt) } }.filter(\.isFinite)
            yRange = sanitizedChartRange(
                allY.min() ?? 0,
                allY.max() ?? defaultMinSpan(for: yFormat),
                minimumSpan: defaultMinSpan(for: yFormat)
            )
        }

        let xLabels = sampled.map(xLabel)

        var builtSeries: [AccessibleChartSeries] = specs.compactMap { spec in
            let fmt = spec.format ?? yFormat
            let pts: [AccessibleChartPoint] = sampled.indices.compactMap { i in
                let pt = sampled[i]
                let xVal = sampledX[i]
                let yVal = spec.value(pt)
                guard xVal.isFinite, yVal.isFinite else { return nil }
                return AccessibleChartPoint(
                    x: xVal,
                    y: yVal,
                    label: "\(xLabels[i]): \(fmt.format(yVal))"
                )
            }
            guard !pts.isEmpty else { return nil }
            return AccessibleChartSeries(name: spec.name, isContinuous: spec.isContinuous, points: pts)
        }
        builtSeries.append(contentsOf: discreteSeries.filter { !$0.points.isEmpty })

        let xAxis: AccessibleChartXAxis = xIsYear
            ? .year(title: xAxisTitle, range: xRange)
            : .numeric(title: xAxisTitle, range: xRange, decimals: xDecimals)

        return AccessibleChartDescriptor(
            title: title,
            summary: summary,
            xAxis: xAxis,
            yAxis: AccessibleChartNumericAxis(title: yAxisTitle, range: yRange, format: yFormat),
            series: builtSeries
        )
    }

    /// Formats the default categorical summary string for VoiceOver announcements
    /// without building per-slice `AccessibleChartPoint` values.
    static func categoricalSummary(
        slices: [(label: String, value: Double)],
        yFormat: AccessibleChartValueFormat = .currency(decimals: 2)
    ) -> String {
        let total = slices.reduce(0.0) { $0 + ($1.value.isFinite ? $1.value : 0) }
        let breakdown = slices.map { slice -> String in
            let pct = total > 0 ? slice.value / total : 0
            return "\(slice.label) \(yFormat.format(slice.value)) (\(formatPercent(pct)))"
        }.joined(separator: ", ")
        return "\(slices.count) items totaling \(yFormat.format(total)): \(breakdown)."
    }

    /// Builds a categorical sector/pie `AccessibleChartDescriptor` including every plotted slice.
    static func categorical(
        title: String,
        summary: String? = nil,
        categoryAxisTitle: String = "Category",
        yAxisTitle: String = "Value",
        yFormat: AccessibleChartValueFormat = .currency(decimals: 2),
        slices: [(label: String, value: Double)]
    ) -> AccessibleChartDescriptor? {
        guard !slices.isEmpty else { return nil }

        let total = slices.reduce(0.0) { $0 + ($1.value.isFinite ? $1.value : 0) }
        var seen = Set<String>()
        var categoryOrder: [String] = []
        for slice in slices where seen.insert(slice.label).inserted {
            categoryOrder.append(slice.label)
        }

        let maxVal = slices.map(\.value).filter(\.isFinite).max() ?? 1
        let yRange = sanitizedChartRange(0, maxVal, minimumSpan: defaultMinSpan(for: yFormat))

        let points: [AccessibleChartPoint] = slices.map { slice in
            let pct = total > 0 ? slice.value / total : 0
            let formattedVal = yFormat.format(slice.value)
            return AccessibleChartPoint(
                category: slice.label,
                y: slice.value,
                label: "\(slice.label): \(formattedVal) (\(formatPercent(pct)))"
            )
        }

        let resolvedSummary: String
        if let summary, !summary.isEmpty {
            resolvedSummary = summary
        } else {
            resolvedSummary = categoricalSummary(slices: slices, yFormat: yFormat)
        }

        return AccessibleChartDescriptor(
            title: title,
            summary: resolvedSummary,
            xAxis: .categorical(title: categoryAxisTitle, categories: categoryOrder),
            yAxis: AccessibleChartNumericAxis(title: yAxisTitle, range: yRange, format: yFormat),
            series: [
                AccessibleChartSeries(name: title, isContinuous: false, points: points)
            ]
        )
    }

    private static func defaultMinSpan(for format: AccessibleChartValueFormat) -> Double {
        switch format {
        case .percent: return 0.01
        case .leverage: return 1.0
        case .currency, .wholeDollar, .number: return 1.0
        }
    }
}

// MARK: - Price vs Target Zone Analysis (Intro Guide)

struct PriceTargetZoneSummary: Equatable, Sendable {
    let buyZones: [ClosedRange<Double>]
    let sellZones: [ClosedRange<Double>]

    func formattedIntervals(_ zones: [ClosedRange<Double>]) -> String {
        zones.map { "\(Int($0.lowerBound.rounded())) to \(Int($0.upperBound.rounded()))" }
            .joined(separator: ", ")
    }
}

/// Computes contiguous buy zones (`price < target`) and sell zones (`price > target`)
/// using linear crossing interpolation matching `zoneBackground`.
func analyzePriceTargetZones(
    points: [(x: Double, price: Double, target: Double)]
) -> PriceTargetZoneSummary {
    guard points.count >= 2 else {
        return PriceTargetZoneSummary(buyZones: [], sellZones: [])
    }

    var buyZones: [ClosedRange<Double>] = []
    var sellZones: [ClosedRange<Double>] = []

    var activeIsBuy: Bool?
    var activeStart: Double = points[0].x

    func finishZone(endX: Double) {
        guard let isBuy = activeIsBuy, endX > activeStart else { return }
        if isBuy {
            buyZones.append(activeStart...endX)
        } else {
            sellZones.append(activeStart...endX)
        }
    }

    for i in 0..<(points.count - 1) {
        let p0 = points[i]
        let p1 = points[i + 1]
        let d0 = p0.price - p0.target
        let d1 = p1.price - p1.target

        if d0 * d1 >= 0 {
            let isBuy = (d0 < 0) || (d0 == 0 && d1 < 0)
            if activeIsBuy == nil {
                activeIsBuy = isBuy
                activeStart = p0.x
            } else if activeIsBuy != isBuy {
                finishZone(endX: p0.x)
                activeIsBuy = isBuy
                activeStart = p0.x
            }
        } else {
            let t = d0 / (d0 - d1)
            let cx = p0.x + t * (p1.x - p0.x)
            let firstIsBuy = d0 < 0
            if activeIsBuy == nil {
                activeIsBuy = firstIsBuy
                activeStart = p0.x
            } else if activeIsBuy != firstIsBuy {
                finishZone(endX: p0.x)
                activeIsBuy = firstIsBuy
                activeStart = p0.x
            }
            finishZone(endX: cx)
            activeIsBuy = !firstIsBuy
            activeStart = cx
        }
    }

    if let last = points.last {
        finishZone(endX: last.x)
    }

    return PriceTargetZoneSummary(buyZones: buyZones, sellZones: sellZones)
}

// MARK: - LazyAccessibleChartDescriptor

/// Zero-allocation deterministic 128-bit hasher for raw chart series identities and values.
/// Used to fingerprint chart point contents without formatting date or currency labels in SwiftUI `body`.
struct AccessibleChartContentHasher {
    private var low: UInt64 = 0xcbf2_9ce4_8422_2325
    private var high: UInt64 = 0x8422_2325_cbf2_9ce4

    mutating func combine(_ value: UInt64) {
        low ^= value
        low &*= 0x0000_0100_0000_01b3
        high ^= value &+ 0x9e37_79b9_7f4a_7c15
        high = (high << 27) | (high >> 37)
        high &*= 0x94d0_49bb_1331_11eb
    }

    mutating func combine(_ value: Int) {
        combine(UInt64(bitPattern: Int64(value)))
    }

    mutating func combine(_ value: Bool) {
        combine(value ? 1 as UInt64 : 0 as UInt64)
    }

    mutating func combine(_ value: Double) {
        if value.isFinite {
            combine(true)
            let canonical = value == 0 ? 0.0 : value
            combine(canonical.bitPattern)
        } else {
            combine(false)
        }
    }

    mutating func combine(_ value: String) {
        combine(value.utf8.count)
        for byte in value.utf8 {
            low ^= UInt64(byte)
            low &*= 0x0000_0100_0000_01b3
            high ^= UInt64(byte) &+ 0x9e37_79b9_7f4a_7c15
            high = (high << 7) | (high >> 57)
            high &*= 0xbf58_476d_1ce4_e5b9
        }
    }

    func finalize() -> AccessibleChartContentFingerprint {
        AccessibleChartContentFingerprint(low: low, high: high)
    }
}

/// Deterministic 128-bit content fingerprint capturing raw chart series names and point values.
/// Ensures `LazyAccessibleChartDescriptor` equality detects in-place edits to interior points
/// or series identity changes without eagerly formatting point labels during SwiftUI `body` evaluation.
struct AccessibleChartContentFingerprint: Equatable, Hashable, Sendable {
    let low: UInt64
    let high: UInt64

    /// Computes a content fingerprint over time-series series names, timestamps, and raw numeric values.
    static func timeSeries<T>(
        points: [T],
        date: (T) -> Date,
        seriesNames: [String],
        feedValues: (T, inout AccessibleChartContentHasher) -> Void
    ) -> AccessibleChartContentFingerprint {
        var hasher = AccessibleChartContentHasher()
        hasher.combine(seriesNames.count)
        for name in seriesNames {
            hasher.combine(name)
        }
        hasher.combine(points.count)
        for point in points {
            hasher.combine(date(point).timeIntervalSinceReferenceDate)
            feedValues(point, &hasher)
        }
        return hasher.finalize()
    }

    /// Computes an O(S) metadata fingerprint over series names and an opaque caller-supplied
    /// version token, skipping per-point iteration when the caller tracks data revisions.
    static func versioned(
        dataVersion: String,
        seriesNames: [String]
    ) -> AccessibleChartContentFingerprint {
        var hasher = AccessibleChartContentHasher()
        hasher.combine("versioned")
        hasher.combine(dataVersion)
        hasher.combine(seriesNames.count)
        for name in seriesNames {
            hasher.combine(name)
        }
        return hasher.finalize()
    }

    /// Computes a content fingerprint over categorical slice labels and raw numeric values.
    static func categorical(
        slices: [(label: String, value: Double)]
    ) -> AccessibleChartContentFingerprint {
        var hasher = AccessibleChartContentHasher()
        hasher.combine(slices.count)
        for slice in slices {
            hasher.combine(slice.label)
            hasher.combine(slice.value)
        }
        return hasher.finalize()
    }
}

/// Lightweight `Equatable` + `Sendable` identity key for `LazyAccessibleChartDescriptor`.
/// Captures chart metadata, boundary inputs, and raw content fingerprint (or caller-supplied
/// `dataVersion`) that affect descriptor output while excluding transient UI state (such as
/// `hoverIndex` or intro animation progress) so SwiftUI diffs cleanly without invoking the
/// descriptor builder or resetting VoiceOver focus.
struct AccessibleChartDescriptorKey: Equatable, Hashable, Sendable {
    let title: String
    let summary: String
    let pointCount: Int
    let firstTimestamp: TimeInterval?
    let lastTimestamp: TimeInterval?
    let seriesCount: Int
    let yDomainLower: Double?
    let yDomainUpper: Double?
    let secondaryYDomainLower: Double?
    let secondaryYDomainUpper: Double?
    let boundsMin: Double?
    let boundsMax: Double?
    let mode: String?
    let dataVersion: String?
    let contentFingerprint: AccessibleChartContentFingerprint?

    init(
        title: String,
        summary: String,
        pointCount: Int,
        firstDate: Date? = nil,
        lastDate: Date? = nil,
        seriesCount: Int = 0,
        yDomain: ClosedRange<Double>? = nil,
        secondaryYDomain: ClosedRange<Double>? = nil,
        bounds: ChartBounds? = nil,
        mode: String? = nil,
        dataVersion: String? = nil,
        contentFingerprint: AccessibleChartContentFingerprint? = nil
    ) {
        self.title = title
        self.summary = summary
        self.pointCount = pointCount
        self.firstTimestamp = firstDate?.timeIntervalSinceReferenceDate
        self.lastTimestamp = lastDate?.timeIntervalSinceReferenceDate
        self.seriesCount = seriesCount
        self.yDomainLower = yDomain?.lowerBound
        self.yDomainUpper = yDomain?.upperBound
        self.secondaryYDomainLower = secondaryYDomain?.lowerBound
        self.secondaryYDomainUpper = secondaryYDomain?.upperBound
        self.boundsMin = bounds?.yMin
        self.boundsMax = bounds?.yMax
        self.mode = mode
        self.dataVersion = dataVersion
        self.contentFingerprint = contentFingerprint
    }
}

/// Lazy `AXChartDescriptorRepresentable` wrapper that defers `AccessibleChartDescriptor`
/// construction (downsampling and point-label formatting) until VoiceOver or Audio Graphs
/// invokes `makeChartDescriptor()`.
///
/// Conforms to `Equatable` by comparing only its lightweight `key` and explicit label override
/// so SwiftUI view diffing never invokes the builder or summary closures and pointer hover or
/// animation updates do not reset VoiceOver focus.
struct LazyAccessibleChartDescriptor: AXChartDescriptorRepresentable, Equatable, Sendable {
    let key: AccessibleChartDescriptorKey
    private let explicitAccessibilityLabel: String?
    private let summaryBuilder: (@Sendable () -> String)?
    private let builder: @Sendable () -> AccessibleChartDescriptor?

    var accessibilityLabel: String {
        if let explicitAccessibilityLabel, !explicitAccessibilityLabel.isEmpty {
            return explicitAccessibilityLabel
        }
        let resolvedSummary = summaryBuilder?() ?? key.summary
        return resolvedSummary.isEmpty ? key.title : "\(key.title). \(resolvedSummary)"
    }

    init(
        key: AccessibleChartDescriptorKey,
        accessibilityLabel: String? = nil,
        summaryBuilder: (@Sendable () -> String)? = nil,
        builder: @escaping @Sendable () -> AccessibleChartDescriptor?
    ) {
        self.key = key
        self.explicitAccessibilityLabel = (accessibilityLabel?.isEmpty == false) ? accessibilityLabel : nil
        self.summaryBuilder = summaryBuilder
        self.builder = builder
    }

    static func == (lhs: LazyAccessibleChartDescriptor, rhs: LazyAccessibleChartDescriptor) -> Bool {
        lhs.key == rhs.key && lhs.explicitAccessibilityLabel == rhs.explicitAccessibilityLabel
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        if let descriptor = builder() {
            return descriptor.makeChartDescriptor()
        }
        return Self.fallbackChartDescriptor(title: key.title, summary: summaryBuilder?() ?? key.summary)
    }

    private static func fallbackChartDescriptor(title: String, summary: String) -> AXChartDescriptor {
        let xAxis = AXNumericDataAxisDescriptor(
            title: "X",
            range: 0...1,
            gridlinePositions: []
        ) { value in
            String(format: "%.0f", value)
        }
        let yAxis = AXNumericDataAxisDescriptor(
            title: "Y",
            range: 0...1,
            gridlinePositions: []
        ) { value in
            String(format: "%.0f", value)
        }
        return AXChartDescriptor(
            title: title,
            summary: summary,
            xAxis: xAxis,
            yAxis: yAxis,
            additionalAxes: [],
            series: []
        )
    }
}

extension LazyAccessibleChartDescriptor {
    private enum SummarySource {
        case eager(String)
        case deferred(@Sendable () -> String)
    }

    private static func makeTimeSeriesKey<T: Sendable>(
        title: String,
        summary: String,
        points: [T],
        minPoints: Int,
        date: (T) -> Date,
        yDomain: ClosedRange<Double>?,
        secondaryYDomain: ClosedRange<Double>?,
        bounds: ChartBounds?,
        mode: String?,
        dataVersion: String?,
        series specs: [AccessibleSeriesSpec<T>]
    ) -> AccessibleChartDescriptorKey? {
        guard points.count >= max(1, minPoints),
              !specs.isEmpty,
              let first = points.first,
              let last = points.last else {
            return nil
        }

        let contentFingerprint: AccessibleChartContentFingerprint
        if let dataVersion {
            contentFingerprint = AccessibleChartContentFingerprint.versioned(
                dataVersion: dataVersion,
                seriesNames: specs.map(\.name)
            )
        } else {
            contentFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: points,
                date: date,
                seriesNames: specs.map(\.name)
            ) { pt, hasher in
                for spec in specs {
                    hasher.combine(spec.value(pt))
                }
            }
        }

        return AccessibleChartDescriptorKey(
            title: title,
            summary: summary,
            pointCount: points.count,
            firstDate: date(first),
            lastDate: date(last),
            seriesCount: specs.count,
            yDomain: yDomain,
            secondaryYDomain: secondaryYDomain,
            bounds: bounds,
            mode: mode,
            dataVersion: dataVersion,
            contentFingerprint: contentFingerprint
        )
    }

    private static func makeSeriesDescriptor<T: Sendable>(
        title: String,
        summary: SummarySource,
        points: [T],
        minPoints: Int,
        date: (T) -> Date,
        yDomain: ClosedRange<Double>?,
        secondaryYDomain: ClosedRange<Double>?,
        bounds: ChartBounds?,
        mode: String?,
        dataVersion: String?,
        accessibilityLabel: String?,
        series specs: [AccessibleSeriesSpec<T>],
        buildDescriptor: @escaping @Sendable (String) -> AccessibleChartDescriptor?
    ) -> LazyAccessibleChartDescriptor? {
        let keySummary: String
        let summaryBuilder: (@Sendable () -> String)?
        switch summary {
        case .eager(let text):
            keySummary = text
            summaryBuilder = nil
        case .deferred(let builder):
            if dataVersion != nil {
                keySummary = ""
                summaryBuilder = builder
            } else {
                keySummary = builder()
                summaryBuilder = nil
            }
        }

        guard let key = makeTimeSeriesKey(
            title: title,
            summary: keySummary,
            points: points,
            minPoints: minPoints,
            date: date,
            yDomain: yDomain,
            secondaryYDomain: secondaryYDomain,
            bounds: bounds,
            mode: mode,
            dataVersion: dataVersion,
            series: specs
        ) else {
            return nil
        }

        return LazyAccessibleChartDescriptor(
            key: key,
            accessibilityLabel: accessibilityLabel,
            summaryBuilder: summaryBuilder
        ) {
            buildDescriptor(summaryBuilder?() ?? keySummary)
        }
    }

    /// Builds a lazy time-series descriptor whose content fingerprint (or O(S) versioned key when
    /// `dataVersion` is supplied), identity key, and deferred `AccessibleChartDescriptor.timeSeries`
    /// builder all derive from a single `[AccessibleSeriesSpec<T>]` list without eagerly calling `dateLabel`.
    static func timeSeries<T: Sendable>(
        title: String,
        summary: String,
        points: [T],
        minPoints: Int = 1,
        date: @escaping @Sendable (T) -> Date,
        dateLabel: @escaping @Sendable (T) -> String,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        yDomain: ClosedRange<Double>? = nil,
        secondaryYDomain: ClosedRange<Double>? = nil,
        additionalAxes: [AccessibleChartNumericAxis] = [],
        bounds: ChartBounds? = nil,
        mode: String? = nil,
        dataVersion: String? = nil,
        accessibilityLabel: String? = nil,
        maxPoints: Int = 60,
        series specs: [AccessibleSeriesSpec<T>]
    ) -> LazyAccessibleChartDescriptor? {
        makeSeriesDescriptor(
            title: title,
            summary: .eager(summary),
            points: points,
            minPoints: minPoints,
            date: date,
            yDomain: yDomain,
            secondaryYDomain: secondaryYDomain ?? additionalAxes.first?.range,
            bounds: bounds,
            mode: mode,
            dataVersion: dataVersion,
            accessibilityLabel: accessibilityLabel,
            series: specs
        ) { resolvedSummary in
            AccessibleChartDescriptor.timeSeries(
                title: title,
                summary: resolvedSummary,
                points: points,
                date: date,
                dateLabel: dateLabel,
                yAxisTitle: yAxisTitle,
                yFormat: yFormat,
                yDomain: yDomain,
                additionalAxes: additionalAxes,
                maxPoints: maxPoints,
                series: specs
            )
        }
    }

    /// Builds a lazy time-series descriptor with deferred summary string formatting.
    /// When `dataVersion` is non-nil, neither `summary` nor per-point hashing runs during creation.
    static func timeSeries<T: Sendable>(
        title: String,
        summary: @escaping @Sendable () -> String,
        points: [T],
        minPoints: Int = 1,
        date: @escaping @Sendable (T) -> Date,
        dateLabel: @escaping @Sendable (T) -> String,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        yDomain: ClosedRange<Double>? = nil,
        secondaryYDomain: ClosedRange<Double>? = nil,
        additionalAxes: [AccessibleChartNumericAxis] = [],
        bounds: ChartBounds? = nil,
        mode: String? = nil,
        dataVersion: String? = nil,
        accessibilityLabel: String? = nil,
        maxPoints: Int = 60,
        series specs: [AccessibleSeriesSpec<T>]
    ) -> LazyAccessibleChartDescriptor? {
        makeSeriesDescriptor(
            title: title,
            summary: .deferred(summary),
            points: points,
            minPoints: minPoints,
            date: date,
            yDomain: yDomain,
            secondaryYDomain: secondaryYDomain ?? additionalAxes.first?.range,
            bounds: bounds,
            mode: mode,
            dataVersion: dataVersion,
            accessibilityLabel: accessibilityLabel,
            series: specs
        ) { resolvedSummary in
            AccessibleChartDescriptor.timeSeries(
                title: title,
                summary: resolvedSummary,
                points: points,
                date: date,
                dateLabel: dateLabel,
                yAxisTitle: yAxisTitle,
                yFormat: yFormat,
                yDomain: yDomain,
                additionalAxes: additionalAxes,
                maxPoints: maxPoints,
                series: specs
            )
        }
    }

    /// Builds a lazy stacked-area descriptor whose content fingerprint (or O(S) versioned key when
    /// `dataVersion` is supplied), identity key, and deferred `AccessibleChartDescriptor.stackedArea`
    /// builder all derive from a single `[AccessibleSeriesSpec<T>]` list without eagerly calling `dateLabel`.
    static func stackedArea<T: Sendable>(
        title: String,
        summary: String,
        points: [T],
        minPoints: Int = 1,
        date: @escaping @Sendable (T) -> Date,
        dateLabel: @escaping @Sendable (T) -> String,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        yDomain: ClosedRange<Double>? = nil,
        bounds: ChartBounds? = nil,
        mode: String? = nil,
        dataVersion: String? = nil,
        accessibilityLabel: String? = nil,
        maxPoints: Int = 60,
        series specs: [AccessibleSeriesSpec<T>]
    ) -> LazyAccessibleChartDescriptor? {
        makeSeriesDescriptor(
            title: title,
            summary: .eager(summary),
            points: points,
            minPoints: minPoints,
            date: date,
            yDomain: yDomain,
            secondaryYDomain: nil,
            bounds: bounds,
            mode: mode,
            dataVersion: dataVersion,
            accessibilityLabel: accessibilityLabel,
            series: specs
        ) { resolvedSummary in
            AccessibleChartDescriptor.stackedArea(
                title: title,
                summary: resolvedSummary,
                points: points,
                date: date,
                dateLabel: dateLabel,
                yAxisTitle: yAxisTitle,
                yFormat: yFormat,
                yDomain: yDomain,
                maxPoints: maxPoints,
                series: specs
            )
        }
    }

    /// Builds a lazy stacked-area descriptor with deferred summary string formatting.
    /// When `dataVersion` is non-nil, neither `summary` nor per-point hashing runs during creation.
    static func stackedArea<T: Sendable>(
        title: String,
        summary: @escaping @Sendable () -> String,
        points: [T],
        minPoints: Int = 1,
        date: @escaping @Sendable (T) -> Date,
        dateLabel: @escaping @Sendable (T) -> String,
        yAxisTitle: String,
        yFormat: AccessibleChartValueFormat,
        yDomain: ClosedRange<Double>? = nil,
        bounds: ChartBounds? = nil,
        mode: String? = nil,
        dataVersion: String? = nil,
        accessibilityLabel: String? = nil,
        maxPoints: Int = 60,
        series specs: [AccessibleSeriesSpec<T>]
    ) -> LazyAccessibleChartDescriptor? {
        makeSeriesDescriptor(
            title: title,
            summary: .deferred(summary),
            points: points,
            minPoints: minPoints,
            date: date,
            yDomain: yDomain,
            secondaryYDomain: nil,
            bounds: bounds,
            mode: mode,
            dataVersion: dataVersion,
            accessibilityLabel: accessibilityLabel,
            series: specs
        ) { resolvedSummary in
            AccessibleChartDescriptor.stackedArea(
                title: title,
                summary: resolvedSummary,
                points: points,
                date: date,
                dateLabel: dateLabel,
                yAxisTitle: yAxisTitle,
                yFormat: yFormat,
                yDomain: yDomain,
                maxPoints: maxPoints,
                series: specs
            )
        }
    }
}

// MARK: - View Modifier

private struct LazyAccessibleChartModifier: ViewModifier {
    let label: String?
    let lazyDescriptor: LazyAccessibleChartDescriptor

    @State private var cachedDescriptor: LazyAccessibleChartDescriptor?
    @State private var cachedLabel: String?

    private var resolvedLabel: String {
        if let label, !label.isEmpty {
            return label
        }
        if cachedDescriptor == lazyDescriptor, let cachedLabel {
            return cachedLabel
        }
        return lazyDescriptor.accessibilityLabel
    }

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(resolvedLabel)
            .accessibilityChartDescriptor(lazyDescriptor)
            .onChange(of: lazyDescriptor, initial: true) { _, newDescriptor in
                cachedDescriptor = newDescriptor
                cachedLabel = (label?.isEmpty == false) ? label : newDescriptor.accessibilityLabel
            }
    }
}

extension View {
    /// Attaches an accessible label and Audio Graphs `AXChartDescriptor` to a chart view.
    /// Collapses raw chart marks/overlays into a single focusable chart element when a descriptor is present.
    @ViewBuilder
    func accessibleChart(
        label: String? = nil,
        descriptor: AccessibleChartDescriptor?
    ) -> some View {
        if let descriptor {
            let resolvedLabel = (label?.isEmpty == false) ? label! : descriptor.accessibilityLabel
            self
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(resolvedLabel)
                .accessibilityChartDescriptor(descriptor)
        } else if let label, !label.isEmpty {
            self.accessibilityLabel(label)
        } else {
            self
        }
    }

    /// Attaches an accessible label and lazily constructed Audio Graphs `AXChartDescriptor` to a chart view.
    /// Collapses raw chart marks/overlays into a single focusable chart element when a descriptor is present.
    @ViewBuilder
    func accessibleChart(
        label: String? = nil,
        lazyDescriptor: LazyAccessibleChartDescriptor?
    ) -> some View {
        if let lazyDescriptor {
            self.modifier(LazyAccessibleChartModifier(label: label, lazyDescriptor: lazyDescriptor))
        } else if let label, !label.isEmpty {
            self.accessibilityLabel(label)
        } else {
            self
        }
    }
}

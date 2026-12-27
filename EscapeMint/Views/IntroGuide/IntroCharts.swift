import SwiftUI
import Charts

// MARK: - Mode Comparison Preloader

@MainActor @Observable
final class ModeComparisonPreloader {
    static let shared = ModeComparisonPreloader()

    var harvestResult: BacktestResult?
    var accumulateResult: BacktestResult?
    private var wantsPreload = false
    private var isComputing = false
    private var computeTask: Task<Void, Never>?
    private let cache: BacktestCache

    var isHistoricalDataLoaded: Bool {
        cache.isHistoricalDataLoaded
    }

    init(cache: BacktestCache = .shared) {
        self.cache = cache
    }

    func preload() {
        wantsPreload = true
        runIfDataReady()
    }

    /// Called when BacktestCache finishes loading historical data
    func onHistoricalDataLoaded() {
        guard wantsPreload else { return }
        runIfDataReady()
    }

    private func runIfDataReady() {
        guard harvestResult == nil || accumulateResult == nil else { return }
        guard !isComputing, cache.isHistoricalDataLoaded else { return }
        isComputing = true

        var harvestCfg = BacktestConfig()
        harvestCfg.spxlPct = 0; harvestCfg.vtiPct = 0; harvestCfg.brgnxPct = 0
        harvestCfg.tqqqPct = 1.0; harvestCfg.btcPct = 0; harvestCfg.gldPct = 0; harvestCfg.slvPct = 0
        harvestCfg.targetAPY = 0.52; harvestCfg.accumulate = false; harvestCfg.inputMax = 350

        var accCfg = BacktestConfig()
        accCfg.spxlPct = 0; accCfg.vtiPct = 0; accCfg.brgnxPct = 0
        accCfg.tqqqPct = 1.0; accCfg.btcPct = 0; accCfg.gldPct = 0; accCfg.slvPct = 0
        accCfg.targetAPY = 0.20; accCfg.accumulate = true

        let hCfg = harvestCfg
        let aCfg = accCfg
        let hist = cache.historicalData
        computeTask = Task { [weak self] in
            let (harvest, accumulate) = await Task.detached(priority: .userInitiated) {
                let h = runBacktest(config: hCfg, historicalData: hist)
                let a = runBacktest(config: aCfg, historicalData: hist)
                return (h, a)
            }.value
            guard let self else { return }
            self.harvestResult = harvest
            self.accumulateResult = accumulate
            self.isComputing = false
            self.computeTask = nil
        }
    }

    #if DEBUG
    func waitForCompletionForTesting() async {
        await computeTask?.value
    }
    #endif
}

// MARK: - Shared Data & Helpers

private struct GrowthPoint: Identifiable {
    let id: Int
    let year: Int
    let value: Double
}

private struct DualLinePoint: Identifiable {
    let id: Int
    let x: Double
    let straight: Double
    let volatile: Double
}

private struct PriceTargetPoint: Identifiable {
    let id: Int
    let x: Double
    let price: Double
    let target: Double
}

private struct BuySellBadge: Identifiable {
    let id: Int
    let x: Double
    let price: Double
    let isBuy: Bool
}

private struct LeveragePoint: DateIdentifiable {
    let id: Int
    let date: String
    let parsedDate: Date
    let brgnx: Double
    let spxl: Double
    var dateValue: Date { parsedDate }
}

private let yearFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy"
    f.locale = Locale(identifier: "en_US_POSIX")
    return f
}()

/// Cached historical data — loaded once from disk, shared across all intro charts

/// Shared price/target sample data used by TraditionalDCAChart and BuySellZonesChart
/// Uses 200 points for smooth step-based area fills
private let sharedPriceTargetData: (data: [PriceTargetPoint], yMin: Double, yMax: Double) = {
    var pts: [PriceTargetPoint] = []
    let points = 120
    for i in 0...points {
        let progress = Double(i) / Double(points)
        let x = progress * 60.0
        let target = 100.0 * pow(1.20, progress * 2.0)
        let wave1 = sin(progress * .pi * 4) * 25
        let wave2 = sin(progress * .pi * 7) * 15
        let price = target + wave1 + wave2
        pts.append(PriceTargetPoint(id: i, x: x, price: price, target: target))
    }
    let allValues = pts.flatMap { [$0.price, $0.target] }
    return (pts, (allValues.min() ?? 0) * 0.85, (allValues.max() ?? 200) * 1.1)
}()

/// Line marks only (no AreaMark — fills drawn via Canvas in chartBackground)
@ChartContentBuilder
private func priceTargetLines(_ visible: [PriceTargetPoint]) -> some ChartContent {
    ForEach(visible) { point in
        LineMark(x: .value("X", point.x), y: .value("TargetLine", point.target), series: .value("Series", "Target"))
            .foregroundStyle(Color.orange)
            .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 5]))
            .interpolationMethod(.monotone)
        LineMark(x: .value("X", point.x), y: .value("PriceLine", point.price), series: .value("Series", "Price"))
            .foregroundStyle(Color.textPrimary)
            .lineStyle(StrokeStyle(lineWidth: 2.5))
            .interpolationMethod(.monotone)
    }
}

/// Draws buy (green) and sell (configurable color) zone fills using Canvas, aligned to the chart plot area
private func zoneBackground(proxy: ChartProxy, data: [PriceTargetPoint], visibleCount: Int, sellColor: Color, showBuyZone: Bool = true, xDomain: ClosedRange<Double>, yDomain: ClosedRange<Double>) -> some View {
    GeometryReader { geo in
        if let plotFrame = proxy.plotFrame {
            let plotArea = geo[plotFrame]
            Canvas { context, _ in
                let visible = Array(data.prefix(visibleCount))
                guard visible.count >= 2 else { return }

                func sx(_ x: Double) -> CGFloat {
                    let span = xDomain.upperBound - xDomain.lowerBound
                    return CGFloat((x - xDomain.lowerBound) / span) * plotArea.width + plotArea.origin.x
                }
                func sy(_ y: Double) -> CGFloat {
                    let span = yDomain.upperBound - yDomain.lowerBound
                    return plotArea.origin.y + plotArea.height - CGFloat((y - yDomain.lowerBound) / span) * plotArea.height
                }

                var buyPath = Path()
                var sellPath = Path()

                for i in 0..<visible.count - 1 {
                    let p0 = visible[i], p1 = visible[i + 1]
                    let d0 = p0.price - p0.target, d1 = p1.price - p1.target

                    if d0 * d1 >= 0 {
                        var trap = Path()
                        trap.move(to: CGPoint(x: sx(p0.x), y: sy(p0.target)))
                        trap.addLine(to: CGPoint(x: sx(p0.x), y: sy(p0.price)))
                        trap.addLine(to: CGPoint(x: sx(p1.x), y: sy(p1.price)))
                        trap.addLine(to: CGPoint(x: sx(p1.x), y: sy(p1.target)))
                        trap.closeSubpath()
                        if d0 >= 0 { sellPath.addPath(trap) }
                        else { buyPath.addPath(trap) }
                    } else {
                        let t = d0 / (d0 - d1)
                        let cx = p0.x + t * (p1.x - p0.x)
                        let cy = p0.target + t * (p1.target - p0.target)

                        var tri0 = Path()
                        tri0.move(to: CGPoint(x: sx(p0.x), y: sy(p0.target)))
                        tri0.addLine(to: CGPoint(x: sx(p0.x), y: sy(p0.price)))
                        tri0.addLine(to: CGPoint(x: sx(cx), y: sy(cy)))
                        tri0.closeSubpath()
                        if d0 >= 0 { sellPath.addPath(tri0) } else { buyPath.addPath(tri0) }

                        var tri1 = Path()
                        tri1.move(to: CGPoint(x: sx(cx), y: sy(cy)))
                        tri1.addLine(to: CGPoint(x: sx(p1.x), y: sy(p1.price)))
                        tri1.addLine(to: CGPoint(x: sx(p1.x), y: sy(p1.target)))
                        tri1.closeSubpath()
                        if d1 >= 0 { sellPath.addPath(tri1) } else { buyPath.addPath(tri1) }
                    }
                }

                if showBuyZone {
                    context.fill(buyPath, with: .color(.mint.opacity(0.35)))
                    var buyCtx = context
                    buyCtx.clip(to: buyPath)
                    var hatch = Path()
                    let step: CGFloat = 8
                    var x = plotArea.minX - plotArea.height
                    while x < plotArea.maxX + plotArea.height {
                        hatch.move(to: CGPoint(x: x, y: plotArea.maxY))
                        hatch.addLine(to: CGPoint(x: x + plotArea.height, y: plotArea.minY))
                        x += step
                    }
                    buyCtx.stroke(hatch, with: .color(.mint.opacity(0.75)), lineWidth: 1)
                    context.stroke(buyPath, with: .color(.mint), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
                context.fill(sellPath, with: .color(sellColor.opacity(0.35)))
                var sellCtx = context
                sellCtx.clip(to: sellPath)
                var sellHatch = Path()
                let sellStep: CGFloat = 8
                var sxStart = plotArea.minX - plotArea.height
                while sxStart < plotArea.maxX + plotArea.height {
                    sellHatch.move(to: CGPoint(x: sxStart, y: plotArea.minY))
                    sellHatch.addLine(to: CGPoint(x: sxStart + plotArea.height, y: plotArea.maxY))
                    sxStart += sellStep
                }
                sellCtx.stroke(sellHatch, with: .color(sellColor.opacity(0.75)), lineWidth: 1)
                context.stroke(sellPath, with: .color(sellColor), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
            }
        }
    }
    .accessibilityHidden(true)
}

/// Finds local minima (BUY) and maxima (SELL) relative to target line
private func findBuySellBadges(in data: [PriceTargetPoint]) -> [BuySellBadge] {
    var found: [BuySellBadge] = []
    var badgeId = 0
    for i in 3..<(data.count - 3) {
        let price = data[i].price, target = data[i].target
        let prev = data[i - 1].price, next = data[i + 1].price
        if price < target && price < prev && price < next && (target - price) > 5 {
            found.append(BuySellBadge(id: badgeId, x: Double(i), price: price, isBuy: true))
            badgeId += 1
        }
        if price > target && price > prev && price > next && (price - target) > 5 {
            found.append(BuySellBadge(id: badgeId, x: Double(i), price: price, isBuy: false))
            badgeId += 1
        }
    }
    return found.count > 6 ? found.enumerated().filter { $0.offset % 2 == 0 }.map(\.element) : found
}

/// Renders BUY/SELL badge labels positioned on the chart
@ViewBuilder
private func badgeOverlay(badges: [BuySellBadge], data: [PriceTargetPoint], visibleCount: Int, proxy: ChartProxy, geo: GeometryProxy) -> some View {
    if let plotFrame = proxy.plotFrame {
        let plotArea = geo[plotFrame]
        ForEach(badges.filter { $0.x < Double(visibleCount) }) { badge in
            let pt = data[Int(badge.x)]
            if let xPos = proxy.position(forX: pt.x),
               let yPos = proxy.position(forY: pt.price) {
                Text(badge.isBuy ? "BUY" : "SELL")
                    .font(.caption2).fontWeight(.bold)
                    .foregroundStyle(.onAccentFill)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(badge.isBuy ? Color.accentFill : Color.destructiveFill)
                    .clipShape(.rect(cornerRadius: 3))
                    .position(x: plotArea.origin.x + xPos,
                              y: plotArea.origin.y + yPos + (badge.isBuy ? 16 : -16))
                    .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - Intro chart axes
// The intro/illustrative charts use whole-dollar labels (no thousands separators,
// optional "K" compaction) — distinct from the shared `emCurrencyAxis` which formats
// real fund values. These two builders are the single source for all intro axes.

/// Whole-dollar leading Y-axis ("$420"), no comma formatting.
@AxisContentBuilder
private func introDollarAxis() -> some AxisContent {
    AxisMarks(position: .leading) { value in
        AxisValueLabel {
            if let v = value.as(Double.self) {
                Text("$\(Int(v))").font(.caption2).foregroundStyle(.textMuted)
            }
        }
    }
}

/// Compact-thousands leading Y-axis ("$12K"), falling back to whole dollars below 1000.
/// `desiredCount`/`labelFont` let the side-by-side mode-comparison charts reuse it with
/// fewer, smaller ticks.
@AxisContentBuilder
private func introKAxis(desiredCount: Int = 0, labelFont: Font = .caption2) -> some AxisContent {
    let values: AxisMarkValues = desiredCount > 0 ? .automatic(desiredCount: desiredCount) : .automatic
    AxisMarks(position: .leading, values: values) { value in
        AxisValueLabel {
            if let v = value.as(Double.self) {
                if v >= 1000 {
                    Text("$\(Int(v / 1000))K").font(labelFont).foregroundStyle(.textMuted)
                } else {
                    Text("\(Int(v))").font(labelFont).foregroundStyle(.textMuted)
                }
            }
        }
    }
}

// MARK: - Market Growth Chart (Step 2)

struct MarketGrowthChart: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animationProgress: Double = 0

    private let data: [GrowthPoint]
    private let chartDescriptor: AccessibleChartDescriptor?

    init() {
        var pts: [GrowthPoint] = []
        var value = 100.0
        for i in 0...20 {
            pts.append(GrowthPoint(id: i, year: 2005 + i, value: value))
            value *= 1.10
        }
        self.data = pts
        let endValue = pts.last?.value ?? 673
        let summary = "$100 invested growing at 10% annually from 2005 to 2025, ending at $\(Int(endValue.rounded()))."
        self.chartDescriptor = AccessibleChartDescriptor.numericSeries(
            title: "Market Growth",
            summary: summary,
            points: pts,
            xAxisTitle: "Year",
            xIsYear: true,
            x: { Double($0.year) },
            xLabel: { "\($0.year)" },
            xDomain: 2005...2025,
            yAxisTitle: "Value",
            yFormat: .wholeDollar,
            yDomain: 0...(endValue * 1.1),
            series: [
                AccessibleSeriesSpec(name: "Value", value: \.value)
            ]
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("$100 invested growing at 10% annually")
                .font(.caption).foregroundStyle(.textMuted)
                .frame(maxWidth: .infinity, alignment: .center)

            let visibleCount = max(1, Int(animationProgress * Double(data.count)))
            let visible = Array(data.prefix(visibleCount))

            Chart(visible) { point in
                AreaMark(x: .value("Year", point.year), y: .value("Value", point.value))
                    .foregroundStyle(Color.mint.opacity(0.15))
                    .interpolationMethod(.linear)
                LineMark(x: .value("Year", point.year), y: .value("Value", point.value))
                    .foregroundStyle(Color.mint)
                    .lineStyle(StrokeStyle(lineWidth: 3))
                    .interpolationMethod(.monotone)
            }
            .chartYScale(domain: 0...(data.last?.value ?? 700) * 1.1)
            .chartXScale(domain: 2005...2025)
            .chartXAxis {
                AxisMarks(values: .stride(by: 5)) { value in
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text("\(v)").font(.caption2).foregroundStyle(.textMuted)
                        }
                    }
                }
            }
            .chartYAxis { introDollarAxis() }
            .frame(height: 220)
            .accessibleChart(descriptor: chartDescriptor)

            if visibleCount >= data.count {
                Text("$\(Int(data.last?.value ?? 0))")
                    .font(.caption).fontWeight(.bold).foregroundStyle(.mint)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(.opacity)
            }
        }
        .introCardStyle()
        .task {
            if reduceMotion { animationProgress = 1.0 }
            else { withAnimation(.easeInOut(duration: 2.0)) { animationProgress = 1.0 } }
        }
    }
}

// MARK: - Volatility Comparison Chart (Step 3)

struct VolatilityComparisonChart: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animationProgress: Double = 0

    private let data: [DualLinePoint]
    private let yMin: Double
    private let yMax: Double
    private let chartDescriptor: AccessibleChartDescriptor?

    init() {
        var pts: [DualLinePoint] = []
        let points = 100
        for i in 0...points {
            let progress = Double(i) / Double(points)
            let straight = 100.0 * pow(1.10, progress * 5.0)
            let wave1 = sin(progress * .pi * 8) * 30 * sin(progress * .pi)
            let wave2 = sin(progress * .pi * 15) * 10
            var volatile = straight + wave1 + wave2
            if i == points { volatile = straight }
            pts.append(DualLinePoint(id: i, x: Double(i), straight: straight, volatile: volatile))
        }
        self.data = pts
        let allValues = pts.flatMap { [$0.straight, $0.volatile] }
        let computedYMin = (allValues.min() ?? 0) * 0.9
        let computedYMax = (allValues.max() ?? 200) * 1.1
        self.yMin = computedYMin
        self.yMax = computedYMax

        let startVal = Int((pts.first?.straight ?? 100).rounded())
        let endVal = Int((pts.last?.straight ?? 161).rounded())
        let minVolatile = Int((pts.map(\.volatile).min() ?? 100).rounded())
        let maxVolatile = Int((pts.map(\.volatile).max() ?? 161).rounded())
        let summary = "Same destination, different journey. Expected 10% growth moves smoothly from $\(startVal) to $\(endVal), while Reality fluctuates between $\(minVolatile) and $\(maxVolatile) before finishing at $\(endVal)."
        self.chartDescriptor = AccessibleChartDescriptor.numericSeries(
            title: "Volatility Comparison",
            summary: summary,
            points: pts,
            xAxisTitle: "Progress",
            x: \.x,
            xLabel: { "Step \(Int($0.x.rounded()))" },
            xDomain: 0...100,
            yAxisTitle: "Value",
            yFormat: .wholeDollar,
            yDomain: computedYMin...computedYMax,
            series: [
                AccessibleSeriesSpec(name: "Expected (10%)", value: \.straight),
                AccessibleSeriesSpec(name: "Reality", value: \.volatile),
            ]
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Same destination, different journey")
                .font(.caption).foregroundStyle(.textMuted)
                .frame(maxWidth: .infinity, alignment: .center)

            let visibleCount = max(1, Int(animationProgress * Double(data.count)))
            let visible = Array(data.prefix(visibleCount))

            Chart {
                ForEach(visible) { point in
                    AreaMark(x: .value("X", point.x), y: .value("RealityFill", point.volatile))
                        .foregroundStyle(Color.mint.opacity(0.1))
                        .interpolationMethod(.linear)
                    LineMark(x: .value("X", point.x), y: .value("Expected", point.straight), series: .value("Series", "Expected"))
                        .foregroundStyle(Color.textMuted)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 5]))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("X", point.x), y: .value("Reality", point.volatile), series: .value("Series", "Reality"))
                        .foregroundStyle(Color.mint)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .interpolationMethod(.monotone)
                }
            }
            .chartXAxis(.hidden)
            .chartXScale(domain: 0...100)
            .chartYScale(domain: yMin...yMax)
            .chartYAxis { introDollarAxis() }
            .chartLegend(.hidden)
            .frame(height: 220)
            .accessibleChart(descriptor: chartDescriptor)

            FlowLayout(spacing: 16, lineSpacing: 4, alignment: .center) {
                LegendLine(color: .textMuted, style: .dashed, label: "Expected (10%)")
                LegendLine(color: .mint, style: .solid, label: "Reality")
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .introCardStyle()
        .task {
            if reduceMotion { animationProgress = 1.0 }
            else { withAnimation(.easeInOut(duration: 2.5)) { animationProgress = 1.0 } }
        }
    }
}

// MARK: - Shared Price/Target Zone Chart (Steps 4, 5, 6, 8)

private struct PriceTargetZoneChart<Legend: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animationProgress: Double = 0

    let subtitle: String
    let badges: [BuySellBadge]
    let sellColor: Color
    var showBuyZone: Bool = true
    let chartDescriptor: AccessibleChartDescriptor?
    @ViewBuilder let legend: () -> Legend

    var body: some View {
        let shared = sharedPriceTargetData
        let data = shared.data
        let yMin = shared.yMin
        let yMax = shared.yMax

        VStack(alignment: .leading, spacing: 8) {
            Text(subtitle)
                .font(.caption).foregroundStyle(.textMuted)
                .frame(maxWidth: .infinity, alignment: .center)

            let visibleCount = max(1, Int(animationProgress * Double(data.count)))
            let visible = Array(data.prefix(visibleCount))

            Chart { priceTargetLines(visible) }
            .chartXAxis(.hidden)
            .chartXScale(domain: 0...60)
            .chartYScale(domain: yMin...yMax)
            .chartYAxis { introDollarAxis() }
            .chartLegend(.hidden)
            .chartBackground { proxy in
                zoneBackground(proxy: proxy, data: data, visibleCount: visibleCount, sellColor: sellColor,
                               showBuyZone: showBuyZone, xDomain: 0...60, yDomain: yMin...yMax)
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    badgeOverlay(badges: badges, data: data, visibleCount: visibleCount, proxy: proxy, geo: geo)
                }
                .accessibilityHidden(true)
            }
            .frame(height: 220)
            .accessibleChart(descriptor: chartDescriptor)

            FlowLayout(spacing: 16, lineSpacing: 4, alignment: .center) {
                legend()
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .introCardStyle()
        .task {
            if reduceMotion { animationProgress = 1.0 }
            else { withAnimation(.easeInOut(duration: 2.5)) { animationProgress = 1.0 } }
        }
    }
}

// MARK: - Traditional DCA Chart (Step 4)

struct TraditionalDCAChart: View {
    private let buyPoints: [BuySellBadge]
    private let chartDescriptor: AccessibleChartDescriptor?

    init() {
        let shared = sharedPriceTargetData
        // Place BUY badges at evenly-spaced x positions across the chart
        let targetXs: [Double] = [5, 15, 25, 35, 45, 55]
        let computedBuyPoints: [BuySellBadge] = targetXs.enumerated().compactMap { idx, targetX in
            // Find the data point closest to this x position
            guard let pt = shared.data.min(by: { abs($0.x - targetX) < abs($1.x - targetX) }) else { return nil }
            return BuySellBadge(id: idx, x: Double(pt.id), price: pt.price, isBuy: true)
        }
        self.buyPoints = computedBuyPoints

        let zones = analyzePriceTargetZones(points: shared.data.map { ($0.x, $0.price, $0.target) })
        let buySignalPoints: [AccessibleChartPoint] = computedBuyPoints.map { badge in
            let pt = shared.data[Int(badge.x)]
            return AccessibleChartPoint(
                x: pt.x,
                y: pt.price,
                label: "Buy signal at period \(Int(pt.x.rounded())): \(AccessibleChartValueFormat.wholeDollar.format(pt.price))"
            )
        }
        let summary = "Traditional DCA: always buying, never selling. \(computedBuyPoints.count) scheduled buy signals and 0 sell signals across \(zones.sellZones.count) missed sell opportunity zones above target (periods \(zones.formattedIntervals(zones.sellZones))) and \(zones.buyZones.count) below-target zones (periods \(zones.formattedIntervals(zones.buyZones)))."
        self.chartDescriptor = AccessibleChartDescriptor.numericSeries(
            title: "Traditional DCA",
            summary: summary,
            points: shared.data,
            xAxisTitle: "Period",
            x: \.x,
            xLabel: { "Period \(Int($0.x.rounded()))" },
            xDomain: 0...60,
            yAxisTitle: "Price",
            yFormat: .wholeDollar,
            yDomain: shared.yMin...shared.yMax,
            series: [
                AccessibleSeriesSpec(name: "Price", value: \.price),
                AccessibleSeriesSpec(name: "Target", value: \.target),
            ],
            discreteSeries: [
                AccessibleChartSeries(name: "Buy Signals", isContinuous: false, points: buySignalPoints)
            ]
        )
    }

    var body: some View {
        PriceTargetZoneChart(
            subtitle: "Traditional DCA: Always buying, never selling",
            badges: buyPoints,
            sellColor: .orange,
            showBuyZone: false,
            chartDescriptor: chartDescriptor
        ) {
            LegendAreaSwatch(color: .orange, label: "Missed sell opportunity", dash: [5, 3], hatch: .backSlash)
            LegendLine(color: .orange, style: .dashed, label: "Target growth")
        }
    }
}

// MARK: - Buy/Sell Zones Chart (Steps 5, 6, 8)

struct BuySellZonesChart: View {
    private let badges: [BuySellBadge]
    private let chartDescriptor: AccessibleChartDescriptor?

    init() {
        let shared = sharedPriceTargetData
        let computedBadges = findBuySellBadges(in: shared.data)
        self.badges = computedBadges

        let zones = analyzePriceTargetZones(points: shared.data.map { ($0.x, $0.price, $0.target) })
        let buySignalPoints: [AccessibleChartPoint] = computedBadges.filter(\.isBuy).map { badge in
            let pt = shared.data[Int(badge.x)]
            return AccessibleChartPoint(
                x: pt.x,
                y: pt.price,
                label: "Buy signal at period \(Int(pt.x.rounded())): \(AccessibleChartValueFormat.wholeDollar.format(pt.price))"
            )
        }
        let sellSignalPoints: [AccessibleChartPoint] = computedBadges.filter { !$0.isBuy }.map { badge in
            let pt = shared.data[Int(badge.x)]
            return AccessibleChartPoint(
                x: pt.x,
                y: pt.price,
                label: "Sell signal at period \(Int(pt.x.rounded())): \(AccessibleChartValueFormat.wholeDollar.format(pt.price))"
            )
        }
        let summary = "Buy low, sell high automatically. \(zones.buyZones.count) buy zones below target (periods \(zones.formattedIntervals(zones.buyZones))) with \(buySignalPoints.count) buy signals, and \(zones.sellZones.count) sell zones above target (periods \(zones.formattedIntervals(zones.sellZones))) with \(sellSignalPoints.count) sell signals."
        self.chartDescriptor = AccessibleChartDescriptor.numericSeries(
            title: "Buy and Sell Zones",
            summary: summary,
            points: shared.data,
            xAxisTitle: "Period",
            x: \.x,
            xLabel: { "Period \(Int($0.x.rounded()))" },
            xDomain: 0...60,
            yAxisTitle: "Price",
            yFormat: .wholeDollar,
            yDomain: shared.yMin...shared.yMax,
            series: [
                AccessibleSeriesSpec(name: "Price", value: \.price),
                AccessibleSeriesSpec(name: "Target", value: \.target),
            ],
            discreteSeries: [
                AccessibleChartSeries(name: "Buy Signals", isContinuous: false, points: buySignalPoints),
                AccessibleChartSeries(name: "Sell Signals", isContinuous: false, points: sellSignalPoints),
            ]
        )
    }

    var body: some View {
        PriceTargetZoneChart(
            subtitle: "Buy low, sell high — automatically",
            badges: badges,
            sellColor: .red,
            chartDescriptor: chartDescriptor
        ) {
            LegendAreaSwatch(color: .mint, label: "Buy zone (below target)", dash: [2, 2], hatch: .forwardSlash)
            LegendAreaSwatch(color: .red, label: "Sell zone (above target)", dash: [5, 3], hatch: .backSlash)
        }
    }
}

// MARK: - Leverage Comparison Chart (Step 10)

struct LeverageComparisonChart: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var animationProgress: Double = 0
    @State private var viewMode: LeverageViewMode = .price
    @State private var cachedPriceData: [LeveragePoint] = []
    @State private var cachedDcaData: [LeveragePoint] = []

    enum LeverageViewMode: String, CaseIterable {
        case price = "Price"
        case dca = "$100/wk DCA"
    }

    private var chartData: [LeveragePoint] {
        sampleArray(viewMode == .price ? cachedPriceData : cachedDcaData, maxPoints: 80)
    }

    private func yRange(for data: [LeveragePoint]) -> ClosedRange<Double> {
        let allValues = data.flatMap { [$0.brgnx, $0.spxl] }
        let minVal = viewMode == .price ? 0 : (allValues.min() ?? 0) * 0.9
        let maxVal = (allValues.max() ?? 200) * 1.1
        return minVal...maxVal
    }

    private var viewModePicker: some View {
        Picker("View", selection: $viewMode) {
            ForEach(LeverageViewMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    viewModePicker.pickerStyle(.menu)
                } else {
                    ViewThatFits(in: .horizontal) {
                        viewModePicker
                            .pickerStyle(.segmented)
                            .fixedSize(horizontal: true, vertical: false)

                        viewModePicker
                            .pickerStyle(.menu)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            Text(viewMode == .price ? "Price: Normalized to 100 at start" : "DCA: $100/week invested")
                .font(.caption).foregroundStyle(.textMuted)
                .frame(maxWidth: .infinity, alignment: .center)

            let fullData = viewMode == .price ? cachedPriceData : cachedDcaData
            let fullRange = yRange(for: fullData)
            let sampled = chartData
            let visibleCount = max(1, Int(animationProgress * Double(sampled.count)))
            let visible = Array(sampled.prefix(visibleCount))

            // Compute fixed x-scale from full data so axis doesn't shift during animation
            let xDomain: ClosedRange<Date> = {
                let dates = fullData.map(\.dateValue)
                let minDate = dates.min() ?? Date()
                let maxDate = dates.max() ?? Date()
                return minDate...maxDate
            }()

            let descriptor: LazyAccessibleChartDescriptor? = {
                guard !sampled.isEmpty, let first = sampled.first, let last = sampled.last else { return nil }
                let mode = viewMode
                let yFmt: AccessibleChartValueFormat = mode == .price ? .number(decimals: 1) : .wholeDollar
                let chartTitle = mode == .price ? "Leverage Comparison (Price)" : "Leverage Comparison ($100/wk DCA)"
                let axisTitle = mode == .price ? "Normalized Price" : "Portfolio Value"
                let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Final BRGNX \(yFmt.format(last.brgnx)), SPXL \(yFmt.format(last.spxl))."
                let contentFingerprint = AccessibleChartContentFingerprint.timeSeries(
                    points: sampled,
                    date: \.dateValue,
                    seriesNames: ["BRGNX (Russell 1000)", "SPXL (3x leveraged)"]
                ) { pt, hasher in
                    hasher.combine(pt.brgnx)
                    hasher.combine(pt.spxl)
                }
                let key = AccessibleChartDescriptorKey(
                    title: chartTitle,
                    summary: summary,
                    pointCount: sampled.count,
                    firstDate: first.dateValue,
                    lastDate: last.dateValue,
                    seriesCount: 2,
                    yDomain: fullRange,
                    mode: mode.rawValue,
                    contentFingerprint: contentFingerprint
                )
                return LazyAccessibleChartDescriptor(key: key) {
                    AccessibleChartDescriptor.timeSeries(
                        title: chartTitle,
                        summary: summary,
                        points: sampled,
                        date: \.dateValue,
                        dateLabel: { formatTooltipDate($0.date) },
                        yAxisTitle: axisTitle,
                        yFormat: yFmt,
                        yDomain: fullRange,
                        series: [
                            AccessibleSeriesSpec(name: "BRGNX (Russell 1000)", value: \.brgnx),
                            AccessibleSeriesSpec(name: "SPXL (3x leveraged)", value: \.spxl),
                        ]
                    )
                }
            }()

            Chart {
                ForEach(visible) { point in
                    let date = point.dateValue
                    LineMark(x: .value("Date", date), y: .value("BRGNX", point.brgnx), series: .value("Series", "BRGNX"))
                        .foregroundStyle(Color.blue).lineStyle(ChartSeriesStyle.solid.strokeStyle).interpolationMethod(.monotone)
                    LineMark(x: .value("Date", date), y: .value("SPXL", point.spxl), series: .value("Series", "SPXL"))
                        .foregroundStyle(Color.mint).lineStyle(ChartSeriesStyle.dashed.strokeStyle).interpolationMethod(.monotone)
                }
            }
            .chartXAxis { emDateAxisTemporal() }
            .chartXScale(domain: xDomain)
            .chartYScale(domain: fullRange)
            .chartYAxis { introKAxis() }
            .chartLegend(.hidden)
            .frame(height: 220)
            .accessibleChart(
                label: descriptor?.accessibilityLabel ?? "Leverage Comparison. Loading historical data.",
                lazyDescriptor: descriptor
            )

            FlowLayout(spacing: 16, lineSpacing: 4, alignment: .center) {
                LegendLine(color: .blue, style: .solid, label: "BRGNX (Russell 1000)")
                LegendLine(color: .mint, style: .dashed, label: "SPXL (3x leveraged)")
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .introCardStyle()
        .task {
            if BacktestCache.shared.isHistoricalDataLoaded {
                computeLeverageData()
                if reduceMotion { animationProgress = 1.0 }
                else { withAnimation(.easeInOut(duration: 2.0)) { animationProgress = 1.0 } }
            }
        }
        .onChange(of: BacktestCache.shared.isHistoricalDataLoaded) { _, loaded in
            if loaded {
                computeLeverageData()
                animationProgress = 0
                if reduceMotion { animationProgress = 1.0 }
                else { withAnimation(.easeInOut(duration: 2.0)) { animationProgress = 1.0 } }
            }
        }
        .onChange(of: viewMode) { _, _ in
            animationProgress = 0
            if reduceMotion { animationProgress = 1.0 }
            else { withAnimation(.easeInOut(duration: 2.0)) { animationProgress = 1.0 } }
        }
    }

    private func computeLeverageData() {
        let hist = BacktestCache.shared.historicalData
        guard let brgnx = hist["BRGNX"], let spxl = hist["SPXL"] else { return }
        let spxlByDate = Dictionary(uniqueKeysWithValues: spxl.prices.map { ($0.date, $0.value) })
        let brgnxStart = brgnx.prices.first?.value ?? 1
        let spxlStart = spxl.prices.first?.value ?? 1

        var pricePoints: [LeveragePoint] = []
        var dcaPoints: [LeveragePoint] = []
        var brgnxShares = 0.0, spxlShares = 0.0
        let weekly = 100.0

        for (i, bp) in brgnx.prices.enumerated() {
            guard let sv = spxlByDate[bp.date] else { continue }
            let parsed = parseISODate(bp.date, fallback: .distantPast)
            pricePoints.append(LeveragePoint(id: i, date: bp.date, parsedDate: parsed,
                brgnx: (bp.value / brgnxStart) * 100, spxl: (sv / spxlStart) * 100))
            brgnxShares += weekly / bp.value
            spxlShares += weekly / sv
            dcaPoints.append(LeveragePoint(id: i, date: bp.date, parsedDate: parsed,
                brgnx: brgnxShares * bp.value, spxl: spxlShares * sv))
        }
        cachedPriceData = pricePoints
        cachedDcaData = dcaPoints
    }
}

// MARK: - Mode Comparison Chart (Step 7)

struct ModeComparisonChart: View {
    var preloader: ModeComparisonPreloader
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var chartMinHeight: CGFloat = 180

    var body: some View {
        VStack(spacing: 12) {
            if let harvest = preloader.harvestResult, let accumulate = preloader.accumulateResult {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 12) {
                        modeChart(result: harvest, targetAPY: 0.52, title: "Harvest Mode (TQQQ)", color: .mint)
                        modeChart(result: accumulate, targetAPY: 0.20, title: "Accumulate Mode (TQQQ)", color: .infoText)
                    }
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        modeChart(result: harvest, targetAPY: 0.52, title: "Harvest Mode (TQQQ)", color: .mint)
                        modeChart(result: accumulate, targetAPY: 0.20, title: "Accumulate Mode (TQQQ)", color: .infoText)
                    }
                }

                FlowLayout(spacing: 12, lineSpacing: 4, alignment: .center) {
                    LegendLine(color: .orange, style: .solid, label: "Value")
                    LegendLine(color: .investedPurple, style: .dotted, label: "Invested")
                    LegendLine(color: .mint, style: .dashDot, label: "Cash")
                    LegendLine(color: .cyan, style: .dashed, label: "Target")
                }
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ProgressView("Loading backtest data...")
                    .frame(minHeight: chartMinHeight).frame(maxWidth: .infinity)
            }
        }
        .introCardStyle()
        .task {
            preloader.preload()
        }
        .onChange(of: preloader.isHistoricalDataLoaded) { _, loaded in
            if loaded {
                preloader.onHistoricalDataLoaded()
            }
        }
    }

    @ViewBuilder
    private func modeChart(result: BacktestResult, targetAPY: Double, title: String, color: Color) -> some View {
        let sampled = sampleArray(result.entries, maxPoints: 200)

        let yMax: Double = {
            var m = 0.0
            for e in result.entries { m = max(m, e.equity, e.invested + e.cash, e.expectedTarget) }
            return m * 1.1
        }()

        let descriptor: LazyAccessibleChartDescriptor? = {
            guard !sampled.isEmpty, let first = sampled.first, let last = sampled.last else { return nil }
            let yDomain = sanitizedChartRange(0, yMax)
            let summary = "Target APY \(formatPercent(targetAPY)). From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Final Value \(formatCurrency(last.equity, decimals: 0)), Invested \(formatCurrency(last.invested, decimals: 0)), Cash \(formatCurrency(last.cash, decimals: 0)), Target \(formatCurrency(last.expectedTarget, decimals: 0))."
            let contentFingerprint = AccessibleChartContentFingerprint.timeSeries(
                points: sampled,
                date: \.dateValue,
                seriesNames: ["Value", "Invested", "Cash", "Target"]
            ) { pt, hasher in
                hasher.combine(pt.equity)
                hasher.combine(pt.invested)
                hasher.combine(pt.cash)
                hasher.combine(pt.expectedTarget)
            }
            let key = AccessibleChartDescriptorKey(
                title: title,
                summary: summary,
                pointCount: sampled.count,
                firstDate: first.dateValue,
                lastDate: last.dateValue,
                seriesCount: 4,
                yDomain: yDomain,
                mode: "targetAPY=\(targetAPY)",
                contentFingerprint: contentFingerprint
            )
            return LazyAccessibleChartDescriptor(key: key) {
                AccessibleChartDescriptor.timeSeries(
                    title: title,
                    summary: summary,
                    points: sampled,
                    date: \.dateValue,
                    dateLabel: { formatTooltipDate($0.date) },
                    yAxisTitle: "Value",
                    yFormat: .currency(decimals: 0),
                    yDomain: yDomain,
                    series: [
                        AccessibleSeriesSpec(name: "Value", value: \.equity),
                        AccessibleSeriesSpec(name: "Invested", value: \.invested),
                        AccessibleSeriesSpec(name: "Cash", value: \.cash),
                        AccessibleSeriesSpec(name: "Target", value: \.expectedTarget),
                    ]
                )
            }
        }()

        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption).fontWeight(.bold).foregroundStyle(color)
                .frame(maxWidth: .infinity, alignment: .center)

            Chart {
                ForEach(sampled.indices, id: \.self) { i in
                    let entry = sampled[i]
                    let date = entry.dateValue

                    // Stacked areas: invested (bottom) + cash (top)
                    AreaMark(x: .value("Date", date), y: .value("Amount", entry.invested), stacking: .standard)
                        .foregroundStyle(by: .value("Fill", "Invested"))
                        .interpolationMethod(.linear)
                    AreaMark(x: .value("Date", date), y: .value("Amount", entry.cash), stacking: .standard)
                        .foregroundStyle(by: .value("Fill", "Cash"))
                        .interpolationMethod(.linear)
                    // Distinct boundary strokes for stacked areas
                    LineMark(x: .value("Date", date), y: .value("InvestedTop", entry.invested), series: .value("Series", "InvestedBoundary"))
                        .foregroundStyle(Color.investedPurple)
                        .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", date), y: .value("CashTop", entry.invested + entry.cash), series: .value("Series", "CashBoundary"))
                        .foregroundStyle(Color.mint)
                        .lineStyle(ChartSeriesStyle.dashDot.strokeStyle)
                        .interpolationMethod(.linear)
                    // Target line (dashed cyan)
                    LineMark(x: .value("Date", date), y: .value("Target", entry.expectedTarget), series: .value("Series", "Target"))
                        .foregroundStyle(Color.cyan)
                        .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        .interpolationMethod(.monotone)
                    // Value/equity line (solid orange)
                    LineMark(x: .value("Date", date), y: .value("Value", entry.equity), series: .value("Series", "Value"))
                        .foregroundStyle(Color.orange)
                        .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        .interpolationMethod(.monotone)
                }
            }
            .chartForegroundStyleScale(["Invested": Color.investedPurple, "Cash": Color.green.opacity(0.6)])
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { value in
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(yearFormatter.string(from: date))
                                .font(.caption2).foregroundStyle(.textMuted)
                        }
                    }
                }
            }
            .chartYScale(domain: 0...yMax)
            .chartYAxis { introKAxis(desiredCount: 4) }
            .chartLegend(.hidden)
            .frame(minHeight: chartMinHeight)
            .accessibleChart(
                label: descriptor?.accessibilityLabel ?? title,
                lazyDescriptor: descriptor
            )
        }
    }
}

// MARK: - Path risk chart (Step 11)

struct PathRiskChartPoint: Identifiable, Equatable, Sendable {
    let id: Int
    let date: Date
    let leveraged: Double
    let fallback: Double
    let benchmark: Double
}

@MainActor @Observable
final class PathRiskChartPreloader {
    static let shared = PathRiskChartPreloader()

    var points: [PathRiskChartPoint] = []
    var summary = ""
    private var hasCompleted = false
    private var isComputing = false
    private var computeTask: Task<Void, Never>?
    private let libraryLoader: @Sendable () -> PathRiskLibrary?

    init(libraryLoader: @escaping @Sendable () -> PathRiskLibrary? = { loadBundledPathRiskLibrary() }) {
        self.libraryLoader = libraryLoader
    }

    func preload() {
        guard !hasCompleted, !isComputing else { return }
        isComputing = true
        let loader = libraryLoader
        computeTask = Task { [weak self] in
            let (loadedPoints, loadedSummary) = await Task.detached(priority: .userInitiated) {
                Self.buildChartData(using: loader)
            }.value
            guard let self else { return }
            self.points = loadedPoints
            self.summary = loadedSummary
            self.hasCompleted = true
            self.isComputing = false
            self.computeTask = nil
        }
    }

    private nonisolated static func buildChartData(
        using libraryLoader: () -> PathRiskLibrary?
    ) -> ([PathRiskChartPoint], String) {
        let library = libraryLoader()
        let built = library.flatMap { lib in
            lib.scenarios.first { $0.id == "nasdaq-1999-2012" }.flatMap {
                compareLeveragedPath(
                    bars: $0.bars,
                    assumptions: lib.assumptions,
                    includeIRR: false,
                    parseDates: false
                )
            }
        }
        guard let built else {
            return ([], "The 1999–2012 scenario could not be loaded.")
        }
        let sampledLeveraged = sampleArray(built.leveragedOnly.points, maxPoints: 160)
        let fallbackPoints = built.fallback.points
        let benchmarkPoints = built.benchmark.points
        let points = sampledLeveraged.enumerated().compactMap { index, point -> PathRiskChartPoint? in
            let barIndex = point.id
            guard barIndex >= 0,
                  barIndex < fallbackPoints.count,
                  barIndex < benchmarkPoints.count else {
                return nil
            }
            return PathRiskChartPoint(
                id: index,
                date: parseISODate(point.date, fallback: .distantPast),
                leveraged: point.value,
                fallback: fallbackPoints[barIndex].value,
                benchmark: benchmarkPoints[barIndex].value
            )
        }
        let summary = "3x-only ended near \(formatCurrency(built.leveragedOnly.finalValue, decimals: 0)) with a \(formatPercent(built.leveragedOnly.maxDrawdown)) max drawdown. The fallback ended near \(formatCurrency(built.fallback.finalValue, decimals: 0)). VTI ended near \(formatCurrency(built.benchmark.finalValue, decimals: 0)) with a \(formatPercent(built.benchmark.maxDrawdown)) max drawdown."
        return (points, summary)
    }

    #if DEBUG
    func waitForCompletionForTesting() async {
        await computeTask?.value
    }
    #endif
}

struct PathRiskChart: View {
    var preloader: PathRiskChartPreloader = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animationProgress: Double = 0

    var body: some View {
        let points = preloader.points
        let summary = preloader.summary
        VStack(alignment: .leading, spacing: 8) {
            Text("Nasdaq-100, 1999–2012. Same deposits. VTI finished ahead, with about half the drawdown.")
                .font(.caption).foregroundStyle(.textMuted)
                .frame(maxWidth: .infinity, alignment: .center)

            if points.isEmpty {
                Text(summary.isEmpty ? "Loading the 1999–2012 scenario…" : summary)
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                let visibleCount = reduceMotion ? points.count : max(1, Int(animationProgress * Double(points.count)))
                let visible = Array(points.prefix(visibleCount))
                let yMax = (points.map { max($0.leveraged, $0.fallback, $0.benchmark) }.max() ?? 1) * 1.05
                let xDomain = (points.first?.date ?? Date())...(points.last?.date ?? Date())
                let chartPoints = points
                let chartSummary = summary
                let yDomain = sanitizedChartRange(0, yMax)
                let descriptor: LazyAccessibleChartDescriptor? = {
                    let contentFingerprint = AccessibleChartContentFingerprint.timeSeries(
                        points: chartPoints,
                        date: \.date,
                        seriesNames: ["3x only", "1x fallback", "VTI"]
                    ) { pt, hasher in
                        hasher.combine(pt.leveraged)
                        hasher.combine(pt.fallback)
                        hasher.combine(pt.benchmark)
                    }
                    let key = AccessibleChartDescriptorKey(
                        title: "Path Risk Comparison (Nasdaq-100, 1999–2012)",
                        summary: chartSummary,
                        pointCount: chartPoints.count,
                        firstDate: chartPoints.first?.date,
                        lastDate: chartPoints.last?.date,
                        seriesCount: 3,
                        yDomain: yDomain,
                        contentFingerprint: contentFingerprint
                    )
                    return LazyAccessibleChartDescriptor(key: key) {
                        AccessibleChartDescriptor.timeSeries(
                            title: "Path Risk Comparison (Nasdaq-100, 1999–2012)",
                            summary: chartSummary,
                            points: chartPoints,
                            date: \.date,
                            dateLabel: { $0.date.formatted(date: .abbreviated, time: .omitted) },
                            yAxisTitle: "Portfolio Value",
                            yFormat: .currency(decimals: 0),
                            yDomain: yDomain,
                            series: [
                                AccessibleSeriesSpec(name: "3x only", value: \.leveraged),
                                AccessibleSeriesSpec(name: "1x fallback", value: \.fallback),
                                AccessibleSeriesSpec(name: "VTI", value: \.benchmark),
                            ]
                        )
                    }
                }()

                Chart {
                    ForEach(visible) { point in
                        LineMark(x: .value("Date", point.date), y: .value("3x only", point.leveraged), series: .value("Series", "3x only"))
                            .foregroundStyle(Color.orange)
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        LineMark(x: .value("Date", point.date), y: .value("1x fallback", point.fallback), series: .value("Series", "1x fallback"))
                            .foregroundStyle(Color.mint)
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        LineMark(x: .value("Date", point.date), y: .value("VTI", point.benchmark), series: .value("Series", "VTI"))
                            .foregroundStyle(Color.blue)
                            .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                    }
                }
                .chartXScale(domain: xDomain)
                .chartYScale(domain: 0...yMax)
                .chartXAxis { emDateAxisTemporal() }
                .chartYAxis { introKAxis() }
                .chartLegend(.hidden)
                .frame(height: 220)
                .accessibleChart(
                    label: descriptor?.accessibilityLabel ?? summary,
                    lazyDescriptor: descriptor
                )

                FlowLayout(spacing: 16, lineSpacing: 4, alignment: .center) {
                    LegendLine(color: .orange, style: .solid, label: "3x only")
                    LegendLine(color: .mint, style: .dashed, label: "1x fallback")
                    LegendLine(color: .blue, style: .dotted, label: "VTI")
                }
                .frame(maxWidth: .infinity, alignment: .center)

                Text("Yahoo Finance daily closes, retrieved 2026-10-25. The 3x line is simulated from the Nasdaq-100 with a 0.9% yearly fee. VTI uses the same buy amounts. No margin.")
                    .font(.caption2)
                    .foregroundStyle(.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .introCardStyle()
        .task {
            preloader.preload()
            if !preloader.points.isEmpty {
                startAnimation()
            }
        }
        .onChange(of: preloader.points.isEmpty) { _, isEmpty in
            if !isEmpty {
                startAnimation()
            }
        }
    }

    private func startAnimation() {
        guard animationProgress < 1 else { return }
        if reduceMotion {
            animationProgress = 1
        } else {
            withAnimation(.easeInOut(duration: 2.0)) {
                animationProgress = 1
            }
        }
    }
}

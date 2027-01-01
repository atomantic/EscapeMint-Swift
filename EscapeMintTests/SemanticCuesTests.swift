import SwiftUI
import XCTest
@testable import EscapeMint

/// Unit tests for WCAG 2.2 SC 1.4.1 / SC 1.3.1 / SC 4.1.2 always-on semantic cues:
/// - Explicit `MetricTrend` direction semantics and `formatCurrencySigned`
/// - `StatBox` never infers gain/loss from color alone
/// - `MetricCard` exposes tooltips and trend direction to accessibility
/// - `FundCategory` / `CategoryBadge` distinct symbols and labels
/// - `ChartSeriesStyle` distinct stroke dash patterns
/// - `IntroStepState` completed/current/upcoming VoiceOver values
final class SemanticCuesTests: XCTestCase {

    // MARK: - MetricTrend

    func testMetricTrendForValue() {
        XCTAssertEqual(MetricTrend.forValue(125.50), .gain)
        XCTAssertEqual(MetricTrend.forValue(-42.0), .loss)
        XCTAssertEqual(MetricTrend.forValue(0), .neutral)
    }

    func testMetricTrendSymbolsAndAccessibilityWords() {
        XCTAssertNil(MetricTrend.neutral.symbolName)
        XCTAssertNil(MetricTrend.neutral.accessibilityWord)

        XCTAssertEqual(MetricTrend.gain.symbolName, "arrow.up.right")
        XCTAssertEqual(MetricTrend.gain.accessibilityWord, "gain")

        XCTAssertEqual(MetricTrend.loss.symbolName, "arrow.down.right")
        XCTAssertEqual(MetricTrend.loss.accessibilityWord, "loss")

        XCTAssertEqual(MetricTrend.inflow.symbolName, "plus.circle")
        XCTAssertEqual(MetricTrend.inflow.accessibilityWord, "inflow")

        XCTAssertEqual(MetricTrend.outflow.symbolName, "minus.circle")
        XCTAssertEqual(MetricTrend.outflow.accessibilityWord, "outflow")
    }

    // MARK: - formatCurrencySigned

    func testFormatCurrencySigned() {
        XCTAssertTrue(formatCurrencySigned(125.5).hasPrefix("+$"))
        XCTAssertTrue(formatCurrencySigned(-125.5).hasPrefix("-$"))
        XCTAssertEqual(formatCurrencySigned(0), formatCurrency(0))
        XCTAssertTrue(formatCurrencySigned(125.5, decimals: 2).hasPrefix("+$"))
        XCTAssertTrue(formatCurrencySigned(-125.5, decimals: 2).hasPrefix("-$"))
    }

    // MARK: - StatBox Accessibility Semantics

    @MainActor
    func testStatBoxDoesNotInferGainFromColor() {
        // Unsigned red Expenses must announce as outflow, never "gain"
        let expenses = StatBox(label: "Expenses", value: "$120", color: .red, trend: .outflow)
        XCTAssertEqual(expenses.accessibilityValueText, "$120, outflow")
        XCTAssertFalse(expenses.accessibilityValueText.contains("gain"))

        // Unsigned red value with default neutral trend must not announce "gain" or "loss"
        let neutralRed = StatBox(label: "Expenses", value: "$120", color: .red)
        XCTAssertEqual(neutralRed.accessibilityValueText, "$120")

        // Mint Current Value with default neutral trend must announce neutrally
        let currentValue = StatBox(label: "Current Value", value: "$10,500", color: .brandMint)
        XCTAssertEqual(currentValue.accessibilityValueText, "$10,500")
        XCTAssertFalse(currentValue.accessibilityValueText.contains("gain"))
    }

    @MainActor
    func testStatBoxExplicitGainAndLossTrends() {
        let gainBox = StatBox(label: "Realized", value: "+$250", color: .brandMint, trend: .gain)
        XCTAssertEqual(gainBox.accessibilityValueText, "+$250, gain")

        let lossBox = StatBox(label: "Liquid", value: "-$80", color: .red, trend: .loss)
        XCTAssertEqual(lossBox.accessibilityValueText, "-$80, loss")

        let overrideBox = StatBox(
            label: "Unrealized",
            value: "+$100",
            color: .brandMint,
            trend: .gain,
            accessibilityDirection: "paper gain"
        )
        XCTAssertEqual(overrideBox.accessibilityValueText, "+$100, paper gain")
    }

    // MARK: - MetricCard Accessibility Semantics

    @MainActor
    func testMetricCardAccessibilityLabelAndHint() {
        let card = MetricCard(
            label: "Liquid Gain",
            value: "+$1,240",
            sub: "+12.4%",
            color: .brandMint,
            tooltip: "Total lifetime gain: Unrealized + Realized",
            trend: .gain
        )
        XCTAssertEqual(card.accessibilityLabelText, "Liquid Gain: +$1,240, gain, +12.4%")
        XCTAssertEqual(card.accessibilityHintText, "Total lifetime gain: Unrealized + Realized")

        let noTooltipCard = MetricCard(label: "Entries", value: "42")
        XCTAssertEqual(noTooltipCard.accessibilityLabelText, "Entries: 42")
        XCTAssertEqual(noTooltipCard.accessibilityHintText, "")
    }

    // MARK: - CategoryBadge

    @MainActor
    func testCategoryBadgesHaveDistinctSymbolsAndLabels() {
        let categories = FundCategory.allCases
        let symbols = Set(categories.map(\.badgeSymbolName))
        XCTAssertEqual(symbols.count, categories.count, "Each FundCategory must have a distinct non-color symbol")

        for category in categories {
            let badge = CategoryBadge(category: category)
            XCTAssertEqual(badge.symbolName, category.badgeSymbolName)
            XCTAssertTrue(badge.accessibilityText.contains(category.displayName))
            XCTAssertTrue(badge.accessibilityText.hasSuffix("category"))
        }

        let uncategorized = CategoryBadge(category: nil)
        XCTAssertEqual(uncategorized.symbolName, "circle")
        XCTAssertEqual(uncategorized.accessibilityText, "Uncategorized")
        XCTAssertEqual(uncategorized.size, 10)

        let compact = CategoryBadge(category: .yield, size: 9)
        XCTAssertEqual(compact.size, 9)
    }

    // MARK: - ScaledRankBadge

    func testScaledRankBadgeEffectiveDiameterRespectsOptionalCap() {
        XCTAssertEqual(ScaledRankBadge.effectiveDiameter(scaled: 16, maxDiameter: nil), 16)
        XCTAssertEqual(ScaledRankBadge.effectiveDiameter(scaled: 36, maxDiameter: nil), 36)
        XCTAssertEqual(ScaledRankBadge.effectiveDiameter(scaled: 15, maxDiameter: 24), 15)
        XCTAssertEqual(ScaledRankBadge.effectiveDiameter(scaled: 24, maxDiameter: 24), 24)
        XCTAssertEqual(ScaledRankBadge.effectiveDiameter(scaled: 38, maxDiameter: 24), 24)
    }

    @MainActor
    func testScaledRankBadgeDefaultsAndOverlayConfiguration() {
        let defaultBadge = ScaledRankBadge(3)
        XCTAssertEqual(defaultBadge.number, 3)
        XCTAssertEqual(defaultBadge.baseDiameter, 16)
        XCTAssertNil(defaultBadge.maxDiameter)
        XCTAssertNotNil(defaultBadge.borderColor)

        let overlayBadge = ScaledRankBadge(
            1,
            baseDiameter: 15,
            maxDiameter: 24,
            backgroundColor: .bgCard,
            borderColor: nil,
            fontWeight: .bold
        )
        XCTAssertEqual(overlayBadge.number, 1)
        XCTAssertEqual(overlayBadge.baseDiameter, 15)
        XCTAssertEqual(overlayBadge.maxDiameter, 24)
        XCTAssertNil(overlayBadge.borderColor)
    }

    // MARK: - ChartSeriesStyle

    func testChartSeriesStylePaletteHasDistinctDashPatterns() {
        XCTAssertEqual(ChartSeriesStyle.palette.count, 5)
        let dashPatterns = Set(ChartSeriesStyle.palette.map(\.dash))
        XCTAssertEqual(dashPatterns.count, ChartSeriesStyle.palette.count, "All palette styles must have distinct dash patterns")

        XCTAssertEqual(ChartSeriesStyle.style(for: 0), .solid)
        XCTAssertEqual(ChartSeriesStyle.style(for: 1), .dashed)
        XCTAssertEqual(ChartSeriesStyle.style(for: 5), .solid)
    }

    // MARK: - IntroStepState

    func testIntroStepStateValues() {
        XCTAssertEqual(IntroStepState.state(for: 0, currentStep: 2), .completed)
        XCTAssertEqual(IntroStepState.state(for: 2, currentStep: 2), .current)
        XCTAssertEqual(IntroStepState.state(for: 4, currentStep: 2), .upcoming)

        XCTAssertEqual(IntroStepState.completed.accessibilityValue, "Completed")
        XCTAssertEqual(IntroStepState.current.accessibilityValue, "Current step")
        XCTAssertEqual(IntroStepState.upcoming.accessibilityValue, "Upcoming")
    }

    // MARK: - LegendAreaSwatch Dynamic Type Wrapping

    @MainActor
    func testLegendAreaSwatchWrapsMultiWordLabelAtAccessibilitySizes() {
        let narrowWidth: CGFloat = 100
        let proposal = CGSize(width: narrowWidth, height: 400)

        let shortSwatch = LegendAreaSwatch(color: .brandMint, label: "Buy", dash: [2, 2], hatch: .forwardSlash)
            .environment(\.dynamicTypeSize, .accessibility5)
        let longSwatch = LegendAreaSwatch(
            color: .brandMint,
            label: "Buy zone (below target)",
            dash: [2, 2],
            hatch: .forwardSlash
        )
        .environment(\.dynamicTypeSize, .accessibility5)

        #if os(macOS)
        let shortSize = NSHostingController(rootView: shortSwatch).sizeThatFits(in: proposal)
        let longSize = NSHostingController(rootView: longSwatch).sizeThatFits(in: proposal)
        #elseif os(iOS)
        let shortSize = UIHostingController(rootView: shortSwatch).sizeThatFits(in: proposal)
        let longSize = UIHostingController(rootView: longSwatch).sizeThatFits(in: proposal)
        #endif

        XCTAssertLessThanOrEqual(
            longSize.width,
            narrowWidth + 0.5,
            "LegendAreaSwatch must stay within container width when wrapping at .accessibility5"
        )
        XCTAssertGreaterThan(
            longSize.height,
            shortSize.height,
            "Long multi-word LegendAreaSwatch label should wrap onto multiple lines at .accessibility5"
        )
    }

    @MainActor
    func testLegendAreaSwatchDoesNotExceedNarrowFlowLayoutAtXXXLarge() {
        let narrowWidth: CGFloat = 100
        let proposal = CGSize(width: narrowWidth, height: 400)

        let singleSwatch = LegendAreaSwatch(
            color: .brandMint,
            label: "Buy zone (below target)",
            dash: [2, 2],
            hatch: .forwardSlash
        )
        .environment(\.dynamicTypeSize, .xxxLarge)

        let flowLegend = FlowLayout(spacing: 16, lineSpacing: 4, alignment: .center) {
            LegendAreaSwatch(color: .brandMint, label: "Buy zone (below target)", dash: [2, 2], hatch: .forwardSlash)
            LegendAreaSwatch(color: .chartRed, label: "Sell zone (above target)", dash: [5, 3], hatch: .backSlash)
        }
        .environment(\.dynamicTypeSize, .xxxLarge)

        #if os(macOS)
        let singleSize = NSHostingController(rootView: singleSwatch).sizeThatFits(in: proposal)
        let flowSize = NSHostingController(rootView: flowLegend).sizeThatFits(in: proposal)
        #elseif os(iOS)
        let singleSize = UIHostingController(rootView: singleSwatch).sizeThatFits(in: proposal)
        let flowSize = UIHostingController(rootView: flowLegend).sizeThatFits(in: proposal)
        #endif

        XCTAssertLessThanOrEqual(
            singleSize.width,
            narrowWidth + 0.5,
            "LegendAreaSwatch must not exceed a narrow proposal width at .xxxLarge"
        )
        XCTAssertLessThanOrEqual(
            flowSize.width,
            narrowWidth + 0.5,
            "FlowLayout containing LegendAreaSwatch items must stay within narrow width at .xxxLarge"
        )
        XCTAssertGreaterThan(
            flowSize.height,
            singleSize.height,
            "Two LegendAreaSwatch items should wrap onto separate FlowLayout rows in a narrow container at .xxxLarge"
        )
    }

    // MARK: - TrendTableCell Dynamic Type Wrapping

    func testTrendTableCellMinimumScaleFactorAdaptsToDynamicTypeSize() {
        let standardSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge
        ]
        for size in standardSizes {
            XCTAssertEqual(TrendTableCell.minimumScaleFactor(for: size), 0.75, accuracy: 0.001)
        }

        let accessibilitySizes: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]
        for size in accessibilitySizes {
            XCTAssertEqual(TrendTableCell.minimumScaleFactor(for: size), 1.0, accuracy: 0.001)
        }
    }

    @MainActor
    func testTrendTableCellWrapsLongValueAtAccessibilitySizesAndPreservesAccessibilityText() {
        let narrowWidth: CGFloat = 90
        let proposal = CGSize(width: narrowWidth, height: 400)

        let shortCell = TrendTableCell(value: "+$12", color: .brandMint, trend: .gain)
        let longCell = TrendTableCell(value: "+$1,234,567.89 (+123.4%)", color: .brandMint, trend: .gain)
        let lossCell = TrendTableCell(value: "-$42.00", color: .destructiveText, trend: .loss)
        let neutralCell = TrendTableCell(value: "$0.00", color: .textMuted, trend: .neutral)

        XCTAssertEqual(shortCell.accessibilityText, "+$12, gain")
        XCTAssertEqual(lossCell.accessibilityText, "-$42.00, loss")
        XCTAssertEqual(neutralCell.accessibilityText, "$0.00")

        let axShort = shortCell.environment(\.dynamicTypeSize, .accessibility5)
        let axLong = longCell.environment(\.dynamicTypeSize, .accessibility5)

        #if os(macOS)
        let axShortSize = NSHostingController(rootView: axShort).sizeThatFits(in: proposal)
        let axLongSize = NSHostingController(rootView: axLong).sizeThatFits(in: proposal)
        #elseif os(iOS)
        let axShortSize = UIHostingController(rootView: axShort).sizeThatFits(in: proposal)
        let axLongSize = UIHostingController(rootView: axLong).sizeThatFits(in: proposal)
        #endif

        XCTAssertLessThanOrEqual(
            axLongSize.width,
            narrowWidth + 0.5,
            "TrendTableCell must stay within column width when wrapping at .accessibility5"
        )
        XCTAssertGreaterThan(
            axLongSize.height,
            axShortSize.height,
            "Long TrendTableCell financial value should wrap onto multiple lines at .accessibility5"
        )
    }
}

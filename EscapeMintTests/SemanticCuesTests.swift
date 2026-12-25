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
}

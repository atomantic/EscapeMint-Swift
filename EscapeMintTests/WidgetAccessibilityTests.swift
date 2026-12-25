import XCTest
@testable import EscapeMint

/// Tests the shared widget formatting and VoiceOver label helpers defined in
/// `Shared/WidgetSnapshotModels.swift`.
final class WidgetAccessibilityTests: XCTestCase {

    // MARK: - Signed Gain Percentage

    func testFormatWidgetGainPctIncludesExplicitSign() {
        XCTAssertEqual(formatWidgetGainPct(15.2), "+15.2%")
        XCTAssertEqual(formatWidgetGainPct(-2.1), "-2.1%")
        XCTAssertEqual(formatWidgetGainPct(0.0), "+0.0%")
        XCTAssertEqual(formatWidgetGainPct(-0.0), "+0.0%")
        XCTAssertEqual(formatWidgetGainPct(-0.04), "+0.0%")
        XCTAssertEqual(formatWidgetGainPct(-0.06), "-0.1%")
        XCTAssertEqual(formatWidgetGainPct(123.45), "+123.5%")
    }

    // MARK: - Signed Currency

    func testFormatWidgetSignedCurrencyIncludesExplicitSign() {
        XCTAssertEqual(formatWidgetSignedCurrency(1234.56), "+$1,235")
        XCTAssertEqual(formatWidgetSignedCurrency(-1234.56), "-$1,235")
        XCTAssertEqual(formatWidgetSignedCurrency(42.50), "+$42.50")
        XCTAssertEqual(formatWidgetSignedCurrency(-42.50), "-$42.50")
        XCTAssertEqual(formatWidgetSignedCurrency(-800), "-$800")
        XCTAssertEqual(formatWidgetSignedCurrency(0), "+$0")
        XCTAssertEqual(formatWidgetSignedCurrency(-0.001), "+$0")
    }

    // MARK: - Fund Row VoiceOver Label

    func testWidgetFundAccessibilityLabelWithDueBuyAction() {
        let fund = WidgetFundSnapshot(
            ticker: "BTC",
            platform: "Coinbase",
            value: 5000,
            gainPct: 15.2,
            isDueForAction: true,
            recommendedAction: "BUY",
            recommendedAmount: 150
        )
        XCTAssertEqual(
            widgetFundAccessibilityLabel(fund),
            "BTC, Coinbase, $5,000, +15.2%, BUY due"
        )
    }

    func testWidgetFundAccessibilityLabelWithNegativeGainAndSellDue() {
        let fund = WidgetFundSnapshot(
            ticker: "ETH",
            platform: "Coinbase",
            value: 1500,
            gainPct: -2.1,
            isDueForAction: true,
            recommendedAction: "SELL",
            recommendedAmount: 75
        )
        XCTAssertEqual(
            widgetFundAccessibilityLabel(fund),
            "ETH, Coinbase, $1,500, -2.1%, SELL due"
        )
    }

    func testWidgetFundAccessibilityLabelWhenNotDue() {
        let fund = WidgetFundSnapshot(
            ticker: "TQQQ",
            platform: "Robinhood",
            value: 3000,
            gainPct: 8.5,
            isDueForAction: false,
            recommendedAction: nil,
            recommendedAmount: nil
        )
        XCTAssertEqual(
            widgetFundAccessibilityLabel(fund),
            "TQQQ, Robinhood, $3,000, +8.5%"
        )
    }

    func testWidgetFundAccessibilityLabelHandlesEmptyPlatformAndMissingActionName() {
        let fund = WidgetFundSnapshot(
            ticker: "CASH",
            platform: "   ",
            value: 42.50,
            gainPct: 0.0,
            isDueForAction: true,
            recommendedAction: nil,
            recommendedAmount: nil
        )
        XCTAssertEqual(
            widgetFundAccessibilityLabel(fund),
            "CASH, $42.50, +0.0%, action due"
        )
    }
}

import XCTest
@testable import EscapeMint

final class AccessibilityPrimitivesTests: XCTestCase {
    func testPlaceholderValuesNormalizeToNone() {
        XCTAssertEqual(AccessibleTableColumn("Action", value: nil).value, "none")
        XCTAssertEqual(AccessibleTableColumn("Amount", value: "").value, "none")
        XCTAssertEqual(AccessibleTableColumn("Amount", value: "   ").value, "none")
        XCTAssertEqual(AccessibleTableColumn("Dividend", value: "-").value, "none")
        XCTAssertEqual(AccessibleTableColumn("Dividend", value: " - ").value, "none")
    }

    func testNonEmptyValuePreservesTrimmedText() {
        XCTAssertEqual(AccessibleTableColumn("Fund", value: " AAPL ").value, "AAPL")
        XCTAssertEqual(AccessibleTableColumn("Value", value: "$1,510").value, "$1,510")
    }

    func testSignedColumnAppendsGainOrLossDirection() {
        let positive = AccessibleTableColumn.signed("Realized", formattedValue: "+$250", numericValue: 250)
        XCTAssertEqual(positive.value, "+$250, gain")

        let zero = AccessibleTableColumn.signed("Realized APY", formattedValue: "0.0%", numericValue: 0)
        XCTAssertEqual(zero.value, "0.0%, gain")

        let negative = AccessibleTableColumn.signed("Liquid", formattedValue: "-$42", numericValue: -42)
        XCTAssertEqual(negative.value, "-$42, loss")
    }

    func testRowSummaryJoinsColumnPairsInOrder() {
        let columns: [AccessibleTableColumn] = [
            AccessibleTableColumn("Date", value: "2026-01-15"),
            AccessibleTableColumn("Fund", value: "BTC"),
            AccessibleTableColumn("Action", value: nil),
            AccessibleTableColumn("Amount", value: "-"),
            .signed("Realized", formattedValue: "+$120", numericValue: 120)
        ]

        XCTAssertEqual(
            AccessibleTableRowSummary.label(columns: columns),
            "Date: 2026-01-15, Fund: BTC, Action: none, Amount: none, Realized: +$120, gain"
        )
    }
}

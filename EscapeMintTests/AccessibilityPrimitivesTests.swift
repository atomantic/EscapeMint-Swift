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

    // MARK: - Step Progress State Labels

    func testStepProgressStateDerivationAndLabels() {
        XCTAssertEqual(IntroStepState.state(for: 1, currentStep: 2), .completed)
        XCTAssertEqual(IntroStepState.state(for: 2, currentStep: 2), .current)
        XCTAssertEqual(IntroStepState.state(for: 3, currentStep: 2), .upcoming)

        XCTAssertEqual(IntroStepState.completed.accessibilityValue, "Completed")
        XCTAssertEqual(IntroStepState.current.accessibilityValue, "Current step")
        XCTAssertEqual(IntroStepState.upcoming.accessibilityValue, "Upcoming")
    }

    // MARK: - Status Announcement Formatters

    func testFilteredCountAnnouncementFormatting() {
        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 0,
                total: 24,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: true
            ),
            "No entries match current filters"
        )

        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 1,
                total: 24,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: true
            ),
            "Showing 1 of 24 entries"
        )

        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 8,
                total: 24,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: true
            ),
            "Showing 8 of 24 entries"
        )

        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 24,
                total: 24,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: false
            ),
            "Showing all 24 entries"
        )

        XCTAssertEqual(
            StatusAnnouncementFormatter.filteredCount(
                matching: 1,
                total: 1,
                singular: "entry",
                plural: "entries",
                hasActiveFilters: false
            ),
            "Showing all 1 entry"
        )
    }

    func testAlertToggleAnnouncementFormatting() {
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertToggled(ticker: " btc ", snoozed: true, remainingVisible: 2),
            "BTC reminder snoozed. 2 alerts remaining."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertToggled(ticker: "vti", snoozed: true, remainingVisible: 1),
            "VTI reminder snoozed. 1 alert remaining."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertToggled(ticker: "tqqq", snoozed: true, remainingVisible: 0),
            "TQQQ reminder snoozed. All alerts snoozed."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertToggled(ticker: "btc", snoozed: false, remainingVisible: 3),
            "BTC reminder restored."
        )
    }

    func testDismissedVisibilityAndBulkRestoreAnnouncementFormatting() {
        XCTAssertEqual(
            StatusAnnouncementFormatter.dismissedVisibilityChanged(showingDismissed: true, dismissedCount: 1),
            "Showing 1 snoozed alert."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.dismissedVisibilityChanged(showingDismissed: false, dismissedCount: 3),
            "Hid 3 snoozed alerts."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertsRestored(count: 1),
            "Restored 1 snoozed alert."
        )
        XCTAssertEqual(
            StatusAnnouncementFormatter.alertsRestored(count: 4),
            "Restored 4 snoozed alerts."
        )
    }

    // MARK: - Motion Pause Button Labels

    func testMotionPauseButtonLabels() {
        XCTAssertEqual(MotionPauseButton.accessibilityLabel(isPaused: false), "Pause loading animation")
        XCTAssertEqual(MotionPauseButton.accessibilityLabel(isPaused: true), "Resume loading animation")
        XCTAssertEqual(MotionPauseButton.buttonTitle(isPaused: false), "Pause animation")
        XCTAssertEqual(MotionPauseButton.buttonTitle(isPaused: true), "Resume animation")
    }
}

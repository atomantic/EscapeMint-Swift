import SwiftUI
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

    // MARK: - Widget Freshness Label

    private func makeUTCDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int = 0
    ) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let components = DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return try XCTUnwrap(calendar.date(from: components))
    }

    private func normalizedSpaces(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testFormatWidgetFreshnessSameDayUsesShortTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let locale = Locale(identifier: "en_US")

        let now = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 16, minute: 45)
        let morning = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 9, minute: 5)
        let afternoon = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 14, minute: 30)

        XCTAssertEqual(
            normalizedSpaces(formatWidgetFreshness(morning, relativeTo: now, calendar: calendar, locale: locale)),
            "Updated 9:05 AM"
        )
        XCTAssertEqual(
            normalizedSpaces(formatWidgetFreshness(afternoon, relativeTo: now, calendar: calendar, locale: locale)),
            "Updated 2:30 PM"
        )
    }

    func testFormatWidgetFreshnessPriorDaysUseMonthDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let locale = Locale(identifier: "en_US")

        let now = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 10, minute: 0)
        let yesterday = try makeUTCDate(year: 2026, month: 10, day: 14, hour: 18, minute: 30)
        let earlierMonth = try makeUTCDate(year: 2026, month: 3, day: 5, hour: 8, minute: 15)

        XCTAssertEqual(
            normalizedSpaces(formatWidgetFreshness(yesterday, relativeTo: now, calendar: calendar, locale: locale)),
            "Updated Oct 14"
        )
        XCTAssertEqual(
            normalizedSpaces(formatWidgetFreshness(earlierMonth, relativeTo: now, calendar: calendar, locale: locale)),
            "Updated Mar 5"
        )
    }

    func testFormatWidgetFreshnessMidnightBoundaryTransitions() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let locale = Locale(identifier: "en_US")

        let justBeforeMidnight = try makeUTCDate(year: 2026, month: 10, day: 14, hour: 23, minute: 59, second: 59)
        let exactlyMidnight = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 0, minute: 0, second: 0)
        let lateSameDay = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 23, minute: 59, second: 59)

        // Crossing midnight from Oct 14 23:59:59 to Oct 15 00:00:00 switches to month + day.
        XCTAssertEqual(
            normalizedSpaces(formatWidgetFreshness(justBeforeMidnight, relativeTo: exactlyMidnight, calendar: calendar, locale: locale)),
            "Updated Oct 14"
        )
        // Staying on Oct 15 from 00:00:00 to 23:59:59 stays on short time.
        XCTAssertEqual(
            normalizedSpaces(formatWidgetFreshness(exactlyMidnight, relativeTo: lateSameDay, calendar: calendar, locale: locale)),
            "Updated 12:00 AM"
        )
    }

    // MARK: - Widget Empty State & All-Closed Portfolio Regression

    func testWidgetEntryStateEmptyRoutingForLockedNoDataPlaceholderAndTrueEmpty() {
        XCTAssertTrue(WidgetEntryState.locked.showsEmptyState(snapshot: nil))
        XCTAssertEqual(
            WidgetEntryState.locked.emptyMessage(snapshot: nil),
            "Portfolio hidden while app lock is on"
        )

        XCTAssertTrue(WidgetEntryState.noData.showsEmptyState(snapshot: nil))
        XCTAssertEqual(
            WidgetEntryState.noData.emptyMessage(snapshot: nil),
            "Open the app to\nload your portfolio"
        )

        XCTAssertFalse(WidgetEntryState.placeholder.showsEmptyState(snapshot: nil))

        let trueEmptySnapshot = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 0,
            actionableCount: 0,
            topFunds: [],
            updatedAt: Date()
        )
        XCTAssertTrue(WidgetEntryState.loaded.showsEmptyState(snapshot: trueEmptySnapshot))
        XCTAssertEqual(
            WidgetEntryState.loaded.emptyMessage(snapshot: trueEmptySnapshot),
            "Open the app to\nadd funds"
        )

        let legacyTrueEmptySnapshot = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            actionableCount: 0,
            topFunds: [],
            updatedAt: Date()
        )
        XCTAssertTrue(WidgetEntryState.loaded.showsEmptyState(snapshot: legacyTrueEmptySnapshot))
        XCTAssertEqual(
            WidgetEntryState.loaded.emptyMessage(snapshot: legacyTrueEmptySnapshot),
            "Open the app to\nadd funds"
        )
    }

    func testWidgetEntryStatePreservesAllClosedPortfolioWithNonzeroRealizedGain() throws {
        // New snapshot format: zero active funds, one closed fund with $500 realized gain.
        let closedWithGain = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 500,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: Date()
        )
        XCTAssertFalse(closedWithGain.isPortfolioEmpty)
        XCTAssertFalse(WidgetEntryState.loaded.showsEmptyState(snapshot: closedWithGain))

        // Closed portfolio with zero realized gain still has closed history via totalFunds.
        let closedWithZeroGain = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: Date()
        )
        XCTAssertFalse(closedWithZeroGain.isPortfolioEmpty)
        XCTAssertFalse(WidgetEntryState.loaded.showsEmptyState(snapshot: closedWithZeroGain))

        // Backward compatibility: legacy snapshot JSON without `totalFunds` still preserves
        // historical realized gains when activeFunds == 0.
        let legacyAllClosedJSON = """
        {
          "totalValue": 0,
          "totalGainUsd": 500,
          "totalGainPct": 0,
          "activeFunds": 0,
          "actionableCount": 0,
          "topFunds": [],
          "updatedAt": 762048000
        }
        """
        let decodedLegacy = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(legacyAllClosedJSON.utf8))
        XCTAssertNil(decodedLegacy.totalFunds)
        XCTAssertEqual(decodedLegacy.activeFunds, 0)
        XCTAssertEqual(decodedLegacy.totalGainUsd, 500, accuracy: 0.001)
        XCTAssertFalse(decodedLegacy.isPortfolioEmpty)
        XCTAssertFalse(WidgetEntryState.loaded.showsEmptyState(snapshot: decodedLegacy))

        // Active portfolio with funds never shows empty state.
        let activeSnapshot = WidgetSnapshot(
            totalValue: 1000,
            totalGainUsd: 100,
            totalGainPct: 10,
            activeFunds: 2,
            totalFunds: 2,
            actionableCount: 0,
            topFunds: [],
            updatedAt: Date()
        )
        XCTAssertFalse(WidgetEntryState.loaded.showsEmptyState(snapshot: activeSnapshot))
    }

    func testWidgetSnapshotTotalFundsRoundTripAndContentComparison() throws {
        let now = Date(timeIntervalSince1970: 762_048_000)
        let empty = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 0,
            actionableCount: 0,
            topFunds: [],
            updatedAt: now
        )
        let closedOnly = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: now
        )

        XCTAssertFalse(empty.hasSameContent(as: closedOnly))

        let encoded = try JSONEncoder().encode(closedOnly)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: encoded)
        XCTAssertEqual(decoded.totalFunds, 1)
        XCTAssertTrue(closedOnly.hasSameContent(as: decoded))
    }

    // MARK: - Medium & Large Widget Dynamic Type Row Budgets

    func testMediumWidgetRowBudgetPreservesDefaultAtStandardSizesAndReducesAtAccessibilitySizes() {
        let standardSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge
        ]
        for size in standardSizes {
            XCTAssertEqual(WidgetLayoutBudget.mediumRowLimit(for: size), 3)
        }

        XCTAssertEqual(WidgetLayoutBudget.mediumRowLimit(for: .accessibility1), 2)
        XCTAssertEqual(WidgetLayoutBudget.mediumRowLimit(for: .accessibility2), 2)
        XCTAssertEqual(WidgetLayoutBudget.mediumRowLimit(for: .accessibility3), 1)
        XCTAssertEqual(WidgetLayoutBudget.mediumRowLimit(for: .accessibility4), 1)
        XCTAssertEqual(WidgetLayoutBudget.mediumRowLimit(for: .accessibility5), 1)

        for size in [DynamicTypeSize.accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5] {
            XCTAssertLessThan(WidgetLayoutBudget.mediumRowLimit(for: size), WidgetLayoutBudget.defaultMediumRowCount)
            XCTAssertGreaterThanOrEqual(WidgetLayoutBudget.mediumRowLimit(for: size), 1)
        }
    }

    func testLargeWidgetRowBudgetPreservesDefaultAtStandardSizesAndReducesAtAccessibilitySizes() {
        let standardSizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge
        ]
        for size in standardSizes {
            XCTAssertEqual(WidgetLayoutBudget.largeRowLimit(for: size), 7)
        }

        XCTAssertEqual(WidgetLayoutBudget.largeRowLimit(for: .accessibility1), 4)
        XCTAssertEqual(WidgetLayoutBudget.largeRowLimit(for: .accessibility2), 4)
        XCTAssertEqual(WidgetLayoutBudget.largeRowLimit(for: .accessibility3), 3)
        XCTAssertEqual(WidgetLayoutBudget.largeRowLimit(for: .accessibility4), 3)
        XCTAssertEqual(WidgetLayoutBudget.largeRowLimit(for: .accessibility5), 3)

        // Accessibility row budgets strictly reduce below the default 7 rows so the footer stays visible.
        for size in [DynamicTypeSize.accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5] {
            XCTAssertLessThan(WidgetLayoutBudget.largeRowLimit(for: size), WidgetLayoutBudget.defaultLargeRowCount)
            XCTAssertGreaterThanOrEqual(WidgetLayoutBudget.largeRowLimit(for: size), 1)
        }
    }

    // MARK: - Shared Portfolio State, Closed-Fund Labels, and Freshness Contract

    func testPortfolioStateClassifierAndClosedFundLabelsForModernAndLegacySnapshots() throws {
        let now = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 12, minute: 0)

        let modernEmpty = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 0,
            actionableCount: 0,
            topFunds: [],
            updatedAt: now
        )
        XCTAssertEqual(modernEmpty.portfolioState, .empty)
        XCTAssertTrue(modernEmpty.isPortfolioEmpty)
        XCTAssertEqual(modernEmpty.closedFunds, 0)
        XCTAssertEqual(modernEmpty.widgetFundCountLabel, "0 funds")

        let legacyEmpty = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: nil,
            actionableCount: 0,
            topFunds: [],
            updatedAt: now
        )
        XCTAssertEqual(legacyEmpty.portfolioState, .empty)
        XCTAssertTrue(legacyEmpty.isPortfolioEmpty)

        let modernSingleClosed = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 500,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: now
        )
        XCTAssertEqual(modernSingleClosed.portfolioState, .allClosed)
        XCTAssertFalse(modernSingleClosed.isPortfolioEmpty)
        XCTAssertEqual(modernSingleClosed.closedFunds, 1)
        XCTAssertEqual(modernSingleClosed.widgetFundCountLabel, "1 closed fund")
        XCTAssertEqual(modernSingleClosed.widgetNoActiveFundsMessage, "All funds closed")

        let modernMultipleClosed = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 3,
            actionableCount: 0,
            topFunds: [],
            updatedAt: now
        )
        XCTAssertEqual(modernMultipleClosed.portfolioState, .allClosed)
        XCTAssertEqual(modernMultipleClosed.closedFunds, 3)
        XCTAssertEqual(modernMultipleClosed.widgetFundCountLabel, "3 closed funds")
        XCTAssertEqual(modernMultipleClosed.widgetNoActiveFundsMessage, "All funds closed")

        let legacyAllClosed = WidgetSnapshot(
            totalValue: 0,
            totalGainUsd: -120,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: nil,
            actionableCount: 0,
            topFunds: [],
            updatedAt: now
        )
        XCTAssertEqual(legacyAllClosed.portfolioState, .allClosed)
        XCTAssertFalse(legacyAllClosed.isPortfolioEmpty)
        XCTAssertEqual(legacyAllClosed.closedFunds, 0)
        XCTAssertEqual(legacyAllClosed.widgetFundCountLabel, "All funds closed")
        XCTAssertEqual(legacyAllClosed.widgetNoActiveFundsMessage, "All funds closed")

        let activeSingle = WidgetSnapshot(
            totalValue: 5000,
            totalGainUsd: 500,
            totalGainPct: 11.1,
            activeFunds: 1,
            totalFunds: 2,
            actionableCount: 0,
            topFunds: [],
            updatedAt: now
        )
        XCTAssertEqual(activeSingle.portfolioState, .active)
        XCTAssertEqual(activeSingle.closedFunds, 1)
        XCTAssertEqual(activeSingle.widgetFundCountLabel, "1 fund")

        let activeMultiple = WidgetSnapshot(
            totalValue: 10000,
            totalGainUsd: 1000,
            totalGainPct: 10.0,
            activeFunds: 4,
            totalFunds: 4,
            actionableCount: 1,
            topFunds: [],
            updatedAt: now
        )
        XCTAssertEqual(activeMultiple.portfolioState, .active)
        XCTAssertEqual(activeMultiple.widgetFundCountLabel, "4 funds")
    }

    func testWidgetSnapshotFreshnessSameDayPriorDayAndMidnightBoundary() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let locale = Locale(identifier: "en_US")

        let now = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 16, minute: 45)
        let sameDay = try makeUTCDate(year: 2026, month: 10, day: 15, hour: 9, minute: 5)
        let priorDay = try makeUTCDate(year: 2026, month: 10, day: 14, hour: 23, minute: 59, second: 59)

        let freshSnapshot = WidgetSnapshot(
            totalValue: 1000,
            totalGainUsd: 100,
            totalGainPct: 10,
            activeFunds: 1,
            totalFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: sameDay
        )
        let fresh = freshSnapshot.freshness(relativeTo: now, calendar: calendar, locale: locale)
        XCTAssertTrue(fresh.isSameDay)
        XCTAssertFalse(fresh.isStale)
        XCTAssertEqual(normalizedSpaces(fresh.label), "Updated 9:05 AM")

        let staleSnapshot = WidgetSnapshot(
            totalValue: 1000,
            totalGainUsd: 100,
            totalGainPct: 10,
            activeFunds: 1,
            totalFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: priorDay
        )
        let stale = staleSnapshot.freshness(relativeTo: now, calendar: calendar, locale: locale)
        XCTAssertFalse(stale.isSameDay)
        XCTAssertTrue(stale.isStale)
        XCTAssertEqual(normalizedSpaces(stale.label), "Updated Oct 14")
    }
}

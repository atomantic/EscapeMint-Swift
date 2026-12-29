import XCTest
#if os(iOS)
import AppIntents
#endif
@testable import EscapeMint

/// Tests the pure phrasing logic behind the Siri Shortcuts / App Intents.
/// The intents themselves are thin wrappers around PortfolioVoiceSummary, so
/// exercising the phrasing here covers the value-bearing behavior without the
/// AppIntents framework or a live store.
final class AppIntentsTests: XCTestCase {

    private func snapshot(
        totalValue: Double = 10_000,
        totalGainUsd: Double = 1_500,
        totalGainPct: Double = 17.6,
        activeFunds: Int = 3,
        actionableCount: Int = 0,
        topFunds: [WidgetFundSnapshot] = [],
        topPerformer: WidgetFundSnapshot? = nil
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            totalValue: totalValue,
            totalGainUsd: totalGainUsd,
            totalGainPct: totalGainPct,
            activeFunds: activeFunds,
            actionableCount: actionableCount,
            topFunds: topFunds,
            topPerformer: topPerformer,
            updatedAt: Date()
        )
    }

    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func utcDate(hour: Int, minute: Int = 0) -> Date {
        let components = DateComponents(year: 2026, month: 6, day: 15, hour: hour, minute: minute)
        return utcCalendar().date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func fund(
        _ ticker: String,
        platform: String = "Coinbase",
        value: Double,
        gainPct: Double,
        due: Bool = false,
        action: String? = nil,
        amount: Double? = nil
    ) -> WidgetFundSnapshot {
        WidgetFundSnapshot(
            ticker: ticker,
            platform: platform,
            value: value,
            gainPct: gainPct,
            isDueForAction: due,
            recommendedAction: action,
            recommendedAmount: amount
        )
    }

    // MARK: - Portfolio Value

    #if os(iOS)
    func testPortfolioIntentsRequireDeviceAuthentication() {
        XCTAssertEqual(PortfolioValueIntent.authenticationPolicy, .requiresAuthentication)
        XCTAssertEqual(TopPerformerIntent.authenticationPolicy, .requiresAuthentication)
        XCTAssertEqual(MorningSummaryIntent.authenticationPolicy, .requiresAuthentication)
    }

    func testLockedExternalPortfolioResponseDoesNotExposeSnapshotValues() {
        let response = portfolioResponse(isExternalPortfolioLocked: true, PortfolioVoiceSummary.portfolioValue)
        XCTAssertEqual(response, lockedPortfolioMessage)
        XCTAssertFalse(response.contains("10,000"))
        XCTAssertTrue(response.localizedCaseInsensitiveContains("locked"))
    }
    #endif

    func testPortfolioValueGain() {
        let phrase = PortfolioVoiceSummary.portfolioValue(snapshot())
        XCTAssertTrue(phrase.contains("up"))
        XCTAssertTrue(phrase.contains("17.6%"))
        XCTAssertFalse(phrase.contains("down"))
    }

    func testPortfolioValueLoss() {
        let phrase = PortfolioVoiceSummary.portfolioValue(
            snapshot(totalGainUsd: -800, totalGainPct: -7.2)
        )
        XCTAssertTrue(phrase.contains("down"))
        XCTAssertTrue(phrase.contains("7.2%"))
    }

    func testPortfolioValueNoData() {
        XCTAssertEqual(
            PortfolioVoiceSummary.portfolioValue(nil),
            PortfolioVoiceSummary.noDataMessage
        )
        let empty = snapshot(totalValue: 0, totalGainUsd: 0, totalGainPct: 0, activeFunds: 0)
        XCTAssertEqual(
            PortfolioVoiceSummary.portfolioValue(empty),
            PortfolioVoiceSummary.noDataMessage
        )
    }

    // MARK: - Top Performer

    func testTopPerformerPicksHighestGainPct() {
        let funds = [
            fund("BTC", value: 5000, gainPct: 15.2),
            fund("ETH", value: 8000, gainPct: 42.0),
            fund("SOL", value: 2000, gainPct: 9.1),
        ]
        let top = PortfolioVoiceSummary.topPerformingFund(snapshot(topFunds: funds))
        XCTAssertEqual(top?.ticker, "ETH")

        let phrase = PortfolioVoiceSummary.topPerformer(snapshot(topFunds: funds))
        XCTAssertTrue(phrase.contains("ETH"))
        XCTAssertTrue(phrase.contains("+42.0%"))
    }

    func testTopPerformerTieBreaksOnValue() {
        let funds = [
            fund("AAA", value: 1000, gainPct: 10.0),
            fund("BBB", value: 9000, gainPct: 10.0),
        ]
        let top = PortfolioVoiceSummary.topPerformingFund(snapshot(topFunds: funds))
        XCTAssertEqual(top?.ticker, "BBB")
    }

    func testTopPerformerPrefersSnapshotTopPerformerOverTopFunds() {
        let funds = [
            fund("BTC", value: 5000, gainPct: 15.2),
            fund("ETH", value: 8000, gainPct: 42.0),
        ]
        let portfolioBest = fund("NVDA", platform: "Fidelity", value: 3000, gainPct: 88.5)
        let snap = snapshot(activeFunds: 9, topFunds: funds, topPerformer: portfolioBest)

        let top = PortfolioVoiceSummary.topPerformingFund(snap)
        XCTAssertEqual(top?.ticker, "NVDA")

        let phrase = PortfolioVoiceSummary.topPerformer(snap)
        XCTAssertTrue(phrase.contains("NVDA"))
        XCTAssertTrue(phrase.contains("Fidelity"))
        XCTAssertTrue(phrase.contains("+88.5%"))
    }

    func testTopPerformerNoFunds() {
        XCTAssertEqual(
            PortfolioVoiceSummary.topPerformer(snapshot(topFunds: [])),
            PortfolioVoiceSummary.noDataMessage
        )
        XCTAssertNil(PortfolioVoiceSummary.topPerformingFund(nil))
    }

    // MARK: - Morning Summary

    func testMorningSummaryWithActionsDue() {
        let funds = [
            fund("BTC", value: 5000, gainPct: 22.0, due: true, action: "BUY", amount: 150),
        ]
        let phrase = PortfolioVoiceSummary.morningSummary(
            snapshot(actionableCount: 2, topFunds: funds),
            now: utcDate(hour: 9),
            calendar: utcCalendar()
        )
        XCTAssertTrue(phrase.hasPrefix("Good morning."))
        XCTAssertTrue(phrase.contains("2 actions are due today"))
        XCTAssertTrue(phrase.contains("BUY BTC"))
    }

    func testMorningSummaryUsesFirstDueFundEvenWhenTopPerformerIsNotDue() {
        let topPerformer = fund("NVDA", value: 9000, gainPct: 95.0, due: false)
        let funds = [
            fund("SKIP", value: 1000, gainPct: 5.0, due: true, action: "   "),
            fund("ETH", value: 4000, gainPct: 12.0, due: true, action: "BUY", amount: 250),
            fund("SOL", value: 2000, gainPct: 8.0, due: true, action: "SELL", amount: 100),
            topPerformer,
        ]
        let phrase = PortfolioVoiceSummary.morningSummary(
            snapshot(actionableCount: 3, topFunds: funds, topPerformer: topPerformer),
            now: utcDate(hour: 8, minute: 30),
            calendar: utcCalendar()
        )
        XCTAssertTrue(phrase.hasPrefix("Good morning."))
        XCTAssertTrue(phrase.contains("3 actions are due today."))
        XCTAssertTrue(phrase.contains("For example, BUY ETH"))
        XCTAssertFalse(phrase.contains("NVDA"))
        XCTAssertFalse(phrase.contains("SKIP"))
    }

    func testMorningSummaryOmitsExampleWhenNoDueFundHasRecommendedAction() {
        let funds = [
            fund("BTC", value: 5000, gainPct: 22.0, due: true, action: nil),
            fund("ETH", value: 3000, gainPct: 10.0, due: true, action: "  "),
            fund("SOL", value: 2000, gainPct: 15.0, due: false, action: "BUY", amount: 100),
        ]
        let phrase = PortfolioVoiceSummary.morningSummary(
            snapshot(actionableCount: 2, topFunds: funds),
            now: utcDate(hour: 10),
            calendar: utcCalendar()
        )
        XCTAssertTrue(phrase.contains("2 actions are due today."))
        XCTAssertFalse(phrase.contains("For example"))
    }

    func testMorningSummaryTimeOfDayGreetings() {
        let calendar = utcCalendar()
        let snap = snapshot(actionableCount: 0)

        XCTAssertTrue(
            PortfolioVoiceSummary.morningSummary(snap, now: utcDate(hour: 0), calendar: calendar)
                .hasPrefix("Good morning.")
        )
        XCTAssertTrue(
            PortfolioVoiceSummary.morningSummary(snap, now: utcDate(hour: 11, minute: 59), calendar: calendar)
                .hasPrefix("Good morning.")
        )
        XCTAssertTrue(
            PortfolioVoiceSummary.morningSummary(snap, now: utcDate(hour: 12), calendar: calendar)
                .hasPrefix("Good afternoon.")
        )
        XCTAssertTrue(
            PortfolioVoiceSummary.morningSummary(snap, now: utcDate(hour: 16, minute: 59), calendar: calendar)
                .hasPrefix("Good afternoon.")
        )
        XCTAssertTrue(
            PortfolioVoiceSummary.morningSummary(snap, now: utcDate(hour: 17), calendar: calendar)
                .hasPrefix("Good evening.")
        )
        XCTAssertTrue(
            PortfolioVoiceSummary.morningSummary(snap, now: utcDate(hour: 23, minute: 59), calendar: calendar)
                .hasPrefix("Good evening.")
        )
    }

    func testMorningSummarySingleActionGrammar() {
        let funds = [fund("BTC", value: 5000, gainPct: 5.0, due: true, action: "BUY")]
        let phrase = PortfolioVoiceSummary.morningSummary(
            snapshot(actionableCount: 1, topFunds: funds),
            now: utcDate(hour: 9),
            calendar: utcCalendar()
        )
        XCTAssertTrue(phrase.contains("1 action is due today"))
    }

    func testMorningSummaryNoActionsDue() {
        let phrase = PortfolioVoiceSummary.morningSummary(
            snapshot(actionableCount: 0),
            now: utcDate(hour: 9),
            calendar: utcCalendar()
        )
        XCTAssertTrue(phrase.contains("No DCA actions are due today"))
    }

    func testMorningSummaryOmitsSnoozedFundsFromDueExampleAndCount() {
        let partiallySnoozed = [
            fund("BTC", value: 5000, gainPct: 22.0, due: false, action: "BUY", amount: 150),
            fund("ETH", value: 3000, gainPct: 12.0, due: true, action: "BUY", amount: 200),
        ]
        let partialPhrase = PortfolioVoiceSummary.morningSummary(
            snapshot(actionableCount: 1, topFunds: partiallySnoozed),
            now: utcDate(hour: 9),
            calendar: utcCalendar()
        )
        XCTAssertTrue(partialPhrase.contains("1 action is due today."))
        XCTAssertTrue(partialPhrase.contains("For example, BUY ETH"))
        XCTAssertFalse(partialPhrase.contains("BTC"))

        let allSnoozed = [
            fund("BTC", value: 5000, gainPct: 22.0, due: false, action: "BUY", amount: 150),
            fund("ETH", value: 3000, gainPct: 12.0, due: false, action: "BUY", amount: 200),
        ]
        let allSnoozedPhrase = PortfolioVoiceSummary.morningSummary(
            snapshot(actionableCount: 0, topFunds: allSnoozed),
            now: utcDate(hour: 9),
            calendar: utcCalendar()
        )
        XCTAssertTrue(allSnoozedPhrase.contains("No DCA actions are due today."))
        XCTAssertFalse(allSnoozedPhrase.contains("BTC"))
        XCTAssertFalse(allSnoozedPhrase.contains("ETH"))
    }

    func testMorningSummaryNoData() {
        XCTAssertEqual(
            PortfolioVoiceSummary.morningSummary(nil),
            PortfolioVoiceSummary.noDataMessage
        )
    }
}

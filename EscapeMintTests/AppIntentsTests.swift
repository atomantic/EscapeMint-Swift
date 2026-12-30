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
        totalFunds: Int? = nil,
        actionableCount: Int = 0,
        topFunds: [WidgetFundSnapshot] = [],
        topPerformer: WidgetFundSnapshot? = nil,
        updatedAt: Date = Date()
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            totalValue: totalValue,
            totalGainUsd: totalGainUsd,
            totalGainPct: totalGainPct,
            activeFunds: activeFunds,
            totalFunds: totalFunds,
            actionableCount: actionableCount,
            topFunds: topFunds,
            topPerformer: topPerformer,
            updatedAt: updatedAt
        )
    }

    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func utcDate(
        year: Int = 2026,
        month: Int = 6,
        day: Int = 15,
        hour: Int,
        minute: Int = 0
    ) -> Date {
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        return utcCalendar().date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func normalizedSpaces(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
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

        let staleSnap = snapshot(updatedAt: utcDate(day: 14, hour: 12))
        let lockedPayload = portfolioIntentPayload(
            snapshot: staleSnap,
            useProvidedSnapshot: true,
            isExternalPortfolioLocked: true,
            now: utcDate(day: 15, hour: 9),
            calendar: utcCalendar(),
            locale: Locale(identifier: "en_US")
        ) { PortfolioVoiceSummary.morningSummary($0) }
        XCTAssertEqual(lockedPayload.message, lockedPortfolioMessage)
        XCTAssertNil(lockedPayload.freshnessCaption)
    }

    func testMorningSummaryIntentSnippetHeadlineMatchesTimeOfDayBoundaries() {
        let calendar = utcCalendar()
        XCTAssertEqual(MorningSummaryIntent.snippetHeadline(for: utcDate(hour: 0), calendar: calendar), "Morning Summary")
        XCTAssertEqual(MorningSummaryIntent.snippetHeadline(for: utcDate(hour: 11, minute: 59), calendar: calendar), "Morning Summary")
        XCTAssertEqual(MorningSummaryIntent.snippetHeadline(for: utcDate(hour: 12), calendar: calendar), "Afternoon Summary")
        XCTAssertEqual(MorningSummaryIntent.snippetHeadline(for: utcDate(hour: 16, minute: 59), calendar: calendar), "Afternoon Summary")
        XCTAssertEqual(MorningSummaryIntent.snippetHeadline(for: utcDate(hour: 17), calendar: calendar), "Evening Summary")
        XCTAssertEqual(MorningSummaryIntent.snippetHeadline(for: utcDate(hour: 23, minute: 59), calendar: calendar), "Evening Summary")
    }

    func testPortfolioIntentPayloadIncludesFreshnessCaptionOnlyWhenStale() {
        let calendar = utcCalendar()
        let locale = Locale(identifier: "en_US")
        let now = utcDate(month: 10, day: 15, hour: 9)

        let freshSnap = snapshot(updatedAt: utcDate(month: 10, day: 15, hour: 8))
        let freshPayload = portfolioIntentPayload(
            snapshot: freshSnap,
            useProvidedSnapshot: true,
            isExternalPortfolioLocked: false,
            now: now,
            calendar: calendar,
            locale: locale
        ) { PortfolioVoiceSummary.portfolioValue($0, now: now, calendar: calendar, locale: locale) }
        XCTAssertNil(freshPayload.freshnessCaption)

        let staleSnap = snapshot(updatedAt: utcDate(month: 10, day: 14, hour: 18))
        let stalePayload = portfolioIntentPayload(
            snapshot: staleSnap,
            useProvidedSnapshot: true,
            isExternalPortfolioLocked: false,
            now: now,
            calendar: calendar,
            locale: locale
        ) { PortfolioVoiceSummary.portfolioValue($0, now: now, calendar: calendar, locale: locale) }
        XCTAssertEqual(stalePayload.freshnessCaption.map(normalizedSpaces), "Updated Oct 14")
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
            snapshot(actionableCount: 2, topFunds: funds, updatedAt: utcDate(hour: 8)),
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
            snapshot(actionableCount: 3, topFunds: funds, topPerformer: topPerformer, updatedAt: utcDate(hour: 8)),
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
            snapshot(actionableCount: 2, topFunds: funds, updatedAt: utcDate(hour: 9)),
            now: utcDate(hour: 10),
            calendar: utcCalendar()
        )
        XCTAssertTrue(phrase.contains("2 actions are due today."))
        XCTAssertFalse(phrase.contains("For example"))
    }

    func testMorningSummaryTimeOfDayGreetings() {
        let calendar = utcCalendar()
        let snap = snapshot(actionableCount: 0, updatedAt: utcDate(hour: 0))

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
            snapshot(actionableCount: 1, topFunds: funds, updatedAt: utcDate(hour: 8)),
            now: utcDate(hour: 9),
            calendar: utcCalendar()
        )
        XCTAssertTrue(phrase.contains("1 action is due today"))
    }

    func testMorningSummaryNoActionsDue() {
        let phrase = PortfolioVoiceSummary.morningSummary(
            snapshot(actionableCount: 0, updatedAt: utcDate(hour: 8)),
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
            snapshot(actionableCount: 1, topFunds: partiallySnoozed, updatedAt: utcDate(hour: 8)),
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
            snapshot(actionableCount: 0, topFunds: allSnoozed, updatedAt: utcDate(hour: 8)),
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
        let modernEmpty = snapshot(totalValue: 0, totalGainUsd: 0, totalGainPct: 0, activeFunds: 0, totalFunds: 0)
        XCTAssertEqual(
            PortfolioVoiceSummary.morningSummary(modernEmpty),
            PortfolioVoiceSummary.noDataMessage
        )
        XCTAssertEqual(
            PortfolioVoiceSummary.topPerformer(modernEmpty),
            PortfolioVoiceSummary.noDataMessage
        )
    }

    // MARK: - All-Closed Portfolios (Modern, Legacy, Zero-Active Nonzero-Value)

    func testModernAllClosedPortfolioVoiceSummaries() {
        let calendar = utcCalendar()
        let locale = Locale(identifier: "en_US")
        let now = utcDate(month: 10, day: 15, hour: 14)

        let closedGain = snapshot(
            totalValue: 0,
            totalGainUsd: 500,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 2,
            actionableCount: 0,
            topFunds: [],
            updatedAt: utcDate(month: 10, day: 15, hour: 10)
        )
        let valueGain = PortfolioVoiceSummary.portfolioValue(closedGain, now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(valueGain.contains("All funds in your portfolio are closed"))
        XCTAssertTrue(valueGain.contains("$500"))
        XCTAssertTrue(valueGain.contains("realized gains"))
        XCTAssertNotEqual(valueGain, PortfolioVoiceSummary.noDataMessage)

        let topGain = PortfolioVoiceSummary.topPerformer(closedGain, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(topGain, PortfolioVoiceSummary.noActiveFundsMessage)
        XCTAssertNotEqual(topGain, PortfolioVoiceSummary.noDataMessage)

        let summaryGain = PortfolioVoiceSummary.morningSummary(closedGain, now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(summaryGain.hasPrefix("Good afternoon."))
        XCTAssertTrue(summaryGain.contains("All funds in your portfolio are closed"))
        XCTAssertTrue(summaryGain.contains("$500"))
        XCTAssertFalse(summaryGain.contains("across 0 funds"))
        XCTAssertFalse(summaryGain.contains("due today"))

        let closedLoss = snapshot(
            totalValue: 0,
            totalGainUsd: -250,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: utcDate(month: 10, day: 15, hour: 10)
        )
        let valueLoss = PortfolioVoiceSummary.portfolioValue(closedLoss, now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(valueLoss.contains("$250"))
        XCTAssertTrue(valueLoss.contains("realized losses"))

        let closedZeroGain = snapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 1,
            actionableCount: 0,
            topFunds: [],
            updatedAt: utcDate(month: 10, day: 15, hour: 10)
        )
        let valueZero = PortfolioVoiceSummary.portfolioValue(closedZeroGain, now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(valueZero.contains("All funds in your portfolio are closed"))
        XCTAssertNotEqual(valueZero, PortfolioVoiceSummary.noDataMessage)
    }

    func testLegacyAllClosedPortfolioVoiceSummaries() {
        let calendar = utcCalendar()
        let locale = Locale(identifier: "en_US")
        let now = utcDate(month: 10, day: 15, hour: 9)

        // Legacy snapshot omits `totalFunds` (nil) but retains nonzero `totalGainUsd`.
        let legacyClosed = snapshot(
            totalValue: 0,
            totalGainUsd: 1_250,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: nil,
            actionableCount: 0,
            topFunds: [],
            updatedAt: utcDate(month: 10, day: 15, hour: 8)
        )
        let valuePhrase = PortfolioVoiceSummary.portfolioValue(legacyClosed, now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(valuePhrase.contains("All funds in your portfolio are closed"))
        XCTAssertTrue(valuePhrase.contains("$1,250"))
        XCTAssertTrue(valuePhrase.contains("realized gains"))

        let topPhrase = PortfolioVoiceSummary.topPerformer(legacyClosed, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(topPhrase, PortfolioVoiceSummary.noActiveFundsMessage)

        let summaryPhrase = PortfolioVoiceSummary.morningSummary(legacyClosed, now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(summaryPhrase.hasPrefix("Good morning."))
        XCTAssertTrue(summaryPhrase.contains("All funds in your portfolio are closed"))
        XCTAssertTrue(summaryPhrase.contains("$1,250"))
        XCTAssertFalse(summaryPhrase.contains("across 0 funds"))
    }

    func testZeroActiveNonzeroValueSnapshotAvoidsAcrossZeroFunds() {
        let calendar = utcCalendar()
        let locale = Locale(identifier: "en_US")
        let now = utcDate(month: 10, day: 15, hour: 19)

        let zeroActiveWithValue = snapshot(
            totalValue: 5_000,
            totalGainUsd: 200,
            totalGainPct: 4.0,
            activeFunds: 0,
            totalFunds: nil,
            actionableCount: 0,
            topFunds: [],
            updatedAt: utcDate(month: 10, day: 15, hour: 18)
        )
        let valuePhrase = PortfolioVoiceSummary.portfolioValue(zeroActiveWithValue, now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(valuePhrase.contains("All funds in your portfolio are closed"))
        XCTAssertTrue(valuePhrase.contains("$5,000"))

        let topPhrase = PortfolioVoiceSummary.topPerformer(zeroActiveWithValue, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(topPhrase, PortfolioVoiceSummary.noActiveFundsMessage)

        let summaryPhrase = PortfolioVoiceSummary.morningSummary(zeroActiveWithValue, now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(summaryPhrase.hasPrefix("Good evening."))
        XCTAssertTrue(summaryPhrase.contains("$5,000"))
        XCTAssertTrue(summaryPhrase.contains("All funds in your portfolio are closed"))
        XCTAssertFalse(summaryPhrase.contains("across 0 funds"))
    }

    // MARK: - Snapshot Freshness & Stale Briefings

    func testPriorDaySnapshotQualifiesVoiceResponsesAndReplacesDueToday() {
        let calendar = utcCalendar()
        let locale = Locale(identifier: "en_US")
        let now = utcDate(month: 10, day: 15, hour: 9)
        let yesterday = utcDate(month: 10, day: 14, hour: 18)
        let funds = [
            fund("BTC", platform: "Coinbase", value: 5000, gainPct: 22.0, due: true, action: "BUY", amount: 150),
        ]

        let staleDueSnap = snapshot(
            activeFunds: 2,
            totalFunds: 2,
            actionableCount: 2,
            topFunds: funds,
            updatedAt: yesterday
        )

        let valuePhrase = normalizedSpaces(
            PortfolioVoiceSummary.portfolioValue(staleDueSnap, now: now, calendar: calendar, locale: locale)
        )
        XCTAssertTrue(valuePhrase.contains("Updated Oct 14"))
        XCTAssertTrue(valuePhrase.contains("Open EscapeMint to refresh."))

        let topPhrase = normalizedSpaces(
            PortfolioVoiceSummary.topPerformer(staleDueSnap, now: now, calendar: calendar, locale: locale)
        )
        XCTAssertTrue(topPhrase.contains("BTC"))
        XCTAssertTrue(topPhrase.contains("Updated Oct 14"))
        XCTAssertTrue(topPhrase.contains("Open EscapeMint to refresh."))

        let summaryDue = normalizedSpaces(
            PortfolioVoiceSummary.morningSummary(staleDueSnap, now: now, calendar: calendar, locale: locale)
        )
        XCTAssertTrue(summaryDue.hasPrefix("Good morning."))
        XCTAssertTrue(summaryDue.contains("Updated Oct 14."))
        XCTAssertTrue(summaryDue.contains("As of that update, 2 actions were due."))
        XCTAssertTrue(summaryDue.contains("At that time, one recommendation was BUY BTC, around $150."))
        XCTAssertFalse(summaryDue.contains("For example, BUY BTC"))
        XCTAssertTrue(summaryDue.contains("Open EscapeMint to refresh."))
        XCTAssertFalse(summaryDue.contains("due today"))

        let staleSingleDueSnap = snapshot(
            activeFunds: 2,
            totalFunds: 2,
            actionableCount: 1,
            topFunds: funds,
            updatedAt: yesterday
        )
        let summarySingleDue = normalizedSpaces(
            PortfolioVoiceSummary.morningSummary(staleSingleDueSnap, now: now, calendar: calendar, locale: locale)
        )
        XCTAssertTrue(summarySingleDue.contains("As of that update, 1 action was due."))
        XCTAssertTrue(summarySingleDue.contains("At that time, the recommendation was BUY BTC, around $150."))
        XCTAssertFalse(summarySingleDue.contains("For example, BUY BTC"))
        XCTAssertFalse(summarySingleDue.contains("due today"))

        let staleNoDueSnap = snapshot(
            activeFunds: 2,
            totalFunds: 2,
            actionableCount: 0,
            topFunds: [],
            updatedAt: yesterday
        )
        let summaryNoDue = normalizedSpaces(
            PortfolioVoiceSummary.morningSummary(staleNoDueSnap, now: now, calendar: calendar, locale: locale)
        )
        XCTAssertTrue(summaryNoDue.contains("Updated Oct 14."))
        XCTAssertTrue(summaryNoDue.contains("As of that update, no DCA actions were due."))
        XCTAssertTrue(summaryNoDue.contains("Open EscapeMint to refresh."))
        XCTAssertFalse(summaryNoDue.contains("due today"))
    }

    func testStaleFreshnessCaptionAndSummaryHeadlineBoundaries() {
        let calendar = utcCalendar()
        let locale = Locale(identifier: "en_US")
        let now = utcDate(month: 10, day: 15, hour: 15)

        let freshSnap = snapshot(updatedAt: utcDate(month: 10, day: 15, hour: 8))
        XCTAssertNil(
            PortfolioVoiceSummary.staleFreshnessCaption(for: freshSnap, now: now, calendar: calendar, locale: locale)
        )

        let staleSnap = snapshot(updatedAt: utcDate(month: 10, day: 14, hour: 23, minute: 59))
        XCTAssertEqual(
            PortfolioVoiceSummary.staleFreshnessCaption(for: staleSnap, now: now, calendar: calendar, locale: locale)
                .map(normalizedSpaces),
            "Updated Oct 14"
        )

        let staleEmpty = snapshot(
            totalValue: 0,
            totalGainUsd: 0,
            totalGainPct: 0,
            activeFunds: 0,
            totalFunds: 0,
            updatedAt: utcDate(month: 10, day: 14, hour: 12)
        )
        XCTAssertNil(
            PortfolioVoiceSummary.staleFreshnessCaption(for: staleEmpty, now: now, calendar: calendar, locale: locale)
        )
        XCTAssertNil(
            PortfolioVoiceSummary.staleFreshnessCaption(for: nil, now: now, calendar: calendar, locale: locale)
        )

        XCTAssertEqual(PortfolioVoiceSummary.summaryHeadline(for: utcDate(hour: 0), calendar: calendar), "Morning Summary")
        XCTAssertEqual(PortfolioVoiceSummary.summaryHeadline(for: utcDate(hour: 11, minute: 59), calendar: calendar), "Morning Summary")
        XCTAssertEqual(PortfolioVoiceSummary.summaryHeadline(for: utcDate(hour: 12), calendar: calendar), "Afternoon Summary")
        XCTAssertEqual(PortfolioVoiceSummary.summaryHeadline(for: utcDate(hour: 16, minute: 59), calendar: calendar), "Afternoon Summary")
        XCTAssertEqual(PortfolioVoiceSummary.summaryHeadline(for: utcDate(hour: 17), calendar: calendar), "Evening Summary")
        XCTAssertEqual(PortfolioVoiceSummary.summaryHeadline(for: utcDate(hour: 23, minute: 59), calendar: calendar), "Evening Summary")
    }
}

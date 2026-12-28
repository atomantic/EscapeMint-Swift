import XCTest
@testable import EscapeMint

final class InstrumentTests: XCTestCase {
    func testIntervalCapsAtDeadlineWithoutInventingFutureProgress() throws {
        var fund = PreviewData.stockFund
        fund.config.interval_days = 7
        let upcoming = try XCTUnwrap(ReviewInterval(fund: fund, today: "2025-03-21"))
        XCTAssertEqual(upcoming.elapsed, 4)
        XCTAssertEqual(upcoming.status(due: false), "4 days elapsed")
        let late = try XCTUnwrap(ReviewInterval(fund: fund, today: "2025-03-25"))
        XCTAssertEqual(late.status(due: true), "1 day overdue")
        XCTAssertEqual(late.status(due: false), "8 days elapsed")
        XCTAssertEqual(upcoming.progress, 4.0 / 7, accuracy: 0.0001)
        XCTAssertEqual(ReviewInterval(fund: fund, today: "2025-03-31")?.progress, 1)
        XCTAssertNil(ReviewInterval(fund: fund, today: "2025-03-16"))
        fund.config.interval_days = 0
        XCTAssertNil(ReviewInterval(fund: fund, today: "2025-03-31"))
        fund.config.interval_days = 7
        fund.entries = []
        XCTAssertNil(ReviewInterval(fund: fund, today: "2025-03-31"))
        XCTAssertNil(ReviewInterval(fund: PreviewData.cashFund, today: "2025-03-31"))
        XCTAssertNil(ReviewInterval(fund: PreviewData.closedFund, today: "2025-03-31"))
    }

    func testMixReconcilesAndClassifiesCash() throws {
        let members = [PreviewData.stockSummary, PreviewData.cashSummary]
        let mix = PortfolioMix(active: members)
        XCTAssertEqual(mix.parts.reduce(0) { $0 + $1.fraction }, 1, accuracy: 0.00001)
        let cash = try XCTUnwrap(mix.parts.first { $0.id == .liquidity })
        XCTAssertEqual(cash.value, members[1].currentValue)
        XCTAssertTrue(PortfolioMix(active: []).parts.isEmpty)
    }

    @MainActor
    func testTraceUsesPostTradeEquityAndBoundsWork() {
        let first = FundEntry(date: "2025-01-01", value: 10, action: .BUY, amount: 10)
        let second = FundEntry(date: "2025-01-02", value: 15)
        XCTAssertEqual(EntryTrace.samples([first, second]), [1, 0])
        XCTAssertEqual(EntryTrace.samples(Array(repeating: first, count: 100)), Array(repeating: 0.5, count: 24))
        XCTAssertTrue(EntryTrace.samples([first]).isEmpty)
        XCTAssertTrue(EntryTrace.samples([first, FundEntry(date: "2025-01-03", value: .nan)]).isEmpty)
    }

    @MainActor
    func testCashTraceUsesBalancesIncludingExplicitZero() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 12, cash: 40),
            FundEntry(date: "2025-01-02", value: 14, cash: 0),
            FundEntry(date: "2025-01-03", value: 10)
        ]
        XCTAssertEqual(EntryTrace.samples(entries, isCash: true), [1, 0, 0.25])
    }

    func testCursorOnlyLinksMatchingDatesAndRejectsLateClear() throws {
        let points = computePortfolioTimeSeries([PreviewData.stockFund])
        let first = try XCTUnwrap(points.first)
        let last = try XCTUnwrap(points.last)
        let a = UUID(), b = UUID()
        let cursor = ChartCursor()
        cursor.update(first.date, from: a)
        XCTAssertEqual(cursor.matchingIndex(in: points), 0)
        XCTAssertNil(cursor.matchingIndex(in: [last]))
        cursor.update(last.date, from: b)
        cursor.update(nil, from: a)
        XCTAssertEqual(cursor.matchingIndex(in: points), points.count - 1)
        cursor.update(nil, from: b)
        XCTAssertNil(cursor.matchingIndex(in: points))
    }
}

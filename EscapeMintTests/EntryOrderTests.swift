import XCTest
@testable import EscapeMint

/// Issue #161: stored entry histories stay in date order, so `entries.last` is the
/// newest entry even after a backdated append or a date edit.
@MainActor
final class EntryOrderTests: XCTestCase {
    private var disk: FundStore!
    private var store: FundDataStore!
    private let platform = "ordertest"

    override func setUp() async throws {
        try await super.setUp()
        disk = makeIsolatedFundStore()
        store = FundDataStore(store: disk)
    }

    private func makeFund(ticker: String, entries: [FundEntry], intervalDays: Int = 7) -> FundData {
        FundData(
            platform: platform, ticker: ticker,
            config: FundConfig(fund_type: .crypto, status: .active, interval_days: intervalDays, manage_cash: true),
            entries: entries
        )
    }

    private func dateString(daysFromToday days: Int) -> String {
        isoDateFormatter.string(from: Calendar.current.date(byAdding: .day, value: days, to: Date())!)
    }

    // MARK: - Pure helpers

    func testInsertChronologicallyPlacesBackdatedEntryAndKeepsSameDateOrder() {
        var entries = [
            FundEntry(date: "2025-01-01", value: 1, notes: "a"),
            FundEntry(date: "2025-01-08", value: 2, notes: "b"),
            FundEntry(date: "2025-01-15", value: 3, notes: "c"),
        ]
        insertChronologically(FundEntry(date: "2025-01-08", value: 4, notes: "d"), into: &entries)
        insertChronologically(FundEntry(date: "2024-12-31", value: 5, notes: "e"), into: &entries)
        insertChronologically(FundEntry(date: "2025-02-01", value: 6, notes: "f"), into: &entries)
        XCTAssertEqual(entries.map(\.notes), ["e", "a", "b", "d", "c", "f"])
    }

    func testSortedChronologicallyIsStable() {
        let entries = [
            FundEntry(date: "2025-01-08", value: 1, notes: "a"),
            FundEntry(date: "2025-01-01", value: 2, notes: "b"),
            FundEntry(date: "2025-01-08", value: 3, notes: "c"),
            FundEntry(date: "2025-01-01", value: 4, notes: "d"),
        ]
        XCTAssertEqual(sortedChronologically(entries).map(\.notes), ["b", "d", "a", "c"])
    }

    func testSortedChronologicallyAlreadySortedFastPathAndEdgeCases() {
        XCTAssertTrue(sortedChronologically([]).isEmpty)

        let single = [FundEntry(date: "2025-01-01", value: 1, notes: "only")]
        XCTAssertEqual(sortedChronologically(single).map(\.notes), ["only"])

        let alreadySortedWithTies = [
            FundEntry(date: "2025-01-01", value: 1, notes: "a"),
            FundEntry(date: "2025-01-01", value: 2, notes: "b"),
            FundEntry(date: "2025-01-08", value: 3, notes: "c"),
            FundEntry(date: "2025-01-08", value: 4, notes: "d"),
            FundEntry(date: "2025-01-15", value: 5, notes: "e"),
        ]
        XCTAssertEqual(sortedChronologically(alreadySortedWithTies).map(\.notes), ["a", "b", "c", "d", "e"])

        // Single inversion at the tail triggers stable sort without disturbing earlier ties.
        let tailInversion = [
            FundEntry(date: "2025-01-01", value: 1, notes: "a"),
            FundEntry(date: "2025-01-08", value: 2, notes: "b"),
            FundEntry(date: "2025-01-08", value: 3, notes: "c"),
            FundEntry(date: "2025-01-05", value: 4, notes: "backfill"),
        ]
        XCTAssertEqual(sortedChronologically(tailInversion).map(\.notes), ["a", "backfill", "b", "c"])
    }

    // MARK: - Disk

    func testOutOfOrderTSVLoadsSorted() throws {
        let text = buildTSV([
            FundEntry(date: "2025-01-15", value: 3, notes: "c"),
            FundEntry(date: "2025-01-01", value: 1, notes: "a"),
            FundEntry(date: "2025-01-15", value: 4, notes: "d"),
            FundEntry(date: "2025-01-08", value: 2, notes: "b"),
        ])
        XCTAssertEqual(try XCTUnwrap(readableTSV(text)).map(\.notes), ["a", "b", "c", "d"])
    }

    func testBackdatedAppendIsStoredInDateOrderInMemoryAndOnDisk() async throws {
        let fund = makeFund(ticker: "aaa", entries: [
            FundEntry(date: "2025-01-01", value: 1000, notes: "first"),
            FundEntry(date: "2025-01-15", value: 1100, notes: "newest"),
        ])
        await store.addFund(fund)

        await store.appendEntry(fundId: fund.id, entry: FundEntry(date: "2025-01-08", value: 1050, notes: "backfill"))
        await store.appendEntry(fundId: fund.id, entry: FundEntry(date: "2025-01-15", value: 1120, notes: "same-day"))

        let expected = ["first", "backfill", "newest", "same-day"]
        XCTAssertEqual(try XCTUnwrap(store.fund(byId: fund.id)).entries.map(\.notes), expected)

        let tsvURL = disk.fundsDirectory.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory)
        let rows = try String(contentsOf: tsvURL, encoding: .utf8).split(separator: "\n").dropFirst()
        XCTAssertEqual(rows.map { String($0.prefix(10)) }, ["2025-01-01", "2025-01-08", "2025-01-15", "2025-01-15"],
                       "TSV rows themselves should be in date order")
        XCTAssertEqual(try XCTUnwrap(readableTSV(try String(contentsOf: tsvURL, encoding: .utf8))).map(\.notes), expected)
    }

    func testInOrderAppendStaysAFastAppend() async throws {
        let fund = makeFund(ticker: "bbb", entries: [FundEntry(date: "2025-01-01", value: 1000)])
        await store.addFund(fund)
        let tsvURL = disk.fundsDirectory.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory)
        let before = try Data(contentsOf: tsvURL)

        try await disk.appendEntry(fundId: fund.id, entry: FundEntry(date: "2025-01-01", value: 1010))

        let after = try Data(contentsOf: tsvURL)
        XCTAssertEqual(after.prefix(before.count), before, "an on-or-after append should not rewrite earlier rows")
    }

    func testReplaceEntriesResortsAfterDateMovedEarlier() async throws {
        let fund = makeFund(ticker: "ccc", entries: [
            FundEntry(date: "2025-01-01", value: 1000, notes: "a"),
            FundEntry(date: "2025-01-08", value: 1050, notes: "b"),
            FundEntry(date: "2025-01-15", value: 1100, notes: "c"),
        ])
        await store.addFund(fund)
        let live = try XCTUnwrap(store.fund(byId: fund.id))
        var moved = live.entries[2]
        moved.date = "2025-01-05"

        let replaced = await store.replaceEntry(fundId: fund.id, original: live.entries[2], index: 2, with: moved)
        XCTAssertTrue(replaced)

        XCTAssertEqual(try XCTUnwrap(store.fund(byId: fund.id)).entries.map(\.notes), ["a", "c", "b"])
        let onDiskRaw = await disk.readFundById(fund.id)
        XCTAssertEqual(try XCTUnwrap(onDiskRaw).entries.map(\.notes), ["a", "c", "b"])
    }

    // MARK: - Readers of entries.last

    func testDueForActionUsesNewestEntryAfterBackdatedAppend() async throws {
        let fund = makeFund(ticker: "ddd", entries: [FundEntry(date: todayString(), value: 1000)], intervalDays: 7)
        await store.addFund(fund)

        await store.appendEntry(fundId: fund.id, entry: FundEntry(date: dateString(daysFromToday: -30), value: 900))

        let summary = try XCTUnwrap(store.summary(byId: fund.id))
        XCTAssertFalse(summary.isDueForAction, "today's entry is the newest, so the fund is not due")
    }

    func testNextDCADateUsesNewestEntryAfterBackdatedAppend() async throws {
        let newest = dateString(daysFromToday: 100)
        let fund = makeFund(ticker: "eee", entries: [FundEntry(date: newest, value: 1000)], intervalDays: 7)
        await store.addFund(fund)
        await store.appendEntry(fundId: fund.id, entry: FundEntry(date: dateString(daysFromToday: 50), value: 900))

        let manager = DCANotificationManager(center: FakeNotificationCenter(), isEnabled: true,
                                             defaults: makeScratchDefaults())
        let next = try XCTUnwrap(manager.computeNextDCADate(
            fund: try XCTUnwrap(store.fund(byId: fund.id)), intervalDays: 7))

        let cal = Calendar.current
        let expected = cal.date(byAdding: .day, value: 7, to: isoDateFormatter.date(from: newest)!)!
        XCTAssertTrue(cal.isDate(next, inSameDayAs: expected), "reminder should follow the newest entry, not the backfill")
    }
}

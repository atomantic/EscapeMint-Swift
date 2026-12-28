import XCTest
@testable import EscapeMint

/// Issue #156: appends must respect the file's own header, and a missing TSV must
/// surface as an error rather than a silent no-op.
final class TSVAppendTests: XCTestCase {
    private var dir: URL!
    private var store: FundStore!
    private let canonicalHeader = "date\tvalue\tcash\taction\tamount\tshares\tprice\tdividend\texpense\tcash_interest\tfund_size\tmargin_available\tmargin_borrowed\tmargin_expense\tnotes\tcontracts\tentry_price\tliquidation_price\tunrealized_pnl\tmargin_locked\tfee\tmargin"

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appending(path: "EscapeMintTSVAppendTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = FundStore(fundsDirectory: dir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func tsvURL(_ id: String) -> URL { dir.appending(path: "\(id).tsv", directoryHint: .notDirectory) }

    private func write(_ id: String, _ text: String) throws {
        try text.write(to: tsvURL(id), atomically: true, encoding: .utf8)
    }

    func testLegacy24ColumnHeaderIsNormalizedOnAppend() async throws {
        let legacy = "date\tvalue\tcash\taction\tamount\tshares\tprice\tdividend\texpense\tcash_interest\tfund_size\tmargin_available\tmargin_borrowed\tmargin_expense\tnotes\tcontracts\tentry_price\tliquidation_price\tunrealized_pnl\tfunding_profit\tfunding_loss\tmargin_locked\tfee\tmargin"
        let row = ["2025-01-01", "1000", "", "BUY", "500", "", "", "", "", "", "", "", "", "", "old", "", "", "", "", "", "", "42", "", ""]
        try write("legacy", legacy + "\n" + row.joined(separator: "\t") + "\n")

        try await store.appendEntry(fundId: "legacy", entry: FundEntry(
            date: "2025-01-08", value: 1100, notes: "typed note", fee: 1.5, margin: 750))

        let text = try String(contentsOf: tsvURL("legacy"), encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").first.map(String.init), canonicalHeader)
        let entries = try XCTUnwrap(readableTSV(text))
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].amount, 500)
        XCTAssertEqual(entries[0].notes, "old")
        XCTAssertEqual(entries[0].margin_locked, 42)
        XCTAssertEqual(entries[1].notes, "typed note")
        XCTAssertEqual(entries[1].fee, 1.5)
        XCTAssertEqual(entries[1].margin, 750)
        XCTAssertNil(entries[1].margin_locked)
    }

    func testOldWebHeaderKeepsExistingRowValues() async throws {
        // 2025-12-31 layout: no cash, no margin_expense.
        let old = "date\tvalue\taction\tamount\tshares\tprice\tdividend\texpense\tcash_interest\tfund_size\tmargin_available\tmargin_borrowed\tnotes"
        try write("oldweb", old + "\n2025-01-01\t1000\tBUY\t500\t5\t100\t1\t2\t3\t4000\t6\t7\thello\n")

        try await store.appendEntry(fundId: "oldweb", entry: FundEntry(date: "2025-01-08", value: 1100, cash: 10))

        let entries = try XCTUnwrap(readableTSV(try String(contentsOf: tsvURL("oldweb"), encoding: .utf8)))
        XCTAssertEqual(entries.count, 2)
        let first = entries[0]
        XCTAssertEqual(first.value, 1000)
        XCTAssertNil(first.cash)
        XCTAssertEqual(first.action, .BUY)
        XCTAssertEqual(first.amount, 500)
        XCTAssertEqual(first.shares, 5)
        XCTAssertEqual(first.price, 100)
        XCTAssertEqual(first.dividend, 1)
        XCTAssertEqual(first.expense, 2)
        XCTAssertEqual(first.cash_interest, 3)
        XCTAssertEqual(first.fund_size, 4000)
        XCTAssertEqual(first.margin_available, 6)
        XCTAssertEqual(first.margin_borrowed, 7)
        XCTAssertEqual(first.notes, "hello")
        XCTAssertEqual(entries[1].cash, 10)
    }

    func testCanonicalHeaderAppendsInPlace() async throws {
        let original = buildTSV([FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500)])
        try write("canon", original)
        let before = try Data(contentsOf: tsvURL("canon"))

        let entry = FundEntry(date: "2025-01-08", value: 1100)
        try await store.appendEntry(fundId: "canon", entry: entry)

        let after = try Data(contentsOf: tsvURL("canon"))
        XCTAssertEqual(after.prefix(before.count), before, "existing bytes must be untouched")
        let appended = String(decoding: after.dropFirst(before.count), as: UTF8.self)
        XCTAssertEqual(appended, serializeEntry(entry) + "\n")
    }

    func testMissingFinalNewlineDoesNotMergeRows() async throws {
        let first = FundEntry(date: "2025-01-01", value: 1000, notes: "keep me")
        let next = FundEntry(date: "2025-01-08", value: 1100)
        try write("unterminated", String(buildTSV([first]).dropLast()))

        try await store.appendEntry(fundId: "unterminated", entry: next)

        XCTAssertEqual(try Data(contentsOf: tsvURL("unterminated")), Data(buildTSV([first, next]).utf8))
    }

    func testBackdatedAppendWhenFinalNotesExceedTailWindow() async throws {
        // A tail-only read starts in the zeros, which sort before the real date.
        let latest = FundEntry(date: "2025-01-08", value: 1100, notes: String(repeating: "0", count: 8192))
        let earlier = FundEntry(date: "2025-01-01", value: 1000)
        try write("long", buildTSV([latest]))

        try await store.appendEntry(fundId: "long", entry: earlier)

        // Check disk bytes because readableTSV sorts out-of-order files on read.
        XCTAssertEqual(try Data(contentsOf: tsvURL("long")), Data(buildTSV([earlier, latest]).utf8))
    }

    func testMissingTSVThrows() async throws {
        do {
            try await store.appendEntry(fundId: "ghost", entry: FundEntry(date: "2025-01-01", value: 1))
            XCTFail("appendEntry should throw for a missing TSV")
        } catch {}
        do {
            try await store.replaceEntries(fundId: "ghost", entries: [FundEntry(date: "2025-01-01", value: 1)])
            XCTFail("replaceEntries should throw for a missing TSV")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: tsvURL("ghost").path(percentEncoded: false)))
    }

    func testAppendEntriesValidatesAllDestinationsBeforeWriting() async throws {
        let original = buildTSV([FundEntry(date: "2025-01-01", value: 1000)])
        try write("present", original)
        // Dispatch through the protocol, as FundDataStore does: on the concrete type
        // the protocol-extension default shadows the actor's batch override.
        let proto: FundStoreProtocol = store
        do {
            try await proto.appendEntries([
                (fundId: "present", entry: FundEntry(date: "2025-01-08", value: 2)),
                (fundId: "ghost", entry: FundEntry(date: "2025-01-08", value: 3)),
            ])
            XCTFail("appendEntries should throw when any destination is missing")
        } catch {}
        XCTAssertEqual(try String(contentsOf: tsvURL("present"), encoding: .utf8), original)
    }

    func testReplaceEntriesValidatesAllDestinationsBeforeWriting() async throws {
        let original = buildTSV([FundEntry(date: "2025-01-01", value: 1000)])
        let protectedOriginal = buildTSV([FundEntry(date: "2025-01-01", value: 2000)])
        try write("present", original)
        try write("protected", protectedOriginal)
        let updated = FundEntry(date: "2025-01-08", value: 1500)
        // Dispatch through the protocol, as FundDataStore does: on the concrete type
        // the protocol-extension default shadows the actor's batch override.
        let proto: FundStoreProtocol = store

        do {
            try await proto.replaceEntries([
                (fundId: "present", entries: [updated], allowClearingEntries: false),
                (fundId: "ghost", entries: [updated], allowClearingEntries: false),
            ])
            XCTFail("replaceEntries should throw when any destination is missing")
        } catch {}
        XCTAssertEqual(try String(contentsOf: tsvURL("present"), encoding: .utf8), original)

        do {
            try await proto.replaceEntries([
                (fundId: "present", entries: [updated], allowClearingEntries: false),
                (fundId: "protected", entries: [], allowClearingEntries: false),
            ])
            XCTFail("replaceEntries should throw when any destination refuses an implicit clear")
        } catch {}
        XCTAssertEqual(try String(contentsOf: tsvURL("present"), encoding: .utf8), original)
        XCTAssertEqual(try String(contentsOf: tsvURL("protected"), encoding: .utf8), protectedOriginal)

        try await proto.replaceEntries([
            (fundId: "present", entries: [updated], allowClearingEntries: false),
            (fundId: "protected", entries: [], allowClearingEntries: true),
        ])
        XCTAssertEqual(try String(contentsOf: tsvURL("present"), encoding: .utf8), buildTSV([updated]))
        XCTAssertEqual(try String(contentsOf: tsvURL("protected"), encoding: .utf8), buildTSV([]))
    }

    @MainActor
    func testFundDataStoreAppendOnMissingTSVRecordsDiskError() async {
        let facade = FundDataStore(store: store)
        await facade.appendEntry(fundId: "ghost", entry: FundEntry(date: "2025-01-01", value: 1))
        XCTAssertNotNil(facade.lastDiskWriteError)
    }
}

extension TSVAppendTests {
    func testFirstFormulaUpgradesOlderHistoryAndAppendsStayAligned() async throws {
        let old = FundEntry(date: "2025-01-01", value: 1000, notes: "Original")
        try write("sums", buildTSV([old]))
        var sum = FundEntry(date: "2025-01-08", value: 1000, dividend: 4.71, expense: 1)
        sum.formulas = ["dividend": "=1.26+3.45", "expense": "0.25+0.75"]
        try await store.appendEntry(fundId: "sums", entry: sum)
        let first = try String(contentsOf: tsvURL("sums"), encoding: .utf8)
        XCTAssertTrue(first.hasPrefix(canonicalHeader + "\tformulas\n"))
        let plain = FundEntry(date: "2025-01-15", value: 901)
        try await store.appendEntry(fundId: "sums", entry: plain)
        var next = sum
        next.date = "2025-01-20"
        try await store.appendEntry(fundId: "sums", entry: next)
        let after = try String(contentsOf: tsvURL("sums"), encoding: .utf8)
        XCTAssertTrue(after.hasPrefix(first))
        XCTAssertEqual(after, buildTSV([old, sum, plain, next]))
        XCTAssertEqual(readableTSV(after), [old, sum, plain, next])
        for line in after.split(separator: "\n") {
            XCTAssertEqual(line.split(separator: "\t", omittingEmptySubsequences: false).count, 23)
        }
        var different = sum
        different.formulas = ["expense": "0.25+0.75", "dividend": "=1.26+3.45"]
        XCTAssertEqual(serializeEntry(sum), serializeEntry(different))
        different.formulas?["dividend"] = "1+3.71"
        XCTAssertNotEqual(serializeEntry(sum), serializeEntry(different))
    }
}

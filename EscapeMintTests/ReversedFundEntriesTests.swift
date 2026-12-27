import XCTest
@testable import EscapeMint

final class ReversedFundEntriesTests: XCTestCase {

    private func sampleEntries() -> [FundEntry] {
        [
            FundEntry(date: "2025-01-01", value: 1000, cash: 9000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-08", value: 2100, cash: 8000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2025-01-15", value: 2250, cash: 8000, action: .HOLD),
            FundEntry(date: "2025-01-22", value: 1800, cash: 8500, action: .SELL, amount: 500, shares: 2)
        ]
    }

    func testEmptyInputProducesEmptyCollection() {
        let reversed = ReversedFundEntries([])
        XCTAssertTrue(reversed.isEmpty)
        XCTAssertEqual(reversed.count, 0)
        XCTAssertEqual(reversed.startIndex, reversed.endIndex)
        XCTAssertEqual(Array(reversed), [])
    }

    func testReversesOrderAndMapsActualIndex() {
        let entries = sampleEntries()
        let reversed = ReversedFundEntries(entries)

        XCTAssertEqual(reversed.count, entries.count)
        XCTAssertEqual(reversed.map(\.entry), entries.reversed())
        XCTAssertEqual(reversed.map(\.reverseIndex), [0, 1, 2, 3])
        XCTAssertEqual(reversed.map(\.actualIndex), [3, 2, 1, 0])

        for item in reversed {
            XCTAssertEqual(entries[item.actualIndex], item.entry)
        }
    }

    func testEvenRowStripingMatchesReverseIndex() {
        let entries = sampleEntries()
        let reversed = ReversedFundEntries(entries)

        XCTAssertEqual(reversed.map(\.isEven), [true, false, true, false])
    }

    func testEntryIdStabilityAcrossAppendAndBackdatedInsert() {
        let original = sampleEntries()
        let originalIds = Set(ReversedFundEntries(original).map(\.id))

        // Appending a newer entry shifts reverse indices but preserves existing IDs.
        var appended = original
        let newest = FundEntry(date: "2025-01-29", value: 2000, cash: 8500, action: .HOLD)
        appended.append(newest)
        let appendedReversed = ReversedFundEntries(appended)

        XCTAssertEqual(appendedReversed.first?.id, newest.id)
        XCTAssertEqual(appendedReversed.first?.actualIndex, appended.count - 1)
        for item in appendedReversed.dropFirst() {
            XCTAssertTrue(originalIds.contains(item.id))
            XCTAssertEqual(item.id, item.entry.id)
        }

        // Inserting a backdated entry preserves existing IDs and updates actualIndex accurately.
        var backdated = original
        let inserted = FundEntry(date: "2025-01-10", value: 2150, cash: 8000, action: .HOLD)
        insertChronologically(inserted, into: &backdated)
        let backdatedReversed = ReversedFundEntries(backdated)

        XCTAssertEqual(backdatedReversed.count, original.count + 1)
        for item in backdatedReversed {
            XCTAssertEqual(item.id, item.entry.id)
            XCTAssertEqual(backdated[item.actualIndex], item.entry)
        }
        let idsAfterBackdate = Set(backdatedReversed.map(\.id))
        XCTAssertTrue(originalIds.isSubset(of: idsAfterBackdate))
        XCTAssertTrue(idsAfterBackdate.contains(inserted.id))
    }

    func testRandomAccessIndexing() {
        let entries = sampleEntries()
        let reversed = ReversedFundEntries(entries)

        let idx = reversed.index(reversed.startIndex, offsetBy: 2)
        XCTAssertEqual(idx, 2)
        XCTAssertEqual(reversed.distance(from: reversed.startIndex, to: idx), 2)
        XCTAssertEqual(reversed[idx].actualIndex, 1)
        XCTAssertEqual(reversed[idx].entry, entries[1])
    }

    func testContentWidthHandlesEmptyColumnsSafely() {
        XCTAssertEqual(EntryTableLayout.contentWidth(for: []), EntryTableLayout.editColumnWidth)

        let single = [EntryTableColumn(id: "date", label: "Date")]
        XCTAssertEqual(EntryTableLayout.contentWidth(for: single), 85 + EntryTableLayout.editColumnWidth)

        let pair = [
            EntryTableColumn(id: "date", label: "Date"),
            EntryTableColumn(id: "action", label: "Action")
        ]
        XCTAssertEqual(EntryTableLayout.contentWidth(for: pair), 85 + 60 + 6 + EntryTableLayout.editColumnWidth)
    }

    func testContentWidthScalesWithDynamicTypeFactor() {
        let pair = [
            EntryTableColumn(id: "date", label: "Date"),
            EntryTableColumn(id: "action", label: "Action")
        ]
        XCTAssertEqual(EntryTableLayout.columnWidth("date", scale: 2), 170)
        XCTAssertEqual(EntryTableLayout.columnWidth("action", scale: 2), 120)
        XCTAssertEqual(
            EntryTableLayout.contentWidth(for: pair, scale: 2),
            170 + 120 + EntryTableLayout.columnSpacing + EntryTableLayout.editColumnWidth
        )
    }

    func testComputedEntryRowEquatable() {
        let rowA = ComputedEntryRow(
            extracted: 100,
            realized: 50,
            liquidPnl: 75,
            realizedApy: 0.12,
            liquidApy: 0.15,
            isClosingEntry: false,
            invested: 1000,
            unrealized: 25,
            sumShares: 10,
            sumExtracted: 100,
            sumExpenses: 5,
            sumCashInterest: 2,
            sumDividends: 10
        )
        let rowB = ComputedEntryRow(
            extracted: 100,
            realized: 50,
            liquidPnl: 75,
            realizedApy: 0.12,
            liquidApy: 0.15,
            isClosingEntry: false,
            invested: 1000,
            unrealized: 25,
            sumShares: 10,
            sumExtracted: 100,
            sumExpenses: 5,
            sumCashInterest: 2,
            sumDividends: 10
        )
        let rowC = ComputedEntryRow(
            extracted: 200,
            realized: 50,
            liquidPnl: 75,
            realizedApy: 0.12,
            liquidApy: 0.15,
            isClosingEntry: false,
            invested: 1000,
            unrealized: 25,
            sumShares: 10,
            sumExtracted: 100,
            sumExpenses: 5,
            sumCashInterest: 2,
            sumDividends: 10
        )

        XCTAssertEqual(rowA, rowB)
        XCTAssertNotEqual(rowA, rowC)
    }
}

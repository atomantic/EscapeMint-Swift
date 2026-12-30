import XCTest
import Observation
@testable import EscapeMint

/// Canonical fixture dates use UTC so a fixed 86,400-second stride remains one calendar day.
private func fixtureISODateFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
}

private final class CursorReadCounter {
    var dateReads = 0
}

private struct CountingCursorPoint: DateIdentifiable {
    let id: Int
    private let rawDate: String
    let dateValue: Date
    let counter: CursorReadCounter

    init(id: Int, date: String, dateValue: Date, counter: CursorReadCounter) {
        self.id = id
        self.rawDate = date
        self.dateValue = dateValue
        self.counter = counter
    }

    var date: String {
        counter.dateReads += 1
        return rawDate
    }
}

@MainActor
private final class CursorObservationCounter {
    var count = 0
}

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

    @MainActor
    func testCursorUpdateSuppressesNoOpObservationNotifications() {
        let cursor = ChartCursor()
        let sourceA = UUID()
        let sourceB = UUID()

        func observeDateChange(_ action: () -> Void) -> Int {
            let counter = CursorObservationCounter()
            withObservationTracking {
                _ = cursor.date
            } onChange: {
                MainActor.assumeIsolated {
                    counter.count += 1
                }
            }
            action()
            return counter.count
        }

        // First write transitions nil -> date and notifies observers once.
        XCTAssertEqual(observeDateChange { cursor.update("2025-01-10", from: sourceA) }, 1)

        // Repeated writes with identical (date, source) must emit zero notifications.
        XCTAssertEqual(observeDateChange {
            for _ in 0..<10 {
                cursor.update("2025-01-10", from: sourceA)
            }
        }, 0)

        // Ownership transfer with the same date must not emit a spurious date notification,
        // while still transferring clear authority to sourceB.
        XCTAssertEqual(observeDateChange { cursor.update("2025-01-10", from: sourceB) }, 0)
        XCTAssertEqual(observeDateChange { cursor.update(nil, from: sourceA) }, 0)
        XCTAssertEqual(cursor.date, "2025-01-10")

        // Owner clearing the cursor transitions date -> nil and notifies once.
        XCTAssertEqual(observeDateChange { cursor.update(nil, from: sourceB) }, 1)
        XCTAssertNil(cursor.date)

        // Clearing an already-nil cursor emits zero notifications.
        XCTAssertEqual(observeDateChange { cursor.update(nil, from: sourceB) }, 0)
    }

    func testCursorMatchingIndexParityDuplicatesAndUnsortedFallback() {
        let cursor = ChartCursor()
        let source = UUID()

        // Empty and single-element series
        let empty: [APYPoint] = []
        let emptyIndex = ChartDateSearchIndex(entries: empty)
        cursor.update("2025-01-01", from: source)
        XCTAssertNil(cursor.matchingIndex(in: empty))
        XCTAssertNil(cursor.matchingIndex(in: empty, searchIndex: emptyIndex))

        let single = [APYPoint(id: "1", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1)]
        let singleIndex = ChartDateSearchIndex(entries: single)
        XCTAssertEqual(cursor.matchingIndex(in: single), 0)
        XCTAssertEqual(cursor.matchingIndex(in: single, searchIndex: singleIndex), 0)
        cursor.update("2025-01-02", from: source)
        XCTAssertNil(cursor.matchingIndex(in: single))
        XCTAssertNil(cursor.matchingIndex(in: single, searchIndex: singleIndex))

        // Sorted series with duplicates: must return the first matching index
        let sortedWithDuplicates = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-05", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "2", date: "2025-01-05", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "3", date: "2025-01-05", realizedAPY: 0.3, liquidAPY: 0.3),
            APYPoint(id: "4", date: "2025-01-10", realizedAPY: 0.4, liquidAPY: 0.4),
            APYPoint(id: "5", date: "2025-01-20", realizedAPY: 0.5, liquidAPY: 0.5),
            APYPoint(id: "6", date: "2025-01-20", realizedAPY: 0.6, liquidAPY: 0.6),
        ]
        let sortedIndex = ChartDateSearchIndex(entries: sortedWithDuplicates)
        XCTAssertTrue(sortedIndex.isRawDateSorted)
        XCTAssertTrue(sortedIndex.isParsedDateSorted)
        for query in ["2024-12-31", "2025-01-01", "2025-01-03", "2025-01-05", "2025-01-10", "2025-01-20", "2025-12-31"] {
            cursor.update(query, from: source)
            let expected = sortedWithDuplicates.firstIndex { $0.date == query }
            XCTAssertEqual(cursor.matchingIndex(in: sortedWithDuplicates), expected, "Unindexed mismatch for \(query)")
            XCTAssertEqual(
                cursor.matchingIndex(in: sortedWithDuplicates, searchIndex: sortedIndex),
                expected,
                "Indexed mismatch for sorted query \(query)"
            )
        }

        // Unsorted (reversed) series must fall back safely to linear scan
        let reversed = Array(sortedWithDuplicates.reversed())
        let reversedIndex = ChartDateSearchIndex(entries: reversed)
        XCTAssertFalse(reversedIndex.isRawDateSorted)
        XCTAssertFalse(reversedIndex.isParsedDateSorted)
        for query in ["2025-01-01", "2025-01-05", "2025-01-10", "2025-01-20", "2025-01-15"] {
            cursor.update(query, from: source)
            let expected = reversed.firstIndex { $0.date == query }
            XCTAssertEqual(cursor.matchingIndex(in: reversed), expected, "Unindexed reversed mismatch for \(query)")
            XCTAssertEqual(
                cursor.matchingIndex(in: reversed, searchIndex: reversedIndex),
                expected,
                "Indexed reversed mismatch for \(query)"
            )
        }

        // Partially unsorted series with ascending endpoints: [Jan1, Jan4, Jan2, Jan3, Jan5]
        let partiallyUnsorted = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-04", realizedAPY: 0.4, liquidAPY: 0.4),
            APYPoint(id: "2", date: "2025-01-02", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "3", date: "2025-01-03", realizedAPY: 0.3, liquidAPY: 0.3),
            APYPoint(id: "4", date: "2025-01-05", realizedAPY: 0.5, liquidAPY: 0.5),
        ]
        let partialIndex = ChartDateSearchIndex(entries: partiallyUnsorted)
        XCTAssertFalse(partialIndex.isRawDateSorted)
        XCTAssertFalse(partialIndex.isParsedDateSorted)
        for query in ["2025-01-01", "2025-01-02", "2025-01-03", "2025-01-04", "2025-01-05", "2025-01-06"] {
            cursor.update(query, from: source)
            let expected = partiallyUnsorted.firstIndex { $0.date == query }
            XCTAssertEqual(cursor.matchingIndex(in: partiallyUnsorted), expected, "Unindexed partial mismatch for \(query)")
            XCTAssertEqual(
                cursor.matchingIndex(in: partiallyUnsorted, searchIndex: partialIndex),
                expected,
                "Indexed partial mismatch for \(query)"
            )
        }

        // Partially unsorted with ascending endpoints and duplicate target must preserve first index
        let partialDuplicates = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-04", realizedAPY: 0.4, liquidAPY: 0.4),
            APYPoint(id: "2", date: "2025-01-02", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "3", date: "2025-01-04", realizedAPY: 0.45, liquidAPY: 0.45),
            APYPoint(id: "4", date: "2025-01-05", realizedAPY: 0.5, liquidAPY: 0.5),
        ]
        let partialDupIndex = ChartDateSearchIndex(entries: partialDuplicates)
        XCTAssertFalse(partialDupIndex.isRawDateSorted)
        cursor.update("2025-01-04", from: source)
        XCTAssertEqual(cursor.matchingIndex(in: partialDuplicates), 1)
        XCTAssertEqual(cursor.matchingIndex(in: partialDuplicates, searchIndex: partialDupIndex), 1)

        // Lexically sorted series with malformed legacy date: raw-sorted is true, parsed-sorted is false
        let legacyMalformed = [
            APYPoint(id: "0", date: "2025-01-01", realizedAPY: 0.1, liquidAPY: 0.1),
            APYPoint(id: "1", date: "2025-01-02", realizedAPY: 0.2, liquidAPY: 0.2),
            APYPoint(id: "2", date: "legacy-bad-date", realizedAPY: 0.3, liquidAPY: 0.3),
        ]
        let legacyIndex = ChartDateSearchIndex(entries: legacyMalformed)
        XCTAssertTrue(legacyIndex.isRawDateSorted)
        XCTAssertFalse(legacyIndex.isParsedDateSorted)
        for query in ["2025-01-01", "2025-01-02", "legacy-bad-date", "2025-01-03"] {
            cursor.update(query, from: source)
            XCTAssertEqual(
                cursor.matchingIndex(in: legacyMalformed, searchIndex: legacyIndex),
                legacyMalformed.firstIndex { $0.date == query },
                "Legacy malformed date mismatch for \(query)"
            )
        }
    }

    func testCursorMatchingIndexUsesLogarithmicLookups() throws {
        let counter = CursorReadCounter()
        let formatter = fixtureISODateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2020-01-01"))
        let count = 2_048
        let entries: [CountingCursorPoint] = (0..<count).map { idx in
            let date = start.addingTimeInterval(Double(idx) * 86_400)
            return CountingCursorPoint(id: idx, date: formatter.string(from: date), dateValue: date, counter: counter)
        }
        let searchIndex = ChartDateSearchIndex(entries: entries)
        XCTAssertTrue(searchIndex.isRawDateSorted)
        XCTAssertTrue(searchIndex.isParsedDateSorted)

        let cursor = ChartCursor()
        let source = UUID()
        let targetIndices = [0, 1, count / 2, count - 2, count - 1]
        for expected in targetIndices {
            let targetDate = formatter.string(from: start.addingTimeInterval(Double(expected) * 86_400))
            cursor.update(targetDate, from: source)
            counter.dateReads = 0
            XCTAssertEqual(cursor.matchingIndex(in: entries, searchIndex: searchIndex), expected)
            XCTAssertLessThan(
                counter.dateReads,
                40,
                "Expected O(log N) lookup for index \(expected) in \(count) entries, got \(counter.dateReads) reads"
            )
        }

        // Missing date inside range must also finish in O(log N) without linear fallback
        cursor.update("2022-06-15T12:00:00", from: source)
        counter.dateReads = 0
        XCTAssertNil(cursor.matchingIndex(in: entries, searchIndex: searchIndex))
        XCTAssertLessThan(counter.dateReads, 40)
    }

    func testCursorMatchingIndexBenchmark() throws {
        let formatter = fixtureISODateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2015-01-01"))
        let count = 4_096
        let entries: [APYPoint] = (0..<count).map { idx in
            let date = start.addingTimeInterval(Double(idx) * 86_400)
            return APYPoint(id: "\(idx)", date: formatter.string(from: date), parsedDate: date, realizedAPY: 0.1, liquidAPY: 0.12)
        }
        let searchIndex = ChartDateSearchIndex(entries: entries)
        let queries = stride(from: 0, to: count, by: 4).map { entries[$0].date }
        let cursor = ChartCursor()
        let source = UUID()
        let clock = ContinuousClock()

        var linearSum = 0
        let linearDuration = clock.measure {
            for query in queries {
                if let idx = entries.firstIndex(where: { $0.date == query }) {
                    linearSum += idx
                }
            }
        }

        var binarySum = 0
        let binaryDuration = clock.measure {
            for query in queries {
                cursor.update(query, from: source)
                if let idx = cursor.matchingIndex(in: entries, searchIndex: searchIndex) {
                    binarySum += idx
                }
            }
        }

        XCTAssertEqual(binarySum, linearSum)
        XCTAssertLessThan(binaryDuration, linearDuration)
    }
}

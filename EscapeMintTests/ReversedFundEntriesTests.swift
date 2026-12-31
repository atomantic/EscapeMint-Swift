import Observation
import os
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

    func testFundEntryIdNormalizesNilOptionalNumericsToZero() {
        let withNils = FundEntry(
            date: "2025-02-01",
            value: 1500,
            cash: nil,
            action: .HOLD,
            amount: nil,
            shares: nil
        )
        let withZeros = FundEntry(
            date: "2025-02-01",
            value: 1500,
            cash: 0,
            action: .HOLD,
            amount: 0,
            shares: 0
        )

        XCTAssertEqual(withNils.id, withZeros.id)
        XCTAssertEqual(withNils.id.hashValue, withZeros.id.hashValue)
        XCTAssertEqual(Set([withNils.id, withZeros.id]).count, 1)
        XCTAssertEqual(withNils.id.description, "2025-02-01|1500.0|HOLD|0.0|0.0|0.0")
        XCTAssertEqual("\(withZeros.id)", "2025-02-01|1500.0|HOLD|0.0|0.0|0.0")

        let nilAction = FundEntry(date: "2025-02-01", value: 1500)
        XCTAssertNotEqual(nilAction.id, withNils.id)
        XCTAssertEqual(nilAction.id.description, "2025-02-01|1500.0||0.0|0.0|0.0")
    }

    func testFundEntryIdDistinguishesIdentityFieldsAndIgnoresMetadata() throws {
        let base = FundEntry(
            date: "2025-03-01",
            value: 2000,
            cash: 500,
            action: .BUY,
            amount: 250,
            shares: 2.5,
            dividend: 10,
            notes: "initial"
        )
        var sameIdentity = base
        sameIdentity.notes = "edited note"
        sameIdentity.dividend = 99
        sameIdentity.formulas = ["value": "=1000+1000"]
        XCTAssertEqual(base.id, sameIdentity.id)

        let variations: [FundEntry] = [
            FundEntry(date: "2025-03-02", value: 2000, cash: 500, action: .BUY, amount: 250, shares: 2.5),
            FundEntry(date: "2025-03-01", value: 2001, cash: 500, action: .BUY, amount: 250, shares: 2.5),
            FundEntry(date: "2025-03-01", value: 2000, cash: 501, action: .BUY, amount: 250, shares: 2.5),
            FundEntry(date: "2025-03-01", value: 2000, cash: 500, action: .SELL, amount: 250, shares: 2.5),
            FundEntry(date: "2025-03-01", value: 2000, cash: 500, action: .BUY, amount: 251, shares: 2.5),
            FundEntry(date: "2025-03-01", value: 2000, cash: 500, action: .BUY, amount: 250, shares: 3.5)
        ]
        for variant in variations {
            XCTAssertNotEqual(base.id, variant.id)
        }

        // Codable round-trip must preserve FundEntry.ID without extra serialized keys.
        let encoded = try JSONEncoder().encode(base)
        let decoded = try JSONDecoder().decode(FundEntry.self, from: encoded)
        XCTAssertEqual(decoded.id, base.id)
    }

    func testFundEntryIdPreservesSignedZeroDistinctFromPositiveZeroAndNil() {
        let posValue = FundEntry(date: "2025-05-01", value: 0.0, cash: 0.0, action: .HOLD, amount: 0.0, shares: 0.0)
        let negValue = FundEntry(date: "2025-05-01", value: -0.0, cash: 0.0, action: .HOLD, amount: 0.0, shares: 0.0)
        let negCash = FundEntry(date: "2025-05-01", value: 0.0, cash: -0.0, action: .HOLD, amount: 0.0, shares: 0.0)
        let negAmount = FundEntry(date: "2025-05-01", value: 0.0, cash: 0.0, action: .HOLD, amount: -0.0, shares: 0.0)
        let negShares = FundEntry(date: "2025-05-01", value: 0.0, cash: 0.0, action: .HOLD, amount: 0.0, shares: -0.0)
        let nilOptionals = FundEntry(date: "2025-05-01", value: 0.0, cash: nil, action: .HOLD, amount: nil, shares: nil)

        // nil optional numerics coalesce to +0.0, matching explicit +0.0 but staying distinct from -0.0.
        XCTAssertEqual(nilOptionals.id, posValue.id)
        for negEntry in [negValue, negCash, negAmount, negShares] {
            XCTAssertNotEqual(posValue.id, negEntry.id)
            XCTAssertNotEqual(nilOptionals.id, negEntry.id)
        }

        let distinctRows = [posValue, negValue, negCash, negAmount, negShares]
        let reversedIds = ReversedFundEntries(distinctRows).map(\.id)
        XCTAssertEqual(Set(reversedIds).count, distinctRows.count)
        XCTAssertEqual(posValue.id.description, "2025-05-01|0.0|HOLD|0.0|0.0|0.0")
        XCTAssertEqual(negValue.id.description, "2025-05-01|-0.0|HOLD|0.0|0.0|0.0")
        XCTAssertEqual(negAmount.id.description, "2025-05-01|0.0|HOLD|-0.0|0.0|0.0")
        XCTAssertEqual(negShares.id.description, "2025-05-01|0.0|HOLD|0.0|-0.0|0.0")
        XCTAssertEqual(negCash.id.description, "2025-05-01|0.0|HOLD|0.0|0.0|-0.0")
    }

    func testFundEntryIdNormalizesNaNForReflexiveEqualityAndHashing() {
        let nanEntries: [FundEntry] = [
            FundEntry(date: "2025-05-02", value: .nan, cash: 100, action: .BUY, amount: 50, shares: 1),
            FundEntry(date: "2025-05-02", value: 100, cash: .nan, action: .BUY, amount: 50, shares: 1),
            FundEntry(date: "2025-05-02", value: 100, cash: 100, action: .BUY, amount: .nan, shares: 1),
            FundEntry(date: "2025-05-02", value: 100, cash: 100, action: .BUY, amount: 50, shares: .nan)
        ]

        for entry in nanEntries {
            XCTAssertEqual(entry.id, entry.id)
            XCTAssertEqual(entry.id.hashValue, entry.id.hashValue)
            XCTAssertEqual(Set([entry.id, entry.id]).count, 1)
            XCTAssertTrue(Set([entry.id]).contains(entry.id))
        }
        XCTAssertEqual(Set(nanEntries.map(\.id)).count, nanEntries.count)

        // Different NaN bit patterns (quiet, negative, signaling, payload) normalize to one canonical ID.
        let quietNaN = FundEntry(date: "2025-05-03", value: 100, cash: .nan, action: .HOLD, amount: .nan, shares: .nan)
        let negativeNaN = FundEntry(date: "2025-05-03", value: 100, cash: -.nan, action: .HOLD, amount: -.nan, shares: -.nan)
        let signalingNaN = FundEntry(
            date: "2025-05-03",
            value: 100,
            cash: .signalingNaN,
            action: .HOLD,
            amount: .signalingNaN,
            shares: .signalingNaN
        )
        let payloadNaN = FundEntry(
            date: "2025-05-03",
            value: 100,
            cash: Double(nan: 42, signaling: false),
            action: .HOLD,
            amount: Double(nan: 7, signaling: false),
            shares: Double(nan: 99, signaling: false)
        )

        let variants = [quietNaN, negativeNaN, signalingNaN, payloadNaN]
        for variant in variants {
            XCTAssertEqual(variant.id, quietNaN.id)
            XCTAssertEqual(variant.id.hashValue, quietNaN.id.hashValue)
            XCTAssertEqual(variant.id.description, "2025-05-03|100.0|HOLD|nan|nan|nan")
        }
        XCTAssertEqual(Set(variants.map(\.id)).count, 1)

        // Positive and negative infinity remain distinct and reflexive.
        let posInf = FundEntry(date: "2025-05-04", value: .infinity)
        let negInf = FundEntry(date: "2025-05-04", value: -.infinity)
        XCTAssertEqual(posInf.id, posInf.id)
        XCTAssertEqual(negInf.id, negInf.id)
        XCTAssertNotEqual(posInf.id, negInf.id)
    }

    func testBuildAuditEntriesAssignsUniqueIndexIdsForIdenticalSameDayDeposits() {
        let deposit = FundEntry(
            date: "2025-04-10",
            value: 5000,
            cash: 5000,
            action: .DEPOSIT,
            amount: 1000
        )
        let customIdFund = FundData(
            platform: "coinbase",
            ticker: "usdc",
            config: FundConfig(fund_id: "  cb-cash  ", fund_type: .cash),
            entries: [deposit, deposit, deposit]
        )
        let fallbackIdFund = FundData(
            platform: "robinhood",
            ticker: "qqq",
            config: FundConfig(fund_type: .stock),
            entries: [deposit, deposit]
        )

        let auditEntries = FundDataStore.buildAuditEntries(from: [customIdFund, fallbackIdFund])
        XCTAssertEqual(auditEntries.count, 5)
        XCTAssertEqual(Set(auditEntries.map(\.id)).count, 5)

        let customIds = Set(auditEntries.filter { $0.fundId == "cb-cash" }.map(\.id))
        XCTAssertEqual(customIds, ["cb-cash-0", "cb-cash-1", "cb-cash-2"])

        let fallbackIds = Set(auditEntries.filter { $0.fundId == "robinhood-qqq" }.map(\.id))
        XCTAssertEqual(fallbackIds, ["robinhood-qqq-0", "robinhood-qqq-1"])
    }

    private static func makeBenchmarkEntries(count: Int) -> [FundEntry] {
        let actions: [FundAction?] = [.BUY, .SELL, .HOLD, .DEPOSIT, nil]
        return (0..<count).map { idx in
            let year = 2010 + (idx / 336)
            let month = (idx / 28) % 12 + 1
            let day = (idx % 28) + 1
            let date = String(format: "%04d-%02d-%02d", year, month, day)
            let value = 1000.25 + Double(idx) * 1.37
            let cash: Double? = idx.isMultiple(of: 3) ? nil : 500.50 + Double(idx % 100)
            let amount: Double? = idx.isMultiple(of: 2) ? 125.75 + Double(idx % 50) : nil
            let shares: Double? = idx.isMultiple(of: 4) ? 3.14159 + Double(idx % 20) : nil
            return FundEntry(
                date: date,
                value: value,
                cash: cash,
                action: actions[idx % actions.count],
                amount: amount,
                shares: shares
            )
        }
    }

    func testBenchmarkReversedFundEntriesId5k() {
        let entries = Self.makeBenchmarkEntries(count: 5_000)
        let reversed = ReversedFundEntries(entries)

        measure {
            var hasher = Hasher()
            for item in reversed {
                hasher.combine(item.id)
            }
            XCTAssertNotEqual(hasher.finalize(), Int.min)
        }
    }

    func testBenchmarkBuildAuditEntries10k() {
        let funds: [FundData] = (0..<20).map { fundIndex in
            let fundId: String? = fundIndex.isMultiple(of: 2) ? "  custom-fund-\(fundIndex)  " : nil
            return FundData(
                platform: "platform\(fundIndex % 5)",
                ticker: "TICK\(fundIndex)",
                config: FundConfig(fund_id: fundId, fund_type: .stock),
                entries: Self.makeBenchmarkEntries(count: 500)
            )
        }

        measure {
            let audit = FundDataStore.buildAuditEntries(from: funds)
            XCTAssertEqual(audit.count, 10_000)
        }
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

    // MARK: - O(1) FundEntriesTableView Equality & Viewport Bounds

    @MainActor
    func testFundEntriesTableViewEqualityIsO1AndSkipsEntriesDiff() {
        let baseEntries: [FundEntry] = (0..<1_000).map { idx in
            FundEntry(
                date: "2025-01-\(String(format: "%02d", (idx % 28) + 1))",
                value: Double(1_000 + idx),
                cash: 500,
                action: .HOLD
            )
        }
        var mutatedEntries = baseEntries
        mutatedEntries[500] = FundEntry(
            date: "2025-01-15",
            value: 999_999,
            cash: 0,
            action: .SELL,
            amount: 500
        )
        let columns = [
            EntryTableColumn(id: "date", label: "Date"),
            EntryTableColumn(id: "value", label: "Value")
        ]

        let tableA = FundEntriesTableView(
            fundId: "coinbase-btc",
            entries: baseEntries,
            contentVersion: 7,
            dollarDecimals: 2,
            columns: columns,
            computedRowsCount: 1_000,
            onEdit: { _, _ in }
        )
        let tableSameKeysDifferentElements = FundEntriesTableView(
            fundId: "coinbase-btc",
            entries: mutatedEntries,
            contentVersion: 7,
            dollarDecimals: 2,
            columns: columns,
            computedRowsCount: 1_000,
            onEdit: { _, _ in }
        )

        // O(1) equality checks version/count keys instead of diffing all 1,000 entries.
        XCTAssertEqual(tableA, tableSameKeysDifferentElements)

        // Must refresh when contentVersion increments (e.g. same-count edit).
        let tableNewVersion = FundEntriesTableView(
            fundId: "coinbase-btc",
            entries: mutatedEntries,
            contentVersion: 8,
            dollarDecimals: 2,
            columns: columns,
            computedRowsCount: 1_000,
            onEdit: { _, _ in }
        )
        XCTAssertNotEqual(tableA, tableNewVersion)

        // Must refresh when ChartCache.shared.cachedRows finishes populating (-1 -> 1_000).
        let tableUnpopulatedCache = FundEntriesTableView(
            fundId: "coinbase-btc",
            entries: baseEntries,
            contentVersion: 7,
            dollarDecimals: 2,
            columns: columns,
            computedRowsCount: -1,
            onEdit: { _, _ in }
        )
        XCTAssertNotEqual(tableA, tableUnpopulatedCache)

        // Must refresh when entry count, fundId, dollarDecimals, or columns change.
        let tableDifferentCount = FundEntriesTableView(
            fundId: "coinbase-btc",
            entries: Array(baseEntries.dropLast()),
            contentVersion: 7,
            dollarDecimals: 2,
            columns: columns,
            computedRowsCount: 1_000,
            onEdit: { _, _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentCount)

        let tableDifferentFund = FundEntriesTableView(
            fundId: "robinhood-qqq",
            entries: baseEntries,
            contentVersion: 7,
            dollarDecimals: 2,
            columns: columns,
            computedRowsCount: 1_000,
            onEdit: { _, _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentFund)

        let tableDifferentDecimals = FundEntriesTableView(
            fundId: "coinbase-btc",
            entries: baseEntries,
            contentVersion: 7,
            dollarDecimals: 4,
            columns: columns,
            computedRowsCount: 1_000,
            onEdit: { _, _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentDecimals)

        let tableReorderedColumns = FundEntriesTableView(
            fundId: "coinbase-btc",
            entries: baseEntries,
            contentVersion: 7,
            dollarDecimals: 2,
            columns: Array(columns.reversed()),
            computedRowsCount: 1_000,
            onEdit: { _, _ in }
        )
        XCTAssertNotEqual(tableA, tableReorderedColumns)
    }

    func testEntryTableLayoutViewportHeightBoundsLargeDatasets() {
        let oneRow = EntryTableLayout.viewportHeight(rowCount: 1, scale: 1)
        let threeRows = EntryTableLayout.viewportHeight(rowCount: 3, scale: 1)
        let thousandRows = EntryTableLayout.viewportHeight(rowCount: 1_000, scale: 1)

        XCTAssertGreaterThan(oneRow, 0)
        XCTAssertGreaterThan(threeRows, oneRow)
        XCTAssertLessThan(threeRows, EntryTableLayout.maxViewportHeight)
        XCTAssertEqual(thousandRows, EntryTableLayout.maxViewportHeight)
    }

    // MARK: - AuditTrail Keystroke Isolation & O(1) Table Equality

    @MainActor
    func testAuditTrailSearchModelIsolatesKeystrokesFromParentObservedState() {
        let model = AuditTrailSearchModel()

        // First keystroke flips isDebouncing & hasQueryText once while settledQuery stays empty.
        model.updateDraftQuery("B")
        XCTAssertEqual(model.draftQuery, "B")
        XCTAssertEqual(model.settledQuery, "")
        XCTAssertTrue(model.isDebouncing)
        XCTAssertTrue(model.hasQueryText)

        // Subsequent keystrokes while debouncing must NOT invalidate parent-observed properties.
        let parentInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = model.settledQuery
            _ = model.isDebouncing
            _ = model.hasQueryText
            _ = model.settleNonce
        } onChange: {
            parentInvalidated.withLock { $0 = true }
        }

        model.updateDraftQuery("BT")
        model.updateDraftQuery("BTC")
        model.updateDraftQuery("BTC ")
        XCTAssertEqual(model.draftQuery, "BTC ")
        XCTAssertEqual(model.settledQuery, "")
        XCTAssertFalse(
            parentInvalidated.withLock { $0 },
            "Subsequent keystrokes before debounce settles must not invalidate AuditTrailView"
        )

        // Settling the debounced query updates settledQuery and clears isDebouncing.
        model.applySettledQuery("BTC ")
        XCTAssertEqual(model.settledQuery, "BTC ")
        XCTAssertFalse(model.isDebouncing)
        XCTAssertTrue(model.hasQueryText)
        XCTAssertTrue(parentInvalidated.withLock { $0 })

        // Typing and backspacing back to settledQuery clears isDebouncing and bumps settleNonce.
        let nonceBefore = model.settleNonce
        model.updateDraftQuery("BTC 2")
        XCTAssertTrue(model.isDebouncing)
        model.updateDraftQuery("BTC ")
        XCTAssertFalse(model.isDebouncing)
        XCTAssertEqual(model.settleNonce, nonceBefore + 1)

        // Clearing resets all search state.
        let nonceBeforeSettledClear = model.settleNonce
        model.clear()
        XCTAssertEqual(model.draftQuery, "")
        XCTAssertEqual(model.settledQuery, "")
        XCTAssertFalse(model.isDebouncing)
        XCTAssertFalse(model.hasQueryText)
        XCTAssertEqual(
            model.settleNonce,
            nonceBeforeSettledClear,
            "Clearing a non-empty settled query changes computeFilterKey directly without bumping settleNonce"
        )
    }

    @MainActor
    func testAuditTrailSearchModelClearBumpsSettleNonceAfterDroppedCompute() {
        let model = AuditTrailSearchModel()
        var reportState = AuditTrailView.ReportState()
        var recomputeNonce = 0

        let entry = AuditEntry(
            id: "e-0",
            date: "2026-01-15",
            ticker: "BTC",
            platform: "coinbase",
            fundId: "coinbase-btc",
            value: 10_000,
            action: .BUY,
            amount: 500,
            dividend: nil,
            expense: nil,
            notes: nil
        )
        let emptyKey = AuditTrailView.FilterKey(
            revision: 1,
            platform: nil,
            action: nil,
            ticker: "",
            dateFrom: nil,
            dateTo: nil
        )

        // 1. Initial/store-update report calculation begins for emptyKey while settledQuery == "".
        XCTAssertTrue(reportState.isUpdating(for: emptyKey))
        XCTAssertNil(reportState.exportableEntries(for: emptyKey))

        // 2. User starts typing before the initial report finishes.
        model.updateDraftQuery("B")
        XCTAssertEqual(model.draftQuery, "B")
        XCTAssertEqual(model.settledQuery, "")
        XCTAssertTrue(model.isDebouncing)

        // 3. Initial report finishes off-main, but AuditTrailView drops it because isDebouncing is true.
        let computed = AuditTrailView.Report([entry])
        if !model.isDebouncing {
            reportState.publish(computed, for: emptyKey, currentVisibleKey: emptyKey)
        }
        XCTAssertTrue(reportState.isUpdating(for: emptyKey))
        XCTAssertNil(reportState.exportableEntries(for: emptyKey))

        // 4. User clicks Clear before the debounce settles (pending -> settled same-key clear).
        let nonceBeforeClear = model.settleNonce
        model.clear()
        XCTAssertEqual(model.draftQuery, "")
        XCTAssertEqual(model.settledQuery, "")
        XCTAssertFalse(model.isDebouncing)
        XCTAssertFalse(model.hasQueryText)
        XCTAssertEqual(
            model.settleNonce,
            nonceBeforeClear + 1,
            "Clearing a pending draft when settledQuery is already empty must bump settleNonce"
        )

        // 5. Mirror AuditTrailView.onChange(of: searchModel.settleNonce): recomputeNonce advances
        //    so .task(id: computeTaskID) re-runs and publishes the report, re-enabling CSV export.
        let currentKey = AuditTrailView.FilterKey(
            revision: 1,
            platform: nil,
            action: nil,
            ticker: model.settledQuery,
            dateFrom: nil,
            dateTo: nil
        )
        XCTAssertEqual(currentKey, emptyKey)
        if reportState.isUpdating(for: currentKey) {
            recomputeNonce &+= 1
        }
        XCTAssertEqual(recomputeNonce, 1)

        XCTAssertTrue(reportState.publish(computed, for: currentKey, currentVisibleKey: currentKey))
        XCTAssertFalse(reportState.isUpdating(for: currentKey))
        XCTAssertEqual(reportState.exportableEntries(for: currentKey)?.count, 1)

        // 6. Calling clear() again when already settled and empty is a no-op.
        let nonceAfterSettled = model.settleNonce
        model.clear()
        XCTAssertEqual(model.settleNonce, nonceAfterSettled)
    }

    @MainActor
    func testAuditTrailTableAndListEqualityIsO1() {
        let entriesA: [AuditEntry] = (0..<1_000).map { idx in
            AuditEntry(
                id: "e-\(idx)",
                date: "2026-01-01",
                ticker: "BTC",
                platform: "coinbase",
                fundId: "coinbase-btc",
                value: Double(1_000 + idx),
                action: .HOLD,
                amount: nil,
                dividend: nil,
                expense: nil,
                notes: nil
            )
        }
        var entriesB = entriesA
        entriesB[500] = AuditEntry(
            id: "e-500-mutated",
            date: "2026-01-02",
            ticker: "ETH",
            platform: "coinbase",
            fundId: "coinbase-eth",
            value: 999_999,
            action: .BUY,
            amount: 500,
            dividend: nil,
            expense: nil,
            notes: "mutated"
        )

        let key1 = AuditTrailView.FilterKey(
            revision: 1,
            platform: nil,
            action: nil,
            ticker: "",
            dateFrom: nil,
            dateTo: nil
        )
        let key2 = AuditTrailView.FilterKey(
            revision: 1,
            platform: nil,
            action: nil,
            ticker: "BTC",
            dateFrom: nil,
            dateTo: nil
        )

        let tableA = AuditTrailEntriesTableView(
            completedKey: key1,
            entries: entriesA,
            sortColumn: .date,
            sortDirection: .descending,
            columnScale: 1.0,
            isAccessibilitySize: false,
            onToggleSort: { _ in },
            onSelectFund: { _ in }
        )
        let tableSameKeys = AuditTrailEntriesTableView(
            completedKey: key1,
            entries: entriesB,
            sortColumn: .date,
            sortDirection: .descending,
            columnScale: 1.0,
            isAccessibilitySize: false,
            onToggleSort: { _ in },
            onSelectFund: { _ in }
        )
        XCTAssertEqual(tableA, tableSameKeys)

        let tableDifferentKey = AuditTrailEntriesTableView(
            completedKey: key2,
            entries: entriesA,
            sortColumn: .date,
            sortDirection: .descending,
            columnScale: 1.0,
            isAccessibilitySize: false,
            onToggleSort: { _ in },
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentKey)

        let tableDifferentScale = AuditTrailEntriesTableView(
            completedKey: key1,
            entries: entriesA,
            sortColumn: .date,
            sortDirection: .descending,
            columnScale: 1.5,
            isAccessibilitySize: false,
            onToggleSort: { _ in },
            onSelectFund: { _ in }
        )
        XCTAssertNotEqual(tableA, tableDifferentScale)

        let listA = AuditTrailEntriesListView(completedKey: key1, entries: entriesA)
        let listSameKeys = AuditTrailEntriesListView(completedKey: key1, entries: entriesB)
        let listDifferentKey = AuditTrailEntriesListView(completedKey: key2, entries: entriesA)
        let listDifferentCount = AuditTrailEntriesListView(completedKey: key1, entries: Array(entriesA.dropLast()))

        XCTAssertEqual(listA, listSameKeys)
        XCTAssertNotEqual(listA, listDifferentKey)
        XCTAssertNotEqual(listA, listDifferentCount)
    }
}

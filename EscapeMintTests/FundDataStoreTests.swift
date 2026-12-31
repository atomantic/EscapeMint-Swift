import SwiftUI
import XCTest
@testable import EscapeMint

/// Tests for `FundDataStore` stateful mutation paths and recompute behavior.
///
/// `FundDataStore` is a `@MainActor` store whose mutations update the
/// in-memory `funds` array, recompute derived state (`portfolio`, `summaries`,
/// `summaryMap`, `actionableFunds`, `platforms`, `revision`), and persist to disk
/// via a `FundStore` rooted in a temp directory. These tests exercise add / update / delete / rename /
/// append / replace / config-update against an isolated store, then assert on the
/// observable derived state.
///
/// Isolation strategy: the store is a singleton shared with other tests, so each
/// test uses a unique platform name and removes everything it creates in teardown.
/// Assertions are scoped to the funds a test created (by id) rather than absolute
/// counts of `store.funds`, so concurrent fixtures left by other suites can't make
/// these flaky. The recompute observers are NOT bootstrapped here (that only happens
/// inside `loadIfNeeded`), so no notification / Spotlight / widget side effects fire.
@MainActor
final class FundDataStoreTests: XCTestCase {

    /// Isolated store backed by a per-test temp directory (never the real portfolio).
    private var store: FundDataStore!
    private var disk: FundStore!

    /// Unique per-test platform so created funds never collide across tests/suites.
    private var platform: String!
    /// Track every fund id created so teardown can purge memory + disk deterministically.
    private var createdIds: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        platform = "fdstest-\(UUID().uuidString.prefix(8).lowercased())"
        createdIds = []
        disk = makeIsolatedFundStore()
        store = FundDataStore(store: disk)
    }

    override func tearDown() async throws {
        // Remove from disk and memory regardless of which mutation path created them.
        for id in createdIds {
            await store.deleteFund(id: id)
            try? await disk.deleteFund(id: id)
        }
        createdIds = []
        try await super.tearDown()
    }

    // MARK: - Fund builders

    /// A trading fund with `manage_cash = true` so it carries its own cash and needs
    /// no sibling cash fund to compute a non-trivial summary.
    private func makeTradingFund(
        ticker: String,
        entries: [FundEntry]
    ) -> FundData {
        let config = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.12,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 50,
            cash_apy: 0.05,
            manage_cash: true,
            accumulate: true
        )
        return FundData(platform: platform, ticker: ticker, config: config, entries: entries)
    }

    private func makeCashFund(value: Double) -> FundData {
        let config = FundConfig(fund_type: .cash, status: .active, cash_apy: 0.05)
        return FundData(
            platform: platform,
            ticker: "cash",
            config: config,
            entries: [FundEntry(date: "2025-01-01", value: value, cash: value)]
        )
    }

    private func track(_ fund: FundData) {
        createdIds.append(fund.id)
    }

    private func sampleEntries() -> [FundEntry] {
        [
            FundEntry(date: "2025-01-01", value: 1000, cash: 1000, action: .BUY, amount: 1000, shares: 10, price: 100),
            FundEntry(date: "2025-01-08", value: 1100, cash: 0, action: .HOLD, shares: 10),
            FundEntry(date: "2025-01-15", value: 1200, cash: 0, action: .HOLD, shares: 10),
        ]
    }

    // MARK: - addFund / addFunds

    func testAddFundUpdatesMemoryAndDerivedState() async throws {
        let fund = makeTradingFund(ticker: "aaa", entries: sampleEntries())
        track(fund)

        let revisionBefore = store.revision
        await store.addFund(fund)

        // In-memory funds array
        XCTAssertNotNil(store.fund(byId: fund.id), "fund should be retrievable after addFund")
        // Derived summary recompute
        let summary = try XCTUnwrap(store.summary(byId: fund.id), "summary should be computed after addFund")
        XCTAssertEqual(summary.fund.id, fund.id)
        XCTAssertEqual(summary.currentValue, 1200, accuracy: 0.01, "summary reflects latest entry value")
        // Platforms derived set includes the new platform
        XCTAssertTrue(store.platforms.contains(platform), "platforms should include the new platform")
        // Revision bumped by the recompute
        XCTAssertGreaterThan(store.revision, revisionBefore, "revision should advance on recompute")
    }

    func testAddFundPersistsToDisk() async throws {
        let fund = makeTradingFund(ticker: "bbb", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)

        let onDisk = await disk.readFundById(fund.id)
        let reloaded = try XCTUnwrap(onDisk, "addFund should persist the fund to disk")
        XCTAssertEqual(reloaded.entries.count, 3)
    }

    func testAddFundsBatchAddsAllWithSingleRecompute() async throws {
        let trading = makeTradingFund(ticker: "ccc", entries: sampleEntries())
        let cash = makeCashFund(value: 5000)
        track(trading)
        track(cash)

        let revisionBefore = store.revision
        await store.addFunds([trading, cash])

        XCTAssertNotNil(store.summary(byId: trading.id))
        XCTAssertNotNil(store.summary(byId: cash.id))
        // Both added in one in-memory update + one recompute → revision advances exactly once.
        XCTAssertEqual(store.revision, revisionBefore + 1, "addFunds should recompute exactly once for the batch")
    }

    func testCloudArrivalBetweenLoadAndCreationIsNotOverwritten() async throws {
        let asset = makeTradingFund(ticker: "abc", entries: [])
        let remote = makeCashFund(value: 1500)
        await store.reload()
        try await disk.writeFund(remote)
        await store.addFunds([asset, makeCashFund(value: 500)])
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertEqual(store.fund(byId: remote.id)?.entries.first?.value, 1500)
        let saved = await disk.readFundById(remote.id)
        XCTAssertEqual(saved?.entries.first?.value, 1500)
        let missing = await disk.readFundById(asset.id)
        XCTAssertNil(missing)
    }

    func testAddFundsEmptyIsNoOp() async {
        let revisionBefore = store.revision
        await store.addFunds([])
        XCTAssertEqual(store.revision, revisionBefore, "empty addFunds should not recompute")
    }

    // MARK: - deleteFund

    func testDeleteFundRemovesFromMemoryAndDerivedState() async {
        let fund = makeTradingFund(ticker: "eee", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)
        XCTAssertNotNil(store.summary(byId: fund.id))

        let revisionBefore = store.revision
        await store.deleteFund(id: fund.id)

        XCTAssertNil(store.fund(byId: fund.id), "fund should be gone from memory")
        XCTAssertNil(store.summary(byId: fund.id), "summary should be dropped after delete")
        XCTAssertGreaterThan(store.revision, revisionBefore, "delete should recompute")

        let onDisk = await disk.readFundById(fund.id)
        XCTAssertNil(onDisk, "deleteFund should remove the file from disk")
    }

    // MARK: - appendEntry / appendEntries

    func testAppendEntryUpdatesSummaryAndPersists() async throws {
        let fund = makeTradingFund(ticker: "fff", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)
        XCTAssertEqual(try XCTUnwrap(store.summary(byId: fund.id)).currentValue, 1200, accuracy: 0.01)

        let newEntry = FundEntry(date: "2025-01-22", value: 1500, cash: 0, action: .HOLD, shares: 10)
        await store.appendEntry(fundId: fund.id, entry: newEntry)

        // Optimistic inline summary update reflects the appended entry's value.
        let summary = try XCTUnwrap(store.summary(byId: fund.id))
        XCTAssertEqual(summary.currentValue, 1500, accuracy: 0.01, "appended entry should be reflected in the summary")
        XCTAssertEqual(try XCTUnwrap(store.fund(byId: fund.id)).entries.count, 4)

        let onDiskRaw = await disk.readFundById(fund.id)
        let onDisk = try XCTUnwrap(onDiskRaw)
        XCTAssertEqual(onDisk.entries.count, 4, "appended entry should be persisted")
        XCTAssertEqual(onDisk.entries.last?.value ?? 0, 1500, accuracy: 0.01)
    }

    func testAppendEntryToUnknownFundIsNoOp() async {
        let revisionBefore = store.revision
        await store.appendEntries(writes: [(fundId: "\(platform!)-nonexistent", entry: FundEntry(date: "2025-01-01", value: 1))])
        // No fund matched → touched is empty, but recomputeWith still runs once on the
        // unchanged snapshot. Assert the unknown fund did not materialize a summary.
        XCTAssertNil(store.summary(byId: "\(platform!)-nonexistent"))
        XCTAssertGreaterThanOrEqual(store.revision, revisionBefore)
    }

    func testAppendEntriesEmptyIsNoOp() async {
        let revisionBefore = store.revision
        await store.appendEntries(writes: [])
        XCTAssertEqual(store.revision, revisionBefore, "empty appendEntries should not recompute")
    }

    // MARK: - replaceEntries

    func testReplaceEntriesSwapsHistoryAndRecomputes() async throws {
        let fund = makeTradingFund(ticker: "ggg", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)

        let replacement = [
            FundEntry(date: "2025-02-01", value: 2000, cash: 2000, action: .BUY, amount: 2000, shares: 20, price: 100),
            FundEntry(date: "2025-02-08", value: 2200, cash: 0, action: .HOLD, shares: 20),
        ]
        let revisionBefore = store.revision
        await store.replaceEntries(fundId: fund.id, entries: replacement)

        let live = try XCTUnwrap(store.fund(byId: fund.id))
        XCTAssertEqual(live.entries.count, 2, "replaceEntries should swap the whole history")
        XCTAssertEqual(try XCTUnwrap(store.summary(byId: fund.id)).currentValue, 2200, accuracy: 0.01)
        XCTAssertGreaterThan(store.revision, revisionBefore)

        let onDiskRaw = await disk.readFundById(fund.id)
        let onDisk = try XCTUnwrap(onDiskRaw)
        XCTAssertEqual(onDisk.entries.count, 2, "replaceEntries should persist")
    }

    // MARK: - replaceEntry / deleteEntry (identity-checked)

    private func distinctEntries(_ n: Int) -> [FundEntry] {
        (0..<n).map { FundEntry(date: "2025-01-\(String(format: "%02d", $0 + 1))", value: Double(1000 + $0), cash: 0, action: .HOLD) }
    }

    func testReplaceEntryFollowsEntryAfterRowInsertedAhead() async throws {
        let base = distinctEntries(5)
        let fund = makeTradingFund(ticker: "rep1", entries: base)
        track(fund)
        await store.addFund(fund)
        let original = base[3]
        // Simulate a reload that inserts a row at index 0.
        var shifted = base
        shifted.insert(FundEntry(date: "2024-12-01", value: 1, cash: 0, action: .HOLD), at: 0)
        await store.replaceEntries(fundId: fund.id, entries: shifted)

        var updated = original
        updated.notes = "edited"
        let ok = await store.replaceEntry(fundId: fund.id, original: original, index: 3, with: updated)
        XCTAssertTrue(ok)
        let live = try XCTUnwrap(store.fund(byId: fund.id)).entries
        XCTAssertEqual(live[4].notes, "edited")
        XCTAssertEqual(live[3].id, base[2].id)
        XCTAssertNil(live[3].notes)
    }

    func testStaleEditAndDeleteCannotOverwriteSyncedDividend() async throws {
        let base = distinctEntries(4)
        let fund = makeTradingFund(ticker: "synced", entries: base)
        track(fund)
        await store.addFund(fund)
        var synced = base
        synced[2].dividend = 25
        XCTAssertEqual(synced[2].id, base[2].id)
        await store.replaceEntries(fundId: fund.id, entries: synced)
        let edited = await store.replaceEntry(fundId: fund.id, original: base[2], index: 2, with: base[2])
        let deleted = await store.deleteEntry(fundId: fund.id, original: base[2], index: 1)
        XCTAssertFalse(edited)
        XCTAssertFalse(deleted)
        XCTAssertEqual(store.fund(byId: fund.id)?.entries[2].dividend, 25)
    }

    func testReplaceAndDeleteEntryFailWhenEntryGone() async throws {
        let base = distinctEntries(4)
        let fund = makeTradingFund(ticker: "rep2", entries: base)
        track(fund)
        await store.addFund(fund)
        let original = base[2]
        await store.replaceEntries(fundId: fund.id, entries: base.filter { $0.id != original.id })
        let before = try XCTUnwrap(store.fund(byId: fund.id)).entries

        var updated = original
        updated.notes = "x"
        let replaced = await store.replaceEntry(fundId: fund.id, original: original, index: 2, with: updated)
        let deleted = await store.deleteEntry(fundId: fund.id, original: original, index: 2)
        XCTAssertFalse(replaced)
        XCTAssertFalse(deleted)
        XCTAssertEqual(try XCTUnwrap(store.fund(byId: fund.id)).entries.map(\.id), before.map(\.id))
    }

    func testReplaceEntryAmbiguousWithIndexMismatchWritesNothing() async throws {
        var base = distinctEntries(4)
        base.append(base[1]) // identical duplicate
        let fund = makeTradingFund(ticker: "rep3", entries: base)
        track(fund)
        await store.addFund(fund)
        var updated = base[1]
        updated.notes = "x"
        let ok = await store.replaceEntry(fundId: fund.id, original: base[1], index: 0, with: updated)
        XCTAssertFalse(ok)
        let live = try XCTUnwrap(store.fund(byId: fund.id)).entries
        XCTAssertEqual(live.map(\.id), base.map(\.id))
        XCTAssertTrue(live.allSatisfy { $0.notes == nil })
    }

    func testDeleteEntryRemovesMatchingRowAfterShift() async throws {
        let base = distinctEntries(4)
        let fund = makeTradingFund(ticker: "rep4", entries: base)
        track(fund)
        await store.addFund(fund)
        await store.replaceEntries(fundId: fund.id, entries: Array(base.dropFirst()))
        let ok = await store.deleteEntry(fundId: fund.id, original: base[2], index: 2)
        XCTAssertTrue(ok)
        XCTAssertEqual(try XCTUnwrap(store.fund(byId: fund.id)).entries.map(\.id), [base[1].id, base[3].id])
    }

    // MARK: - updateConfig

    func testUpdateConfigPersistsAndRecomputes() async throws {
        let fund = makeTradingFund(ticker: "hhh", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)

        var newConfig = fund.config
        newConfig.interval_days = 30
        let revisionBefore = store.revision
        await store.updateConfig(fundId: fund.id, config: newConfig)

        XCTAssertEqual(try XCTUnwrap(store.fund(byId: fund.id)).config.interval_days, 30)
        XCTAssertGreaterThan(store.revision, revisionBefore)

        let onDiskRaw = await disk.readFundById(fund.id)
        let onDisk = try XCTUnwrap(onDiskRaw)
        XCTAssertEqual(onDisk.config.interval_days, 30, "updateConfig should persist")
    }

    // MARK: - renameFund

    func testRenamePreservingFundIdUpdatesMetadataKeepsIdAndFile() async throws {
        // Real UI rename path (EditFundView): the source fund's config already carries
        // `fund_id`, so `prepareRenameEdits` preserves identity — the id and on-disk file
        // stay stable, while the stored platform/ticker metadata changes. This keeps a
        // fund's history attached across a cosmetic platform/ticker rename.
        var startConfig = makeTradingFund(ticker: "iii", entries: sampleEntries()).config
        let originalId = "\(platform!)-iii"
        startConfig.fund_id = originalId
        let fund = FundData(platform: platform, ticker: "iii", config: startConfig, entries: sampleEntries())
        track(fund)
        await store.addFund(fund)
        XCTAssertEqual(fund.id, originalId)

        // Rename to a new ticker while preserving fund_id (matches EditFundView, which
        // mutates platform/ticker on the loaded fund whose config.fund_id is set).
        let revisionBefore = store.revision
        await store.renameFund(from: originalId, platform: fund.platform, ticker: "iii-renamed", config: fund.config)

        // Identity is preserved (fund_id pinned), so the id does NOT change.
        let live = try XCTUnwrap(store.fund(byId: originalId), "renamed fund should still resolve under its preserved id")
        XCTAssertEqual(live.ticker, "iii-renamed", "ticker metadata should be updated")
        XCTAssertNotNil(store.summary(byId: originalId), "renamed fund should have a recomputed summary")
        XCTAssertGreaterThan(store.revision, revisionBefore, "rename should recompute")

        // Same on-disk file (keyed by the preserved id) reflects the new ticker.
        let onDiskRaw = await disk.readFundById(originalId)
        let onDisk = try XCTUnwrap(onDiskRaw)
        XCTAssertEqual(onDisk.ticker, "iii-renamed", "renamed metadata should persist to the same file")
    }

    func testRenameToNewFundIdMovesDiskFiles() async throws {
        // When the rename target carries a *different* explicit fund_id, the store must
        // drop the old id and write the new one — deleting the stale file.
        var startConfig = makeTradingFund(ticker: "rrr", entries: sampleEntries()).config
        let oldId = "\(platform!)-rrr"
        startConfig.fund_id = oldId
        let fund = FundData(platform: platform, ticker: "rrr", config: startConfig, entries: sampleEntries())
        track(fund)
        await store.addFund(fund)

        var renamedConfig = startConfig
        let newId = "\(platform!)-rrr-new"
        EntryColumnPreferences.save(visible: ["date"], order: ["date"], fundId: oldId)
        defer {
            for id in [oldId, newId] {
                for suffix in ["visible", "order"] {
                    UserDefaults.standard.removeObject(forKey: EntryColumnPreferences.prefsKey(fundId: id, suffix: suffix))
                }
            }
        }
        renamedConfig.fund_id = newId
        let renamed = FundData(platform: platform, ticker: "rrr", config: renamedConfig, entries: fund.entries)
        track(renamed)
        await store.renameFund(from: oldId, platform: renamed.platform, ticker: renamed.ticker, config: renamed.config)

        XCTAssertEqual(renamed.id, newId)
        XCTAssertNil(store.fund(byId: oldId), "old id should be gone after id-changing rename")
        XCTAssertNotNil(store.fund(byId: newId), "new id should be present after rename")
        XCTAssertNotNil(store.summary(byId: newId), "renamed fund should have a fresh summary")

        let oldOnDisk = await disk.readFundById(oldId)
        let newOnDisk = await disk.readFundById(newId)
        XCTAssertNil(oldOnDisk, "old file should be deleted when fund_id changes")
        XCTAssertNotNil(newOnDisk, "new file should exist after rename")
        XCTAssertEqual(EntryColumnPreferences.load(fundId: newId, fundType: .stock).visible, ["date"],
                       "column preferences should follow the fund to its new id")
    }

    // MARK: - filteredPortfolio

    func testFilteredPortfolioNilReturnsWholePortfolio() async {
        let fund = makeTradingFund(ticker: "jjj", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)

        let whole = store.filteredPortfolio(platform: nil)
        XCTAssertEqual(whole.totalValue, store.portfolio.totalValue, accuracy: 0.01,
                       "filteredPortfolio(nil) should equal the precomputed portfolio")
    }

    func testFilteredPortfolioByPlatformAggregatesOnlyMatchingFunds() async {
        // Two funds on this test's unique platform; filtering by it should aggregate
        // exactly their value, independent of whatever else lives in the store.
        let a = makeTradingFund(ticker: "kkk", entries: sampleEntries())   // current value 1200
        let b = makeTradingFund(ticker: "lll", entries: [
            FundEntry(date: "2025-01-01", value: 500, cash: 500, action: .BUY, amount: 500, shares: 5, price: 100),
            FundEntry(date: "2025-01-08", value: 700, cash: 0, action: .HOLD, shares: 5),
        ])
        track(a)
        track(b)
        await store.addFunds([a, b])

        let filtered = store.filteredPortfolio(platform: platform)
        // 1200 + 700 = 1900 across the two funds on this platform.
        XCTAssertEqual(filtered.totalValue, 1900, accuracy: 0.01,
                       "platform filter should aggregate only this platform's funds")
    }

    func testFilteredPortfolioUnknownPlatformIsEmpty() async {
        let fund = makeTradingFund(ticker: "mmm", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)

        let filtered = store.filteredPortfolio(platform: "platform-that-does-not-exist-\(UUID().uuidString)")
        XCTAssertEqual(filtered.totalValue, 0, accuracy: 0.01, "unknown platform should aggregate to empty")
    }

    // MARK: - Per-fund metrics cache / recompute

    func testRecomputeReusesCacheForUntouchedFundButRefreshesTouched() async throws {
        let touched = makeTradingFund(ticker: "nnn", entries: sampleEntries())
        let untouched = makeTradingFund(ticker: "ooo", entries: sampleEntries())
        track(touched)
        track(untouched)
        await store.addFunds([touched, untouched])

        let untouchedBefore = try XCTUnwrap(store.summary(byId: untouched.id)).currentValue

        // Append to only the touched fund. The untouched fund's cached metrics should be
        // reused (its summary value is unchanged), while the touched fund's summary updates.
        await store.appendEntry(fundId: touched.id, entry: FundEntry(date: "2025-01-22", value: 1700, cash: 0, action: .HOLD, shares: 10))

        XCTAssertEqual(try XCTUnwrap(store.summary(byId: touched.id)).currentValue, 1700, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(store.summary(byId: untouched.id)).currentValue, untouchedBefore, accuracy: 0.01,
                       "untouched fund's summary should be unchanged across the recompute")
    }

    private func makeClosedFund(ticker: String, entryCount: Int, startYear: Int = 2023) -> FundData {
        var entries: [FundEntry] = []
        entries.reserveCapacity(entryCount)
        let baseDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: startYear, month: 1, day: 1))!
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd"
        for i in 0..<entryCount {
            let date = fmt.string(from: Calendar(identifier: .gregorian).date(byAdding: .day, value: i * 3, to: baseDate)!)
            if i == 0 {
                entries.append(FundEntry(date: date, value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100))
            } else if i == entryCount - 1 {
                entries.append(FundEntry(date: date, value: 0, cash: 1400, action: .SELL, amount: 1400, shares: 10, price: 140))
            } else {
                entries.append(FundEntry(date: date, value: 1000 + Double(i) * 2, cash: 0, action: .HOLD, shares: 10))
            }
        }
        let config = FundConfig(
            fund_type: .stock,
            status: .closed,
            target_apy: 0.12,
            interval_days: 7,
            cash_apy: 0.04,
            manage_cash: true
        )
        return FundData(platform: platform, ticker: ticker, config: config, entries: entries)
    }

    private func assertPortfolioParity(
        _ actual: PortfolioMetrics,
        _ expected: PortfolioMetrics,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.totalFundSize, expected.totalFundSize, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.totalValue, expected.totalValue, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.totalStartInput, expected.totalStartInput, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.totalRealizedGains, expected.totalRealizedGains, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.totalUnrealizedGains, expected.totalUnrealizedGains, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.realizedAPY, expected.realizedAPY, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(actual.liquidAPY, expected.liquidAPY, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(actual.portfolioDays, expected.portfolioDays, file: file, line: line)
        XCTAssertEqual(actual.activeFunds, expected.activeFunds, file: file, line: line)
        XCTAssertEqual(actual.closedFunds, expected.closedFunds, file: file, line: line)
        XCTAssertEqual(actual.cashBalance, expected.cashBalance, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.totalInterest, expected.totalInterest, accuracy: 0.01, file: file, line: line)
    }

    private func assertSummaryParity(
        _ actual: FundSummary,
        _ expected: FundSummary,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.fund.id, expected.fund.id, file: file, line: line)
        XCTAssertEqual(actual.currentValue, expected.currentValue, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.daysActive, expected.daysActive, file: file, line: line)
        XCTAssertEqual(actual.metrics.fundShares, expected.metrics.fundShares, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(actual.fundSharesPct, expected.fundSharesPct, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(actual.state.cashAvailableUsd, expected.state.cashAvailableUsd, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.recommendation?.action, expected.recommendation?.action, file: file, line: line)
        XCTAssertEqual(actual.recommendation?.amount ?? -1, expected.recommendation?.amount ?? -1, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.recommendation?.routeTicker, expected.recommendation?.routeTicker, file: file, line: line)
        XCTAssertEqual(actual.closedMetrics, expected.closedMetrics, file: file, line: line)
        XCTAssertEqual(actual.closedHistoryFingerprint, expected.closedHistoryFingerprint, file: file, line: line)
        XCTAssertEqual(actual.isDueForAction, expected.isDueForAction, file: file, line: line)
    }

    func testSingleEntryEditMatchesUncachedRecomputeIncludingShareWeightsAndClosedFunds() async throws {
        let activeA = makeTradingFund(ticker: "edit-a", entries: sampleEntries())
        let activeB = makeTradingFund(ticker: "edit-b", entries: [
            FundEntry(date: "2025-01-01", value: 2000, cash: 2000, action: .BUY, amount: 2000, shares: 20, price: 100),
            FundEntry(date: "2025-01-15", value: 2400, cash: 0, action: .HOLD, shares: 20),
        ])
        let closed = makeClosedFund(ticker: "closed-a", entryCount: 25)
        let empty = makeTradingFund(ticker: "empty-a", entries: [])
        for f in [activeA, activeB, closed, empty] { track(f) }
        await store.addFunds([activeA, activeB, closed, empty])

        let sharePctBefore = try XCTUnwrap(store.summary(byId: activeB.id)).fundSharesPct

        await store.appendEntry(
            fundId: activeA.id,
            entry: FundEntry(date: "2025-02-01", value: 4000, cash: 0, action: .BUY, amount: 2500, shares: 25, price: 100)
        )

        let today = todayString()
        let uncachedPortfolio = computePortfolioMetrics(store.funds, asOfDate: today)
        let uncachedSummaries = Dictionary(
            uniqueKeysWithValues: computeSummariesFromPortfolio(
                funds: store.funds,
                portfolio: uncachedPortfolio,
                asOfDate: today
            ).map { ($0.fund.id, $0) }
        )

        assertPortfolioParity(store.portfolio, uncachedPortfolio)
        for fund in store.funds {
            let cachedSummary = try XCTUnwrap(store.summary(byId: fund.id))
            let expectedSummary = try XCTUnwrap(uncachedSummaries[fund.id])
            assertSummaryParity(cachedSummary, expectedSummary)
        }
        XCTAssertNotEqual(
            try XCTUnwrap(store.summary(byId: activeB.id)).fundSharesPct,
            sharePctBefore,
            "reused summary must pick up recalculated portfolio share weights"
        )
        XCTAssertEqual(
            try XCTUnwrap(store.summary(byId: closed.id)).fund.config.history_cache,
            store.fund(byId: closed.id)?.config.history_cache,
            "reused summary must carry latest in-memory FundData snapshot"
        )

        // Deterministically await the async history_cache persistence boundary and verify
        // both the published summary and a subsequent cached-summary reuse preserve it.
        await store.waitForHistoryCachePersistence()
        let persistedCache = try XCTUnwrap(
            store.fund(byId: closed.id)?.config.history_cache,
            "closed fund should have persisted history_cache after persistence completes"
        )
        XCTAssertEqual(
            try XCTUnwrap(store.summary(byId: closed.id)).fund.config.history_cache,
            persistedCache,
            "published summary must reflect persisted history_cache"
        )
        XCTAssertEqual(
            store.summaries.first(where: { $0.fund.id == closed.id })?.fund.config.history_cache,
            persistedCache,
            "summaries array must reflect persisted history_cache"
        )

        await store.appendEntry(
            fundId: activeA.id,
            entry: FundEntry(date: "2025-02-08", value: 4200, cash: 0, action: .HOLD, shares: 35)
        )
        let reusedAfterPersist = try XCTUnwrap(store.summary(byId: closed.id))
        XCTAssertEqual(
            reusedAfterPersist.fund.config.history_cache,
            persistedCache,
            "reused summary must preserve persisted history_cache across subsequent recomputes"
        )
        XCTAssertEqual(reusedAfterPersist.closedMetrics, persistedCache.closedMetrics)
    }

    func testHistoryCachePatchDuringRecomputeStaysConsistentWithPublishedSummaries() async throws {
        let active = makeTradingFund(ticker: "race-active", entries: sampleEntries())
        let closed = makeClosedFund(ticker: "race-closed", entryCount: 25)
        track(active)
        track(closed)

        @MainActor
        final class RaceBox {
            var recomputeCount = 0
            weak var store: FundDataStore?
        }
        let box = RaceBox()
        let isolatedStore = FundDataStore(store: disk, beforeApplyingRecompute: {
            box.recomputeCount += 1
            if box.recomputeCount == 2 {
                // Force the first recompute's async history_cache persistence to complete
                // while the second recompute is suspended between Task.detached and apply.
                await box.store?.waitForHistoryCachePersistence()
            }
        })
        box.store = isolatedStore

        await isolatedStore.addFunds([active, closed])
        await isolatedStore.appendEntry(
            fundId: active.id,
            entry: FundEntry(date: "2025-02-01", value: 1800, cash: 0, action: .HOLD, shares: 10)
        )

        let persistedCache = try XCTUnwrap(
            isolatedStore.fund(byId: closed.id)?.config.history_cache,
            "closed fund should have persisted history_cache in memory"
        )
        XCTAssertEqual(
            try XCTUnwrap(isolatedStore.summary(byId: closed.id)).fund.config.history_cache,
            persistedCache,
            "recomputeWith must carry live history_cache patch into summaryMap"
        )
        XCTAssertEqual(
            isolatedStore.summaries.first(where: { $0.fund.id == closed.id })?.fund.config.history_cache,
            persistedCache,
            "recomputeWith must carry live history_cache patch into summaries"
        )
    }

    func testPlatformCashUpdateRecomputesRecommendationOnUnchangedSharedCashFund() async throws {
        let tradingConfig = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.20,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 250,
            input_max_usd: 500,
            max_at_pct: -0.25,
            min_profit_usd: 50,
            cash_apy: 0.05,
            manage_cash: false,
            accumulate: true
        )
        let trading = FundData(
            platform: platform,
            ticker: "shared-vti",
            config: tradingConfig,
            entries: [
                FundEntry(date: "2024-06-01", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100),
                FundEntry(date: "2025-01-15", value: 800, cash: 0, action: .HOLD, shares: 10),
            ]
        )
        let cash = makeCashFund(value: 50)
        track(trading)
        track(cash)
        await store.addFunds([trading, cash])

        let summaryBefore = try XCTUnwrap(store.summary(byId: trading.id))
        XCTAssertEqual(summaryBefore.state.cashAvailableUsd, 50, accuracy: 0.01)

        // Update only the platform cash fund; `trading` stays cached in fundMetricsCache.
        await store.appendEntry(
            fundId: cash.id,
            entry: FundEntry(date: "2025-01-20", value: 5000, cash: 5000, action: .DEPOSIT, amount: 4950)
        )

        let today = todayString()
        let uncachedPortfolio = computePortfolioMetrics(store.funds, asOfDate: today)
        let uncachedSummaries = Dictionary(
            uniqueKeysWithValues: computeSummariesFromPortfolio(
                funds: store.funds,
                portfolio: uncachedPortfolio,
                asOfDate: today
            ).map { ($0.fund.id, $0) }
        )

        let summaryAfter = try XCTUnwrap(store.summary(byId: trading.id))
        let expectedSummary = try XCTUnwrap(uncachedSummaries[trading.id])
        XCTAssertEqual(summaryAfter.state.cashAvailableUsd, 5000, accuracy: 0.01)
        assertSummaryParity(summaryAfter, expectedSummary)
        XCTAssertGreaterThan(
            summaryAfter.recommendation?.amount ?? 0,
            summaryBefore.recommendation?.amount ?? 0,
            "increasing platform cash should recompute recommendation on unchanged manage_cash=false fund"
        )
    }

    func testDayRolloverInvalidatesCachedSummariesAndMatchesUncachedRecompute() async throws {
        let today = todayString()
        let fund = makeTradingFund(ticker: "rollover", entries: [
            FundEntry(date: today, value: 1000, cash: 1000, action: .BUY, amount: 1000, shares: 10, price: 100),
        ])
        track(fund)
        try await disk.writeFund(fund)
        await store.reload()

        XCTAssertFalse(
            try XCTUnwrap(store.summary(byId: fund.id)).isDueForAction,
            "fund with interval_days=7 and entry today should not be due today"
        )

        // 2030-01-15 is a Tuesday (valid stock trading day) well past the 7-day interval.
        let futureDate = "2030-01-15"
        await store.refreshForNewDay(today: futureDate)

        let uncachedPortfolio = computePortfolioMetrics(store.funds, asOfDate: futureDate)
        let uncachedSummaries = Dictionary(
            uniqueKeysWithValues: computeSummariesFromPortfolio(
                funds: store.funds,
                portfolio: uncachedPortfolio,
                asOfDate: futureDate
            ).map { ($0.fund.id, $0) }
        )

        assertPortfolioParity(store.portfolio, uncachedPortfolio)
        let rolledSummary = try XCTUnwrap(store.summary(byId: fund.id))
        let expectedSummary = try XCTUnwrap(uncachedSummaries[fund.id])
        XCTAssertTrue(rolledSummary.isDueForAction, "day rollover should invalidate cached isDueForAction")
        assertSummaryParity(rolledSummary, expectedSummary)
    }

    func testFilteredPortfolioUsesCachedDateBoundsAndMatchesUncachedCompute() async {
        let otherPlatform = "\(platform!)-other"
        let a1 = makeTradingFund(ticker: "fp-a1", entries: [
            FundEntry(date: "2024-03-01", value: 1000, cash: 1000, action: .BUY, amount: 1000, shares: 10, price: 100),
            FundEntry(date: "2025-01-10", value: 1200, cash: 0, action: .HOLD, shares: 10),
        ])
        let a2 = makeTradingFund(ticker: "fp-a2", entries: [])
        let b1 = FundData(
            platform: otherPlatform,
            ticker: "fp-b1",
            config: a1.config,
            entries: [
                FundEntry(date: "2020-01-01", value: 5000, cash: 5000, action: .BUY, amount: 5000, shares: 50, price: 100),
                FundEntry(date: "2025-06-01", value: 7000, cash: 0, action: .HOLD, shares: 50),
            ]
        )
        for f in [a1, a2, b1] { track(f) }
        await store.addFunds([a1, a2, b1])

        let filtered = store.filteredPortfolio(platform: platform)
        let platformFunds = store.funds.filter { $0.platform == platform }
        let expected = computePortfolioMetrics(platformFunds)
        assertPortfolioParity(filtered, expected)

        // Append a later entry on `platform` and verify cached date bounds update.
        await store.appendEntry(
            fundId: a1.id,
            entry: FundEntry(date: "2025-04-01", value: 1350, cash: 0, action: .HOLD, shares: 10)
        )
        let filteredAfter = store.filteredPortfolio(platform: platform)
        let expectedAfter = computePortfolioMetrics(store.funds.filter { $0.platform == platform })
        assertPortfolioParity(filteredAfter, expectedAfter)
    }

    func testCachedSummaryAndDateBoundsSpeedupOverUncachedMultiFundPortfolio() async throws {
        var funds: [FundData] = []
        for i in 0..<15 {
            funds.append(makeClosedFund(ticker: "perf-closed-\(i)", entryCount: 120))
        }
        let active = makeTradingFund(ticker: "perf-active", entries: sampleEntries())
        funds.append(active)
        for f in funds { track(f) }
        await store.addFunds(funds)

        // Warmed state: simulate single-fund edit recompute via engine APIs (pure CPU, no disk jitter)
        // and verify cached reuse is strictly faster than uncached full-portfolio recomputation.
        let today = todayString()
        let snapshot = store.funds
        let cachedMetrics = snapshot.map { computeFundMetricsForFund($0, asOfDate: today) }
        let cachedBounds = snapshot.map { computeFundDateBounds($0) }
        let basePortfolio = computePortfolioAggregate(snapshot, perFundMetrics: cachedMetrics, perFundDateBounds: cachedBounds)
        let baseSummaries: [FundSummary?] = computeSummariesFromPortfolio(
            funds: snapshot,
            portfolio: basePortfolio,
            asOfDate: today
        )

        // Mark only the last (active) fund as stale.
        let staleIdx = snapshot.count - 1
        var partialSummaries = baseSummaries
        partialSummaries[staleIdx] = nil

        let iterations = 5
        let uncachedStart = ContinuousClock.now
        for _ in 0..<iterations {
            let p = computePortfolioMetrics(snapshot, asOfDate: today)
            _ = computeSummariesFromPortfolio(funds: snapshot, portfolio: p, asOfDate: today)
        }
        let uncachedDuration = ContinuousClock.now - uncachedStart

        let cachedStart = ContinuousClock.now
        for _ in 0..<iterations {
            var perFund = cachedMetrics
            var bounds = cachedBounds
            perFund[staleIdx] = computeFundMetricsForFund(snapshot[staleIdx], asOfDate: today)
            bounds[staleIdx] = computeFundDateBounds(snapshot[staleIdx])
            let p = computePortfolioAggregate(snapshot, perFundMetrics: perFund, perFundDateBounds: bounds)
            _ = computeSummariesFromPortfolio(
                funds: snapshot,
                portfolio: p,
                asOfDate: today,
                cachedSummaries: partialSummaries
            )
        }
        let cachedDuration = ContinuousClock.now - cachedStart

        XCTAssertLessThan(
            cachedDuration,
            uncachedDuration,
            "reusing cached summaries and date bounds (\(cachedDuration)) should beat uncached recompute (\(uncachedDuration))"
        )

        // Also confirm end-to-end store appendEntry on the multi-fund portfolio matches uncached output.
        await store.appendEntry(
            fundId: active.id,
            entry: FundEntry(date: "2025-02-15", value: 1450, cash: 0, action: .HOLD, shares: 10)
        )
        let expectedPortfolio = computePortfolioMetrics(store.funds, asOfDate: today)
        assertPortfolioParity(store.portfolio, expectedPortfolio)
    }

    func testCachedLatestEntryParityAcrossPortfolioAggregateAndActionableFunds() {
        let asOfDate = "2025-03-14" // Friday (valid stock trading day)
        let sharedTradingConfig = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.15,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 200,
            input_max_usd: 400,
            max_at_pct: -0.25,
            min_profit_usd: 50,
            cash_apy: 0.05,
            manage_cash: false,
            accumulate: true
        )
        var marginTradingConfig = sharedTradingConfig
        marginTradingConfig.margin_enabled = true

        // Unsorted entries on a cash fund with a same-date tie (withdrawal to $0 followed by deposit to $4,200).
        let cashWithTie = FundData(
            platform: "p-tie",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, status: .active, cash_apy: 0.05),
            entries: [
                FundEntry(date: "2025-03-10", value: 1000, cash: 1000),
                FundEntry(date: "2025-01-05", value: 500, cash: 500),
                FundEntry(date: "2025-03-14", value: 0, cash: 0, action: .WITHDRAW, amount: 1000),
                FundEntry(date: "2025-03-14", value: 4200, cash: 4200, action: .DEPOSIT, amount: 4200),
                FundEntry(date: "2025-02-01", value: 800, cash: 800),
            ]
        )
        let tradingOnTie = FundData(
            platform: "p-tie",
            ticker: "vti",
            config: sharedTradingConfig,
            entries: [
                FundEntry(date: "2025-02-01", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100),
                FundEntry(date: "2025-02-15", value: 1100, cash: 0, action: .HOLD, shares: 10),
            ]
        )

        // Zero-balance cash fund paired with a margin-enabled due fund (margin suppresses alert).
        let cashZeroMargin = FundData(
            platform: "p-margin",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, status: .active, cash_apy: 0.05),
            entries: [
                FundEntry(date: "2025-02-01", value: 0, cash: 0),
            ]
        )
        let tradingMargin = FundData(
            platform: "p-margin",
            ticker: "qqq",
            config: marginTradingConfig,
            entries: [
                FundEntry(date: "2025-02-20", value: 1500, cash: 0, action: .HOLD, shares: 10, margin_available: 0),
                FundEntry(date: "2025-02-20", value: 1500, cash: 0, action: .HOLD, shares: 10, margin_available: 750),
                FundEntry(date: "2025-01-10", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100),
            ]
        )

        // Zero-balance cash fund paired with a non-margin due fund (alert must fire).
        let cashZeroAlert = FundData(
            platform: "p-alert",
            ticker: "cash",
            config: FundConfig(fund_type: .cash, status: .active, cash_apy: 0.05),
            entries: [
                FundEntry(date: "2025-02-01", value: 0, cash: 0),
            ]
        )
        let tradingAlert = FundData(
            platform: "p-alert",
            ticker: "spy",
            config: sharedTradingConfig,
            entries: [
                FundEntry(date: "2025-02-01", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100),
            ]
        )
        let emptyFund = FundData(
            platform: "p-alert",
            ticker: "empty",
            config: FundConfig(fund_type: .stock, status: .active, interval_days: 7, manage_cash: true),
            entries: []
        )

        let fixture = [cashWithTie, tradingOnTie, cashZeroMargin, tradingMargin, cashZeroAlert, tradingAlert, emptyFund]

        var dateBounds: [(earliest: String?, latest: String?)] = []
        var latestEntryByFundId: [String: FundEntry] = [:]
        for fund in fixture {
            let metadata = computeFundEntryMetadata(fund)
            let expectedBounds = computeFundDateBounds(fund)
            XCTAssertEqual(metadata.earliestDate, expectedBounds.earliest)
            XCTAssertEqual(metadata.latestDate, expectedBounds.latest)
            XCTAssertEqual(metadata.latestEntry, fund.entries.latestByDate)
            dateBounds.append((metadata.earliestDate, metadata.latestDate))
            if let latest = metadata.latestEntry {
                latestEntryByFundId[fund.id] = latest
            }
        }

        let perFund = fixture.map { computeFundMetricsForFund($0, asOfDate: asOfDate) }
        let uncachedPortfolio = computePortfolioMetrics(fixture, asOfDate: asOfDate)
        let memoizedPortfolio = computePortfolioAggregate(fixture, perFundMetrics: perFund, perFundDateBounds: dateBounds)
        let cachedPortfolio = computePortfolioAggregate(
            fixture,
            perFundMetrics: perFund,
            perFundDateBounds: dateBounds,
            latestEntryByFundId: latestEntryByFundId
        )

        assertPortfolioParity(memoizedPortfolio, uncachedPortfolio)
        assertPortfolioParity(cachedPortfolio, uncachedPortfolio)
        for i in fixture.indices {
            XCTAssertEqual(
                cachedPortfolio.states[i].cashAvailableUsd,
                uncachedPortfolio.states[i].cashAvailableUsd,
                accuracy: 0.01
            )
            XCTAssertEqual(
                memoizedPortfolio.states[i].cashAvailableUsd,
                uncachedPortfolio.states[i].cashAvailableUsd,
                accuracy: 0.01
            )
        }
        // Same-date tie on cashWithTie resolves to $4,200 (last-appended entry wins).
        XCTAssertEqual(cachedPortfolio.states[1].cashAvailableUsd, 4200, accuracy: 0.01)

        let uncachedActionable = computeActionableFunds(fixture, asOfDate: asOfDate)
        let cachedActionable = computeActionableFunds(
            fixture,
            asOfDate: asOfDate,
            latestEntryByFundId: latestEntryByFundId
        )
        XCTAssertEqual(cachedActionable.map(\.id), uncachedActionable.map(\.id))
        XCTAssertEqual(cachedActionable.map(\.daysOverdue), uncachedActionable.map(\.daysOverdue))
        XCTAssertEqual(cachedActionable.map(\.intervalDays), uncachedActionable.map(\.intervalDays))
        XCTAssertEqual(cachedActionable.map(\.needsCashDeposit), uncachedActionable.map(\.needsCashDeposit))
        XCTAssertEqual(
            cachedActionable.filter(\.needsCashDeposit).map(\.id),
            [cashZeroAlert.id],
            "only the zero-cash non-margin platform should raise a cash-deposit alert"
        )
    }

    func testAppendEntriesSeedsMetricsCacheAndOrdersCashBeforeTrading() async throws {
        let tradingConfig = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.20,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 250,
            input_max_usd: 500,
            max_at_pct: -0.25,
            min_profit_usd: 50,
            cash_apy: 0.05,
            manage_cash: false,
            accumulate: true
        )
        let cash = makeCashFund(value: 100)
        let vti = FundData(
            platform: platform,
            ticker: "seed-vti",
            config: tradingConfig,
            entries: [
                FundEntry(date: "2024-06-01", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100),
            ]
        )
        let voo = FundData(
            platform: platform,
            ticker: "seed-voo",
            config: tradingConfig,
            entries: [
                FundEntry(date: "2024-06-01", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100),
            ]
        )
        for f in [cash, vti, voo] { track(f) }
        await store.addFunds([cash, vti, voo])
        XCTAssertEqual(store.lastRecomputeStaleFundCount, 3)

        // Single-fund append should seed `fundMetricsCache`, leaving zero stale funds for `recomputeWith`.
        await store.appendEntry(
            fundId: vti.id,
            entry: FundEntry(date: "2025-01-15", value: 900, cash: 0, action: .HOLD, shares: 10)
        )
        XCTAssertEqual(
            store.lastRecomputeStaleFundCount,
            0,
            "appendEntry should seed fundMetricsCache so recomputeWith computes zero stale funds off-main"
        )
        XCTAssertEqual(try XCTUnwrap(store.summary(byId: vti.id)).state.cashAvailableUsd, 100, accuracy: 0.01)

        // Batched append with trading fund listed BEFORE cash fund: cash must be computed and seeded first.
        let tradeEntry = FundEntry(date: "2025-01-20", value: 850, cash: 0, action: .BUY, amount: 200, shares: 2, price: 100)
        let cashEntry = FundEntry(date: "2025-01-20", value: 2500, cash: 2500, action: .DEPOSIT, amount: 2400)
        await store.appendEntries(writes: [(vti.id, tradeEntry), (cash.id, cashEntry)])
        XCTAssertEqual(
            store.lastRecomputeStaleFundCount,
            0,
            "batched appendEntries should seed both cash and trading funds with zero off-main stale recomputes"
        )

        let today = todayString()
        let expectedPortfolio = computePortfolioMetrics(store.funds, asOfDate: today)
        let expectedSummaries = Dictionary(
            uniqueKeysWithValues: computeSummariesFromPortfolio(
                funds: store.funds,
                portfolio: expectedPortfolio,
                asOfDate: today
            ).map { ($0.fund.id, $0) }
        )
        assertPortfolioParity(store.portfolio, expectedPortfolio)
        assertSummaryParity(try XCTUnwrap(store.summary(byId: vti.id)), try XCTUnwrap(expectedSummaries[vti.id]))
        assertSummaryParity(try XCTUnwrap(store.summary(byId: voo.id)), try XCTUnwrap(expectedSummaries[voo.id]))
        XCTAssertEqual(try XCTUnwrap(store.summary(byId: vti.id)).state.cashAvailableUsd, 2500, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(store.summary(byId: voo.id)).state.cashAvailableUsd, 2500, accuracy: 0.01)
    }

    func testFilteredPortfolioRemainsConsistentDuringAppendEntriesRecomputePause() async throws {
        let tradingConfig = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.20,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 250,
            input_max_usd: 500,
            max_at_pct: -0.25,
            min_profit_usd: 50,
            cash_apy: 0.05,
            manage_cash: false,
            accumulate: true
        )
        let cash = makeCashFund(value: 100)
        let trading = FundData(
            platform: platform,
            ticker: "pause-vti",
            config: tradingConfig,
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100),
                FundEntry(date: "2025-01-11", value: 1100, cash: 0, action: .HOLD, shares: 10),
            ]
        )
        track(cash)
        track(trading)

        @MainActor
        final class PauseBox {
            var recomputeCount = 0
            var pausedHasSyncedSummaries: Bool?
            var pausedFiltered: PortfolioMetrics?
            var pausedTradingIndex: Int?
            weak var store: FundDataStore?
        }
        let box = PauseBox()
        let testPlatform = platform!
        let tradingId = trading.id
        let isolatedStore = FundDataStore(store: disk, beforeApplyingRecompute: {
            box.recomputeCount += 1
            if box.recomputeCount == 2, let store = box.store {
                box.pausedHasSyncedSummaries = store.hasSyncedSummaries
                box.pausedFiltered = store.filteredPortfolio(platform: testPlatform)
                box.pausedTradingIndex = store.summaries
                    .filter { $0.fund.platform == testPlatform }
                    .firstIndex { $0.fund.id == tradingId }
            }
        })
        box.store = isolatedStore

        await isolatedStore.addFunds([cash, trading])
        XCTAssertTrue(isolatedStore.hasSyncedSummaries)

        let beforeFiltered = isolatedStore.filteredPortfolio(platform: testPlatform)
        let beforeTradingIndex = try XCTUnwrap(
            isolatedStore.summaries
                .filter { $0.fund.platform == testPlatform }
                .firstIndex { $0.fund.id == tradingId }
        )
        XCTAssertEqual(beforeFiltered.cashBalance, 100, accuracy: 0.01)
        XCTAssertEqual(beforeFiltered.states[beforeTradingIndex].cashAvailableUsd, 100, accuracy: 0.01)
        XCTAssertEqual(beforeFiltered.portfolioDays, 10)

        let tradeEntry = FundEntry(date: "2025-03-01", value: 1300, cash: 0, action: .HOLD, shares: 10)
        let cashEntry = FundEntry(date: "2025-03-01", value: 2500, cash: 2500, action: .DEPOSIT, amount: 2400)
        await isolatedStore.appendEntries(writes: [(trading.id, tradeEntry), (cash.id, cashEntry)])

        // During the pre-publication pause, filteredPortfolio must remain consistently old
        // rather than mixing old totals/cashBalance with seeded cashAvailableUsd or portfolioDays.
        XCTAssertEqual(box.recomputeCount, 2)
        XCTAssertFalse(try XCTUnwrap(box.pausedHasSyncedSummaries))
        let pausedFiltered = try XCTUnwrap(box.pausedFiltered)
        let pausedTradingIndex = try XCTUnwrap(box.pausedTradingIndex)
        assertPortfolioParity(pausedFiltered, beforeFiltered)
        XCTAssertEqual(
            pausedFiltered.states[pausedTradingIndex].cashAvailableUsd,
            100,
            accuracy: 0.01,
            "paused filteredPortfolio must not leak seeded cashAvailableUsd before publication"
        )
        XCTAssertEqual(
            pausedFiltered.portfolioDays,
            10,
            "paused filteredPortfolio must not leak seeded date bounds before publication"
        )

        // Once recompute publishes, filteredPortfolio must reflect the fresh committed state.
        XCTAssertTrue(isolatedStore.hasSyncedSummaries)
        XCTAssertEqual(isolatedStore.lastRecomputeStaleFundCount, 0)
        let afterFiltered = isolatedStore.filteredPortfolio(platform: testPlatform)
        let expectedAfter = computePortfolioMetrics(isolatedStore.funds, asOfDate: todayString())
        assertPortfolioParity(afterFiltered, expectedAfter)
        let afterTradingIndex = try XCTUnwrap(
            isolatedStore.summaries
                .filter { $0.fund.platform == testPlatform }
                .firstIndex { $0.fund.id == tradingId }
        )
        XCTAssertEqual(afterFiltered.cashBalance, 2500, accuracy: 0.01)
        XCTAssertEqual(afterFiltered.states[afterTradingIndex].cashAvailableUsd, 2500, accuracy: 0.01)
        XCTAssertEqual(afterFiltered.portfolioDays, 59)
    }

    func testSharedCashLatestEntryCacheSpeedupAndParityBenchmark() async throws {
        // Build a 2,000-entry shared platform cash fund and 30 non-cash-managed trading funds.
        let baseDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2019, month: 1, day: 1))!
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd"

        var cashEntries: [FundEntry] = []
        cashEntries.reserveCapacity(2000)
        for i in 0..<1999 {
            let date = fmt.string(from: Calendar(identifier: .gregorian).date(byAdding: .day, value: i, to: baseDate)!)
            let balance = 10_000.0 + Double(i % 200) * 10.0
            cashEntries.append(FundEntry(date: date, value: balance, cash: balance, action: .DEPOSIT, amount: 10))
        }
        // Final same-date tie entry to verify >= tie-breaking parity on large histories.
        let finalCashDate = cashEntries.last!.date
        cashEntries.append(FundEntry(date: finalCashDate, value: 12_345.67, cash: 12_345.67, action: .DEPOSIT, amount: 100))

        let cashFund = FundData(
            platform: platform,
            ticker: "cash",
            config: FundConfig(fund_type: .cash, status: .active, cash_apy: 0.05),
            entries: cashEntries
        )
        let tradingConfig = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.12,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 50,
            cash_apy: 0.05,
            manage_cash: false,
            accumulate: true
        )
        var funds: [FundData] = [cashFund]
        funds.reserveCapacity(31)
        for i in 0..<30 {
            funds.append(
                FundData(
                    platform: platform,
                    ticker: "shared-\(i)",
                    config: tradingConfig,
                    entries: [
                        FundEntry(date: "2024-01-01", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10, price: 100),
                        FundEntry(date: "2025-01-15", value: 1100 + Double(i) * 5, cash: 0, action: .HOLD, shares: 10),
                    ]
                )
            )
        }
        for f in funds { track(f) }
        await store.addFunds(funds)

        let today = todayString()
        let snapshot = store.funds
        let cachedMetrics = snapshot.map { computeFundMetricsForFund($0, asOfDate: today) }
        let cachedMetadata = snapshot.map { computeFundEntryMetadata($0) }
        let cachedBounds = cachedMetadata.map { ($0.earliestDate, $0.latestDate) }
        var cachedLatestMap: [String: FundEntry] = [:]
        cachedLatestMap.reserveCapacity(snapshot.count)
        for (fund, metadata) in zip(snapshot, cachedMetadata) {
            if let latest = metadata.latestEntry {
                cachedLatestMap[fund.id] = latest
            }
        }
        let basePortfolio = computePortfolioAggregate(
            snapshot,
            perFundMetrics: cachedMetrics,
            perFundDateBounds: cachedBounds,
            latestEntryByFundId: cachedLatestMap
        )
        let baseSummaries: [FundSummary?] = computeSummariesFromPortfolio(
            funds: snapshot,
            portfolio: basePortfolio,
            asOfDate: today
        )

        let staleIdx = try XCTUnwrap(snapshot.firstIndex(where: { $0.ticker == "shared-0" }))
        var partialSummaries = baseSummaries
        partialSummaries[staleIdx] = nil

        let iterations = 5
        var uncachedPortfolio: PortfolioMetrics!
        var uncachedActionable: [ActionableFund] = []
        let uncachedStart = ContinuousClock.now
        for _ in 0..<iterations {
            uncachedPortfolio = computePortfolioMetrics(snapshot, asOfDate: today)
            _ = computeSummariesFromPortfolio(funds: snapshot, portfolio: uncachedPortfolio, asOfDate: today)
            uncachedActionable = computeActionableFunds(snapshot, asOfDate: today)
        }
        let uncachedDuration = ContinuousClock.now - uncachedStart

        var cachedPortfolio: PortfolioMetrics!
        var cachedActionable: [ActionableFund] = []
        let cachedStart = ContinuousClock.now
        for _ in 0..<iterations {
            var perFund = cachedMetrics
            var bounds = cachedBounds
            var latestMap = cachedLatestMap
            let staleFund = snapshot[staleIdx]
            perFund[staleIdx] = computeFundMetricsForFund(staleFund, asOfDate: today)
            let metadata = computeFundEntryMetadata(staleFund)
            bounds[staleIdx] = (metadata.earliestDate, metadata.latestDate)
            if let latest = metadata.latestEntry {
                latestMap[staleFund.id] = latest
            }
            cachedPortfolio = computePortfolioAggregate(
                snapshot,
                perFundMetrics: perFund,
                perFundDateBounds: bounds,
                latestEntryByFundId: latestMap
            )
            _ = computeSummariesFromPortfolio(
                funds: snapshot,
                portfolio: cachedPortfolio,
                asOfDate: today,
                cachedSummaries: partialSummaries
            )
            cachedActionable = computeActionableFunds(
                snapshot,
                asOfDate: today,
                latestEntryByFundId: latestMap
            )
        }
        let cachedDuration = ContinuousClock.now - cachedStart

        assertPortfolioParity(cachedPortfolio, uncachedPortfolio)
        XCTAssertEqual(cachedActionable.map(\.id), uncachedActionable.map(\.id))
        XCTAssertEqual(cachedActionable.map(\.needsCashDeposit), uncachedActionable.map(\.needsCashDeposit))
        XCTAssertLessThan(
            cachedDuration,
            uncachedDuration,
            "cached latestEntry recompute (\(cachedDuration)) should beat uncached recompute (\(uncachedDuration)) on 30 shared-cash funds + 2,000 cash entries"
        )

        // End-to-end appendEntry on a shared-cash trading fund hits cache with zero off-main stale recomputes
        // and matches uncached portfolio, actionableFunds, and filteredPortfolio.
        let targetId = snapshot[staleIdx].id
        await store.appendEntry(
            fundId: targetId,
            entry: FundEntry(date: "2025-02-01", value: 1250, cash: 0, action: .HOLD, shares: 10)
        )
        XCTAssertEqual(store.lastRecomputeStaleFundCount, 0)
        let expectedAfter = computePortfolioMetrics(store.funds, asOfDate: today)
        assertPortfolioParity(store.portfolio, expectedAfter)
        assertPortfolioParity(store.filteredPortfolio(platform: platform), expectedAfter)
        let expectedActionableAfter = computeActionableFunds(store.funds, asOfDate: today)
        XCTAssertEqual(store.actionableFunds.map(\.id), expectedActionableAfter.map(\.id))
        XCTAssertEqual(store.actionableFunds.map(\.needsCashDeposit), expectedActionableAfter.map(\.needsCashDeposit))
    }

    // MARK: - auditEntries lazy cache invalidation

    func testAuditEntriesInvalidatedAfterMutation() async {
        let fund = makeTradingFund(ticker: "ppp", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)
        XCTAssertFalse(store.hasCachedAuditEntries, "addFund should not eagerly populate audit cache")

        let countBefore = store.auditEntries.filter { $0.fundId == fund.id }.count
        XCTAssertEqual(countBefore, 3)
        XCTAssertTrue(store.hasCachedAuditEntries)

        await store.appendEntry(fundId: fund.id, entry: FundEntry(date: "2025-01-22", value: 1500, action: .HOLD))
        XCTAssertFalse(store.hasCachedAuditEntries, "appendEntry should invalidate audit cache without eager rebuild")

        let countAfter = store.auditEntries.filter { $0.fundId == fund.id }.count
        XCTAssertEqual(countAfter, 4, "audit cache should be rebuilt after a mutation adds an entry")
        XCTAssertTrue(store.hasCachedAuditEntries)
    }

    // MARK: - Error-toast surfacing (lastDiskWriteError)

    func testLastDiskWriteErrorIsObservableMutableState() {
        // The root view observes `lastDiskWriteError` and shows a toast when a disk
        // write fails; the store sets it via `recordDiskError`. It starts nil on a
        // clean mutation, and can be cleared by the view after presenting the toast.
        store.lastDiskWriteError = "Couldn't save changes (test). Changes may be lost on next launch."
        XCTAssertNotNil(store.lastDiskWriteError)
        store.lastDiskWriteError = nil
        XCTAssertNil(store.lastDiskWriteError, "view should be able to clear the error after surfacing it")
    }

    func testSuccessfulMutationLeavesNoDiskWriteError() async {
        store.lastDiskWriteError = nil
        let fund = makeTradingFund(ticker: "qqq", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)
        XCTAssertNil(store.lastDiskWriteError, "a successful add should not surface a disk-write error")
    }

    func testCreationConflictSetsWarningSeverity() async {
        let fund = makeTradingFund(ticker: "dup", entries: sampleEntries())
        track(fund)
        await store.addFund(fund)
        await store.addFunds([fund])
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
    }

    // MARK: - Severity-Typed Banner Model

    func testBannerSeverityPrecedenceAndDistinctSemantics() {
        XCTAssertLessThan(BannerSeverity.success, .info)
        XCTAssertLessThan(BannerSeverity.info, .warning)
        XCTAssertLessThan(BannerSeverity.warning, .error)

        let icons = Set(BannerSeverity.allCases.map(\.iconName))
        XCTAssertEqual(icons.count, BannerSeverity.allCases.count, "every severity must have a distinct SF Symbol icon")

        let prefixes = Set(BannerSeverity.allCases.map(\.accessibilityPrefix))
        XCTAssertEqual(prefixes.count, BannerSeverity.allCases.count, "every severity must have a distinct VoiceOver prefix")

        XCTAssertTrue(BannerSeverity.error.announcesImmediately)
        XCTAssertTrue(BannerSeverity.warning.announcesImmediately)
        XCTAssertFalse(BannerSeverity.info.announcesImmediately)
        XCTAssertFalse(BannerSeverity.success.announcesImmediately)
    }

    func testBannerPersistencePolicy() {
        let shortSuccess = BannerMessage(message: "Backup saved", severity: .success)
        XCTAssertFalse(shortSuccess.isPersistent)
        XCTAssertNotNil(shortSuccess.autoDismissDuration)

        let shortInfo = BannerMessage(message: "Syncing complete", severity: .info)
        XCTAssertFalse(shortInfo.isPersistent)
        XCTAssertNotNil(shortInfo.autoDismissDuration)

        let longBackupPath = BannerMessage(
            message: "Backed up 5 fund(s) to escapemint-backup-2026-12-25.json in Files › On My iPhone › EscapeMint › Backups, then cleared",
            severity: .info,
            copyText: "/tmp/escapemint-backup-2026-12-25.json"
        )
        XCTAssertTrue(longBackupPath.isPersistent)
        XCTAssertNil(longBackupPath.autoDismissDuration)

        let warning = BannerMessage(message: "Enable notifications in System Settings to use DCA reminders.", severity: .warning)
        XCTAssertTrue(warning.isPersistent)
        XCTAssertNil(warning.autoDismissDuration)

        let error = BannerMessage(message: "Couldn't save changes (adding entry). Changes may be lost on next launch.", severity: .error)
        XCTAssertTrue(error.isPersistent)
        XCTAssertNil(error.autoDismissDuration)
    }

    func testBannerPrecedenceProtectsPersistentErrorsFromTransientToasts() {
        let persistentError = BannerMessage(message: "Disk write failed", severity: .error)
        let persistentWarning = BannerMessage(message: "Conflict detected", severity: .warning)
        let transientSuccess = BannerMessage(message: "Saved", severity: .success)
        let transientInfo = BannerMessage(message: "Refreshed", severity: .info)

        XCTAssertFalse(BannerMessage.shouldReplace(current: persistentError, with: transientSuccess))
        XCTAssertFalse(BannerMessage.shouldReplace(current: persistentError, with: transientInfo))
        XCTAssertFalse(BannerMessage.shouldReplace(current: persistentError, with: persistentWarning))
        XCTAssertTrue(BannerMessage.shouldReplace(current: persistentWarning, with: persistentError))
        XCTAssertTrue(BannerMessage.shouldReplace(current: persistentError, with: persistentError))
        XCTAssertTrue(BannerMessage.shouldReplace(current: transientSuccess, with: transientInfo))
        XCTAssertTrue(BannerMessage.shouldReplace(current: nil, with: transientSuccess))
    }

    func testBannerCoordinatorArbitratesPrecedenceAndDismissal() {
        let coordinator = BannerCoordinator()
        var dismissedCount = 0

        XCTAssertTrue(coordinator.present(
            "Disk write failed",
            severity: .error,
            copyText: "Disk write failed",
            copyLabel: "Copy Details",
            onDismiss: { dismissedCount += 1 }
        ))
        XCTAssertEqual(coordinator.activeBanner?.message, "Disk write failed")
        XCTAssertEqual(coordinator.activeBanner?.severity, .error)

        // Lower-severity sync or import notices must never overwrite an active error banner.
        XCTAssertFalse(coordinator.present("iCloud is up to date", severity: .success))
        XCTAssertFalse(coordinator.present("Imported 3 funds", severity: .info))
        XCTAssertFalse(coordinator.present("2 funds pending download", severity: .warning))
        XCTAssertEqual(coordinator.activeBanner?.message, "Disk write failed")

        // Dismiss invokes onDismiss once and clears activeBanner.
        coordinator.dismiss()
        XCTAssertNil(coordinator.activeBanner)
        XCTAssertEqual(dismissedCount, 1)

        // Higher-severity error replaces an active warning; clearSource skips onDismiss.
        var warningDismissed = false
        var errorDismissed = false
        XCTAssertTrue(coordinator.present("Sync warning", severity: .warning, onDismiss: { warningDismissed = true }))
        XCTAssertTrue(coordinator.present(
            "Disk write failed again",
            severity: .error,
            sourceID: "diskWrite",
            onDismiss: { errorDismissed = true }
        ))
        XCTAssertEqual(coordinator.activeBanner?.severity, .error)
        coordinator.clearSource("diskWrite")
        XCTAssertNil(coordinator.activeBanner)
        XCTAssertFalse(warningDismissed)
        XCTAssertFalse(errorDismissed)
    }

    func testInlineFeedbackViewSeverityFormatting() {
        let readErrorView = InlineFeedbackView(message: "Could not read folder", severity: .error)
        XCTAssertEqual(readErrorView.accessibilityText, "Error: Could not read folder")
        XCTAssertEqual(BannerSeverity.error.inlineForegroundColor, .destructiveText)

        let monitoringWarningView = InlineFeedbackView(message: "Live sync unavailable", severity: .warning)
        XCTAssertEqual(monitoringWarningView.accessibilityText, "Warning: Live sync unavailable")
        XCTAssertEqual(BannerSeverity.warning.inlineForegroundColor, .warningText)
    }

    func testRootBannerReconciliationRetainsCompetingDiskWriteAndManualSyncErrors() {
        let coordinator = BannerCoordinator()
        let syncMonitor = ICloudSyncMonitor(isICloudEnabled: { false }, startQuery: { _ in false })

        let diskError = "Couldn't save changes (adding entry). Changes may be lost on next launch."
        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteError = diskError
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        XCTAssertEqual(coordinator.activeBanner?.message, diskError)
        XCTAssertEqual(coordinator.activeBanner?.sourceID, ContentView.RootBannerSource.diskWrite.rawValue)

        // Competing same-severity manual-sync error takes the active slot while
        // the disk-write error stays retained and its source remains unacknowledged.
        let syncError = "Couldn't read portfolio folder."
        syncMonitor.lastManualSyncMessage = syncError
        ContentView.reconcileManualSyncBanner(
            coordinator: coordinator,
            syncMonitor: syncMonitor,
            severity: .error
        )
        XCTAssertEqual(coordinator.activeBanner?.message, syncError)
        XCTAssertEqual(coordinator.activeBanner?.sourceID, ContentView.RootBannerSource.manualSync.rawValue)
        XCTAssertEqual(store.lastDiskWriteError, diskError)

        // Dismissing the manual-sync error acknowledges only manualSync and exposes
        // the retained disk-write error.
        coordinator.dismiss()
        XCTAssertNil(syncMonitor.lastManualSyncMessage)
        XCTAssertEqual(store.lastDiskWriteError, diskError)
        XCTAssertEqual(coordinator.activeBanner?.message, diskError)
        XCTAssertEqual(coordinator.activeBanner?.sourceID, ContentView.RootBannerSource.diskWrite.rawValue)

        // Dismissing the disk-write error clears its source and leaves no active banner.
        coordinator.dismiss()
        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertEqual(store.lastDiskWriteSeverity, .error)
        XCTAssertNil(coordinator.activeBanner)
    }

    func testRootBannerReconciliationRetainsDiskWriteWarningUnderActiveImportError() {
        let coordinator = BannerCoordinator()
        let importCoordinator = PortfolioImportCoordinator()

        let importError = "Import failed: corrupted backup file"
        importCoordinator.bannerMessage = BannerMessage(
            message: importError,
            severity: .error,
            copyText: importError,
            copyLabel: "Copy Error"
        )
        ContentView.reconcileImportBanner(coordinator: coordinator, importCoordinator: importCoordinator)
        XCTAssertEqual(coordinator.activeBanner?.message, importError)
        XCTAssertEqual(coordinator.activeBanner?.severity, .error)

        // A lower-severity persistent disk-write warning must not replace the active
        // import error, but must be retained and revealed once the error is dismissed.
        let diskWarning = "Your change was saved. cash-1 was left as it was, so check its cash balance."
        store.lastDiskWriteSeverity = .warning
        store.lastDiskWriteError = diskWarning
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        XCTAssertEqual(coordinator.activeBanner?.message, importError)

        // Simulate BannerModifier host dismissal via binding(isSuppressed: false).
        let hostBinding = coordinator.binding(isSuppressed: false)
        let activeDismiss = hostBinding.wrappedValue?.onDismiss
        hostBinding.wrappedValue = nil
        activeDismiss?()

        XCTAssertNil(importCoordinator.bannerMessage)
        XCTAssertEqual(coordinator.activeBanner?.message, diskWarning)
        XCTAssertEqual(coordinator.activeBanner?.severity, .warning)
        XCTAssertEqual(store.lastDiskWriteError, diskWarning)

        coordinator.dismiss()
        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertEqual(store.lastDiskWriteSeverity, .error)
        XCTAssertNil(coordinator.activeBanner)
    }

    func testRootBannerDismissalOnlyAcknowledgesMatchingSourceValues() {
        let coordinator = BannerCoordinator()
        let firstError = "Couldn't save changes (first). Changes may be lost on next launch."
        let secondError = "Couldn't save changes (second). Changes may be lost on next launch."

        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteError = firstError
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        let staleDismiss = coordinator.activeBanner?.onDismiss

        // Source updates to a newer disk-write error before the stale callback fires.
        store.lastDiskWriteError = secondError
        staleDismiss?()
        XCTAssertEqual(
            store.lastDiskWriteError,
            secondError,
            "dismissing an older banner must not clear a newer error written to the same source"
        )

        // Reconciling the newer error and dismissing it clears the matching value.
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        XCTAssertEqual(coordinator.activeBanner?.message, secondError)
        coordinator.dismiss()
        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertNil(coordinator.activeBanner)
    }

    func testRootBannerReconciliationPreservesTypedImportBannerMetadata() {
        let coordinator = BannerCoordinator()
        let importCoordinator = PortfolioImportCoordinator()
        var retryCount = 0
        var dismissCount = 0

        // Message deliberately omits "fail"/"couldn" to prove typed severity is carried without string heuristics.
        let incoming = BannerMessage(
            message: "Backup archive is corrupted",
            severity: .error,
            copyText: "Backup archive details",
            copyLabel: "Copy Error",
            retryLabel: "Retry Import",
            onRetry: { retryCount += 1 },
            onDismiss: { dismissCount += 1 }
        )
        importCoordinator.bannerMessage = incoming
        ContentView.reconcileImportBanner(coordinator: coordinator, importCoordinator: importCoordinator)

        XCTAssertEqual(coordinator.activeBanner?.id, incoming.id)
        XCTAssertEqual(coordinator.activeBanner?.sourceID, ContentView.RootBannerSource.portfolioImport.rawValue)
        XCTAssertEqual(coordinator.activeBanner?.severity, .error)
        XCTAssertEqual(coordinator.activeBanner?.copyText, "Backup archive details")
        XCTAssertEqual(coordinator.activeBanner?.copyLabel, "Copy Error")
        XCTAssertEqual(coordinator.activeBanner?.retryLabel, "Retry Import")
        coordinator.activeBanner?.onRetry?()
        XCTAssertEqual(retryCount, 1)

        // Competing disk-write error replaces the active slot while import banner stays retained with its metadata.
        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteError = "Disk write error"
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        XCTAssertEqual(coordinator.activeBanner?.sourceID, ContentView.RootBannerSource.diskWrite.rawValue)

        // Dismissing the disk-write error promotes the retained import banner with typed metadata intact.
        coordinator.dismiss()
        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertEqual(coordinator.activeBanner?.id, incoming.id)
        XCTAssertEqual(coordinator.activeBanner?.severity, .error)
        XCTAssertEqual(coordinator.activeBanner?.copyText, "Backup archive details")
        XCTAssertEqual(coordinator.activeBanner?.copyLabel, "Copy Error")
        XCTAssertEqual(coordinator.activeBanner?.retryLabel, "Retry Import")
        coordinator.activeBanner?.onRetry?()
        XCTAssertEqual(retryCount, 2)

        // Dismissing the promoted import banner clears the matching importCoordinator.bannerMessage and runs onDismiss.
        coordinator.dismiss()
        XCTAssertNil(importCoordinator.bannerMessage)
        XCTAssertEqual(dismissCount, 1)
        XCTAssertNil(coordinator.activeBanner)
    }

    @MainActor
    private final class RetryCounter {
        var count = 0
    }

    func testReconcileDiskWriteBannerWiresRetryAndDiagnosticCopyDetails() async throws {
        let coordinator = BannerCoordinator()
        let retryInvocations = RetryCounter()

        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteError = "Couldn't save your fund settings. Changes may be lost on next launch."
        store.lastDiskWriteDetails = "Couldn't save your fund settings.\nOperation: updating config\nFunds: coinbase-btc"
        store.lastDiskWriteRetryLabel = "Retry Save"
        store.lastDiskWriteRetryAction = { @MainActor @Sendable in
            retryInvocations.count += 1
        }

        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)

        let banner = try XCTUnwrap(coordinator.activeBanner)
        XCTAssertEqual(banner.message, store.lastDiskWriteError)
        XCTAssertEqual(banner.copyText, store.lastDiskWriteDetails)
        XCTAssertEqual(banner.copyLabel, "Copy Details")
        XCTAssertEqual(banner.retryLabel, "Retry Save")
        let onRetry = try XCTUnwrap(banner.onRetry)

        // Simulate BannerCardView order: onDismiss runs before onRetry.
        coordinator.dismiss()
        XCTAssertNil(store.lastDiskWriteError)
        onRetry()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(retryInvocations.count, 1)
    }

    func testReconcileDiskWriteBannerDismissUsesErrorRevisionNotMessageEquality() throws {
        let coordinator = BannerCoordinator()
        let sharedMessage = "Couldn't save your fund settings. Changes may be lost on next launch."

        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteDetails = "Fund A details"
        store.lastDiskWriteError = sharedMessage
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        let staleDismiss = try XCTUnwrap(coordinator.activeBanner?.onDismiss)

        // A newer error arrives with the exact same message and severity, advancing diskWriteErrorRevision.
        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteDetails = "Fund B details"
        store.lastDiskWriteError = sharedMessage
        let newerRevision = store.diskWriteErrorRevision

        // Firing the older banner's onDismiss must NOT clear the newer error.
        staleDismiss()
        XCTAssertEqual(store.lastDiskWriteError, sharedMessage)
        XCTAssertEqual(store.lastDiskWriteDetails, "Fund B details")
        XCTAssertEqual(store.diskWriteErrorRevision, newerRevision)

        // Reconciling and dismissing the newer banner clears the error.
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        coordinator.dismiss()
        XCTAssertNil(store.lastDiskWriteError)
    }

    func testReconcileDiskWriteBannerRetryFencesStaleRevisionAndHandoffSameMessageBanner() async throws {
        let coordinator = BannerCoordinator()
        let sharedMessage = "Couldn't save your fund settings. Changes may be lost on next launch."
        let bannerARetry = RetryCounter()
        let bannerBRetry = RetryCounter()
        let bannerCRetry = RetryCounter()
        let directStaleRetry = RetryCounter()

        // 1) Stale banner retry when a newer same-message error ALREADY arrived.
        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteDetails = "Fund A details"
        store.lastDiskWriteError = sharedMessage
        store.lastDiskWriteRetryLabel = "Retry Save"
        store.lastDiskWriteRetryAction = { @MainActor @Sendable in
            bannerARetry.count += 1
        }
        let revA = store.diskWriteErrorRevision
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        let staleDismissA = try XCTUnwrap(coordinator.activeBanner?.onDismiss)
        let staleRetryA = try XCTUnwrap(coordinator.activeBanner?.onRetry)

        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteDetails = "Fund B details"
        store.lastDiskWriteError = sharedMessage
        store.lastDiskWriteRetryLabel = "Retry Save"
        store.lastDiskWriteRetryAction = { @MainActor @Sendable in
            bannerBRetry.count += 1
        }
        let revB = store.diskWriteErrorRevision
        XCTAssertNotEqual(revA, revB)

        // Direct stale runDiskWriteRetry calls must fence out execution and preserve Banner B.
        let ranByRev = await store.runDiskWriteRetry(matchingRevision: revA)
        XCTAssertFalse(ranByRev)
        let ranExplicit = await store.runDiskWriteRetry({
            directStaleRetry.count += 1
        }, matchingRevision: revA)
        XCTAssertFalse(ranExplicit)

        // Firing Banner A's onDismiss + onRetry must NOT clear Banner B or invoke A/B actions.
        staleDismissA()
        staleRetryA()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(bannerARetry.count, 0)
        XCTAssertEqual(bannerBRetry.count, 0)
        XCTAssertEqual(directStaleRetry.count, 0)
        XCTAssertEqual(store.lastDiskWriteError, sharedMessage)
        XCTAssertEqual(store.lastDiskWriteDetails, "Fund B details")
        XCTAssertEqual(store.diskWriteErrorRevision, revB)

        // 2) Newer same-message banner arrives DURING the onDismiss -> onRetry Task handoff.
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        let retryB = try XCTUnwrap(coordinator.activeBanner?.onRetry)
        coordinator.dismiss()
        retryB()

        // Synchronously before the scheduled MainActor retry Task starts, Banner C arrives
        // with the exact same message and severity.
        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteDetails = "Fund C details"
        store.lastDiskWriteError = sharedMessage
        store.lastDiskWriteRetryLabel = "Retry Save"
        store.lastDiskWriteRetryAction = { @MainActor @Sendable in
            bannerCRetry.count += 1
        }
        let revC = store.diskWriteErrorRevision

        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(
            bannerBRetry.count,
            0,
            "Stale retry must not execute when a newer same-message error arrives during handoff"
        )
        XCTAssertEqual(bannerCRetry.count, 0)
        XCTAssertEqual(store.lastDiskWriteError, sharedMessage)
        XCTAssertEqual(store.lastDiskWriteDetails, "Fund C details")
        XCTAssertEqual(store.diskWriteErrorRevision, revC)

        // 3) Reconciling and retrying Banner C executes Banner C's action exactly once.
        ContentView.reconcileDiskWriteBanner(coordinator: coordinator, store: store)
        let retryC = try XCTUnwrap(coordinator.activeBanner?.onRetry)
        coordinator.dismiss()
        retryC()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(bannerCRetry.count, 1)
        XCTAssertNil(store.lastDiskWriteError)
    }

    func testSyncConflictAlertMessageAndRecoveryGuidanceHelpers() {
        let urlA = URL(fileURLWithPath: "/tmp/Backups/conflict-2026-01-01-11111111", isDirectory: true)
        let urlB = URL(fileURLWithPath: "/tmp/Backups/conflict-2026-01-01-22222222", isDirectory: true)
        let conflicts = [
            SyncConflictRecord(fundId: "coinbase-btc", displayLabel: "BTC (Coinbase)", backupFolderURL: urlA),
            SyncConflictRecord(fundId: "robinhood-spy", displayLabel: "SPY (Robinhood)", backupFolderURL: urlB),
        ]

        let guidance = StorageRecoveryGuidance.backupsLocationDescription
        let message = ContentView.syncConflictAlertMessage(for: conflicts, backupsLocation: guidance)
        XCTAssertTrue(message.contains("BTC (Coinbase), SPY (Robinhood)"))
        XCTAssertTrue(message.contains(guidance))
        XCTAssertFalse(message.contains("coinbase-btc"))
        XCTAssertFalse(message.contains("robinhood-spy"))

        let paths = StorageRecoveryGuidance.conflictBackupPaths(for: conflicts)
        XCTAssertTrue(paths.contains(urlA.path(percentEncoded: false)))
        XCTAssertTrue(paths.contains(urlB.path(percentEncoded: false)))

        let unreadableDetails = StorageRecoveryGuidance.unreadableFundsDetails(
            fundIds: ["coinbase-btc"],
            labelForId: { SyncConflictRecord.displayLabel(forFundId: $0) }
        )
        XCTAssertTrue(unreadableDetails.contains("BTC (Coinbase)"))
        XCTAssertTrue(unreadableDetails.contains("coinbase-btc.json"))
        XCTAssertTrue(unreadableDetails.contains("coinbase-btc.tsv"))
    }
}

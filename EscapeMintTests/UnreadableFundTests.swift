import XCTest
@testable import EscapeMint

/// Issue #157: a fund whose JSON is readable but whose TSV isn't (not downloaded from
/// iCloud yet, evicted, or undecodable) must never load as an empty, editable fund,
/// and no metadata save may replace its real history with a header-only file.
@MainActor
final class UnreadableFundTests: XCTestCase {

    private var disk: FundStore!
    private var dir: URL { disk.fundsDirectory }

    override func setUp() async throws {
        try await super.setUp()
        disk = makeIsolatedFundStore()
    }

    // MARK: - Fixtures

    private func makeFund(_ platform: String, _ ticker: String, entries: [FundEntry]? = nil) -> FundData {
        let config = FundConfig(
            fund_type: .stock, status: .active, target_apy: 0.12, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.25, min_profit_usd: 50, cash_apy: 0.05,
            manage_cash: true, accumulate: true
        )
        return FundData(platform: platform, ticker: ticker, config: config, entries: entries ?? sampleEntries())
    }

    private func sampleEntries() -> [FundEntry] {
        [
            FundEntry(date: "2025-01-01", value: 1000, cash: 1000, action: .BUY, amount: 1000, shares: 10, price: 100),
            FundEntry(date: "2025-01-08", value: 1100, cash: 0, action: .HOLD, shares: 10),
            FundEntry(date: "2025-01-15", value: 1200, cash: 0, action: .HOLD, shares: 10),
        ]
    }

    private func url(_ id: String, _ ext: String) -> URL {
        dir.appending(path: "\(id).\(ext)", directoryHint: .notDirectory)
    }

    /// Write a complete pair, then stash the TSV bytes and remove the TSV.
    private func writeJSONOnlyFund(_ fund: FundData) async throws -> Data {
        try await disk.writeFund(fund)
        let tsv = try Data(contentsOf: url(fund.id, "tsv"))
        try FileManager.default.removeItem(at: url(fund.id, "tsv"))
        return tsv
    }

    /// Invalid UTF-8: the file exists but `String(contentsOf:encoding: .utf8)` fails.
    private let undecodableTSV = Data([0x64, 0x61, 0x74, 0x65, 0x0A, 0xFF, 0xFE, 0xC3, 0x28, 0x0A])

    // MARK: - Missing TSV

    func testJSONOnlyFundIsPendingUntilItsTSVArrives() async throws {
        let fund = makeFund("pending", "btc")
        let tsv = try await writeJSONOnlyFund(fund)
        XCTAssertNil(disk.readFundEntries(id: fund.id), "a missing TSV is unreadable, not empty")

        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()

        XCTAssertNil(store.fund(byId: fund.id), "an unreadable fund must not load as an empty fund")
        XCTAssertNil(store.summary(byId: fund.id))
        XCTAssertEqual(store.pendingFundIds, [fund.id])

        try tsv.write(to: url(fund.id, "tsv"))
        await store.reload()

        let loaded = try XCTUnwrap(store.fund(byId: fund.id), "reload brings the fund in once readable")
        XCTAssertEqual(loaded.entries.count, 3)
        XCTAssertNotNil(store.summary(byId: fund.id))
        XCTAssertTrue(store.pendingFundIds.isEmpty)
    }

    func testHeaderOnlyTSVIsAReadableEmptyFund() async throws {
        let fund = makeFund("empty", "eth", entries: [])
        try await disk.writeFund(fund)
        XCTAssertEqual(disk.readFundEntries(id: fund.id), [])

        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()
        XCTAssertNotNil(store.fund(byId: fund.id))
        XCTAssertTrue(store.pendingFundIds.isEmpty)
    }

    // MARK: - Undecodable TSV

    func testUndecodableTSVIsPendingAndMetadataSavesWriteNothing() async throws {
        let fund = makeFund("garbled", "sol")
        try await disk.writeFund(fund)
        try undecodableTSV.write(to: url(fund.id, "tsv"))
        let jsonBefore = try Data(contentsOf: url(fund.id, "json"))
        XCTAssertNil(disk.readFundEntries(id: fund.id))

        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()
        XCTAssertNil(store.fund(byId: fund.id))
        XCTAssertEqual(store.pendingFundIds, [fund.id])

        var config = fund.config
        config.target_apy = 0.99
        await store.renameFund(from: fund.id, platform: "renamed", ticker: fund.ticker, config: config)
        await store.updateConfig(fundId: fund.id, config: config)

        XCTAssertEqual(try Data(contentsOf: url(fund.id, "tsv")), undecodableTSV, "TSV must be untouched")
        XCTAssertEqual(try Data(contentsOf: url(fund.id, "json")), jsonBefore, "config must be untouched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("renamed-sol", "json").path(percentEncoded: false)))
        XCTAssertNil(store.lastDiskWriteError, "a pending fund is skipped, not attempted")
    }

    func testUnreadableIdsSeparateDamagedFilesFromMissingOnes() async throws {
        let damaged = makeFund("garbled", "sol")
        try await disk.writeFund(damaged)
        try undecodableTSV.write(to: url(damaged.id, "tsv"))
        let missing = makeFund("missing", "btc")
        _ = try await writeJSONOnlyFund(missing)

        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()
        XCTAssertEqual(store.pendingFundIds, [damaged.id, missing.id])
        XCTAssertEqual(store.unreadableFundIds, [damaged.id])

        await store.reload()
        XCTAssertEqual(store.unreadableFundIds, [damaged.id])

        try await disk.writeFund(makeFund("garbled", "sol"), allowClearingEntries: true)
        await store.reload()
        XCTAssertTrue(store.unreadableFundIds.isEmpty)
        XCTAssertEqual(store.pendingFundIds, [missing.id])
    }

    // MARK: - Blank value column

    /// Web-app imports leave `value` blank on trades, deposits and interest. Rejecting
    /// those rows left whole funds stuck on "Waiting for funds in iCloud Drive".
    func testRowsWithABlankValueLoadAsZeroAndKeepTheirOtherColumns() async throws {
        let fund = makeFund("web", "import")
        try await disk.writeFund(fund)
        // The real export shape: 22 columns, every row padded to the header's width.
        let header = "date\tvalue\tcash\taction\tamount\tshares\tprice\tdividend\texpense\tcash_interest\tfund_size"
            + "\tmargin_available\tmargin_borrowed\tmargin_expense\tnotes\tcontracts\tentry_price\tliquidation_price"
            + "\tunrealized_pnl\tmargin_locked\tfee\tmargin"
        let padding = String(repeating: "\t", count: 11)
        let tsv = header
            + "\n2025-01-01\t\t\tBUY\t100\t\t\t\t\t\t1000" + padding
            + "\n2025-01-08\t110\t\tHOLD\t\t\t\t\t\t\t1000" + padding + "\n"
        try Data(tsv.utf8).write(to: url(fund.id, "tsv"))

        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()

        XCTAssertTrue(store.pendingFundIds.isEmpty)
        let entries = try XCTUnwrap(store.fund(byId: fund.id)?.entries)
        XCTAssertEqual(entries.map(\.value), [0, 110])
        XCTAssertEqual(entries.first?.action, .BUY)
        XCTAssertEqual(entries.first?.amount, 100)
        XCTAssertEqual(try Data(contentsOf: url(fund.id, "tsv")), Data(tsv.utf8), "loading must not rewrite the history")
    }

    func testCutShortOrNonNumericValuesAreStillUnreadable() async throws {
        let fund = makeFund("web", "damaged")
        try await disk.writeFund(fund)
        for row in ["2025-01-08", "2025-01-08\t", "2025-01-08\t\t\t", "2025-01-08\t\t\tBUY", "2025-01-08\t\t\t\t", "2025-01-08\tabc\t\tBUY\t100"] {
            try Data("date\tvalue\tcash\taction\tamount\n2025-01-01\t100\t\tBUY\t100\n\(row)\n".utf8)
                .write(to: url(fund.id, "tsv"))
            XCTAssertNil(disk.readFundEntries(id: fund.id), "row: \(row)")
        }
    }

    // MARK: - Renames use live entries

    func testRenamePersistsTheStoresCurrentEntriesNotACallerSnapshot() async throws {
        var fund = makeFund("live", "qqq")
        fund.config.fund_id = fund.id
        let store = FundDataStore(store: disk)
        await store.addFund(fund)
        let snapshot = try XCTUnwrap(store.fund(byId: fund.id)) // e.g. captured when a sheet opened

        // History changes after the snapshot (a new entry, or an iCloud reload).
        await store.appendEntry(fundId: fund.id, entry: FundEntry(date: "2025-01-22", value: 1300, action: .HOLD, shares: 10))
        XCTAssertEqual(store.fund(byId: fund.id)?.entries.count, 4)

        await store.renameFund(from: snapshot.id, platform: snapshot.platform, ticker: "qqq2", config: snapshot.config)

        XCTAssertEqual(store.fund(byId: fund.id)?.ticker, "qqq2")
        XCTAssertEqual(store.fund(byId: fund.id)?.entries.count, 4)
        let onDisk = await disk.readFundById(fund.id)
        XCTAssertEqual(onDisk?.ticker, "qqq2")
        XCTAssertEqual(onDisk?.entries.count, 4, "the rename must write the live history")
        XCTAssertNil(store.lastDiskWriteError)
    }

    // MARK: - Storage guard

    func testWriteFundRefusesToClearANonEmptyTSVUnlessAsked() async throws {
        let fund = makeFund("guard", "spy")
        try await disk.writeFund(fund)
        let original = try Data(contentsOf: url(fund.id, "tsv"))
        var emptied = fund
        emptied.entries = []
        emptied.config.target_apy = 0.5

        do {
            try await disk.writeFund(emptied)
            XCTFail("writeFund must refuse to replace a non-empty TSV with no entries")
        } catch {}
        do {
            try await disk.renameFund(from: fund.id, to: emptied)
            XCTFail("renameFund must refuse to replace a non-empty TSV with no entries")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url(fund.id, "tsv")), original)
        let unchanged = await disk.readFundById(fund.id)
        XCTAssertEqual(unchanged?.config.target_apy, 0.12, "a refused write leaves the pair untouched")

        try await disk.writeFund(emptied, allowClearingEntries: true)
        XCTAssertEqual(disk.readFundEntries(id: fund.id), [])
        // Header-only over header-only is not a clear.
        try await disk.writeFund(emptied)
    }

    // MARK: - Rename guards (#246)

    func testRenameFundRefusesToOverwriteAnExistingOrEvictedTarget() async throws {
        let source = makeFund("guard", "src")
        let target = makeFund("guard", "dst", entries: [FundEntry(date: "2025-02-01", value: 5)])
        try await disk.writeFunds([source, target])
        let targetBytes = try Data(contentsOf: url(target.id, "tsv"))
        var moved = source
        moved.ticker = "dst"
        // Through the protocol: a direct `disk.renameFund` picks the async default instead.
        let storage: FundStoreProtocol = disk

        func assertRefused(_ fund: FundData) async {
            do {
                try await storage.renameFund(from: source.id, to: fund)
                XCTFail("renameFund must refuse to overwrite \(fund.id)")
            } catch {
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
            }
        }
        await assertRefused(moved)
        XCTAssertEqual(try Data(contentsOf: url(target.id, "tsv")), targetBytes)
        XCTAssertNotNil(disk.readFundEntries(id: source.id), "the source survives a refused rename")

        try Data().write(to: dir.appending(path: ".guard-cloud.tsv.icloud", directoryHint: .notDirectory))
        moved.ticker = "cloud"
        await assertRefused(moved)
    }

    func testBatchRenameWithALaterCollisionWritesNothing() async throws {
        let first = makeFund("guard", "one")
        let second = makeFund("guard", "two")
        try await disk.writeFunds([first, second, makeFund("moved", "two")])
        let storage: FundStoreProtocol = disk
        var movedFirst = first
        movedFirst.platform = "moved"
        var movedSecond = second
        movedSecond.platform = "moved"

        do {
            try await storage.renameFunds([(first.id, movedFirst), (second.id, movedSecond)])
            XCTFail("the batch must be refused")
        } catch {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: url(movedFirst.id, "json").path(percentEncoded: false)))
        XCTAssertNotNil(disk.readFundEntries(id: first.id))
    }

    func testRenameConflictIgnoresPaddingInStoredNames() async {
        let source = makeFund("guard", "aaa")
        let store = FundDataStore(store: disk)
        await store.addFunds([source, makeFund("guard", "bbb ")])

        XCTAssertNotNil(store.renameConflict(oldId: source.id, platform: "guard", ticker: "bbb"))
    }

    func testRenameToAnotherFundsIdentityIsRejected() async throws {
        let source = makeFund("guard", "aaa")
        let other = makeFund("guard", "bbb")
        let store = FundDataStore(store: disk)
        await store.addFunds([source, other])

        XCTAssertNotNil(store.renameConflict(oldId: source.id, platform: " Guard ", ticker: "BBB"))
        XCTAssertNil(store.renameConflict(oldId: source.id, platform: "guard", ticker: "aaa"))
        let renamed = await store.renameFund(from: source.id, platform: "guard", ticker: "bbb", config: source.config)

        XCTAssertFalse(renamed)
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertEqual(store.fund(byId: source.id)?.ticker, "aaa")
        let onDisk = await disk.readFundById(source.id)
        XCTAssertEqual(onDisk?.ticker, "aaa")
    }

    func testCreatingAFundOverARenamedFundsIdentityIsRejected() async {
        let source = makeFund("guard", "old")
        let store = FundDataStore(store: disk)
        await store.addFund(source)
        await store.renameFund(from: source.id, platform: "guard", ticker: "new", config: source.config)

        let added = await store.addFunds([makeFund("guard", "new")])
        XCTAssertFalse(added)
    }

    func testReplaceEntriesClearsOnlyWhenAskedAndDeletingTheLastEntryIsAllowed() async throws {
        let fund = makeFund("guard", "one", entries: [FundEntry(date: "2025-01-01", value: 10)])
        let store = FundDataStore(store: disk)
        await store.addFund(fund)

        do {
            try await disk.replaceEntries(fundId: fund.id, entries: [])
            XCTFail("replaceEntries must refuse an implicit clear")
        } catch {}
        XCTAssertEqual(disk.readFundEntries(id: fund.id)?.count, 1)

        let only = try XCTUnwrap(store.fund(byId: fund.id)?.entries.first)
        let deleted = await store.deleteEntry(fundId: fund.id, original: only, index: 0)
        XCTAssertTrue(deleted)
        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertEqual(disk.readFundEntries(id: fund.id), [], "deleting every entry is an explicit clear")
    }

    func testWriteFundRefusesEmptyEntriesOverUnreadableOrPlaceholderTSV() async throws {
        let garbled = makeFund("guard", "bad", entries: [])
        try await disk.writeFund(garbled)
        try undecodableTSV.write(to: url(garbled.id, "tsv"))
        do {
            try await disk.writeFund(garbled)
            XCTFail("an unreadable TSV must not be replaced by an empty one")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url(garbled.id, "tsv")), undecodableTSV)

        // Legacy iCloud stub: the TSV exists in the cloud but hasn't downloaded.
        let evicted = makeFund("guard", "evicted", entries: [])
        try Data().write(to: dir.appending(path: ".\(evicted.id).tsv.icloud", directoryHint: .notDirectory))
        do {
            try await disk.writeFund(evicted)
            XCTFail("an empty write must not race a not-yet-downloaded TSV")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(evicted.id, "tsv").path(percentEncoded: false)))
    }

    func testUpdateConfigWithMissingJSONDoesNotRecreateOverAnExistingTSV() async throws {
        let fund = makeFund("cfg", "abc")
        let store = FundDataStore(store: disk)
        await store.addFund(fund)
        let tsv = try Data(contentsOf: url(fund.id, "tsv"))
        try FileManager.default.removeItem(at: url(fund.id, "json"))

        do {
            _ = try await disk.updateConfig(fundId: fund.id, config: fund.config)
            XCTFail("a pair with a TSV but no config must not report 'not created yet'")
        } catch {}

        var config = fund.config
        config.target_apy = 0.3
        await store.updateConfig(fundId: fund.id, config: config)
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(fund.id, "json").path(percentEncoded: false)),
                       "the fallback must not recreate the pair from memory")
        XCTAssertEqual(try Data(contentsOf: url(fund.id, "tsv")), tsv)

        // A genuinely absent pair is still reported as "not written" for the fallback.
        let wrote = try await disk.updateConfig(fundId: "cfg-absent", config: fund.config)
        XCTAssertFalse(wrote)
    }

    func testUpdateFundStatusWithMissingJSONThrowsWhenTSVExists() async throws {
        let fund = makeFund("sts", "abc")
        try await disk.writeFund(fund)
        try FileManager.default.removeItem(at: url(fund.id, "json"))

        do {
            _ = try await disk.updateFundStatus(fundId: fund.id, expected: .active, to: .closed)
            XCTFail("a pair with a TSV but no config must not report .missing")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, 7)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(fund.id, "json").path(percentEncoded: false)))

        let absent = try await disk.updateFundStatus(fundId: "sts-absent", expected: .active, to: .closed)
        XCTAssertEqual(absent, .missing)
    }

    // MARK: - Startup and reload agree

    func testStartupAndReloadDiscoverTheSameFunds() async throws {
        let complete = makeFund("mix", "pair")
        let jsonOnly = makeFund("mix", "jsononly")
        let tsvOnly = makeFund("mix", "tsvonly")
        try await disk.writeFund(complete)
        _ = try await writeJSONOnlyFund(jsonOnly)
        try await disk.writeFund(tsvOnly)
        try FileManager.default.removeItem(at: url(tsvOnly.id, "json"))

        let directory = try await disk.readFundDirectory()
        XCTAssertEqual(directory.funds.map(\.id), [complete.id])
        XCTAssertEqual(directory.pending.map(\.id), [jsonOnly.id])
        let readable = try await disk.readAllFunds()
        XCTAssertEqual(readable.map(\.id), [complete.id])

        let started = FundDataStore(store: disk)
        await started.loadIfNeeded()
        let startupIds = Set(started.funds.map(\.id))
        let startupPending = started.pendingFundIds
        XCTAssertEqual(startupIds, [complete.id])
        XCTAssertEqual(startupPending, [jsonOnly.id, tsvOnly.id])

        await started.reload()
        XCTAssertEqual(Set(started.funds.map(\.id)), startupIds)
        XCTAssertEqual(started.pendingFundIds, startupPending)

        let reloadedOnly = FundDataStore(store: disk)
        await reloadedOnly.reload()
        XCTAssertEqual(Set(reloadedOnly.funds.map(\.id)), startupIds)
        XCTAssertEqual(reloadedOnly.pendingFundIds, startupPending)
        XCTAssertEqual(reloadedOnly.fund(byId: complete.id)?.entries.count, 3)
    }

    func testFailedListingKeepsLastGoodPortfolioUntilRecovery() async throws {
        let fund = makeFund("offline", "btc")
        try await disk.writeFund(fund)
        let store = FundDataStore(store: disk)
        await store.reload()
        let revision = store.revision
        let moved = dir.appendingPathExtension("unavailable")
        try FileManager.default.moveItem(at: dir, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }

        await store.reload()

        XCTAssertNotNil(store.readError)
        XCTAssertEqual(store.revision, revision)
        XCTAssertEqual(store.summary(byId: fund.id)?.currentValue, 1200)
        XCTAssertEqual(store.loadingPhase, .ready)
        try FileManager.default.moveItem(at: moved, to: dir)
        await store.reload()
        XCTAssertNil(store.readError, "A successful no-change scan should clear the error")
        XCTAssertEqual(store.revision, revision)
        XCTAssertEqual(store.fund(byId: fund.id)?.entries.count, 3)
    }

    func testReloadHoldsBackAFundWhoseTSVBecameUnreadable() async throws {
        let fund = makeFund("evict", "btc")
        try await disk.writeFund(fund)
        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()
        XCTAssertNotNil(store.fund(byId: fund.id))

        try FileManager.default.removeItem(at: url(fund.id, "tsv"))
        await store.reload()
        XCTAssertNil(store.fund(byId: fund.id))
        XCTAssertNil(store.summary(byId: fund.id))
        XCTAssertEqual(store.pendingFundIds, [fund.id])
    }

    func testDeletingAPlatformDropsItsPendingFunds() async throws {
        let fund = makeFund("doomed", "btc")
        _ = try await writeJSONOnlyFund(fund)
        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()
        XCTAssertEqual(store.pendingFundIds, [fund.id])

        await store.deletePlatform(named: "doomed")
        XCTAssertTrue(store.pendingFundIds.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(fund.id, "json").path(percentEncoded: false)))
    }

    // MARK: - Targeted reload pending TSV transitions

    func testTargetedReloadTransitionsBetweenPendingAndReadableWithoutClearingHistory() async throws {
        let pending = makeFund("targeted", "btc")
        let healthy = makeFund("targeted", "eth")
        let tsv = try await writeJSONOnlyFund(pending)
        try await disk.writeFund(healthy)

        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()
        XCTAssertNil(store.fund(byId: pending.id))
        XCTAssertEqual(store.pendingFundIds, [pending.id])
        XCTAssertNotNil(store.fund(byId: healthy.id))

        // Pending TSV arrives -> targeted reload promotes it into `funds`.
        try tsv.write(to: url(pending.id, "tsv"))
        await store.reload(fundIds: [pending.id])

        let promoted = try XCTUnwrap(store.fund(byId: pending.id))
        XCTAssertEqual(promoted.entries.count, 3)
        XCTAssertNotNil(store.summary(byId: pending.id))
        XCTAssertTrue(store.pendingFundIds.isEmpty)

        // TSV becomes corrupted -> targeted reload moves it back to pending (never empty).
        try undecodableTSV.write(to: url(pending.id, "tsv"))
        await store.reload(fundIds: [pending.id])

        XCTAssertNil(store.fund(byId: pending.id))
        XCTAssertNil(store.summary(byId: pending.id))
        XCTAssertEqual(store.pendingFundIds, [pending.id])
        XCTAssertEqual(store.unreadableFundIds, [pending.id])
        XCTAssertNotNil(store.fund(byId: healthy.id))
    }

    func testTargetedReloadTracksUnavailableConfigAndRecoversWhenJSONArrives() async throws {
        let fund = makeFund("cfgonly", "sol")
        try await disk.writeFund(fund)
        let jsonData = try Data(contentsOf: url(fund.id, "json"))
        let store = FundDataStore(store: disk)
        await store.loadIfNeeded()
        XCTAssertNotNil(store.fund(byId: fund.id))

        // Remove JSON while leaving TSV on disk -> unavailableConfig.
        try FileManager.default.removeItem(at: url(fund.id, "json"))
        await store.reload(fundIds: [fund.id])
        XCTAssertNil(store.fund(byId: fund.id))
        XCTAssertEqual(store.pendingFundIds, [fund.id])

        // Restore JSON -> targeted reload recovers the fund cleanly.
        try jsonData.write(to: url(fund.id, "json"))
        await store.reload(fundIds: [fund.id])
        XCTAssertEqual(store.fund(byId: fund.id)?.entries.count, 3)
        XCTAssertTrue(store.pendingFundIds.isEmpty)
    }
}

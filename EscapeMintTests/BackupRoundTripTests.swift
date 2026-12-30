import XCTest
@testable import EscapeMint

/// Tests for the backup JSON export→import round-trip (#39).
///
/// `exportToBackupJSON` serializes entries via a hand-built dictionary that conditionally
/// omits fields, so a silent field drop is otherwise undetectable. These tests export
/// known funds, re-import them, and assert field-by-field equality including notes and
/// every optional numeric field.
///
/// Runs against an isolated `FundStore(fundsDirectory:)` in a temp directory, so the
/// export/import (which touches EVERY fund in the directory) never reaches real data.
/// A unique non-test platform per run is still used because import skips test/demo platforms.
final class BackupRoundTripTests: XCTestCase {

    private var store: FundStore!
    private var platform: String!

    override func setUp() {
        super.setUp()
        store = makeIsolatedFundStore()
        // Non-test platform (importFromBackupJSON skips test/demo platforms), unique per run.
        platform = "bkrt\(UUID().uuidString.prefix(8).lowercased())"
    }

    /// A fund with notes and EVERY optional numeric field populated must round-trip with
    /// no field dropped or altered.
    func testFullEntryRoundTripsAllFields() async throws {
        let fundId = "\(platform!)-btc"
        addTeardownBlock { [store, fundId] in
            try? await store?.deleteFund(id: fundId)
        }

        var config = FundConfig(
            fund_type: .crypto, status: .active, category: .sov,
            target_apy: 0.15, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.30, min_profit_usd: 100,
            cash_apy: 0.05, manage_cash: true,
            accumulate: true, dividend_reinvest: true, interest_reinvest: true
        )
        config.dollar_decimals = 4

        let original = FundEntry(
            date: "2025-01-15", value: 1500.50, cash: 3000.25, action: .BUY,
            amount: 500.10, shares: 10.5, price: 142.86, dividend: 25.50,
            expense: 5.0, cash_interest: 1.25, fund_size: 5000.0,
            margin_available: 1000.0, margin_borrowed: 200.0, margin_expense: 3.5,
            notes: "round-trip with\ttab and special chars café",
            contracts: 2.0, entry_price: 100.0, liquidation_price: 50.0,
            unrealized_pnl: 123.45, margin_locked: 500.0, fee: 1.5, margin: 750.0
        )
        let fund = FundData(platform: platform, ticker: "btc", config: config, entries: [original])

        try await store.writeFund(fund)

        // Export → delete from store → re-import → read back.
        let backupURL = try await store.exportToBackupJSON()
        try await store.deleteFund(id: fundId)
        let afterDelete = await store.readFundById(fundId)
        XCTAssertNil(afterDelete, "Fund should be gone before re-import")

        let imported = try await store.importFromBackupJSON(backupURL)
        XCTAssertEqual(imported, 1, "Exactly one fund should re-import")

        let maybeReloaded = await store.readFundById(fundId)
        let reloaded = try XCTUnwrap(maybeReloaded)
        XCTAssertEqual(reloaded.entries.count, 1)
        let e = reloaded.entries[0]

        XCTAssertEqual(e.date, original.date)
        XCTAssertEqual(e.value, original.value, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.cash), 3000.25, accuracy: 0.01)
        XCTAssertEqual(e.action, .BUY)
        XCTAssertEqual(try XCTUnwrap(e.amount), 500.10, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.shares), 10.5, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(e.price), 142.86, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(e.dividend), 25.50, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.expense), 5.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.cash_interest), 1.25, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.fund_size), 5000.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.margin_available), 1000.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.margin_borrowed), 200.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.margin_expense), 3.5, accuracy: 0.01)
        XCTAssertEqual(e.notes, original.notes, "notes (incl. tab + unicode) must survive")
        XCTAssertEqual(try XCTUnwrap(e.contracts), 2.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(e.entry_price), 100.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(e.liquidation_price), 50.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(e.unrealized_pnl), 123.45, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.margin_locked), 500.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.fee), 1.5, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.margin), 750.0, accuracy: 0.01)

        // Config fields must also survive.
        XCTAssertEqual(reloaded.config.fund_type, .crypto)
        XCTAssertEqual(reloaded.config.category, .sov)
        XCTAssertEqual(reloaded.config.target_apy, 0.15)
        XCTAssertEqual(reloaded.config.dollar_decimals, 4)
        XCTAssertEqual(reloaded.config.accumulate, true)
        XCTAssertEqual(reloaded.platform, platform)
        XCTAssertEqual(reloaded.ticker, "btc")
    }

    /// A minimal entry (only date + value) must round-trip with all optionals staying nil
    /// — not silently coerced to 0. This catches the inverse failure mode of field drops.
    func testMinimalEntryKeepsOptionalsNil() async throws {
        let fundId = "\(platform!)-eth"
        addTeardownBlock { [store, fundId] in
            try? await store?.deleteFund(id: fundId)
        }

        let config = FundConfig(fund_type: .crypto, status: .active)
        let fund = FundData(
            platform: platform, ticker: "eth", config: config,
            entries: [FundEntry(date: "2025-06-01", value: 42.0)]
        )
        try await store.writeFund(fund)

        let backupURL = try await store.exportToBackupJSON()
        try await store.deleteFund(id: fundId)
        _ = try await store.importFromBackupJSON(backupURL)

        let maybeReloaded = await store.readFundById(fundId)
        let reloaded = try XCTUnwrap(maybeReloaded)
        let e = try XCTUnwrap(reloaded.entries.first)
        XCTAssertEqual(e.date, "2025-06-01")
        XCTAssertEqual(e.value, 42.0, accuracy: 0.01)
        XCTAssertNil(e.cash)
        XCTAssertNil(e.action)
        XCTAssertNil(e.amount)
        XCTAssertNil(e.shares)
        XCTAssertNil(e.dividend)
        XCTAssertNil(e.notes)
        XCTAssertNil(e.margin)
    }

    /// Replace All must preflight semantic usability before touching existing funds.
    /// This forces the former "syntactically valid but every record skipped" failure
    /// mode with an unsafe ID and proves the original pair remains readable.
    func testReplaceBackupRejectsUnusableOrDamagedFundsWithoutDeletingExistingFund() async throws {
        let fund = FundData(
            platform: platform,
            ticker: "preserve",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 321)]
        )
        let fundId = fund.id
        try await store.writeFund(fund)
        addTeardownBlock { [store, fundId] in
            try? await store?.deleteFund(id: fundId)
        }

        let invalidBackup = FileManager.default.temporaryDirectory
            .appending(path: "invalid-replace-\(UUID().uuidString).json", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: invalidBackup) }
        let json = #"{"version":"1.0.0","funds":[{"id":"../escape","platform":"real","ticker":"btc","config":{},"entries":[]}]}"#
        try Data(json.utf8).write(to: invalidBackup)

        do {
            _ = try await store.replaceAllFundsFromBackupJSON(invalidBackup)
            XCTFail("A replacement with no usable funds must fail before deletion")
        } catch {
            // expected
        }
        let missingDate = #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"","value":100}]}]}"#
        try Data(missingDate.utf8).write(to: invalidBackup)
        do {
            _ = try await store.replaceAllFundsFromBackupJSON(invalidBackup)
            XCTFail("An invalid history must fail before replacement")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("unreadable transaction history"))
        }
        let crlfDate = #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"2025-01-01\r\n2025-01-02","value":100}]}]}"#
        try Data(crlfDate.utf8).write(to: invalidBackup)
        do {
            _ = try await store.replaceAllFundsFromBackupJSON(invalidBackup)
            XCTFail("A CRLF-containing date must fail before replacement")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("unreadable transaction history"))
        }
        let retainedFund = await store.readFundById(fundId)
        let retained = try XCTUnwrap(retainedFund)
        XCTAssertEqual(retained.entries.last?.value, 321)
    }

    /// Multiple entries across multiple actions must all survive in order.
    func testMultiEntryOrderAndActionsRoundTrip() async throws {
        let fundId = "\(platform!)-tqqq"
        addTeardownBlock { [store, fundId] in
            try? await store?.deleteFund(id: fundId)
        }

        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, shares: 10),
            FundEntry(date: "2025-01-08", value: 1100, action: .HOLD, dividend: 5.0),
            FundEntry(date: "2025-01-15", value: 900, action: .SELL, amount: 200, shares: 2),
            FundEntry(date: "2025-01-22", value: 950, action: .BUY, amount: 100, shares: 1),
        ]
        let fund = FundData(
            platform: platform, ticker: "tqqq",
            config: FundConfig(fund_type: .stock, status: .active), entries: entries
        )
        try await store.writeFund(fund)

        let backupURL = try await store.exportToBackupJSON()
        try await store.deleteFund(id: fundId)
        _ = try await store.importFromBackupJSON(backupURL)

        let maybeReloaded = await store.readFundById(fundId)
        let reloaded = try XCTUnwrap(maybeReloaded)
        let sorted = reloaded.entries.sorted { $0.date < $1.date }
        XCTAssertEqual(sorted.count, 4)
        XCTAssertEqual(sorted.map(\.action), [.BUY, .HOLD, .SELL, .BUY])
        XCTAssertEqual(sorted[0].amount, 500)
        XCTAssertEqual(try XCTUnwrap(sorted[1].dividend), 5.0, accuracy: 0.01)
        XCTAssertEqual(sorted[2].action, .SELL)
        XCTAssertEqual(sorted[2].amount, 200)
    }

    /// Preflight stages the validated payload once; both Merge and Replace All must
    /// commit from `PreparedBackupImport` without re-reading the original backup URL.
    func testPreparedBackupMergeAndReplaceCommitWithoutReReadingSourceFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-prepared-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.12)
        var backupFunds: [BackupFund] = []
        backupFunds.reserveCapacity(5)
        for idx in 1...5 {
            let ticker = "fund\(idx)"
            let fundId = "\(platform!)-\(ticker)"
            let initialValue = Double(idx * 100)
            let updatedValue = Double(idx * 110)
            let entries: [FundEntry] = [
                FundEntry(date: "2025-01-01", value: initialValue, action: .BUY, amount: initialValue),
                FundEntry(date: "2025-01-08", value: updatedValue, action: .HOLD),
            ]
            backupFunds.append(
                BackupFund(
                    id: fundId,
                    platform: platform,
                    ticker: ticker,
                    config: config,
                    entries: entries
                )
            )
        }
        let backupURL = dir.appending(path: "backup.json", directoryHint: .notDirectory)
        let document = BackupDocument(funds: backupFunds, backupDate: "2025-01-08T00:00:00Z")
        try JSONEncoder.pretty.encode(document).write(to: backupURL)

        let prepared = try await store.prepareBackupImport(from: backupURL)
        XCTAssertEqual(prepared.sourceURL, backupURL)
        XCTAssertEqual(prepared.fundCount, 5)

        // Remove the source file before commit to prove neither Merge nor Replace All re-reads it.
        try FileManager.default.removeItem(at: backupURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path(percentEncoded: false)))

        let mergedCount = try await store.importPreparedBackup(prepared)
        XCTAssertEqual(mergedCount, 5)
        let mergedFund3 = await store.readFundById("\(platform!)-fund3")
        XCTAssertEqual(mergedFund3?.entries.last?.value, 330)

        // Seed an extra fund, then Replace All from the same prepared payload without the source file.
        try await store.writeFund(FundData(
            platform: platform,
            ticker: "obsolete",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 999)]
        ))
        let replacedCount = try await store.replaceAllFunds(from: prepared)
        XCTAssertEqual(replacedCount, 5)
        let obsoleteFund = await store.readFundById("\(platform!)-obsolete")
        XCTAssertNil(obsoleteFund)
        let replacedFund5 = await store.readFundById("\(platform!)-fund5")
        XCTAssertEqual(replacedFund5?.entries.last?.value, 550)
    }

    /// Direct in-memory entry validation in `stageBackupFunds` must match `readableTSV`
    /// rejection rules and preserve exact error codes and messages.
    func testInMemoryBackupValidationRejectsInvalidDatesAndValues() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-validate-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let invalidPayloads: [(name: String, json: String)] = [
            ("empty-date", #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"","value":100}]}]}"#),
            ("whitespace-date", #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"   ","value":100}]}]}"#),
            ("tab-in-date", #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"2025-01-01\textra","value":100}]}]}"#),
            ("newline-in-date", #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"2025-01-01\n2025-01-02","value":100}]}]}"#),
            ("cr-in-date", #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"2025-01-01\r2025-01-02","value":100}]}]}"#),
            ("crlf-in-date", #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"2025-01-01\r\n2025-01-02","value":100}]}]}"#),
            ("overflow-value", #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"2025-01-01","value":1e307}]}]}"#),
            ("formula-overflow-value", #"{"funds":[{"id":"real-btc","platform":"real","ticker":"btc","config":{},"entries":[{"date":"2025-01-01","value":1e301,"formulas":{"value":"1e301"}}]}]}"#),
        ]

        for sample in invalidPayloads {
            let url = dir.appending(path: "\(sample.name).json", directoryHint: .notDirectory)
            try Data(sample.json.utf8).write(to: url)
            do {
                _ = try await store.prepareBackupImport(from: url)
                XCTFail("Expected \(sample.name) to be rejected during staging")
            } catch let error as NSError {
                XCTAssertEqual(error.domain, "FundStore", sample.name)
                XCTAssertEqual(error.code, 8, sample.name)
                XCTAssertEqual(
                    error.localizedDescription,
                    "Backup contains an unreadable transaction history for real-btc.",
                    sample.name
                )
            }
        }

        // Unsafe IDs and test/demo platforms are filtered out; committing an empty prepared payload fails with code 8.
        let filteredURL = dir.appending(path: "filtered.json", directoryHint: .notDirectory)
        let filteredJSON = #"{"funds":[{"id":"../escape","platform":"real","ticker":"btc","config":{},"entries":[]},{"id":"coinbasetest-btc","platform":"coinbasetest","ticker":"btc","config":{},"entries":[]},{"id":"demo-eth","platform":"demoacct","ticker":"eth","config":{},"entries":[]}]}"#
        try Data(filteredJSON.utf8).write(to: filteredURL)
        let emptyPrepared = try await store.prepareBackupImport(from: filteredURL)
        XCTAssertEqual(emptyPrepared.fundCount, 0)

        for action in ["merge", "replace"] {
            do {
                if action == "merge" {
                    _ = try await store.importPreparedBackup(emptyPrepared)
                } else {
                    _ = try await store.replaceAllFunds(from: emptyPrepared)
                }
                XCTFail("Empty prepared backup must throw on \(action)")
            } catch let error as NSError {
                XCTAssertEqual(error.domain, "FundStore", action)
                XCTAssertEqual(error.code, 8, action)
                XCTAssertEqual(error.localizedDescription, "Backup contains no usable funds", action)
            }
        }
    }

    /// Merge commit writes directly to live files without leaving `.stage` files in `fundsDirectory`
    /// and rolls back the live config if the TSV write fails.
    func testMergeBackupSkipsStageFilesAndRollsBackLiveFilesOnSecondWriteFailure() async throws {
        let fundsDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-merge-rollback-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fundsDir) }

        let isolated = FundStore(fundsDirectory: fundsDir)
        let existing = FundData(
            platform: platform,
            ticker: "stable",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.10),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        )
        try await isolated.writeFund(existing)

        let updated = BackupFund(
            id: existing.id,
            platform: platform,
            ticker: "stable",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.25),
            entries: [FundEntry(date: "2025-01-02", value: 250)]
        )
        let backupURL = fundsDir.deletingLastPathComponent()
            .appending(path: "merge-check-\(UUID().uuidString).json", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: backupURL) }
        try JSONEncoder.pretty.encode(BackupDocument(funds: [updated], backupDate: "2025-01-02T00:00:00Z"))
            .write(to: backupURL)

        let prepared = try await isolated.prepareBackupImport(from: backupURL)
        let merged = try await isolated.importPreparedBackup(prepared)
        XCTAssertEqual(merged, 1)

        let contents = try FileManager.default.contentsOfDirectory(atPath: fundsDir.path(percentEncoded: false))
        XCTAssertTrue(contents.filter { $0.hasSuffix(".stage") }.isEmpty, "Merge must not create .stage files")
        XCTAssertEqual(Set(contents), Set(["\(existing.id).json", "\(existing.id).tsv"]))
        let reloaded = await isolated.readFundById(existing.id)
        XCTAssertEqual(reloaded?.config.target_apy, 0.25)
        XCTAssertEqual(reloaded?.entries.first?.value, 250)

        // Force the second write (TSV) to fail after the first write (config) succeeds,
        // verifying that `replaceValidatedFundPair` rolls back the live config bytes.
        final class HideBlockedTSVFileManager: FileManager, @unchecked Sendable {
            let blockedSuffix: String
            init(blockedSuffix: String) {
                self.blockedSuffix = blockedSuffix
                super.init()
            }
            override func fileExists(atPath path: String) -> Bool {
                if path.hasSuffix(blockedSuffix) { return false }
                return super.fileExists(atPath: path)
            }
        }

        let rollbackDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-merge-rb2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rollbackDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rollbackDir) }

        let seedStore = FundStore(fundsDirectory: rollbackDir)
        try await seedStore.writeFund(existing)
        let configURL = rollbackDir.appending(path: "\(existing.id).json", directoryHint: .notDirectory)
        let tsvURL = rollbackDir.appending(path: "\(existing.id).tsv", directoryHint: .notDirectory)
        let originalConfigBytes = try Data(contentsOf: configURL)
        // Replace TSV with a directory while hiding it from `fileExists` so prior-bytes capture
        // succeeds, configData.write succeeds, and tsvData.write fails -> triggering config rollback.
        try FileManager.default.removeItem(at: tsvURL)
        try FileManager.default.createDirectory(at: tsvURL, withIntermediateDirectories: true)

        let rollbackStore = FundStore(
            fundsDirectory: rollbackDir,
            fileManager: HideBlockedTSVFileManager(blockedSuffix: "\(existing.id).tsv")
        )
        do {
            _ = try await rollbackStore.importPreparedBackup(prepared)
            XCTFail("Expected merge to fail when TSV target is blocked by a directory")
        } catch {
            // expected
        }
        XCTAssertEqual(try Data(contentsOf: configURL), originalConfigBytes, "Failed TSV write must roll back live config")
    }

    /// Multi-fund benchmark & regression test for single-pass preflight + commit.
    func testPreparedBackupPreflightAndCommitBenchmarkRegression() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fundCount = 40
        let entriesPerFund = 25
        let config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.12)
        var backupFunds: [BackupFund] = []
        backupFunds.reserveCapacity(fundCount)
        for fundIdx in 0..<fundCount {
            var entries: [FundEntry] = []
            entries.reserveCapacity(entriesPerFund)
            let baseValue = Double((fundIdx + 1) * 100)
            for entryIdx in 0..<entriesPerFund {
                let month = (entryIdx / 28) + 1
                let day = (entryIdx % 28) + 1
                let date = String(format: "2025-%02d-%02d", month, day)
                let value = baseValue + Double(entryIdx * 10)
                let action: FundAction = entryIdx == 0 ? .BUY : .HOLD
                let amount: Double? = entryIdx == 0 ? baseValue : nil
                entries.append(FundEntry(date: date, value: value, action: action, amount: amount))
            }
            backupFunds.append(BackupFund(
                id: "\(platform!)-bench\(fundIdx)",
                platform: platform,
                ticker: "bench\(fundIdx)",
                config: config,
                entries: entries
            ))
        }

        let backupURL = dir.appending(path: "bench-backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(BackupDocument(funds: backupFunds, backupDate: "2025-02-01T00:00:00Z"))
            .write(to: backupURL)

        let fundsDir = dir.appending(path: "funds", directoryHint: .isDirectory)
        let benchStore = FundStore(fundsDirectory: fundsDir)

        let clock = ContinuousClock()
        let start = clock.now
        let prepared = try await benchStore.prepareBackupImport(from: backupURL)
        // Deleting the source URL guarantees commit never re-parses or re-reads the backup JSON.
        try FileManager.default.removeItem(at: backupURL)
        let merged = try await benchStore.importPreparedBackup(prepared)
        let replaced = try await benchStore.replaceAllFunds(from: prepared)
        let elapsed = start.duration(to: clock.now)

        XCTAssertEqual(prepared.fundCount, fundCount)
        XCTAssertEqual(merged, fundCount)
        XCTAssertEqual(replaced, fundCount)

        let diskFiles = try FileManager.default.contentsOfDirectory(atPath: fundsDir.path(percentEncoded: false))
        XCTAssertEqual(diskFiles.count, fundCount * 2, "Only 2 files per fund (.json + .tsv) should exist on disk")
        XCTAssertTrue(diskFiles.filter { $0.hasSuffix(".stage") }.isEmpty)
        XCTAssertLessThan(elapsed, .seconds(10), "40-fund preflight + merge + replace took too long: \(elapsed)")
    }

    /// Replace All on an iCloud store writes `.synced-funds` from staged bytes and records
    /// live `localFunds` metadata in `sync-manifest` so subsequent migration hits the fast path.
    func testReplaceAllRecordsLiveLocalMetadataForICloudSyncFastPath() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-icloud-replace-\(UUID().uuidString)", directoryHint: .isDirectory)
        let cloud = dir.appending(path: "Cloud/funds", directoryHint: .isDirectory)
        let localDocuments = dir.appending(path: "Local", directoryHint: .isDirectory)
        let local = localDocuments.appending(path: "funds", directoryHint: .isDirectory)
        let synced = localDocuments.appending(path: ".synced-funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.12)
        let backupFunds = [
            BackupFund(
                id: "\(platform!)-sync1",
                platform: platform,
                ticker: "sync1",
                config: config,
                entries: [FundEntry(date: "2025-01-01", value: 100, action: .BUY, amount: 100)]
            ),
            BackupFund(
                id: "\(platform!)-sync2",
                platform: platform,
                ticker: "sync2",
                config: config,
                entries: [FundEntry(date: "2025-01-02", value: 250, action: .BUY, amount: 250)]
            )
        ]
        let backupURL = dir.appending(path: "icloud-backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(BackupDocument(funds: backupFunds, backupDate: "2025-02-01T00:00:00Z"))
            .write(to: backupURL)

        let fm = BackupICloudDocumentsFileManager(localDocuments: localDocuments)
        let iCloudStore = FundStore(fundsDirectory: cloud, isICloud: true, fileManager: fm)
        let prepared = try await iCloudStore.prepareBackupImport(from: backupURL)
        try FileManager.default.removeItem(at: backupURL)

        let replaced = try await iCloudStore.replaceAllFunds(from: prepared)
        XCTAssertEqual(replaced, 2)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: synced.appending(path: "sync-manifest", directoryHint: .notDirectory).path(percentEncoded: false)
        ))

        try await iCloudStore.migrateToICloudIfNeeded()
        let stats = await iCloudStore.lastMigrationStats
        XCTAssertEqual(stats.fastPathSkippedFunds, 2, "Replace All must record live local metadata so next migration skips unchanged funds")
        XCTAssertEqual(stats.contentByteReads, 0)
        XCTAssertEqual(stats.configJSONDecodes, 0)
    }
}

private final class BackupICloudDocumentsFileManager: FileManager, @unchecked Sendable {
    private let localDocuments: URL

    init(localDocuments: URL) {
        self.localDocuments = localDocuments
        super.init()
    }

    override func urls(
        for directory: FileManager.SearchPathDirectory,
        in domainMask: FileManager.SearchPathDomainMask
    ) -> [URL] {
        directory == .documentDirectory ? [localDocuments] : super.urls(for: directory, in: domainMask)
    }
}

extension BackupRoundTripTests {
    func testFormulaBackupRestoresExpressionAndNumericTotal() async throws {
        var entry = FundEntry(date: "2026-01-05", value: 1000, dividend: 4.71, notes: "Two dividends")
        entry.formulas = ["dividend": "=1.26+3.45"]
        let fund = FundData(platform: platform, ticker: "spy", config: FundConfig(fund_type: .stock), entries: [entry])
        try await store.writeFund(fund)
        let backup = try await store.exportToBackupJSON()
        try await store.deleteFund(id: fund.id)
        _ = try await store.importFromBackupJSON(backup)
        let restored = await store.readFundById(fund.id)
        XCTAssertEqual(restored?.entries, [entry])
    }

    func testMixedBackupJSONRecordsSkippedItemsForMergeAndReplaceWhileKeepingMalformedHistoryFailClosed() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-mixed-json-\(UUID().uuidString)", directoryHint: .isDirectory)
        let liveDir = root.appending(path: "funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let isolated = FundStore(fundsDirectory: liveDir)
        try await isolated.writeFund(FundData(
            platform: "broker",
            ticker: "btc",
            config: FundConfig(fund_type: .crypto, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        ))
        try await isolated.writeFund(FundData(
            platform: "broker",
            ticker: "keep",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 200)]
        ))

        let mixedURL = root.appending(path: "mixed.json", directoryHint: .notDirectory)
        let mixedJSON = """
        {"funds":[
            {"id":"broker-btc","platform":"broker","ticker":"btc","config":{},"entries":[{"date":"2025-02-01","value":500}]},
            {"id":"broker-btc","platform":"broker","ticker":"btc","config":{},"entries":[{"date":"2025-03-01","value":600}]},
            {"id":"../escape","platform":"broker","ticker":"eth","config":{},"entries":[]},
            {"id":"   ","platform":"broker","ticker":"sol","config":{},"entries":[]},
            {"id":"coinbasetest-eth","platform":"coinbasetest","ticker":"eth","config":{},"entries":[]},
            {"id":"blank-plat","platform":"   ","ticker":"xrp","config":{},"entries":[]},
            {"id":"broker-noticker","platform":"broker","ticker":"","config":{},"entries":[]}
        ]}
        """
        try Data(mixedJSON.utf8).write(to: mixedURL)

        let prepared = try await isolated.prepareBackupImport(from: mixedURL)
        XCTAssertEqual(prepared.sourceKind, .backupJSON)
        XCTAssertEqual(prepared.fundCount, 1)
        XCTAssertEqual(prepared.funds.map(\.id), ["broker-btc"])
        let skippedItems = prepared.skippedItems
        XCTAssertEqual(prepared.skippedCount, 6)
        XCTAssertEqual(
            skippedItems.map(\.id),
            ["broker-btc", "../escape", "(blank id)", "coinbasetest-eth", "blank-plat", "broker-noticker"]
        )
        guard skippedItems.count == 6 else { return }
        XCTAssertTrue(skippedItems[0].reason.localizedCaseInsensitiveContains("duplicate"))
        XCTAssertTrue(skippedItems[1].reason.localizedCaseInsensitiveContains("unsafe"))
        XCTAssertTrue(skippedItems[2].reason.localizedCaseInsensitiveContains("unsafe"))
        XCTAssertTrue(skippedItems[3].reason.localizedCaseInsensitiveContains("test"))
        XCTAssertTrue(skippedItems[4].reason.localizedCaseInsensitiveContains("platform"))
        XCTAssertTrue(skippedItems[5].reason.localizedCaseInsensitiveContains("ticker"))

        // Backup eligibility rejects whitespace-only IDs while retaining valid legacy names with spaces/Unicode.
        XCTAssertFalse(FundStore.isRestorableBackupFund(id: "   ", platform: "broker", ticker: "sol"))
        XCTAssertNotNil(FundStore.backupIneligibilityReason(id: "\t\n", platform: "broker", ticker: "sol"))
        for legacyID in ["name space", "Crédit-資産"] {
            XCTAssertTrue(FundStore.isSafeFundID(legacyID))
            XCTAssertTrue(FundStore.isRestorableBackupFund(id: legacyID, platform: "broker", ticker: "btc"))
            XCTAssertNil(FundStore.backupIneligibilityReason(id: legacyID, platform: "broker", ticker: "btc"))
        }

        // Merge updates broker-btc, preserves broker-keep, and reports all skipped items.
        let mergeResult = try await isolated.importPreparedBackupWithResult(prepared)
        XCTAssertEqual(mergeResult.importedCount, 1)
        XCTAssertTrue(mergeResult.hasPartialFailures)
        XCTAssertEqual(mergeResult.skippedFunds, prepared.skippedItems)
        let mergedBTC = await isolated.readFundById("broker-btc")
        XCTAssertEqual(mergedBTC?.entries.first?.value, 500)
        let preservedKeep = await isolated.readFundById("broker-keep")
        XCTAssertEqual(preservedKeep?.entries.first?.value, 200)

        // Replace All swaps live root to staged funds and still reports all skipped items.
        let replaceResult = try await isolated.replaceAllFundsWithResult(from: prepared)
        XCTAssertEqual(replaceResult.importedCount, 1)
        XCTAssertTrue(replaceResult.hasPartialFailures)
        XCTAssertEqual(replaceResult.skippedFunds, prepared.skippedItems)
        let replacedBTC = await isolated.readFundById("broker-btc")
        XCTAssertEqual(replacedBTC?.entries.first?.value, 500)
        let removedKeep = await isolated.readFundById("broker-keep")
        XCTAssertNil(removedKeep)

        // Direct URL helpers also surface skipped items for Merge and Replace All,
        // both on concrete FundStore and through existential FundStoreProtocol dispatch.
        let directMerge = try await isolated.importFromBackupJSONWithResult(mixedURL)
        XCTAssertEqual(directMerge.importedCount, 1)
        XCTAssertEqual(directMerge.skippedFunds, prepared.skippedItems)
        let directReplace = try await isolated.replaceAllFundsFromBackupJSONWithResult(mixedURL)
        XCTAssertEqual(directReplace.importedCount, 1)
        XCTAssertEqual(directReplace.skippedFunds, prepared.skippedItems)
        let protocolStore: any FundStoreProtocol = isolated
        let protocolMerge = try await protocolStore.importFromBackupJSONWithResult(mixedURL)
        XCTAssertEqual(protocolMerge.importedCount, 1)
        XCTAssertEqual(protocolMerge.skippedFunds, prepared.skippedItems)
        let protocolReplace = try await protocolStore.replaceAllFundsFromBackupJSONWithResult(mixedURL)
        XCTAssertEqual(protocolReplace.importedCount, 1)
        XCTAssertEqual(protocolReplace.skippedFunds, prepared.skippedItems)

        // Malformed transaction history remains fail-closed even when mixed with skipped/valid funds.
        let malformedURL = root.appending(path: "mixed-malformed.json", directoryHint: .notDirectory)
        let malformedJSON = """
        {"funds":[
            {"id":"coinbasetest-eth","platform":"coinbasetest","ticker":"eth","config":{},"entries":[]},
            {"id":"broker-bad-history","platform":"broker","ticker":"bad","config":{},"entries":[{"date":"2025-01-01\\tbad","value":100}]}
        ]}
        """
        try Data(malformedJSON.utf8).write(to: malformedURL)
        do {
            _ = try await isolated.prepareBackupImport(from: malformedURL)
            XCTFail("Expected malformed history in mixed JSON backup to fail closed")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, 8)
            XCTAssertEqual(
                error.localizedDescription,
                "Backup contains an unreadable transaction history for broker-bad-history."
            )
        }
    }
}

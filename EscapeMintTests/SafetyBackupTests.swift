import XCTest
@testable import EscapeMint

/// Issue #153: automatic safety backups must land under the injected local
/// `Backups` root (never beside the funds directory / iCloud container) and be
/// restorable via `importFromBackupJSON`.
@MainActor
final class SafetyBackupTests: XCTestCase {
    private var root: URL!
    private var fundsDir: URL!
    private var backupsDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appending(path: "EscapeMintSafetyBackupTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        fundsDir = root.appending(path: "icloud/Documents/funds", directoryHint: .isDirectory)
        backupsDir = root.appending(path: "local/Documents/Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func seed(_ store: FundStore, _ tickers: [String]) async throws {
        for t in tickers {
            try await store.writeFund(FundData(
                platform: "coinbase", ticker: t,
                config: FundConfig(fund_type: .stock, status: .active),
                entries: [FundEntry(date: "2024-01-01", value: 100)]
            ))
        }
    }

    func testExportToBackupJSONCreatesFileAndRoundTrips() async throws {
        let ids = ["coinbase-btc", "coinbase-eth"]
        let store = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        try await seed(store, ["btc", "eth"])

        let url = try await store.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))

        // Restore into a fresh store: every fund comes back.
        let freshFunds = root.appending(path: "fresh/funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: freshFunds, withIntermediateDirectories: true)
        let fresh = FundStore(fundsDirectory: freshFunds, backupsDirectory: backupsDir)
        let count = try await fresh.importFromBackupJSON(url)
        XCTAssertEqual(count, ids.count)
        for id in ids {
            XCTAssertTrue(FileManager.default.fileExists(atPath: freshFunds.appending(path: "\(id).json", directoryHint: .notDirectory).path(percentEncoded: false)), id)
            XCTAssertTrue(FileManager.default.fileExists(atPath: freshFunds.appending(path: "\(id).tsv", directoryHint: .notDirectory).path(percentEncoded: false)), id)
        }
    }

    func testBackupFundWritesUnderBackupsRootEvenInICloudMode() async throws {
        let store = FundStore(fundsDirectory: fundsDir, isICloud: true, backupsDirectory: backupsDir)
        try await seed(store, ["btc"])

        let dir = try await store.backupFund(id: "coinbase-btc")
        XCTAssertEqual(dir.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false),
                       backupsDir.standardizedFileURL.path(percentEncoded: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "coinbase-btc.tsv", directoryHint: .notDirectory).path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "coinbase-btc.json", directoryHint: .notDirectory).path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: fundsDir.deletingLastPathComponent().appending(path: "backups", directoryHint: .isDirectory).path(percentEncoded: false)))
    }

    func testIncompletePairsBlockExportAndClearWithoutLosingReadableFunds() async throws {
        let store = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let facade = FundDataStore(store: store)
        let fm = FileManager.default
        func bytes() throws -> [String: Data] {
            let files = try fm.contentsOfDirectory(at: fundsDir, includingPropertiesForKeys: nil)
            return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        }
        try await seed(store, ["btc", "eth"])
        let intact = try bytes()
        let cases: [(name: String, damage: () throws -> Void)] = [
            ("missing history", { try fm.removeItem(at: self.fundsDir.appending(path: "coinbase-eth.tsv", directoryHint: .notDirectory)) }),
            ("missing config", { try fm.removeItem(at: self.fundsDir.appending(path: "coinbase-eth.json", directoryHint: .notDirectory)) }),
            ("empty history", { try Data().write(to: self.fundsDir.appending(path: "coinbase-eth.tsv", directoryHint: .notDirectory)) }),
            ("truncated row", { try Data("date\tvalue\n2025-03-01".utf8).write(to: self.fundsDir.appending(path: "coinbase-eth.tsv", directoryHint: .notDirectory)) }),
            ("invalid value", { try Data("date\tvalue\n2025-03-01\tbad".utf8).write(to: self.fundsDir.appending(path: "coinbase-eth.tsv", directoryHint: .notDirectory)) }),
            ("nonfinite value", { try Data("date\tvalue\n2025-03-01\tinf".utf8).write(to: self.fundsDir.appending(path: "coinbase-eth.tsv", directoryHint: .notDirectory)) }),
            ("damaged config", { try Data("bad".utf8).write(to: self.fundsDir.appending(path: "coinbase-eth.json", directoryHint: .notDirectory)) }),
            ("evicted pair", {
                for ext in ["json", "tsv"] {
                    try fm.moveItem(at: self.fundsDir.appending(path: "coinbase-eth.\(ext)", directoryHint: .notDirectory),
                                    to: self.fundsDir.appending(path: ".coinbase-eth.\(ext).icloud", directoryHint: .notDirectory))
                }
            })
        ]
        for (name, damage) in cases {
            try damage()
            let damaged = try bytes()
            do {
                _ = try await store.exportToBackupJSON()
                XCTFail("Export must not silently omit an incomplete pair (\(name))")
            } catch {}
            do {
                _ = try await facade.clearAllDataWithBackup()
                XCTFail("Clear must stop when the backup is incomplete (\(name))")
            } catch {}
            XCTAssertEqual(try bytes(), damaged, name)
            XCTAssertEqual(facade.pendingFundIds, ["coinbase-eth"], name)
            XCTAssertEqual(facade.funds.map(\.id), ["coinbase-btc"], name)
            for (file, data) in intact { try data.write(to: fundsDir.appending(path: file, directoryHint: .notDirectory)) }
        }
        XCTAssertFalse(fm.fileExists(atPath: backupsDir.path(percentEncoded: false)))
    }

    func testClearAllDataWithBackupReturnsURLUnderBackups() async throws {
        let ids = ["coinbase-btc", "coinbase-eth"]
        let store = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        try await seed(store, ["btc", "eth"])
        let dataStore = FundDataStore(store: store)

        let result = try await dataStore.clearAllDataWithBackup()
        XCTAssertEqual(result.count, ids.count)
        let url = try XCTUnwrap(result.backupURL)
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Backups")
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false),
                       backupsDir.standardizedFileURL.path(percentEncoded: false))

        let restored = try await store.importFromBackupJSON(url)
        XCTAssertEqual(restored, ids.count)
    }

    func testExportToBackupJSONRejectsEmptyAndTestOnlyPortfolios() async throws {
        let store = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)

        // Empty portfolio must fail with an actionable error.
        do {
            _ = try await store.exportToBackupJSON()
            XCTFail("Expected exportToBackupJSON to reject an empty portfolio")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, 8)
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("real fund"))
        }

        // Test-only portfolio must also fail so exported files never fail restore validation.
        try await store.writeFund(FundData(
            platform: "coinbasetest",
            ticker: "btc",
            config: FundConfig(fund_type: .crypto, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        ))
        do {
            _ = try await store.exportToBackupJSON()
            XCTFail("Expected exportToBackupJSON to reject a test-only portfolio")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, 8)
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("real fund"))
        }
    }

    func testExportToBackupJSONExcludesTestFundsAndPassesRestoreValidation() async throws {
        let store = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        try await seed(store, ["btc"])
        try await store.writeFund(FundData(
            platform: "coinbasetest",
            ticker: "eth",
            config: FundConfig(fund_type: .crypto, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 200)]
        ))

        let backupURL = try await store.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let prepared = try await store.prepareBackupImport(from: backupURL)
        XCTAssertEqual(prepared.fundCount, 1)
        XCTAssertEqual(prepared.funds.map(\.id), ["coinbase-btc"])

        let freshFunds = root.appending(path: "fresh-symmetric/funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: freshFunds, withIntermediateDirectories: true)
        let fresh = FundStore(fundsDirectory: freshFunds, backupsDirectory: backupsDir)
        let result = try await fresh.importPreparedBackupWithResult(prepared)
        XCTAssertEqual(result.importedCount, 1)
        XCTAssertFalse(result.hasPartialFailures)
        let restoredTest = await fresh.readFundById("coinbasetest-eth")
        XCTAssertNil(restoredTest)
    }
}

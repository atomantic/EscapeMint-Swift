import XCTest
import os
@testable import EscapeMint

/// Coverage for `FundStore.resolveDirectoryState` — the iCloud/local directory selection
/// that previously had zero test coverage (issue #47). A regression here silently strands
/// user data (e.g. resolving to the temp directory or an inaccessible iCloud container),
/// so each branch is asserted explicitly via the injectable seam: a temp `FileManager`
/// plus a fake `ubiquityURLProvider`.
final class StorageFallbackTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appending(path: "EscapeMintFallbackTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    /// Compare two file URLs ignoring a trailing slash.
    private func assertSamePath(_ a: URL, _ b: URL, _ message: String = "",
                                file: StaticString = #filePath, line: UInt = #line) {
        let rawA = a.path(percentEncoded: false)
        let rawB = b.path(percentEncoded: false)
        let pa = rawA.hasSuffix("/") ? String(rawA.dropLast()) : rawA
        let pb = rawB.hasSuffix("/") ? String(rawB.dropLast()) : rawB
        XCTAssertEqual(pa, pb, message, file: file, line: line)
    }

    // MARK: - iCloud available

    /// iCloud URL non-nil AND the container directory is creatable + listable →
    /// resolves to the iCloud `Documents/funds` directory with `isICloud == true`.
    func testICloudAvailableUsesICloudDirectory() {
        let iCloudRoot = tempDir.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: iCloudRoot, withIntermediateDirectories: true)

        let state = FundStore.resolveDirectoryState(
            fm: FileManager.default,
            skipICloud: false,
            ubiquityURLProvider: { iCloudRoot }
        )

        XCTAssertTrue(state.isICloud)
        assertSamePath(state.fundsDirectory, iCloudRoot.appending(path: "Documents/funds", directoryHint: .isDirectory))
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.fundsDirectory.path(percentEncoded: false)),
                      "iCloud funds directory should have been created")
    }

    // MARK: - iCloud container present but inaccessible

    /// iCloud URL non-nil but `contentsOfDirectory` fails (gotcha #4: non-nil ubiquity URL
    /// is NOT proof the container is usable) → falls back to LOCAL Documents, never temp,
    /// and `isICloud == false`. This is the branch that, if it regressed to temp, would
    /// silently strand user data.
    func testICloudInaccessibleFallsBackToLocalNotTemp() {
        let iCloudRoot = tempDir.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        let inaccessibleFunds = iCloudRoot.appending(path: "Documents/funds", directoryHint: .isDirectory)
        let fm = InaccessibleICloudFileManager(failingPath: inaccessibleFunds.path(percentEncoded: false),
                                               localDocuments: tempDir.appending(path: "Documents", directoryHint: .isDirectory))

        let state = FundStore.resolveDirectoryState(
            fm: fm,
            skipICloud: false,
            ubiquityURLProvider: { iCloudRoot }
        )

        XCTAssertFalse(state.isICloud, "should not report iCloud when container is inaccessible")
        assertSamePath(state.fundsDirectory,
                       tempDir.appending(path: "Documents/funds", directoryHint: .isDirectory),
                       "should fall back to local Documents/funds, NOT the bare temp directory")
        XCTAssertTrue(state.fundsDirectory.path(percentEncoded: false).contains("/Documents/funds"),
                      "fallback must resolve under Documents, not a bare temp/funds path")
    }

    // MARK: - iCloud URL nil

    /// iCloud URL is nil (e.g. signed out / not yet provisioned) → falls back to local
    /// Documents, `isICloud == false`.
    func testICloudURLNilFallsBackToLocal() {
        let fm = LocalDocumentsFileManager(localDocuments: tempDir.appending(path: "Documents", directoryHint: .isDirectory))

        let state = FundStore.resolveDirectoryState(
            fm: fm,
            skipICloud: false,
            ubiquityURLProvider: { nil }
        )

        XCTAssertFalse(state.isICloud)
        assertSamePath(state.fundsDirectory, tempDir.appending(path: "Documents/funds", directoryHint: .isDirectory))
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.fundsDirectory.path(percentEncoded: false)))
    }

    // MARK: - iCloud skipped

    /// `skipICloud == true` (e.g. simulator / -skipICloud launch arg) → never consults the
    /// ubiquity provider, resolves to local Documents.
    func testSkipICloudUsesLocalAndIgnoresProvider() {
        let fm = LocalDocumentsFileManager(localDocuments: tempDir.appending(path: "Documents", directoryHint: .isDirectory))
        var providerCalled = false

        let state = FundStore.resolveDirectoryState(
            fm: fm,
            skipICloud: true,
            ubiquityURLProvider: { providerCalled = true; return self.tempDir }
        )

        XCTAssertFalse(providerCalled, "skipICloud must short-circuit before touching iCloud")
        XCTAssertFalse(state.isICloud)
        assertSamePath(state.fundsDirectory, tempDir.appending(path: "Documents/funds", directoryHint: .isDirectory))
    }
}

// MARK: - Deferred resolution (issue #150)

extension StorageFallbackTests {
    /// `FundStore.init` must stay cheap: it runs on the main thread the first time a view
    /// touches the store. No ubiquity lookup, no directory creation, no listing, until
    /// `resolveStorageLocation()` runs on the actor — off the main thread.
    @MainActor
    func testInitTouchesNothingAndResolutionRunsOffMainThread() async {
        let iCloudRoot = tempDir.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        let localFunds = tempDir.appending(path: "Documents/funds", directoryHint: .isDirectory)
        let counts = DirectoryCallCounts()
        let fm = CountingFileManager(localDocuments: tempDir.appending(path: "Documents", directoryHint: .isDirectory), counts: counts)
        let probe = UbiquityProbe()

        let store = FundStore(fileManager: fm, skipICloud: false) {
            probe.lookup(returning: iCloudRoot)
        }

        XCTAssertEqual(probe.callCount, 0, "init must not call url(forUbiquityContainerIdentifier:)")
        XCTAssertEqual(counts.createDirectory, 0, "init must not create directories")
        XCTAssertEqual(counts.list, 0, "init must not list directories")
        XCTAssertFalse(store.isICloud, "unresolved store reports local storage")
        assertSamePath(store.fundsDirectory, localFunds)
        XCTAssertFalse(FileManager.default.fileExists(atPath: localFunds.path(percentEncoded: false)))

        await store.resolveStorageLocation()

        XCTAssertEqual(probe.callCount, 1)
        XCTAssertEqual(probe.mainThreadCallCount, 0, "the ubiquity lookup must not run on the main thread")
        XCTAssertTrue(store.isICloud)
        assertSamePath(store.fundsDirectory, iCloudRoot.appending(path: "Documents/funds", directoryHint: .isDirectory))

        await store.resolveStorageLocation()
        XCTAssertEqual(probe.callCount, 1, "resolution runs once")
    }

    /// A store that skips iCloud resolves to local Documents without consulting the provider.
    func testDeferredResolutionSkippingICloudNeverCallsProvider() async {
        let fm = LocalDocumentsFileManager(localDocuments: tempDir.appending(path: "Documents", directoryHint: .isDirectory))
        let probe = UbiquityProbe()
        let iCloudRoot = tempDir.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        let store = FundStore(fileManager: fm, skipICloud: true) { probe.lookup(returning: iCloudRoot) }

        await store.resolveStorageLocation()

        XCTAssertEqual(probe.callCount, 0)
        XCTAssertFalse(store.isICloud)
        assertSamePath(store.fundsDirectory, tempDir.appending(path: "Documents/funds", directoryHint: .isDirectory))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fundsDirectory.path(percentEncoded: false)))
    }

    /// Actor-isolated reads and writes resolve storage first, so nothing lands in the
    /// unresolved fallback when iCloud turns out to be available.
    func testWritesBeforeExplicitResolutionLandInResolvedDirectory() async throws {
        let iCloudRoot = tempDir.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        let fm = LocalDocumentsFileManager(localDocuments: tempDir.appending(path: "Documents", directoryHint: .isDirectory))
        let store = FundStore(fileManager: fm, skipICloud: false) { iCloudRoot }

        try await store.writeFund(recoveryFund("broker-asset", value: 42))

        let cloudFunds = iCloudRoot.appending(path: "Documents/funds", directoryHint: .isDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudFunds.appending(path: "broker-asset.tsv", directoryHint: .notDirectory).path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: tempDir.appending(path: "Documents/funds/broker-asset.tsv", directoryHint: .notDirectory).path(percentEncoded: false)))
    }

    /// When the ubiquity lookup stalls, the main actor keeps running: the loading screen
    /// shows the iCloud phase and the "taking longer" notice appears while it waits.
    @MainActor
    func testSlowUbiquityLookupDoesNotBlockMainActor() async throws {
        let iCloudRoot = tempDir.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        let fm = LocalDocumentsFileManager(localDocuments: tempDir.appending(path: "Documents", directoryHint: .isDirectory))
        let probe = UbiquityProbe()
        let release = DispatchSemaphore(value: 0)
        let store = FundStore(fileManager: fm, skipICloud: false) {
            // Stand-in for a multi-second iCloud lookup; bounded so a failure can't hang.
            probe.lookup(returning: iCloudRoot, blockingOn: release, upTo: .seconds(10))
        }
        let dataStore = FundDataStore(store: store, startupNoticeDelay: .milliseconds(50),
                                      downloadRetryInterval: .seconds(60))
        dataStore.addRecomputeObserver { _ in }

        let loading = Task { await dataStore.loadIfNeeded() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(dataStore.isStartupTakingLonger && probe.callCount == 1), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertTrue(dataStore.isStartupTakingLonger, "startup notice must appear while the lookup is pending")
        XCTAssertEqual(dataStore.loadingPhase, .checkingICloud)
        XCTAssertFalse(dataStore.isConfigLoaded)
        XCTAssertEqual(probe.callCount, 1)
        XCTAssertEqual(probe.returnCount, 0, "lookup should still be blocked")

        release.signal()
        await loading.value

        XCTAssertEqual(probe.returnCount, 1)
        XCTAssertEqual(probe.mainThreadCallCount, 0)
        XCTAssertTrue(dataStore.isLoaded)
        XCTAssertTrue(dataStore.startupUsesICloud)
        XCTAssertFalse(dataStore.isStartupTakingLonger)
    }
}

/// Records how a stand-in ubiquity provider is called. Thread-safe because the provider
/// runs on the storage actor while the test thread reads the counters.
private final class UbiquityProbe: Sendable {
    private struct State {
        var calls = 0
        var mainThreadCalls = 0
        var returns = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var callCount: Int { state.withLock { $0.calls } }
    var mainThreadCallCount: Int { state.withLock { $0.mainThreadCalls } }
    var returnCount: Int { state.withLock { $0.returns } }

    func lookup(returning url: URL?, blockingOn gate: DispatchSemaphore? = nil,
                upTo timeout: DispatchTimeInterval = .seconds(0)) -> URL? {
        let onMain = Thread.isMainThread
        state.withLock { state in
            state.calls += 1
            if onMain { state.mainThreadCalls += 1 }
        }
        if let gate { _ = gate.wait(timeout: .now() + timeout) }
        state.withLock { $0.returns += 1 }
        return url
    }
}

// MARK: - Test doubles

/// Directory-call tallies, kept outside the FileManager so the test can read them after
/// the FileManager has been handed to the store actor.
private final class DirectoryCallCounts: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (create: 0, list: 0))
    var createDirectory: Int { state.withLock { $0.create } }
    var list: Int { state.withLock { $0.list } }
    func recordCreate() { state.withLock { $0.create += 1 } }
    func recordList() { state.withLock { $0.list += 1 } }
}

/// Counts directory creation and listing so tests can prove the initializer does neither.
private final class CountingFileManager: LocalDocumentsFileManager {
    let counts: DirectoryCallCounts
    init(localDocuments: URL, counts: DirectoryCallCounts) {
        self.counts = counts
        super.init(localDocuments: localDocuments)
    }

    override func createDirectory(at url: URL,
                                  withIntermediateDirectories createIntermediates: Bool,
                                  attributes: [FileAttributeKey: Any]? = nil) throws {
        counts.recordCreate()
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    override func contentsOfDirectory(at url: URL,
                                      includingPropertiesForKeys keys: [URLResourceKey]?,
                                      options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
        counts.recordList()
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}

/// FileManager that redirects `.documentDirectory` lookups to a test-controlled location
/// so the local-fallback branch resolves under the temp dir instead of the real Documents.
private class LocalDocumentsFileManager: FileManager {
    let localDocuments: URL
    init(localDocuments: URL) {
        self.localDocuments = localDocuments
        super.init()
        try? FileManager.default.createDirectory(at: localDocuments, withIntermediateDirectories: true)
    }

    override func urls(for directory: FileManager.SearchPathDirectory,
                       in domainMask: FileManager.SearchPathDomainMask) -> [URL] {
        if directory == .documentDirectory {
            return [localDocuments]
        }
        return super.urls(for: directory, in: domainMask)
    }
}

/// FileManager that simulates an iCloud container whose directory creation "succeeds" but
/// whose `contentsOfDirectory` throws — the gotcha-#4 accessibility failure. Local
/// Documents lookups are redirected to a test location.
private final class InaccessibleICloudFileManager: LocalDocumentsFileManager {
    let failingPath: String
    init(failingPath: String, localDocuments: URL) {
        self.failingPath = failingPath
        super.init(localDocuments: localDocuments)
    }

    override func createDirectory(at url: URL,
                                  withIntermediateDirectories createIntermediates: Bool,
                                  attributes: [FileAttributeKey: Any]? = nil) throws {
        // Pretend the iCloud directory create succeeds (matches the real gotcha-#4
        // scenario where create appears fine but the dir isn't actually usable).
        if url.path(percentEncoded: false) == failingPath { return }
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    override func contentsOfDirectory(at url: URL,
                                      includingPropertiesForKeys keys: [URLResourceKey]?,
                                      options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
        if url.path(percentEncoded: false) == failingPath {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError,
                          userInfo: [NSLocalizedDescriptionKey: "simulated iCloud permission denied"])
        }
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}

// MARK: - Import and migration recovery

extension StorageFallbackTests {
    private func recoveryStore(failLocalInstall: Bool = false, failCloudRestore: Bool = false) throws
        -> (store: FundStore, cloud: URL, local: URL) {
        let cloud = tempDir.appending(path: "Cloud/funds", directoryHint: .isDirectory)
        let localDocuments = tempDir.appending(path: "Local", directoryHint: .isDirectory)
        let local = localDocuments.appending(path: "funds", directoryHint: .isDirectory)
        let fm = RecoveryFileManager(
            localDocuments: localDocuments,
            failedInstall: failLocalInstall ? local.path(percentEncoded: false) : nil,
            failedRestore: failCloudRestore ? cloud.path(percentEncoded: false) : nil
        )
        for directory in [cloud, local] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return (FundStore(fundsDirectory: cloud, isICloud: true, fileManager: fm), cloud, local)
    }

    private func recoveryFund(_ id: String, value: Double) -> FundData {
        FundData(platform: "broker", ticker: "asset", config: FundConfig(fund_id: id, fund_type: .stock),
                 entries: [FundEntry(date: "2025-01-01", value: value)])
    }

    private func recoveryBackup(_ funds: [FundData]) throws -> URL {
        let document = BackupDocument(funds: funds.map {
            BackupFund(id: $0.id, platform: $0.platform, ticker: $0.ticker, config: $0.config, entries: $0.entries)
        }, backupDate: "2025-01-01")
        let url = tempDir.appending(path: "backup.json", directoryHint: .notDirectory)
        try JSONEncoder().encode(document).write(to: url)
        return url
    }

    private func directoryBytes(_ directory: URL) throws -> [String: Data] {
        var bytes: [String: Data] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            bytes[url.lastPathComponent] = try Data(contentsOf: url)
        }
        return bytes
    }

    func testLegacyFundNamesRemainLoadableAndExportable() async throws {
        let (store, cloud, _) = try recoveryStore()
        let id = "Crédit broker-資産"
        var fund = recoveryFund(id, value: 123)
        fund.config.cash_fund = "Crédit broker-cash"
        // Seed bytes directly, as an older app would, without relying on the new writer.
        var diskConfig = fund.config
        diskConfig.platform = fund.platform
        diskConfig.ticker = fund.ticker
        try JSONEncoder().encode(diskConfig).write(to: cloud.appending(path: "\(id).json", directoryHint: .notDirectory))
        try buildTSV(fund.entries).write(to: cloud.appending(path: "\(id).tsv", directoryHint: .notDirectory), atomically: true, encoding: .utf8)

        let loaded = try await store.readAllFunds()
        XCTAssertEqual(loaded.map(\.id), [id])
        XCTAssertEqual(loaded.first?.config.cash_fund, fund.config.cash_fund)
        XCTAssertEqual(try store.readAllFundConfigs().configs.map(\.id), [id])
        XCTAssertEqual(store.readFundEntries(id: id)?.first?.value, 123)
        let backup = try await store.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: backup) }
        let exported = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backup))
        XCTAssertEqual(exported.funds.map(\.id), [id])
        XCTAssertEqual(exported.funds.first?.config.cash_fund, fund.config.cash_fund)
    }

    func testMigrationDoesNotReplaceEvictedCloudMembersWithLocalFiles() async throws {
        let (store, cloud, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        for ext in ["json", "tsv"] {
            let id = "evicted-\(ext)"
            try await localStore.writeFund(recoveryFund(id, value: 10))
            try await store.writeFund(recoveryFund(id, value: 900))
            let member = cloud.appending(path: "\(id).\(ext)", directoryHint: .notDirectory)
            let stub = cloud.appending(path: ".\(id).\(ext).icloud", directoryHint: .notDirectory)
            try FileManager.default.moveItem(at: member, to: stub)
            XCTAssertEqual(FundStore.fundFileURL(for: stub), member)
        }
        let before = try directoryBytes(cloud)
        try await store.migrateToICloudIfNeeded()
        XCTAssertEqual(try directoryBytes(cloud), before)
    }

    func testClearArchivesOfflineChangesOutsideTheMigrationPath() async throws {
        let (store, cloud, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("broker-asset", value: 10))
        try await store.writeFund(recoveryFund("broker-asset", value: 900))
        let offline = try directoryBytes(local)

        let result = try await store.backupAndClearFunds()

        let backup = try XCTUnwrap(result.backupURL)
        let exported = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backup))
        XCTAssertEqual(exported.funds.first?.entries.first?.value, 900)
        let archive = backup.deletingPathExtension().appendingPathExtension("local")
        XCTAssertEqual(try directoryBytes(archive), offline)
        try await store.migrateToICloudIfNeeded()
        XCTAssertTrue(try directoryBytes(cloud).isEmpty, "A restart must not restore the cleared fund")
    }

    func testMigrationPreservesExistingCloudTSVWhenRepairingMissingConfig() async throws {
        let (store, cloud, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("broker-asset", value: 10))
        try await store.writeFund(recoveryFund("broker-asset", value: 900))
        let tsv = cloud.appending(path: "broker-asset.tsv", directoryHint: .notDirectory)
        let original = try Data(contentsOf: tsv)
        try FileManager.default.removeItem(at: cloud.appending(path: "broker-asset.json", directoryHint: .notDirectory))

        try await store.migrateToICloudIfNeeded()

        XCTAssertEqual(try Data(contentsOf: tsv), original)
        let loaded = await store.readFundById("broker-asset")
        XCTAssertEqual(loaded?.entries.first?.value, 900)
    }

    func testMigrationPreservesExistingCloudConfigWhenRepairingMissingTSV() async throws {
        let (store, cloud, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("broker-asset", value: 10))
        var newer = recoveryFund("broker-asset", value: 900)
        newer.config.target_apy = 0.37
        try await store.writeFund(newer)
        let config = cloud.appending(path: "broker-asset.json", directoryHint: .notDirectory)
        let original = try Data(contentsOf: config)
        try FileManager.default.removeItem(at: cloud.appending(path: "broker-asset.tsv", directoryHint: .notDirectory))

        try await store.migrateToICloudIfNeeded()

        XCTAssertEqual(try Data(contentsOf: config), original)
        let loaded = await store.readFundById("broker-asset")
        XCTAssertEqual(loaded?.config.target_apy, 0.37)
        XCTAssertEqual(loaded?.entries.first?.value, 10)
    }

    // MARK: Offline edits and deletions

    private func entry(_ date: String, _ amount: Double) -> FundEntry {
        FundEntry(date: date, value: 100, action: .BUY, amount: amount)
    }

    func testFundDeletedOnAnotherDeviceIsArchivedNotRecreated() async throws {
        let (store, cloud, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("broker-asset", value: 10))
        let original = try directoryBytes(local)
        try await store.migrateToICloudIfNeeded()
        XCTAssertEqual(try directoryBytes(cloud), original, "A fund that never reached iCloud is copied")

        for ext in ["json", "tsv"] {
            try FileManager.default.removeItem(at: cloud.appending(path: "broker-asset.\(ext)", directoryHint: .notDirectory))
        }
        try await store.migrateToICloudIfNeeded()

        XCTAssertTrue(try directoryBytes(cloud).isEmpty)
        XCTAssertTrue(try directoryBytes(local).isEmpty)
        let archives = try FileManager.default.contentsOfDirectory(at: store.backupsDirectory, includingPropertiesForKeys: nil)
        let archive = try XCTUnwrap(archives.first { $0.lastPathComponent.hasPrefix("deleted-elsewhere-") })
        XCTAssertEqual(try directoryBytes(archive), original)
    }

    func testOfflineEditsMergeIntoNewerCloudHistory() async throws {
        let (store, _, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        var fund = recoveryFund("broker-asset", value: 10)
        let removedOffline = entry("2025-01-05", 5)
        fund.entries.append(removedOffline)
        try await localStore.writeFund(fund)
        try await store.migrateToICloudIfNeeded()

        let online = entry("2025-01-20", 20)
        try await store.appendEntry(fundId: fund.id, entry: online)
        let offline = entry("2025-01-10", 10)
        fund.entries = [fund.entries[0], offline]
        fund.config.target_apy = 0.37
        try await localStore.writeFund(fund)

        for _ in 1...2 {
            try await store.migrateToICloudIfNeeded()
            let merged = await store.readFundById(fund.id)
            XCTAssertEqual(merged?.entries.map(\.date), ["2025-01-01", "2025-01-10", "2025-01-20"])
            XCTAssertEqual(merged?.config.target_apy, 0.37)
        }
        let localCopy = await localStore.readFundById(fund.id)
        XCTAssertEqual(localCopy?.entries.count, 3, "The local copy is current for the next offline launch")
    }

    func testOfflineEditsToDeletedFundAreKept() async throws {
        let (store, cloud, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("broker-asset", value: 10))
        try await store.migrateToICloudIfNeeded()
        for ext in ["json", "tsv"] {
            try FileManager.default.removeItem(at: cloud.appending(path: "broker-asset.\(ext)", directoryHint: .notDirectory))
        }
        try await localStore.appendEntry(fundId: "broker-asset", entry: entry("2025-02-01", 10))

        try await store.migrateToICloudIfNeeded()

        let restored = await store.readFundById("broker-asset")
        XCTAssertEqual(restored?.entries.count, 2)
    }

    func testFirstRunKeepsCloudHistoryOverLeftoverLocalCopy() async throws {
        let (store, cloud, local) = try recoveryStore()
        try await FundStore(fundsDirectory: local).writeFund(recoveryFund("broker-asset", value: 10))
        try await store.writeFund(recoveryFund("broker-asset", value: 900))
        let before = try directoryBytes(cloud)
        for _ in 1...2 {
            try await store.migrateToICloudIfNeeded()
            XCTAssertEqual(try directoryBytes(cloud), before)
        }
    }

    func testReplaceAllThenDeletionElsewhereDoesNotRecreateFund() async throws {
        let (store, cloud, _) = try recoveryStore()
        _ = try await store.replaceAllFundsFromBackupJSON(recoveryBackup([recoveryFund("new-asset", value: 300)]))
        for ext in ["json", "tsv"] {
            try FileManager.default.removeItem(at: cloud.appending(path: "new-asset.\(ext)", directoryHint: .notDirectory))
        }
        try await store.migrateToICloudIfNeeded()
        XCTAssertTrue(try directoryBytes(cloud).isEmpty)
    }

    func testMergeCountsTheSameChangeOnBothSidesOnce() {
        let shared = entry("2025-01-01", 1), both = entry("2025-01-02", 2), twice = entry("2025-01-03", 3)
        XCTAssertEqual(
            mergeOfflineEntries(base: [shared], local: [shared, both, twice, twice], cloud: [shared, both]),
            [shared, both, twice, twice]
        )
        XCTAssertEqual(mergeOfflineEntries(base: [shared, both], local: [shared], cloud: [shared]), [shared])
        let here = entry("2025-01-02", 120), there = entry("2025-01-02", 130)
        XCTAssertNil(mergeOfflineEntries(base: [shared, both], local: [shared, here], cloud: [shared, there]))
        XCTAssertEqual(
            mergeOfflineEntries(base: [shared, both], local: [shared, here], cloud: [shared, here]), [shared, here],
            "The same edit on both sides is not a conflict"
        )
        XCTAssertEqual(
            mergeOfflineEntries(base: [shared, both], local: [shared, here], cloud: [shared, both, there]),
            [shared, there, here], "Editing one row while another device adds one is not a conflict"
        )
    }

    /// Starts from one fund on both sides, changes it differently on each, then syncs twice.
    private func syncDivergentEdits(
        base: FundData, local localEdit: FundData, cloud cloudEdit: FundData
    ) async throws -> (conflicts: [String], cloudUnchanged: Bool, inUse: FundData?, saved: FundData?) {
        let (store, cloud, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(base)
        try await store.migrateToICloudIfNeeded()
        try await localStore.writeFund(localEdit)
        try await store.writeFund(cloudEdit)
        let before = try directoryBytes(cloud)

        try await store.migrateToICloudIfNeeded()
        let conflicts = await store.takeSyncConflicts()
        try await store.migrateToICloudIfNeeded()
        let repeated = await store.takeSyncConflicts()
        XCTAssertEqual(repeated, [], "A conflict is reported once")

        let folders = (try? FileManager.default.contentsOfDirectory(at: store.backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        var saved: FundData?
        if let folder = folders.first(where: { $0.lastPathComponent.hasPrefix("conflict-") }) {
            XCTAssertEqual(try directoryBytes(folder.appending(path: "icloud", directoryHint: .isDirectory)), before)
            saved = await FundStore(fundsDirectory: folder.appending(path: "this-device", directoryHint: .isDirectory)).readFundById(base.id)
        }
        return (conflicts, try directoryBytes(cloud) == before, await store.readFundById(base.id), saved)
    }

    func testSameTradeEditedOnTwoDevicesIsNotCountedTwice() async throws {
        var base = recoveryFund("broker-asset", value: 10)
        base.entries.append(entry("2025-01-05", 100))
        var here = base, there = base
        here.entries[1].amount = 120
        there.entries[1].amount = 130

        let result = try await syncDivergentEdits(base: base, local: here, cloud: there)

        XCTAssertEqual(result.conflicts, [base.id])
        XCTAssertTrue(result.cloudUnchanged)
        XCTAssertEqual(result.inUse?.entries.compactMap(\.amount), [130])
        XCTAssertEqual(result.saved?.entries.compactMap(\.amount), [120])
    }

    func testTradeEditedHereAndDeletedElsewhereIsReported() async throws {
        var base = recoveryFund("broker-asset", value: 10)
        base.entries.append(entry("2025-01-05", 100))
        var edited = base, deleted = base
        edited.entries[1].amount = 130
        deleted.entries.removeLast()

        let result = try await syncDivergentEdits(base: base, local: edited, cloud: deleted)

        XCTAssertEqual(result.conflicts, [base.id])
        XCTAssertTrue(result.cloudUnchanged, "A trade deleted in iCloud must not reappear")
        XCTAssertEqual(result.inUse?.entries.count, 1)
        XCTAssertEqual(result.saved?.entries.compactMap(\.amount), [130])
    }

    func testTradeDeletedHereAndEditedElsewhereIsReported() async throws {
        var base = recoveryFund("broker-asset", value: 10)
        base.entries.append(entry("2025-01-05", 100))
        var edited = base, deleted = base
        edited.entries[1].amount = 130
        deleted.entries.removeLast()

        let result = try await syncDivergentEdits(base: base, local: deleted, cloud: edited)

        XCTAssertEqual(result.conflicts, [base.id])
        XCTAssertTrue(result.cloudUnchanged)
        XCTAssertEqual(result.inUse?.entries.compactMap(\.amount), [130])
        XCTAssertEqual(result.saved?.entries.count, 1)
    }

    func testCashMovedOnTwoDevicesIsNotCombined() async throws {
        var base = recoveryFund("broker-asset", value: 1_000)
        base.config.fund_type = .cash
        var here = base, there = base
        here.entries.append(FundEntry(date: "2025-01-02", value: 900, cash: 900, action: .WITHDRAW, amount: 100))
        there.entries.append(FundEntry(date: "2025-01-03", value: 800, cash: 800, action: .WITHDRAW, amount: 200))

        let result = try await syncDivergentEdits(base: base, local: here, cloud: there)

        XCTAssertEqual(result.conflicts, [base.id])
        XCTAssertTrue(result.cloudUnchanged)
        XCTAssertEqual(result.saved?.entries.last?.cash, 900)
    }

    func testSettingsChangedOnTwoDevicesAreReported() async throws {
        let base = recoveryFund("broker-asset", value: 10)
        var here = base, there = base
        here.config.target_apy = 0.2
        there.config.target_apy = 0.3

        let result = try await syncDivergentEdits(base: base, local: here, cloud: there)

        XCTAssertEqual(result.conflicts, [base.id])
        XCTAssertEqual(result.inUse?.config.target_apy, 0.3)
        XCTAssertEqual(result.saved?.config.target_apy, 0.2)
    }

    func testReplaceAllUpdatesFallbackAndCannotResurrectRemovedFunds() async throws {
        let (store, cloud, local) = try recoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await store.writeFund(recoveryFund("cloud-old", value: 10))
        try await localStore.writeFund(recoveryFund("local-old", value: 20))
        let backup = try recoveryBackup([recoveryFund("new-asset", value: 300)])

        let count = try await store.replaceAllFundsFromBackupJSON(backup)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(try directoryBytes(cloud), try directoryBytes(local))
        // Simulator filesystems do not expose iOS data-protection attributes.
        #if os(iOS) && !targetEnvironment(simulator)
        for root in [cloud, local] {
            for ext in ["json", "tsv"] {
                let attributes = try FileManager.default.attributesOfItem(atPath: root.appending(path: "new-asset.\(ext)", directoryHint: .notDirectory).path(percentEncoded: false))
                XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
            }
        }
        #endif
        let fallbackFunds = try await localStore.readAllFunds()
        XCTAssertEqual(fallbackFunds.map(\.id), ["new-asset"])
        try await store.migrateToICloudIfNeeded()
        let cloudFunds = try await store.readAllFunds()
        XCTAssertEqual(cloudFunds.map(\.id), ["new-asset"])
        XCTAssertEqual(cloudFunds.first?.entries.first?.value, 300)
    }

    func testReplaceAllRestoresBothRootsWhenSecondInstallFails() async throws {
        let (store, cloud, local) = try recoveryStore(failLocalInstall: true)
        let localStore = FundStore(fundsDirectory: local)
        try await store.writeFund(recoveryFund("cloud-old", value: 10))
        try await localStore.writeFund(recoveryFund("local-old", value: 20))
        let originalCloud = try directoryBytes(cloud)
        let originalLocal = try directoryBytes(local)
        let backup = try recoveryBackup([recoveryFund("new-asset", value: 300)])

        do {
            _ = try await store.replaceAllFundsFromBackupJSON(backup)
            XCTFail("second-root installation must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("simulated install failure"))
        }
        XCTAssertEqual(try directoryBytes(cloud), originalCloud)
        XCTAssertEqual(try directoryBytes(local), originalLocal)
    }

    func testReplaceAllRetainsRecoveryCopyWhenOneRootCannotBeRestored() async throws {
        let (store, cloud, local) = try recoveryStore(failLocalInstall: true, failCloudRestore: true)
        let localStore = FundStore(fundsDirectory: local)
        try await store.writeFund(recoveryFund("cloud-old", value: 10))
        try await localStore.writeFund(recoveryFund("local-old", value: 20))
        let originalCloud = try directoryBytes(cloud)
        let originalLocal = try directoryBytes(local)
        let backup = try recoveryBackup([recoveryFund("new-asset", value: 300)])

        var failureMessage = ""
        do {
            _ = try await store.replaceAllFundsFromBackupJSON(backup)
            XCTFail("restoration must report failure")
        } catch { failureMessage = error.localizedDescription }
        let recovery = try FileManager.default.contentsOfDirectory(
            at: cloud.deletingLastPathComponent(), includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix(".fund-rollback-") }
        XCTAssertEqual(recovery.count, 1)
        let recoveryURL = try XCTUnwrap(recovery.first)
        // Directory enumeration may resolve /var to /private/var; the error uses the original root.
        let recoveryPath = cloud.deletingLastPathComponent().appending(path: recoveryURL.lastPathComponent, directoryHint: .isDirectory).path(percentEncoded: false)
        XCTAssertTrue(failureMessage.contains(recoveryPath), failureMessage)
        XCTAssertEqual(try directoryBytes(recoveryURL), originalCloud)
        XCTAssertEqual(try directoryBytes(local), originalLocal, "other roots must still be restored")
    }

    @MainActor
    func testPartialBackupMergeReloadsCommittedFundsAfterLaterPairFails() async throws {
        let (store, cloud, _) = try recoveryStore()
        try await store.writeFund(recoveryFund("first-asset", value: 10))
        try await store.writeFund(recoveryFund("second-asset", value: 20))
        let blockedConfig = cloud.appending(path: "second-asset.json", directoryHint: .notDirectory)
        try FileManager.default.removeItem(at: blockedConfig)
        try FileManager.default.createDirectory(at: blockedConfig, withIntermediateDirectories: true)
        let originalSecondTSV = try Data(contentsOf: cloud.appending(path: "second-asset.tsv", directoryHint: .notDirectory))
        let backup = try recoveryBackup([
            recoveryFund("first-asset", value: 100), recoveryFund("second-asset", value: 200)
        ])
        let facade = FundDataStore(store: store)
        await facade.reload()
        let count = try await facade.importFromBackupJSON(backup, replacingExisting: false)

        XCTAssertEqual(count, 1)
        XCTAssertEqual(facade.fund(byId: "first-asset")?.entries.first?.value, 100)
        let persisted = await store.readFundById("first-asset")
        XCTAssertEqual(persisted?.entries.first?.value, 100)
        XCTAssertEqual(try Data(contentsOf: cloud.appending(path: "second-asset.tsv", directoryHint: .notDirectory)), originalSecondTSV)
    }
}

private final class RecoveryFileManager: LocalDocumentsFileManager {
    let failedInstall: String?
    let failedRestore: String?

    init(localDocuments: URL, failedInstall: String?, failedRestore: String?) {
        self.failedInstall = failedInstall
        self.failedRestore = failedRestore
        super.init(localDocuments: localDocuments)
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        if dstURL.path(percentEncoded: false) == failedInstall, srcURL.lastPathComponent.hasPrefix(".fund-import-") {
            throw NSError(domain: "RecoveryTest", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "simulated install failure"])
        }
        if dstURL.path(percentEncoded: false) == failedRestore, srcURL.lastPathComponent.hasPrefix(".fund-rollback-") {
            throw NSError(domain: "RecoveryTest", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "simulated restore failure"])
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}

// MARK: - Metadata fast path and bounded migration

extension StorageFallbackTests {
    private func countingRecoveryStore() throws
        -> (store: FundStore, cloud: URL, local: URL, synced: URL, counts: MigrationFileCounts) {
        let cloud = tempDir.appending(path: "Cloud/funds", directoryHint: .isDirectory)
        let localDocuments = tempDir.appending(path: "Local", directoryHint: .isDirectory)
        let local = localDocuments.appending(path: "funds", directoryHint: .isDirectory)
        let synced = localDocuments.appending(path: ".synced-funds", directoryHint: .isDirectory)
        let counts = MigrationFileCounts()
        let fm = MigrationCountingFileManager(localDocuments: localDocuments, counts: counts)
        for directory in [cloud, local] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return (FundStore(fundsDirectory: cloud, isICloud: true, fileManager: fm), cloud, local, synced, counts)
    }

    func testSteadyStateMigrationWith100FundsUsesMetadataFastPath() async throws {
        let (store, _, local, synced, counts) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        let fundCount = 100
        for index in 0..<fundCount {
            let id = String(format: "broker-asset-%03d", index)
            try await localStore.writeFund(recoveryFund(id, value: Double(index + 1)))
        }

        // First run uploads all funds and writes .synced-funds + sync-manifest.
        try await store.migrateToICloudIfNeeded()

        // Steady-state launch with zero offline edits: 3 directory listings total,
        // 0 per-fund fileExists calls, 0 TSV/JSON content reads, 0 JSON decodes.
        counts.reset()
        try await store.migrateToICloudIfNeeded()
        let steadyStats = await store.lastMigrationStats

        XCTAssertEqual(counts.list, 3, "Steady-state migration should list local, cloud, and .synced-funds once each")
        XCTAssertEqual(counts.fileExists, 0, "Steady-state migration must not issue per-fund fileExists calls")
        XCTAssertEqual(counts.contents, 0, "Steady-state migration must not read file contents via FileManager")
        XCTAssertEqual(steadyStats.directoryListings, 3)
        XCTAssertEqual(steadyStats.fastPathSkippedFunds, fundCount)
        XCTAssertEqual(steadyStats.contentByteReads, 0)
        XCTAssertEqual(steadyStats.configJSONDecodes, 0)
        XCTAssertEqual(steadyStats.offActorChangeChecks, 0)

        // Removing the manifest falls back to bounded off-actor content checks and rebuilds it.
        let manifestURL = synced.appending(path: "sync-manifest", directoryHint: .notDirectory)
        try FileManager.default.removeItem(at: manifestURL)

        counts.reset()
        try await store.migrateToICloudIfNeeded()
        let fallbackStats = await store.lastMigrationStats

        XCTAssertEqual(counts.list, 3)
        XCTAssertEqual(counts.fileExists, 0)
        XCTAssertEqual(fallbackStats.fastPathSkippedFunds, 0)
        XCTAssertEqual(fallbackStats.offActorChangeChecks, fundCount)
        XCTAssertEqual(fallbackStats.contentByteReads, fundCount * 4)
        XCTAssertEqual(fallbackStats.configJSONDecodes, fundCount * 2)

        // Next launch hits the rebuilt manifest fast path again.
        counts.reset()
        try await store.migrateToICloudIfNeeded()
        let rebuiltStats = await store.lastMigrationStats

        XCTAssertEqual(counts.list, 3)
        XCTAssertEqual(counts.fileExists, 0)
        XCTAssertEqual(rebuiltStats.fastPathSkippedFunds, fundCount)
        XCTAssertEqual(rebuiltStats.contentByteReads, 0)
        XCTAssertEqual(rebuiltStats.configJSONDecodes, 0)
        XCTAssertEqual(rebuiltStats.offActorChangeChecks, 0)
    }

    func testAtomicAndInPlaceLocalWritesInvalidateMetadataFastPath() async throws {
        let (store, _, local, _, _) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        var fund = recoveryFund("broker-asset", value: 10)
        fund.entries.append(entry("2025-01-05", 100))
        try await localStore.writeFund(fund)
        try await store.migrateToICloudIfNeeded()

        // 1. Atomic write invalidates fast path and merges cleanly into iCloud.
        try await store.appendEntry(fundId: fund.id, entry: entry("2025-01-20", 20))
        fund.entries.append(entry("2025-01-10", 10))
        fund.config.target_apy = 0.37
        try await localStore.writeFund(fund)

        try await store.migrateToICloudIfNeeded()
        let atomicStats = await store.lastMigrationStats
        XCTAssertEqual(atomicStats.fastPathSkippedFunds, 0)
        XCTAssertEqual(atomicStats.offActorChangeChecks, 1)

        let mergedAfterAtomic = await store.readFundById(fund.id)
        XCTAssertEqual(mergedAfterAtomic?.entries.map(\.date), ["2025-01-01", "2025-01-05", "2025-01-10", "2025-01-20"])
        XCTAssertEqual(mergedAfterAtomic?.config.target_apy, 0.37)

        // Confirm steady-state fast path is active again after merge.
        try await store.migrateToICloudIfNeeded()
        let steadyAfterMerge = await store.lastMigrationStats
        XCTAssertEqual(steadyAfterMerge.fastPathSkippedFunds, 1)

        // 2. In-place write (same inode, modified bytes/mtime) invalidates fast path and
        //    produces identical conflict detection and backup behavior.
        try await Task.sleep(for: .milliseconds(25))
        let localTSVURL = local.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory)
        let beforeInode = try FileManager.default.attributesOfItem(atPath: localTSVURL.path(percentEncoded: false))[.systemFileNumber] as? UInt64

        let rawLocalConflict = await localStore.readFundById(fund.id)
        var localConflictFund = try XCTUnwrap(rawLocalConflict)
        localConflictFund.entries[1].amount = 120
        let inPlaceBytes = Data(buildTSV(localConflictFund.entries).utf8)
        let handle = try FileHandle(forWritingTo: localTSVURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: inPlaceBytes)
        try handle.close()

        let afterInode = try FileManager.default.attributesOfItem(atPath: localTSVURL.path(percentEncoded: false))[.systemFileNumber] as? UInt64
        XCTAssertEqual(beforeInode, afterInode, "In-place write must preserve the file inode")

        let rawCloudConflict = await store.readFundById(fund.id)
        var cloudConflictFund = try XCTUnwrap(rawCloudConflict)
        cloudConflictFund.entries[1].amount = 130
        try await store.writeFund(cloudConflictFund)

        try await store.migrateToICloudIfNeeded()
        let inPlaceStats = await store.lastMigrationStats
        let conflicts = await store.takeSyncConflicts()

        XCTAssertEqual(inPlaceStats.fastPathSkippedFunds, 0)
        XCTAssertEqual(inPlaceStats.offActorChangeChecks, 1)
        XCTAssertEqual(conflicts, [fund.id])

        let inUse = await store.readFundById(fund.id)
        XCTAssertEqual(inUse?.entries[1].amount, 130)

        let folders = try FileManager.default.contentsOfDirectory(at: store.backupsDirectory, includingPropertiesForKeys: nil)
        let conflictFolder = try XCTUnwrap(folders.first { $0.lastPathComponent.hasPrefix("conflict-") })
        let savedLocal = await FundStore(
            fundsDirectory: conflictFolder.appending(path: "this-device", directoryHint: .isDirectory)
        ).readFundById(fund.id)
        XCTAssertEqual(savedLocal?.entries[1].amount, 120)

        // Confirm steady-state fast path is active again after conflict merge as well.
        try await store.migrateToICloudIfNeeded()
        let steadyAfterConflict = await store.lastMigrationStats
        XCTAssertEqual(steadyAfterConflict.fastPathSkippedFunds, 1)
    }

    func testCloudDeletionWithMatchingLocalMetadataStillArchivesFund() async throws {
        let (store, cloud, local, _, counts) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("broker-asset", value: 10))
        let original = try directoryBytes(local)
        try await store.migrateToICloudIfNeeded()

        for ext in ["json", "tsv"] {
            try FileManager.default.removeItem(at: cloud.appending(path: "broker-asset.\(ext)", directoryHint: .notDirectory))
        }

        counts.reset()
        try await store.migrateToICloudIfNeeded()
        let stats = await store.lastMigrationStats

        XCTAssertTrue(try directoryBytes(cloud).isEmpty)
        XCTAssertTrue(try directoryBytes(local).isEmpty)
        XCTAssertEqual(stats.contentByteReads, 0)
        XCTAssertEqual(stats.configJSONDecodes, 0)
        let archives = try FileManager.default.contentsOfDirectory(at: store.backupsDirectory, includingPropertiesForKeys: nil)
        let archive = try XCTUnwrap(archives.first { $0.lastPathComponent.hasPrefix("deleted-elsewhere-") })
        XCTAssertEqual(try directoryBytes(archive), original)
    }

    func testMissingBaseFileOrCloudMemberBypassesMetadataFastPath() async throws {
        let (store, cloud, local, synced, _) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("repair-asset", value: 10))
        try await localStore.writeFund(recoveryFund("missing-base", value: 20))
        try await store.migrateToICloudIfNeeded()

        // 1. Removing a single cloud member must still trigger repair even when local metadata matches.
        try FileManager.default.removeItem(at: cloud.appending(path: "repair-asset.json", directoryHint: .notDirectory))
        try await store.migrateToICloudIfNeeded()
        let repairStats = await store.lastMigrationStats
        XCTAssertEqual(repairStats.fastPathSkippedFunds, 1, "Only the intact fund should hit the fast path")
        let repaired = await store.readFundById("repair-asset")
        XCTAssertEqual(repaired?.entries.first?.value, 10)

        // 2. Removing a base file in .synced-funds must invalidate the metadata fast path.
        try FileManager.default.removeItem(at: synced.appending(path: "missing-base.json", directoryHint: .notDirectory))
        try await store.migrateToICloudIfNeeded()
        let missingBaseStats = await store.lastMigrationStats
        XCTAssertEqual(missingBaseStats.fastPathSkippedFunds, 1, "Fund with missing base file must not skip via fast path")
    }

    func testRemotePairArrivingDuringSuspensionIsNotOverwrittenByUploadNew() async throws {
        let (store, cloud, local, _, _) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("slow-check", value: 10))
        try await store.migrateToICloudIfNeeded()

        // Edit slow-check locally so migration enters the off-actor suspension point.
        try await localStore.appendEntry(fundId: "slow-check", entry: entry("2025-02-01", 25))
        // Add a brand-new local fund with no base and no remote pair (planned as .uploadNew).
        try await localStore.writeFund(recoveryFund("new-offline", value: 10))

        let remoteFund = recoveryFund("new-offline", value: 900)
        await store.setOnMigrationChangeCheckSuspend {
            let remoteStore = FundStore(fundsDirectory: cloud)
            try? await remoteStore.writeFund(remoteFund)
        }

        try await store.migrateToICloudIfNeeded()
        await store.setOnMigrationChangeCheckSuspend(nil)

        // The remote pair that arrived during suspension must not be overwritten with local's 10.
        let inUse = await store.readFundById("new-offline")
        XCTAssertEqual(inUse?.entries.first?.value, 900)
        let conflicts = await store.takeSyncConflicts()
        XCTAssertEqual(conflicts, ["new-offline"])

        let folders = try FileManager.default.contentsOfDirectory(at: store.backupsDirectory, includingPropertiesForKeys: nil)
        let conflictFolder = try XCTUnwrap(folders.first { $0.lastPathComponent.hasPrefix("conflict-") })
        let savedLocal = await FundStore(
            fundsDirectory: conflictFolder.appending(path: "this-device", directoryHint: .isDirectory)
        ).readFundById("new-offline")
        XCTAssertEqual(savedLocal?.entries.first?.value, 10)

        let mergedSlow = await store.readFundById("slow-check")
        XCTAssertEqual(mergedSlow?.entries.count, 2)
    }

    func testRemoteRestorationAndPlaceholderDuringSuspensionPreventArchivalAndOverwrite() async throws {
        let (store, cloud, local, _, _) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("slow-check", value: 10))
        try await localStore.writeFund(recoveryFund("restored-fund", value: 20))
        try await store.migrateToICloudIfNeeded()

        // Delete restored-fund from cloud before migration so it is planned as .archiveDeleted.
        for ext in ["json", "tsv"] {
            try FileManager.default.removeItem(at: cloud.appending(path: "restored-fund.\(ext)", directoryHint: .notDirectory))
        }
        // Trigger off-actor suspension via slow-check, and add a new local fund planned as .uploadNew.
        try await localStore.appendEntry(fundId: "slow-check", entry: entry("2025-02-01", 30))
        try await localStore.writeFund(recoveryFund("evicted-arrival", value: 40))

        let restoredRemote = recoveryFund("restored-fund", value: 500)
        await store.setOnMigrationChangeCheckSuspend {
            let remoteStore = FundStore(fundsDirectory: cloud)
            try? await remoteStore.writeFund(restoredRemote)
            let placeholder = cloud.appending(path: ".evicted-arrival.tsv.icloud", directoryHint: .notDirectory)
            try? Data("placeholder".utf8).write(to: placeholder)
        }

        try await store.migrateToICloudIfNeeded()
        await store.setOnMigrationChangeCheckSuspend(nil)

        // restored-fund must keep its restored cloud copy and must not be archived.
        let cloudRestored = await store.readFundById("restored-fund")
        XCTAssertEqual(cloudRestored?.entries.first?.value, 500)
        let localRestored = await localStore.readFundById("restored-fund")
        XCTAssertNotNil(localRestored)
        let backups = (try? FileManager.default.contentsOfDirectory(at: store.backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        XCTAssertFalse(backups.contains { $0.lastPathComponent.hasPrefix("deleted-elsewhere-") })

        // evicted-arrival must not overwrite the .icloud placeholder with materialized files.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: cloud.appending(path: ".evicted-arrival.tsv.icloud", directoryHint: .notDirectory).path(percentEncoded: false)
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: cloud.appending(path: "evicted-arrival.tsv", directoryHint: .notDirectory).path(percentEncoded: false)
        ))
    }

    func testRepairMissingMemberRevalidatesWhenMissingMemberArrivesDuringSuspension() async throws {
        let (store, cloud, local, _, _) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("slow-check", value: 10))
        try await localStore.writeFund(recoveryFund("repair-target", value: 20))
        try await store.migrateToICloudIfNeeded()

        // Remove only repair-target.json from cloud so it is planned as .repairMissingMember.
        try FileManager.default.removeItem(at: cloud.appending(path: "repair-target.json", directoryHint: .notDirectory))
        try await localStore.appendEntry(fundId: "slow-check", entry: entry("2025-02-01", 30))

        var newerRemote = recoveryFund("repair-target", value: 20)
        newerRemote.config.platform = newerRemote.platform
        newerRemote.config.ticker = newerRemote.ticker
        newerRemote.config.target_apy = 0.42
        let newerConfigData = try JSONEncoder().encode(newerRemote.config)
        await store.setOnMigrationChangeCheckSuspend {
            let configURL = cloud.appending(path: "repair-target.json", directoryHint: .notDirectory)
            try? newerConfigData.write(to: configURL, options: .atomic)
        }

        try await store.migrateToICloudIfNeeded()
        await store.setOnMigrationChangeCheckSuspend(nil)

        // The newly arrived cloud config must be preserved rather than overwritten by local's 0.15.
        let repaired = await store.readFundById("repair-target")
        XCTAssertEqual(repaired?.config.target_apy, 0.42)
    }

    func testLocalEditDuringSuspensionInvalidatesStaleArchiveDecision() async throws {
        let (store, cloud, local, _, _) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("slow-check", value: 10))
        try await localStore.writeFund(recoveryFund("edited-during-suspend", value: 20))
        try await store.migrateToICloudIfNeeded()

        // Delete edited-during-suspend from cloud so it is planned as .archiveDeleted via manifest match.
        for ext in ["json", "tsv"] {
            try FileManager.default.removeItem(at: cloud.appending(path: "edited-during-suspend.\(ext)", directoryHint: .notDirectory))
        }
        try await localStore.appendEntry(fundId: "slow-check", entry: entry("2025-02-01", 30))

        let newEntry = entry("2025-02-05", 75)
        await store.setOnMigrationChangeCheckSuspend {
            try? await localStore.appendEntry(fundId: "edited-during-suspend", entry: newEntry)
        }

        try await store.migrateToICloudIfNeeded()
        await store.setOnMigrationChangeCheckSuspend(nil)

        // Local edit during suspension must be detected and uploaded rather than archived.
        let uploaded = await store.readFundById("edited-during-suspend")
        XCTAssertEqual(uploaded?.entries.count, 2)
        XCTAssertEqual(uploaded?.entries.last?.date, "2025-02-05")
        let backups = (try? FileManager.default.contentsOfDirectory(at: store.backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        XCTAssertFalse(backups.contains { $0.lastPathComponent.hasPrefix("deleted-elsewhere-") })
    }

    func testAccountChangeDuringSuspensionRestartsMigrationSafely() async throws {
        let (store, cloud, local, synced, _) = try countingRecoveryStore()
        let localStore = FundStore(fundsDirectory: local)
        try await localStore.writeFund(recoveryFund("slow-check", value: 10))
        try await localStore.writeFund(recoveryFund("missing-in-cloud", value: 20))
        try await store.migrateToICloudIfNeeded()

        // Delete missing-in-cloud from cloud so it is planned as .archiveDeleted under old account.
        for ext in ["json", "tsv"] {
            try FileManager.default.removeItem(at: cloud.appending(path: "missing-in-cloud.\(ext)", directoryHint: .notDirectory))
        }
        try await localStore.appendEntry(fundId: "slow-check", entry: entry("2025-02-01", 30))

        let markerURL = synced.appending(path: "account", directoryHint: .notDirectory)
        let triggered = OSAllocatedUnfairLock(initialState: false)
        await store.setOnMigrationChangeCheckSuspend {
            let shouldMutate = triggered.withLock { alreadyTriggered -> Bool in
                if alreadyTriggered { return false }
                alreadyTriggered = true
                return true
            }
            if shouldMutate {
                try? Data("different-account".utf8).write(to: markerURL, options: .atomic)
            }
        }

        try await store.migrateToICloudIfNeeded()
        await store.setOnMigrationChangeCheckSuspend(nil)

        // Account change during suspension restarts migration as a first run, so missing-in-cloud
        // is uploaded to the new account instead of archived as deleted.
        let migrated = await store.readFundById("missing-in-cloud")
        XCTAssertEqual(migrated?.entries.first?.value, 20)
        let backups = (try? FileManager.default.contentsOfDirectory(at: store.backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        XCTAssertFalse(backups.contains { $0.lastPathComponent.hasPrefix("deleted-elsewhere-") })
    }

    // MARK: - In-Memory Validation & Fast-Path iCloud Sync Commits

    private func stageSpyICloudStore(
        blockedSuffix: String? = nil,
        hideFromListingSuffix: String? = nil,
        swapToDirectoryOnSecondFileExistsSuffix: String? = nil
    ) throws -> (store: FundStore, cloud: URL, local: URL, synced: URL, observation: StageICloudTestControl) {
        let root = tempDir.appending(path: "stage-spy-\(UUID().uuidString)", directoryHint: .isDirectory)
        let cloud = root.appending(path: "Cloud/funds", directoryHint: .isDirectory)
        let localDocuments = root.appending(path: "Local", directoryHint: .isDirectory)
        let local = localDocuments.appending(path: "funds", directoryHint: .isDirectory)
        let synced = localDocuments.appending(path: ".synced-funds", directoryHint: .isDirectory)
        let observation = StageICloudTestControl()
        let fm = StageAndBlockICloudFileManager(
            localDocuments: localDocuments,
            observation: observation,
            blockedSuffix: blockedSuffix,
            hideFromListingSuffix: hideFromListingSuffix,
            swapToDirectoryOnSecondFileExistsSuffix: swapToDirectoryOnSecondFileExistsSuffix
        )
        for directory in [cloud, local] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return (FundStore(fundsDirectory: cloud, isICloud: true, fileManager: fm), cloud, local, synced, observation)
    }

    func testICloudSyncMigrationAndMergeSkipStageFilesAndReuseParsedMergeData() async throws {
        let (store, cloud, local, _, observation) = try stageSpyICloudStore()
        let localStore = FundStore(fundsDirectory: local)

        // 1. syncFirstRunFund (upload new fund)
        let fund = recoveryFund("sync-asset", value: 100)
        try await localStore.writeFund(fund)
        await store.resetPairCommitStats()
        try await store.migrateToICloudIfNeeded()
        var stats = await store.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 1)
        XCTAssertEqual(stats.liveFileWrites, 2)
        XCTAssertEqual(stats.configJSONDecodes, 1)
        XCTAssertEqual(stats.tsvFullParses, 1)
        XCTAssertTrue(observation.stagePathsTouched.isEmpty, "syncFirstRunFund must not touch .stage paths")

        // 2. mergeOfflineChanges (offline edit on local + cloud -> zero commit JSON decodes & zero commit TSV parses)
        try await localStore.appendEntry(fundId: fund.id, entry: entry("2025-02-01", 150))
        try await store.appendEntry(fundId: fund.id, entry: entry("2025-02-02", 175))
        await store.resetPairCommitStats()
        try await store.migrateToICloudIfNeeded()
        stats = await store.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 1)
        XCTAssertEqual(stats.liveFileWrites, 2)
        XCTAssertEqual(stats.configJSONDecodes, 0, "mergeOfflineChanges must not re-decode FundConfig during commit")
        XCTAssertEqual(stats.tsvFullParses, 0, "mergeOfflineChanges must not re-parse TSV during commit")
        XCTAssertTrue(observation.stagePathsTouched.isEmpty, "mergeOfflineChanges must not touch .stage paths")
        let merged = await store.readFundById(fund.id)
        XCTAssertEqual(merged?.entries.map(\.date), ["2025-01-01", "2025-02-01", "2025-02-02"])

        // 3. executeRevalidatedMigration (repair missing member in cloud)
        try FileManager.default.removeItem(at: cloud.appending(path: "\(fund.id).json", directoryHint: .notDirectory))
        await store.resetPairCommitStats()
        try await store.migrateToICloudIfNeeded()
        stats = await store.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 1)
        XCTAssertEqual(stats.liveFileWrites, 2)
        XCTAssertEqual(stats.configJSONDecodes, 1)
        XCTAssertEqual(stats.tsvFullParses, 1)
        XCTAssertTrue(observation.stagePathsTouched.isEmpty, "executeRevalidatedMigration must not touch .stage paths")

        let cloudFiles = try FileManager.default.contentsOfDirectory(atPath: cloud.path(percentEncoded: false))
        XCTAssertTrue(cloudFiles.filter { $0.hasSuffix(".stage") }.isEmpty)
    }

    func testICloudMigrationAndSyncRejectCorruptLocalFilesBeforeTouchingCloud() async throws {
        // 1. Corrupt local TSV during syncFirstRunFund
        do {
            let (store, cloud, local, _, observation) = try stageSpyICloudStore()
            let id = "corrupt-first"
            let cfg = FundConfig(fund_id: id, fund_type: .stock, status: .active, target_apy: 0.10)
            try JSONEncoder.pretty.encode(cfg)
                .write(to: local.appending(path: "\(id).json", directoryHint: .notDirectory))
            try Data([0xFF, 0xFE, 0x80])
                .write(to: local.appending(path: "\(id).tsv", directoryHint: .notDirectory))

            await store.resetPairCommitStats()
            do {
                try await store.migrateToICloudIfNeeded()
                XCTFail("Expected syncFirstRunFund to reject invalid UTF-8 local TSV")
            } catch let error as NSError {
                XCTAssertEqual(error.domain, "FundStore")
                XCTAssertEqual(error.code, 7)
            }
            let stats = await store.pairCommitStats
            XCTAssertEqual(stats.livePairCommits, 0)
            XCTAssertEqual(stats.liveFileWrites, 0)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: cloud.path(percentEncoded: false)).isEmpty)
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }

        // 2. Corrupt local JSON during executeRevalidatedMigration (repair branch)
        do {
            let (store, cloud, local, _, observation) = try stageSpyICloudStore()
            let localStore = FundStore(fundsDirectory: local)
            let fund = recoveryFund("corrupt-repair", value: 50)
            try await localStore.writeFund(fund)
            try await store.migrateToICloudIfNeeded()

            // Remove cloud JSON so migration tries to repair from local JSON, then corrupt local JSON.
            try FileManager.default.removeItem(at: cloud.appending(path: "\(fund.id).json", directoryHint: .notDirectory))
            let cloudTSVBytes = try Data(contentsOf: cloud.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory))
            try Data("{ not valid json".utf8)
                .write(to: local.appending(path: "\(fund.id).json", directoryHint: .notDirectory))

            await store.resetPairCommitStats()
            do {
                try await store.migrateToICloudIfNeeded()
                XCTFail("Expected executeRevalidatedMigration to reject corrupt local JSON")
            } catch {}
            let stats = await store.pairCommitStats
            XCTAssertEqual(stats.livePairCommits, 0)
            XCTAssertEqual(stats.liveFileWrites, 0)
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: cloud.appending(path: "\(fund.id).json", directoryHint: .notDirectory).path(percentEncoded: false)
            ))
            XCTAssertEqual(
                try Data(contentsOf: cloud.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory)),
                cloudTSVBytes
            )
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }
    }

    func testOfflineMergeRejectsChangedSourceAfterValidationBeforeLiveWrites() async throws {
        // A conflict backup happens after the two source pairs have been parsed.
        // Mutate the selected cloud payload during that backup, without touching
        // the local copy or invoking any real iCloud service.
        let cases: [(suffix: String, bytes: Data, addsLocalEntry: Bool)] = [
            ("json", Data("{ malformed json".utf8), false),
            ("tsv", Data([0xFF, 0xFE, 0x80]), false),
            ("json", Data("{ malformed json".utf8), true),
        ]
        for scenario in cases {
            let (store, cloud, local, synced, observation) = try stageSpyICloudStore()
            let localStore = FundStore(fundsDirectory: local)
            let base = recoveryFund("broker-asset", value: 10)
            try await localStore.writeFund(base)
            try await store.migrateToICloudIfNeeded()

            var here = base, there = base
            here.config.target_apy = 0.2
            there.config.target_apy = 0.3
            if scenario.addsLocalEntry {
                here.entries.append(entry("2025-02-01", 150))
            }
            try await localStore.writeFund(here)
            try await store.writeFund(there)

            let localBefore = try directoryBytes(local)
            let syncedBefore = try directoryBytes(synced)
            let filename = "\(base.id).\(scenario.suffix)"
            let source = cloud.appending(path: filename, directoryHint: .notDirectory)
            var expectedCloud = try directoryBytes(cloud)
            expectedCloud[filename] = scenario.bytes
            observation.armConflictMutation(target: source, bytes: scenario.bytes)
            await store.resetPairCommitStats()

            do {
                try await store.migrateToICloudIfNeeded()
                XCTFail("Expected a changed source to abort the offline merge")
            } catch let error as NSError {
                XCTAssertEqual(error.domain, "FundStore")
                XCTAssertEqual(error.code, 7)
            }
            XCTAssertTrue(observation.didMutateConflictSource)
            let stats = await store.pairCommitStats
            XCTAssertEqual(stats.livePairCommits, 0)
            XCTAssertEqual(stats.liveFileWrites, 0)
            XCTAssertEqual(try directoryBytes(local), localBefore)
            XCTAssertEqual(try directoryBytes(cloud), expectedCloud)
            XCTAssertEqual(try directoryBytes(synced), syncedBefore)
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }
    }

    func testICloudSyncMigrationAndMergeRollBackLiveConfigOnSecondWriteFailure() async throws {
        // 1. syncFirstRunFund rollback when TSV target is blocked
        do {
            let id = "rb-first-run"
            let (store, cloud, local, _, observation) = try stageSpyICloudStore(
                blockedSuffix: "Cloud/funds/\(id).tsv",
                hideFromListingSuffix: "Cloud/funds/\(id).tsv"
            )
            let localStore = FundStore(fundsDirectory: local)
            try await localStore.writeFund(recoveryFund(id, value: 10))
            try FileManager.default.createDirectory(
                at: cloud.appending(path: "\(id).tsv", directoryHint: .notDirectory),
                withIntermediateDirectories: true
            )

            do {
                try await store.migrateToICloudIfNeeded()
                XCTFail("Expected syncFirstRunFund to fail when TSV target is blocked")
            } catch {}
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: cloud.appending(path: "\(id).json", directoryHint: .notDirectory).path(percentEncoded: false)
            ))
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }

        // 2. executeRevalidatedMigration rollback when TSV target is blocked
        do {
            let id = "rb-revalidated"
            let (store, cloud, local, _, observation) = try stageSpyICloudStore(
                blockedSuffix: "Cloud/funds/\(id).tsv",
                hideFromListingSuffix: "Cloud/funds/\(id).tsv"
            )
            let localStore = FundStore(fundsDirectory: local)
            try await localStore.writeFund(recoveryFund("anchor-fund", value: 10))
            try await store.migrateToICloudIfNeeded()

            try await localStore.writeFund(recoveryFund(id, value: 25))
            try FileManager.default.createDirectory(
                at: cloud.appending(path: "\(id).tsv", directoryHint: .notDirectory),
                withIntermediateDirectories: true
            )

            do {
                try await store.migrateToICloudIfNeeded()
                XCTFail("Expected executeRevalidatedMigration to fail when TSV target is blocked")
            } catch {}
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: cloud.appending(path: "\(id).json", directoryHint: .notDirectory).path(percentEncoded: false)
            ))
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }

        // 3. mergeOfflineChanges rollback restores exact prior cloud config bytes
        do {
            let id = "rb-merge"
            let (store, cloud, local, _, observation) = try stageSpyICloudStore(
                swapToDirectoryOnSecondFileExistsSuffix: "Cloud/funds/\(id).tsv"
            )
            let localStore = FundStore(fundsDirectory: local)
            var fund = recoveryFund(id, value: 10)
            try await localStore.writeFund(fund)
            try await store.migrateToICloudIfNeeded()

            // Edit local config & entries so mergeOfflineChanges writes both config and TSV.
            let cloudConfigURL = cloud.appending(path: "\(id).json", directoryHint: .notDirectory)
            let originalCloudConfigBytes = try Data(contentsOf: cloudConfigURL)
            fund.config.target_apy = 0.45
            fund.entries.append(entry("2025-02-01", 99))
            try await localStore.writeFund(fund)

            observation.armSwapOnSecondFileExists()
            do {
                try await store.migrateToICloudIfNeeded()
                XCTFail("Expected mergeOfflineChanges to fail when TSV target is blocked")
            } catch {}
            XCTAssertEqual(try Data(contentsOf: cloudConfigURL), originalCloudConfigBytes)
            XCTAssertTrue(observation.stagePathsTouched.isEmpty)
        }
    }
}

/// Lock-backed control shared by the test and the actor-owned FileManager.
private final class StageICloudTestControl: Sendable {
    private struct State {
        var stagePaths: [String] = []
        var swapArmed = false
        var seenCount = 0
        var conflictMutation: (target: URL, bytes: Data)?
        var didMutateConflictSource = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var stagePathsTouched: [String] {
        state.withLock { $0.stagePaths }
    }

    func armSwapOnSecondFileExists() {
        state.withLock {
            $0.swapArmed = true
            $0.seenCount = 0
        }
    }

    func armConflictMutation(target: URL, bytes: Data) {
        state.withLock { value in
            value.conflictMutation = (target, bytes)
            value.didMutateConflictSource = false
        }
    }

    var didMutateConflictSource: Bool {
        state.withLock { $0.didMutateConflictSource }
    }

    func takeConflictMutation() -> (target: URL, bytes: Data)? {
        state.withLock { value in
            let pending = value.conflictMutation
            value.conflictMutation = nil
            return pending
        }
    }

    func recordConflictMutation() {
        state.withLock { $0.didMutateConflictSource = true }
    }

    func recordFileExistsAndShouldSwap() -> Bool {
        state.withLock { value in
            guard value.swapArmed else { return false }
            value.seenCount += 1
            return value.seenCount == 2
        }
    }

    func recordIfStage(_ path: String) {
        if path.hasSuffix(".stage") {
            state.withLock { $0.stagePaths.append(path) }
        }
    }
}

private final class StageAndBlockICloudFileManager: LocalDocumentsFileManager {
    private let blockedSuffix: String?
    private let hideFromListingSuffix: String?
    private let swapToDirectoryOnSecondFileExistsSuffix: String?
    private let observation: StageICloudTestControl

    init(
        localDocuments: URL,
        observation: StageICloudTestControl,
        blockedSuffix: String? = nil,
        hideFromListingSuffix: String? = nil,
        swapToDirectoryOnSecondFileExistsSuffix: String? = nil
    ) {
        self.observation = observation
        self.blockedSuffix = blockedSuffix
        self.hideFromListingSuffix = hideFromListingSuffix
        self.swapToDirectoryOnSecondFileExistsSuffix = swapToDirectoryOnSecondFileExistsSuffix
        super.init(localDocuments: localDocuments)
    }

    override func createDirectory(
        at url: URL,
        withIntermediateDirectories createIntermediates: Bool,
        attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
        guard url.deletingLastPathComponent().lastPathComponent.hasPrefix("conflict-") else { return }
        if let mutation = observation.takeConflictMutation() {
            try mutation.bytes.write(to: mutation.target, options: .atomic)
            observation.recordConflictMutation()
        }
    }

    override func contentsOfDirectory(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        let items = try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        guard let hideFromListingSuffix else { return items }
        return items.filter { !$0.path(percentEncoded: false).hasSuffix(hideFromListingSuffix) }
    }

    override func fileExists(atPath path: String) -> Bool {
        if let blockedSuffix, path.hasSuffix(blockedSuffix) { return false }
        if let suffix = swapToDirectoryOnSecondFileExistsSuffix, path.hasSuffix(suffix) {
            if observation.recordFileExistsAndShouldSwap() {
                let url = URL(fileURLWithPath: path)
                try? super.removeItem(at: url)
                try? super.createDirectory(at: url, withIntermediateDirectories: true)
                return false
            }
        }
        return super.fileExists(atPath: path)
    }

    override func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
        observation.recordIfStage(path)
        try super.setAttributes(attributes, ofItemAtPath: path)
    }

    override func removeItem(at URL: URL) throws {
        observation.recordIfStage(URL.path(percentEncoded: false))
        try super.removeItem(at: URL)
    }

    override func removeItem(atPath path: String) throws {
        observation.recordIfStage(path)
        try super.removeItem(atPath: path)
    }

    override func createFile(atPath path: String, contents data: Data?, attributes attr: [FileAttributeKey: Any]? = nil) -> Bool {
        observation.recordIfStage(path)
        return super.createFile(atPath: path, contents: data, attributes: attr)
    }
}

private final class MigrationFileCounts: Sendable {
    private struct State {
        var list = 0
        var fileExists = 0
        var contents = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var list: Int { state.withLock { $0.list } }
    var fileExists: Int { state.withLock { $0.fileExists } }
    var contents: Int { state.withLock { $0.contents } }

    func recordList() { state.withLock { $0.list += 1 } }
    func recordFileExists() { state.withLock { $0.fileExists += 1 } }
    func recordContents() { state.withLock { $0.contents += 1 } }
    func reset() { state.withLock { $0 = State() } }
}

private final class MigrationCountingFileManager: LocalDocumentsFileManager {
    let counts: MigrationFileCounts

    init(localDocuments: URL, counts: MigrationFileCounts) {
        self.counts = counts
        super.init(localDocuments: localDocuments)
    }

    override func contentsOfDirectory(at url: URL,
                                      includingPropertiesForKeys keys: [URLResourceKey]?,
                                      options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
        counts.recordList()
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }

    override func fileExists(atPath path: String) -> Bool {
        counts.recordFileExists()
        return super.fileExists(atPath: path)
    }

    override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
        counts.recordFileExists()
        return super.fileExists(atPath: path, isDirectory: isDirectory)
    }

    override func contents(atPath path: String) -> Data? {
        counts.recordContents()
        return super.contents(atPath: path)
    }
}

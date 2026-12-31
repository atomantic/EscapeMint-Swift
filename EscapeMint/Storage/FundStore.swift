import CryptoKit
import Foundation
import os
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Type-safe model of the single-file backup JSON shared with the web app.
///
/// The on-disk shape must stay byte-compatible with the web app's `BackupData`
/// (`packages/storage/src/backup.ts`): `version` ("1.0.0"), `backup_date` (ISO-8601),
/// `funds`, `platforms` (null), `totals_snapshot` (null), `scrape_archives` ({}).
/// The web app's `normalizeBackupData` also tolerates the older `{ version: 1, exported }`
/// shape, but we always write the canonical string-versioned form.
struct BackupDocument: Codable {
    var version: String
    var backup_date: String
    var funds: [BackupFund]
    /// Always emitted as JSON `null`/`{}` — the native app does not manage these web-only
    /// sections, but the keys are written so the on-disk file stays byte-compatible with the
    /// web app's exports. Encoded explicitly (never omitted) to preserve key presence.
    var platforms: JSONNull
    var totals_snapshot: JSONNull
    var scrape_archives: [String: JSONNull]

    init(funds: [BackupFund], backupDate: String) {
        self.version = "1.0.0"
        self.backup_date = backupDate
        self.funds = funds
        self.platforms = JSONNull()
        self.totals_snapshot = JSONNull()
        self.scrape_archives = [:]
    }

    // Decoding tolerates the older `{ version: 1, exported }` shape and absent
    // platforms/totals/archives (mirrors the web app's `normalizeBackupData`).
    enum CodingKeys: String, CodingKey {
        case version, backup_date, exported, funds, platforms, totals_snapshot, scrape_archives
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // version may be a string ("1.0.0") or the legacy numeric 1.
        if let v = try? c.decode(String.self, forKey: .version) {
            version = v
        } else if let n = try? c.decode(Int.self, forKey: .version) {
            version = n == 1 ? "1.0.0" : String(n)
        } else {
            version = "1.0.0"
        }
        backup_date = (try? c.decode(String.self, forKey: .backup_date))
            ?? (try? c.decode(String.self, forKey: .exported))
            ?? ""
        funds = try c.decode([BackupFund].self, forKey: .funds)
        platforms = JSONNull()
        totals_snapshot = JSONNull()
        scrape_archives = [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(backup_date, forKey: .backup_date)
        try c.encode(funds, forKey: .funds)
        try c.encode(platforms, forKey: .platforms)
        try c.encode(totals_snapshot, forKey: .totals_snapshot)
        try c.encode(scrape_archives, forKey: .scrape_archives)
    }
}

/// A single fund inside a backup. `config` carries the same `__`-prefixed metadata keys
/// as the per-fund on-disk JSON (see `FundConfig.CodingKeys`), so it round-trips through
/// `FundConfig` without a lossy `[String: Any]` detour.
struct BackupFund: Codable {
    var id: String
    var platform: String
    var ticker: String
    var config: FundConfig
    var entries: [FundEntry]
}

/// Encodes as JSON `null`, decodes from `null` or absent. Lets `BackupDocument` emit the
/// web-app's `platforms: null` / `totals_snapshot: null` keys without an `Any` payload.
struct JSONNull: Codable {
    init() {}
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard container.decodeNil() else {
            throw DecodingError.typeMismatch(
                JSONNull.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Expected null")
            )
        }
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encodeNil()
    }
}

/// Distinguishes whether a staged import came from a single JSON backup file or a folder of fund pairs.
enum ImportSourceKind: Equatable, Sendable {
    case backupJSON
    case folder
}

/// Describes a fund or file that could not be staged or written during import.
struct SkippedImportFund: Sendable, Equatable {
    let id: String
    let reason: String
}

/// Structured outcome of a folder or JSON backup import, including any partial failures.
struct PortfolioImportResult: Sendable, Equatable {
    let importedCount: Int
    let skippedFunds: [SkippedImportFund]
    /// Exact fund IDs whose on-disk writes succeeded (in commit order).
    /// Empty when a `FundStoreProtocol` fake does not populate it.
    let committedFundIDs: [String]
    /// Validated `FundData` payloads for committed funds when available so
    /// `FundDataStore` can hydrate memory directly without re-reading disk.
    let committedFunds: [FundData]?

    init(
        importedCount: Int,
        skippedFunds: [SkippedImportFund],
        committedFundIDs: [String] = [],
        committedFunds: [FundData]? = nil
    ) {
        self.importedCount = importedCount
        self.skippedFunds = skippedFunds
        self.committedFundIDs = committedFundIDs
        self.committedFunds = committedFunds
    }

    var hasPartialFailures: Bool { !skippedFunds.isEmpty }
    var skippedFundIDs: [String] { skippedFunds.map(\.id) }
}

/// A single validated fund ready to be written to disk without re-parsing or re-encoding.
struct StagedBackupFund: Sendable, Equatable {
    let id: String
    let configData: Data
    let tsvData: Data
    /// Normalized in-memory `FundData` produced during preflight validation so
    /// `FundDataStore` can hydrate directly after commit without re-reading disk.
    let fundData: FundData?

    init(
        id: String,
        configData: Data,
        tsvData: Data,
        fundData: FundData? = nil
    ) {
        self.id = id
        self.configData = configData
        self.tsvData = tsvData
        self.fundData = fundData
    }
}

/// Validated import payload staged once during preflight and reused on commit.
struct PreparedBackupImport: Sendable, Equatable {
    let sourceURL: URL
    let sourceKind: ImportSourceKind
    let funds: [StagedBackupFund]
    let skippedItems: [SkippedImportFund]

    init(
        sourceURL: URL,
        sourceKind: ImportSourceKind = .backupJSON,
        funds: [StagedBackupFund],
        skippedItems: [SkippedImportFund] = []
    ) {
        self.sourceURL = sourceURL
        self.sourceKind = sourceKind
        self.funds = funds
        self.skippedItems = skippedItems
    }

    var fundCount: Int { funds.count }
    var skippedCount: Int { skippedItems.count }
}

/// Result of a batch `updateHistoryCaches` call. Separates funds whose on-disk
/// config was updated from per-fund I/O failures so callers can apply successful
/// writes in one pass and report errors without aborting remaining funds.
struct HistoryCacheBatchResult: Sendable {
    struct Failure: Sendable {
        let fundId: String
        let error: any Error
    }

    var writtenFundIds: Set<String> = []
    var failures: [Failure] = []
}

/// The disk-I/O surface `FundDataStore` depends on, extracted so the in-memory
/// store can be unit-tested against a fake instead of the real `FundStore.shared`
/// singleton (issue #72, complements the directory-resolver seam from #47).
///
/// Structured record for a fund that was edited both on this device and in iCloud
/// when the changes could not be combined automatically.
struct SyncConflictRecord: Identifiable, Equatable, Sendable {
    let id: UUID
    let fundId: String
    let displayLabel: String
    let backupFolderURL: URL
    let timestamp: Date

    init(
        id: UUID = UUID(),
        fundId: String,
        displayLabel: String,
        backupFolderURL: URL,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.fundId = fundId
        self.displayLabel = displayLabel
        self.backupFolderURL = backupFolderURL
        self.timestamp = timestamp
    }

    nonisolated static func displayLabel(platform: String, ticker: String) -> String {
        let cleanTicker = ticker.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTicker.isEmpty && !cleanPlatform.isEmpty {
            return "\(cleanTicker.uppercased()) (\(cleanPlatform.capitalized))"
        }
        if !cleanTicker.isEmpty {
            return cleanTicker.uppercased()
        }
        if !cleanPlatform.isEmpty {
            return cleanPlatform.capitalized
        }
        return "Fund"
    }

    nonisolated static func displayLabel(forFundId fundId: String) -> String {
        let trimmed = fundId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Fund" }
        if let dash = trimmed.firstIndex(of: "-") {
            let platform = String(trimmed[..<dash])
            let ticker = String(trimmed[trimmed.index(after: dash)...])
            if !platform.isEmpty && !ticker.isEmpty {
                return displayLabel(platform: platform, ticker: ticker)
            }
        }
        return trimmed.uppercased()
    }
}

/// Covers exactly the members `FundDataStore` invokes: the iCloud lifecycle, the
/// load/reload reads, and every mutation it persists. `nonisolated` members mirror
/// `FundStore`'s nonisolated declarations so they can be called from the detached
/// load tasks (`isICloud`, `readAllFundConfigs`, `readFundEntries`) without a hop
/// back onto the actor. The protocol is `Sendable` so `FundDataStore` (a
/// `@MainActor` type) can hold it and capture it in those detached tasks.
protocol FundStoreProtocol: Sendable {
    nonisolated var isICloud: Bool { get }

    /// Decide where fund files live (iCloud container or local Documents). Must
    /// complete before any fund file is read or written; see `FundStore`.
    func resolveStorageLocation() async
    func hasICloudAccount() async -> Bool
    func retryICloudIfNeeded(maxAttempts: Int, delay: Duration) async -> Bool
    func migrateToICloudIfNeeded() async throws
    /// Funds changed both on this device and in iCloud that the migration couldn't combine.
    /// iCloud's version is in use and both are saved in Backups. Clears the list.
    func takeSyncConflicts() async -> [SyncConflictRecord]

    nonisolated func readAllFundConfigs() throws -> FundConfigListing
    nonisolated func readAllFundConfigsAsync() async throws -> FundConfigListing
    /// `nil` when the TSV is missing, not downloaded, or unreadable; `[]` only for a
    /// readable header-only file. Callers must never treat `nil` as an empty fund (#157).
    nonisolated func readFundEntries(id: String) -> [FundEntry]?
    nonisolated func requestPendingICloudDownloads()
    /// True when both files of a fund are on this device and up to date, so a fund
    /// that still can't be read is damaged rather than waiting for a download.
    nonisolated func hasDownloadedFundFiles(id: String) -> Bool
    /// JSON-driven discovery used by `FundDataStore.reload()`; see `FundDirectorySnapshot`.
    func readFundDirectory() async throws -> FundDirectorySnapshot
    /// Targeted off-actor read of only the specified fund IDs.
    func readFunds(ids: Set<String>) async throws -> [String: FundReadResult]

    /// Persist a complete fund pair. Refuses to replace a TSV that still holds entries
    /// (or can't be read) with an empty entry list unless `allowClearingEntries` is set.
    func writeFund(_ fund: FundData, allowClearingEntries: Bool) async throws
    func writeFunds(_ funds: [FundData]) async throws
    func renameFund(from oldId: String, to newFund: FundData) async throws
    func renameFunds(_ edits: [(oldId: String, newFund: FundData)]) async throws
    func appendEntry(fundId: String, entry: FundEntry) async throws
    func appendEntries(_ writes: [(fundId: String, entry: FundEntry)]) async throws
    /// Replace a fund's entries; an empty list over a non-empty or unreadable TSV is
    /// refused unless `allowClearingEntries` is set (deleting the last entry).
    func replaceEntries(fundId: String, entries: [FundEntry], allowClearingEntries: Bool) async throws
    func replaceEntries(_ writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)]) async throws
    @discardableResult
    func updateConfig(fundId: String, config: FundConfig) async throws -> Bool
    /// Actor-owned, status-only read-modify-write against the latest on-disk config JSON.
    /// Preserves all other on-disk fields (including concurrently persisted `history_cache`
    /// or `chart_bounds`) and only writes when the on-disk status matches `expected`
    /// (when specified). Returns the committed config on `.updated`.
    func updateFundStatus(
        fundId: String,
        expected: FundStatus?,
        to status: FundStatus
    ) async throws -> FundStatusUpdateResult
    @discardableResult
    func updateHistoryCache(fundId: String, cache: FundHistoryCache?) async throws -> Bool
    func updateHistoryCaches(_ updates: [(fundId: String, cache: FundHistoryCache?)]) async -> HistoryCacheBatchResult
    func deleteFund(id: String) async throws
    func deletePlatform(named platform: String) async throws -> Int
    func backupFund(id: String) async throws -> URL

    // Bulk import/export and test-data operations the FundDataStore facade
    // delegates to (views call FundDataStore, which routes through this store).
    func dataStats() async -> FundStore.DataStats
    func testFundCount() async -> Int
    func existingFundIDs() async throws -> Set<String>
    func prepareDirectoryImport(from sourceDir: URL) async throws -> PreparedBackupImport
    func importFromDirectory(_ sourceDir: URL) async throws -> Int
    func importFromDirectoryWithResult(_ sourceDir: URL) async throws -> PortfolioImportResult
    func backupJSONFundCount(_ jsonURL: URL) async throws -> Int
    func prepareBackupImport(from jsonURL: URL) async throws -> PreparedBackupImport
    func importPreparedBackup(_ prepared: PreparedBackupImport) async throws -> Int
    func importPreparedBackupWithResult(_ prepared: PreparedBackupImport) async throws -> PortfolioImportResult
    func replaceAllFunds(from prepared: PreparedBackupImport) async throws -> Int
    func replaceAllFundsWithResult(from prepared: PreparedBackupImport) async throws -> PortfolioImportResult
    func importFromBackupJSON(_ jsonURL: URL) async throws -> Int
    func importFromBackupJSONWithResult(_ jsonURL: URL) async throws -> PortfolioImportResult
    func replaceAllFundsFromBackupJSON(_ jsonURL: URL) async throws -> Int
    func replaceAllFundsFromBackupJSONWithResult(_ jsonURL: URL) async throws -> PortfolioImportResult
    func exportToBackupJSON() async throws -> URL
    func backupAndClearFunds() async throws -> (count: Int, backupURL: URL?)
    func loadTestData() async throws -> Int
    func deleteTestFunds() async throws -> Int
}

extension FundStoreProtocol {
    /// Write a fund without permission to clear an existing non-empty history.
    func writeFund(_ fund: FundData) async throws {
        try await writeFund(fund, allowClearingEntries: false)
    }

    func replaceEntries(fundId: String, entries: [FundEntry]) async throws {
        try await replaceEntries(fundId: fundId, entries: entries, allowClearingEntries: false)
    }

    func writeFunds(_ funds: [FundData]) async throws {
        var firstError: (any Error)?
        for fund in funds {
            do { try await writeFund(fund) }
            catch { if firstError == nil { firstError = error } }
        }
        if let firstError { throw firstError }
    }

    /// Default composition keeps test/injected stores source-compatible. The
    /// production actor overrides this with one non-suspending actor operation.
    func renameFund(from oldId: String, to newFund: FundData) async throws {
        try await writeFund(newFund)
        if oldId != newFund.id {
            try await deleteFund(id: oldId)
        }
    }

    func renameFunds(_ edits: [(oldId: String, newFund: FundData)]) async throws {
        for edit in edits {
            try await renameFund(from: edit.oldId, to: edit.newFund)
        }
    }

    /// Default composition keeps injected stores source-compatible. FundStore
    /// overrides this so the complete logical batch occupies one actor turn.
    func appendEntries(_ writes: [(fundId: String, entry: FundEntry)]) async throws {
        for write in writes {
            try await appendEntry(fundId: write.fundId, entry: write.entry)
        }
    }

    /// Default composition keeps injected stores source-compatible. FundStore
    /// overrides this so the complete logical batch occupies one actor turn.
    func replaceEntries(_ writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)]) async throws {
        for write in writes {
            try await replaceEntries(
                fundId: write.fundId,
                entries: write.entries,
                allowClearingEntries: write.allowClearingEntries
            )
        }
    }

    /// Default composition keeps existing `FundStoreProtocol` fakes source-compatible.
    /// `FundStore` overrides this so all history-cache updates run in one actor turn.
    func updateHistoryCaches(_ updates: [(fundId: String, cache: FundHistoryCache?)]) async -> HistoryCacheBatchResult {
        var result = HistoryCacheBatchResult()
        for update in updates {
            guard !Task.isCancelled else { break }
            do {
                if try await updateHistoryCache(fundId: update.fundId, cache: update.cache) {
                    result.writtenFundIds.insert(update.fundId)
                }
            } catch {
                result.failures.append(.init(fundId: update.fundId, error: error))
            }
        }
        return result
    }

    /// Default implementation keeps existing `FundStoreProtocol` fakes source-compatible.
    /// `FundStore` overrides this to overlap config reads across bounded parallel workers.
    nonisolated func readAllFundConfigsAsync() async throws -> FundConfigListing {
        try readAllFundConfigs()
    }

    /// Default implementation keeps existing `FundStoreProtocol` fakes source-compatible.
    /// `FundStore` overrides this to read only the requested files off-actor.
    func readFunds(ids: Set<String>) async throws -> [String: FundReadResult] {
        guard !ids.isEmpty else { return [:] }
        let directory = try await readFundDirectory()
        let loadedById = Dictionary(directory.funds.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let pendingById = Dictionary(directory.pending.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var results: [String: FundReadResult] = [:]
        results.reserveCapacity(ids.count)
        for id in ids {
            if let fund = loadedById[id] {
                results[id] = .loaded(fund)
            } else if let pending = pendingById[id] {
                results[id] = .pendingTSV(pending)
            } else if directory.unavailableIDs.contains(id) {
                results[id] = .unavailableConfig
            } else {
                results[id] = .missing
            }
        }
        return results
    }

    /// Default implementations keep existing `FundStoreProtocol` fakes source-compatible.
    /// `FundStore` overrides these to stage once and commit directly from memory.
    func existingFundIDs() async throws -> Set<String> {
        let listing = try readAllFundConfigs()
        return Set(listing.configs.map(\.id))
    }

    func prepareDirectoryImport(from sourceDir: URL) async throws -> PreparedBackupImport {
        PreparedBackupImport(sourceURL: sourceDir, sourceKind: .folder, funds: [])
    }

    func importFromDirectoryWithResult(_ sourceDir: URL) async throws -> PortfolioImportResult {
        PortfolioImportResult(importedCount: try await importFromDirectory(sourceDir), skippedFunds: [])
    }

    func prepareBackupImport(from jsonURL: URL) async throws -> PreparedBackupImport {
        let count = try await backupJSONFundCount(jsonURL)
        let placeholderFunds = (0..<count).map { index in
            StagedBackupFund(id: "fund-\(index)", configData: Data(), tsvData: Data())
        }
        return PreparedBackupImport(sourceURL: jsonURL, funds: placeholderFunds)
    }

    func importPreparedBackup(_ prepared: PreparedBackupImport) async throws -> Int {
        try await importFromBackupJSON(prepared.sourceURL)
    }

    func importPreparedBackupWithResult(_ prepared: PreparedBackupImport) async throws -> PortfolioImportResult {
        PortfolioImportResult(importedCount: try await importPreparedBackup(prepared), skippedFunds: [])
    }

    func replaceAllFunds(from prepared: PreparedBackupImport) async throws -> Int {
        try await replaceAllFundsFromBackupJSON(prepared.sourceURL)
    }

    func replaceAllFundsWithResult(from prepared: PreparedBackupImport) async throws -> PortfolioImportResult {
        PortfolioImportResult(importedCount: try await replaceAllFunds(from: prepared), skippedFunds: [])
    }

    func importFromBackupJSONWithResult(_ jsonURL: URL) async throws -> PortfolioImportResult {
        PortfolioImportResult(importedCount: try await importFromBackupJSON(jsonURL), skippedFunds: [])
    }

    func replaceAllFundsFromBackupJSONWithResult(_ jsonURL: URL) async throws -> PortfolioImportResult {
        PortfolioImportResult(importedCount: try await replaceAllFundsFromBackupJSON(jsonURL), skippedFunds: [])
    }
}

extension FundStore: FundStoreProtocol {}

/// Outcome of an actor-owned, status-only read-modify-write on a fund's config JSON.
enum FundStatusUpdateResult: Sendable, Equatable {
    /// The on-disk config matched `expected` (when specified), was updated with the
    /// requested status while preserving all other on-disk fields, and was written
    /// atomically. Carries the exact committed config.
    case updated(FundConfig)
    /// The on-disk status did not match `expected`; no write occurred.
    case statusMismatch(current: FundConfig)
    /// Neither `{fundId}.json` nor `{fundId}.tsv` (nor iCloud placeholders) exist yet.
    case missing
}

/// Result of reading a single fund pair (`{id}.json` + `{id}.tsv`) from storage.
/// Mirrors the four states `FundDirectorySnapshot` distinguishes on a full scan.
enum FundReadResult: Sendable {
    /// Both config and TSV were read cleanly.
    case loaded(FundData)
    /// Config was read cleanly, but TSV is missing, evicted, or unreadable.
    case pendingTSV(FundData)
    /// At least one file or iCloud placeholder exists for this ID, but config is unreadable/missing.
    case unavailableConfig
    /// Neither file nor iCloud placeholder exists for this ID (deleted on disk).
    case missing
}

/// A missing or unreadable config cannot supply a platform or ticker, but its
/// filename still reserves the ID and prevents an incomplete backup.
struct FundConfigListing: Sendable {
    var configs: [FundData]
    var unavailableIDs: Set<String> = []
}

struct FundDirectorySnapshot: Sendable {
    var unavailableIDs: Set<String> = []
    var funds: [FundData] = []
    /// Config-only funds (`entries` is empty and meaningless) waiting for their TSV.
    var pending: [FundData] = []

    /// Split config-only funds by whether their entries could be read.
    static func scan(_ listing: FundConfigListing, readEntries: (String) -> [FundEntry]?) -> FundDirectorySnapshot {
        var snapshot = FundDirectorySnapshot(unavailableIDs: listing.unavailableIDs)
        for var fund in listing.configs {
            if let entries = readEntries(fund.id) {
                fund.entries = entries
                snapshot.funds.append(fund)
            } else {
                snapshot.pending.append(fund)
            }
        }
        return snapshot
    }
}

actor FundStore {
    static let shared = FundStore()

    private let fileManager: FileManager
    /// Root for every automatic safety backup (pre-clear JSON, per-fund copies).
    /// Always local, never the iCloud container, so a backup survives an iCloud
    /// wipe and is reachable from the Files app (`UIFileSharingEnabled`).
    nonisolated let backupsDirectory: URL
    /// True when this store must never consult iCloud (simulator, `-skipICloud`,
    /// `-loadTestData`, or a test store pinned to an explicit directory).
    private let skipICloud: Bool
    /// Returns the ubiquity container URL. Production wraps
    /// `url(forUbiquityContainerIdentifier:)`, which can block for seconds, so it is
    /// only ever invoked from actor-isolated code (never the main thread).
    private let ubiquityURLProvider: @Sendable () -> URL?
    /// Set once `resolveStorageLocation()` has run. Until then `fundsDirectory`
    /// is the unverified local fallback and no fund file may be touched.
    private var hasResolvedStorage: Bool
    private static let iCloudContainerId = "iCloud.net.shadowpuppet.EscapeMint"
    private static let logger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "FundStore")
    private static let backupDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        return df
    }()

    /// Thread-safe backup timestamp formatter for nonisolated export paths so
    /// concurrent backup writes never share mutable `DateFormatter` state.
    private nonisolated static func makeBackupTimestamp(from date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }

    // Thread-safe directory state. It starts as the unresolved local fallback, is set
    // once by `resolveStorageLocation()`, and may flip to iCloud once more during
    // `retryICloudIfNeeded()`. Every change happens inside the actor. But view bodies
    // and nonisolated readers access it off-actor, so the underlying storage is guarded
    // by a lock rather than `nonisolated(unsafe)`. Computed-property accessors keep the
    // original call-site syntax unchanged.
    // Internal (not private) so storage-fallback tests can assert the resolved branch.
    struct DirectoryState: Sendable {
        var fundsDirectory: URL
        var isICloud: Bool
        var mutationGeneration: UInt64 = 0
        var activeMutations: Int = 0
    }
    private struct ScanFence: Equatable, Sendable {
        let fundsDirectory: URL
        let mutationGeneration: UInt64
    }
    private nonisolated let stateLock: OSAllocatedUnfairLock<DirectoryState>
    private nonisolated static let directoryMutationLocks = OSAllocatedUnfairLock<[String: NSLock]>(initialState: [:])
    private var isHoldingDirectoryMutationLock = false

    private nonisolated static func directoryLock(for directory: URL) -> NSLock {
        let key = directory.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        return directoryMutationLocks.withLock { locks in
            if let existing = locks[key] {
                return existing
            }
            let lock = NSLock()
            locks[key] = lock
            return lock
        }
    }

    private nonisolated static func lockDirectoryDescriptor(at directory: URL) -> Int32 {
        let path = directory.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return -1 }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            _ = close(fd)
            return -1
        }
        return fd
    }

    private nonisolated static func unlockDirectoryDescriptor(_ fd: Int32) {
        guard fd >= 0 else { return }
        _ = flock(fd, LOCK_UN)
        _ = close(fd)
    }

    nonisolated var fundsDirectory: URL {
        stateLock.withLock { $0.fundsDirectory }
    }
    nonisolated var isICloud: Bool {
        stateLock.withLock { $0.isICloud }
    }

    private func withStorageMutation<T>(_ body: () throws -> T) rethrows -> T {
        let acquiredSharedLock: (lock: NSLock, fd: Int32)?
        if !isHoldingDirectoryMutationLock {
            let dir = fundsDirectory
            let lock = Self.directoryLock(for: dir)
            lock.lock()
            let fd = Self.lockDirectoryDescriptor(at: dir)
            isHoldingDirectoryMutationLock = true
            acquiredSharedLock = (lock, fd)
        } else {
            acquiredSharedLock = nil
        }
        stateLock.withLock {
            $0.activeMutations += 1
            $0.mutationGeneration &+= 1
        }
        defer {
            stateLock.withLock {
                $0.activeMutations -= 1
                $0.mutationGeneration &+= 1
            }
            if let acquired = acquiredSharedLock {
                isHoldingDirectoryMutationLock = false
                Self.unlockDirectoryDescriptor(acquired.fd)
                acquired.lock.unlock()
            }
        }
        return try body()
    }

    private func captureStableScanFence() -> ScanFence {
        resolveStorageLocation()
        return stateLock.withLock {
            ScanFence(fundsDirectory: $0.fundsDirectory, mutationGeneration: $0.mutationGeneration)
        }
    }

    private nonisolated func isScanFenceValid(_ fence: ScanFence) -> Bool {
        stateLock.withLock { state in
            state.activeMutations == 0
                && state.fundsDirectory == fence.fundsDirectory
                && state.mutationGeneration == fence.mutationGeneration
        }
    }
    nonisolated static var shouldUseLocalStorageOnly: Bool {
        let args = CommandLine.arguments
        if args.contains("-loadTestData") || args.contains("-skipICloud") {
            return true
        }
        #if targetEnvironment(simulator)
        return !args.contains("-useICloudInSimulator")
        #else
        return false
        #endif
    }

    /// Fund identifiers become file names, so keep the acceptance rule in one place.
    /// Preserve legacy names (including spaces and Unicode) while rejecting path
    /// components and separators, so an upgrade never hides existing portfolios.
    nonisolated static func isSafeFundID(_ id: String) -> Bool {
        guard !id.isEmpty, id != ".", id != ".." else { return false }
        return !id.contains("/") && !id.contains("\\") && !id.contains("\0")
    }

    private func requireSafeFundID(_ id: String) throws {
        guard Self.isSafeFundID(id) else {
            throw NSError(domain: "FundStore", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid fund identifier"])
        }
    }

    /// Create a directory, logging a warning on failure instead of silently swallowing it.
    /// Control flow is unchanged from the previous `try?` calls — this only makes the
    /// failure observable (the caller still proceeds with the resolved directory).
    private static func createDirectoryLoggingFailure(_ fm: FileManager, at url: URL) {
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            logger.warning("⚠️ failed to create directory \(url.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Resolve the funds directory and whether it lives in iCloud.
    ///
    /// Pure with respect to its inputs — it does file I/O via `fm` and reads the iCloud
    /// container URL via `ubiquityURLProvider`, but takes no global state — so tests can
    /// drive every branch (iCloud works / container present-but-inaccessible / URL nil /
    /// iCloud skipped) by injecting a temp FileManager and a fake provider. The production
    /// `init()` wires in the real `FileManager.url(forUbiquityContainerIdentifier:)`.
    ///
    /// Branch behavior (gotcha catalogue #4): a non-nil ubiquity URL is NOT proof the
    /// container is usable, so we verify accessibility with `createDirectory` THEN
    /// `contentsOfDirectory` in a do/catch and fall back to local Documents (never temp)
    /// when that verification fails. Temp is only ever used as a last resort when even the
    /// local Documents directory is unavailable.
    static func resolveDirectoryState(
        fm: FileManager,
        skipICloud: Bool,
        ubiquityURLProvider: () -> URL?
    ) -> DirectoryState {
        // Local fallback: prefer Documents/funds, drop to temp/funds only if Documents
        // is unavailable. Shared by every non-iCloud branch.
        func localFallback() -> URL {
            if fm.urls(for: .documentDirectory, in: .userDomainMask).isEmpty {
                logger.warning("⚠️ documentDirectory unavailable, using temp directory")
            }
            let funds = localFallbackDirectory(fm)
            createDirectoryLoggingFailure(fm, at: funds)
            return funds
        }

        guard !skipICloud else {
            return DirectoryState(fundsDirectory: localFallback(), isICloud: false)
        }

        guard let iCloudURL = ubiquityURLProvider() else {
            // iCloud URL returned nil — may be temporarily unavailable (e.g. after reboot).
            // A deferred recovery retry runs once the UI is up.
            logger.info("⚠️ iCloud unavailable at init, will retry during load")
            return DirectoryState(fundsDirectory: localFallback(), isICloud: false)
        }

        if let funds = verifiedICloudFundsDirectory(fm, containerURL: iCloudURL) {
            logger.info("☁️ using iCloud: \(funds.path(percentEncoded: false), privacy: .public)")
            return DirectoryState(fundsDirectory: funds, isICloud: true)
        }
        logger.warning("⚠️ iCloud container exists but inaccessible, using local")
        return DirectoryState(fundsDirectory: localFallback(), isICloud: false)
    }

    /// `Documents/funds` (or `tmp/funds` when Documents is unavailable). Pure path
    /// computation — creates nothing — so the cheap initializer can use it.
    private static func localBackupsDirectory(_ fm: FileManager) -> URL {
        let root = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return root.appending(path: "Backups", directoryHint: .isDirectory)
    }

    private static func localFallbackDirectory(_ fm: FileManager) -> URL {
        let root = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return root.appending(path: "funds", directoryHint: .isDirectory)
    }

    /// Return the container's `Documents/funds` directory if it can actually be used.
    ///
    /// Critical (gotcha #4): a non-nil ubiquity URL only means the entitlement is
    /// configured, not that the directory is usable. Verify by creating it AND listing it.
    private static func verifiedICloudFundsDirectory(_ fm: FileManager, containerURL: URL) -> URL? {
        let funds = containerURL.appending(path: "Documents/funds", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: funds, withIntermediateDirectories: true)
            _ = try fm.contentsOfDirectory(at: funds, includingPropertiesForKeys: nil)
            return funds
        } catch {
            // iCloud container exists but isn't accessible (e.g. permission denied)
            logger.warning("⚠️ iCloud container present but inaccessible: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Production store. Deliberately cheap: `FundStore.shared` is first touched from
    /// the main thread while SwiftUI builds the first frame, so this makes no iCloud or
    /// file-system call. The ubiquity lookup happens later in `resolveStorageLocation()`.
    private init() {
        #if DEBUG
        // Unit tests must inject `FundStore(fundsDirectory:)` with a temp directory;
        // the production store would touch the developer's real portfolio.
        assert(!RuntimeEnvironment.isRunningUnitTests,
               "FundStore.shared used under XCTest; inject FundStore(fundsDirectory:) instead")
        #endif
        // Simulator iCloud container directory creation can hang indefinitely.
        // Use local storage for normal simulator runs; pass -useICloudInSimulator
        // when intentionally testing iCloud behavior.
        self.init(
            fileManager: .default,
            skipICloud: Self.shouldUseLocalStorageOnly,
            ubiquityURLProvider: {
                FileManager.default.url(forUbiquityContainerIdentifier: Self.iCloudContainerId)
            }
        )
    }

    /// Unresolved store with injectable iCloud seams. Starts on the local fallback
    /// (`isICloud == false`) without touching the ubiquity container or creating any
    /// directory; call `resolveStorageLocation()` before reading or writing funds.
    init(fileManager: FileManager, skipICloud: Bool, ubiquityURLProvider: @escaping @Sendable () -> URL?,
         backupsDirectory: URL? = nil) {
        self.fileManager = fileManager
        self.backupsDirectory = backupsDirectory ?? Self.localBackupsDirectory(fileManager)
        self.skipICloud = skipICloud
        self.ubiquityURLProvider = ubiquityURLProvider
        hasResolvedStorage = false
        stateLock = OSAllocatedUnfairLock(initialState: DirectoryState(
            fundsDirectory: Self.localFallbackDirectory(fileManager), isICloud: false
        ))
    }

    /// Isolated filesystem seam for recovery tests; never changes the shared store.
    /// The directory is fixed, so the store counts as resolved and never consults iCloud.
    /// `backupsDirectory` defaults to a `Backups` sibling of `fundsDirectory`.
    init(fundsDirectory: URL, isICloud: Bool = false, fileManager: FileManager = .default,
         backupsDirectory: URL? = nil) {
        self.fileManager = fileManager
        self.backupsDirectory = backupsDirectory
            ?? fundsDirectory.deletingLastPathComponent().appending(path: "Backups", directoryHint: .isDirectory)
        skipICloud = true
        ubiquityURLProvider = { nil }
        hasResolvedStorage = true
        stateLock = OSAllocatedUnfairLock(initialState: DirectoryState(
            fundsDirectory: fundsDirectory, isICloud: isICloud
        ))
    }

    /// Resolve the funds directory: look up the ubiquity container, verify it with
    /// `createDirectory` + `contentsOfDirectory`, and fall back to local Documents.
    ///
    /// Apple says `url(forUbiquityContainerIdentifier:)` must not run on the main thread
    /// because it can block for a long time (first launch, new Apple ID, after a reboot).
    /// Running it here, on the actor's executor, keeps the first frame and the loading
    /// screen responsive. It is synchronous inside the actor, so concurrent callers
    /// queue behind the first one, and only the first call does any work. Every
    /// actor-isolated method that touches fund files calls this first (directly or via
    /// the method it delegates to), so none of them can read or write the unresolved
    /// fallback directory.
    func resolveStorageLocation() {
        guard !hasResolvedStorage else { return }
        let previousDirectory = fundsDirectory
        let state = Self.resolveDirectoryState(
            fm: fileManager,
            skipICloud: skipICloud,
            ubiquityURLProvider: ubiquityURLProvider
        )
        stateLock.withLock { current in
            current.fundsDirectory = state.fundsDirectory
            current.isICloud = state.isICloud
            current.mutationGeneration &+= 1
        }
        hasResolvedStorage = true
        if state.fundsDirectory != previousDirectory {
            recordPortfolioWideMutation()
        }
    }

    func hasICloudAccount() -> Bool {
        guard !skipICloud else { return false }
        return fileManager.ubiquityIdentityToken != nil
    }

    /// Retry iCloud if resolution fell back to local storage (e.g. after system reboot).
    /// Returns true if iCloud became available and the funds directory was switched.
    func retryICloudIfNeeded(maxAttempts: Int = 5, delay: Duration = .seconds(1)) async -> Bool {
        resolveStorageLocation()
        guard !isICloud else { return false }
        guard !skipICloud else {
            Self.logger.info("☁️ iCloud disabled for this launch, using local storage")
            return false
        }

        // If no iCloud account is signed in at all, don't waste time retrying
        guard fileManager.ubiquityIdentityToken != nil else {
            Self.logger.info("☁️ no iCloud account, skipping retry")
            return false
        }

        let attemptLimit = max(1, maxAttempts)
        for attempt in 1...attemptLimit {
            Self.logger.info("☁️ iCloud retry \(attempt)/\(attemptLimit)")
            try? await Task.sleep(for: delay)

            guard let iCloudURL = ubiquityURLProvider(),
                  let funds = Self.verifiedICloudFundsDirectory(fileManager, containerURL: iCloudURL) else {
                continue
            }
            Self.logger.info("☁️ iCloud recovered on attempt \(attempt)")
            stateLock.withLock { state in
                state.fundsDirectory = funds
                state.isICloud = true
                state.mutationGeneration &+= 1
            }
            recordPortfolioWideMutation()
            return true
        }
        Self.logger.warning("☁️ iCloud unavailable after \(attemptLimit) retries, using local storage")
        return false
    }

    // MARK: - Local Copy and iCloud

    private var syncConflicts: [SyncConflictRecord] = []

    /// Instrumentation counters for the most recent `migrateToICloudIfNeeded()` run,
    /// exposed internally so unit tests can assert steady-state zero-read behavior.
    struct MigrationStats: Sendable, Equatable {
        var directoryListings = 0
        var fastPathSkippedFunds = 0
        var contentByteReads = 0
        var configJSONDecodes = 0
        var offActorChangeChecks = 0
    }
    private(set) var lastMigrationStats = MigrationStats()
    /// Instrumentation counter incremented on each `writeSyncManifest(_:in:)` write,
    /// exposed internally so unit tests can assert batched manifest updates.
    private(set) var syncManifestWriteCount = 0

    /// Instrumentation counters for fund-pair commits, exposed internally so unit tests
    /// can assert disk write counts and single-decode / zero-reparse behavior.
    struct PairCommitStats: Sendable, Equatable {
        var livePairCommits = 0
        var liveFileWrites = 0
        var configJSONDecodes = 0
        var tsvFullParses = 0
    }
    private(set) var pairCommitStats = PairCommitStats()

    func resetPairCommitStats() {
        pairCommitStats = PairCommitStats()
    }

    /// Test-only hook invoked during the off-actor change-check suspension point so
    /// regression tests can deterministically mutate remote, local, or account state
    /// while `migrateToICloudIfNeeded()` is suspended.
    private var onMigrationChangeCheckSuspend: (@Sendable () async -> Void)?

    func setOnMigrationChangeCheckSuspend(_ hook: (@Sendable () async -> Void)?) {
        onMigrationChangeCheckSuspend = hook
    }

    /// Test-only hook invoked during off-actor `dataStats()` / `testFundCount()` scans so
    /// regression tests can deterministically switch `fundsDirectory` mid-scan.
    private nonisolated let statsScanSuspendHookLock = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

    func setOnStatsScanSuspend(_ hook: (@Sendable () async -> Void)?) {
        statsScanSuspendHookLock.withLock { $0 = hook }
    }

    /// Test-only async hook invoked during the off-actor snapshot scan of
    /// `exportToBackupJSON()` and `backupAndClearFunds()` (after listing configs,
    /// before reading histories) so concurrency tests can deterministically hold the
    /// scan while verifying concurrent actor responsiveness, mutations, renames, or
    /// iCloud root switches.
    private nonisolated let backupExportScanHookLock = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

    func setOnBackupExportScan(_ hook: (@Sendable () async -> Void)?) {
        backupExportScanHookLock.withLock { $0 = hook }
    }

    /// Test-only synchronous hook invoked inside the detached encode/write phase of
    /// `exportToBackupJSON()` and `backupAndClearFunds()` so concurrency tests can
    /// prove actor operations remain unblocked while backup serialization and disk
    /// writes run off-actor.
    private nonisolated let backupExportWriteHookLock = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    func setOnBackupExportWrite(_ hook: (@Sendable () -> Void)?) {
        backupExportWriteHookLock.withLock { $0 = hook }
    }

    /// Test-only hook invoked during off-actor `stageBackupFunds` and `stageDirectoryImport`
    /// so concurrency tests can deterministically pause staging off-actor and verify
    /// actor-isolated reads and writes complete without blocking.
    private nonisolated let importStagingHookLock = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    func setOnImportStaging(_ hook: (@Sendable () -> Void)?) {
        importStagingHookLock.withLock { $0 = hook }
    }

    /// Test-only async hook invoked during the off-actor staging phase of
    /// `replaceAllFundsWithResult(from:)` (after Phase 1 root/fence capture and before
    /// Phase 3 atomic directory swap) so concurrency tests can pause off-actor staging
    /// and verify concurrent actor reads, metadata checks, or root-switch fencing.
    private nonisolated let replaceAllStagingHookLock = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

    func setOnReplaceAllStaging(_ hook: (@Sendable () async -> Void)?) {
        replaceAllStagingHookLock.withLock { $0 = hook }
    }

    /// Test-only pause after the replacement commits but before its receipt is delivered,
    /// allowing deterministic reproduction of concurrent writes during off-actor cleanup.
    private nonisolated let replaceAllReceiptHookLock = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

    func setOnReplaceAllReceipt(_ hook: (@Sendable () async -> Void)?) {
        replaceAllReceiptHookLock.withLock { $0 = hook }
    }

    /// Snapshot of actor-side mutation generations captured before off-actor direct-import
    /// staging so commit admission can refuse stale merges or replacements if concurrent
    /// writes changed a destination fund (or any fund for replace-all).
    private struct DirectImportFenceSnapshot: Sendable {
        let storageDirectory: URL
        let portfolioGeneration: UInt64
        let portfolioWideGeneration: UInt64
        let fundGenerations: [String: UInt64]
    }

    static let directImportConflictErrorCode = 11

    /// Monotonically incremented on every live portfolio mutation and storage-location switch.
    private var portfolioMutationGeneration: UInt64 = 0
    /// Monotonically incremented on portfolio-wide mutations (full replacement, full clear, or storage switch).
    private var portfolioWideMutationGeneration: UInt64 = 0
    /// Per-fund mutation generation keyed by fund ID.
    private var fundMutationGenerations: [String: UInt64] = [:]

    private func recordFundMutation(id: String) {
        portfolioMutationGeneration &+= 1
        fundMutationGenerations[id] = portfolioMutationGeneration
    }

    private func recordPortfolioWideMutation() {
        portfolioMutationGeneration &+= 1
        portfolioWideMutationGeneration = portfolioMutationGeneration
    }

    private func captureDirectImportFenceSnapshot() -> DirectImportFenceSnapshot {
        resolveStorageLocation()
        return DirectImportFenceSnapshot(
            storageDirectory: fundsDirectory,
            portfolioGeneration: portfolioMutationGeneration,
            portfolioWideGeneration: portfolioWideMutationGeneration,
            fundGenerations: fundMutationGenerations
        )
    }

    private static func directImportConflictError(replacingAll: Bool) -> NSError {
        let message = replacingAll
            ? "Portfolio changed while staging full replacement. Reprepare and try again."
            : "Portfolio destination changed while staging import. Reprepare and try again."
        return NSError(
            domain: "FundStore",
            code: directImportConflictErrorCode,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    private func validateDirectImportFence(
        _ snapshot: DirectImportFenceSnapshot,
        for prepared: PreparedBackupImport,
        replacingAll: Bool
    ) throws {
        resolveStorageLocation()
        guard fundsDirectory == snapshot.storageDirectory else {
            throw Self.directImportConflictError(replacingAll: replacingAll)
        }
        if replacingAll {
            guard portfolioMutationGeneration == snapshot.portfolioGeneration else {
                throw Self.directImportConflictError(replacingAll: true)
            }
            return
        }
        guard portfolioWideMutationGeneration == snapshot.portfolioWideGeneration else {
            throw Self.directImportConflictError(replacingAll: false)
        }
        for fund in prepared.funds where fundMutationGenerations[fund.id] != snapshot.fundGenerations[fund.id] {
            throw Self.directImportConflictError(replacingAll: false)
        }
    }

    private static let syncManifestFilename = "sync-manifest"

    private struct FileMetadataStamp: Codable, Equatable, Sendable {
        let size: Int64
        let modificationTimeSeconds: Int64
        let modificationTimeNanoseconds: Int64
        let fileSystemNumber: UInt64
    }

    private struct FileContentFingerprint: Equatable, Sendable {
        let stamp: FileMetadataStamp
        let sha256: Data
    }

    private struct BackedUpFundRecord: Sendable {
        let fund: FundData
        let configFingerprint: FileContentFingerprint
        let tsvFingerprint: FileContentFingerprint
    }

    private enum FingerprintedReadResult<Value: Sendable>: Sendable {
        case loaded(Value, FileContentFingerprint)
        case changedDuringRead
        case unavailable
    }

    private struct SyncedFundMetadata: Codable, Equatable {
        let config: FileMetadataStamp
        let tsv: FileMetadataStamp
    }

    private struct SyncManifest: Codable, Equatable {
        static let currentVersion = 1
        var version: Int = Self.currentVersion
        var entries: [String: SyncedFundMetadata] = [:]
    }

    private struct LocalFundRecord {
        let id: String
        let files: FundFiles
        let metadata: SyncedFundMetadata?
    }

    private struct DirectoryPresence {
        var tsvIDs: Set<String> = []
        var configIDs: Set<String> = []
        var evictedIDs: Set<String> = []
    }

    private struct FundCloudState: Equatable {
        let isEvicted: Bool
        let hasTSV: Bool
        let hasConfig: Bool
    }

    private struct MigrationContext: Equatable {
        let fundsDirectory: URL
        let localFunds: URL
        let synced: URL
        let marker: Data
        let hasSyncedCopies: Bool
    }

    private struct PendingChangeCheck {
        let id: String
        let local: FundFiles
        let base: FundFiles
    }

    private enum MigrationPlan {
        case firstRun(LocalFundRecord)
        case skip
        case mergeConfirmed(LocalFundRecord, baseMetadata: SyncedFundMetadata?)
        case checkAndMerge(LocalFundRecord, baseMetadata: SyncedFundMetadata?)
        case archiveDeleted(LocalFundRecord, baseMetadata: SyncedFundMetadata?)
        case uploadNew(LocalFundRecord)
        case checkAndArchiveOrUpload(LocalFundRecord, baseMetadata: SyncedFundMetadata?)
        case repairMissingMember(LocalFundRecord, baseMetadata: SyncedFundMetadata?)
    }

    /// `.synced-funds`, beside the local funds: each local fund as it was when it last matched
    /// iCloud. Comparing the two tells an offline edit from an old leftover copy, and a fund
    /// deleted on another device from one that never reached iCloud.
    private func syncedCopyDirectory() -> URL? {
        localFundsDirectory()?.deletingLastPathComponent().appending(path: ".synced-funds", directoryHint: .isDirectory)
    }

    /// Identifies the iCloud account the synced copies belong to. Stored as `account`.
    private var accountMarker: Data {
        guard let token = fileManager.ubiquityIdentityToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false) else {
            return Data("none".utf8)
        }
        return data
    }

    private nonisolated static func fileMetadataStamp(at url: URL) -> FileMetadataStamp? {
        var info = stat()
        guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        #if canImport(Darwin)
        let modTime = info.st_mtimespec
        #else
        let modTime = info.st_mtim
        #endif
        return FileMetadataStamp(
            size: Int64(info.st_size),
            modificationTimeSeconds: Int64(modTime.tv_sec),
            modificationTimeNanoseconds: Int64(modTime.tv_nsec),
            fileSystemNumber: UInt64(info.st_ino)
        )
    }

    private nonisolated static func readFileWithFingerprint(at url: URL) -> FingerprintedReadResult<Data> {
        guard let stampBefore = fileMetadataStamp(at: url) else {
            return .unavailable
        }
        guard let data = try? Data(contentsOf: url),
              let stampAfter = fileMetadataStamp(at: url),
              stampBefore == stampAfter else {
            return .changedDuringRead
        }
        let digest = Data(SHA256.hash(data: data))
        return .loaded(data, FileContentFingerprint(stamp: stampBefore, sha256: digest))
    }

    private nonisolated static func matchesFileFingerprint(at url: URL, expected: FileContentFingerprint) -> Bool {
        guard case .loaded(_, let current) = readFileWithFingerprint(at: url) else {
            return false
        }
        return current == expected
    }

    private nonisolated static func syncedFundMetadata(for files: FundFiles) -> SyncedFundMetadata? {
        guard let configStamp = fileMetadataStamp(at: files.config),
              let tsvStamp = fileMetadataStamp(at: files.tsv) else {
            return nil
        }
        return SyncedFundMetadata(config: configStamp, tsv: tsvStamp)
    }

    private func loadSyncManifest(in synced: URL) -> SyncManifest? {
        let url = synced.appending(path: Self.syncManifestFilename, directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(SyncManifest.self, from: data),
              manifest.version == SyncManifest.currentVersion else {
            return nil
        }
        return manifest
    }

    private func writeSyncManifest(_ manifest: SyncManifest, in synced: URL) throws {
        let url = synced.appending(path: Self.syncManifestFilename, directoryHint: .notDirectory)
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: url, options: .atomic)
        syncManifestWriteCount += 1
        applyCompleteProtection(to: url)
    }

    private func listLocalFunds(in localFunds: URL, stats: inout MigrationStats) throws -> [LocalFundRecord] {
        let files: [URL]
        do {
            stats.directoryListings += 1
            files = try fileManager.contentsOfDirectory(
                at: localFunds,
                includingPropertiesForKeys: nil
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch let error as POSIXError where error.code == .ENOENT {
            return []
        }

        var tsvURLs: [(id: String, url: URL)] = []
        var configURLs: [String: URL] = [:]
        for file in files {
            let ext = file.pathExtension
            guard ext == "tsv" || ext == "json" else { continue }
            let id = file.deletingPathExtension().lastPathComponent
            guard Self.isSafeFundID(id) else {
                if ext == "tsv" {
                    Self.logger.warning("skipping unsafe local migration id: \(id, privacy: .private)")
                }
                continue
            }
            if ext == "tsv" {
                tsvURLs.append((id: id, url: file))
            } else {
                configURLs[id] = file
            }
        }

        var records: [LocalFundRecord] = []
        records.reserveCapacity(tsvURLs.count)
        for item in tsvURLs {
            guard let configURL = configURLs[item.id] else { continue }
            let fundFiles = FundFiles(id: item.id, in: localFunds)
            let metadata: SyncedFundMetadata?
            if let tsvStamp = Self.fileMetadataStamp(at: item.url),
               let configStamp = Self.fileMetadataStamp(at: configURL) {
                metadata = SyncedFundMetadata(config: configStamp, tsv: tsvStamp)
            } else {
                metadata = nil
            }
            records.append(LocalFundRecord(id: item.id, files: fundFiles, metadata: metadata))
        }
        return records
    }

    private func inventoryCloudDirectory(stats: inout MigrationStats) throws -> DirectoryPresence {
        stats.directoryListings += 1
        let files = try fileManager.contentsOfDirectory(at: fundsDirectory, includingPropertiesForKeys: nil)
        var presence = DirectoryPresence()
        for file in files {
            guard let logical = Self.fundFileURL(for: file) else { continue }
            let id = logical.deletingPathExtension().lastPathComponent
            if file.lastPathComponent != logical.lastPathComponent {
                presence.evictedIDs.insert(id)
            } else if logical.pathExtension == "tsv" {
                presence.tsvIDs.insert(id)
            } else if logical.pathExtension == "json" {
                presence.configIDs.insert(id)
            }
        }
        return presence
    }

    private func inventorySyncedDirectory(_ synced: URL, stats: inout MigrationStats) throws -> DirectoryPresence {
        stats.directoryListings += 1
        let files = try fileManager.contentsOfDirectory(at: synced, includingPropertiesForKeys: nil)
        var presence = DirectoryPresence()
        for file in files {
            let name = file.lastPathComponent
            guard name != Self.syncManifestFilename else { continue }
            let ext = file.pathExtension
            guard ext == "tsv" || ext == "json" else { continue }
            let id = file.deletingPathExtension().lastPathComponent
            if ext == "tsv" {
                presence.tsvIDs.insert(id)
            } else {
                presence.configIDs.insert(id)
            }
        }
        return presence
    }

    private func liveMigrationContext() -> MigrationContext? {
        guard isICloud,
              let localFunds = localFundsDirectory(),
              let synced = syncedCopyDirectory(),
              localFunds.standardizedFileURL != fundsDirectory.standardizedFileURL else {
            return nil
        }
        let markerURL = synced.appending(path: "account", directoryHint: .notDirectory)
        let marker = accountMarker
        let hasSyncedCopies = (try? Data(contentsOf: markerURL)) == marker
        return MigrationContext(
            fundsDirectory: fundsDirectory,
            localFunds: localFunds,
            synced: synced,
            marker: marker,
            hasSyncedCopies: hasSyncedCopies
        )
    }

    private func liveCloudState(for id: String) -> FundCloudState {
        let tsvPath = fundsDirectory.appending(path: "\(id).tsv", directoryHint: .notDirectory).path(percentEncoded: false)
        let configPath = fundsDirectory.appending(path: "\(id).json", directoryHint: .notDirectory).path(percentEncoded: false)
        let evictedTSVPath = fundsDirectory.appending(path: ".\(id).tsv.icloud", directoryHint: .notDirectory).path(percentEncoded: false)
        let evictedConfigPath = fundsDirectory.appending(path: ".\(id).json.icloud", directoryHint: .notDirectory).path(percentEncoded: false)
        return FundCloudState(
            isEvicted: fileManager.fileExists(atPath: evictedTSVPath) || fileManager.fileExists(atPath: evictedConfigPath),
            hasTSV: fileManager.fileExists(atPath: tsvPath),
            hasConfig: fileManager.fileExists(atPath: configPath)
        )
    }

    /// Bring the local copy and iCloud together when iCloud is in use.
    ///
    /// - A fund that never reached iCloud is copied there.
    /// - Entries and settings changed while iCloud was unavailable are merged in.
    /// - If the two can't be combined safely, iCloud's version stays in use and both are saved
    ///   in Backups; see `takeSyncConflicts()`.
    /// - A fund deleted on another device is moved to Backups instead of being re-created.
    ///
    /// On the first run for an account there are no synced copies to compare with, so an
    /// existing iCloud fund is kept as it is and a missing one is copied.
    ///
    /// Inventories local, cloud, and `.synced-funds` directories in one pass and skips full
    /// byte/JSON reads for unchanged funds matching the sync manifest. Any funds that need
    /// content comparison are checked concurrently off the actor executor with bounded
    /// parallelism before actual cloud writes, merges, archives, and conflict backups run
    /// serialized on the actor. Immediately before any mutating branch, live cloud files,
    /// `.icloud` placeholders, local/base metadata, and account identity are revalidated so
    /// external iCloud changes or actor reentrancy during the suspension cannot overwrite
    /// or misclassify funds.
    func migrateToICloudIfNeeded() async throws {
        resolveStorageLocation()
        var stats = MigrationStats()
        defer { lastMigrationStats = stats }
        let maxMigrationAttempts = 3
        for attempt in 1...maxMigrationAttempts {
            let shouldRestart = try await runMigrationPass(
                stats: &stats,
                allowRestart: attempt < maxMigrationAttempts
            )
            if !shouldRestart { return }
            Self.logger.info("☁️ iCloud migration context changed during check, restarting (attempt \(attempt + 1)/\(maxMigrationAttempts))")
        }
    }

    private func runMigrationPass(stats: inout MigrationStats, allowRestart: Bool) async throws -> Bool {
        guard let initialContext = liveMigrationContext() else { return false }
        let localFunds = initialContext.localFunds
        let synced = initialContext.synced
        let markerURL = synced.appending(path: "account", directoryHint: .notDirectory)
        let marker = initialContext.marker
        let hasSyncedCopies = initialContext.hasSyncedCopies

        if !hasSyncedCopies {
            if fileManager.fileExists(atPath: synced.path(percentEncoded: false)) {
                try fileManager.removeItem(at: synced)
            }
            try fileManager.createDirectory(at: synced, withIntermediateDirectories: true)
        }

        let localRecords = try listLocalFunds(in: localFunds, stats: &stats)
        if localRecords.isEmpty {
            if !hasSyncedCopies { try marker.write(to: markerURL, options: .atomic) }
            return false
        }

        let cloudPresence = try inventoryCloudDirectory(stats: &stats)
        let syncedPresence = hasSyncedCopies
            ? try inventorySyncedDirectory(synced, stats: &stats)
            : DirectoryPresence()
        let loadedManifest = hasSyncedCopies ? loadSyncManifest(in: synced) : nil
        var manifest = loadedManifest ?? SyncManifest()
        var manifestDirty = false

        var plans: [MigrationPlan] = []
        plans.reserveCapacity(localRecords.count)
        var pendingChecks: [PendingChangeCheck] = []

        for record in localRecords {
            let id = record.id
            let isEvicted = cloudPresence.evictedIDs.contains(id)
            let hasTSV = cloudPresence.tsvIDs.contains(id)
            let hasConfig = cloudPresence.configIDs.contains(id)

            if !hasSyncedCopies {
                plans.append(.firstRun(record))
                continue
            }
            if isEvicted {
                plans.append(.skip)
                continue
            }

            let hasBase = syncedPresence.tsvIDs.contains(id) && syncedPresence.configIDs.contains(id)
            let metadataMatches = hasBase
                && record.metadata != nil
                && loadedManifest?.entries[id] == record.metadata

            if hasTSV && hasConfig {
                if metadataMatches {
                    stats.fastPathSkippedFunds += 1
                    plans.append(.skip)
                } else if !hasBase {
                    plans.append(.mergeConfirmed(record, baseMetadata: nil))
                } else {
                    let baseMetadata = queueOfflineChangeCheck(
                        for: record,
                        synced: synced,
                        pendingChecks: &pendingChecks
                    )
                    plans.append(.checkAndMerge(record, baseMetadata: baseMetadata))
                }
                continue
            }

            if !hasTSV && !hasConfig {
                if metadataMatches {
                    let baseMetadata = Self.syncedFundMetadata(for: FundFiles(id: id, in: synced))
                    plans.append(.archiveDeleted(record, baseMetadata: baseMetadata))
                } else if !hasBase {
                    plans.append(.uploadNew(record))
                } else {
                    let baseMetadata = queueOfflineChangeCheck(
                        for: record,
                        synced: synced,
                        pendingChecks: &pendingChecks
                    )
                    plans.append(.checkAndArchiveOrUpload(record, baseMetadata: baseMetadata))
                }
                continue
            }

            let baseMetadata = hasBase ? Self.syncedFundMetadata(for: FundFiles(id: id, in: synced)) : nil
            plans.append(.repairMissingMember(record, baseMetadata: baseMetadata))
        }

        var checkResults: [String: Result<OfflineChangeCheckOutcome, any Error>] = [:]
        if !pendingChecks.isEmpty {
            stats.offActorChangeChecks += pendingChecks.count
            let hook = onMigrationChangeCheckSuspend
            let batch = await Self.detectOfflineChangesBatch(
                pendingChecks,
                maxConcurrency: Self.maxConcurrentDirectoryReads
            )
            if let hook {
                await hook()
            }
            checkResults.reserveCapacity(batch.count)
            for (id, result) in batch {
                checkResults[id] = result
                if case .success(let outcome) = result {
                    stats.contentByteReads += outcome.contentByteReads
                    stats.configJSONDecodes += outcome.configJSONDecodes
                }
            }

            // Revalidate storage location and account identity after the suspension point.
            guard let liveContext = liveMigrationContext() else { return false }
            if liveContext != initialContext {
                if allowRestart { return true }
                Self.logger.warning("☁️ iCloud migration context changed during check; deferring to next launch")
                return false
            }
            // Reload manifest after suspension so concurrent actor writes are not clobbered.
            manifest = loadSyncManifest(in: synced) ?? SyncManifest()
        }

        var firstError: (any Error)?
        for plan in plans {
            if case .skip = plan { continue }

            // Revalidate account identity and storage location immediately before any mutating branch.
            guard let liveContext = liveMigrationContext() else { return false }
            if liveContext != initialContext {
                if allowRestart { return true }
                Self.logger.warning("☁️ iCloud migration context changed before write; deferring to next launch")
                return false
            }

            do {
                let revalidated: (
                    record: LocalFundRecord,
                    expectedBaseMetadata: SyncedFundMetadata?,
                    precomputedResult: Result<OfflineChangeCheckOutcome, any Error>?
                )
                switch plan {
                case .skip:
                    continue
                case .firstRun(let record):
                    guard Self.syncedFundMetadata(for: record.files) != nil else { continue }
                    let liveCloud = liveCloudState(for: record.id)
                    try syncFirstRunFund(
                        record: record,
                        synced: synced,
                        isEvicted: liveCloud.isEvicted,
                        hasTSV: liveCloud.hasTSV,
                        hasConfig: liveCloud.hasConfig,
                        manifest: &manifest,
                        manifestDirty: &manifestDirty
                    )
                    continue
                case .mergeConfirmed(let record, let baseMetadata),
                     .archiveDeleted(let record, let baseMetadata),
                     .repairMissingMember(let record, let baseMetadata):
                    revalidated = (record, baseMetadata, nil)
                case .uploadNew(let record):
                    revalidated = (record, nil, nil)
                case .checkAndMerge(let record, let baseMetadata):
                    if case .success(let outcome) = checkResults[record.id], !outcome.hasChanges {
                        let base = FundFiles(id: record.id, in: synced)
                        let liveLocalMetadata = Self.syncedFundMetadata(for: record.files)
                        let liveBaseMetadata = Self.syncedFundMetadata(for: base)
                        if let liveLocalMetadata,
                           liveLocalMetadata == record.metadata,
                           liveBaseMetadata != nil,
                           liveBaseMetadata == baseMetadata {
                            if manifest.entries[record.id] != liveLocalMetadata {
                                manifest.entries[record.id] = liveLocalMetadata
                                manifestDirty = true
                            }
                            continue
                        }
                    }
                    revalidated = (record, baseMetadata, checkResults[record.id])
                case .checkAndArchiveOrUpload(let record, let baseMetadata):
                    revalidated = (record, baseMetadata, checkResults[record.id])
                }

                try executeRevalidatedMigration(
                    id: revalidated.record.id,
                    local: revalidated.record.files,
                    synced: synced,
                    expectedLocalMetadata: revalidated.record.metadata,
                    expectedBaseMetadata: revalidated.expectedBaseMetadata,
                    precomputedResult: revalidated.precomputedResult,
                    manifest: &manifest,
                    manifestDirty: &manifestDirty,
                    stats: &stats
                )
            } catch {
                let fundID: String
                switch plan {
                case .skip: fundID = ""
                case .firstRun(let r),
                     .mergeConfirmed(let r, _),
                     .checkAndMerge(let r, _),
                     .archiveDeleted(let r, _),
                     .uploadNew(let r),
                     .checkAndArchiveOrUpload(let r, _),
                     .repairMissingMember(let r, _):
                    fundID = r.id
                }
                Self.logger.error("local fund sync failed for \(fundID, privacy: .private): \(error.localizedDescription, privacy: .private)")
                firstError = firstError ?? error
            }
        }

        if manifestDirty || !hasSyncedCopies {
            guard let liveContext = liveMigrationContext(), liveContext == initialContext else {
                if allowRestart { return true }
                Self.logger.warning("☁️ iCloud migration context changed before finalizing; deferring to next launch")
                return false
            }
            if manifestDirty {
                do {
                    try writeSyncManifest(manifest, in: synced)
                } catch {
                    Self.logger.warning("couldn't write sync manifest: \(error.localizedDescription, privacy: .public)")
                }
            }
            if !hasSyncedCopies { try marker.write(to: markerURL, options: .atomic) }
        }
        if let firstError { throw firstError }
        return false
    }

    private func queueOfflineChangeCheck(
        for record: LocalFundRecord,
        synced: URL,
        pendingChecks: inout [PendingChangeCheck]
    ) -> SyncedFundMetadata? {
        let base = FundFiles(id: record.id, in: synced)
        let baseMetadata = Self.syncedFundMetadata(for: base)
        pendingChecks.append(PendingChangeCheck(
            id: record.id,
            local: record.files,
            base: base
        ))
        return baseMetadata
    }

    /// Revalidates live cloud presence, `.icloud` placeholders, local metadata, and
    /// `.synced-funds` base metadata immediately before executing a mutating branch,
    /// replanning or rechecking synchronously if anything changed since planning.
    private func executeRevalidatedMigration(
        id: String,
        local: FundFiles,
        synced: URL,
        expectedLocalMetadata: SyncedFundMetadata?,
        expectedBaseMetadata: SyncedFundMetadata?,
        precomputedResult: Result<OfflineChangeCheckOutcome, any Error>?,
        manifest: inout SyncManifest,
        manifestDirty: inout Bool,
        stats: inout MigrationStats
    ) throws {
        guard let liveLocalMetadata = Self.syncedFundMetadata(for: local) else {
            return
        }

        let cloudState = liveCloudState(for: id)
        if cloudState.isEvicted {
            return
        }

        let base = FundFiles(id: id, in: synced)
        let liveBaseMetadata = Self.syncedFundMetadata(for: base)
        let hasBase = liveBaseMetadata != nil
        let localAndBaseUnchanged = liveLocalMetadata == expectedLocalMetadata
            && liveBaseMetadata == expectedBaseMetadata
        let metadataMatches = hasBase
            && localAndBaseUnchanged
            && manifest.entries[id] == liveLocalMetadata

        func resolveHasOfflineChanges() throws -> Bool {
            if metadataMatches {
                return false
            }
            if !hasBase {
                return true
            }
            if localAndBaseUnchanged, let precomputedResult {
                return try precomputedResult.get().hasChanges
            }
            let outcome = try Self.detectOfflineChanges(local: local, base: base)
            stats.contentByteReads += outcome.contentByteReads
            stats.configJSONDecodes += outcome.configJSONDecodes
            return outcome.hasChanges
        }

        let cloud = FundFiles(id: id, in: fundsDirectory)
        if cloudState.hasTSV && cloudState.hasConfig {
            let hasChanges = try resolveHasOfflineChanges()
            if hasChanges {
                try mergeOfflineChanges(
                    id: id,
                    local: local,
                    cloud: cloud,
                    synced: synced,
                    hasBase: hasBase,
                    manifest: &manifest,
                    manifestDirty: &manifestDirty
                )
            } else if hasBase, manifest.entries[id] != liveLocalMetadata {
                manifest.entries[id] = liveLocalMetadata
                manifestDirty = true
            }
            return
        }

        if !cloudState.hasTSV && !cloudState.hasConfig {
            let hasChanges = try resolveHasOfflineChanges()
            if !hasChanges {
                Self.logger.info("☁️ fund deleted on another device, moving local copy to backups: \(id, privacy: .private)")
                try archiveDeletedFund(id: id, local: local, manifest: &manifest, manifestDirty: &manifestDirty)
            } else {
                let configData = try Data(contentsOf: local.config)
                let tsvData = try Data(contentsOf: local.tsv)
                try validateFundPair(configData: configData, tsvData: tsvData)
                try replaceValidatedFundPair(id: id, configData: configData, tsvData: tsvData)
                try recordSyncedCopy(id: id, from: local, in: synced, manifest: &manifest, manifestDirty: &manifestDirty)
            }
            return
        }

        // Repair only the missing member using live cloud presence: the cloud file may
        // contain newer data than the local fallback even when its companion disappeared.
        let configData = try Data(contentsOf: cloudState.hasConfig ? cloud.config : local.config)
        let tsvData = try Data(contentsOf: cloudState.hasTSV ? cloud.tsv : local.tsv)
        try validateFundPair(configData: configData, tsvData: tsvData)
        try replaceValidatedFundPair(id: id, configData: configData, tsvData: tsvData)
    }

    private struct FundFiles {
        let config: URL
        let tsv: URL

        init(id: String, in directory: URL) {
            config = directory.appending(path: "\(id).json", directoryHint: .notDirectory)
            tsv = directory.appending(path: "\(id).tsv", directoryHint: .notDirectory)
        }
    }

    private struct OfflineChangeCheckOutcome {
        let hasChanges: Bool
        let contentByteReads: Int
        let configJSONDecodes: Int
    }

    private nonisolated static func detectOfflineChanges(local: FundFiles, base: FundFiles) throws -> OfflineChangeCheckOutcome {
        let localTSV = try Data(contentsOf: local.tsv)
        let baseTSV = try Data(contentsOf: base.tsv)
        if localTSV != baseTSV {
            return OfflineChangeCheckOutcome(hasChanges: true, contentByteReads: 2, configJSONDecodes: 0)
        }
        let localSettings = try settings(at: local.config)
        let baseSettings = try settings(at: base.config)
        return OfflineChangeCheckOutcome(
            hasChanges: localSettings != baseSettings,
            contentByteReads: 4,
            configJSONDecodes: 2
        )
    }

    private nonisolated static func detectOfflineChangesBatch(
        _ checks: [PendingChangeCheck],
        maxConcurrency: Int
    ) async -> [(String, Result<OfflineChangeCheckOutcome, any Error>)] {
        guard !checks.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrency, checks.count))
        var results: [(String, Result<OfflineChangeCheckOutcome, any Error>)?] = Array(repeating: nil, count: checks.count)

        await withTaskGroup(of: (Int, String, Result<OfflineChangeCheckOutcome, any Error>).self) { group in
            var nextIndex = 0
            for _ in 0..<limit {
                let index = nextIndex
                let item = checks[index]
                nextIndex += 1
                group.addTask(priority: .userInitiated) {
                    let result = Result { try Self.detectOfflineChanges(local: item.local, base: item.base) }
                    return (index, item.id, result)
                }
            }

            while let (index, id, result) = await group.next() {
                results[index] = (id, result)
                if nextIndex < checks.count {
                    let indexToCheck = nextIndex
                    let item = checks[indexToCheck]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        let result = Result { try Self.detectOfflineChanges(local: item.local, base: item.base) }
                        return (indexToCheck, item.id, result)
                    }
                }
            }
        }

        return results.compactMap { $0 }
    }

    private func syncFirstRunFund(
        record: LocalFundRecord,
        synced: URL,
        isEvicted: Bool,
        hasTSV: Bool,
        hasConfig: Bool,
        manifest: inout SyncManifest,
        manifestDirty: inout Bool
    ) throws {
        let local = record.files
        let cloud = FundFiles(id: record.id, in: fundsDirectory)
        if isEvicted || hasTSV || hasConfig {
            // Age unknown: keep iCloud's version, and compare later edits with this copy.
            try recordSyncedCopy(id: record.id, from: local, in: synced, manifest: &manifest, manifestDirty: &manifestDirty)
        }
        if isEvicted { return }

        if hasTSV && hasConfig {
            return
        }
        if !hasTSV && !hasConfig {
            let configData = try Data(contentsOf: local.config)
            let tsvData = try Data(contentsOf: local.tsv)
            try validateFundPair(configData: configData, tsvData: tsvData)
            try replaceValidatedFundPair(id: record.id, configData: configData, tsvData: tsvData)
            try recordSyncedCopy(id: record.id, from: local, in: synced, manifest: &manifest, manifestDirty: &manifestDirty)
            return
        }
        // Repair only the missing member: the cloud file may contain newer data
        // than the local fallback even when its companion has disappeared.
        let configData = try Data(contentsOf: hasConfig ? cloud.config : local.config)
        let tsvData = try Data(contentsOf: hasTSV ? cloud.tsv : local.tsv)
        try validateFundPair(configData: configData, tsvData: tsvData)
        try replaceValidatedFundPair(id: record.id, configData: configData, tsvData: tsvData)
    }

    /// Fund settings without the derived history cache, which is rewritten on its own.
    private nonisolated static func settings(at url: URL) throws -> FundConfig {
        try settings(from: Data(contentsOf: url))
    }

    private nonisolated static func settings(from data: Data) throws -> FundConfig {
        var config = try JSONDecoder().decode(FundConfig.self, from: data)
        config.history_cache = nil
        return config
    }

    private func readableEntries(from data: Data) throws -> [FundEntry] {
        guard let content = String(data: data, encoding: .utf8),
              let entries = readableTSV(content) else { throw Self.incompletePortfolio }
        return entries
    }

    private func mergeOfflineChanges(
        id: String,
        local: FundFiles,
        cloud: FundFiles,
        synced: URL,
        hasBase: Bool,
        manifest: inout SyncManifest,
        manifestDirty: inout Bool
    ) throws {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        for url in [cloud.config, cloud.tsv] {
            // Reading a file that isn't on this device blocks until it downloads. The local
            // edits stay put, so the next launch can merge them.
            let values = try url.resourceValues(forKeys: keys)
            guard values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current else {
                try fileManager.startDownloadingUbiquitousItem(at: url)
                Self.logger.info("☁️ offline edits wait for the iCloud copy: \(id, privacy: .private)")
                return
            }
        }

        let base = FundFiles(id: id, in: synced)
        // Retain the exact bytes that were parsed. Re-reading a winning source later
        // could publish bytes that changed after validation, especially during iCloud sync.
        let localTSVData = try Data(contentsOf: local.tsv)
        let cloudTSVData = try Data(contentsOf: cloud.tsv)
        let localConfigData = try Data(contentsOf: local.config)
        let cloudConfigData = try Data(contentsOf: cloud.config)
        let localEntries = try readableEntries(from: localTSVData)
        let cloudEntries = try readableEntries(from: cloudTSVData)
        let localSettings = try Self.settings(from: localConfigData)
        let cloudSettings = try Self.settings(from: cloudConfigData)
        let baseSettings = try hasBase ? Self.settings(at: base.config) : nil
        let baseEntries = try hasBase ? readableEntries(from: Data(contentsOf: base.tsv)) : []
        let combined = mergeOfflineEntries(
            base: baseEntries, local: localEntries, cloud: cloudEntries
        ).flatMap { merged in
            canPublish(merged, local: localEntries, cloud: cloudEntries, config: cloudSettings, hasBase: hasBase) ? merged : nil
        }
        // Settings can't be combined field by field; if both sides changed, iCloud wins.
        let localSettingsWin = localSettings != baseSettings && cloudSettings == baseSettings
        let settingsConflict = localSettings != baseSettings && cloudSettings != baseSettings
            && localSettings != cloudSettings
        if combined == nil || settingsConflict {
            // Saved before anything is overwritten.
            try saveConflict(id: id, local: local, cloud: cloud)
        }
        let merged = combined ?? cloudEntries

        // The conflict backup may have taken time. Do not overwrite a source that
        // changed while we calculated the merge. Commit only the validated snapshots,
        // not the fresh bytes read to detect changes.
        guard try Data(contentsOf: local.config) == localConfigData,
              try Data(contentsOf: local.tsv) == localTSVData,
              try Data(contentsOf: cloud.config) == cloudConfigData,
              try Data(contentsOf: cloud.tsv) == cloudTSVData else {
            throw Self.incompletePortfolio
        }

        let configData = localSettingsWin ? localConfigData : cloudConfigData
        let tsvData = merged == cloudEntries ? cloudTSVData : Data(buildTSV(merged).utf8)
        if localSettingsWin || merged != cloudEntries {
            try replaceValidatedFundPair(id: id, configData: configData, tsvData: tsvData)
            Self.logger.info("☁️ merged offline edits into iCloud: \(id, privacy: .private)")
        }
        try configData.write(to: local.config, options: .atomic)
        try tsvData.write(to: local.tsv, options: .atomic)
        applyCompleteProtection(to: local.config)
        applyCompleteProtection(to: local.tsv)
        try recordSyncedCopy(id: id, from: local, in: synced, manifest: &manifest, manifestDirty: &manifestDirty)
    }

    /// Whether a history combining changes from both sides is safe to use. Rows that record a
    /// cash balance include only their own device's changes, so the last balance would be wrong.
    /// Without a synced copy, the two funds were created separately.
    private func canPublish(
        _ merged: [FundEntry], local: [FundEntry], cloud: [FundEntry], config: FundConfig, hasBase: Bool
    ) -> Bool {
        func rows(_ entries: [FundEntry]) -> [String] { entries.map(serializeEntry).sorted() }
        let combinesBoth = rows(merged) != rows(local) && rows(merged) != rows(cloud)
        guard combinesBoth else { return true }
        let recordsBalance = config.fund_type == .cash
            || ((config.managesOwnCash || config.fund_type == .derivatives) && merged.contains { $0.cash != nil })
        return hasBase && !recordsBalance
    }

    private func saveConflict(id: String, local: FundFiles, cloud: FundFiles) throws {
        let timestamp = Date()
        let stamp = Self.backupDateFormatter.string(from: timestamp)
        let folder = backupsDirectory.appending(path: "conflict-\(stamp)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        for (name, files) in [("this-device", local), ("icloud", cloud)] {
            let directory = folder.appending(path: name, directoryHint: .isDirectory)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let saved = FundFiles(id: id, in: directory)
            for (source, copy) in [(files.config, saved.config), (files.tsv, saved.tsv)] {
                try Data(contentsOf: source).write(to: copy, options: .atomic)
                applyCompleteProtection(to: copy)
            }
        }
        let displayLabel = conflictDisplayLabel(id: id, local: local, cloud: cloud)
        syncConflicts.append(SyncConflictRecord(
            fundId: id,
            displayLabel: displayLabel,
            backupFolderURL: folder,
            timestamp: timestamp
        ))
        Self.logger.warning("☁️ fund changed on two devices, kept iCloud's version: \(id, privacy: .private)")
    }

    private func conflictDisplayLabel(id: String, local: FundFiles, cloud: FundFiles) -> String {
        for url in [cloud.config, local.config] {
            if let config = decodeJSONFile(url, as: FundConfig.self),
               let platform = config.platform,
               let ticker = config.ticker {
                return SyncConflictRecord.displayLabel(platform: platform, ticker: ticker)
            }
        }
        return SyncConflictRecord.displayLabel(forFundId: id)
    }

    func takeSyncConflicts() -> [SyncConflictRecord] {
        defer { syncConflicts = [] }
        return syncConflicts
    }

    private func recordSyncedCopy(
        id: String,
        from local: FundFiles,
        in synced: URL,
        manifest: inout SyncManifest,
        manifestDirty: inout Bool
    ) throws {
        let copy = FundFiles(id: id, in: synced)
        try Data(contentsOf: local.config).write(to: copy.config, options: .atomic)
        try Data(contentsOf: local.tsv).write(to: copy.tsv, options: .atomic)
        applyCompleteProtection(to: copy.config)
        applyCompleteProtection(to: copy.tsv)
        if let metadata = Self.syncedFundMetadata(for: local) {
            manifest.entries[id] = metadata
            manifestDirty = true
        } else if manifest.entries.removeValue(forKey: id) != nil {
            manifestDirty = true
        }
    }

    private func removeSyncedCopy(id: String) {
        removeSyncedCopies(ids: [id])
    }

    private func removeSyncedCopies<S: Sequence>(ids: S) where S.Element == String {
        let uniqueIds = Set(ids)
        guard !uniqueIds.isEmpty, let synced = syncedCopyDirectory() else { return }
        for id in uniqueIds {
            let copy = FundFiles(id: id, in: synced)
            try? fileManager.removeItem(at: copy.config)
            try? fileManager.removeItem(at: copy.tsv)
        }
        guard var manifest = loadSyncManifest(in: synced) else { return }
        var manifestDirty = false
        for id in uniqueIds where manifest.entries.removeValue(forKey: id) != nil {
            manifestDirty = true
        }
        if manifestDirty {
            try? writeSyncManifest(manifest, in: synced)
        }
    }

    private func archiveDeletedFund(
        id: String,
        local: FundFiles,
        manifest: inout SyncManifest,
        manifestDirty: inout Bool
    ) throws {
        let stamp = Self.backupDateFormatter.string(from: Date())
        let archive = backupsDirectory.appending(path: "deleted-elsewhere-\(stamp)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: archive, withIntermediateDirectories: true)
        let archived = FundFiles(id: id, in: archive)
        try fileManager.moveItem(at: local.config, to: archived.config)
        try fileManager.moveItem(at: local.tsv, to: archived.tsv)
        if let synced = syncedCopyDirectory() {
            let copy = FundFiles(id: id, in: synced)
            try? fileManager.removeItem(at: copy.config)
            try? fileManager.removeItem(at: copy.tsv)
        }
        if manifest.entries.removeValue(forKey: id) != nil {
            manifestDirty = true
        }
    }

    /// Stage `.synced-funds` copies, `sync-manifest` (statted from the staged local root
    /// whose inodes/mtimes survive the same-volume directory rename), and `account` marker
    /// off the actor executor with bounded parallelism. Best-effort: returns `false` and
    /// removes the staging directory on failure so the next launch falls back to iCloud.
    private nonisolated static func stageSyncedCopiesOffActor(
        _ funds: [StagedBackupFund],
        syncPlan: ReplaceAllSyncPlan
    ) async -> Bool {
        do {
            try await writeStagedFundsOffActor(funds, to: syncPlan.stagingSynced)
            var manifest = SyncManifest()
            for fund in funds {
                let localFiles = FundFiles(id: fund.id, in: syncPlan.localStagingDirectory)
                if let metadata = syncedFundMetadata(for: localFiles) {
                    manifest.entries[fund.id] = metadata
                }
            }
            let manifestURL = syncPlan.stagingSynced.appending(path: syncManifestFilename, directoryHint: .notDirectory)
            let manifestData = try JSONEncoder().encode(manifest)
            try manifestData.write(to: manifestURL, options: .atomic)
            applyCompleteProtection(to: manifestURL)
            try syncPlan.accountMarker.write(
                to: syncPlan.stagingSynced.appending(path: "account", directoryHint: .notDirectory),
                options: .atomic
            )
            return true
        } catch {
            try? FileManager.default.removeItem(at: syncPlan.stagingSynced)
            logger.warning("couldn't record synced funds: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Atomically swap the pre-staged `.synced-funds` directory into place on the actor,
    /// returning any displaced previous `.synced-funds` rollback directory for off-actor cleanup.
    private func finalizeStagedSyncedCopies(
        syncPlan: ReplaceAllSyncPlan,
        stagedSyncReady: Bool
    ) -> URL? {
        guard stagedSyncReady else {
            try? fileManager.removeItem(at: syncPlan.synced)
            return nil
        }
        var movedOldSynced: URL?
        do {
            if fileManager.fileExists(atPath: syncPlan.synced.path(percentEncoded: false)) {
                try fileManager.moveItem(at: syncPlan.synced, to: syncPlan.rollbackSynced)
                movedOldSynced = syncPlan.rollbackSynced
            }
            try fileManager.moveItem(at: syncPlan.stagingSynced, to: syncPlan.synced)
            syncManifestWriteCount += 1
            return movedOldSynced
        } catch {
            if let movedOldSynced, !fileManager.fileExists(atPath: syncPlan.synced.path(percentEncoded: false)) {
                try? fileManager.removeItem(at: movedOldSynced)
            }
            try? fileManager.removeItem(at: syncPlan.synced)
            Self.logger.warning("couldn't record synced funds: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Read

    /// FileManager may enumerate a legacy ".name.tsv.icloud" stub instead
    /// of the logical file URL expected by startDownloadingUbiquitousItem.
    nonisolated static func fundFileURL(for file: URL) -> URL? {
        let name = file.lastPathComponent
        let logical: URL
        if name.hasPrefix("."), name.hasSuffix(".icloud") {
            let original = String(name.dropFirst().dropLast(".icloud".count))
            guard isSafeFundID(original) else { return nil }
            logical = file.deletingLastPathComponent().appending(path: original, directoryHint: .notDirectory)
        } else {
            logical = file
        }
        return ["tsv", "json"].contains(logical.pathExtension) ? logical : nil
    }

    nonisolated func requestPendingICloudDownloads() {
        guard isICloud else { return }
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        do {
            let files = try fm.contentsOfDirectory(at: fundsDirectory, includingPropertiesForKeys: Array(keys))
            for file in files {
                guard let url = Self.fundFileURL(for: file) else { continue }
                do {
                    if url == file {
                        let values = try file.resourceValues(forKeys: keys)
                        guard values.isUbiquitousItem == true,
                              values.ubiquitousItemDownloadingStatus == .notDownloaded ||
                              values.ubiquitousItemDownloadingStatus == .downloaded else { continue }
                    }
                    try fm.startDownloadingUbiquitousItem(at: url)
                } catch {
                    Self.logger.warning("Could not request iCloud download: \(error.localizedDescription, privacy: .private)")
                }
            }
        } catch {
            Self.logger.warning("Could not list iCloud downloads: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Checks metadata only: reading an evicted file could block on its download.
    nonisolated func hasDownloadedFundFiles(id: String) -> Bool {
        guard Self.isSafeFundID(id) else { return false }
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        return ["json", "tsv"].allSatisfy { ext in
            let url = fundsDirectory.appending(path: "\(id).\(ext)", directoryHint: .notDirectory)
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
                  let values = try? url.resourceValues(forKeys: keys) else { return false }
            return values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current
        }
    }

    /// Upper bound on concurrent file-reading tasks during directory scans and
    /// targeted multi-fund reloads.
    nonisolated static let maxConcurrentDirectoryReads = 8

    /// Synchronous actor-isolated scan used by backup/export and `readAllFunds()`
    /// so backups observe a consistent actor-serialized view of disk.
    private func readFundDirectorySynchronously() throws -> FundDirectorySnapshot {
        resolveStorageLocation()
        return try .scan(readAllFundConfigs(), readEntries: readFundEntries(id:))
    }

    /// Scan a config listing concurrently with bounded parallelism off the actor
    /// executor, preserving `listing.configs` order for deterministic snapshots.
    nonisolated static func scanDirectory(
        _ listing: FundConfigListing,
        maxConcurrency: Int = maxConcurrentDirectoryReads,
        readEntries: @escaping @Sendable (String) -> [FundEntry]?
    ) async -> FundDirectorySnapshot {
        guard !listing.configs.isEmpty else {
            return FundDirectorySnapshot(unavailableIDs: listing.unavailableIDs)
        }
        let limit = max(1, min(maxConcurrency, listing.configs.count))
        var results: [[FundEntry]?] = Array(repeating: nil, count: listing.configs.count)

        await withTaskGroup(of: (Int, [FundEntry]?).self) { group in
            var nextIndex = 0
            for _ in 0..<limit {
                let index = nextIndex
                let id = listing.configs[index].id
                nextIndex += 1
                group.addTask(priority: .userInitiated) {
                    (index, readEntries(id))
                }
            }

            while let (index, entries) = await group.next() {
                results[index] = entries
                if nextIndex < listing.configs.count {
                    let indexToLoad = nextIndex
                    let id = listing.configs[indexToLoad].id
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        (indexToLoad, readEntries(id))
                    }
                }
            }
        }

        var snapshot = FundDirectorySnapshot(unavailableIDs: listing.unavailableIDs)
        for (index, var fund) in listing.configs.enumerated() {
            if let entries = results[index] {
                fund.entries = entries
                snapshot.funds.append(fund)
            } else {
                snapshot.pending.append(fund)
            }
        }
        return snapshot
    }

    /// Every fund whose config and entries are both readable. Funds still waiting for
    /// their TSV are excluded; use `readFundDirectory()` to see them too.
    func readAllFunds() throws -> [FundData] {
        try readFundDirectorySynchronously().funds
    }

    /// JSON-driven discovery with the nil-aware entry read — the same rules startup
    /// streams with, so startup and reload agree (see `FundDirectorySnapshot`).
    /// Runs off the actor executor after storage resolution with bounded parallelism
    /// so concurrent actor writes do not block behind a full directory scan.
    nonisolated func readFundDirectory() async throws -> FundDirectorySnapshot {
        await resolveStorageLocation()
        let dir = fundsDirectory
        let listing = try await readAllFundConfigsAsync(in: dir)
        return await Self.scanDirectory(
            listing,
            maxConcurrency: Self.maxConcurrentDirectoryReads,
            readEntries: { self.readFundEntries(id: $0, in: dir) }
        )
    }

    /// Read a single fund pair off-actor without listing the entire directory.
    nonisolated func readFundSnapshot(id: String) -> FundReadResult {
        guard Self.isSafeFundID(id) else { return .missing }
        let fm = FileManager.default
        let dir = fundsDirectory
        let configURL = dir.appending(path: "\(id).json", directoryHint: .notDirectory)
        let tsvURL = dir.appending(path: "\(id).tsv", directoryHint: .notDirectory)

        if fm.fileExists(atPath: configURL.path(percentEncoded: false)), var fund = readFundConfig(jsonURL: configURL) {
            if let entries = readFundEntries(id: id) {
                fund.entries = entries
                return .loaded(fund)
            }
            return .pendingTSV(fund)
        }

        let hasAnyFile = fm.fileExists(atPath: configURL.path(percentEncoded: false))
            || fm.fileExists(atPath: tsvURL.path(percentEncoded: false))
            || Self.hasICloudPlaceholder(for: configURL, fileManager: fm)
            || Self.hasICloudPlaceholder(for: tsvURL, fileManager: fm)
        return hasAnyFile ? .unavailableConfig : .missing
    }

    /// Read only the requested fund IDs off the actor executor with bounded parallelism.
    nonisolated func readFunds(ids: Set<String>) async throws -> [String: FundReadResult] {
        await resolveStorageLocation()
        guard !ids.isEmpty else { return [:] }
        let dir = fundsDirectory
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw CocoaError(.fileReadNoSuchFile)
        }

        let requestedIds = Array(ids)
        let limit = max(1, min(Self.maxConcurrentDirectoryReads, requestedIds.count))
        var results: [String: FundReadResult] = [:]
        results.reserveCapacity(requestedIds.count)

        await withTaskGroup(of: (String, FundReadResult).self) { group in
            var nextIndex = 0
            for _ in 0..<limit {
                let id = requestedIds[nextIndex]
                nextIndex += 1
                group.addTask(priority: .userInitiated) {
                    (id, self.readFundSnapshot(id: id))
                }
            }

            while let (id, result) = await group.next() {
                results[id] = result
                if nextIndex < requestedIds.count {
                    let nextId = requestedIds[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        (nextId, self.readFundSnapshot(id: nextId))
                    }
                }
            }
        }
        return results
    }

    /// Read only JSON configs (no TSV entries) — returns FundData with empty entries for instant sidebar/nav.
    /// Like the other nonisolated readers it cannot resolve storage itself; callers
    /// (`FundDataStore.loadIfNeeded`) await `resolveStorageLocation()` first.
    nonisolated func readAllFundConfigs() throws -> FundConfigListing {
        try readAllFundConfigs(in: fundsDirectory)
    }

    /// Read only JSON configs (no TSV entries) concurrently with bounded parallelism off the
    /// actor executor, reusing one `JSONDecoder` per worker task.
    nonisolated func readAllFundConfigsAsync() async throws -> FundConfigListing {
        try await readAllFundConfigsAsync(in: fundsDirectory)
    }

    nonisolated func readAllFundConfigsAsync(
        in dir: URL,
        maxConcurrency: Int = FundStore.maxConcurrentDirectoryReads,
        priority: TaskPriority = .userInitiated,
        readConfig: (@Sendable (URL, JSONDecoder) -> FundData?)? = nil
    ) async throws -> FundConfigListing {
        try Task.checkCancellation()
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        try Task.checkCancellation()

        var jsonFiles: [URL] = []
        var ids = Set<String>()
        for file in files {
            guard let url = Self.fundFileURL(for: file) else { continue }
            ids.insert(url.deletingPathExtension().lastPathComponent)
            if file.pathExtension == "json" {
                jsonFiles.append(file)
            }
        }
        guard !jsonFiles.isEmpty else {
            return FundConfigListing(configs: [], unavailableIDs: ids)
        }

        let orderedJSONFiles = jsonFiles
        let workerCount = max(1, min(maxConcurrency, orderedJSONFiles.count))
        let configReader: @Sendable (URL, JSONDecoder) -> FundData? = readConfig ?? { jsonURL, decoder in
            self.readFundConfig(jsonURL: jsonURL, decoder: decoder)
        }
        let nextIndex = OSAllocatedUnfairLock(initialState: 0)
        let ordered: [FundData?] = await withTaskGroup(of: [(Int, FundData)].self) { group in
            for _ in 0..<workerCount {
                group.addTask(priority: priority) {
                    let decoder = JSONDecoder()
                    var workerResults: [(Int, FundData)] = []
                    while !Task.isCancelled {
                        let index = nextIndex.withLock { current -> Int in
                            let value = current
                            current += 1
                            return value
                        }
                        guard index < orderedJSONFiles.count else { break }
                        if let config = configReader(orderedJSONFiles[index], decoder) {
                            workerResults.append((index, config))
                        }
                    }
                    return workerResults
                }
            }

            var results: [FundData?] = Array(repeating: nil, count: orderedJSONFiles.count)
            for await workerResults in group {
                for (index, config) in workerResults {
                    results[index] = config
                }
            }
            return results
        }
        try Task.checkCancellation()

        let configs = ordered.compactMap { $0 }
        return FundConfigListing(configs: configs, unavailableIDs: ids.subtracting(configs.map(\.id)))
    }

    private nonisolated func readAllFundConfigs(in dir: URL) throws -> FundConfigListing {
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let decoder = JSONDecoder()
        var configs: [FundData] = []
        var ids = Set<String>()
        for file in files {
            guard let url = Self.fundFileURL(for: file) else { continue }
            ids.insert(url.deletingPathExtension().lastPathComponent)
            if file.pathExtension == "json", let config = readFundConfig(jsonURL: file, decoder: decoder) {
                configs.append(config)
            }
        }
        return FundConfigListing(configs: configs, unavailableIDs: ids.subtracting(configs.map(\.id)))
    }

    /// Replace the funds directory with the bundled test-data set.
    ///
    /// `nonisolated` and synchronous so it can run from `EscapeMintApp.init()` —
    /// which is not async — before any view loads. It only touches the
    /// `nonisolated` `fundsDirectory` and the read-only app bundle, so it does
    /// not need the actor's mutable state. Mirrors the test/demo data the
    /// `-loadTestData` launch argument expects.
    ///
    /// Runs before `resolveStorageLocation()`. That is safe only because
    /// `-loadTestData` forces local-only storage, where resolution picks the same
    /// local fallback directory the unresolved store already points at. The
    /// guard keeps an iCloud-capable store from seeding the wrong directory.
    #if DEBUG
    nonisolated func loadTestDataSynchronously() throws {
        guard skipICloud else {
            throw NSError(domain: "FundStore", code: 10, userInfo: [NSLocalizedDescriptionKey: "Test data can only be seeded into local-only storage"])
        }
        let fm = FileManager.default
        let dir = fundsDirectory
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let testFundIds = [
            "coinbasetest-btc", "coinbasetest-cash",
            "robinhoodtest-tqqq", "robinhoodtest-spxl", "robinhoodtest-cash"
        ]
        // Resolve every fixture before deleting anything. A broken test bundle must
        // fail loudly instead of silently launching with a partial data set.
        let fixtures = try testFundIds.map { fundId -> (URL, URL) in
            guard let jsonURL = Bundle.main.url(forResource: fundId, withExtension: "json"),
                  let tsvURL = Bundle.main.url(forResource: fundId, withExtension: "tsv") else {
                throw NSError(domain: "FundStore", code: 5, userInfo: [NSLocalizedDescriptionKey: "Missing test fixture \(fundId)"])
            }
            return (jsonURL, tsvURL)
        }
        stateLock.withLock {
            $0.activeMutations += 1
            $0.mutationGeneration &+= 1
        }
        defer {
            stateLock.withLock {
                $0.activeMutations -= 1
                $0.mutationGeneration &+= 1
            }
        }
        // Delete all existing funds.
        if fm.fileExists(atPath: dir.path(percentEncoded: false)) {
            for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                try fm.removeItem(at: file)
            }
        }
        // Copy test data from the bundle.
        for (index, fixture) in fixtures.enumerated() {
            let fundId = testFundIds[index]
            try fm.copyItem(at: fixture.0, to: dir.appending(path: "\(fundId).json", directoryHint: .notDirectory))
            try fm.copyItem(at: fixture.1, to: dir.appending(path: "\(fundId).tsv", directoryHint: .notDirectory))
        }
    }
    #endif

    /// Read entries for a single fund by its id — nonisolated for true parallel I/O.
    /// Returns `nil` when the TSV is missing (including an iCloud placeholder that has
    /// not downloaded yet) or can't be decoded, so callers never mistake an unreadable
    /// history for an empty one (#157). `[]` means a readable header-only file.
    nonisolated func readFundEntries(id: String) -> [FundEntry]? {
        readFundEntries(id: id, in: fundsDirectory)
    }

    private nonisolated func readFundEntries(id: String, in dir: URL) -> [FundEntry]? {
        guard Self.isSafeFundID(id) else { return nil }
        let tsvURL = dir.appending(path: "\(id).tsv", directoryHint: .notDirectory)
        guard let content = try? String(contentsOf: tsvURL, encoding: .utf8) else { return nil }
        return readableTSV(content)
    }

    private nonisolated func readFundEntriesWithFingerprint(
        id: String,
        in dir: URL
    ) -> FingerprintedReadResult<[FundEntry]> {
        guard Self.isSafeFundID(id) else { return .unavailable }
        let tsvURL = dir.appending(path: "\(id).tsv", directoryHint: .notDirectory)
        switch Self.readFileWithFingerprint(at: tsvURL) {
        case .loaded(let data, let fingerprint):
            guard let content = String(data: data, encoding: .utf8),
                  let entries = readableTSV(content) else {
                return .unavailable
            }
            return .loaded(entries, fingerprint)
        case .changedDuringRead:
            return .changedDuringRead
        case .unavailable:
            return .unavailable
        }
    }

    private nonisolated func parseFundConfig(data: Data, jsonURL: URL, decoder: JSONDecoder) -> FundData? {
        guard var config = try? decoder.decode(FundConfig.self, from: data),
              let platform = config.platform, let ticker = config.ticker else { return nil }
        let filenameID = jsonURL.deletingPathExtension().lastPathComponent
        guard Self.isSafeFundID(filenameID) else { return nil }
        if config.fund_id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            config.fund_id = filenameID
        }
        // File stems are the authoritative storage identity. Accepting a safe but
        // different __fund_id would make this JSON describe one fund while readFund
        // attaches the TSV selected by another fund's filename.
        guard let persistedID = config.fund_id,
              Self.isSafeFundID(persistedID),
              persistedID == filenameID else { return nil }
        config.platform = nil
        config.ticker = nil
        return FundData(platform: platform, ticker: ticker, config: config, entries: [])
    }

    /// Shared JSON config reader — used by both readAllFundConfigs and readFund
    nonisolated func readFundConfig(jsonURL: URL, decoder: JSONDecoder = JSONDecoder()) -> FundData? {
        guard let data = try? Data(contentsOf: jsonURL) else { return nil }
        return parseFundConfig(data: data, jsonURL: jsonURL, decoder: decoder)
    }

    private nonisolated func readFundConfigWithFingerprint(
        jsonURL: URL,
        decoder: JSONDecoder = JSONDecoder()
    ) -> FingerprintedReadResult<FundData> {
        switch Self.readFileWithFingerprint(at: jsonURL) {
        case .loaded(let data, let fingerprint):
            guard let fund = parseFundConfig(data: data, jsonURL: jsonURL, decoder: decoder) else {
                return .unavailable
            }
            return .loaded(fund, fingerprint)
        case .changedDuringRead:
            return .changedDuringRead
        case .unavailable:
            return .unavailable
        }
    }

    func readFund(tsvURL: URL) -> FundData? {
        let configURL = tsvURL.deletingPathExtension().appendingPathExtension("json")
        guard fileManager.fileExists(atPath: tsvURL.path(percentEncoded: false)),
              var fund = readFundConfig(jsonURL: configURL) else { return nil }

        guard let tsvContent = try? String(contentsOf: tsvURL, encoding: .utf8) else { return nil }
        guard let entries = readableTSV(tsvContent) else { return nil }
        fund.entries = entries
        return fund
    }

    func readFundById(_ id: String) -> FundData? {
        resolveStorageLocation()
        guard Self.isSafeFundID(id) else { return nil }
        let tsvURL = fundsDirectory.appending(path: "\(id).tsv", directoryHint: .notDirectory)
        return readFund(tsvURL: tsvURL)
    }

    // MARK: - Write

    /// Re-apply complete file protection to a fund file on iOS. Atomic writes create a
    /// new file via rename (and older iOS in-place overwrites can strip the attribute),
    /// so every write path re-applies it. No-op on macOS. Failures are intentionally
    /// ignored — protection is best-effort hardening, not a correctness requirement.
    private func applyCompleteProtection(to url: URL) {
        Self.applyCompleteProtection(to: url, fileManager: fileManager)
    }

    private nonisolated static func applyCompleteProtection(to url: URL, fileManager: FileManager = .default) {
        #if os(iOS)
        try? fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path(percentEncoded: false))
        #endif
    }

    /// Return a config carrying the identity metadata required by both fund files and backups.
    /// Keeping this transformation independent of file I/O ensures every persistence path
    /// applies the same compatibility invariant.
    private static func configByStampingDiskIdentity(
        _ config: FundConfig,
        id: String,
        platform: String,
        ticker: String
    ) -> FundConfig {
        var stamped = config
        stamped.fund_id = id
        stamped.platform = platform
        stamped.ticker = ticker
        return stamped
    }

    /// Decode a fund config payload in memory, recording the decode for instrumentation.
    private func decodeFundConfig(from configData: Data) throws -> FundConfig {
        pairCommitStats.configJSONDecodes += 1
        return try JSONDecoder().decode(FundConfig.self, from: configData)
    }

    /// Validate raw TSV bytes in memory via UTF-8 decoding and `readableTSV` without
    /// touching disk.
    private func validateTSVData(_ tsvData: Data) throws {
        pairCommitStats.tsvFullParses += 1
        guard let content = String(data: tsvData, encoding: .utf8),
              readableTSV(content) != nil else {
            throw Self.incompletePortfolio
        }
    }

    /// Validate raw JSON config and TSV payloads in memory before committing live files.
    private func validateFundPair(configData: Data, tsvData: Data) throws {
        _ = try decodeFundConfig(from: configData)
        try validateTSVData(tsvData)
    }

    /// Commit a pre-validated fund pair directly to its live files without writing
    /// intermediate temporary files inside `fundsDirectory`. Preserves iCloud placeholder
    /// checks, prior-bytes capture, atomic live writes, rollback, and file protection.
    private func replaceValidatedFundPair(id: String, configData: Data, tsvData: Data) throws {
        try withStorageMutation {
            try requireSafeFundID(id)
            let configURL = fundsDirectory.appending(path: "\(id).json", directoryHint: .notDirectory)
            let tsvURL = fundsDirectory.appending(path: "\(id).tsv", directoryHint: .notDirectory)
            guard !hasICloudPlaceholder(for: configURL), !hasICloudPlaceholder(for: tsvURL) else {
                throw Self.incompletePortfolio
            }
            // Absence is a valid "new pair" state; unreadable existing data is not.
            // Capture both prior files before touching either live member.
            let oldConfig: Data? = if fileManager.fileExists(atPath: configURL.path(percentEncoded: false)) {
                try Data(contentsOf: configURL)
            } else {
                nil
            }
            let oldTSV: Data? = if fileManager.fileExists(atPath: tsvURL.path(percentEncoded: false)) {
                try Data(contentsOf: tsvURL)
            } else {
                nil
            }

            defer {
                // Rollback writes also replace file objects and must retain protection.
                applyCompleteProtection(to: configURL)
                applyCompleteProtection(to: tsvURL)
            }

            pairCommitStats.livePairCommits += 1
            do {
                try configData.write(to: configURL, options: .atomic)
                pairCommitStats.liveFileWrites += 1
                try tsvData.write(to: tsvURL, options: .atomic)
                pairCommitStats.liveFileWrites += 1
                recordFundMutation(id: id)
            } catch {
                // Best-effort rollback is still preferable to leaving a known partial
                // update. If rollback itself fails, report that explicitly rather than
                // pretending the prior pair survived.
                do {
                    if let oldConfig { try oldConfig.write(to: configURL, options: .atomic) }
                    else if fileManager.fileExists(atPath: configURL.path(percentEncoded: false)) { try fileManager.removeItem(at: configURL) }
                    if let oldTSV { try oldTSV.write(to: tsvURL, options: .atomic) }
                    else if fileManager.fileExists(atPath: tsvURL.path(percentEncoded: false)) { try fileManager.removeItem(at: tsvURL) }
                } catch {
                    throw NSError(domain: "FundStore", code: 4, userInfo: [NSLocalizedDescriptionKey: "Fund update failed and rollback could not be completed: \(error.localizedDescription)"])
                }
                throw error
            }
        }
    }

    func writeFund(_ fund: FundData, allowClearingEntries: Bool) throws {
        resolveStorageLocation()
        try requireSafeFundID(fund.id)
        if fund.entries.isEmpty, !allowClearingEntries {
            try requireNoEntriesToClear(fundId: fund.id)
        }
        guard Self.hasReadableEntries(fund.entries) else {
            throw Self.incompletePortfolio
        }

        // Write config with metadata.
        let configWithMeta = Self.configByStampingDiskIdentity(
            fund.config,
            id: fund.id,
            platform: fund.platform,
            ticker: fund.ticker
        )
        let configData = try JSONEncoder.pretty.encode(configWithMeta)
        let tsvData = Data(buildTSV(fund.entries).utf8)
        try replaceValidatedFundPair(id: fund.id, configData: configData, tsvData: tsvData)
    }

    /// Keep linked additions in one actor turn, so a disk reload cannot observe
    /// just the asset while its cash fund has yet to be persisted.
    func writeFunds(_ funds: [FundData]) throws {
        resolveStorageLocation()
        try withStorageMutation {
            // A synced pair can arrive after creation was validated in the UI.
            // Check every destination before writing either the asset or its cash fund.
            for fund in funds {
                try requireNoFundFiles(id: fund.id)
            }
            var firstError: (any Error)?
            for fund in funds {
                do { try writeFund(fund, allowClearingEntries: false) }
                catch { if firstError == nil { firstError = error } }
            }
            if let firstError { throw firstError }
        }
    }

    /// Refuse an ID whose pair, or an iCloud placeholder for it, is already there.
    private func requireNoFundFiles(id: String) throws {
        try requireSafeFundID(id)
        for ext in ["json", "tsv"] {
            let url = fundsDirectory.appending(path: "\(id).\(ext)", directoryHint: .notDirectory)
            if fileManager.fileExists(atPath: url.path(percentEncoded: false)) || hasICloudPlaceholder(for: url) {
                throw CocoaError(.fileWriteFileExists)
            }
        }
    }

    /// Persist a renamed pair without an actor re-entrancy gap between creating
    /// the new identity and removing the old one.
    func renameFund(from oldId: String, to newFund: FundData) async throws {
        try renameFund(from: oldId, to: newFund, removeLocalCopy: true, removeSyncedCopy: true)
    }

    private func renameFund(
        from oldId: String,
        to newFund: FundData,
        removeLocalCopy shouldRemoveLocalCopy: Bool,
        removeSyncedCopy shouldRemoveSyncedCopy: Bool
    ) throws {
        resolveStorageLocation()
        try withStorageMutation {
            try requireSafeFundID(oldId)
            if oldId != newFund.id {
                try requireNoFundFiles(id: newFund.id)
            }
            // A rename never clears history: the empty-entries guard in `writeFund`
            // refuses to replace a non-empty or unreadable TSV with a header-only file.
            try writeFund(newFund, allowClearingEntries: false)
            if oldId != newFund.id {
                try deleteFund(
                    id: oldId,
                    removeLocalCopy: shouldRemoveLocalCopy,
                    removeSyncedCopy: shouldRemoveSyncedCopy
                )
            }
        }
    }

    /// Keep an entire platform rename on the storage actor without suspension
    /// between pairs. Every write uses the caller's already-committed aggregate.
    /// All or nothing: a failure restores the pairs already moved, so the rename
    /// can be retried instead of leaving the platform split across two names.
    func renameFunds(_ edits: [(oldId: String, newFund: FundData)]) async throws {
        resolveStorageLocation()
        try withStorageMutation {
            // Captured pair by pair, so a rollback never touches a fund the batch didn't reach.
            var originals: [URL: Data?] = [:]
            var removedIds: [String] = []
            do {
                for edit in edits {
                    for id in [edit.oldId, edit.newFund.id] {
                        try requireSafeFundID(id)
                        for ext in ["json", "tsv"] {
                            let url = fundsDirectory.appending(path: "\(id).\(ext)", directoryHint: .notDirectory)
                            guard originals[url] == nil else { continue }
                            let exists = fileManager.fileExists(atPath: url.path(percentEncoded: false))
                            originals[url] = .some(exists ? try Data(contentsOf: url) : nil)
                        }
                    }
                    try renameFund(from: edit.oldId, to: edit.newFund, removeLocalCopy: false, removeSyncedCopy: false)
                    if edit.oldId != edit.newFund.id {
                        removedIds.append(edit.oldId)
                    }
                }
                if isICloud, let localFunds = localFundsDirectory(), localFunds != fundsDirectory {
                    for id in removedIds {
                        for ext in ["json", "tsv"] {
                            let url = localFunds.appending(path: "\(id).\(ext)", directoryHint: .notDirectory)
                            guard originals[url] == nil else { continue }
                            let exists = fileManager.fileExists(atPath: url.path(percentEncoded: false))
                            originals[url] = .some(exists ? try Data(contentsOf: url) : nil)
                        }
                        try deleteFundFiles(id: id, in: localFunds)
                    }
                }
            } catch {
                restoreFiles(originals)
                throw error
            }
            if isICloud, let localFunds = localFundsDirectory(), localFunds != fundsDirectory {
                removeSyncedCopies(ids: removedIds)
            }
        }
    }

    /// Best-effort return of each file to its captured contents (`nil` = absent).
    /// Untouched files are skipped, and one failure doesn't stop the rest.
    private func restoreFiles(_ originals: [URL: Data?]) {
        for (url, data) in originals {
            do {
                if let data {
                    guard (try? Data(contentsOf: url)) != data else { continue }
                    try data.write(to: url, options: .atomic)
                    applyCompleteProtection(to: url)
                } else if fileManager.fileExists(atPath: url.path(percentEncoded: false)) {
                    try fileManager.removeItem(at: url)
                }
            } catch {
                Self.logger.error("Couldn't restore \(url.lastPathComponent, privacy: .private) after a failed rename: \(error)")
            }
        }
    }

    /// True when iCloud holds a legacy `.name.icloud` stub for `url` — the file exists
    /// in the cloud but hasn't downloaded, so writing `url` would race the real copy.
    private nonisolated static func hasICloudPlaceholder(for url: URL, fileManager: FileManager) -> Bool {
        let stub = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud", directoryHint: .notDirectory)
        return fileManager.fileExists(atPath: stub.path(percentEncoded: false))
    }

    private func hasICloudPlaceholder(for url: URL) -> Bool {
        Self.hasICloudPlaceholder(for: url, fileManager: fileManager)
    }

    /// Storage-level guard against the #157 data loss: writing an empty entry list must
    /// not replace a TSV that still holds entries, can't be read, or hasn't downloaded
    /// yet. Only an explicit clear (`allowClearingEntries`) may do that.
    private func requireNoEntriesToClear(fundId: String) throws {
        let tsvURL = fundsDirectory.appending(path: "\(fundId).tsv", directoryHint: .notDirectory)
        let hasFile = fileManager.fileExists(atPath: tsvURL.path(percentEncoded: false))
        guard hasFile || hasICloudPlaceholder(for: tsvURL) else { return }
        if hasFile, readFundEntries(id: fundId)?.isEmpty == true { return }
        throw NSError(domain: "FundStore", code: 6, userInfo: [
            NSLocalizedDescriptionKey: "Refusing to replace the transaction history of \(fundId) with an empty list"
        ])
    }

    /// URL of a fund's TSV, throwing when the id is unsafe or the file is missing
    /// (for example an iCloud-evicted placeholder), so callers surface the failure
    /// instead of reporting a write that never reached disk.
    private func existingTSVURL(fundId: String) throws -> URL {
        try requireSafeFundID(fundId)
        let tsvURL = fundsDirectory.appending(path: "\(fundId).tsv", directoryHint: .notDirectory)
        guard fileManager.fileExists(atPath: tsvURL.path(percentEncoded: false)) else {
            throw NSError(domain: "FundStore", code: 5, userInfo: [NSLocalizedDescriptionKey: "Fund file not found: \(fundId)"])
        }
        return tsvURL
    }

    /// First line of a TSV (without CR/LF), reading only the leading bytes.
    private static func firstLine(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 4096) ?? Data()
        let end = head.firstIndex(where: { $0 == 0x0A }) ?? head.endIndex
        var line = String(decoding: head[head.startIndex..<end], as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        return line
    }

    /// Fall back to a full read if the last row starts outside our bounded
    /// tail or lacks a line terminator. Appending there could join two rows.
    private static func canAppendInPlace(to url: URL, date: String) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let start = size > 4096 ? size - 4096 : 0
        try handle.seek(toOffset: start)
        guard let tail = try handle.readToEnd(), tail.last == 0x0A else { return false }
        let lines = tail.split(separator: 0x0A)
        guard lines.count > 1 else { return start == 0 }
        let lastDate = lines[lines.count - 1].prefix { $0 != 0x09 }
        return !lastDate.isEmpty && String(decoding: lastDate, as: UTF8.self) <= date
    }

    func appendEntry(fundId: String, entry: FundEntry) throws {
        resolveStorageLocation()
        try withStorageMutation {
            try requireSafeFundID(fundId)
            let tsvURL = try existingTSVURL(fundId: fundId)
            // `readableTSV` maps rows through the file's own header, so the fast in-place
            // append is only valid when that header is the canonical one. Legacy headers
            // (older web exports, bundled fixtures) are normalized by a full rewrite.
            // A backdated entry also takes the rewrite so the file stays in date order (#161).
            let header = try Self.firstLine(of: tsvURL)
            let includesFormulas = header == formulaHeader
            guard includesFormulas || (header == standardHeader && entry.formulas == nil),
                  try Self.canAppendInPlace(to: tsvURL, date: entry.date) else {
                guard var entries = readFundEntries(id: fundId) else { throw Self.incompletePortfolio }
                insertChronologically(entry, into: &entries)
                try buildTSV(entries).write(to: tsvURL, atomically: true, encoding: .utf8)
                applyCompleteProtection(to: tsvURL)
                recordFundMutation(id: fundId)
                return
            }
            let line = serializeRow(entry, includesFormulas: includesFormulas) + "\n"
            guard let lineData = line.data(using: .utf8) else {
                throw NSError(domain: "FundStore", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode entry as UTF-8"])
            }
            let handle = try FileHandle(forWritingTo: tsvURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: lineData)

            // Atomicity trade-off: this is an in-place FileHandle append, not an atomic
            // rewrite. A crash mid-write could leave a truncated final line. We accept that
            // because a full atomic rewrite (read all + serialize + atomic replace) per
            // single-entry append is too costly for hot paths. The risk is bounded: a
            // truncated final row loses its trailing columns (the leading `date` column is
            // written first), and `parseEntryRow` defensively drops any row whose `date`
            // column is empty — so a partial line cannot poison APY/gain math as a zeroed
            // entry. Worst case is the silent loss of the single in-flight append.
            // Re-apply complete file protection like the sibling atomic write paths
            // (writeFund/replaceEntries). An in-place append does not create a new file,
            // but re-applying keeps the attribute consistent across all TSV write paths.
            applyCompleteProtection(to: tsvURL)
            recordFundMutation(id: fundId)
        }
    }

    /// Append a logical multi-fund transaction (for example, a primary entry and
    /// its cash-fund counterpart) in one non-suspending actor operation. Validate
    /// every destination before writing the first row so another mutation cannot
    /// interleave between members of the batch. Partial failures are reconciled
    /// via explicit reload rather than speculative rollback so external or iCloud
    /// edits are never overwritten.
    func appendEntries(_ writes: [(fundId: String, entry: FundEntry)]) async throws {
        resolveStorageLocation()
        try withStorageMutation {
            for write in writes {
                _ = try existingTSVURL(fundId: write.fundId)
            }
            for write in writes {
                try appendEntry(fundId: write.fundId, entry: write.entry)
            }
        }
    }

    func replaceEntries(fundId: String, entries: [FundEntry], allowClearingEntries: Bool) throws {
        try replaceEntries([(fundId: fundId, entries: entries, allowClearingEntries: allowClearingEntries)])
    }

    /// Replace entries across a logical multi-fund transaction (for example, a
    /// trading fund and its platform cash fund) in one non-suspending actor
    /// operation. Pre-validate every destination before writing the first file.
    func replaceEntries(_ writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)]) throws {
        resolveStorageLocation()
        try withStorageMutation {
            var targets: [(fundId: String, tsvURL: URL, entries: [FundEntry])] = []
            targets.reserveCapacity(writes.count)
            for write in writes {
                try requireSafeFundID(write.fundId)
                let tsvURL = try existingTSVURL(fundId: write.fundId)
                if write.entries.isEmpty, !write.allowClearingEntries {
                    try requireNoEntriesToClear(fundId: write.fundId)
                }
                targets.append((fundId: write.fundId, tsvURL: tsvURL, entries: write.entries))
            }
            for target in targets {
                let tsv = buildTSV(target.entries)
                try tsv.write(to: target.tsvURL, atomically: true, encoding: .utf8)
                // Re-apply file protection after atomic write (atomic creates a new file via rename)
                applyCompleteProtection(to: target.tsvURL)
                recordFundMutation(id: target.fundId)
            }
        }
    }

    private enum ConfigMutation<Result> {
        case write(FundConfig, Result)
        case skip(Result)
    }

    /// Shared read-modify-write helper for on-disk fund config JSON files.
    /// Returns `nil` when the config file does not exist (unless `guardUnavailablePair`
    /// is enabled and a TSV or iCloud placeholder indicates the fund pair exists).
    private func mutateConfig<Result>(
        fundId: String,
        guardUnavailablePair: Bool,
        decoder: JSONDecoder = JSONDecoder(),
        encoder: JSONEncoder = JSONEncoder.pretty,
        transform: (FundConfig) -> ConfigMutation<Result>
    ) throws -> Result? {
        try requireSafeFundID(fundId)
        let configURL = fundsDirectory.appending(path: "\(fundId).json", directoryHint: .notDirectory)
        guard fileManager.fileExists(atPath: configURL.path(percentEncoded: false)) else {
            if guardUnavailablePair {
                // `nil` tells the caller the pair doesn't exist yet and may be written whole.
                // A TSV (or an iCloud stub for either file) means the pair exists but the config
                // isn't available here; recreating it from memory could clobber the real
                // history, so report a failure instead (#157).
                let tsvURL = fundsDirectory.appending(path: "\(fundId).tsv", directoryHint: .notDirectory)
                if fileManager.fileExists(atPath: tsvURL.path(percentEncoded: false))
                    || hasICloudPlaceholder(for: tsvURL)
                    || hasICloudPlaceholder(for: configURL) {
                    throw NSError(domain: "FundStore", code: 7, userInfo: [
                        NSLocalizedDescriptionKey: "Fund config isn't available yet: \(fundId)"
                    ])
                }
            }
            return nil
        }

        let existing = try Data(contentsOf: configURL)
        let existingConfig = try decoder.decode(FundConfig.self, from: existing)
        switch transform(existingConfig) {
        case .write(let updated, let result):
            let data = try encoder.encode(updated)
            try withStorageMutation {
                try data.write(to: configURL, options: .atomic)
                // Re-apply file protection after atomic write — non-atomic in-place overwrites
                // on older iOS can strip the protection attribute.
                applyCompleteProtection(to: configURL)
                recordFundMutation(id: fundId)
            }
            return result
        case .skip(let result):
            return result
        }
    }

    /// Updates a fund's config JSON. Returns `false` (without throwing) when the fund's
    /// file doesn't exist yet — addFund/recompute can race with writeFund, so callers
    /// must NOT assume a successful return means bytes hit the disk. Use the return value
    /// to gate any in-memory state that "shadows" the on-disk config.
    @discardableResult
    func updateConfig(fundId: String, config: FundConfig) throws -> Bool {
        resolveStorageLocation()
        return try mutateConfig(fundId: fundId, guardUnavailablePair: true) { existingConfig -> ConfigMutation<Bool> in
            var updated = config
            // Preserve identity fields from disk. The caller-provided config might be missing or
            // stale on these (e.g. a settings-view edit that only updates DCA params), and a
            // mismatched fund_id would break FundData.id and every downstream lookup.
            updated.platform = existingConfig.platform
            updated.ticker = existingConfig.ticker
            updated.fund_id = existingConfig.fund_id
            return .write(updated, true)
        } ?? false
    }

    /// Actor-owned, status-only read-modify-write against the latest on-disk config JSON.
    /// Preserves every unrelated on-disk field (including concurrently persisted
    /// `history_cache`, `chart_bounds`, and identity metadata) and only writes when the
    /// on-disk status matches `expected` (if provided). Returns the exact committed config.
    func updateFundStatus(
        fundId: String,
        expected: FundStatus?,
        to status: FundStatus
    ) throws -> FundStatusUpdateResult {
        resolveStorageLocation()
        return try mutateConfig(fundId: fundId, guardUnavailablePair: true) { existingConfig -> ConfigMutation<FundStatusUpdateResult> in
            let currentStatus = existingConfig.status ?? .active
            if let expected, currentStatus != expected {
                return .skip(.statusMismatch(current: existingConfig))
            }
            var updated = existingConfig
            updated.status = status
            return .write(updated, .updated(updated))
        } ?? .missing
    }

    /// Read-modify-write of the `history_cache` slot on a fund's config JSON. The write is
    /// still a full atomic rewrite of the file, but the encoded bytes are based on the latest
    /// *on-disk* config (re-read here) rather than an in-memory snapshot — so concurrent edits
    /// to other fields (chart_bounds, etc.) that landed on disk between recompute and this
    /// write are preserved. Returns `false` if the fund file doesn't exist yet (addFund /
    /// recompute can race writeFund).
    @discardableResult
    func updateHistoryCache(fundId: String, cache: FundHistoryCache?) throws -> Bool {
        resolveStorageLocation()
        return try mutateConfig(fundId: fundId, guardUnavailablePair: false) { existingConfig -> ConfigMutation<Bool> in
            var updated = existingConfig
            updated.history_cache = cache
            return .write(updated, true)
        } ?? false
    }

    /// Batch read-modify-write of `history_cache` across multiple funds in a single actor
    /// turn. Reuses one `JSONDecoder` and one `JSONEncoder.pretty`, checks `Task.isCancelled`
    /// before each write, preserves unrelated on-disk config fields, and isolates per-fund
    /// failures so one unreadable file does not abort the remaining funds.
    func updateHistoryCaches(_ updates: [(fundId: String, cache: FundHistoryCache?)]) -> HistoryCacheBatchResult {
        guard !updates.isEmpty else { return HistoryCacheBatchResult() }
        resolveStorageLocation()
        let decoder = JSONDecoder()
        let encoder = JSONEncoder.pretty
        var result = HistoryCacheBatchResult()
        result.writtenFundIds.reserveCapacity(updates.count)

        withStorageMutation {
            for update in updates {
                guard !Task.isCancelled else { break }
                do {
                    let wrote = try mutateConfig(
                        fundId: update.fundId,
                        guardUnavailablePair: false,
                        decoder: decoder,
                        encoder: encoder
                    ) { existingConfig -> ConfigMutation<Bool> in
                        var updated = existingConfig
                        updated.history_cache = update.cache
                        return .write(updated, true)
                    } ?? false
                    if wrote {
                        result.writtenFundIds.insert(update.fundId)
                    }
                } catch {
                    result.failures.append(.init(fundId: update.fundId, error: error))
                }
            }
        }
        return result
    }

    func deleteFund(id: String) throws {
        try deleteFund(id: id, removeLocalCopy: true, removeSyncedCopy: true)
    }

    private func deleteFund(
        id: String,
        removeLocalCopy shouldRemoveLocalCopy: Bool = true,
        removeSyncedCopy shouldRemoveSyncedCopy: Bool
    ) throws {
        resolveStorageLocation()
        try requireSafeFundID(id)
        try withStorageMutation {
            try deleteFundFiles(id: id, in: fundsDirectory)
            recordFundMutation(id: id)
            if isICloud, let localFunds = localFundsDirectory(), localFunds != fundsDirectory {
                if shouldRemoveLocalCopy {
                    try deleteFundFiles(id: id, in: localFunds)
                }
                if shouldRemoveSyncedCopy {
                    removeSyncedCopy(id: id)
                }
            }
        }
    }

    func deletePlatform(named platform: String) throws -> Int {
        resolveStorageLocation()
        let cleanPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanPlatform.isEmpty else { return 0 }

        var deletedIds = Set<String>()
        defer {
            if isICloud {
                removeSyncedCopies(ids: deletedIds)
            }
        }
        let dirs = deletionDirectories()
        try withStorageMutation {
            for dir in dirs {
                let ids = fundIds(onPlatform: cleanPlatform, in: dir)
                for id in ids {
                    try deleteFundFiles(id: id, in: dir)
                    recordFundMutation(id: id)
                    deletedIds.insert(id)
                }
            }
        }
        return deletedIds.count
    }

    /// Back up all readable fund pairs off-actor with bounded parallel reads and a
    /// detached atomic JSON write, then validate the snapshot fence and compare exact
    /// on-disk fingerprints under the shared directory mutation lock before deleting
    /// only the unchanged pairs included in the committed backup.
    nonisolated func backupAndClearFunds() async throws -> (count: Int, backupURL: URL?) {
        for _ in 0..<Self.maxBackupExportScanAttempts {
            guard let (records, fence) = try await scanConsistentDirectoryForBackupClearAttempt() else {
                continue
            }
            guard !records.isEmpty else {
                if try await validateEmptyBackupClear(fence: fence) {
                    return (0, nil)
                }
                continue
            }

            let funds = records.map(\.fund)
            let backupsDir = backupsDirectory
            let writeHook = backupExportWriteHookLock.withLock { $0 }
            let writeTask = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                writeHook?()
                try Task.checkCancellation()
                return try Self.writeBackupDocument(funds, in: backupsDir)
            }
            let backupURL = try await withTaskCancellationHandler {
                try await writeTask.value
            } onCancel: {
                writeTask.cancel()
            }

            if Task.isCancelled {
                try? FileManager.default.removeItem(at: backupURL)
                throw CancellationError()
            }

            if try await commitBackupClear(records: records, backupURL: backupURL, fence: fence) {
                return (records.count, backupURL)
            }
        }

        // Sustained concurrent mutations exhausted off-actor retries; fall back to a
        // shared-lock serialized pass so Clear All Data always makes forward progress.
        try Task.checkCancellation()
        return try await backupAndClearFundsSynchronously()
    }

    private func validateEmptyBackupClear(fence: ScanFence) throws -> Bool {
        guard isScanFenceValid(fence) else {
            return false
        }
        // An empty cloud listing cannot authorize deleting local-only data.
        if isICloud, let local = localFundsDirectory(), fileManager.fileExists(atPath: local.path(percentEncoded: false)),
           try !fileManager.contentsOfDirectory(atPath: local.path(percentEncoded: false)).isEmpty {
            throw Self.incompletePortfolio
        }
        return true
    }

    private func matchesBackedUpFundOnDisk(_ record: BackedUpFundRecord, in directory: URL) -> Bool {
        guard Self.isSafeFundID(record.fund.id) else { return false }
        let configURL = directory.appending(path: "\(record.fund.id).json", directoryHint: .notDirectory)
        let tsvURL = directory.appending(path: "\(record.fund.id).tsv", directoryHint: .notDirectory)
        guard !hasICloudPlaceholder(for: configURL), !hasICloudPlaceholder(for: tsvURL) else {
            return false
        }
        return Self.matchesFileFingerprint(at: configURL, expected: record.configFingerprint)
            && Self.matchesFileFingerprint(at: tsvURL, expected: record.tsvFingerprint)
    }

    private func commitBackupClear(
        records: [BackedUpFundRecord],
        backupURL: URL,
        fence: ScanFence
    ) throws -> Bool {
        if Task.isCancelled {
            try? fileManager.removeItem(at: backupURL)
            throw CancellationError()
        }
        guard isScanFenceValid(fence) else {
            try? fileManager.removeItem(at: backupURL)
            return false
        }
        let committed = try clearBackedUpFundsIfUnchanged(
            records,
            backupURL: backupURL,
            expectedDirectory: fence.fundsDirectory
        )
        guard committed else {
            try? fileManager.removeItem(at: backupURL)
            return false
        }
        return true
    }

    /// Shared-lock serialized fallback when sustained concurrent mutations exhaust
    /// off-actor retries. Holds the shared directory mutation lock across validation,
    /// backup, and compare-and-delete so no cooperating writer can interleave, and still
    /// verifies on-disk fingerprints before deleting any fund pair.
    private func backupAndClearFundsSynchronously() throws -> (count: Int, backupURL: URL?) {
        resolveStorageLocation()
        return try withStorageMutation {
            try Task.checkCancellation()
            let records = try readFundsWithFingerprintsForBackupSynchronously()
            guard !records.isEmpty else {
                // An empty cloud listing cannot authorize deleting local-only data.
                if isICloud, let local = localFundsDirectory(), fileManager.fileExists(atPath: local.path(percentEncoded: false)),
                   try !fileManager.contentsOfDirectory(atPath: local.path(percentEncoded: false)).isEmpty {
                    throw Self.incompletePortfolio
                }
                return (0, nil)
            }
            let funds = records.map(\.fund)
            let backupURL = try saveBackup(funds, in: backupsDirectory)
            try Task.checkCancellation()
            let deletedCount = try clearBackedUpFundsComparingFingerprints(
                records,
                backupURL: backupURL
            )
            return (deletedCount, backupURL)
        }
    }

    /// All-or-nothing compare-and-delete under the shared directory mutation lock.
    /// Returns `false` without deleting anything if any backed-up fund pair changed or
    /// disappeared on disk since the off-actor scan (e.g. written by another `FundStore`
    /// instance or external process).
    private func clearBackedUpFundsIfUnchanged(
        _ records: [BackedUpFundRecord],
        backupURL: URL,
        expectedDirectory: URL
    ) throws -> Bool {
        var deletedIds: [String] = []
        deletedIds.reserveCapacity(records.count)
        defer {
            if isICloud {
                removeSyncedCopies(ids: deletedIds)
            }
        }
        return try withStorageMutation {
            try Task.checkCancellation()
            guard fundsDirectory == expectedDirectory else {
                return false
            }
            for record in records where !matchesBackedUpFundOnDisk(record, in: fundsDirectory) {
                return false
            }
            recordPortfolioWideMutation()
            // The local fallback may contain changes made while offline. Preserve
            // its exact bytes outside the migration path instead of erasing them.
            if isICloud, let local = localFundsDirectory(), local.standardizedFileURL != fundsDirectory.standardizedFileURL,
               fileManager.fileExists(atPath: local.path(percentEncoded: false)) {
                let archive = backupURL.deletingPathExtension().appendingPathExtension("local")
                try fileManager.moveItem(at: local, to: archive)
            }
            for record in records {
                try deleteFundFiles(id: record.fund.id, in: fundsDirectory)
                recordFundMutation(id: record.fund.id)
                deletedIds.append(record.fund.id)
            }
            return true
        }
    }

    /// Compare-and-delete for the synchronous fallback path. Only deletes fund pairs
    /// whose on-disk files still match the exact fingerprinted bytes included in
    /// `backupURL`, preserving any uncoordinated external update made during backup.
    private func clearBackedUpFundsComparingFingerprints(
        _ records: [BackedUpFundRecord],
        backupURL: URL
    ) throws -> Int {
        var deletedIds: [String] = []
        deletedIds.reserveCapacity(records.count)
        defer {
            if isICloud {
                removeSyncedCopies(ids: deletedIds)
            }
        }
        return try withStorageMutation {
            try Task.checkCancellation()
            let matchingRecords = records.filter { matchesBackedUpFundOnDisk($0, in: fundsDirectory) }
            guard !matchingRecords.isEmpty else {
                try? fileManager.removeItem(at: backupURL)
                throw NSError(domain: "FundStore", code: Self.directImportConflictErrorCode, userInfo: [
                    NSLocalizedDescriptionKey: "Portfolio changed concurrently during backup and clear. Please try again."
                ])
            }
            recordPortfolioWideMutation()
            // The local fallback may contain changes made while offline. Preserve
            // its exact bytes outside the migration path instead of erasing them.
            if matchingRecords.count == records.count,
               isICloud, let local = localFundsDirectory(), local.standardizedFileURL != fundsDirectory.standardizedFileURL,
               fileManager.fileExists(atPath: local.path(percentEncoded: false)) {
                let archive = backupURL.deletingPathExtension().appendingPathExtension("local")
                try fileManager.moveItem(at: local, to: archive)
            }
            for record in matchingRecords {
                try deleteFundFiles(id: record.fund.id, in: fundsDirectory)
                recordFundMutation(id: record.fund.id)
                deletedIds.append(record.fund.id)
            }
            return deletedIds.count
        }
    }

    private func deleteFundFiles(id: String, in directory: URL) throws {
        try withStorageMutation {
            try requireSafeFundID(id)
            let tsvURL = directory.appending(path: "\(id).tsv", directoryHint: .notDirectory)
            let configURL = directory.appending(path: "\(id).json", directoryHint: .notDirectory)
            if fileManager.fileExists(atPath: tsvURL.path(percentEncoded: false)) {
                try fileManager.removeItem(at: tsvURL)
            }
            if fileManager.fileExists(atPath: configURL.path(percentEncoded: false)) {
                try fileManager.removeItem(at: configURL)
            }
        }
    }

    private func deletionDirectories() -> [URL] {
        var dirs = [fundsDirectory]
        if isICloud, let localFunds = localFundsDirectory(), localFunds != fundsDirectory {
            dirs.append(localFunds)
        }
        return dirs
    }

    private func localFundsDirectory() -> URL? {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appending(path: "funds", directoryHint: .isDirectory)
    }

    private func fundIds(onPlatform platform: String, in directory: URL) -> Set<String> {
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return Set(files.compactMap { file in
            guard file.pathExtension == "json",
                  let config = decodeJSONFile(file, as: FundConfig.self),
                  config.platform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == platform else {
                return nil
            }
            return file.deletingPathExtension().lastPathComponent
        })
    }

    /// Delete all funds belonging to test platforms (coinbasetest, robinhoodtest, demo, etc.)
    func deleteTestFunds() throws -> Int {
        // Deletion needs no entries, so funds still waiting for their TSV count too.
        resolveStorageLocation()
        let listing = try readAllFundConfigs()
        var deletedIds: [String] = []
        defer {
            if isICloud, let localFunds = localFundsDirectory(), localFunds != fundsDirectory {
                removeSyncedCopies(ids: deletedIds)
            }
        }
        try withStorageMutation {
            for fund in listing.configs where isTestPlatform(fund.platform) {
                try deleteFund(id: fund.id, removeSyncedCopy: false)
                deletedIds.append(fund.id)
            }
        }
        return deletedIds.count
    }

    /// Count how many test funds currently exist.
    /// Runs off the actor executor after storage resolution so concurrent actor writes do not block.
    /// Re-scans if storage switches directories mid-scan (e.g. deferred iCloud recovery).
    nonisolated func testFundCount() async -> Int {
        await resolveStorageLocation()
        while true {
            let dir = fundsDirectory
            let listing = try? await readAllFundConfigsAsync(in: dir, priority: .utility)
            let count = listing?.configs.filter { isTestPlatform($0.platform) }.count ?? 0
            if let hook = statsScanSuspendHookLock.withLock({ $0 }) {
                await hook()
            }
            if fundsDirectory == dir || Task.isCancelled {
                return count
            }
        }
    }

    /// Load bundled test data (5 funds matching the web app's test dataset)
    func loadTestData() throws -> Int {
        resolveStorageLocation()
        let testFundIds = [
            "coinbasetest-btc",
            "coinbasetest-cash",
            "robinhoodtest-tqqq",
            "robinhoodtest-spxl",
            "robinhoodtest-cash"
        ]

        // Remove existing test funds first
        return try withStorageMutation {
            _ = try deleteTestFunds()

            var loaded = 0
            for fundId in testFundIds {
                guard let jsonURL = Bundle.main.url(forResource: fundId, withExtension: "json"),
                      let tsvURL = Bundle.main.url(forResource: fundId, withExtension: "tsv") else {
                    continue
                }

                let destJSON = fundsDirectory.appending(path: "\(fundId).json", directoryHint: .notDirectory)
                let destTSV = fundsDirectory.appending(path: "\(fundId).tsv", directoryHint: .notDirectory)

                try? fileManager.removeItem(at: destJSON)
                try? fileManager.removeItem(at: destTSV)

                try fileManager.copyItem(at: jsonURL, to: destJSON)
                try fileManager.copyItem(at: tsvURL, to: destTSV)
                recordFundMutation(id: fundId)
                loaded += 1
            }
            return loaded
        }
    }

    // MARK: - Import

    /// Scan and validate a folder of per-fund `.tsv` and `.json` pairs off-actor without
    /// modifying any live portfolio files. Returns staged valid pairs alongside skipped/invalid items.
    nonisolated func prepareDirectoryImport(from sourceDir: URL) async throws -> PreparedBackupImport {
        try Task.checkCancellation()
        let staged = try await stageDirectoryImport(from: sourceDir)
        try Task.checkCancellation()
        await recordDirectoryStagingStats(
            configJSONDecodes: staged.configJSONDecodes,
            tsvFullParses: staged.tsvFullParses
        )
        return staged.prepared
    }

    private struct DirectoryImportItemOutcome: Sendable {
        let index: Int
        let staged: StagedBackupFund?
        let skipped: SkippedImportFund?
        let configJSONDecodes: Int
        let tsvFullParses: Int
    }

    private nonisolated static func stageDirectoryImportItem(
        tsvFile: URL,
        in sourceDir: URL,
        index: Int
    ) -> DirectoryImportItemOutcome {
        let baseName = tsvFile.deletingPathExtension().lastPathComponent
        guard isSafeFundID(baseName) else {
            logger.warning("skipping directory import with unsafe id: \(baseName, privacy: .private)")
            return DirectoryImportItemOutcome(
                index: index,
                staged: nil,
                skipped: SkippedImportFund(id: baseName, reason: "Invalid or unsafe fund identifier"),
                configJSONDecodes: 0,
                tsvFullParses: 0
            )
        }
        let jsonFile = sourceDir.appending(path: "\(baseName).json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: jsonFile.path(percentEncoded: false)) else {
            return DirectoryImportItemOutcome(
                index: index,
                staged: nil,
                skipped: SkippedImportFund(id: baseName, reason: "Missing config (.json) file"),
                configJSONDecodes: 0,
                tsvFullParses: 0
            )
        }
        var configJSONDecodes = 0
        var tsvFullParses = 0
        do {
            let configData = try Data(contentsOf: jsonFile)
            let tsvData = try Data(contentsOf: tsvFile)
            // Do not let a mismatched persisted identifier redirect this pair.
            configJSONDecodes += 1
            var config = try JSONDecoder().decode(FundConfig.self, from: configData)
            if let persistedID = config.fund_id, !persistedID.isEmpty,
               persistedID != baseName || !isSafeFundID(persistedID) {
                throw NSError(domain: "FundStore", code: 6, userInfo: [NSLocalizedDescriptionKey: "Directory import ID does not match file name"])
            }
            // `readFundConfig` requires persisted __platform and __ticker; reject missing or
            // blank metadata during preflight rather than deriving from filename (persisted IDs
            // can survive rename) or replacing a readable live fund with an unreadable pair.
            let rawPlatform = config.platform
            let rawTicker = config.ticker
            let hasPlatform = !(rawPlatform?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasTicker = !(rawTicker?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if !hasPlatform || !hasTicker {
                let missing: String
                if !hasPlatform && !hasTicker {
                    missing = "platform and ticker"
                } else if !hasPlatform {
                    missing = "platform"
                } else {
                    missing = "ticker"
                }
                throw NSError(
                    domain: "FundStore",
                    code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "Directory import config is missing required \(missing) metadata"]
                )
            }
            tsvFullParses += 1
            guard let content = String(data: tsvData, encoding: .utf8),
                  let entries = readableTSV(content) else {
                throw incompletePortfolio
            }
            if config.fund_id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                config.fund_id = baseName
            }
            config.platform = nil
            config.ticker = nil
            let fundData = FundData(
                platform: rawPlatform ?? "",
                ticker: rawTicker ?? "",
                config: config,
                entries: entries
            )
            return DirectoryImportItemOutcome(
                index: index,
                staged: StagedBackupFund(id: baseName, configData: configData, tsvData: tsvData, fundData: fundData),
                skipped: nil,
                configJSONDecodes: configJSONDecodes,
                tsvFullParses: tsvFullParses
            )
        } catch {
            logger.warning("skipping directory fund '\(baseName, privacy: .private)': \(error.localizedDescription, privacy: .public)")
            return DirectoryImportItemOutcome(
                index: index,
                staged: nil,
                skipped: SkippedImportFund(id: baseName, reason: error.localizedDescription),
                configJSONDecodes: configJSONDecodes,
                tsvFullParses: tsvFullParses
            )
        }
    }

    private nonisolated func stageDirectoryImport(
        from sourceDir: URL
    ) async throws -> (prepared: PreparedBackupImport, configJSONDecodes: Int, tsvFullParses: Int) {
        if let hook = importStagingHookLock.withLock({ $0 }) {
            hook()
        }
        try Task.checkCancellation()
        let fm = FileManager.default
        // Propagate enumeration errors — previously `try?` silently swallowed a security-scope
        // expiry or permission-denied failure, returning 0 with no user-facing indication.
        let files = try fm.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: nil)

        let visibleFiles = files.filter { !$0.lastPathComponent.hasPrefix(".") }
        let tsvFiles = visibleFiles
            .filter { $0.pathExtension == "tsv" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let jsonFiles = visibleFiles
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        let tsvBaseNames = Set(tsvFiles.map { $0.deletingPathExtension().lastPathComponent })

        var staged: [StagedBackupFund] = []
        var skipped: [SkippedImportFund] = []
        staged.reserveCapacity(tsvFiles.count)
        var configJSONDecodes = 0
        var tsvFullParses = 0

        if !tsvFiles.isEmpty {
            let limit = max(1, min(Self.maxConcurrentDirectoryReads, tsvFiles.count))
            var outcomes: [DirectoryImportItemOutcome?] = Array(repeating: nil, count: tsvFiles.count)

            await withTaskGroup(of: DirectoryImportItemOutcome.self) { group in
                var nextIndex = 0
                for _ in 0..<limit {
                    let index = nextIndex
                    let tsvFile = tsvFiles[index]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        Self.stageDirectoryImportItem(tsvFile: tsvFile, in: sourceDir, index: index)
                    }
                }

                while let outcome = await group.next() {
                    outcomes[outcome.index] = outcome
                    if nextIndex < tsvFiles.count {
                        let indexToLoad = nextIndex
                        let tsvFile = tsvFiles[indexToLoad]
                        nextIndex += 1
                        group.addTask(priority: .userInitiated) {
                            Self.stageDirectoryImportItem(tsvFile: tsvFile, in: sourceDir, index: indexToLoad)
                        }
                    }
                }
            }

            try Task.checkCancellation()
            for outcome in outcomes.compactMap({ $0 }) {
                configJSONDecodes += outcome.configJSONDecodes
                tsvFullParses += outcome.tsvFullParses
                if let fund = outcome.staged {
                    staged.append(fund)
                } else if let skippedItem = outcome.skipped {
                    skipped.append(skippedItem)
                }
            }
        }

        // Report orphan .json files that have no matching .tsv history file.
        for jsonFile in jsonFiles {
            let baseName = jsonFile.deletingPathExtension().lastPathComponent
            guard !tsvBaseNames.contains(baseName) else { continue }
            skipped.append(SkippedImportFund(id: baseName, reason: "Missing history (.tsv) file"))
        }

        let prepared = PreparedBackupImport(
            sourceURL: sourceDir,
            sourceKind: .folder,
            funds: staged,
            skippedItems: skipped
        )
        return (prepared: prepared, configJSONDecodes: configJSONDecodes, tsvFullParses: tsvFullParses)
    }

    private func recordDirectoryStagingStats(configJSONDecodes: Int, tsvFullParses: Int) {
        pairCommitStats.configJSONDecodes += configJSONDecodes
        pairCommitStats.tsvFullParses += tsvFullParses
    }

    private func commitStagedDirectoryImport(
        _ prepared: PreparedBackupImport,
        configJSONDecodes: Int,
        tsvFullParses: Int,
        fence: DirectImportFenceSnapshot
    ) throws -> PortfolioImportResult {
        try Task.checkCancellation()
        try validateDirectImportFence(fence, for: prepared, replacingAll: false)
        recordDirectoryStagingStats(
            configJSONDecodes: configJSONDecodes,
            tsvFullParses: tsvFullParses
        )
        return try importPreparedBackupSyncWithResult(prepared)
    }

    nonisolated func importFromDirectoryWithResult(_ sourceDir: URL) async throws -> PortfolioImportResult {
        try Task.checkCancellation()
        let fence = await captureDirectImportFenceSnapshot()
        try Task.checkCancellation()
        let staged = try await stageDirectoryImport(from: sourceDir)
        try Task.checkCancellation()
        return try await commitStagedDirectoryImport(
            staged.prepared,
            configJSONDecodes: staged.configJSONDecodes,
            tsvFullParses: staged.tsvFullParses,
            fence: fence
        )
    }

    nonisolated func importFromDirectory(_ sourceDir: URL) async throws -> Int {
        try await importFromDirectoryWithResult(sourceDir).importedCount
    }

    // MARK: - Backup JSON Import

    /// Returns a human-readable skip reason when a fund is ineligible for backup export/restore,
    /// or `nil` when the fund is eligible.
    static func backupIneligibilityReason(id: String, platform: String, ticker: String) -> String? {
        if !isSafeFundID(id) || id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Invalid or unsafe fund identifier"
        }
        if isTestPlatform(platform) {
            return "Test or demo platform funds cannot be restored"
        }
        if platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Missing platform name"
        }
        if ticker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Missing ticker symbol"
        }
        return nil
    }

    /// Single source of truth for whether a fund is eligible for backup export and restore.
    /// Keeping both paths symmetric guarantees any exported backup passes restore validation.
    static func isRestorableBackupFund(id: String, platform: String, ticker: String) -> Bool {
        backupIneligibilityReason(id: id, platform: platform, ticker: ticker) == nil
    }

    nonisolated func prepareBackupImport(from jsonURL: URL) async throws -> PreparedBackupImport {
        try Task.checkCancellation()
        let prepared = try prepareBackupImportSync(from: jsonURL)
        try Task.checkCancellation()
        return prepared
    }

    private nonisolated func prepareBackupImportSync(from jsonURL: URL) throws -> PreparedBackupImport {
        let staged = try stageBackupFunds(from: jsonURL, allowEmpty: true)
        return PreparedBackupImport(
            sourceURL: jsonURL,
            sourceKind: .backupJSON,
            funds: staged.funds,
            skippedItems: staged.skipped
        )
    }

    nonisolated func backupJSONFundCount(_ jsonURL: URL) async throws -> Int {
        try Task.checkCancellation()
        let count = try prepareBackupImportSync(from: jsonURL).fundCount
        try Task.checkCancellation()
        return count
    }

    /// Decode a backup file into the type-safe `BackupDocument`, mapping any decoding
    /// failure to the legacy `FundStore` error so the UI surfaces a clear message.
    private static func decodeBackup(_ data: Data) throws -> BackupDocument {
        do {
            return try JSONDecoder().decode(BackupDocument.self, from: data)
        } catch {
            throw NSError(domain: "FundStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid backup format: missing 'funds' array"])
        }
    }

    /// Unicode scalars that can break TSV column or row framing when present in a date field.
    /// Checked at the scalar level because Swift `Character` combines `"\r\n"` into a single
    /// grapheme cluster that does not match `"\r"` or `"\n"`.
    private static let invalidTSVDateScalars: CharacterSet = {
        var set = CharacterSet.newlines
        set.insert(charactersIn: "\t\r\n")
        return set
    }()

    /// Validate typed entries before serializing TSV so malformed dates, control scalars
    /// (including CRLF), or non-finite values fail fast without reparsing serialized TSV.
    /// Formula rows serialize with 8-decimal rounding in `serializeRow`, so check the
    /// matching precision here.
    private static func hasReadableEntries(_ entries: [FundEntry]) -> Bool {
        for entry in entries {
            let trimmedDate = entry.date.trimmingCharacters(in: .whitespacesAndNewlines)
            let roundedValue = entry.formulas == nil
                ? roundCurrency(entry.value)
                : roundTo(entry.value, decimals: 8)
            guard !trimmedDate.isEmpty,
                  !entry.date.unicodeScalars.contains(where: { invalidTSVDateScalars.contains($0) }),
                  entry.value.isFinite,
                  roundedValue.isFinite else {
                return false
            }
        }
        return true
    }

    /// Decode and semantically validate the complete import set off-actor before writing a
    /// single live file. A syntactically valid backup containing only demo/unsafe
    /// funds is not a usable restore and must never trigger a destructive replace.
    /// Records every skipped/duplicate fund with its reason while keeping malformed
    /// transaction histories fail-closed.
    private nonisolated func stageBackupFunds(
        from jsonURL: URL,
        allowEmpty: Bool = false
    ) throws -> (funds: [StagedBackupFund], skipped: [SkippedImportFund]) {
        if let hook = importStagingHookLock.withLock({ $0 }) {
            hook()
        }
        let backup = try Self.decodeBackup(Data(contentsOf: jsonURL))
        var staged: [StagedBackupFund] = []
        var skipped: [SkippedImportFund] = []
        staged.reserveCapacity(backup.funds.count)
        var seen = Set<String>()
        for fund in backup.funds {
            let displayID = fund.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(blank id)" : fund.id
            if let reason = Self.backupIneligibilityReason(id: fund.id, platform: fund.platform, ticker: fund.ticker) {
                Self.logger.warning("skipping backup fund '\(displayID, privacy: .private)': \(reason, privacy: .public)")
                skipped.append(SkippedImportFund(id: displayID, reason: reason))
                continue
            }
            guard seen.insert(fund.id).inserted else {
                Self.logger.warning("skipping duplicate backup fund '\(fund.id, privacy: .private)'")
                skipped.append(SkippedImportFund(id: fund.id, reason: "Duplicate fund identifier in backup"))
                continue
            }
            guard Self.hasReadableEntries(fund.entries) else {
                throw NSError(domain: "FundStore", code: 8, userInfo: [
                    NSLocalizedDescriptionKey: "Backup contains an unreadable transaction history for \(fund.id)."
                ])
            }
            let config = Self.configByStampingDiskIdentity(
                fund.config,
                id: fund.id,
                platform: fund.platform,
                ticker: fund.ticker
            )
            let configData = try JSONEncoder.pretty.encode(config)
            let tsvData = Data(buildTSV(fund.entries).utf8)
            // Hydrate the exact serialized representation: TSV rounds monetary values
            // and normalizes entries, so raw backup entries can differ from disk.
            guard let persistedEntries = readableTSV(String(decoding: tsvData, as: UTF8.self)) else {
                throw Self.incompletePortfolio
            }
            var memoryConfig = try JSONDecoder().decode(FundConfig.self, from: configData)
            memoryConfig.platform = nil
            memoryConfig.ticker = nil
            let fundData = FundData(
                platform: fund.platform,
                ticker: fund.ticker,
                config: memoryConfig,
                entries: persistedEntries
            )
            staged.append(StagedBackupFund(id: fund.id, configData: configData, tsvData: tsvData, fundData: fundData))
        }
        guard allowEmpty || !staged.isEmpty else {
            throw NSError(domain: "FundStore", code: 8, userInfo: [NSLocalizedDescriptionKey: "Backup contains no usable funds"])
        }
        return (funds: staged, skipped: skipped)
    }

    func importPreparedBackup(_ prepared: PreparedBackupImport) async throws -> Int {
        try importPreparedBackupSyncWithResult(prepared).importedCount
    }

    func importPreparedBackupWithResult(_ prepared: PreparedBackupImport) async throws -> PortfolioImportResult {
        try importPreparedBackupSyncWithResult(prepared)
    }

    private func importPreparedBackupSyncWithResult(_ prepared: PreparedBackupImport) throws -> PortfolioImportResult {
        resolveStorageLocation()
        try fileManager.createDirectory(at: fundsDirectory, withIntermediateDirectories: true)
        guard !prepared.funds.isEmpty else {
            if prepared.sourceKind == .folder {
                throw NSError(domain: "FundStore", code: 7, userInfo: [NSLocalizedDescriptionKey: "No usable fund pairs found in import directory"])
            }
            throw NSError(domain: "FundStore", code: 8, userInfo: [NSLocalizedDescriptionKey: "Backup contains no usable funds"])
        }
        var imported = 0
        var committedIDs: [String] = []
        var committedFundData: [FundData] = []
        var writeFailures: [SkippedImportFund] = []
        committedIDs.reserveCapacity(prepared.funds.count)
        committedFundData.reserveCapacity(prepared.funds.count)
        withStorageMutation {
            for fund in prepared.funds {
                do {
                    try replaceValidatedFundPair(id: fund.id, configData: fund.configData, tsvData: fund.tsvData)
                    imported += 1
                    committedIDs.append(fund.id)
                    if let fundData = fund.fundData {
                        committedFundData.append(fundData)
                    }
                } catch {
                    Self.logger.warning("skipping imported fund '\(fund.id, privacy: .private)': \(error.localizedDescription, privacy: .public)")
                    writeFailures.append(SkippedImportFund(id: fund.id, reason: error.localizedDescription))
                }
            }
        }
        guard imported > 0 else {
            let message = prepared.sourceKind == .folder
                ? "No usable fund pairs found in import directory"
                : "No funds could be imported"
            throw NSError(domain: "FundStore", code: 7, userInfo: [NSLocalizedDescriptionKey: message])
        }
        // Report partial success with explicit skipped/failed items so the UI warns clearly.
        return PortfolioImportResult(
            importedCount: imported,
            skippedFunds: prepared.skippedItems + writeFailures,
            committedFundIDs: committedIDs,
            committedFunds: committedFundData.count == committedIDs.count ? committedFundData : nil
        )
    }

    private func commitDirectBackupImport(
        _ prepared: PreparedBackupImport,
        fence: DirectImportFenceSnapshot
    ) throws -> PortfolioImportResult {
        try Task.checkCancellation()
        try validateDirectImportFence(fence, for: prepared, replacingAll: false)
        return try importPreparedBackupSyncWithResult(prepared)
    }

    nonisolated func importFromBackupJSON(_ jsonURL: URL) async throws -> Int {
        try await importFromBackupJSONWithResult(jsonURL).importedCount
    }

    nonisolated func importFromBackupJSONWithResult(_ jsonURL: URL) async throws -> PortfolioImportResult {
        try Task.checkCancellation()
        let fence = await captureDirectImportFenceSnapshot()
        try Task.checkCancellation()
        let prepared = try prepareBackupImportSync(from: jsonURL)
        try Task.checkCancellation()
        return try await commitDirectBackupImport(prepared, fence: fence)
    }

    private struct ReplaceAllRootPlan: Sendable, Equatable {
        let live: URL
        let staging: URL
        let rollback: URL
    }

    private struct ReplaceAllSyncPlan: Sendable, Equatable {
        let localFunds: URL
        let localStagingDirectory: URL
        let synced: URL
        let stagingSynced: URL
        let rollbackSynced: URL
        let accountMarker: Data
    }

    private struct ReplaceAllStagingPlan: Sendable {
        let fundsDirectory: URL
        let isICloud: Bool
        let deletionDirectories: [URL]
        let replacements: [ReplaceAllRootPlan]
        let syncPlan: ReplaceAllSyncPlan?
    }

    private enum ReplaceAllCommitOutcome: Sendable {
        case committed(rollbackDirectories: [URL], result: PortfolioImportResult, generation: UInt64)
        case rootChanged
    }

    /// Replace both the active and fallback roots. Keep every original directory
    /// until all replacements commit, so neither fallback nor a later migration can
    /// resurrect removed funds. Roll back every changed root on any commit failure.
    nonisolated func replaceAllFunds(from prepared: PreparedBackupImport) async throws -> Int {
        try await replaceAllFundsWithResult(from: prepared).importedCount
    }

    nonisolated func replaceAllFundsWithResult(from prepared: PreparedBackupImport) async throws -> PortfolioImportResult {
        try Task.checkCancellation()
        let fence = await captureDirectImportFenceSnapshot()
        return try await replaceAllFundsOffActor(from: prepared, directImportFence: fence)
    }

    /// Phase 1 (on-actor): resolve storage roots, validate fund IDs and mandatory import
    /// fence, and capture a root-fenced plan for off-actor staging.
    private func prepareReplaceAllStagingPlan(
        for prepared: PreparedBackupImport,
        directImportFence: DirectImportFenceSnapshot
    ) throws -> ReplaceAllStagingPlan {
        try Task.checkCancellation()
        resolveStorageLocation()
        try validateDirectImportFence(directImportFence, for: prepared, replacingAll: true)
        let staged = prepared.funds
        guard !staged.isEmpty else {
            if prepared.sourceKind == .folder {
                throw NSError(domain: "FundStore", code: 7, userInfo: [NSLocalizedDescriptionKey: "No usable fund pairs found in import directory"])
            }
            throw NSError(domain: "FundStore", code: 8, userInfo: [NSLocalizedDescriptionKey: "Backup contains no usable funds"])
        }
        for fund in staged {
            try requireSafeFundID(fund.id)
        }
        let transactionID = UUID().uuidString
        let roots = deletionDirectories()
        let replacements = roots.map { live in
            let parent = live.deletingLastPathComponent()
            return ReplaceAllRootPlan(
                live: live,
                staging: parent.appending(path: ".fund-import-\(transactionID)", directoryHint: .isDirectory),
                rollback: parent.appending(path: ".fund-rollback-\(transactionID)", directoryHint: .isDirectory)
            )
        }
        let syncPlan: ReplaceAllSyncPlan?
        if isICloud,
           let localFunds = localFundsDirectory(),
           let synced = syncedCopyDirectory(),
           let localReplacement = replacements.first(where: { $0.live == localFunds }) {
            let syncParent = synced.deletingLastPathComponent()
            syncPlan = ReplaceAllSyncPlan(
                localFunds: localFunds,
                localStagingDirectory: localReplacement.staging,
                synced: synced,
                stagingSynced: syncParent.appending(path: ".synced-funds-import-\(transactionID)", directoryHint: .isDirectory),
                rollbackSynced: syncParent.appending(path: ".synced-funds-rollback-\(transactionID)", directoryHint: .isDirectory),
                accountMarker: accountMarker
            )
        } else {
            syncPlan = nil
        }
        return ReplaceAllStagingPlan(
            fundsDirectory: fundsDirectory,
            isICloud: isICloud,
            deletionDirectories: roots,
            replacements: replacements,
            syncPlan: syncPlan
        )
    }

    /// Phase 2 (off-actor): write all fund `.json` and `.tsv` files plus complete protection
    /// attributes into a private staging directory using bounded parallelism.
    private nonisolated static func writeStagedFundsOffActor(
        _ staged: [StagedBackupFund],
        to directory: URL
    ) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard !staged.isEmpty else { return }
        let limit = max(1, min(maxConcurrentDirectoryReads, staged.count))
        try await withThrowingTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            for _ in 0..<limit {
                let fund = staged[nextIndex]
                nextIndex += 1
                group.addTask(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let configURL = directory.appending(path: "\(fund.id).json", directoryHint: .notDirectory)
                    let tsvURL = directory.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory)
                    try fund.configData.write(to: configURL)
                    try fund.tsvData.write(to: tsvURL)
                    applyCompleteProtection(to: configURL)
                    applyCompleteProtection(to: tsvURL)
                }
            }

            while try await group.next() != nil {
                if nextIndex < staged.count {
                    let fund = staged[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        try Task.checkCancellation()
                        let configURL = directory.appending(path: "\(fund.id).json", directoryHint: .notDirectory)
                        let tsvURL = directory.appending(path: "\(fund.id).tsv", directoryHint: .notDirectory)
                        try fund.configData.write(to: configURL)
                        try fund.tsvData.write(to: tsvURL)
                        applyCompleteProtection(to: configURL)
                        applyCompleteProtection(to: tsvURL)
                    }
                }
            }
        }
    }

    private nonisolated static func removeStagingDirectoriesOffActor(_ directories: [URL]) {
        let fm = FileManager.default
        for directory in directories {
            try? fm.removeItem(at: directory)
        }
    }

    private nonisolated static func removeRollbackDirectoriesOffActor(_ directories: [URL]) {
        let fm = FileManager.default
        for rollback in directories {
            do {
                try fm.removeItem(at: rollback)
            } catch {
                logger.warning("committed fund rollback cleanup failed at \(rollback.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Phase 3 (on-actor): validate the storage root/fence, atomically swap live directories
    /// under `withStorageMutation`, record the portfolio-wide mutation, and finalize `.synced-funds`.
    private func commitStagedReplaceAll(
        _ prepared: PreparedBackupImport,
        plan: ReplaceAllStagingPlan,
        stagedSyncReady: Bool,
        directImportFence: DirectImportFenceSnapshot
    ) throws -> ReplaceAllCommitOutcome {
        try Task.checkCancellation()
        resolveStorageLocation()
        try validateDirectImportFence(directImportFence, for: prepared, replacingAll: true)
        guard fundsDirectory == plan.fundsDirectory,
              isICloud == plan.isICloud,
              deletionDirectories() == plan.deletionDirectories else {
            return .rootChanged
        }
        if let syncPlan = plan.syncPlan {
            guard localFundsDirectory() == syncPlan.localFunds,
                  syncedCopyDirectory() == syncPlan.synced,
                  accountMarker == syncPlan.accountMarker else {
                return .rootChanged
            }
        }

        let staged = prepared.funds
        var movedOriginals = Set<URL>()
        var installed = Set<URL>()
        try withStorageMutation {
            try Task.checkCancellation()
            do {
                for replacement in plan.replacements {
                    if fileManager.fileExists(atPath: replacement.live.path(percentEncoded: false)) {
                        try fileManager.moveItem(at: replacement.live, to: replacement.rollback)
                        movedOriginals.insert(replacement.live)
                    }
                    try fileManager.moveItem(at: replacement.staging, to: replacement.live)
                    installed.insert(replacement.live)
                }
            } catch let commitError {
                var restorationErrors: [String] = []
                // Continue restoring other roots even if one restoration fails. Never
                // delete a rollback directory in this path: it may be the only copy.
                for replacement in plan.replacements.reversed() {
                    do {
                        if installed.contains(replacement.live) {
                            try fileManager.removeItem(at: replacement.live)
                        }
                        if movedOriginals.contains(replacement.live) {
                            try fileManager.moveItem(at: replacement.rollback, to: replacement.live)
                        }
                    } catch {
                        restorationErrors.append("\(replacement.rollback.path(percentEncoded: false)): \(error.localizedDescription)")
                    }
                }
                if !restorationErrors.isEmpty {
                    throw NSError(domain: "FundStore", code: 9, userInfo: [NSLocalizedDescriptionKey:
                        "Fund replacement failed (\(commitError.localizedDescription)). Recovery data remains at \(restorationErrors.joined(separator: "; "))"
                    ])
                }
                throw commitError
            }
        }

        recordPortfolioWideMutation()
        var rollbackDirectories = plan.replacements
            .filter { movedOriginals.contains($0.live) }
            .map(\.rollback)
        if let syncPlan = plan.syncPlan,
           let rollbackSynced = finalizeStagedSyncedCopies(syncPlan: syncPlan, stagedSyncReady: stagedSyncReady) {
            rollbackDirectories.append(rollbackSynced)
        }
        let committedIDs = staged.map(\.id)
        let hydrated = staged.compactMap(\.fundData)
        let result = PortfolioImportResult(
            importedCount: staged.count,
            skippedFunds: prepared.skippedItems,
            committedFundIDs: committedIDs,
            committedFunds: hydrated.count == staged.count ? hydrated : nil
        )
        return .committed(rollbackDirectories: rollbackDirectories, result: result, generation: portfolioMutationGeneration)
    }

    private nonisolated func replaceAllFundsOffActor(
        from prepared: PreparedBackupImport,
        directImportFence: DirectImportFenceSnapshot
    ) async throws -> PortfolioImportResult {
        try Task.checkCancellation()
        let plan = try await prepareReplaceAllStagingPlan(
            for: prepared,
            directImportFence: directImportFence
        )
        var stagingDirectories = plan.replacements.map(\.staging)
        if let syncPlan = plan.syncPlan {
            stagingDirectories.append(syncPlan.stagingSynced)
        }

        let outcome: ReplaceAllCommitOutcome
        do {
            // Phase 2: write private staging directories and optional `.synced-funds` off-actor.
            for replacement in plan.replacements {
                try await Self.writeStagedFundsOffActor(prepared.funds, to: replacement.staging)
            }
            let stagedSyncReady: Bool
            if let syncPlan = plan.syncPlan {
                stagedSyncReady = await Self.stageSyncedCopiesOffActor(prepared.funds, syncPlan: syncPlan)
            } else {
                stagedSyncReady = false
            }
            if let hook = replaceAllStagingHookLock.withLock({ $0 }) {
                await hook()
            }
            try Task.checkCancellation()

            // Phase 3: brief actor commit with fence validation and atomic directory swaps.
            outcome = try await commitStagedReplaceAll(
                prepared,
                plan: plan,
                stagedSyncReady: stagedSyncReady,
                directImportFence: directImportFence
            )
        } catch {
            Self.removeStagingDirectoriesOffActor(stagingDirectories)
            throw error
        }

        Self.removeStagingDirectoriesOffActor(stagingDirectories)
        switch outcome {
        case .committed(let rollbackDirectories, let result, let generation):
            // Phase 4: delete obsolete rollback directories off the FundStore actor.
            if !rollbackDirectories.isEmpty {
                await Task.detached(priority: .utility) {
                    Self.removeRollbackDirectoriesOffActor(rollbackDirectories)
                }.value
            }
            if let hook = replaceAllReceiptHookLock.withLock({ $0 }) {
                await hook()
            }
            // Cleanup is deliberately off-actor. A subsequent disk mutation may have
            // committed during that await, so only expose a hydratable result while
            // the committed portfolio is still current; the successful import receipt
            // itself remains valid even after newer writes.
            let current = await captureDirectImportFenceSnapshot()
            guard current.portfolioGeneration == generation,
                  current.storageDirectory == plan.fundsDirectory else {
                return PortfolioImportResult(
                    importedCount: result.importedCount,
                    skippedFunds: result.skippedFunds,
                    committedFundIDs: result.committedFundIDs
                )
            }
            return result
        case .rootChanged:
            throw Self.directImportConflictError(replacingAll: true)
        }
    }

    nonisolated func replaceAllFundsFromBackupJSON(_ jsonURL: URL) async throws -> Int {
        try await replaceAllFundsFromBackupJSONWithResult(jsonURL).importedCount
    }

    nonisolated func replaceAllFundsFromBackupJSONWithResult(_ jsonURL: URL) async throws -> PortfolioImportResult {
        try Task.checkCancellation()
        let fence = await captureDirectImportFenceSnapshot()
        try Task.checkCancellation()
        let prepared = try prepareBackupImportSync(from: jsonURL)
        try Task.checkCancellation()
        return try await replaceAllFundsOffActor(from: prepared, directImportFence: fence)
    }

    private static var incompletePortfolio: NSError {
        NSError(domain: "FundStore", code: 7, userInfo: [
            NSLocalizedDescriptionKey: "Some fund files are missing or unreadable. Finish syncing or restore the files and try again."
        ])
    }

    private nonisolated static let maxBackupExportScanAttempts = 4

    private func readFundDirectoryForBackupSynchronously() throws -> FundDirectorySnapshot {
        let directory = try readFundDirectorySynchronously()
        guard directory.pending.isEmpty, directory.unavailableIDs.isEmpty else {
            throw Self.incompletePortfolio
        }
        return directory
    }

    private func readFundsWithFingerprintsForBackupSynchronously() throws -> [BackedUpFundRecord] {
        resolveStorageLocation()
        let dir = fundsDirectory
        for _ in 0..<Self.maxBackupExportScanAttempts {
            let files = try fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            let decoder = JSONDecoder()
            var loadedConfigs: [(fund: FundData, configFingerprint: FileContentFingerprint)] = []
            var ids = Set<String>()
            var changedDuringRead = false

            for file in files {
                guard let url = Self.fundFileURL(for: file) else { continue }
                ids.insert(url.deletingPathExtension().lastPathComponent)
                guard file.pathExtension == "json" else { continue }
                switch readFundConfigWithFingerprint(jsonURL: file, decoder: decoder) {
                case .loaded(let fund, let fingerprint):
                    loadedConfigs.append((fund, fingerprint))
                case .changedDuringRead:
                    changedDuringRead = true
                case .unavailable:
                    break
                }
            }
            if changedDuringRead {
                continue
            }

            let unavailableIDs = ids.subtracting(loadedConfigs.map { $0.fund.id })
            guard unavailableIDs.isEmpty else {
                throw Self.incompletePortfolio
            }

            var records: [BackedUpFundRecord] = []
            records.reserveCapacity(loadedConfigs.count)
            for (configFund, configFingerprint) in loadedConfigs {
                switch readFundEntriesWithFingerprint(id: configFund.id, in: dir) {
                case .loaded(let entries, let tsvFingerprint):
                    var fund = configFund
                    fund.entries = entries
                    records.append(BackedUpFundRecord(
                        fund: fund,
                        configFingerprint: configFingerprint,
                        tsvFingerprint: tsvFingerprint
                    ))
                case .changedDuringRead:
                    changedDuringRead = true
                case .unavailable:
                    throw Self.incompletePortfolio
                }
                if changedDuringRead {
                    break
                }
            }
            if changedDuringRead {
                continue
            }
            return records
        }
        throw Self.incompletePortfolio
    }

    private nonisolated func scanConsistentDirectoryForBackupClearAttempt() async throws -> (records: [BackedUpFundRecord], fence: ScanFence)? {
        try Task.checkCancellation()
        let fence = await captureStableScanFence()
        try Task.checkCancellation()

        let dir = fence.fundsDirectory
        let configFingerprints = OSAllocatedUnfairLock<[String: FileContentFingerprint]>(initialState: [:])
        let sawConcurrentConfigChange = OSAllocatedUnfairLock<Bool>(initialState: false)
        let listing: FundConfigListing
        do {
            listing = try await readAllFundConfigsAsync(in: dir) { jsonURL, decoder in
                switch self.readFundConfigWithFingerprint(jsonURL: jsonURL, decoder: decoder) {
                case .loaded(let fund, let fingerprint):
                    configFingerprints.withLock { $0[fund.id] = fingerprint }
                    return fund
                case .changedDuringRead:
                    sawConcurrentConfigChange.withLock { $0 = true }
                    return nil
                case .unavailable:
                    return nil
                }
            }
        } catch {
            try Task.checkCancellation()
            if !isScanFenceValid(fence) {
                return nil
            }
            throw error
        }
        if sawConcurrentConfigChange.withLock({ $0 }) {
            return nil
        }

        if let scanHook = backupExportScanHookLock.withLock({ $0 }) {
            await scanHook()
        }
        try Task.checkCancellation()

        let tsvFingerprints = OSAllocatedUnfairLock<[String: FileContentFingerprint]>(initialState: [:])
        let sawConcurrentTSVChange = OSAllocatedUnfairLock<Bool>(initialState: false)
        let snapshot = await Self.scanDirectory(
            listing,
            maxConcurrency: Self.maxConcurrentDirectoryReads,
            readEntries: { id in
                switch self.readFundEntriesWithFingerprint(id: id, in: dir) {
                case .loaded(let entries, let fingerprint):
                    tsvFingerprints.withLock { $0[id] = fingerprint }
                    return entries
                case .changedDuringRead:
                    sawConcurrentTSVChange.withLock { $0 = true }
                    return nil
                case .unavailable:
                    return nil
                }
            }
        )
        try Task.checkCancellation()

        if sawConcurrentTSVChange.withLock({ $0 }) {
            return nil
        }

        guard isScanFenceValid(fence) else {
            return nil
        }

        guard snapshot.pending.isEmpty, snapshot.unavailableIDs.isEmpty else {
            throw Self.incompletePortfolio
        }

        let capturedConfigFingerprints = configFingerprints.withLock { $0 }
        let capturedTSVFingerprints = tsvFingerprints.withLock { $0 }
        var records: [BackedUpFundRecord] = []
        records.reserveCapacity(snapshot.funds.count)
        for fund in snapshot.funds {
            guard let configFP = capturedConfigFingerprints[fund.id],
                  let tsvFP = capturedTSVFingerprints[fund.id] else {
                return nil
            }
            records.append(BackedUpFundRecord(
                fund: fund,
                configFingerprint: configFP,
                tsvFingerprint: tsvFP
            ))
        }
        return (records, fence)
    }

    private nonisolated func scanConsistentDirectoryForBackupAttempt() async throws -> (snapshot: FundDirectorySnapshot, fence: ScanFence)? {
        try Task.checkCancellation()
        // Acquire the initial snapshot fence through the actor so a scan never starts
        // partway through a synchronous multi-file actor transaction (such as
        // backupAndClearFunds or deleteTestFunds) and always pins a freshly resolved root.
        let fence = await captureStableScanFence()
        try Task.checkCancellation()

        let dir = fence.fundsDirectory
        let listing: FundConfigListing
        do {
            listing = try await readAllFundConfigsAsync(in: dir)
        } catch {
            try Task.checkCancellation()
            if !isScanFenceValid(fence) {
                return nil
            }
            throw error
        }

        if let scanHook = backupExportScanHookLock.withLock({ $0 }) {
            await scanHook()
        }
        try Task.checkCancellation()

        let snapshot = await Self.scanDirectory(
            listing,
            maxConcurrency: Self.maxConcurrentDirectoryReads,
            readEntries: { self.readFundEntries(id: $0, in: dir) }
        )
        try Task.checkCancellation()

        guard isScanFenceValid(fence) else {
            // A fund write, rename, delete, import, or iCloud root switch occurred
            // while this off-actor scan was in flight. Retry against the new root
            // and generation rather than exporting or clearing a mixed/torn snapshot.
            return nil
        }

        guard snapshot.pending.isEmpty, snapshot.unavailableIDs.isEmpty else {
            throw Self.incompletePortfolio
        }
        return (snapshot, fence)
    }

    private nonisolated func readConsistentDirectoryForBackup() async throws -> FundDirectorySnapshot {
        for _ in 0..<Self.maxBackupExportScanAttempts {
            if let result = try await scanConsistentDirectoryForBackupAttempt() {
                return result.snapshot
            }
        }

        // Sustained concurrent writes exhausted off-actor retries; fall back to an
        // actor-serialized snapshot so backup export always makes forward progress.
        try Task.checkCancellation()
        return try await readFundDirectoryForBackupSynchronously()
    }

    nonisolated func exportToBackupJSON() async throws -> URL {
        try Task.checkCancellation()

        let directory = try await readConsistentDirectoryForBackup()
        try Task.checkCancellation()

        let exportableFunds = directory.funds.filter {
            Self.isRestorableBackupFund(id: $0.id, platform: $0.platform, ticker: $0.ticker)
        }
        guard !exportableFunds.isEmpty else {
            throw NSError(domain: "FundStore", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "No real funds to export. Add or import at least one non-test fund before exporting a backup."
            ])
        }
        let writeHook = backupExportWriteHookLock.withLock { $0 }
        let writeTask = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            writeHook?()
            try Task.checkCancellation()
            let fm = FileManager.default
            let exportDir = fm.temporaryDirectory.appending(path: "escapemint-export", directoryHint: .isDirectory)
            // Avoid deleting the file an active share sheet is still using.
            let cutoff = Date().addingTimeInterval(-86400)
            if let files = try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for file in files where file.lastPathComponent.hasPrefix("escapemint-backup-") && file.pathExtension == "json" {
                    if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < cutoff {
                        try? fm.removeItem(at: file)
                    }
                }
            }
            try Task.checkCancellation()
            return try Self.writeBackupDocument(exportableFunds, in: exportDir, fileManager: fm)
        }
        return try await withTaskCancellationHandler {
            try await writeTask.value
        } onCancel: {
            writeTask.cancel()
        }
    }

    private func saveBackup(_ funds: [FundData], in directory: URL) throws -> URL {
        try Self.writeBackupDocument(funds, in: directory, fileManager: fileManager)
    }

    private nonisolated static func writeBackupDocument(
        _ funds: [FundData],
        in directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let backupFunds: [BackupFund] = funds.map { fund in
            // Stamp the `__`-prefixed identity keys onto the config so the exported
            // file mirrors the on-disk per-fund JSON the web app reads.
            let configWithMeta = Self.configByStampingDiskIdentity(
                fund.config,
                id: fund.id,
                platform: fund.platform,
                ticker: fund.ticker
            )
            return BackupFund(
                id: fund.id,
                platform: fund.platform,
                ticker: fund.ticker,
                config: configWithMeta,
                entries: fund.entries
            )
        }

        let backup = BackupDocument(
            funds: backupFunds,
            backupDate: ISO8601DateFormatter().string(from: Date())
        )

        let data = try JSONEncoder.pretty.encode(backup)

        let stamp = Self.makeBackupTimestamp()
        let filename = "escapemint-backup-\(stamp)-\(UUID().uuidString.prefix(8)).json"
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: filename, directoryHint: .notDirectory)
        try data.write(to: url, options: .atomic)
        Self.applyCompleteProtection(to: url, fileManager: fileManager)
        return url
    }

    /// Create a timestamped backup of a single fund before a destructive operation.
    /// Returns the backup directory URL for the toast message.
    func backupFund(id: String) throws -> URL {
        resolveStorageLocation()
        try requireSafeFundID(id)
        let fm = fileManager
        let backupDir = backupsDirectory
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let timestamp = Self.backupDateFormatter.string(from: Date())
        let fundBackupDir = backupDir.appending(path: "\(id)_\(timestamp)_\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        let tsvSrc = fundsDirectory.appending(path: "\(id).tsv", directoryHint: .notDirectory)
        let jsonSrc = fundsDirectory.appending(path: "\(id).json", directoryHint: .notDirectory)

        try fm.createDirectory(at: fundBackupDir, withIntermediateDirectories: false)
        do {
            try fm.copyItem(at: tsvSrc, to: fundBackupDir.appending(path: "\(id).tsv", directoryHint: .notDirectory))
            try fm.copyItem(at: jsonSrc, to: fundBackupDir.appending(path: "\(id).json", directoryHint: .notDirectory))
        } catch {
            try? fm.removeItem(at: fundBackupDir)
            throw error
        }
        return fundBackupDir
    }

    struct DataStats: Sendable {
        let fundCount: Int
        let totalBytes: Int
        var formattedSize: String {
            if totalBytes < 1024 { return "\(totalBytes) B" }
            if totalBytes < 1024 * 1024 { return String(format: "%.1f KB", Double(totalBytes) / 1024) }
            return String(format: "%.1f MB", Double(totalBytes) / 1024 / 1024)
        }
    }

    /// On-disk fund identifiers for import preflight overwrite counts.
    /// Runs off the actor executor after storage resolution so concurrent actor writes do not block.
    /// Returns an empty set only when `fundsDirectory` does not exist yet; propagates other I/O errors
    /// so callers do not present an authoritative "0 existing funds will be overwritten" on failure.
    nonisolated func existingFundIDs() async throws -> Set<String> {
        await resolveStorageLocation()
        let dir = fundsDirectory
        return try await Task.detached(priority: .utility) {
            let files: [URL]
            do {
                files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return Set<String>()
            } catch let error as POSIXError where error.code == .ENOENT {
                return Set<String>()
            }
            return Set(files.compactMap { file -> String? in
                guard !file.lastPathComponent.hasPrefix(".") else { return nil }
                let ext = file.pathExtension
                guard ext == "tsv" || ext == "json" else { return nil }
                let id = file.deletingPathExtension().lastPathComponent
                return Self.isSafeFundID(id) ? id : nil
            })
        }.value
    }

    /// On-disk fund count and total byte size.
    /// Runs off the actor executor after storage resolution so concurrent actor writes do not block.
    /// Re-scans if storage switches directories mid-scan (e.g. deferred iCloud recovery).
    nonisolated func dataStats() async -> DataStats {
        await resolveStorageLocation()
        while true {
            let dir = fundsDirectory
            let stats = await Task.detached(priority: .utility) {
                guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
                    return DataStats(fundCount: 0, totalBytes: 0)
                }
                let tsvCount = files.filter { $0.pathExtension == "tsv" }.count
                let totalBytes = files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)
                return DataStats(fundCount: tsvCount, totalBytes: totalBytes)
            }.value
            if let hook = statsScanSuspendHookLock.withLock({ $0 }) {
                await hook()
            }
            if fundsDirectory == dir || Task.isCancelled {
                return stats
            }
        }
    }
}

// MARK: - TSV Parsing

private let tsvLogger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "TSVParsing")

private let entryHeaders = ["date", "value", "cash", "action", "amount", "shares", "price", "dividend", "expense", "cash_interest", "fund_size", "margin_available", "margin_borrowed", "margin_expense", "notes", "contracts", "entry_price", "liquidation_price", "unrealized_pnl", "margin_locked", "fee", "margin"]

// Keep the existing 22 columns byte-compatible until a fund first records a formula.
private let standardHeader = entryHeaders.joined(separator: "\t")
private let formulaHeader = standardHeader + "\tformulas"

/// A valid empty history has a header. Never treat an empty download, a
/// damaged header, or a skipped data row as permission to rewrite the history.
func readableTSV(_ content: String) -> [FundEntry]? {
    parseHistory(content, requireComplete: true)
}

private enum TSVColumn {
    case date
    case value
    case cash
    case action
    case amount
    case shares
    case price
    case dividend
    case expense
    case cashInterest
    case fundSize
    case marginAvailable
    case marginBorrowed
    case marginExpense
    case notes
    case contracts
    case entryPrice
    case liquidationPrice
    case unrealizedPnl
    case marginLocked
    case fee
    case margin
    case formulas
    case unknown

    init(header: Substring) {
        switch header {
        case "date": self = .date
        case "value": self = .value
        case "cash": self = .cash
        case "action": self = .action
        case "amount": self = .amount
        case "shares": self = .shares
        case "price": self = .price
        case "dividend": self = .dividend
        case "expense": self = .expense
        case "cash_interest": self = .cashInterest
        case "fund_size": self = .fundSize
        case "margin_available": self = .marginAvailable
        case "margin_borrowed": self = .marginBorrowed
        case "margin_expense": self = .marginExpense
        case "notes": self = .notes
        case "contracts": self = .contracts
        case "entry_price": self = .entryPrice
        case "liquidation_price": self = .liquidationPrice
        case "unrealized_pnl": self = .unrealizedPnl
        case "margin_locked": self = .marginLocked
        case "fee": self = .fee
        case "margin": self = .margin
        case "formulas": self = .formulas
        default: self = .unknown
        }
    }
}

private struct TSVHeaderLayout {
    let columns: [TSVColumn]
    let valueIndex: Int?
    let formulasIndex: Int?
    let hasDate: Bool

    init(headerLine: Substring) {
        self.init(rawHeaders: headerLine.split(separator: "\t", omittingEmptySubsequences: false))
    }

    init(headers: [String]) {
        self.init(rawHeaders: headers.map { $0[...] })
    }

    private init(rawHeaders: [Substring]) {
        var columns: [TSVColumn] = []
        columns.reserveCapacity(rawHeaders.count)
        var valueIndex: Int?
        var formulasIndex: Int?
        var hasDate = false

        for (index, raw) in rawHeaders.enumerated() {
            let column = TSVColumn(header: raw)
            columns.append(column)
            switch column {
            case .date:
                hasDate = true
            case .value:
                if valueIndex == nil { valueIndex = index }
            case .formulas:
                if formulasIndex == nil { formulasIndex = index }
            default:
                break
            }
        }

        self.columns = columns
        self.valueIndex = valueIndex
        self.formulasIndex = formulasIndex
        self.hasDate = hasDate
    }
}

private let decimalPowersOfTen: [Double] = [
    1.0,
    10.0,
    100.0,
    1_000.0,
    10_000.0,
    100_000.0,
    1_000_000.0,
    10_000_000.0,
    100_000_000.0,
]

private let maxFastCurrencyMagnitude: Double = 9e13

private func parseHistory(_ content: String, requireComplete: Bool) -> [FundEntry]? {
    let lines = content.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
    guard let first = lines.first else { return nil }
    let layout = TSVHeaderLayout(headerLine: first)
    if requireComplete && (!layout.hasDate || layout.valueIndex == nil) { return nil }

    var entries: [FundEntry] = []
    entries.reserveCapacity(lines.count - 1)
    var jsonDecoder: JSONDecoder?
    for (index, line) in lines.dropFirst().enumerated() {
        if let entry = parseEntryRow(
            line,
            layout: layout,
            rowIndex: index + 1,
            requireComplete: requireComplete,
            jsonDecoder: &jsonDecoder
        ) {
            entries.append(entry)
        } else if requireComplete {
            return nil
        }
    }
    return sortedChronologically(entries)
}

/// Parse a TSV row, returning `nil` (and logging a warning with the 1-based data-row
/// index) when the `date` column is empty or missing so `readableTSV` rejects it.
/// `parseEntry` itself stays non-optional for callers that parse a single
/// known-good row.
///
/// With `requireComplete`, a row whose `value` is missing or not a number is rejected
/// too. A blank `value` is fine in a full-width row with later columns filled in: web-app
/// imports write trades, deposits and interest that way, and it has always meant 0.
/// Rejecting those rows hid the whole fund. Exports pad every row to the header's width,
/// so a blank `value` in a shorter row means the row was cut short.
func parseEntryRow(_ line: String, headers: [String], rowIndex: Int, requireComplete: Bool = false) -> FundEntry? {
    let layout = TSVHeaderLayout(headers: headers)
    var jsonDecoder: JSONDecoder?
    return parseEntryRow(
        line[...],
        layout: layout,
        rowIndex: rowIndex,
        requireComplete: requireComplete,
        jsonDecoder: &jsonDecoder
    )
}

private func parseEntryRow(
    _ line: Substring,
    layout: TSVHeaderLayout,
    rowIndex: Int,
    requireComplete: Bool = false,
    jsonDecoder: inout JSONDecoder?
) -> FundEntry? {
    let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
    var entry = parseEntry(
        fields: fields,
        layout: layout,
        missingValue: requireComplete ? .nan : 0,
        jsonDecoder: &jsonDecoder
    )
    if requireComplete && !entry.value.isFinite {
        guard hasIntentionallyBlankValue(fields: fields, layout: layout) else { return nil }
        entry.value = 0
    }
    guard !isBlankTSVDate(entry.date) else {
        tsvLogger.warning("dropping malformed TSV row \(rowIndex): missing/empty date column")
        return nil
    }
    return entry
}

private func isBlankTSVDate(_ date: String) -> Bool {
    if date.utf8.contains(where: { $0 > 0x20 && $0 < 0x7F }) {
        return false
    }
    return date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

private func hasIntentionallyBlankValue(fields: [Substring], layout: TSVHeaderLayout) -> Bool {
    guard fields.count >= layout.columns.count,
          let index = layout.valueIndex,
          fields[index].isEmpty else { return false }
    return fields[(index + 1)...].contains { !$0.isEmpty }
}

/// Rounds to `decimals` places to avoid IEEE 754 artifacts (e.g. 45.55000000000001).
private func roundTo(_ val: Double, decimals: Int) -> Double {
    let factor = (0..<decimalPowersOfTen.count).contains(decimals)
        ? decimalPowersOfTen[decimals]
        : pow(10.0, Double(decimals))
    return (val * factor).rounded() / factor
}

/// Round a currency value to 2 decimal places.
private func roundCurrency(_ val: Double) -> Double { roundTo(val, decimals: 2) }
private func roundCurrency(_ val: Double?) -> Double? { val.map { roundCurrency($0) } }
/// Shares/contracts and prices keep up to 8 decimals for fractional/low-price crypto (e.g. DOGE $0.09424).
private func roundQuantity(_ val: Double?) -> Double? { val.map { roundTo($0, decimals: 8) } }
private func roundPrice(_ val: Double?) -> Double? { roundQuantity(val) }

private func unescapeTSVNote(_ val: Substring) -> String {
    guard val.utf8.contains(UInt8(ascii: "\\")) else { return String(val) }
    return val
        .replacingOccurrences(of: "\\t", with: "\t")
        .replacingOccurrences(of: "\\n", with: "\n")
}

private func escapeTSVNote(_ note: String?) -> String {
    guard let note, !note.isEmpty else { return "" }
    guard note.utf8.contains(where: { $0 == UInt8(ascii: "\t") || $0 == UInt8(ascii: "\n") }) else {
        return note
    }
    return note
        .replacingOccurrences(of: "\t", with: "\\t")
        .replacingOccurrences(of: "\n", with: "\\n")
}

func parseEntry(_ line: String, headers: [String], missingValue: Double = 0) -> FundEntry {
    let layout = TSVHeaderLayout(headers: headers)
    let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
    var jsonDecoder: JSONDecoder?
    return parseEntry(fields: fields, layout: layout, missingValue: missingValue, jsonDecoder: &jsonDecoder)
}

private func parseEntry(
    fields: [Substring],
    layout: TSVHeaderLayout,
    missingValue: Double = 0,
    jsonDecoder: inout JSONDecoder?
) -> FundEntry {
    var entry = FundEntry(date: "", value: missingValue)

    // Formula totals have already been rounded to the fund's configured precision.
    // Preserve up to eight decimals for these rows, including after a backup restore.
    let hasFormulas = layout.formulasIndex.map { $0 < fields.count && !fields[$0].isEmpty } ?? false
    func currency(_ value: Double?) -> Double? { hasFormulas ? roundQuantity(value) : roundCurrency(value) }
    let count = min(layout.columns.count, fields.count)
    for i in 0..<count {
        let val = fields[i]
        if val.isEmpty { continue }

        switch layout.columns[i] {
        case .date: entry.date = String(val)
        case .value: entry.value = currency(Double(val)) ?? missingValue
        case .cash: entry.cash = currency(Double(val))
        case .action: entry.action = FundAction(rawValue: String(val))
        case .amount: entry.amount = currency(Double(val))
        case .shares: entry.shares = roundQuantity(Double(val))
        case .price: entry.price = roundPrice(Double(val))
        case .dividend: entry.dividend = currency(Double(val))
        case .expense: entry.expense = currency(Double(val))
        case .cashInterest: entry.cash_interest = currency(Double(val))
        case .fundSize: entry.fund_size = currency(Double(val))
        case .marginAvailable: entry.margin_available = currency(Double(val))
        case .marginBorrowed: entry.margin_borrowed = currency(Double(val))
        case .marginExpense: entry.margin_expense = currency(Double(val))
        case .notes: entry.notes = unescapeTSVNote(val)
        case .contracts: entry.contracts = roundQuantity(Double(val))
        case .entryPrice: entry.entry_price = roundPrice(Double(val))
        case .liquidationPrice: entry.liquidation_price = roundPrice(Double(val))
        case .unrealizedPnl: entry.unrealized_pnl = currency(Double(val))
        case .marginLocked: entry.margin_locked = currency(Double(val))
        case .fee: entry.fee = currency(Double(val))
        case .margin: entry.margin = currency(Double(val))
        case .formulas:
            let decoder: JSONDecoder
            if let existing = jsonDecoder {
                decoder = existing
            } else {
                let created = JSONDecoder()
                jsonDecoder = created
                decoder = created
            }
            entry.formulas = try? decoder.decode([String: String].self, from: Data(val.utf8))
        case .unknown:
            break
        }
    }
    return entry
}

/// Format a Double for TSV output, stripping trailing zeros (e.g. 245.55 not 245.55000000000001)
private func fmtCurrency(_ val: Double) -> String {
    if val.isFinite && abs(val) <= maxFastCurrencyMagnitude {
        let cents = Int64((val * 100.0).rounded())
        if cents == 0 {
            return val.sign == .minus ? "-0" : "0"
        }
        let isNegative = cents < 0
        let absCents = cents.magnitude
        let whole = absCents / 100
        let frac = absCents % 100
        if frac == 0 {
            return isNegative ? "-\(whole)" : "\(whole)"
        }
        if frac < 10 {
            return isNegative ? "-\(whole).0\(frac)" : "\(whole).0\(frac)"
        }
        return isNegative ? "-\(whole).\(frac)" : "\(whole).\(frac)"
    }
    let rounded = roundCurrency(val)
    return rounded == rounded.rounded(.down) ? String(format: "%.0f", rounded) : String(format: "%.2f", rounded)
}
private func fmtCurrency(_ val: Double?) -> String { val.map { fmtCurrency($0) } ?? "" }
/// Format a price for TSV — preserves up to 8 decimals for low-price assets
private func fmtPrice(_ val: Double?) -> String { fmtQuantity(val) }
private func fmtQuantity(_ val: Double?) -> String {
    guard let v = val else { return "" }
    return formatTrimmedDecimal(roundTo(v, decimals: 8))
}

func serializeEntry(_ entry: FundEntry) -> String {
    serializeRow(entry, includesFormulas: entry.formulas != nil)
}

private func serializeRow(_ entry: FundEntry, includesFormulas: Bool) -> String {
    func currency(_ value: Double?) -> String { entry.formulas == nil ? fmtCurrency(value) : fmtQuantity(value) }
    var parts: [String] = []
    parts.reserveCapacity(entryHeaders.count + (includesFormulas ? 1 : 0))
    parts.append(entry.date)
    parts.append(currency(entry.value))
    parts.append(currency(entry.cash))
    parts.append(entry.action?.rawValue ?? "")
    parts.append(currency(entry.amount))
    parts.append(fmtQuantity(entry.shares))
    parts.append(fmtPrice(entry.price))
    parts.append(currency(entry.dividend))
    parts.append(currency(entry.expense))
    parts.append(currency(entry.cash_interest))
    parts.append(currency(entry.fund_size))
    parts.append(currency(entry.margin_available))
    parts.append(currency(entry.margin_borrowed))
    parts.append(currency(entry.margin_expense))
    parts.append(escapeTSVNote(entry.notes))
    parts.append(fmtQuantity(entry.contracts))
    parts.append(fmtPrice(entry.entry_price))
    parts.append(fmtPrice(entry.liquidation_price))
    parts.append(currency(entry.unrealized_pnl))
    parts.append(currency(entry.margin_locked))
    parts.append(currency(entry.fee))
    parts.append(currency(entry.margin))
    if includesFormulas {
        // The sync merge compares serialized rows. JSON must be deterministic and
        // must escape tabs/newlines so a calculation always occupies a single cell.
        if let formulas = entry.formulas {
            let data = try? JSONEncoder.tsvFormulas.encode(formulas)
            parts.append(data.map { String(decoding: $0, as: UTF8.self) } ?? "")
        } else {
            parts.append("")
        }
    }
    return parts.joined(separator: "\t")
}

func buildTSV(_ entries: [FundEntry]) -> String {
    let includesFormulas = entries.contains { $0.formulas != nil }
    var lines: [String] = []
    lines.reserveCapacity(entries.count + 1)
    lines.append(includesFormulas ? formulaHeader : standardHeader)
    for entry in entries {
        lines.append(serializeRow(entry, includesFormulas: includesFormulas))
    }
    return lines.joined(separator: "\n") + "\n"
}

/// Check if a platform is a test/demo platform
func isTestPlatform(_ platform: String) -> Bool {
    let p = platform.lowercased()
    return p.hasSuffix("test") || p.hasPrefix("test") || p.hasPrefix("demo")
}

extension JSONEncoder {
    static let pretty: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    static let tsvFormulas: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
}

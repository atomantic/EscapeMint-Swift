import Foundation
import os
import SwiftUI

/// Shared in-memory cache for all fund data. Progressive loading: configs first (instant nav),
/// then entries streamed in parallel. Mutations update memory + disk together.
@MainActor @Observable
final class FundDataStore {
    static let shared = FundDataStore()

    /// Disk-I/O backend. Defaults to the `FundStore.shared` singleton in production;
    /// tests inject a fake conforming to `FundStoreProtocol` to drive the load /
    /// mutation paths without touching the real filesystem (issue #72).
    private let store: FundStoreProtocol
    /// Test seam used to force the suspension window between detached computation
    /// and main-actor application. Production passes `nil`.
    private let beforeApplyingRecompute: (@MainActor () async -> Void)?
    /// Test seam used to force the suspension window between detached audit entry
    /// construction and cache installation. Production passes `nil`.
    private let beforeCachingAuditEntries: (@MainActor () async -> Void)?
    private let startupNoticeDelay: Duration
    private let downloadRetryInterval: Duration
    private let onLocalWrite: @MainActor () -> Void

    enum LoadingPhase: Equatable {
        case idle
        case checkingICloud
        case loadingConfigs
        case loadingEntries
        case computingPortfolio
        case ready

        var message: String {
            switch self {
            case .idle:
                "Preparing portfolio"
            case .checkingICloud:
                "Checking iCloud portfolio files"
            case .loadingConfigs:
                "Loading fund definitions"
            case .loadingEntries:
                "Streaming transaction history"
            case .computingPortfolio:
                "Computing portfolio signals"
            case .ready:
                "Portfolio ready"
            }
        }
    }

    private(set) var funds: [FundData] = []
    /// Funds whose config is readable but whose TSV is missing, still downloading from
    /// iCloud, or unreadable (#157). They are held outside `funds` — so no rename, edit,
    /// delete, or derived state can act on a history that hasn't been read — and join
    /// `funds` on the first reload that can read their entries. Values are config-only.
    private(set) var pendingFunds: [String: FundData] = [:]
    private var unavailableConfigIDs: Set<String> = []
    var pendingFundIds: Set<String> { unavailableConfigIDs.union(pendingFunds.keys) }
    var pendingFundCount: Int { unavailableConfigIDs.count + pendingFunds.count }
    private var downloadedPendingIDs: Set<String> = []
    /// Pending funds whose files are already on this device. Waiting won't fix these,
    /// so the UI must not present them as an iCloud download.
    var unreadableFundIds: Set<String> { pendingFundIds.intersection(downloadedPendingIDs) }
    /// Fund IDs that are currently unreadable on this storage backend. On local storage,
    /// every pending fund is already on disk and unreadable; on iCloud, only downloaded
    /// pending funds are unreadable while others are still waiting to download.
    var effectiveUnreadableFundIds: [String] {
        (isICloud ? unreadableFundIds : pendingFundIds).sorted()
    }
    /// User-readable display labels for all currently unreadable funds.
    var unreadableFundLabels: [String] {
        effectiveUnreadableFundIds.map { readableFundLabel(for: $0) }
    }
    /// Resolves a user-readable fund label (`TICKER (Platform)`) from loaded funds,
    /// pending config-only funds, or by parsing the fund identifier as a fallback.
    func readableFundLabel(for fundId: String) -> String {
        if let fund = fund(byId: fundId) ?? pendingFunds[fundId] {
            return SyncConflictRecord.displayLabel(platform: fund.platform, ticker: fund.ticker)
        }
        return SyncConflictRecord.displayLabel(forFundId: fundId)
    }
    private(set) var readError: String?
    private(set) var isReloading = false
    private struct InFlightRename {
        let oldId: String
        let original: FundData
        let target: FundData
    }

    /// Renames currently being written to disk. Both source and destination identities
    /// stay reserved until persistence finishes, and views can check `isRenaming(fundId:)`
    /// to avoid treating an in-flight rename as an external deletion.
    private var renamingFrom: [UUID: [InFlightRename]] = [:]

    /// True while a rename touching `fundId` (as source or target) is in flight.
    func isRenaming(fundId: String) -> Bool {
        for batch in renamingFrom.values {
            for entry in batch where entry.oldId == fundId || entry.target.id == fundId {
                return true
            }
        }
        return false
    }

    /// True while any in-flight rename touches `platform` (as source or target).
    func isRenaming(platform: String) -> Bool {
        let cleanPlatform = Self.normalizedName(platform)
        for batch in renamingFrom.values {
            for entry in batch where Self.normalizedName(entry.original.platform) == cleanPlatform
                || Self.normalizedName(entry.target.platform) == cleanPlatform {
                return true
            }
        }
        return false
    }

    /// Reference counts of in-flight non-rename metadata/lifecycle mutations per fund ID
    /// (`updateConfig`, `setFundStatus`, `deleteFund`). Prevents a rename
    /// from starting while a metadata mutation for the same fund is awaiting disk.
    private var activeMetadataMutations: [String: Int] = [:]
    /// Fund IDs with an in-flight `deleteFund(id:)` awaiting persisted removal.
    /// Same-ID mutators and write-through fallbacks check this tombstone so they
    /// cannot mutate or recreate a fund while its disk deletion is in flight.
    private var deletingFundIds: Set<String> = []

    /// True while `deleteFund(id:)` is awaiting persisted removal for `fundId`.
    func isDeleting(fundId: String) -> Bool {
        deletingFundIds.contains(fundId)
    }

    private func hasActiveMetadataMutation(fundId: String) -> Bool {
        activeMetadataMutations[fundId, default: 0] > 0
    }

    private func beginMetadataMutation(for fundId: String) {
        activeMetadataMutations[fundId, default: 0] += 1
    }

    private func endMetadataMutation(for fundId: String) {
        guard let count = activeMetadataMutations[fundId] else { return }
        if count <= 1 {
            activeMetadataMutations.removeValue(forKey: fundId)
        } else {
            activeMetadataMutations[fundId] = count - 1
        }
    }
    private var startupTask: Task<Void, Never>?

    private(set) var isLoaded = false
    private(set) var loadingPhase: LoadingPhase = .idle
    private(set) var isStartupTakingLonger = false
    private(set) var isICloud: Bool
    var startupUsesICloud: Bool { isICloud }

    /// True once configs are loaded (fund names/platforms visible). Entries may still be streaming.
    private(set) var isConfigLoaded = false

    /// How many funds have their entries loaded (0 until streaming begins)
    private(set) var loadedFundCount: Int = 0

    /// 0.0 to 1.0 — derived from loadedFundCount / funds.count
    var loadProgress: Double {
        funds.isEmpty ? 1.0 : Double(loadedFundCount) / Double(funds.count)
    }

    /// Incremented on every recompute — views can observe this to invalidate caches
    private(set) var revision: Int = 0

    /// Every in-memory mutation receives a generation before it starts detached
    /// derived-state work. A later mutation wins; an older detached recompute is
    /// never allowed to install its captured snapshot over that newer committed state.
    private var mutationGeneration = 0
    /// Generation of the most recent `recomputeWith` that published `summaries`.
    private var publishedSummariesGeneration = -1
    private var activeReloadGeneration: Int?

    /// True once `summaries` have been published for the latest committed `funds` generation.
    var hasSyncedSummaries: Bool {
        publishedSummariesGeneration == mutationGeneration
    }

    /// True when the store is loaded with no read errors, no pending/unavailable funds,
    /// and no unsettled mutations or reloads in flight.
    var hasSettledHealthyState: Bool {
        isLoaded
            && readError == nil
            && pendingFundCount == 0
            && hasSyncedSummaries
            && pendingPersistenceCount == 0
            && activeReloadGeneration == nil
    }
    private var pendingPersistenceCount = 0
    private var persistenceWaiters: [CheckedContinuation<Void, Never>] = []
    /// Monotonic per-fund token reserved before config/status mutations suspend,
    /// so a delayed status-only RMW completion never overwrites a newer edit.
    private var latestConfigMutationToken: [String: Int] = [:]
    private var nextConfigMutationToken = 0

    private func reserveConfigMutationToken(for fundId: String) -> Int {
        nextConfigMutationToken += 1
        let token = nextConfigMutationToken
        latestConfigMutationToken[fundId] = token
        return token
    }

    private func beginPersistenceBarrier() {
        pendingPersistenceCount += 1
    }

    private func beginPersistedMutation() -> Int {
        beginPersistenceBarrier()
        return beginMutation()
    }

    private func finishPersistedMutation() {
        pendingPersistenceCount -= 1
        guard pendingPersistenceCount == 0 else { return }
        let waiters = persistenceWaiters
        persistenceWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func waitForPendingPersistence() async {
        while pendingPersistenceCount > 0 {
            await withCheckedContinuation { persistenceWaiters.append($0) }
        }
    }

    private func beginMutation() -> Int {
        mutationGeneration += 1
        return mutationGeneration
    }

    private func isCurrentMutation(_ generation: Int) -> Bool {
        mutationGeneration == generation
    }

    /// Derived work is allowed to observe only the aggregate already committed
    /// to `funds`. A later mutation simply owns the next recompute.
    private func recomputeCommittedState(generation: Int) async {
        guard isCurrentMutation(generation) else { return }
        await recomputeWith(funds, generation: generation)
    }

    /// Typed disk write operations mapped to plain-language user messages, keeping
    /// internal context strings out of primary user-facing banners while preserving
    /// them for logs and Copy Details diagnostics.
    enum DiskWriteOperation: Equatable, Sendable {
        case migratingToICloud
        case addingFunds
        case renamingFunds
        case syncingEntriesAfterRename
        case deletingFund
        case deletingPlatform(String)
        case appendingEntries
        case savingEntries
        case updatingConfig
        case updatingFundStatus
        case persistingHistoryCache

        var userMessage: String {
            switch self {
            case .migratingToICloud:
                return "Couldn't finish moving your local funds to iCloud. Changes may not sync until you retry."
            case .addingFunds:
                return "Couldn't save the new fund. Changes may be lost on next launch."
            case .renamingFunds:
                return "Couldn't save the updated fund name. Changes may be lost on next launch."
            case .syncingEntriesAfterRename:
                return "Couldn't save entries after renaming the fund. Changes may be lost on next launch."
            case .deletingFund:
                return "Couldn't remove the fund from storage. Reload from storage to check its current state."
            case .deletingPlatform(let platform):
                return "Couldn't remove \(platform.capitalized) from storage. Reload from storage to check its current state."
            case .appendingEntries:
                return "Couldn't confirm your entry was saved. Reload from storage to check what was saved before trying again."
            case .savingEntries:
                return "Couldn't save your entry changes. Changes may be lost on next launch."
            case .updatingConfig:
                return "Couldn't save your fund settings. Changes may be lost on next launch."
            case .updatingFundStatus:
                return "Couldn't update the fund status. Changes may be lost on next launch."
            case .persistingHistoryCache:
                return "Couldn't update cached performance history. Your trades are safe, and you can retry."
            }
        }

        var diagnosticContext: String {
            switch self {
            case .migratingToICloud: "migrating local funds to iCloud"
            case .addingFunds: "adding funds"
            case .renamingFunds: "renaming funds"
            case .syncingEntriesAfterRename: "syncing entries after rename"
            case .deletingFund: "deleting fund"
            case .deletingPlatform(let platform): "deleting platform \(platform)"
            case .appendingEntries: "saving entries"
            case .savingEntries: "saving entries"
            case .updatingConfig: "updating config"
            case .updatingFundStatus: "updating fund status"
            case .persistingHistoryCache: "persisting history cache"
            }
        }
    }

    /// Set whenever a mutation's disk write fails. The root view observes this
    /// and shows a persistent banner so the user knows their change didn't persist,
    /// instead of discovering it silently on next relaunch / iCloud reload.
    /// Also used when a trade was saved but its cash entry needs checking by hand.
    var lastDiskWriteError: String? = nil {
        didSet {
            if lastDiskWriteError != nil {
                dismissedRetryHandoff = nil
                diskWriteErrorRevision &+= 1
            }
        }
    }
    /// Diagnostic details copied when the user taps Copy Details on the disk write banner.
    /// May include raw fund IDs, internal operation context, and underlying error text.
    var lastDiskWriteDetails: String?
    /// Semantic severity for `lastDiskWriteError` (`.error` for data-loss disk failures,
    /// `.warning` for creation conflicts and manual cash balance review notices).
    var lastDiskWriteSeverity: BannerSeverity = .error
    /// Button title for retrying the last retryable disk write failure.
    var lastDiskWriteRetryLabel: String = "Retry"
    /// Optional retry handler for the most recent retryable disk write error.
    @ObservationIgnored var lastDiskWriteRetryAction: (@MainActor () async -> Void)? {
        didSet {
            hasDiskWriteRetryAction = lastDiskWriteRetryAction != nil
            if lastDiskWriteRetryAction != nil {
                dismissedRetryHandoff = nil
            }
            diskWriteErrorRevision &+= 1
        }
    }
    /// Observed indicator of whether the current disk write error can be retried inline.
    private(set) var hasDiskWriteRetryAction: Bool = false
    /// Monotonic counter bumped whenever disk write banner metadata changes so observers
    /// reconcile even if two consecutive failures share the same user-facing message.
    private(set) var diskWriteErrorRevision: Int = 0
    /// Guards against duplicate concurrent disk-write retries.
    private(set) var isRetryingDiskWrite: Bool = false

    private struct DismissedDiskWriteRetryHandoff {
        let bannerRevision: Int
        let clearedAtRevision: Int
        let action: @MainActor () async -> Void
    }

    /// Bridges `BannerCardView`'s synchronous `onDismiss()` -> `onRetry()` sequence
    /// without capturing an unfenced closure outside the store. Cleared immediately if
    /// any newer error, warning, or clear advances `diskWriteErrorRevision` before the
    /// retry task executes.
    @ObservationIgnored private var dismissedRetryHandoff: DismissedDiskWriteRetryHandoff?

    /// Unacknowledged funds edited here and on another device whose changes couldn't be
    /// combined. Drives the root sync conflict alert; acknowledging moves them into
    /// `retainedSyncConflicts` so backup locations remain accessible in Settings.
    var syncConflicts: [SyncConflictRecord] = []
    /// Sync conflict records retained for Settings under Storage until the user clears them.
    var retainedSyncConflicts: [SyncConflictRecord] = []

    /// Deduplicated union of retained and unacknowledged sync conflict records for Settings.
    var allSyncConflicts: [SyncConflictRecord] {
        var seen = Set<UUID>()
        var combined: [SyncConflictRecord] = []
        for record in retainedSyncConflicts + syncConflicts where seen.insert(record.id).inserted {
            combined.append(record)
        }
        return combined
    }

    func recordSyncConflicts(_ incoming: [SyncConflictRecord]) {
        guard !incoming.isEmpty else { return }
        syncConflicts.append(contentsOf: incoming)
        for record in incoming where !retainedSyncConflicts.contains(where: { $0.id == record.id }) {
            retainedSyncConflicts.append(record)
        }
    }

    /// Marks the active alert conflicts as acknowledged without discarding their backup
    /// folder locations from Settings.
    func acknowledgeSyncConflicts() {
        for record in syncConflicts where !retainedSyncConflicts.contains(where: { $0.id == record.id }) {
            retainedSyncConflicts.append(record)
        }
        syncConflicts = []
    }

    func clearSyncConflict(id: UUID) {
        retainedSyncConflicts.removeAll { $0.id == id }
        syncConflicts.removeAll { $0.id == id }
    }

    func clearAllSyncConflicts() {
        retainedSyncConflicts = []
        syncConflicts = []
    }

    @discardableResult
    func clearDiskWriteError(matchingRevision expectedRevision: Int? = nil) -> Bool {
        if let expectedRevision, diskWriteErrorRevision != expectedRevision {
            return false
        }
        let clearedBannerRevision = diskWriteErrorRevision
        let clearedRetryAction = lastDiskWriteRetryAction
        dismissedRetryHandoff = nil
        lastDiskWriteError = nil
        lastDiskWriteDetails = nil
        lastDiskWriteSeverity = .error
        lastDiskWriteRetryLabel = "Retry"
        lastDiskWriteRetryAction = nil
        // `lastDiskWriteRetryAction = nil` above already advances `diskWriteErrorRevision`.
        if let expectedRevision, expectedRevision == clearedBannerRevision, let clearedRetryAction {
            dismissedRetryHandoff = DismissedDiskWriteRetryHandoff(
                bannerRevision: expectedRevision,
                clearedAtRevision: diskWriteErrorRevision,
                action: clearedRetryAction
            )
        }
        return true
    }

    /// Selects and executes the retry action bound to `expectedRevision`.
    /// Returns `false` without clearing or invoking anything if a newer error or clear
    /// has advanced `diskWriteErrorRevision` (including during the async handoff after
    /// banner dismissal).
    @discardableResult
    func runDiskWriteRetry(matchingRevision expectedRevision: Int) async -> Bool {
        guard !isRetryingDiskWrite else { return false }
        let action: @MainActor () async -> Void
        if diskWriteErrorRevision == expectedRevision,
           let activeAction = lastDiskWriteRetryAction {
            action = activeAction
            clearDiskWriteError(matchingRevision: expectedRevision)
            dismissedRetryHandoff = nil
        } else if let handoff = dismissedRetryHandoff,
                  handoff.bannerRevision == expectedRevision,
                  diskWriteErrorRevision == handoff.clearedAtRevision {
            action = handoff.action
            dismissedRetryHandoff = nil
        } else {
            return false
        }
        isRetryingDiskWrite = true
        defer { isRetryingDiskWrite = false }
        await action()
        return true
    }

    @discardableResult
    func runDiskWriteRetry(
        _ action: @MainActor () async -> Void,
        matchingRevision expectedRevision: Int? = nil
    ) async -> Bool {
        guard !isRetryingDiskWrite else { return false }
        if let expectedRevision {
            if diskWriteErrorRevision == expectedRevision {
                clearDiskWriteError(matchingRevision: expectedRevision)
                dismissedRetryHandoff = nil
            } else if let handoff = dismissedRetryHandoff,
                      handoff.bannerRevision == expectedRevision,
                      diskWriteErrorRevision == handoff.clearedAtRevision {
                dismissedRetryHandoff = nil
            } else {
                return false
            }
        } else {
            clearDiskWriteError()
            dismissedRetryHandoff = nil
        }
        isRetryingDiskWrite = true
        defer { isRetryingDiskWrite = false }
        await action()
        return true
    }

    private func recordDiskWarning(_ message: String, details: String? = nil) {
        lastDiskWriteSeverity = .warning
        lastDiskWriteError = message
        lastDiskWriteDetails = details ?? message
        lastDiskWriteRetryLabel = "Retry"
        lastDiskWriteRetryAction = nil
        diskWriteErrorRevision &+= 1
    }

    private func recordDiskError(
        _ operation: DiskWriteOperation,
        _ error: Error,
        fundIds: [String] = [],
        retryLabel: String = "Retry",
        onRetry: (@MainActor () async -> Void)? = nil
    ) {
        Self.logger.error("\(operation.diagnosticContext, privacy: .public) disk op failed: \(error)")
        let userMessage = operation.userMessage
        var detailLines = [
            userMessage,
            "Operation: \(operation.diagnosticContext)"
        ]
        if !fundIds.isEmpty {
            detailLines.append("Funds: \(fundIds.joined(separator: ", "))")
        }
        detailLines.append("Error: \(error.localizedDescription)")
        lastDiskWriteSeverity = .error
        lastDiskWriteError = userMessage
        lastDiskWriteDetails = detailLines.joined(separator: "\n")
        lastDiskWriteRetryLabel = retryLabel
        lastDiskWriteRetryAction = onRetry
        diskWriteErrorRevision &+= 1
    }

    private func recordDeletionInFlightWarning(fundId: String, primaryFundId: String? = nil) {
        if let primaryFundId, fundId != primaryFundId {
            recordDiskWarning("Wait for the linked cash fund (\(fundId)) to finish deleting before saving changes.")
        } else {
            recordDiskWarning("Wait for \(fundId) to finish deleting before saving changes.")
        }
    }

    // Pre-computed derived state (updated on every refresh)
    private(set) var portfolio = PortfolioMetrics()
    private(set) var summaries: [FundSummary] = []
    private(set) var summaryMap: [String: FundSummary] = [:]
    private(set) var actionableFunds: [ActionableFund] = []
    private(set) var platforms: [String] = []

    /// Per-fund metrics, summary, and date-bounds cache. Keyed by fundId →
    /// (version, asOfDate, metrics, state, summary, earliestDate, latestDate).
    /// `fundVersions[fundId]` is bumped on any mutation to that fund's entries or
    /// config. On recompute, funds whose cached version and date match skip
    /// `computeFundMetricsForFund`, closed-metrics hashing, leveraged fallback
    /// evaluation, and entry date scans — so adding one entry to one fund scales
    /// with changed funds rather than total portfolio history.
    private var fundVersions: [String: Int] = [:]
    /// Strictly monotonic per-fund revision/identity token that never resets on
    /// deletion or recreation, fencing idempotent retries against interleaved edits,
    /// reloads, renames, or delete-and-recreate cycles reusing the same `fundId`.
    private var fundRevisionTokens: [String: Int] = [:]
    private var nextFundRevisionToken = 0

    private func fundRevisionToken(for fundId: String) -> Int {
        fundRevisionTokens[fundId, default: 0]
    }

    private func advanceFundRevisionToken(for fundId: String) {
        nextFundRevisionToken += 1
        fundRevisionTokens[fundId] = nextFundRevisionToken
    }
    private struct CachedFundMetrics {
        let version: Int
        /// Date the metrics were computed for; targets, APY, and due status depend on it.
        let asOfDate: String
        let metrics: FundMetrics
        let state: FundState
        var summary: FundSummary
        let earliestDate: String?
        let latestDate: String?
        let latestEntry: FundEntry?
    }
    private var fundMetricsCache: [String: CachedFundMetrics] = [:]
    /// Number of stale funds recomputed off-main in the most recent committed `recomputeWith` pass.
    @ObservationIgnored private(set) var lastRecomputeStaleFundCount = 0

    /// Monotonic per-fund content version. Changes on every committed mutation of the
    /// fund (entries, config, rename, reload), so presentation caches and view tasks
    /// can key on it instead of the entry count, which misses same-count edits.
    func contentVersion(for fundId: String) -> Int {
        fundVersions[fundId, default: 0]
    }

    /// Bump the fund's content version and drop presentation caches keyed on the old one.
    private func bumpFundVersion(_ fundId: String) {
        fundVersions[fundId, default: 0] += 1
        advanceFundRevisionToken(for: fundId)
        notifyFundInvalidated(fundId)
    }

    /// Version-bound snapshot returned by `loadAuditEntriesSnapshot()` so callers can
    /// fence report computation and publication against the exact `auditContentVersion`
    /// that produced `entries`.
    struct AuditEntriesSnapshot: Sendable {
        let version: Int
        let entries: [AuditEntry]
    }

    private struct CachedEarliestAuditEntryDate {
        let version: Int
        let date: Date?
    }

    private struct AuditFundIdentity: Equatable {
        let id: String
        let ticker: String
        let platform: String
        let fundType: FundType

        init(_ fund: FundData) {
            self.id = fund.id
            self.ticker = fund.ticker
            self.platform = fund.platform
            self.fundType = fund.config.fund_type ?? .stock
        }
    }

    /// Monotonic version advanced whenever fund content that affects audit entries
    /// changes (entries, fund additions/deletions/reloads, audit identity updates,
    /// or preview seeding). Date-only `refreshForNewDay` recomputes leave this
    /// unchanged so cached audit entries remain valid across day rollovers.
    private(set) var auditContentVersion: Int = 0
    private var _auditEntries: AuditEntriesSnapshot?
    private var _earliestAuditEntryDate: CachedEarliestAuditEntryDate?

    /// True when `_auditEntries` is populated for the current `auditContentVersion`.
    var hasCachedAuditEntries: Bool {
        _auditEntries?.version == auditContentVersion
    }

    /// Total number of audit entries across all loaded funds without materializing `[AuditEntry]`.
    var totalAuditEntryCount: Int {
        funds.reduce(0) { $0 + $1.entries.count }
    }

    /// Earliest valid ISO entry date across all loaded funds for the current
    /// `auditContentVersion`, computed lazily on demand without materializing `[AuditEntry]`.
    var earliestAuditEntryDate: Date? {
        if let cached = _earliestAuditEntryDate, cached.version == auditContentVersion {
            return cached.date
        }
        let date = Self.computeEarliestEntryDate(from: funds)
        _earliestAuditEntryDate = CachedEarliestAuditEntryDate(version: auditContentVersion, date: date)
        return date
    }

    /// Advances `auditContentVersion` and clears cached audit rows and earliest-date
    /// metadata so stale values are never observed after a content mutation.
    private func invalidateAuditEntries() {
        auditContentVersion += 1
        _auditEntries = nil
        _earliestAuditEntryDate = nil
    }

    /// Returns a version-bound snapshot of audit entries when `auditContentVersion` matches,
    /// or builds and sorts them off the main actor on demand. Discards stale builds if a
    /// concurrent mutation advances `auditContentVersion` while detached work runs, and
    /// returns `nil` if cancelled before a matching version can be installed.
    func loadAuditEntriesSnapshot() async -> AuditEntriesSnapshot? {
        while true {
            if Task.isCancelled {
                return nil
            }
            let version = auditContentVersion
            if let cached = _auditEntries, cached.version == version {
                return cached
            }
            let snapshot = funds
            let entries = await Task.detached(priority: .userInitiated) {
                Self.buildAuditEntries(from: snapshot)
            }.value
            if let beforeCachingAuditEntries {
                await beforeCachingAuditEntries()
            }
            if auditContentVersion == version {
                let result = AuditEntriesSnapshot(version: version, entries: entries)
                _auditEntries = result
                return result
            }
            if Task.isCancelled {
                return nil
            }
        }
    }

    /// Returns cached audit entries when `auditContentVersion` matches, or builds
    /// and sorts them off the main actor on demand. Discards stale builds if a
    /// concurrent mutation advances `auditContentVersion` while detached work runs.
    func loadAuditEntries() async -> [AuditEntry] {
        await loadAuditEntriesSnapshot()?.entries ?? []
    }

    /// Version-checked synchronous fallback for SwiftUI previews and direct callers.
    var auditEntries: [AuditEntry] {
        if let cached = _auditEntries, cached.version == auditContentVersion {
            return cached.entries
        }
        let entries = Self.buildAuditEntries(from: funds)
        _auditEntries = AuditEntriesSnapshot(version: auditContentVersion, entries: entries)
        return entries
    }

    /// Computes the earliest valid ISO date across `funds` in a single pass without
    /// allocating `AuditEntry` values or sorting, matching `AuditTrailView.defaultFromDate`
    /// semantics for canonical and non-canonical ISO date strings.
    nonisolated static func computeEarliestEntryDate(from funds: [FundData]) -> Date? {
        earliestISODate(in: funds.lazy.flatMap(\.entries).map(\.date))
    }

    private static let logger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "FundDataStore")

    init(
        store: FundStoreProtocol = FundStore.shared,
        beforeApplyingRecompute: (@MainActor () async -> Void)? = nil,
        startupNoticeDelay: Duration = .seconds(8),
        downloadRetryInterval: Duration = .seconds(15),
        onLocalWrite: @escaping @MainActor () -> Void = { ICloudSyncMonitor.shared.markLocalWrite() },
        beforeCachingAuditEntries: (@MainActor () async -> Void)? = nil
    ) {
        self.store = store
        self.isICloud = store.isICloud
        self.beforeApplyingRecompute = beforeApplyingRecompute
        self.beforeCachingAuditEntries = beforeCachingAuditEntries
        self.startupNoticeDelay = startupNoticeDelay
        self.downloadRetryInterval = downloadRetryInterval
        self.onLocalWrite = onLocalWrite
    }

    // MARK: - Recompute Observers

    /// Snapshot handed to recompute observers so they react to the latest derived
    /// state without the store reaching into Services / ChartCache / AppKit itself.
    struct RecomputeContext: Sendable {
        let funds: [FundData]
        let actionableFunds: [ActionableFund]
        let fundVersions: [String: Int]

        var actionableCount: Int { actionableFunds.count }
    }

    private var recomputeObservers: [@MainActor (RecomputeContext) -> Void] = []
    private var fundInvalidationObservers: [@MainActor (String) -> Void] = []
    private var didBootstrapObservers = false

    /// Register a side-effect that should run after every recompute. Observers own any
    /// debounce / task cancellation they need; the store just hands them the context.
    func addRecomputeObserver(_ observer: @escaping @MainActor (RecomputeContext) -> Void) {
        recomputeObservers.append(observer)
    }

    /// Register a callback invoked with a fundId whenever that fund's entries change,
    /// so presentation caches can drop their per-fund data without the store importing
    /// the cache type.
    func addFundInvalidationObserver(_ observer: @escaping @MainActor (String) -> Void) {
        fundInvalidationObservers.append(observer)
    }

    private func notifyFundInvalidated(_ fundId: String) {
        for observer in fundInvalidationObservers { observer(fundId) }
    }

    /// Register the app's standard post-recompute side effects (services rescheduling,
    /// chart precompute, macOS dock badge) exactly once. Called from `loadIfNeeded` so
    /// tests that exercise recompute directly never wire up notification/Spotlight/widget
    /// side effects. No-op if observers are already registered (e.g. set up by a test).
    private func bootstrapRecomputeObserversIfNeeded() {
        guard !didBootstrapObservers else { return }
        didBootstrapObservers = true
        // Under XCTest the default observers would fan out (after a 2 s debounce) to
        // the production singletons — DCA notifications, Spotlight, widget, AuthManager,
        // and through them `FundDataStore.shared` / the real portfolio. Tests that need
        // side effects register their own observers.
        if recomputeObservers.isEmpty, !RuntimeEnvironment.isRunningUnitTests {
            registerDefaultRecomputeObservers()
        }
    }

    // MARK: - Initial Load (Progressive)

    func loadIfNeeded() async {
        observeDayChange()
        if let startupTask {
            await startupTask.value
            return
        }
        guard !isLoaded else { return }
        // Multiple windows share one stream. Closing the initiating window
        // must not cancel the load or its download retries for the others.
        let task = Task { await loadPortfolio() }
        startupTask = task
        await task.value
        startupTask = nil
    }

    private func loadPortfolio() async {
        bootstrapRecomputeObserversIfNeeded()

        let delayNotice = Task { @MainActor in
            do { try await Task.sleep(for: startupNoticeDelay) } catch { return }
            isStartupTakingLonger = true
        }
        defer {
            delayNotice.cancel()
            downloadRetryLoop?.cancel()
            downloadRetryLoop = nil
            isStartupTakingLonger = false
        }

        // Yield immediately so the UI (intro guide sheet) can finish rendering
        await Task.yield()

        loadingPhase = .checkingICloud

        // Decide where fund files live before touching any of them. Constructing
        // `FundStore` is cheap and makes no iCloud call; the ubiquity-container lookup
        // (url(forUbiquityContainerIdentifier:), which can block 10+ seconds on first
        // launch with a new Apple ID or right after a reboot) runs here, on the storage
        // actor's executor rather than the main thread. The loading screen stays live
        // and the delayed "taking longer" notice can still appear while it waits.
        let store = store
        await store.resolveStorageLocation()

        // If iCloud wasn't available yet (e.g. after reboot), retry before loading
        if !store.isICloud {
            // Keep launch responsive when iCloud is slow to hand back the ubiquity
            // container. Do a short foreground retry, then keep trying after the UI
            // is usable via `scheduleDeferredICloudRecoveryIfNeeded()`.
            let recovered = await store.retryICloudIfNeeded(maxAttempts: 2, delay: .milliseconds(300))
            if recovered {
                Self.logger.info("☁️ iCloud recovered after retry, loading from iCloud")
            }
        }

        isICloud = store.isICloud
        if startupUsesICloud {
            // Keep requesting missing files while startup waits, including when a
            // file read has already blocked inside the operating system.
            downloadRetryLoop = Task { @MainActor in
                while !Task.isCancelled {
                    retryStartupDownloads()
                    do { try await Task.sleep(for: downloadRetryInterval) } catch { return }
                }
            }
        }

        do {
            try await store.migrateToICloudIfNeeded()
        } catch {
            recordDiskError(.migratingToICloud, error) { [weak self] in
                await self?.retryICloudMigration()
            }
        }
        recordSyncConflicts(await store.takeSyncConflicts())

        // Phase 1: Load configs off the main thread with bounded parallelism
        loadingPhase = .loadingConfigs
        let listing: FundConfigListing
        do {
            listing = try await store.readAllFundConfigsAsync()
        } catch {
            // Show a retryable error without publishing an empty widget or index.
            recordReadError(error)
            isConfigLoaded = true
            loadingPhase = .ready
            scheduleDeferredICloudRecoveryIfNeeded()
            return
        }
        readError = nil
        unavailableConfigIDs = listing.unavailableIDs
        let configs = listing.configs
        funds = configs
        invalidateAuditEntries()
        loadedFundCount = 0
        platforms = Array(Set(configs.map(\.platform))).sorted()
        isConfigLoaded = true

        if configs.isEmpty {
            // Notify the snapshot publisher even when there are no funds so a
            // completed empty load can replace values saved by a prior launch.
            await recompute()
            isLoaded = true
            loadingPhase = .ready
            scheduleDeferredICloudRecoveryIfNeeded()
            return
        }

        // Yield so SwiftUI can render the initial layout before we start heavy work
        await Task.yield()

        // Phase 2: Load all entries off the main thread, then apply in one shot
        loadingPhase = .loadingEntries
        await loadEntriesProgressively()
        isLoaded = true
        loadingPhase = .ready
        scheduleDeferredICloudRecoveryIfNeeded()
    }

    /// Load TSV entries concurrently off the main thread with bounded parallelism,
    /// apply in batches with yields. Streaming results keeps the progress indicator
    /// moving even when one large TSV file takes longer than the rest without
    /// saturating the cooperative thread pool.
    private func loadEntriesProgressively() async {
        let fundIds = funds.map(\.id)
        let batchSize = max(1, min(12, max(1, fundIds.count / 4)))
        var pending: [(String, [FundEntry]?)] = []
        pending.reserveCapacity(batchSize)
        var completedCount = 0
        let store = store

        if !fundIds.isEmpty {
            let limit = max(1, min(FundStore.maxConcurrentDirectoryReads, fundIds.count))
            await withTaskGroup(of: (String, [FundEntry]?).self) { group in
                var nextIndex = 0
                for _ in 0..<limit {
                    let id = fundIds[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        let entries = store.readFundEntries(id: id)
                        return (id, entries)
                    }
                }

                while let result = await group.next() {
                    if nextIndex < fundIds.count {
                        let nextId = fundIds[nextIndex]
                        nextIndex += 1
                        group.addTask(priority: .userInitiated) {
                            let entries = store.readFundEntries(id: nextId)
                            return (nextId, entries)
                        }
                    }

                    pending.append(result)
                    completedCount += 1
                    guard pending.count >= batchSize else {
                        loadedFundCount = completedCount
                        continue
                    }
                    applyLoadedEntries(pending)
                    pending.removeAll(keepingCapacity: true)
                    loadedFundCount = completedCount
                    await Task.yield()
                }
            }
        }

        if !pending.isEmpty {
            applyLoadedEntries(pending)
            loadedFundCount = completedCount
            await Task.yield()
        }
        // Hold back funds whose TSV couldn't be read rather than presenting them as
        // empty, editable funds (#157). Same rule as `FundDirectorySnapshot` on reload.
        let unreadableIds = Set(pendingFunds.keys)
        if !unreadableIds.isEmpty {
            funds.removeAll { unreadableIds.contains($0.id) }
            invalidateAuditEntries()
            loadedFundCount = funds.count
            requestICloudDownloads()
        }
        downloadedPendingIDs = await downloadedIDs(among: pendingFundIds)
        loadingPhase = .computingPortfolio
        await recompute()
    }

    /// The subset of `ids` whose files are fully on this device (off-main file checks).
    private func downloadedIDs(among ids: Set<String>) async -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let store = store
        return await Task.detached(priority: .userInitiated) {
            ids.filter { store.hasDownloadedFundFiles(id: $0) }
        }.value
    }

    /// Attach streamed entries. A `nil` read marks the fund pending; it stays in
    /// `funds` (still empty, as every fund is mid-stream) until streaming finishes.
    private func applyLoadedEntries(_ loaded: [(String, [FundEntry]?)]) {
        var appliedEntries = false
        for (id, entries) in loaded {
            guard let idx = funds.firstIndex(where: { $0.id == id }) else { continue }
            if let entries {
                funds[idx].entries = entries
                appliedEntries = true
            } else {
                pendingFunds[id] = funds[idx]
            }
        }
        if appliedEntries {
            invalidateAuditEntries()
        }
    }

    private func scheduleDeferredICloudRecoveryIfNeeded() {
        guard !store.isICloud else { return }
        guard deferredICloudRecoveryTask == nil else { return }
        deferredICloudRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { deferredICloudRecoveryTask = nil }
            guard await store.hasICloudAccount() else { return }
            let recovered = await store.retryICloudIfNeeded(maxAttempts: 4, delay: .seconds(1))
            guard recovered else { return }
            isICloud = store.isICloud
            do {
                try await store.migrateToICloudIfNeeded()
            } catch {
                recordDiskError(.migratingToICloud, error) { [weak self] in
                    await self?.retryICloudMigration()
                }
            }
            recordSyncConflicts(await store.takeSyncConflicts())
            await self.reload()
            ICloudSyncMonitor.shared.startMonitoring()
        }
    }

    private func retryICloudMigration() async {
        do {
            try await store.migrateToICloudIfNeeded()
        } catch {
            recordDiskError(.migratingToICloud, error) { [weak self] in
                await self?.retryICloudMigration()
            }
            return
        }
        recordSyncConflicts(await store.takeSyncConflicts())
        await reload()
    }

    // MARK: - Reload from Disk

    private func recordReadError(_ error: Error) {
        Self.logger.error("Portfolio read failed: \(error.localizedDescription, privacy: .private)")
        readError = isICloud ? "Couldn’t read your iCloud portfolio. Check iCloud Drive and try again."
                             : "Couldn’t read your portfolio files. Check storage access and try again."
    }

    /// A failed read has not changed the committed funds. Keep an already-matching
    /// summary snapshot settled across this generation, but never mark stale summaries
    /// settled after a failed reload interrupted an unpublished change.
    private func recordFailedReload(_ error: Error, generation: Int, summariesMatchedAtEntry: Bool) {
        guard isCurrentMutation(generation) else { return }
        recordReadError(error)
        if summariesMatchedAtEntry {
            publishedSummariesGeneration = generation
        }
    }

    func reload() async {
        await reload(fundIds: nil)
    }

    /// Forces a targeted reload and recomputes summaries if `id` is loaded
    /// but still missing a published summary, without invalidating a newer
    /// concurrent reload generation.
    func refreshFund(id: String) async {
        await reload(fundIds: [id], ensureSummariesFor: [id])
    }

    /// Reload either a targeted set of fund IDs (O(k) off-actor reads) or the full
    /// directory when `fundIds` is `nil`/empty, startup hasn't completed, or a prior
    /// reload was interrupted mid-flight.
    func reload(fundIds: Set<String>?) async {
        await reload(fundIds: fundIds, ensureSummariesFor: [])
    }

    private func reload(fundIds: Set<String>?, ensureSummariesFor: Set<String>) async {
        await startupTask?.value
        // Memory commits precede disk I/O. A disk snapshot taken in that gap is
        // partial, even when it belongs to a newer reload generation.
        await waitForPendingPersistence()
        // Capture whether published summaries already matched the committed `funds`
        // snapshot before advancing `mutationGeneration`. A no-op reload may only
        // advance `publishedSummariesGeneration` without recomputing when this was
        // true; otherwise (e.g. a prior changed reload or mutation committed `funds`
        // and was interrupted before publishing summaries), we must recompute even
        // when the disk diff against `funds` is empty.
        let summariesMatchedAtEntry = hasSyncedSummaries
        let generation = beginMutation()
        // The interrupted reload may have committed funds but still be computing
        // their summaries. Its generation can no longer publish those results.
        let interruptedReload = activeReloadGeneration != nil
        activeReloadGeneration = generation
        isReloading = true
        loadingPhase = .loadingEntries
        defer {
            if activeReloadGeneration == generation {
                activeReloadGeneration = nil
                isReloading = false
                loadingPhase = .ready
            }
        }

        if let targetIds = fundIds, !targetIds.isEmpty, isLoaded, !interruptedReload {
            await performTargetedReload(
                fundIds: targetIds,
                generation: generation,
                summariesMatchedAtEntry: summariesMatchedAtEntry,
                ensureSummariesFor: ensureSummariesFor
            )
            return
        }

        // Include newly arrived and evicted configs, even when no JSON was
        // readable on the previous pass. Metadata updates retry after download.
        requestICloudDownloads()
        let directory: FundDirectorySnapshot
        do {
            directory = try await store.readFundDirectory()
        } catch {
            recordFailedReload(error, generation: generation, summariesMatchedAtEntry: summariesMatchedAtEntry)
            return
        }
        let downloaded = await downloadedIDs(among: directory.unavailableIDs.union(directory.pending.map(\.id)))
        guard isCurrentMutation(generation) else { return }
        readError = nil
        isICloud = store.isICloud
        downloadedPendingIDs = downloaded
        unavailableConfigIDs = directory.unavailableIDs
        let loaded = directory.funds
        // Pending funds live outside `funds` and derived state; refresh them before the
        // no-op check so a fund that is still downloading keeps being reported.
        pendingFunds = Dictionary(directory.pending.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        // Incremental: when the disk content matches memory AND published summaries
        // already matched the committed `funds` snapshot at reload entry, there is
        // nothing to recompute, re-index, or notify (e.g. an iOS foreground with no
        // changes). Advance `publishedSummariesGeneration` to keep `hasSyncedSummaries`
        // settled for this no-op reload generation.
        let changedIds = isLoaded && !interruptedReload ? Self.changedFundIds(current: funds, loaded: loaded) : nil
        let hasMissingRequiredSummary = ensureSummariesFor.contains { id in
            loaded.contains(where: { $0.id == id }) && summaryMap[id] == nil
        }
        if let changedIds, changedIds.isEmpty, summariesMatchedAtEntry, !hasMissingRequiredSummary {
            publishedSummariesGeneration = generation
            return
        }
        funds = loaded
        if changedIds?.isEmpty != true {
            invalidateAuditEntries()
        }
        loadedFundCount = loaded.count
        // Only funds that were added, removed, or changed lose their cached metrics.
        for id in changedIds ?? Set(loaded.map(\.id)) {
            fundMetricsCache.removeValue(forKey: id)
            bumpFundVersion(id)
        }
        isConfigLoaded = true
        isLoaded = true
        await recomputeWith(loaded, generation: generation)
    }

    private func performTargetedReload(
        fundIds targetIds: Set<String>,
        generation: Int,
        summariesMatchedAtEntry: Bool,
        ensureSummariesFor: Set<String>
    ) async {
        let snapshots: [String: FundReadResult]
        do {
            snapshots = try await store.readFunds(ids: targetIds)
        } catch {
            recordFailedReload(error, generation: generation, summariesMatchedAtEntry: summariesMatchedAtEntry)
            return
        }

        var pendingOrUnavailable: Set<String> = []
        for (id, result) in snapshots {
            switch result {
            case .pendingTSV, .unavailableConfig:
                pendingOrUnavailable.insert(id)
            case .loaded, .missing:
                break
            }
        }
        let downloadedForTargets = await downloadedIDs(among: pendingOrUnavailable)
        guard isCurrentMutation(generation) else { return }

        readError = nil
        isICloud = store.isICloud

        var nextFunds = funds
        var nextPendingFunds = pendingFunds
        var nextUnavailableConfigIDs = unavailableConfigIDs
        var nextDownloadedPendingIDs = downloadedPendingIDs
        var needsDownloads = false

        for id in targetIds {
            guard let result = snapshots[id] else { continue }
            switch result {
            case .loaded(let fund):
                nextPendingFunds.removeValue(forKey: id)
                nextUnavailableConfigIDs.remove(id)
                nextDownloadedPendingIDs.remove(id)
                if let idx = nextFunds.firstIndex(where: { $0.id == id }) {
                    nextFunds[idx] = fund
                } else {
                    nextFunds.append(fund)
                }
            case .pendingTSV(let configOnly):
                nextFunds.removeAll { $0.id == id }
                nextPendingFunds[id] = configOnly
                nextUnavailableConfigIDs.remove(id)
                if downloadedForTargets.contains(id) {
                    nextDownloadedPendingIDs.insert(id)
                } else {
                    nextDownloadedPendingIDs.remove(id)
                }
                needsDownloads = true
            case .unavailableConfig:
                nextFunds.removeAll { $0.id == id }
                nextPendingFunds.removeValue(forKey: id)
                nextUnavailableConfigIDs.insert(id)
                if downloadedForTargets.contains(id) {
                    nextDownloadedPendingIDs.insert(id)
                } else {
                    nextDownloadedPendingIDs.remove(id)
                }
                needsDownloads = true
            case .missing:
                nextFunds.removeAll { $0.id == id }
                nextPendingFunds.removeValue(forKey: id)
                nextUnavailableConfigIDs.remove(id)
                nextDownloadedPendingIDs.remove(id)
            }
        }

        if needsDownloads {
            requestICloudDownloads()
        }

        pendingFunds = nextPendingFunds
        unavailableConfigIDs = nextUnavailableConfigIDs
        downloadedPendingIDs = nextDownloadedPendingIDs

        let changedIds = Self.changedFundIds(current: funds, loaded: nextFunds)
        let hasMissingRequiredSummary = ensureSummariesFor.contains { id in
            nextFunds.contains(where: { $0.id == id }) && summaryMap[id] == nil
        }
        if changedIds.isEmpty, summariesMatchedAtEntry, !hasMissingRequiredSummary {
            publishedSummariesGeneration = generation
            return
        }

        funds = nextFunds
        if !changedIds.isEmpty {
            invalidateAuditEntries()
        }
        loadedFundCount = nextFunds.count
        for id in changedIds {
            fundMetricsCache.removeValue(forKey: id)
            bumpFundVersion(id)
        }
        await recomputeWith(nextFunds, generation: generation)
    }

    /// Ids of funds added, removed, or changed between memory and a disk snapshot.
    /// Identity fields are normalized the way `FundStore.readFundConfig` does
    /// (platform/ticker live on `FundData`, `fund_id` is always stamped), so a fund
    /// created in-app compares equal to the same fund re-read from disk.
    private static func changedFundIds(current: [FundData], loaded: [FundData]) -> Set<String> {
        func normalized(_ fund: FundData) -> FundData {
            var f = fund
            f.config.fund_id = fund.id
            f.config.platform = nil
            f.config.ticker = nil
            return f
        }
        let currentById = Dictionary(current.map { ($0.id, normalized($0)) }, uniquingKeysWith: { _, last in last })
        let loadedById = Dictionary(loaded.map { ($0.id, normalized($0)) }, uniquingKeysWith: { _, last in last })
        var changed = Set(currentById.keys).symmetricDifference(loadedById.keys)
        for (id, fund) in loadedById where currentById[id].map({ $0 != fund }) == true {
            changed.insert(id)
        }
        return changed
    }

    // MARK: - Accessors

    func fund(byId id: String) -> FundData? {
        funds.first { $0.id == id }
    }

    func summary(byId id: String) -> FundSummary? {
        summaryMap[id]
    }

    /// Aggregate portfolio metrics for the summaries on a single platform, or the
    /// whole portfolio when `platform` is nil.
    ///
    /// Lives here (not in the dashboard view) so the filter-then-aggregate path is
    /// observable from `@Observable` state and unit-testable without a view. When
    /// `platform` is nil the result equals the precomputed `portfolio`, so callers
    /// can pass their current filter directly.
    func filteredPortfolio(platform: String?) -> PortfolioMetrics {
        guard let platform else { return portfolio }
        let matching = summaries.filter { $0.fund.platform == platform }
        // Only reuse `fundMetricsCache` metadata when `summaries` has been published
        // for the current `mutationGeneration`. While an optimistic mutation (such as
        // `appendEntries`) is awaiting disk persistence or off-main recompute,
        // `fundMetricsCache` and `fundVersions` reflect the newer committed entries
        // while `summaries` still holds the prior published snapshot — computing
        // metadata from each published `summary.fund` keeps all aggregate fields
        // consistently old until publication.
        let canUseCachedMetadata = hasSyncedSummaries
        var dateBounds: [(earliest: String?, latest: String?)] = []
        dateBounds.reserveCapacity(matching.count)
        var latestEntryByFundId: [String: FundEntry] = [:]
        latestEntryByFundId.reserveCapacity(matching.count)
        for summary in matching {
            let fund = summary.fund
            let version = fundVersions[fund.id, default: 0]
            if canUseCachedMetadata, let cached = fundMetricsCache[fund.id], cached.version == version {
                dateBounds.append((cached.earliestDate, cached.latestDate))
                if let latest = cached.latestEntry {
                    latestEntryByFundId[fund.id] = latest
                }
            } else {
                let metadata = computeFundEntryMetadata(fund)
                dateBounds.append((metadata.earliestDate, metadata.latestDate))
                if let latest = metadata.latestEntry {
                    latestEntryByFundId[fund.id] = latest
                }
            }
        }
        return computePortfolioAggregate(
            matching.map { $0.fund },
            perFundMetrics: matching.map { ($0.metrics, $0.state) },
            perFundDateBounds: dateBounds,
            latestEntryByFundId: latestEntryByFundId
        )
    }

    // MARK: - Storage Facade (views route disk ops through here, not FundStore.shared)

    /// On-disk fund count + total byte size, for the Settings storage summary.
    func dataStats() async -> FundStore.DataStats {
        await store.dataStats()
    }

    /// Current fund count for backup preflight prompts.
    /// Uses in-memory state only when in a healthy settled state (loaded, no readError,
    /// no pending funds, synced summaries, no in-flight persistence/reload), falling back
    /// to off-actor `dataStats().fundCount` otherwise.
    func currentFundCount() async -> Int {
        if hasSettledHealthyState {
            return funds.count
        }
        return await store.dataStats().fundCount
    }

    /// Current fund IDs for import preflight overwrite counts.
    /// Throws when the on-disk portfolio directory cannot be enumerated so preflight does not
    /// claim an authoritative zero overwrite count on I/O errors.
    func currentFundIDs() async throws -> Set<String> {
        if hasSettledHealthyState {
            return Set(funds.map(\.id))
        }
        return try await store.existingFundIDs()
    }

    /// Number of test/demo funds currently present (platforms matching `isTestPlatform`).
    /// Uses in-memory `funds` and `pendingFunds` once configs are cleanly loaded with no
    /// read error or in-flight persistence/reload, falling back to off-actor
    /// `store.testFundCount()` otherwise.
    func testFundCount() async -> Int {
        guard isConfigLoaded,
              readError == nil,
              pendingPersistenceCount == 0,
              activeReloadGeneration == nil else {
            return await store.testFundCount()
        }
        var testIds = Set<String>()
        for fund in funds where isTestPlatform(fund.platform) {
            testIds.insert(fund.id)
        }
        for fund in pendingFunds.values where isTestPlatform(fund.platform) {
            testIds.insert(fund.id)
        }
        return testIds.count
    }

    /// Scan and stage a folder of `.tsv` and `.json` fund files once during preflight
    /// without modifying any live portfolio files.
    func prepareDirectoryImport(_ url: URL) async throws -> PreparedBackupImport {
        try await store.prepareDirectoryImport(from: url)
    }

    /// Import funds from a TSV+JSON directory, reloading in-memory state when anything was imported.
    /// Returns the imported fund count.
    func importFromDirectory(_ url: URL) async throws -> Int {
        try await importFromDirectoryWithResult(url).importedCount
    }

    /// Import funds from a TSV+JSON directory, returning both imported count and skipped/failed funds.
    func importFromDirectoryWithResult(_ url: URL) async throws -> PortfolioImportResult {
        let importGeneration = mutationGeneration
        let result: PortfolioImportResult
        do {
            result = try await store.importFromDirectoryWithResult(url)
        } catch {
            ICloudSyncMonitor.shared.markLocalWrite()
            await reload()
            throw error
        }
        if result.importedCount > 0 {
            ICloudSyncMonitor.shared.markLocalWrite()
            await hydrateAfterMerge(result, importGeneration: importGeneration)
        }
        return result
    }

    /// Inspect and stage a backup JSON once during preflight so confirmation can
    /// commit the validated payload without re-reading or re-parsing the file.
    func prepareBackupImport(_ url: URL) async throws -> PreparedBackupImport {
        try await store.prepareBackupImport(from: url)
    }

    /// Inspect a backup JSON without importing — used to validate the file before a replace/merge.
    func backupJSONFundCount(_ url: URL) async throws -> Int {
        try await store.backupJSONFundCount(url)
    }

    private func commitBackupImport(
        replacingExisting: Bool,
        _ operation: () async throws -> PortfolioImportResult
    ) async throws -> PortfolioImportResult {
        let importGeneration = mutationGeneration
        let result: PortfolioImportResult
        do {
            result = try await operation()
        } catch {
            // A failed rollback can still change disk state; reconcile before the
            // caller reports the error rather than leaving a stale portfolio visible.
            ICloudSyncMonitor.shared.markLocalWrite()
            await reload()
            throw error
        }
        ICloudSyncMonitor.shared.markLocalWrite()
        if replacingExisting {
            await hydrateAfterReplaceAll(result, importGeneration: importGeneration)
        } else {
            await hydrateAfterMerge(result, importGeneration: importGeneration)
        }
        return result
    }

    /// Hydrate in-memory state directly after a successful Replace All commit without
    /// rescanning the funds directory from disk. Falls back to `reload()` when the
    /// storage backend did not supply hydrated `FundData` payloads.
    private func hydrateAfterReplaceAll(_ result: PortfolioImportResult, importGeneration: Int) async {
        guard let committedFunds = result.committedFunds else {
            await reload()
            return
        }
        await startupTask?.value
        await waitForPendingPersistence()
        // The committed payload predates any mutations that ran during staging or cleanup.
        // Re-read authoritative disk state rather than publish a stale snapshot.
        guard isCurrentMutation(importGeneration) else {
            await reload()
            return
        }
        let generation = beginMutation()
        readError = nil
        isICloud = store.isICloud
        let changedIds = isLoaded
            ? Self.changedFundIds(current: funds, loaded: committedFunds)
            : Set(funds.map(\.id)).union(committedFunds.map(\.id))
        pendingFunds = [:]
        unavailableConfigIDs = []
        downloadedPendingIDs = []
        funds = committedFunds
        if !changedIds.isEmpty {
            invalidateAuditEntries()
        }
        loadedFundCount = committedFunds.count
        for id in changedIds {
            fundMetricsCache.removeValue(forKey: id)
            bumpFundVersion(id)
        }
        isConfigLoaded = true
        isLoaded = true
        loadingPhase = .ready
        await recomputeWith(committedFunds, generation: generation)
    }

    /// Merge committed `FundData` directly into memory when the store is cleanly loaded
    /// with no read error, active reload, or pending persistence; otherwise perform a
    /// targeted `reload(fundIds:)` (or full `reload()` if no committed IDs were reported).
    private func hydrateAfterMerge(_ result: PortfolioImportResult, importGeneration: Int) async {
        guard result.importedCount > 0 else { return }
        guard isCurrentMutation(importGeneration) else {
            await reload()
            return
        }
        if let committedFunds = result.committedFunds,
           !committedFunds.isEmpty,
           isLoaded,
           readError == nil,
           activeReloadGeneration == nil,
           pendingPersistenceCount == 0 {
            let generation = beginMutation()
            isICloud = store.isICloud
            var nextFunds = funds
            for importedFund in committedFunds {
                let id = importedFund.id
                pendingFunds.removeValue(forKey: id)
                unavailableConfigIDs.remove(id)
                downloadedPendingIDs.remove(id)
                if let idx = nextFunds.firstIndex(where: { $0.id == id }) {
                    nextFunds[idx] = importedFund
                } else {
                    nextFunds.append(importedFund)
                }
            }
            let changedIds = Self.changedFundIds(current: funds, loaded: nextFunds)
            funds = nextFunds
            if !changedIds.isEmpty {
                invalidateAuditEntries()
            }
            loadedFundCount = nextFunds.count
            for id in changedIds {
                fundMetricsCache.removeValue(forKey: id)
                bumpFundVersion(id)
            }
            await recomputeWith(nextFunds, generation: generation)
            return
        }
        if !result.committedFundIDs.isEmpty {
            await reload(fundIds: Set(result.committedFundIDs))
        } else {
            await reload()
        }
    }

    /// Commit a previously staged import payload (backup JSON or folder), hydrating in-memory state after disk writes.
    func importPreparedBackup(_ prepared: PreparedBackupImport, replacingExisting: Bool) async throws -> Int {
        try await importPreparedBackupWithResult(prepared, replacingExisting: replacingExisting).importedCount
    }

    /// Commit a previously staged import payload (backup JSON or folder), returning structured partial-failure details.
    func importPreparedBackupWithResult(
        _ prepared: PreparedBackupImport,
        replacingExisting: Bool
    ) async throws -> PortfolioImportResult {
        try await commitBackupImport(replacingExisting: replacingExisting) {
            if replacingExisting {
                try await store.replaceAllFundsWithResult(from: prepared)
            } else {
                try await store.importPreparedBackupWithResult(prepared)
            }
        }
    }

    /// Import funds from a backup JSON. Replacement is performed inside the storage
    /// actor as one staged transaction, so a malformed/empty backup cannot erase the
    /// current portfolio before its usable records are known.
    /// Returns the imported fund count.
    func importFromBackupJSON(_ url: URL, replacingExisting: Bool) async throws -> Int {
        try await importFromBackupJSONWithResult(url, replacingExisting: replacingExisting).importedCount
    }

    /// Import funds from a backup JSON, returning structured partial-failure details.
    func importFromBackupJSONWithResult(
        _ url: URL,
        replacingExisting: Bool
    ) async throws -> PortfolioImportResult {
        try await commitBackupImport(replacingExisting: replacingExisting) {
            if replacingExisting {
                try await store.replaceAllFundsFromBackupJSONWithResult(url)
            } else {
                try await store.importFromBackupJSONWithResult(url)
            }
        }
    }

    /// Export all funds to a single backup JSON file, returning its URL.
    func exportToBackupJSON() async throws -> URL {
        try await store.exportToBackupJSON()
    }

    /// Number of loaded sample/test funds.
    var sampleFundCount: Int {
        funds.filter { isTestPlatform($0.platform) }.count
    }

    /// Generate simulated test funds with DCA history, then reload in-memory state.
    /// Returns the number of test funds created.
    func loadTestData() async throws -> Int {
        let count = try await store.loadTestData()
        await reload()
        return count
    }

    /// Delete all test/demo funds, then reload in-memory state. Returns the deleted count.
    func deleteTestFunds() async throws -> Int {
        let count = try await store.deleteTestFunds()
        await reload()
        return count
    }

    /// Back up all funds to Documents (when any exist), delete everything, then reload in-memory
    /// state. Returns the fund count and the backup file URL (nil when there was
    /// nothing to back up).
    func clearAllDataWithBackup() async throws -> (count: Int, backupURL: URL?) {
        await startupTask?.value
        await waitForPendingPersistence()
        do {
            let result = try await store.backupAndClearFunds()
            ICloudSyncMonitor.shared.markLocalWrite()
            await reload()
            return result
        } catch {
            // A filesystem error during removal may leave some pairs in place.
            await reload()
            throw error
        }
    }

    // MARK: - Mutations (memory first for instant UI, then persist to disk)

    func addFund(_ fund: FundData) async {
        _ = await addFunds([fund])
    }

    /// Include unreadable funds and case variants on case-insensitive volumes.
    func creationConflict(for ids: [String]) -> String? {
        if readError != nil { return "Refresh the portfolio before creating a fund." }
        var reserved = Set(funds.map { $0.id.lowercased() })
        // A renamed fund keeps its old ID, so reserve its current identity too.
        reserved.formUnion(funds.map { "\($0.platform)-\($0.ticker)".lowercased() })
        for batch in renamingFrom.values {
            for entry in batch {
                reserved.insert(entry.original.id.lowercased())
                reserved.insert("\(entry.original.platform)-\(entry.original.ticker)".lowercased())
                reserved.insert(entry.target.id.lowercased())
                reserved.insert("\(entry.target.platform)-\(entry.target.ticker)".lowercased())
            }
        }
        reserved.formUnion(pendingFundIds.map { $0.lowercased() })
        reserved.formUnion(deletingFundIds.map { $0.lowercased() })
        for id in ids where !reserved.insert(id.lowercased()).inserted {
            return "A fund named \(id) already exists or is waiting to sync."
        }
        return nil
    }

    /// Why `oldId` can't take this platform/ticker, or `nil` when it can. Checks loaded
    /// and still-pending funds, ignoring `excluding` (by default, the fund being renamed).
    /// Keeping the current identity is always allowed.
    func renameConflict(oldId: String, platform: String, ticker: String, excluding: Set<String>? = nil) -> String? {
        let cleanPlatform = Self.normalizedName(platform)
        let cleanTicker = Self.normalizedName(ticker)
        func matches(_ other: FundData) -> Bool {
            Self.normalizedName(other.platform) == cleanPlatform && Self.normalizedName(other.ticker) == cleanTicker
        }
        if let current = fund(byId: oldId), matches(current) { return nil }
        let excluded = excluding ?? [oldId]
        let identity = "\(cleanPlatform)-\(cleanTicker)"
        let inFlightConflict = renamingFrom.values.joined().contains { entry in
            guard !excluded.contains(entry.oldId), !excluded.contains(entry.target.id) else {
                return false
            }
            return matches(entry.original) || matches(entry.target)
        }
        let taken = funds.contains { !excluded.contains($0.id) && matches($0) }
            || inFlightConflict
            || pendingFunds.values.contains { !excluded.contains($0.id) && matches($0) }
            // An unreadable config has no platform or ticker; its filename is all we know.
            || unavailableConfigIDs.contains { $0 != oldId && $0.lowercased() == identity }
        return taken ? "A fund named \(identity) already exists or is waiting to sync." : nil
    }

    /// Imported metadata can carry padding, so stored names need this too.
    private nonisolated static func normalizedName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Conflict for a whole rename batch: against funds outside it, and between its members.
    private func renameConflict(for edits: [(oldId: String, newFund: FundData)]) -> String? {
        let batchIds = Set(edits.map(\.oldId))
        var inFlightTargetIds = Set<String>()
        for batch in renamingFrom.values {
            for entry in batch {
                inFlightTargetIds.insert(entry.target.id)
            }
        }
        let reservedIds = Set(funds.map(\.id))
            .union(inFlightTargetIds)
            .union(pendingFundIds)
            .subtracting(batchIds)
        var targets: [String: String] = [:]
        for (oldId, newFund) in edits {
            if isRenaming(fundId: oldId) || (newFund.id != oldId && isRenaming(fundId: newFund.id)) {
                return "A rename for \(oldId) is already in progress."
            }
            if hasActiveMetadataMutation(fundId: oldId)
                || (newFund.id != oldId && hasActiveMetadataMutation(fundId: newFund.id)) {
                return "Wait for pending changes on \(oldId) to finish before renaming."
            }
            if let conflict = renameConflict(oldId: oldId, platform: newFund.platform,
                                             ticker: newFund.ticker, excluding: batchIds) {
                return conflict
            }
            if newFund.id != oldId, reservedIds.contains(newFund.id) {
                return "A fund with the ID \(newFund.id) already exists or is waiting to sync."
            }
            guard let live = fund(byId: oldId) else { continue }
            // Funds already sharing a name may move together; that adds no duplicate.
            let source = Self.normalizedName(live.platform) + "\n" + Self.normalizedName(live.ticker)
            let target = Self.normalizedName(newFund.platform) + "\n" + Self.normalizedName(newFund.ticker)
            if let other = targets.updateValue(source, forKey: target), other != source {
                return "Two funds can't be renamed to \(newFund.platform)-\(newFund.ticker)."
            }
        }
        return nil
    }

    /// Add multiple funds with one in-memory update and one recompute. Creating a
    /// trading fund plus its platform cash fund used to run the full portfolio
    /// recompute twice from one button tap.
    /// Returns `true` when the disk write succeeded, or `false` on conflict or write failure.
    @discardableResult
    func addFunds(_ newFunds: [FundData]) async -> Bool {
        guard !newFunds.isEmpty else { return true }
        await startupTask?.value
        if let conflict = creationConflict(for: newFunds.map(\.id)) {
            recordDiskWarning(conflict)
            return false
        }
        let generation = beginPersistedMutation()
        funds.append(contentsOf: newFunds)
        invalidateAuditEntries()
        loadedFundCount = funds.count
        for fund in newFunds {
            _ = reserveConfigMutationToken(for: fund.id)
            bumpFundVersion(fund.id)
        }
        do {
            try await store.writeFunds(newFunds)
        } catch {
            recordDiskError(
                .addingFunds,
                error,
                fundIds: newFunds.map(\.id),
                retryLabel: "Reload Data"
            ) { [weak self] in
                await self?.reload()
            }
            // Discard optimistic additions before reading the actual disk pairs.
            // Even an identical fund may have arrived from another device.
            if isCurrentMutation(generation) {
                let ids = Set(newFunds.map(\.id))
                funds.removeAll { ids.contains($0.id) }
                invalidateAuditEntries()
                loadedFundCount = funds.count
            }
            finishPersistedMutation()
            await reload()
            return false
        }
        defer { finishPersistedMutation() }
        ICloudSyncMonitor.shared.markLocalWrite()
        await recomputeCommittedState(generation: generation)
        return true
    }

    /// Metadata-only rename request. It deliberately carries no entries: the rename
    /// is applied to the live in-memory fund, so the history written is always the
    /// store's current one and never a caller's stale snapshot (#157).
    struct FundRename {
        let oldId: String
        var platform: String
        var ticker: String
        var config: FundConfig
    }

    /// Atomic fund rename: single recompute + disk swap. Convenience wrapper
    /// around `renameFunds` for a single-fund rename.
    @discardableResult
    func renameFund(from oldId: String, platform: String, ticker: String, config: FundConfig) async -> Bool {
        await renameFunds([FundRename(oldId: oldId, platform: platform, ticker: ticker, config: config)])
    }

    /// Batch rename: apply N platform/ticker changes with a SINGLE recompute +
    /// side-effect pass. Renaming a platform with 20 funds was previously
    /// triggering 20 recomputes, notification reschedules, widget refreshes.
    /// Renames whose fund isn't loaded (deleted meanwhile, or still pending) are skipped.
    /// Returns `true` when the disk write succeeded, or `false` on conflict or write failure.
    /// A failed write restores the previous funds and then reloads what is on disk.
    @discardableResult
    func renameFunds(_ renames: [FundRename]) async -> Bool {
        // Resolve against live state with no suspension before the commit below.
        let edits = renames.compactMap { rename -> (oldId: String, newFund: FundData)? in
            guard let live = fund(byId: rename.oldId) else { return nil }
            return (rename.oldId, FundData(platform: rename.platform, ticker: rename.ticker,
                                           config: rename.config, entries: live.entries))
        }
        guard !edits.isEmpty else { return false }
        let preparedEdits = Self.prepareRenameEdits(edits)
        if let conflict = renameConflict(for: preparedEdits) {
            recordDiskWarning(conflict)
            return false
        }
        let inFlightRenames = preparedEdits.compactMap { edit -> InFlightRename? in
            fund(byId: edit.oldId).map {
                InFlightRename(oldId: edit.oldId, original: $0, target: edit.newFund)
            }
        }
        beginPersistenceBarrier()
        let renameToken = UUID()
        renamingFrom[renameToken] = inFlightRenames
        defer { renamingFrom[renameToken] = nil }
        do {
            try await store.renameFunds(preparedEdits)
        } catch {
            recordDiskError(
                .renamingFunds,
                error,
                fundIds: preparedEdits.map(\.oldId),
                retryLabel: "Reload Data"
            ) { [weak self] in
                await self?.reload()
            }
            finishPersistedMutation()
            await reload()
            return false
        }
        defer { finishPersistedMutation() }
        var committedEdits: [(oldId: String, newFund: FundData)] = []
        committedEdits.reserveCapacity(preparedEdits.count)
        var entriesToSync: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)] = []
        for (oldId, newFund) in preparedEdits {
            guard let idx = funds.firstIndex(where: { $0.id == oldId }) else { continue }
            var merged = newFund
            let liveEntries = funds[idx].entries
            if liveEntries != newFund.entries {
                merged.entries = liveEntries
                entriesToSync.append((
                    fundId: merged.id,
                    entries: liveEntries,
                    allowClearingEntries: liveEntries.isEmpty
                ))
            }
            committedEdits.append((oldId: oldId, newFund: merged))
        }
        guard !committedEdits.isEmpty else {
            ICloudSyncMonitor.shared.markLocalWrite()
            return true
        }
        let generation = beginMutation()
        let snapshot = Self.applyRenames(to: funds, edits: committedEdits)
        for (oldId, newFund) in committedEdits {
            if oldId != newFund.id {
                forgetFund(id: oldId)
                _ = reserveConfigMutationToken(for: newFund.id)
            } else {
                fundMetricsCache.removeValue(forKey: oldId)
                _ = reserveConfigMutationToken(for: oldId)
            }
            bumpFundVersion(newFund.id)
        }
        funds = snapshot
        invalidateAuditEntries()
        loadedFundCount = funds.count
        if !entriesToSync.isEmpty {
            let expectedTokens = Dictionary(uniqueKeysWithValues: entriesToSync.map {
                ($0.fundId, fundRevisionToken(for: $0.fundId))
            })
            do {
                try await store.replaceEntries(entriesToSync)
            } catch {
                let pendingWrites = entriesToSync
                recordDiskError(
                    .syncingEntriesAfterRename,
                    error,
                    fundIds: pendingWrites.map(\.fundId)
                ) { [weak self] in
                    await self?.retryReplaceEntries(
                        writes: pendingWrites,
                        expectedTokens: expectedTokens,
                        operation: .syncingEntriesAfterRename
                    )
                }
            }
        }
        ICloudSyncMonitor.shared.markLocalWrite()
        EntryColumnPreferences.migrate(committedEdits.map { (from: $0.oldId, to: $0.newFund.id) })
        await recomputeCommittedState(generation: generation)
        return true
    }

    private func forgetFund(id: String) {
        fundMetricsCache.removeValue(forKey: id)
        fundVersions.removeValue(forKey: id)
        advanceFundRevisionToken(for: id)
        _ = reserveConfigMutationToken(for: id)
        // The version restarts if this id is re-created; drop caches keyed on it.
        notifyFundInvalidated(id)
    }

    /// Pure helper for rename-snapshot computation. Exposed for tests so the
    /// rename semantics can be verified without exercising disk I/O.
    nonisolated static func applyRenames(to funds: [FundData], edits: [(oldId: String, newFund: FundData)]) -> [FundData] {
        var snapshot = funds
        for (oldId, newFund) in edits {
            if let idx = snapshot.firstIndex(where: { $0.id == oldId }) {
                snapshot[idx] = newFund
            }
        }
        return snapshot
    }

    /// Preserve fund identity across platform/ticker renames. Legacy funds may
    /// not have `__fund_id` yet, so the current file-backed ID is stamped into
    /// the renamed config before the snapshot is recomputed or written.
    nonisolated static func prepareRenameEdits(_ edits: [(oldId: String, newFund: FundData)]) -> [(oldId: String, newFund: FundData)] {
        var preparedEdits = edits.map { edit in
            var prepared = edit.newFund
            if prepared.config.fund_id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                prepared.config.fund_id = edit.oldId
            }
            return (oldId: edit.oldId, newFund: prepared)
        }

        let renamedIds = Dictionary(uniqueKeysWithValues: preparedEdits.map { ($0.oldId, $0.newFund.id) })
        let defaultCashByOldPlatform = Dictionary(uniqueKeysWithValues: preparedEdits.compactMap { edit -> (String, String)? in
            guard edit.newFund.ticker == "cash",
                  let oldPlatform = oldPlatformName(from: edit.oldId, ticker: edit.newFund.ticker) else {
                return nil
            }
            return (oldPlatform, edit.newFund.id)
        })

        for index in preparedEdits.indices {
            var fund = preparedEdits[index].newFund
            if let cashFundId = fund.config.cash_fund,
               let renamedCashFundId = renamedIds[cashFundId] {
                fund.config.cash_fund = renamedCashFundId
            } else if fund.config.manage_cash == false,
                      fund.config.cash_fund == nil,
                      let oldPlatform = oldPlatformName(from: preparedEdits[index].oldId, ticker: fund.ticker),
                      let renamedCashFundId = defaultCashByOldPlatform[oldPlatform] {
                fund.config.cash_fund = renamedCashFundId
            }
            preparedEdits[index].newFund = fund
        }

        return preparedEdits
    }

    private nonisolated static func oldPlatformName(from oldId: String, ticker: String) -> String? {
        let suffix = "-\(ticker)"
        guard oldId.hasSuffix(suffix), oldId.count > suffix.count else { return nil }
        return String(oldId.dropLast(suffix.count))
    }

    @discardableResult
    func deleteFund(id: String) async -> Bool {
        if isRenaming(fundId: id) {
            recordDiskWarning("Wait for the fund rename to finish before deleting this fund.")
            return false
        }
        if isDeleting(fundId: id) {
            return false
        }
        deletingFundIds.insert(id)
        defer { deletingFundIds.remove(id) }
        beginMetadataMutation(for: id)
        defer { endMetadataMutation(for: id) }
        // Advance the per-fund config mutation token before suspending on disk so any
        // already-in-flight `updateConfig` or `setFundStatus` whose storage call returns
        // missing/false after deletion cannot fall back to `writeFund` and resurrect `id`.
        _ = reserveConfigMutationToken(for: id)
        beginPersistenceBarrier()
        do {
            try await store.deleteFund(id: id)
        } catch {
            recordDiskError(
                .deletingFund,
                error,
                fundIds: [id],
                retryLabel: "Reload Data"
            ) { [weak self] in
                await self?.reload()
            }
            finishPersistedMutation()
            await reload(fundIds: [id])
            return false
        }
        defer { finishPersistedMutation() }
        let generation = beginMutation()
        funds.removeAll { $0.id == id }
        pendingFunds.removeValue(forKey: id)
        unavailableConfigIDs.remove(id)
        downloadedPendingIDs.remove(id)
        invalidateAuditEntries()
        loadedFundCount = funds.count
        forgetFund(id: id)
        ICloudSyncMonitor.shared.markLocalWrite()
        await recomputeCommittedState(generation: generation)
        return true
    }

    @discardableResult
    func deletePlatform(named platform: String) async -> Bool {
        let cleanPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanPlatform.isEmpty else { return false }
        if isRenaming(platform: cleanPlatform) {
            recordDiskWarning("Wait for the platform rename to finish before deleting \(cleanPlatform.capitalized).")
            return false
        }
        let generation = beginPersistedMutation()
        defer { finishPersistedMutation() }

        let removedIds = funds
            .filter { $0.platform == cleanPlatform }
            .map(\.id)
        let snapshot = Self.applyPlatformDeletion(to: funds, platform: cleanPlatform)
        // The storage delete removes this platform's pending pairs as well.
        pendingFunds = pendingFunds.filter { $0.value.platform != cleanPlatform }

        for id in removedIds {
            forgetFund(id: id)
        }
        funds = snapshot
        if !removedIds.isEmpty {
            invalidateAuditEntries()
        }
        loadedFundCount = min(loadedFundCount, snapshot.count)

        do {
            let deletedCount = try await store.deletePlatform(named: cleanPlatform)
            if deletedCount > 0 || !removedIds.isEmpty {
                ICloudSyncMonitor.shared.markLocalWrite()
            }
        } catch {
            recordDiskError(
                .deletingPlatform(cleanPlatform),
                error,
                fundIds: removedIds,
                retryLabel: "Reload Data"
            ) { [weak self] in
                await self?.reload()
            }
        }
        await recomputeCommittedState(generation: generation)
        return true
    }

    nonisolated static func applyPlatformDeletion(to funds: [FundData], platform: String) -> [FundData] {
        let cleanPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return funds.filter { $0.platform != cleanPlatform }
    }

    @discardableResult
    func appendEntry(fundId: String, entry: FundEntry) async -> Bool {
        await appendEntries(writes: [(fundId, entry)])
    }

    /// Append multiple entries in one atomic recompute + one iCloud sync marker.
    /// The snapshot pattern keeps `funds` and derived state in sync within the
    /// same frame (no intermediate stale-summary render).
    /// Returns `true` when the disk write succeeded.
    @discardableResult
    func appendEntries(writes: [(fundId: String, entry: FundEntry)]) async -> Bool {
        guard !writes.isEmpty else { return true }
        if let deleting = writes.first(where: { isDeleting(fundId: $0.fundId) }) {
            recordDeletionInFlightWarning(fundId: deleting.fundId, primaryFundId: writes.first?.fundId)
            return false
        }
        let generation = beginPersistedMutation()
        defer { finishPersistedMutation() }
        var snapshot = funds
        var touched: [String] = []
        var seenTouched: Set<String> = []
        for (fundId, entry) in writes {
            if let idx = snapshot.firstIndex(where: { $0.id == fundId }) {
                insertChronologically(entry, into: &snapshot[idx].entries)
                if seenTouched.insert(fundId).inserted {
                    touched.append(fundId)
                }
            }
        }
        for fundId in touched {
            bumpFundVersion(fundId)
        }

        // Optimistic fast-path: apply updated funds + freshly-computed summaries
        // for the touched funds inline on MainActor so UI (recommendation card,
        // Equity, etc.) reflects the new entry this frame, without waiting for
        // the full-portfolio recompute's detached hop to complete. Seed
        // `fundMetricsCache` with each touched fund's metrics, state, date bounds,
        // latest entry, and summary so `recomputeCommittedState` reuses them
        // instead of walking the touched fund a second time.
        funds = snapshot
        if !touched.isEmpty {
            invalidateAuditEntries()
            let today = todayString()
            let fundById = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, $0) })
            // Compute and seed touched cash funds before trading funds so a batched
            // trade + cash-sync write resolves the trading fund's updated cash balance.
            let orderedTouched = touched.filter { fundId in
                fundById[fundId].map { isCashFund($0.config.fund_type) } ?? false
            } + touched.filter { fundId in
                !(fundById[fundId].map { isCashFund($0.config.fund_type) } ?? false)
            }
            for fundId in orderedTouched {
                guard let fund = fundById[fundId] else { continue }
                let (metrics, rawState) = computeFundMetricsForFund(fund, asOfDate: today)
                let metadata = computeFundEntryMetadata(fund)
                var summaryState = rawState
                if fund.config.manage_cash == false {
                    let cashFundId = resolveCashFundId(config: fund.config, platform: fund.platform)
                    if let cashFund = fundById[cashFundId] {
                        let cashVersion = fundVersions[cashFundId, default: 0]
                        if let cachedCash = fundMetricsCache[cashFundId], cachedCash.version == cashVersion {
                            summaryState.cashAvailableUsd = cachedCash.latestEntry?.cashFundBalance ?? 0
                        } else {
                            summaryState.cashAvailableUsd = platformCashBalance(cashFund)
                        }
                    } else {
                        summaryState.cashAvailableUsd = 0
                    }
                }
                let summary = FundSummary(fund, metrics: metrics, state: summaryState, asOfDate: today)
                summaryMap[fundId] = summary
                fundMetricsCache[fundId] = CachedFundMetrics(
                    version: fundVersions[fundId, default: 0],
                    asOfDate: today,
                    metrics: metrics,
                    state: rawState,
                    summary: summary,
                    earliestDate: metadata.earliestDate,
                    latestDate: metadata.latestDate,
                    latestEntry: metadata.latestEntry
                )
            }
        }
        revision += 1

        var wrote = false
        do {
            // One store call is the ordering boundary for the complete logical
            // transaction. A primary+cash pair must not admit a replacement or
            // deletion between its two disk appends.
            try await store.appendEntries(writes)
            ICloudSyncMonitor.shared.markLocalWrite()
            wrote = true
        } catch {
            // Sequential row appends are not idempotent when a multi-fund batch fails
            // partway through (e.g., trade leg written, cash leg failed). Route to an
            // explicit reload recovery path instead of re-appending rows.
            recordDiskError(
                .appendingEntries,
                error,
                fundIds: writes.map(\.fundId),
                retryLabel: "Reload Data"
            ) { [weak self] in
                await self?.reload()
            }
        }
        await recomputeCommittedState(generation: generation)
        return wrote
    }

    /// `allowClearingEntries` is the explicit opt-in for writing an empty history over
    /// a non-empty one (deleting the last entry); without it the store refuses (#157).
    /// Returns `true` when the disk write succeeded.
    @discardableResult
    func replaceEntries(fundId: String, entries: [FundEntry], allowClearingEntries: Bool = false) async -> Bool {
        await replaceEntries(writes: [(fundId: fundId, entries: entries, allowClearingEntries: allowClearingEntries)])
    }

    /// Replace entries across one or more funds in one storage batch, one iCloud write
    /// marker, and one portfolio recompute pass.
    /// Returns `true` when the batch persisted, or `false` if rejected (e.g. an in-flight
    /// deletion tombstone on any fund in the batch) or if the disk write failed.
    @discardableResult
    func replaceEntries(writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)]) async -> Bool {
        guard !writes.isEmpty else { return true }
        if let deleting = writes.first(where: { isDeleting(fundId: $0.fundId) }) {
            recordDeletionInFlightWarning(fundId: deleting.fundId, primaryFundId: writes.first?.fundId)
            return false
        }
        var resolvedWrites: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)] = []
        resolvedWrites.reserveCapacity(writes.count)
        for write in writes {
            guard funds.contains(where: { $0.id == write.fundId }) else { continue }
            // An edit can move an entry's date; keep the stored history in date order (#161).
            resolvedWrites.append((
                fundId: write.fundId,
                entries: sortedChronologically(write.entries),
                allowClearingEntries: write.allowClearingEntries
            ))
        }
        guard !resolvedWrites.isEmpty else { return false }

        let generation = beginPersistedMutation()
        defer { finishPersistedMutation() }
        var expectedTokens: [String: Int] = [:]
        for write in resolvedWrites {
            if let idx = funds.firstIndex(where: { $0.id == write.fundId }) {
                funds[idx].entries = write.entries
                bumpFundVersion(write.fundId)
                expectedTokens[write.fundId] = fundRevisionToken(for: write.fundId)
            }
        }
        invalidateAuditEntries()
        var wrote = false
        do {
            try await store.replaceEntries(resolvedWrites)
            ICloudSyncMonitor.shared.markLocalWrite()
            wrote = true
        } catch {
            recordDiskError(.savingEntries, error, fundIds: resolvedWrites.map(\.fundId)) { [weak self] in
                await self?.retryReplaceEntries(
                    writes: resolvedWrites,
                    expectedTokens: expectedTokens,
                    operation: .savingEntries
                )
            }
        }
        await recomputeCommittedState(generation: generation)
        return wrote
    }

    /// Retries a full-TSV replacement only when every affected fund still exists at
    /// the exact revision token captured when the failed write was committed, so a
    /// stale retry can never overwrite newer edits or recreated funds.
    private func retryReplaceEntries(
        writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)],
        expectedTokens: [String: Int],
        operation: DiskWriteOperation
    ) async {
        guard !writes.isEmpty else { return }
        for write in writes {
            guard !isRenaming(fundId: write.fundId),
                  !isDeleting(fundId: write.fundId),
                  funds.contains(where: { $0.id == write.fundId }),
                  expectedTokens[write.fundId] == fundRevisionToken(for: write.fundId) else {
                return
            }
        }
        let generation = beginPersistedMutation()
        defer { finishPersistedMutation() }
        do {
            try await store.replaceEntries(writes)
            ICloudSyncMonitor.shared.markLocalWrite()
        } catch {
            recordDiskError(operation, error, fundIds: writes.map(\.fundId)) { [weak self] in
                await self?.retryReplaceEntries(
                    writes: writes,
                    expectedTokens: expectedTokens,
                    operation: operation
                )
            }
        }
        await recomputeCommittedState(generation: generation)
    }

    /// Replaces `original` with `updated`, re-resolving the target by identity so a reload
    /// that shifted rows (e.g. iCloud) can't make the write land on a neighbor.
    /// Returns false, writing nothing, when the entry is gone, ambiguous, or blocked by an
    /// in-flight deletion or disk write failure.
    @discardableResult
    func replaceEntry(fundId: String, original: FundEntry, index: Int, with updated: FundEntry) async -> Bool {
        if isDeleting(fundId: fundId) {
            recordDeletionInFlightWarning(fundId: fundId)
            return false
        }
        guard let entries = resolvedEntries(fundId: fundId, original: original, index: index, mutate: { $0 = updated }) else { return false }
        return await replaceTradeEntries(
            fundId: fundId,
            entries: entries,
            allowClearingEntries: false,
            original: original,
            updated: updated
        )
    }

    /// Deletes `original`, re-resolving by identity. Returns false, writing nothing,
    /// when the entry is gone, ambiguous, or blocked by an in-flight deletion or disk write failure.
    @discardableResult
    func deleteEntry(fundId: String, original: FundEntry, index: Int) async -> Bool {
        if isDeleting(fundId: fundId) {
            recordDeletionInFlightWarning(fundId: fundId)
            return false
        }
        guard let entries = resolvedEntries(fundId: fundId, original: original, index: index, mutate: nil) else { return false }
        // Deleting the only entry is an explicit, user-requested clear.
        return await replaceTradeEntries(
            fundId: fundId,
            entries: entries,
            allowClearingEntries: true,
            original: original,
            updated: nil
        )
    }

    /// Combines a trade replacement/deletion with its platform cash-fund update into one
    /// storage batch and one recompute pass.
    private func replaceTradeEntries(
        fundId: String,
        entries: [FundEntry],
        allowClearingEntries: Bool,
        original: FundEntry,
        updated: FundEntry?
    ) async -> Bool {
        var writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)] = [
            (fundId: fundId, entries: entries, allowClearingEntries: allowClearingEntries)
        ]
        var cashReviewFundId: String?
        if let source = fund(byId: fundId),
           let cashFund = fund(byId: resolveCashFundId(config: source.config, platform: source.platform)) {
            switch cashEntriesAfterTradeEdit(
                source: source, original: original, updated: updated, cashFund: cashFund, funds: funds
            ) {
            case .unchanged:
                break
            case .updated(let cashEntries):
                writes.append((fundId: cashFund.id, entries: cashEntries, allowClearingEntries: true))
            case .needsReview:
                if isDeleting(fundId: cashFund.id) {
                    recordDeletionInFlightWarning(fundId: cashFund.id, primaryFundId: fundId)
                    return false
                }
                cashReviewFundId = cashFund.id
            }
        }
        let wrote = await replaceEntries(writes: writes)
        // Don't hide a failed write of the trade itself.
        if wrote, let cashReviewFundId, lastDiskWriteError == nil {
            let cashLabel = readableFundLabel(for: cashReviewFundId)
            recordDiskWarning(
                "Your change was saved. \(cashLabel) was left as it was, so check its cash balance.",
                details: "Your change was saved. \(cashLabel) (\(cashReviewFundId)) was left as it was, so check its cash balance."
            )
        }
        return wrote
    }

    /// Synchronous (no suspension) so the identity check and mutation can't interleave with a reload.
    /// Compare the entire saved entry because the UI id omits changes to notes, dividends and other fields.
    private func resolvedEntries(fundId: String, original: FundEntry, index: Int, mutate: ((inout FundEntry) -> Void)?) -> [FundEntry]? {
        guard !isDeleting(fundId: fundId), let fund = funds.first(where: { $0.id == fundId }) else { return nil }
        var entries = fund.entries
        let target: Int
        if entries.indices.contains(index), entries[index] == original {
            target = index
        } else {
            let matches = entries.indices.filter { entries[$0] == original }
            guard matches.count == 1, let only = matches.first else { return nil }
            target = only
        }
        if let mutate { mutate(&entries[target]) } else { entries.remove(at: target) }
        return entries
    }

    @discardableResult
    func updateConfig(fundId: String, config: FundConfig) async -> Bool {
        if isRenaming(fundId: fundId) {
            recordDiskWarning("Wait for the fund rename to finish before saving changes.")
            return false
        }
        guard !isDeleting(fundId: fundId),
              let idx = funds.firstIndex(where: { $0.id == fundId }) else { return false }
        beginMetadataMutation(for: fundId)
        defer { endMetadataMutation(for: fundId) }
        let generation = beginPersistedMutation()
        defer { finishPersistedMutation() }
        let configToken = reserveConfigMutationToken(for: fundId)
        let oldIdentity = AuditFundIdentity(funds[idx])
        funds[idx].config = config
        bumpFundVersion(fundId)
        let expectedRevisionToken = fundRevisionToken(for: fundId)
        if AuditFundIdentity(funds[idx]) != oldIdentity {
            invalidateAuditEntries()
        }
        var wroteSuccessfully = false
        do {
            // updateConfig returns false when the fund pair doesn't exist yet — this happens
            // when an updateConfig races ahead of addFund's initial writeFund. Without a
            // fallback the user's edit would be silently lost. Materialize the latest
            // in-memory state directly via writeFund so the edit becomes durable. It throws
            // instead when only the config is missing, and writeFund refuses to replace a
            // non-empty TSV with no entries, so this fallback can't clobber history (#157).
            let wrote = try await store.updateConfig(fundId: fundId, config: config)
            if wrote {
                ICloudSyncMonitor.shared.markLocalWrite()
                wroteSuccessfully = true
            } else {
                // Re-read after the suspension: a concurrent delete (including one still
                // awaiting disk removal) or newer config/status mutation must not recreate
                // a deleted fund or overwrite a newer edit.
                if !isDeleting(fundId: fundId),
                   latestConfigMutationToken[fundId] == configToken,
                   let committedFund = funds.first(where: { $0.id == fundId }) {
                    try await store.writeFund(committedFund)
                    ICloudSyncMonitor.shared.markLocalWrite()
                    wroteSuccessfully = true
                }
            }
        } catch {
            recordDiskError(.updatingConfig, error, fundIds: [fundId]) { [weak self] in
                await self?.retryUpdateConfig(
                    fundId: fundId,
                    config: config,
                    expectedRevisionToken: expectedRevisionToken,
                    expectedConfigToken: configToken
                )
            }
        }
        await recomputeCommittedState(generation: generation)
        return wroteSuccessfully
    }

    private func retryUpdateConfig(
        fundId: String,
        config: FundConfig,
        expectedRevisionToken: Int,
        expectedConfigToken: Int
    ) async {
        guard !isRenaming(fundId: fundId),
              !isDeleting(fundId: fundId),
              fundRevisionToken(for: fundId) == expectedRevisionToken,
              latestConfigMutationToken[fundId] == expectedConfigToken,
              funds.contains(where: { $0.id == fundId }) else {
            return
        }
        _ = await updateConfig(fundId: fundId, config: config)
    }

    /// Durably transitions a fund's status (`active` / `closed`) using an actor-owned,
    /// status-only read-modify-write against the latest on-disk config. Unlike optimistic
    /// mutations, in-memory `funds` and derived `summaries` are only updated after disk
    /// persistence succeeds, and only if no newer config/status mutation superseded this
    /// fund while persistence was in flight. Returns `true` when the transition persisted
    /// and was reconciled into memory.
    @discardableResult
    func setFundStatus(
        fundId: String,
        expected: FundStatus? = nil,
        to status: FundStatus
    ) async -> Bool {
        if isRenaming(fundId: fundId) {
            recordDiskWarning("Wait for the fund rename to finish before changing its status.")
            return false
        }
        guard !isDeleting(fundId: fundId),
              let currentFund = funds.first(where: { $0.id == fundId }) else { return false }
        if let expected, (currentFund.config.status ?? .active) != expected {
            return false
        }

        beginMetadataMutation(for: fundId)
        defer { endMetadataMutation(for: fundId) }
        let mutationToken = reserveConfigMutationToken(for: fundId)
        let expectedRevisionToken = fundRevisionToken(for: fundId)
        beginPersistenceBarrier()
        defer { finishPersistedMutation() }

        let result: FundStatusUpdateResult
        do {
            let storeResult = try await store.updateFundStatus(
                fundId: fundId,
                expected: expected,
                to: status
            )
            switch storeResult {
            case .updated(let committedConfig):
                result = .updated(committedConfig)
            case .statusMismatch(let currentConfig):
                result = .statusMismatch(current: currentConfig)
            case .missing:
                // Re-read after the suspension: a concurrent delete must not be
                // recreated, and a newer local edit must not be overwritten.
                guard !isDeleting(fundId: fundId),
                      latestConfigMutationToken[fundId] == mutationToken,
                      var committedFund = funds.first(where: { $0.id == fundId }) else {
                    return false
                }
                if let expected, (committedFund.config.status ?? .active) != expected {
                    return false
                }
                committedFund.config.status = status
                try await store.writeFund(committedFund)
                result = .updated(committedFund.config)
            }
        } catch {
            recordDiskError(.updatingFundStatus, error, fundIds: [fundId]) { [weak self] in
                await self?.retrySetFundStatus(
                    fundId: fundId,
                    expected: expected,
                    to: status,
                    expectedRevisionToken: expectedRevisionToken,
                    expectedConfigToken: mutationToken
                )
            }
            return false
        }

        switch result {
        case .updated(let committedConfig):
            ICloudSyncMonitor.shared.markLocalWrite()
            guard !isDeleting(fundId: fundId),
                  let idx = funds.firstIndex(where: { $0.id == fundId }),
                  latestConfigMutationToken[fundId] == mutationToken else {
                // A newer mutation superseded this fund while persistence was in flight;
                // preserve the newer in-memory config and status instead of overwriting it.
                return false
            }
            var reconciledConfig = committedConfig
            // Preserve a concurrently patched derived `history_cache` if it landed in
            // memory after our disk read and the committed config did not carry one.
            if reconciledConfig.history_cache == nil,
               let liveCache = funds[idx].config.history_cache {
                reconciledConfig.history_cache = liveCache
            }
            let generation = beginMutation()
            let oldIdentity = AuditFundIdentity(funds[idx])
            funds[idx].config = reconciledConfig
            bumpFundVersion(fundId)
            if AuditFundIdentity(funds[idx]) != oldIdentity {
                invalidateAuditEntries()
            }
            await recomputeCommittedState(generation: generation)
            return true

        case .statusMismatch(let currentConfig):
            // Disk status no longer matched `expected`; reconcile memory with the latest
            // on-disk config only if no newer local mutation has occurred for this fund.
            if !isDeleting(fundId: fundId),
               let idx = funds.firstIndex(where: { $0.id == fundId }),
               latestConfigMutationToken[fundId] == mutationToken,
               funds[idx].config != currentConfig {
                let generation = beginMutation()
                let oldIdentity = AuditFundIdentity(funds[idx])
                funds[idx].config = currentConfig
                bumpFundVersion(fundId)
                if AuditFundIdentity(funds[idx]) != oldIdentity {
                    invalidateAuditEntries()
                }
                await recomputeCommittedState(generation: generation)
            }
            return false

        case .missing:
            return false
        }
    }

    // MARK: - Advanced Tools (Recalculate / Interpolate)

    /// Shared preamble for the destructive advanced-tools operations: resolve the fund,
    /// back it up to disk, then run `operation` with the fund. Returns the operation's
    /// result, or a failure tuple if the fund is missing or the backup fails (so the
    /// caller never mutates data it couldn't back up first).
    private func withBackup(
        fundId: String,
        operation: (FundData) async -> (success: Bool, message: String)
    ) async -> (success: Bool, message: String) {
        if isDeleting(fundId: fundId) {
            recordDeletionInFlightWarning(fundId: fundId)
            return (false, lastDiskWriteError ?? "Wait for \(fundId) to finish deleting before saving changes.")
        }
        guard let fund = fund(byId: fundId) else {
            return (false, "Fund not found")
        }
        let backupDir: URL
        do {
            backupDir = try await store.backupFund(id: fundId)
        } catch {
            return (false, "Backup failed: \(error.localizedDescription)")
        }
        let result = await operation(fund)
        guard result.success else { return result }
        return (true, "\(result.message). Backup saved in \(backupDir.deletingLastPathComponent().lastPathComponent) folder (\(backupDir.lastPathComponent))")
    }

    /// Backup fund, recalculate fund_size for all entries, save to disk.
    func recalculateFund(fundId: String) async -> (success: Bool, message: String) {
        await withBackup(fundId: fundId) { fund in
            let config = fund.config
            let entries = fund.entries
            let recalculated = await Task.detached(priority: .userInitiated) {
                recalculateFundSize(entries: entries, config: config)
            }.value

            guard await replaceEntries(fundId: fundId, entries: recalculated) else {
                return (false, lastDiskWriteError ?? "Couldn't save recalculated entries.")
            }
            return (true, "Recalculated fund_size for \(recalculated.count) entries")
        }
    }

    /// Backup fund, recalculate prices from amount/shares, save to disk.
    func recalculatePrices(fundId: String) async -> (success: Bool, message: String) {
        await withBackup(fundId: fundId) { fund in
            let entries = fund.entries
            let dd = fund.config.dollarDec
            let (updatedEntries, updated) = await Task.detached(priority: .userInitiated) {
                recalculateEntryPrices(entries: entries, dollarDecimals: dd)
            }.value

            if updated > 0 {
                guard await replaceEntries(fundId: fundId, entries: updatedEntries) else {
                    return (false, lastDiskWriteError ?? "Couldn't save recalculated prices.")
                }
            }
            return (true, "Recalculated \(updated) prices (\(entries.count) entries)")
        }
    }

    /// Backup fund, interpolate missing values for a column, save to disk.
    func interpolateFundColumn(fundId: String, column: InterpolatableColumn) async -> (success: Bool, message: String) {
        await withBackup(fundId: fundId) { fund in
            let entries = fund.entries
            let (updatedEntries, result) = await Task.detached(priority: .userInitiated) {
                interpolateColumn(column, entries: entries)
            }.value

            if result.interpolated > 0 {
                guard await replaceEntries(fundId: fundId, entries: updatedEntries) else {
                    return (false, lastDiskWriteError ?? "Couldn't save interpolated values.")
                }
            }
            return (true, "Interpolated \(result.interpolated) \(column.label) values (\(result.knownValues) known of \(result.totalEntries))")
        }
    }

    // MARK: - Recompute Derived State

    /// Holds the result of expensive background computation
    private struct ComputeResult: Sendable {
        let portfolio: PortfolioMetrics
        let summaries: [FundSummary]
        let summaryMap: [String: FundSummary]
        let actionableFunds: [ActionableFund]
        let platforms: [String]
        let freshMetrics: [(FundMetrics, FundState)]
        let freshEntryMetadata: [FundEntryMetadata]
    }

    /// Date of the derived state on screen, or nil before the first recompute.
    private var computedDate: String?
    private var dayChangeObserver: (any NSObjectProtocol)?

    /// Due status, targets, and APY move with the date even when no file changes.
    func refreshForNewDay(today: String = todayString()) async {
        guard isLoaded, let computedDate, computedDate != today else { return }
        await recompute(asOfDate: today)
    }

    private func observeDayChange() {
        guard dayChangeObserver == nil else { return }
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshForNewDay() }
        }
    }

    private func recompute(asOfDate: String? = nil) async {
        await recomputeWith(funds, generation: mutationGeneration, asOfDate: asOfDate)
    }

#if DEBUG
    /// Synchronously populate the store with sample funds and derived state for
    /// SwiftUI `#Preview` rendering. DEBUG-only — never compiled into Release and
    /// never used at runtime. Mirrors the derived-state assignment in `recomputeWith`
    /// but runs inline (no background task) so previews render immediately.
    func seedForPreview(_ sampleFunds: [FundData], asOfDate: String) {
        let perFund = sampleFunds.map { computeFundMetricsForFund($0, asOfDate: asOfDate) }
        let portfolioMetrics = computePortfolioAggregate(sampleFunds, perFundMetrics: perFund)
        let computedSummaries = computeSummariesFromPortfolio(
            funds: sampleFunds,
            portfolio: portfolioMetrics,
            asOfDate: asOfDate
        )
            .sorted { $0.currentValue > $1.currentValue }
        var map: [String: FundSummary] = [:]
        for s in computedSummaries { map[s.fund.id] = s }

        funds = sampleFunds
        portfolio = portfolioMetrics
        summaries = computedSummaries
        summaryMap = map
        actionableFunds = computeActionableFunds(sampleFunds, asOfDate: asOfDate)
        platforms = Array(Set(sampleFunds.map(\.platform))).sorted()
        invalidateAuditEntries()
        isLoaded = true
        isConfigLoaded = true
        loadingPhase = .ready
        publishedSummariesGeneration = mutationGeneration
        revision += 1
    }
#endif

    /// Per-fund metrics, summaries, date bounds, and latest entries are cached by
    /// `(fundId, version, asOfDate)`. Funds whose version and date are unchanged since the last
    /// recompute reuse their cached metrics, summary, entry date bounds, and latest entry — so
    /// appending one entry to one fund only walks that fund's entries, not the entire portfolio's.
    private func recomputeWith(_ snapshot: [FundData], generation: Int? = nil, asOfDate: String? = nil) async {
        let expectedGeneration = generation ?? mutationGeneration
        let today = asOfDate ?? todayString()
        var cachedPerFund: [(FundMetrics, FundState)?] = Array(repeating: nil, count: snapshot.count)
        var cachedSummaries: [FundSummary?] = Array(repeating: nil, count: snapshot.count)
        var cachedMetadata: [FundEntryMetadata?] = Array(repeating: nil, count: snapshot.count)
        var stale: [(index: Int, fundId: String, version: Int)] = []
        stale.reserveCapacity(snapshot.count)
        for (i, fund) in snapshot.enumerated() {
            let version = fundVersions[fund.id, default: 0]
            if let cached = fundMetricsCache[fund.id], cached.version == version, cached.asOfDate == today {
                cachedPerFund[i] = (cached.metrics, cached.state)
                cachedSummaries[i] = cached.summary
                cachedMetadata[i] = FundEntryMetadata(
                    earliestDate: cached.earliestDate,
                    latestDate: cached.latestDate,
                    latestEntry: cached.latestEntry
                )
            } else {
                stale.append((i, fund.id, version))
            }
        }

        let staleIndices = stale.map(\.index)
        let staleFunds = staleIndices.map { snapshot[$0] }
        let cachedPerFundSnapshot = cachedPerFund
        let cachedSummariesSnapshot = cachedSummaries
        let cachedMetadataSnapshot = cachedMetadata
        let result: ComputeResult = await Task.detached(priority: .userInitiated) {
            let fresh = staleFunds.map { computeFundMetricsForFund($0, asOfDate: today) }
            let freshMetadata = staleFunds.map { computeFundEntryMetadata($0) }
            var perFund: [(FundMetrics, FundState)] = []
            perFund.reserveCapacity(snapshot.count)
            var dateBounds: [(earliest: String?, latest: String?)] = []
            dateBounds.reserveCapacity(snapshot.count)
            var latestEntryByFundId: [String: FundEntry] = [:]
            latestEntryByFundId.reserveCapacity(snapshot.count)
            var freshIter = fresh.makeIterator()
            var metadataIter = freshMetadata.makeIterator()
            for i in snapshot.indices {
                let fundId = snapshot[i].id
                if let slot = cachedPerFundSnapshot[i], let metadata = cachedMetadataSnapshot[i] {
                    perFund.append(slot)
                    dateBounds.append((metadata.earliestDate, metadata.latestDate))
                    if let latest = metadata.latestEntry {
                        latestEntryByFundId[fundId] = latest
                    }
                } else if let next = freshIter.next(), let nextMetadata = metadataIter.next() {
                    perFund.append(next)
                    dateBounds.append((nextMetadata.earliestDate, nextMetadata.latestDate))
                    if let latest = nextMetadata.latestEntry {
                        latestEntryByFundId[fundId] = latest
                    }
                }
            }
            let portfolio = computePortfolioAggregate(
                snapshot,
                perFundMetrics: perFund,
                perFundDateBounds: dateBounds,
                latestEntryByFundId: latestEntryByFundId
            )
            let summaries = computeSummariesFromPortfolio(
                funds: snapshot,
                portfolio: portfolio,
                asOfDate: today,
                cachedSummaries: cachedSummariesSnapshot
            )
                .sorted { $0.currentValue > $1.currentValue }
            var map: [String: FundSummary] = [:]
            for s in summaries { map[s.fund.id] = s }
            let actionable = computeActionableFunds(
                snapshot,
                asOfDate: today,
                latestEntryByFundId: latestEntryByFundId
            )
            let platforms = Array(Set(snapshot.map(\.platform))).sorted()
            return ComputeResult(
                portfolio: portfolio,
                summaries: summaries,
                summaryMap: map,
                actionableFunds: actionable,
                platforms: platforms,
                freshMetrics: fresh,
                freshEntryMetadata: freshMetadata
            )
        }.value

        if let beforeApplyingRecompute {
            await beforeApplyingRecompute()
        }

        // A later mutation committed while detached work was running. Its recompute
        // owns the live state, so discard this stale result rather than restoring the
        // older snapshot (and never schedule persistence from it).
        guard isCurrentMutation(expectedGeneration) else { return }

        // Carry forward any `history_cache` patched into `funds` by an earlier
        // `persistHistoryCachesIfNeeded` task while `Task.detached` was running, so
        // published summaries, `fundMetricsCache`, and `funds` remain consistent and
        // we don't schedule a redundant disk write for an already-persisted cache.
        var publishedSummaries = result.summaries
        var publishedSummaryMap = result.summaryMap
        let liveHistoryCaches = Dictionary(
            funds.compactMap { fund -> (String, FundHistoryCache)? in
                guard let cache = fund.config.history_cache else { return nil }
                return (fund.id, cache)
            },
            uniquingKeysWith: { _, last in last }
        )
        if !liveHistoryCaches.isEmpty {
            for idx in publishedSummaries.indices {
                let summary = publishedSummaries[idx]
                guard let liveCache = liveHistoryCaches[summary.fund.id],
                      summary.closedHistoryFingerprint == liveCache.entryFingerprint,
                      summary.fund.config.history_cache != liveCache else { continue }
                let patched = summaryWithPatchedHistoryCache(summary, cache: liveCache)
                publishedSummaries[idx] = patched
                publishedSummaryMap[summary.fund.id] = patched
            }
        }

        // Update per-fund cache with fresh metrics, summaries, date bounds, and latest entries;
        // refresh reused cached summaries (platform cash, share weights, history_cache patches);
        // drop entries for vanished funds.
        var staleIds: Set<String> = []
        staleIds.reserveCapacity(stale.count)
        for (j, entry) in stale.enumerated() {
            let (m, s) = result.freshMetrics[j]
            let metadata = result.freshEntryMetadata[j]
            staleIds.insert(entry.fundId)
            if let summary = publishedSummaryMap[entry.fundId] {
                fundMetricsCache[entry.fundId] = CachedFundMetrics(
                    version: entry.version,
                    asOfDate: today,
                    metrics: m,
                    state: s,
                    summary: summary,
                    earliestDate: metadata.earliestDate,
                    latestDate: metadata.latestDate,
                    latestEntry: metadata.latestEntry
                )
            }
        }
        for (id, summary) in publishedSummaryMap where !staleIds.contains(id) {
            fundMetricsCache[id]?.summary = summary
        }
        let liveIds = Set(snapshot.map(\.id))
        fundMetricsCache = fundMetricsCache.filter { liveIds.contains($0.key) }

        computedDate = today
        lastRecomputeStaleFundCount = stale.count

        // `funds` was committed synchronously before detached work began. Only
        // install derived state here; assigning the captured snapshot would make
        // recompute another authoritative mutation path.
        portfolio = result.portfolio
        summaries = publishedSummaries
        summaryMap = publishedSummaryMap
        actionableFunds = result.actionableFunds
        platforms = result.platforms
        publishedSummariesGeneration = expectedGeneration

        revision += 1

        historyCacheTask?.cancel()
        historyCacheTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.persistHistoryCachesIfNeeded(from: publishedSummaries)
        }

        // Hand the new derived state to registered observers (chart precompute, the
        // debounced services side effects, the macOS dock badge). The store no longer
        // references ChartCache / Services / AppKit directly. Observers own their own
        // debounce + cancellation.
        let context = RecomputeContext(funds: funds, actionableFunds: actionableFunds, fundVersions: fundVersions)
        for observer in recomputeObservers { observer(context) }
    }

    private var deferredICloudRecoveryTask: Task<Void, Never>?
    private var historyCacheTask: Task<Void, Never>?
    private var downloadRetryLoop: Task<Void, Never>?
    private var downloadRequestTask: Task<Void, Never>?

    func retryStartupDownloads() {
        guard startupUsesICloud else { return }
        requestICloudDownloads()
    }

    /// Ask iCloud to download evicted / not-yet-downloaded fund files. Pending funds
    /// join `funds` on the metadata-query reload that follows a completed download.
    private func requestICloudDownloads() {
        guard store.isICloud, downloadRequestTask == nil else { return }
        let store = store
        downloadRequestTask = Task { @MainActor in
            await Task.detached(priority: .utility) {
                store.requestPendingICloudDownloads()
            }.value
            downloadRequestTask = nil
        }
    }

    /// Waits for any in-flight `persistHistoryCachesIfNeeded` task to finish.
    func waitForHistoryCachePersistence() async {
        await historyCacheTask?.value
    }

    private func summaryWithPatchedHistoryCache(_ summary: FundSummary, cache: FundHistoryCache) -> FundSummary {
        var updatedFund = summary.fund
        updatedFund.config.history_cache = cache
        return FundSummary(
            reusing: summary,
            fund: updatedFund,
            metrics: summary.metrics,
            state: summary.state
        )
    }

    private func patchHistoryCaches(_ cachesById: [String: FundHistoryCache]) {
        guard !cachesById.isEmpty else { return }

        var updatedFunds = funds
        var fundsChanged = false
        for idx in updatedFunds.indices {
            let id = updatedFunds[idx].id
            guard let cache = cachesById[id],
                  updatedFunds[idx].config.history_cache != cache else { continue }
            updatedFunds[idx].config.history_cache = cache
            fundsChanged = true
        }

        var updatedSummaries = summaries
        var updatedSummaryMap = summaryMap
        var summariesChanged = false
        var summaryMapChanged = false
        var patchedSummaryIds: Set<String> = []
        patchedSummaryIds.reserveCapacity(cachesById.count)

        for idx in updatedSummaries.indices {
            let id = updatedSummaries[idx].fund.id
            guard let cache = cachesById[id],
                  updatedSummaries[idx].closedHistoryFingerprint == cache.entryFingerprint,
                  updatedSummaries[idx].fund.config.history_cache != cache else { continue }
            let patched = summaryWithPatchedHistoryCache(updatedSummaries[idx], cache: cache)
            updatedSummaries[idx] = patched
            updatedSummaryMap[id] = patched
            patchedSummaryIds.insert(id)
            summariesChanged = true
            summaryMapChanged = true
        }

        var updatedMetricsCache = fundMetricsCache
        var metricsCacheChanged = false
        for (fundId, cache) in cachesById {
            if !patchedSummaryIds.contains(fundId),
               let existing = updatedSummaryMap[fundId],
               existing.closedHistoryFingerprint == cache.entryFingerprint,
               existing.fund.config.history_cache != cache {
                updatedSummaryMap[fundId] = summaryWithPatchedHistoryCache(existing, cache: cache)
                summaryMapChanged = true
            }
            if var cached = updatedMetricsCache[fundId],
               cached.summary.closedHistoryFingerprint == cache.entryFingerprint,
               cached.summary.fund.config.history_cache != cache {
                cached.summary = summaryWithPatchedHistoryCache(cached.summary, cache: cache)
                updatedMetricsCache[fundId] = cached
                metricsCacheChanged = true
            }
        }

        if fundsChanged { funds = updatedFunds }
        if summariesChanged { summaries = updatedSummaries }
        if summaryMapChanged { summaryMap = updatedSummaryMap }
        if metricsCacheChanged { fundMetricsCache = updatedMetricsCache }
    }

    private func persistHistoryCachesIfNeeded(from summaries: [FundSummary]) async {
        var updates: [(fundId: String, cache: FundHistoryCache?)] = []
        var cacheById: [String: FundHistoryCache] = [:]
        var expectedTokens: [String: Int] = [:]
        for summary in summaries where summary.fund.config.status == .closed && !isDeleting(fundId: summary.fund.id) {
            // Reuse the fingerprint computed during FundSummary.buildClosedMetrics — recomputing
            // it here would double the O(n) hashing per recompute and partially offset the cache.
            guard let fingerprint = summary.closedHistoryFingerprint else { continue }
            let current = summary.fund.config.history_cache
            if current?.entryFingerprint == fingerprint, current?.closedMetrics != nil { continue }
            let cache = FundHistoryCache(entryFingerprint: fingerprint, closedMetrics: summary.closedMetrics)
            updates.append((fundId: summary.fund.id, cache: cache))
            cacheById[summary.fund.id] = cache
            expectedTokens[summary.fund.id] = fundRevisionToken(for: summary.fund.id)
        }
        guard !updates.isEmpty, !Task.isCancelled else { return }

        // Suppress iCloud reloads before the batch begins writing so a slow batch cannot
        // exceed ICloudSyncMonitor's 2.0s debounceInterval before local writes are marked.
        onLocalWrite()

        // Run all read-modify-write updates in one actor turn so concurrent edits to other
        // config fields on disk are preserved without K actor hops. Only mutate in-memory
        // state for funds whose disk write actually succeeded (`writtenFundIds`).
        let result = await store.updateHistoryCaches(updates)

        // Track disk writes independently of cancellation and in-memory patching: if bytes
        // hit disk before cancellation or concurrent removal, refresh write suppression so
        // iCloud does not bounce our own writes back as a reload.
        if !result.writtenFundIds.isEmpty {
            onLocalWrite()
        }
        if let firstFailure = result.failures.first {
            let failedIds = result.failures.map(\.fundId)
            let failedUpdates = updates.filter { failedIds.contains($0.fundId) }
            recordDiskError(.persistingHistoryCache, firstFailure.error, fundIds: failedIds) { [weak self] in
                await self?.retryHistoryCacheWrites(
                    failedUpdates,
                    cacheById: cacheById,
                    expectedTokens: expectedTokens
                )
            }
            for failure in result.failures.dropFirst() {
                Self.logger.error("\(DiskWriteOperation.persistingHistoryCache.diagnosticContext, privacy: .public) disk op failed: \(failure.error)")
            }
        }
        guard !Task.isCancelled else { return }

        let writtenCaches = cacheById.filter { result.writtenFundIds.contains($0.key) }
        patchHistoryCaches(writtenCaches)
    }

    private func retrySetFundStatus(
        fundId: String,
        expected: FundStatus?,
        to status: FundStatus,
        expectedRevisionToken: Int,
        expectedConfigToken: Int
    ) async {
        guard !isRenaming(fundId: fundId),
              !isDeleting(fundId: fundId),
              fundRevisionToken(for: fundId) == expectedRevisionToken,
              latestConfigMutationToken[fundId] == expectedConfigToken,
              funds.contains(where: { $0.id == fundId }) else {
            return
        }
        _ = await setFundStatus(fundId: fundId, expected: expected, to: status)
    }

    private func retryHistoryCacheWrites(
        _ updates: [(fundId: String, cache: FundHistoryCache?)],
        cacheById: [String: FundHistoryCache],
        expectedTokens: [String: Int]
    ) async {
        let eligibleUpdates = updates.filter { update in
            !isRenaming(fundId: update.fundId)
                && !isDeleting(fundId: update.fundId)
                && funds.contains(where: { $0.id == update.fundId })
                && expectedTokens[update.fundId] == fundRevisionToken(for: update.fundId)
        }
        guard !eligibleUpdates.isEmpty else { return }
        onLocalWrite()
        let result = await store.updateHistoryCaches(eligibleUpdates)
        if !result.writtenFundIds.isEmpty {
            onLocalWrite()
        }
        if let firstFailure = result.failures.first {
            let failedIds = result.failures.map(\.fundId)
            let remaining = eligibleUpdates.filter { failedIds.contains($0.fundId) }
            recordDiskError(.persistingHistoryCache, firstFailure.error, fundIds: failedIds) { [weak self] in
                await self?.retryHistoryCacheWrites(
                    remaining,
                    cacheById: cacheById,
                    expectedTokens: expectedTokens
                )
            }
        }
        let writtenCaches = cacheById.filter { fundId, _ in
            !isDeleting(fundId: fundId)
                && result.writtenFundIds.contains(fundId)
                && expectedTokens[fundId] == fundRevisionToken(for: fundId)
        }
        patchHistoryCaches(writtenCaches)
    }

    nonisolated static func buildAuditEntries(from funds: [FundData]) -> [AuditEntry] {
        var entries: [AuditEntry] = []
        entries.reserveCapacity(funds.reduce(0) { $0 + $1.entries.count })
        for fund in funds {
            let fundId = fund.id
            let resolvedFundType = fund.config.fund_type ?? .stock
            // Two identical deposits on the same day are still distinct rows.
            for (index, entry) in fund.entries.enumerated() {
                entries.append(AuditEntry(
                    id: "\(fundId)-\(index)",
                    date: entry.date,
                    ticker: fund.ticker,
                    platform: fund.platform,
                    fundId: fundId,
                    value: entry.value,
                    action: entry.action,
                    amount: entry.amount,
                    dividend: entry.dividend,
                    expense: entry.expense,
                    notes: entry.notes,
                    cashInterest: entry.cash_interest,
                    fee: entry.fee,
                    fundType: resolvedFundType
                ))
            }
        }
        return entries.sorted { $0.date > $1.date }
    }
}

/// Observable key capturing every `FundDataStore` state dimension that affects
/// Settings' Storage summary or whether an automatic stats scan should run.
struct SettingsStatsRefreshKey: Equatable, Sendable {
    let revision: Int
    let isLoaded: Bool
    let hasSyncedSummaries: Bool
    let pendingFundCount: Int
    let unreadableFundCount: Int
    let hasReadError: Bool
    let isICloud: Bool
    let isDataTabVisible: Bool

    /// Defer automatic disk scans only during transient in-flight mutations/reloads
    /// on an already-loaded healthy store (e.g. optimistic `appendEntries` revision bump).
    /// When settled, unloaded, or in a `readError` state, preserve disk stats fallback.
    var shouldAutoRefresh: Bool {
        guard isDataTabVisible else { return false }
        if isLoaded && !hasReadError && !hasSyncedSummaries {
            return false
        }
        return true
    }

    @MainActor
    static func make(from store: FundDataStore, isDataTabVisible: Bool = true) -> Self {
        Self(
            revision: store.revision,
            isLoaded: store.isLoaded,
            hasSyncedSummaries: store.hasSyncedSummaries,
            pendingFundCount: store.pendingFundCount,
            unreadableFundCount: store.unreadableFundIds.count,
            hasReadError: store.readError != nil,
            isICloud: store.isICloud,
            isDataTabVisible: isDataTabVisible
        )
    }
}

/// Manages Settings' async disk-stats and test-fund-count refreshes with stale-result fencing.
@MainActor @Observable
final class SettingsStatsRefresher {
    private(set) var fundCount = 0
    private(set) var dataSize = "..."
    private(set) var testFundCount = 0
    private(set) var lastCompletedKey: SettingsStatsRefreshKey?
    private var activeGeneration = 0

    /// Automatic refresh invoked from `.task(id:)`.
    /// Skips transient unsettled states on a loaded healthy store; preserves disk fallback
    /// when unloaded or when `readError` is set.
    func refreshIfNeeded(from store: FundDataStore, isDataTabVisible: Bool = true) async {
        let key = SettingsStatsRefreshKey.make(from: store, isDataTabVisible: isDataTabVisible)
        guard key.shouldAutoRefresh else { return }
        await refresh(from: store, isDataTabVisible: isDataTabVisible)
    }

    /// Explicit refresh invoked after user-initiated data operations (or from `refreshIfNeeded`).
    /// Fences stale async results so an older scan cannot overwrite state after a newer
    /// scan starts or after any observed store/storage key changes mid-scan.
    func refresh(from store: FundDataStore, isDataTabVisible: Bool = true) async {
        guard isDataTabVisible else { return }
        let requestKey = SettingsStatsRefreshKey.make(from: store, isDataTabVisible: isDataTabVisible)
        activeGeneration &+= 1
        let generation = activeGeneration

        let stats = await store.dataStats()
        let testCount = await store.testFundCount()

        guard !Task.isCancelled,
              generation == activeGeneration,
              SettingsStatsRefreshKey.make(from: store, isDataTabVisible: isDataTabVisible) == requestKey else {
            return
        }

        fundCount = stats.fundCount
        dataSize = stats.formattedSize
        testFundCount = testCount
        lastCompletedKey = requestKey
    }
}

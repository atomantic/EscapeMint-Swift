import Foundation
import os
#if os(iOS)
import UIKit
#endif

/// Monitors the iCloud ubiquity container for file changes from other devices
/// and triggers a reload of FundDataStore when changes are detected.
@MainActor @Observable
final class ICloudSyncMonitor {
    static let shared = ICloudSyncMonitor()

    private var query: NSMetadataQuery?
    /// Idempotency guard: set true once observers are registered, reset in `stopMonitoring`.
    /// Prevents a double `startMonitoring()` call from double-registering NotificationCenter
    /// observers (which would fire each selector twice per change).
    private var isMonitoring = false
    private var debounceTask: Task<Void, Never>?
    /// Accumulated scope waiting for the current debounce / write-suppression timer.
    private var pendingDebouncedScope: ReloadScope?
    /// Serializes reloads. A request that arrives mid-reload merges into one follow-up
    /// instead of being dropped, so changes that landed after the running reload read
    /// its files are still picked up.
    private let reloads: ReloadCoalescer
    private let isICloudEnabled: () -> Bool
    private let startQuery: (NSMetadataQuery) -> Bool
    private var lastWriteDate = Date.distantPast
    private static let logger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "ICloudSync")

    /// Minimum interval between reloads to avoid thrashing during bulk sync
    private let debounceInterval: TimeInterval = 2.0

    /// Window after a local write during which we suppress reload from our own iCloud changes
    private let writeSuppressionWindow: TimeInterval = 5.0

    private(set) var isSyncing = false
    /// Non-nil when live iCloud metadata monitoring failed to start.
    private(set) var monitoringError: String?
    /// Completion or error message from the most recent manual sync triggered via `syncNowWithStatus()`.
    var lastManualSyncMessage: String?

    private init() {
        self.isICloudEnabled = { FundStore.shared.isICloud }
        self.startQuery = { $0.start() }
        self.reloads = ReloadCoalescer { scope in
            await FundDataStore.shared.reload(fundIds: scope.fundIds)
        }
    }

    /// Test-only initializer: injects seams so monitoring failures and retries can be
    /// verified without touching live iCloud or the production store.
    init(
        isICloudEnabled: @escaping () -> Bool,
        startQuery: @escaping (NSMetadataQuery) -> Bool,
        reload: @escaping @MainActor (ReloadScope) async -> Void = { _ in }
    ) {
        self.isICloudEnabled = isICloudEnabled
        self.startQuery = startQuery
        self.reloads = ReloadCoalescer(reload: reload)
    }

    /// Start monitoring iCloud container for changes. Call once after initial load.
    func startMonitoring() {
        guard isICloudEnabled() else {
            monitoringError = nil
            Self.logger.info("☁️ not using iCloud, skipping sync monitor")
            return
        }
        guard !isMonitoring, query == nil else { return }
        isMonitoring = true
        monitoringError = nil

        let metadataQuery = NSMetadataQuery()
        metadataQuery.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        metadataQuery.predicate = NSPredicate(format: "%K LIKE '*.tsv' OR %K LIKE '*.json'",
                                               NSMetadataItemFSNameKey, NSMetadataItemFSNameKey)

        NotificationCenter.default.addObserver(
            self, selector: #selector(queryDidUpdate),
            name: .NSMetadataQueryDidUpdate, object: metadataQuery
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(queryDidFinishGathering),
            name: .NSMetadataQueryDidFinishGathering, object: metadataQuery
        )
        // iOS can be suspended and miss metadata updates, so reload on foreground.
        // A running Mac app is covered by the live query, and observing
        // `willBecomeActiveNotification` would reload on every Cmd-Tab.
        #if os(iOS)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
        #endif

        guard startQuery(metadataQuery) else {
            stopMonitoring()
            monitoringError = "iCloud automatic sync couldn’t start. Retry or sync manually."
            Self.logger.error("Could not start iCloud monitoring")
            return
        }
        query = metadataQuery
        monitoringError = nil
        Self.logger.info("☁️ iCloud sync monitor started")
    }

    /// Retry starting live iCloud monitoring after a previous startup failure.
    func retryMonitoring() {
        startMonitoring()
    }

    func stopMonitoring() {
        query?.stop()
        query = nil
        debounceTask?.cancel()
        debounceTask = nil
        pendingDebouncedScope = nil
        // swiftlint:disable:next notification_center_detachment
        NotificationCenter.default.removeObserver(self)
        isMonitoring = false
    }

    /// Manual sync — force full reload from disk (iCloud files)
    func syncNow() async {
        Self.logger.info("☁️ manual sync triggered")
        debounceTask?.cancel()
        debounceTask = nil
        pendingDebouncedScope = nil
        isSyncing = true
        await reloads.request(.full)
        // Another reload may have started while we waited; it owns the flag then.
        isSyncing = reloads.isBusy
    }

    /// Computes user-facing status feedback for a manual sync run.
    /// Shared across Settings, the macOS sidebar button, and the Refresh menu command.
    nonisolated static func manualSyncStatusMessage(
        readError: String?,
        unreadableFundCount: Int,
        pendingFundCount: Int,
        isICloud: Bool = true
    ) -> String {
        if let error = readError {
            return error
        } else if unreadableFundCount > 0 {
            return "Some fund files are damaged and couldn’t be read. See the dashboard for their names."
        } else if pendingFundCount > 0 {
            return "Some files are still unavailable. Sync again after they download."
        } else {
            return isICloud ? "Portfolio refreshed from iCloud Drive" : "Portfolio refreshed"
        }
    }

    /// Runs a manual sync and records the completion or error message for UI toast feedback.
    @discardableResult
    func syncNowWithStatus(store: FundDataStore = .shared) async -> String {
        lastManualSyncMessage = nil
        await syncNow()
        let message = Self.manualSyncStatusMessage(
            readError: store.readError,
            unreadableFundCount: store.unreadableFundIds.count,
            pendingFundCount: store.pendingFundCount,
            isICloud: store.isICloud
        )
        lastManualSyncMessage = message
        return message
    }

    @objc private func queryDidFinishGathering(_ notification: Notification) {
        Self.logger.info("☁️ initial iCloud gather complete")
        // Metadata can precede the directory listing on a new device.
        let results = query?.results
        let requestedDownloads = requestDownloads(results)
        let gatheredItems = results as? [NSMetadataItem]
        let hasUnexpectedResultShape = results != nil && gatheredItems == nil
        let gatheredURLs: [URL?] = gatheredItems?.map {
            $0.value(forAttribute: NSMetadataItemURLKey) as? URL
        } ?? []
        let dataStore = FundDataStore.shared
        let shouldReload = hasUnexpectedResultShape || Self.shouldScheduleReloadAfterGathering(
            gatheredURLs: gatheredURLs,
            in: FundStore.shared.fundsDirectory,
            requestedDownloadCount: requestedDownloads,
            isStoreLoaded: dataStore.isLoaded,
            loadedFundIds: Set(dataStore.funds.map(\.id)),
            pendingFundIds: dataStore.pendingFundIds,
            hasReadError: dataStore.readError != nil
        )
        guard shouldReload else {
            Self.logger.info("☁️ initial iCloud gather matches loaded portfolio, skipping redundant reload")
            return
        }
        scheduleReload(.full)
    }

    @objc private func queryDidUpdate(_ notification: Notification) {
        let added = notification.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [Any]
        let changed = notification.userInfo?[NSMetadataQueryUpdateChangedItemsKey] as? [Any]
        let removed = notification.userInfo?[NSMetadataQueryUpdateRemovedItemsKey] as? [Any]

        _ = requestDownloads(added)

        let allItems: [NSMetadataItem] = [added, changed, removed]
            .compactMap { $0 as? [NSMetadataItem] }
            .flatMap { $0 }

        let scope: ReloadScope
        if allItems.isEmpty {
            scope = .full
        } else {
            let urls = allItems.map { $0.value(forAttribute: NSMetadataItemURLKey) as? URL }
            scope = Self.reloadScope(for: urls, in: FundStore.shared.fundsDirectory)
        }

        Self.logger.info("☁️ iCloud files changed, scheduling reload")
        scheduleReload(scope)
    }

    private nonisolated static func normalizedDirectoryPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    @discardableResult
    private func requestDownloads(_ results: [Any]?) -> Int {
        guard let items = results as? [NSMetadataItem] else { return 0 }
        let directoryPath = Self.normalizedDirectoryPath(FundStore.shared.fundsDirectory)
        let urls = items.compactMap { item -> URL? in
            guard let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String,
                  status == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  Self.normalizedDirectoryPath(url.deletingLastPathComponent()) == directoryPath,
                  let logicalURL = FundStore.fundFileURL(for: url) else { return nil }
            return logicalURL
        }
        guard !urls.isEmpty else { return 0 }
        Task.detached(priority: .utility) {
            for url in urls { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
        }
        return urls.count
    }

    @objc private func appDidEnterForeground(_ notification: Notification) {
        Self.logger.info("☁️ app foregrounded — scheduling proactive iCloud sync")
        scheduleReload(.full)
    }

    /// Extract a safe fund ID from a file URL inside `fundsDirectory`, normalizing
    /// legacy `.name.tsv.icloud` / `.name.json.icloud` placeholder names via
    /// `FundStore.fundFileURL(for:)`.
    nonisolated static func fundID(from url: URL, in fundsDirectory: URL) -> String? {
        let directoryPath = normalizedDirectoryPath(fundsDirectory)
        guard normalizedDirectoryPath(url.deletingLastPathComponent()) == directoryPath else {
            return nil
        }
        guard let logicalURL = FundStore.fundFileURL(for: url) else {
            return nil
        }
        let id = logicalURL.deletingPathExtension().lastPathComponent
        return FundStore.isSafeFundID(id) ? id : nil
    }

    /// Map metadata item URLs from a `queryDidUpdate` notification to a `ReloadScope`.
    /// Escalates to `.full` when the update is unattributed, contains an unmappable
    /// file inside `fundsDirectory`, or yields no mappable fund IDs.
    nonisolated static func reloadScope(for urls: [URL?], in fundsDirectory: URL) -> ReloadScope {
        let directoryPath = normalizedDirectoryPath(fundsDirectory)
        var ids: Set<String> = []
        for maybeURL in urls {
            guard let url = maybeURL else { return .full }
            guard normalizedDirectoryPath(url.deletingLastPathComponent()) == directoryPath else {
                continue
            }
            guard let id = fundID(from: url, in: fundsDirectory) else { return .full }
            ids.insert(id)
        }
        return ids.isEmpty ? .full : .targeted(ids)
    }

    /// Decide whether `queryDidFinishGathering` should schedule a reconciliation reload.
    /// Returns `false` when startup already loaded every gathered fund with no pending
    /// or unavailable IDs, no read error, and no downloads requested.
    nonisolated static func shouldScheduleReloadAfterGathering(
        gatheredURLs: [URL?],
        in fundsDirectory: URL,
        requestedDownloadCount: Int,
        isStoreLoaded: Bool,
        loadedFundIds: Set<String>,
        pendingFundIds: Set<String>,
        hasReadError: Bool = false
    ) -> Bool {
        guard isStoreLoaded, !hasReadError, pendingFundIds.isEmpty, requestedDownloadCount == 0 else {
            return true
        }
        let directoryPath = normalizedDirectoryPath(fundsDirectory)
        var gatheredIds: Set<String> = []
        for maybeURL in gatheredURLs {
            guard let url = maybeURL else { return true }
            guard normalizedDirectoryPath(url.deletingLastPathComponent()) == directoryPath else {
                continue
            }
            guard let id = fundID(from: url, in: fundsDirectory) else { return true }
            gatheredIds.insert(id)
        }
        return gatheredIds != loadedFundIds
    }

    /// Returns how long reconciliation should remain deferred after a local write.
    /// Kept as a pure calculation so the boundary behavior can be tested without
    /// waiting on a real metadata query or wall-clock timer.
    static func remainingWriteSuppressionInterval(
        lastWriteDate: Date,
        now: Date,
        window: TimeInterval
    ) -> TimeInterval {
        max(0, window - now.timeIntervalSince(lastWriteDate))
    }

    private func scheduleReload(_ scope: ReloadScope = .full) {
        let normalized = scope.normalized
        pendingDebouncedScope = pendingDebouncedScope.map { $0.merged(with: normalized) } ?? normalized
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(debounceInterval))
            guard !Task.isCancelled else { return }

            // A metadata notification can describe a remote change even when a local
            // write happened recently. Defer instead of dropping the notification,
            // and re-check after sleeping in case another local write extended the
            // suppression window while this task was waiting.
            while true {
                let remaining = Self.remainingWriteSuppressionInterval(
                    lastWriteDate: lastWriteDate,
                    now: Date(),
                    window: writeSuppressionWindow
                )
                guard remaining > 0 else { break }
                Self.logger.info("☁️ deferring reload for \(String(format: "%.1f", remaining))s after local write")
                do {
                    try await Task.sleep(for: .seconds(remaining))
                } catch {
                    return
                }
            }

            guard let scopeToRun = pendingDebouncedScope else { return }
            pendingDebouncedScope = nil
            isSyncing = true
            Self.logger.info("☁️ reloading from iCloud changes")
            await reloads.request(scopeToRun)
            isSyncing = reloads.isBusy
        }
    }

    /// Call after local writes to suppress reload from our own iCloud changes
    func markLocalWrite() {
        lastWriteDate = Date()
    }
}

/// Scope of a coalesced reload request: either a specific set of fund IDs or a full directory scan.
enum ReloadScope: Equatable, Sendable {
    case targeted(Set<String>)
    case full

    /// Empty targeted sets escalate to a full reload so no unattributed update is dropped.
    var normalized: ReloadScope {
        switch self {
        case .full: .full
        case .targeted(let ids): ids.isEmpty ? .full : .targeted(ids)
        }
    }

    /// `nil` for a full reload, or the non-empty set of fund IDs for a targeted reload.
    var fundIds: Set<String>? {
        switch self {
        case .full: nil
        case .targeted(let ids): ids.isEmpty ? nil : ids
        }
    }

    /// Merge two scopes: targeted + targeted = union; anything + full (or empty) = full.
    func merged(with other: ReloadScope) -> ReloadScope {
        switch (normalized, other.normalized) {
        case (.full, _), (_, .full):
            return .full
        case (.targeted(let lhs), .targeted(let rhs)):
            return .targeted(lhs.union(rhs))
        }
    }
}

/// Runs `reload` one at a time. Requests that arrive while a reload is running
/// merge into a single queued follow-up scope (unioning targeted fund IDs and
/// escalating to `.full` whenever a full reload arrives). The follow-up runs in
/// the loop's own task, so cancelling a debounce task can't drop it.
@MainActor
final class ReloadCoalescer {
    private let reload: @MainActor (ReloadScope) async -> Void
    private var loopTask: Task<Void, Never>?
    private var pendingScope: ReloadScope?

    /// True from the start of a reload until no reload is running or queued.
    var isBusy: Bool { loopTask != nil }

    init(reload: @escaping @MainActor (ReloadScope) async -> Void) {
        self.reload = reload
    }

    convenience init(reload: @escaping @MainActor () async -> Void) {
        self.init { _ in await reload() }
    }

    /// Starts a reload if idle, otherwise merges `scope` into the single queued
    /// follow-up. Returns once the loop is idle, including any follow-up it ran.
    func request(_ scope: ReloadScope = .full) async {
        let normalized = scope.normalized
        if let loopTask {
            pendingScope = pendingScope.map { $0.merged(with: normalized) } ?? normalized
            await loopTask.value
            return
        }
        pendingScope = normalized
        let task = Task { @MainActor in
            while let nextScope = pendingScope {
                pendingScope = nil
                await reload(nextScope)
            }
            loopTask = nil
        }
        loopTask = task
        await task.value
    }
}

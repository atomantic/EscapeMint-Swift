import Foundation
import os
#if os(iOS)
import UIKit
#else
import AppKit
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
    /// Serializes reloads. A request that arrives mid-reload queues one follow-up
    /// instead of being dropped, so changes that landed after the running reload read
    /// its files are still picked up.
    private let reloads = ReloadCoalescer { await FundDataStore.shared.reload() }
    private var lastWriteDate = Date.distantPast
    private static let logger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "ICloudSync")

    /// Minimum interval between reloads to avoid thrashing during bulk sync
    private let debounceInterval: TimeInterval = 2.0

    /// Window after a local write during which we suppress reload from our own iCloud changes
    private let writeSuppressionWindow: TimeInterval = 5.0

    private(set) var isSyncing = false

    private init() {}

    /// Start monitoring iCloud container for changes. Call once after initial load.
    func startMonitoring() {
        guard FundStore.shared.isICloud else {
            Self.logger.info("☁️ not using iCloud, skipping sync monitor")
            return
        }
        guard !isMonitoring, query == nil else { return }
        isMonitoring = true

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

        guard metadataQuery.start() else {
            stopMonitoring()
            Self.logger.error("Could not start iCloud monitoring")
            return
        }
        query = metadataQuery
        Self.logger.info("☁️ iCloud sync monitor started")
    }

    func stopMonitoring() {
        query?.stop()
        query = nil
        debounceTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        isMonitoring = false
    }

    /// Manual sync — force reload from disk (iCloud files)
    func syncNow() async {
        Self.logger.info("☁️ manual sync triggered")
        isSyncing = true
        await reloads.request()
        // Another reload may have started while we waited; it owns the flag then.
        isSyncing = reloads.isBusy
    }

    @objc private func queryDidFinishGathering(_ notification: Notification) {
        Self.logger.info("☁️ initial iCloud gather complete")
        // Metadata can precede the directory listing on a new device.
        requestDownloads(query?.results)
        scheduleReload()
    }

    @objc private func queryDidUpdate(_ notification: Notification) {
        Self.logger.info("☁️ iCloud files changed, scheduling reload")
        requestDownloads(notification.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [Any])
        scheduleReload()
    }

    private func requestDownloads(_ results: [Any]?) {
        guard let items = results as? [NSMetadataItem] else { return }
        let directory = FundStore.shared.fundsDirectory.standardizedFileURL
        let urls = items.compactMap { item -> URL? in
            guard let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String,
                  status == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.deletingLastPathComponent().standardizedFileURL.path == directory.path else { return nil }
            return url
        }
        guard !urls.isEmpty else { return }
        Task.detached(priority: .utility) {
            for url in urls { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
        }
    }

    @objc private func appDidEnterForeground(_ notification: Notification) {
        Self.logger.info("☁️ app foregrounded — scheduling proactive iCloud sync")
        scheduleReload()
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

    private func scheduleReload() {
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

            isSyncing = true
            Self.logger.info("☁️ reloading from iCloud changes")
            await reloads.request()
            isSyncing = reloads.isBusy
        }
    }

    /// Call after local writes to suppress reload from our own iCloud changes
    func markLocalWrite() {
        lastWriteDate = Date()
    }
}

/// Runs `reload` one at a time. A request that arrives while a reload is running
/// sets a single follow-up flag, and the running loop starts one more reload when
/// the current one finishes. Any number of requests during one run collapse into
/// one follow-up. The follow-up runs in the loop's own task, so cancelling a
/// debounce task can't drop it.
@MainActor
final class ReloadCoalescer {
    private let reload: @MainActor () async -> Void
    private var loopTask: Task<Void, Never>?
    private var followUpRequested = false

    /// True from the start of a reload until no reload is running or queued.
    var isBusy: Bool { loopTask != nil }

    init(reload: @escaping @MainActor () async -> Void) {
        self.reload = reload
    }

    /// Starts a reload if idle, otherwise queues one follow-up. Returns once the
    /// loop is idle, including any follow-up it ran.
    func request() async {
        if let loopTask {
            followUpRequested = true
            await loopTask.value
            return
        }
        let task = Task { @MainActor in
            repeat {
                followUpRequested = false
                await reload()
            } while followUpRequested
            loopTask = nil
        }
        loopTask = task
        await task.value
    }
}

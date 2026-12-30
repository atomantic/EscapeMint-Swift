import Foundation
import os
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Writes a summary snapshot to the App Group container for the widget extension to read.
@MainActor
final class WidgetDataProvider {
    static let shared = WidgetDataProvider()
    private nonisolated static let logger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "WidgetData")

    /// Wraps an optional `UserDefaults` for transfer onto `Worker.writeQueue`.
    /// `UserDefaults` is documented as thread-safe by Apple Foundation, though
    /// not yet marked `Sendable` in the SDK.
    private struct UncheckedDefaultsBox: @unchecked Sendable {
        let value: UserDefaults?
    }

    /// Identifies the snapshot container directory so repeated lock redactions
    /// for an already-redacted container can be skipped.
    private enum ContainerKey: Equatable {
        case appGroup
        case custom(URL)

        init(_ url: URL?) {
            if let url {
                self = .custom(url)
            } else {
                self = .appGroup
            }
        }
    }

    /// Serial background worker owning generation tracking, lock state, content
    /// deduplication, and off-MainActor disk I/O. Kept outside `@MainActor` so
    /// background closures never cross actor isolation in Swift 6.
    private final class Worker: @unchecked Sendable {
        private let writeQueue = DispatchQueue(
            label: "net.shadowpuppet.EscapeMint.widget-snapshot",
            qos: .utility
        )
        /// Protects `generation`, `lockRevision`, `isLocked`, `authoritativelyLocked`,
        /// `defaultsUnavailableFailClosed`, `lastWritten`, and `redactedContainer`.
        /// Filesystem writes and lock redactions are serialized by `writeQueue`.
        private let stateLock = NSLock()

        private var generation: UInt64 = 0
        private var lockRevision: UInt64 = 0
        private var isLocked = false
        private var authoritativelyLocked = false
        private var defaultsUnavailableFailClosed = false
        private var lastWritten: (containerKey: URL?, snapshot: WidgetSnapshot)?
        private var redactedContainer: ContainerKey?

        private let onWorkerStart: (@Sendable () -> Void)?
        private let onDiskWrite: (@Sendable () -> Void)?
        private let onRedaction: (@Sendable () -> Void)?
        private let defaultsProvider: (@Sendable () -> UserDefaults?)?

        init(
            onWorkerStart: (@Sendable () -> Void)? = nil,
            onDiskWrite: (@Sendable () -> Void)? = nil,
            onRedaction: (@Sendable () -> Void)? = nil,
            defaultsProvider: (@Sendable () -> UserDefaults?)? = nil
        ) {
            self.onWorkerStart = onWorkerStart
            self.onDiskWrite = onDiskWrite
            self.onRedaction = onRedaction
            self.defaultsProvider = defaultsProvider
        }

        private func resolveDefaults(_ explicitDefaults: UserDefaults?) -> UserDefaults? {
            if let explicitDefaults {
                return explicitDefaults
            }
            if let defaultsProvider {
                return defaultsProvider()
            }
            return UserDefaults(suiteName: WidgetSnapshotTransport.appGroupIdentifier)
        }

        func setExternalPortfolioAccessLocked(
            _ locked: Bool,
            containerURL: URL?,
            defaults: UserDefaults?
        ) {
            if locked {
                // Revoke cross-process authorization synchronously before returning so the
                // widget/App Intents extension immediately denies access even if `writeQueue`
                // is stalled in an in-flight disk write. Serializing `lockRevision` and
                // `UserDefaults` writes under `stateLock` also prevents a queued older unlock
                // from overwriting this newer lock state.
                let resolvedDefaults = resolveDefaults(defaults)
                let containerKey = ContainerKey(containerURL)
                let shouldRemove: Bool = stateLock.withLock {
                    lockRevision &+= 1
                    authoritativelyLocked = true
                    resolvedDefaults?.set(true, forKey: AppStorageKeys.externalPortfolioLocked)
                    if isLocked && redactedContainer == containerKey {
                        return false
                    }
                    generation &+= 1
                    isLocked = true
                    lastWritten = nil
                    redactedContainer = containerKey
                    return true
                }

                if resolvedDefaults == nil {
                    WidgetDataProvider.logger.error("App Group defaults unavailable — leaving external portfolio access locked")
                }

                if shouldRemove {
                    enqueueSnapshotRemoval(containerURL: containerURL, containerKey: containerKey)
                }
                return
            }

            let revision: UInt64 = stateLock.withLock {
                lockRevision &+= 1
                authoritativelyLocked = false
                return lockRevision
            }

            let defaultsBox = UncheckedDefaultsBox(value: defaults)
            writeQueue.async { [weak self] in
                guard let self else { return }
                let isLatest: Bool = self.stateLock.withLock {
                    self.lockRevision == revision
                }
                guard isLatest else { return }

                guard let resolvedDefaults = self.resolveDefaults(defaultsBox.value) else {
                    WidgetDataProvider.logger.error("App Group defaults unavailable — leaving external portfolio access locked")
                    self.stateLock.withLock {
                        guard self.lockRevision == revision else { return }
                        self.isLocked = true
                        self.defaultsUnavailableFailClosed = true
                        self.generation &+= 1
                    }
                    return
                }

                self.stateLock.withLock {
                    guard self.lockRevision == revision else { return }
                    resolvedDefaults.set(false, forKey: AppStorageKeys.externalPortfolioLocked)
                    self.isLocked = false
                    self.defaultsUnavailableFailClosed = false
                    self.redactedContainer = nil
                }
            }
        }

        func invalidateAndRemove(containerURL: URL?, markLocked: Bool) {
            let containerKey = ContainerKey(containerURL)
            let shouldRemove: Bool = stateLock.withLock {
                if markLocked && isLocked && redactedContainer == containerKey {
                    return false
                }
                generation &+= 1
                if markLocked {
                    isLocked = true
                }
                lastWritten = nil
                redactedContainer = containerKey
                return true
            }

            guard shouldRemove else { return }
            enqueueSnapshotRemoval(containerURL: containerURL, containerKey: containerKey)
        }

        private func enqueueSnapshotRemoval(containerURL: URL?, containerKey: ContainerKey) {
            writeQueue.async { [weak self] in
                guard let self else { return }
                let didRedact = self.removeSnapshotFile(containerURL: containerURL)
                if !didRedact {
                    self.stateLock.withLock {
                        if self.redactedContainer == containerKey {
                            self.redactedContainer = nil
                        }
                    }
                }
            }
        }

        /// Caller must hold `stateLock`.
        private func shouldSkipWrite(
            for snapshot: WidgetSnapshot,
            containerURL: URL?,
            calendar: Calendar
        ) -> Bool {
            guard let last = lastWritten,
                  last.containerKey == containerURL,
                  last.snapshot.hasSameContent(as: snapshot) else {
                return false
            }
            return calendar.isDate(last.snapshot.updatedAt, inSameDayAs: snapshot.updatedAt)
        }

        func scheduleWrite(snapshot: WidgetSnapshot, containerURL: URL?, calendar: Calendar) {
            let jobGeneration: UInt64? = stateLock.withLock {
                if authoritativelyLocked || defaultsUnavailableFailClosed {
                    return nil
                }
                if shouldSkipWrite(for: snapshot, containerURL: containerURL, calendar: calendar) {
                    return nil
                }
                generation &+= 1
                isLocked = false
                redactedContainer = nil
                return generation
            }

            guard let jobGeneration else { return }

            writeQueue.async { [weak self] in
                self?.performWrite(
                    snapshot: snapshot,
                    containerURL: containerURL,
                    calendar: calendar,
                    generation: jobGeneration
                )
            }
        }

        func flush() async {
            await withCheckedContinuation { continuation in
                writeQueue.async {
                    continuation.resume()
                }
            }
        }

        private func isCurrent(_ jobGeneration: UInt64) -> Bool {
            stateLock.withLock {
                !isLocked && !authoritativelyLocked && !defaultsUnavailableFailClosed && generation == jobGeneration
            }
        }

        private func performWrite(
            snapshot: WidgetSnapshot,
            containerURL: URL?,
            calendar: Calendar,
            generation jobGeneration: UInt64
        ) {
            onWorkerStart?()
            guard isCurrent(jobGeneration) else { return }

            guard let resolvedContainer = containerURL ?? FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: WidgetSnapshotTransport.appGroupIdentifier
            ) else {
                WidgetDataProvider.logger.error("⚠️ App Group container unavailable — widget data cannot be shared")
                return
            }

            let alreadyWritten = stateLock.withLock {
                shouldSkipWrite(for: snapshot, containerURL: containerURL, calendar: calendar)
            }
            guard !alreadyWritten else { return }

            let data: Data
            do {
                data = try JSONEncoder().encode(snapshot)
            } catch {
                WidgetDataProvider.logger.error("Failed to write widget snapshot: \(error.localizedDescription)")
                return
            }

            let fileURL = resolvedContainer.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
            guard isCurrent(jobGeneration) else { return }
            let didWrite: Bool
            do {
                try data.write(to: fileURL, options: .atomic)
                // Widget extensions cannot read `.complete` files when the device is locked.
                // `.completeUntilFirstUserAuthentication` lets the widget keep rendering after
                // first unlock while still protecting the snapshot at rest.
                // If the attribute call fails (unexpected container behavior / filesystem error),
                // log it — the snapshot is still written, but its protection class defaulted to
                // `.none` and that's an operational concern worth surfacing.
                #if os(iOS)
                do {
                    try FileManager.default.setAttributes(
                        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                        ofItemAtPath: fileURL.path(percentEncoded: false)
                    )
                } catch {
                    WidgetDataProvider.logger.warning("Failed to apply file protection to widget snapshot: \(error.localizedDescription, privacy: .public)")
                }
                #endif
                onDiskWrite?()
                stateLock.withLock {
                    if !isLocked && !authoritativelyLocked && !defaultsUnavailableFailClosed && generation == jobGeneration {
                        lastWritten = (containerKey: containerURL, snapshot: snapshot)
                    }
                }
                didWrite = true
            } catch {
                WidgetDataProvider.logger.error("Failed to write widget snapshot: \(error.localizedDescription)")
                didWrite = false
            }

            if didWrite && isCurrent(jobGeneration) {
                #if canImport(WidgetKit)
                WidgetCenter.shared.reloadAllTimelines()
                #endif
            }
        }

        private func removeSnapshotFile(containerURL: URL?) -> Bool {
            onRedaction?()
            guard let resolvedContainer = containerURL ?? FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: WidgetSnapshotTransport.appGroupIdentifier
            ) else {
                return false
            }

            let fileURL = resolvedContainer.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
            var didRedact = true
            do {
                if FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) {
                    try FileManager.default.removeItem(at: fileURL)
                }
            } catch {
                WidgetDataProvider.logger.error("Failed to remove protected widget snapshot: \(error.localizedDescription)")
                // If removal was rejected, replace the file with an intentionally
                // undecodable payload. The widget then enters its no-data state
                // instead of rendering the prior value-bearing snapshot.
                do {
                    try Data().write(to: fileURL, options: .atomic)
                } catch {
                    WidgetDataProvider.logger.error("Failed to redact protected widget snapshot: \(error.localizedDescription)")
                    didRedact = false
                }
            }

            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
            return didRedact
        }
    }

    private let worker: Worker

    private convenience init() {
        self.init(onWorkerStart: nil, onDiskWrite: nil, onRedaction: nil, defaultsProvider: nil)
    }

    /// Test-injectable initializer for isolated concurrency and disk-I/O tests.
    init(
        onWorkerStart: (@Sendable () -> Void)? = nil,
        onDiskWrite: (@Sendable () -> Void)? = nil,
        onRedaction: (@Sendable () -> Void)? = nil,
        defaultsProvider: (@Sendable () -> UserDefaults?)? = nil
    ) {
        self.worker = Worker(
            onWorkerStart: onWorkerStart,
            onDiskWrite: onDiskWrite,
            onRedaction: onRedaction,
            defaultsProvider: defaultsProvider
        )
    }

    /// Awaits completion of all queued background snapshot writes and redactions. Exposed for tests.
    func flush() async {
        await worker.flush()
    }

    /// Revokes or grants extension access. When access is revoked the cross-process
    /// lock flag and in-memory generation are updated synchronously before returning
    /// (independent of any stalled writer), while snapshot file removal and timeline
    /// reloads run asynchronously on the worker queue.
    func setExternalPortfolioAccessLocked(
        _ locked: Bool,
        containerURL: URL? = nil,
        defaults: UserDefaults? = nil
    ) {
        worker.setExternalPortfolioAccessLocked(locked, containerURL: containerURL, defaults: defaults)
    }

    /// Write current portfolio state to the shared container. Dependencies can
    /// be injected to verify startup behavior without touching the App Group.
    func updateSnapshot(
        store: FundDataStore = .shared,
        dismissedAlerts: DismissedAlertsStore = .shared,
        containerURL: URL? = nil,
        externalAccessIsLocked: Bool = WidgetSnapshotTransport.externalPortfolioAccessIsLocked,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        guard !externalAccessIsLocked else {
            // Never leave an old value-bearing file behind while a biometric
            // lock is active. This also reloads widgets to their empty state.
            worker.invalidateAndRemove(containerURL: containerURL, markLocked: true)
            return
        }

        // Preserve the last complete snapshot until entries and derived metrics
        // are ready, including when disabling protection during progressive load.
        guard store.isLoaded, store.loadingPhase == .ready else { return }

        let dismissedIds = dismissedAlerts.dismissedIds
        let activeActionable = store.actionableFunds.filter {
            !isTestPlatform($0.fund.platform) && !dismissedIds.contains($0.id)
        }
        let actionableIds = Set(activeActionable.map(\.id))

        var totalValue = 0.0
        var totalStartInput = 0.0
        var totalRealizedGains = 0.0
        var totalUnrealizedGains = 0.0
        var activeFunds = 0
        var closedFunds = 0
        var activeFundSnapshots: [WidgetFundSnapshot] = []

        for summary in store.summaries where !isTestPlatform(summary.fund.platform) {
            let fm = summary.metrics
            totalValue += fm.currentValue
            totalStartInput += fm.startInput
            totalRealizedGains += fm.realizedGains
            totalUnrealizedGains += fm.unrealizedGains

            if fm.status == .closed {
                closedFunds += 1
            } else {
                activeFunds += 1
                activeFundSnapshots.append(
                    WidgetFundSnapshot(
                        fundId: summary.fund.id,
                        ticker: summary.fund.ticker.uppercased(),
                        platform: summary.fund.platform.capitalized,
                        value: summary.currentValue,
                        gainPct: fm.gainPct * 100,
                        isDueForAction: actionableIds.contains(summary.fund.id),
                        recommendedAction: summary.recommendation?.action.rawValue,
                        recommendedAmount: summary.recommendation?.amount
                    )
                )
            }
        }

        let totalGainUsd = totalRealizedGains + totalUnrealizedGains
        let totalGainPct = totalStartInput > 0 ? (totalValue / totalStartInput - 1.0) * 100 : 0

        let topPerformer = activeFundSnapshots.max { lhs, rhs in
            if lhs.gainPct == rhs.gainPct { return lhs.value < rhs.value }
            return lhs.gainPct < rhs.gainPct
        }

        let topFunds = Array(
            activeFundSnapshots
                .sorted { $0.isDueForAction && !$1.isDueForAction }
                .prefix(7)
        )

        let snapshot = WidgetSnapshot(
            totalValue: totalValue,
            totalGainUsd: totalGainUsd,
            totalGainPct: totalGainPct,
            activeFunds: activeFunds,
            totalFunds: activeFunds + closedFunds,
            actionableCount: activeActionable.count,
            topFunds: topFunds,
            topPerformer: topPerformer,
            updatedAt: now
        )

        worker.scheduleWrite(snapshot: snapshot, containerURL: containerURL, calendar: calendar)
    }
}

// WidgetSnapshot and WidgetFundSnapshot are defined in Shared/WidgetSnapshotModels.swift

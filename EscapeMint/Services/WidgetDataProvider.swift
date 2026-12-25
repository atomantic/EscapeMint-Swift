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

    /// Serial background worker owning generation tracking, lock state, content
    /// deduplication, and off-MainActor disk I/O. Kept outside `@MainActor` so
    /// background closures never cross actor isolation in Swift 6.
    private final class Worker: @unchecked Sendable {
        private let writeQueue = DispatchQueue(
            label: "net.shadowpuppet.EscapeMint.widget-snapshot",
            qos: .utility
        )
        /// Protects `generation`, `isLocked`, and `lastWritten`.
        /// Lock order (when both are acquired): `ioLock` -> `stateLock`.
        private let stateLock = NSLock()
        /// Serializes filesystem writes and lock redactions so an in-flight write
        /// can never overwrite a concurrent redaction.
        private let ioLock = NSLock()

        private var generation: UInt64 = 0
        private var isLocked = false
        private var lastWritten: (containerKey: URL?, snapshot: WidgetSnapshot)?

        private let onWorkerStart: (@Sendable () -> Void)?
        private let onDiskWrite: (@Sendable () -> Void)?

        init(
            onWorkerStart: (@Sendable () -> Void)? = nil,
            onDiskWrite: (@Sendable () -> Void)? = nil
        ) {
            self.onWorkerStart = onWorkerStart
            self.onDiskWrite = onDiskWrite
        }

        func setUnlocked() {
            stateLock.withLock {
                isLocked = false
            }
        }

        func invalidateAndRemove(containerURL: URL?, markLocked: Bool) {
            stateLock.withLock {
                generation &+= 1
                if markLocked {
                    isLocked = true
                }
                lastWritten = nil
            }
            removeSnapshotFile(containerURL: containerURL)
        }

        func scheduleWrite(snapshot: WidgetSnapshot, containerURL: URL?) {
            let jobGeneration: UInt64? = stateLock.withLock {
                if let last = lastWritten,
                   last.containerKey == containerURL,
                   last.snapshot.hasSameContent(as: snapshot) {
                    return nil
                }
                generation &+= 1
                isLocked = false
                return generation
            }

            guard let jobGeneration else { return }

            writeQueue.async { [weak self] in
                self?.performWrite(
                    snapshot: snapshot,
                    containerURL: containerURL,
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
                !isLocked && generation == jobGeneration
            }
        }

        private func performWrite(snapshot: WidgetSnapshot, containerURL: URL?, generation jobGeneration: UInt64) {
            onWorkerStart?()
            guard isCurrent(jobGeneration) else { return }

            guard let resolvedContainer = containerURL ?? FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: WidgetSnapshotTransport.appGroupIdentifier
            ) else {
                WidgetDataProvider.logger.error("⚠️ App Group container unavailable — widget data cannot be shared")
                return
            }

            let alreadyWritten = stateLock.withLock {
                if let last = lastWritten,
                   last.containerKey == containerURL,
                   last.snapshot.hasSameContent(as: snapshot) {
                    return true
                }
                return false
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
            let didWrite: Bool = ioLock.withLock {
                guard isCurrent(jobGeneration) else { return false }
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
                        if !isLocked && generation == jobGeneration {
                            lastWritten = (containerKey: containerURL, snapshot: snapshot)
                        }
                    }
                    return true
                } catch {
                    WidgetDataProvider.logger.error("Failed to write widget snapshot: \(error.localizedDescription)")
                    return false
                }
            }

            if didWrite && isCurrent(jobGeneration) {
                #if canImport(WidgetKit)
                WidgetCenter.shared.reloadAllTimelines()
                #endif
            }
        }

        private func removeSnapshotFile(containerURL: URL?) {
            guard let resolvedContainer = containerURL ?? FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: WidgetSnapshotTransport.appGroupIdentifier
            ) else {
                return
            }

            let fileURL = resolvedContainer.appending(path: WidgetSnapshotTransport.fileName, directoryHint: .notDirectory)
            ioLock.withLock {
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
                    }
                }
            }

            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    private let worker: Worker

    private convenience init() {
        self.init(onWorkerStart: nil, onDiskWrite: nil)
    }

    /// Test-injectable initializer for isolated concurrency and disk-I/O tests.
    init(
        onWorkerStart: (@Sendable () -> Void)? = nil,
        onDiskWrite: (@Sendable () -> Void)? = nil
    ) {
        self.worker = Worker(onWorkerStart: onWorkerStart, onDiskWrite: onDiskWrite)
    }

    /// Awaits completion of all queued background snapshot writes. Exposed for tests.
    func flush() async {
        await worker.flush()
    }

    /// Revokes or grants extension access. When access is revoked the existing
    /// snapshot is removed immediately, rather than waiting for a recompute, so
    /// a widget cannot continue rendering stale portfolio values after lock.
    func setExternalPortfolioAccessLocked(
        _ locked: Bool,
        containerURL: URL? = nil,
        defaults: UserDefaults? = nil
    ) {
        if locked {
            // Invalidate any in-flight write immediately even if App Group defaults
            // are unavailable, so no pending background write can publish after lock.
            worker.invalidateAndRemove(containerURL: containerURL, markLocked: true)
        }

        guard let defaults = defaults ?? UserDefaults(suiteName: WidgetSnapshotTransport.appGroupIdentifier) else {
            Self.logger.error("App Group defaults unavailable — leaving external portfolio access locked")
            return
        }
        defaults.set(locked, forKey: AppStorageKeys.externalPortfolioLocked)

        if !locked {
            worker.setUnlocked()
        }
    }

    /// Write current portfolio state to the shared container. Dependencies can
    /// be injected to verify startup behavior without touching the App Group.
    func updateSnapshot(
        store: FundDataStore = .shared,
        containerURL: URL? = nil,
        externalAccessIsLocked: Bool = WidgetSnapshotTransport.externalPortfolioAccessIsLocked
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

        let portfolio = store.portfolio
        let actionable = store.actionableFunds

        let topFunds: [WidgetFundSnapshot] = store.summaries
            .filter { $0.fund.config.status != .closed }
            .sorted { $0.isDueForAction && !$1.isDueForAction }
            .prefix(7)
            .map { summary in
                WidgetFundSnapshot(
                    fundId: summary.fund.id,
                    ticker: summary.fund.ticker.uppercased(),
                    platform: summary.fund.platform.capitalized,
                    value: summary.currentValue,
                    gainPct: summary.metrics.gainPct * 100,
                    isDueForAction: summary.isDueForAction,
                    recommendedAction: summary.recommendation?.action.rawValue,
                    recommendedAmount: summary.recommendation?.amount
                )
            }

        let snapshot = WidgetSnapshot(
            totalValue: portfolio.totalValue,
            totalGainUsd: portfolio.totalGainUsd,
            totalGainPct: portfolio.totalGainPct * 100,
            activeFunds: portfolio.activeFunds,
            actionableCount: actionable.count,
            topFunds: topFunds,
            updatedAt: Date()
        )

        worker.scheduleWrite(snapshot: snapshot, containerURL: containerURL)
    }
}

// WidgetSnapshot and WidgetFundSnapshot are defined in Shared/WidgetSnapshotModels.swift

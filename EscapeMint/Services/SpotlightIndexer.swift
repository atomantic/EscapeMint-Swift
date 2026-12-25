import Foundation
import CoreSpotlight
import os

/// Abstraction over the Spotlight index operations `SpotlightIndexer` performs.
/// Production wires in `CSSearchableIndex.default()`; tests inject a spy so the
/// items handed to Spotlight can be asserted (the real index can't be read back
/// from a unit test). Only the three methods the indexer calls are exposed.
protocol SearchableIndexing: Sendable {
    func indexSearchableItems(_ items: [CSSearchableItem], completionHandler: (@Sendable (Error?) -> Void)?)
    func deleteSearchableItems(withDomainIdentifiers identifiers: [String], completionHandler: (@Sendable (Error?) -> Void)?)
    func deleteSearchableItems(withIdentifiers identifiers: [String], completionHandler: (@Sendable (Error?) -> Void)?)
}

// `CSSearchableIndex` already declares these signatures, so conformance is free.
extension CSSearchableIndex: SearchableIndexing {}

/// Indexes funds in Spotlight so users can search "BTC" or "Coinbase" from the home screen.
final class SpotlightIndexer: Sendable {
    static let shared = SpotlightIndexer()
    private static let logger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "Spotlight")
    private static let domainId = "net.shadowpuppet.EscapeMint.funds"

    private static let indexedIdsKey = "spotlightIndexedFundIds"

    /// Per-fund metadata fingerprint covering every field reflected in a `CSSearchableItem`.
    /// Transaction entries and monetary values are excluded, so routine entry edits produce
    /// identical fingerprints and skip redundant CoreSpotlight re-indexing.
    private struct MetadataFingerprint: Equatable, Hashable, Sendable {
        let id: String
        let ticker: String
        let platform: String
        let status: FundStatus?
        let fundType: FundType?
        let category: FundCategory?

        init(fund: FundData) {
            self.id = fund.id
            self.ticker = fund.ticker
            self.platform = fund.platform
            self.status = fund.config.status
            self.fundType = fund.config.fund_type
            self.category = fund.config.category
        }
    }

    private let index: SearchableIndexing
    nonisolated(unsafe) private let defaults: UserDefaults  // only touched under `lock`
    /// Serial background queue used by `reconcileAsync` so item construction and CoreSpotlight
    /// dispatch run off `@MainActor` while applying reconciliations in order.
    private let workQueue = DispatchQueue(
        label: "net.shadowpuppet.EscapeMint.spotlight",
        qos: .utility
    )
    /// Protects `defaults`, `revision`, and `indexedFingerprints`. Always released before
    /// constructing `CSSearchableItem` objects or invoking CoreSpotlight APIs.
    // The index may complete synchronously. A late completion must never
    // forget an identifier that a more recent reconciliation indexed again.
    private let lock = NSRecursiveLock()
    nonisolated(unsafe) private var revision: UInt = 0  // only touched under lock
    nonisolated(unsafe) private var indexedFingerprints: [String: MetadataFingerprint] = [:]  // only touched under lock

    private func deletionCompletion(removing ids: Set<String>?, requestedAt: UInt) -> @Sendable (Error?) -> Void {
        return { [weak self] error in
            if let error {
                Self.logger.error("Spotlight deindex failed: \(error.localizedDescription)")
                return
            }
            guard let self else { return }
            self.lock.withLock {
                guard self.revision == requestedAt else { return }
                if let ids {
                    let tracked = Set(self.defaults.stringArray(forKey: Self.indexedIdsKey) ?? [])
                    self.defaults.set(tracked.subtracting(ids).sorted(), forKey: Self.indexedIdsKey)
                } else {
                    self.defaults.removeObject(forKey: Self.indexedIdsKey)
                }
            }
        }
    }

    /// Default initializer targets the real system index. Tests pass a spy
    /// conforming to `SearchableIndexing` to assert the items being indexed, and an
    /// isolated `UserDefaults` suite for the persisted id set.
    init(index: SearchableIndexing = CSSearchableIndex.default(), defaults: UserDefaults = .standard) {
        self.index = index
        self.defaults = defaults
    }

    /// Test seam: attempts to acquire `lock` without blocking. Calling this from another
    /// thread inside a spy callback returns `true` iff `lock` was released before dispatch.
    func tryAcquireLock() -> Bool {
        if lock.try() {
            lock.unlock()
            return true
        }
        return false
    }

    /// Single entry point for the post-recompute side effect. While the biometric lock
    /// is on, nothing may remain searchable system-wide, so the funds domain is wiped
    /// instead of indexed.
    func reconcile(funds: [FundData], locked: Bool) {
        if locked {
            deindexAll()
        } else {
            indexFunds(funds)
        }
    }

    /// Off-MainActor entry point used by `StoreSideEffects` and unlock flows so item
    /// construction and CoreSpotlight dispatch never block `@MainActor`, while preserving
    /// reconciliation ordering on a serial background queue.
    func reconcileAsync(funds: [FundData], locked: Bool) async {
        await withCheckedContinuation { continuation in
            workQueue.async {
                self.reconcile(funds: funds, locked: locked)
                continuation.resume()
            }
        }
    }

    /// Reconciles the index with `funds`: identifiers indexed last time but absent now
    /// (deleted or renamed funds) are removed, then only funds whose metadata fingerprint
    /// changed since the last successful index are submitted to CoreSpotlight.
    func indexFunds(_ funds: [FundData]) {
        let fingerprints = funds.map(MetadataFingerprint.init(fund:))

        let (requestedAt, staleIds, changedFingerprints): (UInt, Set<String>, [MetadataFingerprint]) = lock.withLock {
            let currentIds = Set(fingerprints.map(\.id))
            let previousIds = Set(defaults.stringArray(forKey: Self.indexedIdsKey) ?? [])
            revision &+= 1
            let requestedAt = revision
            let staleIds = previousIds.subtracting(currentIds)
            // Keep pending deletions across failures and restarts until Spotlight acknowledges them.
            defaults.set(previousIds.union(currentIds).sorted(), forKey: Self.indexedIdsKey)

            for staleId in staleIds {
                indexedFingerprints.removeValue(forKey: staleId)
            }

            let changed = fingerprints.filter { indexedFingerprints[$0.id] != $0 }
            return (requestedAt, staleIds, changed)
        }

        if !staleIds.isEmpty {
            index.deleteSearchableItems(
                withIdentifiers: staleIds.sorted(),
                completionHandler: deletionCompletion(removing: staleIds, requestedAt: requestedAt)
            )
        }

        guard !changedFingerprints.isEmpty else { return }

        let items = changedFingerprints.map(buildItem(from:))

        index.indexSearchableItems(items) { [weak self] error in
            if let error {
                Self.logger.error("Spotlight indexing failed: \(error.localizedDescription)")
                return
            }
            guard let self else { return }
            self.lock.withLock {
                guard self.revision == requestedAt else { return }
                for fingerprint in changedFingerprints {
                    self.indexedFingerprints[fingerprint.id] = fingerprint
                }
            }
        }
    }

    func deindexAll() {
        let requestedAt: UInt = lock.withLock {
            revision &+= 1
            indexedFingerprints.removeAll()
            return revision
        }
        index.deleteSearchableItems(
            withDomainIdentifiers: [Self.domainId],
            completionHandler: deletionCompletion(removing: nil, requestedAt: requestedAt)
        )
    }

    func deindexFund(id: String) {
        let requestedAt: UInt = lock.withLock {
            revision &+= 1
            indexedFingerprints.removeValue(forKey: id)
            return revision
        }
        index.deleteSearchableItems(
            withIdentifiers: [id],
            completionHandler: deletionCompletion(removing: [id], requestedAt: requestedAt)
        )
    }

    private func buildItem(from fingerprint: MetadataFingerprint) -> CSSearchableItem {
        let attrs = CSSearchableItemAttributeSet(contentType: .content)
        attrs.title = "\(fingerprint.ticker.uppercased()) — \(fingerprint.platform.capitalized)"
        attrs.contentDescription = buildDescription(fingerprint)
        attrs.keywords = [
            fingerprint.ticker,
            fingerprint.ticker.uppercased(),
            fingerprint.platform,
            fingerprint.platform.capitalized,
            fingerprint.fundType?.rawValue ?? "",
            fingerprint.category?.rawValue ?? "",
            "EscapeMint"
        ]

        let item = CSSearchableItem(
            uniqueIdentifier: fingerprint.id,
            domainIdentifier: Self.domainId,
            attributeSet: attrs
        )
        item.expirationDate = Calendar.current.date(byAdding: .day, value: 30, to: Date())
        return item
    }

    private func buildDescription(_ fingerprint: MetadataFingerprint) -> String {
        // Intentionally omit monetary values. Spotlight results are visible system-wide
        // (lock screen Spotlight overlay, Siri suggestions, Notification Center) without
        // authenticating to EscapeMint, so leaking portfolio values would expose PII.
        let status = fingerprint.status == .closed ? "Closed" : "Active"
        let type = fingerprint.fundType?.rawValue.capitalized ?? "Fund"
        return "\(status) \(type) on \(fingerprint.platform.capitalized)"
    }
}

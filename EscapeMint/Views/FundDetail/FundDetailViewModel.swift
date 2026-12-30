import Foundation

/// Orchestrates the off-main-thread computation of fund-detail entry rows and
/// derivatives chart points, caching the results in `ChartCache`.
///
/// This keeps `FundDetailView`'s body declarative: the view drives this with a
/// single `.task(id:)`, and all the "is it cached? compute it, then cache it"
/// bookkeeping lives here where it can be unit-tested without a view. The engine
/// functions (`computeEntryRows`, `computeDerivativesChartData`) remain pure;
/// this type only sequences them and writes their output into the cache.
@MainActor @Observable
final class FundDetailViewModel {
    private struct ActiveSpotChartBundle: Equatable {
        let fundId: String
        let version: Int
        let bundle: SpotChartBundle
    }

    private let cache: ChartCache
    private(set) var isReopening = false
    private var reopenGeneration = 0
    private var scopedFundId: String?
    private var activeSpotChartBundle: ActiveSpotChartBundle?

    init(cache: ChartCache = .shared) {
        self.cache = cache
    }

    /// Returns the spot chart bundle for the given fund and content version, preferring
    /// `ChartCache` and falling back to the active mounted bundle retained in view-model
    /// state so visible charts survive `ChartCache.clearNonEssentialCaches()` on iOS
    /// memory warnings without reverting to loading placeholders.
    func spotChartBundle(fundId: String, version: Int) -> SpotChartBundle? {
        if let cached = cache.cachedSpotChartBundle(fundId: fundId, version: version) {
            return cached
        }
        if let active = activeSpotChartBundle,
           active.fundId == fundId,
           active.version == version {
            return active.bundle
        }
        return nil
    }

    private func retainActiveSpotChartBundle(_ bundle: SpotChartBundle, fundId: String, version: Int) {
        let next = ActiveSpotChartBundle(fundId: fundId, version: version, bundle: bundle)
        if activeSpotChartBundle != next {
            activeSpotChartBundle = next
        }
    }

    /// Update the active fund scope for async view actions (such as reopen).
    /// Any in-flight reopen for a previous fund or generation ignores its UI
    /// completion once it finishes.
    func updateScope(fundId: String) {
        guard scopedFundId != fundId else { return }
        scopedFundId = fundId
        reopenGeneration += 1
        isReopening = false
        if activeSpotChartBundle?.fundId != fundId {
            activeSpotChartBundle = nil
        }
    }

    /// Pure check for whether an async reopen completion still belongs to the
    /// currently selected fund and request generation.
    nonisolated static func shouldApplyReopenCompletion(
        requestGeneration: Int,
        requestFundId: String,
        currentGeneration: Int,
        currentFundId: String?
    ) -> Bool {
        requestGeneration == currentGeneration && requestFundId == currentFundId
    }

    /// Durably reopen `fund` via `store.setFundStatus(fundId:expected:to:)`.
    /// Keeps `isReopening` active while persistence is in flight and only updates
    /// UI state / returns a banner if the request still matches the current fund
    /// identity and generation upon completion.
    func reopenFund(_ fund: FundData, in store: FundDataStore) async -> BannerMessage? {
        guard !isReopening else { return nil }
        if scopedFundId == nil {
            scopedFundId = fund.id
        }
        guard scopedFundId == fund.id else { return nil }
        reopenGeneration += 1
        let requestGeneration = reopenGeneration
        let targetFundId = fund.id
        let ticker = fund.ticker.uppercased()
        isReopening = true

        let ok = await store.setFundStatus(fundId: targetFundId, expected: .closed, to: .active)

        guard Self.shouldApplyReopenCompletion(
            requestGeneration: requestGeneration,
            requestFundId: targetFundId,
            currentGeneration: reopenGeneration,
            currentFundId: scopedFundId
        ) else {
            return nil
        }

        isReopening = false
        if ok {
            return BannerMessage(
                message: "Reopened \(ticker).",
                severity: .success
            )
        }
        let errorMessage = store.lastDiskWriteError ?? "Couldn't reopen \(ticker). Please try again."
        return BannerMessage(
            message: errorMessage,
            severity: .error,
            copyText: errorMessage
        )
    }

    /// Compute and cache the entry rows and chart artifacts (derivatives points for
    /// derivatives funds, or `SpotChartBundle` for spot funds) for the given fund,
    /// skipping any artifact that's already cached for this content version. Heavy work
    /// runs on a detached background task; the method is cancellation-aware so a fund
    /// switch or data change abandons stale work.
    func loadComputedData(fundId: String, version: Int, entries: [FundEntry], config: FundConfig) async {
        guard !Task.isCancelled else { return }

        if config.fund_type == .derivatives {
            // Compute entry rows off the main thread (if not already cached).
            if cache.cachedRows(fundId: fundId, version: version) == nil {
                let rows = await Task.detached(priority: .userInitiated) {
                    computeEntryRows(entries: entries, config: config)
                }.value
                guard !Task.isCancelled else { return }
                cache.cacheRows(rows, fundId: fundId, version: version)
            }

            if cache.cachedDerivPoints(fundId: fundId, version: version) == nil {
                let points = await Task.detached(priority: .userInitiated) {
                    computeDerivativesChartData(entries: entries, config: config)
                }.value
                guard !Task.isCancelled else { return }
                cache.cacheDerivPoints(points, fundId: fundId, version: version)
            }

            // Clear any stale spot chart bundle if the fund was reclassified.
            cache.cacheSpotChartBundle(nil, fundId: fundId, version: version)
            if activeSpotChartBundle?.fundId == fundId {
                activeSpotChartBundle = nil
            }
        } else {
            // Clear any stale derivatives points if the fund was reclassified.
            cache.cacheDerivPoints(nil, fundId: fundId, version: version)

            let existingRows = cache.cachedRows(fundId: fundId, version: version)
            let existingBundle = cache.cachedSpotChartBundle(fundId: fundId, version: version)
            if let existingBundle {
                retainActiveSpotChartBundle(existingBundle, fundId: fundId, version: version)
            }
            guard existingRows == nil || existingBundle == nil else { return }

            if let existingRows {
                let bundle = await Task.detached(priority: .userInitiated) {
                    let ordered = sortedChronologically(entries)
                    return computeSpotChartBundle(orderedEntries: ordered, rows: existingRows, config: config)
                }.value
                guard !Task.isCancelled else { return }
                cache.cacheSpotChartBundle(bundle, fundId: fundId, version: version)
                retainActiveSpotChartBundle(bundle, fundId: fundId, version: version)
            } else {
                let (rows, bundle) = await Task.detached(priority: .userInitiated) {
                    let ordered = sortedChronologically(entries)
                    let computedRows = computeEntryRows(entries: ordered, config: config)
                    let computedBundle = existingBundle ?? computeSpotChartBundle(
                        orderedEntries: ordered,
                        rows: computedRows,
                        config: config
                    )
                    return (computedRows, computedBundle)
                }.value
                guard !Task.isCancelled else { return }
                cache.cacheRows(rows, fundId: fundId, version: version)
                if existingBundle == nil {
                    cache.cacheSpotChartBundle(bundle, fundId: fundId, version: version)
                }
                retainActiveSpotChartBundle(bundle, fundId: fundId, version: version)
            }
        }
    }
}

/// Manages per-fund entry table column visibility and ordering preferences with
/// a minimum-one-visible-column invariant, empty-preference fallback, and reset.
enum EntryColumnPreferences {
    static let prefsPrefix = "columns_"

    static func prefsKey(fundId: String, suffix: String) -> String {
        "\(prefsPrefix)\(fundId)_\(suffix)"
    }

    static func availableColumns(for fundType: FundType?) -> [(id: String, label: String)] {
        let ft = fundType ?? .stock
        return allEntryColumns
            .filter { !$0.excludeFrom.contains(ft) }
            .map { (id: $0.id, label: $0.label) }
    }

    static func defaultVisibleColumns(for fundType: FundType?) -> Set<String> {
        let ft = fundType ?? .stock
        var cols = Set(allEntryColumns
            .filter { $0.defaultVisible && !$0.excludeFrom.contains(ft) }
            .map(\.id))
        if ft == .derivatives {
            cols.formUnion(["contracts", "price", "fee", "position", "entry_price", "deriv_cash", "margin_locked", "liquidation_price", "deriv_equity", "unrealized_pnl"])
        } else if ft == .cash {
            cols.formUnion(["cash_interest", "sum_cash_int"])
        }
        return cols
    }

    private static let legacyDerivativesColumnMap: [String: String] = [
        "cash": "deriv_cash",
        "unrealized": "unrealized_pnl",
    ]

    private static func migrateColumnId(_ id: String, for fundType: FundType) -> String {
        guard fundType == .derivatives else { return id }
        return legacyDerivativesColumnMap[id] ?? id
    }

    static func load(
        fundId: String,
        fundType: FundType?,
        defaults: UserDefaults = .standard
    ) -> (visible: Set<String>, order: [String]) {
        let ft = fundType ?? .stock
        let available = availableColumns(for: fundType)
        let availableIds = Set(available.map(\.id))

        let visible: Set<String>
        if let saved = defaults.stringArray(forKey: prefsKey(fundId: fundId, suffix: "visible")) {
            let migrated = saved.map { migrateColumnId($0, for: ft) }
            let validSaved = Set(migrated).intersection(availableIds)
            visible = validSaved.isEmpty ? defaultVisibleColumns(for: fundType) : validSaved
        } else {
            visible = defaultVisibleColumns(for: fundType)
        }

        let order: [String]
        if let savedOrder = defaults.stringArray(forKey: prefsKey(fundId: fundId, suffix: "order")), !savedOrder.isEmpty {
            var seen = Set<String>()
            var prunedOrder: [String] = []
            for rawId in savedOrder {
                let id = migrateColumnId(rawId, for: ft)
                if availableIds.contains(id), seen.insert(id).inserted {
                    prunedOrder.append(id)
                }
            }
            order = prunedOrder.isEmpty ? available.map(\.id) : prunedOrder
        } else {
            order = available.map(\.id)
        }

        return (visible: visible, order: order)
    }

    static func save(
        visible: Set<String>,
        order: [String],
        fundId: String,
        defaults: UserDefaults = .standard
    ) {
        defaults.set(Array(visible), forKey: prefsKey(fundId: fundId, suffix: "visible"))
        defaults.set(order, forKey: prefsKey(fundId: fundId, suffix: "order"))
    }

    /// Moves saved preferences to funds' new IDs after a rename. Anything already
    /// stored under a new ID is stale, so it is replaced or cleared. Every source
    /// is read before any write, so a batch may reuse an old ID as a new one.
    static func migrate(_ renames: [(from: String, to: String)], defaults: UserDefaults = .standard) {
        let moves = renames.filter { $0.from != $0.to }
        for suffix in ["visible", "order"] {
            let saved = moves.map { defaults.stringArray(forKey: prefsKey(fundId: $0.from, suffix: suffix)) }
            for move in moves {
                defaults.removeObject(forKey: prefsKey(fundId: move.from, suffix: suffix))
            }
            for (move, value) in zip(moves, saved) {
                defaults.set(value, forKey: prefsKey(fundId: move.to, suffix: suffix))
            }
        }
    }

    /// Returns the updated visible set, refusing to hide the last remaining column.
    static func toggling(_ id: String, on: Bool, in visibleColumns: Set<String>) -> Set<String> {
        var updated = visibleColumns
        if on {
            updated.insert(id)
        } else if updated.count > 1 {
            updated.remove(id)
        }
        return updated
    }

    static func canHide(_ id: String, in visibleColumns: Set<String>) -> Bool {
        !(visibleColumns.contains(id) && visibleColumns.count <= 1)
    }

    static func reset(
        fundId: String,
        fundType: FundType?,
        defaults: UserDefaults = .standard
    ) -> (visible: Set<String>, order: [String]) {
        let visible = defaultVisibleColumns(for: fundType)
        let order = availableColumns(for: fundType).map(\.id)
        save(visible: visible, order: order, fundId: fundId, defaults: defaults)
        return (visible: visible, order: order)
    }
}

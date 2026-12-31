import SwiftUI
import XCTest
@testable import EscapeMint

/// Tests for FundDetailViewModel — verifies the orchestration extracted from
/// FundDetailView.task: it computes entry rows (and derivatives points for
/// derivatives funds) off the main thread and caches them in ChartCache, and is
/// a no-op when the cache is already warm. ChartCache is a `@MainActor` singleton,
/// so caches are cleared between tests.
@MainActor
final class FundDetailViewModelTests: XCTestCase {

    override func setUp() async throws {
        try await super.setUp()
        ChartCache.shared.clearNonEssentialCaches()
    }

    override func tearDown() async throws {
        ChartCache.shared.clearNonEssentialCaches()
        try await super.tearDown()
    }

    func testLoadComputedDataCachesEntryRows() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()

        XCTAssertNil(cache.cachedRows(fundId: "coinbase-btc", version: 1))

        await vm.loadComputedData(fundId: "coinbase-btc", version: 1, entries: entries, config: config)

        let rows = cache.cachedRows(fundId: "coinbase-btc", version: 1)
        XCTAssertNotNil(rows, "Entry rows must be cached after load")
        XCTAssertEqual(rows?.count, entries.count)
    }

    func testNonDerivativesFundDoesNotCacheDerivPoints() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()

        await vm.loadComputedData(fundId: "coinbase-btc", version: 1, entries: entries, config: config)

        XCTAssertNil(cache.cachedDerivPoints(fundId: "coinbase-btc", version: 1),
                     "Non-derivatives funds must not produce cached derivatives points")
    }

    func testNonDerivativesLoadClearsStaleDerivPoints() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()

        // Simulate stale derivatives points left over from a prior classification.
        cache.cacheDerivPoints([], fundId: "coinbase-btc", version: 1)
        XCTAssertNotNil(cache.cachedDerivPoints(fundId: "coinbase-btc", version: 1))

        await vm.loadComputedData(fundId: "coinbase-btc", version: 1, entries: entries, config: config)

        XCTAssertNil(cache.cachedDerivPoints(fundId: "coinbase-btc", version: 1),
                     "Loading a non-derivatives fund must evict stale derivatives points")
    }

    func testDerivativesFundCachesDerivPoints() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .derivatives
        let entries = [
            FundEntry(date: "2025-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 1000, price: 1000, contracts: 1, fee: 0),
            FundEntry(date: "2025-01-10", value: 0, action: .SELL, amount: 1100, price: 1100, contracts: 1, fee: 0)
        ]

        await vm.loadComputedData(fundId: "deriv-fund", version: 1, entries: entries, config: config)

        XCTAssertNotNil(cache.cachedRows(fundId: "deriv-fund", version: 1))
        XCTAssertNotNil(cache.cachedDerivPoints(fundId: "deriv-fund", version: 1),
                        "Derivatives funds must cache derivatives chart points")
    }

    func testLoadIsNoOpWhenRowsAlreadyCached() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()

        // Pre-seed a sentinel row set; load must not overwrite it.
        let sentinel = [makeRow(extracted: 999)]
        cache.cacheRows(sentinel, fundId: "coinbase-btc", version: 1)

        await vm.loadComputedData(fundId: "coinbase-btc", version: 1, entries: entries, config: config)

        let rows = cache.cachedRows(fundId: "coinbase-btc", version: 1)
        XCTAssertEqual(rows?.count, 1, "Cached rows must be left untouched")
        XCTAssertEqual(rows?.first?.extracted, 999)
    }

    /// Issue #152: a same-count edit changes the content version, so rows cached
    /// for the old version miss and the recompute reflects the new value.
    func testSameCountEditAtNewVersionMissesCacheAndRecomputes() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        var entries = stockEntries()

        await vm.loadComputedData(fundId: "coinbase-btc", version: 1, entries: entries, config: config)
        let oldRows = cache.cachedRows(fundId: "coinbase-btc", version: 1)
        XCTAssertNil(cache.cachedRows(fundId: "coinbase-btc", version: 2))

        entries[entries.count - 1].value += 500
        await vm.loadComputedData(fundId: "coinbase-btc", version: 2, entries: entries, config: config)
        let newRows = cache.cachedRows(fundId: "coinbase-btc", version: 2)

        XCTAssertEqual(newRows?.count, oldRows?.count)
        XCTAssertNotEqual(newRows?.last?.liquidPnl, oldRows?.last?.liquidPnl,
                          "recomputed rows must show the edited value")

        let oldBundle = cache.cachedSpotChartBundle(fundId: "coinbase-btc", version: 1)
        let newBundle = cache.cachedSpotChartBundle(fundId: "coinbase-btc", version: 2)
        XCTAssertNotNil(oldBundle)
        XCTAssertNotNil(newBundle)
        XCTAssertNotEqual(newBundle?.value.last?.value, oldBundle?.value.last?.value,
                          "recomputed spot chart bundle must reflect the edited value")
    }

    func testLoadComputedDataCachesSpotChartBundleForSpotFund() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()

        await vm.loadComputedData(fundId: "coinbase-btc", version: 1, entries: entries, config: config)

        let bundle = cache.cachedSpotChartBundle(fundId: "coinbase-btc", version: 1)
        XCTAssertNotNil(bundle, "Spot fund load must cache SpotChartBundle")
        let ordered = sortedChronologically(entries)
        let expectedRows = computeEntryRows(entries: ordered, config: config)
        let expectedBundle = computeSpotChartBundle(orderedEntries: ordered, rows: expectedRows, config: config)
        XCTAssertEqual(bundle, expectedBundle)
    }

    func testLoadComputedDataReusesPrewarmedRowsToBuildSpotChartBundle() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()

        // Simulate ChartCache.precomputeFundCharts having warmed rows with sentinel values.
        let sentinelRows = [
            makeRow(extracted: 10),
            makeRow(extracted: 25),
            makeRow(extracted: 40),
        ]
        cache.cacheRows(sentinelRows, fundId: "coinbase-btc", version: 1)
        XCTAssertNil(cache.cachedSpotChartBundle(fundId: "coinbase-btc", version: 1))

        await vm.loadComputedData(fundId: "coinbase-btc", version: 1, entries: entries, config: config)

        // Cached rows must not be recomputed or overwritten.
        XCTAssertEqual(cache.cachedRows(fundId: "coinbase-btc", version: 1), sentinelRows)

        // Bundle must be derived directly from the prewarmed sentinel rows (10 + 25 + 40 = 75).
        let bundle = cache.cachedSpotChartBundle(fundId: "coinbase-btc", version: 1)
        XCTAssertNotNil(bundle)
        XCTAssertEqual(bundle?.profit.last?.cumExtracted, 75,
                       "SpotChartBundle must reuse cachedRows rather than running computeEntryRows again")
    }

    func testDerivativesLoadEvictsStaleSpotChartBundle() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var spotConfig = FundConfig()
        spotConfig.fund_type = .stock
        await vm.loadComputedData(fundId: "deriv-fund", version: 1, entries: stockEntries(), config: spotConfig)
        XCTAssertNotNil(cache.cachedSpotChartBundle(fundId: "deriv-fund", version: 1))
        XCTAssertNotNil(vm.spotChartBundle(fundId: "deriv-fund", version: 1))

        var derivConfig = FundConfig()
        derivConfig.fund_type = .derivatives
        let entries = [
            FundEntry(date: "2025-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 1000, price: 1000, contracts: 1, fee: 0),
        ]

        await vm.loadComputedData(fundId: "deriv-fund", version: 1, entries: entries, config: derivConfig)

        XCTAssertNil(cache.cachedSpotChartBundle(fundId: "deriv-fund", version: 1),
                     "Loading a derivatives fund must evict any stale spot chart bundle from cache")
        XCTAssertNil(vm.spotChartBundle(fundId: "deriv-fund", version: 1),
                     "Loading a derivatives fund must evict any stale spot chart bundle from view-model state")
    }

    func testMountedSpotChartBundleSurvivesNonEssentialCacheEviction() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()

        vm.updateScope(fundId: "coinbase-btc")
        await vm.loadComputedData(fundId: "coinbase-btc", version: 1, entries: entries, config: config)

        let expectedBundle = cache.cachedSpotChartBundle(fundId: "coinbase-btc", version: 1)
        XCTAssertNotNil(expectedBundle)
        XCTAssertEqual(vm.spotChartBundle(fundId: "coinbase-btc", version: 1), expectedBundle)

        // Simulate iOS didReceiveMemoryWarningNotification evicting all non-essential caches
        // while FundDetailView remains mounted at the same (fundId, contentVersion).
        cache.clearNonEssentialCaches()

        XCTAssertNil(cache.cachedSpotChartBundle(fundId: "coinbase-btc", version: 1),
                     "ChartCache must still evict spot bundles under memory pressure")
        XCTAssertEqual(vm.spotChartBundle(fundId: "coinbase-btc", version: 1), expectedBundle,
                       "Mounted current-version spot charts must retain their active bundle after cache eviction")
        XCTAssertNil(vm.spotChartBundle(fundId: "coinbase-btc", version: 2),
                     "Retained bundle must not be served for a newer content version")
        XCTAssertNil(vm.spotChartBundle(fundId: "other-fund", version: 1),
                     "Retained bundle must not be served for a different fund")

        // Switching the mounted detail scope must release the retained bundle.
        vm.updateScope(fundId: "other-fund")
        XCTAssertNil(vm.spotChartBundle(fundId: "coinbase-btc", version: 1),
                     "Switching fund scope must release the previous fund's retained bundle")
    }

    func testWarmCacheMountPreservesSpotChartBundleAcrossNonEssentialCacheEviction() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()
        let ordered = sortedChronologically(entries)
        let rows = computeEntryRows(entries: ordered, config: config)
        let prewarmedBundle = computeSpotChartBundle(orderedEntries: ordered, rows: rows, config: config)

        cache.cacheRows(rows, fundId: "coinbase-btc", version: 3)
        cache.cacheSpotChartBundle(prewarmedBundle, fundId: "coinbase-btc", version: 3)

        // Warm-cache fast path: both rows and bundle are already present in ChartCache.
        await vm.loadComputedData(fundId: "coinbase-btc", version: 3, entries: entries, config: config)

        cache.clearNonEssentialCaches()

        XCTAssertNil(cache.cachedSpotChartBundle(fundId: "coinbase-btc", version: 3))
        XCTAssertEqual(vm.spotChartBundle(fundId: "coinbase-btc", version: 3), prewarmedBundle,
                       "Warm-cache mount must still preserve active bundle across non-essential cache eviction")
    }

    func testLoadComputedDataHonorsCancellationBeforeCachingSpotBundle() async {
        let cache = ChartCache.shared
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entries = stockEntries()

        let task = Task { @MainActor in
            await vm.loadComputedData(fundId: "cancelled-fund", version: 1, entries: entries, config: config)
        }
        task.cancel()
        await task.value

        XCTAssertNil(cache.cachedRows(fundId: "cancelled-fund", version: 1))
        XCTAssertNil(cache.cachedSpotChartBundle(fundId: "cancelled-fund", version: 1))
        XCTAssertNil(vm.spotChartBundle(fundId: "cancelled-fund", version: 1))
    }

    // MARK: - Entry Column Preferences

    func testToggleColumnEnforcesMinimumOneVisibleColumn() {
        var visible: Set<String> = ["date", "value"]

        XCTAssertTrue(EntryColumnPreferences.canHide("date", in: visible))
        visible = EntryColumnPreferences.toggling("date", on: false, in: visible)
        XCTAssertEqual(visible, ["value"])

        // Last remaining visible column cannot be hidden.
        XCTAssertFalse(EntryColumnPreferences.canHide("value", in: visible))
        visible = EntryColumnPreferences.toggling("value", on: false, in: visible)
        XCTAssertEqual(visible, ["value"], "Must keep at least one visible column")

        // Turning another column back on re-enables hiding the original one.
        visible = EntryColumnPreferences.toggling("action", on: true, in: visible)
        XCTAssertEqual(visible, ["value", "action"])
        XCTAssertTrue(EntryColumnPreferences.canHide("value", in: visible))
    }

    func testEmptySavedColumnPreferencesFallBackToDefaults() throws {
        let suiteName = "EntryColumnPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fundId = "coinbase-btc"
        defaults.set([String](), forKey: EntryColumnPreferences.prefsKey(fundId: fundId, suffix: "visible"))
        defaults.set([String](), forKey: EntryColumnPreferences.prefsKey(fundId: fundId, suffix: "order"))

        let loaded = EntryColumnPreferences.load(fundId: fundId, fundType: .stock, defaults: defaults)
        XCTAssertEqual(loaded.visible, EntryColumnPreferences.defaultVisibleColumns(for: .stock))
        XCTAssertFalse(loaded.visible.isEmpty)
        XCTAssertEqual(loaded.order, EntryColumnPreferences.availableColumns(for: .stock).map(\.id))
    }

    func testResetColumnsRestoresDefaultsAndPersists() throws {
        let suiteName = "EntryColumnPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fundId = "coinbase-eth-perp"
        EntryColumnPreferences.save(visible: ["date"], order: ["notes", "date"], fundId: fundId, defaults: defaults)

        let beforeReset = EntryColumnPreferences.load(fundId: fundId, fundType: .derivatives, defaults: defaults)
        XCTAssertEqual(beforeReset.visible, ["date"])
        XCTAssertEqual(beforeReset.order, ["notes", "date"])

        let resetResult = EntryColumnPreferences.reset(fundId: fundId, fundType: .derivatives, defaults: defaults)
        let expectedVisible = EntryColumnPreferences.defaultVisibleColumns(for: .derivatives)
        let expectedOrder = EntryColumnPreferences.availableColumns(for: .derivatives).map(\.id)

        XCTAssertEqual(resetResult.visible, expectedVisible)
        XCTAssertEqual(resetResult.order, expectedOrder)

        let reloaded = EntryColumnPreferences.load(fundId: fundId, fundType: .derivatives, defaults: defaults)
        XCTAssertEqual(reloaded.visible, expectedVisible)
        XCTAssertEqual(reloaded.order, expectedOrder)
    }

    func testMigrateColumnPreferencesMovesKeysToNewFundId() throws {
        let suiteName = "EntryColumnPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        EntryColumnPreferences.save(visible: ["date"], order: ["notes", "date"], fundId: "old-id", defaults: defaults)
        EntryColumnPreferences.save(visible: ["value"], order: ["value"], fundId: "new-id", defaults: defaults)

        EntryColumnPreferences.migrate([(from: "old-id", to: "new-id")], defaults: defaults)

        let moved = EntryColumnPreferences.load(fundId: "new-id", fundType: .stock, defaults: defaults)
        XCTAssertEqual(moved.visible, ["date"])
        XCTAssertEqual(moved.order, ["notes", "date"])
        XCTAssertNil(defaults.object(forKey: EntryColumnPreferences.prefsKey(fundId: "old-id", suffix: "visible")))
        XCTAssertNil(defaults.object(forKey: EntryColumnPreferences.prefsKey(fundId: "old-id", suffix: "order")))
    }

    func testMigrateWithoutSavedPreferencesClearsStaleDestination() throws {
        let suiteName = "EntryColumnPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        EntryColumnPreferences.save(visible: ["value"], order: ["value"], fundId: "new-id", defaults: defaults)

        EntryColumnPreferences.migrate([(from: "old-id", to: "new-id")], defaults: defaults)

        let loaded = EntryColumnPreferences.load(fundId: "new-id", fundType: .stock, defaults: defaults)
        XCTAssertEqual(loaded.visible, EntryColumnPreferences.defaultVisibleColumns(for: .stock))
        XCTAssertEqual(loaded.order, EntryColumnPreferences.availableColumns(for: .stock).map(\.id))
    }

    func testMigrateToSameFundIdKeepsPreferences() throws {
        let suiteName = "EntryColumnPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        EntryColumnPreferences.save(visible: ["date"], order: ["date"], fundId: "same-id", defaults: defaults)

        EntryColumnPreferences.migrate([(from: "same-id", to: "same-id")], defaults: defaults)

        let loaded = EntryColumnPreferences.load(fundId: "same-id", fundType: .stock, defaults: defaults)
        XCTAssertEqual(loaded.visible, ["date"])
        XCTAssertEqual(loaded.order, ["date"])
    }

    func testMigrateOverlappingRenamesMovesEachFundsOwnPreferences() throws {
        let suiteName = "EntryColumnPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        EntryColumnPreferences.save(visible: ["date"], order: ["date"], fundId: "a", defaults: defaults)
        EntryColumnPreferences.save(visible: ["value"], order: ["value"], fundId: "b", defaults: defaults)

        EntryColumnPreferences.migrate([(from: "a", to: "b"), (from: "b", to: "c")], defaults: defaults)

        XCTAssertEqual(EntryColumnPreferences.load(fundId: "b", fundType: .stock, defaults: defaults).visible, ["date"])
        XCTAssertEqual(EntryColumnPreferences.load(fundId: "c", fundType: .stock, defaults: defaults).visible, ["value"])
        XCTAssertNil(defaults.object(forKey: EntryColumnPreferences.prefsKey(fundId: "a", suffix: "visible")))
    }

    func testDerivativesColumnsExcludeStandardCashAndUnrealizedAndHaveUniqueLabels() {
        let available = EntryColumnPreferences.availableColumns(for: .derivatives)
        let availableIds = Set(available.map(\.id))
        let labels = available.map(\.label)

        XCTAssertTrue(availableIds.contains("deriv_cash"))
        XCTAssertTrue(availableIds.contains("unrealized_pnl"))
        XCTAssertFalse(availableIds.contains("cash"))
        XCTAssertFalse(availableIds.contains("unrealized"))
        XCTAssertEqual(labels.count, Set(labels).count, "Derivatives columns must not have duplicate labels")

        let defaultVisible = EntryColumnPreferences.defaultVisibleColumns(for: .derivatives)
        XCTAssertTrue(defaultVisible.contains("deriv_cash"))
        XCTAssertTrue(defaultVisible.contains("unrealized_pnl"))
        XCTAssertFalse(defaultVisible.contains("cash"))
        XCTAssertFalse(defaultVisible.contains("unrealized"))
    }

    func testLoadMigratesLegacyDerivativesColumnsAndPrunesUnavailableOrder() throws {
        let suiteName = "EntryColumnPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fundId = "coinbase-eth-perp"
        defaults.set(
            ["date", "cash", "unrealized", "shares"],
            forKey: EntryColumnPreferences.prefsKey(fundId: fundId, suffix: "visible")
        )
        defaults.set(
            ["date", "cash", "shares", "unrealized", "unrealized_pnl", "dividend", "deriv_cash"],
            forKey: EntryColumnPreferences.prefsKey(fundId: fundId, suffix: "order")
        )

        let loaded = EntryColumnPreferences.load(fundId: fundId, fundType: .derivatives, defaults: defaults)
        XCTAssertEqual(loaded.visible, ["date", "deriv_cash", "unrealized_pnl"])
        XCTAssertEqual(loaded.order, ["date", "deriv_cash", "unrealized_pnl"])
    }

    func testLoadFallsBackToDefaultOrderWhenSavedOrderHasOnlyUnavailableColumns() throws {
        let suiteName = "EntryColumnPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fundId = "coinbase-eth-perp"
        defaults.set(["shares", "dividend"], forKey: EntryColumnPreferences.prefsKey(fundId: fundId, suffix: "visible"))
        defaults.set(["shares", "dividend"], forKey: EntryColumnPreferences.prefsKey(fundId: fundId, suffix: "order"))

        let loaded = EntryColumnPreferences.load(fundId: fundId, fundType: .derivatives, defaults: defaults)
        XCTAssertEqual(loaded.visible, EntryColumnPreferences.defaultVisibleColumns(for: .derivatives))
        XCTAssertEqual(loaded.order, EntryColumnPreferences.availableColumns(for: .derivatives).map(\.id))
    }

    func testDerivativesUnrealizedCellFallsBackToComputedWhenRawFieldIsMissing() throws {
        var config = FundConfig()
        config.fund_type = .derivatives
        let entries = derivativesUnrealizedEntries()
        let rows = computeEntryRows(entries: entries, config: config)

        // Entry index 2 has no raw unrealized_pnl: 4 contracts (avg cost $1,100) at last trade $1,200 -> $400.00
        let entryWithoutRaw = entries[2]
        let computedWithoutRaw = rows[2]
        XCTAssertNil(entryWithoutRaw.unrealized_pnl)
        XCTAssertEqual(computedWithoutRaw.unrealized, 400.0, accuracy: 0.001)

        let resolved = try XCTUnwrap(
            EntryTableLayout.resolvedDerivativesUnrealizedPnL(entry: entryWithoutRaw, computed: computedWithoutRaw)
        )
        XCTAssertEqual(resolved, 400.0, accuracy: 0.001)
        XCTAssertNil(EntryTableLayout.resolvedDerivativesUnrealizedPnL(entry: entryWithoutRaw, computed: nil))
    }

    func testDerivativesUnrealizedCellPrefersSuppliedRawOverride() throws {
        var config = FundConfig()
        config.fund_type = .derivatives
        let entries = derivativesUnrealizedEntries()
        let rows = computeEntryRows(entries: entries, config: config)

        // Entry index 3 supplies raw broker unrealized_pnl = 275.50 (mark-to-market would be $400.00)
        let entryWithRaw = entries[3]
        let computedWithRaw = rows[3]
        XCTAssertEqual(entryWithRaw.unrealized_pnl, 275.50)

        let resolvedWithComputed = try XCTUnwrap(
            EntryTableLayout.resolvedDerivativesUnrealizedPnL(entry: entryWithRaw, computed: computedWithRaw)
        )
        XCTAssertEqual(resolvedWithComputed, 275.50, accuracy: 0.001)

        // Raw broker value must still win even if computed differs or is unavailable
        let resolvedAgainstDifferentComputed = try XCTUnwrap(
            EntryTableLayout.resolvedDerivativesUnrealizedPnL(entry: entryWithRaw, computed: rows[2])
        )
        XCTAssertEqual(resolvedAgainstDifferentComputed, 275.50, accuracy: 0.001)

        let resolvedWithoutComputed = try XCTUnwrap(
            EntryTableLayout.resolvedDerivativesUnrealizedPnL(entry: entryWithRaw, computed: nil)
        )
        XCTAssertEqual(resolvedWithoutComputed, 275.50, accuracy: 0.001)
    }

    // MARK: - Closed Fund Reopen & Action Gating

    func testClosedFundCannotTakeActionOrAutoOpenAddEntry() {
        XCTAssertFalse(FundDetailView.canTakeAction(status: .closed))
        XCTAssertTrue(FundDetailView.canTakeAction(status: .active))
        XCTAssertTrue(FundDetailView.canTakeAction(status: nil))

        XCTAssertFalse(FundDetailView.shouldAutoShowAddEntry(pending: true, status: .closed))
        XCTAssertFalse(FundDetailView.shouldAutoShowAddEntry(pending: false, status: .active))
        XCTAssertFalse(FundDetailView.shouldAutoShowAddEntry(pending: true, status: .active, isEditorActive: true))
        XCTAssertFalse(FundDetailView.shouldAutoShowAddEntry(pending: true, status: nil, isEditorActive: true))
        XCTAssertTrue(FundDetailView.shouldAutoShowAddEntry(pending: true, status: .active))
        XCTAssertTrue(FundDetailView.shouldAutoShowAddEntry(pending: true, status: nil))
    }

    func testShouldApplyReopenCompletionChecksGenerationAndFundIdentity() {
        XCTAssertTrue(FundDetailViewModel.shouldApplyReopenCompletion(
            requestGeneration: 2,
            requestFundId: "broker-a",
            currentGeneration: 2,
            currentFundId: "broker-a"
        ))
        XCTAssertFalse(FundDetailViewModel.shouldApplyReopenCompletion(
            requestGeneration: 2,
            requestFundId: "broker-a",
            currentGeneration: 3,
            currentFundId: "broker-a"
        ))
        XCTAssertFalse(FundDetailViewModel.shouldApplyReopenCompletion(
            requestGeneration: 2,
            requestFundId: "broker-a",
            currentGeneration: 2,
            currentFundId: "broker-b"
        ))
        XCTAssertFalse(FundDetailViewModel.shouldApplyReopenCompletion(
            requestGeneration: 2,
            requestFundId: "broker-a",
            currentGeneration: 2,
            currentFundId: nil
        ))
    }

    func testShouldHandleExternalDeletionSkipsInFlightRenamesAndPreservesTrueDeletions() {
        // Missing fund during an in-flight rename must NOT trigger external-deletion fallback.
        XCTAssertFalse(FundDetailView.shouldHandleExternalDeletion(
            isLoaded: true,
            wasDeleted: false,
            hasFund: false,
            hasSummary: false,
            isRenaming: true
        ))
        // True external deletion (loaded, not locally deleted, missing fund, not renaming) must trigger fallback.
        XCTAssertTrue(FundDetailView.shouldHandleExternalDeletion(
            isLoaded: true,
            wasDeleted: false,
            hasFund: false,
            hasSummary: false,
            isRenaming: false
        ))
        // Already marked locally deleted, still loading, or still present must NOT trigger fallback.
        XCTAssertFalse(FundDetailView.shouldHandleExternalDeletion(
            isLoaded: true,
            wasDeleted: true,
            hasFund: false,
            hasSummary: false,
            isRenaming: false
        ))
        XCTAssertFalse(FundDetailView.shouldHandleExternalDeletion(
            isLoaded: false,
            wasDeleted: false,
            hasFund: false,
            hasSummary: false,
            isRenaming: false
        ))
        XCTAssertFalse(FundDetailView.shouldHandleExternalDeletion(
            isLoaded: true,
            wasDeleted: false,
            hasFund: true,
            hasSummary: true,
            isRenaming: false
        ))
        // Existing fund whose summary is not ready yet must NOT be treated as externally deleted.
        XCTAssertFalse(FundDetailView.shouldHandleExternalDeletion(
            isLoaded: true,
            wasDeleted: false,
            hasFund: true,
            hasSummary: false,
            isRenaming: false
        ))
        // Pending/evicted fund or active read error must NOT trigger external-deletion fallback.
        XCTAssertFalse(FundDetailView.shouldHandleExternalDeletion(
            isLoaded: true,
            wasDeleted: false,
            hasFund: false,
            hasSummary: false,
            isRenaming: false,
            isPending: true
        ))
        XCTAssertFalse(FundDetailView.shouldHandleExternalDeletion(
            isLoaded: true,
            wasDeleted: false,
            hasFund: false,
            hasSummary: false,
            isRenaming: false,
            hasReadError: true
        ))
    }

    func testUnavailableStateTransitionsForMissingSummaryPendingAndReadError() {
        // Fund exists but summary isn't ready: bounded loading first, then retryable summaryUnavailable.
        XCTAssertEqual(
            FundDetailView.unavailableState(
                hasFund: true,
                isPending: false,
                isUnreadablePending: false,
                readError: nil,
                summaryLoadTimedOut: false
            ),
            .loading
        )
        XCTAssertEqual(
            FundDetailView.unavailableState(
                hasFund: true,
                isPending: false,
                isUnreadablePending: false,
                readError: nil,
                summaryLoadTimedOut: true
            ),
            .summaryUnavailable
        )
        // Pending fund waiting on iCloud vs unreadable local pending fund.
        XCTAssertEqual(
            FundDetailView.unavailableState(
                hasFund: false,
                isPending: true,
                isUnreadablePending: false,
                readError: nil,
                summaryLoadTimedOut: false
            ),
            .waitingForICloud
        )
        XCTAssertEqual(
            FundDetailView.unavailableState(
                hasFund: false,
                isPending: true,
                isUnreadablePending: true,
                readError: nil,
                summaryLoadTimedOut: false
            ),
            .unreadablePending
        )
        // Read error takes precedence and surfaces retryable error state.
        XCTAssertEqual(
            FundDetailView.unavailableState(
                hasFund: false,
                isPending: false,
                isUnreadablePending: false,
                readError: "Couldn’t read your portfolio files.",
                summaryLoadTimedOut: false
            ),
            .readError("Couldn’t read your portfolio files.")
        )
    }

    func testCanReopenDisablesWhileReopeningOrRenaming() {
        XCTAssertTrue(FundDetailView.canReopen(isReopening: false, isRenaming: false))
        XCTAssertFalse(FundDetailView.canReopen(isReopening: true, isRenaming: false))
        XCTAssertFalse(FundDetailView.canReopen(isReopening: false, isRenaming: true))
        XCTAssertFalse(FundDetailView.canReopen(isReopening: true, isRenaming: true))
    }

    // MARK: - Helpers

    private func derivativesUnrealizedEntries() -> [FundEntry] {
        [
            FundEntry(date: "2025-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-02", value: 0, cash: 10000, action: .BUY, amount: 2000, price: 1000, contracts: 2),
            // No raw unrealized_pnl: mark-to-market = (1200 - 1100) * 4 = 400
            FundEntry(date: "2025-01-05", value: 0, cash: 10000, action: .BUY, amount: 2400, price: 1200, contracts: 2),
            // Explicit raw broker override: should take precedence over mark-to-market
            FundEntry(date: "2025-01-06", value: 0, cash: 10000, action: .HOLD, unrealized_pnl: 275.50)
        ]
    }

    private func stockEntries() -> [FundEntry] {
        [
            FundEntry(date: "2025-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-02", value: 1000, cash: 9000, action: .BUY, amount: 1000, shares: 10, price: 100),
            FundEntry(date: "2025-01-10", value: 1200, cash: 9000, action: .HOLD)
        ]
    }

    private func makeRow(extracted: Double) -> ComputedEntryRow {
        ComputedEntryRow(
            extracted: extracted,
            realized: 0,
            liquidPnl: 0,
            realizedApy: 0,
            liquidApy: 0,
            isClosingEntry: false,
            invested: 0,
            unrealized: 0,
            sumShares: 0,
            sumExtracted: 0,
            sumExpenses: 0,
            sumCashInterest: 0,
            sumDividends: 0
        )
    }
}

final class FundDetailPresentationTests: XCTestCase {

    // MARK: - Helpers

    private func makeSummary(
        fundType: FundType,
        status: FundStatus = .active,
        currentValue: Double = 10_000,
        realizedAPY: Double = 0.045,
        cashInterestUsd: Double = 125.50,
        totalExpenses: Double = 0,
        entries: [FundEntry]? = nil
    ) -> FundSummary {
        var config = fundTypeDefaults[fundType]!
        config.platform = "robinhood"
        config.ticker = fundType == .cash ? "CASH" : "VOO"
        config.status = status

        let resolvedEntries = entries ?? [
            FundEntry(date: "2025-01-01", value: currentValue, cash: currentValue, action: .DEPOSIT, amount: currentValue),
            FundEntry(date: "2025-04-01", value: status == .closed ? 0 : currentValue, cash: status == .closed ? 0 : currentValue, action: status == .closed ? .WITHDRAW : .HOLD, amount: status == .closed ? currentValue : nil),
        ]

        let fund = FundData(
            platform: "robinhood",
            ticker: config.ticker ?? "VOO",
            config: config,
            entries: resolvedEntries
        )

        let metrics = FundMetrics(
            id: fund.id,
            platform: fund.platform,
            ticker: fund.ticker,
            status: status,
            fundType: fundType,
            category: config.category,
            fundSize: currentValue,
            currentValue: currentValue,
            startInput: currentValue,
            daysActive: 90,
            timeWeightedFundSize: currentValue,
            realizedGains: cashInterestUsd - totalExpenses,
            unrealizedGains: 0,
            realizedAPY: realizedAPY,
            liquidAPY: realizedAPY,
            projectedAnnualReturn: 0,
            gainUsd: cashInterestUsd - totalExpenses,
            gainPct: 0,
            totalDividends: 0,
            totalExpenses: totalExpenses,
            totalCashInterest: cashInterestUsd
        )

        var state = FundState()
        state.actualValueUsd = currentValue
        state.realizedGainsUsd = cashInterestUsd - totalExpenses
        state.cashInterestUsd = cashInterestUsd

        return FundSummary(fund, metrics: metrics, state: state, asOfDate: "2025-04-01")
    }

    // MARK: - Header Gating

    func testConfigSummaryPresentationForStockAndCryptoPreservesDCAMetadata() {
        for fundType in [FundType.stock, FundType.crypto] {
            let config = fundTypeDefaults[fundType]!
            let features = getFeatures(fundType)
            var state = FundState()
            state.cashAvailableUsd = 500

            let presentation = FundDetailView.configSummaryPresentation(
                config: config,
                features: features,
                state: state,
                lastMarginAvailable: nil
            )

            XCTAssertTrue(presentation.showAccumulateBadge, "\(fundType) should show Accumulate/Harvest badge")
            XCTAssertTrue(presentation.showStrategyLeadingDetails, "\(fundType) should show DCA strategy details")
            XCTAssertTrue(presentation.showCashDetail, "\(fundType) with positive cash should show cash chip")
            XCTAssertFalse(presentation.showMarginDetail)
            XCTAssertTrue(presentation.showStrategyRow)
        }
    }

    func testConfigSummaryPresentationForCashHidesAccumulateBadgeAndStrategyRow() {
        let config = fundTypeDefaults[.cash]!
        let features = getFeatures(.cash)
        var state = FundState()
        state.cashAvailableUsd = 10_000

        let presentation = FundDetailView.configSummaryPresentation(
            config: config,
            features: features,
            state: state,
            lastMarginAvailable: 500
        )

        XCTAssertFalse(presentation.showAccumulateBadge, "Cash fund must hide Accumulate/Harvest badge despite non-nil default")
        XCTAssertFalse(presentation.showStrategyLeadingDetails, "Cash fund must hide DCA strategy details")
        XCTAssertFalse(presentation.showCashDetail)
        XCTAssertFalse(presentation.showMarginDetail)
        XCTAssertFalse(presentation.showStrategyRow, "Cash fund must hide second strategy row")
    }

    func testConfigSummaryPresentationForDerivativesHidesDCAButKeepsTrailingChipsWhenPresent() {
        let config = fundTypeDefaults[.derivatives]!
        let features = getFeatures(.derivatives)

        // Derivatives with positive cash and margin available: hide DCA, keep trailing chips.
        var activeState = FundState()
        activeState.cashAvailableUsd = 2_500
        let withChips = FundDetailView.configSummaryPresentation(
            config: config,
            features: features,
            state: activeState,
            lastMarginAvailable: 1_200
        )
        XCTAssertFalse(withChips.showAccumulateBadge, "Derivatives must hide Harvest/Accumulate badge")
        XCTAssertFalse(withChips.showStrategyLeadingDetails, "Derivatives must hide zeroed DCA strategy details")
        XCTAssertTrue(withChips.showCashDetail, "Derivatives must keep Cash / Platform cash chip when positive")
        XCTAssertTrue(withChips.showMarginDetail, "Derivatives must keep Margin chip when margin_enabled and positive")
        XCTAssertTrue(withChips.showStrategyTrailingDetails)
        XCTAssertTrue(withChips.showStrategyRow, "Strategy row stays visible when trailing chips are present")

        // Derivatives with no cash and no margin available: hide the empty second row.
        let emptyState = FundState()
        let withoutChips = FundDetailView.configSummaryPresentation(
            config: config,
            features: features,
            state: emptyState,
            lastMarginAvailable: 0
        )
        XCTAssertFalse(withoutChips.showAccumulateBadge)
        XCTAssertFalse(withoutChips.showStrategyLeadingDetails)
        XCTAssertFalse(withoutChips.showStrategyTrailingDetails)
        XCTAssertFalse(withoutChips.showStrategyRow, "Empty strategy row must be hidden")
    }

    // MARK: - State Card Routing & Cash State Stats

    func testStateCardKindRoutesActiveCashClosedAndOtherFundTypes() {
        XCTAssertEqual(FundDetailView.stateCardKind(for: makeSummary(fundType: .cash, status: .active)), .cash)
        XCTAssertEqual(FundDetailView.stateCardKind(for: makeSummary(fundType: .cash, status: .closed)), .closed)
        XCTAssertEqual(FundDetailView.stateCardKind(for: makeSummary(fundType: .stock, status: .active)), .active)
        XCTAssertEqual(FundDetailView.stateCardKind(for: makeSummary(fundType: .crypto, status: .active)), .active)
        XCTAssertEqual(FundDetailView.stateCardKind(for: makeSummary(fundType: .derivatives, status: .active)), .active)
        XCTAssertEqual(FundDetailView.stateCardKind(for: makeSummary(fundType: .stock, status: .closed)), .closed)
    }

    func testCashFundStateCardStatsPositiveInterestAndZeroExpenses() {
        let summary = makeSummary(
            fundType: .cash,
            status: .active,
            currentValue: 10_125.50,
            realizedAPY: 0.045,
            cashInterestUsd: 125.50,
            totalExpenses: 0
        )

        let stats = CashFundStateCard.stats(for: summary, dollarDecimals: 2)
        XCTAssertEqual(stats, [
            CashFundStateCard.StatItem(
                label: "Balance",
                value: formatCurrencyFull(10_125.50, decimals: 2),
                color: .textPrimary,
                trend: .neutral
            ),
            CashFundStateCard.StatItem(
                label: "Interest",
                value: "+\(formatCurrencyFull(125.50, decimals: 2))",
                color: .brandMint,
                trend: .inflow
            ),
            CashFundStateCard.StatItem(
                label: "Realized APY",
                value: formatPercent(0.045),
                color: .brandMint,
                trend: .gain
            ),
            CashFundStateCard.StatItem(
                label: "Expenses",
                value: formatCurrencyFull(0, decimals: 2),
                color: .textPrimary,
                trend: .neutral
            ),
        ])
    }

    func testCashFundStateCardStatsZeroInterestAndNonzeroExpenses() {
        let summary = makeSummary(
            fundType: .cash,
            status: .active,
            currentValue: 5_000,
            realizedAPY: -0.012,
            cashInterestUsd: 0,
            totalExpenses: 15.25
        )

        let stats = CashFundStateCard.stats(for: summary, dollarDecimals: 2)
        XCTAssertEqual(stats, [
            CashFundStateCard.StatItem(
                label: "Balance",
                value: formatCurrencyFull(5_000, decimals: 2),
                color: .textPrimary,
                trend: .neutral
            ),
            CashFundStateCard.StatItem(
                label: "Interest",
                value: "+\(formatCurrencyFull(0, decimals: 2))",
                color: .brandMint,
                trend: .neutral
            ),
            CashFundStateCard.StatItem(
                label: "Realized APY",
                value: formatPercent(-0.012),
                color: .destructiveText,
                trend: .loss
            ),
            CashFundStateCard.StatItem(
                label: "Expenses",
                value: formatCurrencyFull(-15.25, decimals: 2),
                color: .destructiveText,
                trend: .outflow
            ),
        ])
    }

    func testCashFundStateCardStatsZeroAPYUsesMutedColor() {
        let summary = makeSummary(
            fundType: .cash,
            status: .active,
            currentValue: 1_000,
            realizedAPY: 0,
            cashInterestUsd: 0,
            totalExpenses: 0
        )

        let stats = CashFundStateCard.stats(for: summary, dollarDecimals: 2)
        XCTAssertEqual(stats[2], CashFundStateCard.StatItem(
            label: "Realized APY",
            value: formatPercent(0),
            color: .textMuted,
            trend: .neutral
        ))
    }

    // MARK: - Cached Entry Flags on FundSummary

    func testFundSummaryCachesCapturedProfitAndShareFlags() {
        var config = FundConfig()
        config.fund_type = .stock

        let emptyFund = FundData(platform: "p", ticker: "empty", config: config, entries: [])
        let emptySummary = FundSummary(emptyFund, asOfDate: "2026-01-15")
        XCTAssertFalse(emptySummary.hasCapturedProfitEntries)
        XCTAssertFalse(emptySummary.hasNonzeroShares)

        let buyNoShares = FundData(
            platform: "p",
            ticker: "buy",
            config: config,
            entries: [
                FundEntry(date: "2026-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: 0),
                FundEntry(date: "2026-01-05", value: 1_050, action: .SELL, amount: 0),
            ]
        )
        let buyNoSharesSummary = FundSummary(buyNoShares, asOfDate: "2026-01-15")
        XCTAssertFalse(buyNoSharesSummary.hasCapturedProfitEntries, "Zero-amount SELL must not count as captured profit")
        XCTAssertFalse(buyNoSharesSummary.hasNonzeroShares, "Zero shares must not count as nonzero shares")

        let dividendFund = FundData(
            platform: "p",
            ticker: "div",
            config: config,
            entries: [FundEntry(date: "2026-01-01", value: 1_000, dividend: 12.5)]
        )
        let dividendSummary = FundSummary(dividendFund, asOfDate: "2026-01-15")
        XCTAssertTrue(dividendSummary.hasCapturedProfitEntries)
        XCTAssertFalse(dividendSummary.hasNonzeroShares)

        let interestFund = FundData(
            platform: "p",
            ticker: "int",
            config: config,
            entries: [FundEntry(date: "2026-01-01", value: 1_000, cash_interest: 3.25)]
        )
        let interestSummary = FundSummary(interestFund, asOfDate: "2026-01-15")
        XCTAssertTrue(interestSummary.hasCapturedProfitEntries)
        XCTAssertFalse(interestSummary.hasNonzeroShares)

        let sellFund = FundData(
            platform: "p",
            ticker: "sell",
            config: config,
            entries: [FundEntry(date: "2026-01-01", value: 900, action: .SELL, amount: 100)]
        )
        let sellSummary = FundSummary(sellFund, asOfDate: "2026-01-15")
        XCTAssertTrue(sellSummary.hasCapturedProfitEntries)
        XCTAssertFalse(sellSummary.hasNonzeroShares)

        let sharesFund = FundData(
            platform: "p",
            ticker: "shares",
            config: config,
            entries: [FundEntry(date: "2026-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: -2.5)]
        )
        let sharesSummary = FundSummary(sharesFund, asOfDate: "2026-01-15")
        XCTAssertFalse(sharesSummary.hasCapturedProfitEntries)
        XCTAssertTrue(sharesSummary.hasNonzeroShares)

        let bothFund = FundData(
            platform: "p",
            ticker: "both",
            config: config,
            entries: [
                FundEntry(date: "2026-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: 10),
                FundEntry(date: "2026-01-10", value: 1_100, dividend: 5),
            ]
        )
        let computed = computeFundMetricsForFund(bothFund, asOfDate: "2026-01-15")
        let bothFromComputed = FundSummary(
            bothFund,
            metrics: computed.metrics,
            state: computed.state,
            asOfDate: "2026-01-15"
        )
        XCTAssertTrue(bothFromComputed.hasCapturedProfitEntries)
        XCTAssertTrue(bothFromComputed.hasNonzeroShares)
    }

    func testFundSummaryReusingPreservesCachedEntryFlags() {
        var config = FundConfig()
        config.fund_type = .stock

        let populatedFund = FundData(
            platform: "p",
            ticker: "reuse",
            config: config,
            entries: [
                FundEntry(date: "2026-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: 5),
                FundEntry(date: "2026-01-10", value: 1_100, action: .SELL, amount: 250),
            ]
        )
        let cachedTrue = FundSummary(populatedFund, asOfDate: "2026-01-15")
        XCTAssertTrue(cachedTrue.hasCapturedProfitEntries)
        XCTAssertTrue(cachedTrue.hasNonzeroShares)

        let reusedTrue = FundSummary(
            reusing: cachedTrue,
            fund: populatedFund,
            metrics: cachedTrue.metrics,
            state: cachedTrue.state
        )
        XCTAssertTrue(reusedTrue.hasCapturedProfitEntries)
        XCTAssertTrue(reusedTrue.hasNonzeroShares)

        let emptyFund = FundData(platform: "p", ticker: "reuse-empty", config: config, entries: [])
        let cachedFalse = FundSummary(emptyFund, asOfDate: "2026-01-15")
        let reusedFalse = FundSummary(
            reusing: cachedFalse,
            fund: emptyFund,
            metrics: cachedFalse.metrics,
            state: cachedFalse.state
        )
        XCTAssertFalse(reusedFalse.hasCapturedProfitEntries)
        XCTAssertFalse(reusedFalse.hasNonzeroShares)
    }

    func testFundSummaryEntryFlagsFallbackToLiveEntriesWhenUnsynced() {
        var config = FundConfig()
        config.fund_type = .stock

        let staleEmptyFund = FundData(platform: "p", ticker: "sync-test", config: config, entries: [])
        let staleEmptySummary = FundSummary(staleEmptyFund, asOfDate: "2026-01-15")
        XCTAssertFalse(staleEmptySummary.hasCapturedProfitEntries)
        XCTAssertFalse(staleEmptySummary.hasNonzeroShares)

        let updatedFund = FundData(
            platform: "p",
            ticker: "sync-test",
            config: config,
            entries: [
                FundEntry(date: "2026-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: 4),
                FundEntry(date: "2026-01-10", value: 1_100, dividend: 15),
            ]
        )

        // When summaries are synced, O(1) cached summary flags are returned without scanning fund.entries.
        XCTAssertFalse(FundSummary.hasCapturedProfitEntries(for: updatedFund, summary: staleEmptySummary, hasSyncedSummaries: true))
        XCTAssertFalse(FundSummary.hasNonzeroShares(for: updatedFund, summary: staleEmptySummary, hasSyncedSummaries: true))

        // While summaries are unsynced (persistence/recompute in flight), live fund.entries are evaluated.
        XCTAssertTrue(FundSummary.hasCapturedProfitEntries(for: updatedFund, summary: staleEmptySummary, hasSyncedSummaries: false))
        XCTAssertTrue(FundSummary.hasNonzeroShares(for: updatedFund, summary: staleEmptySummary, hasSyncedSummaries: false))

        // Conversely, removing profit/share entries reflects immediately while unsynced.
        let stalePopulatedSummary = FundSummary(updatedFund, asOfDate: "2026-01-15")
        XCTAssertTrue(FundSummary.hasCapturedProfitEntries(for: staleEmptyFund, summary: stalePopulatedSummary, hasSyncedSummaries: true))
        XCTAssertTrue(FundSummary.hasNonzeroShares(for: staleEmptyFund, summary: stalePopulatedSummary, hasSyncedSummaries: true))
        XCTAssertFalse(FundSummary.hasCapturedProfitEntries(for: staleEmptyFund, summary: stalePopulatedSummary, hasSyncedSummaries: false))
        XCTAssertFalse(FundSummary.hasNonzeroShares(for: staleEmptyFund, summary: stalePopulatedSummary, hasSyncedSummaries: false))
    }
}

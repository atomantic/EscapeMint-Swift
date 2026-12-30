import SwiftUI
import XCTest
@testable import EscapeMint

final class DashboardStateTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var utcCalendar: Calendar!

    override func setUp() {
        super.setUp()
        suiteName = "net.shadowpuppet.EscapeMint.tests.dashboard.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        utcCalendar = calendar
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        utcCalendar = nil
        super.tearDown()
    }

    // MARK: - DismissedAlertsStore

    func testDismissedAlertsPersistWithinSameCalendarDay() {
        let morning = makeUTCDate(year: 2026, month: 5, day: 10, hour: 8)
        let evening = makeUTCDate(year: 2026, month: 5, day: 10, hour: 23)

        DismissedAlertsStore.save(["coinbase-btc", "robinhood-spxl"], to: defaults, now: morning, calendar: utcCalendar)

        let loaded = DismissedAlertsStore.load(from: defaults, now: evening, calendar: utcCalendar)
        XCTAssertEqual(loaded, ["coinbase-btc", "robinhood-spxl"])
    }

    func testDismissedAlertsPruneEntriesFromPriorCalendarDay() {
        let yesterday = makeUTCDate(year: 2026, month: 5, day: 10, hour: 22)
        let today = makeUTCDate(year: 2026, month: 5, day: 11, hour: 1)

        DismissedAlertsStore.save(["coinbase-btc", "robinhood-spxl"], to: defaults, now: yesterday, calendar: utcCalendar)

        let loaded = DismissedAlertsStore.load(from: defaults, now: today, calendar: utcCalendar)
        XCTAssertTrue(loaded.isEmpty)
        XCTAssertNil(defaults.object(forKey: AppStorageKeys.dismissedAlerts), "Stale snooze dictionary should be removed when empty after pruning")
    }

    func testDismissedAlertsPruneOnlyStaleEntriesAndRetainToday() {
        let today = makeUTCDate(year: 2026, month: 5, day: 11, hour: 9)
        defaults.set(
            [
                "stale-fund": "2026-05-10",
                "today-fund": "2026-05-11"
            ],
            forKey: AppStorageKeys.dismissedAlerts
        )

        let loaded = DismissedAlertsStore.load(from: defaults, now: today, calendar: utcCalendar)
        XCTAssertEqual(loaded, ["today-fund"])

        let stored = defaults.dictionary(forKey: AppStorageKeys.dismissedAlerts) as? [String: String]
        XCTAssertEqual(stored, ["today-fund": "2026-05-11"])
    }

    func testSavingEmptyDismissedAlertsRemovesStoredKey() {
        let today = makeUTCDate(year: 2026, month: 5, day: 11, hour: 9)
        DismissedAlertsStore.save(["coinbase-btc"], to: defaults, now: today, calendar: utcCalendar)
        XCTAssertNotNil(defaults.object(forKey: AppStorageKeys.dismissedAlerts))

        DismissedAlertsStore.save([], to: defaults, now: today, calendar: utcCalendar)
        XCTAssertNil(defaults.object(forKey: AppStorageKeys.dismissedAlerts))
    }

    @MainActor
    func testDismissedAlertsStoreTracksUnsnoozedCountAndNotifiesOnChange() {
        let today = makeUTCDate(year: 2026, month: 5, day: 11, hour: 9)
        let calendar = utcCalendar!
        let store = DismissedAlertsStore(
            defaults: defaults,
            now: { today },
            calendar: { calendar }
        )
        let alerts = [
            makeActionableFund(id: "coinbase-btc", ticker: "btc"),
            makeActionableFund(id: "robinhood-spxl", ticker: "spxl")
        ]
        var changeSnapshots: [Set<String>] = []
        store.onChange = { changeSnapshots.append($0) }

        XCTAssertEqual(store.unsnoozedCount(for: alerts), 2)

        store.dismiss("coinbase-btc")
        XCTAssertEqual(store.dismissedIds, ["coinbase-btc"])
        XCTAssertEqual(store.unsnoozedCount(for: alerts), 1)
        XCTAssertEqual(DismissedAlertsStore.load(from: defaults, now: today, calendar: calendar), ["coinbase-btc"])

        // Snoozing the last due fund reduces unsnoozed count to 0.
        store.dismiss("robinhood-spxl")
        XCTAssertEqual(store.unsnoozedCount(for: alerts), 0)

        // Restoring all alerts brings the full count back.
        store.restore(ids: alerts.map(\.id))
        XCTAssertTrue(store.dismissedIds.isEmpty)
        XCTAssertEqual(store.unsnoozedCount(for: alerts), 2)
        XCTAssertNil(defaults.object(forKey: AppStorageKeys.dismissedAlerts))
        XCTAssertEqual(changeSnapshots, [
            ["coinbase-btc"],
            ["coinbase-btc", "robinhood-spxl"],
            []
        ])
    }

    @MainActor
    func testDismissedAlertsStoreRefreshesOnDayRolloverAndCalendarNotification() async {
        var currentDate = makeUTCDate(year: 2026, month: 5, day: 11, hour: 23)
        let nextDay = makeUTCDate(year: 2026, month: 5, day: 12, hour: 0)
        let calendar = utcCalendar!
        let center = NotificationCenter()
        let store = DismissedAlertsStore(
            defaults: defaults,
            now: { currentDate },
            calendar: { calendar },
            notificationCenter: center
        )
        let alerts = [
            makeActionableFund(id: "coinbase-btc", ticker: "btc"),
            makeActionableFund(id: "robinhood-spxl", ticker: "spxl")
        ]
        var changeCount = 0
        store.onChange = { _ in changeCount += 1 }

        store.dismiss("coinbase-btc")
        XCTAssertEqual(store.unsnoozedCount(for: alerts), 1)
        XCTAssertEqual(changeCount, 1)

        // Same day refresh is a no-op.
        XCTAssertFalse(store.refresh())
        XCTAssertEqual(changeCount, 1)

        // Advance past midnight and post .NSCalendarDayChanged.
        currentDate = nextDay
        center.post(name: .NSCalendarDayChanged, object: nil)
        await Task.yield()
        await Task.yield()

        XCTAssertTrue(store.dismissedIds.isEmpty)
        XCTAssertEqual(store.unsnoozedCount(for: alerts), 2)
        XCTAssertEqual(changeCount, 2)
        XCTAssertNil(defaults.object(forKey: AppStorageKeys.dismissedAlerts))
    }

    // MARK: - ActionableFundsBanner counts & visibility

    func testBannerHeaderCountTracksVisibleFundsWhenDismissedAreHidden() {
        let alerts = [
            makeActionableFund(id: "coinbase-btc", ticker: "btc"),
            makeActionableFund(id: "robinhood-spxl", ticker: "spxl"),
            makeActionableFund(id: "robinhood-tqqq", ticker: "tqqq")
        ]

        XCTAssertEqual(
            ActionableFundsBanner.headerCount(actionableFunds: alerts, dismissedIds: [], showDismissed: false),
            3
        )
        XCTAssertEqual(
            ActionableFundsBanner.headerCount(actionableFunds: alerts, dismissedIds: ["coinbase-btc"], showDismissed: false),
            2
        )
        XCTAssertEqual(
            ActionableFundsBanner.headerCount(actionableFunds: alerts, dismissedIds: ["coinbase-btc", "robinhood-spxl"], showDismissed: false),
            1
        )
        XCTAssertEqual(
            ActionableFundsBanner.headerCount(actionableFunds: alerts, dismissedIds: ["coinbase-btc"], showDismissed: true),
            3
        )
    }

    func testBannerVisibleFundsBecomesEmptyWhenAllAlertsDismissed() {
        let alerts = [
            makeActionableFund(id: "coinbase-btc", ticker: "btc"),
            makeActionableFund(id: "robinhood-spxl", ticker: "spxl")
        ]
        let allDismissed: Set<String> = ["coinbase-btc", "robinhood-spxl"]

        let visibleWhenHidden = ActionableFundsBanner.visibleFunds(
            from: alerts,
            dismissedIds: allDismissed,
            showDismissed: false
        )
        XCTAssertTrue(visibleWhenHidden.isEmpty)

        let visibleWhenShown = ActionableFundsBanner.visibleFunds(
            from: alerts,
            dismissedIds: allDismissed,
            showDismissed: true
        )
        XCTAssertEqual(visibleWhenShown.count, 2)
    }

    func testBannerHeaderTitlePluralization() {
        XCTAssertEqual(ActionableFundsBanner.headerTitle(count: 1), "1 fund needs attention")
        XCTAssertEqual(ActionableFundsBanner.headerTitle(count: 2), "2 funds need attention")
    }

    // MARK: - Dashboard segment & chart loading gating

    func testChartLoadingGatingForIOSAndMacOS() {
        XCTAssertFalse(DashboardView.shouldLoadCharts(isMacOS: false, showCharts: true, segment: .funds))
        XCTAssertTrue(DashboardView.shouldLoadCharts(isMacOS: false, showCharts: false, segment: .analytics))
        XCTAssertTrue(DashboardView.shouldLoadCharts(isMacOS: true, showCharts: true, segment: .funds))
        XCTAssertFalse(DashboardView.shouldLoadCharts(isMacOS: true, showCharts: false, segment: .analytics))
    }

    func testDashboardGridBalancesHistoryWithAndWithoutMargin() {
        let charts = CardGrid(minimumWidth: 290, spacing: 10, maxColumns: 4)
        XCTAssertEqual(charts.rowCounts(for: 7, width: 1238), [4, 3])
        XCTAssertEqual(charts.rowCounts(for: 6, width: 1238), [3, 3])
        XCTAssertEqual(charts.rowCounts(for: 7, width: 920), [3, 2, 2])
        XCTAssertEqual(charts.rowCounts(for: 0, width: 0), [])
        XCTAssertEqual(CardGrid.balancedColumns(count: 4, capacity: 3), 2)
        XCTAssertEqual(CardGrid.balancedColumns(count: 5, capacity: 3), 3)
    }

    func testFundChartsFillWideRowsAndRespectMinimumWidths() {
        let charts = CardGrid(minimumWidth: 290)
        XCTAssertEqual(charts.rowCounts(for: 3, width: 1238), [3])
        XCTAssertEqual(charts.rowCounts(for: 2, width: 1238), [2])
        XCTAssertEqual(charts.rowCounts(for: 1, width: 1238), [1])
        XCTAssertEqual(charts.rowCounts(for: 2, width: 592), [2])
        XCTAssertEqual(charts.rowCounts(for: 2, width: 591), [1, 1])
        XCTAssertEqual(charts.rowCounts(for: 2, width: 0), [1, 1])
    }

    func testMacOSChartsDefaultOff() {
        XCTAssertFalse(DashboardView.defaultShowCharts)
    }

    // MARK: - Platform filter persistence

    func testPersistedPlatformFilterResolution() {
        let empty = DashboardFilterPersistence.resolvePersistedPlatform(
            stored: "",
            availablePlatforms: ["coinbase", "robinhood"],
            isCompleteSnapshot: true
        )
        XCTAssertNil(empty.effectivePlatform)
        XCTAssertFalse(empty.shouldResetStored)

        let existing = DashboardFilterPersistence.resolvePersistedPlatform(
            stored: "robinhood",
            availablePlatforms: ["coinbase", "robinhood"],
            isCompleteSnapshot: false
        )
        XCTAssertEqual(existing.effectivePlatform, "robinhood")
        XCTAssertFalse(existing.shouldResetStored)

        let missingWhileLoading = DashboardFilterPersistence.resolvePersistedPlatform(
            stored: "robinhood",
            availablePlatforms: [],
            isCompleteSnapshot: false
        )
        XCTAssertNil(missingWhileLoading.effectivePlatform)
        XCTAssertFalse(missingWhileLoading.shouldResetStored, "Incomplete snapshot must not wipe persisted platform filter")

        let missingAfterCompleteLoad = DashboardFilterPersistence.resolvePersistedPlatform(
            stored: "robinhood",
            availablePlatforms: ["coinbase"],
            isCompleteSnapshot: true
        )
        XCTAssertNil(missingAfterCompleteLoad.effectivePlatform)
        XCTAssertTrue(missingAfterCompleteLoad.shouldResetStored, "Removed platform should reset persisted filter to All once snapshot is complete")
    }

    // MARK: - Charts empty states

    func testChartsEmptyReasonStates() {
        XCTAssertNil(DashboardView.chartsEmptyReason(
            isLoaded: false,
            hasActiveFunds: false,
            hasClosedFunds: true,
            chartDataAvailable: false,
            platformFilter: "coinbase"
        ))

        XCTAssertNil(DashboardView.chartsEmptyReason(
            isLoaded: true,
            hasActiveFunds: true,
            hasClosedFunds: false,
            chartDataAvailable: true,
            platformFilter: nil
        ))

        let closedPlatform = DashboardView.chartsEmptyReason(
            isLoaded: true,
            hasActiveFunds: false,
            hasClosedFunds: true,
            chartDataAvailable: false,
            platformFilter: "coinbase"
        )
        XCTAssertEqual(closedPlatform, .closedOnly(platform: "coinbase"))
        XCTAssertTrue(closedPlatform?.message.contains("Coinbase") == true)
        XCTAssertTrue(closedPlatform?.message.contains("active funds with entries") == true)

        let closedAll = DashboardView.chartsEmptyReason(
            isLoaded: true,
            hasActiveFunds: false,
            hasClosedFunds: true,
            chartDataAvailable: false,
            platformFilter: nil
        )
        XCTAssertEqual(closedAll, .closedOnly(platform: nil))
        XCTAssertTrue(closedAll?.message.contains("active funds with entries") == true)

        let noEntries = DashboardView.chartsEmptyReason(
            isLoaded: true,
            hasActiveFunds: true,
            hasClosedFunds: false,
            chartDataAvailable: false,
            platformFilter: nil
        )
        XCTAssertEqual(noEntries, .noEntries)
    }

    // MARK: - FundAllocationChart aggregation & colors

    func testFundAllocationAggregatesBeyondTenIntoOtherWithDistinctColors() {
        let values: [Double] = [1200, 1100, 1000, 900, 800, 700, 600, 500, 400, 300, 200, 100]
        let summaries = values.enumerated().map { index, value in
            makeSummary(
                ticker: String(format: "f%02d", index + 1),
                value: value,
                category: .volatility
            )
        }

        let slices = FundAllocationChart.makeSlices(from: summaries)
        XCTAssertEqual(slices.count, 11)
        XCTAssertEqual(slices.last?.label, "Other")
        XCTAssertEqual(slices.last?.value ?? 0, 300, accuracy: 0.001)
        XCTAssertEqual(slices.last?.color, FundAllocationChart.otherSliceColor)

        let totalFromSlices = slices.reduce(0.0) { $0 + $1.value }
        let expectedTotal = values.reduce(0.0, +)
        XCTAssertEqual(totalFromSlices, expectedTotal, accuracy: 0.001)

        let topTenColors = slices.prefix(10).map(\.color)
        XCTAssertEqual(topTenColors, Array(Color.fundPalette.prefix(10)))
    }

    func testFundAllocationOmitsOtherWhenTenOrFewerPositiveFunds() {
        let summaries = [
            makeSummary(ticker: "btc", value: 500, category: .sov),
            makeSummary(ticker: "eth", value: 300, category: .volatility),
            makeSummary(ticker: "zero", value: 0, category: .volatility),
        ]

        let slices = FundAllocationChart.makeSlices(from: summaries)
        XCTAssertEqual(slices.count, 2)
        XCTAssertEqual(slices.map(\.label), ["BTC", "ETH"])
        XCTAssertEqual(slices.map(\.color), Array(Color.fundPalette.prefix(2)))
    }

    func testAllocationCompactLegendExposesOtherSliceWhenPresent() {
        let values: [Double] = [1200, 1100, 1000, 900, 800, 700, 600, 500, 400, 300, 200, 100]
        let summaries = values.enumerated().map { index, value in
            makeSummary(
                ticker: String(format: "f%02d", index + 1),
                value: value,
                category: .volatility
            )
        }
        let slices = FundAllocationChart.makeSlices(from: summaries)

        let legend = AllocationPieChart.compactLegendSlices(
            from: slices,
            preserveTrailingSlice: slices.count > FundAllocationChart.maxIndividualSlices
        )
        XCTAssertEqual(legend.visible.count, AllocationPieChart.maxVisibleLegendSlices)
        XCTAssertEqual(legend.visible.map(\.label), ["F01", "F02", "F03", "F04", "F05", "Other"])
        XCTAssertEqual(legend.visible.last?.value ?? 0, 300, accuracy: 0.001)
        XCTAssertEqual(legend.visible.last?.color, FundAllocationChart.otherSliceColor)
        XCTAssertEqual(legend.omittedCount, 5)
    }

    func testAllocationCompactLegendStandardTruncationWithoutOtherSlice() {
        let values: [Double] = [800, 700, 600, 500, 400, 300, 200, 100]
        let summaries = values.enumerated().map { index, value in
            makeSummary(
                ticker: String(format: "f%02d", index + 1),
                value: value,
                category: .volatility
            )
        }
        let slices = FundAllocationChart.makeSlices(from: summaries)

        let legend = AllocationPieChart.compactLegendSlices(
            from: slices,
            preserveTrailingSlice: slices.count > FundAllocationChart.maxIndividualSlices
        )
        XCTAssertEqual(legend.visible.map(\.label), ["F01", "F02", "F03", "F04", "F05", "F06"])
        XCTAssertEqual(legend.omittedCount, 2)
    }

    // MARK: - CollapsedPlatformsStore

    func testCollapsedPlatformsSnapshotCompletenessRejectsRecoveryAndPendingStates() {
        // Recovery reload sets isLoaded before summaries match the current fund generation.
        XCTAssertFalse(CollapsedPlatformsStore.isCompletePortfolioSnapshot(
            isLoaded: true, readError: nil, pendingFundCount: 0, hasSyncedSummaries: false
        ))
        // iCloud startup can finish initial pass while funds are still pending download.
        XCTAssertFalse(CollapsedPlatformsStore.isCompletePortfolioSnapshot(
            isLoaded: true, readError: nil, pendingFundCount: 2, hasSyncedSummaries: true
        ))
        // Read error must not seed empty defaults.
        XCTAssertFalse(CollapsedPlatformsStore.isCompletePortfolioSnapshot(
            isLoaded: true, readError: "Couldn't read", pendingFundCount: 0, hasSyncedSummaries: true
        ))
        // Complete snapshot (loaded, no error, no pending funds, synced summaries).
        XCTAssertTrue(CollapsedPlatformsStore.isCompletePortfolioSnapshot(
            isLoaded: true, readError: nil, pendingFundCount: 0, hasSyncedSummaries: true
        ))
    }

    func testCollapsedPlatformsDefersSeedingAndMergesPreSeedUserOverrides() {
        let key = AppStorageKeys.dashboardCollapsed

        // User toggles sections while snapshot is incomplete: keep overrides in memory without persisting.
        let pendingOverrides: [String: Bool] = [
            "active:fidelity": true,
            "closed:coinbase": false
        ]
        let beforeComplete = CollapsedPlatformsStore.loadOrSeedDefault(
            forKey: key,
            closedPlatforms: [],
            isCompleteSnapshot: false,
            pendingOverrides: pendingOverrides,
            defaults: defaults
        )
        XCTAssertEqual(beforeComplete.keys, ["active:fidelity"])
        XCTAssertFalse(beforeComplete.didResolve)
        XCTAssertNil(defaults.stringArray(forKey: key))

        // Once the complete snapshot arrives, closed defaults merge with the user's pre-seed overrides.
        let afterComplete = CollapsedPlatformsStore.loadOrSeedDefault(
            forKey: key,
            closedPlatforms: ["robinhood", "coinbase"],
            isCompleteSnapshot: true,
            pendingOverrides: pendingOverrides,
            defaults: defaults
        )
        XCTAssertEqual(afterComplete.keys, ["active:fidelity", "closed:robinhood"])
        XCTAssertTrue(afterComplete.didResolve)
        XCTAssertEqual(
            Set(defaults.stringArray(forKey: key) ?? []),
            ["active:fidelity", "closed:robinhood"]
        )
    }

    func testCollapsedPlatformsHonorsExplicitEmptySavedPreference() {
        let key = AppStorageKeys.sidebarCollapsed
        CollapsedPlatformsStore.save([], forKey: key, defaults: defaults)

        // An existing saved preference resolves immediately even before snapshot completion.
        let loaded = CollapsedPlatformsStore.loadOrSeedDefault(
            forKey: key,
            closedPlatforms: ["robinhood"],
            isCompleteSnapshot: false,
            defaults: defaults
        )
        XCTAssertTrue(loaded.keys.isEmpty)
        XCTAssertTrue(loaded.didResolve)
    }

    // MARK: - Allocation Chart Empty States & Table Columns

    func testAllocationChartsProduceEmptySlicesForZeroValueActiveFunds() {
        let zeroValueEntries = [FundEntry(date: "2026-01-01", value: 0, action: .SELL, amount: 1000)]
        let zeroFund = FundData(
            platform: "robinhood",
            ticker: "tqqq",
            config: FundConfig(fund_type: .stock, status: .active, category: .volatility),
            entries: zeroValueEntries
        )
        let summaries = [FundSummary(zeroFund, asOfDate: "2026-01-15")]

        XCTAssertTrue(FundAllocationChart.makeSlices(from: summaries).isEmpty)
        XCTAssertTrue(PlatformAllocationChart.makeSlices(from: summaries).isEmpty)
        XCTAssertTrue(PortfolioAllocationChart.shouldShowEmptyState(
            categoryCount: 0,
            marginAvailable: 0,
            marginBorrowed: 0
        ))
        XCTAssertFalse(PortfolioAllocationChart.shouldShowEmptyState(
            categoryCount: 0,
            marginAvailable: 500,
            marginBorrowed: 0
        ))
        XCTAssertFalse(PortfolioAllocationChart.shouldShowEmptyState(
            categoryCount: 1,
            marginAvailable: 0,
            marginBorrowed: 0
        ))

        XCTAssertFalse(AllocationChartEmptyState.message.isEmpty)
        XCTAssertEqual(
            AllocationChartEmptyState.accessibilityLabel(for: "Fund Allocation"),
            "Fund Allocation. \(AllocationChartEmptyState.message)"
        )
    }

    @MainActor
    func testDashboardTableColumnsSpellOutRealizedAndLiquidAPY() {
        let labels = DashboardView.fundTableColumnSpecs.map(\.label)
        XCTAssertTrue(labels.contains("Realized APY"))
        XCTAssertTrue(labels.contains("Liquid APY"))
        XCTAssertFalse(labels.contains("R.APY"))
        XCTAssertFalse(labels.contains("L.APY"))
    }

    func testDashboardTableClosedFundUsesEffectiveMetricsAndMatchesGridAndVoiceOver() throws {
        // Staggered purchases before a full sale make time-weighted fund size ($1,500)
        // diverge from closed total invested ($2,000), so closedMetrics.apy differs from raw APY.
        let closedEntries = [
            FundEntry(date: "2024-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: 10),
            FundEntry(date: "2024-04-01", value: 1_000, action: .BUY, amount: 1_000, shares: 10),
            FundEntry(date: "2024-07-01", value: 2_400, action: .SELL, amount: 2_400, shares: 20),
        ]
        let closedFund = FundData(
            platform: "robinhood",
            ticker: "nvda",
            config: FundConfig(fund_type: .stock, status: .closed, category: .volatility),
            entries: closedEntries
        )
        let summary = FundSummary(closedFund, asOfDate: "2026-01-01")
        let closedMetrics = try XCTUnwrap(summary.closedMetrics)

        let rowMetrics = DashboardView.fundTableRowMetrics(for: summary)
        XCTAssertEqual(rowMetrics.realized, closedMetrics.netGainUsd, accuracy: 0.0001)
        XCTAssertEqual(rowMetrics.realizedAPY, closedMetrics.apy, accuracy: 0.0001)
        XCTAssertEqual(rowMetrics.liquidGain, closedMetrics.netGainUsd, accuracy: 0.0001)
        XCTAssertEqual(rowMetrics.liquidAPY, closedMetrics.apy, accuracy: 0.0001)
        XCTAssertNotEqual(rowMetrics.realizedAPY, summary.realizedAPY)
        XCTAssertNotEqual(rowMetrics.liquidAPY, summary.liquidAPY)

        // Dashboard Grid (FundCardView) and Dashboard Table produce identical Realized gain and Realized APY.
        let cardStats = FundCardView.stats(for: summary)
        XCTAssertEqual(cardStats.first(where: { $0.label == "Realized $" })?.value, formatCurrencySigned(rowMetrics.realized))
        XCTAssertEqual(cardStats.first(where: { $0.label == "Realized %" })?.value, formatPercentSigned(rowMetrics.realizedAPY))

        // VoiceOver table row columns match the same four effective values and gain signs.
        let columns = DashboardView.fundTableRowColumns(summary)
        let columnsByName = Dictionary(uniqueKeysWithValues: columns.map { ($0.name, $0.value) })
        XCTAssertEqual(columnsByName["Status"], "Closed")
        XCTAssertEqual(columnsByName["Realized"], "\(formatCurrencySigned(closedMetrics.netGainUsd)), gain")
        XCTAssertEqual(columnsByName["Realized APY"], "\(formatPercentSigned(closedMetrics.apy)), gain")
        XCTAssertEqual(columnsByName["Liquid"], "\(formatCurrencySigned(closedMetrics.netGainUsd)), gain")
        XCTAssertEqual(columnsByName["Liquid APY"], "\(formatPercentSigned(closedMetrics.apy)), gain")

        // Negative closed fund verifies loss wording in VoiceOver matches negative effective metrics.
        let lossEntries = [
            FundEntry(date: "2024-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: 10),
            FundEntry(date: "2024-07-01", value: 800, action: .SELL, amount: 800, shares: 10),
        ]
        let lossFund = FundData(
            platform: "robinhood",
            ticker: "pypl",
            config: FundConfig(fund_type: .stock, status: .closed, category: .volatility),
            entries: lossEntries
        )
        let lossSummary = FundSummary(lossFund, asOfDate: "2026-01-01")
        let lossClosedMetrics = try XCTUnwrap(lossSummary.closedMetrics)
        let lossRowMetrics = DashboardView.fundTableRowMetrics(for: lossSummary)
        XCTAssertEqual(lossRowMetrics.realized, lossClosedMetrics.netGainUsd, accuracy: 0.0001)
        XCTAssertEqual(lossRowMetrics.realizedAPY, lossClosedMetrics.apy, accuracy: 0.0001)
        XCTAssertEqual(lossRowMetrics.liquidGain, lossClosedMetrics.netGainUsd, accuracy: 0.0001)
        XCTAssertEqual(lossRowMetrics.liquidAPY, lossClosedMetrics.apy, accuracy: 0.0001)

        let lossColumns = Dictionary(
            uniqueKeysWithValues: DashboardView.fundTableRowColumns(lossSummary).map { ($0.name, $0.value) }
        )
        XCTAssertEqual(lossColumns["Realized"], "\(formatCurrencySigned(lossClosedMetrics.netGainUsd)), loss")
        XCTAssertEqual(lossColumns["Realized APY"], "\(formatPercentSigned(lossClosedMetrics.apy)), loss")
        XCTAssertEqual(lossColumns["Liquid"], "\(formatCurrencySigned(lossClosedMetrics.netGainUsd)), loss")
        XCTAssertEqual(lossColumns["Liquid APY"], "\(formatPercentSigned(lossClosedMetrics.apy)), loss")
    }

    func testDashboardTableClosedFundWithoutClosedMetricsFallsBackToStateAndMetrics() {
        let fund = FundData(
            platform: "coinbase",
            ticker: "sol",
            config: FundConfig(fund_type: .crypto, status: .closed, category: .volatility),
            entries: []
        )
        let metrics = FundMetrics(
            id: fund.id,
            platform: fund.platform,
            ticker: fund.ticker,
            status: .closed,
            fundType: .crypto,
            category: .volatility,
            fundSize: 4_000,
            currentValue: 0,
            startInput: 4_000,
            daysActive: 100,
            timeWeightedFundSize: 4_000,
            realizedGains: 250,
            unrealizedGains: -50,
            realizedAPY: 0.12,
            liquidAPY: 0.09,
            projectedAnnualReturn: 0,
            gainUsd: -50,
            gainPct: 0,
            totalDividends: 0,
            totalExpenses: 0,
            totalCashInterest: 0
        )
        var state = FundState()
        state.realizedGainsUsd = 250
        let summary = FundSummary(fund, metrics: metrics, state: state, asOfDate: "2026-01-15")

        XCTAssertNil(summary.closedMetrics)
        let rowMetrics = DashboardView.fundTableRowMetrics(for: summary)
        XCTAssertEqual(rowMetrics, DashboardView.FundTableRowMetrics(
            realized: 250,
            realizedAPY: 0.12,
            liquidGain: 200,
            liquidAPY: 0.09
        ))

        let columns = Dictionary(
            uniqueKeysWithValues: DashboardView.fundTableRowColumns(summary).map { ($0.name, $0.value) }
        )
        XCTAssertEqual(columns["Status"], "Closed")
        XCTAssertEqual(columns["Realized"], "\(formatCurrencySigned(250)), gain")
        XCTAssertEqual(columns["Realized APY"], "\(formatPercentSigned(0.12)), gain")
        XCTAssertEqual(columns["Liquid"], "\(formatCurrencySigned(200)), gain")
        XCTAssertEqual(columns["Liquid APY"], "\(formatPercentSigned(0.09)), gain")
    }

    func testDashboardTableActiveFundPreservesActiveMetricsAndVoiceOverColumns() {
        let fund = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: FundConfig(fund_type: .crypto, status: .active, category: .sov),
            entries: [
                FundEntry(date: "2025-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: 0.01),
                FundEntry(date: "2025-07-01", value: 1_300, action: .HOLD, dividend: 40),
            ]
        )
        let summary = FundSummary(fund, asOfDate: "2026-01-01")

        XCTAssertNil(summary.closedMetrics)
        let rowMetrics = DashboardView.fundTableRowMetrics(for: summary)
        XCTAssertEqual(rowMetrics.realized, summary.state.realizedGainsUsd, accuracy: 0.0001)
        XCTAssertEqual(rowMetrics.realizedAPY, summary.realizedAPY, accuracy: 0.0001)
        XCTAssertEqual(rowMetrics.liquidGain, summary.liquidGain, accuracy: 0.0001)
        XCTAssertEqual(rowMetrics.liquidAPY, summary.liquidAPY, accuracy: 0.0001)

        let columns = DashboardView.fundTableRowColumns(summary)
        let columnsByName = Dictionary(uniqueKeysWithValues: columns.map { ($0.name, $0.value) })
        XCTAssertNil(columnsByName["Status"])
        XCTAssertEqual(columnsByName["Realized"], AccessibleTableColumn.signed("Realized", formattedValue: formatCurrencySigned(summary.state.realizedGainsUsd), numericValue: summary.state.realizedGainsUsd).value)
        XCTAssertEqual(columnsByName["Realized APY"], AccessibleTableColumn.signed("Realized APY", formattedValue: formatPercentSigned(summary.realizedAPY), numericValue: summary.realizedAPY).value)
        XCTAssertEqual(columnsByName["Liquid"], AccessibleTableColumn.signed("Liquid", formattedValue: formatCurrencySigned(summary.liquidGain), numericValue: summary.liquidGain).value)
        XCTAssertEqual(columnsByName["Liquid APY"], AccessibleTableColumn.signed("Liquid APY", formattedValue: formatPercentSigned(summary.liquidAPY), numericValue: summary.liquidAPY).value)
    }

    // MARK: - Helpers

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int) -> Date {
        let components = DateComponents(
            calendar: utcCalendar,
            timeZone: utcCalendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour
        )
        return utcCalendar.date(from: components)!
    }

    private func makeActionableFund(id: String, ticker: String) -> ActionableFund {
        let fund = FundData(
            platform: "test",
            ticker: ticker,
            config: FundConfig(fund_type: .stock, status: .active),
            entries: []
        )
        return ActionableFund(id: id, fund: fund, daysOverdue: 5, intervalDays: 7)
    }

    private func makeSummary(ticker: String, value: Double, category: FundCategory) -> FundSummary {
        let entries = value > 0
            ? [FundEntry(date: "2026-01-01", value: value, action: .HOLD, fund_size: value)]
            : []
        let fund = FundData(
            platform: "test",
            ticker: ticker,
            config: FundConfig(fund_type: .stock, status: .active, category: category),
            entries: entries
        )
        return FundSummary(fund, asOfDate: "2026-01-15")
    }
}

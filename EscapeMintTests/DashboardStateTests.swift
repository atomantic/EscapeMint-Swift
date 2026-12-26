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
}

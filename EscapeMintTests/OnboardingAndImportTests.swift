import LocalAuthentication
import SwiftUI
import XCTest
import UniformTypeIdentifiers
import os
@testable import EscapeMint

private actor MockImportRecorder {
    var lastBackupURL: URL?
    var lastReplacingExisting: Bool?
    var lastDirectoryURL: URL?
    var backupImportCount = 0

    func recordBackupImport(url: URL, replacingExisting: Bool) {
        lastBackupURL = url
        lastReplacingExisting = replacingExisting
        backupImportCount += 1
    }

    func recordDirectoryImport(url: URL) {
        lastDirectoryURL = url
    }
}

/// Holds a mock import open until the test releases it.
private actor ImportGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private enum MockImportError: LocalizedError {
    case unreadableBackup
    case directoryFailed

    var errorDescription: String? {
        switch self {
        case .unreadableBackup: return "Invalid backup JSON"
        case .directoryFailed: return "No fund files found"
        }
    }
}

@MainActor
final class OnboardingAndImportTests: XCTestCase {

    // MARK: - Welcome Flow & Strategy Guide Structure

    func testWelcomeFlowHasThreeSteps() {
        XCTAssertEqual(WelcomeStep.allCases, [.overview, .trackingAndModes, .getStarted])
        XCTAssertEqual(WelcomeStep.allCases.count, 3)
    }

    func testStrategyGuideRetainsAllFourteenStepsWithDisclaimers() {
        XCTAssertEqual(introSteps.count, 14)
        XCTAssertTrue(introSteps.first?.showDisclaimer == true)
        XCTAssertTrue(introSteps.last?.showDisclaimer == true)
    }

    func testPortfolioEmptyStateViewBuildsInDefaultAndCompactModes() {
        let defaultView = PortfolioEmptyStateView(
            onCreateFund: {},
            onImport: {},
            onExploreSampleData: {},
            onOpenStrategyGuide: {}
        )
        XCTAssertFalse(defaultView.isImporting)
        XCTAssertFalse(defaultView.isLoadingSampleData)
        XCTAssertTrue(defaultView.showsFooterDisclaimer)
        XCTAssertFalse(defaultView.usesCompactLayout)
        XCTAssertNil(defaultView.titleFocus)
        _ = defaultView.body

        let compactView = PortfolioEmptyStateView(
            isImporting: true,
            isLoadingSampleData: true,
            showsFooterDisclaimer: false,
            usesCompactLayout: true,
            onCreateFund: {},
            onImport: {},
            onExploreSampleData: {},
            onOpenStrategyGuide: {}
        )
        XCTAssertTrue(compactView.isImporting)
        XCTAssertTrue(compactView.isLoadingSampleData)
        XCTAssertFalse(compactView.showsFooterDisclaimer)
        XCTAssertTrue(compactView.usesCompactLayout)
        _ = compactView.body
    }

    func testFinancialDisclaimerBannerBuildsWithExpectedCopy() {
        let banner = FinancialDisclaimerBanner()
        XCTAssertEqual(FinancialDisclaimerBanner.title, "Financial Disclaimer")
        XCTAssertTrue(FinancialDisclaimerBanner.summary.contains("does not provide financial advice"))
        XCTAssertTrue(FinancialDisclaimerBanner.liabilityNotice.contains("accept no liability for any financial losses"))
        _ = banner.body
    }

    func testLaunchWelcomeGatingBlocksWhenLockedAndPresentsAfterUnlock() {
        XCTAssertTrue(ContentView.isLockScreenActive(isAuthEnabled: true, isUnlocked: false))
        XCTAssertFalse(ContentView.isLockScreenActive(isAuthEnabled: true, isUnlocked: true))
        XCTAssertFalse(ContentView.isLockScreenActive(isAuthEnabled: false, isUnlocked: false))

        // Locked at launch: welcome sheet must never present over LockScreenView.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: true,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: true
            ),
            .deferUntilReady
        )

        // Once unlocked on first run or with showIntroOnLaunch enabled, welcome presents once.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: false
            ),
            .present
        )
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: true,
                showIntroOnLaunch: true
            ),
            .present
        )

        // Already handled in this launch, or launched with -loadTestData, or completed without showIntroOnLaunch.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: true,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: true
            ),
            .skip(markIntroCompleted: false)
        )
        // If locking interrupted an open welcome sheet, unlocking in the same session reopens it.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: true,
                welcomeDismissedByLock: true,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: false
            ),
            .present
        )
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: true,
                hasHandledLaunchWelcome: true,
                welcomeDismissedByLock: true,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: false
            ),
            .deferUntilReady
        )
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: true,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: true
            ),
            .skip(markIntroCompleted: false)
        )
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: true,
                showIntroOnLaunch: false
            ),
            .skip(markIntroCompleted: false)
        )
    }

    func testLaunchWelcomeDecisionWaitsForStoreLoadAndSkipsWhenFundsExist() {
        // Must defer while configs have not loaded yet.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: false,
                isLoaded: false,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: false
            ),
            .deferUntilReady
        )

        // Must defer while configs are loaded but initial fund loading is still in progress.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: false,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: false
            ),
            .deferUntilReady
        )

        // Returning iCloud user on a new device: skip welcome and mark introCompleted locally.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: true,
                introCompleted: false,
                showIntroOnLaunch: false
            ),
            .skip(markIntroCompleted: true)
        )

        // Already completed onboarding with existing funds: skip without redundant write.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: true,
                introCompleted: true,
                showIntroOnLaunch: false
            ),
            .skip(markIntroCompleted: false)
        )

        // Explicit showIntroOnLaunch override still presents even when funds exist.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: true,
                introCompleted: true,
                showIntroOnLaunch: true
            ),
            .present
        )

        // Brand-new device with zero loaded funds presents welcome once loading completes.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: false,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: false
            ),
            .present
        )

        // Locked device defers even when store finished loading in the background.
        XCTAssertEqual(
            ContentView.launchWelcomeDecision(
                isLocked: true,
                hasHandledLaunchWelcome: false,
                isLoadingTestData: false,
                isConfigLoaded: true,
                isLoaded: true,
                hasExistingFunds: false,
                introCompleted: false,
                showIntroOnLaunch: false
            ),
            .deferUntilReady
        )
    }

    func testWelcomeFlowViewAdaptsPortfolioContext() {
        let emptyView = WelcomeFlowView(isPresented: .constant(true))
        XCTAssertEqual(emptyView.existingFundCount, 0)
        XCTAssertFalse(emptyView.hasExistingFunds)
        _ = emptyView.body

        let populatedView = WelcomeFlowView(
            isPresented: .constant(true),
            existingFundCount: 3
        )
        XCTAssertEqual(populatedView.existingFundCount, 3)
        XCTAssertTrue(populatedView.hasExistingFunds)
        XCTAssertEqual(
            WelcomeFlowView.existingPortfolioSubtitle(fundCount: 1),
            "You already have 1 fund tracked. Add another fund, import a backup, or load sample data."
        )
        XCTAssertEqual(
            WelcomeFlowView.existingPortfolioSubtitle(fundCount: 3),
            "You already have 3 funds tracked. Add another fund, import a backup, or load sample data."
        )
        XCTAssertTrue(
            WelcomeFlowView.existingPortfolioSampleDataSubtitle.localizedCaseInsensitiveContains("replaces")
        )
        XCTAssertTrue(
            WelcomeFlowView.existingPortfolioSampleDataSubtitle.localizedCaseInsensitiveContains("demo funds")
        )
        XCTAssertTrue(
            WelcomeFlowView.existingPortfolioSampleDataSubtitle.localizedCaseInsensitiveContains("real funds")
        )
        XCTAssertTrue(WelcomeFlowView.shouldRunInlineSampleData(hasExistingFunds: false, hasInlineHandler: true))
        XCTAssertFalse(WelcomeFlowView.shouldRunInlineSampleData(hasExistingFunds: true, hasInlineHandler: true))
        XCTAssertFalse(WelcomeFlowView.shouldRunInlineSampleData(hasExistingFunds: false, hasInlineHandler: false))
        _ = populatedView.body
    }

    func testRootLaunchWelcomeSampleDataRequiresConfirmationWhenPopulatedAndKeepsEmptyOneClick() {
        // Empty first-run preserves one-click inline sample data loading.
        XCTAssertTrue(ContentView.allowsInlineSampleDataLoad(hasExistingFunds: false))
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .exploreSampleData,
                requiresSampleDataConfirmation: false,
                isDataBusy: false
            ),
            .loadSampleData
        )

        // Populated launch welcome (e.g. showIntroOnLaunch) must route through replacement confirmation.
        XCTAssertFalse(ContentView.allowsInlineSampleDataLoad(hasExistingFunds: true))
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .exploreSampleData,
                requiresSampleDataConfirmation: true,
                isDataBusy: false
            ),
            .confirmLoadSampleData
        )

        // Busy data operations ignore duplicate sample-data and import triggers.
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .exploreSampleData,
                requiresSampleDataConfirmation: true,
                isDataBusy: true
            ),
            .ignored
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .exploreSampleData,
                requiresSampleDataConfirmation: false,
                isDataBusy: true
            ),
            .ignored
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .importBackup,
                requiresSampleDataConfirmation: true,
                isDataBusy: false
            ),
            .importBackup
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .importBackup,
                requiresSampleDataConfirmation: true,
                isDataBusy: true
            ),
            .ignored
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .createFund,
                requiresSampleDataConfirmation: true,
                isDataBusy: true
            ),
            .createFund
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .openStrategyGuide,
                requiresSampleDataConfirmation: true,
                isDataBusy: true
            ),
            .openStrategyGuide
        )

        // Shared dispatch routes each outcome to the matching handler and ignores `.ignored`.
        var dispatched: [String] = []
        let outcomes: [WelcomeDismissOutcome] = [
            .createFund,
            .importBackup,
            .loadSampleData,
            .confirmLoadSampleData,
            .openStrategyGuide,
            .ignored,
        ]
        for outcome in outcomes {
            WelcomeFlowView.dispatchWelcomeDismiss(
                outcome,
                onCreateFund: { dispatched.append("createFund") },
                onImportBackup: { dispatched.append("importBackup") },
                onLoadSampleData: { dispatched.append("loadSampleData") },
                onConfirmLoadSampleData: { dispatched.append("confirmLoadSampleData") },
                onOpenStrategyGuide: { dispatched.append("openStrategyGuide") }
            )
        }
        XCTAssertEqual(
            dispatched,
            ["createFund", "importBackup", "loadSampleData", "confirmLoadSampleData", "openStrategyGuide"]
        )

        // Shared replacement confirmation copy warns when test funds exist.
        XCTAssertFalse(
            SampleDataBanner.loadConfirmationMessage(hasExistingTestFunds: false)
                .contains("Existing test funds will be replaced.")
        )
        XCTAssertTrue(
            SampleDataBanner.loadConfirmationMessage(hasExistingTestFunds: true)
                .contains("Existing test funds will be replaced.")
        )

        let realFund = FundData(platform: "robinhood", ticker: "spy", config: FundConfig(), entries: [])
        let testFund = FundData(platform: "coinbasetest", ticker: "btc", config: FundConfig(), entries: [])
        XCTAssertFalse(SampleDataBanner.hasExistingTestFunds(funds: [realFund], pendingFunds: []))
        XCTAssertTrue(SampleDataBanner.hasExistingTestFunds(funds: [realFund, testFund], pendingFunds: []))
        XCTAssertTrue(SampleDataBanner.hasExistingTestFunds(funds: [realFund], pendingFunds: [testFund]))
    }

    func testSettingsViewWelcomeDismissRoutesSampleDataThroughConfirmationAndDetectsTestFunds() {
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .exploreSampleData,
                requiresSampleDataConfirmation: true,
                isDataBusy: false
            ),
            .confirmLoadSampleData
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .exploreSampleData,
                requiresSampleDataConfirmation: true,
                isDataBusy: true
            ),
            .ignored
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .importBackup,
                requiresSampleDataConfirmation: true,
                isDataBusy: false
            ),
            .importBackup
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .importBackup,
                requiresSampleDataConfirmation: true,
                isDataBusy: true
            ),
            .ignored
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .createFund,
                requiresSampleDataConfirmation: true,
                isDataBusy: true
            ),
            .createFund
        )
        XCTAssertEqual(
            WelcomeFlowView.welcomeDismissOutcome(
                for: .openStrategyGuide,
                requiresSampleDataConfirmation: true,
                isDataBusy: true
            ),
            .openStrategyGuide
        )

        let realFund = FundData(
            platform: "robinhood",
            ticker: "spy",
            config: FundConfig(),
            entries: []
        )
        let testFund = FundData(
            platform: "coinbasetest",
            ticker: "btc",
            config: FundConfig(),
            entries: []
        )

        XCTAssertFalse(SettingsView.hasExistingTestFunds(
            refresherTestFundCount: 0,
            funds: [realFund],
            pendingFunds: []
        ))
        XCTAssertTrue(SettingsView.hasExistingTestFunds(
            refresherTestFundCount: 1,
            funds: [realFund],
            pendingFunds: []
        ))
        XCTAssertTrue(SettingsView.hasExistingTestFunds(
            refresherTestFundCount: 0,
            funds: [realFund, testFund],
            pendingFunds: []
        ))
        XCTAssertTrue(SettingsView.hasExistingTestFunds(
            refresherTestFundCount: 0,
            funds: [realFund],
            pendingFunds: [testFund]
        ))
    }

    func testSettingsAndIntroGuideNavigationFocusMainWindowBeforePosting() {
        var settingsEvents: [String] = []
        SettingsView.navigateToDashboard(
            showMainWindow: { settingsEvents.append("showMainWindow") },
            postSelectDashboard: { settingsEvents.append("selectDashboard") }
        )
        XCTAssertEqual(settingsEvents, ["showMainWindow", "selectDashboard"])

        var backtestEvents: [String] = []
        IntroGuideView.navigate(
            to: .backtest,
            showMainWindow: { backtestEvents.append("showMainWindow") },
            postSelectBacktest: { backtestEvents.append("selectBacktest") },
            postSelectDashboard: { backtestEvents.append("selectDashboard") }
        )
        XCTAssertEqual(backtestEvents, ["showMainWindow", "selectBacktest"])

        var dashboardEvents: [String] = []
        IntroGuideView.navigate(
            to: .dashboard,
            showMainWindow: { dashboardEvents.append("showMainWindow") },
            postSelectBacktest: { dashboardEvents.append("selectBacktest") },
            postSelectDashboard: { dashboardEvents.append("selectDashboard") }
        )
        XCTAssertEqual(dashboardEvents, ["showMainWindow", "selectDashboard"])

        // Default showMainWindow must stay safe under unit tests (no AppKit window calls).
        SettingsView.navigateToDashboard()
        IntroGuideView.navigate(to: .backtest)
        IntroGuideView.navigate(to: .dashboard)
    }

    func testModeComparisonPreloaderRecoversWhenHistoricalDataLoadsLater() async {
        let testCache = BacktestCache.makeForTesting()
        let preloader = ModeComparisonPreloader(cache: testCache)

        // Calling preload() before BacktestCache finishes loading must not permanently block computation.
        preloader.preload()
        XCTAssertNil(preloader.harvestResult)
        XCTAssertNil(preloader.accumulateResult)

        // Historical data arrives later (as happens when startLoading(prioritizeGuide: false) completes).
        let prices: [HistoricalData.PricePoint] = [
            .init(date: "2024-01-01", value: 40),
            .init(date: "2024-01-08", value: 44),
            .init(date: "2024-01-15", value: 42),
            .init(date: "2024-01-22", value: 48),
            .init(date: "2024-01-29", value: 52),
        ]
        let tqqq = HistoricalData(
            ticker: "TQQQ", name: "TQQQ", type: "etf",
            startDate: "2024-01-01", endDate: "2024-01-29",
            dataPoints: prices.count, prices: prices, dividends: nil
        )
        testCache.setHistoricalDataForTesting(["TQQQ": tqqq])
        preloader.onHistoricalDataLoaded()
        await preloader.waitForCompletionForTesting()

        XCTAssertNotNil(preloader.harvestResult)
        XCTAssertNotNil(preloader.accumulateResult)
    }

    func testModeComparisonPreloaderSkipsUnrequestedLoadNotification() async {
        let testCache = BacktestCache.makeForTesting()
        let preloader = ModeComparisonPreloader(cache: testCache)

        let tqqq = HistoricalData(
            ticker: "TQQQ", name: "TQQQ", type: "etf",
            startDate: "2024-01-01", endDate: "2024-01-15",
            dataPoints: 3,
            prices: [
                .init(date: "2024-01-01", value: 40),
                .init(date: "2024-01-08", value: 45),
                .init(date: "2024-01-15", value: 50),
            ],
            dividends: nil
        )
        testCache.setHistoricalDataForTesting(["TQQQ": tqqq])
        preloader.onHistoricalDataLoaded()
        await preloader.waitForCompletionForTesting()

        // No wasted background work when Strategy Guide was never opened.
        XCTAssertNil(preloader.harvestResult)
        XCTAssertNil(preloader.accumulateResult)
    }

    func testImportPickerModesExposeExpectedUTTypes() {
        XCTAssertEqual(PortfolioImportPickerMode.backupJSONOnly.allowedContentTypes, [.json])
        XCTAssertEqual(PortfolioImportPickerMode.backupOrFolder.allowedContentTypes, [.json, .folder])
    }

    // MARK: - PortfolioImportCoordinator Validation

    func testValidateValidBackupJSONEnablesMergeAndReplace() async {
        let backupURL = URL(filePath: "/tmp/escapemint-backup-valid.json", directoryHint: .notDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 4 },
                importFromBackupJSON: { _, _ in 4 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 2 }
            )
        )

        coordinator.pendingBackupImportURL = backupURL
        await coordinator.validateBackupImport(from: backupURL)

        XCTAssertTrue(coordinator.isShowingRestoreAlert)
        XCTAssertTrue(coordinator.canConfirmRestore)
        XCTAssertFalse(coordinator.pendingBackupCountFailed)
        XCTAssertEqual(coordinator.pendingBackupFundCount, 4)
        XCTAssertEqual(coordinator.existingFundCount, 2)
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("4 funds"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("You have 2 now"))
    }

    func testValidateInvalidBackupJSONShowsFailureAndDisablesRestore() async {
        let backupURL = URL(filePath: "/tmp/escapemint-backup-corrupt.json", directoryHint: .notDirectory)
        var retriedModes: [PortfolioImportPickerMode] = []
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in throw MockImportError.unreadableBackup },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 1 }
            ),
            activity: DataActivityTracker(),
            presentPicker: { mode in
                retriedModes.append(mode)
            }
        )

        coordinator.pickerMode = .backupOrFolder
        coordinator.pendingBackupImportURL = backupURL
        await coordinator.validateBackupImport(from: backupURL)

        XCTAssertFalse(coordinator.isShowingRestoreAlert)
        XCTAssertFalse(coordinator.canConfirmRestore)
        XCTAssertFalse(coordinator.pendingBackupCountFailed)
        XCTAssertNil(coordinator.pendingBackupImportURL)
        XCTAssertNil(coordinator.pendingBackupFundCount)
        XCTAssertEqual(coordinator.bannerMessage?.severity, .error)
        XCTAssertEqual(coordinator.bannerMessage?.isPersistent, true)
        XCTAssertEqual(coordinator.bannerMessage?.copyLabel, "Copy Error")
        XCTAssertEqual(coordinator.bannerMessage?.copyText, coordinator.bannerMessage?.message)
        XCTAssertEqual(coordinator.bannerMessage?.retryLabel, "Retry")
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("Invalid backup JSON") == true)
        XCTAssertNotNil(coordinator.bannerMessage?.onRetry)

        coordinator.bannerMessage?.onRetry?()
        XCTAssertEqual(retriedModes, [.backupOrFolder])
    }

    func testFileImporterNonCancellationFailureSurfacesPersistentErrorBannerWithRetry() {
        var retriedModes: [PortfolioImportPickerMode] = []
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 0 },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 0 }
            ),
            activity: DataActivityTracker(),
            presentPicker: { mode in
                retriedModes.append(mode)
            }
        )

        coordinator.pickerMode = .backupOrFolder
        coordinator.beginFileImporterPresentation()
        let permissionError = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadNoPermissionError,
            userInfo: [NSLocalizedDescriptionKey: "You don’t have permission to view this file."]
        )
        coordinator.handleFileImporterResult(.failure(permissionError))

        XCTAssertEqual(coordinator.bannerMessage?.severity, .error)
        XCTAssertEqual(coordinator.bannerMessage?.isPersistent, true)
        XCTAssertEqual(coordinator.bannerMessage?.copyLabel, "Copy Error")
        XCTAssertEqual(coordinator.bannerMessage?.copyText, coordinator.bannerMessage?.message)
        XCTAssertEqual(coordinator.bannerMessage?.retryLabel, "Retry")
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("permission") == true)
        XCTAssertNotNil(coordinator.bannerMessage?.onRetry)

        let bannerCoordinator = BannerCoordinator()
        ContentView.reconcileImportBanner(coordinator: bannerCoordinator, importCoordinator: coordinator)
        XCTAssertEqual(bannerCoordinator.activeBanner?.severity, .error)
        XCTAssertEqual(bannerCoordinator.activeBanner?.isPersistent, true)
        XCTAssertEqual(bannerCoordinator.activeBanner?.copyLabel, "Copy Error")
        XCTAssertEqual(bannerCoordinator.activeBanner?.copyText, coordinator.bannerMessage?.copyText)
        XCTAssertNotNil(bannerCoordinator.activeBanner?.onRetry)

        bannerCoordinator.activeBanner?.onRetry?()
        XCTAssertEqual(retriedModes, [.backupOrFolder])
    }

    func testFileImporterCancellationErrorsAreIgnored() {
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 0 },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 0 }
            )
        )

        coordinator.beginFileImporterPresentation()
        coordinator.handleFileImporterResult(.failure(CancellationError()))
        XCTAssertNil(coordinator.bannerMessage)

        coordinator.beginFileImporterPresentation()
        let cocoaCancel = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        coordinator.handleFileImporterResult(.failure(cocoaCancel))
        XCTAssertNil(coordinator.bannerMessage)
    }

    func testStaleFileImporterAndValidationFailuresAreIgnored() async {
        let backupURL = URL(filePath: "/tmp/escapemint-backup-stale-error.json", directoryHint: .notDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in throw MockImportError.unreadableBackup },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 0 }
            )
        )

        // Stale fileImporter failure after lock/unlock must be ignored.
        coordinator.beginFileImporterPresentation()
        coordinator.setPresentationSuppressed(true)
        coordinator.setPresentationSuppressed(false)
        coordinator.handleFileImporterResult(.failure(MockImportError.unreadableBackup))
        XCTAssertNil(coordinator.bannerMessage)

        // Stale validation failure after cancel/lock must be ignored.
        let staleToken = coordinator.beginBackupValidation(for: backupURL)
        coordinator.cancelPendingBackupImport()
        await coordinator.validateBackupImport(from: backupURL, token: staleToken)
        XCTAssertNil(coordinator.bannerMessage)
        XCTAssertFalse(coordinator.isShowingRestoreAlert)
    }

    func testSettingsDataImportUsesUnifiedBackupOrFolderMode() {
        XCTAssertEqual(SettingsView.dataImportPickerMode, .backupOrFolder)
        XCTAssertEqual(SettingsView.dataImportPickerMode.allowedContentTypes, [.json, .folder])
        XCTAssertTrue(SettingsView.dataImportButtonTitle.localizedCaseInsensitiveContains("folder"))
        XCTAssertTrue(SettingsView.dataImportButtonTitle.localizedCaseInsensitiveContains("backup"))
    }

    func testValidateEmptyBackupJSONDisablesRestore() async {
        let backupURL = URL(filePath: "/tmp/escapemint-backup-empty.json", directoryHint: .notDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 0 },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 0 }
            )
        )

        coordinator.pendingBackupImportURL = backupURL
        await coordinator.validateBackupImport(from: backupURL)

        XCTAssertTrue(coordinator.isShowingRestoreAlert)
        XCTAssertFalse(coordinator.canConfirmRestore)
        XCTAssertFalse(coordinator.pendingBackupCountFailed)
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("no funds"))
    }

    func testCancelledBackupValidationIsIgnored() async {
        let backupURL = URL(filePath: "/tmp/escapemint-backup-stale.json", directoryHint: .notDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 3 },
                importFromBackupJSON: { _, _ in 3 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 0 }
            )
        )

        // Do not keep pendingBackupImportURL set (simulating user cancellation before completion)
        coordinator.cancelPendingBackupImport()
        await coordinator.validateBackupImport(from: backupURL)

        XCTAssertFalse(coordinator.isShowingRestoreAlert)
        XCTAssertNil(coordinator.pendingBackupFundCount)
        XCTAssertFalse(coordinator.pendingBackupCountFailed)
    }

    // MARK: - PortfolioImportCoordinator Execution

    func testPerformBackupImportMergeAndReplacePassExpectedFlags() async {
        let recorder = MockImportRecorder()
        let backupURL = URL(filePath: "/tmp/escapemint-backup.json", directoryHint: .notDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 3 },
                importFromBackupJSON: { url, replacing in
                    await recorder.recordBackupImport(url: url, replacingExisting: replacing)
                    return 3
                },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 1 }
            )
        )

        await coordinator.performBackupImport(from: backupURL, mode: .merge)
        let mergeURL = await recorder.lastBackupURL
        let mergeReplacing = await recorder.lastReplacingExisting
        XCTAssertEqual(mergeURL, backupURL)
        XCTAssertEqual(mergeReplacing, false)
        XCTAssertEqual(coordinator.bannerMessage?.message, "Merged 3 funds from backup")
        XCTAssertEqual(coordinator.bannerMessage?.severity, .success)

        await coordinator.performBackupImport(from: backupURL, mode: .replace)
        let replaceReplacing = await recorder.lastReplacingExisting
        XCTAssertEqual(replaceReplacing, true)
        XCTAssertEqual(coordinator.bannerMessage?.message, "Replaced portfolio with 3 funds from backup")
        XCTAssertEqual(coordinator.bannerMessage?.severity, .success)
    }

    func testPerformDirectoryImportSuccessAndError() async {
        let recorder = MockImportRecorder()
        let folderURL = URL(filePath: "/tmp/funds-folder", directoryHint: .isDirectory)

        let successCoordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 0 },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { url in
                    await recorder.recordDirectoryImport(url: url)
                    return 5
                },
                currentFundCount: { 0 }
            )
        )

        await successCoordinator.performDirectoryImport(from: folderURL)
        let recordedDir = await recorder.lastDirectoryURL
        XCTAssertEqual(recordedDir, folderURL)
        XCTAssertEqual(successCoordinator.bannerMessage?.message, "Imported 5 funds from folder")
        XCTAssertEqual(successCoordinator.bannerMessage?.severity, .success)

        let failingCoordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 0 },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { _ in throw MockImportError.directoryFailed },
                currentFundCount: { 0 }
            )
        )

        await failingCoordinator.performDirectoryImport(from: folderURL)
        XCTAssertEqual(failingCoordinator.bannerMessage?.severity, .error)
        XCTAssertEqual(failingCoordinator.bannerMessage?.isPersistent, true)
        XCTAssertEqual(failingCoordinator.bannerMessage?.copyLabel, "Copy Error")
        XCTAssertNotNil(failingCoordinator.bannerMessage?.copyText)
        XCTAssertTrue(failingCoordinator.bannerMessage?.message.contains("No fund files found") == true)
    }

    func testPerformBackupImportFailureEmitsPersistentErrorBannerWithCopy() async {
        let backupURL = URL(filePath: "/tmp/escapemint-backup-bad.json", directoryHint: .notDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 1 },
                importFromBackupJSON: { _, _ in throw MockImportError.unreadableBackup },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 0 }
            )
        )

        await coordinator.performBackupImport(from: backupURL, mode: .merge)
        XCTAssertEqual(coordinator.bannerMessage?.severity, .error)
        XCTAssertEqual(coordinator.bannerMessage?.isPersistent, true)
        XCTAssertEqual(coordinator.bannerMessage?.copyLabel, "Copy Error")
        XCTAssertEqual(coordinator.bannerMessage?.copyText, coordinator.bannerMessage?.message)
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("Invalid backup JSON") == true)
    }

    func testReentrantImportRequestsAreIgnoredWhileImporting() async {
        let recorder = MockImportRecorder()
        let gate = ImportGate()
        let activity = DataActivityTracker()
        let backupURL = URL(filePath: "/tmp/escapemint-backup-busy.json", directoryHint: .notDirectory)
        let folderURL = URL(filePath: "/tmp/funds-folder", directoryHint: .isDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 3 },
                importFromBackupJSON: { url, replacing in
                    await recorder.recordBackupImport(url: url, replacingExisting: replacing)
                    // Hold only the accepted replace; duplicates merge, so a lost guard fails
                    // the count instead of hanging.
                    if replacing { await gate.wait() }
                    return 3
                },
                importFromDirectory: { url in
                    await recorder.recordDirectoryImport(url: url)
                    return 1
                },
                currentFundCount: { 1 }
            ),
            activity: activity
        )
        let finished = expectation(description: "import completed")
        coordinator.onImportCompleted = { finished.fulfill() }

        coordinator.pendingBackupImportURL = backupURL
        await coordinator.validateBackupImport(from: backupURL)
        coordinator.confirmBackupImport(mode: .replace)

        // Busy and reset synchronously, before the import task has had a chance to run.
        XCTAssertTrue(coordinator.isImporting)
        XCTAssertTrue(activity.isBusy)
        XCTAssertEqual(activity.activeOperation, .importBackup)
        XCTAssertNil(coordinator.pendingBackupImportURL)
        XCTAssertNil(coordinator.pendingBackupFundCount)
        XCTAssertFalse(coordinator.pendingBackupCountFailed)

        coordinator.pickImport(mode: .backupOrFolder)
        XCTAssertFalse(coordinator.isPresentingFileImporter)
        coordinator.prepareBackupImport(from: backupURL)
        XCTAssertNil(coordinator.pendingBackupImportURL)
        coordinator.pendingBackupImportURL = backupURL
        coordinator.pendingBackupFundCount = 3
        coordinator.confirmBackupImport(mode: .merge)
        await coordinator.performBackupImport(from: backupURL, mode: .merge)
        await coordinator.performDirectoryImport(from: folderURL)

        await gate.open()
        await fulfillment(of: [finished], timeout: 5)
        await Task.yield()

        let backupImports = await recorder.backupImportCount
        let directoryURL = await recorder.lastDirectoryURL
        XCTAssertEqual(backupImports, 1)
        XCTAssertNil(directoryURL)
        XCTAssertFalse(coordinator.isImporting)
        XCTAssertFalse(activity.isBusy)
        XCTAssertNil(activity.activeOperation)
    }

    func testImportIsRefusedWhileAnotherOperationHoldsTheSharedSlot() async {
        let recorder = MockImportRecorder()
        let activity = DataActivityTracker()
        let folderURL = URL(filePath: "/tmp/funds-folder", directoryHint: .isDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 1 },
                importFromBackupJSON: { _, _ in 1 },
                importFromDirectory: { url in
                    await recorder.recordDirectoryImport(url: url)
                    return 1
                },
                currentFundCount: { 0 }
            ),
            activity: activity
        )

        XCTAssertTrue(activity.begin(.exportBackup))
        XCTAssertEqual(activity.activeOperation, .exportBackup)
        XCTAssertFalse(activity.begin(.clearAllData))
        XCTAssertEqual(activity.activeOperation, .exportBackup)
        coordinator.pickImport(mode: .backupOrFolder)
        XCTAssertFalse(coordinator.isPresentingFileImporter)
        await coordinator.performDirectoryImport(from: folderURL)

        let refusedURL = await recorder.lastDirectoryURL
        XCTAssertNil(refusedURL)
        XCTAssertFalse(coordinator.isImporting)
        XCTAssertTrue(activity.isBusy)
        XCTAssertEqual(coordinator.bannerMessage?.severity, .error)
        XCTAssertEqual(coordinator.bannerMessage?.isPersistent, true)
        XCTAssertEqual(coordinator.bannerMessage?.copyLabel, "Copy Error")

        activity.end()
        XCTAssertNil(activity.activeOperation)
        await coordinator.performDirectoryImport(from: folderURL)
        let importedURL = await recorder.lastDirectoryURL
        XCTAssertEqual(importedURL, folderURL)
        XCTAssertFalse(activity.isBusy)
        XCTAssertEqual(coordinator.bannerMessage?.severity, .success)
    }

    func testBackupCheckIsVisibleThroughTheSharedTracker() async {
        let gate = ImportGate()
        let activity = DataActivityTracker()
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in
                    await gate.wait()
                    return 1
                },
                importFromBackupJSON: { _, _ in 1 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 0 }
            ),
            activity: activity
        )

        coordinator.prepareBackupImport(from: URL(filePath: "/tmp/escapemint-backup-checking.json", directoryHint: .notDirectory))
        XCTAssertTrue(activity.isCheckingBackup)
        // Cancelling doesn't stop the read, so the tracker stays busy until it returns.
        coordinator.cancelPendingBackupImport()
        XCTAssertTrue(activity.isCheckingBackup)

        await gate.open()
        for _ in 0..<1000 where activity.isCheckingBackup {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(activity.isCheckingBackup)
    }

    func testSuppressionBlocksPickerCallbacksAndDefersInFlightImportErrorsUntilUnlock() async {
        let folderURL = URL(filePath: "/tmp/funds-folder", directoryHint: .isDirectory)
        let backupURL = URL(filePath: "/tmp/escapemint-backup-locked.json", directoryHint: .notDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 2 },
                importFromBackupJSON: { _, _ in 2 },
                importFromDirectory: { _ in throw MockImportError.directoryFailed },
                currentFundCount: { 1 }
            )
        )

        // Locking suppresses presentation and invalidates pending preflight backup state.
        coordinator.pendingBackupImportURL = backupURL
        await coordinator.validateBackupImport(from: backupURL)
        XCTAssertTrue(coordinator.isShowingRestoreAlert)

        coordinator.setPresentationSuppressed(true)
        XCTAssertFalse(coordinator.isShowingRestoreAlert)
        XCTAssertNil(coordinator.pendingBackupImportURL)

        // Late picker callbacks arriving while locked must not start an import or show alerts.
        coordinator.handlePickedURL(backupURL)
        coordinator.prepareBackupImport(from: backupURL)
        XCTAssertNil(coordinator.pendingBackupImportURL)
        XCTAssertFalse(coordinator.isShowingRestoreAlert)

        // An import already underway that fails while locked keeps its error hidden until unlock.
        await coordinator.performDirectoryImport(from: folderURL)
        XCTAssertEqual(coordinator.bannerMessage?.severity, .error)
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("No fund files found") == true)
        XCTAssertTrue(coordinator.isPresentationSuppressed)

        // Unlocking unsuppresses presentation so the deferred error surfaces.
        coordinator.setPresentationSuppressed(false)
        XCTAssertFalse(coordinator.isPresentationSuppressed)
        XCTAssertEqual(coordinator.bannerMessage?.severity, .error)
    }

    func testStaleFileImporterAndSameURLValidationResultsAreRejectedAfterLockUnlock() async {
        let backupURL = URL(filePath: "/tmp/escapemint-backup-same-url.json", directoryHint: .notDirectory)
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 5 },
                importFromBackupJSON: { _, _ in 5 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 1 }
            )
        )

        // Start an iOS file importer presentation, lock, then unlock before the cancelled picker fires.
        coordinator.beginFileImporterPresentation()
        XCTAssertTrue(coordinator.isPresentingFileImporter)
        coordinator.setPresentationSuppressed(true)
        XCTAssertFalse(coordinator.isPresentingFileImporter)
        coordinator.setPresentationSuppressed(false)

        // Stale callback from the invalidated presentation must be ignored even after unlock.
        coordinator.handleFileImporterResult(.success(backupURL))
        XCTAssertNil(coordinator.pendingBackupImportURL)
        XCTAssertFalse(coordinator.isShowingRestoreAlert)

        // Start backup validation, lock, unlock, and pick the exact same URL again.
        let staleToken = coordinator.beginBackupValidation(for: backupURL)
        coordinator.setPresentationSuppressed(true)
        coordinator.setPresentationSuppressed(false)
        let freshToken = coordinator.beginBackupValidation(for: backupURL)
        XCTAssertNotEqual(staleToken, freshToken)

        // Earlier validation finishing for the same URL must NOT publish into the new request.
        await coordinator.validateBackupImport(from: backupURL, token: staleToken)
        XCTAssertNil(coordinator.pendingBackupFundCount)
        XCTAssertFalse(coordinator.isShowingRestoreAlert)

        // Current validation publishes cleanly.
        await coordinator.validateBackupImport(from: backupURL, token: freshToken)
        XCTAssertEqual(coordinator.pendingBackupFundCount, 5)
        XCTAssertTrue(coordinator.isShowingRestoreAlert)
    }

    func testConfirmBackupImportReusesPreparedPayloadWithoutReReadingURL() async {
        actor CallCounter {
            var prepareCount = 0
            var importPreparedCount = 0
            var importURLCount = 0
            var lastPrepared: PreparedBackupImport?
            var lastReplacing: Bool?

            func recordPrepare() { prepareCount += 1 }
            func recordImportPrepared(_ prepared: PreparedBackupImport, replacing: Bool) {
                importPreparedCount += 1
                lastPrepared = prepared
                lastReplacing = replacing
            }
            func recordImportURL() { importURLCount += 1 }
        }

        let counter = CallCounter()
        let backupURL = URL(filePath: "/tmp/escapemint-backup-single-pass.json", directoryHint: .notDirectory)
        let expectedPrepared = PreparedBackupImport(
            sourceURL: backupURL,
            funds: [
                StagedBackupFund(id: "broker-a", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
                StagedBackupFund(id: "broker-b", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ]
        )

        let activity = DataActivityTracker()
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { _ in
                    await counter.recordPrepare()
                    return expectedPrepared
                },
                importPreparedBackup: { prepared, replacing in
                    await counter.recordImportPrepared(prepared, replacing: replacing)
                    return prepared.fundCount
                },
                importFromBackupJSON: { _, _ in
                    await counter.recordImportURL()
                    return 0
                },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 1 }
            ),
            activity: activity
        )

        let completed = expectation(description: "Backup import completed")
        coordinator.onImportCompleted = { completed.fulfill() }

        let token = coordinator.beginBackupValidation(for: backupURL)
        await coordinator.validateBackupImport(from: backupURL, token: token)

        XCTAssertEqual(coordinator.pendingPreparedBackup, expectedPrepared)
        XCTAssertEqual(coordinator.pendingBackupFundCount, 2)
        XCTAssertTrue(coordinator.canConfirmRestore)

        coordinator.confirmBackupImport(mode: .replace)
        // Prepared payload must be released immediately on confirmation.
        XCTAssertTrue(coordinator.isImporting)
        XCTAssertTrue(activity.isBusy)
        XCTAssertNil(coordinator.pendingPreparedBackup)
        XCTAssertNil(coordinator.pendingBackupImportURL)

        await fulfillment(of: [completed], timeout: 2)
        await Task.yield()

        let prepareCount = await counter.prepareCount
        let importPreparedCount = await counter.importPreparedCount
        let importURLCount = await counter.importURLCount
        let lastPrepared = await counter.lastPrepared
        let lastReplacing = await counter.lastReplacing

        XCTAssertEqual(prepareCount, 1)
        XCTAssertEqual(importPreparedCount, 1)
        XCTAssertEqual(importURLCount, 0)
        XCTAssertEqual(lastPrepared, expectedPrepared)
        XCTAssertEqual(lastReplacing, true)
        XCTAssertEqual(coordinator.bannerMessage?.message, "Replaced portfolio with 2 funds from backup")
        XCTAssertEqual(coordinator.bannerMessage?.severity, .success)
        XCTAssertFalse(coordinator.isImporting)
        XCTAssertFalse(activity.isBusy)
    }

    func testPreparedBackupIsReleasedOnCancelLockAndPickerInvalidation() async {
        let backupURL = URL(filePath: "/tmp/escapemint-backup-release.json", directoryHint: .notDirectory)
        let staged = PreparedBackupImport(
            sourceURL: backupURL,
            funds: [StagedBackupFund(id: "broker-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8))]
        )
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { _ in staged },
                importPreparedBackup: { prepared, _ in prepared.fundCount },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 0 }
            )
        )

        // Cancel releases prepared payload.
        let cancelToken = coordinator.beginBackupValidation(for: backupURL)
        await coordinator.validateBackupImport(from: backupURL, token: cancelToken)
        XCTAssertEqual(coordinator.pendingPreparedBackup, staged)
        coordinator.cancelPendingBackupImport()
        XCTAssertNil(coordinator.pendingPreparedBackup)

        // Lock suppression releases prepared payload.
        let lockToken = coordinator.beginBackupValidation(for: backupURL)
        await coordinator.validateBackupImport(from: backupURL, token: lockToken)
        XCTAssertEqual(coordinator.pendingPreparedBackup, staged)
        coordinator.setPresentationSuppressed(true)
        XCTAssertNil(coordinator.pendingPreparedBackup)
        coordinator.setPresentationSuppressed(false)

        // Picker invalidation releases prepared payload.
        let invalidateToken = coordinator.beginBackupValidation(for: backupURL)
        await coordinator.validateBackupImport(from: backupURL, token: invalidateToken)
        XCTAssertEqual(coordinator.pendingPreparedBackup, staged)
        coordinator.invalidateActivePickers()
        XCTAssertNil(coordinator.pendingPreparedBackup)
    }

    func testSampleDataBannerRemovalSurfacesErrorWithWorkingRetry() async {
        actor AttemptCounter {
            var attempts = 0
            func next() -> Int {
                attempts += 1
                return attempts
            }
        }

        let counter = AttemptCounter()
        let activity = DataActivityTracker()
        var removedCount: Int?
        var capturedError: Error?
        var capturedRetry: (@MainActor () -> Void)?
        let retrySucceeded = expectation(description: "retry succeeded")

        await SampleDataBanner.performRemoval(
            activity: activity,
            deleteTestFunds: {
                let attempt = await counter.next()
                if attempt == 1 {
                    throw MockImportError.directoryFailed
                }
                return 5
            },
            onRemoved: { count in
                removedCount = count
                retrySucceeded.fulfill()
            },
            onError: { error, retry in
                capturedError = error
                capturedRetry = retry
            }
        )

        XCTAssertNil(removedCount)
        XCTAssertNotNil(capturedError)
        XCTAssertNotNil(capturedRetry)
        XCTAssertFalse(activity.isBusy)
        XCTAssertNil(activity.activeOperation)

        capturedRetry?()
        await fulfillment(of: [retrySucceeded], timeout: 5)
        XCTAssertEqual(removedCount, 5)
        XCTAssertFalse(activity.isBusy)
        XCTAssertNil(activity.activeOperation)
    }

    func testSampleDataBannerLoadResetsDismissalFlagRunsHookAndPresentsSuccess() async {
        let defaults = UserDefaults.standard
        let previousValue = defaults.object(forKey: AppStorageKeys.sampleDataBannerDismissed)
        defer {
            if let previousValue {
                defaults.set(previousValue, forKey: AppStorageKeys.sampleDataBannerDismissed)
            } else {
                defaults.removeObject(forKey: AppStorageKeys.sampleDataBannerDismissed)
            }
        }
        defaults.set(true, forKey: AppStorageKeys.sampleDataBannerDismissed)

        let activity = DataActivityTracker()
        var events: [String] = []
        var capturedBanner: BannerMessage?

        await SampleDataBanner.performLoad(
            activity: activity,
            loadTestData: { 4 },
            sourceID: "sample-data",
            beforePresentSuccess: {
                XCTAssertFalse(defaults.bool(forKey: AppStorageKeys.sampleDataBannerDismissed))
                events.append("beforePresentSuccess")
            },
            onBanner: { banner in
                events.append("onBanner")
                capturedBanner = banner
            }
        )

        XCTAssertFalse(defaults.bool(forKey: AppStorageKeys.sampleDataBannerDismissed))
        XCTAssertEqual(events, ["beforePresentSuccess", "onBanner"])
        XCTAssertEqual(capturedBanner?.sourceID, "sample-data")
        XCTAssertEqual(capturedBanner?.severity, .success)
        XCTAssertEqual(capturedBanner?.message, "Loaded 4 sample funds")
        XCTAssertFalse(activity.isBusy)
        XCTAssertNil(activity.activeOperation)
    }

    func testSampleDataBannerLoadRespectsActivityConcurrencyGuards() async {
        actor LoadCounter {
            var count = 0
            func increment() -> Int {
                count += 1
                return count
            }
        }

        let counter = LoadCounter()
        let activity = DataActivityTracker()
        var banners: [BannerMessage] = []

        activity.beginBackupCheck()
        await SampleDataBanner.performLoad(
            activity: activity,
            loadTestData: { await counter.increment() },
            onBanner: { banners.append($0) }
        )
        activity.endBackupCheck()

        let didBeginOther = activity.begin(.importBackup)
        XCTAssertTrue(didBeginOther)
        await SampleDataBanner.performLoad(
            activity: activity,
            loadTestData: { await counter.increment() },
            onBanner: { banners.append($0) }
        )
        XCTAssertEqual(activity.activeOperation, .importBackup)
        activity.end()

        let loadCount = await counter.count
        XCTAssertEqual(loadCount, 0)
        XCTAssertTrue(banners.isEmpty)
        XCTAssertFalse(activity.isBusy)
        XCTAssertNil(activity.activeOperation)
    }

    func testSampleDataBannerLoadSurfacesErrorWithWorkingRetry() async {
        actor AttemptCounter {
            var attempts = 0
            func next() -> Int {
                attempts += 1
                return attempts
            }
        }

        let defaults = UserDefaults.standard
        let previousValue = defaults.object(forKey: AppStorageKeys.sampleDataBannerDismissed)
        defer {
            if let previousValue {
                defaults.set(previousValue, forKey: AppStorageKeys.sampleDataBannerDismissed)
            } else {
                defaults.removeObject(forKey: AppStorageKeys.sampleDataBannerDismissed)
            }
        }
        defaults.set(true, forKey: AppStorageKeys.sampleDataBannerDismissed)

        let counter = AttemptCounter()
        let activity = DataActivityTracker()
        var preSuccessCount = 0
        var banners: [BannerMessage] = []
        let retrySucceeded = expectation(description: "retry succeeded")

        await SampleDataBanner.performLoad(
            activity: activity,
            loadTestData: {
                let attempt = await counter.next()
                if attempt == 1 {
                    throw MockImportError.directoryFailed
                }
                return 1
            },
            sourceID: "sample-data",
            beforePresentSuccess: {
                preSuccessCount += 1
            },
            onBanner: { banner in
                banners.append(banner)
                if banner.severity == .success {
                    retrySucceeded.fulfill()
                }
            }
        )

        XCTAssertEqual(preSuccessCount, 0)
        XCTAssertTrue(defaults.bool(forKey: AppStorageKeys.sampleDataBannerDismissed))
        XCTAssertEqual(banners.count, 1)
        let errorBanner = banners[0]
        XCTAssertEqual(errorBanner.sourceID, "sample-data")
        XCTAssertEqual(errorBanner.severity, .error)
        XCTAssertTrue(errorBanner.isPersistent)
        XCTAssertEqual(errorBanner.copyLabel, "Copy Error")
        XCTAssertEqual(errorBanner.copyText, errorBanner.message)
        XCTAssertEqual(errorBanner.retryLabel, "Retry")
        XCTAssertNotNil(errorBanner.onRetry)
        XCTAssertFalse(activity.isBusy)
        XCTAssertNil(activity.activeOperation)

        errorBanner.onRetry?()
        await fulfillment(of: [retrySucceeded], timeout: 5)

        XCTAssertEqual(preSuccessCount, 1)
        XCTAssertFalse(defaults.bool(forKey: AppStorageKeys.sampleDataBannerDismissed))
        XCTAssertEqual(banners.count, 2)
        XCTAssertEqual(banners[1].sourceID, "sample-data")
        XCTAssertEqual(banners[1].severity, .success)
        XCTAssertEqual(banners[1].message, "Loaded 1 sample fund")
        XCTAssertFalse(activity.isBusy)
        XCTAssertNil(activity.activeOperation)
    }

    // MARK: - Backup Export Coordinator

    @MainActor
    private final class ExportTestState {
        var isUnlocked = true
        var cancelInvokedCount = 0
        var panelPresented = false
    }

    func testBackupExportLockCancelsActiveSavePanelAndCleansUpTempFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-temp.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "saved-backup.json", directoryHint: .notDirectory)

        let panelOpened = ImportGate()
        let panelFinished = ImportGate()
        let state = ExportTestState()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { state.isUnlocked },
            presentSavePanel: { _, registerCancel in
                registerCancel {
                    state.cancelInvokedCount += 1
                    Task { await panelFinished.open() }
                }
                await panelOpened.open()
                await panelFinished.wait()
                return nil
            }
        )

        let exportTask = Task {
            try await coordinator.exportFile { tempBackupURL }
        }

        await panelOpened.wait()
        coordinator.setPresentationSuppressed(true)

        let outcome = try await exportTask.value
        XCTAssertEqual(outcome, .blockedByLock)
        XCTAssertEqual(state.cancelInvokedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
    }

    func testBackupExportRejectsStaleSaveResultAfterLockUnlockAndCleansUpTempFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-stale-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-stale.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "stale-destination.json", directoryHint: .notDirectory)

        let panelOpened = ImportGate()
        let panelResultReady = ImportGate()
        let state = ExportTestState()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { state.isUnlocked },
            presentSavePanel: { _, registerCancel in
                registerCancel {
                    state.cancelInvokedCount += 1
                }
                await panelOpened.open()
                await panelResultReady.wait()
                return destinationURL
            }
        )

        let exportTask = Task {
            try await coordinator.exportFile { tempBackupURL }
        }

        await panelOpened.wait()

        // Lock cancels the active presentation, then unlock happens before the stale
        // completion handler finishes asynchronously.
        state.isUnlocked = false
        coordinator.setPresentationSuppressed(true)
        state.isUnlocked = true
        coordinator.setPresentationSuppressed(false)

        await panelResultReady.open()
        let outcome = try await exportTask.value

        XCTAssertEqual(outcome, .blockedByLock)
        XCTAssertEqual(state.cancelInvokedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
    }

    func testBackupExportLockDuringBackupGenerationSkipsSavePanelAndCleansUpTempFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-io-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-io.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: tempBackupURL)

        let ioStarted = ImportGate()
        let ioRelease = ImportGate()
        let state = ExportTestState()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { state.isUnlocked },
            presentSavePanel: { _, _ in
                state.panelPresented = true
                return tempDir.appending(path: "should-not-write.json", directoryHint: .notDirectory)
            }
        )

        let exportTask = Task {
            try await coordinator.exportFile {
                await ioStarted.open()
                await ioRelease.wait()
                return tempBackupURL
            }
        }

        await ioStarted.wait()
        // Lock and unlock while exportToBackupJSON() is still awaiting I/O.
        coordinator.setPresentationSuppressed(true)
        coordinator.setPresentationSuppressed(false)
        await ioRelease.open()

        let outcome = try await exportTask.value
        XCTAssertEqual(outcome, .blockedByLock)
        XCTAssertFalse(state.panelPresented)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
    }

    func testBackupExportRejectsWriteWhenAuthReportsLockedAndCleansUpTempFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-auth-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-auth.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "locked-destination.json", directoryHint: .notDirectory)
        let state = ExportTestState()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { state.isUnlocked },
            presentSavePanel: { _, _ in
                state.isUnlocked = false
                return destinationURL
            }
        )

        let outcome = try await coordinator.exportFile { tempBackupURL }
        XCTAssertEqual(outcome, .blockedByLock)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
    }

    func testBackupExportUnlockedSuccessAndCancelBothCleanUpTempFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-ok-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data("{\"funds\":[{\"id\":\"test\"}]}".utf8)
        let tempBackupURL1 = tempDir.appending(path: "escapemint-backup-ok.json", directoryHint: .notDirectory)
        try payload.write(to: tempBackupURL1)
        let destinationURL = tempDir.appending(path: "final-backup.json", directoryHint: .notDirectory)

        let successCoordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { true },
            presentSavePanel: { suggestedName, _ in
                XCTAssertEqual(suggestedName, tempBackupURL1.lastPathComponent)
                return destinationURL
            }
        )

        let savedOutcome = try await successCoordinator.exportFile { tempBackupURL1 }
        XCTAssertEqual(savedOutcome, .saved(destinationURL))
        XCTAssertEqual(try Data(contentsOf: destinationURL), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL1.path(percentEncoded: false)))

        let tempBackupURL2 = tempDir.appending(path: "escapemint-backup-cancel.json", directoryHint: .notDirectory)
        try payload.write(to: tempBackupURL2)
        let cancelCoordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { true },
            presentSavePanel: { _, _ in nil }
        )

        let cancelOutcome = try await cancelCoordinator.exportFile { tempBackupURL2 }
        XCTAssertEqual(cancelOutcome, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL2.path(percentEncoded: false)))
    }

    func testShareBackupLockWhilePresentedDeletesOwnedTempFileAndRejectsStaleCompletionAfterUnlock() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-share-lock-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ownedBackupURL = tempDir.appending(path: "escapemint-backup-owned.json", directoryHint: .notDirectory)
        let unrelatedBackupURL = tempDir.appending(path: "escapemint-backup-unrelated.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: ownedBackupURL)
        try Data("{\"funds\":[\"keep\"]}".utf8).write(to: unrelatedBackupURL)

        let state = ExportTestState()
        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { _, _ in },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { state.isUnlocked }
        )

        let prepared = try await coordinator.prepareShare { ownedBackupURL }
        let item = try XCTUnwrap(prepared)
        XCTAssertEqual(coordinator.activeShareItem, item)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ownedBackupURL.path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedBackupURL.path(percentEncoded: false)))

        // Locking while the share sheet is presented clears activeShareItem and deletes
        // only the owned temp export file, preserving unrelated temp exports.
        state.isUnlocked = false
        coordinator.setPresentationSuppressed(true)
        XCTAssertNil(coordinator.activeShareItem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownedBackupURL.path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedBackupURL.path(percentEncoded: false)))

        // Unlocking and delivering a late completion from the dismissed share sheet must
        // not surface a stale success or error banner.
        state.isUnlocked = true
        coordinator.setPresentationSuppressed(false)
        XCTAssertEqual(
            coordinator.completeShare(for: item, completed: true, error: nil),
            .ignored
        )
        let staleError = NSError(
            domain: "EscapeMintShareTest",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "Share sheet interrupted"]
        )
        XCTAssertEqual(
            coordinator.completeShare(for: item, completed: false, error: staleError),
            .ignored
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedBackupURL.path(percentEncoded: false)))
    }

    func testShareBackupTeardownWithoutLockCallbackDeletesOwnedTempFileAndPreservesUnrelated() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-share-teardown-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let unrelatedBackupURL = tempDir.appending(path: "escapemint-backup-unrelated.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[\"keep\"]}".utf8).write(to: unrelatedBackupURL)

        // Part 1: SettingsView.onDisappear calls invalidateActiveExport() when ContentView
        // replaces the tabs subtree with LockScreenView without firing onChange(of: isAppLocked).
        let disappearBackupURL = tempDir.appending(path: "escapemint-backup-disappear.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: disappearBackupURL)
        let disappearCoordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { _, _ in },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { true }
        )

        let preparedDisappear = try await disappearCoordinator.prepareShare { disappearBackupURL }
        let disappearItem = try XCTUnwrap(preparedDisappear)
        XCTAssertEqual(disappearCoordinator.activeShareItem, disappearItem)

        disappearCoordinator.invalidateActiveExport()
        XCTAssertNil(disappearCoordinator.activeShareItem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: disappearBackupURL.path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedBackupURL.path(percentEncoded: false)))
        XCTAssertEqual(
            disappearCoordinator.completeShare(for: disappearItem, completed: true, error: nil),
            .ignored
        )

        // Part 2: Actual coordinator deallocation cleans up the owned temporary file
        // even if neither setPresentationSuppressed(true) nor invalidateActiveExport() ran.
        let deinitBackupURL = tempDir.appending(path: "escapemint-backup-deinit.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: deinitBackupURL)
        var ownedCoordinator: FileExportCoordinator? = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { _, _ in },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { true }
        )
        let preparedDeinit = try await ownedCoordinator?.prepareShare { deinitBackupURL }
        XCTAssertNotNil(preparedDeinit)
        XCTAssertTrue(FileManager.default.fileExists(atPath: deinitBackupURL.path(percentEncoded: false)))

        ownedCoordinator = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: deinitBackupURL.path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedBackupURL.path(percentEncoded: false)))
    }

    func testShareBackupNormalDismissAndCompletionScopedToActiveIdentity() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-share-complete-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let firstURL = tempDir.appending(path: "escapemint-backup-first.json", directoryHint: .notDirectory)
        let secondURL = tempDir.appending(path: "escapemint-backup-second.json", directoryHint: .notDirectory)
        let unrelatedURL = tempDir.appending(path: "escapemint-backup-unrelated.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[1]}".utf8).write(to: firstURL)
        try Data("{\"funds\":[2]}".utf8).write(to: secondURL)
        try Data("{\"funds\":[\"keep\"]}".utf8).write(to: unrelatedURL)

        let nextURLs = ExportURLQueue(urls: [firstURL, secondURL])
        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { _, _ in },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { true }
        )

        let preparedFirst = try await coordinator.prepareShare { await nextURLs.next() }
        let firstItem = try XCTUnwrap(preparedFirst)
        // SwiftUI clears the sheet binding before UIKit's completion handler runs on MainActor.
        coordinator.dismissActiveSharePresentation()
        XCTAssertNil(coordinator.activeShareItem)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.path(percentEncoded: false)))

        XCTAssertEqual(coordinator.completeShare(for: firstItem, completed: true, error: nil), .saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path(percentEncoded: false)))
        // Duplicate completion for the same item is ignored.
        XCTAssertEqual(coordinator.completeShare(for: firstItem, completed: true, error: nil), .ignored)

        // Starting a new share export ignores stale completion from the previous item
        // without removing the newer export's file.
        let preparedSecond = try await coordinator.prepareShare { await nextURLs.next() }
        let secondItem = try XCTUnwrap(preparedSecond)
        XCTAssertEqual(coordinator.completeShare(for: firstItem, completed: true, error: nil), .ignored)
        XCTAssertEqual(coordinator.activeShareItem, secondItem)
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondURL.path(percentEncoded: false)))

        let shareError = NSError(
            domain: "EscapeMintShareTest",
            code: 99,
            userInfo: [NSLocalizedDescriptionKey: "Disk full"]
        )
        XCTAssertEqual(
            coordinator.completeShare(for: secondItem, completed: false, error: shareError),
            .failed("Disk full")
        )
        XCTAssertNil(coordinator.activeShareItem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondURL.path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedURL.path(percentEncoded: false)))
    }

    private actor ExportURLQueue {
        private var urls: [URL]
        init(urls: [URL]) { self.urls = urls }
        func next() -> URL { urls.removeFirst() }
    }

    func testPrepareShareBackupBlockedByLockDeletesTemporaryFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-share-io-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-inflight.json", directoryHint: .notDirectory)
        let unrelatedBackupURL = tempDir.appending(path: "escapemint-backup-unrelated.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: tempBackupURL)
        try Data("{\"funds\":[\"keep\"]}".utf8).write(to: unrelatedBackupURL)

        let ioStarted = ImportGate()
        let ioRelease = ImportGate()
        let state = ExportTestState()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { _, _ in },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { state.isUnlocked }
        )

        let exportTask = Task {
            try await coordinator.prepareShare {
                await ioStarted.open()
                await ioRelease.wait()
                return tempBackupURL
            }
        }

        await ioStarted.wait()
        // Lock -> unlock while exportToBackupJSON() is still awaiting I/O.
        state.isUnlocked = false
        coordinator.setPresentationSuppressed(true)
        state.isUnlocked = true
        coordinator.setPresentationSuppressed(false)
        await ioRelease.open()

        let item = try await exportTask.value
        XCTAssertNil(item)
        XCTAssertNil(coordinator.activeShareItem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedBackupURL.path(percentEncoded: false)))
    }

    func testBackupExportRunsLiveWriteAndCleanupOffMainThread() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-live-offmain-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-live.json", directoryHint: .notDirectory)
        let payload = Data("{\"funds\":[\"offmain\"]}".utf8)
        try payload.write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "destination-live.json", directoryHint: .notDirectory)

        let writeOffMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let removeOffMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let removeCompleted = ImportGate()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: FileExportCoordinator.makeDetachedFileWriter { source, dest in
                let isOffMain = !Thread.isMainThread
                writeOffMain.withLock { $0 = isOffMain }
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: FileExportCoordinator.makeDetachedTemporaryFileRemover { url in
                let isOffMain = !Thread.isMainThread
                removeOffMain.withLock { $0 = isOffMain }
                try? FileManager.default.removeItem(at: url)
                Task { await removeCompleted.open() }
            },
            isUnlocked: { true },
            presentSavePanel: { _, _ in destinationURL }
        )

        let outcome = try await coordinator.exportFile { tempBackupURL }
        await removeCompleted.wait()

        XCTAssertEqual(outcome, .saved(destinationURL))
        XCTAssertEqual(writeOffMain.withLock { $0 }, true, "live writeFileAtomically must run off the main thread")
        XCTAssertEqual(removeOffMain.withLock { $0 }, true, "live removeTemporaryFile must run off the main thread")
        XCTAssertEqual(try Data(contentsOf: destinationURL), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
    }

    func testBackupExportLockDuringBackgroundWriteBlocksStaleSuccessBanner() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-lock-write-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-write.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "lock-during-write.json", directoryHint: .notDirectory)

        let writeStarted = ImportGate()
        let writeRelease = ImportGate()
        let state = ExportTestState()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                await writeStarted.open()
                await writeRelease.wait()
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { state.isUnlocked },
            presentSavePanel: { _, _ in destinationURL }
        )

        let exportTask = Task {
            try await coordinator.exportFile { tempBackupURL }
        }

        await writeStarted.wait()
        // Lock and unlock while the background destination write is still in flight.
        state.isUnlocked = false
        coordinator.setPresentationSuppressed(true)
        state.isUnlocked = true
        coordinator.setPresentationSuppressed(false)
        await writeRelease.open()

        let outcome = try await exportTask.value
        XCTAssertEqual(outcome, .blockedByLock)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)),
            "locked export must not publish sensitive backup file at destinationURL"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
    }

    func testBackupExportCancellationDuringBackgroundWritePreventsDestinationWriteAndCleansUp() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-cancel-write-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-cancel-write.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[\"secret\"]}".utf8).write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "cancel-during-write.json", directoryHint: .notDirectory)

        let writeStarted = ImportGate()
        let writeRelease = ImportGate()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                await writeStarted.open()
                await writeRelease.wait()
                try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { true },
            presentSavePanel: { _, _ in destinationURL }
        )

        let exportTask = Task {
            try await coordinator.exportFile { tempBackupURL }
        }

        await writeStarted.wait()
        exportTask.cancel()
        await writeRelease.open()

        let outcome = try await exportTask.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)),
            "cancelled export must not publish sensitive backup file at destinationURL"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
    }

    func testBackupExportMissingStagedFileThrowsFailureAndDoesNotClaimSaved() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-missing-stage-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-missing-stage.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[\"real\"]}".utf8).write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "missing-stage-dest.json", directoryHint: .notDirectory)

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { _, _ in
                // Intentionally produce no staged file to verify commit fails loudly.
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { true },
            presentSavePanel: { _, _ in destinationURL }
        )

        do {
            let outcome = try await coordinator.exportFile { tempBackupURL }
            XCTFail("Expected missing staged file to throw failure, got \(outcome)")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadNoSuchFile)
        } catch {
            XCTFail("Expected CocoaError.fileReadNoSuchFile, got \(error)")
        }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)),
            "missing stage must not create destinationURL"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
    }

    func testPendingShareFileLiveCleanupRunsOffMainThread() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-share-live-offmain-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ownedBackupURL = tempDir.appending(path: "escapemint-backup-share-live.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[]}".utf8).write(to: ownedBackupURL)

        let removeOffMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let removeCompleted = ImportGate()

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            removeTemporaryFile: FileExportCoordinator.makeDetachedTemporaryFileRemover { url in
                let isOffMain = !Thread.isMainThread
                removeOffMain.withLock { $0 = isOffMain }
                try? FileManager.default.removeItem(at: url)
                Task { await removeCompleted.open() }
            },
            isUnlocked: { true }
        )

        let prepared = try await coordinator.prepareShare { ownedBackupURL }
        XCTAssertNotNil(prepared)
        coordinator.invalidateActiveExport()
        await removeCompleted.wait()

        XCTAssertNil(coordinator.activeShareItem)
        XCTAssertEqual(removeOffMain.withLock { $0 }, true, "PendingShareFileBox live cleanup must run off the main thread")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownedBackupURL.path(percentEncoded: false)))
    }

    @MainActor
    private final class ExportAuthContext: AuthenticationContext {
        var biometryType: LABiometryType { .none }
        func canEvaluateBiometrics() -> Bool { false }
        func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws {}
        func invalidate() {}
    }

    @MainActor
    private final class ExportAuthContextFactory: AuthenticationContextFactory {
        func makeContext() -> any AuthenticationContext {
            ExportAuthContext()
        }
    }

    func testFileExportAuthLockFlipAtFinalCommitPreventsDestinationPublish() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-final-commit-lock-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-final-lock.json", directoryHint: .notDirectory)
        try Data("{\"funds\":[\"secret\"]}".utf8).write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "final-commit-lock.json", directoryHint: .notDirectory)

        let auth = AuthManager(isEnabled: false, contextFactory: ExportAuthContextFactory())
        XCTAssertTrue(auth.setEnabled(true))
        XCTAssertTrue(auth.isEnabled && auth.isUnlocked)

        let capturedStagingDir = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let stagedFileVerified = OSAllocatedUnfairLock<Bool>(initialState: false)
        var commitAttempted = false

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                try await Task.detached(priority: .userInitiated) {
                    try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
                    let exists = FileManager.default.fileExists(atPath: dest.path(percentEncoded: false))
                    capturedStagingDir.withLock { $0 = dest.deletingLastPathComponent() }
                    stagedFileVerified.withLock { $0 = exists }
                }.value
                // Flip AuthManager.lock() right after background staging finishes,
                // immediately before final commit, WITHOUT calling setPresentationSuppressed
                // or invalidateActiveExport (matching AuthManager.lock() before SwiftUI onChange).
                await MainActor.run {
                    auth.lock()
                }
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            },
            isUnlocked: { !auth.isEnabled || auth.isUnlocked },
            presentSavePanel: { _, _ in destinationURL },
            replaceStagedItem: { staged, destination in
                commitAttempted = true
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
            }
        )

        let outcome = try await coordinator.exportFile(suggestedFilename: "backup.json") {
            tempBackupURL
        }

        XCTAssertEqual(outcome, .blockedByLock)
        XCTAssertTrue(
            stagedFileVerified.withLock { $0 },
            "background staging must complete before testing the final-commit auth lock flip"
        )
        XCTAssertFalse(auth.isUnlocked)
        XCTAssertFalse(
            coordinator.isPresentationSuppressed,
            "AuthManager.lock() alone must block final commit before SwiftUI updates presentationSuppressed"
        )
        XCTAssertFalse(commitAttempted, "final atomic replace must not execute after AuthManager.lock()")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)),
            "final-commit lock flip must not publish sensitive file at destinationURL"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
        if let stagingDir = capturedStagingDir.withLock({ $0 }) {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: stagingDir.path(percentEncoded: false)),
                "staging directory must be cleaned up when final commit is blocked by lock"
            )
        } else {
            XCTFail("Expected staging directory to be captured")
        }
    }

    private nonisolated static func isCurrentThreadMain() -> Bool {
        Thread.isMainThread
    }

    func testFileExportStagesOffMainThreadAndCommitsSynchronouslyOnMainActor() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-stage-commit-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempBackupURL = tempDir.appending(path: "escapemint-backup-stage-commit.json", directoryHint: .notDirectory)
        let payload = Data("{\"funds\":[\"synced\"]}".utf8)
        try payload.write(to: tempBackupURL)
        let destinationURL = tempDir.appending(path: "stage-commit.json", directoryHint: .notDirectory)

        let writeOffMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let removeOffMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let capturedStagingDir = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let removeCompleted = ImportGate()
        var commitOnMain: Bool?

        let coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: { source, dest in
                try await Task.detached(priority: .userInitiated) {
                    let isOffMain = !Self.isCurrentThreadMain()
                    writeOffMain.withLock { $0 = isOffMain }
                    capturedStagingDir.withLock { $0 = dest.deletingLastPathComponent() }
                    try FileExportCoordinator.writeFileAtomically(from: source, to: dest)
                }.value
            },
            removeTemporaryFile: { url in
                Task.detached(priority: .utility) {
                    let isOffMain = !Self.isCurrentThreadMain()
                    removeOffMain.withLock { $0 = isOffMain }
                    try? FileManager.default.removeItem(at: url)
                    await removeCompleted.open()
                }
            },
            isUnlocked: { true },
            presentSavePanel: { _, _ in destinationURL },
            replaceStagedItem: { staged, destination in
                commitOnMain = Thread.isMainThread
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
            }
        )

        let outcome = try await coordinator.exportFile(suggestedFilename: "backup.json") {
            tempBackupURL
        }
        await removeCompleted.wait()

        XCTAssertEqual(outcome, .saved(destinationURL))
        XCTAssertEqual(writeOffMain.withLock { $0 }, true, "staging write must run off the main thread")
        XCTAssertEqual(commitOnMain, true, "final atomic replace must run synchronously on MainActor")
        XCTAssertEqual(removeOffMain.withLock { $0 }, true, "temporary file cleanup must run off the main thread")
        XCTAssertEqual(try Data(contentsOf: destinationURL), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempBackupURL.path(percentEncoded: false)))
        if let stagingDir = capturedStagingDir.withLock({ $0 }) {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: stagingDir.path(percentEncoded: false)),
                "staging directory must be cleaned up after commit"
            )
        } else {
            XCTFail("Expected staging directory to be captured")
        }
    }

    // MARK: - Unified Folder Preflight, Partial Failures & Export Gate

    func testHandlePickedDirectoryOpensPreflightConfirmationWithoutWritingAndRespectsCancel() async throws {
        actor CallRecorder {
            var prepareDirCalls = 0
            var commitCalls = 0
            func recordPrepareDir() { prepareDirCalls += 1 }
            func recordCommit() { commitCalls += 1 }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-folder-preflight-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let recorder = CallRecorder()
        let staged = PreparedBackupImport(
            sourceURL: tempDir,
            sourceKind: .folder,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
                StagedBackupFund(id: "robinhood-spy", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ],
            skippedItems: [
                SkippedImportFund(id: "broken-eth", reason: "Invalid TSV format"),
            ]
        )

        let activity = DataActivityTracker()
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { url in PreparedBackupImport(sourceURL: url, funds: []) },
                prepareDirectoryImport: { _ in
                    await recorder.recordPrepareDir()
                    return staged
                },
                importPreparedBackup: { prepared, _ in
                    await recorder.recordCommit()
                    return PortfolioImportResult(importedCount: prepared.fundCount, skippedFunds: prepared.skippedItems)
                },
                currentFundCount: { 2 },
                currentFundIDs: { ["coinbase-btc", "fidelity-qqq"] }
            ),
            activity: activity
        )

        coordinator.pickerMode = .backupOrFolder
        coordinator.handlePickedURL(tempDir)

        for _ in 0..<1000 where coordinator.isCheckingBackup {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let prepareDirCalls = await recorder.prepareDirCalls
        let commitCalls = await recorder.commitCalls
        XCTAssertEqual(prepareDirCalls, 1)
        XCTAssertEqual(commitCalls, 0, "Selecting a folder must not write any files before user confirmation")
        XCTAssertTrue(coordinator.isShowingRestoreAlert)
        XCTAssertTrue(coordinator.canConfirmRestore)
        XCTAssertEqual(coordinator.restoreAlertTitle, "Import Folder")
        XCTAssertEqual(coordinator.pendingImportSourceKind, .folder)
        XCTAssertEqual(coordinator.pendingBackupFundCount, 2)
        XCTAssertEqual(coordinator.pendingMatchingFundCount, 1)
        XCTAssertEqual(coordinator.pendingSkippedItemCount, 1)
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("2 valid funds to import"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("1 existing fund will be overwritten"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("1 unreadable or invalid item will be skipped"))

        // Tapping Cancel clears pending state and performs zero commits.
        coordinator.cancelPendingBackupImport()
        XCTAssertFalse(coordinator.isShowingRestoreAlert)
        XCTAssertNil(coordinator.pendingPreparedBackup)
        let commitCallsAfterCancel = await recorder.commitCalls
        XCTAssertEqual(commitCallsAfterCancel, 0)
    }

    func testConfirmFolderImportMergeAndReplaceApplyChosenMode() async {
        actor CommitRecorder {
            var calls: [(sourceKind: ImportSourceKind, replacing: Bool)] = []
            func record(sourceKind: ImportSourceKind, replacing: Bool) {
                calls.append((sourceKind, replacing))
            }
        }

        let recorder = CommitRecorder()
        let folderURL = URL(filePath: "/tmp/escapemint-folder-mode", directoryHint: .isDirectory)
        let staged = PreparedBackupImport(
            sourceURL: folderURL,
            sourceKind: .folder,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
                StagedBackupFund(id: "coinbase-eth", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ]
        )

        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { url in PreparedBackupImport(sourceURL: url, funds: []) },
                prepareDirectoryImport: { _ in staged },
                importPreparedBackup: { prepared, replacing in
                    await recorder.record(sourceKind: prepared.sourceKind, replacing: replacing)
                    return PortfolioImportResult(importedCount: prepared.fundCount, skippedFunds: prepared.skippedItems)
                },
                currentFundCount: { 1 },
                currentFundIDs: { ["coinbase-btc"] }
            ),
            activity: DataActivityTracker()
        )

        // Merge mode
        let mergeDone = expectation(description: "folder merge completed")
        coordinator.onImportCompleted = { mergeDone.fulfill() }
        let mergeToken = coordinator.beginBackupValidation(for: folderURL, sourceKind: .folder)
        await coordinator.validateDirectoryImport(from: folderURL, token: mergeToken)
        coordinator.confirmBackupImport(mode: .merge)
        await fulfillment(of: [mergeDone], timeout: 2)
        await Task.yield()

        XCTAssertEqual(coordinator.bannerMessage?.severity, .success)
        XCTAssertEqual(coordinator.bannerMessage?.message, "Merged 2 funds from folder")

        // Replace All mode
        let replaceDone = expectation(description: "folder replace completed")
        coordinator.onImportCompleted = { replaceDone.fulfill() }
        let replaceToken = coordinator.beginBackupValidation(for: folderURL, sourceKind: .folder)
        await coordinator.validateDirectoryImport(from: folderURL, token: replaceToken)
        coordinator.confirmBackupImport(mode: .replace)
        await fulfillment(of: [replaceDone], timeout: 2)
        await Task.yield()

        XCTAssertEqual(coordinator.bannerMessage?.severity, .success)
        XCTAssertEqual(coordinator.bannerMessage?.message, "Replaced portfolio with 2 funds from folder")

        let calls = await recorder.calls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].sourceKind, .folder)
        XCTAssertEqual(calls[0].replacing, false)
        XCTAssertEqual(calls[1].sourceKind, .folder)
        XCTAssertEqual(calls[1].replacing, true)
    }

    func testPartialImportFailureEmitsPersistentWarningBannerWithSkippedIDsAndCopyableDetails() async {
        let backupURL = URL(filePath: "/tmp/escapemint-partial-backup.json", directoryHint: .notDirectory)
        let folderURL = URL(filePath: "/tmp/escapemint-partial-folder", directoryHint: .isDirectory)

        let backupPrepared = PreparedBackupImport(
            sourceURL: backupURL,
            sourceKind: .backupJSON,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
                StagedBackupFund(id: "coinbase-eth", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ]
        )
        let folderPrepared = PreparedBackupImport(
            sourceURL: folderURL,
            sourceKind: .folder,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ],
            skippedItems: [
                SkippedImportFund(id: "robinhood-bad", reason: "Corrupted TSV row"),
            ]
        )

        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { _ in backupPrepared },
                prepareDirectoryImport: { _ in folderPrepared },
                importPreparedBackup: { prepared, _ in
                    if prepared.sourceKind == .backupJSON {
                        return PortfolioImportResult(
                            importedCount: 1,
                            skippedFunds: [SkippedImportFund(id: "coinbase-eth", reason: "Disk write blocked")]
                        )
                    }
                    return PortfolioImportResult(
                        importedCount: prepared.fundCount,
                        skippedFunds: prepared.skippedItems
                    )
                },
                currentFundCount: { 1 }
            ),
            activity: DataActivityTracker()
        )

        await coordinator.performBackupImport(backupPrepared, mode: .merge)
        XCTAssertEqual(coordinator.bannerMessage?.severity, .warning)
        XCTAssertEqual(coordinator.bannerMessage?.isPersistent, true)
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("Merged 1 fund from backup") == true)
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("coinbase-eth") == true)
        XCTAssertTrue(coordinator.bannerMessage?.copyText?.contains("coinbase-eth: Disk write blocked") == true)

        await coordinator.performBackupImport(folderPrepared, mode: .replace)
        XCTAssertEqual(coordinator.bannerMessage?.severity, .warning)
        XCTAssertEqual(coordinator.bannerMessage?.isPersistent, true)
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("Replaced portfolio with 1 fund from folder") == true)
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("robinhood-bad") == true)
        XCTAssertTrue(coordinator.bannerMessage?.copyText?.contains("robinhood-bad: Corrupted TSV row") == true)
    }

    func testFolderPreflightSuppressionHidesAlertWhenAppLocks() async {
        let folderURL = URL(filePath: "/tmp/escapemint-locked-folder", directoryHint: .isDirectory)
        let staged = PreparedBackupImport(
            sourceURL: folderURL,
            sourceKind: .folder,
            funds: [StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8))]
        )

        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { url in PreparedBackupImport(sourceURL: url, funds: []) },
                prepareDirectoryImport: { _ in staged },
                importPreparedBackup: { prepared, _ in
                    PortfolioImportResult(importedCount: prepared.fundCount, skippedFunds: [])
                },
                currentFundCount: { 0 }
            ),
            activity: DataActivityTracker()
        )

        let token = coordinator.beginBackupValidation(for: folderURL, sourceKind: .folder)
        await coordinator.validateDirectoryImport(from: folderURL, token: token)
        XCTAssertTrue(coordinator.isShowingRestoreAlert)

        coordinator.setPresentationSuppressed(true)
        XCTAssertFalse(coordinator.isShowingRestoreAlert)
        XCTAssertNil(coordinator.pendingPreparedBackup)
        XCTAssertNil(coordinator.pendingBackupImportURL)
    }

    func testSettingsCanExportBackupRequiresRealFundsAndIdleState() {
        XCTAssertFalse(SettingsView.canExportBackup(totalFundCount: 0, testFundCount: 0, isDataBusy: false))
        XCTAssertFalse(SettingsView.canExportBackup(totalFundCount: 5, testFundCount: 5, isDataBusy: false))
        XCTAssertTrue(SettingsView.canExportBackup(totalFundCount: 6, testFundCount: 5, isDataBusy: false))
        XCTAssertTrue(SettingsView.canExportBackup(totalFundCount: 2, testFundCount: 0, isDataBusy: false))
        XCTAssertFalse(SettingsView.canExportBackup(totalFundCount: 2, testFundCount: 0, isDataBusy: true))
    }

    func testMixedBackupJSONPreflightAndConfirmShowSkipWarningsForMergeAndReplace() async {
        let backupURL = URL(filePath: "/tmp/escapemint-mixed-backup.json", directoryHint: .notDirectory)
        let staged = PreparedBackupImport(
            sourceURL: backupURL,
            sourceKind: .backupJSON,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ],
            skippedItems: [
                SkippedImportFund(id: "coinbase-btc", reason: "Duplicate fund identifier in backup"),
                SkippedImportFund(id: "coinbasetest-eth", reason: "Test or demo platform funds cannot be restored"),
            ]
        )

        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { _ in staged },
                prepareDirectoryImport: { url in PreparedBackupImport(sourceURL: url, sourceKind: .folder, funds: []) },
                importPreparedBackup: { prepared, _ in
                    PortfolioImportResult(importedCount: prepared.fundCount, skippedFunds: prepared.skippedItems)
                },
                currentFundCount: { 2 },
                currentFundIDs: { ["coinbase-btc", "fidelity-qqq"] }
            ),
            activity: DataActivityTracker()
        )

        let mergeToken = coordinator.beginBackupValidation(for: backupURL, sourceKind: .backupJSON)
        await coordinator.validateBackupImport(from: backupURL, token: mergeToken)

        XCTAssertTrue(coordinator.isShowingRestoreAlert)
        XCTAssertEqual(coordinator.pendingSkippedItemCount, 2)
        XCTAssertEqual(coordinator.pendingMatchingFundCount, 1)
        XCTAssertEqual(coordinator.replaceAllActionTitle, "Replace All Anyway")
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("2 invalid, duplicate, or ineligible items will be skipped"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("coinbasetest-eth"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("does not preserve existing funds for skipped items"))

        let mergeDone = expectation(description: "mixed JSON merge completed")
        coordinator.onImportCompleted = { mergeDone.fulfill() }
        coordinator.confirmBackupImport(mode: .merge)
        await fulfillment(of: [mergeDone], timeout: 2)
        await Task.yield()

        XCTAssertEqual(coordinator.bannerMessage?.severity, .warning)
        XCTAssertEqual(coordinator.bannerMessage?.isPersistent, true)
        XCTAssertTrue(coordinator.bannerMessage?.copyText?.contains("Duplicate fund identifier in backup") == true)

        let replaceToken = coordinator.beginBackupValidation(for: backupURL, sourceKind: .backupJSON)
        await coordinator.validateBackupImport(from: backupURL, token: replaceToken)
        let replaceDone = expectation(description: "mixed JSON replace completed")
        coordinator.onImportCompleted = { replaceDone.fulfill() }
        coordinator.confirmBackupImport(mode: .replace)
        await fulfillment(of: [replaceDone], timeout: 2)
        await Task.yield()

        XCTAssertEqual(coordinator.bannerMessage?.severity, .warning)
        XCTAssertEqual(coordinator.bannerMessage?.isPersistent, true)
        XCTAssertTrue(coordinator.bannerMessage?.message.contains("Replaced portfolio with 1 fund from backup") == true)
        XCTAssertTrue(coordinator.bannerMessage?.copyText?.contains("coinbasetest-eth") == true)
    }

    func testPartiallyStagedFolderPreflightWarnsReplaceAllDoesNotPreserveSkippedFunds() async {
        let folderURL = URL(filePath: "/tmp/escapemint-partial-folder-warn", directoryHint: .isDirectory)
        let partialStaged = PreparedBackupImport(
            sourceURL: folderURL,
            sourceKind: .folder,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ],
            skippedItems: [
                SkippedImportFund(id: "broken-eth", reason: "Invalid TSV format"),
            ]
        )
        let cleanStaged = PreparedBackupImport(
            sourceURL: folderURL,
            sourceKind: .folder,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ]
        )

        let partialCoordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { url in PreparedBackupImport(sourceURL: url, funds: []) },
                prepareDirectoryImport: { _ in partialStaged },
                importPreparedBackup: { prepared, _ in
                    PortfolioImportResult(importedCount: prepared.fundCount, skippedFunds: prepared.skippedItems)
                },
                currentFundCount: { 2 },
                currentFundIDs: { ["coinbase-btc", "broken-eth"] }
            ),
            activity: DataActivityTracker()
        )

        let partialToken = partialCoordinator.beginBackupValidation(for: folderURL, sourceKind: .folder)
        await partialCoordinator.validateDirectoryImport(from: folderURL, token: partialToken)
        XCTAssertEqual(partialCoordinator.replaceAllActionTitle, "Replace All Anyway")
        XCTAssertTrue(partialCoordinator.restoreBackupMessage.contains("broken-eth"))
        XCTAssertTrue(partialCoordinator.restoreBackupMessage.contains("removes all current portfolio data and does not preserve existing funds for skipped items"))

        let cleanCoordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { url in PreparedBackupImport(sourceURL: url, funds: []) },
                prepareDirectoryImport: { _ in cleanStaged },
                importPreparedBackup: { prepared, _ in
                    PortfolioImportResult(importedCount: prepared.fundCount, skippedFunds: [])
                },
                currentFundCount: { 1 },
                currentFundIDs: { ["coinbase-btc"] }
            ),
            activity: DataActivityTracker()
        )

        let cleanToken = cleanCoordinator.beginBackupValidation(for: folderURL, sourceKind: .folder)
        await cleanCoordinator.validateDirectoryImport(from: folderURL, token: cleanToken)
        XCTAssertEqual(cleanCoordinator.replaceAllActionTitle, "Replace All")
        XCTAssertFalse(cleanCoordinator.restoreBackupMessage.contains("does not preserve existing funds"))
    }

    func testOverwriteEnumerationFailureShowsExplicitMessageInsteadOfZero() async {
        let folderURL = URL(filePath: "/tmp/escapemint-overwrite-enum-fail", directoryHint: .isDirectory)
        let staged = PreparedBackupImport(
            sourceURL: folderURL,
            sourceKind: .folder,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ]
        )

        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { url in PreparedBackupImport(sourceURL: url, funds: staged.funds) },
                prepareDirectoryImport: { _ in staged },
                importPreparedBackup: { prepared, _ in
                    PortfolioImportResult(importedCount: prepared.fundCount, skippedFunds: [])
                },
                currentFundCount: { 2 },
                currentFundIDs: { throw MockImportError.unreadableBackup }
            ),
            activity: DataActivityTracker()
        )

        let token = coordinator.beginBackupValidation(for: folderURL, sourceKind: .folder)
        await coordinator.validateDirectoryImport(from: folderURL, token: token)

        XCTAssertTrue(coordinator.isShowingRestoreAlert)
        XCTAssertNil(coordinator.existingFundCount)
        XCTAssertNil(coordinator.pendingMatchingFundCount)
        XCTAssertTrue(coordinator.isExistingPortfolioUnknown)
        XCTAssertFalse(coordinator.restoreBackupMessage.contains("You have 0 now"))
        XCTAssertFalse(coordinator.restoreBackupMessage.contains("You have 2 now"))
        XCTAssertFalse(coordinator.restoreBackupMessage.contains("0 existing funds will be overwritten"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("Your current portfolio total is unknown"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("Couldn’t check how many existing funds will be overwritten on Merge."))
    }

    func testEnumerationFailureWithZeroCountFallbackShowsUnknownTotalAndGatesReplaceAll() async {
        actor EnumerationState {
            var shouldThrow = true
            var replaceCalls = 0
            func setShouldThrow(_ value: Bool) { shouldThrow = value }
            func readIDs() throws -> Set<String> {
                if shouldThrow {
                    throw MockImportError.unreadableBackup
                }
                return ["coinbase-btc", "fidelity-qqq"]
            }
            func recordReplace() { replaceCalls += 1 }
        }

        let state = EnumerationState()
        let backupURL = URL(filePath: "/tmp/escapemint-enum-fail-zero-fallback.json", directoryHint: .notDirectory)
        let staged = PreparedBackupImport(
            sourceURL: backupURL,
            sourceKind: .backupJSON,
            funds: [
                StagedBackupFund(id: "coinbase-btc", configData: Data("{}".utf8), tsvData: Data("date\tvalue\n".utf8)),
            ]
        )

        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                prepareBackupImport: { _ in staged },
                prepareDirectoryImport: { url in PreparedBackupImport(sourceURL: url, sourceKind: .folder, funds: []) },
                importPreparedBackup: { prepared, replacing in
                    if replacing {
                        await state.recordReplace()
                    }
                    return PortfolioImportResult(importedCount: prepared.fundCount, skippedFunds: prepared.skippedItems)
                },
                // Simulates dataStats() returning 0 on enumeration error.
                currentFundCount: { 0 },
                currentFundIDs: { try await state.readIDs() }
            ),
            activity: DataActivityTracker()
        )

        let token = coordinator.beginBackupValidation(for: backupURL, sourceKind: .backupJSON)
        await coordinator.validateBackupImport(from: backupURL, token: token)

        XCTAssertTrue(coordinator.isShowingRestoreAlert)
        XCTAssertFalse(coordinator.isShowingUnknownPortfolioReplaceAlert)
        XCTAssertNil(coordinator.existingFundCount)
        XCTAssertNil(coordinator.pendingMatchingFundCount)
        XCTAssertTrue(coordinator.isExistingPortfolioUnknown)
        XCTAssertEqual(coordinator.replaceAllActionTitle, "Replace All…")
        XCTAssertFalse(coordinator.restoreBackupMessage.contains("You have 0 now"))
        XCTAssertFalse(coordinator.restoreBackupMessage.contains("0 existing funds will be overwritten"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("Your current portfolio total is unknown"))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("Couldn’t check how many existing funds will be overwritten on Merge."))

        // Tapping Replace All while portfolio total is unknown must NOT execute destructive replacement.
        coordinator.confirmBackupImport(mode: .replace)
        await Task.yield()
        let replaceCallsBeforeExplicitConfirm = await state.replaceCalls
        XCTAssertEqual(replaceCallsBeforeExplicitConfirm, 0)
        XCTAssertFalse(coordinator.isShowingRestoreAlert)
        XCTAssertTrue(coordinator.isConfirmingUnknownPortfolioReplace)
        XCTAssertTrue(coordinator.isShowingUnknownPortfolioReplaceAlert)
        XCTAssertTrue(coordinator.unknownPortfolioReplaceMessage.contains("couldn’t read your current portfolio"))

        // Retrying check after storage recovers resolves the real total and clears the unknown-replace gate.
        await state.setShouldThrow(false)
        await coordinator.refreshPendingImportPreflightAsync()
        XCTAssertTrue(coordinator.isShowingRestoreAlert)
        XCTAssertFalse(coordinator.isShowingUnknownPortfolioReplaceAlert)
        XCTAssertFalse(coordinator.isExistingPortfolioUnknown)
        XCTAssertEqual(coordinator.existingFundCount, 2)
        XCTAssertEqual(coordinator.pendingMatchingFundCount, 1)
        XCTAssertEqual(coordinator.replaceAllActionTitle, "Replace All")
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("You have 2 now."))
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("1 existing fund will be overwritten on Merge."))

        // If enumeration fails again, explicit confirmation via confirmUnknownPortfolioReplace() permits Replace All.
        await state.setShouldThrow(true)
        await coordinator.refreshPendingImportPreflightAsync()
        XCTAssertTrue(coordinator.isExistingPortfolioUnknown)
        coordinator.confirmBackupImport(mode: .replace)
        XCTAssertTrue(coordinator.isShowingUnknownPortfolioReplaceAlert)

        let replaceDone = expectation(description: "explicit unknown portfolio replace completed")
        coordinator.onImportCompleted = { replaceDone.fulfill() }
        coordinator.confirmUnknownPortfolioReplace()
        await fulfillment(of: [replaceDone], timeout: 2)
        await Task.yield()

        let finalReplaceCalls = await state.replaceCalls
        XCTAssertEqual(finalReplaceCalls, 1)
        XCTAssertFalse(coordinator.isConfirmingUnknownPortfolioReplace)
        XCTAssertFalse(coordinator.isShowingUnknownPortfolioReplaceAlert)
    }

    // MARK: - Direct hydration and parallel directory preflight

    func testReplaceAllReceiptDoesNotOverwriteNewerHydrationOrRoundedValues() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "replace-receipt-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let disk = FundStore(fundsDirectory: fundsDir)
        let fund = FundData(platform: "receipt", ticker: "a",
                            config: FundConfig(fund_type: .stock, status: .active),
                            entries: [FundEntry(date: "2025-01-01", value: 123)])
        try await disk.writeFund(fund)
        let dataStore = FundDataStore(store: disk)
        await dataStore.reload()

        let backup = root.appending(path: "backup.json", directoryHint: .notDirectory)
        let input = BackupFund(id: fund.id, platform: fund.platform, ticker: fund.ticker,
                               config: fund.config, entries: [FundEntry(date: "2025-01-01", value: 12.123456789)])
        try JSONEncoder.pretty.encode(BackupDocument(funds: [input], backupDate: "2025-01-01T00:00:00Z"))
            .write(to: backup)
        let prepared = try await dataStore.prepareBackupImport(backup)

        let first = try await dataStore.importPreparedBackupWithResult(prepared, replacingExisting: true)
        let committed = await disk.readFundById(fund.id)
        XCTAssertEqual(first.committedFunds, committed.map { [$0] })
        XCTAssertEqual(dataStore.fund(byId: fund.id), committed)

        await disk.setOnReplaceAllReceipt {
            _ = await dataStore.appendEntry(fundId: fund.id, entry: FundEntry(date: "2025-01-02", value: 456))
        }
        let second = try await dataStore.importPreparedBackupWithResult(prepared, replacingExisting: true)
        await disk.setOnReplaceAllReceipt(nil)
        XCTAssertEqual(second.importedCount, 1)
        XCTAssertNil(second.committedFunds, "A newer disk mutation makes direct hydration unsafe")
        let latest = await disk.readFundById(fund.id)
        XCTAssertEqual(latest?.entries.count, 2)
        XCTAssertEqual(dataStore.fund(byId: fund.id), latest)
        XCTAssertTrue(dataStore.hasSyncedSummaries)
    }

    func testSuccessfulReplaceAllAndMergeHydrateFundDataStoreWithoutDirectoryRescanWhileFailureReloads() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-hydrate-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let replaceSourceDir = root.appending(path: "replace-src", directoryHint: .isDirectory)
        let directMergeDir = root.appending(path: "direct-merge-src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: replaceSourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directMergeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let diskStore = FundStore(fundsDirectory: fundsDir)
        try await diskStore.writeFund(FundData(
            platform: "legacy",
            ticker: "old",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 100)]
        ))

        let countingStore = CountingImportFundStore(inner: diskStore)
        let dataStore = FundDataStore(store: countingStore)
        await dataStore.reload()
        XCTAssertEqual(countingStore.readFundDirectoryCalls, 1)
        XCTAssertEqual(dataStore.funds.map(\.id), ["legacy-old"])
        countingStore.resetReadCounts()

        // 1. Replace All from prepared folder hydrates directly without readFundDirectory().
        for (id, ticker, value) in [("hydr-a", "a", 200.0), ("hydr-b", "b", 300.0)] {
            let cfg = FundConfig(fund_id: id, platform: "hydr", ticker: ticker, fund_type: .stock, status: .active)
            try JSONEncoder.pretty.encode(cfg)
                .write(to: replaceSourceDir.appending(path: "\(id).json", directoryHint: .notDirectory))
            try Data(buildTSV([FundEntry(date: "2025-02-01", value: value)]).utf8)
                .write(to: replaceSourceDir.appending(path: "\(id).tsv", directoryHint: .notDirectory))
        }

        let replacePrepared = try await dataStore.prepareDirectoryImport(replaceSourceDir)
        let replaceResult = try await dataStore.importPreparedBackupWithResult(replacePrepared, replacingExisting: true)
        XCTAssertEqual(replaceResult.importedCount, 2)
        XCTAssertEqual(countingStore.readFundDirectoryCalls, 0, "Successful Replace All must not rescan disk")
        XCTAssertEqual(countingStore.readFundsCalls, 0, "Successful Replace All must hydrate directly from memory")
        XCTAssertEqual(Set(dataStore.funds.map(\.id)), Set(["hydr-a", "hydr-b"]))
        XCTAssertEqual(dataStore.fund(byId: "hydr-a")?.entries.first?.value, 200)
        XCTAssertEqual(dataStore.fund(byId: "hydr-b")?.entries.first?.value, 300)
        XCTAssertTrue(dataStore.hasSyncedSummaries)
        XCTAssertNotNil(dataStore.summary(byId: "hydr-a"))
        XCTAssertEqual(dataStore.pendingFundCount, 0)

        // 2. Merge from prepared backup JSON updates existing and adds new fund without readFundDirectory().
        let mergeBackupURL = root.appending(path: "merge-backup.json", directoryHint: .notDirectory)
        let mergeFunds = [
            BackupFund(
                id: "hydr-a",
                platform: "hydr",
                ticker: "a",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: [FundEntry(date: "2025-03-01", value: 777)]
            ),
            BackupFund(
                id: "hydr-c",
                platform: "hydr",
                ticker: "c",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: [FundEntry(date: "2025-03-01", value: 555)]
            )
        ]
        try JSONEncoder.pretty.encode(BackupDocument(funds: mergeFunds, backupDate: "2025-03-01T00:00:00Z"))
            .write(to: mergeBackupURL)
        let mergePrepared = try await dataStore.prepareBackupImport(mergeBackupURL)
        let mergeResult = try await dataStore.importPreparedBackupWithResult(mergePrepared, replacingExisting: false)
        XCTAssertEqual(mergeResult.importedCount, 2)
        XCTAssertEqual(countingStore.readFundDirectoryCalls, 0, "Successful Merge must not rescan disk")
        XCTAssertEqual(countingStore.readFundsCalls, 0, "Successful Merge on loaded store must hydrate directly")
        XCTAssertEqual(Set(dataStore.funds.map(\.id)), Set(["hydr-a", "hydr-b", "hydr-c"]))
        XCTAssertEqual(dataStore.fund(byId: "hydr-a")?.entries.first?.value, 777)
        XCTAssertEqual(dataStore.fund(byId: "hydr-b")?.entries.first?.value, 300)
        XCTAssertEqual(dataStore.fund(byId: "hydr-c")?.entries.first?.value, 555)
        XCTAssertTrue(dataStore.hasSyncedSummaries)

        // 3. Direct folder import (`importFromDirectoryWithResult`) also hydrates directly without readFundDirectory().
        let directCfg = FundConfig(fund_id: "hydr-d", platform: "hydr", ticker: "d", fund_type: .stock, status: .active)
        try JSONEncoder.pretty.encode(directCfg)
            .write(to: directMergeDir.appending(path: "hydr-d.json", directoryHint: .notDirectory))
        try Data(buildTSV([FundEntry(date: "2025-04-01", value: 888)]).utf8)
            .write(to: directMergeDir.appending(path: "hydr-d.tsv", directoryHint: .notDirectory))
        let directResult = try await dataStore.importFromDirectoryWithResult(directMergeDir)
        XCTAssertEqual(directResult.importedCount, 1)
        XCTAssertEqual(countingStore.readFundDirectoryCalls, 0, "Successful direct folder import must not rescan disk")
        XCTAssertEqual(dataStore.fund(byId: "hydr-d")?.entries.first?.value, 888)

        // 4. Failed import must still trigger a full reload() (`readFundDirectory()`).
        countingStore.setFailNextImport(true)
        do {
            _ = try await dataStore.importPreparedBackupWithResult(replacePrepared, replacingExisting: true)
            XCTFail("Expected injected import failure")
        } catch {
            // Expected
        }
        XCTAssertEqual(countingStore.readFundDirectoryCalls, 1, "Failed import must trigger full reload()")
    }

    func testParallelDirectoryPreflightPreservesSortedFundsSkippedItemsAndStats() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-parallel-preflight-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let sourceDir = root.appending(path: "source", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = FundStore(fundsDirectory: fundsDir)
        await store.resetPairCommitStats()

        // Create 12 valid funds in reverse order to verify deterministic sorted output under concurrency.
        let validIDs = (1...12).map { String(format: "pf-%02d", $0) }
        for id in validIDs.reversed() {
            let cfg = FundConfig(fund_id: id, platform: "pf", ticker: id, fund_type: .stock, status: .active)
            try JSONEncoder.pretty.encode(cfg)
                .write(to: sourceDir.appending(path: "\(id).json", directoryHint: .notDirectory))
            try Data(buildTSV([FundEntry(date: "2025-01-15", value: 125)]).utf8)
                .write(to: sourceDir.appending(path: "\(id).tsv", directoryHint: .notDirectory))
        }

        // Missing .json
        try Data(buildTSV([FundEntry(date: "2025-01-15", value: 50)]).utf8)
            .write(to: sourceDir.appending(path: "pf-00-nojson.tsv", directoryHint: .notDirectory))
        // Bad TSV
        let badTSVCfg = FundConfig(fund_id: "pf-05-badtsv", platform: "pf", ticker: "badtsv", fund_type: .stock, status: .active)
        try JSONEncoder.pretty.encode(badTSVCfg)
            .write(to: sourceDir.appending(path: "pf-05-badtsv.json", directoryHint: .notDirectory))
        try Data("date\tvalue\n2025-01-15\tnot-a-number\n".utf8)
            .write(to: sourceDir.appending(path: "pf-05-badtsv.tsv", directoryHint: .notDirectory))
        // Missing required platform/ticker metadata
        let noMetaCfg = FundConfig(fund_id: "pf-09-nometa", fund_type: .stock, status: .active)
        try JSONEncoder.pretty.encode(noMetaCfg)
            .write(to: sourceDir.appending(path: "pf-09-nometa.json", directoryHint: .notDirectory))
        try Data(buildTSV([FundEntry(date: "2025-01-15", value: 75)]).utf8)
            .write(to: sourceDir.appending(path: "pf-09-nometa.tsv", directoryHint: .notDirectory))
        // Orphan .json without matching .tsv
        let orphanCfg = FundConfig(fund_id: "pf-99-orphan", platform: "pf", ticker: "orphan", fund_type: .stock, status: .active)
        try JSONEncoder.pretty.encode(orphanCfg)
            .write(to: sourceDir.appending(path: "pf-99-orphan.json", directoryHint: .notDirectory))

        let prepared = try await store.prepareDirectoryImport(from: sourceDir)

        XCTAssertEqual(prepared.funds.map(\.id), validIDs, "Staged funds must remain strictly sorted")
        for staged in prepared.funds {
            let fundData = try XCTUnwrap(staged.fundData, "Staged folder fund must retain parsed FundData")
            XCTAssertEqual(fundData.id, staged.id)
            XCTAssertEqual(fundData.platform, "pf")
            XCTAssertEqual(fundData.entries.count, 1)
            XCTAssertEqual(fundData.entries.first?.value, 125)
        }

        XCTAssertEqual(
            prepared.skippedItems.map(\.id),
            ["pf-00-nojson", "pf-05-badtsv", "pf-09-nometa", "pf-99-orphan"],
            "Skipped items must preserve exact sorted order (TSV skips then orphan JSON skips)"
        )
        XCTAssertEqual(prepared.skippedItems[0].reason, "Missing config (.json) file")
        XCTAssertTrue(prepared.skippedItems[2].reason.contains("missing required platform and ticker metadata"))
        XCTAssertEqual(prepared.skippedItems[3].reason, "Missing history (.tsv) file")

        let stats = await store.pairCommitStats
        XCTAssertEqual(stats.configJSONDecodes, 14)
        XCTAssertEqual(stats.tsvFullParses, 13)
    }

    func testFiftyFundFolderPreflightAndReplaceAllHydrationBenchmark() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-50fund-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let sourceDir = root.appending(path: "source", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fundCount = 50
        let entries: [FundEntry] = (1...20).map { day in
            FundEntry(
                date: String(format: "2025-01-%02d", day),
                value: Double(1000 + day * 25),
                action: .BUY,
                amount: 100
            )
        }
        let tsvData = Data(buildTSV(entries).utf8)
        for index in 0..<fundCount {
            let id = String(format: "bench-f%02d", index)
            let cfg = FundConfig(
                fund_id: id,
                platform: "bench",
                ticker: String(format: "f%02d", index),
                fund_type: .stock,
                status: .active,
                target_apy: 0.12
            )
            try JSONEncoder.pretty.encode(cfg)
                .write(to: sourceDir.appending(path: "\(id).json", directoryHint: .notDirectory))
            try tsvData
                .write(to: sourceDir.appending(path: "\(id).tsv", directoryHint: .notDirectory))
        }

        let diskStore = FundStore(fundsDirectory: fundsDir)
        let countingStore = CountingImportFundStore(inner: diskStore)
        let dataStore = FundDataStore(store: countingStore)
        await dataStore.reload()
        countingStore.resetReadCounts()

        let clock = ContinuousClock()
        let preflightStart = clock.now
        let prepared = try await dataStore.prepareDirectoryImport(sourceDir)
        let preflightDuration = preflightStart.duration(to: clock.now)

        let commitStart = clock.now
        let result = try await dataStore.importPreparedBackupWithResult(prepared, replacingExisting: true)
        let commitAndHydrateDuration = commitStart.duration(to: clock.now)

        XCTAssertEqual(prepared.fundCount, fundCount)
        XCTAssertEqual(result.importedCount, fundCount)
        XCTAssertEqual(dataStore.funds.count, fundCount)
        XCTAssertTrue(dataStore.hasSyncedSummaries)
        XCTAssertEqual(countingStore.readFundDirectoryCalls, 0, "50-fund Replace All must not rescan disk")
        XCTAssertEqual(countingStore.readFundsCalls, 0)
        XCTAssertLessThan(
            preflightDuration + commitAndHydrateDuration,
            .seconds(10),
            "50-fund preflight (\(preflightDuration)) + replaceAll/hydrate (\(commitAndHydrateDuration)) exceeded budget"
        )
    }
}

/// Counting `FundStoreProtocol` wrapper around an isolated `FundStore` used to verify
/// that successful Replace All and Merge commits hydrate `FundDataStore` directly
/// without invoking `readFundDirectory()`, while failed commits still trigger `reload()`.
private final class CountingImportFundStore: FundStoreProtocol, @unchecked Sendable {
    private struct Counters {
        var readFundDirectoryCalls = 0
        var readFundsCalls = 0
        var failNextImport = false
    }

    private let inner: FundStore
    private let lock = OSAllocatedUnfairLock(initialState: Counters())

    init(inner: FundStore) {
        self.inner = inner
    }

    var readFundDirectoryCalls: Int { lock.withLock { $0.readFundDirectoryCalls } }
    var readFundsCalls: Int { lock.withLock { $0.readFundsCalls } }

    func resetReadCounts() {
        lock.withLock {
            $0.readFundDirectoryCalls = 0
            $0.readFundsCalls = 0
        }
    }

    func setFailNextImport(_ fail: Bool) {
        lock.withLock { $0.failNextImport = fail }
    }

    private func consumeFailureIfArmed() throws {
        let shouldFail = lock.withLock { state -> Bool in
            if state.failNextImport {
                state.failNextImport = false
                return true
            }
            return false
        }
        if shouldFail {
            throw MockImportError.directoryFailed
        }
    }

    nonisolated var isICloud: Bool { inner.isICloud }
    func resolveStorageLocation() async { await inner.resolveStorageLocation() }
    func hasICloudAccount() async -> Bool { await inner.hasICloudAccount() }
    func retryICloudIfNeeded(maxAttempts: Int, delay: Duration) async -> Bool {
        await inner.retryICloudIfNeeded(maxAttempts: maxAttempts, delay: delay)
    }
    func migrateToICloudIfNeeded() async throws { try await inner.migrateToICloudIfNeeded() }
    func takeSyncConflicts() async -> [SyncConflictRecord] { await inner.takeSyncConflicts() }
    nonisolated func readAllFundConfigs() throws -> FundConfigListing { try inner.readAllFundConfigs() }
    nonisolated func readFundEntries(id: String) -> [FundEntry]? { inner.readFundEntries(id: id) }
    nonisolated func requestPendingICloudDownloads() { inner.requestPendingICloudDownloads() }
    nonisolated func hasDownloadedFundFiles(id: String) -> Bool { inner.hasDownloadedFundFiles(id: id) }

    func readFundDirectory() async throws -> FundDirectorySnapshot {
        lock.withLock { $0.readFundDirectoryCalls += 1 }
        return try await inner.readFundDirectory()
    }

    func readFunds(ids: Set<String>) async throws -> [String: FundReadResult] {
        lock.withLock { $0.readFundsCalls += 1 }
        return try await inner.readFunds(ids: ids)
    }

    func writeFund(_ fund: FundData, allowClearingEntries: Bool) async throws {
        try await inner.writeFund(fund, allowClearingEntries: allowClearingEntries)
    }
    func writeFunds(_ funds: [FundData]) async throws { try await inner.writeFunds(funds) }
    func renameFund(from oldId: String, to newFund: FundData) async throws {
        try await inner.renameFund(from: oldId, to: newFund)
    }
    func renameFunds(_ edits: [(oldId: String, newFund: FundData)]) async throws {
        try await inner.renameFunds(edits)
    }
    func appendEntry(fundId: String, entry: FundEntry) async throws {
        try await inner.appendEntry(fundId: fundId, entry: entry)
    }
    func appendEntries(_ writes: [(fundId: String, entry: FundEntry)]) async throws {
        try await inner.appendEntries(writes)
    }
    func replaceEntries(fundId: String, entries: [FundEntry], allowClearingEntries: Bool) async throws {
        try await inner.replaceEntries(fundId: fundId, entries: entries, allowClearingEntries: allowClearingEntries)
    }
    func replaceEntries(_ writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)]) async throws {
        try await inner.replaceEntries(writes)
    }
    func updateConfig(fundId: String, config: FundConfig) async throws -> Bool {
        try await inner.updateConfig(fundId: fundId, config: config)
    }
    func updateFundStatus(
        fundId: String,
        expected: FundStatus?,
        to status: FundStatus
    ) async throws -> FundStatusUpdateResult {
        try await inner.updateFundStatus(fundId: fundId, expected: expected, to: status)
    }
    func updateHistoryCache(fundId: String, cache: FundHistoryCache?) async throws -> Bool {
        try await inner.updateHistoryCache(fundId: fundId, cache: cache)
    }
    func updateHistoryCaches(_ updates: [(fundId: String, cache: FundHistoryCache?)]) async -> HistoryCacheBatchResult {
        await inner.updateHistoryCaches(updates)
    }
    func deleteFund(id: String) async throws { try await inner.deleteFund(id: id) }
    func deletePlatform(named platform: String) async throws -> Int {
        try await inner.deletePlatform(named: platform)
    }
    func backupFund(id: String) async throws -> URL { try await inner.backupFund(id: id) }
    func dataStats() async -> FundStore.DataStats { await inner.dataStats() }
    func testFundCount() async -> Int { await inner.testFundCount() }
    func existingFundIDs() async throws -> Set<String> { try await inner.existingFundIDs() }
    func prepareDirectoryImport(from sourceDir: URL) async throws -> PreparedBackupImport {
        try await inner.prepareDirectoryImport(from: sourceDir)
    }
    func importFromDirectory(_ sourceDir: URL) async throws -> Int {
        try consumeFailureIfArmed()
        return try await inner.importFromDirectory(sourceDir)
    }
    func importFromDirectoryWithResult(_ sourceDir: URL) async throws -> PortfolioImportResult {
        try consumeFailureIfArmed()
        return try await inner.importFromDirectoryWithResult(sourceDir)
    }
    func backupJSONFundCount(_ jsonURL: URL) async throws -> Int {
        try await inner.backupJSONFundCount(jsonURL)
    }
    func prepareBackupImport(from jsonURL: URL) async throws -> PreparedBackupImport {
        try await inner.prepareBackupImport(from: jsonURL)
    }
    func importPreparedBackup(_ prepared: PreparedBackupImport) async throws -> Int {
        try consumeFailureIfArmed()
        return try await inner.importPreparedBackup(prepared)
    }
    func importPreparedBackupWithResult(_ prepared: PreparedBackupImport) async throws -> PortfolioImportResult {
        try consumeFailureIfArmed()
        return try await inner.importPreparedBackupWithResult(prepared)
    }
    func replaceAllFunds(from prepared: PreparedBackupImport) async throws -> Int {
        try consumeFailureIfArmed()
        return try await inner.replaceAllFunds(from: prepared)
    }
    func replaceAllFundsWithResult(from prepared: PreparedBackupImport) async throws -> PortfolioImportResult {
        try consumeFailureIfArmed()
        return try await inner.replaceAllFundsWithResult(from: prepared)
    }
    func importFromBackupJSON(_ jsonURL: URL) async throws -> Int {
        try consumeFailureIfArmed()
        return try await inner.importFromBackupJSON(jsonURL)
    }
    func importFromBackupJSONWithResult(_ jsonURL: URL) async throws -> PortfolioImportResult {
        try consumeFailureIfArmed()
        return try await inner.importFromBackupJSONWithResult(jsonURL)
    }
    func replaceAllFundsFromBackupJSON(_ jsonURL: URL) async throws -> Int {
        try consumeFailureIfArmed()
        return try await inner.replaceAllFundsFromBackupJSON(jsonURL)
    }
    func replaceAllFundsFromBackupJSONWithResult(_ jsonURL: URL) async throws -> PortfolioImportResult {
        try consumeFailureIfArmed()
        return try await inner.replaceAllFundsFromBackupJSONWithResult(jsonURL)
    }
    func exportToBackupJSON() async throws -> URL { try await inner.exportToBackupJSON() }
    func backupAndClearFunds() async throws -> (count: Int, backupURL: URL?) {
        try await inner.backupAndClearFunds()
    }
    func loadTestData() async throws -> Int { try await inner.loadTestData() }
    func deleteTestFunds() async throws -> Int { try await inner.deleteTestFunds() }
}

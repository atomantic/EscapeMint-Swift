import SwiftUI
import CoreSpotlight
import UserNotifications

#if os(macOS)
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var reopenWindow: (() -> Void)?
    static let portfolioWindows = NSHashTable<NSWindow>.weakObjects()
    private var isObservingLifecycle = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !RuntimeEnvironment.isRunningUnitTests, !isObservingLifecycle else { return }
        isObservingLifecycle = true

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.willSleepNotification,
        ] {
            workspaceCenter.addObserver(
                self,
                selector: #selector(handleWorkspaceLockNotification(_:)),
                name: name,
                object: nil
            )
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard isObservingLifecycle else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        // swiftlint:disable:next notification_center_detachment
        NotificationCenter.default.removeObserver(self)
        isObservingLifecycle = false
    }

    func applicationDidHide(_ notification: Notification) {
        guard !RuntimeEnvironment.isRunningUnitTests else { return }
        AuthManager.shared.lock()
    }

    func applicationDidResignActive(_ notification: Notification) {
        guard !RuntimeEnvironment.isRunningUnitTests else { return }
        // Avoid locking during brief focus shifts caused by NSSavePanel / NSOpenPanel
        // modals or sheets (e.g. backup export/import in SettingsView).
        guard !Self.hasActiveFilePanel(in: NSApp.windows, modalWindow: NSApp.modalWindow) else { return }
        // Presenting the system Touch ID modal while locked also resigns active;
        // lockIfUnlocked() avoids cancelling an in-flight authentication prompt.
        AuthManager.shared.lockIfUnlocked()
    }

    nonisolated func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    nonisolated func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            DispatchQueue.main.async {
                Self.showOrCreateMainWindow()
            }
        }
        return true
    }

    static func preferredPortfolioWindow(
        orderedWindows: [NSWindow],
        portfolioWindows: [NSWindow]
    ) -> NSWindow? {
        if let visibleWindow = orderedWindows.first(where: { window in
            window.isVisible && portfolioWindows.contains(where: { $0 === window })
        }) {
            return visibleWindow
        }
        if let orderedWindow = orderedWindows.first(where: { window in
            portfolioWindows.contains(where: { $0 === window })
        }) {
            return orderedWindow
        }
        if let miniaturizedWindow = portfolioWindows.first(where: \.isMiniaturized) {
            return miniaturizedWindow
        }
        return portfolioWindows.first
    }

    static func showOrCreateMainWindow(
        isAppHidden: @MainActor () -> Bool = { NSApp.isHidden },
        unhideApp: @MainActor () -> Void = { NSApp.unhide(nil) },
        orderedWindows: @MainActor () -> [NSWindow] = { NSApp.orderedWindows },
        trackedPortfolioWindows: @MainActor () -> [NSWindow] = { portfolioWindows.allObjects },
        deminiaturizeWindow: @MainActor (NSWindow) -> Void = { $0.deminiaturize(nil) },
        focusWindow: @MainActor (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) },
        reopen: @MainActor () -> Void = { reopenWindow?() },
        activateApp: @MainActor () -> Void = { NSApp.activate() }
    ) {
        if isAppHidden() {
            unhideApp()
        }
        // A standalone Settings window can also become main, but it cannot
        // present the new-fund sheet or portfolio navigation. Prefer the
        // frontmost visible portfolio window, then any minimized/hidden one.
        if let window = preferredPortfolioWindow(
            orderedWindows: orderedWindows(),
            portfolioWindows: trackedPortfolioWindows()
        ) {
            if window.isMiniaturized {
                deminiaturizeWindow(window)
            }
            focusWindow(window)
            activateApp()
            return
        }
        reopen()
        activateApp()
    }

    @objc private func handleWorkspaceLockNotification(_ notification: Notification) {
        guard !RuntimeEnvironment.isRunningUnitTests else { return }
        AuthManager.shared.lock()
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        guard !RuntimeEnvironment.isRunningUnitTests else { return }
        guard let closingWindow = notification.object as? NSWindow,
              Self.isAppContentWindow(closingWindow) else { return }

        let hasOtherVisibleWindow = NSApp.windows.contains { window in
            window !== closingWindow && window.isVisible && Self.isAppContentWindow(window)
        }
        Self.portfolioWindows.remove(closingWindow)
        if !hasOtherVisibleWindow {
            AuthManager.shared.lock()
        }
    }

    private static func isAppContentWindow(_ window: NSWindow) -> Bool {
        if portfolioWindows.contains(window) {
            return true
        }
        return !(window is NSPanel) && window.sheetParent == nil && window.canBecomeMain
    }

    private static func hasActiveFilePanel(in windows: [NSWindow], modalWindow: NSWindow?) -> Bool {
        if modalWindow is NSSavePanel {
            return true
        }
        return windows.contains { window in
            if window is NSSavePanel, window.isVisible {
                return true
            }
            if window.attachedSheet is NSSavePanel {
                return true
            }
            return window.sheets.contains { $0 is NSSavePanel }
        }
    }
}

private struct PortfolioWindowRegistration: NSViewRepresentable {
    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { AppDelegate.portfolioWindows.add(window) }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ nsView: Marker, context: Context) {}
}
#endif

enum RuntimeEnvironment {
    /// True when this process is an XCTest host. Unit tests link the app via
    /// `TEST_HOST`, so without this check every test run would boot the production
    /// app (notification delegate, portfolio load, iCloud sync, Keychain) first.
    /// UI tests and screenshots launch the app as a separate process, so they are
    /// unaffected.
    static let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

@main
struct EscapeMintApp: App {
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var newFundRequested = false
    #endif

    init() {
        // Under XCTest the app is an inert host: tests build their own isolated instances.
        if RuntimeEnvironment.isRunningUnitTests { return }

        // Set notification delegate before any pending responses are delivered
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared

        // `-loadTestData` is a DEBUG-only fixture hook. Never ship a production
        // launch path that can erase a user's portfolio for test seeding.
        #if DEBUG
        if CommandLine.arguments.contains("-loadTestData") {
            UserDefaults.standard.set(true, forKey: AppStorageKeys.introCompleted)
            UserDefaults.standard.set(false, forKey: AppStorageKeys.showIntroOnLaunch)
            do {
                try FundStore.shared.loadTestDataSynchronously()
            } catch {
                fatalError("Failed to load required test fixtures: \(error.localizedDescription)")
            }
        }
        #endif
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            if RuntimeEnvironment.isRunningUnitTests {
                Color.clear
            } else {
                #if os(macOS)
                ContentView(newFundRequested: $newFundRequested)
                    .background { PortfolioWindowRegistration() }
                #else
                ContentView()
                #endif
            }
        }
        #if os(macOS)
        .defaultSize(width: 1400, height: 900)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit EscapeMint") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {
                NewFundCommand(newFundRequested: $newFundRequested)
            }
            CommandGroup(after: .toolbar) {
                Button("Refresh") {
                    AppDelegate.showOrCreateMainWindow()
                    Task { _ = await ICloudSyncMonitor.shared.syncNowWithStatus() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(RuntimeEnvironment.isRunningUnitTests || !AuthManager.shared.isUnlocked
                          || !FundDataStore.shared.isLoaded || ICloudSyncMonitor.shared.isSyncing)
            }
            CommandGroup(after: .windowArrangement) {
                ShowMainWindowCommand()
            }
        }
        #endif
        .onChange(of: scenePhase) { _, newPhase in
            guard !RuntimeEnvironment.isRunningUnitTests else { return }
            if newPhase == .background { AuthManager.shared.lock() }
            if newPhase == .active {
                AuthManager.shared.reconcileDeferredLockState()
                AuthManager.shared.refreshBiometry()
                DismissedAlertsStore.shared.refresh()
                Task {
                    await FundDataStore.shared.refreshForNewDay()
                    await DCANotificationManager.shared.checkAuthorization()
                }
            }
        }
        #if os(macOS)
        Settings {
            // The standalone Settings window exposes the same data and lock
            // controls as the sidebar. Protect both entry points.
            if RuntimeEnvironment.isRunningUnitTests {
                Color.clear
            } else if AuthManager.shared.isEnabled && !AuthManager.shared.isUnlocked {
                LockScreenView()
                    .frame(minWidth: 360, minHeight: 300)
            } else {
                SettingsView()
            }
        }
        #endif
    }
}

struct ContentView: View {
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appearsActive) private var appearsActive
    @Binding var newFundRequested: Bool
    @State private var activeEditor: FundEditor?
    #endif
    @State private var showNewFund = false
    @State private var appearance = AppearanceManager.shared
    @State private var auth = AuthManager.shared
    @AppStorage(AppStorageKeys.introCompleted) private var introCompleted = false
    @AppStorage(AppStorageKeys.showIntroOnLaunch) private var showIntroOnLaunch = false
    @State private var showIntroGuide = false
    @State private var showStrategyGuide = false
    @State private var showLoadTestConfirm = false
    @State private var hasHandledLaunchWelcome = false
    @State private var welcomeDismissedByLock = false
    @State private var pendingWelcomeAction: WelcomeAction?
    @State private var activity = DataActivityTracker.shared
    @State private var importCoordinator = PortfolioImportCoordinator()
    @State private var bannerCoordinator = BannerCoordinator()
    @State private var selectedTab: Int = {
        if let tabValue = ContentView.launchValue(after: "-startTab", environmentKey: "ESCAPEMINT_START_TAB"),
           let tab = Int(tabValue) {
            return tab
        }
        return 0
    }()
    private var store: FundDataStore { .shared }

    nonisolated static func isLockScreenActive(isAuthEnabled: Bool, isUnlocked: Bool) -> Bool {
        isAuthEnabled && !isUnlocked
    }

    enum LaunchWelcomeDecision: Equatable, Sendable {
        case deferUntilReady
        case present
        case skip(markIntroCompleted: Bool)
    }

    nonisolated static func launchWelcomeDecision(
        isLocked: Bool,
        hasHandledLaunchWelcome: Bool,
        welcomeDismissedByLock: Bool = false,
        isLoadingTestData: Bool,
        isConfigLoaded: Bool,
        isLoaded: Bool,
        hasExistingFunds: Bool,
        introCompleted: Bool,
        showIntroOnLaunch: Bool
    ) -> LaunchWelcomeDecision {
        guard !isLocked else { return .deferUntilReady }
        guard !isLoadingTestData else { return .skip(markIntroCompleted: false) }
        if welcomeDismissedByLock { return .present }
        guard !hasHandledLaunchWelcome else { return .skip(markIntroCompleted: false) }
        guard isConfigLoaded else { return .deferUntilReady }
        if showIntroOnLaunch {
            guard isLoaded || hasExistingFunds else { return .deferUntilReady }
            return .present
        }
        guard isLoaded else { return .deferUntilReady }
        if hasExistingFunds {
            return .skip(markIntroCompleted: !introCompleted)
        }
        return introCompleted ? .skip(markIntroCompleted: false) : .present
    }

    nonisolated static func shouldAutoPresentWelcome(
        isLocked: Bool,
        hasHandledLaunchWelcome: Bool,
        welcomeDismissedByLock: Bool = false,
        isLoadingTestData: Bool,
        introCompleted: Bool,
        showIntroOnLaunch: Bool,
        isConfigLoaded: Bool = true,
        isLoaded: Bool = true,
        hasExistingFunds: Bool = false
    ) -> Bool {
        launchWelcomeDecision(
            isLocked: isLocked,
            hasHandledLaunchWelcome: hasHandledLaunchWelcome,
            welcomeDismissedByLock: welcomeDismissedByLock,
            isLoadingTestData: isLoadingTestData,
            isConfigLoaded: isConfigLoaded,
            isLoaded: isLoaded,
            hasExistingFunds: hasExistingFunds,
            introCompleted: introCompleted,
            showIntroOnLaunch: showIntroOnLaunch
        ) == .present
    }

    enum WelcomeDismissOutcome: Equatable, Sendable {
        case createFund
        case importBackup
        case loadSampleData
        case confirmLoadSampleData
        case openStrategyGuide
        case ignored
    }

    nonisolated static func allowsInlineSampleDataLoad(hasExistingFunds: Bool) -> Bool {
        !hasExistingFunds
    }

    nonisolated static func welcomeDismissOutcome(
        for action: WelcomeAction,
        hasExistingFunds: Bool,
        isDataBusy: Bool
    ) -> WelcomeDismissOutcome {
        switch action {
        case .createFund:
            return .createFund
        case .importBackup:
            return isDataBusy ? .ignored : .importBackup
        case .exploreSampleData:
            guard !isDataBusy else { return .ignored }
            return hasExistingFunds ? .confirmLoadSampleData : .loadSampleData
        case .openStrategyGuide:
            return .openStrategyGuide
        }
    }

    private var existingFundCount: Int {
        store.funds.count + store.pendingFundCount
    }

    private var hasExistingFunds: Bool {
        existingFundCount > 0
    }

    private var hasExistingTestFunds: Bool {
        SampleDataBanner.hasExistingTestFunds(
            funds: store.funds,
            pendingFunds: Array(store.pendingFunds.values)
        )
    }

    private var isDataBusy: Bool {
        activity.isBusy || activity.isCheckingBackup
    }

    #if os(macOS)
    enum NewFundRequestAction: Equatable, Sendable {
        case wait
        case drop
        case present
    }

    nonisolated static func resolveNewFundRequest(
        newFundRequested: Bool,
        appearsActive: Bool,
        isStoreLoaded: Bool,
        hasHandledLaunchWelcome: Bool = true,
        showIntroGuide: Bool,
        isEditorActive: Bool
    ) -> NewFundRequestAction {
        guard newFundRequested, appearsActive else { return .wait }
        if isEditorActive { return .drop }
        guard isStoreLoaded, hasHandledLaunchWelcome, !showIntroGuide else { return .wait }
        return .present
    }
    #endif

    private var isLocked: Bool {
        Self.isLockScreenActive(isAuthEnabled: auth.isEnabled, isUnlocked: auth.isUnlocked)
    }

    var body: some View {
        Group {
            if isLocked {
                LockScreenView()
            } else if !store.isConfigLoaded {
                loadingView
            } else {
                #if os(macOS)
                MacContentView(editor: $activeEditor)
                    .tint(.mint)
                    // A request survives reopening the window, loading, and unlock.
                    // Only the active window consumes it, and an open editor blocks it.
                    .onChange(
                        of: Self.resolveNewFundRequest(
                            newFundRequested: newFundRequested,
                            appearsActive: appearsActive,
                            isStoreLoaded: store.isLoaded,
                            hasHandledLaunchWelcome: hasHandledLaunchWelcome && !welcomeDismissedByLock,
                            showIntroGuide: showIntroGuide,
                            isEditorActive: activeEditor != nil
                        ),
                        initial: true
                    ) { _, action in
                        switch action {
                        case .wait:
                            break
                        case .drop:
                            newFundRequested = false
                        case .present:
                            newFundRequested = false
                            showNewFund = true
                        }
                    }
                #else
                tabContent
                .tint(.mint)
                .onReceive(NotificationCenter.default.publisher(for: .selectDashboard)) { _ in
                    selectedTab = 0
                    dashboardPath = []
                }
                .onReceive(NotificationCenter.default.publisher(for: .selectBacktest)) { _ in
                    selectedTab = 1
                }
                .onChange(
                    of: NavigationPruningKey(
                        isLoaded: store.isLoaded,
                        revision: store.revision,
                        hasReadError: store.readError != nil,
                        isReloadReady: store.loadingPhase == .ready,
                        pendingFundIds: store.pendingFundIds
                    ),
                    initial: true
                ) { _, _ in
                    pruneNavigationPaths()
                }
                #endif
            }
        }
        .preferredColorScheme(appearance.mode.colorScheme)
        .privacySensitive()
        #if os(macOS)
        .focusedSceneValue(\.isFundEditorActive, activeEditor != nil)
        #endif
        .alert(
            "Changed on Two Devices",
            isPresented: Binding(
                get: { !store.syncConflicts.isEmpty && !isLocked },
                set: { if !$0 && !isLocked { store.acknowledgeSyncConflicts() } }
            )
        ) {
            #if os(macOS)
            Button("Reveal in Finder") {
                let urls = store.syncConflicts.map(\.backupFolderURL)
                StorageRecoveryGuidance.revealInFinder(urls)
                store.acknowledgeSyncConflicts()
            }
            #else
            Button("Copy Folder Path") {
                let paths = StorageRecoveryGuidance.conflictBackupPaths(for: store.syncConflicts)
                if !paths.isEmpty {
                    BannerClipboard.copy(paths)
                    bannerCoordinator.present(
                        "Copied conflict backup folder path",
                        severity: .info,
                        sourceID: RootBannerSource.manualSync.rawValue
                    )
                }
                store.acknowledgeSyncConflicts()
            }
            #endif
            Button("OK", role: .cancel) {
                store.acknowledgeSyncConflicts()
            }
        } message: {
            Text(Self.syncConflictAlertMessage(
                for: store.syncConflicts,
                backupsLocation: StorageRecoveryGuidance.backupsLocationDescription
            ))
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let fundId = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
            PendingFundLink.open(id: fundId)
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .sheet(isPresented: $showIntroGuide, onDismiss: handleWelcomeDismiss) {
            WelcomeFlowView(
                isPresented: $showIntroGuide,
                existingFundCount: existingFundCount,
                onAction: { action in
                    pendingWelcomeAction = action
                },
                onExploreSampleData: inlineWelcomeSampleDataHandler
            )
        }
        .alert(SampleDataBanner.loadConfirmationTitle, isPresented: $showLoadTestConfirm) {
            Button("Cancel", role: .cancel) {}
            Button(SampleDataBanner.loadConfirmationActionTitle) {
                Task { await loadSampleDataFromWelcome() }
            }
        } message: {
            Text(SampleDataBanner.loadConfirmationMessage(hasExistingTestFunds: hasExistingTestFunds))
        }
        .sheet(isPresented: $showStrategyGuide) {
            IntroGuideView(isPresented: $showStrategyGuide)
        }
        .sheet(isPresented: $showNewFund) {
            CreateFundView { fundId in
                notifyFundCreated(id: fundId)
            }
        }
        .onReceive(NotificationCenter.default.fundCreatedPublisher()) { fundId in
            Self.presentFundCreatedBanner(
                coordinator: bannerCoordinator,
                fundId: fundId,
                fund: store.fund(byId: fundId)
            )
        }
        .portfolioImportPresenter(coordinator: importCoordinator, showToast: false)
        .onChange(
            of: DiskWriteBannerState(
                message: store.lastDiskWriteError,
                details: store.lastDiskWriteDetails,
                severity: store.lastDiskWriteSeverity,
                hasRetry: store.hasDiskWriteRetryAction,
                revision: store.diskWriteErrorRevision
            ),
            initial: true
        ) { _, _ in
            Self.reconcileDiskWriteBanner(coordinator: bannerCoordinator, store: store)
        }
        .onChange(of: ICloudSyncMonitor.shared.lastManualSyncMessage, initial: true) { _, _ in
            Self.reconcileManualSyncBanner(
                coordinator: bannerCoordinator,
                syncMonitor: ICloudSyncMonitor.shared,
                severity: Self.manualSyncBannerSeverity(
                    readError: store.readError,
                    unreadableFundCount: store.unreadableFundIds.count,
                    pendingFundCount: store.pendingFundCount
                )
            )
        }
        .onChange(of: importCoordinator.bannerMessage?.id, initial: true) { _, _ in
            Self.reconcileImportBanner(coordinator: bannerCoordinator, importCoordinator: importCoordinator)
        }
        .banner(bannerCoordinator.binding(isSuppressed: isLocked))
        .onChange(of: isLocked, initial: true) { _, locked in
            importCoordinator.setPresentationSuppressed(locked)
            if locked {
                dismissOverlaysForLock()
            } else {
                presentLaunchWelcomeIfNeeded()
            }
        }
        .onChange(of: store.isConfigLoaded && store.isLoaded) { _, ready in
            if ready {
                presentLaunchWelcomeIfNeeded()
            }
        }
        .task {
            // -loadTestData is handled in EscapeMintApp.init() before views load
            BacktestCache.shared.startLoading(prioritizeGuide: false)
            await store.loadIfNeeded()
            presentLaunchWelcomeIfNeeded()
            ICloudSyncMonitor.shared.startMonitoring()
            #if os(iOS)
            applyLaunchNavigationArguments()
            #endif
            #if os(macOS)
            // -selectFund <id>: auto-navigate to fund detail after load. iOS already
            // handles this in applyLaunchNavigationArguments(); posting again here
            // would reset the dashboard path and push the fund detail twice.
            if let idx = CommandLine.arguments.firstIndex(of: "-selectFund"),
               idx + 1 < CommandLine.arguments.count {
                let fundId = CommandLine.arguments[idx + 1]
                try? await Task.sleep(for: .milliseconds(500))
                NotificationCenter.default.postSelectFund(id: fundId)
            }
            #endif
        }
        .onAppear {
            #if os(macOS)
            AppDelegate.reopenWindow = { [openWindow] in openWindow(id: "main") }
            #endif
        }
    }

    private func dismissOverlaysForLock() {
        if showIntroGuide {
            welcomeDismissedByLock = true
        }
        showIntroGuide = false
        showStrategyGuide = false
        showNewFund = false
        showLoadTestConfirm = false
        pendingWelcomeAction = nil
        #if os(macOS)
        activeEditor = nil
        #endif
    }

    private func presentLaunchWelcomeIfNeeded() {
        switch Self.launchWelcomeDecision(
            isLocked: isLocked,
            hasHandledLaunchWelcome: hasHandledLaunchWelcome,
            welcomeDismissedByLock: welcomeDismissedByLock,
            isLoadingTestData: CommandLine.arguments.contains("-loadTestData"),
            isConfigLoaded: store.isConfigLoaded,
            isLoaded: store.isLoaded,
            hasExistingFunds: hasExistingFunds,
            introCompleted: introCompleted,
            showIntroOnLaunch: showIntroOnLaunch
        ) {
        case .deferUntilReady:
            return
        case .skip(let markIntroCompleted):
            if markIntroCompleted {
                introCompleted = true
            }
            hasHandledLaunchWelcome = true
        case .present:
            welcomeDismissedByLock = false
            hasHandledLaunchWelcome = true
            showIntroGuide = true
        }
    }

    private func handleWelcomeDismiss() {
        guard !isLocked, !welcomeDismissedByLock else {
            pendingWelcomeAction = nil
            return
        }
        introCompleted = true
        guard let action = pendingWelcomeAction else { return }
        pendingWelcomeAction = nil
        switch Self.welcomeDismissOutcome(
            for: action,
            hasExistingFunds: hasExistingFunds,
            isDataBusy: isDataBusy
        ) {
        case .createFund:
            showNewFund = true
        case .importBackup:
            importCoordinator.pickImport(mode: .backupOrFolder)
        case .loadSampleData:
            Task { await loadSampleDataFromWelcome() }
        case .confirmLoadSampleData:
            showLoadTestConfirm = true
        case .openStrategyGuide:
            showStrategyGuide = true
        case .ignored:
            break
        }
    }

    enum RootBannerSource: String, Sendable {
        case diskWrite
        case manualSync
        case portfolioImport
        case sampleData
        case fundCreated
    }

    @MainActor
    @discardableResult
    static func presentFundCreatedBanner(
        coordinator: BannerCoordinator,
        fundId: String,
        fund: FundData?
    ) -> Bool {
        let message: String
        if let fund {
            message = "Created \(fund.ticker.uppercased()) on \(fund.platform.capitalized)"
        } else {
            message = "Created fund \(fundId)"
        }
        return coordinator.present(
            message,
            severity: .success,
            sourceID: RootBannerSource.fundCreated.rawValue
        )
    }

    private struct DiskWriteBannerState: Equatable {
        let message: String?
        let details: String?
        let severity: BannerSeverity
        let hasRetry: Bool
        let revision: Int
    }

    nonisolated static func syncConflictAlertMessage(
        for conflicts: [SyncConflictRecord],
        backupsLocation: String
    ) -> String {
        let names = conflicts.map(\.displayLabel).joined(separator: ", ")
        return """
        \(names) changed here and on another device, and the \
        changes couldn't be combined. iCloud's version is in use. Both versions are saved in \
        \(backupsLocation), in folders starting with "conflict". You can also review these \
        conflict backups anytime in Settings under Storage.
        """
    }

    nonisolated static func manualSyncBannerSeverity(
        readError: String?,
        unreadableFundCount: Int,
        pendingFundCount: Int
    ) -> BannerSeverity {
        if readError != nil { return .error }
        return (unreadableFundCount > 0 || pendingFundCount > 0) ? .warning : .success
    }

    @MainActor
    static func reconcileDiskWriteBanner(
        coordinator: BannerCoordinator,
        store: FundDataStore
    ) {
        guard let error = store.lastDiskWriteError else {
            coordinator.clearSource(RootBannerSource.diskWrite.rawValue)
            return
        }
        let severity = store.lastDiskWriteSeverity
        let details = store.lastDiskWriteDetails ?? error
        let retryLabel = store.lastDiskWriteRetryLabel
        let errorRevision = store.diskWriteErrorRevision
        var onRetry: (@MainActor () -> Void)?
        if store.hasDiskWriteRetryAction {
            onRetry = {
                Task { @MainActor in
                    await store.runDiskWriteRetry(matchingRevision: errorRevision)
                }
            }
        }
        coordinator.present(
            error,
            severity: severity,
            sourceID: RootBannerSource.diskWrite.rawValue,
            copyText: details,
            copyLabel: "Copy Details",
            retryLabel: retryLabel,
            onRetry: onRetry,
            onDismiss: {
                store.clearDiskWriteError(matchingRevision: errorRevision)
            }
        )
    }

    @MainActor
    static func reconcileManualSyncBanner(
        coordinator: BannerCoordinator,
        syncMonitor: ICloudSyncMonitor,
        severity: BannerSeverity
    ) {
        guard let message = syncMonitor.lastManualSyncMessage else {
            coordinator.clearSource(RootBannerSource.manualSync.rawValue)
            return
        }
        let banner = BannerMessage(
            sourceID: RootBannerSource.manualSync.rawValue,
            message: message,
            severity: severity,
            onDismiss: {
                if syncMonitor.lastManualSyncMessage == message {
                    syncMonitor.lastManualSyncMessage = nil
                }
            }
        )
        let presented = coordinator.present(banner)
        if !presented && !banner.isPersistent && syncMonitor.lastManualSyncMessage == message {
            syncMonitor.lastManualSyncMessage = nil
        }
    }

    @MainActor
    static func reconcileImportBanner(
        coordinator: BannerCoordinator,
        importCoordinator: PortfolioImportCoordinator
    ) {
        guard let incoming = importCoordinator.bannerMessage else {
            coordinator.clearSource(RootBannerSource.portfolioImport.rawValue)
            return
        }
        let incomingID = incoming.id
        let existingOnDismiss = incoming.onDismiss
        let banner = BannerMessage(
            id: incomingID,
            sourceID: RootBannerSource.portfolioImport.rawValue,
            message: incoming.message,
            severity: incoming.severity,
            persistent: incoming.isPersistent,
            copyText: incoming.copyText,
            copyLabel: incoming.copyLabel,
            retryLabel: incoming.retryLabel,
            onRetry: incoming.onRetry,
            onDismiss: {
                if importCoordinator.bannerMessage?.id == incomingID {
                    importCoordinator.bannerMessage = nil
                }
                existingOnDismiss?()
            }
        )
        let presented = coordinator.present(banner)
        if !presented && !banner.isPersistent && importCoordinator.bannerMessage?.id == incomingID {
            importCoordinator.bannerMessage = nil
        }
    }

    private var inlineWelcomeSampleDataHandler: (@MainActor @Sendable () async -> Void)? {
        guard Self.allowsInlineSampleDataLoad(hasExistingFunds: hasExistingFunds) else {
            return nil
        }
        return { await loadSampleDataFromWelcome() }
    }

    private func loadSampleDataFromWelcome() async {
        await SampleDataBanner.performLoad(
            sourceID: RootBannerSource.sampleData.rawValue,
            beforePresentSuccess: { NotificationCenter.default.postSelectDashboard() },
            onBanner: { bannerCoordinator.present($0) }
        )
    }

    @ViewBuilder
    private var loadingView: some View {
        EscapeMintLoadingView(
            message: store.loadingPhase.message,
            progress: nil,
            detail: store.isStartupTakingLonger
                ? (store.startupUsesICloud
                    ? "This is taking longer than usual. iCloud may need to download your portfolio files. EscapeMint will keep trying; check your internet connection if the delay continues."
                    : "This is taking longer than usual. EscapeMint is still preparing your portfolio.")
                : (store.startupUsesICloud ? "Preparing your portfolio files from iCloud" : "Preparing your portfolio"),
            loadedCount: store.loadedFundCount,
            totalCount: store.funds.count,
            recoveryAction: store.isStartupTakingLonger && store.startupUsesICloud
                ? { store.retryStartupDownloads() } : nil
        )
    }

    #if os(macOS)
    @MainActor
    static func handleMacDeepLink(
        _ deepLink: EscapeMintDeepLink,
        showMainWindow: @MainActor () -> Void = defaultShowMainWindow,
        postSelectDashboard: @MainActor () -> Void = { NotificationCenter.default.postSelectDashboard() },
        postSelectFund: @MainActor (String) -> Void = { NotificationCenter.default.postSelectFund(id: $0) }
    ) {
        switch deepLink {
        case .dashboard:
            _ = PendingFundLink.take()
            showMainWindow()
            postSelectDashboard()
        case .fund(let fundId):
            // Queues through PendingFundLink so biometric lock stays enforced
            // and navigation runs only after the user unlocks.
            PendingFundLink.open(
                id: fundId,
                showMainWindow: showMainWindow,
                postSelectFund: postSelectFund
            )
        }
    }

    @MainActor
    private static func defaultShowMainWindow() {
        guard !RuntimeEnvironment.isRunningUnitTests else { return }
        AppDelegate.showOrCreateMainWindow()
    }
    #endif

    private func handleDeepLink(_ url: URL) {
        guard let deepLink = EscapeMintDeepLink(url: url) else { return }
        #if os(iOS)
        switch deepLink {
        case .dashboard:
            _ = PendingFundLink.take()
            selectedTab = 0
            dashboardPath = []
        case .fund(let fundId):
            // Queues through PendingFundLink so biometric lock stays enforced
            // and navigation runs only after the user unlocks.
            PendingFundLink.open(id: fundId)
        }
        #else
        Self.handleMacDeepLink(deepLink)
        #endif
    }

    /// Resolves a launch argument (`flag value`) falling back to an environment variable.
    /// Static so it is usable from `@State` initializers (before `self` exists) and on all platforms.
    static func launchValue(after flag: String, environmentKey: String) -> String? {
        if let idx = CommandLine.arguments.firstIndex(of: flag),
           idx + 1 < CommandLine.arguments.count {
            return CommandLine.arguments[idx + 1]
        }
        return ProcessInfo.processInfo.environment[environmentKey]
    }

    #if os(iOS)
    private struct NavigationPruningKey: Equatable {
        let isLoaded: Bool
        let revision: Int
        let hasReadError: Bool
        let isReloadReady: Bool
        let pendingFundIds: Set<String>
    }

    @State private var dashboardPath: [FundDestination] = []
    @State private var auditTrailPath: [FundDestination] = []
    @State private var platformsPath: [PlatformTabDestination] = []

    private func applyLaunchNavigationArguments() {
        if let tabValue = Self.launchValue(after: "-startTab", environmentKey: "ESCAPEMINT_START_TAB"),
           let tab = Int(tabValue) {
            selectedTab = tab
        }

        if let fundId = Self.launchValue(after: "-selectFund", environmentKey: "ESCAPEMINT_SELECT_FUND") {
            selectedTab = 0
            dashboardPath = [FundDestination(fundId: fundId)]
        }
    }

    private func showFund(_ id: String) {
        _ = PendingFundLink.take()
        selectedTab = 0
        dashboardPath = [FundDestination(fundId: id)]
    }

    private func applyNavigationPaths(_ next: IOSTabNavigationPaths) {
        if next.dashboard != dashboardPath {
            dashboardPath = next.dashboard
        }
        if next.auditTrail != auditTrailPath {
            auditTrailPath = next.auditTrail
        }
        if next.platforms != platformsPath {
            platformsPath = next.platforms
        }
    }

    private func currentNavigationPaths() -> IOSTabNavigationPaths {
        IOSTabNavigationPaths(
            dashboard: dashboardPath,
            auditTrail: auditTrailPath,
            platforms: platformsPath
        )
    }

    private func renamingState(for paths: IOSTabNavigationPaths) -> (fundIds: Set<String>, platforms: Set<String>) {
        var renamingFundIds = Set<String>()
        var renamingPlatforms = Set<String>()
        for destination in paths.dashboard where store.isRenaming(fundId: destination.fundId) {
            renamingFundIds.insert(destination.fundId)
        }
        for destination in paths.auditTrail where store.isRenaming(fundId: destination.fundId) {
            renamingFundIds.insert(destination.fundId)
        }
        for destination in paths.platforms {
            switch destination {
            case .platform(let platformDestination) where store.isRenaming(platform: platformDestination.platform):
                renamingPlatforms.insert(platformDestination.platform)
            case .fund(let fundDestination) where store.isRenaming(fundId: fundDestination.fundId):
                renamingFundIds.insert(fundDestination.fundId)
            default:
                break
            }
        }
        return (renamingFundIds, renamingPlatforms)
    }

    private func pruneNavigationPaths() {
        let isAuthoritative = store.isLoaded && store.readError == nil && store.loadingPhase == .ready
        guard isAuthoritative else { return }
        let current = currentNavigationPaths()
        guard !current.dashboard.isEmpty || !current.auditTrail.isEmpty || !current.platforms.isEmpty else {
            return
        }
        let validFundIds = Set(store.funds.map(\.id))
        let validPlatforms = Set(store.funds.map(\.platform))
        let pendingFundIds = store.pendingFundIds
        let pendingPlatforms = Set(store.pendingFunds.values.map(\.platform))
        let hasUnavailableConfigs = !pendingFundIds.subtracting(store.pendingFunds.keys).isEmpty
        var fundPlatformsById: [String: String] = [:]
        for fund in store.pendingFunds.values {
            fundPlatformsById[fund.id] = fund.platform
        }
        for fund in store.funds {
            fundPlatformsById[fund.id] = fund.platform
        }
        let renaming = renamingState(for: current)
        let pruned = current.pruningDeletedDestinations(
            validFundIds: validFundIds,
            validPlatforms: validPlatforms,
            pendingFundIds: pendingFundIds,
            pendingPlatforms: pendingPlatforms,
            hasUnavailableConfigs: hasUnavailableConfigs,
            fundPlatformsById: fundPlatformsById,
            renamingFundIds: renaming.fundIds,
            renamingPlatforms: renaming.platforms,
            isAuthoritative: isAuthoritative
        )
        applyNavigationPaths(pruned)
    }

    private func handleFundRemoved(fundId: String, verifiedDeleted: Bool) {
        if verifiedDeleted {
            let current = currentNavigationPaths()
            let canPrunePlatforms = store.isLoaded && store.readError == nil && store.loadingPhase == .ready
            let pendingFundIds = store.pendingFundIds
            let hasUnavailableConfigs = !pendingFundIds.subtracting(store.pendingFunds.keys).isEmpty
            let renaming = renamingState(for: current)
            let updated = current.removingVerifiedDeletedFund(
                id: fundId,
                validPlatforms: Set(store.funds.map(\.platform)),
                pendingPlatforms: Set(store.pendingFunds.values.map(\.platform)),
                hasUnavailableConfigs: hasUnavailableConfigs,
                renamingPlatforms: renaming.platforms,
                canPrunePlatforms: canPrunePlatforms
            )
            applyNavigationPaths(updated)
        }
        pruneNavigationPaths()
    }

    private func updateRenamedFundPaths(from oldId: String, to newId: String) {
        let updated = currentNavigationPaths().replacingFundId(from: oldId, to: newId)
        applyNavigationPaths(updated)
        pruneNavigationPaths()
    }

    private func makeFundDetailView(for destination: FundDestination) -> FundDetailView {
        FundDetailView(
            fundId: destination.fundId,
            autoShowAddEntry: destination.autoShowAddEntry,
            onFundRemoved: { removedId, verifiedDeleted in
                handleFundRemoved(fundId: removedId, verifiedDeleted: verifiedDeleted)
            },
            onFundRenamed: { oldId, newId in updateRenamedFundPaths(from: oldId, to: newId) }
        )
    }

    private var dashboardTab: some View {
        NavigationStack(path: $dashboardPath) {
            DashboardView()
                .navigationDestination(for: FundDestination.self) { destination in
                    makeFundDetailView(for: destination)
                }
        }
    }

    private var backtestTab: some View {
        NavigationStack { BacktestView() }
    }

    private var auditTrailTab: some View {
        NavigationStack(path: $auditTrailPath) {
            AuditTrailView()
                .navigationDestination(for: FundDestination.self) { destination in
                    makeFundDetailView(for: destination)
                }
        }
    }

    private var platformsTab: some View {
        NavigationStack(path: $platformsPath) {
            PlatformsView()
                .navigationDestination(for: PlatformTabDestination.self) { destination in
                    switch destination {
                    case .platform(let platformDestination):
                        PlatformDetailView(platform: platformDestination.platform)
                    case .fund(let fundDestination):
                        makeFundDetailView(for: fundDestination)
                    }
                }
        }
    }

    private var settingsTab: some View {
        NavigationStack { SettingsView() }
    }

    private var tabContent: some View {
        Group {
            if #available(iOS 18.0, *) {
                TabView(selection: $selectedTab) {
                    Tab("Dashboard", systemImage: "chart.bar.fill", value: 0) {
                        dashboardTab
                    }
                    Tab("Backtest", systemImage: "waveform.path.ecg", value: 1) {
                        backtestTab
                    }
                    Tab("Audit Trail", systemImage: "list.clipboard.fill", value: 2) {
                        auditTrailTab
                    }
                    Tab("Platforms", systemImage: "building.2.fill", value: 3) {
                        platformsTab
                    }
                    Tab("Settings", systemImage: "gear", value: 4) {
                        settingsTab
                    }
                }
                .liquidGlassTabBar()
            } else {
                TabView(selection: $selectedTab) {
                    dashboardTab
                        .tabItem { Label("Dashboard", systemImage: "chart.bar.fill") }
                        .tag(0)
                    backtestTab
                        .tabItem { Label("Backtest", systemImage: "waveform.path.ecg") }
                        .tag(1)
                    auditTrailTab
                        .tabItem { Label("Audit Trail", systemImage: "list.clipboard.fill") }
                        .tag(2)
                    platformsTab
                        .tabItem { Label("Platforms", systemImage: "building.2.fill") }
                        .tag(3)
                    settingsTab
                        .tabItem { Label("Settings", systemImage: "gear") }
                        .tag(4)
                }
            }
        }
        .onReceive(NotificationCenter.default.selectFundPublisher()) { showFund($0) }
        .onAppear { if let id = PendingFundLink.take() { showFund(id) } }
    }
    #endif
}

struct FundDestination: Hashable, Sendable {
    let fundId: String
    let autoShowAddEntry: Bool

    init(fundId: String, autoShowAddEntry: Bool = false) {
        self.fundId = fundId
        self.autoShowAddEntry = autoShowAddEntry
    }
}

struct PlatformDestination: Hashable, Sendable {
    let platform: String
}

enum PlatformTabDestination: Hashable, Sendable {
    case platform(PlatformDestination)
    case fund(FundDestination)
}

/// Pure, platform-independent representation of the fund-bearing iOS tab
/// navigation stacks (`Dashboard`, `Audit Trail`, and `Platforms`).
struct IOSTabNavigationPaths: Equatable, Sendable {
    var dashboard: [FundDestination] = []
    var auditTrail: [FundDestination] = []
    var platforms: [PlatformTabDestination] = []

    /// Prunes deleted fund destinations from every managed tab stack, reconciles
    /// pushed platform parents when a fund changes platform (including stable-ID
    /// renames), and removes any unattached platform destination whose platform no
    /// longer has funds in the store. Pending/unavailable records and in-flight
    /// renames are preserved, and non-authoritative snapshots (e.g. incomplete
    /// reloads or read errors) leave all paths untouched.
    func pruningDeletedDestinations(
        validFundIds: Set<String>,
        validPlatforms: Set<String>,
        pendingFundIds: Set<String> = [],
        pendingPlatforms: Set<String> = [],
        hasUnavailableConfigs: Bool = false,
        fundPlatformsById: [String: String] = [:],
        renamingFundIds: Set<String> = [],
        renamingPlatforms: Set<String> = [],
        isAuthoritative: Bool = true
    ) -> IOSTabNavigationPaths {
        guard isAuthoritative else { return self }

        let keepFund: (FundDestination) -> Bool = { destination in
            validFundIds.contains(destination.fundId)
                || pendingFundIds.contains(destination.fundId)
                || renamingFundIds.contains(destination.fundId)
        }
        let keepPlatform: (PlatformDestination) -> Bool = { destination in
            hasUnavailableConfigs
                || validPlatforms.contains(destination.platform)
                || pendingPlatforms.contains(destination.platform)
                || renamingPlatforms.contains(destination.platform)
        }

        var reconciledPlatforms: [PlatformTabDestination] = []
        reconciledPlatforms.reserveCapacity(platforms.count)
        for destination in platforms {
            switch destination {
            case .platform(let platformDestination):
                reconciledPlatforms.append(.platform(platformDestination))
            case .fund(let fundDestination):
                guard keepFund(fundDestination) else { continue }
                if let currentPlatform = fundPlatformsById[fundDestination.fundId] {
                    if case .platform(let parentPlatform) = reconciledPlatforms.last {
                        if parentPlatform.platform != currentPlatform {
                            reconciledPlatforms[reconciledPlatforms.count - 1] = .platform(
                                PlatformDestination(platform: currentPlatform)
                            )
                        }
                    } else {
                        reconciledPlatforms.append(.platform(PlatformDestination(platform: currentPlatform)))
                    }
                }
                reconciledPlatforms.append(.fund(fundDestination))
            }
        }

        var prunedPlatforms: [PlatformTabDestination] = []
        prunedPlatforms.reserveCapacity(reconciledPlatforms.count)
        for (index, destination) in reconciledPlatforms.enumerated() {
            switch destination {
            case .fund:
                prunedPlatforms.append(destination)
            case .platform(let platformDestination):
                let hasFollowingFund: Bool
                if index + 1 < reconciledPlatforms.count,
                   case .fund = reconciledPlatforms[index + 1] {
                    hasFollowingFund = true
                } else {
                    hasFollowingFund = false
                }
                if hasFollowingFund || keepPlatform(platformDestination) {
                    prunedPlatforms.append(destination)
                }
            }
        }

        return IOSTabNavigationPaths(
            dashboard: dashboard.filter(keepFund),
            auditTrail: auditTrail.filter(keepFund),
            platforms: prunedPlatforms
        )
    }

    /// Removes a specific fund whose deletion has been verified (e.g. an explicit
    /// in-app delete) across all managed stacks, even if global pruning is paused
    /// due to a read error or pending records. Platform parents are only pruned
    /// when `canPrunePlatforms` is true and no unavailable configs remain.
    func removingVerifiedDeletedFund(
        id deletedFundId: String,
        validPlatforms: Set<String>,
        pendingPlatforms: Set<String> = [],
        hasUnavailableConfigs: Bool = false,
        renamingPlatforms: Set<String> = [],
        canPrunePlatforms: Bool = true
    ) -> IOSTabNavigationPaths {
        let keepFund: (FundDestination) -> Bool = { $0.fundId != deletedFundId }
        let remainingPlatforms = platforms.filter { destination in
            switch destination {
            case .platform:
                return true
            case .fund(let fundDestination):
                return keepFund(fundDestination)
            }
        }

        let keepPlatform: (PlatformDestination) -> Bool = { destination in
            !canPrunePlatforms
                || hasUnavailableConfigs
                || validPlatforms.contains(destination.platform)
                || pendingPlatforms.contains(destination.platform)
                || renamingPlatforms.contains(destination.platform)
        }

        var prunedPlatforms: [PlatformTabDestination] = []
        prunedPlatforms.reserveCapacity(remainingPlatforms.count)
        for (index, destination) in remainingPlatforms.enumerated() {
            switch destination {
            case .fund:
                prunedPlatforms.append(destination)
            case .platform(let platformDestination):
                let hasFollowingFund: Bool
                if index + 1 < remainingPlatforms.count,
                   case .fund = remainingPlatforms[index + 1] {
                    hasFollowingFund = true
                } else {
                    hasFollowingFund = false
                }
                if hasFollowingFund || keepPlatform(platformDestination) {
                    prunedPlatforms.append(destination)
                }
            }
        }

        return IOSTabNavigationPaths(
            dashboard: dashboard.filter(keepFund),
            auditTrail: auditTrail.filter(keepFund),
            platforms: prunedPlatforms
        )
    }

    /// Updates pushed fund routes across all managed tabs after an in-place rename
    /// so subsequent store updates do not treat the old ID as deleted.
    func replacingFundId(from oldId: String, to newId: String) -> IOSTabNavigationPaths {
        guard oldId != newId else { return self }
        let replaceFund: (FundDestination) -> FundDestination = { destination in
            guard destination.fundId == oldId else { return destination }
            return FundDestination(fundId: newId, autoShowAddEntry: false)
        }

        return IOSTabNavigationPaths(
            dashboard: dashboard.map(replaceFund),
            auditTrail: auditTrail.map(replaceFund),
            platforms: platforms.map { destination in
                switch destination {
                case .platform:
                    destination
                case .fund(let fundDestination):
                    .fund(replaceFund(fundDestination))
                }
            }
        )
    }
}

#if os(iOS)
private extension View {
    /// Adopts the iOS 26 liquid-glass tab bar polish: the floating glass tab
    /// bar minimizes as the user scrolls down, giving content more room and a
    /// more native feel on current OS versions. No-op on iOS 17–25, where the
    /// standard tab bar is retained.
    @ViewBuilder
    func liquidGlassTabBar() -> some View {
        if #available(iOS 26, *) {
            self.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }
}
#endif

#if os(macOS)
struct NewFundCommand: View {
    @FocusedValue(\.isFundEditorActive) private var isFundEditorActive
    @Binding var newFundRequested: Bool

    nonisolated static func canRequestNewFund(
        hasAttachedSheet: Bool,
        isEditorActive: Bool
    ) -> Bool {
        !hasAttachedSheet && !isEditorActive
    }

    private var isEditorActive: Bool {
        isFundEditorActive == true
    }

    var body: some View {
        Button("New Fund") {
            guard Self.canRequestNewFund(
                hasAttachedSheet: NSApp.mainWindow?.attachedSheet != nil,
                isEditorActive: isEditorActive
            ) else { return }
            newFundRequested = true
            AppDelegate.showOrCreateMainWindow()
        }
        .keyboardShortcut("n", modifiers: .command)
        .disabled(isEditorActive)
    }
}

struct ShowMainWindowCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Main Window") {
            AppDelegate.showOrCreateMainWindow()
        }
        .keyboardShortcut("0", modifiers: .command)
        .onAppear {
            AppDelegate.reopenWindow = { [openWindow] in openWindow(id: "main") }
        }
    }
}
#endif

#if os(macOS)
struct MacContentView: View {
    private var store: FundDataStore { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var editor: FundEditor?
    @State private var selectedNav: NavItem? = .dashboard
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var pendingAddEntryFundId: String?
    @State private var notificationGate = NotificationGate()

    enum DeferredNavigation: Equatable, Sendable {
        case fund(String)
        case dashboard
        case backtest
        case platforms
        case platform(String)
    }

    struct NotificationGate: Equatable, Sendable {
        var deferredNavigation: DeferredNavigation?
        var deferredAddEntryFundId: String?

        mutating func receiveNavigation(_ target: DeferredNavigation, isEditorActive: Bool) -> DeferredNavigation? {
            guard isEditorActive else { return target }
            deferredNavigation = target
            if let pending = deferredAddEntryFundId {
                if case .fund(let id) = target, id == pending {
                    // Preserve matching deferred add-entry for the same fund
                } else {
                    deferredAddEntryFundId = nil
                }
            }
            return nil
        }

        mutating func receiveShowAddEntry(fundId: String, isEditorActive: Bool) -> String? {
            guard isEditorActive else { return fundId }
            deferredAddEntryFundId = fundId
            return nil
        }

        mutating func takeDeferred() -> (navigation: DeferredNavigation?, addEntryFundId: String?) {
            defer {
                deferredNavigation = nil
                deferredAddEntryFundId = nil
            }
            return (deferredNavigation, deferredAddEntryFundId)
        }
    }

    enum PlatformSection: String, Hashable {
        case active
        case closed
    }

    enum NavItem: Hashable {
        case dashboard
        case backtest
        case auditTrail
        case platforms
        case settings
        case fund(String)
        case platform(String, section: PlatformSection)

        var id: String {
            switch self {
            case .dashboard: return "dashboard"
            case .backtest: return "backtest"
            case .auditTrail: return "auditTrail"
            case .platforms: return "platforms"
            case .settings: return "settings"
            case .fund(let id): return "fund-\(id)"
            case .platform(let name, let section): return "platform-\(section.rawValue)-\(name)"
            }
        }
    }

    nonisolated static func defaultPlatformSection(
        for platform: String,
        activePlatforms: Set<String>
    ) -> PlatformSection {
        activePlatforms.contains(platform) ? .active : .closed
    }

    struct SidebarGroupingSnapshot {
        let groupedActive: [(String, [FundData])]
        let groupedClosed: [(String, [FundData])]
        let activePlatforms: Set<String>
    }

    nonisolated static func buildSidebarGrouping(from summaries: [FundSummary]) -> SidebarGroupingSnapshot {
        var activeByPlatform: [String: [(lowerTicker: String, fund: FundData)]] = [:]
        var closedByPlatform: [String: [(lowerTicker: String, fund: FundData)]] = [:]

        for summary in summaries {
            let fund = summary.fund
            let item = (lowerTicker: fund.ticker.lowercased(), fund: fund)
            if fund.config.status == .closed {
                closedByPlatform[fund.platform, default: []].append(item)
            } else {
                activeByPlatform[fund.platform, default: []].append(item)
            }
        }

        func sortGroups(_ buckets: [String: [(lowerTicker: String, fund: FundData)]]) -> [(String, [FundData])] {
            buckets.keys.sorted().compactMap { platform in
                guard let items = buckets[platform] else { return nil }
                let sortedFunds = items
                    .sorted { $0.lowerTicker < $1.lowerTicker }
                    .map(\.fund)
                return (platform, sortedFunds)
            }
        }

        return SidebarGroupingSnapshot(
            groupedActive: sortGroups(activeByPlatform),
            groupedClosed: sortGroups(closedByPlatform),
            activePlatforms: Set(activeByPlatform.keys)
        )
    }

    @State private var cachedSidebarGrouping = SidebarGroupingSnapshot(
        groupedActive: [],
        groupedClosed: [],
        activePlatforms: []
    )
    @State private var cachedGroupingRevision: Int? = nil

    private var currentSidebarGrouping: SidebarGroupingSnapshot {
        if cachedGroupingRevision == store.revision {
            return cachedSidebarGrouping
        }
        return Self.buildSidebarGrouping(from: store.summaries)
    }

    @State private var collapsedPlatforms: Set<String> = []
    @State private var pendingCollapseOverrides: [String: Bool] = [:]
    @State private var didLoadCollapsedState = false

    private func sidebarPlatformKey(_ platform: String, closed: Bool) -> String {
        CollapsedPlatformsStore.sectionKey(platform: platform, closed: closed)
    }

    private func isSidebarCollapsed(_ platform: String, closed: Bool) -> Bool {
        collapsedPlatforms.contains(sidebarPlatformKey(platform, closed: closed))
    }

    private func toggleSidebarPlatform(_ platform: String, closed: Bool) {
        let key = sidebarPlatformKey(platform, closed: closed)
        let isNowCollapsed = !collapsedPlatforms.contains(key)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            if isNowCollapsed {
                collapsedPlatforms.insert(key)
            } else {
                collapsedPlatforms.remove(key)
            }
        }
        recordSidebarCollapseChange(key: key, isCollapsed: isNowCollapsed)
    }

    private func showFund(_ id: String) {
        _ = PendingFundLink.take()
        selectedNav = .fund(id)
        // Auto-expand platform if collapsed
        if let fund = store.funds.first(where: { $0.id == id }) {
            let closed = fund.config.status == .closed
            let key = sidebarPlatformKey(fund.platform, closed: closed)
            if collapsedPlatforms.contains(key) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { _ = collapsedPlatforms.remove(key) }
                recordSidebarCollapseChange(key: key, isCollapsed: false)
            }
        }
    }

    private func recordSidebarCollapseChange(key: String, isCollapsed: Bool) {
        if didLoadCollapsedState {
            CollapsedPlatformsStore.save(collapsedPlatforms, forKey: AppStorageKeys.sidebarCollapsed)
        } else {
            pendingCollapseOverrides[key] = isCollapsed
        }
    }

    private var hasCompleteCollapsedSnapshot: Bool {
        CollapsedPlatformsStore.isCompletePortfolioSnapshot(
            isLoaded: store.isLoaded,
            readError: store.readError,
            pendingFundCount: store.pendingFundCount,
            hasSyncedSummaries: store.hasSyncedSummaries
        )
    }

    private func loadSidebarCollapsedState() {
        guard !didLoadCollapsedState else { return }
        let result = CollapsedPlatformsStore.loadOrSeedDefault(
            forKey: AppStorageKeys.sidebarCollapsed,
            closedPlatforms: currentSidebarGrouping.groupedClosed.map(\.0),
            isCompleteSnapshot: hasCompleteCollapsedSnapshot,
            pendingOverrides: pendingCollapseOverrides
        )
        collapsedPlatforms = result.keys
        didLoadCollapsedState = result.didResolve
        if result.didResolve {
            pendingCollapseOverrides.removeAll()
        }
    }

    private func applyNavigation(_ target: DeferredNavigation) {
        switch target {
        case .fund(let id):
            showFund(id)
        case .dashboard:
            selectedNav = .dashboard
        case .backtest:
            selectedNav = .backtest
        case .platforms:
            selectedNav = .platforms
        case .platform(let name):
            let section = Self.defaultPlatformSection(
                for: name,
                activePlatforms: currentSidebarGrouping.activePlatforms
            )
            selectedNav = .platform(name, section: section)
        }
    }

    private func handleNavigationNotification(_ target: DeferredNavigation) {
        if let immediate = notificationGate.receiveNavigation(target, isEditorActive: editor != nil) {
            applyNavigation(immediate)
        }
    }

    private func flushDeferredNotifications() {
        let deferred = notificationGate.takeDeferred()
        if let addEntryId = deferred.addEntryFundId {
            pendingAddEntryFundId = addEntryId
        }
        if let nav = deferred.navigation {
            applyNavigation(nav)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 300)
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .modifier(FundEditorOverlay(editor: $editor))
        .onChange(of: store.revision, initial: true) { _, revision in
            cachedSidebarGrouping = Self.buildSidebarGrouping(from: store.summaries)
            cachedGroupingRevision = revision
        }
        .onChange(of: editor == nil) { _, isClosed in
            guard isClosed else { return }
            flushDeferredNotifications()
        }
        .onReceive(NotificationCenter.default.selectFundPublisher()) { id in
            handleNavigationNotification(.fund(id))
        }
        .onAppear {
            if editor == nil, let id = PendingFundLink.take() { showFund(id) }
        }
        .onReceive(NotificationCenter.default.showAddEntryPublisher()) { id in
            if let immediateId = notificationGate.receiveShowAddEntry(fundId: id, isEditorActive: editor != nil) {
                pendingAddEntryFundId = immediateId
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectDashboard)) { _ in
            handleNavigationNotification(.dashboard)
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectBacktest)) { _ in
            handleNavigationNotification(.backtest)
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectPlatforms)) { _ in
            handleNavigationNotification(.platforms)
        }
        .onReceive(NotificationCenter.default.selectPlatformPublisher()) { name in
            handleNavigationNotification(.platform(name))
        }
        .onChange(of: selectedNav) { _, newNav in
            // Clear stale pending add-entry if user navigated elsewhere
            guard let pending = pendingAddEntryFundId else { return }
            if case .fund(let id) = newNav, id == pending { return }
            pendingAddEntryFundId = nil
        }
    }

    @ViewBuilder
    private var sidebar: some View {
        let grouping = currentSidebarGrouping
        List(selection: $selectedNav) {
            // Logo + name + sync
            HStack(spacing: 8) {
                Image(systemName: "leaf.fill")
                    .foregroundStyle(.mint)
                    .font(.title2)
                    .accessibilityHidden(true)
                Text("EscapeMint")
                    .font(.title3).fontWeight(.bold)
                    .foregroundStyle(.textPrimary)
                    .sectionHeading()
                Spacer()
                if store.isICloud {
                    Button {
                        Task { _ = await ICloudSyncMonitor.shared.syncNowWithStatus() }
                    } label: {
                        Group {
                            if ICloudSyncMonitor.shared.isSyncing {
                                ProgressView().controlSize(.small)
                            } else if ICloudSyncMonitor.shared.monitoringError != nil {
                                Image(systemName: "exclamationmark.icloud")
                                    .foregroundStyle(.warningText)
                                    .font(.callout)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath.icloud")
                                    .foregroundStyle(.textMuted)
                                    .font(.callout)
                            }
                        }
                        .minAccessibleTarget()
                    }
                    .buttonStyle(.accessiblePlain(enforceMinTarget: false))
                    .disabled(!store.isLoaded || ICloudSyncMonitor.shared.isSyncing)
                    .accessibilityLabel("Sync with iCloud")
                    .help(ICloudSyncMonitor.shared.monitoringError ?? "Sync with iCloud")
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .padding(.vertical, 4)

            if store.isICloud, let monitoringError = ICloudSyncMonitor.shared.monitoringError {
                VStack(alignment: .leading, spacing: 4) {
                    Label(monitoringError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry Live Sync") {
                        ICloudSyncMonitor.shared.retryMonitoring()
                    }
                    .buttonStyle(.accessiblePlain(alignment: .leading))
                    .font(.caption2)
                    .foregroundStyle(.mint)
                }
                .padding(.vertical, 2)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            // Navigation
            Section("Navigation") {
                let unsnoozedAlertCount = DismissedAlertsStore.shared.unsnoozedCount(for: store.actionableFunds)
                HStack {
                    Label("Dashboard", systemImage: "chart.bar.fill")
                    if unsnoozedAlertCount > 0 {
                        Spacer()
                        Text("\(unsnoozedAlertCount)")
                            .font(.caption2).fontWeight(.bold).foregroundStyle(.onAccentFill)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.destructiveFill, in: .rect(cornerRadius: 8))
                    }
                }
                .tag(NavItem.dashboard)

                Label("Backtest", systemImage: "waveform.path.ecg")
                    .tag(NavItem.backtest)
                    .accessibilityIdentifier("nav-backtest")
                Label("Audit Trail", systemImage: "list.clipboard.fill")
                    .tag(NavItem.auditTrail)
                    .accessibilityIdentifier("nav-audit-trail")
                Label("Platforms", systemImage: "building.2.fill")
                    .tag(NavItem.platforms)
                    .accessibilityIdentifier("nav-platforms")
            }

            // Active funds grouped by platform
            sidebarFundSection("Active Funds", grouped: grouping.groupedActive, closed: false)

            if !grouping.groupedClosed.isEmpty {
                sidebarFundSection("Closed Funds", grouped: grouping.groupedClosed, closed: true)
            }

            // Bottom section
            Section {
                Label("Settings", systemImage: "gear")
                    .tag(NavItem.settings)
            }

            // Version
            HStack {
                Spacer()
                Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
                    .font(.caption2)
                    .foregroundStyle(.textMuted)
                Spacer()
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Color.bg)
        .toolbar(.hidden, for: .automatic)
        .onAppear { loadSidebarCollapsedState() }
        .onChange(of: hasCompleteCollapsedSnapshot, initial: true) { _, complete in
            if complete { loadSidebarCollapsedState() }
        }
    }

    @ViewBuilder
    private func sidebarFundSection(_ title: String, grouped: [(String, [FundData])], closed: Bool) -> some View {
        Section(title) {
            ForEach(grouped, id: \.0) { platform, platformFunds in
                let collapsed = isSidebarCollapsed(platform, closed: closed)
                sidebarPlatformHeader(platform: platform, count: platformFunds.count, closed: closed)

                // Individual funds (collapsible)
                if !collapsed {
                    ForEach(platformFunds) { fund in
                        HStack(spacing: 6) {
                            CategoryBadge(category: fund.config.category, size: 9)
                            Text(fund.ticker.uppercased())
                                .font(.callout)
                                .foregroundStyle(closed ? Color.textMuted : Color.primary)
                            if isTestPlatform(fund.platform) {
                                Text("Demo")
                                    .font(.caption2).fontWeight(.semibold)
                                    .tagBadge(tone: .mint)
                            }
                            if !closed {
                                Spacer()
                                if let summary = store.summaryMap[fund.id],
                                   summary.isDueForAction,
                                   let rec = summary.recommendation {
                                    let isHold = rec.action == .HOLD
                                    Text(rec.action.rawValue)
                                        .font(.caption2).fontWeight(.semibold)
                                        .foregroundStyle(isHold ? .textMuted : .onAccentFill)
                                        .padding(.horizontal, 4).padding(.vertical, 1)
                                        .background(Color.backgroundForAction(rec.action))
                                        .clipShape(.rect(cornerRadius: 3))
                                }
                            }
                        }
                        .padding(.leading, 20)
                        .padding(.vertical, 1)
                        .tag(NavItem.fund(fund.id))
                    }
                    .listRowBackground(Color.white.opacity(0.03))
                }
            }
        }
    }

    @ViewBuilder
    private func sidebarPlatformHeader(platform: String, count: Int, closed: Bool) -> some View {
        let targetNav: NavItem = .platform(platform, section: closed ? .closed : .active)
        let isSelected = selectedNav == targetNav
        let isCollapsed = isSidebarCollapsed(platform, closed: closed)
        HStack(spacing: 4) {
            Button {
                toggleSidebarPlatform(platform, closed: closed)
            } label: {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption2).foregroundStyle(.textMuted)
            }
            .buttonStyle(.accessiblePlain)
            .accessibilityLabel(isCollapsed ? "Expand \(platform.capitalized)" : "Collapse \(platform.capitalized)")
            .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")

            Button {
                selectedNav = targetNav
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isSelected ? "building.2.fill" : "building.2")
                        .font(.caption).foregroundStyle(isSelected ? .mint : .textMuted)
                        .accessibilityHidden(true)
                    Text(platform.capitalized)
                        .font(.callout).fontWeight(isSelected ? .bold : .medium)
                        .foregroundStyle(isSelected ? .mint : (closed ? .textMuted : .textPrimary))
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.mint)
                            .accessibilityHidden(true)
                    }
                    Spacer()
                    Text("\(count)")
                        .font(.caption2)
                        .foregroundStyle(.textMuted)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isSelected ? Color.mint.opacity(0.12) : .clear)
                .clipShape(.rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? Color.mint : .clear, lineWidth: 1)
                }
            }
            .buttonStyle(.accessiblePlain(alignment: .leading))
            .accessibilityLabel("\(platform.capitalized), \(count) \(closed ? "closed" : "active") funds")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint("Shows \(platform.capitalized) platform overview")
        }
    }

    @ViewBuilder
    private var detail: some View {
        Group {
            switch selectedNav {
            case .dashboard, .none:
                DashboardView()
            case .backtest:
                BacktestView()
            case .auditTrail:
                AuditTrailView()
            case .platforms:
                PlatformsView()
            case .settings:
                SettingsView()
            case .fund(let id):
                FundDetailView(
                    fundId: id,
                    autoShowAddEntry: pendingAddEntryFundId == id,
                    onAutoShowAddEntryConsumed: {
                        if pendingAddEntryFundId == id {
                            pendingAddEntryFundId = nil
                        }
                    }
                )
                .id(id)
            case .platform(let name, _):
                PlatformDetailView(platform: name)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.bg)
    }
}
#endif

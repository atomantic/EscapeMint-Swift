import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(iOS)
private enum SettingsTab: String, CaseIterable, Hashable {
    case general = "General"
    case data = "Data"
    case about = "About"
}
#endif

struct SettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true
    @State private var appearance = AppearanceManager.shared
    private var store: FundDataStore { .shared }
    @State private var statsRefresher = SettingsStatsRefresher()
    @State private var importCoordinator = PortfolioImportCoordinator()
    @State private var exportCoordinator = BackupExportCoordinator()
    @State private var activity = DataActivityTracker.shared
    @State private var activeBanner: BannerMessage?
    @State private var showClearConfirm = false
    @State private var showLoadTestConfirm = false
    @State private var showRemoveTestConfirm = false
    @AppStorage(AppStorageKeys.showIntroOnLaunch) var showIntroOnLaunch = false
    @AppStorage(AppStorageKeys.advancedTools) var advancedToolsEnabled = false
    @AppStorage(AppStorageKeys.advancedEntryMode) var advancedEntryMode = false
    @State private var showWelcomeFlow = false
    @State private var showStrategyGuide = false
    @State private var showCreateFund = false
    @State private var pendingWelcomeAction: WelcomeAction?
    @State private var auth = AuthManager.shared
    @State private var notifications = DCANotificationManager.shared
    #if DEBUG
    @State private var showLoadingPreview = false
    #endif
    #if os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: SettingsTab = .general
    #endif

    private var statsRefreshKey: SettingsStatsRefreshKey {
        SettingsStatsRefreshKey.make(from: store, isDataTabVisible: shouldRefreshDataStats)
    }

    private var shouldRefreshDataStats: Bool {
        #if os(iOS)
        selectedTab == .data
        #else
        true
        #endif
    }

    private var isAppLocked: Bool {
        auth.isEnabled && !auth.isUnlocked
    }

    private var existingFundCount: Int {
        store.funds.count + store.pendingFundCount
    }

    private var hasExistingTestFunds: Bool {
        Self.hasExistingTestFunds(
            refresherTestFundCount: statsRefresher.testFundCount,
            funds: store.funds,
            pendingFunds: Array(store.pendingFunds.values)
        )
    }

    nonisolated static func hasExistingTestFunds(
        refresherTestFundCount: Int,
        funds: [FundData],
        pendingFunds: [FundData]
    ) -> Bool {
        SampleDataBanner.hasExistingTestFunds(
            refresherTestFundCount: refresherTestFundCount,
            funds: funds,
            pendingFunds: pendingFunds
        )
    }

    var body: some View {
        tabContainer
            .task { await notifications.checkAuthorization() }
            .task(id: statsRefreshKey) {
                await statsRefresher.refreshIfNeeded(from: store, isDataTabVisible: shouldRefreshDataStats)
            }
            .onAppear {
                auth.refreshBiometry()
                importCoordinator.onImportCompleted = {
                    if statsRefresher.lastCompletedKey == statsRefreshKey {
                        await refreshStats()
                    }
                }
            }
            .onChange(of: isAppLocked, initial: true) { _, locked in
                exportCoordinator.setPresentationSuppressed(locked)
            }
            .onDisappear {
                exportCoordinator.invalidateActiveExport()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    auth.refreshBiometry()
                    Task { await notifications.checkAuthorization() }
                }
            }
            .onChange(of: auth.settingError) { _, newError in
                if let newError, !newError.isEmpty {
                    postAccessibilityAnnouncement(newError, priority: .error)
                }
            }
            .onChange(of: notifications.permissionDeniedMessage) { _, message in
                guard let message, !message.isEmpty else { return }
                if Self.shouldPresentNotificationFailureBanner(
                    message: message,
                    isPermissionDenied: notifications.isPermissionDenied
                ) {
                    presentBannerOrAnnounce(message, severity: .warning)
                } else {
                    postAccessibilityAnnouncement("Warning: \(message)", priority: .error)
                }
                notifications.permissionDeniedMessage = nil
            }
            .onChange(of: importCoordinator.bannerMessage?.id) { _, _ in
                guard let incoming = importCoordinator.bannerMessage else { return }
                presentBannerOrAnnounce(incoming)
                importCoordinator.bannerMessage = nil
            }
            .banner($activeBanner)
            .sheet(isPresented: $showWelcomeFlow, onDismiss: handleWelcomeDismiss) {
                WelcomeFlowView(
                    isPresented: $showWelcomeFlow,
                    existingFundCount: existingFundCount,
                    onAction: { action in
                        pendingWelcomeAction = action
                    }
                )
            }
            .sheet(isPresented: $showStrategyGuide) {
                IntroGuideView(isPresented: $showStrategyGuide)
            }
            .sheet(isPresented: $showCreateFund) {
                CreateFundView { fundId in
                    notifyFundCreated(id: fundId)
                }
            }
            #if DEBUG
            .sheet(isPresented: $showLoadingPreview) {
                LoadingPreviewSheet()
            }
            #endif
            .sheet(item: backupShareItemBinding) { item in
                ShareSheetView(items: [item.url]) { completed, error in
                    handleShareExportCompletion(for: item, completed: completed, error: error)
                }
            }
            .alert("Clear All Data?", isPresented: $showClearConfirm) {
                Button("Cancel", role: .cancel) {}
                Button("Clear", role: .destructive) { clearDataWithBackup() }
            } message: {
                Text("A backup will be saved automatically before clearing, in \(StorageRecoveryGuidance.backupsLocationDescription). To restore, use \(Self.dataImportButtonTitle).")
            }
            .alert(SampleDataBanner.loadConfirmationTitle, isPresented: $showLoadTestConfirm) {
                Button("Cancel", role: .cancel) {}
                Button(SampleDataBanner.loadConfirmationActionTitle) { loadTestData() }
            } message: {
                Text(SampleDataBanner.loadConfirmationMessage(hasExistingTestFunds: hasExistingTestFunds))
            }
            .alert("Remove Test Data?", isPresented: $showRemoveTestConfirm) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { removeTestData() }
            } message: {
                Text("This will delete all \(statsRefresher.testFundCount) test \(statsRefresher.testFundCount == 1 ? "fund" : "funds") (coinbasetest, robinhoodtest platforms). Your real funds will not be affected.")
            }
            .portfolioImportPresenter(coordinator: importCoordinator, showToast: false)
    }

    // MARK: - Tab Container

    #if os(macOS)
    private var col1: some View {
        Form { generalSections }
            .formStyle(.grouped)
    }

    private var col2: some View {
        Form { dataSections }
            .formStyle(.grouped)
    }

    private var col3: some View {
        Form { aboutSections }
            .formStyle(.grouped)
    }
    #endif

    @ViewBuilder
    private var tabContainer: some View {
        #if os(macOS)
        GeometryReader { geo in
            let w = geo.size.width
            ScrollView {
                Group {
                    if w >= 860 {
                        HStack(alignment: .top, spacing: 16) {
                            col1.frame(maxWidth: .infinity)
                            col2.frame(maxWidth: .infinity)
                            col3.frame(maxWidth: .infinity)
                        }
                    } else if w >= 540 {
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 16) { col1; col3 }.frame(maxWidth: .infinity)
                            col2.frame(maxWidth: .infinity)
                        }
                    } else {
                        VStack(spacing: 16) { col1; col2; col3 }
                    }
                }
                .padding()
            }
        }
        // Guard against the window shrinking below the single-column breakpoint,
        // where the grouped forms clip horizontally.
        .frame(minWidth: 540)
        #else
        VStack(spacing: 0) {
            Picker("Settings Tab", selection: Binding(
                get: { selectedTab },
                set: { newVal in withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { selectedTab = newVal } }
            )) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(uiColor: .systemGroupedBackground))

            List {
                switch selectedTab {
                case .general: generalSections
                case .data: dataSections
                case .about: aboutSections
                }
            }
            .listStyle(.insetGrouped)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: selectedTab)
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: - General Tab

    @ViewBuilder
    private var generalSections: some View {
        Section("Appearance") {
            Picker("Theme", selection: $appearance.mode) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Toggle(isOn: $showInstruments) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Portfolio instruments")
                    Text("Show allocation scales, review intervals and recent values. Your existing charts stay available.")
                        .font(.caption).foregroundStyle(.textSecondary)
                }
            }
        }

        Section {
            switch Self.securityLockControlState(
                isEnabled: auth.isEnabled,
                biometryAvailable: auth.biometryAvailable,
                biometryName: auth.biometryName
            ) {
            case .toggle(let title, let fallbackNote):
                Toggle(title, isOn: Binding(
                    get: { auth.isEnabled },
                    set: { auth.setEnabled($0) }
                ))
                if let fallbackNote {
                    InlineFeedbackView(message: fallbackNote, severity: .info)
                }
            case .unavailable:
                LabeledContent("Biometric Auth", value: "Not Available")
                    .foregroundStyle(.secondary)
            }
            if let error = auth.settingError {
                InlineFeedbackView(message: error, severity: .error)
            }
        } header: {
            Text("Security")
        } footer: {
            #if os(iOS)
            Text("Biometric authentication hides your portfolio from widgets, Siri, Shortcuts, and Spotlight even while the app is unlocked. Local funds and backups remain accessible in Files.")
            #else
            Text("Biometric authentication hides your portfolio from Spotlight and clears delivered notifications even while the app is unlocked. Local funds and backups remain accessible in Finder.")
            #endif
        }

        Section {
            Toggle("DCA Reminders", isOn: Binding(
                get: { notifications.isEnabled },
                set: { enabled in Task { await notifications.setEnabled(enabled) } }
            ))
            if notifications.isEnabled && notifications.isAuthorized {
                let metadata = notifications.scheduleMetadata
                LabeledContent("Scheduled Reminders", value: "\(notifications.scheduledReminderCount)")
                VStack(alignment: .leading, spacing: 4) {
                    Text(metadata.scheduleDescription)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let skippedSummary = metadata.skippedSummary {
                        Text(skippedSummary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if notifications.isPermissionDenied {
                VStack(alignment: .leading, spacing: 6) {
                    InlineFeedbackView(
                        message: DCANotificationManager.permissionDeniedInlineMessage(),
                        severity: .warning
                    )
                    Button {
                        Self.openNotificationSettings()
                    } label: {
                        Label(DCANotificationManager.openSettingsButtonTitle(), systemImage: "gear")
                    }
                    .font(.footnote)
                    .minAccessibleTarget(alignment: .leading)
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Get notified when a fund is due for its next DCA action based on its interval setting.")
        }

        Section("Guides & Onboarding") {
            Toggle("Show welcome on launch", isOn: $showIntroOnLaunch)
            Button("Show Welcome Guide") { showWelcomeFlow = true }
            Button("Read 14-Step Strategy Guide") { showStrategyGuide = true }
        }

        Section {
            Toggle("Advanced entry form", isOn: $advancedEntryMode)
        } header: {
            Text("Entry Mode")
        } footer: {
            Text("Off: guided wizard walks you through equity, recommendation, and action. On: single-screen form with every field exposed.")
        }
    }

    // MARK: - Data Tab

    @ViewBuilder
    private var dataSections: some View {
        Section("Storage") {
            let unreadableIds = store.effectiveUnreadableFundIds
            let unreadableLabels = store.unreadableFundLabels
            let isReloadBusy = ICloudSyncMonitor.shared.isSyncing || store.isReloading
            LabeledContent("Location", value: store.isICloud ? "iCloud Drive" : "Local")
            LabeledContent("Funds", value: "\(statsRefresher.fundCount)")
            LabeledContent("Data Size", value: statsRefresher.dataSize)
            if let error = store.readError {
                VStack(alignment: .leading, spacing: 6) {
                    InlineFeedbackView(message: error, severity: .error)
                    HStack(spacing: 12) {
                        Button("Copy Details") {
                            BannerClipboard.copy(error)
                            presentBanner("Copied error details", severity: .info)
                        }
                        .font(.footnote)
                        .minAccessibleTarget(alignment: .leading)
                        #if os(macOS)
                        Button("Reveal Data Folder") {
                            StorageRecoveryGuidance.revealInFinder([FundStore.shared.fundsDirectory])
                        }
                        .font(.footnote)
                        .minAccessibleTarget(alignment: .leading)
                        #endif
                    }
                }
            } else if store.pendingFundCount > 0 {
                let waiting = max(0, store.pendingFundCount - unreadableIds.count)
                if waiting > 0 {
                    LabeledContent("Waiting for files", value: "\(waiting)")
                }
                if !unreadableIds.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Unreadable funds", value: "\(unreadableIds.count)")
                        Text("Affected funds: \(unreadableLabels.joined(separator: ", "))")
                            .font(.footnote)
                            .foregroundStyle(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 12) {
                            Button("Copy Details") {
                                let details = StorageRecoveryGuidance.unreadableFundsDetails(
                                    fundIds: unreadableIds,
                                    labelForId: { store.readableFundLabel(for: $0) }
                                )
                                BannerClipboard.copy(details)
                                presentBanner("Copied unreadable fund details", severity: .info)
                            }
                            .font(.footnote)
                            .minAccessibleTarget(alignment: .leading)
                            #if os(macOS)
                            Button("Reveal Data Folder") {
                                StorageRecoveryGuidance.revealInFinder([FundStore.shared.fundsDirectory])
                            }
                            .font(.footnote)
                            .minAccessibleTarget(alignment: .leading)
                            #endif
                        }
                    }
                }
            }
            if store.isICloud {
                if let monitoringError = ICloudSyncMonitor.shared.monitoringError {
                    VStack(alignment: .leading, spacing: 6) {
                        InlineFeedbackView(message: monitoringError, severity: .warning)
                        Button("Retry Live Sync") {
                            ICloudSyncMonitor.shared.retryMonitoring()
                        }
                        .font(.footnote)
                        .minAccessibleTarget(alignment: .leading)
                    }
                }
                Button {
                    syncWithICloud()
                } label: {
                    HStack {
                        Label("Sync with iCloud", systemImage: "arrow.triangle.2.circlepath.icloud")
                        if isReloadBusy {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isReloadBusy)
            } else if store.readError != nil || !unreadableIds.isEmpty {
                Button {
                    syncWithICloud()
                } label: {
                    HStack {
                        Label("Reload Data", systemImage: "arrow.clockwise")
                        if isReloadBusy {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isReloadBusy)
            }

            let conflicts = store.allSyncConflicts
            if !conflicts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Sync Conflict Backups", systemImage: "exclamationmark.triangle")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if conflicts.count > 1 {
                            Button("Clear All") {
                                store.clearAllSyncConflicts()
                            }
                            .font(.footnote)
                        }
                    }
                    Text("Saved in \(StorageRecoveryGuidance.backupsLocationDescription).")
                        .font(.footnote)
                        .foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(conflicts) { conflict in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(conflict.displayLabel)
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Text(conflict.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                                    .font(.caption)
                                    .foregroundStyle(.textSecondary)
                            }
                            Text(conflict.backupFolderURL.lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(.textSecondary)
                            HStack(spacing: 12) {
                                #if os(macOS)
                                Button("Reveal in Finder") {
                                    StorageRecoveryGuidance.revealInFinder([conflict.backupFolderURL])
                                }
                                .font(.footnote)
                                .minAccessibleTarget(alignment: .leading)
                                #else
                                Button("Copy Folder Path") {
                                    BannerClipboard.copy(conflict.backupFolderURL.path(percentEncoded: false))
                                    presentBanner("Copied conflict backup path", severity: .info)
                                }
                                .font(.footnote)
                                .minAccessibleTarget(alignment: .leading)
                                #endif
                                Button("Clear") {
                                    store.clearSyncConflict(id: conflict.id)
                                }
                                .font(.footnote)
                                .minAccessibleTarget(alignment: .leading)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }
        }

        Section {
            Button {
                importCoordinator.pickImport(mode: Self.dataImportPickerMode)
            } label: {
                if importCoordinator.isCheckingBackup {
                    dataActionProgressLabel(importCoordinator.checkingProgressTitle)
                } else {
                    dataActionRowLabel(
                        title: Self.dataImportButtonTitle,
                        systemImage: "square.and.arrow.down",
                        activeTitle: "Importing…",
                        isActive: importCoordinator.isImporting || activity.activeOperation == .importBackup
                    )
                }
            }
            .disabled(isDataBusy)
            Button {
                exportBackup()
            } label: {
                dataActionRowLabel(
                    title: "Export Backup (.json)",
                    systemImage: "square.and.arrow.up",
                    activeTitle: "Exporting backup…",
                    isActive: activity.activeOperation == .exportBackup
                )
            }
            .disabled(!Self.canExportBackup(
                totalFundCount: statsRefresher.fundCount,
                testFundCount: statsRefresher.testFundCount,
                isDataBusy: isDataBusy
            ))
        } header: {
            Text("Import / Export")
        } footer: {
            if statsRefresher.fundCount <= statsRefresher.testFundCount {
                Text("At least one real fund is required to export a backup. Test funds are not included in backups.")
            }
        }

        Section("Actions") {
            Button {
                showLoadTestConfirm = true
            } label: {
                dataActionRowLabel(
                    title: "Load Test Data",
                    systemImage: "flask.fill",
                    activeTitle: "Loading test data…",
                    isActive: activity.activeOperation == .loadTestData
                )
            }
            .disabled(isDataBusy)
            if statsRefresher.testFundCount > 0 {
                Button(role: .destructive) {
                    showRemoveTestConfirm = true
                } label: {
                    dataActionRowLabel(
                        title: "Remove Test Data",
                        systemImage: "trash",
                        activeTitle: "Removing test data…",
                        isActive: activity.activeOperation == .removeTestData
                    )
                }
                .disabled(isDataBusy)
            }
            Button(role: .destructive) {
                showClearConfirm = true
            } label: {
                dataActionRowLabel(
                    title: "Clear All Data",
                    systemImage: "xmark.bin.fill",
                    activeTitle: "Clearing data…",
                    isActive: activity.activeOperation == .clearAllData
                )
            }
            .disabled(statsRefresher.fundCount == 0 || isDataBusy)
        }

        Section {
            Toggle("Enable Advanced/Beta Tools", isOn: $advancedToolsEnabled)
        } header: {
            Text("Advanced / Beta")
        } footer: {
            Text("Shows recalculate and interpolate tools in fund detail views. Data is automatically backed up before each operation.")
        }
    }

    // MARK: - About Tab

    @ViewBuilder
    private var aboutSections: some View {
        Section {
            HStack(spacing: 14) {
                SettingsAppIcon()
                VStack(alignment: .leading, spacing: 4) {
                    Text("EscapeMint")
                        .font(.headline)
                    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
                    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
                    Text("Version \(version) (\(build))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 4)
        }

        #if DEBUG
        Section("Developer") {
            Button {
                showLoadingPreview = true
            } label: {
                Label("Preview Launch Loader", systemImage: "play.display")
            }
        }
        #endif

        if let privacyURL = URL(string: "https://github.com/atomantic/EscapeMint/blob/main/docs/PRIVACY.md"),
           let termsURL = URL(string: "https://github.com/atomantic/EscapeMint/blob/main/docs/TERMS.md") {
            Section("Legal") {
                Link("Privacy Policy", destination: privacyURL)
                Link("Terms of Use", destination: termsURL)
            }
        }
    }

    // MARK: - Actions

    static let dataImportPickerMode: PortfolioImportPickerMode = .backupOrFolder
    static let dataImportButtonTitle = "Import Backup or Folder"

    /// Export requires at least one non-test fund so exported backups always pass restore validation.
    nonisolated static func canExportBackup(
        totalFundCount: Int,
        testFundCount: Int,
        isDataBusy: Bool
    ) -> Bool {
        !isDataBusy && max(0, totalFundCount - testFundCount) > 0
    }

    /// Returns `true` when an error represents explicit user cancellation of a file picker.
    nonisolated static func isUserCancellation(_ error: Error) -> Bool {
        FileExportCoordinator.isUserCancellation(error)
    }

    /// Replaces `destinationURL` atomically with the contents of `sourceURL` so an existing
    /// backup file remains intact if reading or writing fails.
    nonisolated static func writeBackupAtomically(from sourceURL: URL, to destinationURL: URL) throws {
        try FileExportCoordinator.writeFileAtomically(from: sourceURL, to: destinationURL)
    }

    private static func openNotificationSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    @ViewBuilder
    private func dataActionProgressLabel(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func dataActionRowLabel(
        title: String,
        systemImage: String,
        activeTitle: String,
        isActive: Bool
    ) -> some View {
        if isActive {
            dataActionProgressLabel(activeTitle)
        } else {
            Label(title, systemImage: systemImage)
        }
    }

    enum SecurityLockControlState: Equatable, Sendable {
        case toggle(title: String, fallbackNote: String?)
        case unavailable
    }

    nonisolated static func securityLockControlState(
        isEnabled: Bool,
        biometryAvailable: Bool,
        biometryName: String
    ) -> SecurityLockControlState {
        if biometryAvailable {
            return .toggle(title: "Require \(biometryName)", fallbackNote: nil)
        }
        if isEnabled {
            #if os(macOS)
            return .toggle(
                title: "Require Device Password",
                fallbackNote: "Biometrics are unavailable. Unlocking falls back to your device password if one is configured."
            )
            #else
            return .toggle(
                title: "Require Passcode",
                fallbackNote: "Biometrics are unavailable. Unlocking falls back to your device passcode if one is configured."
            )
            #endif
        }
        return .unavailable
    }

    nonisolated static func shouldPresentNotificationFailureBanner(
        message: String?,
        isPermissionDenied: Bool
    ) -> Bool {
        guard let message, !message.isEmpty else { return false }
        return !isPermissionDenied
    }

    private func presentBannerOrAnnounce(_ incoming: BannerMessage) {
        if !presentBanner(incoming) {
            postAccessibilityAnnouncement(
                "\(incoming.severity.accessibilityPrefix): \(incoming.message)",
                priority: incoming.severity.announcesImmediately ? .error : .info
            )
        }
    }

    private func presentBannerOrAnnounce(
        _ message: String,
        severity: BannerSeverity,
        persistent: Bool? = nil,
        copyText: String? = nil,
        copyLabel: String = "Copy",
        retryLabel: String = "Retry",
        onRetry: (@MainActor () -> Void)? = nil,
        onDismiss: (@MainActor () -> Void)? = nil
    ) {
        presentBannerOrAnnounce(BannerMessage(
            message: message,
            severity: severity,
            persistent: persistent,
            copyText: copyText,
            copyLabel: copyLabel,
            retryLabel: retryLabel,
            onRetry: onRetry,
            onDismiss: onDismiss
        ))
    }

    @discardableResult
    private func presentBanner(_ incoming: BannerMessage) -> Bool {
        if BannerMessage.shouldReplace(current: activeBanner, with: incoming) {
            activeBanner = incoming
            return true
        }
        return false
    }

    @discardableResult
    private func presentBanner(
        _ message: String,
        severity: BannerSeverity,
        persistent: Bool? = nil,
        copyText: String? = nil,
        copyLabel: String = "Copy",
        retryLabel: String = "Retry",
        onRetry: (@MainActor () -> Void)? = nil,
        onDismiss: (@MainActor () -> Void)? = nil
    ) -> Bool {
        presentBanner(BannerMessage(
            message: message,
            severity: severity,
            persistent: persistent,
            copyText: copyText,
            copyLabel: copyLabel,
            retryLabel: retryLabel,
            onRetry: onRetry,
            onDismiss: onDismiss
        ))
    }

    private func syncWithICloud() {
        Task {
            let keyBefore = statsRefreshKey
            await ICloudSyncMonitor.shared.syncNow()
            if statsRefreshKey == keyBefore {
                await refreshStats()
            }
            let unreadableIds = store.effectiveUnreadableFundIds
            let message = ICloudSyncMonitor.manualSyncStatusMessage(
                readError: store.readError,
                unreadableFundCount: unreadableIds.count,
                pendingFundCount: store.pendingFundCount,
                isICloud: store.isICloud
            )
            if store.readError != nil {
                presentBanner(
                    message,
                    severity: .error,
                    copyText: message,
                    copyLabel: "Copy Details",
                    retryLabel: "Retry",
                    onRetry: { syncWithICloud() }
                )
            } else if !unreadableIds.isEmpty || store.pendingFundCount > 0 {
                let copyText = unreadableIds.isEmpty ? nil : StorageRecoveryGuidance.unreadableFundsDetails(
                    fundIds: unreadableIds,
                    labelForId: { store.readableFundLabel(for: $0) }
                )
                presentBanner(
                    message,
                    severity: .warning,
                    copyText: copyText,
                    copyLabel: "Copy Details",
                    retryLabel: "Retry",
                    onRetry: { syncWithICloud() }
                )
            } else {
                presentBanner(message, severity: .success)
            }
        }
    }

    private func refreshStats() async {
        await statsRefresher.refresh(from: store, isDataTabVisible: shouldRefreshDataStats)
    }

    enum WelcomeDismissOutcome: Equatable, Sendable {
        case createFund
        case importBackup
        case confirmLoadTestData
        case openStrategyGuide
        case ignored
    }

    nonisolated static func welcomeDismissOutcome(
        for action: WelcomeAction,
        isDataBusy: Bool
    ) -> WelcomeDismissOutcome {
        switch action {
        case .createFund:
            return .createFund
        case .importBackup:
            return isDataBusy ? .ignored : .importBackup
        case .exploreSampleData:
            return isDataBusy ? .ignored : .confirmLoadTestData
        case .openStrategyGuide:
            return .openStrategyGuide
        }
    }

    @MainActor
    static func navigateToDashboard(
        showMainWindow: @MainActor () -> Void = defaultShowMainWindow,
        postSelectDashboard: @MainActor () -> Void = { NotificationCenter.default.postSelectDashboard() }
    ) {
        showMainWindow()
        postSelectDashboard()
    }

    @MainActor
    private static func defaultShowMainWindow() {
        #if os(macOS)
        AppDelegate.showOrCreateMainWindow()
        #endif
    }

    private func handleWelcomeDismiss() {
        guard let action = pendingWelcomeAction else { return }
        pendingWelcomeAction = nil
        switch Self.welcomeDismissOutcome(for: action, isDataBusy: isDataBusy) {
        case .createFund:
            showCreateFund = true
        case .importBackup:
            importCoordinator.pickImport(mode: .backupOrFolder)
        case .confirmLoadTestData:
            showLoadTestConfirm = true
        case .openStrategyGuide:
            showStrategyGuide = true
        case .ignored:
            break
        }
    }

    private var isDataBusy: Bool {
        activity.isBusy || activity.isCheckingBackup
    }

    /// Runs one data operation at a time, ignoring requests made while another is in flight.
    /// Busy state is set synchronously so a double tap can't start a second task.
    private func runDataOperation(
        _ kind: DataOperationKind,
        _ operation: @escaping @MainActor () async -> Void
    ) {
        guard !activity.isCheckingBackup, activity.begin(kind) else { return }
        Task {
            defer { activity.end() }
            await operation()
        }
    }

    private var backupShareItemBinding: Binding<BackupShareItem?> {
        Binding(
            get: { exportCoordinator.activeShareItem },
            set: { newValue in
                if newValue == nil {
                    exportCoordinator.dismissActiveSharePresentation()
                }
            }
        )
    }

    private func handleShareExportCompletion(for item: BackupShareItem, completed: Bool, error: Error?) {
        switch exportCoordinator.completeShare(for: item, completed: completed, error: error) {
        case .saved:
            presentBanner("Backup saved", severity: .success)
        case .failed(let errorDescription):
            let message = "Export failed. \(errorDescription)"
            presentBanner(
                message,
                severity: .error,
                copyText: message,
                copyLabel: "Copy Error",
                retryLabel: "Retry",
                onRetry: { exportBackup() }
            )
        case .cancelled, .ignored:
            break
        }
    }

    private func exportBackup() {
        runDataOperation(.exportBackup) {
            do {
                #if os(macOS)
                let outcome = try await exportCoordinator.exportBackup()
                if case .saved = outcome, !isAppLocked {
                    presentBanner("Backup saved", severity: .success)
                }
                #else
                _ = try await exportCoordinator.prepareShareBackup()
                #endif
            } catch {
                guard !isAppLocked, !SettingsView.isUserCancellation(error) else { return }
                let message = "Export failed. \(error.localizedDescription)"
                presentBanner(
                    message,
                    severity: .error,
                    copyText: message,
                    copyLabel: "Copy Error",
                    retryLabel: "Retry",
                    onRetry: { exportBackup() }
                )
            }
        }
    }

    private func loadTestData() {
        runDataOperation(.loadTestData) {
            await executeLoadTestData()
        }
    }

    private func executeLoadTestData() async {
        do {
            let keyBefore = statsRefreshKey
            let count = try await FundDataStore.shared.loadTestData()
            UserDefaults.standard.set(false, forKey: AppStorageKeys.sampleDataBannerDismissed)
            if statsRefreshKey == keyBefore {
                await refreshStats()
            }
            presentBanner("Created \(count) test \(count == 1 ? "fund" : "funds") with simulated DCA history", severity: .success)
            Self.navigateToDashboard()
        } catch {
            presentBanner(
                "Failed to load test data",
                severity: .error,
                copyText: "Failed to load test data: \(error.localizedDescription)",
                copyLabel: "Copy Error",
                retryLabel: "Retry",
                onRetry: { loadTestData() }
            )
        }
    }

    private func removeTestData() {
        runDataOperation(.removeTestData) {
            do {
                let keyBefore = statsRefreshKey
                let count = try await FundDataStore.shared.deleteTestFunds()
                if statsRefreshKey == keyBefore {
                    await refreshStats()
                }
                presentBanner("Removed \(count) test \(count == 1 ? "fund" : "funds")", severity: .success)
            } catch {
                presentBanner(
                    "Failed to remove test data",
                    severity: .error,
                    copyText: "Failed to remove test data: \(error.localizedDescription)",
                    copyLabel: "Copy Error",
                    retryLabel: "Retry",
                    onRetry: { removeTestData() }
                )
            }
        }
    }

    private func clearDataWithBackup() {
        runDataOperation(.clearAllData) {
            do {
                let keyBefore = statsRefreshKey
                let result = try await FundDataStore.shared.clearAllDataWithBackup()
                if statsRefreshKey == keyBefore {
                    await refreshStats()
                }
                if let backupURL = result.backupURL {
                    #if os(macOS)
                    StorageRecoveryGuidance.revealInFinder([backupURL])
                    #endif
                    presentBanner(
                        "Backed up \(result.count) \(result.count == 1 ? "fund" : "funds") to \(backupURL.lastPathComponent) in \(StorageRecoveryGuidance.backupsLocationDescription), then cleared",
                        severity: .info,
                        persistent: true,
                        copyText: backupURL.path(percentEncoded: false),
                        copyLabel: "Copy Path"
                    )
                } else {
                    presentBanner("All data cleared", severity: .success)
                }
            } catch {
                let message = "Couldn’t finish clearing data. \(error.localizedDescription)"
                presentBanner(
                    message,
                    severity: .error,
                    copyText: message,
                    copyLabel: "Copy Error"
                )
            }
        }
    }
}

#if DEBUG
private struct LoadingPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            EscapeMintLoadingView(
                message: FundDataStore.LoadingPhase.loadingEntries.message,
                progress: 0.62,
                detail: "Previewing launch animation",
                loadedCount: 0,
                totalCount: 0
            )

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.textSecondary, Color.bgCard)
                    .padding(12)
            }
            .buttonStyle(.accessiblePlain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close preview")
            .help("Close preview")
            .padding()
        }
        #if os(macOS)
        .frame(minWidth: 760, minHeight: 560)
        #else
        .ignoresSafeArea()
        #endif
    }
}
#endif

private struct SettingsAppIcon: View {
    var body: some View {
        platformImage
            .resizable()
            .scaledToFit()
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
    }

    private var platformImage: Image {
        #if os(macOS)
        return Image(nsImage: NSApplication.shared.applicationIconImage)
        #else
        if let image = UIImage(named: appIconName) {
            return Image(uiImage: image)
        } else {
            return Image(systemName: "app.fill")
        }
        #endif
    }

    #if os(iOS)
    private var appIconName: String {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primary?["CFBundleIconFiles"] as? [String]
        return files?.last ?? "AppIcon"
    }
    #endif
}

typealias BackupShareItem = ExportShareItem

/// Lock-aware coordinator for macOS save-panel and iOS share-sheet backup exports.
/// Delegates state, lock gating, generation invalidation, save-panel presentation,
/// identity-scoped share completion, and deterministic temporary file cleanup to
/// `FileExportCoordinator`.
@MainActor
@Observable
final class BackupExportCoordinator {
    struct Operations: Sendable {
        var exportToBackupJSON: @Sendable () async throws -> URL
        var writeBackupAtomically: @Sendable (URL, URL) async throws -> Void
        var removeTemporaryFile: @Sendable (URL) -> Void

        static func makeLive(
            exportToBackupJSON: @escaping @Sendable () async throws -> URL = {
                try await FundDataStore.shared.exportToBackupJSON()
            },
            writeFile: @escaping @Sendable (URL, URL) throws -> Void = { sourceURL, destinationURL in
                try SettingsView.writeBackupAtomically(from: sourceURL, to: destinationURL)
            },
            removeFile: @escaping @Sendable (URL) -> Void = { url in
                try? FileManager.default.removeItem(at: url)
            }
        ) -> Operations {
            Operations(
                exportToBackupJSON: exportToBackupJSON,
                writeBackupAtomically: { sourceURL, destinationURL in
                    try Task.checkCancellation()
                    let writeTask = Task.detached(priority: .userInitiated) {
                        try Task.checkCancellation()
                        try writeFile(sourceURL, destinationURL)
                    }
                    try await withTaskCancellationHandler {
                        try await writeTask.value
                    } onCancel: {
                        writeTask.cancel()
                    }
                },
                removeTemporaryFile: { url in
                    Task.detached(priority: .utility) {
                        removeFile(url)
                    }
                }
            )
        }

        static let live = makeLive()
    }

    typealias ExportOutcome = FileExportOutcome
    typealias ShareCompletionOutcome = FileExportCoordinator.ShareCompletionOutcome
    typealias SavePanelPresenter = FileExportCoordinator.SavePanelPresenter

    var isPresentationSuppressed: Bool { coordinator.isPresentationSuppressed }
    var exportGeneration: Int { coordinator.exportGeneration }
    var activeShareItem: BackupShareItem? { coordinator.activeShareItem }

    private let operations: Operations
    private let coordinator: FileExportCoordinator

    init(
        operations: Operations = .live,
        isUnlocked: @escaping @MainActor () -> Bool = { !AuthManager.shared.isEnabled || AuthManager.shared.isUnlocked },
        presentSavePanel: SavePanelPresenter? = nil
    ) {
        self.operations = operations
        self.coordinator = FileExportCoordinator(
            savePanelTitle: "Save Backup",
            allowedContentTypes: [.json],
            writeFileAtomically: operations.writeBackupAtomically,
            removeTemporaryFile: operations.removeTemporaryFile,
            isUnlocked: isUnlocked,
            presentSavePanel: presentSavePanel
        )
    }

    func setPresentationSuppressed(_ suppressed: Bool) {
        coordinator.setPresentationSuppressed(suppressed)
    }

    func invalidateActiveExport() {
        coordinator.invalidateActiveExport()
    }

    func dismissActiveSharePresentation() {
        coordinator.dismissActiveSharePresentation()
    }

    func shouldAcceptExport(generation: Int) -> Bool {
        coordinator.shouldAcceptExport(generation: generation)
    }

    @discardableResult
    func prepareShareBackup() async throws -> BackupShareItem? {
        try await coordinator.prepareShare { [operations] in
            try await operations.exportToBackupJSON()
        }
    }

    func completeShare(
        for item: BackupShareItem,
        completed: Bool,
        error: Error?
    ) -> ShareCompletionOutcome {
        coordinator.completeShare(for: item, completed: completed, error: error)
    }

    func exportBackup() async throws -> ExportOutcome {
        try await coordinator.exportFile { [operations] in
            try await operations.exportToBackupJSON()
        }
    }
}

#if os(iOS)
struct ShareSheetView: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (@MainActor @Sendable (Bool, Error?) -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        let onComplete = onComplete
        controller.completionWithItemsHandler = { _, completed, _, error in
            Task { @MainActor in
                onComplete?(completed, error)
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#else
struct ShareSheetView: View {
    let items: [Any]
    var onComplete: (@MainActor @Sendable (Bool, Error?) -> Void)? = nil

    var body: some View {
        Text("Use the save dialog to export.")
            .padding()
    }
}
#endif

#if DEBUG
#Preview("Settings") {
    PreviewData.seedStore()
    return NavigationStack { SettingsView() }
}

#Preview("Settings — Dark") {
    PreviewData.seedStore()
    return NavigationStack { SettingsView() }
        .preferredColorScheme(.dark)
}
#endif

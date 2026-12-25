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

private enum BackupImportMode {
    case merge
    case replace
}

struct SettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appearance = AppearanceManager.shared
    private var store: FundDataStore { .shared }
    @State private var fundCount = 0
    @State private var dataSize = "..."
    @State private var showImportJSON = false
    @State private var pendingBackupImportURL: URL?
    @State private var pendingBackupFundCount: Int?
    @State private var pendingBackupCountFailed = false
    @State private var activeBanner: BannerMessage?
    @State private var showClearConfirm = false
    @State private var showLoadTestConfirm = false
    @State private var showRemoveTestConfirm = false
    @State private var testFundCount = 0
    @AppStorage(AppStorageKeys.showIntroOnLaunch) var showIntroOnLaunch = false
    @AppStorage(AppStorageKeys.advancedTools) var advancedToolsEnabled = false
    @AppStorage(AppStorageKeys.advancedEntryMode) var advancedEntryMode = false
    @State private var showIntroGuide = false
    @State private var backupShareItem: BackupShareItem?
    @State private var auth = AuthManager.shared
    @State private var notifications = DCANotificationManager.shared
    #if DEBUG
    @State private var showLoadingPreview = false
    #endif
    #if os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: SettingsTab = .general
    #endif

    var body: some View {
        tabContainer
            .task { await notifications.checkAuthorization() }
            .task(id: store.revision) { await refreshStats() }
            .onChange(of: store.isICloud) { Task { await refreshStats() } }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await notifications.checkAuthorization() }
                }
            }
            .onChange(of: auth.settingError) { _, newError in
                if let newError, !newError.isEmpty {
                    postAccessibilityAnnouncement(newError, priority: .error)
                }
            }
            .onChange(of: notifications.permissionDeniedMessage, initial: true) { _, message in
                guard let message else { return }
                presentBanner(
                    message,
                    severity: .warning,
                    onDismiss: { notifications.permissionDeniedMessage = nil }
                )
            }
            .banner($activeBanner)
            .sheet(isPresented: $showIntroGuide) {
                IntroGuideView(isPresented: $showIntroGuide)
            }
            #if DEBUG
            .sheet(isPresented: $showLoadingPreview) {
                LoadingPreviewSheet()
            }
            #endif
            .sheet(item: $backupShareItem) { item in
                ShareSheetView(items: [item.url])
            }
            .alert("Clear All Data?", isPresented: $showClearConfirm) {
                Button("Cancel", role: .cancel) {}
                Button("Clear", role: .destructive) { clearDataWithBackup() }
            } message: {
                Text("A backup will be saved automatically before clearing, in \(Self.backupsLocationDescription). To restore, use Import from Backup (.json).")
            }
            .alert("Load Test Data", isPresented: $showLoadTestConfirm) {
                Button("Cancel", role: .cancel) {}
                Button("Load Test Data") { loadTestData() }
            } message: {
                Text("This will create 5 demo funds simulating DCA investing over 5 years:\n\n\u{2022} coinbasetest-btc (Bitcoin)\n\u{2022} robinhoodtest-tqqq (3x Nasdaq ETF)\n\u{2022} robinhoodtest-spxl (3x S&P 500 ETF)\n\u{2022} Plus cash funds for each platform\(testFundCount > 0 ? "\n\nExisting test funds will be replaced." : "")")
            }
            .alert("Remove Test Data?", isPresented: $showRemoveTestConfirm) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { removeTestData() }
            } message: {
                Text("This will delete all \(testFundCount) test \(testFundCount == 1 ? "fund" : "funds") (coinbasetest, robinhoodtest platforms). Your real funds will not be affected.")
            }
            .alert(
                "Restore Backup",
                isPresented: Binding(
                    get: { pendingBackupImportURL != nil && (pendingBackupFundCount != nil || pendingBackupCountFailed) },
                    set: { if !$0 { pendingBackupImportURL = nil } }
                )
            ) {
                Button("Cancel", role: .cancel) {
                    pendingBackupImportURL = nil
                }
                if (pendingBackupFundCount ?? 0) > 0 {
                    Button("Merge") {
                        confirmBackupImport(mode: .merge)
                    }
                    Button("Replace All", role: .destructive) {
                        confirmBackupImport(mode: .replace)
                    }
                }
            } message: {
                Text(restoreBackupMessage)
            }
            .fileImporter(isPresented: $showImportJSON, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    prepareBackupImport(from: url)
                case .failure(let error):
                    if !Self.isUserCancellation(error) {
                        let message = "Couldn’t open backup file: \(error.localizedDescription)"
                        presentBanner(message, severity: .error, copyText: message, copyLabel: "Copy Error")
                    }
                }
            }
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
        }

        Section {
            if auth.biometryAvailable {
                Toggle("Require \(auth.biometryName)", isOn: Binding(
                    get: { auth.isEnabled },
                    set: { auth.setEnabled($0) }
                ))
            } else {
                LabeledContent("Biometric Auth", value: "Not Available")
                    .foregroundStyle(.secondary)
            }
            if let error = auth.settingError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Security")
        } footer: {
            #if os(iOS)
            Text("Biometric authentication hides your portfolio from widgets, Siri, Shortcuts, and Spotlight even while the app is unlocked. Local funds and backups remain accessible in Files.")
            #endif
        }

        Section {
            Toggle("DCA Reminders", isOn: Binding(
                get: { notifications.isEnabled },
                set: { enabled in Task { await notifications.setEnabled(enabled) } }
            ))
            if notifications.isEnabled && notifications.isAuthorized {
                LabeledContent("Scheduled Reminders", value: "\(notifications.scheduledReminderCount)")
            }
            if notifications.isPermissionDenied {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Notifications are turned off in System Settings. Enable them to receive DCA reminders.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        Self.openNotificationSettings()
                    } label: {
                        Label("Open System Settings", systemImage: "gear")
                    }
                    .font(.footnote)
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Get notified when a fund is due for its next DCA action based on its interval setting.")
        }

        Section("Intro Guide") {
            Toggle("Show intro on launch", isOn: $showIntroOnLaunch)
            Button("Show Intro Guide") { showIntroGuide = true }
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
            LabeledContent("Location", value: store.isICloud ? "iCloud Drive" : "Local")
            LabeledContent("Funds", value: "\(fundCount)")
            LabeledContent("Data Size", value: dataSize)
            if let error = store.readError {
                Text(error).foregroundStyle(.secondary)
            } else if store.pendingFundCount > 0 {
                let unreadable = store.unreadableFundIds.count
                if store.pendingFundCount > unreadable {
                    LabeledContent("Waiting for files", value: "\(store.pendingFundCount - unreadable)")
                }
                if unreadable > 0 {
                    LabeledContent("Unreadable funds", value: "\(unreadable)")
                }
            }
            if store.isICloud {
                if let monitoringError = ICloudSyncMonitor.shared.monitoringError {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(monitoringError, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        Button("Retry Live Sync") {
                            ICloudSyncMonitor.shared.retryMonitoring()
                        }
                        .font(.footnote)
                    }
                }
                Button {
                    syncWithICloud()
                } label: {
                    HStack {
                        Label("Sync with iCloud", systemImage: "arrow.triangle.2.circlepath.icloud")
                        if ICloudSyncMonitor.shared.isSyncing {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(ICloudSyncMonitor.shared.isSyncing)
            }
        }

        Section("Import / Export") {
            Button {
                pickAndImportJSON()
            } label: {
                if pendingBackupImportURL != nil && pendingBackupFundCount == nil && !pendingBackupCountFailed {
                    ProgressView("Checking backup…")
                } else {
                    Label("Import from Backup (.json)", systemImage: "square.and.arrow.down")
                }
            }
            Button {
                exportBackup()
            } label: {
                Label("Export Backup (.json)", systemImage: "square.and.arrow.up")
            }
        }

        Section("Actions") {
            Button {
                showLoadTestConfirm = true
            } label: {
                Label("Load Test Data", systemImage: "flask.fill")
            }
            if testFundCount > 0 {
                Button(role: .destructive) {
                    showRemoveTestConfirm = true
                } label: {
                    Label("Remove Test Data", systemImage: "trash")
                }
            }
            Button(role: .destructive) {
                showClearConfirm = true
            } label: {
                Label("Clear All Data", systemImage: "xmark.bin.fill")
            }
            .disabled(fundCount == 0)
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

    /// Returns `true` when an error represents explicit user cancellation of a file picker.
    nonisolated static func isUserCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    /// Replaces `destinationURL` atomically with the contents of `sourceURL` so an existing
    /// backup file remains intact if reading or writing fails.
    nonisolated static func writeBackupAtomically(from sourceURL: URL, to destinationURL: URL) throws {
        let data = try Data(contentsOf: sourceURL)
        try data.write(to: destinationURL, options: .atomic)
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

    private func presentBanner(
        _ message: String,
        severity: BannerSeverity,
        persistent: Bool? = nil,
        copyText: String? = nil,
        copyLabel: String = "Copy",
        retryLabel: String = "Retry",
        onRetry: (@MainActor () -> Void)? = nil,
        onDismiss: (@MainActor () -> Void)? = nil
    ) {
        let incoming = BannerMessage(
            message: message,
            severity: severity,
            persistent: persistent,
            copyText: copyText,
            copyLabel: copyLabel,
            retryLabel: retryLabel,
            onRetry: onRetry,
            onDismiss: onDismiss
        )
        if BannerMessage.shouldReplace(current: activeBanner, with: incoming) {
            activeBanner = incoming
        }
    }

    private func syncWithICloud() {
        Task {
            await ICloudSyncMonitor.shared.syncNow()
            await refreshStats()
            let message = ICloudSyncMonitor.manualSyncStatusMessage(
                readError: store.readError,
                unreadableFundCount: store.unreadableFundIds.count,
                pendingFundCount: store.pendingFundCount,
                isICloud: store.isICloud
            )
            if store.readError != nil {
                presentBanner(
                    message,
                    severity: .error,
                    copyText: message,
                    copyLabel: "Copy Error",
                    retryLabel: "Retry",
                    onRetry: { syncWithICloud() }
                )
            } else if !store.unreadableFundIds.isEmpty || store.pendingFundCount > 0 {
                presentBanner(
                    message,
                    severity: .warning,
                    copyText: store.unreadableFundIds.isEmpty ? nil : message,
                    retryLabel: "Retry",
                    onRetry: { syncWithICloud() }
                )
            } else {
                presentBanner(message, severity: .success)
            }
        }
    }

    private func refreshStats() async {
        let stats = await FundDataStore.shared.dataStats()
        fundCount = stats.fundCount
        dataSize = stats.formattedSize
        testFundCount = await FundDataStore.shared.testFundCount()
    }

    private func pickAndImportJSON() {
        #if os(macOS)
        showOpenPanel(
            title: "Select backup JSON file",
            message: "Choose an EscapeMint backup file (escapemint-backup-*.json)",
            canChooseFiles: true,
            canChooseDirectories: false,
            allowedContentTypes: [.json]
        ) { url in
            self.prepareBackupImport(from: url)
        }
        #else
        showImportJSON = true
        #endif
    }

    private var restoreBackupMessage: String {
        if pendingBackupCountFailed {
            return "This file can't be read as an EscapeMint backup, so it can't be restored."
        }
        guard let backupCount = pendingBackupFundCount, backupCount > 0 else {
            return "This backup has no funds that can be restored."
        }
        return "This backup has \(backupCount) \(backupCount == 1 ? "fund" : "funds"). You have \(fundCount) now.\n\nMerge adds the backup into your current funds and overwrites matching fund IDs. Replace All validates and stages the backup before replacing current data."
    }

    private func prepareBackupImport(from url: URL) {
        pendingBackupFundCount = nil
        pendingBackupCountFailed = false
        pendingBackupImportURL = url
        Task {
            let gotAccess = url.startAccessingSecurityScopedResource()
            defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }
            let result: Int?
            do {
                result = try await FundDataStore.shared.backupJSONFundCount(url)
            } catch {
                result = nil
            }
            // Ignore the result if the user already dismissed or picked another file.
            guard pendingBackupImportURL == url else { return }
            pendingBackupFundCount = result
            pendingBackupCountFailed = result == nil
        }
    }

    private func confirmBackupImport(mode: BackupImportMode) {
        guard let url = pendingBackupImportURL, (pendingBackupFundCount ?? 0) > 0 else { return }
        pendingBackupImportURL = nil
        importBackupJSON(from: url, mode: mode)
    }

    private func importBackupJSON(from url: URL, mode: BackupImportMode) {
        Task {
            let gotAccess = url.startAccessingSecurityScopedResource()
            defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let count = try await FundDataStore.shared.importFromBackupJSON(url, replacingExisting: mode == .replace)
                let action = mode == .replace ? "Replaced data with" : "Merged"
                presentBanner("\(action) \(count) fund(s) from backup", severity: .success)
            } catch {
                let message = "Import failed: \(error.localizedDescription)"
                presentBanner(
                    message,
                    severity: .error,
                    copyText: message,
                    copyLabel: "Copy Error",
                    retryLabel: "Retry",
                    onRetry: { importBackupJSON(from: url, mode: mode) }
                )
            }
            await refreshStats()
        }
    }

    private func exportBackup() {
        Task {
            do {
                let url = try await FundDataStore.shared.exportToBackupJSON()
                #if os(macOS)
                let panel = NSSavePanel()
                panel.title = "Save Backup"
                panel.nameFieldStringValue = url.lastPathComponent
                panel.allowedContentTypes = [.json]
                let response: NSApplication.ModalResponse
                if let window = NSApp.keyWindow {
                    response = await panel.beginSheetModal(for: window)
                } else {
                    response = panel.runModal()
                }
                if response == .OK, let dest = panel.url {
                    try Self.writeBackupAtomically(from: url, to: dest)
                    presentBanner("Backup saved", severity: .success)
                }
                #else
                backupShareItem = BackupShareItem(url: url)
                #endif
            } catch {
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
        Task {
            do {
                let count = try await FundDataStore.shared.loadTestData()
                await refreshStats()
                presentBanner("Created \(count) test funds with simulated DCA history", severity: .success)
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
    }

    private func removeTestData() {
        Task {
            do {
                let count = try await FundDataStore.shared.deleteTestFunds()
                await refreshStats()
                presentBanner("Deleted \(count) test fund(s)", severity: .success)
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

    private static var backupsLocationDescription: String {
        #if os(macOS)
        "the app's Documents/Backups folder (shown in Finder)"
        #else
        "Files › On My \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") › EscapeMint › Backups"
        #endif
    }

    private func clearDataWithBackup() {
        Task {
            do {
                let result = try await FundDataStore.shared.clearAllDataWithBackup()
                await refreshStats()
                if let backupURL = result.backupURL {
                    #if os(macOS)
                    NSWorkspace.shared.activateFileViewerSelecting([backupURL])
                    #endif
                    presentBanner(
                        "Backed up \(result.count) fund(s) to \(backupURL.lastPathComponent) in \(Self.backupsLocationDescription), then cleared",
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
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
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
            .aspectRatio(contentMode: .fit)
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

struct BackupShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

#if os(iOS)
struct ShareSheetView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#else
struct ShareSheetView: View {
    let items: [Any]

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

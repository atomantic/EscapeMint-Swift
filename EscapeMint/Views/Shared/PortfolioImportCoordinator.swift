import SwiftUI
import UniformTypeIdentifiers
import os
#if os(macOS)
import AppKit
#endif

private let importLogger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "PortfolioImport")

enum BackupImportMode: Equatable, Sendable {
    case merge
    case replace
}

enum PortfolioImportPickerMode: Equatable, Sendable {
    case backupJSONOnly
    case backupOrFolder

    var allowedContentTypes: [UTType] {
        switch self {
        case .backupJSONOnly: return [.json]
        case .backupOrFolder: return [.json, .folder]
        }
    }
}

enum DataOperationKind: Equatable, Sendable {
    case importBackup
    case exportBackup
    case loadTestData
    case removeTestData
    case clearAllData
    case other
}

/// Admits one portfolio data operation at a time. Shared app-wide so other screens, and a
/// recreated view (tab switch, or the macOS Settings window), see work already running.
@MainActor
@Observable
final class DataActivityTracker {
    static let shared = DataActivityTracker()

    private(set) var activeOperation: DataOperationKind?
    var isBusy: Bool { activeOperation != nil }
    /// Backup validations still reading. They don't hold the slot, since the user can cancel
    /// and pick again, but destructive actions wait for them.
    private var backupCheckCount = 0

    var isCheckingBackup: Bool { backupCheckCount > 0 }

    func beginBackupCheck() { backupCheckCount += 1 }
    func endBackupCheck() { backupCheckCount -= 1 }

    /// Claims the operation slot. Returns `false` if another operation holds it.
    func begin(_ operation: DataOperationKind = .other) -> Bool {
        guard activeOperation == nil else { return false }
        activeOperation = operation
        return true
    }

    func end() { activeOperation = nil }
}

/// Reusable coordinator for JSON backup validation, Merge vs. Replace confirmation,
/// and folder-based fund imports across Welcome, Dashboard, Platforms, and Settings.
@MainActor
@Observable
final class PortfolioImportCoordinator {
    struct Operations: Sendable {
        var prepareBackupImport: @Sendable (URL) async throws -> PreparedBackupImport
        var importPreparedBackup: @Sendable (PreparedBackupImport, Bool) async throws -> Int
        var importFromBackupJSON: @Sendable (URL, Bool) async throws -> Int
        var importFromDirectory: @Sendable (URL) async throws -> Int
        var currentFundCount: @Sendable () async -> Int

        init(
            prepareBackupImport: @escaping @Sendable (URL) async throws -> PreparedBackupImport,
            importPreparedBackup: @escaping @Sendable (PreparedBackupImport, Bool) async throws -> Int,
            importFromBackupJSON: (@Sendable (URL, Bool) async throws -> Int)? = nil,
            importFromDirectory: @escaping @Sendable (URL) async throws -> Int,
            currentFundCount: @escaping @Sendable () async -> Int
        ) {
            self.prepareBackupImport = prepareBackupImport
            self.importPreparedBackup = importPreparedBackup
            self.importFromBackupJSON = importFromBackupJSON ?? { url, replacingExisting in
                let prepared = try await prepareBackupImport(url)
                return try await importPreparedBackup(prepared, replacingExisting)
            }
            self.importFromDirectory = importFromDirectory
            self.currentFundCount = currentFundCount
        }

        /// Compatibility initializer for tests injecting count/URL backup closures.
        init(
            backupJSONFundCount: @escaping @Sendable (URL) async throws -> Int,
            importFromBackupJSON: @escaping @Sendable (URL, Bool) async throws -> Int,
            importFromDirectory: @escaping @Sendable (URL) async throws -> Int,
            currentFundCount: @escaping @Sendable () async -> Int
        ) {
            self.prepareBackupImport = { url in
                let count = try await backupJSONFundCount(url)
                let funds = (0..<count).map { index in
                    StagedBackupFund(id: "fund-\(index)", configData: Data(), tsvData: Data())
                }
                return PreparedBackupImport(sourceURL: url, funds: funds)
            }
            self.importPreparedBackup = { prepared, replacingExisting in
                try await importFromBackupJSON(prepared.sourceURL, replacingExisting)
            }
            self.importFromBackupJSON = importFromBackupJSON
            self.importFromDirectory = importFromDirectory
            self.currentFundCount = currentFundCount
        }

        static let live = Operations(
            prepareBackupImport: { url in
                try await FundDataStore.shared.prepareBackupImport(url)
            },
            importPreparedBackup: { prepared, replacingExisting in
                try await FundDataStore.shared.importPreparedBackup(prepared, replacingExisting: replacingExisting)
            },
            importFromBackupJSON: { url, replacingExisting in
                try await FundDataStore.shared.importFromBackupJSON(url, replacingExisting: replacingExisting)
            },
            importFromDirectory: { url in
                try await FundDataStore.shared.importFromDirectory(url)
            },
            currentFundCount: {
                await FundDataStore.shared.dataStats().fundCount
            }
        )
    }

    var isPresentingFileImporter = false
    var pickerMode: PortfolioImportPickerMode = .backupOrFolder
    var pendingBackupImportURL: URL?
    private(set) var pendingPreparedBackup: PreparedBackupImport?
    var pendingBackupFundCount: Int?
    var pendingBackupCountFailed = false
    var existingFundCount = 0
    var bannerMessage: BannerMessage?
    /// True from the moment an import is accepted until its completion handler returns.
    private(set) var isImporting = false
    /// True while a lock screen or parent suppression gate blocks modal/alert presentation.
    /// Results from already-running imports stay stored and surface once unsuppressed.
    private(set) var isPresentationSuppressed = false
    private var pickerGeneration = 0
    private var activeFileImporterGeneration: Int?
    private var validationToken: UUID?
    #if os(macOS)
    private weak var activeOpenPanel: NSOpenPanel?
    #endif

    var onImportCompleted: (@MainActor () async -> Void)?

    typealias PickerPresenter = @MainActor (PortfolioImportPickerMode) -> Void

    private let operations: Operations
    private let activity: DataActivityTracker
    private let pickerPresenterOverride: PickerPresenter?

    init(
        operations: Operations = .live,
        activity: DataActivityTracker = .shared,
        presentPicker: PickerPresenter? = nil
    ) {
        self.operations = operations
        self.activity = activity
        self.pickerPresenterOverride = presentPicker
    }

    var allowedContentTypes: [UTType] {
        pickerMode.allowedContentTypes
    }

    /// True while any screen is running a data operation.
    var isDataBusy: Bool { activity.isBusy }

    var isCheckingBackup: Bool {
        pendingBackupImportURL != nil && pendingBackupFundCount == nil && !pendingBackupCountFailed
    }

    var isShowingRestoreAlert: Bool {
        !isPresentationSuppressed
            && pendingBackupImportURL != nil
            && (pendingBackupFundCount != nil || pendingBackupCountFailed)
    }

    var isShowingBanner: Bool {
        !isPresentationSuppressed && bannerMessage != nil
    }

    func setPresentationSuppressed(_ suppressed: Bool) {
        isPresentationSuppressed = suppressed
        if suppressed {
            invalidateActivePickers()
        }
    }

    /// Cancels open pickers and preflight backup validation without discarding results
    /// from an import that is already running (those surface once unlocked).
    func invalidateActivePickers() {
        pickerGeneration &+= 1
        activeFileImporterGeneration = nil
        isPresentingFileImporter = false
        cancelPendingBackupImport()
        #if os(macOS)
        if let panel = activeOpenPanel {
            activeOpenPanel = nil
            panel.cancel(nil)
        }
        #endif
    }

    func shouldAcceptPickerResult(generation: Int) -> Bool {
        !isPresentationSuppressed && pickerGeneration == generation
    }

    /// Processes an iOS `.fileImporter` callback only if its presentation generation is still current.
    func handleFileImporterResult(_ result: Result<URL, Error>) {
        let expected = activeFileImporterGeneration
        activeFileImporterGeneration = nil
        guard let expected, shouldAcceptPickerResult(generation: expected) else { return }
        switch result {
        case .success(let url):
            handlePickedURL(url)
        case .failure(let error):
            guard !SettingsView.isUserCancellation(error) else { return }
            importLogger.error("File importer failed: \(error.localizedDescription)")
            presentImportErrorBanner("Couldn’t open the selected file: \(error.localizedDescription)")
        }
    }

    /// Prepares an iOS file importer presentation with a fresh generation token.
    /// Exposed internally so tests can exercise stale-callback invalidation across lock/unlock.
    func beginFileImporterPresentation() {
        guard !isPresentationSuppressed else { return }
        pickerGeneration &+= 1
        activeFileImporterGeneration = pickerGeneration
        isPresentingFileImporter = true
    }

    var canConfirmRestore: Bool {
        (pendingBackupFundCount ?? 0) > 0
    }

    var restoreBackupMessage: String {
        if pendingBackupCountFailed {
            return "This file can't be read as an EscapeMint backup, so it can't be restored."
        }
        guard let backupCount = pendingBackupFundCount, backupCount > 0 else {
            return "This backup has no funds that can be restored."
        }
        return "This backup has \(backupCount) \(backupCount == 1 ? "fund" : "funds"). You have \(existingFundCount) now.\n\nMerge adds these funds to your current portfolio and updates any matching funds. Replace All swaps your current portfolio with this backup."
    }

    func pickImport(mode: PortfolioImportPickerMode = .backupOrFolder) {
        guard !isPresentationSuppressed, !isDataBusy else { return }
        pickerMode = mode
        if let presentPicker = pickerPresenterOverride {
            presentPicker(mode)
            return
        }
        #if os(macOS)
        pickerGeneration &+= 1
        let generation = pickerGeneration
        let onCreate: (NSOpenPanel) -> Void = { [weak self] panel in
            self?.activeOpenPanel = panel
        }
        let onDismiss: () -> Void = { [weak self] in
            self?.activeOpenPanel = nil
        }
        switch mode {
        case .backupJSONOnly:
            showOpenPanel(
                title: "Select backup JSON file",
                message: "Choose an EscapeMint backup file (escapemint-backup-*.json)",
                canChooseFiles: true,
                canChooseDirectories: false,
                allowedContentTypes: [.json],
                onCreate: onCreate,
                onDismiss: onDismiss
            ) { [weak self] url in
                guard let self, self.shouldAcceptPickerResult(generation: generation) else { return }
                self.prepareBackupImport(from: url)
            }
        case .backupOrFolder:
            showOpenPanel(
                title: "Import Backup or Funds Folder",
                message: "Choose an EscapeMint backup (.json) file or a folder containing .tsv and .json fund files",
                canChooseFiles: true,
                canChooseDirectories: true,
                allowedContentTypes: [.json],
                canCreateDirectories: false,
                treatsFilePackagesAsDirectories: true,
                onCreate: onCreate,
                onDismiss: onDismiss
            ) { [weak self] url in
                guard let self, self.shouldAcceptPickerResult(generation: generation) else { return }
                self.handlePickedURL(url)
            }
        }
        #else
        beginFileImporterPresentation()
        #endif
    }

    func handlePickedURL(_ url: URL) {
        guard !isPresentationSuppressed else { return }
        let isDirectory: Bool = {
            let gotAccess = url.startAccessingSecurityScopedResource()
            defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }
            return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? url.hasDirectoryPath
        }()

        if isDirectory && pickerMode == .backupOrFolder {
            importDirectory(from: url)
        } else {
            prepareBackupImport(from: url)
        }
    }

    func cancelPendingBackupImport() {
        validationToken = nil
        pendingBackupImportURL = nil
        pendingPreparedBackup = nil
        pendingBackupFundCount = nil
        pendingBackupCountFailed = false
    }

    func prepareBackupImport(from url: URL) {
        guard !isPresentationSuppressed, !isImporting else { return }
        let token = beginBackupValidation(for: url)
        activity.beginBackupCheck()
        Task {
            defer { activity.endBackupCheck() }
            await validateBackupImport(from: url, token: token)
        }
    }

    /// Starts a backup preflight validation request and returns its token for cancellation/staleness checks.
    func beginBackupValidation(for url: URL) -> UUID {
        let token = UUID()
        validationToken = token
        pendingPreparedBackup = nil
        pendingBackupFundCount = nil
        pendingBackupCountFailed = false
        pendingBackupImportURL = url
        return token
    }

    /// Runs backup JSON preflight validation and updates alert state.
    /// Exposed internally for direct async testing.
    func validateBackupImport(from url: URL, token: UUID? = nil) async {
        let gotAccess = url.startAccessingSecurityScopedResource()
        defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }

        let currentCount = await operations.currentFundCount()
        let prepared: PreparedBackupImport?
        let validationError: Error?
        do {
            prepared = try await operations.prepareBackupImport(url)
            validationError = nil
        } catch {
            prepared = nil
            validationError = error
        }

        // Ignore the result if the user already dismissed, locked, or picked another file (even at the same URL).
        if let token {
            guard validationToken == token else { return }
        }
        guard pendingBackupImportURL == url else { return }

        if let validationError {
            importLogger.error("Backup validation failed: \(validationError.localizedDescription)")
            cancelPendingBackupImport()
            presentImportErrorBanner("Couldn’t read backup file: \(validationError.localizedDescription)")
            return
        }

        existingFundCount = currentCount
        pendingPreparedBackup = prepared.flatMap { $0.fundCount > 0 ? $0 : nil }
        pendingBackupFundCount = prepared?.fundCount
        pendingBackupCountFailed = false
    }

    /// Claims the shared operation slot for an import. A repeat request from this coordinator
    /// is ignored silently; one blocked by another operation says so.
    private func beginImport() -> Bool {
        guard !isImporting else { return false }
        guard activity.begin(.importBackup) else {
            let message = "Couldn’t import while another data operation is running. Try again when it finishes."
            bannerMessage = BannerMessage(
                message: message,
                severity: .error,
                copyText: message,
                copyLabel: "Copy Error"
            )
            return false
        }
        isImporting = true
        return true
    }

    private func endImport() {
        isImporting = false
        activity.end()
    }

    func confirmBackupImport(mode: BackupImportMode) {
        guard let prepared = pendingPreparedBackup,
              prepared.fundCount > 0,
              canConfirmRestore,
              beginImport() else { return }
        cancelPendingBackupImport()
        Task {
            await runBackupImport(prepared, mode: mode)
        }
    }

    /// Commits a previously staged backup payload without re-reading the backup URL.
    /// Exposed internally for direct async testing.
    func performBackupImport(_ prepared: PreparedBackupImport, mode: BackupImportMode) async {
        guard beginImport() else { return }
        await runBackupImport(prepared, mode: mode)
    }

    private func runBackupImport(_ prepared: PreparedBackupImport, mode: BackupImportMode) async {
        defer { endImport() }
        do {
            let count = try await operations.importPreparedBackup(prepared, mode == .replace)
            recordBackupImportSuccess(count: count, mode: mode)
        } catch {
            recordBackupImportFailure(error)
        }
        await onImportCompleted?()
    }

    /// Performs the confirmed backup JSON import from a URL. Exposed internally for direct async testing.
    func performBackupImport(from url: URL, mode: BackupImportMode) async {
        guard beginImport() else { return }
        if let prepared = pendingPreparedBackup, prepared.sourceURL == url {
            cancelPendingBackupImport()
            await runBackupImport(prepared, mode: mode)
            return
        }
        await runBackupImport(from: url, mode: mode)
    }

    private func runBackupImport(from url: URL, mode: BackupImportMode) async {
        defer { endImport() }
        let gotAccess = url.startAccessingSecurityScopedResource()
        defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }

        do {
            let count = try await operations.importFromBackupJSON(url, mode == .replace)
            recordBackupImportSuccess(count: count, mode: mode)
        } catch {
            recordBackupImportFailure(error)
        }
        await onImportCompleted?()
    }

    private func recordBackupImportSuccess(count: Int, mode: BackupImportMode) {
        let fundWord = count == 1 ? "fund" : "funds"
        let message = mode == .replace
            ? "Replaced portfolio with \(count) \(fundWord) from backup"
            : "Merged \(count) \(fundWord) from backup"
        bannerMessage = BannerMessage(message: message, severity: .success)
    }

    private func presentImportErrorBanner(_ message: String) {
        bannerMessage = BannerMessage(
            message: message,
            severity: .error,
            persistent: true,
            copyText: message,
            copyLabel: "Copy Error",
            retryLabel: "Retry",
            onRetry: { [weak self] in
                guard let self else { return }
                self.pickImport(mode: self.pickerMode)
            }
        )
    }

    private func recordBackupImportFailure(_ error: Error) {
        let message = "Import failed: \(error.localizedDescription)"
        bannerMessage = BannerMessage(
            message: message,
            severity: .error,
            copyText: message,
            copyLabel: "Copy Error"
        )
    }

    func importDirectory(from url: URL) {
        guard beginImport() else { return }
        Task {
            await runDirectoryImport(from: url)
        }
    }

    /// Performs a folder-based fund import. Exposed internally for direct async testing.
    func performDirectoryImport(from url: URL) async {
        guard beginImport() else { return }
        await runDirectoryImport(from: url)
    }

    private func runDirectoryImport(from url: URL) async {
        defer { endImport() }
        let gotAccess = url.startAccessingSecurityScopedResource()
        defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }

        do {
            let count = try await operations.importFromDirectory(url)
            let fundWord = count == 1 ? "fund" : "funds"
            bannerMessage = BannerMessage(
                message: "Imported \(count) \(fundWord) from folder",
                severity: .success
            )
        } catch {
            importLogger.error("Directory import failed: \(error.localizedDescription)")
            let message = "Import failed: \(error.localizedDescription). Choose a valid EscapeMint .json backup file or a folder containing .tsv and .json fund files, then try again."
            bannerMessage = BannerMessage(
                message: message,
                severity: .error,
                copyText: message,
                copyLabel: "Copy Error"
            )
        }
        await onImportCompleted?()
    }
}

private struct PortfolioImportPresenter: ViewModifier {
    @Bindable var coordinator: PortfolioImportCoordinator
    let showToast: Bool

    private var isAppLocked: Bool {
        let auth = AuthManager.shared
        return auth.isEnabled && !auth.isUnlocked
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: isAppLocked, initial: true) { _, locked in
                coordinator.setPresentationSuppressed(locked)
            }
            .onDisappear {
                coordinator.invalidateActivePickers()
            }
            .fileImporter(
                isPresented: Binding(
                    get: { !coordinator.isPresentationSuppressed && coordinator.isPresentingFileImporter },
                    set: { coordinator.isPresentingFileImporter = $0 }
                ),
                allowedContentTypes: coordinator.allowedContentTypes
            ) { result in
                coordinator.handleFileImporterResult(result)
            }
            .alert(
                "Restore Backup",
                isPresented: Binding(
                    get: { coordinator.isShowingRestoreAlert },
                    set: { if !$0 && !coordinator.isPresentationSuppressed { coordinator.cancelPendingBackupImport() } }
                )
            ) {
                Button("Cancel", role: .cancel) {
                    coordinator.cancelPendingBackupImport()
                }
                if coordinator.canConfirmRestore {
                    Button("Merge") {
                        coordinator.confirmBackupImport(mode: .merge)
                    }
                    Button("Replace All", role: .destructive) {
                        coordinator.confirmBackupImport(mode: .replace)
                    }
                }
            } message: {
                Text(coordinator.restoreBackupMessage)
            }
            .modifier(OptionalBannerModifier(
                enabled: showToast && !coordinator.isPresentationSuppressed,
                banner: Binding(
                    get: { coordinator.bannerMessage },
                    set: { if $0 != nil || !coordinator.isPresentationSuppressed { coordinator.bannerMessage = $0 } }
                )
            ))
    }
}

private struct OptionalBannerModifier: ViewModifier {
    let enabled: Bool
    @Binding var banner: BannerMessage?

    func body(content: Content) -> some View {
        if enabled {
            content.banner($banner)
        } else {
            content
        }
    }
}

extension View {
    func portfolioImportPresenter(
        coordinator: PortfolioImportCoordinator,
        showToast: Bool = true
    ) -> some View {
        modifier(PortfolioImportPresenter(coordinator: coordinator, showToast: showToast))
    }
}

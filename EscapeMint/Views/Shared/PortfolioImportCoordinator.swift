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

/// Admits one portfolio data operation at a time. Shared app-wide so other screens, and a
/// recreated view (tab switch, or the macOS Settings window), see work already running.
@MainActor
@Observable
final class DataActivityTracker {
    static let shared = DataActivityTracker()

    private(set) var isBusy = false
    /// Backup validations still reading. They don't hold the slot, since the user can cancel
    /// and pick again, but destructive actions wait for them.
    private var backupCheckCount = 0

    var isCheckingBackup: Bool { backupCheckCount > 0 }

    func beginBackupCheck() { backupCheckCount += 1 }
    func endBackupCheck() { backupCheckCount -= 1 }

    /// Claims the operation slot. Returns `false` if another operation holds it.
    func begin() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    func end() { isBusy = false }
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
    var statusMessage: String?
    var directoryImportErrorMessage: String?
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

    private let operations: Operations
    private let activity: DataActivityTracker

    init(operations: Operations = .live, activity: DataActivityTracker = .shared) {
        self.operations = operations
        self.activity = activity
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

    var isShowingDirectoryImportError: Bool {
        !isPresentationSuppressed && directoryImportErrorMessage != nil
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
        if case .success(let url) = result {
            handlePickedURL(url)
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
        return "This backup has \(backupCount) \(backupCount == 1 ? "fund" : "funds"). You have \(existingFundCount) now.\n\nMerge adds the backup into your current funds and overwrites matching fund IDs. Replace All validates and stages the backup before replacing current data."
    }

    func pickImport(mode: PortfolioImportPickerMode = .backupOrFolder) {
        guard !isPresentationSuppressed, !isDataBusy else { return }
        pickerMode = mode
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
        do {
            prepared = try await operations.prepareBackupImport(url)
        } catch {
            prepared = nil
        }

        // Ignore the result if the user already dismissed, locked, or picked another file (even at the same URL).
        if let token {
            guard validationToken == token else { return }
        }
        guard pendingBackupImportURL == url else { return }
        existingFundCount = currentCount
        pendingPreparedBackup = prepared.flatMap { $0.fundCount > 0 ? $0 : nil }
        pendingBackupFundCount = prepared?.fundCount
        pendingBackupCountFailed = prepared == nil
    }

    /// Claims the shared operation slot for an import. A repeat request from this coordinator
    /// is ignored silently; one blocked by another operation says so.
    private func beginImport() -> Bool {
        guard !isImporting else { return false }
        guard activity.begin() else {
            statusMessage = "Couldn’t import while another data operation is running. Try again when it finishes."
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
            let action = mode == .replace ? "Replaced data with" : "Merged"
            statusMessage = "\(action) \(count) fund(s) from backup"
        } catch {
            statusMessage = "Import failed: \(error.localizedDescription)"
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
            let action = mode == .replace ? "Replaced data with" : "Merged"
            statusMessage = "\(action) \(count) fund(s) from backup"
        } catch {
            statusMessage = "Import failed: \(error.localizedDescription)"
        }
        await onImportCompleted?()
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
            statusMessage = "Imported \(count) fund\(count == 1 ? "" : "s") from folder"
        } catch {
            importLogger.error("Directory import failed: \(error.localizedDescription)")
            directoryImportErrorMessage = error.localizedDescription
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
            .alert(
                "Import failed",
                isPresented: Binding(
                    get: { coordinator.isShowingDirectoryImportError },
                    set: { if !$0 && !coordinator.isPresentationSuppressed { coordinator.directoryImportErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {
                    coordinator.directoryImportErrorMessage = nil
                }
            } message: {
                Text("\(coordinator.directoryImportErrorMessage ?? "")\n\nChoose a valid EscapeMint .json backup file or a folder containing .tsv and .json fund files, then try again.")
            }
            .modifier(OptionalToastModifier(
                enabled: showToast && !coordinator.isPresentationSuppressed,
                message: Binding(
                    get: { coordinator.statusMessage },
                    set: { if $0 != nil || !coordinator.isPresentationSuppressed { coordinator.statusMessage = $0 } }
                )
            ))
    }
}

private struct OptionalToastModifier: ViewModifier {
    let enabled: Bool
    @Binding var message: String?

    func body(content: Content) -> some View {
        if enabled {
            let text = message ?? ""
            let isError = text.lowercased().contains("fail") || text.lowercased().contains("couldn")
            content.banner(
                isPresented: Binding(
                    get: { message != nil },
                    set: { if !$0 { message = nil } }
                ),
                message: text,
                severity: isError ? .error : .success,
                copyText: isError ? text : nil,
                copyLabel: "Copy Error"
            )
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

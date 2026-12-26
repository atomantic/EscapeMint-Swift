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

/// Reusable coordinator for JSON backup validation, Merge vs. Replace confirmation,
/// and folder-based fund imports across Welcome, Dashboard, Platforms, and Settings.
@MainActor
@Observable
final class PortfolioImportCoordinator {
    struct Operations: Sendable {
        var backupJSONFundCount: @Sendable (URL) async throws -> Int
        var importFromBackupJSON: @Sendable (URL, Bool) async throws -> Int
        var importFromDirectory: @Sendable (URL) async throws -> Int
        var currentFundCount: @Sendable () async -> Int

        static let live = Operations(
            backupJSONFundCount: { url in
                try await FundDataStore.shared.backupJSONFundCount(url)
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
    var pendingBackupFundCount: Int?
    var pendingBackupCountFailed = false
    var existingFundCount = 0
    var statusMessage: String?
    var directoryImportErrorMessage: String?
    /// True while a lock screen or parent suppression gate blocks modal/alert presentation.
    /// Results from already-running imports stay stored and surface once unsuppressed.
    private(set) var isPresentationSuppressed = false
    private var pickerGeneration = 0
    #if os(macOS)
    private weak var activeOpenPanel: NSOpenPanel?
    #endif

    var onImportCompleted: (@MainActor () async -> Void)?

    private let operations: Operations

    init(operations: Operations = .live) {
        self.operations = operations
    }

    var allowedContentTypes: [UTType] {
        pickerMode.allowedContentTypes
    }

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
        guard !isPresentationSuppressed else { return }
        pickerMode = mode
        pickerGeneration &+= 1
        let generation = pickerGeneration
        #if os(macOS)
        var didDismiss = false
        let onDismiss: () -> Void = { [weak self] in
            didDismiss = true
            self?.activeOpenPanel = nil
        }
        let panel: NSOpenPanel
        switch mode {
        case .backupJSONOnly:
            panel = showOpenPanel(
                title: "Select backup JSON file",
                message: "Choose an EscapeMint backup file (escapemint-backup-*.json)",
                canChooseFiles: true,
                canChooseDirectories: false,
                allowedContentTypes: [.json],
                onDismiss: onDismiss
            ) { [weak self] url in
                guard let self, self.shouldAcceptPickerResult(generation: generation) else { return }
                self.prepareBackupImport(from: url)
            }
        case .backupOrFolder:
            panel = showOpenPanel(
                title: "Import Backup or Funds Folder",
                message: "Choose an EscapeMint backup (.json) file or a folder containing .tsv and .json fund files",
                canChooseFiles: true,
                canChooseDirectories: true,
                allowedContentTypes: [.json],
                canCreateDirectories: false,
                treatsFilePackagesAsDirectories: true,
                onDismiss: onDismiss
            ) { [weak self] url in
                guard let self, self.shouldAcceptPickerResult(generation: generation) else { return }
                self.handlePickedURL(url)
            }
        }
        if !didDismiss {
            activeOpenPanel = panel
        }
        #else
        isPresentingFileImporter = true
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
        pendingBackupImportURL = nil
        pendingBackupFundCount = nil
        pendingBackupCountFailed = false
    }

    func prepareBackupImport(from url: URL) {
        guard !isPresentationSuppressed else { return }
        pendingBackupFundCount = nil
        pendingBackupCountFailed = false
        pendingBackupImportURL = url
        Task {
            await validateBackupImport(from: url)
        }
    }

    /// Runs backup JSON preflight validation and updates alert state.
    /// Exposed internally for direct async testing.
    func validateBackupImport(from url: URL) async {
        let gotAccess = url.startAccessingSecurityScopedResource()
        defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }

        let currentCount = await operations.currentFundCount()
        let result: Int?
        do {
            result = try await operations.backupJSONFundCount(url)
        } catch {
            result = nil
        }

        // Ignore the result if the user already dismissed or picked another file.
        guard pendingBackupImportURL == url else { return }
        existingFundCount = currentCount
        pendingBackupFundCount = result
        pendingBackupCountFailed = result == nil
    }

    func confirmBackupImport(mode: BackupImportMode) {
        guard let url = pendingBackupImportURL, (pendingBackupFundCount ?? 0) > 0 else { return }
        pendingBackupImportURL = nil
        Task {
            await performBackupImport(from: url, mode: mode)
        }
    }

    /// Performs the confirmed backup JSON import. Exposed internally for direct async testing.
    func performBackupImport(from url: URL, mode: BackupImportMode) async {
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
        Task {
            await performDirectoryImport(from: url)
        }
    }

    /// Performs a folder-based fund import. Exposed internally for direct async testing.
    func performDirectoryImport(from url: URL) async {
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

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: Binding(
                    get: { !coordinator.isPresentationSuppressed && coordinator.isPresentingFileImporter },
                    set: { coordinator.isPresentingFileImporter = $0 }
                ),
                allowedContentTypes: coordinator.allowedContentTypes
            ) { result in
                if case .success(let url) = result {
                    coordinator.handlePickedURL(url)
                }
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

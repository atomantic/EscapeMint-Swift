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
        var prepareDirectoryImport: @Sendable (URL) async throws -> PreparedBackupImport
        var importPreparedBackupWithResult: @Sendable (PreparedBackupImport, Bool) async throws -> PortfolioImportResult
        var importFromBackupJSONWithResult: @Sendable (URL, Bool) async throws -> PortfolioImportResult
        var importFromDirectoryWithResult: @Sendable (URL) async throws -> PortfolioImportResult
        var currentFundCount: @Sendable () async -> Int
        var currentFundIDs: @Sendable () async throws -> Set<String>

        private static func synthesizedExistingFundIDs(
            from countProvider: @escaping @Sendable () async -> Int
        ) -> @Sendable () async throws -> Set<String> {
            {
                let count = await countProvider()
                return Set((0..<max(0, count)).map { "__compat-existing-fund-\($0)" })
            }
        }

        init(
            prepareBackupImport: @escaping @Sendable (URL) async throws -> PreparedBackupImport,
            prepareDirectoryImport: @escaping @Sendable (URL) async throws -> PreparedBackupImport,
            importPreparedBackup: @escaping @Sendable (PreparedBackupImport, Bool) async throws -> PortfolioImportResult,
            importFromBackupJSON: (@Sendable (URL, Bool) async throws -> PortfolioImportResult)? = nil,
            importFromDirectory: (@Sendable (URL) async throws -> PortfolioImportResult)? = nil,
            currentFundCount: @escaping @Sendable () async -> Int,
            currentFundIDs: (@Sendable () async throws -> Set<String>)? = nil
        ) {
            self.prepareBackupImport = prepareBackupImport
            self.prepareDirectoryImport = prepareDirectoryImport
            self.importPreparedBackupWithResult = importPreparedBackup
            self.importFromBackupJSONWithResult = importFromBackupJSON ?? { url, replacingExisting in
                let prepared = try await prepareBackupImport(url)
                return try await importPreparedBackup(prepared, replacingExisting)
            }
            self.importFromDirectoryWithResult = importFromDirectory ?? { url in
                let prepared = try await prepareDirectoryImport(url)
                return try await importPreparedBackup(prepared, false)
            }
            self.currentFundCount = currentFundCount
            self.currentFundIDs = currentFundIDs ?? Self.synthesizedExistingFundIDs(from: currentFundCount)
        }

        /// Compatibility initializer for tests injecting `PreparedBackupImport` + `Int`-returning closures.
        init(
            prepareBackupImport: @escaping @Sendable (URL) async throws -> PreparedBackupImport,
            importPreparedBackup: @escaping @Sendable (PreparedBackupImport, Bool) async throws -> Int,
            importFromBackupJSON: (@Sendable (URL, Bool) async throws -> Int)? = nil,
            importFromDirectory: @escaping @Sendable (URL) async throws -> Int,
            currentFundCount: @escaping @Sendable () async -> Int
        ) {
            self.prepareBackupImport = prepareBackupImport
            self.prepareDirectoryImport = { url in
                PreparedBackupImport(sourceURL: url, sourceKind: .folder, funds: [])
            }
            self.importPreparedBackupWithResult = { prepared, replacingExisting in
                let count = try await importPreparedBackup(prepared, replacingExisting)
                return PortfolioImportResult(importedCount: count, skippedFunds: prepared.skippedItems)
            }
            self.importFromBackupJSONWithResult = { url, replacingExisting in
                let count: Int
                if let importFromBackupJSON {
                    count = try await importFromBackupJSON(url, replacingExisting)
                } else {
                    let prepared = try await prepareBackupImport(url)
                    count = try await importPreparedBackup(prepared, replacingExisting)
                }
                return PortfolioImportResult(importedCount: count, skippedFunds: [])
            }
            self.importFromDirectoryWithResult = { url in
                let count = try await importFromDirectory(url)
                return PortfolioImportResult(importedCount: count, skippedFunds: [])
            }
            self.currentFundCount = currentFundCount
            self.currentFundIDs = Self.synthesizedExistingFundIDs(from: currentFundCount)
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
            self.prepareDirectoryImport = { url in
                PreparedBackupImport(sourceURL: url, sourceKind: .folder, funds: [])
            }
            self.importPreparedBackupWithResult = { prepared, replacingExisting in
                let count = try await importFromBackupJSON(prepared.sourceURL, replacingExisting)
                return PortfolioImportResult(importedCount: count, skippedFunds: prepared.skippedItems)
            }
            self.importFromBackupJSONWithResult = { url, replacingExisting in
                let count = try await importFromBackupJSON(url, replacingExisting)
                return PortfolioImportResult(importedCount: count, skippedFunds: [])
            }
            self.importFromDirectoryWithResult = { url in
                let count = try await importFromDirectory(url)
                return PortfolioImportResult(importedCount: count, skippedFunds: [])
            }
            self.currentFundCount = currentFundCount
            self.currentFundIDs = Self.synthesizedExistingFundIDs(from: currentFundCount)
        }

        static let live = Operations(
            prepareBackupImport: { url in
                try await FundDataStore.shared.prepareBackupImport(url)
            },
            prepareDirectoryImport: { url in
                try await FundDataStore.shared.prepareDirectoryImport(url)
            },
            importPreparedBackup: { prepared, replacingExisting in
                try await FundDataStore.shared.importPreparedBackupWithResult(prepared, replacingExisting: replacingExisting)
            },
            importFromBackupJSON: { url, replacingExisting in
                try await FundDataStore.shared.importFromBackupJSONWithResult(url, replacingExisting: replacingExisting)
            },
            importFromDirectory: { url in
                try await FundDataStore.shared.importFromDirectoryWithResult(url)
            },
            currentFundCount: {
                await FundDataStore.shared.currentFundCount()
            },
            currentFundIDs: {
                try await FundDataStore.shared.currentFundIDs()
            }
        )
    }

    var isPresentingFileImporter = false
    var pickerMode: PortfolioImportPickerMode = .backupOrFolder
    var pendingBackupImportURL: URL?
    private(set) var pendingImportSourceKind: ImportSourceKind = .backupJSON
    private(set) var pendingPreparedBackup: PreparedBackupImport?
    var pendingBackupFundCount: Int?
    private(set) var pendingMatchingFundCount: Int?
    private(set) var pendingSkippedItemCount = 0
    var pendingBackupCountFailed = false
    var existingFundCount: Int?
    private(set) var isConfirmingUnknownPortfolioReplace = false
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

    var checkingProgressTitle: String {
        pendingImportSourceKind == .folder ? "Checking folder…" : "Checking backup…"
    }

    var restoreAlertTitle: String {
        pendingImportSourceKind == .folder ? "Import Folder" : "Restore Backup"
    }

    var isExistingPortfolioUnknown: Bool {
        existingFundCount == nil
    }

    var replaceAllActionTitle: String {
        if isExistingPortfolioUnknown {
            return "Replace All…"
        }
        return pendingSkippedItemCount > 0 ? "Replace All Anyway" : "Replace All"
    }

    var isShowingRestoreAlert: Bool {
        !isPresentationSuppressed
            && !isConfirmingUnknownPortfolioReplace
            && pendingBackupImportURL != nil
            && (pendingBackupFundCount != nil || pendingBackupCountFailed)
    }

    var isShowingUnknownPortfolioReplaceAlert: Bool {
        !isPresentationSuppressed
            && isConfirmingUnknownPortfolioReplace
            && pendingPreparedBackup != nil
            && canConfirmRestore
    }

    var unknownPortfolioReplaceMessage: String {
        let base = "EscapeMint couldn’t read your current portfolio, so you may have existing funds that will be permanently deleted by Replace All. You can retry checking your current portfolio first, or replace all data anyway."
        if pendingSkippedItemCount > 0 {
            let itemWord = pendingSkippedItemCount == 1 ? "item" : "items"
            return "\(base)\n\nWarning: \(pendingSkippedItemCount) skipped \(itemWord) will not be restored, and Replace All does not preserve existing funds for skipped items."
        }
        return base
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
            guard !FileExportCoordinator.isUserCancellation(error) else { return }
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
        let isFolder = pendingImportSourceKind == .folder
        if pendingBackupCountFailed {
            return isFolder
                ? "This folder can't be read as EscapeMint fund files, so it can't be imported."
                : "This file can't be read as an EscapeMint backup, so it can't be restored."
        }
        guard let backupCount = pendingBackupFundCount, backupCount > 0 else {
            if isFolder {
                if pendingSkippedItemCount > 0 {
                    let itemWord = pendingSkippedItemCount == 1 ? "item" : "items"
                    return "This folder has no valid funds to import (\(pendingSkippedItemCount) unreadable or invalid \(itemWord) skipped)."
                }
                return "This folder has no valid funds to import."
            }
            if pendingSkippedItemCount > 0 {
                let itemWord = pendingSkippedItemCount == 1 ? "item" : "items"
                return "This backup has no funds that can be restored (\(pendingSkippedItemCount) skipped \(itemWord))."
            }
            return "This backup has no funds that can be restored."
        }

        let fundWord = backupCount == 1 ? "fund" : "funds"
        let existingSummary: String
        if let existingFundCount {
            existingSummary = "You have \(existingFundCount) now."
        } else {
            existingSummary = "Your current portfolio total is unknown (couldn’t read existing funds)."
        }
        let header = isFolder
            ? "This folder has \(backupCount) valid \(fundWord) to import. \(existingSummary)"
            : "This backup has \(backupCount) \(fundWord). \(existingSummary)"

        var detailLines: [String] = []
        if let matchingCount = pendingMatchingFundCount {
            if isFolder || matchingCount > 0 {
                let matchWord = matchingCount == 1 ? "fund" : "funds"
                detailLines.append("\(matchingCount) existing \(matchWord) will be overwritten on Merge.")
            }
        } else {
            detailLines.append("Couldn’t check how many existing funds will be overwritten on Merge.")
        }
        if isFolder || pendingSkippedItemCount > 0 {
            let itemWord = pendingSkippedItemCount == 1 ? "item" : "items"
            let skippedIDs = pendingPreparedBackup?.skippedItems.map(\.id) ?? []
            let idSuffix = skippedIDs.isEmpty ? "" : " (\(Self.formattedSkippedFundIDs(skippedIDs)))"
            if isFolder {
                detailLines.append("\(pendingSkippedItemCount) unreadable or invalid \(itemWord) will be skipped\(idSuffix).")
            } else {
                detailLines.append("\(pendingSkippedItemCount) invalid, duplicate, or ineligible \(itemWord) will be skipped\(idSuffix).")
            }
        }

        let sourceNoun = isFolder ? "folder" : "backup"
        let footer: String
        if pendingSkippedItemCount > 0 && isExistingPortfolioUnknown {
            footer = "Merge adds these funds to your current portfolio and updates any matching funds. Warning: Replace All removes all current portfolio data—even though your existing fund count couldn’t be verified—and does not preserve existing funds for skipped items."
        } else if pendingSkippedItemCount > 0 {
            footer = "Merge adds these funds to your current portfolio and updates any matching funds. Warning: Replace All removes all current portfolio data and does not preserve existing funds for skipped items."
        } else if isExistingPortfolioUnknown {
            footer = "Merge adds these funds to your current portfolio and updates any matching funds. Warning: Replace All removes all current portfolio data—even though your existing fund count couldn’t be verified. Retry checking first or confirm Replace All."
        } else {
            footer = "Merge adds these funds to your current portfolio and updates any matching funds. Replace All swaps your current portfolio with this \(sourceNoun)."
        }

        if detailLines.isEmpty {
            return "\(header)\n\n\(footer)"
        }
        return "\(header)\n\n\(detailLines.joined(separator: "\n"))\n\n\(footer)"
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
            prepareDirectoryImport(from: url)
        } else {
            prepareBackupImport(from: url)
        }
    }

    func cancelPendingBackupImport() {
        validationToken = nil
        pendingBackupImportURL = nil
        pendingImportSourceKind = .backupJSON
        pendingPreparedBackup = nil
        pendingBackupFundCount = nil
        pendingMatchingFundCount = nil
        pendingSkippedItemCount = 0
        pendingBackupCountFailed = false
        existingFundCount = nil
        isConfirmingUnknownPortfolioReplace = false
    }

    func prepareBackupImport(from url: URL) {
        prepareImport(from: url, sourceKind: .backupJSON)
    }

    func prepareDirectoryImport(from url: URL) {
        prepareImport(from: url, sourceKind: .folder)
    }

    func refreshPendingImportPreflight() {
        guard let url = pendingBackupImportURL else { return }
        let sourceKind = pendingImportSourceKind
        isConfirmingUnknownPortfolioReplace = false
        prepareImport(from: url, sourceKind: sourceKind)
    }

    /// Re-runs preflight validation for the currently pending import URL.
    /// Exposed internally for direct async testing.
    func refreshPendingImportPreflightAsync() async {
        guard let url = pendingBackupImportURL else { return }
        let sourceKind = pendingImportSourceKind
        isConfirmingUnknownPortfolioReplace = false
        let token = beginBackupValidation(for: url, sourceKind: sourceKind)
        await validateImport(from: url, sourceKind: sourceKind, token: token)
    }

    private func prepareImport(from url: URL, sourceKind: ImportSourceKind) {
        guard !isPresentationSuppressed, !isImporting else { return }
        let token = beginBackupValidation(for: url, sourceKind: sourceKind)
        activity.beginBackupCheck()
        Task {
            defer { activity.endBackupCheck() }
            await validateImport(from: url, sourceKind: sourceKind, token: token)
        }
    }

    /// Starts a preflight validation request and returns its token for cancellation/staleness checks.
    func beginBackupValidation(for url: URL, sourceKind: ImportSourceKind = .backupJSON) -> UUID {
        let token = UUID()
        validationToken = token
        pendingImportSourceKind = sourceKind
        pendingPreparedBackup = nil
        pendingBackupFundCount = nil
        pendingMatchingFundCount = nil
        pendingSkippedItemCount = 0
        pendingBackupCountFailed = false
        existingFundCount = nil
        isConfirmingUnknownPortfolioReplace = false
        pendingBackupImportURL = url
        return token
    }

    /// Runs backup JSON preflight validation and updates alert state.
    /// Exposed internally for direct async testing.
    func validateBackupImport(from url: URL, token: UUID? = nil) async {
        await validateImport(from: url, sourceKind: .backupJSON, token: token)
    }

    /// Runs folder preflight validation and updates alert state.
    /// Exposed internally for direct async testing.
    func validateDirectoryImport(from url: URL, token: UUID? = nil) async {
        await validateImport(from: url, sourceKind: .folder, token: token)
    }

    private func validateImport(from url: URL, sourceKind: ImportSourceKind, token: UUID? = nil) async {
        let gotAccess = url.startAccessingSecurityScopedResource()
        defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }

        let existingIDs: Set<String>?
        do {
            existingIDs = try await operations.currentFundIDs()
        } catch {
            importLogger.warning("Couldn't enumerate existing fund IDs for preflight summary: \(error.localizedDescription, privacy: .public)")
            existingIDs = nil
        }
        let prepared: PreparedBackupImport?
        let validationError: Error?
        do {
            switch sourceKind {
            case .backupJSON:
                prepared = try await operations.prepareBackupImport(url)
            case .folder:
                prepared = try await operations.prepareDirectoryImport(url)
            }
            validationError = nil
        } catch {
            prepared = nil
            validationError = error
        }

        // Ignore the result if the user already dismissed, locked, or picked another file/folder (even at the same URL).
        if let token {
            guard validationToken == token else { return }
        }
        guard !isPresentationSuppressed, pendingBackupImportURL == url else { return }

        if let validationError {
            importLogger.error("Import validation failed: \(validationError.localizedDescription)")
            cancelPendingBackupImport()
            let prefix = sourceKind == .folder ? "Couldn’t read folder" : "Couldn’t read backup file"
            presentImportErrorBanner("\(prefix): \(validationError.localizedDescription)")
            return
        }

        pendingImportSourceKind = prepared?.sourceKind ?? sourceKind
        if let existingIDs {
            existingFundCount = existingIDs.count
            pendingMatchingFundCount = prepared?.funds.filter { existingIDs.contains($0.id) }.count ?? 0
        } else {
            existingFundCount = nil
            pendingMatchingFundCount = nil
        }
        isConfirmingUnknownPortfolioReplace = false
        pendingSkippedItemCount = prepared?.skippedCount ?? 0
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
              canConfirmRestore else { return }
        if mode == .replace && isExistingPortfolioUnknown {
            guard !isImporting else { return }
            isConfirmingUnknownPortfolioReplace = true
            return
        }
        guard beginImport() else { return }
        cancelPendingBackupImport()
        Task {
            await runBackupImport(prepared, mode: mode)
        }
    }

    /// Confirms destructive Replace All after the user explicitly acknowledges that the current
    /// portfolio could not be enumerated during preflight.
    func confirmUnknownPortfolioReplace() {
        guard isConfirmingUnknownPortfolioReplace,
              let prepared = pendingPreparedBackup,
              prepared.fundCount > 0,
              canConfirmRestore,
              beginImport() else { return }
        cancelPendingBackupImport()
        Task {
            await runBackupImport(prepared, mode: .replace)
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
            let result = try await operations.importPreparedBackupWithResult(prepared, mode == .replace)
            recordImportOutcome(result, sourceKind: prepared.sourceKind, mode: mode)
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
            let result = try await operations.importFromBackupJSONWithResult(url, mode == .replace)
            recordImportOutcome(result, sourceKind: .backupJSON, mode: mode)
        } catch {
            recordBackupImportFailure(error)
        }
        await onImportCompleted?()
    }

    private static func formattedSkippedFundIDs(_ ids: [String], maxInline: Int = 5) -> String {
        guard ids.count > maxInline else {
            return ids.joined(separator: ", ")
        }
        let preview = ids.prefix(maxInline).joined(separator: ", ")
        return "\(preview) (+\(ids.count - maxInline) more)"
    }

    private func recordImportOutcome(
        _ result: PortfolioImportResult,
        sourceKind: ImportSourceKind,
        mode: BackupImportMode?
    ) {
        let count = result.importedCount
        let fundWord = count == 1 ? "fund" : "funds"
        let sourceName = sourceKind == .folder ? "folder" : "backup"
        let actionSummary: String
        switch mode {
        case .replace:
            actionSummary = "Replaced portfolio with \(count) \(fundWord) from \(sourceName)"
        case .merge:
            actionSummary = "Merged \(count) \(fundWord) from \(sourceName)"
        case nil:
            actionSummary = "Imported \(count) \(fundWord) from \(sourceName)"
        }

        guard result.hasPartialFailures else {
            bannerMessage = BannerMessage(message: actionSummary, severity: .success)
            return
        }

        let skippedCount = result.skippedFunds.count
        let skippedWord = skippedCount == 1 ? "fund" : "funds"
        let skippedList = Self.formattedSkippedFundIDs(result.skippedFundIDs)
        let message = "\(actionSummary), but skipped \(skippedCount) \(skippedWord): \(skippedList)."
        let detailLines = [message] + result.skippedFunds.map { "\($0.id): \($0.reason)" }
        bannerMessage = BannerMessage(
            message: message,
            severity: .warning,
            persistent: true,
            copyText: detailLines.joined(separator: "\n"),
            copyLabel: "Copy Details"
        )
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
            let result = try await operations.importFromDirectoryWithResult(url)
            recordImportOutcome(result, sourceKind: .folder, mode: nil)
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
                coordinator.restoreAlertTitle,
                isPresented: Binding(
                    get: { coordinator.isShowingRestoreAlert },
                    set: {
                        if !$0
                            && !coordinator.isPresentationSuppressed
                            && !coordinator.isConfirmingUnknownPortfolioReplace
                            && !coordinator.isCheckingBackup {
                            coordinator.cancelPendingBackupImport()
                        }
                    }
                )
            ) {
                Button("Cancel", role: .cancel) {
                    coordinator.cancelPendingBackupImport()
                }
                if coordinator.canConfirmRestore {
                    if coordinator.isExistingPortfolioUnknown {
                        Button("Retry Check") {
                            coordinator.refreshPendingImportPreflight()
                        }
                    }
                    Button("Merge") {
                        coordinator.confirmBackupImport(mode: .merge)
                    }
                    Button(coordinator.replaceAllActionTitle, role: .destructive) {
                        coordinator.confirmBackupImport(mode: .replace)
                    }
                }
            } message: {
                Text(coordinator.restoreBackupMessage)
            }
            .alert(
                "Replace Unknown Portfolio?",
                isPresented: Binding(
                    get: { coordinator.isShowingUnknownPortfolioReplaceAlert },
                    set: {
                        if !$0
                            && !coordinator.isPresentationSuppressed
                            && !coordinator.isCheckingBackup
                            && !coordinator.isImporting {
                            coordinator.cancelPendingBackupImport()
                        }
                    }
                )
            ) {
                Button("Cancel", role: .cancel) {
                    coordinator.cancelPendingBackupImport()
                }
                Button("Retry Check") {
                    coordinator.refreshPendingImportPreflight()
                }
                Button("Replace All Anyway", role: .destructive) {
                    coordinator.confirmUnknownPortfolioReplace()
                }
            } message: {
                Text(coordinator.unknownPortfolioReplaceMessage)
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

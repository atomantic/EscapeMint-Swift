import Foundation
import Observation
import os
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

struct ExportShareItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let url: URL
    let generation: Int

    init(id: UUID = UUID(), url: URL, generation: Int = 0) {
        self.id = id
        self.url = url
        self.generation = generation
    }
}

enum FileExportOutcome: Equatable, Sendable {
    case saved(URL)
    case cancelled
    case blockedByLock
}

/// Owns the single temporary file created for an active iOS share sheet
/// so it is removed deterministically on lock, view disappearance, completion,
/// replacement, or coordinator deallocation without touching unrelated exports.
final class PendingShareFileBox: Sendable {
    private let urlLock = OSAllocatedUnfairLock<URL?>(initialState: nil)
    private let removeTemporaryFile: @Sendable (URL) -> Void

    init(removeTemporaryFile: @escaping @Sendable (URL) -> Void) {
        self.removeTemporaryFile = removeTemporaryFile
    }

    func replace(with newURL: URL?) {
        let previous = urlLock.withLock { current -> URL? in
            let old = current
            current = newURL
            return old
        }
        if let previous, previous != newURL {
            removeTemporaryFile(previous)
        }
    }

    func clearAndRemove() {
        replace(with: nil)
    }

    deinit {
        clearAndRemove()
    }
}

/// Lock-aware coordinator for macOS save-panel and iOS share-sheet file exports.
/// Tracks the active `NSSavePanel` weakly, owns the active iOS `ExportShareItem`
/// and its temporary file via `PendingShareFileBox`, bumps a generation token on
/// lock or view disappearance, verifies unlocked state before presenting/writing/
/// completing, and cleans up only its owned temporary file on invalidation,
/// completion, replacement, or teardown.
@MainActor
@Observable
final class FileExportCoordinator {
    enum ShareCompletionOutcome: Equatable, Sendable {
        case saved
        case failed(String)
        case cancelled
        case ignored
    }

    private struct ShareIdentity: Equatable {
        let id: UUID
        let generation: Int
    }

    private struct WriteFenceState: Sendable {
        var generation: Int = 0
        var isPresentationSuppressed = false
    }

    typealias SavePanelPresenter = @MainActor (
        _ suggestedFilename: String,
        _ registerCancel: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void
    ) async -> URL?

    /// Replaces `destinationURL` atomically with the contents of `sourceURL` so an existing
    /// file remains intact if reading or writing fails.
    nonisolated static func writeFileAtomically(from sourceURL: URL, to destinationURL: URL) throws {
        let data = try Data(contentsOf: sourceURL)
        try data.write(to: destinationURL, options: .atomic)
    }

    /// Returns `true` when an error represents explicit user cancellation of a file picker or share sheet.
    nonisolated static func isUserCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    private(set) var isPresentationSuppressed = false
    private(set) var exportGeneration = 0
    private(set) var activeShareItem: ExportShareItem?
    private var activeExportGeneration: Int?
    private var presentedShareIdentity: ShareIdentity?
    #if os(macOS)
    private weak var activeSavePanel: NSSavePanel?
    #endif
    private var activeCancelHandler: (@MainActor () -> Void)?

    var isExporting: Bool { activeExportGeneration != nil }

    let savePanelTitle: String
    let allowedContentTypes: [UTType]
    private let writeFileAtomically: @Sendable (URL, URL) async throws -> Void
    private let removeTemporaryFile: @Sendable (URL) -> Void
    private let isUnlocked: @MainActor () -> Bool
    private let savePanelPresenterOverride: SavePanelPresenter?
    private let pendingShareFile: PendingShareFileBox
    private let writeFenceLock = OSAllocatedUnfairLock(initialState: WriteFenceState())

    init(
        savePanelTitle: String,
        allowedContentTypes: [UTType],
        writeFileAtomically: @escaping @Sendable (URL, URL) async throws -> Void = { sourceURL, destinationURL in
            try Task.checkCancellation()
            let writeTask = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                try FileExportCoordinator.writeFileAtomically(from: sourceURL, to: destinationURL)
            }
            try await withTaskCancellationHandler {
                try await writeTask.value
            } onCancel: {
                writeTask.cancel()
            }
        },
        removeTemporaryFile: @escaping @Sendable (URL) -> Void = { url in
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: url)
            }
        },
        isUnlocked: @escaping @MainActor () -> Bool = { !AuthManager.shared.isEnabled || AuthManager.shared.isUnlocked },
        presentSavePanel: SavePanelPresenter? = nil
    ) {
        self.savePanelTitle = savePanelTitle
        self.allowedContentTypes = allowedContentTypes
        self.writeFileAtomically = writeFileAtomically
        self.removeTemporaryFile = removeTemporaryFile
        self.isUnlocked = isUnlocked
        self.savePanelPresenterOverride = presentSavePanel
        self.pendingShareFile = PendingShareFileBox(removeTemporaryFile: removeTemporaryFile)
    }

    private func syncWriteFence() {
        let generation = exportGeneration
        let suppressed = isPresentationSuppressed
        writeFenceLock.withLock { state in
            state.generation = generation
            state.isPresentationSuppressed = suppressed
        }
    }

    func setPresentationSuppressed(_ suppressed: Bool) {
        isPresentationSuppressed = suppressed
        syncWriteFence()
        if suppressed {
            invalidateActiveExport()
        }
    }

    /// Cancels any active save panel, clears any presented iOS share item and its
    /// owned temporary file, and bumps the generation token to invalidate in-flight exports.
    func invalidateActiveExport() {
        exportGeneration &+= 1
        syncWriteFence()
        activeExportGeneration = nil
        activeShareItem = nil
        presentedShareIdentity = nil
        pendingShareFile.clearAndRemove()
        #if os(macOS)
        if let panel = activeSavePanel {
            activeSavePanel = nil
            panel.cancel(nil)
        }
        #endif
        if let cancel = activeCancelHandler {
            activeCancelHandler = nil
            cancel()
        }
    }

    /// Clears the active iOS share item and removes its owned temporary file.
    /// When `id` is provided, only clears if the current item matches `id` so stale
    /// dismissal callbacks cannot remove a newer share item's file.
    func clearActiveShareItem(matching id: UUID? = nil) {
        guard let item = activeShareItem else { return }
        if let id, item.id != id { return }
        activeShareItem = nil
        if presentedShareIdentity?.id == item.id {
            presentedShareIdentity = nil
        }
        pendingShareFile.clearAndRemove()
    }

    /// Clears the SwiftUI `.sheet(item:)` presentation without invalidating the
    /// pending share completion callback that UIKit may still deliver asynchronously.
    func dismissActiveSharePresentation() {
        activeShareItem = nil
    }

    func shouldAcceptExport(generation: Int) -> Bool {
        !isPresentationSuppressed && isUnlocked() && exportGeneration == generation
    }

    func exportFile(
        suggestedFilename: String? = nil,
        produceTemporaryFile: @Sendable () async throws -> URL
    ) async throws -> FileExportOutcome {
        guard !isPresentationSuppressed && isUnlocked() else {
            return .blockedByLock
        }
        guard !Task.isCancelled else {
            return .cancelled
        }

        exportGeneration &+= 1
        let generation = exportGeneration
        syncWriteFence()
        activeExportGeneration = generation
        defer {
            if activeExportGeneration == generation {
                activeExportGeneration = nil
            }
        }

        let tempURL: URL
        do {
            tempURL = try await produceTemporaryFile()
        } catch {
            guard shouldAcceptExport(generation: generation) else {
                return .blockedByLock
            }
            if Task.isCancelled || Self.isUserCancellation(error) {
                return .cancelled
            }
            throw error
        }
        defer {
            removeTemporaryFile(tempURL)
        }

        guard shouldAcceptExport(generation: generation) else {
            return .blockedByLock
        }
        guard !Task.isCancelled else {
            return .cancelled
        }

        let panelFilename = suggestedFilename ?? tempURL.lastPathComponent
        let destinationURL: URL?
        if let presenter = savePanelPresenterOverride {
            destinationURL = await presenter(panelFilename) { [weak self] cancel in
                guard let self, self.shouldAcceptExport(generation: generation) else {
                    cancel()
                    return
                }
                self.activeCancelHandler = cancel
            }
            if exportGeneration == generation {
                activeCancelHandler = nil
            }
        } else {
            #if os(macOS)
            destinationURL = await presentLiveSavePanel(suggestedFilename: panelFilename)
            #else
            destinationURL = nil
            #endif
        }

        guard shouldAcceptExport(generation: generation) else {
            return .blockedByLock
        }
        guard !Task.isCancelled, let destinationURL else {
            return .cancelled
        }

        // Stage the detached write into a sandbox-approved item-replacement directory so
        // a lock or cancellation during background I/O never exposes sensitive bytes at
        // `destinationURL`. Only the fenced atomic replace publishes to `destinationURL`.
        let stagingDir: URL
        do {
            let createStagingTask = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try FileManager.default.url(
                    for: .itemReplacementDirectory,
                    in: .userDomainMask,
                    appropriateFor: destinationURL,
                    create: true
                )
            }
            stagingDir = try await withTaskCancellationHandler {
                try await createStagingTask.value
            } onCancel: {
                createStagingTask.cancel()
            }
        } catch {
            guard shouldAcceptExport(generation: generation) else {
                return .blockedByLock
            }
            if Task.isCancelled || Self.isUserCancellation(error) {
                return .cancelled
            }
            throw error
        }
        let stagedURL = stagingDir.appending(path: destinationURL.lastPathComponent, directoryHint: .notDirectory)
        let cleanupStaging: @Sendable () async -> Void = {
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: stagingDir)
            }.value
        }

        do {
            try await writeFileAtomically(tempURL, stagedURL)
        } catch {
            await cleanupStaging()
            guard shouldAcceptExport(generation: generation) else {
                return .blockedByLock
            }
            if Task.isCancelled || Self.isUserCancellation(error) {
                return .cancelled
            }
            throw error
        }

        guard shouldAcceptExport(generation: generation) else {
            await cleanupStaging()
            return .blockedByLock
        }
        guard !Task.isCancelled else {
            await cleanupStaging()
            return .cancelled
        }

        let fenceLock = writeFenceLock
        let committed: Bool
        do {
            let commitTask = Task.detached(priority: .userInitiated) {
                defer { try? FileManager.default.removeItem(at: stagingDir) }
                return try fenceLock.withLock { state -> Bool in
                    guard !Task.isCancelled,
                          !state.isPresentationSuppressed,
                          state.generation == generation else {
                        return false
                    }
                    let stagedPath = stagedURL.path(percentEncoded: false)
                    guard FileManager.default.fileExists(atPath: stagedPath) else {
                        throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: stagedPath])
                    }
                    guard FileManager.default.isReadableFile(atPath: stagedPath) else {
                        throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: stagedPath])
                    }
                    _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: stagedURL)
                    return true
                }
            }
            committed = try await withTaskCancellationHandler {
                try await commitTask.value
            } onCancel: {
                commitTask.cancel()
            }
        } catch {
            guard shouldAcceptExport(generation: generation) else {
                return .blockedByLock
            }
            if Task.isCancelled || Self.isUserCancellation(error) {
                return .cancelled
            }
            throw error
        }

        if committed {
            return .saved(destinationURL)
        }
        guard shouldAcceptExport(generation: generation) else {
            return .blockedByLock
        }
        return .cancelled
    }

    /// Produces a temporary file for the iOS share sheet, storing it as `activeShareItem`
    /// and transferring ownership to `PendingShareFileBox`, or removing it and returning
    /// `nil` if the app locks or invalidates before completion.
    @discardableResult
    func prepareShare(
        produceTemporaryFile: @Sendable () async throws -> URL
    ) async throws -> ExportShareItem? {
        guard !isPresentationSuppressed && isUnlocked() else {
            return nil
        }
        guard !Task.isCancelled else {
            return nil
        }

        exportGeneration &+= 1
        let generation = exportGeneration
        syncWriteFence()
        activeShareItem = nil
        presentedShareIdentity = nil
        pendingShareFile.clearAndRemove()
        activeExportGeneration = generation
        defer {
            if activeExportGeneration == generation {
                activeExportGeneration = nil
            }
        }

        let tempURL: URL
        do {
            tempURL = try await produceTemporaryFile()
        } catch {
            guard shouldAcceptExport(generation: generation) else {
                return nil
            }
            if Task.isCancelled || Self.isUserCancellation(error) {
                return nil
            }
            throw error
        }

        guard shouldAcceptExport(generation: generation), !Task.isCancelled else {
            removeTemporaryFile(tempURL)
            return nil
        }

        let item = ExportShareItem(url: tempURL, generation: generation)
        pendingShareFile.replace(with: tempURL)
        activeShareItem = item
        presentedShareIdentity = ShareIdentity(id: item.id, generation: generation)
        return item
    }

    /// Completes a presented iOS share sheet scoped to its item identity and export
    /// generation. Stale completions (e.g. after lock -> unlock or a newer export)
    /// are ignored so they cannot surface stale success or error banners.
    func completeShare(
        for item: ExportShareItem,
        completed: Bool,
        error: Error?
    ) -> ShareCompletionOutcome {
        guard let expected = presentedShareIdentity,
              expected.id == item.id,
              expected.generation == item.generation else {
            return .ignored
        }

        presentedShareIdentity = nil
        if activeShareItem?.id == item.id {
            activeShareItem = nil
        }
        pendingShareFile.clearAndRemove()

        guard shouldAcceptExport(generation: item.generation) else {
            return .ignored
        }
        if let error {
            if Self.isUserCancellation(error) {
                return .cancelled
            }
            return .failed(error.localizedDescription)
        }
        return completed ? .saved : .cancelled
    }

    #if os(macOS)
    private func presentLiveSavePanel(suggestedFilename: String) async -> URL? {
        await withCheckedContinuation { continuation in
            let panel = NSSavePanel()
            panel.title = savePanelTitle
            panel.nameFieldStringValue = suggestedFilename
            panel.allowedContentTypes = allowedContentTypes

            activeSavePanel = panel

            let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
                if let self, self.activeSavePanel === panel {
                    self.activeSavePanel = nil
                }
                if response == .OK, let dest = panel.url {
                    continuation.resume(returning: dest)
                } else {
                    continuation.resume(returning: nil)
                }
            }

            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: handleResponse)
            } else {
                panel.begin(completionHandler: handleResponse)
            }
        }
    }
    #endif
}

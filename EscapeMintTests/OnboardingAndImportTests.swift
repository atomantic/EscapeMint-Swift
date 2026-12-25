import XCTest
import UniformTypeIdentifiers
@testable import EscapeMint

private actor MockImportRecorder {
    var lastBackupURL: URL?
    var lastReplacingExisting: Bool?
    var lastDirectoryURL: URL?

    func recordBackupImport(url: URL, replacingExisting: Bool) {
        lastBackupURL = url
        lastReplacingExisting = replacingExisting
    }

    func recordDirectoryImport(url: URL) {
        lastDirectoryURL = url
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

    func testImportPickerModesExposeExpectedUTTypes() {
        XCTAssertEqual(PortfolioImportPickerMode.backupJSONOnly.allowedContentTypes, [.json])
        XCTAssertEqual(PortfolioImportPickerMode.backupOrFolder.allowedContentTypes, [.json, .folder])
    }

    // MARK: - PortfolioImportCoordinator Validation

    func testValidateValidBackupJSONEnablesMergeAndReplace() async {
        let backupURL = URL(fileURLWithPath: "/tmp/escapemint-backup-valid.json")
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
        let backupURL = URL(fileURLWithPath: "/tmp/escapemint-backup-corrupt.json")
        let coordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in throw MockImportError.unreadableBackup },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { _ in 0 },
                currentFundCount: { 1 }
            )
        )

        coordinator.pendingBackupImportURL = backupURL
        await coordinator.validateBackupImport(from: backupURL)

        XCTAssertTrue(coordinator.isShowingRestoreAlert)
        XCTAssertFalse(coordinator.canConfirmRestore)
        XCTAssertTrue(coordinator.pendingBackupCountFailed)
        XCTAssertNil(coordinator.pendingBackupFundCount)
        XCTAssertTrue(coordinator.restoreBackupMessage.contains("can't be read"))
    }

    func testValidateEmptyBackupJSONDisablesRestore() async {
        let backupURL = URL(fileURLWithPath: "/tmp/escapemint-backup-empty.json")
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
        let backupURL = URL(fileURLWithPath: "/tmp/escapemint-backup-stale.json")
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
        let backupURL = URL(fileURLWithPath: "/tmp/escapemint-backup.json")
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
        XCTAssertEqual(coordinator.statusMessage, "Merged 3 fund(s) from backup")

        await coordinator.performBackupImport(from: backupURL, mode: .replace)
        let replaceReplacing = await recorder.lastReplacingExisting
        XCTAssertEqual(replaceReplacing, true)
        XCTAssertEqual(coordinator.statusMessage, "Replaced data with 3 fund(s) from backup")
    }

    func testPerformDirectoryImportSuccessAndError() async {
        let recorder = MockImportRecorder()
        let folderURL = URL(fileURLWithPath: "/tmp/funds-folder", isDirectory: true)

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
        XCTAssertEqual(successCoordinator.statusMessage, "Imported 5 funds from folder")
        XCTAssertNil(successCoordinator.directoryImportErrorMessage)

        let failingCoordinator = PortfolioImportCoordinator(
            operations: .init(
                backupJSONFundCount: { _ in 0 },
                importFromBackupJSON: { _, _ in 0 },
                importFromDirectory: { _ in throw MockImportError.directoryFailed },
                currentFundCount: { 0 }
            )
        )

        await failingCoordinator.performDirectoryImport(from: folderURL)
        XCTAssertEqual(failingCoordinator.directoryImportErrorMessage, "No fund files found")
    }
}

import XCTest
@testable import EscapeMint

final class ICloudSyncMonitorTests: XCTestCase {
    @MainActor
    func testRecentLocalWriteDefersReconciliationUntilWindowEnds() {
        let writeDate = Date(timeIntervalSinceReferenceDate: 1_000)
        let notificationDate = writeDate.addingTimeInterval(2)

        let remaining = ICloudSyncMonitor.remainingWriteSuppressionInterval(
            lastWriteDate: writeDate,
            now: notificationDate,
            window: 5
        )

        XCTAssertEqual(remaining, 3, accuracy: 0.001)
    }

    @MainActor
    func testExpiredLocalWriteWindowAllowsImmediateReconciliation() {
        let writeDate = Date(timeIntervalSinceReferenceDate: 1_000)
        let afterWindow = writeDate.addingTimeInterval(5)

        let remaining = ICloudSyncMonitor.remainingWriteSuppressionInterval(
            lastWriteDate: writeDate,
            now: afterWindow,
            window: 5
        )

        XCTAssertEqual(remaining, 0)
    }

    @MainActor
    func testLaterLocalWriteExtendsDeferredReconciliation() {
        let firstWrite = Date(timeIntervalSinceReferenceDate: 1_000)
        let firstWake = firstWrite.addingTimeInterval(5)
        let laterWrite = firstWrite.addingTimeInterval(4)

        let remaining = ICloudSyncMonitor.remainingWriteSuppressionInterval(
            lastWriteDate: laterWrite,
            now: firstWake,
            window: 5
        )

        XCTAssertEqual(remaining, 4, accuracy: 0.001)
    }

    // MARK: - URL-to-fund-ID extraction

    func testFundIDExtractionNormalizesFundFilesAndICloudPlaceholders() {
        let dir = URL(filePath: "/tmp/test-icloud/Documents/funds", directoryHint: .isDirectory)
        let dirWithoutTrailingSlash = URL(filePath: "/tmp/test-icloud/Documents/funds", directoryHint: .notDirectory)

        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appending(path: "coinbase-btc.tsv", directoryHint: .notDirectory), in: dir),
            "coinbase-btc"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appending(path: "coinbase-btc.tsv", directoryHint: .notDirectory), in: dirWithoutTrailingSlash),
            "coinbase-btc"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appending(path: "coinbase-btc.json", directoryHint: .notDirectory), in: dir),
            "coinbase-btc"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appending(path: ".coinbase-btc.tsv.icloud", directoryHint: .notDirectory), in: dir),
            "coinbase-btc"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appending(path: ".robinhood-tqqq.json.icloud", directoryHint: .notDirectory), in: dir),
            "robinhood-tqqq"
        )
    }

    func testFundIDExtractionRejectsOutsideDirectoryNonFundAndUnsafeNames() {
        let dir = URL(filePath: "/tmp/test-icloud/Documents/funds", directoryHint: .isDirectory)
        let otherDir = URL(filePath: "/tmp/test-icloud/Documents/Backups", directoryHint: .isDirectory)

        XCTAssertNil(ICloudSyncMonitor.fundID(from: otherDir.appending(path: "coinbase-btc.tsv", directoryHint: .notDirectory), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appending(path: "subdir/coinbase-btc.tsv", directoryHint: .notDirectory), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appending(path: "notes.txt", directoryHint: .notDirectory), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appending(path: ".coinbase-btc.stage", directoryHint: .notDirectory), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appending(path: "..icloud", directoryHint: .notDirectory), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appending(path: ".tsv", directoryHint: .notDirectory), in: dir))
    }

    func testReloadScopeMapsTargetedFundsAndEscalatesUnattributedUpdates() {
        let dir = URL(filePath: "/tmp/test-icloud/Documents/funds", directoryHint: .isDirectory)
        let otherDir = URL(filePath: "/tmp/test-icloud/Documents/Backups", directoryHint: .isDirectory)

        XCTAssertEqual(
            ICloudSyncMonitor.reloadScope(
                for: [dir.appending(path: "coinbase-btc.tsv", directoryHint: .notDirectory)],
                in: dir
            ),
            .targeted(["coinbase-btc"])
        )
        XCTAssertEqual(
            ICloudSyncMonitor.reloadScope(
                for: [
                    dir.appending(path: ".coinbase-btc.tsv.icloud", directoryHint: .notDirectory),
                    dir.appending(path: "robinhood-tqqq.json", directoryHint: .notDirectory),
                    otherDir.appending(path: "backup.json", directoryHint: .notDirectory),
                ],
                in: dir
            ),
            .targeted(["coinbase-btc", "robinhood-tqqq"])
        )
        // Empty, nil URL, out-of-directory-only, or unmappable in-directory file escalates to full.
        XCTAssertEqual(ICloudSyncMonitor.reloadScope(for: [], in: dir), .full)
        XCTAssertEqual(ICloudSyncMonitor.reloadScope(for: [nil], in: dir), .full)
        XCTAssertEqual(
            ICloudSyncMonitor.reloadScope(
                for: [otherDir.appending(path: "backup.json", directoryHint: .notDirectory)],
                in: dir
            ),
            .full
        )
        XCTAssertEqual(
            ICloudSyncMonitor.reloadScope(
                for: [
                    dir.appending(path: "coinbase-btc.tsv", directoryHint: .notDirectory),
                    dir.appending(path: "unexpected.txt", directoryHint: .notDirectory),
                ],
                in: dir
            ),
            .full
        )
    }

    // MARK: - Startup gathering suppression

    func testGatheringSkipsRedundantReloadWhenStartupAlreadyLoadedAllGatheredFunds() {
        let dir = URL(filePath: "/tmp/test-icloud/Documents/funds", directoryHint: .isDirectory)
        let urls: [URL?] = [
            dir.appending(path: "coinbase-btc.json", directoryHint: .notDirectory),
            dir.appending(path: "coinbase-btc.tsv", directoryHint: .notDirectory),
            dir.appending(path: "robinhood-tqqq.json", directoryHint: .notDirectory),
            dir.appending(path: "robinhood-tqqq.tsv", directoryHint: .notDirectory),
        ]

        let shouldReload = ICloudSyncMonitor.shouldScheduleReloadAfterGathering(
            gatheredURLs: urls,
            in: dir,
            requestedDownloadCount: 0,
            isStoreLoaded: true,
            loadedFundIds: ["coinbase-btc", "robinhood-tqqq"],
            pendingFundIds: [],
            hasReadError: false
        )

        XCTAssertFalse(shouldReload)
    }

    func testGatheringSchedulesReloadWhenDownloadsRequestedOrFundsDifferOrPending() {
        let dir = URL(filePath: "/tmp/test-icloud/Documents/funds", directoryHint: .isDirectory)
        let urls: [URL?] = [
            dir.appending(path: "coinbase-btc.json", directoryHint: .notDirectory),
            dir.appending(path: "coinbase-btc.tsv", directoryHint: .notDirectory),
        ]

        // Not-downloaded file discovered during gathering.
        XCTAssertTrue(ICloudSyncMonitor.shouldScheduleReloadAfterGathering(
            gatheredURLs: urls, in: dir, requestedDownloadCount: 1,
            isStoreLoaded: true, loadedFundIds: ["coinbase-btc"], pendingFundIds: []
        ))
        // Extra remote fund missing from memory.
        XCTAssertTrue(ICloudSyncMonitor.shouldScheduleReloadAfterGathering(
            gatheredURLs: urls + [dir.appending(path: "new-fund.json", directoryHint: .notDirectory)],
            in: dir, requestedDownloadCount: 0,
            isStoreLoaded: true, loadedFundIds: ["coinbase-btc"], pendingFundIds: []
        ))
        // Startup had pending/unavailable IDs.
        XCTAssertTrue(ICloudSyncMonitor.shouldScheduleReloadAfterGathering(
            gatheredURLs: urls, in: dir, requestedDownloadCount: 0,
            isStoreLoaded: true, loadedFundIds: ["coinbase-btc"], pendingFundIds: ["pending-fund"]
        ))
        // Store not loaded yet or had a read error.
        XCTAssertTrue(ICloudSyncMonitor.shouldScheduleReloadAfterGathering(
            gatheredURLs: urls, in: dir, requestedDownloadCount: 0,
            isStoreLoaded: false, loadedFundIds: ["coinbase-btc"], pendingFundIds: []
        ))
        XCTAssertTrue(ICloudSyncMonitor.shouldScheduleReloadAfterGathering(
            gatheredURLs: urls, in: dir, requestedDownloadCount: 0,
            isStoreLoaded: true, loadedFundIds: ["coinbase-btc"], pendingFundIds: [], hasReadError: true
        ))
    }

    // MARK: - Monitoring startup error & retry

    @MainActor
    func testStartMonitoringSetsErrorOnFailureAndClearsOnRetrySuccess() {
        var shouldStart = false
        let monitor = ICloudSyncMonitor(
            isICloudEnabled: { true },
            startQuery: { _ in shouldStart }
        )

        monitor.startMonitoring()
        XCTAssertNotNil(monitor.monitoringError, "Failed metadataQuery.start() must publish an error")

        shouldStart = true
        monitor.retryMonitoring()
        XCTAssertNil(monitor.monitoringError, "Successful retry must clear monitoringError")

        monitor.stopMonitoring()
    }

    // MARK: - Manual sync status feedback

    func testManualSyncStatusMessagePrioritizesErrorsAndPendingState() {
        XCTAssertEqual(
            ICloudSyncMonitor.manualSyncStatusMessage(
                readError: "Couldn't read iCloud Drive",
                unreadableFundCount: 2,
                pendingFundCount: 3,
                isICloud: true
            ),
            "Couldn't read iCloud Drive"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.manualSyncStatusMessage(
                readError: nil,
                unreadableFundCount: 1,
                pendingFundCount: 2,
                isICloud: true
            ),
            "Some fund files are damaged and couldn’t be read. See the dashboard for their names."
        )
        XCTAssertEqual(
            ICloudSyncMonitor.manualSyncStatusMessage(
                readError: nil,
                unreadableFundCount: 0,
                pendingFundCount: 1,
                isICloud: true
            ),
            "Some files are still unavailable. Sync again after they download."
        )
        XCTAssertEqual(
            ICloudSyncMonitor.manualSyncStatusMessage(
                readError: nil,
                unreadableFundCount: 0,
                pendingFundCount: 0,
                isICloud: true
            ),
            "Portfolio refreshed from iCloud Drive"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.manualSyncStatusMessage(
                readError: nil,
                unreadableFundCount: 0,
                pendingFundCount: 0,
                isICloud: false
            ),
            "Portfolio refreshed"
        )
    }
}

@MainActor
private final class ReloadGate {
    private(set) var runs = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func reload() async {
        runs += 1
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Finishes the oldest suspended reload.
    func releaseNext() {
        waiters.removeFirst().resume()
    }
}

@MainActor
final class ReloadCoalescerTests: XCTestCase {
    /// Lets queued tasks run until they block on the gate.
    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }

    func testRequestWithNoReloadRunningTriggersExactlyOneReload() async {
        let gate = ReloadGate()
        let coalescer = ReloadCoalescer { await gate.reload() }

        let request = Task { await coalescer.request() }
        await settle()
        XCTAssertEqual(gate.runs, 1)
        XCTAssertTrue(coalescer.isBusy)

        gate.releaseNext()
        await request.value
        XCTAssertEqual(gate.runs, 1)
        XCTAssertFalse(coalescer.isBusy)
    }

    func testRequestsDuringInFlightReloadProduceExactlyOneFollowUp() async {
        let gate = ReloadGate()
        let coalescer = ReloadCoalescer { await gate.reload() }

        let first = Task { await coalescer.request() }
        await settle()
        XCTAssertEqual(gate.runs, 1)

        let second = Task { await coalescer.request() }
        let third = Task { await coalescer.request() }
        await settle()
        // Still only the first reload; nothing runs concurrently.
        XCTAssertEqual(gate.runs, 1)

        gate.releaseNext()
        await settle()
        XCTAssertEqual(gate.runs, 2, "two queued requests should collapse into one follow-up")

        gate.releaseNext()
        await first.value
        await second.value
        await third.value
        XCTAssertEqual(gate.runs, 2)
        XCTAssertFalse(coalescer.isBusy)
    }

    func testBusyStaysTrueUntilFollowUpFinishes() async {
        let gate = ReloadGate()
        let coalescer = ReloadCoalescer { await gate.reload() }

        let first = Task { await coalescer.request() }
        await settle()
        let queued = Task { await coalescer.request() }
        await settle()

        gate.releaseNext()
        await settle()
        XCTAssertEqual(gate.runs, 2)
        XCTAssertTrue(coalescer.isBusy, "follow-up is still running")

        gate.releaseNext()
        await first.value
        await queued.value
        XCTAssertFalse(coalescer.isBusy)
    }

    func testTargetedRequestsMergeIntoUnionFollowUp() async {
        var observedScopes: [ReloadScope] = []
        let gate = ReloadGate()
        let coalescer = ReloadCoalescer { scope in
            observedScopes.append(scope)
            await gate.reload()
        }

        let first = Task { await coalescer.request(.targeted(["fund-a"])) }
        await settle()
        XCTAssertEqual(observedScopes, [.targeted(["fund-a"])])

        let second = Task { await coalescer.request(.targeted(["fund-b"])) }
        let third = Task { await coalescer.request(.targeted(["fund-c"])) }
        await settle()
        XCTAssertEqual(observedScopes.count, 1)

        gate.releaseNext()
        await settle()
        XCTAssertEqual(observedScopes, [.targeted(["fund-a"]), .targeted(["fund-b", "fund-c"])])

        gate.releaseNext()
        await first.value
        await second.value
        await third.value
        XCTAssertFalse(coalescer.isBusy)
    }

    func testTargetedAndFullRequestsEscalateToFullReload() async {
        var observedScopes: [ReloadScope] = []
        let gate = ReloadGate()
        let coalescer = ReloadCoalescer { scope in
            observedScopes.append(scope)
            await gate.reload()
        }

        let first = Task { await coalescer.request(.targeted(["fund-a"])) }
        await settle()

        let targeted = Task { await coalescer.request(.targeted(["fund-b"])) }
        let full = Task { await coalescer.request(.full) }
        let anotherTargeted = Task { await coalescer.request(.targeted(["fund-c"])) }
        await settle()

        gate.releaseNext()
        await settle()
        XCTAssertEqual(observedScopes, [.targeted(["fund-a"]), .full])

        gate.releaseNext()
        await first.value
        await targeted.value
        await full.value
        await anotherTargeted.value
        XCTAssertFalse(coalescer.isBusy)
    }

    func testEmptyTargetedRequestEscalatesToFullReload() async {
        var observedScopes: [ReloadScope] = []
        let coalescer = ReloadCoalescer { scope in
            observedScopes.append(scope)
        }

        await coalescer.request(.targeted([]))
        XCTAssertEqual(observedScopes, [.full])
    }
}

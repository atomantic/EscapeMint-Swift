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
        let dir = URL(fileURLWithPath: "/tmp/test-icloud/Documents/funds", isDirectory: true)

        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appendingPathComponent("coinbase-btc.tsv"), in: dir),
            "coinbase-btc"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appendingPathComponent("coinbase-btc.json"), in: dir),
            "coinbase-btc"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appendingPathComponent(".coinbase-btc.tsv.icloud"), in: dir),
            "coinbase-btc"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.fundID(from: dir.appendingPathComponent(".robinhood-tqqq.json.icloud"), in: dir),
            "robinhood-tqqq"
        )
    }

    func testFundIDExtractionRejectsOutsideDirectoryNonFundAndUnsafeNames() {
        let dir = URL(fileURLWithPath: "/tmp/test-icloud/Documents/funds", isDirectory: true)
        let otherDir = URL(fileURLWithPath: "/tmp/test-icloud/Documents/Backups", isDirectory: true)

        XCTAssertNil(ICloudSyncMonitor.fundID(from: otherDir.appendingPathComponent("coinbase-btc.tsv"), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appendingPathComponent("subdir/coinbase-btc.tsv"), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appendingPathComponent("notes.txt"), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appendingPathComponent(".coinbase-btc.stage"), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appendingPathComponent("..icloud"), in: dir))
        XCTAssertNil(ICloudSyncMonitor.fundID(from: dir.appendingPathComponent(".tsv"), in: dir))
    }

    func testReloadScopeMapsTargetedFundsAndEscalatesUnattributedUpdates() {
        let dir = URL(fileURLWithPath: "/tmp/test-icloud/Documents/funds", isDirectory: true)
        let otherDir = URL(fileURLWithPath: "/tmp/test-icloud/Documents/Backups", isDirectory: true)

        XCTAssertEqual(
            ICloudSyncMonitor.reloadScope(
                for: [dir.appendingPathComponent("coinbase-btc.tsv")],
                in: dir
            ),
            .targeted(["coinbase-btc"])
        )
        XCTAssertEqual(
            ICloudSyncMonitor.reloadScope(
                for: [
                    dir.appendingPathComponent(".coinbase-btc.tsv.icloud"),
                    dir.appendingPathComponent("robinhood-tqqq.json"),
                    otherDir.appendingPathComponent("backup.json"),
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
                for: [otherDir.appendingPathComponent("backup.json")],
                in: dir
            ),
            .full
        )
        XCTAssertEqual(
            ICloudSyncMonitor.reloadScope(
                for: [
                    dir.appendingPathComponent("coinbase-btc.tsv"),
                    dir.appendingPathComponent("unexpected.txt"),
                ],
                in: dir
            ),
            .full
        )
    }

    // MARK: - Startup gathering suppression

    func testGatheringSkipsRedundantReloadWhenStartupAlreadyLoadedAllGatheredFunds() {
        let dir = URL(fileURLWithPath: "/tmp/test-icloud/Documents/funds", isDirectory: true)
        let urls: [URL?] = [
            dir.appendingPathComponent("coinbase-btc.json"),
            dir.appendingPathComponent("coinbase-btc.tsv"),
            dir.appendingPathComponent("robinhood-tqqq.json"),
            dir.appendingPathComponent("robinhood-tqqq.tsv"),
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
        let dir = URL(fileURLWithPath: "/tmp/test-icloud/Documents/funds", isDirectory: true)
        let urls: [URL?] = [
            dir.appendingPathComponent("coinbase-btc.json"),
            dir.appendingPathComponent("coinbase-btc.tsv"),
        ]

        // Not-downloaded file discovered during gathering.
        XCTAssertTrue(ICloudSyncMonitor.shouldScheduleReloadAfterGathering(
            gatheredURLs: urls, in: dir, requestedDownloadCount: 1,
            isStoreLoaded: true, loadedFundIds: ["coinbase-btc"], pendingFundIds: []
        ))
        // Extra remote fund missing from memory.
        XCTAssertTrue(ICloudSyncMonitor.shouldScheduleReloadAfterGathering(
            gatheredURLs: urls + [dir.appendingPathComponent("new-fund.json")],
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

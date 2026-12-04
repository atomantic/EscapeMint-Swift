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
}

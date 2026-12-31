import XCTest
import Observation
import os
@testable import EscapeMint

/// Proves the `FundStoreProtocol` seam added in issue #72: `FundDataStore` can be
/// driven against an in-memory fake instead of the real `FundStore.shared`
/// singleton, so its load / mutation / persist orchestration is unit-testable
/// without touching the filesystem or iCloud.
///
/// `FakeFundStore` keeps funds in a lock-guarded dictionary (it must be `Sendable`
/// because `FundDataStore` is `@MainActor` and captures the store in the detached
/// load tasks). It records each persistence call so the tests can assert the store
/// actually delegated the write, not just that in-memory state changed.
@MainActor
final class FundDataStoreInjectionTests: XCTestCase {

    /// Coordinates a single forced suspension after detached recompute work has
    /// completed but before its snapshot may be applied on the main actor.
    private actor RecomputeGate {
        private var hasPaused = false
        private var released = false
        private var callCount = 0
        private var callWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private var releaseWaiter: CheckedContinuation<Void, Never>?

        func pauseOnce() async {
            callCount += 1
            let ready = callWaiters.filter { callCount >= $0.count }
            callWaiters.removeAll { callCount >= $0.count }
            for waiter in ready { waiter.continuation.resume() }
            guard !hasPaused else { return }
            hasPaused = true
            guard !released else { return }
            await withCheckedContinuation { releaseWaiter = $0 }
        }

        func waitForCalls(_ expectedCount: Int) async {
            if callCount >= expectedCount { return }
            await withCheckedContinuation { callWaiters.append((expectedCount, $0)) }
        }

        func release() {
            released = true
            releaseWaiter?.resume()
            releaseWaiter = nil
        }
    }

    /// Holds a persistence operation while a later replacement attempts to
    /// enter the same serialized storage boundary.
    private actor BatchPersistenceGate {
        private var isHeld = false
        private var isReleased = false
        private var replacementAttempted = false
        private var heldWaiters: [CheckedContinuation<Void, Never>] = []
        private var replacementWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseWaiter: CheckedContinuation<Void, Never>?

        func hold() async {
            isHeld = true
            let waiters = heldWaiters
            heldWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            guard !isReleased else { return }
            await withCheckedContinuation { releaseWaiter = $0 }
        }

        func waitUntilHeld() async {
            if isHeld { return }
            await withCheckedContinuation { heldWaiters.append($0) }
        }

        func noteReplacementAttempted() {
            replacementAttempted = true
            let waiters = replacementWaiters
            replacementWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }

        func waitForReplacementAttempt() async {
            if replacementAttempted { return }
            await withCheckedContinuation { replacementWaiters.append($0) }
        }

        func release() {
            isReleased = true
            releaseWaiter?.resume()
            releaseWaiter = nil
        }
    }

    func testFailedRenameRestoresTheFundInMemory() async {
        let config = FundConfig(fund_type: .stock, status: .active)
        let fund = FundData(platform: "p", ticker: "old", config: config,
                            entries: [FundEntry(date: "2025-01-01", value: 10)])
        let fake = FakeFundStore(seed: [fund], failRenames: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let renamed = await store.renameFund(from: fund.id, platform: "p", ticker: "new", config: config)

        XCTAssertFalse(renamed)
        XCTAssertEqual(store.funds.map(\.ticker), ["old"])
        XCTAssertEqual(store.summary(byId: fund.id)?.fund.ticker, "old")
        XCTAssertNotNil(store.lastDiskWriteError)
    }

    func testFailedRenameRestoresTheFundWhenAnotherSaveLandsAndRereadFails() async {
        let config = FundConfig(fund_type: .stock, status: .active)
        let fund = FundData(platform: "p", ticker: "old", config: config,
                            entries: [FundEntry(date: "2025-01-01", value: 10)])
        let gate = BatchPersistenceGate()
        let store = FundDataStore(store: FakeFundStore(seed: [fund], failRenames: true, renameGate: gate))
        await store.loadIfNeeded()

        let rename = Task { await store.renameFund(from: fund.id, platform: "p", ticker: "new", config: config) }
        await gate.waitUntilHeld()
        await store.addFund(FundData(platform: "p", ticker: "other", config: config, entries: []))
        // The source name stays taken until the rename is known to have been saved.
        let reused = await store.addFunds([FundData(platform: "p", ticker: "old", config: config, entries: [])])
        XCTAssertFalse(reused)
        XCTAssertNotNil(store.renameConflict(oldId: "p-other", platform: "p", ticker: "old"))
        await gate.release()
        let renamed = await rename.value

        XCTAssertFalse(renamed)
        XCTAssertEqual(store.funds.map(\.ticker).sorted(), ["old", "other"])
        XCTAssertEqual(store.summary(byId: fund.id)?.fund.ticker, "old")
    }

    func testDelayedDiskRenameKeepsOriginalFundInMemoryUntilPersistenceSucceeds() async {
        var config = FundConfig(fund_type: .stock, status: .active)
        config.fund_id = "p-old"
        let fund = FundData(platform: "p", ticker: "old", config: config,
                            entries: [FundEntry(date: "2025-01-01", value: 100)])
        var renamedConfig = config
        renamedConfig.fund_id = "p-new"
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], renameGate: gate, failDirectoryReadsOnRenameGate: false)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let rename = Task { await store.renameFund(from: "p-old", platform: "p", ticker: "new", config: renamedConfig) }
        await gate.waitUntilHeld()

        // Original ID stays in memory and summaries while disk write is in flight.
        XCTAssertNotNil(store.fund(byId: "p-old"))
        XCTAssertNotNil(store.summary(byId: "p-old"))
        XCTAssertNil(store.fund(byId: "p-new"))
        XCTAssertTrue(store.isRenaming(fundId: "p-old"))
        XCTAssertTrue(store.isRenaming(fundId: "p-new"))

        // Both source and target identities are reserved against concurrent edits.
        let addedOld = await store.addFunds([FundData(platform: "p", ticker: "old", config: config, entries: [])])
        let addedNew = await store.addFunds([FundData(platform: "p", ticker: "new", config: config, entries: [])])
        XCTAssertFalse(addedOld)
        XCTAssertFalse(addedNew)
        XCTAssertNotNil(store.renameConflict(oldId: "p-other", platform: "p", ticker: "old"))
        XCTAssertNotNil(store.renameConflict(oldId: "p-other", platform: "p", ticker: "new"))
        // The fund's own EditFundView validation must not report a self-conflict while saving.
        XCTAssertNil(store.renameConflict(oldId: "p-old", platform: "p", ticker: "new"))

        await gate.release()
        let ok = await rename.value

        XCTAssertTrue(ok)
        XCTAssertFalse(store.isRenaming(fundId: "p-old"))
        XCTAssertFalse(store.isRenaming(fundId: "p-new"))
        XCTAssertNil(store.fund(byId: "p-old"))
        XCTAssertEqual(store.fund(byId: "p-new")?.ticker, "new")
        XCTAssertEqual(store.summary(byId: "p-new")?.fund.ticker, "new")
    }

    func testDelayedDiskRenameFailureKeepsOriginalFundAndRetainsDiskError() async {
        var config = FundConfig(fund_type: .stock, status: .active)
        config.fund_id = "p-old"
        let fund = FundData(platform: "p", ticker: "old", config: config,
                            entries: [FundEntry(date: "2025-01-01", value: 100)])
        var renamedConfig = config
        renamedConfig.fund_id = "p-new"
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], failRenames: true, renameGate: gate, failDirectoryReadsOnRenameGate: false)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let rename = Task { await store.renameFund(from: "p-old", platform: "p", ticker: "new", config: renamedConfig) }
        await gate.waitUntilHeld()

        XCTAssertNotNil(store.fund(byId: "p-old"))
        XCTAssertNotNil(store.summary(byId: "p-old"))
        XCTAssertTrue(store.isRenaming(fundId: "p-old"))

        await gate.release()
        let ok = await rename.value

        XCTAssertFalse(ok)
        XCTAssertFalse(store.isRenaming(fundId: "p-old"))
        XCTAssertNotNil(store.fund(byId: "p-old"))
        XCTAssertEqual(store.summary(byId: "p-old")?.fund.ticker, "old")
        XCTAssertNil(store.fund(byId: "p-new"))
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertTrue(store.hasSyncedSummaries)
    }

    func testConcurrentEntryAppendedDuringDelayedRenameIsPreserved() async {
        var config = FundConfig(fund_type: .stock, status: .active)
        config.fund_id = "p-old"
        let firstEntry = FundEntry(date: "2025-01-01", value: 100)
        let concurrentEntry = FundEntry(date: "2025-01-08", value: 150)
        let fund = FundData(platform: "p", ticker: "old", config: config, entries: [firstEntry])
        var renamedConfig = config
        renamedConfig.fund_id = "p-new"
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], renameGate: gate, failDirectoryReadsOnRenameGate: false)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let rename = Task { await store.renameFund(from: "p-old", platform: "p", ticker: "new", config: renamedConfig) }
        await gate.waitUntilHeld()

        // While disk rename is in flight, a concurrent entry lands on the original fund ID.
        let appended = await store.appendEntry(fundId: "p-old", entry: concurrentEntry)
        XCTAssertTrue(appended)

        await gate.release()
        let ok = await rename.value

        XCTAssertTrue(ok)
        XCTAssertNil(store.fund(byId: "p-old"))
        XCTAssertEqual(store.fund(byId: "p-new")?.entries.map(\.date), ["2025-01-01", "2025-01-08"])
        XCTAssertEqual(store.summary(byId: "p-new")?.fund.entries.count, 2)
        XCTAssertEqual(fake.storedFund("p-new")?.entries.map(\.date), ["2025-01-01", "2025-01-08"])
    }

    func testBatchPlatformRenameDefersCommitUntilDiskWriteCompletes() async {
        let config = FundConfig(fund_type: .stock, status: .active)
        let fundA = FundData(platform: "oldplat", ticker: "aaa", config: config,
                             entries: [FundEntry(date: "2025-01-01", value: 100)])
        let fundB = FundData(platform: "oldplat", ticker: "bbb", config: config,
                             entries: [FundEntry(date: "2025-01-01", value: 200)])
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fundA, fundB], renameGate: gate, failDirectoryReadsOnRenameGate: false)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let renames = [
            FundDataStore.FundRename(oldId: fundA.id, platform: "newplat", ticker: fundA.ticker, config: fundA.config),
            FundDataStore.FundRename(oldId: fundB.id, platform: "newplat", ticker: fundB.ticker, config: fundB.config)
        ]
        let revisionBefore = store.revision
        let task = Task { await store.renameFunds(renames) }
        await gate.waitUntilHeld()

        XCTAssertEqual(Set(store.funds.map(\.platform)), ["oldplat"])
        XCTAssertTrue(store.isRenaming(fundId: fundA.id))
        XCTAssertTrue(store.isRenaming(fundId: fundB.id))

        await gate.release()
        let ok = await task.value

        XCTAssertTrue(ok)
        XCTAssertEqual(Set(store.funds.map(\.platform)), ["newplat"])
        XCTAssertEqual(store.revision, revisionBefore + 1, "Batch rename must commit in a single recompute pass")
        XCTAssertFalse(store.isRenaming(fundId: fundA.id))
        XCTAssertFalse(store.isRenaming(fundId: fundB.id))
    }

    func testSameIDOrdinaryRenameBlocksConcurrentConfigStatusAndDelete() async {
        var closedConfig = FundConfig(fund_type: .stock, status: .closed)
        closedConfig.target_apy = 0.12
        let fund = FundData(platform: "p", ticker: "old", config: closedConfig,
                            entries: [FundEntry(date: "2025-01-01", value: 100)])
        var renameConfig = closedConfig
        renameConfig.target_apy = 0.25
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], renameGate: gate, failDirectoryReadsOnRenameGate: false)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Ordinary rename preserves stable fund_id ("p-old") while changing ticker to "new".
        let rename = Task { await store.renameFund(from: fund.id, platform: "p", ticker: "new", config: renameConfig) }
        await gate.waitUntilHeld()

        XCTAssertTrue(store.isRenaming(fundId: fund.id))
        XCTAssertTrue(store.isRenaming(platform: "p"))

        // Concurrent config update on the same stable ID must be rejected while rename is in flight.
        var competingConfig = closedConfig
        competingConfig.target_apy = 0.99
        let configOk = await store.updateConfig(fundId: fund.id, config: competingConfig)
        XCTAssertFalse(configOk)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.target_apy, 0.12)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.target_apy, 0.12)

        // Concurrent status transition on the same stable ID must be rejected while rename is in flight.
        let statusOk = await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active)
        XCTAssertFalse(statusOk)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .closed)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .closed)

        // Concurrent fund and platform deletions must be rejected while rename is in flight.
        let deleteFundOk = await store.deleteFund(id: fund.id)
        XCTAssertFalse(deleteFundOk)
        XCTAssertNotNil(store.fund(byId: fund.id))
        XCTAssertNotNil(fake.storedFund(fund.id))

        let deletePlatformOk = await store.deletePlatform(named: "p")
        XCTAssertFalse(deletePlatformOk)
        XCTAssertNotNil(store.fund(byId: fund.id))
        XCTAssertNotNil(fake.storedFund(fund.id))

        await gate.release()
        let renameOk = await rename.value

        XCTAssertTrue(renameOk)
        XCTAssertFalse(store.isRenaming(fundId: fund.id))
        XCTAssertFalse(store.isRenaming(platform: "p"))
        XCTAssertEqual(store.fund(byId: fund.id)?.ticker, "new")
        XCTAssertEqual(store.fund(byId: fund.id)?.config.target_apy, 0.25)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .closed)
        XCTAssertEqual(fake.storedFund(fund.id)?.ticker, "new")
        XCTAssertEqual(fake.storedFund(fund.id)?.config.target_apy, 0.25)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .closed)

        // Once the rename settles, status transitions are admitted normally.
        let reopenedAfterRename = await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active)
        XCTAssertTrue(reopenedAfterRename)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .active)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .active)
    }

    func testSameIDOrdinaryRenamePreservesConcurrentEntryOnSuccessAndRollback() async {
        let config = FundConfig(fund_type: .stock, status: .active)
        let firstEntry = FundEntry(date: "2025-01-01", value: 100)
        let concurrentEntry = FundEntry(date: "2025-01-08", value: 150)

        // Success path: ordinary same-ID rename preserves concurrent entry in memory and on disk.
        let fundSuccess = FundData(platform: "p", ticker: "old", config: config, entries: [firstEntry])
        let successGate = BatchPersistenceGate()
        let fakeSuccess = FakeFundStore(seed: [fundSuccess], renameGate: successGate, failDirectoryReadsOnRenameGate: false)
        let storeSuccess = FundDataStore(store: fakeSuccess)
        await storeSuccess.loadIfNeeded()

        let renameSuccess = Task {
            await storeSuccess.renameFund(from: fundSuccess.id, platform: "p", ticker: "new", config: config)
        }
        await successGate.waitUntilHeld()
        let appendedSuccess = await storeSuccess.appendEntry(fundId: fundSuccess.id, entry: concurrentEntry)
        XCTAssertTrue(appendedSuccess)
        await successGate.release()
        let ok = await renameSuccess.value

        XCTAssertTrue(ok)
        XCTAssertEqual(storeSuccess.fund(byId: fundSuccess.id)?.ticker, "new")
        XCTAssertEqual(storeSuccess.fund(byId: fundSuccess.id)?.entries.map(\.date), ["2025-01-01", "2025-01-08"])
        XCTAssertEqual(fakeSuccess.storedFund(fundSuccess.id)?.ticker, "new")
        XCTAssertEqual(fakeSuccess.storedFund(fundSuccess.id)?.entries.map(\.date), ["2025-01-01", "2025-01-08"])

        // Rollback path: failed ordinary same-ID rename keeps original ticker and concurrent entry.
        let fundFail = FundData(platform: "p", ticker: "old", config: config, entries: [firstEntry])
        let failGate = BatchPersistenceGate()
        let fakeFail = FakeFundStore(seed: [fundFail], failRenames: true, renameGate: failGate, failDirectoryReadsOnRenameGate: false)
        let storeFail = FundDataStore(store: fakeFail)
        await storeFail.loadIfNeeded()

        let renameFail = Task {
            await storeFail.renameFund(from: fundFail.id, platform: "p", ticker: "new", config: config)
        }
        await failGate.waitUntilHeld()
        let appendedFail = await storeFail.appendEntry(fundId: fundFail.id, entry: concurrentEntry)
        XCTAssertTrue(appendedFail)
        await failGate.release()
        let failedOk = await renameFail.value

        XCTAssertFalse(failedOk)
        XCTAssertEqual(storeFail.lastDiskWriteSeverity, .error)
        XCTAssertEqual(storeFail.fund(byId: fundFail.id)?.ticker, "old")
        XCTAssertEqual(storeFail.fund(byId: fundFail.id)?.entries.map(\.date), ["2025-01-01", "2025-01-08"])
        XCTAssertEqual(fakeFail.storedFund(fundFail.id)?.ticker, "old")
        XCTAssertEqual(fakeFail.storedFund(fundFail.id)?.entries.map(\.date), ["2025-01-01", "2025-01-08"])
    }

    func testChangedIDDelayedRenameBlocksConcurrentDelete() async {
        var config = FundConfig(fund_type: .stock, status: .active)
        config.fund_id = "p-old"
        let fund = FundData(platform: "p", ticker: "old", config: config,
                            entries: [FundEntry(date: "2025-01-01", value: 100)])
        var renamedConfig = config
        renamedConfig.fund_id = "p-new"
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], renameGate: gate, failDirectoryReadsOnRenameGate: false)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let rename = Task { await store.renameFund(from: "p-old", platform: "p", ticker: "new", config: renamedConfig) }
        await gate.waitUntilHeld()

        let deletedOld = await store.deleteFund(id: "p-old")
        let deletedNew = await store.deleteFund(id: "p-new")
        XCTAssertFalse(deletedOld)
        XCTAssertFalse(deletedNew)
        XCTAssertNotNil(store.fund(byId: "p-old"))
        XCTAssertNotNil(fake.storedFund("p-old"))

        await gate.release()
        let ok = await rename.value

        XCTAssertTrue(ok)
        XCTAssertNil(store.fund(byId: "p-old"))
        XCTAssertEqual(store.fund(byId: "p-new")?.ticker, "new")
        XCTAssertNil(fake.storedFund("p-old"))
        XCTAssertEqual(fake.storedFund("p-new")?.ticker, "new")
    }

    func testInFlightStatusUpdateBlocksConcurrentRenameAndCommitsCleanly() async {
        let closedConfig = FundConfig(fund_type: .stock, status: .closed)
        let fund = FundData(platform: "p", ticker: "old", config: closedConfig,
                            entries: [FundEntry(date: "2025-01-01", value: 100)])
        let statusGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], statusUpdateGate: statusGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let reopen = Task { await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active) }
        await statusGate.waitUntilHeld()

        let renameOk = await store.renameFund(from: fund.id, platform: "p", ticker: "new", config: closedConfig)
        XCTAssertFalse(renameOk)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        XCTAssertEqual(store.fund(byId: fund.id)?.ticker, "old")

        await statusGate.release()
        let reopenOk = await reopen.value

        XCTAssertTrue(reopenOk)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .active)
        XCTAssertEqual(store.fund(byId: fund.id)?.ticker, "old")
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .active)
        XCTAssertEqual(fake.storedFund(fund.id)?.ticker, "old")
    }

    /// Minimal `FundStoreProtocol` fake backed by an in-memory `[id: FundData]` map.
    private final class FakeFundStore: FundStoreProtocol, @unchecked Sendable {
        private struct State {
            var funds: [String: FundData] = [:]
            var writeCount = 0
            var batchWriteCount = 0
            var readAllCount = 0
            var targetedReadCalls = 0
            var targetedReadIds: [Set<String>] = []
            var appendCount = 0
            var singleAppendCallCount = 0
            var batchAppendCallCount = 0
            var singleReplaceCallCount = 0
            var batchReplaceCallCount = 0
            var deleteCount = 0
            var backupCount = 0
            var batchInFlight = false
            var batchWaiters: [CheckedContinuation<Void, Never>] = []
            var downloadRequests = 0
            var activeEntryReads = 0
            var peakEntryReads = 0
            var entryReadCount = 0
            var dataStatsCallCount = 0
            var testFundCountCallCount = 0
            var unreadableEntryIds: Set<String> = []
            var cloudEnabled = false
            var failDirectoryReads = false
            var directoryReadGates: [BatchPersistenceGate] = []
            var failConfigUpdatesOverride: Bool?
            var failAppendEntries = false
            var failAppendEntriesAtIndex: Int?
            var failReplaceEntries = false
            var failDeletes = false
            var failHistoryCacheUpdates = false
            /// Ordered log of storage calls, so tests can assert that resolution
            /// completes before anything reads or writes fund files.
            var events: [String] = []
        }
        private let lock = OSAllocatedUnfairLock(initialState: State())
        private let batchPersistenceGate: BatchPersistenceGate?
        private let writePersistenceGate: BatchPersistenceGate?
        private let resolveGate: BatchPersistenceGate?
        private let dataStatsGate: BatchPersistenceGate?
        let failRenames: Bool
        let failConfigUpdates: Bool
        let failDeletes: Bool
        /// Holds a rename, and optionally makes every later directory read fail.
        let renameGate: BatchPersistenceGate?
        let failDirectoryReadsOnRenameGate: Bool
        let configUpdateGate: BatchPersistenceGate?
        let statusUpdateGate: BatchPersistenceGate?
        let postStatusWriteGate: BatchPersistenceGate?
        let preDeleteGate: BatchPersistenceGate?
        let postDeleteGate: BatchPersistenceGate?
        let readGate: DispatchSemaphore?
        let downloadRequested: XCTestExpectation?
        let entryReadDelay: TimeInterval

        init(seed: [FundData] = [], batchPersistenceGate: BatchPersistenceGate? = nil,
             writePersistenceGate: BatchPersistenceGate? = nil,
             resolveGate: BatchPersistenceGate? = nil,
             dataStatsGate: BatchPersistenceGate? = nil,
             cloudEnabled: Bool = false, readGate: DispatchSemaphore? = nil,
             downloadRequested: XCTestExpectation? = nil, failRenames: Bool = false,
             renameGate: BatchPersistenceGate? = nil,
             failDirectoryReadsOnRenameGate: Bool = true,
             failConfigUpdates: Bool = false,
             failDeletes: Bool = false,
             configUpdateGate: BatchPersistenceGate? = nil,
             statusUpdateGate: BatchPersistenceGate? = nil,
             postStatusWriteGate: BatchPersistenceGate? = nil,
             preDeleteGate: BatchPersistenceGate? = nil,
             postDeleteGate: BatchPersistenceGate? = nil,
             entryReadDelay: TimeInterval = 0,
             unreadableEntryIds: Set<String> = []) {
            self.failRenames = failRenames
            self.failConfigUpdates = failConfigUpdates
            self.failDeletes = failDeletes
            self.renameGate = renameGate
            self.failDirectoryReadsOnRenameGate = failDirectoryReadsOnRenameGate
            self.configUpdateGate = configUpdateGate
            self.statusUpdateGate = statusUpdateGate
            self.postStatusWriteGate = postStatusWriteGate
            self.preDeleteGate = preDeleteGate
            self.postDeleteGate = postDeleteGate
            self.batchPersistenceGate = batchPersistenceGate
            self.writePersistenceGate = writePersistenceGate
            self.resolveGate = resolveGate
            self.dataStatsGate = dataStatsGate
            self.readGate = readGate
            self.downloadRequested = downloadRequested
            self.entryReadDelay = entryReadDelay
            lock.withLock { state in
                for fund in seed { state.funds[fund.id] = fund }
                state.unreadableEntryIds = unreadableEntryIds
                state.cloudEnabled = cloudEnabled
            }
        }

        // Inspection helpers for assertions.
        var writeCount: Int { lock.withLock { $0.writeCount } }
        var batchWriteCount: Int { lock.withLock { $0.batchWriteCount } }
        var readAllCount: Int { lock.withLock { $0.readAllCount } }
        var targetedReadCalls: Int { lock.withLock { $0.targetedReadCalls } }
        var targetedReadIds: [Set<String>] { lock.withLock { $0.targetedReadIds } }
        var appendCount: Int { lock.withLock { $0.appendCount } }
        var singleAppendCallCount: Int { lock.withLock { $0.singleAppendCallCount } }
        var batchAppendCallCount: Int { lock.withLock { $0.batchAppendCallCount } }
        var singleReplaceCallCount: Int { lock.withLock { $0.singleReplaceCallCount } }
        var batchReplaceCallCount: Int { lock.withLock { $0.batchReplaceCallCount } }
        var deleteCount: Int { lock.withLock { $0.deleteCount } }
        var backupCount: Int { lock.withLock { $0.backupCount } }
        var downloadRequests: Int { lock.withLock { $0.downloadRequests } }
        var activeEntryReads: Int { lock.withLock { $0.activeEntryReads } }
        var peakEntryReads: Int { lock.withLock { $0.peakEntryReads } }
        var entryReadCount: Int { lock.withLock { $0.entryReadCount } }
        var dataStatsCallCount: Int { lock.withLock { $0.dataStatsCallCount } }
        var testFundCountCallCount: Int { lock.withLock { $0.testFundCountCallCount } }
        var events: [String] { lock.withLock { $0.events } }
        func storedFund(_ id: String) -> FundData? { lock.withLock { $0.funds[id] } }
        /// Simulate an edit made elsewhere (another device) by overwriting a stored fund.
        func overwriteStoredFund(_ fund: FundData) { lock.withLock { $0.funds[fund.id] = fund } }
        /// Simulate a deletion made elsewhere (another device) by removing a stored fund.
        func removeStoredFund(_ id: String) { lock.withLock { _ = $0.funds.removeValue(forKey: id) } }
        func setCloudEnabled(_ enabled: Bool) { lock.withLock { $0.cloudEnabled = enabled } }
        func setFailDirectoryReads(_ fail: Bool) { lock.withLock { $0.failDirectoryReads = fail } }
        func enqueueDirectoryReadGate(_ gate: BatchPersistenceGate) {
            lock.withLock { $0.directoryReadGates.append(gate) }
        }
        func setFailConfigUpdates(_ fail: Bool) { lock.withLock { $0.failConfigUpdatesOverride = fail } }
        func setFailAppendEntries(_ fail: Bool) { lock.withLock { $0.failAppendEntries = fail } }
        func setFailAppendEntriesAtIndex(_ index: Int?) { lock.withLock { $0.failAppendEntriesAtIndex = index } }
        func setFailReplaceEntries(_ fail: Bool) { lock.withLock { $0.failReplaceEntries = fail } }
        func setFailDeletes(_ fail: Bool) { lock.withLock { $0.failDeletes = fail } }
        func setFailHistoryCacheUpdates(_ fail: Bool) { lock.withLock { $0.failHistoryCacheUpdates = fail } }
        private func record(_ event: String) { lock.withLock { $0.events.append(event) } }

        // iCloud lifecycle: this fake is purely local unless `cloudEnabled` is set.
        nonisolated var isICloud: Bool { lock.withLock { $0.cloudEnabled } }
        nonisolated func hasDownloadedFundFiles(id: String) -> Bool { false }
        nonisolated func requestPendingICloudDownloads() {
            lock.withLock { state in
                state.downloadRequests += 1
                state.events.append("requestDownloads")
            }
            downloadRequested?.fulfill()
        }
        func resolveStorageLocation() async {
            record("resolve:start")
            if let resolveGate { await resolveGate.hold() }
            record("resolve:end")
        }
        func hasICloudAccount() -> Bool { false }
        func retryICloudIfNeeded(maxAttempts: Int, delay: Duration) async -> Bool {
            record("retry")
            return false
        }
        func migrateToICloudIfNeeded() async throws { record("migrate") }
        func takeSyncConflicts() async -> [SyncConflictRecord] { [] }

        // Reads
        nonisolated func readAllFundConfigs() -> FundConfigListing {
            readGate?.wait()
            record("readAllFundConfigs")
            return FundConfigListing(configs: lock.withLock { Array($0.funds.values) }.map {
                FundData(platform: $0.platform, ticker: $0.ticker, config: $0.config, entries: [])
            })
        }
        nonisolated func readFundEntries(id: String) -> [FundEntry]? {
            lock.withLock { state in
                state.events.append("readFundEntries")
                state.activeEntryReads += 1
                state.peakEntryReads = max(state.peakEntryReads, state.activeEntryReads)
                state.entryReadCount += 1
            }
            defer {
                lock.withLock { state in
                    state.activeEntryReads -= 1
                }
            }
            if entryReadDelay > 0 {
                Thread.sleep(forTimeInterval: entryReadDelay)
            }
            return lock.withLock { state in
                guard !state.unreadableEntryIds.contains(id) else { return nil }
                return state.funds[id]?.entries
            }
        }
        func readFundDirectory() async throws -> FundDirectorySnapshot {
            let gate = lock.withLock { state -> BatchPersistenceGate? in
                guard !state.directoryReadGates.isEmpty else { return nil }
                return state.directoryReadGates.removeFirst()
            }
            if let gate {
                await gate.hold()
            }
            if (renameGate != nil && failDirectoryReadsOnRenameGate) || lock.withLock({ $0.failDirectoryReads }) {
                throw CocoaError(.fileReadUnknown)
            }
            return lock.withLock { state in
                state.readAllCount += 1
                state.events.append("readFundDirectory")
                return FundDirectorySnapshot(funds: Array(state.funds.values))
            }
        }
        func readFunds(ids: Set<String>) async throws -> [String: FundReadResult] {
            try lock.withLock { state in
                state.targetedReadCalls += 1
                state.targetedReadIds.append(ids)
                state.events.append("readFunds")
                if state.failDirectoryReads {
                    throw CocoaError(.fileReadUnknown)
                }
                var results: [String: FundReadResult] = [:]
                for id in ids {
                    if let fund = state.funds[id] {
                        results[id] = .loaded(fund)
                    } else {
                        results[id] = .missing
                    }
                }
                return results
            }
        }

        // Mutations
        func renameFunds(_ edits: [(oldId: String, newFund: FundData)]) async throws {
            if let renameGate { await renameGate.hold() }
            if failRenames { throw CocoaError(.fileWriteOutOfSpace) }
            for edit in edits {
                try await writeFund(edit.newFund)
                if edit.oldId != edit.newFund.id { try await deleteFund(id: edit.oldId) }
            }
        }
        func writeFund(_ fund: FundData, allowClearingEntries: Bool) async throws {
            let shouldHold = lock.withLock { state in
                state.events.append("writeFund")
                state.funds[fund.id] = fund
                state.writeCount += 1
                return state.writeCount == 1 && writePersistenceGate != nil
            }
            if shouldHold { await writePersistenceGate?.hold() }
        }
        func writeFunds(_ funds: [FundData]) async throws {
            lock.withLock { $0.batchWriteCount += 1 }
            for fund in funds { try await writeFund(fund) }
        }
        func appendEntry(fundId: String, entry: FundEntry) async throws {
            record("appendEntry")
            let shouldHold = lock.withLock { state in
                guard state.funds[fundId] != nil else { return false }
                state.funds[fundId]?.entries.append(entry)
                state.appendCount += 1
                state.singleAppendCallCount += 1
                return state.singleAppendCallCount == 1 && batchPersistenceGate != nil
            }
            if shouldHold { await batchPersistenceGate?.hold() }
        }
        func appendEntries(_ writes: [(fundId: String, entry: FundEntry)]) async throws {
            record("appendEntries")
            let (failAll, failAtIndex) = lock.withLock { ($0.failAppendEntries, $0.failAppendEntriesAtIndex) }
            if failAll {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            if let failAtIndex {
                try lock.withLock { state in
                    state.batchAppendCallCount += 1
                    for (index, write) in writes.enumerated() {
                        if index == failAtIndex {
                            throw CocoaError(.fileWriteOutOfSpace)
                        }
                        if state.funds[write.fundId] != nil {
                            state.funds[write.fundId]?.entries.append(write.entry)
                            state.appendCount += 1
                        }
                    }
                }
                return
            }
            guard let batchPersistenceGate else {
                lock.withLock { state in
                    state.batchAppendCallCount += 1
                    for write in writes where state.funds[write.fundId] != nil {
                        state.funds[write.fundId]?.entries.append(write.entry)
                        state.appendCount += 1
                    }
                }
                return
            }

            lock.withLock { state in
                state.batchAppendCallCount += 1
                state.batchInFlight = true
            }
            await batchPersistenceGate.hold()
            let waiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                for write in writes where state.funds[write.fundId] != nil {
                    state.funds[write.fundId]?.entries.append(write.entry)
                    state.appendCount += 1
                }
                state.batchInFlight = false
                let waiters = state.batchWaiters
                state.batchWaiters.removeAll()
                return waiters
            }
            for waiter in waiters { waiter.resume() }
        }
        func replaceEntries(fundId: String, entries: [FundEntry], allowClearingEntries: Bool) async throws {
            record("replaceEntries")
            lock.withLock { $0.singleReplaceCallCount += 1 }
            try await applyReplaceEntries([(fundId: fundId, entries: entries, allowClearingEntries: allowClearingEntries)])
        }
        func replaceEntries(_ writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)]) async throws {
            record("replaceEntriesBatch")
            lock.withLock { $0.batchReplaceCallCount += 1 }
            try await applyReplaceEntries(writes)
        }
        private func applyReplaceEntries(_ writes: [(fundId: String, entries: [FundEntry], allowClearingEntries: Bool)]) async throws {
            if lock.withLock({ $0.failReplaceEntries }) {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            var waitedForBatch = false
            if let batchPersistenceGate {
                let mustWait = lock.withLock { $0.batchInFlight }
                if mustWait {
                    waitedForBatch = true
                    await batchPersistenceGate.noteReplacementAttempted()
                    await withCheckedContinuation { continuation in
                        lock.withLock { state in
                            if state.batchInFlight {
                                state.batchWaiters.append(continuation)
                            } else {
                                continuation.resume()
                            }
                        }
                    }
                }
            }
            lock.withLock { state in
                for write in writes {
                    state.funds[write.fundId]?.entries = write.entries
                }
            }
            if let batchPersistenceGate, !waitedForBatch {
                await batchPersistenceGate.noteReplacementAttempted()
            }
        }
        @discardableResult
        func updateConfig(fundId: String, config: FundConfig) async throws -> Bool {
            if let configUpdateGate { await configUpdateGate.hold() }
            if lock.withLock({ $0.failConfigUpdatesOverride }) ?? failConfigUpdates {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            return lock.withLock { state in
                state.events.append("updateConfig")
                guard state.funds[fundId] != nil else { return false }
                state.funds[fundId]?.config = config
                return true
            }
        }
        func updateFundStatus(
            fundId: String,
            expected: FundStatus?,
            to status: FundStatus
        ) async throws -> FundStatusUpdateResult {
            if let statusUpdateGate {
                await statusUpdateGate.hold()
            } else if let configUpdateGate {
                await configUpdateGate.hold()
            }
            if failConfigUpdates { throw CocoaError(.fileWriteOutOfSpace) }
            let result: FundStatusUpdateResult = lock.withLock { state in
                state.events.append("updateFundStatus")
                guard var existing = state.funds[fundId] else { return .missing }
                let currentStatus = existing.config.status ?? .active
                if let expected, currentStatus != expected {
                    return .statusMismatch(current: existing.config)
                }
                existing.config.status = status
                state.funds[fundId] = existing
                return .updated(existing.config)
            }
            if let postStatusWriteGate {
                await postStatusWriteGate.hold()
            }
            return result
        }
        @discardableResult
        func updateHistoryCache(fundId: String, cache: FundHistoryCache?) async throws -> Bool {
            if lock.withLock({ $0.failHistoryCacheUpdates }) {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            return lock.withLock { state in
                state.events.append("updateHistoryCache")
                guard state.funds[fundId] != nil else { return false }
                state.funds[fundId]?.config.history_cache = cache
                return true
            }
        }
        func deleteFund(id: String) async throws {
            if let preDeleteGate { await preDeleteGate.hold() }
            try lock.withLock { state in
                state.events.append("deleteFund")
                if failDeletes || state.failDeletes {
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                if state.funds.removeValue(forKey: id) != nil { state.deleteCount += 1 }
            }
            if let postDeleteGate { await postDeleteGate.hold() }
        }
        func deletePlatform(named platform: String) async throws -> Int {
            try lock.withLock { state in
                if state.failDeletes {
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                let ids = state.funds.values.filter { $0.platform == platform }.map(\.id)
                for id in ids { state.funds.removeValue(forKey: id) }
                return ids.count
            }
        }
        func backupFund(id: String) async throws -> URL {
            lock.withLock { $0.backupCount += 1 }
            return URL(filePath: "/dev/null/\(id)", directoryHint: .isDirectory)
        }

        // Bulk import/export + test-data facade operations. The injection tests don't
        // exercise these paths, so they return inert in-memory results derived from the
        // seeded map — enough to satisfy the protocol without touching the filesystem.
        func dataStats() async -> FundStore.DataStats {
            let snapshot = lock.withLock { state -> FundStore.DataStats in
                state.dataStatsCallCount += 1
                state.events.append("dataStats")
                return FundStore.DataStats(fundCount: state.funds.count, totalBytes: state.funds.count * 512)
            }
            if let dataStatsGate {
                await dataStatsGate.hold()
            }
            return snapshot
        }
        func testFundCount() async -> Int {
            lock.withLock { state in
                state.testFundCountCallCount += 1
                state.events.append("testFundCount")
                return state.funds.values.filter { isTestPlatform($0.platform) }.count
            }
        }
        func importFromDirectory(_ sourceDir: URL) async throws -> Int { 0 }
        func backupJSONFundCount(_ jsonURL: URL) async throws -> Int { 0 }
        func importFromBackupJSON(_ jsonURL: URL) async throws -> Int { 0 }
        func replaceAllFundsFromBackupJSON(_ jsonURL: URL) async throws -> Int { 0 }
        func exportToBackupJSON() async throws -> URL { URL(filePath: "/dev/null/backup.json", directoryHint: .notDirectory) }
        func loadTestData() async throws -> Int { 0 }
        func deleteTestFunds() async throws -> Int {
            lock.withLock { state in
                let ids = state.funds.values.filter { $0.platform.hasPrefix("test") }.map(\.id)
                for id in ids { state.funds.removeValue(forKey: id) }
                return ids.count
            }
        }
        func backupAndClearFunds() async throws -> (count: Int, backupURL: URL?) {
            lock.withLock { state in
                let count = state.funds.count
                state.funds.removeAll()
                return (count, nil)
            }
        }
    }

    private func makeFund(platform: String, ticker: String, entries: [FundEntry]) -> FundData {
        let config = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.12,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 50,
            cash_apy: 0.05,
            manage_cash: true,
            accumulate: true
        )
        return FundData(platform: platform, ticker: ticker, config: config, entries: entries)
    }

    private func sampleEntries() -> [FundEntry] {
        [
            FundEntry(date: "2025-01-01", value: 1000, cash: 1000, action: .BUY, amount: 1000, shares: 10, price: 100),
            FundEntry(date: "2025-01-08", value: 1100, cash: 0, action: .HOLD, shares: 10),
            FundEntry(date: "2025-01-15", value: 1200, cash: 0, action: .HOLD, shares: 10),
        ]
    }

    func testFailedRenameReportsFailureAndRestoresDiskState() async {
        let fund = makeFund(platform: "fakestore", ticker: "btc", entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], failRenames: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let renamed = await store.renameFunds([
            FundDataStore.FundRename(oldId: fund.id, platform: "renamed", ticker: fund.ticker, config: fund.config)
        ])

        XCTAssertFalse(renamed)
        XCTAssertEqual(store.funds.map(\.platform), ["fakestore"], "memory must not keep the unsaved platform name")
        XCTAssertNotNil(store.lastDiskWriteError)
    }

    func testPlatformRenameValidation() {
        let pending = makeFund(platform: "Pending-Co", ticker: "eth", entries: [])
        func problem(_ newName: String, from oldName: String = "fakestore",
                     existing: [String] = ["fakestore", "Other"]) -> String? {
            PlatformsView.renameProblem(
                from: oldName,
                to: newName,
                existingPlatforms: existing,
                pendingFunds: [pending.id: pending],
                pendingFundIds: [pending.id, "evicted-sol"]
            )
        }

        for unsafe in [".", "..", "a/b", "a\\b", "../x", "a\0b"] {
            XCTAssertNotNil(problem(unsafe), "\(unsafe) must be rejected")
        }
        XCTAssertNil(problem("fresh name"))
        XCTAssertNotNil(problem("other"))
        XCTAssertNotNil(problem("pending-co"), "a platform with a pending fund already exists")
        XCTAssertEqual(problem("evicted")?.contains("still downloading"), true, "an id match alone isn't a confirmed platform")
        XCTAssertNotNil(problem("fresh", from: "pending-co"))
        XCTAssertNotNil(problem("fresh", from: "evicted"))
        XCTAssertNil(problem("fakestore", from: "FakeStore", existing: ["FakeStore"]), "a case-only rename is not a collision")
    }

    /// An empty initial load must also refresh snapshots saved by a prior launch.
    func testEmptyLoadNotifiesSnapshotObservers() async {
        let store = FundDataStore(store: FakeFundStore())
        var notified = 0
        store.addRecomputeObserver { context in
            XCTAssertTrue(context.funds.isEmpty)
            notified += 1
        }

        await store.loadIfNeeded()

        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.loadingPhase, .ready)
        XCTAssertEqual(notified, 1, "An empty portfolio must invalidate snapshots from a prior launch")
    }

    func testNewDayRecomputesOnceTheDateChanges() async {
        let fund = makeFund(platform: "fakestore", ticker: "btc", entries: sampleEntries())
        let store = FundDataStore(store: FakeFundStore(seed: [fund]))
        await store.loadIfNeeded()
        let revision = store.revision

        await store.refreshForNewDay(today: todayString())
        XCTAssertEqual(store.revision, revision)
        await store.refreshForNewDay(today: "2999-01-01")
        XCTAssertGreaterThan(store.revision, revision)
    }

    func testDeletingTradeUpdatesPlatformCash() async throws {
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)
        let trading = FundData(platform: "fakestore", ticker: "vti",
                               config: FundConfig(fund_type: .stock, manage_cash: false), entries: [buy])
        let cash = FundData(platform: "fakestore", ticker: "cash", config: FundConfig(fund_type: .cash), entries: [
            FundEntry(date: "2025-01-01", value: 1000, cash: 1000),
            FundEntry(date: "2025-02-01", value: 700, cash: 700, action: .WITHDRAW, amount: 300, notes: "Auto: BUY VTI $300"),
        ])
        let fake = FakeFundStore(seed: [trading, cash])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let deleted = await store.deleteEntry(fundId: trading.id, original: buy, index: 0)

        XCTAssertTrue(deleted)
        XCTAssertEqual(store.fund(byId: cash.id)?.entries.map(\.cashFundBalance), [1000])
        XCTAssertEqual(fake.storedFund(cash.id)?.entries.count, 1)
    }

    func testReplacingCashSyncedTradeBatchesBothFundsIntoOneWriteAndRecompute() async throws {
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)
        let updated = FundEntry(date: "2025-02-01", value: 600, action: .BUY, amount: 400)
        let trading = FundData(platform: "fakestore", ticker: "vti",
                               config: FundConfig(fund_type: .stock, manage_cash: false), entries: [buy])
        let cash = FundData(platform: "fakestore", ticker: "cash", config: FundConfig(fund_type: .cash), entries: [
            FundEntry(date: "2025-01-01", value: 1000, cash: 1000),
            FundEntry(date: "2025-02-01", value: 700, cash: 700, action: .WITHDRAW, amount: 300, notes: "Auto: BUY VTI $300"),
        ])
        let fake = FakeFundStore(seed: [trading, cash])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let revisionBefore = store.revision
        var recomputeCount = 0
        store.addRecomputeObserver { _ in recomputeCount += 1 }

        let replaced = await store.replaceEntry(fundId: trading.id, original: buy, index: 0, with: updated)

        XCTAssertTrue(replaced)
        XCTAssertEqual(fake.batchReplaceCallCount, 1)
        XCTAssertEqual(fake.singleReplaceCallCount, 0)
        XCTAssertEqual(store.revision, revisionBefore + 1)
        XCTAssertEqual(recomputeCount, 1)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [updated])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [updated])
        XCTAssertEqual(store.fund(byId: cash.id)?.entries.map(\.cashFundBalance), [1000, 600])
        XCTAssertEqual(fake.storedFund(cash.id)?.entries.map(\.cashFundBalance), [1000, 600])
    }

    func testDeletingCashSyncedTradeBatchesBothFundsIntoOneWriteAndRecompute() async throws {
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)
        let trading = FundData(platform: "fakestore", ticker: "vti",
                               config: FundConfig(fund_type: .stock, manage_cash: false), entries: [buy])
        let cash = FundData(platform: "fakestore", ticker: "cash", config: FundConfig(fund_type: .cash), entries: [
            FundEntry(date: "2025-01-01", value: 1000, cash: 1000),
            FundEntry(date: "2025-02-01", value: 700, cash: 700, action: .WITHDRAW, amount: 300, notes: "Auto: BUY VTI $300"),
        ])
        let fake = FakeFundStore(seed: [trading, cash])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let revisionBefore = store.revision
        var recomputeCount = 0
        store.addRecomputeObserver { _ in recomputeCount += 1 }

        let deleted = await store.deleteEntry(fundId: trading.id, original: buy, index: 0)

        XCTAssertTrue(deleted)
        XCTAssertEqual(fake.batchReplaceCallCount, 1)
        XCTAssertEqual(fake.singleReplaceCallCount, 0)
        XCTAssertEqual(store.revision, revisionBefore + 1)
        XCTAssertEqual(recomputeCount, 1)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [])
        XCTAssertEqual(store.fund(byId: cash.id)?.entries.map(\.cashFundBalance), [1000])
        XCTAssertEqual(fake.storedFund(cash.id)?.entries.map(\.cashFundBalance), [1000])
    }

    func testDeletingImportedTwinLeavesCashAndAsksForReview() async throws {
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)
        var imported = buy
        imported.notes = "Imported"
        let trading = FundData(platform: "fakestore", ticker: "vti",
                               config: FundConfig(fund_type: .stock, manage_cash: false), entries: [buy, imported])
        let cash = FundData(platform: "fakestore", ticker: "cash", config: FundConfig(fund_type: .cash), entries: [
            FundEntry(date: "2025-01-01", value: 1000, cash: 1000),
            FundEntry(date: "2025-02-01", value: 700, cash: 700, action: .WITHDRAW, amount: 300, notes: "Auto: BUY VTI $300"),
        ])
        let fake = FakeFundStore(seed: [trading, cash])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let deleted = await store.deleteEntry(fundId: trading.id, original: imported, index: 1)

        XCTAssertTrue(deleted)
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy])
        XCTAssertEqual(fake.storedFund(cash.id)?.entries, cash.entries)
        XCTAssertNotNil(store.lastDiskWriteError)
    }

    /// loadIfNeeded streams configs + entries from the injected fake and recomputes
    /// derived state — no real filesystem touched.
    func testLoadIfNeededReadsFromInjectedFake() async throws {
        let seeded = makeFund(platform: "fakestore", ticker: "btc", entries: sampleEntries())
        let fake = FakeFundStore(seed: [seeded])
        let store = FundDataStore(store: fake)

        await store.loadIfNeeded()

        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.loadingPhase, .ready)
        let summary = try XCTUnwrap(store.summary(byId: seeded.id),
                                    "summary should be computed from the fake's seeded fund")
        XCTAssertEqual(summary.currentValue, 1200, accuracy: 0.01,
                       "derived state should reflect the fake's streamed entries")
    }

    /// Issue #150: storage resolution must finish before anything reads or writes
    /// fund files. While resolution is pending the loading screen shows the iCloud
    /// phase and the store has touched nothing; afterwards the order is
    /// resolve → migrate → read configs.
    func testLoadResolvesStorageBeforeAnyReadOrWrite() async throws {
        let seeded = makeFund(platform: "fakestore", ticker: "order", entries: sampleEntries())
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [seeded], resolveGate: gate)
        let store = FundDataStore(store: fake)
        store.addRecomputeObserver { _ in }

        let loading = Task { await store.loadIfNeeded() }
        await gate.waitUntilHeld()
        XCTAssertEqual(store.loadingPhase, .checkingICloud)
        XCTAssertFalse(store.isConfigLoaded)
        XCTAssertEqual(fake.events, ["resolve:start"], "nothing may touch storage while resolution is pending")

        await gate.release()
        await loading.value

        XCTAssertTrue(store.isLoaded)
        let events = fake.events
        XCTAssertEqual(Array(events.prefix(2)), ["resolve:start", "resolve:end"])
        XCTAssertEqual(events.filter { $0.hasPrefix("resolve") }.count, 2, "resolution runs once per load")
        let migrate = try XCTUnwrap(events.firstIndex(of: "migrate"))
        let readConfigs = try XCTUnwrap(events.firstIndex(of: "readAllFundConfigs"))
        XCTAssertLessThan(migrate, readConfigs, "migration must finish before configs are read")
        XCTAssertNotNil(store.summary(byId: seeded.id))
    }

    func testWindowsShareStartupAndRefreshWaitsForIt() async throws {
        let gate = BatchPersistenceGate()
        let fund = makeFund(platform: "cloud", ticker: "abc", entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], resolveGate: gate)
        let store = FundDataStore(store: fake)
        store.addRecomputeObserver { _ in }

        let first = Task { await store.loadIfNeeded() }
        await gate.waitUntilHeld()
        let entered = expectation(description: "second window and refresh entered")
        entered.expectedFulfillmentCount = 2
        let second = Task {
            entered.fulfill()
            await store.loadIfNeeded()
        }
        let refresh = Task {
            entered.fulfill()
            await store.reload()
        }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(fake.events, ["resolve:start"])
        first.cancel()
        await gate.release()
        await first.value
        await second.value
        await refresh.value
        let events = fake.events
        XCTAssertEqual(events.filter { $0 == "readAllFundConfigs" }.count, 1)
        XCTAssertLessThan(try XCTUnwrap(events.firstIndex(of: "readFundEntries")),
                          try XCTUnwrap(events.firstIndex(of: "readFundDirectory")))
        XCTAssertEqual(store.loadingPhase, .ready)
        XCTAssertEqual(store.revision, 1)
        XCTAssertEqual(store.summary(byId: fund.id)?.currentValue, 1200)
    }

    func testRefreshRequestsCloudDownloadsEvenWithoutReadableConfigs() async {
        let requested = expectation(description: "Refresh requested iCloud files")
        let fake = FakeFundStore(cloudEnabled: true, downloadRequested: requested)
        let store = FundDataStore(store: fake)
        await store.reload()
        await fulfillment(of: [requested], timeout: 5)
        XCTAssertEqual(fake.downloadRequests, 1)
    }

    func testOverlappingReloadsLeaveSummariesInSyncWithFunds() async throws {
        let fund = makeFund(platform: "cloud", ticker: "abc", entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund])
        let gate = RecomputeGate()
        let store = FundDataStore(store: fake, beforeApplyingRecompute: { await gate.pauseOnce() })
        let first = Task { await store.reload() }
        await gate.waitForCalls(1)
        await store.reload()
        await gate.release()
        await first.value
        XCTAssertEqual(store.fund(byId: fund.id)?.entries, fund.entries)
        XCTAssertEqual(store.summary(byId: fund.id)?.currentValue, 1200)
        XCTAssertEqual(store.loadingPhase, .ready)
    }

    func testDuplicateCreationRejectsTheWholeBatch() async {
        let existing = makeFund(platform: "broker", ticker: "cash", entries: sampleEntries())
        let asset = makeFund(platform: "broker", ticker: "btc", entries: [])
        let fake = FakeFundStore(seed: [existing])
        let store = FundDataStore(store: fake)
        await store.reload()
        let replacement = makeFund(platform: "broker", ticker: "CASH", entries: [])
        await store.addFunds([asset, replacement])
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertEqual(fake.batchWriteCount, 0)
        XCTAssertEqual(store.funds, [existing])
        XCTAssertNotNil(store.creationConflict(for: [asset.id, asset.id]))
    }

    func testSlowICloudStartupRetriesAndFinishesWhenFilesArrive() async throws {
        let gate = DispatchSemaphore(value: 0)
        let seeded = makeFund(platform: "cloud", ticker: "btc", entries: sampleEntries())
        let requested = expectation(description: "Startup retries blocked downloads")
        requested.expectedFulfillmentCount = 2
        requested.assertForOverFulfill = false
        let fake = FakeFundStore(seed: [seeded], cloudEnabled: true, readGate: gate, downloadRequested: requested)
        let store = FundDataStore(store: fake, startupNoticeDelay: .milliseconds(20),
                                  downloadRetryInterval: .milliseconds(20))
        let loading = Task { await store.loadIfNeeded() }
        defer { gate.signal() }
        await fulfillment(of: [requested], timeout: 5)
        XCTAssertTrue(store.isStartupTakingLonger)
        XCTAssertTrue(store.startupUsesICloud)
        XCTAssertFalse(store.isConfigLoaded)
        XCTAssertGreaterThanOrEqual(fake.downloadRequests, 2)
        gate.signal()
        await loading.value
        XCTAssertTrue(store.isLoaded)
        XCTAssertFalse(store.isStartupTakingLonger)
        XCTAssertEqual(store.funds.first?.entries.count, seeded.entries.count)
    }

    /// addFund persists through the protocol seam (write delegated to the fake) and
    /// updates in-memory derived state.
    func testAddFundPersistsThroughInjectedFake() async throws {
        let fake = FakeFundStore()
        let store = FundDataStore(store: fake)

        let fund = makeFund(platform: "fakestore", ticker: "eth", entries: sampleEntries())
        await store.addFund(fund)

        XCTAssertNotNil(store.summary(byId: fund.id), "addFund should recompute a summary")
        XCTAssertEqual(fake.writeCount, 1, "addFund should delegate exactly one write to the injected store")
        let persisted = try XCTUnwrap(fake.storedFund(fund.id), "fund should have been written to the fake")
        XCTAssertEqual(persisted.entries.count, 3)
    }

    /// appendEntry + deleteFund both route through the fake, proving the mutation
    /// paths are exercised against the seam (not FundStore.shared).
    func testAppendThenDeleteRouteThroughInjectedFake() async throws {
        let seeded = makeFund(platform: "fakestore", ticker: "sol", entries: sampleEntries())
        let fake = FakeFundStore(seed: [seeded])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let newEntry = FundEntry(date: "2025-01-22", value: 1500, cash: 0, action: .HOLD, shares: 10)
        await store.appendEntry(fundId: seeded.id, entry: newEntry)
        XCTAssertEqual(fake.appendCount, 1, "appendEntry should delegate to the fake")
        XCTAssertEqual(fake.storedFund(seeded.id)?.entries.count, 4)
        XCTAssertEqual(try XCTUnwrap(store.summary(byId: seeded.id)).currentValue, 1500, accuracy: 0.01)

        await store.deleteFund(id: seeded.id)
        XCTAssertEqual(fake.deleteCount, 1, "deleteFund should delegate to the fake")
        XCTAssertNil(fake.storedFund(seeded.id), "fund should be gone from the fake after delete")
        XCTAssertNil(store.summary(byId: seeded.id), "summary should be dropped after delete")
    }

    /// An unchanged disk snapshot (iOS foreground with no iCloud changes) must not
    /// swap state, bump versions, or run any observer.
    func testReloadWithUnchangedContentIsANoOp() async throws {
        let a = makeFund(platform: "reload", ticker: "a", entries: sampleEntries())
        let b = makeFund(platform: "reload", ticker: "b", entries: sampleEntries())
        let fake = FakeFundStore(seed: [a, b])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let revisionBefore = store.revision
        let versionsBefore = [a.id, b.id].map { store.contentVersion(for: $0) }
        var recomputes = 0
        var invalidations: [String] = []
        store.addRecomputeObserver { _ in recomputes += 1 }
        store.addFundInvalidationObserver { invalidations.append($0) }
        let readsBefore = fake.readAllCount

        await store.reload()

        XCTAssertEqual(fake.readAllCount, readsBefore + 1)
        XCTAssertEqual(store.revision, revisionBefore)
        XCTAssertEqual([a.id, b.id].map { store.contentVersion(for: $0) }, versionsBefore)
        XCTAssertEqual(recomputes, 0)
        XCTAssertTrue(invalidations.isEmpty)
        XCTAssertEqual(store.loadingPhase, .ready)
    }

    /// When one of N funds changed on disk, only that fund is invalidated and recomputed.
    func testReloadRecomputesOnlyTheChangedFund() async throws {
        let a = makeFund(platform: "reload", ticker: "a", entries: sampleEntries())
        let b = makeFund(platform: "reload", ticker: "b", entries: sampleEntries())
        let c = makeFund(platform: "reload", ticker: "c", entries: sampleEntries())
        let fake = FakeFundStore(seed: [a, b, c])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let revisionBefore = store.revision
        let versionsBefore = Dictionary(uniqueKeysWithValues: [a, b, c].map { ($0.id, store.contentVersion(for: $0.id)) })
        var recomputes = 0
        var invalidations: [String] = []
        store.addRecomputeObserver { _ in recomputes += 1 }
        store.addFundInvalidationObserver { invalidations.append($0) }

        var changed = b
        changed.entries.append(FundEntry(date: "2025-03-01", value: 1700, cash: 0, action: .HOLD, shares: 10))
        try await fake.writeFund(changed)
        await store.reload()

        XCTAssertEqual(invalidations, [b.id])
        XCTAssertEqual(store.contentVersion(for: b.id), versionsBefore[b.id]! + 1)
        XCTAssertEqual(store.contentVersion(for: a.id), versionsBefore[a.id])
        XCTAssertEqual(store.contentVersion(for: c.id), versionsBefore[c.id])
        XCTAssertEqual(recomputes, 1)
        XCTAssertEqual(store.revision, revisionBefore + 1)
        XCTAssertEqual(store.fund(byId: b.id)?.entries.count, changed.entries.count)
    }

    /// Stop the addition after its first disk write, then enter reload while the
    /// cash fund exists only in committed memory. Reload must wait for persistence.
    func testReloadDuringLinkedAdditionCannotDiscardUnwrittenCashFund() async throws {
        let primary = makeFund(platform: "adding", ticker: "asset", entries: sampleEntries())
        let cash = makeFund(platform: "adding", ticker: "cash", entries: sampleEntries())
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(writePersistenceGate: gate)
        let store = FundDataStore(store: fake)
        let adding = Task { await store.addFunds([primary, cash]) }
        await gate.waitUntilHeld()
        XCTAssertEqual(fake.writeCount, 1)
        XCTAssertNil(fake.storedFund(cash.id))
        let reloadEntered = expectation(description: "reload entered during persistence")
        let reloading = Task {
            reloadEntered.fulfill()
            await store.reload()
        }
        await fulfillment(of: [reloadEntered], timeout: 2)
        XCTAssertEqual(fake.readAllCount, 0, "reload must not snapshot partially persisted additions")
        XCTAssertNotNil(store.fund(byId: cash.id))
        await gate.release()
        _ = await adding.value
        await reloading.value

        XCTAssertEqual(fake.batchWriteCount, 1)
        XCTAssertEqual(fake.writeCount, 2)
        XCTAssertNotNil(fake.storedFund(primary.id))
        XCTAssertNotNil(fake.storedFund(cash.id))
        XCTAssertEqual(Set(store.funds.map(\.id)), [primary.id, cash.id])
        XCTAssertNotNil(store.summary(byId: primary.id))
        XCTAssertNotNil(store.summary(byId: cash.id))
    }

    /// A primary entry and its cash counterpart are one logical disk mutation.
    /// The replacement attempts to enter while that batch is held; it must run
    /// after the whole batch, so the replaced cash history cannot retain a ghost row.
    func testLogicalAppendBatchCannotInterleaveWithCashReplacement() async throws {
        let primary = makeFund(platform: "batch", ticker: "asset", entries: sampleEntries())
        let cash = makeFund(platform: "batch", ticker: "cash", entries: sampleEntries())
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [primary, cash], batchPersistenceGate: gate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let primaryEntry = FundEntry(date: "2025-02-01", value: 1300, action: .BUY, amount: 100)
        let cashEntry = FundEntry(date: "2025-02-01", value: 900, action: .WITHDRAW, amount: 100)
        let replacement = [FundEntry(date: "2025-03-01", value: 750, action: .HOLD)]

        async let appending = store.appendEntries(writes: [
            (primary.id, primaryEntry),
            (cash.id, cashEntry),
        ])
        await gate.waitUntilHeld()

        async let replacing = store.replaceEntries(fundId: cash.id, entries: replacement)
        await gate.waitForReplacementAttempt()
        await gate.release()
        _ = await appending
        _ = await replacing

        XCTAssertEqual(fake.batchAppendCallCount, 1)
        XCTAssertEqual(fake.singleAppendCallCount, 0,
                       "facade must not split a logical batch into per-entry calls")
        XCTAssertEqual(fake.storedFund(primary.id)?.entries.last?.date, primaryEntry.date)
        XCTAssertEqual(fake.storedFund(cash.id)?.entries.map(\.date), replacement.map(\.date),
                       "replacement ordered after the batch must remove the cash counterpart")
        XCTAssertEqual(store.fund(byId: cash.id)?.entries.map(\.date), replacement.map(\.date))
    }

    /// A config-only edit must publish fresh derived state after consumers have primed
    /// their view of the fund. It advances the revision/recompute contract and sends
    /// the per-fund invalidation used by caches that retain config-derived display data.
    func testConfigOnlyUpdatePublishesRecomputeAndRevisionAfterStateIsPrimed() async throws {
        let seeded = makeFund(platform: "fakestore", ticker: "config", entries: sampleEntries())
        let fake = FakeFundStore(seed: [seeded])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Prime the observable state a view/cache would already be using.
        XCTAssertNotNil(store.summary(byId: seeded.id))
        _ = store.auditEntries
        let revisionBefore = store.revision
        var recomputeContexts: [FundDataStore.RecomputeContext] = []
        var entryInvalidations: [String] = []
        store.addRecomputeObserver { recomputeContexts.append($0) }
        store.addFundInvalidationObserver { entryInvalidations.append($0) }

        var edited = seeded.config
        edited.target_apy = 0.77
        await store.updateConfig(fundId: seeded.id, config: edited)

        XCTAssertEqual(store.revision, revisionBefore + 1,
                       "config-only changes must invalidate revision-based consumers")
        XCTAssertEqual(recomputeContexts.count, 1,
                       "recompute observers must receive the new config-only state")
        XCTAssertEqual(recomputeContexts[0].funds.first?.config.target_apy, 0.77)
        XCTAssertEqual(store.summary(byId: seeded.id)?.fund.config.target_apy, 0.77)
        XCTAssertEqual(entryInvalidations, [seeded.id],
                       "config-only edits must invalidate cached presentation for this fund")
        XCTAssertEqual(fake.storedFund(seeded.id)?.config.target_apy, 0.77)
    }

    /// Issue #152: caches and view tasks key on `contentVersion(for:)`, so every
    /// committed same-count change must bump it (the entry count alone cannot).
    func testContentVersionBumpsOnSameCountEntryAndConfigEdits() async throws {
        let seeded = makeFund(platform: "fakestore", ticker: "ver", entries: sampleEntries())
        let store = FundDataStore(store: FakeFundStore(seed: [seeded]))
        await store.loadIfNeeded()

        let v0 = store.contentVersion(for: seeded.id)
        var edited = sampleEntries()
        edited[1].value = 1111
        await store.replaceEntries(fundId: seeded.id, entries: edited)
        let v1 = store.contentVersion(for: seeded.id)
        XCTAssertGreaterThan(v1, v0, "same-count replaceEntries must bump the version")

        var config = seeded.config
        config.target_apy = 0.42
        await store.updateConfig(fundId: seeded.id, config: config)
        XCTAssertGreaterThan(store.contentVersion(for: seeded.id), v1,
                             "a chart-relevant config edit must bump the version")
    }

    /// Issue #152: a same-count edit arriving through `reload()` (another device)
    /// must bump that fund's version and drop its cached presentation data.
    func testReloadWithSameCountChangedEntriesBumpsVersionAndInvalidates() async throws {
        let seeded = makeFund(platform: "fakestore", ticker: "remote", entries: sampleEntries())
        let fake = FakeFundStore(seed: [seeded])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()
        let before = store.contentVersion(for: seeded.id)
        var invalidated: [String] = []
        store.addFundInvalidationObserver { invalidated.append($0) }

        var remote = seeded
        remote.entries[1].value = 1999
        fake.overwriteStoredFund(remote)
        await store.reload()

        XCTAssertGreaterThan(store.contentVersion(for: seeded.id), before)
        XCTAssertTrue(invalidated.contains(seeded.id), "reload must invalidate caches for refreshed funds")
        XCTAssertEqual(store.fund(byId: seeded.id)?.entries[1].value, 1999)
    }

    /// The first mutation's detached recompute is deliberately stopped immediately
    /// before it can install its captured snapshot. A newer config edit must remain
    /// both in memory and in the injected persistence backend after the old task is
    /// released; this is the stale-snapshot/data-loss interleaving from #1.
    func testNewerMutationWinsWhenOlderDetachedRecomputeResumes() async throws {
        let fake = FakeFundStore()
        let gate = RecomputeGate()
        let store = FundDataStore(store: fake) {
            await gate.pauseOnce()
        }
        let fund = makeFund(platform: "race", ticker: "btc", entries: sampleEntries())

        async let adding: Void = store.addFund(fund)
        await gate.waitForCalls(1)

        var newerConfig = fund.config
        newerConfig.target_apy = 0.77
        async let updating = store.updateConfig(fundId: fund.id, config: newerConfig)
        // The second call has committed its generation and passed the same
        // pre-apply seam; only then release the older result.
        await gate.waitForCalls(2)
        await gate.release()
        await adding
        _ = await updating

        let live = try XCTUnwrap(store.fund(byId: fund.id))
        XCTAssertEqual(live.config.target_apy, 0.77)
        let persisted = try XCTUnwrap(fake.storedFund(fund.id))
        XCTAssertEqual(persisted.config.target_apy, 0.77)
    }

    // MARK: - Targeted Reload

    func testTargetedReloadReadsOnlyRequestedFundAndUpdatesDerivedState() async throws {
        let a = makeFund(platform: "target", ticker: "a", entries: sampleEntries())
        let b = makeFund(platform: "target", ticker: "b", entries: sampleEntries())
        let c = makeFund(platform: "target", ticker: "c", entries: sampleEntries())
        let fake = FakeFundStore(seed: [a, b, c])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let readAllBefore = fake.readAllCount
        let revisionBefore = store.revision
        let versionABefore = store.contentVersion(for: a.id)
        let versionBBefore = store.contentVersion(for: b.id)
        var invalidations: [String] = []
        store.addFundInvalidationObserver { invalidations.append($0) }

        var updatedB = b
        updatedB.entries.append(FundEntry(date: "2025-03-01", value: 1800, cash: 0, action: .HOLD, shares: 10))
        fake.overwriteStoredFund(updatedB)

        await store.reload(fundIds: [b.id])

        XCTAssertEqual(fake.readAllCount, readAllBefore, "targeted reload must not scan the full directory")
        XCTAssertEqual(fake.targetedReadCalls, 1)
        XCTAssertEqual(fake.targetedReadIds, [[b.id]])
        XCTAssertEqual(invalidations, [b.id])
        XCTAssertEqual(store.contentVersion(for: a.id), versionABefore)
        XCTAssertEqual(store.contentVersion(for: b.id), versionBBefore + 1)
        XCTAssertEqual(store.revision, revisionBefore + 1)
        XCTAssertEqual(store.summary(byId: b.id)?.currentValue ?? 0, 1800, accuracy: 0.01)

        // Repeating targeted reload with no further changes is a no-op.
        await store.reload(fundIds: [b.id])
        XCTAssertEqual(fake.targetedReadCalls, 2)
        XCTAssertEqual(store.revision, revisionBefore + 1)
    }

    func testTargetedReloadHandlesRemoteDeletion() async throws {
        let a = makeFund(platform: "del", ticker: "a", entries: sampleEntries())
        let b = makeFund(platform: "del", ticker: "b", entries: sampleEntries())
        let fake = FakeFundStore(seed: [a, b])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let readAllBefore = fake.readAllCount
        fake.removeStoredFund(b.id)

        await store.reload(fundIds: [b.id])

        XCTAssertEqual(fake.readAllCount, readAllBefore)
        XCTAssertEqual(fake.targetedReadCalls, 1)
        XCTAssertNotNil(store.fund(byId: a.id))
        XCTAssertNil(store.fund(byId: b.id))
        XCTAssertNil(store.summary(byId: b.id))
    }

    func testTargetedReloadFallsBackToFullScanWhenNotLoadedEmptyOrInterrupted() async throws {
        let a = makeFund(platform: "fallback", ticker: "a", entries: sampleEntries())
        let fake = FakeFundStore(seed: [a])
        let store = FundDataStore(store: fake)

        // Not loaded yet -> falls back to full directory scan.
        await store.reload(fundIds: [a.id])
        XCTAssertEqual(fake.readAllCount, 1)
        XCTAssertEqual(fake.targetedReadCalls, 0)
        XCTAssertTrue(store.isLoaded)

        // Empty set -> falls back to full directory scan.
        await store.reload(fundIds: [])
        XCTAssertEqual(fake.readAllCount, 2)
        XCTAssertEqual(fake.targetedReadCalls, 0)

        // Interrupted reload -> falls back to full directory scan.
        let shouldPause = OSAllocatedUnfairLock(initialState: false)
        let pauseGate = RecomputeGate()
        let interruptedFake = FakeFundStore(seed: [a])
        let interruptedStore = FundDataStore(store: interruptedFake, beforeApplyingRecompute: {
            if shouldPause.withLock({ $0 }) { await pauseGate.pauseOnce() }
        })
        await interruptedStore.loadIfNeeded()
        shouldPause.withLock { $0 = true }
        var edited = a
        edited.entries.append(FundEntry(date: "2025-04-01", value: 1600, action: .HOLD, shares: 10))
        interruptedFake.overwriteStoredFund(edited)

        let first = Task { await interruptedStore.reload(fundIds: [a.id]) }
        await pauseGate.waitForCalls(1)
        // Second targeted reload arrives while first reload is still active -> escalates to full scan.
        await interruptedStore.reload(fundIds: [a.id])
        await pauseGate.release()
        await first.value

        XCTAssertEqual(interruptedFake.readAllCount, 1, "interrupted targeted reload must fall back to a full directory scan")
        XCTAssertEqual(interruptedStore.summary(byId: a.id)?.currentValue ?? 0, 1600, accuracy: 0.01)
    }

    func testRecomputeLeavesAuditEntriesLazyUntilRequested() async {
        let fund = makeFund(platform: "audit", ticker: "pre", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
            FundEntry(date: "2025-01-10", value: 1150, action: .HOLD, dividend: 12),
        ])
        let fake = FakeFundStore(seed: [fund])
        let store = FundDataStore(store: fake)

        XCTAssertFalse(store.hasCachedAuditEntries, "cache should start empty before first load")

        await store.loadIfNeeded()
        XCTAssertFalse(store.hasCachedAuditEntries, "recomputeWith must not eagerly populate _auditEntries")
        XCTAssertEqual(store.totalAuditEntryCount, 2)
        XCTAssertFalse(store.hasCachedAuditEntries, "reading totalAuditEntryCount must not materialize _auditEntries")

        let loaded = await store.loadAuditEntries()
        XCTAssertTrue(store.hasCachedAuditEntries, "loadAuditEntries must populate the cache on demand")
        XCTAssertEqual(loaded.map(\.date), ["2025-01-10", "2025-01-01"])
        let versionAfterLoad = store.auditContentVersion

        let cachedAgain = await store.loadAuditEntries()
        XCTAssertEqual(cachedAgain.map(\.date), ["2025-01-10", "2025-01-01"])
        XCTAssertEqual(store.auditContentVersion, versionAfterLoad)

        // Date-only day rollover must not invalidate auditContentVersion or the cached entries.
        await store.refreshForNewDay(today: "2099-01-01")
        XCTAssertEqual(store.auditContentVersion, versionAfterLoad, "refreshForNewDay must not advance auditContentVersion")
        XCTAssertTrue(store.hasCachedAuditEntries, "refreshForNewDay must preserve cached audit entries")

        // Config update that does not change ticker or platform preserves the audit cache.
        var nonAuditConfig = fund.config
        nonAuditConfig.target_apy = 0.42
        _ = await store.updateConfig(fundId: fund.id, config: nonAuditConfig)
        XCTAssertEqual(store.auditContentVersion, versionAfterLoad, "non-ticker/platform config edit must not advance auditContentVersion")
        XCTAssertTrue(store.hasCachedAuditEntries)

        // Single-fund entry mutation must advance auditContentVersion and leave cache empty until requested.
        await store.appendEntry(
            fundId: fund.id,
            entry: FundEntry(date: "2025-01-20", value: 1300, action: .BUY, amount: 150)
        )
        XCTAssertGreaterThan(store.auditContentVersion, versionAfterLoad)
        XCTAssertFalse(store.hasCachedAuditEntries, "mutation recompute must not eagerly populate _auditEntries")
        XCTAssertEqual(store.totalAuditEntryCount, 3)

        let afterAppend = await store.loadAuditEntries()
        XCTAssertTrue(store.hasCachedAuditEntries)
        XCTAssertEqual(afterAppend.map(\.date), ["2025-01-20", "2025-01-10", "2025-01-01"])
        let versionAfterAppend = store.auditContentVersion

        // Rename affecting ticker/platform must invalidate audit entries.
        let renamed = await store.renameFund(from: fund.id, platform: "audit2", ticker: "post", config: nonAuditConfig)
        XCTAssertTrue(renamed)
        XCTAssertGreaterThan(store.auditContentVersion, versionAfterAppend)
        XCTAssertFalse(store.hasCachedAuditEntries)
        let afterRename = await store.loadAuditEntries()
        XCTAssertEqual(afterRename.first?.ticker, "post")
        XCTAssertEqual(afterRename.first?.platform, "audit2")

        #if DEBUG
        let versionBeforePreview = store.auditContentVersion
        store.seedForPreview([fund], asOfDate: "2025-01-20")
        XCTAssertGreaterThan(store.auditContentVersion, versionBeforePreview)
        XCTAssertFalse(store.hasCachedAuditEntries, "seedForPreview leaves _auditEntries nil for lazy fallback")
        XCTAssertEqual(store.auditEntries.count, 2)
        XCTAssertTrue(store.hasCachedAuditEntries, "accessing auditEntries after seedForPreview populates fallback cache")
        #endif
    }

    func testStaleRecomputeDoesNotOverwriteNewerAuditEntries() async {
        let fund = makeFund(platform: "audit", ticker: "race", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ])
        let fake = FakeFundStore(seed: [fund])
        let shouldPause = OSAllocatedUnfairLock(initialState: false)
        let gate = RecomputeGate()
        let store = FundDataStore(store: fake, beforeApplyingRecompute: {
            if shouldPause.withLock({ $0 }) { await gate.pauseOnce() }
        })
        await store.loadIfNeeded()

        shouldPause.withLock { $0 = true }
        let older = Task {
            await store.appendEntry(
                fundId: fund.id,
                entry: FundEntry(date: "2025-01-05", value: 1100, action: .BUY, amount: 100)
            )
        }
        await gate.waitForCalls(1)

        await store.appendEntry(
            fundId: fund.id,
            entry: FundEntry(date: "2025-01-10", value: 1200, action: .BUY, amount: 100)
        )
        await gate.release()
        _ = await older.value

        XCTAssertFalse(store.hasCachedAuditEntries)
        let loaded = await store.loadAuditEntries()
        XCTAssertTrue(store.hasCachedAuditEntries)
        XCTAssertEqual(loaded.map(\.date), ["2025-01-10", "2025-01-05", "2025-01-01"])
    }

    func testConcurrentMutationDuringLoadAuditEntriesDiscardsStaleBuild() async {
        let fund = makeFund(platform: "audit", ticker: "concurrent", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ])
        let fake = FakeFundStore(seed: [fund])
        let gate = RecomputeGate()
        let store = FundDataStore(store: fake, beforeCachingAuditEntries: {
            await gate.pauseOnce()
        })
        await store.loadIfNeeded()

        let inFlight = Task { await store.loadAuditEntries() }
        await gate.waitForCalls(1)

        // Commit a mutation while the detached build for the older snapshot is suspended.
        _ = await store.appendEntry(
            fundId: fund.id,
            entry: FundEntry(date: "2025-01-10", value: 1200, action: .BUY, amount: 200)
        )
        XCTAssertFalse(store.hasCachedAuditEntries)

        await gate.release()
        let result = await inFlight.value

        XCTAssertTrue(store.hasCachedAuditEntries)
        XCTAssertEqual(result.map(\.date), ["2025-01-10", "2025-01-01"])
        XCTAssertEqual(store.auditEntries.map(\.date), ["2025-01-10", "2025-01-01"])
    }

    func testOptimisticAppendInvalidatesAuditCacheBeforeRecomputeCompletes() async {
        let fund = makeFund(platform: "audit", ticker: "optimistic", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ])
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], batchPersistenceGate: gate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let initial = await store.loadAuditEntries()
        XCTAssertEqual(initial.map(\.date), ["2025-01-01"])
        XCTAssertTrue(store.hasCachedAuditEntries)

        let pending = Task {
            await store.appendEntry(
                fundId: fund.id,
                entry: FundEntry(date: "2025-01-10", value: 1250, action: .BUY, amount: 250)
            )
        }
        await gate.waitUntilHeld()

        // Even before disk persistence and recomputeWith finish, the optimistic write
        // must have invalidated the old cache so callers never observe stale audit entries.
        XCTAssertFalse(store.hasCachedAuditEntries)
        XCTAssertEqual(store.totalAuditEntryCount, 2)
        XCTAssertEqual(store.auditEntries.map(\.date), ["2025-01-10", "2025-01-01"])

        await gate.release()
        _ = await pending.value
        XCTAssertEqual(store.auditEntries.map(\.date), ["2025-01-10", "2025-01-01"])
    }

    func testConfigReconciliationInvalidatesAuditEntriesOnlyWhenAuditIdentityChanges() async throws {
        let fund = makeFund(platform: "audit", ticker: "identity", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ])
        let fake = FakeFundStore(seed: [fund])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let initial = await store.loadAuditEntries()
        XCTAssertEqual(initial.map(\.fundId), [fund.id])
        XCTAssertTrue(store.hasCachedAuditEntries)
        let versionAfterLoad = store.auditContentVersion

        // Changing non-identity config fields (even unused config.ticker/platform when
        // FundData's actual (id, ticker, platform) tuple does not change) keeps cache valid.
        var nonIdentityConfig = fund.config
        nonIdentityConfig.target_apy = 0.35
        nonIdentityConfig.ticker = "ignored"
        nonIdentityConfig.platform = "ignored"
        _ = await store.updateConfig(fundId: fund.id, config: nonIdentityConfig)
        XCTAssertEqual(store.auditContentVersion, versionAfterLoad)
        XCTAssertTrue(store.hasCachedAuditEntries)

        // Status-only transition with unchanged audit identity keeps cache valid.
        let closed = await store.setFundStatus(fundId: fund.id, expected: .active, to: .closed)
        XCTAssertTrue(closed)
        XCTAssertEqual(store.auditContentVersion, versionAfterLoad)
        XCTAssertTrue(store.hasCachedAuditEntries)

        // Reconciling a config change that alters FundData.id (via config.fund_id)
        // must advance auditContentVersion and invalidate the cached audit entries.
        var updatedIdentityConfig = nonIdentityConfig
        updatedIdentityConfig.status = .closed
        updatedIdentityConfig.fund_id = "audit-reconciled-id"
        _ = await store.updateConfig(fundId: fund.id, config: updatedIdentityConfig)
        XCTAssertGreaterThan(store.auditContentVersion, versionAfterLoad)
        XCTAssertFalse(store.hasCachedAuditEntries)
        let afterIdentityUpdate = await store.loadAuditEntries()
        XCTAssertEqual(afterIdentityUpdate.map(\.fundId), ["audit-reconciled-id"])

        // Status mismatch reconciliation carrying a changed on-disk fund_id must also invalidate.
        let mismatchFund = makeFund(platform: "audit", ticker: "mismatch", entries: [
            FundEntry(date: "2025-01-01", value: 500, action: .BUY, amount: 500),
        ])
        let mismatchFake = FakeFundStore(seed: [mismatchFund])
        let mismatchStore = FundDataStore(store: mismatchFake)
        await mismatchStore.loadIfNeeded()
        _ = await mismatchStore.loadAuditEntries()
        XCTAssertTrue(mismatchStore.hasCachedAuditEntries)
        let mismatchVersionBefore = mismatchStore.auditContentVersion

        var diskConfig = mismatchFund.config
        diskConfig.status = .closed
        diskConfig.fund_id = "audit-disk-id"
        _ = try await mismatchFake.updateConfig(fundId: mismatchFund.id, config: diskConfig)
        let mismatchResult = await mismatchStore.setFundStatus(
            fundId: mismatchFund.id,
            expected: .active,
            to: .closed
        )
        XCTAssertFalse(mismatchResult)
        XCTAssertNotNil(mismatchStore.fund(byId: "audit-disk-id"))
        XCTAssertGreaterThan(mismatchStore.auditContentVersion, mismatchVersionBefore)
        XCTAssertFalse(mismatchStore.hasCachedAuditEntries)
    }

    func testFundTypeChangeInvalidatesCachedAuditEntriesAndTotals() async throws {
        let entries: [FundEntry] = [
            FundEntry(date: "2025-03-01", value: 5000, action: .BUY, amount: 1000, fee: 2.5),
            FundEntry(date: "2025-03-05", value: 5000, action: .INTEREST, amount: 20, cash_interest: 5),
            FundEntry(date: "2025-03-10", value: 5000, action: .FEE, amount: -4),
        ]
        let legacyFund = FundData(
            platform: "audit",
            ticker: "typechange",
            config: FundConfig(fund_type: nil, status: .active),
            entries: entries
        )
        let fake = FakeFundStore(seed: [legacyFund])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let initialEntries = await store.loadAuditEntries()
        XCTAssertTrue(initialEntries.allSatisfy { $0.fundType == .stock })
        let initialReport = AuditTrailView.Report(initialEntries)
        XCTAssertEqual(initialReport.cashInterest, 5, accuracy: 0.001)
        XCTAssertEqual(initialReport.interest, 0, accuracy: 0.001)
        XCTAssertEqual(initialReport.fees, 0, accuracy: 0.001)
        XCTAssertTrue(store.hasCachedAuditEntries)
        let versionAfterInitialLoad = store.auditContentVersion

        // nil -> .stock resolves to the same non-derivatives identity and preserves the cache.
        var explicitStockConfig = legacyFund.config
        explicitStockConfig.fund_type = .stock
        _ = await store.updateConfig(fundId: legacyFund.id, config: explicitStockConfig)
        XCTAssertEqual(store.auditContentVersion, versionAfterInitialLoad)
        XCTAssertTrue(store.hasCachedAuditEntries)

        // .stock -> .derivatives via updateConfig must invalidate cached entries and recompute totals.
        var derivativesConfig = explicitStockConfig
        derivativesConfig.fund_type = .derivatives
        _ = await store.updateConfig(fundId: legacyFund.id, config: derivativesConfig)
        XCTAssertGreaterThan(store.auditContentVersion, versionAfterInitialLoad)
        XCTAssertFalse(store.hasCachedAuditEntries)

        let derivEntries = await store.loadAuditEntries()
        XCTAssertTrue(derivEntries.allSatisfy { $0.fundType == .derivatives })
        let derivReport = AuditTrailView.Report(derivEntries)
        XCTAssertEqual(derivReport.interest, 20, accuracy: 0.001)
        XCTAssertEqual(derivReport.cashInterest, 0, accuracy: 0.001)
        XCTAssertEqual(derivReport.fees, 6.5, accuracy: 0.001)
        let versionAfterDerivativesLoad = store.auditContentVersion

        // Persisted status update (.updated) carrying a disk-side fund_type change must invalidate.
        var diskCashConfig = derivativesConfig
        diskCashConfig.fund_type = .cash
        _ = try await fake.updateConfig(fundId: legacyFund.id, config: diskCashConfig)
        let updatedStatus = await store.setFundStatus(
            fundId: legacyFund.id,
            expected: .active,
            to: .closed
        )
        XCTAssertTrue(updatedStatus)
        XCTAssertGreaterThan(store.auditContentVersion, versionAfterDerivativesLoad)
        XCTAssertFalse(store.hasCachedAuditEntries)
        let cashEntries = await store.loadAuditEntries()
        XCTAssertTrue(cashEntries.allSatisfy { $0.fundType == .cash })
        let cashReport = AuditTrailView.Report(cashEntries)
        XCTAssertEqual(cashReport.cashInterest, 5, accuracy: 0.001)
        XCTAssertEqual(cashReport.interest, 0, accuracy: 0.001)
        XCTAssertEqual(cashReport.fees, 0, accuracy: 0.001)

        // Persisted status mismatch reconciliation carrying a disk-side fund_type change must invalidate.
        let mismatchFund = FundData(
            platform: "audit",
            ticker: "typemismatch",
            config: FundConfig(fund_type: .derivatives, status: .active),
            entries: entries
        )
        let mismatchFake = FakeFundStore(seed: [mismatchFund])
        let mismatchStore = FundDataStore(store: mismatchFake)
        await mismatchStore.loadIfNeeded()
        let beforeMismatch = await mismatchStore.loadAuditEntries()
        XCTAssertEqual(AuditTrailView.Report(beforeMismatch).fees, 6.5, accuracy: 0.001)
        XCTAssertTrue(mismatchStore.hasCachedAuditEntries)
        let mismatchVersionBefore = mismatchStore.auditContentVersion

        var diskLegacyConfig = mismatchFund.config
        diskLegacyConfig.status = .closed
        diskLegacyConfig.fund_type = nil
        _ = try await mismatchFake.updateConfig(fundId: mismatchFund.id, config: diskLegacyConfig)
        let mismatchResult = await mismatchStore.setFundStatus(
            fundId: mismatchFund.id,
            expected: .active,
            to: .closed
        )
        XCTAssertFalse(mismatchResult)
        XCTAssertGreaterThan(mismatchStore.auditContentVersion, mismatchVersionBefore)
        XCTAssertFalse(mismatchStore.hasCachedAuditEntries)
        let afterMismatch = await mismatchStore.loadAuditEntries()
        XCTAssertTrue(afterMismatch.allSatisfy { $0.fundType == .stock })
        let afterMismatchReport = AuditTrailView.Report(afterMismatch)
        XCTAssertEqual(afterMismatchReport.cashInterest, 5, accuracy: 0.001)
        XCTAssertEqual(afterMismatchReport.interest, 0, accuracy: 0.001)
        XCTAssertEqual(afterMismatchReport.fees, 0, accuracy: 0.001)
    }

    func testAuditDefaultFromDateUsesStoreEarliestMetadataWithoutMaterializingAuditEntries() async throws {
        let btc = makeFund(platform: "coinbase", ticker: "BTC", entries: [
            FundEntry(date: "2021-03-15", value: 1000, action: .BUY, amount: 500),
            FundEntry(date: "2024-06-01", value: 1500, action: .HOLD),
        ])
        let aapl = makeFund(platform: "robinhood", ticker: "AAPL", entries: [
            FundEntry(date: "2025-02-10", value: 400, action: .BUY, amount: 400),
        ])
        let fake = FakeFundStore(seed: [btc, aapl])
        let store = FundDataStore(store: fake)
        let reference = parseISODate("2025-03-15")

        // Before initial load completes, From-date filter must be disabled so clicking
        // cannot fall back to 30 days and silently filter older history.
        XCTAssertTrue(AuditTrailView.isFromDateFilterDisabled(for: store))

        await store.loadIfNeeded()
        XCTAssertFalse(AuditTrailView.isFromDateFilterDisabled(for: store))
        XCTAssertFalse(store.hasCachedAuditEntries)

        // Even before loadAuditEntries() runs, From-date must pick the exact earliest
        // fund entry (2021-03-15), NOT the 30-day fallback, without populating _auditEntries.
        let initialDefault = AuditTrailView.defaultFromDate(for: store, referenceDate: reference)
        XCTAssertEqual(isoDateFormatter.string(from: initialDefault), "2021-03-15")
        XCTAssertFalse(store.hasCachedAuditEntries, "earliestAuditEntryDate must not materialize [AuditEntry]")

        // Even when AuditTrailView holds a narrowed filtered completedReport (AAPL only -> 2025-02-10),
        // From-date must still derive from the full store metadata (2021-03-15), not the filtered report.
        var reportState = AuditTrailView.ReportState()
        let filteredKey = AuditTrailView.makeFilterKey(store: store, ticker: "AAPL")
        let computedFiltered = await AuditTrailView.loadAndComputeReport(from: store, for: filteredKey)
        let filteredReport = try XCTUnwrap(computedFiltered)
        XCTAssertTrue(reportState.publish(filteredReport, for: filteredKey, currentVisibleKey: filteredKey))
        XCTAssertEqual(filteredReport.entries.map(\.date), ["2025-02-10"])
        let defaultWithFilteredReport = AuditTrailView.defaultFromDate(for: store, referenceDate: reference)
        XCTAssertEqual(isoDateFormatter.string(from: defaultWithFilteredReport), "2021-03-15")

        // Adding an earlier entry updates the default immediately.
        await store.appendEntry(
            fundId: btc.id,
            entry: FundEntry(date: "2019-06-01", value: 250, action: .BUY, amount: 250)
        )
        let afterEarlierAdd = AuditTrailView.defaultFromDate(for: store, referenceDate: reference)
        XCTAssertEqual(isoDateFormatter.string(from: afterEarlierAdd), "2019-06-01")

        // Deleting the earliest fund advances default From-date to the remaining fund's earliest entry.
        await store.deleteFund(id: btc.id)
        let afterDeleteBTC = AuditTrailView.defaultFromDate(for: store, referenceDate: reference)
        XCTAssertEqual(isoDateFormatter.string(from: afterDeleteBTC), "2025-02-10")

        // Emptying the ledger falls back to 30 days before referenceDate instead of stale retained entries.
        await store.deleteFund(id: aapl.id)
        let emptyDefault = AuditTrailView.defaultFromDate(for: store, referenceDate: reference)
        let expectedFallback = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -30, to: reference))
        XCTAssertEqual(isoDateFormatter.string(from: emptyDefault), isoDateFormatter.string(from: expectedFallback))
    }

    func testEarliestISODateHelperHandlesCanonicalNonCanonicalMalformedAndEmptyInputs() throws {
        // Empty and malformed-only sequences return nil.
        XCTAssertNil(earliestISODate(in: [String]()))
        XCTAssertNil(earliestISODate(in: ["", "not-a-date", "2025-02-29", "2025-13-01"]))

        // Non-canonical "2024-5-9" beats lexicographically smaller canonical "2024-06-01".
        let mixedNonCanonicalEarlier = ["2025-03-15", "2025-02-29", "2024-06-01", "2024-5-9", "not-a-date"]
        let nonCanonicalWinner = try XCTUnwrap(earliestISODate(in: mixedNonCanonicalEarlier))
        XCTAssertEqual(isoDateFormatter.string(from: nonCanonicalWinner), "2024-05-09")

        // Canonical "2023-01-10" beats non-canonical "2024-5-9".
        let mixedCanonicalEarlier = mixedNonCanonicalEarlier + ["2023-01-10"]
        let canonicalWinner = try XCTUnwrap(earliestISODate(in: mixedCanonicalEarlier))
        XCTAssertEqual(isoDateFormatter.string(from: canonicalWinner), "2023-01-10")

        // Non-canonical only (no canonical dates) + malformed strings, exercised via lazy sequence.
        let nonCanonicalOnly = ["", "2024-12-1", "2024-5-9", "bad"]
        let nonCanonicalOnlyWinner = try XCTUnwrap(earliestISODate(in: nonCanonicalOnly.lazy.map { $0 }))
        XCTAssertEqual(isoDateFormatter.string(from: nonCanonicalOnlyWinner), "2024-05-09")
    }

    func testFundDataStoreEarliestAuditEntryDateHandlesNonCanonicalMalformedAndEmptyInputs() async throws {
        // Empty store returns nil without materializing audit entries.
        let emptyStore = FundDataStore(store: FakeFundStore(seed: []))
        await emptyStore.loadIfNeeded()
        XCTAssertNil(emptyStore.earliestAuditEntryDate)
        XCTAssertFalse(emptyStore.hasCachedAuditEntries)

        // Malformed-only entries return nil.
        let malformedFund = makeFund(platform: "coinbase", ticker: "BAD", entries: [
            FundEntry(date: "", value: 100),
            FundEntry(date: "not-a-date", value: 100),
            FundEntry(date: "2025-02-29", value: 100),
        ])
        let malformedStore = FundDataStore(store: FakeFundStore(seed: [malformedFund]))
        await malformedStore.loadIfNeeded()
        XCTAssertNil(malformedStore.earliestAuditEntryDate)
        XCTAssertFalse(malformedStore.hasCachedAuditEntries)

        // Mixed canonical, non-canonical, and malformed dates across funds:
        // "2024-5-9" must beat lexicographically smaller "2024-06-01".
        let btc = makeFund(platform: "coinbase", ticker: "BTC", entries: [
            FundEntry(date: "2025-03-15", value: 1000, action: .BUY, amount: 500),
            FundEntry(date: "2025-02-29", value: 1000),
            FundEntry(date: "2024-06-01", value: 1500, action: .HOLD),
        ])
        let eth = makeFund(platform: "coinbase", ticker: "ETH", entries: [
            FundEntry(date: "not-a-date", value: 200),
            FundEntry(date: "2024-5-9", value: 300, action: .HOLD),
        ])
        let store = FundDataStore(store: FakeFundStore(seed: [btc, eth]))
        await store.loadIfNeeded()
        let mixedEarliest = try XCTUnwrap(store.earliestAuditEntryDate)
        XCTAssertEqual(isoDateFormatter.string(from: mixedEarliest), "2024-05-09")
        XCTAssertFalse(store.hasCachedAuditEntries)

        // Appending an earlier canonical date invalidates the cache and updates earliestAuditEntryDate.
        await store.appendEntry(
            fundId: btc.id,
            entry: FundEntry(date: "2023-01-10", value: 250, action: .BUY, amount: 250)
        )
        let canonicalEarliest = try XCTUnwrap(store.earliestAuditEntryDate)
        XCTAssertEqual(isoDateFormatter.string(from: canonicalEarliest), "2023-01-10")
        XCTAssertFalse(store.hasCachedAuditEntries)

        // Deleting the fund with the canonical date falls back to the non-canonical-only fund.
        await store.deleteFund(id: btc.id)
        let nonCanonicalOnlyEarliest = try XCTUnwrap(store.earliestAuditEntryDate)
        XCTAssertEqual(isoDateFormatter.string(from: nonCanonicalOnlyEarliest), "2024-05-09")
        XCTAssertFalse(store.hasCachedAuditEntries)
    }

    func testAuditReportExportDisabledAndPublicationFencedDuringInFlightMutations() async throws {
        let fundA = makeFund(platform: "coinbase", ticker: "BTC", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ])
        let fake = FakeFundStore(seed: [fundA])
        let gate = RecomputeGate()
        let shouldPause = OSAllocatedUnfairLock(initialState: false)
        let store = FundDataStore(store: fake, beforeApplyingRecompute: {
            if shouldPause.withLock({ $0 }) {
                await gate.pauseOnce()
            }
        })
        await store.loadIfNeeded()

        var reportState = AuditTrailView.ReportState()
        let settledKey = AuditTrailView.makeFilterKey(store: store)
        let computedInitial = await AuditTrailView.loadAndComputeReport(from: store, for: settledKey)
        let initialReport = try XCTUnwrap(computedInitial)
        XCTAssertTrue(reportState.publish(initialReport, for: settledKey, currentVisibleKey: settledKey))
        XCTAssertEqual(reportState.exportableEntries(for: AuditTrailView.makeFilterKey(store: store))?.count, 1)

        // Pause recomputeWith before store.revision increments while deleteFund is in flight.
        let revisionBeforeDelete = store.revision
        shouldPause.withLock { $0 = true }
        let deleteTask = Task { await store.deleteFund(id: fundA.id) }
        await gate.waitForCalls(1)

        // store.revision has not incremented yet, but auditContentVersion has already advanced.
        XCTAssertEqual(store.revision, revisionBeforeDelete)
        let visibleDuringDelete = AuditTrailView.makeFilterKey(store: store)
        XCTAssertNotEqual(visibleDuringDelete.revision, settledKey.revision)
        XCTAssertNil(
            reportState.exportableEntries(for: visibleDuringDelete),
            "export must be disabled immediately during deleteFund before store.revision increments"
        )
        XCTAssertTrue(reportState.isRefreshing(for: visibleDuringDelete))
        XCTAssertFalse(
            reportState.publish(initialReport, for: settledKey, currentVisibleKey: visibleDuringDelete),
            "stale pre-delete report must not publish once auditContentVersion advances"
        )

        await gate.release()
        let deleted = await deleteTask.value
        XCTAssertTrue(deleted)
        XCTAssertGreaterThan(store.revision, revisionBeforeDelete)
    }

    func testLoadAndComputeReportDiscardsNewEntriesWhenAuditContentVersionAdvancesMidFlight() async throws {
        let fund = makeFund(platform: "audit", ticker: "fence", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ])
        let fake = FakeFundStore(seed: [fund])
        let gate = RecomputeGate()
        let store = FundDataStore(store: fake, beforeCachingAuditEntries: {
            await gate.pauseOnce()
        })
        await store.loadIfNeeded()

        var reportState = AuditTrailView.ReportState()
        let keyV1 = AuditTrailView.makeFilterKey(store: store)
        let inFlightV1 = Task { await AuditTrailView.loadAndComputeReport(from: store, for: keyV1) }
        await gate.waitForCalls(1)

        // Advance auditContentVersion while keyV1's snapshot load is suspended.
        await store.appendEntry(
            fundId: fund.id,
            entry: FundEntry(date: "2025-02-01", value: 1300, action: .BUY, amount: 300)
        )
        await gate.release()

        // Newer V2 entries must never be computed or published under keyV1.
        let discardedReport = await inFlightV1.value
        XCTAssertNil(discardedReport, "loadAndComputeReport must discard results when snapshot version != capturedKey.revision")
        XCTAssertNil(reportState.completedReport)

        // Computing for the current V2 key succeeds and preserves debounce/current-key fencing.
        let keyV2 = AuditTrailView.makeFilterKey(store: store)
        let computedV2 = await AuditTrailView.loadAndComputeReport(from: store, for: keyV2)
        let reportV2 = try XCTUnwrap(computedV2)
        XCTAssertEqual(reportV2.entries.map(\.date), ["2025-02-01", "2025-01-01"])

        let typingVisibleKey = AuditTrailView.makeFilterKey(store: store, ticker: "F")
        XCTAssertFalse(
            reportState.publish(reportV2, for: keyV2, currentVisibleKey: typingVisibleKey),
            "settled report must not publish while visible search query differs during debounce"
        )
        XCTAssertNil(reportState.exportableEntries(for: typingVisibleKey))

        XCTAssertTrue(reportState.publish(reportV2, for: keyV2, currentVisibleKey: keyV2))
        XCTAssertEqual(reportState.exportableEntries(for: keyV2)?.count, 2)
    }

    func testComputeOrResortReportFencesSortOnlyFastPathAndSnapshotFallbackOnAuditContentVersion() async throws {
        let fundAlpha = makeFund(platform: "coinbase", ticker: "Álpha", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ])
        let fundZebra = makeFund(platform: "robinhood", ticker: "Zebra", entries: [
            FundEntry(date: "2025-02-01", value: 1200, action: .BUY, amount: 600),
        ])
        let fake = FakeFundStore(seed: [fundAlpha, fundZebra])
        let gate = RecomputeGate()
        let shouldPauseCache = OSAllocatedUnfairLock(initialState: false)
        let store = FundDataStore(store: fake, beforeCachingAuditEntries: {
            if shouldPauseCache.withLock({ $0 }) {
                await gate.pauseOnce()
            }
        })
        await store.loadIfNeeded()

        // 1. Initial load uses snapshot path and publishes under V1.
        var reportState = AuditTrailView.ReportState()
        let keyV1DateDesc = AuditTrailView.makeFilterKey(store: store, sortColumn: .date, sortDirection: .descending)
        let initialComputed = await AuditTrailView.computeOrResortReport(
            from: store,
            reportState: reportState,
            for: keyV1DateDesc
        )
        let initialReport = try XCTUnwrap(initialComputed)
        XCTAssertTrue(reportState.publish(initialReport, for: keyV1DateDesc, currentVisibleKey: keyV1DateDesc))
        XCTAssertEqual(initialReport.entries.map(\.ticker), ["Zebra", "Álpha"])
        XCTAssertEqual(initialReport.buys, 1100, accuracy: 0.0001)

        // 2. Sort-only update for the same auditContentVersion & filters re-sorts with localized collation
        // and preserves totals without reloading.
        let keyV1FundAsc = AuditTrailView.makeFilterKey(store: store, sortColumn: .fund, sortDirection: .ascending)
        let resortedComputed = await AuditTrailView.computeOrResortReport(
            from: store,
            reportState: reportState,
            for: keyV1FundAsc
        )
        let resortedReport = try XCTUnwrap(resortedComputed)
        XCTAssertEqual(resortedReport.entries.map(\.ticker), ["Álpha", "Zebra"])
        XCTAssertEqual(resortedReport.buys, initialReport.buys, accuracy: 0.0001)
        XCTAssertTrue(reportState.publish(resortedReport, for: keyV1FundAsc, currentVisibleKey: keyV1FundAsc))
        XCTAssertEqual(reportState.exportableEntries(for: keyV1FundAsc)?.map(\.ticker), ["Álpha", "Zebra"])

        // 3. Advance auditContentVersion; stale V1 sort-only key must be discarded and export disabled.
        await store.appendEntry(
            fundId: fundAlpha.id,
            entry: FundEntry(date: "2025-03-01", value: 1400, action: .BUY, amount: 200)
        )
        let keyV2 = AuditTrailView.makeFilterKey(store: store, sortColumn: .fund, sortDirection: .ascending)
        XCTAssertNotEqual(keyV2.revision, keyV1FundAsc.revision)
        XCTAssertNil(reportState.exportableEntries(for: keyV2))

        let staleSortOnlyKey = AuditTrailView.FilterKey(
            revision: keyV1FundAsc.revision,
            platform: nil,
            action: nil,
            ticker: "",
            dateFrom: nil,
            dateTo: nil,
            sortColumn: .fund,
            sortDirection: .descending
        )
        let discardedStale = await AuditTrailView.computeOrResortReport(
            from: store,
            reportState: reportState,
            for: staleSortOnlyKey
        )
        XCTAssertNil(discardedStale, "computeOrResortReport must discard sort-only requests for outdated auditContentVersion")

        // 4. Mid-flight auditContentVersion advance during fallback snapshot load must discard V3 entries under V2 key.
        shouldPauseCache.withLock { $0 = true }
        let inFlightV2 = Task {
            await AuditTrailView.computeOrResortReport(from: store, reportState: reportState, for: keyV2)
        }
        await gate.waitForCalls(1)
        await store.appendEntry(
            fundId: fundZebra.id,
            entry: FundEntry(date: "2025-04-01", value: 1600, action: .BUY, amount: 300)
        )
        await gate.release()

        let discardedMidFlight = await inFlightV2.value
        XCTAssertNil(discardedMidFlight, "computeOrResortReport must discard fallback snapshots when auditContentVersion advances mid-flight")

        // 5. Current V3 key computes fresh entries and restores exportability once published.
        shouldPauseCache.withLock { $0 = false }
        let keyV3 = AuditTrailView.makeFilterKey(store: store, sortColumn: .fund, sortDirection: .ascending)
        let computedV3 = await AuditTrailView.computeOrResortReport(
            from: store,
            reportState: reportState,
            for: keyV3
        )
        let reportV3 = try XCTUnwrap(computedV3)
        XCTAssertEqual(reportV3.entries.count, 4)
        XCTAssertEqual(reportV3.entries.map(\.ticker), ["Álpha", "Álpha", "Zebra", "Zebra"])
        XCTAssertTrue(reportState.publish(reportV3, for: keyV3, currentVisibleKey: keyV3))
        XCTAssertEqual(reportState.exportableEntries(for: keyV3)?.count, 4)
    }

    // MARK: - Progressive Startup Concurrency

    /// Verifies `loadIfNeeded()` runs progressive TSV reads concurrently without
    /// exceeding `FundStore.maxConcurrentDirectoryReads`, loads all readable fund
    /// entries, and still routes `nil` TSV reads into `pendingFunds`.
    func testLoadIfNeededBoundsProgressiveEntryReadsToMaxConcurrentDirectoryReads() async throws {
        let fundCount = 24
        let seededFunds = (0..<fundCount).map { index in
            makeFund(platform: "startup", ticker: "f\(index)", entries: sampleEntries())
        }
        let unreadableIds = Set([seededFunds[3].id, seededFunds[17].id])
        let fake = FakeFundStore(
            seed: seededFunds,
            entryReadDelay: 0.01,
            unreadableEntryIds: unreadableIds
        )
        let store = FundDataStore(store: fake)

        await store.loadIfNeeded()

        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.loadingPhase, .ready)
        XCTAssertEqual(fake.entryReadCount, fundCount)
        XCTAssertEqual(fake.activeEntryReads, 0)
        XCTAssertGreaterThan(fake.peakEntryReads, 1,
                             "progressive startup should read multiple funds concurrently")
        XCTAssertLessThanOrEqual(fake.peakEntryReads, FundStore.maxConcurrentDirectoryReads,
                                 "progressive startup must cap concurrent TSV reads at maxConcurrentDirectoryReads")

        let expectedReadableCount = fundCount - unreadableIds.count
        XCTAssertEqual(store.funds.count, expectedReadableCount)
        XCTAssertEqual(store.loadedFundCount, expectedReadableCount)
        XCTAssertEqual(Set(store.pendingFunds.keys), unreadableIds)
        XCTAssertEqual(store.pendingFundIds, unreadableIds)

        for seeded in seededFunds {
            if unreadableIds.contains(seeded.id) {
                XCTAssertNil(store.fund(byId: seeded.id))
                XCTAssertNotNil(store.pendingFunds[seeded.id])
            } else {
                let loaded = try XCTUnwrap(store.fund(byId: seeded.id))
                XCTAssertEqual(loaded.entries, seeded.entries)
            }
        }
    }

    // MARK: - Batched History Cache Persistence

    /// Thin `FundStoreProtocol` wrapper around `FakeFundStore` that overrides
    /// `updateHistoryCaches` to observe batch vs. single-fund calls, inject partial
    /// missing/failing writes, and coordinate cancellation gates while leaving
    /// `FakeFundStore` itself untouched to verify protocol default compatibility.
    private final class BatchHistoryCacheFakeStore: FundStoreProtocol, @unchecked Sendable {
        private struct Metrics {
            var singleHistoryCacheCalls = 0
            var batchHistoryCacheCalls = 0
            var batchSizes: [Int] = []
            var batchWrittenCounts: [Int] = []
            var events: [String] = []
        }

        private let inner: FakeFundStore
        private let lock = OSAllocatedUnfairLock(initialState: Metrics())
        private let missingIds: Set<String>
        private let failingIds: Set<String>
        private let firstBatchGate: BatchPersistenceGate?

        init(
            seed: [FundData],
            missingIds: Set<String> = [],
            failingIds: Set<String> = [],
            firstBatchGate: BatchPersistenceGate? = nil
        ) {
            self.inner = FakeFundStore(seed: seed)
            self.missingIds = missingIds
            self.failingIds = failingIds
            self.firstBatchGate = firstBatchGate
        }

        var singleHistoryCacheCalls: Int { lock.withLock { $0.singleHistoryCacheCalls } }
        var batchHistoryCacheCalls: Int { lock.withLock { $0.batchHistoryCacheCalls } }
        var batchSizes: [Int] { lock.withLock { $0.batchSizes } }
        var batchWrittenCounts: [Int] { lock.withLock { $0.batchWrittenCounts } }
        var events: [String] { lock.withLock { $0.events } }

        func recordEvent(_ event: String) {
            lock.withLock { $0.events.append(event) }
        }

        func storedFund(_ id: String) -> FundData? { inner.storedFund(id) }

        nonisolated var isICloud: Bool { inner.isICloud }
        func resolveStorageLocation() async { await inner.resolveStorageLocation() }
        func hasICloudAccount() async -> Bool { inner.hasICloudAccount() }
        func retryICloudIfNeeded(maxAttempts: Int, delay: Duration) async -> Bool {
            await inner.retryICloudIfNeeded(maxAttempts: maxAttempts, delay: delay)
        }
        func migrateToICloudIfNeeded() async throws { try await inner.migrateToICloudIfNeeded() }
        func takeSyncConflicts() async -> [SyncConflictRecord] { await inner.takeSyncConflicts() }
        nonisolated func readAllFundConfigs() throws -> FundConfigListing { inner.readAllFundConfigs() }
        nonisolated func readFundEntries(id: String) -> [FundEntry]? { inner.readFundEntries(id: id) }
        nonisolated func requestPendingICloudDownloads() { inner.requestPendingICloudDownloads() }
        nonisolated func hasDownloadedFundFiles(id: String) -> Bool { inner.hasDownloadedFundFiles(id: id) }
        func readFundDirectory() async throws -> FundDirectorySnapshot { try await inner.readFundDirectory() }
        func writeFund(_ fund: FundData, allowClearingEntries: Bool) async throws {
            try await inner.writeFund(fund, allowClearingEntries: allowClearingEntries)
        }
        func appendEntry(fundId: String, entry: FundEntry) async throws {
            try await inner.appendEntry(fundId: fundId, entry: entry)
        }
        func replaceEntries(fundId: String, entries: [FundEntry], allowClearingEntries: Bool) async throws {
            try await inner.replaceEntries(fundId: fundId, entries: entries, allowClearingEntries: allowClearingEntries)
        }
        @discardableResult
        func updateConfig(fundId: String, config: FundConfig) async throws -> Bool {
            try await inner.updateConfig(fundId: fundId, config: config)
        }
        func updateFundStatus(
            fundId: String,
            expected: FundStatus?,
            to status: FundStatus
        ) async throws -> FundStatusUpdateResult {
            try await inner.updateFundStatus(fundId: fundId, expected: expected, to: status)
        }
        @discardableResult
        func updateHistoryCache(fundId: String, cache: FundHistoryCache?) async throws -> Bool {
            lock.withLock {
                $0.singleHistoryCacheCalls += 1
                $0.events.append("updateHistoryCache")
            }
            return try await inner.updateHistoryCache(fundId: fundId, cache: cache)
        }
        func updateHistoryCaches(_ updates: [(fundId: String, cache: FundHistoryCache?)]) async -> HistoryCacheBatchResult {
            let callIndex = lock.withLock { state -> Int in
                state.batchHistoryCacheCalls += 1
                state.batchSizes.append(updates.count)
                state.events.append("updateHistoryCaches")
                return state.batchHistoryCacheCalls
            }
            if callIndex == 1, let firstBatchGate {
                await firstBatchGate.hold()
            }

            var result = HistoryCacheBatchResult()
            for update in updates {
                guard !Task.isCancelled else { break }
                if missingIds.contains(update.fundId) { continue }
                if failingIds.contains(update.fundId) {
                    result.failures.append(.init(fundId: update.fundId, error: CocoaError(.fileWriteOutOfSpace)))
                    continue
                }
                do {
                    if try await inner.updateHistoryCache(fundId: update.fundId, cache: update.cache) {
                        result.writtenFundIds.insert(update.fundId)
                    }
                } catch {
                    result.failures.append(.init(fundId: update.fundId, error: error))
                }
            }
            let writtenCount = result.writtenFundIds.count
            lock.withLock { $0.batchWrittenCounts.append(writtenCount) }
            if callIndex == 1, let firstBatchGate {
                await firstBatchGate.noteReplacementAttempted()
            }
            return result
        }
        func deleteFund(id: String) async throws { try await inner.deleteFund(id: id) }
        func deletePlatform(named platform: String) async throws -> Int {
            try await inner.deletePlatform(named: platform)
        }
        func backupFund(id: String) async throws -> URL { try await inner.backupFund(id: id) }
        func dataStats() async -> FundStore.DataStats { await inner.dataStats() }
        func testFundCount() async -> Int { await inner.testFundCount() }
        func importFromDirectory(_ sourceDir: URL) async throws -> Int { try await inner.importFromDirectory(sourceDir) }
        func backupJSONFundCount(_ jsonURL: URL) async throws -> Int { try await inner.backupJSONFundCount(jsonURL) }
        func importFromBackupJSON(_ jsonURL: URL) async throws -> Int { try await inner.importFromBackupJSON(jsonURL) }
        func replaceAllFundsFromBackupJSON(_ jsonURL: URL) async throws -> Int {
            try await inner.replaceAllFundsFromBackupJSON(jsonURL)
        }
        func exportToBackupJSON() async throws -> URL { try await inner.exportToBackupJSON() }
        func backupAndClearFunds() async throws -> (count: Int, backupURL: URL?) {
            try await inner.backupAndClearFunds()
        }
        func loadTestData() async throws -> Int { try await inner.loadTestData() }
        func deleteTestFunds() async throws -> Int { try await inner.deleteTestFunds() }
    }

    /// Counts `@Observable` property mutations on `FundDataStore` during a history-cache patch pass.
    @MainActor
    private final class ObservationCounter {
        var fundsChanges = 0
        var summariesChanges = 0
        var summaryMapChanges = 0
        private var active = true

        func stop() { active = false }

        func track(_ store: FundDataStore) {
            trackFunds(store)
            trackSummaries(store)
            trackSummaryMap(store)
        }

        private func trackFunds(_ store: FundDataStore) {
            withObservationTracking {
                _ = store.funds
            } onChange: { [weak self, weak store] in
                MainActor.assumeIsolated {
                    guard let self, let store, self.active else { return }
                    self.fundsChanges += 1
                    self.trackFunds(store)
                }
            }
        }

        private func trackSummaries(_ store: FundDataStore) {
            withObservationTracking {
                _ = store.summaries
            } onChange: { [weak self, weak store] in
                MainActor.assumeIsolated {
                    guard let self, let store, self.active else { return }
                    self.summariesChanges += 1
                    self.trackSummaries(store)
                }
            }
        }

        private func trackSummaryMap(_ store: FundDataStore) {
            withObservationTracking {
                _ = store.summaryMap
            } onChange: { [weak self, weak store] in
                MainActor.assumeIsolated {
                    guard let self, let store, self.active else { return }
                    self.summaryMapChanges += 1
                    self.trackSummaryMap(store)
                }
            }
        }
    }

    private func makeClosedFund(platform: String, ticker: String) -> FundData {
        let config = FundConfig(
            fund_type: .stock,
            status: .closed,
            target_apy: 0.12,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 50,
            cash_apy: 0.05,
            manage_cash: true,
            accumulate: true
        )
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, cash: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-06-01", value: 0, cash: 0, action: .SELL, amount: 1200, shares: 10)
        ]
        return FundData(platform: platform, ticker: ticker, config: config, entries: entries)
    }

    func testDefaultProtocolExtensionPersistsHistoryCachesViaFakeFundStore() async throws {
        let closedFunds = (0..<3).map { makeClosedFund(platform: "compat", ticker: "c\($0)") }
        let fake = FakeFundStore(seed: closedFunds)
        let dataStore = FundDataStore(store: fake, onLocalWrite: {})

        await dataStore.loadIfNeeded()
        await dataStore.waitForHistoryCachePersistence()

        for fund in closedFunds {
            let persisted = try XCTUnwrap(fake.storedFund(fund.id)?.config.history_cache)
            XCTAssertEqual(dataStore.fund(byId: fund.id)?.config.history_cache, persisted)
            XCTAssertEqual(dataStore.summary(byId: fund.id)?.fund.config.history_cache, persisted)
        }
    }

    func testPersistHistoryCachesUsesSingleBatchCallAndSingleMainActorObservationPass() async throws {
        let closedFunds = (0..<60).map { makeClosedFund(platform: "batch", ticker: "c\($0)") }
        let activeFund = makeFund(platform: "batch", ticker: "active", entries: sampleEntries())
        let missingIds = Set(closedFunds[0..<6].map(\.id))
        let failingIds = Set(closedFunds[6..<12].map(\.id))
        let gate = BatchPersistenceGate()
        let batchStore = BatchHistoryCacheFakeStore(
            seed: closedFunds + [activeFund],
            missingIds: missingIds,
            failingIds: failingIds,
            firstBatchGate: gate
        )
        let dataStore = FundDataStore(store: batchStore, onLocalWrite: {})

        await dataStore.loadIfNeeded()
        await gate.waitUntilHeld()

        let counter = ObservationCounter()
        counter.track(dataStore)
        await gate.release()
        await dataStore.waitForHistoryCachePersistence()
        counter.stop()

        XCTAssertEqual(batchStore.batchHistoryCacheCalls, 1)
        XCTAssertEqual(batchStore.singleHistoryCacheCalls, 0)
        XCTAssertEqual(batchStore.batchSizes, [60])
        XCTAssertEqual(counter.fundsChanges, 1, "funds should mutate once per batch")
        XCTAssertEqual(counter.summariesChanges, 1, "summaries should mutate once per batch")
        XCTAssertEqual(counter.summaryMapChanges, 1, "summaryMap should mutate once per batch")
        XCTAssertNotNil(dataStore.lastDiskWriteError, "per-fund failures must still be reported")

        for fund in closedFunds {
            if missingIds.contains(fund.id) || failingIds.contains(fund.id) {
                XCTAssertNil(dataStore.fund(byId: fund.id)?.config.history_cache)
                XCTAssertNil(dataStore.summary(byId: fund.id)?.fund.config.history_cache)
                XCTAssertNil(dataStore.summaries.first(where: { $0.fund.id == fund.id })?.fund.config.history_cache)
            } else {
                let cache = try XCTUnwrap(dataStore.fund(byId: fund.id)?.config.history_cache)
                XCTAssertEqual(dataStore.summary(byId: fund.id)?.fund.config.history_cache, cache)
                XCTAssertEqual(dataStore.summaries.first(where: { $0.fund.id == fund.id })?.fund.config.history_cache, cache)
            }
        }

        // Verify fundMetricsCache was also patched: a subsequent edit to the active fund
        // reuses the cached closed-fund summaries with their persisted history_cache intact.
        let sampleWrittenId = closedFunds[20].id
        let expectedCache = try XCTUnwrap(dataStore.fund(byId: sampleWrittenId)?.config.history_cache)
        await dataStore.appendEntry(
            fundId: activeFund.id,
            entry: FundEntry(date: "2025-02-01", value: 1800, cash: 0, action: .HOLD, shares: 10)
        )
        XCTAssertEqual(dataStore.summary(byId: sampleWrittenId)?.fund.config.history_cache, expectedCache)
    }

    func testPersistHistoryCachesCancellationStopsWritesAndPreventsRace() async throws {
        let closedFunds = (0..<5).map { makeClosedFund(platform: "cancel", ticker: "c\($0)") }
        let activeFund = makeFund(platform: "cancel", ticker: "active", entries: sampleEntries())
        let gate = BatchPersistenceGate()
        let batchStore = BatchHistoryCacheFakeStore(
            seed: closedFunds + [activeFund],
            firstBatchGate: gate
        )
        let dataStore = FundDataStore(store: batchStore, onLocalWrite: {})

        await dataStore.loadIfNeeded()
        await gate.waitUntilHeld()

        // A new mutation triggers recomputeWith, which cancels the first historyCacheTask
        // and schedules a fresh batch.
        await dataStore.appendEntry(
            fundId: activeFund.id,
            entry: FundEntry(date: "2025-02-01", value: 1800, cash: 0, action: .HOLD, shares: 10)
        )
        await gate.release()
        await gate.waitForReplacementAttempt()
        await dataStore.waitForHistoryCachePersistence()

        XCTAssertEqual(batchStore.batchHistoryCacheCalls, 2)
        // The first (cancelled) batch must stop before writing any funds; the second writes all 5.
        XCTAssertTrue(batchStore.batchWrittenCounts.contains(0))
        XCTAssertTrue(batchStore.batchWrittenCounts.contains(closedFunds.count))
        for fund in closedFunds {
            let persisted = try XCTUnwrap(batchStore.storedFund(fund.id)?.config.history_cache)
            XCTAssertEqual(dataStore.fund(byId: fund.id)?.config.history_cache, persisted)
            XCTAssertEqual(dataStore.summary(byId: fund.id)?.fund.config.history_cache, persisted)
        }
    }

    func testPersistHistoryCachesMarksLocalWriteBeforeAndAfterBatch() async {
        // 1. When at least one file is written, markLocalWrite runs before the batch
        //    starts and again after completion.
        let closedFunds = (0..<3).map { makeClosedFund(platform: "sync", ticker: "c\($0)") }
        let writtenStore = BatchHistoryCacheFakeStore(seed: closedFunds)
        let dataStore = FundDataStore(store: writtenStore, onLocalWrite: {
            writtenStore.recordEvent("markLocalWrite")
        })

        await dataStore.loadIfNeeded()
        await dataStore.waitForHistoryCachePersistence()

        XCTAssertEqual(writtenStore.events, ["markLocalWrite", "updateHistoryCaches", "markLocalWrite"])

        // 2. When 0 files are written (e.g. files not yet on disk), markLocalWrite runs
        //    before the batch begins but is not called a second time after completion.
        let missingStore = BatchHistoryCacheFakeStore(
            seed: closedFunds,
            missingIds: Set(closedFunds.map(\.id))
        )
        let missingDataStore = FundDataStore(store: missingStore, onLocalWrite: {
            missingStore.recordEvent("markLocalWrite")
        })

        await missingDataStore.loadIfNeeded()
        await missingDataStore.waitForHistoryCachePersistence()

        XCTAssertEqual(missingStore.events, ["markLocalWrite", "updateHistoryCaches"])

        // 3. Marking before and after covers a batch exceeding ICloudSyncMonitor's 2.0s debounceInterval.
        let batchStart = Date(timeIntervalSinceReferenceDate: 1_000)
        let debounceCheck = batchStart.addingTimeInterval(2.0)
        let batchEnd = batchStart.addingTimeInterval(2.5)
        let postBatchCheck = batchEnd.addingTimeInterval(2.0)
        let window: TimeInterval = 5.0

        XCTAssertEqual(
            ICloudSyncMonitor.remainingWriteSuppressionInterval(
                lastWriteDate: batchStart,
                now: debounceCheck,
                window: window
            ),
            3.0,
            accuracy: 0.001,
            "pre-batch markLocalWrite must suppress reloads if debounceInterval elapses mid-batch"
        )
        XCTAssertEqual(
            ICloudSyncMonitor.remainingWriteSuppressionInterval(
                lastWriteDate: batchEnd,
                now: postBatchCheck,
                window: window
            ),
            3.0,
            accuracy: 0.001,
            "post-batch markLocalWrite must extend suppression for writes that finished at batch end"
        )
    }

    // MARK: - In-Memory Fund Counts & Stats Coalescing

    func testTestFundCountUsesInMemoryLoadedAndPendingFundsAfterConfigLoad() async {
        let realFund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let loadedTestFund = makeFund(platform: "coinbasetest", ticker: "btc", entries: sampleEntries())
        let pendingTestFund = makeFund(platform: "robinhoodtest", ticker: "tqqq", entries: sampleEntries())
        let fake = FakeFundStore(
            seed: [realFund, loadedTestFund, pendingTestFund],
            unreadableEntryIds: [pendingTestFund.id]
        )
        let store = FundDataStore(store: fake)

        // Before config load, falls back to FundStoreProtocol.testFundCount().
        XCTAssertFalse(store.isConfigLoaded)
        let preLoadCount = await store.testFundCount()
        XCTAssertEqual(preLoadCount, 2)
        XCTAssertEqual(fake.testFundCountCallCount, 1)

        await store.loadIfNeeded()
        XCTAssertTrue(store.isConfigLoaded)
        XCTAssertEqual(store.funds.count, 2)
        XCTAssertEqual(store.pendingFunds.count, 1)

        // After config load, counts both loaded and pending test funds in memory without touching disk.
        let inMemoryCount = await store.testFundCount()
        XCTAssertEqual(inMemoryCount, 2)
        XCTAssertEqual(fake.testFundCountCallCount, 1,
                       "testFundCount() must not call store.testFundCount() once isConfigLoaded is true")
    }

    func testCurrentFundCountUsesInMemoryStateWhenLoadedWithNoPendingFunds() async {
        let fundA = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let fundB = makeFund(platform: "robinhood", ticker: "tqqq", entries: sampleEntries())
        let fake = FakeFundStore(seed: [fundA, fundB])
        let store = FundDataStore(store: fake)

        // Before load completes, falls back to store.dataStats().fundCount.
        XCTAssertFalse(store.isLoaded)
        let preLoadCount = await store.currentFundCount()
        XCTAssertEqual(preLoadCount, 2)
        XCTAssertEqual(fake.dataStatsCallCount, 1)

        await store.loadIfNeeded()
        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.pendingFundCount, 0)

        // Once loaded with no pending funds, returns funds.count without calling store.dataStats().
        let inMemoryCount = await store.currentFundCount()
        XCTAssertEqual(inMemoryCount, 2)
        XCTAssertEqual(fake.dataStatsCallCount, 1,
                       "currentFundCount() must not call store.dataStats() when loaded with no pending funds")
    }

    func testCurrentFundCountFallsBackToDataStatsWhenPendingFundsExist() async {
        let loadedFund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let pendingFund = makeFund(platform: "robinhood", ticker: "tqqq", entries: sampleEntries())
        let fake = FakeFundStore(
            seed: [loadedFund, pendingFund],
            unreadableEntryIds: [pendingFund.id]
        )
        let store = FundDataStore(store: fake)

        await store.loadIfNeeded()
        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.pendingFundCount, 1)

        let count = await store.currentFundCount()
        XCTAssertEqual(count, 2, "must fall back to store.dataStats().fundCount when pending funds exist")
        XCTAssertEqual(fake.dataStatsCallCount, 1)
    }

    func testEntryWriteAndBackupPreflightStatsCallCountsOver100Funds() async {
        let seededFunds = (0..<100).map { index in
            let platform = index < 5 ? "coinbasetest" : "broker"
            return makeFund(platform: platform, ticker: "f\(index)", entries: sampleEntries())
        }
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: seededFunds, batchPersistenceGate: gate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()
        XCTAssertTrue(store.hasSyncedSummaries)
        XCTAssertEqual(fake.dataStatsCallCount, 0)
        XCTAssertEqual(fake.testFundCountCallCount, 0)

        let revisionBeforeWrite = store.revision
        let writeTask = Task {
            await store.appendEntries(writes: [
                (fundId: seededFunds[0].id, entry: FundEntry(date: "2025-02-01", value: 1200, action: .BUY, amount: 100))
            ])
        }

        // Wait until optimistic revision bump has fired and persistence is in flight.
        await gate.waitUntilHeld()
        XCTAssertEqual(store.revision, revisionBeforeWrite + 1)
        XCTAssertFalse(store.hasSyncedSummaries,
                       "optimistic revision bump must leave hasSyncedSummaries false so SettingsView skips premature scan")

        // Simulate SettingsView's gated refresh on the optimistic revision bump: skipped.
        if store.hasSyncedSummaries {
            _ = await store.dataStats()
            _ = await store.testFundCount()
        }
        XCTAssertEqual(fake.dataStatsCallCount, 0)
        XCTAssertEqual(fake.testFundCountCallCount, 0)

        await gate.release()
        let wrote = await writeTask.value
        XCTAssertTrue(wrote)
        XCTAssertEqual(store.revision, revisionBeforeWrite + 2)
        XCTAssertTrue(store.hasSyncedSummaries)

        // Simulate SettingsView's gated refresh on the settled revision bump: 1 dataStats, 0 store.testFundCount.
        if store.hasSyncedSummaries {
            let stats = await store.dataStats()
            let testCount = await store.testFundCount()
            XCTAssertEqual(stats.fundCount, 100)
            XCTAssertEqual(testCount, 5)
        }
        XCTAssertEqual(fake.dataStatsCallCount, 1, "settled write should trigger 1 dataStats() scan")
        XCTAssertEqual(fake.testFundCountCallCount, 0, "testFundCount() must be served from memory")

        // Backup preflight currentFundCount() must not trigger any additional dataStats() scan.
        let preflightCount = await store.currentFundCount()
        XCTAssertEqual(preflightCount, 100)
        XCTAssertEqual(fake.dataStatsCallCount, 1, "backup preflight must not scan disk when loaded")
    }

    func testLoadedNoOpFullAndTargetedReloadKeepSummariesSyncedAndRefreshSettings() async {
        let realA = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let realB = makeFund(platform: "robinhood", ticker: "tqqq", entries: sampleEntries())
        let testFund = makeFund(platform: "coinbasetest", ticker: "eth", entries: sampleEntries())
        let fake = FakeFundStore(seed: [realA, realB, testFund])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()
        let revisionAfterLoad = store.revision
        XCTAssertTrue(store.hasSyncedSummaries)
        XCTAssertTrue(store.hasSettledHealthyState)

        // Ordinary no-op full reload must keep hasSyncedSummaries true and allow Settings refresh.
        await store.reload()
        XCTAssertEqual(store.revision, revisionAfterLoad, "no-op full reload should not bump revision")
        XCTAssertTrue(store.hasSyncedSummaries, "no-op full reload must restore settled summaries state")
        XCTAssertTrue(store.hasSettledHealthyState)

        let fullReloadRefresher = SettingsStatsRefresher()
        let fullKey = SettingsStatsRefreshKey.make(from: store)
        XCTAssertTrue(fullKey.shouldAutoRefresh)
        await fullReloadRefresher.refreshIfNeeded(from: store)
        XCTAssertEqual(fullReloadRefresher.fundCount, 3)
        XCTAssertEqual(fullReloadRefresher.testFundCount, 1)
        XCTAssertNotEqual(fullReloadRefresher.dataSize, "...")
        XCTAssertEqual(fake.dataStatsCallCount, 1)
        XCTAssertEqual(fake.testFundCountCallCount, 0)

        // Ordinary no-op targeted reload must also keep hasSyncedSummaries true and allow Settings refresh.
        await store.reload(fundIds: [realA.id])
        XCTAssertEqual(store.revision, revisionAfterLoad, "no-op targeted reload should not bump revision")
        XCTAssertTrue(store.hasSyncedSummaries, "no-op targeted reload must restore settled summaries state")
        XCTAssertTrue(store.hasSettledHealthyState)

        let targetedReloadRefresher = SettingsStatsRefresher()
        let targetedKey = SettingsStatsRefreshKey.make(from: store)
        XCTAssertTrue(targetedKey.shouldAutoRefresh)
        await targetedReloadRefresher.refreshIfNeeded(from: store)
        XCTAssertEqual(targetedReloadRefresher.fundCount, 3)
        XCTAssertEqual(targetedReloadRefresher.testFundCount, 1)
        XCTAssertEqual(fake.dataStatsCallCount, 2)
        XCTAssertEqual(fake.testFundCountCallCount, 0)
    }

    func testSettingsRefresherPreservesDiskFallbackOnReadErrorAndUnsettledState() async {
        let realFund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let testFund = makeFund(platform: "coinbasetest", ticker: "btc", entries: sampleEntries())
        let fake = FakeFundStore(seed: [realFund, testFund])
        let store = FundDataStore(store: fake)

        // Before initial load (unsettled): Settings still falls back to disk stats.
        XCTAssertFalse(store.isLoaded)
        XCTAssertFalse(store.hasSyncedSummaries)
        let unsettledRefresher = SettingsStatsRefresher()
        XCTAssertTrue(SettingsStatsRefreshKey.make(from: store).shouldAutoRefresh)
        await unsettledRefresher.refreshIfNeeded(from: store)
        XCTAssertEqual(unsettledRefresher.fundCount, 2)
        XCTAssertEqual(unsettledRefresher.testFundCount, 1)
        XCTAssertEqual(fake.dataStatsCallCount, 1)
        XCTAssertEqual(fake.testFundCountCallCount, 1)

        // Load cleanly, then fail a reload to enter readError state. The last-good
        // summaries still match the unchanged funds; readError independently makes
        // the in-memory fast count unsafe.
        await store.loadIfNeeded()
        let revision = store.revision
        fake.setFailDirectoryReads(true)
        await store.reload()
        XCTAssertNotNil(store.readError)
        XCTAssertTrue(store.hasSyncedSummaries)
        XCTAssertFalse(store.hasSettledHealthyState)
        XCTAssertEqual(store.revision, revision)

        // readError must preserve disk stats fallback for Settings, currentFundCount, and testFundCount.
        let errorKey = SettingsStatsRefreshKey.make(from: store)
        XCTAssertTrue(errorKey.hasReadError)
        XCTAssertTrue(errorKey.shouldAutoRefresh)

        let errorRefresher = SettingsStatsRefresher()
        await errorRefresher.refreshIfNeeded(from: store)
        XCTAssertEqual(errorRefresher.fundCount, 2)
        XCTAssertEqual(errorRefresher.testFundCount, 1)
        XCTAssertEqual(fake.dataStatsCallCount, 2)
        XCTAssertEqual(fake.testFundCountCallCount, 2)

        let fallbackBackupCount = await store.currentFundCount()
        XCTAssertEqual(fallbackBackupCount, 2)
        XCTAssertEqual(fake.dataStatsCallCount, 3,
                       "currentFundCount() must fall back to disk when readError is set")

        fake.setFailDirectoryReads(false)
        await store.reload()
        XCTAssertNil(store.readError)
        XCTAssertTrue(store.hasSettledHealthyState)
        XCTAssertEqual(store.revision, revision, "Unchanged recovery must not republish the last-good portfolio")
    }

    func testFailedTargetedReloadKeepsLastGoodSummariesAndRecoversWithoutRevision() async {
        let fund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()
        let revision = store.revision
        XCTAssertTrue(store.hasSettledHealthyState)
        XCTAssertEqual(store.summary(byId: fund.id)?.currentValue ?? 0, 1200, accuracy: 0.01)

        fake.setFailDirectoryReads(true)
        await store.reload(fundIds: [fund.id])
        XCTAssertNotNil(store.readError)
        XCTAssertTrue(store.hasSyncedSummaries)
        XCTAssertFalse(store.hasSettledHealthyState)
        XCTAssertEqual(store.revision, revision)
        XCTAssertEqual(store.summary(byId: fund.id)?.currentValue ?? 0, 1200, accuracy: 0.01)
        let fallback = await store.currentFundCount()
        XCTAssertEqual(fallback, 1)
        XCTAssertEqual(fake.dataStatsCallCount, 1)

        fake.setFailDirectoryReads(false)
        await store.reload(fundIds: [fund.id])
        XCTAssertNil(store.readError)
        XCTAssertTrue(store.hasSettledHealthyState)
        XCTAssertEqual(store.revision, revision)
        XCTAssertEqual(store.summary(byId: fund.id)?.currentValue ?? 0, 1200, accuracy: 0.01)
        let settled = await store.currentFundCount()
        XCTAssertEqual(settled, 1)
        XCTAssertEqual(fake.dataStatsCallCount, 1, "Recovered count should use the in-memory fast path")
    }

    func testCurrentFundCountRequiresHealthySettledStateDuringInFlightMutation() async {
        let fund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], batchPersistenceGate: gate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let writeTask = Task {
            await store.appendEntries(writes: [
                (fundId: fund.id, entry: FundEntry(date: "2025-02-01", value: 1300, action: .HOLD))
            ])
        }
        await gate.waitUntilHeld()
        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.pendingFundCount, 0)
        XCTAssertNil(store.readError)
        XCTAssertFalse(store.hasSyncedSummaries)
        XCTAssertFalse(store.hasSettledHealthyState)

        // Unsettled mutation must fall back to store.dataStats().fundCount.
        let unsettledCount = await store.currentFundCount()
        XCTAssertEqual(unsettledCount, 1)
        XCTAssertEqual(fake.dataStatsCallCount, 1)

        await gate.release()
        _ = await writeTask.value
        XCTAssertTrue(store.hasSettledHealthyState)

        // Settled healthy state uses in-memory funds.count with no additional disk scan.
        let settledCount = await store.currentFundCount()
        XCTAssertEqual(settledCount, 1)
        XCTAssertEqual(fake.dataStatsCallCount, 1)
    }

    func testSettingsRefresherFencesStaleAsyncResultWhenStateChangesMidScan() async {
        let fundA = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let fundB = makeFund(platform: "robinhood", ticker: "tqqq", entries: sampleEntries())
        let statsGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fundA, fundB], dataStatsGate: statsGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let refresher = SettingsStatsRefresher()
        let staleRefresh = Task {
            await refresher.refreshIfNeeded(from: store)
        }
        await statsGate.waitUntilHeld()

        // Mutate store while the earlier scan is suspended mid-flight.
        let fundC = makeFund(platform: "coinbasetest", ticker: "eth", entries: sampleEntries())
        await store.addFund(fundC)

        // Release the paused scan; its stale 2-fund snapshot must be discarded.
        await statsGate.release()
        await staleRefresh.value
        XCTAssertEqual(refresher.fundCount, 0, "stale scan result must not commit after store state changed")
        XCTAssertNil(refresher.lastCompletedKey)

        // A fresh scan against the current key commits the up-to-date 3-fund stats.
        await refresher.refreshIfNeeded(from: store)
        XCTAssertEqual(refresher.fundCount, 3)
        XCTAssertEqual(refresher.testFundCount, 1)
        XCTAssertEqual(refresher.lastCompletedKey, SettingsStatsRefreshKey.make(from: store))
    }

    func testNoOpReloadAfterInterruptedChangedReloadAndFailedReloadRecomputesSummaries() async {
        let initial = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let shouldPause = OSAllocatedUnfairLock(initialState: false)
        let recomputeGate = RecomputeGate()
        let fake = FakeFundStore(seed: [initial])
        let store = FundDataStore(store: fake, beforeApplyingRecompute: {
            if shouldPause.withLock({ $0 }) { await recomputeGate.pauseOnce() }
        })
        await store.loadIfNeeded()
        XCTAssertTrue(store.hasSyncedSummaries)
        XCTAssertTrue(store.hasSettledHealthyState)
        XCTAssertEqual(store.summary(byId: initial.id)?.currentValue ?? 0, 1200, accuracy: 0.01)
        XCTAssertEqual(store.portfolio.totalValue, 1200, accuracy: 0.01)

        // Mutate disk and hold R1 after it commits changed funds but before it publishes summaries.
        var updated = initial
        updated.entries.append(FundEntry(date: "2025-04-01", value: 2500, cash: 0, action: .HOLD, shares: 10))
        fake.overwriteStoredFund(updated)
        shouldPause.withLock { $0 = true }

        let r1 = Task { await store.reload() }
        await recomputeGate.waitForCalls(1)
        XCTAssertEqual(store.fund(byId: initial.id)?.entries.last?.value, 2500)
        XCTAssertEqual(store.summary(byId: initial.id)?.currentValue ?? 0, 1200, accuracy: 0.01)
        XCTAssertEqual(store.portfolio.totalValue, 1200, accuracy: 0.01)
        XCTAssertFalse(store.hasSyncedSummaries)

        // R2 begins (invalidating R1), fails disk read, and clears activeReloadGeneration.
        fake.setFailDirectoryReads(true)
        await store.reload()
        XCTAssertNotNil(store.readError)
        XCTAssertFalse(store.hasSyncedSummaries)
        XCTAssertEqual(store.summary(byId: initial.id)?.currentValue ?? 0, 1200, accuracy: 0.01)

        // Release R1; its generation is stale so it cannot publish its summaries.
        shouldPause.withLock { $0 = false }
        await recomputeGate.release()
        await r1.value
        XCTAssertEqual(store.summary(byId: initial.id)?.currentValue ?? 0, 1200, accuracy: 0.01)
        XCTAssertEqual(store.portfolio.totalValue, 1200, accuracy: 0.01)
        XCTAssertFalse(store.hasSyncedSummaries)

        // R3 sees disk == R1's committed funds (empty diff) and interruptedReload == false,
        // but must still recompute because summaries did not match committed funds at R3 entry.
        fake.setFailDirectoryReads(false)
        await store.reload()
        XCTAssertNil(store.readError)
        XCTAssertTrue(store.hasSyncedSummaries)
        XCTAssertTrue(store.hasSettledHealthyState)
        XCTAssertEqual(store.summary(byId: initial.id)?.currentValue ?? 0, 2500, accuracy: 0.01)
        XCTAssertEqual(store.portfolio.totalValue, 2500, accuracy: 0.01)

        // Repeat with a targeted no-op R3 to verify performTargetedReload enforces the same invariant.
        var updatedAgain = updated
        updatedAgain.entries.append(FundEntry(date: "2025-05-01", value: 3100, cash: 0, action: .HOLD, shares: 10))
        fake.overwriteStoredFund(updatedAgain)
        let secondGate = RecomputeGate()
        let secondPause = OSAllocatedUnfairLock(initialState: false)
        let targetedFake = FakeFundStore(seed: [updated])
        let targetedStore = FundDataStore(store: targetedFake, beforeApplyingRecompute: {
            if secondPause.withLock({ $0 }) { await secondGate.pauseOnce() }
        })
        await targetedStore.loadIfNeeded()
        XCTAssertEqual(targetedStore.summary(byId: updated.id)?.currentValue ?? 0, 2500, accuracy: 0.01)

        targetedFake.overwriteStoredFund(updatedAgain)
        secondPause.withLock { $0 = true }
        let targetedR1 = Task { await targetedStore.reload() }
        await secondGate.waitForCalls(1)

        targetedFake.setFailDirectoryReads(true)
        await targetedStore.reload()
        XCTAssertNotNil(targetedStore.readError)

        secondPause.withLock { $0 = false }
        await secondGate.release()
        await targetedR1.value
        XCTAssertEqual(targetedStore.summary(byId: updated.id)?.currentValue ?? 0, 2500, accuracy: 0.01)
        XCTAssertFalse(targetedStore.hasSyncedSummaries)

        targetedFake.setFailDirectoryReads(false)
        await targetedStore.reload(fundIds: [updated.id])
        XCTAssertNil(targetedStore.readError)
        XCTAssertTrue(targetedStore.hasSyncedSummaries)
        XCTAssertTrue(targetedStore.hasSettledHealthyState)
        XCTAssertEqual(targetedStore.summary(byId: updated.id)?.currentValue ?? 0, 3100, accuracy: 0.01)
        XCTAssertEqual(targetedStore.portfolio.totalValue, 3100, accuracy: 0.01)
    }

    // MARK: - Durable Fund Status Reopen

    func testSetFundStatusFailedWriteKeepsClosedFundClosedAndActionsDisabled() async throws {
        var closedConfig = FundConfig(fund_type: .stock, status: .closed)
        closedConfig.target_apy = 0.25
        let fund = FundData(platform: "fakestore", ticker: "closed", config: closedConfig, entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], failConfigUpdates: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let revisionBefore = store.revision
        let versionBefore = store.contentVersion(for: fund.id)
        XCTAssertFalse(FundDetailView.canTakeAction(status: store.fund(byId: fund.id)?.config.status))

        let ok = await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active)

        XCTAssertFalse(ok)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .closed)
        XCTAssertEqual(store.summary(byId: fund.id)?.fund.config.status, .closed)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .closed)
        XCTAssertFalse(FundDetailView.canTakeAction(status: store.fund(byId: fund.id)?.config.status))
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertEqual(store.revision, revisionBefore)
        XCTAssertEqual(store.contentVersion(for: fund.id), versionBefore)
        XCTAssertTrue(store.hasSyncedSummaries)
    }

    func testSetFundStatusKeepsControlsClosedUntilPersistenceConfirmedThenEnablesActions() async throws {
        let closedConfig = FundConfig(fund_type: .stock, status: .closed)
        let fund = FundData(platform: "fakestore", ticker: "reopen", config: closedConfig, entries: sampleEntries())
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], configUpdateGate: gate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let reopenTask = Task { await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active) }
        await gate.waitUntilHeld()

        // While persistence is still in flight, memory and summaries must stay closed.
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .closed)
        XCTAssertEqual(store.summary(byId: fund.id)?.fund.config.status, .closed)
        XCTAssertFalse(FundDetailView.canTakeAction(status: store.fund(byId: fund.id)?.config.status))

        await gate.release()
        let ok = await reopenTask.value

        XCTAssertTrue(ok)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .active)
        XCTAssertEqual(store.summary(byId: fund.id)?.fund.config.status, .active)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .active)
        XCTAssertTrue(FundDetailView.canTakeAction(status: store.fund(byId: fund.id)?.config.status))
    }

    func testViewModelReopenFailingWriteKeepsFundClosedAndReturnsErrorBanner() async throws {
        let closedConfig = FundConfig(fund_type: .stock, status: .closed)
        let fund = FundData(platform: "fakestore", ticker: "failvm", config: closedConfig, entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], failConfigUpdates: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let viewModel = FundDetailViewModel()
        viewModel.updateScope(fundId: fund.id)

        let banner = await viewModel.reopenFund(fund, in: store)

        XCTAssertFalse(viewModel.isReopening)
        XCTAssertEqual(banner?.severity, .error)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .closed)
        XCTAssertFalse(FundDetailView.canTakeAction(status: store.fund(byId: fund.id)?.config.status))
    }

    func testViewModelReopenSuccessPersistsAndEnablesActions() async throws {
        let closedConfig = FundConfig(fund_type: .stock, status: .closed)
        let fund = FundData(platform: "fakestore", ticker: "okvm", config: closedConfig, entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let viewModel = FundDetailViewModel()
        viewModel.updateScope(fundId: fund.id)

        let banner = await viewModel.reopenFund(fund, in: store)

        XCTAssertFalse(viewModel.isReopening)
        XCTAssertEqual(banner?.severity, .success)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .active)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .active)
        XCTAssertTrue(FundDetailView.canTakeAction(status: store.fund(byId: fund.id)?.config.status))
    }

    func testViewModelReopenScopesAsyncCompletionWhenSelectionChanges() async throws {
        let closedConfig = FundConfig(fund_type: .stock, status: .closed)
        let fundA = FundData(platform: "fakestore", ticker: "alpha", config: closedConfig, entries: sampleEntries())
        let fundB = FundData(platform: "fakestore", ticker: "beta", config: closedConfig, entries: sampleEntries())
        let gate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fundA, fundB], configUpdateGate: gate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let viewModel = FundDetailViewModel()
        viewModel.updateScope(fundId: fundA.id)

        let reopenA = Task { await viewModel.reopenFund(fundA, in: store)?.message }
        await gate.waitUntilHeld()
        XCTAssertTrue(viewModel.isReopening)

        // Selection changes away from fundA while its disk write is still in flight.
        viewModel.updateScope(fundId: fundB.id)
        XCTAssertFalse(viewModel.isReopening)

        await gate.release()
        let bannerMessageA = await reopenA.value

        XCTAssertNil(bannerMessageA, "Stale reopen completion from previous fund must not emit a banner on the new selection")
        XCTAssertFalse(viewModel.isReopening)
        XCTAssertEqual(store.fund(byId: fundA.id)?.config.status, .active)
        XCTAssertEqual(store.fund(byId: fundB.id)?.config.status, .closed)
    }

    func testSetFundStatusPreservesNewerDiskFieldsAndHistoryCache() async throws {
        var closedConfig = FundConfig(fund_type: .stock, status: .closed)
        closedConfig.target_apy = 0.12
        let fund = FundData(platform: "fakestore", ticker: "rmw", config: closedConfig, entries: sampleEntries())
        let statusGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], statusUpdateGate: statusGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let reopenTask = Task {
            await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active)
        }
        await statusGate.waitUntilHeld()

        // Simulate concurrent disk writes (derived history_cache + newer config field)
        // landing before the actor-owned status RMW executes.
        let metrics = ClosedFundMetrics(
            totalInvestedUsd: 1000, totalReturnedUsd: 1250,
            totalDividendsUsd: 10, totalCashInterestUsd: 0, totalExpensesUsd: 0,
            netGainUsd: 260, returnPct: 0.26, apy: 0.45,
            startDate: "2024-01-01", endDate: "2024-06-01", durationDays: 152
        )
        let cache = FundHistoryCache(entryFingerprint: "concurrent-fp", closedMetrics: metrics)
        var diskFund = try XCTUnwrap(fake.storedFund(fund.id))
        diskFund.config.dollar_decimals = 4
        diskFund.config.chart_bounds = ["value": ChartBounds(yMin: 10, yMax: 2000)]
        fake.overwriteStoredFund(diskFund)
        let cacheWrote = try await fake.updateHistoryCache(fundId: fund.id, cache: cache)
        XCTAssertTrue(cacheWrote)

        await statusGate.release()
        let ok = await reopenTask.value

        XCTAssertTrue(ok)
        let diskAfter = try XCTUnwrap(fake.storedFund(fund.id))
        XCTAssertEqual(diskAfter.config.status, .active)
        XCTAssertEqual(diskAfter.config.history_cache, cache)
        XCTAssertEqual(diskAfter.config.dollar_decimals, 4)
        XCTAssertEqual(diskAfter.config.chart_bounds?["value"], ChartBounds(yMin: 10, yMax: 2000))

        let liveAfter = try XCTUnwrap(store.fund(byId: fund.id))
        XCTAssertEqual(liveAfter.config.status, .active)
        XCTAssertEqual(liveAfter.config.history_cache, cache)
        XCTAssertEqual(liveAfter.config.dollar_decimals, 4)
        XCTAssertEqual(liveAfter.config.chart_bounds?["value"], ChartBounds(yMin: 10, yMax: 2000))
        XCTAssertEqual(store.summary(byId: fund.id)?.fund.config.status, .active)
    }

    func testDelayedReopenDoesNotOverwriteConcurrentNewerStatusChange() async throws {
        var closedConfig = FundConfig(fund_type: .stock, status: .closed)
        closedConfig.target_apy = 0.12
        let fund = FundData(platform: "fakestore", ticker: "delayed", config: closedConfig, entries: sampleEntries())
        let postWriteGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], postStatusWriteGate: postWriteGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Start reopening closed -> active; pause after the disk write before resuming on MainActor.
        let reopenTask = Task {
            await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active)
        }
        await postWriteGate.waitUntilHeld()

        // A newer edit/status change commits `.closed` and updates `target_apy` while
        // the delayed reopen completion is still in flight.
        var newerClosedConfig = fund.config
        newerClosedConfig.status = .closed
        newerClosedConfig.target_apy = 0.42
        let editOk = await store.updateConfig(fundId: fund.id, config: newerClosedConfig)
        XCTAssertTrue(editOk)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .closed)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .closed)

        await postWriteGate.release()
        let reopenOk = await reopenTask.value

        XCTAssertFalse(reopenOk, "Superseded delayed reopen must not report success or overwrite newer edit")
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .closed)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.target_apy, 0.42)
        XCTAssertEqual(store.summary(byId: fund.id)?.fund.config.status, .closed)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .closed)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.target_apy, 0.42)
        XCTAssertFalse(FundDetailView.canTakeAction(status: store.fund(byId: fund.id)?.config.status))
    }

    func testSetFundStatusRejectsStaleExpectedStatusWhenDiskChangedConcurrently() async throws {
        var closedConfig = FundConfig(fund_type: .stock, status: .closed)
        closedConfig.target_apy = 0.12
        let fund = FundData(platform: "fakestore", ticker: "mismatch", config: closedConfig, entries: sampleEntries())
        let statusGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], statusUpdateGate: statusGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let reopenTask = Task {
            await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active)
        }
        await statusGate.waitUntilHeld()

        // Disk was already updated concurrently to `.active` with a newer target_apy.
        var externalDiskFund = try XCTUnwrap(fake.storedFund(fund.id))
        externalDiskFund.config.status = .active
        externalDiskFund.config.target_apy = 0.55
        fake.overwriteStoredFund(externalDiskFund)

        await statusGate.release()
        let ok = await reopenTask.value

        XCTAssertFalse(ok, "Expected closed->active transition must reject when disk is no longer closed")
        XCTAssertNil(store.lastDiskWriteError, "Status mismatch must not record a disk write error")
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .active)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.target_apy, 0.55)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .active)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.target_apy, 0.55)
    }

    func testDeleteFundFailureReturnsFalseAndPreservesFundAndTabRoutes() async {
        let fund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], failDeletes: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let paths = IOSTabNavigationPaths(
            dashboard: [FundDestination(fundId: fund.id)],
            auditTrail: [FundDestination(fundId: fund.id)],
            platforms: [
                .platform(PlatformDestination(platform: fund.platform)),
                .fund(FundDestination(fundId: fund.id)),
            ]
        )

        let deleted = await store.deleteFund(id: fund.id)

        XCTAssertFalse(deleted, "Failed disk deletion must return false so EditFundView never invokes verifiedDeleted pruning")
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertEqual(store.lastDiskWriteSeverity, .error)
        XCTAssertEqual(fake.deleteCount, 0)
        XCTAssertNotNil(fake.storedFund(fund.id))
        XCTAssertNotNil(store.fund(byId: fund.id))
        XCTAssertNotNil(store.summary(byId: fund.id))

        let pruned = paths.pruningDeletedDestinations(
            validFundIds: Set(store.funds.map(\.id)),
            validPlatforms: Set(store.funds.map(\.platform)),
            pendingFundIds: store.pendingFundIds,
            pendingPlatforms: Set(store.pendingFunds.values.map(\.platform)),
            hasUnavailableConfigs: !store.pendingFundIds.subtracting(store.pendingFunds.keys).isEmpty,
            fundPlatformsById: Dictionary(uniqueKeysWithValues: store.funds.map { ($0.id, $0.platform) }),
            isAuthoritative: store.isLoaded && store.readError == nil && store.loadingPhase == .ready
        )
        XCTAssertEqual(pruned, paths, "All tab routes must remain intact after a failed deleteFund write")
    }

    func testDeleteFundFailureWithUnreadableRereadReturnsFalseAndPreservesTabRoutes() async {
        let fund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], failDeletes: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let paths = IOSTabNavigationPaths(
            dashboard: [FundDestination(fundId: fund.id)],
            auditTrail: [FundDestination(fundId: fund.id)],
            platforms: [
                .platform(PlatformDestination(platform: fund.platform)),
                .fund(FundDestination(fundId: fund.id)),
            ]
        )

        fake.setFailDirectoryReads(true)
        let deleted = await store.deleteFund(id: fund.id)

        XCTAssertFalse(deleted)
        XCTAssertNotNil(store.lastDiskWriteError)
        XCTAssertNotNil(store.readError)
        XCTAssertNotNil(store.fund(byId: fund.id))
        XCTAssertNotNil(store.summary(byId: fund.id))

        let isAuthoritative = store.isLoaded && store.readError == nil && store.loadingPhase == .ready
        XCTAssertFalse(isAuthoritative)
        let pruned = paths.pruningDeletedDestinations(
            validFundIds: Set(store.funds.map(\.id)),
            validPlatforms: Set(store.funds.map(\.platform)),
            pendingFundIds: store.pendingFundIds,
            pendingPlatforms: Set(store.pendingFunds.values.map(\.platform)),
            isAuthoritative: isAuthoritative
        )
        XCTAssertEqual(pruned, paths)
    }

    func testRefreshFundSupersededByNewerReloadDoesNotDiscardNewerDiskSnapshot() async throws {
        let fundA = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let fundB = makeFund(platform: "coinbase", ticker: "eth", entries: [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000),
        ])
        let fake = FakeFundStore(seed: [fundA])
        let recomputeGate = RecomputeGate()
        let shouldPauseRecompute = OSAllocatedUnfairLock(initialState: false)
        let store = FundDataStore(store: fake, beforeApplyingRecompute: {
            if shouldPauseRecompute.withLock({ $0 }) {
                await recomputeGate.pauseOnce()
            }
        })
        await store.loadIfNeeded()
        XCTAssertEqual(store.funds.map(\.id), [fundA.id])

        // Initial reload commits fundB into `funds` and pauses before publishing summaries.
        fake.overwriteStoredFund(fundB)
        shouldPauseRecompute.withLock { $0 = true }
        let initialReload = Task { await store.reload() }
        await recomputeGate.waitForCalls(1)
        XCTAssertNotNil(store.fund(byId: fundB.id))
        XCTAssertNil(store.summary(byId: fundB.id))

        // Start refreshFund while initialReload is active and hold its directory read.
        let refreshReadGate = BatchPersistenceGate()
        fake.enqueueDirectoryReadGate(refreshReadGate)
        let refreshTask = Task { await store.refreshFund(id: fundB.id) }
        await refreshReadGate.waitUntilHeld()

        // Release initialReload; it exits on its stale generation leaving fundB without a summary.
        shouldPauseRecompute.withLock { $0 = false }
        await recomputeGate.release()
        await initialReload.value
        XCTAssertNotNil(store.fund(byId: fundB.id))
        XCTAssertNil(store.summary(byId: fundB.id))

        // Disk advances with a newer snapshot and a newer concurrent reload starts.
        var updatedFundB = fundB
        updatedFundB.entries.append(FundEntry(date: "2025-01-15", value: 2500, action: .HOLD, amount: 0))
        let fundC = makeFund(platform: "fidelity", ticker: "voo", entries: [
            FundEntry(date: "2025-01-15", value: 4200, action: .BUY, amount: 4200),
        ])
        fake.overwriteStoredFund(updatedFundB)
        fake.overwriteStoredFund(fundC)

        let newerReloadGate = BatchPersistenceGate()
        fake.enqueueDirectoryReadGate(newerReloadGate)
        let newerReload = Task { await store.reload() }
        await newerReloadGate.waitUntilHeld()

        // Release the superseded refreshFund first; it must NOT bump mutationGeneration
        // or invalidate the newer concurrent reload.
        await refreshReadGate.release()
        await refreshTask.value

        // Release the newer reload and verify its disk snapshot is committed and summarized.
        await newerReloadGate.release()
        await newerReload.value

        XCTAssertNotNil(store.fund(byId: fundC.id), "Newer concurrent reload snapshot must not be discarded")
        XCTAssertNotNil(store.summary(byId: fundC.id))
        XCTAssertEqual(try XCTUnwrap(store.summary(byId: fundB.id)).currentValue, 2500, accuracy: 0.01)
        XCTAssertTrue(store.hasSyncedSummaries)
    }

    func testRefreshFundRepairsMissingSummaryWhenNotSuperseded() async throws {
        let fundA = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let fundB = makeFund(platform: "coinbase", ticker: "eth", entries: [
            FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 1000),
        ])
        let fake = FakeFundStore(seed: [fundA])
        let recomputeGate = RecomputeGate()
        let shouldPauseRecompute = OSAllocatedUnfairLock(initialState: false)
        let store = FundDataStore(store: fake, beforeApplyingRecompute: {
            if shouldPauseRecompute.withLock({ $0 }) {
                await recomputeGate.pauseOnce()
            }
        })
        await store.loadIfNeeded()

        fake.overwriteStoredFund(fundB)
        shouldPauseRecompute.withLock { $0 = true }
        let initialReload = Task { await store.reload() }
        await recomputeGate.waitForCalls(1)

        let refreshReadGate = BatchPersistenceGate()
        fake.enqueueDirectoryReadGate(refreshReadGate)
        let refreshTask = Task { await store.refreshFund(id: fundB.id) }
        await refreshReadGate.waitUntilHeld()

        shouldPauseRecompute.withLock { $0 = false }
        await recomputeGate.release()
        await initialReload.value
        XCTAssertNotNil(store.fund(byId: fundB.id))
        XCTAssertNil(store.summary(byId: fundB.id))

        await refreshReadGate.release()
        await refreshTask.value

        XCTAssertEqual(try XCTUnwrap(store.summary(byId: fundB.id)).currentValue, 1000, accuracy: 0.01)
        XCTAssertTrue(store.hasSyncedSummaries)
    }

    func testConcurrentUpdateConfigDuringInFlightDeleteDoesNotResurrectFund() async {
        let fund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let postDeleteGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], postDeleteGate: postDeleteGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let deleteTask = Task { await store.deleteFund(id: fund.id) }
        await postDeleteGate.waitUntilHeld()

        // Disk files are already removed while `deleteFund` is still awaiting storage return.
        XCTAssertTrue(store.isDeleting(fundId: fund.id))
        XCTAssertNil(fake.storedFund(fund.id))
        XCTAssertNotNil(store.fund(byId: fund.id))

        var editedConfig = fund.config
        editedConfig.target_apy = 0.45
        let configUpdated = await store.updateConfig(fundId: fund.id, config: editedConfig)
        XCTAssertFalse(configUpdated, "Concurrent updateConfig during in-flight delete must be rejected")
        XCTAssertEqual(fake.writeCount, 0, "updateConfig must not fall back to writeFund and resurrect a deleting fund")
        XCTAssertNil(fake.storedFund(fund.id))

        await postDeleteGate.release()
        let deleted = await deleteTask.value

        XCTAssertTrue(deleted)
        XCTAssertFalse(store.isDeleting(fundId: fund.id))
        XCTAssertEqual(fake.writeCount, 0)
        XCTAssertNil(fake.storedFund(fund.id))
        XCTAssertNil(store.fund(byId: fund.id))
        XCTAssertNil(store.summary(byId: fund.id))
    }

    func testPreStartedUpdateConfigInterleavedWithDeleteDoesNotResurrectFund() async {
        let fund = makeFund(platform: "coinbase", ticker: "btc", entries: sampleEntries())
        let configGate = BatchPersistenceGate()
        let postDeleteGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], configUpdateGate: configGate, postDeleteGate: postDeleteGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Start updateConfig before deleteFund and hold it before storage inspects disk.
        var editedConfig = fund.config
        editedConfig.target_apy = 0.45
        let configTask = Task { await store.updateConfig(fundId: fund.id, config: editedConfig) }
        await configGate.waitUntilHeld()

        // Start deleteFund; files are deleted on disk while deleteFund still holds target in memory.
        let deleteTask = Task { await store.deleteFund(id: fund.id) }
        await postDeleteGate.waitUntilHeld()
        XCTAssertNil(fake.storedFund(fund.id))
        XCTAssertNotNil(store.fund(byId: fund.id))

        // Release updateConfig: storage returns false because files were deleted; fallback must not writeFund.
        await configGate.release()
        let configUpdated = await configTask.value
        XCTAssertFalse(configUpdated)
        XCTAssertEqual(fake.writeCount, 0, "Pre-started updateConfig fallback must not resurrect deleted fund")
        XCTAssertNil(fake.storedFund(fund.id))

        await postDeleteGate.release()
        let deleted = await deleteTask.value

        XCTAssertTrue(deleted)
        XCTAssertFalse(store.isDeleting(fundId: fund.id))
        XCTAssertEqual(fake.writeCount, 0)
        XCTAssertNil(fake.storedFund(fund.id))
        XCTAssertNil(store.fund(byId: fund.id))
        XCTAssertNil(store.summary(byId: fund.id))
    }

    func testStatusAndEntryWritersDuringInFlightDeleteDoNotResurrectFund() async {
        let closedConfig = FundConfig(fund_type: .stock, status: .closed)
        let initialEntry = FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000)
        let newEntry = FundEntry(date: "2025-01-15", value: 1200, action: .HOLD, amount: 0)
        let fund = FundData(platform: "coinbase", ticker: "btc", config: closedConfig, entries: [initialEntry])
        let statusGate = BatchPersistenceGate()
        let postDeleteGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [fund], statusUpdateGate: statusGate, postDeleteGate: postDeleteGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Pre-start status transition before deleteFund begins.
        let preStartedStatusTask = Task {
            await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active)
        }
        await statusGate.waitUntilHeld()

        let deleteTask = Task { await store.deleteFund(id: fund.id) }
        await postDeleteGate.waitUntilHeld()
        XCTAssertNil(fake.storedFund(fund.id))
        XCTAssertTrue(store.isDeleting(fundId: fund.id))

        // Pre-started status transition sees `.missing` on disk and must not fall back to writeFund.
        await statusGate.release()
        let preStartedStatusOk = await preStartedStatusTask.value
        XCTAssertFalse(preStartedStatusOk)

        // New status and entry mutations arriving during in-flight delete must be rejected without resurrection.
        let concurrentStatusOk = await store.setFundStatus(fundId: fund.id, expected: .closed, to: .active)
        let appendOk = await store.appendEntry(fundId: fund.id, entry: newEntry)
        let replaceEntriesOk = await store.replaceEntries(fundId: fund.id, entries: [newEntry])
        let replaceEntryOk = await store.replaceEntry(fundId: fund.id, original: initialEntry, index: 0, with: newEntry)
        let deleteEntryOk = await store.deleteEntry(fundId: fund.id, original: initialEntry, index: 0)

        XCTAssertFalse(concurrentStatusOk)
        XCTAssertFalse(appendOk)
        XCTAssertFalse(replaceEntriesOk)
        XCTAssertFalse(replaceEntryOk)
        XCTAssertFalse(deleteEntryOk)
        XCTAssertEqual(fake.writeCount, 0)
        XCTAssertEqual(fake.appendCount, 0)
        XCTAssertEqual(fake.singleReplaceCallCount, 0)
        XCTAssertEqual(fake.batchReplaceCallCount, 0)
        XCTAssertNil(fake.storedFund(fund.id))

        await postDeleteGate.release()
        let deleted = await deleteTask.value

        XCTAssertTrue(deleted)
        XCTAssertFalse(store.isDeleting(fundId: fund.id))
        XCTAssertEqual(fake.writeCount, 0)
        XCTAssertNil(fake.storedFund(fund.id))
        XCTAssertNil(store.fund(byId: fund.id))
        XCTAssertNil(store.summary(byId: fund.id))
    }

    func testReplaceAndDeleteEntryDuringInFlightLinkedCashDeleteRejectAtomically() async {
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)
        let updated = FundEntry(date: "2025-02-01", value: 600, action: .BUY, amount: 400)
        let newBuy = FundEntry(date: "2025-03-01", value: 800, action: .BUY, amount: 200)
        let newCash = FundEntry(date: "2025-03-01", value: 500, cash: 500, action: .WITHDRAW, amount: 200, notes: "Auto: BUY VTI $200")
        let trading = FundData(
            platform: "fakestore",
            ticker: "vti",
            config: FundConfig(fund_type: .stock, manage_cash: false),
            entries: [buy]
        )
        let cash = FundData(
            platform: "fakestore",
            ticker: "cash",
            config: FundConfig(fund_type: .cash),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, cash: 1000),
                FundEntry(date: "2025-02-01", value: 700, cash: 700, action: .WITHDRAW, amount: 300, notes: "Auto: BUY VTI $300"),
            ]
        )
        let postDeleteGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [trading, cash], postDeleteGate: postDeleteGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Hold linked cash deletion after disk removal while the tombstone is active.
        let deleteCashTask = Task { await store.deleteFund(id: cash.id) }
        await postDeleteGate.waitUntilHeld()
        XCTAssertTrue(store.isDeleting(fundId: cash.id))
        XCTAssertNil(fake.storedFund(cash.id))

        let revisionBefore = store.revision
        let errorRevisionBeforeReplace = store.diskWriteErrorRevision

        // Editing a cash-linked trade must cancel the whole batch atomically and return false.
        let replaceOk = await store.replaceEntry(fundId: trading.id, original: buy, index: 0, with: updated)
        XCTAssertFalse(replaceOk)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy])
        XCTAssertEqual(fake.batchReplaceCallCount, 0)
        XCTAssertEqual(fake.singleReplaceCallCount, 0)
        XCTAssertNil(fake.storedFund(cash.id))
        XCTAssertEqual(store.revision, revisionBefore)
        XCTAssertGreaterThan(store.diskWriteErrorRevision, errorRevisionBeforeReplace)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        let replaceError = store.lastDiskWriteError
        XCTAssertTrue(replaceError?.contains(cash.id) == true)
        let replaceBanner = EditEntryView.failureBannerMessage(
            for: .saveConflict,
            storeError: replaceError,
            storeSeverity: store.lastDiskWriteSeverity
        )
        XCTAssertEqual(replaceBanner.message, replaceError)
        XCTAssertEqual(replaceBanner.severity, .warning)

        // Deleting a cash-linked trade must likewise cancel atomically and return false.
        let errorRevisionBeforeDelete = store.diskWriteErrorRevision
        let deleteOk = await store.deleteEntry(fundId: trading.id, original: buy, index: 0)
        XCTAssertFalse(deleteOk)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy])
        XCTAssertEqual(fake.batchReplaceCallCount, 0)
        XCTAssertEqual(fake.singleReplaceCallCount, 0)
        XCTAssertNil(fake.storedFund(cash.id))
        XCTAssertEqual(store.revision, revisionBefore)
        XCTAssertGreaterThan(store.diskWriteErrorRevision, errorRevisionBeforeDelete)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        let deleteError = store.lastDiskWriteError
        XCTAssertTrue(deleteError?.contains(cash.id) == true)
        let deleteBanner = EditEntryView.failureBannerMessage(
            for: .deleteFailed,
            storeError: deleteError,
            storeSeverity: store.lastDiskWriteSeverity
        )
        XCTAssertEqual(deleteBanner.message, deleteError)
        XCTAssertEqual(deleteBanner.severity, .warning)

        // Appending a paired trade + linked cash entry must also cancel atomically with clear feedback.
        let errorRevisionBeforeAppend = store.diskWriteErrorRevision
        let appendOk = await store.appendEntries(writes: [(trading.id, newBuy), (cash.id, newCash)])
        XCTAssertFalse(appendOk)
        XCTAssertEqual(fake.appendCount, 0)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy])
        XCTAssertGreaterThan(store.diskWriteErrorRevision, errorRevisionBeforeAppend)
        XCTAssertTrue(store.lastDiskWriteError?.contains(cash.id) == true)

        await postDeleteGate.release()
        let deleted = await deleteCashTask.value

        XCTAssertTrue(deleted)
        XCTAssertFalse(store.isDeleting(fundId: cash.id))
        XCTAssertNil(fake.storedFund(cash.id))
        XCTAssertNil(store.fund(byId: cash.id))
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy])
    }

    func testNeedsReviewTradeEditRejectedWhileLinkedCashDeleteFailsAndUnchangedAllowed() async {
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)
        var imported = buy
        imported.notes = "Imported"
        var editedAmount = imported
        editedAmount.amount = 350
        var editedNotesOnly = imported
        editedNotesOnly.notes = "Imported (annotated)"
        let trading = FundData(
            platform: "fakestore",
            ticker: "vti",
            config: FundConfig(fund_type: .stock, manage_cash: false),
            entries: [buy, imported]
        )
        let cash = FundData(
            platform: "fakestore",
            ticker: "cash",
            config: FundConfig(fund_type: .cash),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, cash: 1000),
                FundEntry(date: "2025-02-01", value: 700, cash: 700, action: .WITHDRAW, amount: 300, notes: "Auto: BUY VTI $300"),
            ]
        )
        let preDeleteGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [trading, cash], failDeletes: true, preDeleteGate: preDeleteGate)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Hold linked cash deletion before it fails on disk while the tombstone is active.
        let deleteCashTask = Task { await store.deleteFund(id: cash.id) }
        await preDeleteGate.waitUntilHeld()
        XCTAssertTrue(store.isDeleting(fundId: cash.id))
        XCTAssertNotNil(fake.storedFund(cash.id))

        // `.needsReview` delete must be rejected without mutating the source fund.
        let errorRevBeforeDelete = store.diskWriteErrorRevision
        let deleteOk = await store.deleteEntry(fundId: trading.id, original: imported, index: 1)
        XCTAssertFalse(deleteOk)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy, imported])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy, imported])
        XCTAssertEqual(fake.batchReplaceCallCount, 0)
        XCTAssertEqual(fake.singleReplaceCallCount, 0)
        XCTAssertGreaterThan(store.diskWriteErrorRevision, errorRevBeforeDelete)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        XCTAssertTrue(store.lastDiskWriteError?.contains(cash.id) == true)

        // `.needsReview` edit (changing amount) must also be rejected while cash deletion is pending.
        let errorRevBeforeEdit = store.diskWriteErrorRevision
        let editOk = await store.replaceEntry(fundId: trading.id, original: imported, index: 1, with: editedAmount)
        XCTAssertFalse(editOk)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy, imported])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy, imported])
        XCTAssertEqual(fake.batchReplaceCallCount, 0)
        XCTAssertEqual(fake.singleReplaceCallCount, 0)
        XCTAssertGreaterThan(store.diskWriteErrorRevision, errorRevBeforeEdit)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        XCTAssertTrue(store.lastDiskWriteError?.contains(cash.id) == true)

        // `.unchanged` edit (same date/action/amount) is not blocked while linked cash deletion is pending.
        let unchangedOk = await store.replaceEntry(fundId: trading.id, original: imported, index: 1, with: editedNotesOnly)
        XCTAssertTrue(unchangedOk)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy, editedNotesOnly])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy, editedNotesOnly])

        // Release cash deletion so it fails on disk and reconciles back with cash intact.
        await preDeleteGate.release()
        let cashDeleted = await deleteCashTask.value
        XCTAssertFalse(cashDeleted)
        XCTAssertFalse(store.isDeleting(fundId: cash.id))
        XCTAssertEqual(store.fund(byId: cash.id)?.entries, cash.entries)
        XCTAssertEqual(fake.storedFund(cash.id)?.entries, cash.entries)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy, editedNotesOnly])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy, editedNotesOnly])

        // Once the failed cash deletion has finished, retrying the `.needsReview` delete saves and emits the cash-review warning.
        store.lastDiskWriteError = nil
        let retryDeleted = await store.deleteEntry(fundId: trading.id, original: editedNotesOnly, index: 1)
        XCTAssertTrue(retryDeleted)
        XCTAssertEqual(store.fund(byId: trading.id)?.entries, [buy])
        XCTAssertEqual(fake.storedFund(trading.id)?.entries, [buy])
        XCTAssertEqual(fake.storedFund(cash.id)?.entries, cash.entries)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        XCTAssertEqual(
            store.lastDiskWriteError,
            "Your change was saved. \(store.readableFundLabel(for: cash.id)) was left as it was, so check its cash balance."
        )
    }

    // MARK: - Unified Storage Recovery State & Retry Actions

    func testSyncConflictRecordDisplayLabelAndRetentionLifecycle() {
        XCTAssertEqual(SyncConflictRecord.displayLabel(platform: "coinbase", ticker: "btc"), "BTC (Coinbase)")
        XCTAssertEqual(SyncConflictRecord.displayLabel(forFundId: "vanguard-brk-b"), "BRK-B (Vanguard)")
        XCTAssertEqual(SyncConflictRecord.displayLabel(forFundId: "standalone"), "STANDALONE")

        let store = FundDataStore(store: FakeFundStore(seed: []))
        let folderA = URL(fileURLWithPath: "/tmp/Backups/conflict-2026-01-01-aaaaaaaa", isDirectory: true)
        let folderB = URL(fileURLWithPath: "/tmp/Backups/conflict-2026-01-01-bbbbbbbb", isDirectory: true)
        let conflictA = SyncConflictRecord(fundId: "coinbase-btc", displayLabel: "BTC (Coinbase)", backupFolderURL: folderA)
        let conflictB = SyncConflictRecord(fundId: "robinhood-spy", displayLabel: "SPY (Robinhood)", backupFolderURL: folderB)

        store.recordSyncConflicts([conflictA, conflictB])
        XCTAssertEqual(store.syncConflicts, [conflictA, conflictB])
        XCTAssertEqual(store.retainedSyncConflicts, [conflictA, conflictB])

        // Acknowledging the root alert clears active alert state while retaining backup metadata for Settings.
        store.acknowledgeSyncConflicts()
        XCTAssertTrue(store.syncConflicts.isEmpty)
        XCTAssertEqual(store.retainedSyncConflicts, [conflictA, conflictB])
        XCTAssertEqual(store.allSyncConflicts, [conflictA, conflictB])

        store.clearSyncConflict(id: conflictA.id)
        XCTAssertEqual(store.allSyncConflicts, [conflictB])

        store.clearAllSyncConflicts()
        XCTAssertTrue(store.allSyncConflicts.isEmpty)
    }

    func testUpdateConfigFailureUsesPlainLanguageCopyAndRetryPersists() async throws {
        var config = FundConfig(fund_type: .stock, status: .active)
        config.target_apy = 0.15
        let fund = FundData(platform: "fidelity", ticker: "spy", config: config, entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], failConfigUpdates: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        var updatedConfig = config
        updatedConfig.target_apy = 0.25
        let firstOk = await store.updateConfig(fundId: fund.id, config: updatedConfig)
        XCTAssertFalse(firstOk)
        let errorMessage = try XCTUnwrap(store.lastDiskWriteError)
        XCTAssertFalse(errorMessage.contains("updating config"), "Primary message must not expose internal context")
        XCTAssertFalse(errorMessage.contains(fund.id), "Primary message must not expose raw fund ID")
        let details = try XCTUnwrap(store.lastDiskWriteDetails)
        XCTAssertTrue(details.contains("updating config"))
        XCTAssertTrue(details.contains(fund.id))
        let retryAction = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailConfigUpdates(false)
        await store.runDiskWriteRetry(retryAction)

        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.target_apy, 0.25)
    }

    func testAppendEntriesPartialDiskSuccessRoutesToReloadWithoutDuplicatingTrade() async throws {
        let tradeFund = FundData(platform: "coinbase", ticker: "btc", config: FundConfig(fund_type: .crypto), entries: sampleEntries())
        let cashFund = FundData(platform: "coinbase", ticker: "cash", config: FundConfig(fund_type: .cash), entries: sampleEntries())
        let fake = FakeFundStore(seed: [tradeFund, cashFund])
        // Simulate partial disk write: trade leg (index 0) hits disk, cash leg (index 1) fails.
        fake.setFailAppendEntriesAtIndex(1)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()
        let initialTradeCount = try XCTUnwrap(store.fund(byId: tradeFund.id)?.entries.count)
        let initialCashCount = try XCTUnwrap(store.fund(byId: cashFund.id)?.entries.count)

        let tradeEntry = FundEntry(date: "2026-02-01", value: 1200, action: .BUY, amount: 100)
        let cashEntry = FundEntry(date: "2026-02-01", value: 900, cash: 900, action: .WITHDRAW, amount: 100)
        let firstOk = await store.appendEntries(writes: [
            (fundId: tradeFund.id, entry: tradeEntry),
            (fundId: cashFund.id, entry: cashEntry),
        ])
        XCTAssertFalse(firstOk)
        XCTAssertEqual(fake.storedFund(tradeFund.id)?.entries.count, initialTradeCount + 1)
        XCTAssertEqual(fake.storedFund(cashFund.id)?.entries.count, initialCashCount)
        let errorMessage = try XCTUnwrap(store.lastDiskWriteError)
        XCTAssertFalse(errorMessage.contains("saving entries"))
        XCTAssertEqual(store.lastDiskWriteRetryLabel, "Reload Data")
        let recoveryAction = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailAppendEntriesAtIndex(nil)
        await store.runDiskWriteRetry(recoveryAction)

        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertEqual(fake.batchAppendCallCount, 1, "Recovery must reload instead of re-appending rows")
        XCTAssertEqual(
            fake.storedFund(tradeFund.id)?.entries.count,
            initialTradeCount + 1,
            "Partial disk write recovery must not duplicate the already-written trade leg on disk"
        )
        XCTAssertEqual(store.fund(byId: tradeFund.id)?.entries.count, initialTradeCount + 1)
        XCTAssertEqual(store.fund(byId: cashFund.id)?.entries.count, initialCashCount)
    }

    func testReplaceEntriesRetryPersistsWhenUnchangedAndSkipsAfterInterleavedEdit() async throws {
        let fund = FundData(platform: "coinbase", ticker: "btc", config: FundConfig(fund_type: .crypto), entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund])
        fake.setFailReplaceEntries(true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // 1) Normal retry when no interleaved edit occurred persists cleanly.
        var firstEntries = try XCTUnwrap(store.fund(byId: fund.id)?.entries)
        firstEntries[firstEntries.count - 1].value = 1500
        await store.replaceEntries(fundId: fund.id, entries: firstEntries)
        let firstRetry = try XCTUnwrap(store.lastDiskWriteRetryAction)
        fake.setFailReplaceEntries(false)
        await store.runDiskWriteRetry(firstRetry)
        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertEqual(fake.storedFund(fund.id)?.entries.last?.value, 1500)

        // 2) Stale retry after a newer successful edit must NOT overwrite the newer edit.
        fake.setFailReplaceEntries(true)
        var staleEntries = firstEntries
        staleEntries[staleEntries.count - 1].value = 1800
        await store.replaceEntries(fundId: fund.id, entries: staleEntries)
        let staleRetry = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailReplaceEntries(false)
        var newerEntries = firstEntries
        newerEntries[newerEntries.count - 1].value = 2500
        await store.replaceEntries(fundId: fund.id, entries: newerEntries)
        XCTAssertEqual(fake.storedFund(fund.id)?.entries.last?.value, 2500)

        await store.runDiskWriteRetry(staleRetry)
        XCTAssertEqual(
            fake.storedFund(fund.id)?.entries.last?.value,
            2500,
            "Stale replaceEntries retry must not overwrite a newer successful edit"
        )
        XCTAssertEqual(store.fund(byId: fund.id)?.entries.last?.value, 2500)
    }

    func testRetryReplaceEntriesBlockedWhileDeletionIsInFlight() async throws {
        let trading = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: FundConfig(fund_type: .crypto),
            entries: sampleEntries()
        )
        let cash = FundData(
            platform: "coinbase",
            ticker: "cash",
            config: FundConfig(fund_type: .cash),
            entries: sampleEntries()
        )
        let postDeleteGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [trading, cash], postDeleteGate: postDeleteGate)
        fake.setFailReplaceEntries(true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        var updatedTradingEntries = try XCTUnwrap(store.fund(byId: trading.id)?.entries)
        updatedTradingEntries[updatedTradingEntries.count - 1].value = 1750
        var updatedCashEntries = try XCTUnwrap(store.fund(byId: cash.id)?.entries)
        updatedCashEntries[updatedCashEntries.count - 1].value = 1250

        let wrote = await store.replaceEntries(writes: [
            (fundId: trading.id, entries: updatedTradingEntries, allowClearingEntries: false),
            (fundId: cash.id, entries: updatedCashEntries, allowClearingEntries: false)
        ])
        XCTAssertFalse(wrote, "Failed replaceEntries batch must return false")
        let retryAction = try XCTUnwrap(store.lastDiskWriteRetryAction)
        let batchReplaceCallsBeforeRetry = fake.batchReplaceCallCount

        fake.setFailReplaceEntries(false)
        let deleteTask = Task { await store.deleteFund(id: cash.id) }
        await postDeleteGate.waitUntilHeld()
        XCTAssertTrue(store.isDeleting(fundId: cash.id))
        XCTAssertNil(fake.storedFund(cash.id))

        // Direct retry must be blocked while any exact-token target is being deleted.
        await store.runDiskWriteRetry(retryAction)
        XCTAssertEqual(
            fake.batchReplaceCallCount,
            batchReplaceCallsBeforeRetry,
            "retryReplaceEntries must not perform batch writes while a target fund has an in-flight deletion"
        )
        XCTAssertNil(fake.storedFund(cash.id), "Blocked retry must not resurrect the deleting fund")
        XCTAssertEqual(
            fake.storedFund(trading.id)?.entries.last?.value,
            trading.entries.last?.value,
            "Blocked multi-fund retry must remain atomic and not persist sibling targets"
        )

        await postDeleteGate.release()
        let deleted = await deleteTask.value
        XCTAssertTrue(deleted)
        XCTAssertNil(store.fund(byId: cash.id))
        XCTAssertNil(fake.storedFund(cash.id))
    }

    func testUpdateConfigStaleRetryDoesNotOverwriteInterleavedEditOrRecreatedFund() async throws {
        var config = FundConfig(fund_type: .stock, status: .active)
        config.target_apy = 0.15
        let fund = FundData(platform: "fidelity", ticker: "spy", config: config, entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], failConfigUpdates: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Interleaved edit: failed update (0.25) followed by succeeded update (0.40).
        var staleConfig = config
        staleConfig.target_apy = 0.25
        let failedOk = await store.updateConfig(fundId: fund.id, config: staleConfig)
        XCTAssertFalse(failedOk)
        let staleRetry = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailConfigUpdates(false)
        var newerConfig = config
        newerConfig.target_apy = 0.40
        let newerOk = await store.updateConfig(fundId: fund.id, config: newerConfig)
        XCTAssertTrue(newerOk)

        await store.runDiskWriteRetry(staleRetry)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.target_apy, 0.40)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.target_apy, 0.40)

        // Recreated-ID: failed update (0.30) followed by delete + recreate with same ID (0.88).
        fake.setFailConfigUpdates(true)
        var preDeleteConfig = newerConfig
        preDeleteConfig.target_apy = 0.30
        _ = await store.updateConfig(fundId: fund.id, config: preDeleteConfig)
        let preDeleteRetry = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailConfigUpdates(false)
        _ = await store.deleteFund(id: fund.id)
        var recreatedConfig = FundConfig(fund_type: .stock, status: .active)
        recreatedConfig.target_apy = 0.88
        let recreated = FundData(platform: "fidelity", ticker: "spy", config: recreatedConfig, entries: sampleEntries())
        let added = await store.addFunds([recreated])
        XCTAssertTrue(added)

        await store.runDiskWriteRetry(preDeleteRetry)
        XCTAssertEqual(
            fake.storedFund(fund.id)?.config.target_apy,
            0.88,
            "Stale config retry from before deletion must not overwrite a recreated fund with the same ID"
        )
        XCTAssertEqual(store.fund(byId: fund.id)?.config.target_apy, 0.88)
    }

    func testSetFundStatusStaleRetryDoesNotOverwriteInterleavedEdit() async throws {
        var config = FundConfig(fund_type: .stock, status: .active)
        config.target_apy = 0.15
        let fund = FundData(platform: "fidelity", ticker: "qqq", config: config, entries: sampleEntries())
        let fake = FakeFundStore(seed: [fund], failConfigUpdates: true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        let closedOk = await store.setFundStatus(fundId: fund.id, expected: .active, to: .closed)
        XCTAssertFalse(closedOk)
        let staleStatusRetry = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailConfigUpdates(false)
        var editedConfig = config
        editedConfig.target_apy = 0.50
        let editOk = await store.updateConfig(fundId: fund.id, config: editedConfig)
        XCTAssertTrue(editOk)

        await store.runDiskWriteRetry(staleStatusRetry)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.status, .active)
        XCTAssertEqual(fake.storedFund(fund.id)?.config.target_apy, 0.50)
        XCTAssertEqual(store.fund(byId: fund.id)?.config.status, .active)
    }

    func testFailedDeleteFundAndPlatformRecoveryDoesNotDeleteRecreatedRecords() async throws {
        let original = FundData(platform: "coinbase", ticker: "btc", config: FundConfig(fund_type: .crypto), entries: sampleEntries())
        let fake = FakeFundStore(seed: [original])
        fake.setFailDeletes(true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // 1) Failed deleteFund followed by deleting and recreating the same fund ID.
        let failedDelete = await store.deleteFund(id: original.id)
        XCTAssertFalse(failedDelete)
        XCTAssertEqual(store.lastDiskWriteRetryLabel, "Reload Data")
        let deleteFundRecovery = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailDeletes(false)
        let deletedBeforeRecreate = await store.deleteFund(id: original.id)
        XCTAssertTrue(deletedBeforeRecreate)
        var recreatedConfig = FundConfig(fund_type: .crypto, status: .active)
        recreatedConfig.target_apy = 0.99
        let recreated = FundData(platform: "coinbase", ticker: "btc", config: recreatedConfig, entries: sampleEntries())
        let recreatedOk = await store.addFunds([recreated])
        XCTAssertTrue(recreatedOk)

        await store.runDiskWriteRetry(deleteFundRecovery)
        XCTAssertEqual(
            fake.storedFund(original.id)?.config.target_apy,
            0.99,
            "Recovery after failed deleteFund must not delete a recreated fund with the same ID"
        )
        XCTAssertEqual(store.fund(byId: original.id)?.config.target_apy, 0.99)

        // 2) Failed deletePlatform followed by creating a new fund on the same platform.
        fake.setFailDeletes(true)
        _ = await store.deletePlatform(named: "coinbase")
        XCTAssertEqual(store.lastDiskWriteRetryLabel, "Reload Data")
        let deletePlatformRecovery = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailDeletes(false)
        let newPlatformFund = FundData(platform: "coinbase", ticker: "eth", config: FundConfig(fund_type: .crypto), entries: sampleEntries())
        let addedEth = await store.addFunds([newPlatformFund])
        XCTAssertTrue(addedEth)

        await store.runDiskWriteRetry(deletePlatformRecovery)
        XCTAssertNotNil(
            fake.storedFund(newPlatformFund.id),
            "Recovery after failed deletePlatform must not delete a newly created fund on that platform"
        )
        XCTAssertNotNil(store.fund(byId: newPlatformFund.id))
    }

    func testHistoryCacheFailureUsesPlainLanguageCopyAndRetryPersists() async throws {
        let closedFund = FundData(
            platform: "fidelity",
            ticker: "qqq",
            config: FundConfig(fund_type: .stock, status: .closed),
            entries: sampleEntries()
        )
        let fake = FakeFundStore(seed: [closedFund])
        fake.setFailHistoryCacheUpdates(true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()
        await store.waitForHistoryCachePersistence()

        let errorMessage = try XCTUnwrap(store.lastDiskWriteError)
        XCTAssertFalse(errorMessage.contains("persisting history cache"))
        let details = try XCTUnwrap(store.lastDiskWriteDetails)
        XCTAssertTrue(details.contains("persisting history cache"))
        let retryAction = try XCTUnwrap(store.lastDiskWriteRetryAction)

        fake.setFailHistoryCacheUpdates(false)
        await store.runDiskWriteRetry(retryAction)

        XCTAssertNil(store.lastDiskWriteError)
        XCTAssertNotNil(fake.storedFund(closedFund.id)?.config.history_cache)
    }

    func testRetryHistoryCacheWritesSkipsTombstonedFundDuringInFlightDeletion() async throws {
        let deletingFund = FundData(
            platform: "fidelity",
            ticker: "qqq",
            config: FundConfig(fund_type: .stock, status: .closed),
            entries: sampleEntries()
        )
        let healthyFund = FundData(
            platform: "fidelity",
            ticker: "spy",
            config: FundConfig(fund_type: .stock, status: .closed),
            entries: sampleEntries()
        )
        let postDeleteGate = BatchPersistenceGate()
        let fake = FakeFundStore(seed: [deletingFund, healthyFund], postDeleteGate: postDeleteGate)
        fake.setFailHistoryCacheUpdates(true)
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()
        await store.waitForHistoryCachePersistence()

        let retryAction = try XCTUnwrap(store.lastDiskWriteRetryAction)
        fake.setFailHistoryCacheUpdates(false)
        let historyCacheCallsBeforeRetry = fake.events.filter { $0 == "updateHistoryCache" }.count

        let deleteTask = Task { await store.deleteFund(id: deletingFund.id) }
        await postDeleteGate.waitUntilHeld()
        XCTAssertTrue(store.isDeleting(fundId: deletingFund.id))

        await store.runDiskWriteRetry(retryAction)
        let historyCacheCallsAfterRetry = fake.events.filter { $0 == "updateHistoryCache" }.count
        XCTAssertEqual(
            historyCacheCallsAfterRetry,
            historyCacheCallsBeforeRetry + 1,
            "retryHistoryCacheWrites must skip tombstoned deleting IDs and persist only non-deleting funds"
        )
        XCTAssertNil(fake.storedFund(deletingFund.id))
        XCTAssertNotNil(fake.storedFund(healthyFund.id)?.config.history_cache)
        XCTAssertNil(store.lastDiskWriteError)

        await postDeleteGate.release()
        let deleted = await deleteTask.value
        XCTAssertTrue(deleted)
        XCTAssertNil(store.fund(byId: deletingFund.id))
        XCTAssertNotNil(store.fund(byId: healthyFund.id)?.config.history_cache)
    }

    func testCashBalanceReviewWarningUsesReadableFundLabel() async throws {
        var stockConfig = FundConfig(fund_type: .stock)
        stockConfig.manage_cash = false
        let stockEntry1 = FundEntry(date: "2026-01-05", value: 1000, action: .BUY, amount: 300)
        let stockEntry2 = FundEntry(date: "2026-01-10", value: 1100, action: .HOLD)
        let stockFund = FundData(platform: "coinbase", ticker: "btc", config: stockConfig, entries: [stockEntry1, stockEntry2])
        let cashSeed = FundEntry(date: "2026-01-01", value: 1000, cash: 1000, action: .DEPOSIT, amount: 1000)
        var cashFund = FundData(platform: "coinbase", ticker: "cash", config: FundConfig(fund_type: .cash), entries: [cashSeed])
        if case .success(let pair) = buildCashSyncEntry(source: stockFund, entry: stockEntry1, cashFund: cashFund) {
            cashFund.entries.append(pair.entry)
        } else {
            XCTFail("Expected automatic cash sync entry for BUY trade")
        }

        let fake = FakeFundStore(seed: [stockFund, cashFund])
        let store = FundDataStore(store: fake)
        await store.loadIfNeeded()

        // Editing the BUY amount beyond what the cash fund can cover triggers `.needsReview`.
        var edited = stockEntry1
        edited.amount = 1500
        let replaced = await store.replaceEntry(fundId: stockFund.id, original: stockEntry1, index: 0, with: edited)
        XCTAssertTrue(replaced)
        XCTAssertEqual(store.lastDiskWriteSeverity, .warning)
        let warning = try XCTUnwrap(store.lastDiskWriteError)
        XCTAssertTrue(warning.contains("CASH (Coinbase)"), "Expected readable fund name in warning, got: \(warning)")
        XCTAssertFalse(warning.contains("coinbase-cash"), "Primary warning must not expose raw cashReviewFundId")
        let details = try XCTUnwrap(store.lastDiskWriteDetails)
        XCTAssertTrue(details.contains("coinbase-cash"), "Copy Details should retain raw fund ID")
    }

    @MainActor
    private final class RetryCounter {
        var count = 0
    }

    func testRunDiskWriteRetryFencesActionSelectionAndExecutionByActualRevision() async throws {
        let store = FundDataStore(store: FakeFundStore())
        let sharedMessage = "Couldn't save your fund settings. Changes may be lost on next launch."
        let firstActionCalls = RetryCounter()
        let secondActionCalls = RetryCounter()
        let thirdActionCalls = RetryCounter()
        let explicitActionCalls = RetryCounter()

        // 1) Stale revision when a newer same-message error is active must not clear or run.
        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteDetails = "First failure"
        store.lastDiskWriteError = sharedMessage
        store.lastDiskWriteRetryAction = { @MainActor @Sendable in firstActionCalls.count += 1 }
        let rev1 = store.diskWriteErrorRevision

        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteDetails = "Second failure"
        store.lastDiskWriteError = sharedMessage
        store.lastDiskWriteRetryAction = { @MainActor @Sendable in secondActionCalls.count += 1 }
        let rev2 = store.diskWriteErrorRevision
        XCTAssertNotEqual(rev1, rev2)

        let ranStaleByRev = await store.runDiskWriteRetry(matchingRevision: rev1)
        let ranStaleExplicit = await store.runDiskWriteRetry({ explicitActionCalls.count += 1 }, matchingRevision: rev1)
        XCTAssertFalse(ranStaleByRev)
        XCTAssertFalse(ranStaleExplicit)
        XCTAssertEqual(firstActionCalls.count, 0)
        XCTAssertEqual(secondActionCalls.count, 0)
        XCTAssertEqual(explicitActionCalls.count, 0)
        XCTAssertEqual(store.lastDiskWriteDetails, "Second failure")
        XCTAssertEqual(store.diskWriteErrorRevision, rev2)

        // 2) Newer same-message error arriving after clearDiskWriteError(matchingRevision:)
        //    during the banner dismiss -> retry handoff must fence out the stale retry.
        XCTAssertTrue(store.clearDiskWriteError(matchingRevision: rev2))
        XCTAssertNil(store.lastDiskWriteError)

        store.lastDiskWriteSeverity = .error
        store.lastDiskWriteDetails = "Third failure"
        store.lastDiskWriteError = sharedMessage
        store.lastDiskWriteRetryAction = { @MainActor @Sendable in thirdActionCalls.count += 1 }
        let rev3 = store.diskWriteErrorRevision

        let ranHandoffStale = await store.runDiskWriteRetry(matchingRevision: rev2)
        XCTAssertFalse(ranHandoffStale)
        XCTAssertEqual(secondActionCalls.count, 0)
        XCTAssertEqual(thirdActionCalls.count, 0)
        XCTAssertEqual(store.lastDiskWriteError, sharedMessage)
        XCTAssertEqual(store.lastDiskWriteDetails, "Third failure")
        XCTAssertEqual(store.diskWriteErrorRevision, rev3)

        // 3) Matching handoff (clear rev3, then run rev3 with no intervening error) runs once.
        XCTAssertTrue(store.clearDiskWriteError(matchingRevision: rev3))
        let ranValidHandoff = await store.runDiskWriteRetry(matchingRevision: rev3)
        XCTAssertTrue(ranValidHandoff)
        XCTAssertEqual(thirdActionCalls.count, 1)

        // 4) Re-invoking the already-consumed handoff revision is a no-op.
        let ranDuplicate = await store.runDiskWriteRetry(matchingRevision: rev3)
        XCTAssertFalse(ranDuplicate)
        XCTAssertEqual(thirdActionCalls.count, 1)
    }
}

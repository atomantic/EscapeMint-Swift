import XCTest
import os
@testable import EscapeMint

/// Concurrency stress tests for the actor-based `FundStore` (#65).
///
/// `FundStore` is an `actor`, so the Swift runtime serializes all calls to its
/// isolated methods. These tests fire many *overlapping* writes (appends, full
/// replaces, and mixed read/write traffic) at the store from concurrent tasks
/// and assert that:
///   - no write is lost or duplicated,
///   - the on-disk TSV always parses cleanly (no torn/interleaved bytes), and
///   - concurrent writes to different funds stay isolated from one another.
///
/// Isolation: every test runs against its own temp-directory `FundStore` (removed in
/// teardown) with uniquely-named funds, so runs never collide with each other or
/// with real user data. `writeFund`/`appendEntry`/`replaceEntries`/`readFundById`
/// all key off the fund id, and the unique-per-test ids guarantee disjoint files.
final class FundStoreConcurrencyTests: XCTestCase {

    private lazy var store: FundStore = makeIsolatedFundStore()

    /// Create a uniquely-named fund (so concurrent test runs never collide) seeded
    /// with a header-only TSV, and register teardown cleanup immediately.
    private func makeFund(tag: String) async throws -> String {
        let id = "concurrency-\(tag)-\(UUID().uuidString.prefix(8).lowercased())"
        let fund = FundData(
            platform: id, ticker: "x",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: []
        )
        try await store.writeFund(fund)
        let fundId = fund.id
        addTeardownBlock { [store] in
            try? await store.deleteFund(id: fundId)
        }
        return fundId
    }

    // `static` so the concurrent task closures don't capture `self` (a non-Sendable
    // XCTestCase) — Swift 6 strict concurrency rejects that capture.
    private static func makeEntry(_ i: Int) -> FundEntry {
        // Distinct date per index so every appended row is uniquely identifiable
        // and order-independent verification can match on date.
        let day = String(format: "%02d", (i % 28) + 1)
        let month = String(format: "%02d", (i / 28) % 12 + 1)
        return FundEntry(
            date: "2025-\(month)-\(day)",
            value: Double(1000 + i),
            action: .BUY,
            amount: Double(i),
            shares: Double(i) * 0.5,
            notes: "row-\(i)"
        )
    }

    // MARK: - Concurrent appends to one fund

    /// Fire N concurrent `appendEntry` calls at a single fund. The actor must
    /// serialize the in-place FileHandle appends so that every line lands intact
    /// and the resulting TSV parses to exactly N rows with no corruption.
    func testConcurrentAppendsSerializeWithoutCorruption() async throws {
        let fundId = try await makeFund(tag: "append")
        let count = 200

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<count {
                group.addTask { [store] in
                    try? await store.appendEntry(fundId: fundId, entry: Self.makeEntry(i))
                }
            }
        }

        let maybeReloaded = await store.readFundById(fundId)
        let reloaded = try XCTUnwrap(maybeReloaded)
        // No row lost, none duplicated — all appends serialized cleanly.
        XCTAssertEqual(reloaded.entries.count, count,
                       "Every concurrent append must land exactly once")

        // Each row must be intact: a torn append would corrupt a line such that
        // readableTSV either rejects it or mangles its fields.
        let notes = Set(reloaded.entries.compactMap { $0.notes })
        let expected = Set((0..<count).map { "row-\($0)" })
        XCTAssertEqual(notes, expected, "All appended rows present and uncorrupted")

        // Re-reading the raw bytes must reparse to the same count — proves the
        // serialized form on disk is well-formed (no interleaved partial writes).
        // `readFundEntries` is nonisolated (true parallel I/O), so no await needed.
        XCTAssertEqual(store.readFundEntries(id: fundId)?.count, count)
    }

    // MARK: - Concurrent full replaces

    /// Fire many concurrent `replaceEntries` (each an atomic full rewrite) at one
    /// fund. The final on-disk state must be exactly one of the submitted snapshots
    /// — never a torn blend of two — and must always parse cleanly mid-flight.
    func testConcurrentReplacesYieldOneIntactSnapshot() async throws {
        let fundId = try await makeFund(tag: "replace")
        let writers = 50

        // Each writer replaces the whole TSV with a snapshot of a distinct size,
        // tagged in notes so we can identify which writer "won".
        await withTaskGroup(of: Void.self) { group in
            for w in 1...writers {
                group.addTask { [store] in
                    let snapshot = (0..<w).map { i -> FundEntry in
                        var e = Self.makeEntry(i)
                        e.notes = "writer-\(w)"
                        return e
                    }
                    try? await store.replaceEntries(fundId: fundId, entries: snapshot)
                }
            }
        }

        let maybeReloaded = await store.readFundById(fundId)
        let entries = try XCTUnwrap(maybeReloaded).entries
        // The surviving file must be a complete, uncorrupted snapshot from a single
        // writer: all rows share one writer tag and the count matches that tag.
        let tags = Set(entries.compactMap { $0.notes })
        XCTAssertEqual(tags.count, 1, "Final file must be one intact snapshot, not a blend")
        if let tag = tags.first, let w = Int(tag.replacingOccurrences(of: "writer-", with: "")) {
            XCTAssertEqual(entries.count, w, "Snapshot row count must match its writer")
        } else {
            XCTFail("Unexpected notes tag in final snapshot: \(tags)")
        }
    }

    // MARK: - Interleaved appends + replaces

    /// Mix concurrent appends and full replaces against one fund. Every observed
    /// state must be a complete submitted replacement snapshot followed by complete
    /// appends; an empty result, a dropped partial row, or a blended replacement fails.
    func testInterleavedAppendsAndReplacesAlwaysParseCleanly() async throws {
        let fundId = try await makeFund(tag: "mixed")
        let baseline = FundEntry(date: "2024-12-31", value: 1, notes: "baseline-0")
        try await store.replaceEntries(fundId: fundId, entries: [baseline])

        let replaceCount = 40
        let appendCount = 80
        let replacementSnapshots: [Int: [String]] = Dictionary(uniqueKeysWithValues: (0..<replaceCount).map { writer in
            (writer, (0..<(writer % 7 + 1)).map { "replace-\(writer)-\($0)" })
        })

        // Writers return nil. Readers return their entire observed parse, including an
        // empty array (which is deliberately retained and rejected below).
        let observations = try await withThrowingTaskGroup(of: [FundEntry]?.self, returning: [[FundEntry]].self) { group in
            for writer in 0..<replaceCount {
                group.addTask { [store] in
                    let snapshot = (0..<(writer % 7 + 1)).map { row -> FundEntry in
                        var entry = Self.makeEntry(writer * 10 + row)
                        entry.notes = "replace-\(writer)-\(row)"
                        return entry
                    }
                    try await store.replaceEntries(fundId: fundId, entries: snapshot)
                    return nil
                }
            }
            for append in 0..<appendCount {
                group.addTask { [store] in
                    var entry = Self.makeEntry(1000 + append)
                    // Loads are date-sorted (#161): date appends after every replacement row.
                    entry.date = "2026" + entry.date.dropFirst(4)
                    entry.notes = "append-\(append)"
                    try await store.appendEntry(fundId: fundId, entry: entry)
                    return nil
                }
            }
            for _ in 0..<(replaceCount + appendCount) {
                group.addTask { [store] in
                    // Yield so these reads interleave with writes rather than all
                    // necessarily observing the seeded baseline before the storm.
                    await Task.yield()
                    return store.readFundEntries(id: fundId)
                }
            }

            var reads: [[FundEntry]] = []
            for try await result in group {
                if let result { reads.append(result) }
            }
            return reads
        }

        XCTAssertEqual(observations.count, replaceCount + appendCount,
                       "every concurrent reader must report an observed state")
        let maybeFinal = await store.readFundById(fundId)
        let final = try XCTUnwrap(maybeFinal)
        for observed in observations + [final.entries] {
            XCTAssertFalse(observed.isEmpty, "a valid seeded fund must never parse as an empty file")
            let tags = observed.compactMap(\.notes)
            XCTAssertEqual(tags.count, observed.count, "a partial row must not lose its identifying tag")
            XCTAssertEqual(Set(tags).count, tags.count, "no entry may be duplicated or blended")

            let snapshotTags: [String]
            if tags.first == "baseline-0" {
                snapshotTags = ["baseline-0"]
            } else if let first = tags.first,
                      let writer = Int(first.split(separator: "-")[1]),
                      let expected = replacementSnapshots[writer] {
                snapshotTags = expected
            } else {
                XCTFail("state did not begin with a submitted snapshot: \(tags)")
                continue
            }
            XCTAssertGreaterThanOrEqual(tags.count, snapshotTags.count)
            XCTAssertEqual(Array(tags.prefix(snapshotTags.count)), snapshotTags,
                           "replacement portion must be complete and from one writer")
            for tag in tags.dropFirst(snapshotTags.count) {
                XCTAssertTrue(tag.hasPrefix("append-"), "only complete appends may follow a replacement: \(tag)")
            }
        }
    }

    // MARK: - Cross-fund isolation under concurrency

    /// Hammer several distinct funds concurrently. Each fund's writes must remain
    /// isolated: writer K's rows must only ever appear in fund K's file.
    func testConcurrentWritesToDistinctFundsStayIsolated() async throws {
        let fundCount = 8
        let appendsPerFund = 40
        var fundIds: [String] = []
        for k in 0..<fundCount {
            fundIds.append(try await makeFund(tag: "iso\(k)"))
        }

        await withTaskGroup(of: Void.self) { group in
            for (k, fundId) in fundIds.enumerated() {
                for i in 0..<appendsPerFund {
                    group.addTask { [store] in
                        var e = Self.makeEntry(i)
                        e.notes = "fund-\(k)"
                        try? await store.appendEntry(fundId: fundId, entry: e)
                    }
                }
            }
        }

        for (k, fundId) in fundIds.enumerated() {
            let maybeReloaded = await store.readFundById(fundId)
            let entries = try XCTUnwrap(maybeReloaded).entries
            XCTAssertEqual(entries.count, appendsPerFund,
                           "Fund \(k) must hold exactly its own appends")
            let foreign = entries.filter { $0.notes != "fund-\(k)" }
            XCTAssertTrue(foreign.isEmpty,
                          "Fund \(k) leaked rows from another fund: \(foreign.map { $0.notes ?? "" })")
        }
    }

    // MARK: - Concurrent config + entry writes

    /// `writeFund`, `updateConfig`, and `appendEntry` touch the same fund's JSON/TSV
    /// pair from different methods. Running them concurrently must leave both files
    /// individually valid (decodable JSON config, parseable TSV).
    func testConcurrentConfigAndEntryWritesStayValid() async throws {
        let fundId = try await makeFund(tag: "configentry")

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<80 {
                group.addTask { [store] in
                    if i % 2 == 0 {
                        var cfg = FundConfig(fund_type: .stock, status: .active)
                        cfg.target_apy = Double(i) / 100.0
                        _ = try? await store.updateConfig(fundId: fundId, config: cfg)
                    } else {
                        try? await store.appendEntry(fundId: fundId, entry: Self.makeEntry(i))
                    }
                }
            }
        }

        // Both halves must reload into a coherent FundData (config decodes, TSV parses).
        let maybeReloaded = await store.readFundById(fundId)
        let reloaded = try XCTUnwrap(maybeReloaded)
        XCTAssertEqual(reloaded.config.fund_type, .stock)
        // identity fields preserved by updateConfig's merge
        XCTAssertEqual(reloaded.id, fundId)
        for e in reloaded.entries {
            XCTAssertFalse(e.date.isEmpty)
        }
    }

    // MARK: - Off-actor bounded parallel directory scans & 50-fund benchmark

    /// Verifies `FundStore.scanDirectory` runs with bounded parallelism (never exceeding
    /// `maxConcurrency`) and does not hold the `FundStore` actor executor, so concurrent
    /// `appendEntry` and `updateConfig` calls complete while a scan is in flight.
    func testDirectoryScanRunsBoundedParallelOffActorWithoutBlockingWrites() async throws {
        let fundCount = 24
        var fundIds: [String] = []
        for i in 0..<fundCount {
            let id = try await makeFund(tag: "par\(i)")
            try await store.appendEntry(fundId: id, entry: Self.makeEntry(i))
            fundIds.append(id)
        }

        let listing = try store.readAllFundConfigs()
        XCTAssertEqual(listing.configs.count, fundCount)

        struct ConcurrencyState: Sendable {
            var active = 0
            var peak = 0
            var readCount = 0
        }
        let metrics = OSAllocatedUnfairLock(initialState: ConcurrencyState())
        let firstReadEntered = DispatchSemaphore(value: 0)
        let releaseFirstRead = DispatchSemaphore(value: 0)
        let pausedOnce = OSAllocatedUnfairLock(initialState: false)
        let storeRef = store

        let scanTask = Task {
            await FundStore.scanDirectory(
                listing,
                maxConcurrency: FundStore.maxConcurrentDirectoryReads,
                readEntries: { id in
                    let shouldPause = pausedOnce.withLock { alreadyPaused -> Bool in
                        if !alreadyPaused {
                            alreadyPaused = true
                            return true
                        }
                        return false
                    }
                    metrics.withLock { state in
                        state.active += 1
                        state.peak = max(state.peak, state.active)
                        state.readCount += 1
                    }
                    if shouldPause {
                        firstReadEntered.signal()
                        releaseFirstRead.wait()
                    } else {
                        // Brief work so multiple tasks overlap and exercise bounded concurrency.
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    let entries = storeRef.readFundEntries(id: id)
                    metrics.withLock { $0.active -= 1 }
                    return entries
                }
            )
        }
        defer { releaseFirstRead.signal() }

        // Wait until the scan is actively running inside `readEntries`.
        let waitResult = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: firstReadEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(waitResult, .success, "directory scan should begin reading entries")

        // While the scan is paused mid-flight, actor-isolated writes must complete immediately.
        let targetId = fundIds[0]
        try await store.appendEntry(fundId: targetId, entry: Self.makeEntry(999))
        var updatedConfig = FundConfig(fund_type: .stock, status: .active)
        updatedConfig.target_apy = 0.25
        let wroteConfig = try await store.updateConfig(fundId: targetId, config: updatedConfig)
        XCTAssertTrue(wroteConfig, "concurrent actor write must complete without waiting for directory scan")

        releaseFirstRead.signal()
        let snapshot = await scanTask.value

        XCTAssertEqual(snapshot.funds.count, fundCount)
        XCTAssertTrue(snapshot.pending.isEmpty)
        let recorded = metrics.withLock { $0 }
        XCTAssertEqual(recorded.readCount, fundCount)
        XCTAssertGreaterThan(recorded.peak, 1, "directory scan should read multiple funds concurrently")
        XCTAssertLessThanOrEqual(recorded.peak, FundStore.maxConcurrentDirectoryReads,
                                 "directory scan must respect maxConcurrentDirectoryReads bound")
    }

    /// 50-fund benchmark comparing baseline sequential `FundDirectorySnapshot.scan` against
    /// bounded parallel `FundStore.readFundDirectory()` and targeted `FundStore.readFunds(ids:)`,
    /// verifying file-read counts and concurrent write completion.
    func testFiftyFundParallelReloadAndTargetedReadBenchmark() async throws {
        let store = self.store
        let fundCount = 50
        let entriesPerFund = 40
        var fundIds: [String] = []
        fundIds.reserveCapacity(fundCount)

        for f in 0..<fundCount {
            let platform = "bench\(f)-\(UUID().uuidString.prefix(6).lowercased())"
            let entries = (0..<entriesPerFund).map { Self.makeEntry($0) }
            let fund = FundData(
                platform: platform,
                ticker: "spy",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: entries
            )
            try await store.writeFund(fund)
            let fundId = fund.id
            addTeardownBlock { [store] in
                try? await store.deleteFund(id: fundId)
            }
            fundIds.append(fundId)
        }

        let clock = ContinuousClock()

        // 1. Baseline sequential scan (2N file reads on one thread).
        let sequentialReadCount = OSAllocatedUnfairLock(initialState: 0)
        var baselineSnapshot = FundDirectorySnapshot()
        let sequentialDuration = try clock.measure {
            let listing = try store.readAllFundConfigs()
            baselineSnapshot = FundDirectorySnapshot.scan(listing) { id in
                sequentialReadCount.withLock { $0 += 1 }
                return store.readFundEntries(id: id)
            }
        }
        XCTAssertEqual(baselineSnapshot.funds.count, fundCount)
        XCTAssertEqual(sequentialReadCount.withLock { $0 }, fundCount)

        // 2. Post-fix bounded parallel off-actor full reload (with concurrent writes).
        var parallelSnapshot = FundDirectorySnapshot()
        let targetWriteId = fundIds[0]
        let parallelDuration = try await clock.measure {
            async let scan = store.readFundDirectory()
            async let write: Void = store.appendEntry(fundId: targetWriteId, entry: Self.makeEntry(500))
            parallelSnapshot = try await scan
            try await write
        }
        XCTAssertEqual(parallelSnapshot.funds.count, fundCount)
        XCTAssertTrue(parallelSnapshot.pending.isEmpty)

        // 3. Targeted single-fund reload reads only 1 fund instead of all 50.
        var targetedResult: [String: FundReadResult] = [:]
        let targetedDuration = try await clock.measure {
            targetedResult = try await store.readFunds(ids: [targetWriteId])
        }
        XCTAssertEqual(targetedResult.count, 1)
        if case .loaded(let reloaded) = targetedResult[targetWriteId] {
            XCTAssertEqual(reloaded.entries.count, entriesPerFund + 1)
        } else {
            XCTFail("Expected targeted reload to return .loaded for \(targetWriteId)")
        }

        // Record benchmark metrics in test output for visibility.
        let summary = "50-fund scan: sequential=\(sequentialDuration) (\(fundCount) TSV reads), "
            + "parallel=\(parallelDuration) (<= \(FundStore.maxConcurrentDirectoryReads) concurrent), "
            + "targeted=\(targetedDuration) (1 fund read)"
        await MainActor.run {
            XCTContext.runActivity(named: summary) { _ in }
        }
    }

    // MARK: - Nonisolated Backup Export Concurrency & Benchmark

    /// Verifies `FundStore.exportToBackupJSON()` does not hold the `FundStore` actor lock
    /// during directory scanning, JSON encoding, or disk writes, allowing concurrent actor
    /// operations to complete immediately while an export is in flight.
    func testExportToBackupJSONRunsOffActorWithoutBlockingConcurrentOperations() async throws {
        let fundCount = 12
        var fundIds: [String] = []
        for i in 0..<fundCount {
            let id = try await makeFund(tag: "exp\(i)")
            try await store.appendEntry(fundId: id, entry: Self.makeEntry(i))
            fundIds.append(id)
        }

        let writeEntered = DispatchSemaphore(value: 0)
        let releaseWrite = DispatchSemaphore(value: 0)
        await store.setOnBackupExportWrite {
            writeEntered.signal()
            releaseWrite.wait()
        }
        let storeRef = store
        defer {
            releaseWrite.signal()
            Task { await storeRef.setOnBackupExportWrite(nil) }
        }

        let exportTask = Task {
            try await storeRef.exportToBackupJSON()
        }

        let enteredResult = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: writeEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(enteredResult, .success, "exportToBackupJSON should enter detached write phase")

        // While exportToBackupJSON is synchronously paused in its detached encode/write phase,
        // actor-isolated FundStore operations must complete immediately without blocking.
        let targetId = fundIds[0]
        try await store.appendEntry(fundId: targetId, entry: Self.makeEntry(888))
        let loaded = await store.readFundById(targetId)
        XCTAssertEqual(loaded?.entries.count, 2, "actor-isolated read/write must complete while backup export is in flight")

        releaseWrite.signal()
        let backupURL = try await exportTask.value
        defer { try? FileManager.default.removeItem(at: backupURL) }
        await store.setOnBackupExportWrite(nil)

        let data = try Data(contentsOf: backupURL)
        let decoded = try JSONDecoder().decode(BackupDocument.self, from: data)
        XCTAssertEqual(decoded.funds.count, fundCount)
    }

    /// Verifies nonisolated `FundStore.exportToBackupJSON()` still rejects incomplete
    /// portfolios when any fund config or TSV is missing or unreadable.
    func testExportToBackupJSONRejectsIncompletePortfolio() async throws {
        let firstId = try await makeFund(tag: "inc1")
        let secondId = try await makeFund(tag: "inc2")
        try await store.appendEntry(fundId: firstId, entry: Self.makeEntry(1))
        try await store.appendEntry(fundId: secondId, entry: Self.makeEntry(2))

        let dir = store.fundsDirectory
        let tsvURL = dir.appending(path: "\(secondId).tsv", directoryHint: .notDirectory)
        let jsonURL = dir.appending(path: "\(secondId).json", directoryHint: .notDirectory)
        let originalTSV = try Data(contentsOf: tsvURL)
        let originalJSON = try Data(contentsOf: jsonURL)

        // Missing TSV marks the fund as pending.
        try FileManager.default.removeItem(at: tsvURL)
        do {
            let url = try await store.exportToBackupJSON()
            try? FileManager.default.removeItem(at: url)
            XCTFail("Expected exportToBackupJSON to throw incompletePortfolio when TSV is missing")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, 7)
        }

        // Restore TSV and corrupt JSON so the fund is recorded in unavailableIDs.
        try originalTSV.write(to: tsvURL)
        try Data("not-json".utf8).write(to: jsonURL)
        do {
            let url = try await store.exportToBackupJSON()
            try? FileManager.default.removeItem(at: url)
            XCTFail("Expected exportToBackupJSON to throw incompletePortfolio when config JSON is unreadable")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, 7)
        }

        // Restore original config so teardown and subsequent reads stay clean.
        try originalJSON.write(to: jsonURL)
    }

    /// Multi-fund benchmark comparing baseline serial backup scan + encode against
    /// nonisolated bounded-parallel `FundStore.exportToBackupJSON()` and recording
    /// wall-clock runtime and concurrent actor-responsiveness latency.
    func testMultiFundBackupExportBenchmarkBaselineVsNonisolated() async throws {
        let store = self.store
        let fundCount = 40
        let entriesPerFund = 30
        var fundIds: [String] = []
        fundIds.reserveCapacity(fundCount)

        for f in 0..<fundCount {
            let platform = "expbench\(f)-\(UUID().uuidString.prefix(6).lowercased())"
            let entries = (0..<entriesPerFund).map { Self.makeEntry($0) }
            let fund = FundData(
                platform: platform,
                ticker: "vti",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: entries
            )
            try await store.writeFund(fund)
            let fundId = fund.id
            addTeardownBlock { [store] in
                try? await store.deleteFund(id: fundId)
            }
            fundIds.append(fundId)
        }

        let clock = ContinuousClock()

        // 1. Baseline serial scan + JSON encoding + atomic write.
        let baselineURL = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-baseline-bench-\(UUID().uuidString).json", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: baselineURL) }

        var baselineFundCount = 0
        let baselineDuration = try clock.measure {
            let listing = try store.readAllFundConfigs()
            let snapshot = FundDirectorySnapshot.scan(listing) { id in
                store.readFundEntries(id: id)
            }
            let backupFunds = snapshot.funds.map { fund in
                BackupFund(
                    id: fund.id,
                    platform: fund.platform,
                    ticker: fund.ticker,
                    config: fund.config,
                    entries: fund.entries
                )
            }
            baselineFundCount = backupFunds.count
            let doc = BackupDocument(
                funds: backupFunds,
                backupDate: ISO8601DateFormatter().string(from: Date())
            )
            let data = try JSONEncoder.pretty.encode(doc)
            try data.write(to: baselineURL, options: .atomic)
        }
        XCTAssertEqual(baselineFundCount, fundCount)

        // 2. Nonisolated bounded-parallel exportToBackupJSON() with concurrent actor call.
        let targetId = fundIds[0]
        var exportedURL: URL?
        var actorCallDuration: Duration = .zero
        let nonisolatedDuration = try await clock.measure {
            async let exportResult = store.exportToBackupJSON()
            async let responsiveRead: Duration = {
                await clock.measure {
                    let loaded = await store.readFundById(targetId)
                    XCTAssertEqual(loaded?.entries.count, entriesPerFund)
                }
            }()
            exportedURL = try await exportResult
            actorCallDuration = await responsiveRead
        }
        let backupURL = try XCTUnwrap(exportedURL)
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        XCTAssertEqual(decoded.funds.count, fundCount)

        let summary = "40-fund backup export: baselineSerial=\(baselineDuration), "
            + "nonisolatedParallel=\(nonisolatedDuration) (<= \(FundStore.maxConcurrentDirectoryReads) concurrent), "
            + "concurrentActorRead=\(actorCallDuration)"
        await MainActor.run {
            XCTContext.runActivity(named: summary) { _ in }
        }
    }

    /// Holds `exportToBackupJSON()` during its off-actor snapshot scan (between config
    /// listing and history reading) and proves concurrent actor reads complete without
    /// blocking on the scan.
    func testExportToBackupJSONHoldsSnapshotScanWithoutBlockingConcurrentActorReads() async throws {
        actor ScanGate {
            private var entered = false
            private var released = false
            private var enteredWaiter: CheckedContinuation<Void, Never>?
            private var releaseWaiter: CheckedContinuation<Void, Never>?

            func pause() async {
                entered = true
                enteredWaiter?.resume()
                enteredWaiter = nil
                guard !released else { return }
                await withCheckedContinuation { releaseWaiter = $0 }
            }

            func waitUntilEntered() async {
                guard !entered else { return }
                await withCheckedContinuation { enteredWaiter = $0 }
            }

            func release() {
                released = true
                releaseWaiter?.resume()
                releaseWaiter = nil
            }
        }

        let fundCount = 8
        var fundIds: [String] = []
        for i in 0..<fundCount {
            let id = try await makeFund(tag: "scanhold\(i)")
            try await store.appendEntry(fundId: id, entry: Self.makeEntry(i))
            fundIds.append(id)
        }

        let gate = ScanGate()
        let storeRef = store
        await store.setOnBackupExportScan {
            await gate.pause()
        }
        defer {
            Task {
                await gate.release()
                await storeRef.setOnBackupExportScan(nil)
            }
        }

        let exportTask = Task {
            try await storeRef.exportToBackupJSON()
        }

        await gate.waitUntilEntered()
        // While the off-actor snapshot scan is held between listing configs and reading
        // histories, actor-isolated reads must complete immediately without blocking.
        let loaded = await store.readFundById(fundIds[0])
        XCTAssertEqual(loaded?.entries.count, 1)

        await gate.release()
        let backupURL = try await exportTask.value
        defer { try? FileManager.default.removeItem(at: backupURL) }
        await store.setOnBackupExportScan(nil)

        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        XCTAssertEqual(decoded.funds.count, fundCount)
    }

    /// Holds `exportToBackupJSON()` during its snapshot scan while an actor mutation
    /// updates both config and history, proving the mutation-generation fence retries
    /// rather than exporting a mixed snapshot (earlier config + later history).
    func testExportToBackupJSONRetriesOnConcurrentMutationDuringSnapshotScanWithoutMixedSnapshot() async throws {
        let platform = "scanmut-\(UUID().uuidString.prefix(8).lowercased())"
        let fund = FundData(
            platform: platform,
            ticker: "btc",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.15),
            entries: [Self.makeEntry(1)]
        )
        try await store.writeFund(fund)
        let fundId = fund.id
        let storeRef = store
        addTeardownBlock { [storeRef] in
            try? await storeRef.deleteFund(id: fundId)
        }

        let scanAttempts = OSAllocatedUnfairLock(initialState: 0)
        await store.setOnBackupExportScan {
            let attempt = scanAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            guard attempt == 1 else { return }
            let updatedConfig = FundConfig(fund_type: .stock, status: .active, target_apy: 0.45)
            _ = try? await storeRef.updateConfig(fundId: fundId, config: updatedConfig)
            try? await storeRef.appendEntry(fundId: fundId, entry: Self.makeEntry(2))
        }
        defer {
            Task { await storeRef.setOnBackupExportScan(nil) }
        }

        let backupURL = try await store.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: backupURL) }
        await store.setOnBackupExportScan(nil)

        XCTAssertGreaterThanOrEqual(
            scanAttempts.withLock { $0 },
            2,
            "exportToBackupJSON must retry its scan when a concurrent mutation bumps the fence"
        )
        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        let exported = try XCTUnwrap(decoded.funds.first { $0.id == fundId })
        XCTAssertEqual(exported.config.target_apy, 0.45, "exported config must match post-mutation state")
        XCTAssertEqual(exported.entries.count, 2, "exported entries must match post-mutation state")
    }

    /// Holds `exportToBackupJSON()` during its snapshot scan while `renameFund` moves
    /// a fund to a new ID, proving the fence retries and exports the renamed fund
    /// without omitting it or throwing a spurious `incompletePortfolio` error.
    func testExportToBackupJSONRetriesOnConcurrentRenameDuringSnapshotScanWithoutOmittingFund() async throws {
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let fundA = FundData(
            platform: "scanrena\(suffix)",
            ticker: "vti",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [Self.makeEntry(10)]
        )
        let fundB = FundData(
            platform: "scanrenb\(suffix)",
            ticker: "vxus",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [Self.makeEntry(20)]
        )
        let renamedFundA = FundData(
            platform: "scanrenc\(suffix)",
            ticker: "vti",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [Self.makeEntry(10)]
        )
        try await store.writeFunds([fundA, fundB])
        let oldId = fundA.id
        let keepId = fundB.id
        let newId = renamedFundA.id
        let storeRef = store
        addTeardownBlock { [storeRef] in
            try? await storeRef.deleteFund(id: oldId)
            try? await storeRef.deleteFund(id: keepId)
            try? await storeRef.deleteFund(id: newId)
        }

        let scanAttempts = OSAllocatedUnfairLock(initialState: 0)
        await store.setOnBackupExportScan {
            let attempt = scanAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            guard attempt == 1 else { return }
            try? await storeRef.renameFund(from: oldId, to: renamedFundA)
        }
        defer {
            Task { await storeRef.setOnBackupExportScan(nil) }
        }

        let backupURL = try await store.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: backupURL) }
        await store.setOnBackupExportScan(nil)

        XCTAssertGreaterThanOrEqual(scanAttempts.withLock { $0 }, 2)
        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        XCTAssertEqual(Set(decoded.funds.map(\.id)), Set([keepId, newId]))
        XCTAssertTrue(decoded.funds.allSatisfy { $0.entries.count == 1 })
    }

    /// Holds `exportToBackupJSON()` during its snapshot scan while `retryICloudIfNeeded()`
    /// switches `fundsDirectory` from local fallback to iCloud, proving the scan pins the
    /// root and retries cleanly against the new iCloud directory without mixing roots.
    func testExportToBackupJSONRetriesOnICloudRootSwitchDuringSnapshotScan() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-export-icloud-switch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let localDocuments = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let localFundsDir = localDocuments.appending(path: "funds", directoryHint: .isDirectory)
        let iCloudRoot = root.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        let iCloudFundsDir = iCloudRoot.appending(path: "Documents/funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localFundsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iCloudFundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let localSeedStore = FundStore(fundsDirectory: localFundsDir)
        try await localSeedStore.writeFund(FundData(
            platform: "localonly",
            ticker: "btc",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [Self.makeEntry(1)]
        ))

        let cloudSeedStore = FundStore(fundsDirectory: iCloudFundsDir)
        try await cloudSeedStore.writeFunds([
            FundData(
                platform: "cloudone",
                ticker: "btc",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: [Self.makeEntry(2)]
            ),
            FundData(
                platform: "cloudtwo",
                ticker: "eth",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: [Self.makeEntry(3)]
            ),
        ])

        let cloudURLBox = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let switchingStore = FundStore(
            fileManager: BackupScanICloudFileManager(localDocuments: localDocuments),
            skipICloud: false,
            ubiquityURLProvider: { cloudURLBox.withLock { $0 } }
        )
        await switchingStore.resolveStorageLocation()
        XCTAssertFalse(switchingStore.isICloud)

        let scanAttempts = OSAllocatedUnfairLock(initialState: 0)
        await switchingStore.setOnBackupExportScan {
            let attempt = scanAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            guard attempt == 1 else { return }
            cloudURLBox.withLock { $0 = iCloudRoot }
            _ = await switchingStore.retryICloudIfNeeded(maxAttempts: 1, delay: .zero)
        }
        defer {
            Task { await switchingStore.setOnBackupExportScan(nil) }
        }

        let backupURL = try await switchingStore.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: backupURL) }
        await switchingStore.setOnBackupExportScan(nil)

        XCTAssertTrue(switchingStore.isICloud)
        XCTAssertGreaterThanOrEqual(scanAttempts.withLock { $0 }, 2)
        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        XCTAssertEqual(Set(decoded.funds.map(\.id)), Set(["cloudone-btc", "cloudtwo-eth"]))
    }

    /// Holds `exportToBackupJSON()` during its snapshot scan while `deleteTestFunds()`
    /// removes multiple test funds in a single batch-fenced actor transaction, verifying
    /// the backup scan retries cleanly and exports only the consistent post-batch state.
    func testExportToBackupJSONRetriesAcrossConcurrentDeleteTestFundsBatch() async throws {
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let realFund = FundData(
            platform: "batchreal\(suffix)",
            ticker: "vti",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [Self.makeEntry(1)]
        )
        let testFund1 = FundData(
            platform: "coinbasetest",
            ticker: "btc\(suffix)",
            config: FundConfig(fund_type: .crypto, status: .active),
            entries: [Self.makeEntry(2)]
        )
        let testFund2 = FundData(
            platform: "robinhoodtest",
            ticker: "eth\(suffix)",
            config: FundConfig(fund_type: .crypto, status: .active),
            entries: [Self.makeEntry(3)]
        )
        try await store.writeFunds([realFund, testFund1, testFund2])
        let realId = realFund.id
        let testId1 = testFund1.id
        let testId2 = testFund2.id
        let storeRef = store
        addTeardownBlock { [storeRef] in
            try? await storeRef.deleteFund(id: realId)
            try? await storeRef.deleteFund(id: testId1)
            try? await storeRef.deleteFund(id: testId2)
        }

        let scanAttempts = OSAllocatedUnfairLock(initialState: 0)
        await store.setOnBackupExportScan {
            let attempt = scanAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            guard attempt == 1 else { return }
            _ = try? await storeRef.deleteTestFunds()
        }
        defer {
            Task { await storeRef.setOnBackupExportScan(nil) }
        }

        let backupURL = try await store.exportToBackupJSON()
        defer { try? FileManager.default.removeItem(at: backupURL) }
        await store.setOnBackupExportScan(nil)

        XCTAssertGreaterThanOrEqual(
            scanAttempts.withLock { $0 },
            2,
            "exportToBackupJSON must retry when deleteTestFunds mutates the directory mid-scan"
        )
        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        XCTAssertTrue(decoded.funds.contains { $0.id == realId })
        XCTAssertFalse(decoded.funds.contains { $0.id == testId1 || $0.id == testId2 })
    }
}

private final class BackupScanICloudFileManager: FileManager {
    private let localDocuments: URL

    init(localDocuments: URL) {
        self.localDocuments = localDocuments
        super.init()
        try? FileManager.default.createDirectory(at: localDocuments, withIntermediateDirectories: true)
    }

    override var ubiquityIdentityToken: (any NSCoding & NSCopying & NSObjectProtocol)? {
        NSString(string: "test-icloud-token")
    }

    override func urls(
        for directory: FileManager.SearchPathDirectory,
        in domainMask: FileManager.SearchPathDomainMask
    ) -> [URL] {
        if directory == .documentDirectory {
            return [localDocuments]
        }
        return super.urls(for: directory, in: domainMask)
    }
}

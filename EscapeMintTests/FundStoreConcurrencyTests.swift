import XCTest
import os
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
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

    /// Verifies `FundStore.readAllFundConfigsAsync` overlaps JSON config reads with bounded
    /// parallelism (1 < peak <= `maxConcurrentDirectoryReads`), reuses one `JSONDecoder` per
    /// worker, preserves `configs` ordering and `unavailableIDs` for corrupt JSON / `.icloud`
    /// stubs / TSV-only entries, keeps actor writes responsive, and short-circuits empty or
    /// zero-JSON directories without spawning workers.
    func testReadAllFundConfigsAsyncRunsBoundedParallelOffActorWithoutBlockingWrites() async throws {
        let fundCount = 24
        var fundIds: [String] = []
        fundIds.reserveCapacity(fundCount)
        for i in 0..<fundCount {
            let id = try await makeFund(tag: "cfgpar\(i)")
            fundIds.append(id)
        }

        let dir = store.fundsDirectory
        let corruptURL = dir.appending(path: "corrupt-fund.json", directoryHint: .notDirectory)
        let icloudStubURL = dir.appending(path: ".cloud-stub.json.icloud", directoryHint: .notDirectory)
        let tsvOnlyURL = dir.appending(path: "tsv-only.tsv", directoryHint: .notDirectory)
        try Data("not-valid-json".utf8).write(to: corruptURL)
        try Data().write(to: icloudStubURL)
        try Data("date\tvalue\n".utf8).write(to: tsvOnlyURL)
        defer {
            try? FileManager.default.removeItem(at: corruptURL)
            try? FileManager.default.removeItem(at: icloudStubURL)
            try? FileManager.default.removeItem(at: tsvOnlyURL)
        }

        let serialListing = try store.readAllFundConfigs()
        XCTAssertEqual(serialListing.configs.count, fundCount)
        XCTAssertTrue(serialListing.unavailableIDs.contains("corrupt-fund"))
        XCTAssertTrue(serialListing.unavailableIDs.contains("cloud-stub"))
        XCTAssertTrue(serialListing.unavailableIDs.contains("tsv-only"))

        struct ConfigConcurrencyState: Sendable {
            var active = 0
            var peak = 0
            var readCount = 0
            var decoderIDs: Set<ObjectIdentifier> = []
        }
        let metrics = OSAllocatedUnfairLock(initialState: ConfigConcurrencyState())
        let firstReadEntered = DispatchSemaphore(value: 0)
        let releaseFirstRead = DispatchSemaphore(value: 0)
        let pausedOnce = OSAllocatedUnfairLock(initialState: false)
        let storeRef = store

        let scanTask = Task {
            try await storeRef.readAllFundConfigsAsync(
                in: dir,
                maxConcurrency: FundStore.maxConcurrentDirectoryReads,
                readConfig: { jsonURL, decoder in
                    let shouldPause = pausedOnce.withLock { alreadyPaused -> Bool in
                        if !alreadyPaused {
                            alreadyPaused = true
                            return true
                        }
                        return false
                    }
                    let decoderID = ObjectIdentifier(decoder)
                    metrics.withLock { state in
                        state.active += 1
                        state.peak = max(state.peak, state.active)
                        state.readCount += 1
                        state.decoderIDs.insert(decoderID)
                    }
                    if shouldPause {
                        firstReadEntered.signal()
                        releaseFirstRead.wait()
                    } else {
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    let config = storeRef.readFundConfig(jsonURL: jsonURL, decoder: decoder)
                    metrics.withLock { $0.active -= 1 }
                    return config
                }
            )
        }
        defer { releaseFirstRead.signal() }

        let waitResult = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: firstReadEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(waitResult, .success, "config scan should begin reading JSON configs")

        // While the config scan is paused mid-flight, actor-isolated writes must complete immediately.
        let targetId = fundIds[0]
        try await store.appendEntry(fundId: targetId, entry: Self.makeEntry(777))
        var updatedConfig = FundConfig(fund_type: .stock, status: .active)
        updatedConfig.target_apy = 0.22
        let wroteConfig = try await store.updateConfig(fundId: targetId, config: updatedConfig)
        XCTAssertTrue(wroteConfig, "concurrent actor write must complete without waiting for config scan")

        releaseFirstRead.signal()
        let asyncListing = try await scanTask.value

        XCTAssertEqual(
            asyncListing.configs.map(\.id),
            serialListing.configs.map(\.id),
            "parallel config scan must preserve exact directory ordering"
        )
        XCTAssertEqual(
            asyncListing.unavailableIDs,
            serialListing.unavailableIDs,
            "parallel config scan must report identical unavailableIDs"
        )
        let recorded = metrics.withLock { $0 }
        XCTAssertEqual(recorded.readCount, fundCount + 1, "should attempt each .json file including corrupt JSON")
        XCTAssertGreaterThan(recorded.peak, 1, "config scan should read multiple JSON files concurrently")
        XCTAssertLessThanOrEqual(
            recorded.peak,
            FundStore.maxConcurrentDirectoryReads,
            "config scan must respect maxConcurrentDirectoryReads bound"
        )
        XCTAssertLessThanOrEqual(
            recorded.decoderIDs.count,
            FundStore.maxConcurrentDirectoryReads,
            "each worker should own at most one JSONDecoder"
        )
        XCTAssertLessThan(
            recorded.decoderIDs.count,
            recorded.readCount,
            "workers should reuse JSONDecoder instances across multiple files"
        )

        // Empty directory and zero-JSON directory must return immediately without spawning workers.
        let edgeDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-empty-cfg-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: edgeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: edgeDir) }

        let edgeCallbackCount = OSAllocatedUnfairLock(initialState: 0)
        let emptyListing = try await storeRef.readAllFundConfigsAsync(in: edgeDir) { _, _ in
            edgeCallbackCount.withLock { $0 += 1 }
            return nil
        }
        XCTAssertTrue(emptyListing.configs.isEmpty)
        XCTAssertTrue(emptyListing.unavailableIDs.isEmpty)
        XCTAssertEqual(edgeCallbackCount.withLock { $0 }, 0)

        try Data("date\tvalue\n".utf8)
            .write(to: edgeDir.appending(path: "only-tsv.tsv", directoryHint: .notDirectory))
        try Data()
            .write(to: edgeDir.appending(path: ".only-cloud.json.icloud", directoryHint: .notDirectory))
        let zeroJSONListing = try await storeRef.readAllFundConfigsAsync(in: edgeDir) { _, _ in
            edgeCallbackCount.withLock { $0 += 1 }
            return nil
        }
        XCTAssertTrue(zeroJSONListing.configs.isEmpty)
        XCTAssertEqual(zeroJSONListing.unavailableIDs, Set(["only-tsv", "only-cloud"]))
        XCTAssertEqual(edgeCallbackCount.withLock { $0 }, 0)
    }

    /// 50-fund before-and-after timing check comparing serial `readAllFundConfigs()` against
    /// bounded-parallel `readAllFundConfigsAsync()` both on raw disk and with simulated
    /// per-file I/O latency.
    func testFiftyFundParallelConfigReadBenchmark() async throws {
        let store = self.store
        let fundCount = 50
        for f in 0..<fundCount {
            let platform = "cfgbench\(f)-\(UUID().uuidString.prefix(6).lowercased())"
            let fund = FundData(
                platform: platform,
                ticker: "qqq",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: []
            )
            try await store.writeFund(fund)
            let fundId = fund.id
            addTeardownBlock { [store] in
                try? await store.deleteFund(id: fundId)
            }
        }

        let clock = ContinuousClock()

        // 1. Raw disk comparison: serial vs bounded-parallel.
        var serialListing = FundConfigListing(configs: [])
        let serialDuration = try clock.measure {
            serialListing = try store.readAllFundConfigs()
        }
        var parallelListing = FundConfigListing(configs: [])
        let parallelDuration = try await clock.measure {
            parallelListing = try await store.readAllFundConfigsAsync()
        }
        XCTAssertEqual(serialListing.configs.count, fundCount)
        XCTAssertEqual(parallelListing.configs.map(\.id), serialListing.configs.map(\.id))
        XCTAssertEqual(parallelListing.unavailableIDs, serialListing.unavailableIDs)

        // 2. Simulated per-file I/O latency comparison: 1 worker (serial) vs 8 workers (parallel).
        let dir = store.fundsDirectory
        let simulatedLatency: TimeInterval = 0.005
        var serialSimulatedListing = FundConfigListing(configs: [])
        let serialSimulatedDuration = try await clock.measure {
            serialSimulatedListing = try await store.readAllFundConfigsAsync(
                in: dir,
                maxConcurrency: 1
            ) { jsonURL, decoder in
                Thread.sleep(forTimeInterval: simulatedLatency)
                return store.readFundConfig(jsonURL: jsonURL, decoder: decoder)
            }
        }
        var parallelSimulatedListing = FundConfigListing(configs: [])
        let parallelSimulatedDuration = try await clock.measure {
            parallelSimulatedListing = try await store.readAllFundConfigsAsync(
                in: dir,
                maxConcurrency: FundStore.maxConcurrentDirectoryReads
            ) { jsonURL, decoder in
                Thread.sleep(forTimeInterval: simulatedLatency)
                return store.readFundConfig(jsonURL: jsonURL, decoder: decoder)
            }
        }
        XCTAssertEqual(serialSimulatedListing.configs.map(\.id), serialListing.configs.map(\.id))
        XCTAssertEqual(parallelSimulatedListing.configs.map(\.id), serialListing.configs.map(\.id))
        XCTAssertLessThan(
            parallelSimulatedDuration,
            serialSimulatedDuration,
            "bounded-parallel config reads must outperform serial reads under per-file I/O latency"
        )

        let summary = "50-fund config read: serial=\(serialDuration), parallel=\(parallelDuration), "
            + "simulatedSerial=\(serialSimulatedDuration), "
            + "simulatedParallel=\(parallelSimulatedDuration) (<= \(FundStore.maxConcurrentDirectoryReads) workers)"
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

    // MARK: - Off-actor import staging

    /// Verifies `prepareBackupImport` and `importFromBackupJSON` execute backup staging
    /// off the `FundStore` actor executor so concurrent actor reads and writes complete
    /// without waiting for staging to finish.
    func testBackupPreflightAndImportStageOffActorWithoutBlockingActorReadsOrWrites() async throws {
        let liveFundId = try await makeFund(tag: "backup-live")
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-backup-offactor-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let importedId = "offactor-staged-\(UUID().uuidString.prefix(8).lowercased())"
        let backupFund = BackupFund(
            id: importedId,
            platform: "offactor",
            ticker: "staged",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.15),
            entries: [FundEntry(date: "2025-01-01", value: 500, action: .BUY, amount: 500)]
        )
        let backupURL = tempDir.appending(path: "backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(BackupDocument(funds: [backupFund], backupDate: "2025-01-01T00:00:00Z"))
            .write(to: backupURL)

        let storeRef = store
        addTeardownBlock { [storeRef] in
            await storeRef.setOnImportStaging(nil)
            try? await storeRef.deleteFund(id: importedId)
        }

        // 1. Pause `prepareBackupImport` synchronously inside `stageBackupFunds`.
        let preflightEntered = DispatchSemaphore(value: 0)
        let releasePreflight = DispatchSemaphore(value: 0)
        let preflightWaitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            preflightEntered.signal()
            let result = releasePreflight.wait(timeout: .now() + 5)
            preflightWaitResult.withLock { $0 = result }
        }
        defer { releasePreflight.signal() }

        let preflightTask = Task {
            try await storeRef.prepareBackupImport(from: backupURL)
        }

        let preflightWait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: preflightEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(preflightWait, .success, "prepareBackupImport should enter off-actor staging")

        // Actor-isolated reads and writes must complete while preflight is still paused.
        try await storeRef.appendEntry(fundId: liveFundId, entry: Self.makeEntry(1))
        var updatedConfig = FundConfig(fund_type: .stock, status: .active)
        updatedConfig.target_apy = 0.22
        let updated = try await storeRef.updateConfig(fundId: liveFundId, config: updatedConfig)
        XCTAssertTrue(updated, "updateConfig must not block on prepareBackupImport")
        let liveRead = await storeRef.readFundById(liveFundId)
        XCTAssertEqual(liveRead?.entries.count, 1)
        XCTAssertNil(
            preflightWaitResult.withLock { $0 },
            "actor operations must complete before prepareBackupImport barrier is released or times out"
        )

        releasePreflight.signal()
        let prepared = try await preflightTask.value
        XCTAssertEqual(
            preflightWaitResult.withLock { $0 },
            .success,
            "prepareBackupImport staging barrier must exit via release, not timeout"
        )
        XCTAssertEqual(prepared.fundCount, 1)

        // 2. Pause `importFromBackupJSON` synchronously during its off-actor staging phase.
        let importEntered = DispatchSemaphore(value: 0)
        let releaseImport = DispatchSemaphore(value: 0)
        let importWaitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            importEntered.signal()
            let result = releaseImport.wait(timeout: .now() + 5)
            importWaitResult.withLock { $0 = result }
        }
        defer { releaseImport.signal() }

        let importTask = Task {
            try await storeRef.importFromBackupJSON(backupURL)
        }

        let importWait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: importEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(importWait, .success, "importFromBackupJSON should enter off-actor staging")

        try await storeRef.appendEntry(fundId: liveFundId, entry: Self.makeEntry(2))
        let liveRead2 = await storeRef.readFundById(liveFundId)
        XCTAssertEqual(liveRead2?.entries.count, 2)
        XCTAssertNil(
            importWaitResult.withLock { $0 },
            "actor operations must complete before importFromBackupJSON barrier is released or times out"
        )

        releaseImport.signal()
        let importedCount = try await importTask.value
        XCTAssertEqual(
            importWaitResult.withLock { $0 },
            .success,
            "importFromBackupJSON staging barrier must exit via release, not timeout"
        )
        XCTAssertEqual(importedCount, 1)
        await storeRef.setOnImportStaging(nil)

        let importedFund = await storeRef.readFundById(importedId)
        XCTAssertEqual(importedFund?.entries.first?.value, 500)
    }

    /// Verifies `prepareDirectoryImport` and `importFromDirectory` enumerate, read, decode,
    /// and validate external files off the `FundStore` actor without blocking concurrent
    /// actor reads or writes, while preserving exact `pairCommitStats` counts.
    func testDirectoryPreflightAndImportStageOffActorWithoutBlockingActorReadsOrWrites() async throws {
        let liveFundId = try await makeFund(tag: "dir-live")
        let sourceDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-dir-offactor-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let validTSV = Data(buildTSV([FundEntry(date: "2025-02-01", value: 250)]).utf8)
        let goodIDs = ["dirconc-good1", "dirconc-good2"]
        for (idx, id) in goodIDs.enumerated() {
            let cfg = FundConfig(
                fund_id: id,
                platform: "dirconc",
                ticker: "good\(idx + 1)",
                fund_type: .stock,
                status: .active,
                target_apy: 0.12
            )
            try JSONEncoder.pretty.encode(cfg)
                .write(to: sourceDir.appending(path: "\(id).json", directoryHint: .notDirectory))
            try validTSV
                .write(to: sourceDir.appending(path: "\(id).tsv", directoryHint: .notDirectory))
        }
        // Include an invalid TSV pair so skipped pairs are counted in `pairCommitStats`.
        let badID = "dirconc-badtsv"
        let badCfg = FundConfig(
            fund_id: badID,
            platform: "dirconc",
            ticker: "badtsv",
            fund_type: .stock,
            status: .active
        )
        try JSONEncoder.pretty.encode(badCfg)
            .write(to: sourceDir.appending(path: "\(badID).json", directoryHint: .notDirectory))
        try Data("date\tvalue\n2025-02-01\tnot-a-number\n".utf8)
            .write(to: sourceDir.appending(path: "\(badID).tsv", directoryHint: .notDirectory))

        let storeRef = store
        addTeardownBlock { [storeRef] in
            await storeRef.setOnImportStaging(nil)
            for id in goodIDs {
                try? await storeRef.deleteFund(id: id)
            }
        }

        // 1. `prepareDirectoryImport` runs off-actor and records decode/parse stats.
        await storeRef.resetPairCommitStats()
        let prepEntered = DispatchSemaphore(value: 0)
        let releasePrep = DispatchSemaphore(value: 0)
        let prepWaitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            prepEntered.signal()
            let result = releasePrep.wait(timeout: .now() + 5)
            prepWaitResult.withLock { $0 = result }
        }
        defer { releasePrep.signal() }

        let prepTask = Task {
            try await storeRef.prepareDirectoryImport(from: sourceDir)
        }
        let prepWait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: prepEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(prepWait, .success, "prepareDirectoryImport should enter off-actor staging")

        try await storeRef.appendEntry(fundId: liveFundId, entry: Self.makeEntry(10))
        let prepLiveRead = await storeRef.readFundById(liveFundId)
        XCTAssertEqual(prepLiveRead?.entries.count, 1)
        XCTAssertNil(
            prepWaitResult.withLock { $0 },
            "actor operations must complete before prepareDirectoryImport barrier is released or times out"
        )

        releasePrep.signal()
        let prepared = try await prepTask.value
        XCTAssertEqual(
            prepWaitResult.withLock { $0 },
            .success,
            "prepareDirectoryImport staging barrier must exit via release, not timeout"
        )
        XCTAssertEqual(prepared.fundCount, 2)
        XCTAssertEqual(prepared.skippedCount, 1)
        let prepStats = await storeRef.pairCommitStats
        XCTAssertEqual(prepStats.configJSONDecodes, 3)
        XCTAssertEqual(prepStats.tsvFullParses, 3)
        XCTAssertEqual(prepStats.livePairCommits, 0)
        XCTAssertEqual(prepStats.liveFileWrites, 0)

        // 2. `importFromDirectory` stages off-actor, then commits on-actor with unchanged stats.
        await storeRef.resetPairCommitStats()
        let dirEntered = DispatchSemaphore(value: 0)
        let releaseDir = DispatchSemaphore(value: 0)
        let dirWaitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            dirEntered.signal()
            let result = releaseDir.wait(timeout: .now() + 5)
            dirWaitResult.withLock { $0 = result }
        }
        defer { releaseDir.signal() }

        let dirTask = Task {
            try await storeRef.importFromDirectory(sourceDir)
        }
        let dirWait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: dirEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(dirWait, .success, "importFromDirectory should enter off-actor staging")

        try await storeRef.appendEntry(fundId: liveFundId, entry: Self.makeEntry(11))
        var cfg = FundConfig(fund_type: .stock, status: .active)
        cfg.target_apy = 0.19
        let updated = try await storeRef.updateConfig(fundId: liveFundId, config: cfg)
        XCTAssertTrue(updated, "updateConfig must not block on importFromDirectory staging")
        XCTAssertNil(
            dirWaitResult.withLock { $0 },
            "actor operations must complete before importFromDirectory barrier is released or times out"
        )

        releaseDir.signal()
        let importedCount = try await dirTask.value
        XCTAssertEqual(
            dirWaitResult.withLock { $0 },
            .success,
            "importFromDirectory staging barrier must exit via release, not timeout"
        )
        await storeRef.setOnImportStaging(nil)

        XCTAssertEqual(importedCount, 2)
        let stats = await storeRef.pairCommitStats
        XCTAssertEqual(stats.configJSONDecodes, 3)
        XCTAssertEqual(stats.tsvFullParses, 3)
        XCTAssertEqual(stats.livePairCommits, 2)
        XCTAssertEqual(stats.liveFileWrites, 4)
        let imported1 = await storeRef.readFundById(goodIDs[0])
        XCTAssertEqual(imported1?.entries.first?.value, 250)
    }

    /// Verifies direct backup merge imports refuse commit when a concurrent append, config
    /// update, or new-fund creation mutates the same destination ID during off-actor staging.
    func testDirectBackupImportRefusesCommitWhenDestinationMutatesDuringStaging() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-backup-conflict-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let destId = try await makeFund(tag: "conflict-dest")
        try await store.appendEntry(fundId: destId, entry: Self.makeEntry(1))

        let backupDest = BackupFund(
            id: destId,
            platform: "conflict",
            ticker: "dest",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.15),
            entries: [FundEntry(date: "2025-01-01", value: 999, action: .BUY, amount: 999)]
        )
        let destBackupURL = tempDir.appending(path: "dest-backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(BackupDocument(funds: [backupDest], backupDate: "2025-01-01T00:00:00Z"))
            .write(to: destBackupURL)

        let storeRef = store
        addTeardownBlock { [storeRef] in
            await storeRef.setOnImportStaging(nil)
        }

        // 1. Concurrent appendEntry on the same destination must not be overwritten.
        let entered1 = DispatchSemaphore(value: 0)
        let release1 = DispatchSemaphore(value: 0)
        let waitResult1 = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            entered1.signal()
            let result = release1.wait(timeout: .now() + 5)
            waitResult1.withLock { $0 = result }
        }
        defer { release1.signal() }

        let task1 = Task { try await storeRef.importFromBackupJSON(destBackupURL) }
        let wait1 = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: entered1.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(wait1, .success)

        try await storeRef.appendEntry(fundId: destId, entry: Self.makeEntry(2))
        XCTAssertNil(waitResult1.withLock { $0 })
        release1.signal()

        do {
            _ = try await task1.value
            XCTFail("Expected conflict error when destination fund was appended during staging")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        XCTAssertEqual(waitResult1.withLock { $0 }, .success)
        let afterAppend = await storeRef.readFundById(destId)
        XCTAssertEqual(afterAppend?.entries.count, 2, "Concurrent append must be preserved")

        // 2. Concurrent updateConfig on the same destination must not be overwritten.
        let entered2 = DispatchSemaphore(value: 0)
        let release2 = DispatchSemaphore(value: 0)
        let waitResult2 = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            entered2.signal()
            let result = release2.wait(timeout: .now() + 5)
            waitResult2.withLock { $0 = result }
        }
        defer { release2.signal() }

        let task2 = Task { try await storeRef.importFromBackupJSON(destBackupURL) }
        let wait2 = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: entered2.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(wait2, .success)

        var updatedCfg = FundConfig(fund_type: .stock, status: .active)
        updatedCfg.target_apy = 0.33
        let cfgUpdated = try await storeRef.updateConfig(fundId: destId, config: updatedCfg)
        XCTAssertTrue(cfgUpdated)
        XCTAssertNil(waitResult2.withLock { $0 })
        release2.signal()

        do {
            _ = try await task2.value
            XCTFail("Expected conflict error when destination config changed during staging")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        XCTAssertEqual(waitResult2.withLock { $0 }, .success)
        let afterConfig = await storeRef.readFundById(destId)
        XCTAssertEqual(afterConfig?.config.target_apy, 0.33, "Concurrent config mutation must be preserved")

        // 3. Concurrent creation of a new fund with the same destination ID must not be overwritten.
        let newPlatform = "newlycreated-\(UUID().uuidString.prefix(8).lowercased())"
        let newFund = FundData(
            platform: newPlatform,
            ticker: "asset",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.44),
            entries: [FundEntry(date: "2025-03-01", value: 777)]
        )
        let newId = newFund.id
        addTeardownBlock { [storeRef] in
            try? await storeRef.deleteFund(id: newId)
        }
        let newBackup = BackupFund(
            id: newId,
            platform: newPlatform,
            ticker: "asset",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.10),
            entries: [FundEntry(date: "2025-01-01", value: 111)]
        )
        let newBackupURL = tempDir.appending(path: "new-backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(BackupDocument(funds: [newBackup], backupDate: "2025-01-01T00:00:00Z"))
            .write(to: newBackupURL)

        let entered3 = DispatchSemaphore(value: 0)
        let release3 = DispatchSemaphore(value: 0)
        let waitResult3 = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            entered3.signal()
            let result = release3.wait(timeout: .now() + 5)
            waitResult3.withLock { $0 = result }
        }
        defer { release3.signal() }

        let task3 = Task { try await storeRef.importFromBackupJSON(newBackupURL) }
        let wait3 = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: entered3.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(wait3, .success)

        try await storeRef.writeFund(newFund)
        XCTAssertNil(waitResult3.withLock { $0 })
        release3.signal()

        do {
            _ = try await task3.value
            XCTFail("Expected conflict error when destination fund was created during staging")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        XCTAssertEqual(waitResult3.withLock { $0 }, .success)
        await storeRef.setOnImportStaging(nil)
        let preservedNew = await storeRef.readFundById(newId)
        XCTAssertEqual(preservedNew?.entries.first?.value, 777, "Newly created fund must not be overwritten")
    }

    /// Verifies direct directory import refuses commit if a destination fund mutates during staging.
    func testDirectDirectoryImportRefusesCommitWhenDestinationMutatesDuringStaging() async throws {
        let destId = try await makeFund(tag: "dir-conflict")
        try await store.appendEntry(fundId: destId, entry: Self.makeEntry(1))

        let sourceDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-dir-conflict-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let cfg = FundConfig(
            fund_id: destId,
            platform: "dirconflict",
            ticker: "dest",
            fund_type: .stock,
            status: .active,
            target_apy: 0.12
        )
        try JSONEncoder.pretty.encode(cfg)
            .write(to: sourceDir.appending(path: "\(destId).json", directoryHint: .notDirectory))
        try Data(buildTSV([FundEntry(date: "2025-02-01", value: 888)]).utf8)
            .write(to: sourceDir.appending(path: "\(destId).tsv", directoryHint: .notDirectory))

        let storeRef = store
        addTeardownBlock { [storeRef] in
            await storeRef.setOnImportStaging(nil)
        }

        await storeRef.resetPairCommitStats()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let waitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            entered.signal()
            let result = release.wait(timeout: .now() + 5)
            waitResult.withLock { $0 = result }
        }
        defer { release.signal() }

        let dirTask = Task { try await storeRef.importFromDirectory(sourceDir) }
        let wait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: entered.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(wait, .success)

        try await storeRef.appendEntry(fundId: destId, entry: Self.makeEntry(2))
        XCTAssertNil(waitResult.withLock { $0 })
        release.signal()

        do {
            _ = try await dirTask.value
            XCTFail("Expected conflict error when directory import destination mutated during staging")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        XCTAssertEqual(waitResult.withLock { $0 }, .success)
        await storeRef.setOnImportStaging(nil)

        let preserved = await storeRef.readFundById(destId)
        XCTAssertEqual(preserved?.entries.count, 2, "Concurrent append must not be overwritten by directory import")
        let stats = await storeRef.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 0)
        XCTAssertEqual(stats.liveFileWrites, 0)
    }

    /// Verifies `replaceAllFundsFromBackupJSON` enforces a portfolio-wide fence so a newly
    /// created unrelated fund cannot be deleted by a concurrent replace-all staged earlier.
    func testDirectReplaceAllRefusesCommitWhenAnyPortfolioMutationOccursDuringStaging() async throws {
        let existingId = try await makeFund(tag: "replace-existing")
        try await store.appendEntry(fundId: existingId, entry: Self.makeEntry(1))

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-replace-conflict-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backupOnlyId = "replace-only-\(UUID().uuidString.prefix(8).lowercased())"
        let backupFund = BackupFund(
            id: backupOnlyId,
            platform: "replaceonly",
            ticker: "btc",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [FundEntry(date: "2025-01-01", value: 400)]
        )
        let backupURL = tempDir.appending(path: "replace-backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(BackupDocument(funds: [backupFund], backupDate: "2025-01-01T00:00:00Z"))
            .write(to: backupURL)

        let storeRef = store
        addTeardownBlock { [storeRef] in
            await storeRef.setOnImportStaging(nil)
            try? await storeRef.deleteFund(id: backupOnlyId)
        }

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let waitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            entered.signal()
            let result = release.wait(timeout: .now() + 5)
            waitResult.withLock { $0 = result }
        }
        defer { release.signal() }

        let replaceTask = Task { try await storeRef.replaceAllFundsFromBackupJSON(backupURL) }
        let wait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: entered.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(wait, .success)

        // Create a brand-new unrelated fund while replace-all is paused off-actor.
        let newlyCreatedId = try await makeFund(tag: "replace-new")
        try await storeRef.appendEntry(fundId: newlyCreatedId, entry: Self.makeEntry(3))
        XCTAssertNil(waitResult.withLock { $0 })
        release.signal()

        do {
            _ = try await replaceTask.value
            XCTFail("Expected portfolio-wide conflict error when a new fund was created during replace-all staging")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        XCTAssertEqual(waitResult.withLock { $0 }, .success)
        await storeRef.setOnImportStaging(nil)

        let preservedExisting = await storeRef.readFundById(existingId)
        let preservedNew = await storeRef.readFundById(newlyCreatedId)
        let installedBackup = await storeRef.readFundById(backupOnlyId)
        XCTAssertEqual(preservedExisting?.entries.count, 1, "Existing fund must remain intact")
        XCTAssertEqual(preservedNew?.entries.count, 1, "Newly created fund must not be deleted by stale replace-all")
        XCTAssertNil(installedBackup, "Refused replace-all must not install staged funds")
    }

    /// Prepared confirmation must fence the actual swap, not just direct JSON imports.
    func testPreparedReplaceAllRefusesCommitAfterConcurrentAppend() async throws {
        let id = try await makeFund(tag: "prepared-replace")
        try await store.appendEntry(fundId: id, entry: Self.makeEntry(1))
        let root = FileManager.default.temporaryDirectory
            .appending(path: "prepared-replace-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try XCTUnwrap(store.readFundEntries(id: id))
        let source = FundStore(fundsDirectory: root)
        let loaded = await store.readFundById(id)
        let live = try XCTUnwrap(loaded)
        try await source.writeFund(live)
        let prepared = try await store.prepareDirectoryImport(from: root)
        let storeRef = store
        await storeRef.setOnReplaceAllStaging {
            try? await storeRef.appendEntry(fundId: id, entry: Self.makeEntry(2))
        }
        do {
            _ = try await storeRef.replaceAllFundsWithResult(from: prepared)
            XCTFail("Expected conflict instead of overwriting concurrent append")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        await storeRef.setOnReplaceAllStaging(nil)
        let entries = try XCTUnwrap(storeRef.readFundEntries(id: id))
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first, original.first)

        // A cancelled prepared replacement must also leave the appended edit intact.
        await storeRef.setOnReplaceAllStaging {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let cancelled = Task { try await storeRef.replaceAllFundsWithResult(from: prepared) }
        do {
            _ = try await cancelled.value
            XCTFail("Expected cancellation before the swap")
        } catch is CancellationError {
            // Expected.
        }
        await storeRef.setOnReplaceAllStaging(nil)
        XCTAssertEqual(storeRef.readFundEntries(id: id), entries)
    }

    /// Verifies cancelling a direct merge or replace-all task before or during off-actor
    /// staging throws `CancellationError` and leaves live portfolio data untouched.
    func testCancelledDirectImportsDoNotModifyLivePortfolio() async throws {
        let liveId = try await makeFund(tag: "cancel-live")
        try await store.appendEntry(fundId: liveId, entry: FundEntry(date: "2025-01-01", value: 123))

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-cancel-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let replacementId = "cancel-replacement-\(UUID().uuidString.prefix(8).lowercased())"
        let backupFunds = [
            BackupFund(
                id: liveId,
                platform: "cancel",
                ticker: "live",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: [FundEntry(date: "2025-01-01", value: 999)]
            ),
            BackupFund(
                id: replacementId,
                platform: "cancel",
                ticker: "replacement",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: [FundEntry(date: "2025-01-01", value: 555)]
            )
        ]
        let backupURL = tempDir.appending(path: "cancel-backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(BackupDocument(funds: backupFunds, backupDate: "2025-01-01T00:00:00Z"))
            .write(to: backupURL)

        let storeRef = store
        addTeardownBlock { [storeRef] in
            await storeRef.setOnImportStaging(nil)
            try? await storeRef.deleteFund(id: replacementId)
        }

        // 1. Cancel `replaceAllFundsFromBackupJSON` while paused in off-actor staging.
        let enteredReplace = DispatchSemaphore(value: 0)
        let releaseReplace = DispatchSemaphore(value: 0)
        await storeRef.setOnImportStaging {
            enteredReplace.signal()
            _ = releaseReplace.wait(timeout: .now() + 5)
        }
        defer { releaseReplace.signal() }

        let replaceTask = Task { try await storeRef.replaceAllFundsFromBackupJSON(backupURL) }
        let waitReplace = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: enteredReplace.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(waitReplace, .success)

        replaceTask.cancel()
        releaseReplace.signal()

        do {
            _ = try await replaceTask.value
            XCTFail("Expected CancellationError for cancelled replaceAllFundsFromBackupJSON")
        } catch is CancellationError {
            // Expected
        }

        let liveAfterReplaceCancel = await storeRef.readFundById(liveId)
        let replacementAfterReplaceCancel = await storeRef.readFundById(replacementId)
        XCTAssertEqual(liveAfterReplaceCancel?.entries.first?.value, 123, "Cancelled replace-all must not overwrite live fund")
        XCTAssertNil(replacementAfterReplaceCancel, "Cancelled replace-all must not add new funds")

        // 2. Cancel `importFromBackupJSON` while paused in off-actor staging.
        let enteredMerge = DispatchSemaphore(value: 0)
        let releaseMerge = DispatchSemaphore(value: 0)
        await storeRef.setOnImportStaging {
            enteredMerge.signal()
            _ = releaseMerge.wait(timeout: .now() + 5)
        }
        defer { releaseMerge.signal() }

        let mergeTask = Task { try await storeRef.importFromBackupJSON(backupURL) }
        let waitMerge = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: enteredMerge.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(waitMerge, .success)

        mergeTask.cancel()
        releaseMerge.signal()

        do {
            _ = try await mergeTask.value
            XCTFail("Expected CancellationError for cancelled importFromBackupJSON")
        } catch is CancellationError {
            // Expected
        }
        await storeRef.setOnImportStaging(nil)

        let liveAfterMergeCancel = await storeRef.readFundById(liveId)
        let replacementAfterMergeCancel = await storeRef.readFundById(replacementId)
        XCTAssertEqual(liveAfterMergeCancel?.entries.first?.value, 123, "Cancelled merge must not overwrite live fund")
        XCTAssertNil(replacementAfterMergeCancel, "Cancelled merge must not add new funds")

        // 3. Pre-cancelled task must fail before staging and leave live data untouched.
        let preCancelled = Task {
            try await Task.sleep(nanoseconds: 1_000_000)
            return try await storeRef.replaceAllFundsFromBackupJSON(backupURL)
        }
        preCancelled.cancel()
        do {
            _ = try await preCancelled.value
            XCTFail("Expected CancellationError for pre-cancelled replaceAllFundsFromBackupJSON")
        } catch is CancellationError {
            // Expected
        }
        let liveAfterPreCancel = await storeRef.readFundById(liveId)
        XCTAssertEqual(liveAfterPreCancel?.entries.first?.value, 123)
    }

    /// Verifies a direct merge staged before `backupAndClearFunds()` — even when it only
    /// contains a previously absent fund ID — fails commit admission after the clear so the
    /// latest clear remains authoritative and the portfolio is never repopulated.
    func testDirectMergeWithPreviouslyAbsentIDRefusesCommitAfterBackupAndClearFunds() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-conflict-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeRef = store
        let absentBackupId = "clear-absent-backup-\(UUID().uuidString.prefix(8).lowercased())"
        let absentDirId = "clear-absent-dir-\(UUID().uuidString.prefix(8).lowercased())"
        addTeardownBlock { [storeRef] in
            await storeRef.setOnImportStaging(nil)
            try? await storeRef.deleteFund(id: absentBackupId)
            try? await storeRef.deleteFund(id: absentDirId)
        }

        // 1. Direct backup merge with a previously absent ID vs `backupAndClearFunds()`.
        let existingId1 = try await makeFund(tag: "clear-existing-1")
        try await storeRef.appendEntry(fundId: existingId1, entry: Self.makeEntry(1))

        let backupFund = BackupFund(
            id: absentBackupId,
            platform: "clearabsent",
            ticker: "backup",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.14),
            entries: [FundEntry(date: "2025-01-01", value: 600)]
        )
        let backupURL = tempDir.appending(path: "absent-id-backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty.encode(BackupDocument(funds: [backupFund], backupDate: "2025-01-01T00:00:00Z"))
            .write(to: backupURL)

        let backupEntered = DispatchSemaphore(value: 0)
        let releaseBackup = DispatchSemaphore(value: 0)
        let backupWaitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            backupEntered.signal()
            let result = releaseBackup.wait(timeout: .now() + 5)
            backupWaitResult.withLock { $0 = result }
        }
        defer { releaseBackup.signal() }

        let backupMergeTask = Task { try await storeRef.importFromBackupJSON(backupURL) }
        let backupWait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: backupEntered.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(backupWait, .success)

        let clearResult1 = try await storeRef.backupAndClearFunds()
        XCTAssertEqual(clearResult1.count, 1)
        XCTAssertNotNil(clearResult1.backupURL)
        XCTAssertNil(
            backupWaitResult.withLock { $0 },
            "backupAndClearFunds must complete while direct backup merge is still paused off-actor"
        )
        releaseBackup.signal()

        do {
            _ = try await backupMergeTask.value
            XCTFail("Expected conflict error when backupAndClearFunds ran during direct backup merge staging")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        XCTAssertEqual(backupWaitResult.withLock { $0 }, .success)
        let remainingAfterBackup = try await storeRef.existingFundIDs()
        XCTAssertTrue(remainingAfterBackup.isEmpty, "Cleared portfolio must remain empty after refused backup merge")
        let absentBackupRead = await storeRef.readFundById(absentBackupId)
        XCTAssertNil(absentBackupRead, "Previously absent backup ID must not repopulate cleared portfolio")

        // 2. Direct directory merge with a previously absent ID vs `backupAndClearFunds()`.
        let existingId2 = try await makeFund(tag: "clear-existing-2")
        try await storeRef.appendEntry(fundId: existingId2, entry: Self.makeEntry(2))

        let sourceDir = tempDir.appending(path: "absent-id-dir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let dirCfg = FundConfig(
            fund_id: absentDirId,
            platform: "clearabsent",
            ticker: "dir",
            fund_type: .stock,
            status: .active,
            target_apy: 0.16
        )
        try JSONEncoder.pretty.encode(dirCfg)
            .write(to: sourceDir.appending(path: "\(absentDirId).json", directoryHint: .notDirectory))
        try Data(buildTSV([FundEntry(date: "2025-02-01", value: 700)]).utf8)
            .write(to: sourceDir.appending(path: "\(absentDirId).tsv", directoryHint: .notDirectory))

        await storeRef.resetPairCommitStats()
        let dirEntered = DispatchSemaphore(value: 0)
        let releaseDir = DispatchSemaphore(value: 0)
        let dirWaitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnImportStaging {
            dirEntered.signal()
            let result = releaseDir.wait(timeout: .now() + 5)
            dirWaitResult.withLock { $0 = result }
        }
        defer { releaseDir.signal() }

        let dirMergeTask = Task { try await storeRef.importFromDirectory(sourceDir) }
        let dirWait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: dirEntered.wait(timeout: .now() + 5)) }
        }
        XCTAssertEqual(dirWait, .success)

        let clearResult2 = try await storeRef.backupAndClearFunds()
        XCTAssertEqual(clearResult2.count, 1)
        XCTAssertNotNil(clearResult2.backupURL)
        XCTAssertNil(
            dirWaitResult.withLock { $0 },
            "backupAndClearFunds must complete while direct directory merge is still paused off-actor"
        )
        releaseDir.signal()

        do {
            _ = try await dirMergeTask.value
            XCTFail("Expected conflict error when backupAndClearFunds ran during direct directory merge staging")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        XCTAssertEqual(dirWaitResult.withLock { $0 }, .success)
        await storeRef.setOnImportStaging(nil)

        let remainingAfterDir = try await storeRef.existingFundIDs()
        XCTAssertTrue(remainingAfterDir.isEmpty, "Cleared portfolio must remain empty after refused directory merge")
        let absentDirRead = await storeRef.readFundById(absentDirId)
        XCTAssertNil(absentDirRead, "Previously absent directory ID must not repopulate cleared portfolio")
        let stats = await storeRef.pairCommitStats
        XCTAssertEqual(stats.livePairCommits, 0)
        XCTAssertEqual(stats.liveFileWrites, 0)
    }

    /// Verifies `replaceAllFundsWithResult(from:)` stages replacement files off the `FundStore`
    /// actor so concurrent actor reads and metadata checks complete while Replace All staging
    /// is paused at a test hook, and cleans up all temporary staging and rollback directories.
    func testReplaceAllStagesOffActorWithoutBlockingActorReadsOrMetadataChecks() async throws {
        let liveFundId = try await makeFund(tag: "replace-offactor-live")
        try await store.appendEntry(fundId: liveFundId, entry: Self.makeEntry(1))

        let sourceDir = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-replace-offactor-src-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let replacementIDs = ["replaceoff-a", "replaceoff-b"]
        let validTSV = Data(buildTSV([FundEntry(date: "2025-03-01", value: 450)]).utf8)
        for (idx, id) in replacementIDs.enumerated() {
            let cfg = FundConfig(
                fund_id: id,
                platform: "replaceoff",
                ticker: idx == 0 ? "a" : "b",
                fund_type: .stock,
                status: .active
            )
            try JSONEncoder.pretty.encode(cfg)
                .write(to: sourceDir.appending(path: "\(id).json", directoryHint: .notDirectory))
            try validTSV
                .write(to: sourceDir.appending(path: "\(id).tsv", directoryHint: .notDirectory))
        }

        let storeRef = store
        addTeardownBlock { [storeRef] in
            await storeRef.setOnReplaceAllStaging(nil)
            for id in replacementIDs {
                try? await storeRef.deleteFund(id: id)
            }
        }

        let prepared = try await storeRef.prepareDirectoryImport(from: sourceDir)
        XCTAssertEqual(prepared.fundCount, 2)

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let waitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        await storeRef.setOnReplaceAllStaging {
            entered.signal()
            let result = await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(returning: release.wait(timeout: .now() + 5))
                }
            }
            waitResult.withLock { $0 = result }
        }
        defer { release.signal() }

        let replaceTask = Task {
            try await storeRef.replaceAllFundsWithResult(from: prepared)
        }

        let enterWait = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: entered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(enterWait, .success, "replaceAllFundsWithResult should enter off-actor staging")

        // Concurrent actor read and metadata checks must complete while Replace All is paused.
        let liveRead = await storeRef.readFundById(liveFundId)
        XCTAssertEqual(liveRead?.entries.count, 1, "readFundById must not block on Replace All staging")
        let stats = await storeRef.dataStats()
        XCTAssertGreaterThanOrEqual(stats.fundCount, 1, "dataStats must not block on Replace All staging")
        let existingIDs = try await storeRef.existingFundIDs()
        XCTAssertTrue(existingIDs.contains(liveFundId), "existingFundIDs must not block on Replace All staging")
        XCTAssertNil(
            waitResult.withLock { $0 },
            "Concurrent reads and metadata checks must finish before Replace All staging barrier is released"
        )

        release.signal()
        let result = try await replaceTask.value
        await storeRef.setOnReplaceAllStaging(nil)
        XCTAssertEqual(
            waitResult.withLock { $0 },
            .success,
            "Replace All staging barrier must exit via release, not timeout"
        )
        XCTAssertEqual(result.importedCount, 2)
        XCTAssertEqual(result.committedFundIDs, replacementIDs)
        XCTAssertEqual(result.committedFunds?.map(\.id), replacementIDs)

        let removedLive = await storeRef.readFundById(liveFundId)
        XCTAssertNil(removedLive, "Replaced live fund should no longer exist")
        for id in replacementIDs {
            let loaded = await storeRef.readFundById(id)
            XCTAssertEqual(loaded?.entries.first?.value, 450)
        }

        let parentContents = try FileManager.default.contentsOfDirectory(
            atPath: storeRef.fundsDirectory.deletingLastPathComponent().path(percentEncoded: false)
        )
        XCTAssertTrue(
            parentContents.filter { $0.hasPrefix(".fund-import-") || $0.hasPrefix(".fund-rollback-") }.isEmpty,
            "All temporary staging and rollback directories must be cleaned up after commit"
        )
    }

    /// Verifies that if `retryICloudIfNeeded()` switches storage roots while Replace All
    /// off-actor staging is paused, Phase 3 detects the root mismatch, removes orphaned
    /// staging directories without moving them into the wrong root, and refuses stale work.
    func testReplaceAllRefusesWhenStorageRootSwitchesDuringStaging() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-replace-root-switch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let localDocuments = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let localFundsDir = localDocuments.appending(path: "funds", directoryHint: .isDirectory)
        let iCloudRoot = root.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        let iCloudFundsDir = iCloudRoot.appending(path: "Documents/funds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localFundsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iCloudFundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let cloudURLBox = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let switchingStore = FundStore(
            fileManager: BackupScanICloudFileManager(localDocuments: localDocuments),
            skipICloud: false,
            ubiquityURLProvider: { cloudURLBox.withLock { $0 } }
        )
        await switchingStore.resolveStorageLocation()
        XCTAssertFalse(switchingStore.isICloud)

        let backupURL = root.appending(path: "switch-backup.json", directoryHint: .notDirectory)
        let backupFunds = [
            BackupFund(
                id: "switch-btc",
                platform: "switch",
                ticker: "btc",
                config: FundConfig(fund_type: .crypto, status: .active),
                entries: [FundEntry(date: "2025-04-01", value: 900)]
            ),
            BackupFund(
                id: "switch-eth",
                platform: "switch",
                ticker: "eth",
                config: FundConfig(fund_type: .crypto, status: .active),
                entries: [FundEntry(date: "2025-04-01", value: 600)]
            )
        ]
        try JSONEncoder.pretty.encode(BackupDocument(funds: backupFunds, backupDate: "2025-04-01T00:00:00Z"))
            .write(to: backupURL)
        let prepared = try await switchingStore.prepareBackupImport(from: backupURL)

        let attempts = OSAllocatedUnfairLock(initialState: 0)
        await switchingStore.setOnReplaceAllStaging {
            let attempt = attempts.withLock { count -> Int in
                count += 1
                return count
            }
            guard attempt == 1 else { return }
            cloudURLBox.withLock { $0 = iCloudRoot }
            _ = await switchingStore.retryICloudIfNeeded(maxAttempts: 1, delay: .zero)
        }
        defer {
            Task { await switchingStore.setOnReplaceAllStaging(nil) }
        }

        do {
            _ = try await switchingStore.replaceAllFundsWithResult(from: prepared)
            XCTFail("Expected conflict instead of retry against a changed storage root")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "FundStore")
            XCTAssertEqual(error.code, FundStore.directImportConflictErrorCode)
        }
        await switchingStore.setOnReplaceAllStaging(nil)

        XCTAssertTrue(switchingStore.isICloud)
        XCTAssertEqual(attempts.withLock { $0 }, 1)

        let cloudFunds = try await FundStore(fundsDirectory: iCloudFundsDir).readAllFunds()
        let localFunds = try await FundStore(fundsDirectory: localFundsDir).readAllFunds()
        XCTAssertTrue(cloudFunds.isEmpty)
        XCTAssertTrue(localFunds.isEmpty)

        for parent in [localDocuments, iCloudFundsDir.deletingLastPathComponent()] {
            let entries = try FileManager.default.contentsOfDirectory(atPath: parent.path(percentEncoded: false))
            XCTAssertTrue(
                entries.filter {
                    $0.hasPrefix(".fund-import-")
                        || $0.hasPrefix(".fund-rollback-")
                        || $0.hasPrefix(".synced-funds-import-")
                        || $0.hasPrefix(".synced-funds-rollback-")
                }.isEmpty,
                "No orphaned staging or rollback directories should remain in \(parent.path)"
            )
        }
    }

    // MARK: - Nonisolated Backup and Clear Concurrency & Benchmark

    /// Verifies `FundStore.backupAndClearFunds()` does not hold the `FundStore` actor lock
    /// during either its off-actor directory scan phase or its detached JSON encode/write
    /// phase, allowing concurrent actor calls such as `existingFundIDs()` to complete
    /// immediately while a clear is in flight.
    func testBackupAndClearFundsRunsOffActorWithoutBlockingDuringScanAndWritePhases() async throws {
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

        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-offactor-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let isolatedStore = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let fundCount = 8
        var fundIds: [String] = []
        fundIds.reserveCapacity(fundCount)
        for i in 0..<fundCount {
            let fund = FundData(
                platform: "clearoffactor\(i)",
                ticker: "vti",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: [Self.makeEntry(i)]
            )
            try await isolatedStore.writeFund(fund)
            fundIds.append(fund.id)
        }

        let scanGate = ScanGate()
        let writeEntered = DispatchSemaphore(value: 0)
        let releaseWrite = DispatchSemaphore(value: 0)
        await isolatedStore.setOnBackupExportScan {
            await scanGate.pause()
        }
        await isolatedStore.setOnBackupExportWrite {
            writeEntered.signal()
            _ = releaseWrite.wait(timeout: .now() + 5)
        }
        defer {
            releaseWrite.signal()
            Task {
                await scanGate.release()
                await isolatedStore.setOnBackupExportScan(nil)
                await isolatedStore.setOnBackupExportWrite(nil)
            }
        }

        let clearTask = Task {
            try await isolatedStore.backupAndClearFunds()
        }

        // 1. Paused in off-actor scan phase: actor call must complete without blocking.
        await scanGate.waitUntilEntered()
        let idsDuringScan = try await isolatedStore.existingFundIDs()
        XCTAssertEqual(
            idsDuringScan,
            Set(fundIds),
            "existingFundIDs() must complete while backupAndClearFunds is paused in its off-actor scan phase"
        )
        await scanGate.release()

        // 2. Paused in detached JSON write phase: actor call must complete without blocking.
        let enteredWrite = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: writeEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(enteredWrite, .success, "backupAndClearFunds should enter detached JSON write phase")

        let idsDuringWrite = try await isolatedStore.existingFundIDs()
        XCTAssertEqual(
            idsDuringWrite,
            Set(fundIds),
            "existingFundIDs() must complete while backupAndClearFunds is paused in its detached write phase"
        )
        releaseWrite.signal()

        let result = try await clearTask.value
        await isolatedStore.setOnBackupExportScan(nil)
        await isolatedStore.setOnBackupExportWrite(nil)

        XCTAssertEqual(result.count, fundCount)
        let backupURL = try XCTUnwrap(result.backupURL)
        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        XCTAssertEqual(Set(decoded.funds.map(\.id)), Set(fundIds))
        let remaining = try await isolatedStore.existingFundIDs()
        XCTAssertTrue(remaining.isEmpty, "Portfolio must be empty after backupAndClearFunds completes")
    }

    /// Mutates a fund while `backupAndClearFunds()` is paused in its detached JSON write
    /// phase, proving commit-time fence validation detects the mutation, deletes the stale
    /// backup JSON file, retries cleanly, and backs up the post-mutation state before clearing.
    func testBackupAndClearFundsRetriesOnConcurrentMutationDeletesStaleBackupAndClearsPostMutationState() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-retry-mut-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let isolatedStore = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let fund = FundData(
            platform: "clearmut",
            ticker: "btc",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.15),
            entries: [Self.makeEntry(1)]
        )
        try await isolatedStore.writeFund(fund)
        let fundId = fund.id

        let writeAttempts = OSAllocatedUnfairLock(initialState: 0)
        let writeEntered = DispatchSemaphore(value: 0)
        let releaseWrite = DispatchSemaphore(value: 0)
        await isolatedStore.setOnBackupExportWrite {
            let attempt = writeAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            guard attempt == 1 else { return }
            writeEntered.signal()
            _ = releaseWrite.wait(timeout: .now() + 5)
        }
        defer {
            releaseWrite.signal()
            Task { await isolatedStore.setOnBackupExportWrite(nil) }
        }

        let clearTask = Task {
            try await isolatedStore.backupAndClearFunds()
        }

        let enteredWrite = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: writeEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(enteredWrite, .success, "backupAndClearFunds should enter detached write phase on attempt 1")

        let updatedConfig = FundConfig(fund_type: .stock, status: .active, target_apy: 0.45)
        _ = try await isolatedStore.updateConfig(fundId: fundId, config: updatedConfig)
        try await isolatedStore.appendEntry(fundId: fundId, entry: Self.makeEntry(2))
        releaseWrite.signal()

        let result = try await clearTask.value
        await isolatedStore.setOnBackupExportWrite(nil)

        XCTAssertEqual(
            writeAttempts.withLock { $0 },
            2,
            "backupAndClearFunds must retry when a concurrent mutation invalidates the fence during write"
        )
        XCTAssertEqual(result.count, 1)
        let backupURL = try XCTUnwrap(result.backupURL)

        let backupFiles = try FileManager.default
            .contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(
            backupFiles.map(\.lastPathComponent),
            [backupURL.lastPathComponent],
            "Stale backup JSON from invalidated attempt must be deleted so no orphan backups accumulate"
        )

        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        let exported = try XCTUnwrap(decoded.funds.first { $0.id == fundId })
        XCTAssertEqual(exported.config.target_apy, 0.45, "Committed backup must capture post-mutation config")
        XCTAssertEqual(exported.entries.count, 2, "Committed backup must capture post-mutation entries")
        let remaining = try await isolatedStore.existingFundIDs()
        XCTAssertTrue(remaining.isEmpty, "Portfolio must be empty after retried backupAndClearFunds")
    }

    /// Switches `fundsDirectory` from local fallback to iCloud while `backupAndClearFunds()`
    /// is paused in its off-actor scan, proving the fence retries cleanly against the new
    /// iCloud root, leaves no orphan backup JSONs, and backs up and clears the iCloud portfolio.
    func testBackupAndClearFundsRetriesOnICloudRootSwitchWithoutOrphanBackups() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-icloud-switch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let localDocuments = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let localFundsDir = localDocuments.appending(path: "funds", directoryHint: .isDirectory)
        let iCloudRoot = root.appending(path: "iCloudContainer", directoryHint: .isDirectory)
        let iCloudFundsDir = iCloudRoot.appending(path: "Documents/funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localFundsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iCloudFundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let localSeedStore = FundStore(fundsDirectory: localFundsDir, backupsDirectory: backupsDir)
        try await localSeedStore.writeFund(FundData(
            platform: "localonly",
            ticker: "btc",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [Self.makeEntry(1)]
        ))

        let cloudSeedStore = FundStore(fundsDirectory: iCloudFundsDir, backupsDirectory: backupsDir)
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
            ubiquityURLProvider: { cloudURLBox.withLock { $0 } },
            backupsDirectory: backupsDir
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

        let result = try await switchingStore.backupAndClearFunds()
        await switchingStore.setOnBackupExportScan(nil)

        XCTAssertTrue(switchingStore.isICloud)
        XCTAssertGreaterThanOrEqual(scanAttempts.withLock { $0 }, 2)
        XCTAssertEqual(result.count, 2)
        let backupURL = try XCTUnwrap(result.backupURL)

        let backupFiles = try FileManager.default
            .contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(backupFiles.map(\.lastPathComponent), [backupURL.lastPathComponent])

        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        XCTAssertEqual(Set(decoded.funds.map(\.id)), Set(["cloudone-btc", "cloudtwo-eth"]))
        let remaining = try await switchingStore.existingFundIDs()
        XCTAssertTrue(remaining.isEmpty, "iCloud funds must be cleared after root-switch retry")
    }

    /// Triggers a concurrent mutation on every off-actor scan attempt so all optimistic
    /// retries are exhausted, proving `backupAndClearFunds()` falls back to its actor-serialized
    /// synchronous pass and still backs up the final state before clearing.
    func testBackupAndClearFundsFallsBackSynchronouslyAfterSustainedContention() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-fallback-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let isolatedStore = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let fund = FundData(
            platform: "clearfallback",
            ticker: "eth",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [Self.makeEntry(0)]
        )
        try await isolatedStore.writeFund(fund)
        let fundId = fund.id

        let scanAttempts = OSAllocatedUnfairLock(initialState: 0)
        await isolatedStore.setOnBackupExportScan {
            let attempt = scanAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            try? await isolatedStore.appendEntry(fundId: fundId, entry: Self.makeEntry(attempt))
        }
        defer {
            Task { await isolatedStore.setOnBackupExportScan(nil) }
        }

        let result = try await isolatedStore.backupAndClearFunds()
        await isolatedStore.setOnBackupExportScan(nil)

        let totalScanAttempts = scanAttempts.withLock { $0 }
        XCTAssertEqual(totalScanAttempts, 4, "Should exhaust all 4 off-actor attempts before synchronous fallback")
        XCTAssertEqual(result.count, 1)
        let backupURL = try XCTUnwrap(result.backupURL)

        let backupFiles = try FileManager.default
            .contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(backupFiles.map(\.lastPathComponent), [backupURL.lastPathComponent])

        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        let exported = try XCTUnwrap(decoded.funds.first { $0.id == fundId })
        XCTAssertEqual(exported.entries.count, 1 + totalScanAttempts, "Fallback backup must include all concurrent writes")
        let remaining = try await isolatedStore.existingFundIDs()
        XCTAssertTrue(remaining.isEmpty, "Portfolio must be empty after synchronous fallback completes")
    }

    /// Reproduces the two-actor race where a second `FundStore` instance targeting the same
    /// directory persists a new entry while the first actor's `backupAndClearFunds()` is in
    /// its off-actor write phase. Because actor-local generation is unchanged on the first
    /// actor, shared compare-and-delete coordination must detect the on-disk fingerprint
    /// drift, delete the stale 1-entry backup, retry, and commit a 2-entry backup before
    /// deleting the fund.
    func testBackupAndClearFundsRetriesWhenSecondActorMutatesDuringWritePhase() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-two-actor-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store1 = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let store2 = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)

        let fund = FundData(
            platform: "twoactor",
            ticker: "btc",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.15),
            entries: [Self.makeEntry(1)]
        )
        try await store1.writeFund(fund)
        let fundId = fund.id

        let writeAttempts = OSAllocatedUnfairLock(initialState: 0)
        let writeEntered = DispatchSemaphore(value: 0)
        let releaseWrite = DispatchSemaphore(value: 0)
        await store1.setOnBackupExportWrite {
            let attempt = writeAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            guard attempt == 1 else { return }
            writeEntered.signal()
            _ = releaseWrite.wait(timeout: .now() + 5)
        }
        defer {
            releaseWrite.signal()
            Task { await store1.setOnBackupExportWrite(nil) }
        }

        let clearTask = Task {
            try await store1.backupAndClearFunds()
        }

        let enteredWrite = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: writeEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(enteredWrite, .success, "store1 should enter detached write phase on attempt 1")

        // Second actor writes a 2nd entry without bumping store1's actor-local generation.
        try await store2.appendEntry(fundId: fundId, entry: Self.makeEntry(2))
        let persistedBySecondActor = await store2.readFundById(fundId)
        XCTAssertEqual(persistedBySecondActor?.entries.count, 2)
        releaseWrite.signal()

        let result = try await clearTask.value
        await store1.setOnBackupExportWrite(nil)

        XCTAssertEqual(
            writeAttempts.withLock { $0 },
            2,
            "Compare-and-delete must reject attempt 1 when a second actor mutated the fund on disk"
        )
        XCTAssertEqual(result.count, 1)
        let backupURL = try XCTUnwrap(result.backupURL)

        let backupFiles = try FileManager.default
            .contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(
            backupFiles.map(\.lastPathComponent),
            [backupURL.lastPathComponent],
            "Stale 1-entry backup from rejected attempt must be deleted"
        )

        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        let exported = try XCTUnwrap(decoded.funds.first { $0.id == fundId })
        XCTAssertEqual(
            exported.entries.count,
            2,
            "Committed backup must preserve the 2nd entry persisted by the second actor"
        )
        let remaining = try await store1.existingFundIDs()
        XCTAssertTrue(remaining.isEmpty, "Portfolio must be empty after retried backupAndClearFunds")
    }

    /// Triggers a second-actor write during every off-actor write attempt so all optimistic
    /// compare-and-delete retries are exhausted, proving the shared-lock synchronous fallback
    /// serializes against the second actor and preserves every persisted entry in the backup.
    func testBackupAndClearFundsFallsBackWithSharedCoordinationUnderSustainedSecondActorContention() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-two-actor-fallback-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store1 = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let store2 = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)

        let fund = FundData(
            platform: "twoactorfb",
            ticker: "eth",
            config: FundConfig(fund_type: .stock, status: .active),
            entries: [Self.makeEntry(0)]
        )
        try await store1.writeFund(fund)
        let fundId = fund.id

        let writeAttempts = OSAllocatedUnfairLock(initialState: 0)
        await store1.setOnBackupExportWrite {
            let attempt = writeAttempts.withLock { count -> Int in
                count += 1
                return count
            }
            let done = DispatchSemaphore(value: 0)
            Task {
                try? await store2.appendEntry(fundId: fundId, entry: Self.makeEntry(attempt))
                done.signal()
            }
            _ = done.wait(timeout: .now() + 5)
        }
        defer {
            Task { await store1.setOnBackupExportWrite(nil) }
        }

        let result = try await store1.backupAndClearFunds()
        await store1.setOnBackupExportWrite(nil)

        let totalWriteAttempts = writeAttempts.withLock { $0 }
        XCTAssertEqual(totalWriteAttempts, 4, "Should exhaust all 4 off-actor attempts before shared-lock fallback")
        XCTAssertEqual(result.count, 1)
        let backupURL = try XCTUnwrap(result.backupURL)

        let backupFiles = try FileManager.default
            .contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(backupFiles.map(\.lastPathComponent), [backupURL.lastPathComponent])

        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        let exported = try XCTUnwrap(decoded.funds.first { $0.id == fundId })
        XCTAssertEqual(
            exported.entries.count,
            1 + totalWriteAttempts,
            "Shared-lock fallback backup must capture every entry persisted by the second actor"
        )
        let remaining = try await store1.existingFundIDs()
        XCTAssertTrue(remaining.isEmpty, "Portfolio must be empty after shared-lock fallback completes")
    }

    /// Reproduces cancellation while `backupAndClearFunds()` is waiting to acquire the shared
    /// directory flock before commit: pauses the detached write hook, acquires an independent
    /// exclusive flock on `fundsDir`, releases the write hook so clear waits on the lock,
    /// cancels the clear task while waiting, then releases flock. Verifies the canceled task
    /// throws `CancellationError`, retains all live fund records, and preserves the backup file.
    func testBackupAndClearFundsCanceledWhileWaitingForDirectoryLockRetainsLiveRecords() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-cancel-flock-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let isolatedStore = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let fund = FundData(
            platform: "cancelwait",
            ticker: "btc",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.20),
            entries: [Self.makeEntry(1)]
        )
        try await isolatedStore.writeFund(fund)
        let fundId = fund.id

        let writeEntered = DispatchSemaphore(value: 0)
        let releaseWrite = DispatchSemaphore(value: 0)
        await isolatedStore.setOnBackupExportWrite {
            writeEntered.signal()
            _ = releaseWrite.wait(timeout: .now() + 5)
        }
        defer {
            releaseWrite.signal()
            Task { await isolatedStore.setOnBackupExportWrite(nil) }
        }

        let clearTask = Task {
            try await isolatedStore.backupAndClearFunds()
        }

        let enteredWrite = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: writeEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(enteredWrite, .success, "backupAndClearFunds should enter detached write phase")

        let dirPath = fundsDir.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let lockFD = open(dirPath, O_RDONLY)
        XCTAssertGreaterThanOrEqual(lockFD, 0, "Should open fundsDir descriptor for independent flock")
        var flockStatus: Int32 = -1
        repeat {
            flockStatus = flock(lockFD, LOCK_EX)
        } while flockStatus != 0 && errno == EINTR
        XCTAssertEqual(flockStatus, 0, "Should acquire independent exclusive flock on fundsDir")
        var lockReleased = false
        defer {
            if !lockReleased && lockFD >= 0 {
                _ = flock(lockFD, LOCK_UN)
                _ = close(lockFD)
            }
        }

        releaseWrite.signal()

        // Wait until the detached backup write completes and clear blocks on the directory flock.
        let deadline = ContinuousClock.now + .seconds(5)
        var backupFiles: [URL] = []
        while ContinuousClock.now < deadline {
            backupFiles = (try? FileManager.default
                .contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }) ?? []
            if !backupFiles.isEmpty {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(backupFiles.count, 1, "Backup JSON should be written before clear waits on directory flock")
        try await Task.sleep(for: .milliseconds(50))

        // Cancel while blocked waiting for the directory flock, then release the lock.
        clearTask.cancel()
        _ = flock(lockFD, LOCK_UN)
        _ = close(lockFD)
        lockReleased = true

        do {
            let result = try await clearTask.value
            XCTFail("Expected CancellationError for canceled waiting clear task, got count=\(result.count)")
        } catch is CancellationError {
            // Expected.
        }
        await isolatedStore.setOnBackupExportWrite(nil)

        let remaining = try await isolatedStore.existingFundIDs()
        XCTAssertEqual(remaining, [fundId], "Canceled waiting clear task must retain live fund records")
        let retainedFund = await isolatedStore.readFundById(fundId)
        XCTAssertEqual(retainedFund?.entries.count, 1, "Retained fund must keep its original entry")

        let preservedBackups = try FileManager.default
            .contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertEqual(preservedBackups.count, 1, "Backup JSON written before cancellation should be preserved")
    }

    /// Reproduces cancellation while prepared Replace All (`replaceAllFundsWithResult(from:)`) is
    /// waiting to acquire the shared directory flock in `commitStagedReplaceAll`: pauses staging,
    /// acquires an independent exclusive flock on `fundsDir`, releases staging so commit blocks on
    /// the lock, cancels the task during lock wait, then releases flock. Verifies the canceled task
    /// throws `CancellationError`, retains the live BTC fund, does not install ETH, and cleans up
    /// staging directories.
    func testPreparedReplaceAllCanceledWhileWaitingForDirectoryLockRetainsLiveRecords() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-replaceall-cancel-flock-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let isolatedStore = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let btcFund = FundData(
            platform: "cancelwait",
            ticker: "btc",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.20),
            entries: [Self.makeEntry(1)]
        )
        try await isolatedStore.writeFund(btcFund)
        let btcFundId = btcFund.id

        let ethFundId = "cancelwait-eth"
        let ethBackupFund = BackupFund(
            id: ethFundId,
            platform: "cancelwait",
            ticker: "eth",
            config: FundConfig(fund_type: .stock, status: .active, target_apy: 0.20),
            entries: [Self.makeEntry(2)]
        )
        let backupURL = root.appending(path: "eth-backup.json", directoryHint: .notDirectory)
        try JSONEncoder.pretty
            .encode(BackupDocument(funds: [ethBackupFund], backupDate: "2025-01-01T00:00:00Z"))
            .write(to: backupURL)
        let prepared = try await isolatedStore.prepareBackupImport(from: backupURL)

        let stagingEntered = DispatchSemaphore(value: 0)
        let releaseStaging = DispatchSemaphore(value: 0)
        let stagingExited = DispatchSemaphore(value: 0)
        await isolatedStore.setOnReplaceAllStaging {
            stagingEntered.signal()
            _ = await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(returning: releaseStaging.wait(timeout: .now() + 5))
                }
            }
            stagingExited.signal()
        }
        defer {
            releaseStaging.signal()
            Task { await isolatedStore.setOnReplaceAllStaging(nil) }
        }

        let replaceTask = Task {
            try await isolatedStore.replaceAllFundsWithResult(from: prepared)
        }

        let enteredStaging = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: stagingEntered.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(enteredStaging, .success, "Prepared Replace All should enter off-actor staging")

        let dirPath = fundsDir.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let lockFD = open(dirPath, O_RDONLY)
        XCTAssertGreaterThanOrEqual(lockFD, 0, "Should open fundsDir descriptor for independent flock")
        var flockStatus: Int32 = -1
        repeat {
            flockStatus = flock(lockFD, LOCK_EX)
        } while flockStatus != 0 && errno == EINTR
        XCTAssertEqual(flockStatus, 0, "Should acquire independent exclusive flock on fundsDir")
        var lockReleased = false
        defer {
            if !lockReleased && lockFD >= 0 {
                _ = flock(lockFD, LOCK_UN)
                _ = close(lockFD)
            }
        }

        releaseStaging.signal()
        let exitedStaging = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: stagingExited.wait(timeout: .now() + 5))
            }
        }
        XCTAssertEqual(exitedStaging, .success, "Prepared Replace All should exit staging hook toward commit")

        // Allow commitStagedReplaceAll to pass its pre-lock check and block waiting on directory flock.
        try await Task.sleep(for: .milliseconds(50))

        // Cancel while blocked waiting for the directory flock, then release the lock.
        replaceTask.cancel()
        _ = flock(lockFD, LOCK_UN)
        _ = close(lockFD)
        lockReleased = true

        do {
            let result = try await replaceTask.value
            XCTFail("Expected CancellationError for canceled waiting Replace All task, got count=\(result.importedCount)")
        } catch is CancellationError {
            // Expected.
        }
        await isolatedStore.setOnReplaceAllStaging(nil)

        let remaining = try await isolatedStore.existingFundIDs()
        XCTAssertEqual(remaining, [btcFundId], "Canceled waiting Replace All task must retain live BTC fund")
        let retainedBTC = await isolatedStore.readFundById(btcFundId)
        XCTAssertEqual(retainedBTC?.entries.count, 1, "Retained BTC fund must keep its original entry")
        let installedETH = await isolatedStore.readFundById(ethFundId)
        XCTAssertNil(installedETH, "Canceled waiting Replace All task must not install ETH fund")

        let rootEntries = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        XCTAssertTrue(
            rootEntries.filter {
                $0.hasPrefix(".fund-import-") || $0.hasPrefix(".fund-rollback-")
            }.isEmpty,
            "Canceled waiting Replace All task must not leave orphaned staging or rollback directories"
        )
    }

    /// Multi-fund benchmark comparing baseline serial backup scan + encode against
    /// off-actor bounded-parallel `FundStore.backupAndClearFunds()`, recording wall-clock
    /// runtime, parallel scan duration, and concurrent actor-responsiveness latency.
    func testMultiFundBackupAndClearBenchmarkBaselineVsNonisolated() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "escapemint-clear-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fundsDir = root.appending(path: "funds", directoryHint: .isDirectory)
        let backupsDir = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fundsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let isolatedStore = FundStore(fundsDirectory: fundsDir, backupsDirectory: backupsDir)
        let fundCount = 50
        let entriesPerFund = 30
        var fundIds: [String] = []
        fundIds.reserveCapacity(fundCount)

        for f in 0..<fundCount {
            let entries = (0..<entriesPerFund).map { Self.makeEntry($0) }
            let fund = FundData(
                platform: "clearbench\(f)",
                ticker: "vti",
                config: FundConfig(fund_type: .stock, status: .active),
                entries: entries
            )
            try await isolatedStore.writeFund(fund)
            fundIds.append(fund.id)
        }

        let clock = ContinuousClock()

        // 1. Baseline serial scan + JSON encoding + atomic write (previous actor-blocking work).
        let baselineURL = root.appending(path: "baseline-clear-bench.json", directoryHint: .notDirectory)
        var baselineFundCount = 0
        let baselineDuration = try clock.measure {
            let listing = try isolatedStore.readAllFundConfigs()
            let snapshot = FundDirectorySnapshot.scan(listing) { id in
                isolatedStore.readFundEntries(id: id)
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

        // 2. Bounded-parallel scan duration on the same 50-fund portfolio.
        let parallelListing = try isolatedStore.readAllFundConfigs()
        var parallelFundCount = 0
        let parallelScanDuration = await clock.measure {
            let snapshot = await FundStore.scanDirectory(
                parallelListing,
                maxConcurrency: FundStore.maxConcurrentDirectoryReads,
                readEntries: { isolatedStore.readFundEntries(id: $0) }
            )
            parallelFundCount = snapshot.funds.count
        }
        XCTAssertEqual(parallelFundCount, fundCount)

        // 3. Off-actor backupAndClearFunds() with concurrent actor-isolated existingFundIDs().
        var clearResult: (count: Int, backupURL: URL?) = (0, nil)
        var actorCallDuration: Duration = .zero
        let nonisolatedClearDuration = try await clock.measure {
            async let clearOp = isolatedStore.backupAndClearFunds()
            async let responsiveCall: Duration = {
                try await clock.measure {
                    _ = try await isolatedStore.existingFundIDs()
                }
            }()
            clearResult = try await clearOp
            actorCallDuration = try await responsiveCall
        }

        XCTAssertEqual(clearResult.count, fundCount)
        let backupURL = try XCTUnwrap(clearResult.backupURL)
        let decoded = try JSONDecoder().decode(BackupDocument.self, from: Data(contentsOf: backupURL))
        XCTAssertEqual(decoded.funds.count, fundCount)
        XCTAssertEqual(Set(decoded.funds.map(\.id)), Set(fundIds))
        XCTAssertTrue(decoded.funds.allSatisfy { $0.entries.count == entriesPerFund })
        let remaining = try await isolatedStore.existingFundIDs()
        XCTAssertTrue(remaining.isEmpty, "All 50 funds must be cleared after backupAndClearFunds")

        let summary = "50-fund backupAndClearFunds: baselineSerialBackup=\(baselineDuration), "
            + "parallelScan=\(parallelScanDuration) (<= \(FundStore.maxConcurrentDirectoryReads) concurrent), "
            + "nonisolatedBackupAndClear=\(nonisolatedClearDuration), "
            + "concurrentActorCall=\(actorCallDuration)"
        await MainActor.run {
            XCTContext.runActivity(named: summary) { _ in }
        }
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

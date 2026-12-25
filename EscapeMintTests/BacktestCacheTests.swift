import XCTest
@testable import EscapeMint

/// Tests for BacktestCache — verifies the persistent backtest state (config, preset,
/// sort order, date range) survives navigation. BacktestCache is a `@MainActor`
/// singleton, so each test runs on the main actor.
final class BacktestCacheTests: XCTestCase {

    @MainActor
    func testUpdateBacktestPresetUpdatesObservableState() {
        let cache = BacktestCache.shared
        cache.updateBacktestPreset(.tqqq)
        XCTAssertEqual(cache.backtestPreset, .tqqq)

        cache.updateBacktestPreset(.btc)
        XCTAssertEqual(cache.backtestPreset, .btc)
    }

    @MainActor
    func testUpdateBacktestSortOrderUpdatesObservableState() {
        let cache = BacktestCache.shared
        cache.updateBacktestSortOrder(.asc)
        XCTAssertEqual(cache.backtestSortOrder, .asc)

        cache.updateBacktestSortOrder(.desc)
        XCTAssertEqual(cache.backtestSortOrder, .desc)
    }

    @MainActor
    func testUpdateBacktestConfigPersists() {
        let cache = BacktestCache.shared
        var config = BacktestConfig()
        config.btcPct = 1.0
        config.initialCash = 12345
        cache.updateBacktestConfig(config)
        XCTAssertEqual(cache.backtestConfig.btcPct, 1.0)
        XCTAssertEqual(cache.backtestConfig.initialCash, 12345)
    }

    @MainActor
    func testUpdateBacktestDateRangeNilable() {
        let cache = BacktestCache.shared
        let r = BacktestDateRange(start: "2024-01-01", end: "2024-12-31")
        cache.updateBacktestDateRange(r)
        XCTAssertEqual(cache.backtestDateRange?.start, "2024-01-01")

        cache.updateBacktestDateRange(nil)
        XCTAssertNil(cache.backtestDateRange)
    }

    @MainActor
    func testUpdateBacktestPresetNilPersists() {
        let cache = BacktestCache.makeForTesting()
        XCTAssertEqual(cache.backtestPreset, .blend)

        cache.updateBacktestPreset(nil)
        XCTAssertNil(cache.backtestPreset)

        cache.updateBacktestPreset(.spxl)
        XCTAssertEqual(cache.backtestPreset, .spxl)
    }

    @MainActor
    func testUpdateAvailableRangeClampsExistingDateRangeWhenOverlapNarrows() {
        let cache = BacktestCache.makeForTesting()
        let vti = HistoricalData(
            ticker: "VTI", name: "VTI", type: "stock",
            startDate: "2018-01-01", endDate: "2025-01-01",
            dataPoints: 2,
            prices: [
                .init(date: "2018-01-01", value: 100),
                .init(date: "2025-01-01", value: 200),
            ],
            dividends: nil
        )
        let btc = HistoricalData(
            ticker: "BTC", name: "BTC", type: "crypto",
            startDate: "2021-01-01", endDate: "2024-06-01",
            dataPoints: 2,
            prices: [
                .init(date: "2021-01-01", value: 30000),
                .init(date: "2024-06-01", value: 60000),
            ],
            dividends: nil
        )
        cache.setHistoricalDataForTesting(["VTI": vti, "BTC": btc])

        // Start with wide VTI-only date range
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 1.0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        cache.updateBacktestConfig(config)
        cache.updateBacktestDateRange(BacktestDateRange(start: "2018-01-01", end: "2025-01-01"))
        cache.updateAvailableRange()
        XCTAssertEqual(cache.backtestDateRange, BacktestDateRange(start: "2018-01-01", end: "2025-01-01"))

        // Add BTC which narrows both ends of the overlapping range
        config.vtiPct = 0.5
        config.btcPct = 0.5
        cache.updateBacktestConfig(config)
        cache.updateAvailableRange()

        let expectedOverlap = BacktestDateRange(start: "2021-01-01", end: "2024-06-01")
        XCTAssertEqual(cache.backtestAvailableRange, expectedOverlap)
        XCTAssertEqual(cache.backtestDateRange, expectedOverlap)

        // Inverted existing range resets to available overlap
        cache.updateBacktestDateRange(BacktestDateRange(start: "2024-01-01", end: "2022-01-01"))
        cache.updateAvailableRange()
        XCTAssertEqual(cache.backtestDateRange, expectedOverlap)
    }

    @MainActor
    func testRunBacktestIfNeededRecordsTypedErrorAndClearsOnRecovery() async {
        let cache = BacktestCache.makeForTesting()
        let prices: [HistoricalData.PricePoint] = [
            .init(date: "2024-01-01", value: 100),
            .init(date: "2024-01-08", value: 105),
            .init(date: "2024-01-15", value: 110),
            .init(date: "2024-01-22", value: 115),
        ]
        let btc = HistoricalData(
            ticker: "BTC", name: "Bitcoin", type: "crypto",
            startDate: "2024-01-01", endDate: "2024-01-22",
            dataPoints: prices.count, prices: prices, dividends: nil
        )
        cache.setHistoricalDataForTesting(["BTC": btc])

        var validConfig = BacktestConfig()
        validConfig.spxlPct = 0; validConfig.vtiPct = 0; validConfig.brgnxPct = 0
        validConfig.tqqqPct = 0; validConfig.btcPct = 1.0; validConfig.gldPct = 0; validConfig.slvPct = 0
        validConfig.qqqPct = 0; validConfig.soxxPct = 0; validConfig.soxlPct = 0
        cache.updateBacktestConfig(validConfig)
        cache.runBacktestIfNeeded()
        await cache.waitForBacktestForTesting()

        XCTAssertNotNil(cache.backtestResult)
        XCTAssertNil(cache.backtestError)

        // Dragging all sliders to 0% clears result and records .noAllocation
        var zeroConfig = validConfig
        zeroConfig.btcPct = 0
        cache.updateBacktestConfig(zeroConfig)
        cache.runBacktestIfNeeded()
        await cache.waitForBacktestForTesting()

        XCTAssertNil(cache.backtestResult)
        XCTAssertEqual(cache.backtestError, .noAllocation)

        // Restoring a valid allocation clears error and produces a result
        cache.updateBacktestConfig(validConfig)
        cache.runBacktestIfNeeded()
        await cache.waitForBacktestForTesting()

        XCTAssertNotNil(cache.backtestResult)
        XCTAssertNil(cache.backtestError)
    }
}

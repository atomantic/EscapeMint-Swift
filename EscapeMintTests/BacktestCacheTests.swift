import SwiftUI
#if os(iOS)
import UIKit
#endif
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

    // MARK: - Config Mode Toggle & Asset Filtering Tests

    @MainActor
    func testModeToggleReloadsSelectedPresetAndPreservesReinvest() {
        var btcAccumulate = BacktestPreset.btc.config(accumulate: true)
        btcAccumulate.reinvest = false

        let btcHarvest = BacktestConfigPanel.configAfterModeToggle(
            current: btcAccumulate,
            selectedPreset: .btc,
            accumulate: false
        )
        XCTAssertFalse(btcHarvest.accumulate)
        XCTAssertEqual(btcHarvest.targetAPY, 0.80, accuracy: 0.0001)
        XCTAssertEqual(btcHarvest.inputMax, 200, accuracy: 0.0001)
        XCTAssertEqual(btcHarvest.btcPct, 1.0, accuracy: 0.0001)
        XCTAssertFalse(btcHarvest.reinvest, "Mode toggle must preserve reinvest preference")

        let btcBackToAccumulate = BacktestConfigPanel.configAfterModeToggle(
            current: btcHarvest,
            selectedPreset: .btc,
            accumulate: true
        )
        XCTAssertTrue(btcBackToAccumulate.accumulate)
        XCTAssertEqual(btcBackToAccumulate.targetAPY, 0.30, accuracy: 0.0001)
        XCTAssertEqual(btcBackToAccumulate.inputMax, 100, accuracy: 0.0001)
        XCTAssertFalse(btcBackToAccumulate.reinvest)
    }

    @MainActor
    func testModeToggleInCustomModePreservesCustomSliders() {
        var custom = BacktestConfig()
        custom.btcPct = 0.50
        custom.vtiPct = 0.50
        custom.tqqqPct = 0
        custom.gldPct = 0
        custom.slvPct = 0
        custom.targetAPY = 0.45
        custom.inputMax = 320
        custom.reinvest = false
        custom.accumulate = true

        let toggled = BacktestConfigPanel.configAfterModeToggle(
            current: custom,
            selectedPreset: nil,
            accumulate: false
        )
        XCTAssertFalse(toggled.accumulate)
        XCTAssertEqual(toggled.targetAPY, 0.45, accuracy: 0.0001)
        XCTAssertEqual(toggled.inputMax, 320, accuracy: 0.0001)
        XCTAssertEqual(toggled.btcPct, 0.50, accuracy: 0.0001)
        XCTAssertEqual(toggled.vtiPct, 0.50, accuracy: 0.0001)
        XCTAssertFalse(toggled.reinvest)
    }

    @MainActor
    func testVisibleAllocationAssetsFiltersZeroWeightByDefault() {
        let blend = BacktestPreset.blend.config(accumulate: true)
        let activeOnly = BacktestConfigPanel.visibleAllocationAssets(for: blend, showAll: false)
        XCTAssertEqual(activeOnly.map(\.label), ["VTI", "TQQQ", "BTC", "GLD", "SLV"])

        let btcOnly = BacktestPreset.btc.config(accumulate: true)
        let btcActive = BacktestConfigPanel.visibleAllocationAssets(for: btcOnly, showAll: false)
        XCTAssertEqual(btcActive.map(\.label), ["BTC"])

        let btcWithRevealed = BacktestConfigPanel.visibleAllocationAssets(
            for: btcOnly,
            showAll: false,
            revealedZeroAssets: ["GLD"]
        )
        XCTAssertEqual(btcWithRevealed.map(\.label), ["BTC", "GLD"])

        let allAssets = BacktestConfigPanel.visibleAllocationAssets(for: btcOnly, showAll: true)
        XCTAssertEqual(allAssets.count, BacktestConfigPanel.allAllocationAssets.count)
        XCTAssertEqual(allAssets.first?.label, "BTC", "Active assets appear first when showing all")
    }

    // MARK: - Date Preset Matching & Chart Span Tests

    @MainActor
    func testDatePresetActiveMatchingHighlightsOnlyOneAndClearsOnCustom() {
        let calendar = Calendar.current
        let available = BacktestDateRange(start: "2021-01-27", end: "2026-01-21")

        XCTAssertEqual(
            BacktestView.DatePreset.activePreset(for: nil, available: available, calendar: calendar),
            .all
        )
        XCTAssertEqual(
            BacktestView.DatePreset.activePreset(for: available, available: available, calendar: calendar),
            .all
        )

        for preset in BacktestView.DatePreset.allCases where preset != .all {
            let range = preset.dateRange(available: available, calendar: calendar)
            XCTAssertNotNil(range)
            XCTAssertEqual(
                BacktestView.DatePreset.activePreset(for: range, available: available, calendar: calendar),
                preset,
                "Expected \(preset.rawValue) to match itself"
            )
        }

        // Custom manual date edit clears active preset highlight
        let customRange = BacktestDateRange(start: "2023-05-10", end: "2025-11-01")
        XCTAssertNil(
            BacktestView.DatePreset.activePreset(for: customRange, available: available, calendar: calendar)
        )

        // Shorter history where 4Y clamps to available highlights only .all
        let shortAvailable = BacktestDateRange(start: "2024-06-01", end: "2026-01-21")
        let clamped4Y = BacktestView.DatePreset.fourYears.dateRange(available: shortAvailable, calendar: calendar)
        XCTAssertEqual(clamped4Y, shortAvailable)
        XCTAssertEqual(
            BacktestView.DatePreset.activePreset(for: clamped4Y, available: shortAvailable, calendar: calendar),
            .all
        )
    }

    @MainActor
    func testChartSpanDaysDistinguishesShortYTDFromMultiYearBacktestSeries() {
        let shortEntries = [
            BacktestAPYEntry(date: "2026-01-01", liquidAPY: 0.1, unrealizedAPY: 0.1, realizedAPY: 0.0),
            BacktestAPYEntry(date: "2026-03-15", liquidAPY: 0.2, unrealizedAPY: 0.15, realizedAPY: 0.05),
        ]
        let shortSpan = chartSpanDays(shortEntries)
        XCTAssertNotNil(shortSpan)
        XCTAssertLessThanOrEqual(shortSpan ?? 999, 180)

        let multiYearEntries = [
            BacktestAPYEntry(date: "2021-01-27", liquidAPY: 0.1, unrealizedAPY: 0.1, realizedAPY: 0.0),
            BacktestAPYEntry(date: "2026-01-21", liquidAPY: 0.4, unrealizedAPY: 0.3, realizedAPY: 0.1),
        ]
        let longSpan = chartSpanDays(multiYearEntries)
        XCTAssertNotNil(longSpan)
        XCTAssertGreaterThan(longSpan ?? 0, 180)
    }

    #if os(iOS)
    @MainActor
    private final class AccessibilityFrameStore {
        var frames: [String: CGRect] = [:]
    }

    @MainActor
    func testAccessibility5CompactLayoutKeepsExpansionButtonAndAllDatePresetsReachable() {
        let cache = BacktestCache.shared
        let previousConfig = cache.backtestConfig
        let previousPreset = cache.backtestPreset
        let previousDateRange = cache.backtestDateRange
        let previousIntroCompleted = UserDefaults.standard.object(forKey: AppStorageKeys.introCompleted)

        let btc = HistoricalData(
            ticker: "BTC",
            name: "Bitcoin",
            type: "crypto",
            startDate: "2021-01-01",
            endDate: "2026-01-01",
            dataPoints: 2,
            prices: [
                .init(date: "2021-01-01", value: 30_000),
                .init(date: "2026-01-01", value: 90_000),
            ],
            dividends: nil
        )
        cache.setHistoricalDataForTesting(["BTC": btc])
        cache.updateBacktestPreset(.btc)
        cache.updateBacktestConfig(BacktestPreset.btc.config(accumulate: true))
        cache.updateBacktestDateRange(nil)
        cache.updateAvailableRange()
        UserDefaults.standard.set(true, forKey: AppStorageKeys.introCompleted)

        defer {
            cache.updateBacktestPreset(previousPreset)
            cache.updateBacktestConfig(previousConfig)
            cache.updateBacktestDateRange(previousDateRange)
            if let previousIntroCompleted {
                UserDefaults.standard.set(previousIntroCompleted, forKey: AppStorageKeys.introCompleted)
            } else {
                UserDefaults.standard.removeObject(forKey: AppStorageKeys.introCompleted)
            }
        }

        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else {
            XCTFail("Expected an active UIWindowScene in iOS Simulator")
            return
        }

        let store = AccessibilityFrameStore()
        let viewportWidth: CGFloat = 320
        let rootView = BacktestView()
            .frame(width: viewportWidth, height: 900)
            .coordinateSpace(name: BacktestAccessibilityFramesKey.coordinateSpaceName)
            .environment(\.dynamicTypeSize, .accessibility5)
            .environment(\.horizontalSizeClass, .compact)
            .onPreferenceChange(BacktestAccessibilityFramesKey.self) { updated in
                MainActor.assumeIsolated {
                    store.frames = updated
                }
            }

        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let expectedPresetIDs = BacktestView.DatePreset.allCases.map { "date-preset-\($0.rawValue.lowercased())" }
        let expectedIDs = Set(expectedPresetIDs + ["btn-toggle-config-panel", "compact-summary-badges"])
        for _ in 0..<20 {
            if expectedIDs.isSubset(of: store.frames.keys) {
                break
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.view.layoutIfNeeded()
        }

        guard let toggleFrame = store.frames["btn-toggle-config-panel"] else {
            XCTFail("Expected btn-toggle-config-panel to render in compact .accessibility5 layout")
            return
        }
        XCTAssertGreaterThanOrEqual(toggleFrame.minX, -0.5)
        XCTAssertLessThanOrEqual(toggleFrame.maxX, viewportWidth + 0.5)
        XCTAssertGreaterThanOrEqual(toggleFrame.width, Layout.minAccessibleTargetSize)
        XCTAssertGreaterThanOrEqual(toggleFrame.height, Layout.minAccessibleTargetSize)

        if let badgesFrame = store.frames["compact-summary-badges"] {
            XCTAssertLessThanOrEqual(badgesFrame.maxX, viewportWidth + 0.5)
            XCTAssertGreaterThanOrEqual(
                toggleFrame.minY,
                badgesFrame.maxY - 1,
                "Tune/Done toggle should sit on its own row below summary badges at .accessibility5"
            )
        } else {
            XCTFail("Expected compact-summary-badges container to render at .accessibility5")
        }

        var presetFrames: [CGRect] = []
        for id in expectedPresetIDs {
            guard let frame = store.frames[id] else {
                XCTFail("Expected date preset \(id) to render at .accessibility5")
                continue
            }
            XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(id) should not clip off leading edge")
            XCTAssertLessThanOrEqual(frame.maxX, viewportWidth + 0.5, "\(id) should not overflow narrow 320pt width")
            XCTAssertGreaterThanOrEqual(frame.width, Layout.minAccessibleTargetSize, "\(id) width below min target")
            XCTAssertGreaterThanOrEqual(frame.height, Layout.minAccessibleTargetSize, "\(id) height below min target")
            presetFrames.append(frame)
        }

        XCTAssertEqual(presetFrames.count, BacktestView.DatePreset.allCases.count)
        for idx in 0..<presetFrames.count {
            for other in (idx + 1)..<presetFrames.count {
                XCTAssertFalse(
                    presetFrames[idx].insetBy(dx: 0.5, dy: 0.5)
                        .intersects(presetFrames[other].insetBy(dx: 0.5, dy: 0.5)),
                    "Date preset chips must not overlap at .accessibility5"
                )
            }
        }
        let distinctRows = Set(presetFrames.map { Int($0.minY.rounded()) })
        XCTAssertGreaterThanOrEqual(distinctRows.count, 2, "Six date preset chips should wrap across multiple rows at .accessibility5 on 320pt width")
    }
    #endif
}

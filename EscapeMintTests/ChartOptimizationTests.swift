import XCTest
import SwiftUI
import Accessibility
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
@testable import EscapeMint

/// Unit and regression tests for chart hover isolation, local BacktestConfigPanel drafts,
/// and precomputed chart series/metadata.
final class ChartOptimizationTests: XCTestCase {

    // MARK: - BacktestPreparedData Parity

    func testBacktestPreparedDataMatchesInlineComputations() throws {
        let initialCash: Double = 10_000
        let entries: [BacktestResult.BacktestEntry] = (0..<250).map { i in
            let month = (i / 28) % 12 + 1
            let day = (i % 28) + 1
            let year = 2022 + (i / 336)
            let date = String(format: "%04d-%02d-%02d", year, month, day)
            let invested = Double(i) * 50
            let equity = invested + (i % 10 == 0 ? -200 : Double(i) * 15)
            let cash = max(0, initialCash - invested * 0.5)
            let totalExtracted = i > 100 ? Double(i - 100) * 10 : 0
            let sumInterest = Double(i) * 1.5
            let sumDiv = Double(i) * 0.75
            return BacktestResult.BacktestEntry(
                date: date,
                equity: equity,
                cash: cash,
                fundSize: cash + invested,
                invested: invested,
                totalInvested: invested + totalExtracted * 0.5,
                totalExtracted: totalExtracted,
                expectedTarget: initialCash + Double(i) * 20,
                action: i % 5 == 0 ? .BUY : nil,
                amount: i % 5 == 0 ? 100 : 0,
                cashInterest: 1.5,
                sumCashInterest: sumInterest,
                dividend: 0.75,
                sumDividends: sumDiv
            )
        }

        let prepared = BacktestPreparedData(entries: entries, initialCash: initialCash)

        // 1. sampledEntries matches sampleArray(entries, maxPoints: 120)
        let expectedSampled = sampleArray(entries, maxPoints: 120)
        XCTAssertEqual(prepared.sampledEntries.map(\.id), expectedSampled.map(\.id))
        XCTAssertEqual(prepared.sampledEntries.map(\.date), expectedSampled.map(\.date))

        // 2. reversedEntries matches Array(entries.reversed())
        let expectedReversed = Array(entries.reversed())
        XCTAssertEqual(prepared.reversedEntries.map(\.id), expectedReversed.map(\.id))
        XCTAssertEqual(prepared.reversedEntries.first?.id, entries.last?.id)
        XCTAssertEqual(prepared.reversedEntries.last?.id, entries.first?.id)

        // 3. apyEntries matches an independent compound APY oracle (with zero-day & invalid initialCash guards)
        let firstDate = expectedSampled.first?.date ?? ""
        let compoundAPYOracle: (Double, Int) -> Double = { gain, days in
            guard days > 0, initialCash > 0 else { return 0 }
            let clampedReturn = max(FundMath.minReturnRate, gain / initialCash)
            return pow(1.0 + clampedReturn, FundMath.daysPerYear / Double(days)) - 1.0
        }
        XCTAssertEqual(prepared.apyEntries.count, expectedSampled.count)
        var expectedAllAPYValues: [Double] = []
        expectedAllAPYValues.reserveCapacity(expectedSampled.count * 3)
        for (actual, e) in zip(prepared.apyEntries, expectedSampled) {
            let daysElapsed = daysBetween(firstDate, e.date)
            let unrealized = e.unrealized
            let realized = e.realized
            let liquid = (e.equity + e.cash) - initialCash

            let expectedLiquidAPY = compoundAPYOracle(liquid, daysElapsed)
            let expectedRealizedAPY = compoundAPYOracle(realized, daysElapsed)
            let expectedUnrealizedAPY = compoundAPYOracle(unrealized, daysElapsed)
            expectedAllAPYValues.append(contentsOf: [expectedLiquidAPY, expectedUnrealizedAPY, expectedRealizedAPY])

            XCTAssertEqual(actual.date, e.date)
            XCTAssertEqual(actual.liquidAPY, expectedLiquidAPY, accuracy: 1e-12)
            XCTAssertEqual(actual.realizedAPY, expectedRealizedAPY, accuracy: 1e-12)
            XCTAssertEqual(actual.unrealizedAPY, expectedUnrealizedAPY, accuracy: 1e-12)
        }

        // 4. Negative flags and apyDomain match independent finite-value scans
        let expectedHasNegativeGain = expectedSampled.contains { $0.liquidPnL < 0 || $0.unrealized < 0 || $0.realized < 0 }
        let expectedHasNegativeAPY = expectedAllAPYValues.contains { $0.isFinite && $0 < 0 }
        let expectedAPYDomain = chartYDomain(apyAutoBounds(expectedAllAPYValues), points: expectedAllAPYValues)
        XCTAssertEqual(prepared.hasNegativeGain, expectedHasNegativeGain)
        XCTAssertEqual(prepared.hasNegativeAPY, expectedHasNegativeAPY)
        XCTAssertEqual(prepared.apyDomain, expectedAPYDomain)
    }

    func testBacktestPreparedDataDefersAndReusesParsedDates() throws {
        let initialCash: Double = 10_000
        let entries: [BacktestResult.BacktestEntry] = (0..<250).map { i in
            let month = (i / 28) % 12 + 1
            let day = (i % 28) + 1
            let year = 2022 + (i / 336)
            let date = String(format: "%04d-%02d-%02d", year, month, day)
            return BacktestResult.BacktestEntry(
                date: date,
                equity: Double(i) * 50,
                cash: initialCash,
                fundSize: initialCash + Double(i) * 50,
                invested: Double(i) * 40,
                totalInvested: Double(i) * 40,
                totalExtracted: 0,
                expectedTarget: initialCash,
                action: nil,
                amount: 0,
                cashInterest: 0,
                sumCashInterest: 0,
                dividend: 0,
                sumDividends: 0
            )
        }

        XCTAssertTrue(entries.allSatisfy { $0.parsedDate == nil },
                      "Raw BacktestEntry values should not eagerly parse dates")

        let prepared = BacktestPreparedData(entries: entries, initialCash: initialCash)

        // Unsampled table entries remain unparsed; only sampledEntries have parsedDate populated.
        XCTAssertTrue(prepared.reversedEntries.allSatisfy { $0.parsedDate == nil },
                      "reversedEntries for transaction table should remain unparsed")
        XCTAssertEqual(prepared.sampledEntries.count, sampleArray(entries, maxPoints: 120).count)
        for (sampled, apy) in zip(prepared.sampledEntries, prepared.apyEntries) {
            let expected = parseISODate(sampled.date, fallback: .distantPast)
            XCTAssertEqual(sampled.parsedDate, expected)
            XCTAssertEqual(sampled.dateValue, expected)
            XCTAssertEqual(apy.parsedDate, expected)
            XCTAssertEqual(apy.dateValue, expected)
        }

        // Sentinel proof: BacktestAPYEntry must reuse sampledEntry.parsedDate without re-parsing date.
        let sentinel = Date(timeIntervalSince1970: 1_700_000_000)
        let sentinelEntry = BacktestResult.BacktestEntry(
            date: "not-a-date",
            parsedDate: sentinel,
            equity: 1000,
            cash: 9000,
            fundSize: 10_000,
            invested: 1000,
            totalInvested: 1000,
            totalExtracted: 0,
            expectedTarget: 10_000,
            action: nil,
            amount: 0,
            cashInterest: 0,
            sumCashInterest: 0,
            dividend: 0,
            sumDividends: 0
        )
        let sentinelPrepared = BacktestPreparedData(entries: [sentinelEntry], initialCash: initialCash)
        XCTAssertEqual(sentinelPrepared.sampledEntries.first?.id, sentinelEntry.id)
        XCTAssertEqual(sentinelPrepared.sampledEntries.first?.parsedDate, sentinel)
        XCTAssertEqual(sentinelPrepared.apyEntries.first?.parsedDate, sentinel)
        XCTAssertEqual(sentinelPrepared.apyEntries.first?.dateValue, sentinel)
    }

    func testBacktestPreparedDataEdgeCasesAndLossLiquidation() throws {
        // Full liquidation at a loss: invested drops to 0, totalExtracted < totalInvested
        let entries = [
            BacktestResult.BacktestEntry(
                date: "2024-01-01",
                equity: 1_000,
                cash: 9_000,
                fundSize: 10_000,
                invested: 1_000,
                totalInvested: 1_000,
                totalExtracted: 0,
                expectedTarget: 1_000,
                action: .BUY,
                amount: 1_000,
                cashInterest: 0,
                sumCashInterest: 0,
                dividend: 0,
                sumDividends: 0
            ),
            BacktestResult.BacktestEntry(
                date: "2025-01-01",
                equity: 0,
                cash: 9_700,
                fundSize: 9_700,
                invested: 0,
                totalInvested: 1_000,
                totalExtracted: 700,
                expectedTarget: 0,
                action: .SELL,
                amount: 700,
                cashInterest: 0,
                sumCashInterest: 0,
                dividend: 0,
                sumDividends: 0
            ),
        ]

        let prepared = BacktestPreparedData(entries: entries, initialCash: 10_000)
        XCTAssertEqual(prepared.apyEntries.count, 2)

        // daysElapsed == 0 on first entry returns 0 for all APY series
        let firstAPY = try XCTUnwrap(prepared.apyEntries.first)
        XCTAssertEqual(firstAPY.liquidAPY, 0, accuracy: 1e-12)
        XCTAssertEqual(firstAPY.realizedAPY, 0, accuracy: 1e-12)
        XCTAssertEqual(firstAPY.unrealizedAPY, 0, accuracy: 1e-12)

        // Full liquidation at a loss yields negative realized gain and negative APYs
        let lastEntry = try XCTUnwrap(entries.last)
        XCTAssertEqual(lastEntry.realized, -300, accuracy: 1e-12)
        XCTAssertEqual(lastEntry.unrealized, 0, accuracy: 1e-12)
        XCTAssertEqual(lastEntry.liquidPnL, -300, accuracy: 1e-12)

        let lastAPY = try XCTUnwrap(prepared.apyEntries.last)
        let daysElapsed = daysBetween("2024-01-01", "2025-01-01")
        let expectedLossAPY = computeCompoundAPY(-300.0 / 10_000.0, daysElapsed)
        XCTAssertEqual(lastAPY.realizedAPY, expectedLossAPY, accuracy: 1e-12)
        XCTAssertEqual(lastAPY.liquidAPY, expectedLossAPY, accuracy: 1e-12)
        XCTAssertEqual(lastAPY.unrealizedAPY, 0, accuracy: 1e-12)
        XCTAssertTrue(prepared.hasNegativeGain)
        XCTAssertTrue(prepared.hasNegativeAPY)
        XCTAssertTrue(prepared.apyDomain.lowerBound.isFinite)
        XCTAssertTrue(prepared.apyDomain.upperBound.isFinite)

        // Short-window APY spike is clamped by apyAutoBounds so chart domain stays readable
        let spikeEntries = [
            BacktestResult.BacktestEntry(
                date: "2024-01-01",
                equity: 1_000,
                cash: 9_000,
                fundSize: 10_000,
                invested: 1_000,
                totalInvested: 1_000,
                totalExtracted: 0,
                expectedTarget: 1_000,
                action: .BUY,
                amount: 1_000,
                cashInterest: 0,
                sumCashInterest: 0,
                dividend: 0,
                sumDividends: 0
            ),
            BacktestResult.BacktestEntry(
                date: "2024-01-08",
                equity: 4_000,
                cash: 9_000,
                fundSize: 10_000,
                invested: 1_000,
                totalInvested: 1_000,
                totalExtracted: 0,
                expectedTarget: 1_000,
                action: nil,
                amount: 0,
                cashInterest: 0,
                sumCashInterest: 0,
                dividend: 0,
                sumDividends: 0
            ),
            BacktestResult.BacktestEntry(
                date: "2025-01-01",
                equity: 2_500,
                cash: 9_000,
                fundSize: 10_000,
                invested: 1_000,
                totalInvested: 1_000,
                totalExtracted: 0,
                expectedTarget: 1_000,
                action: nil,
                amount: 0,
                cashInterest: 0,
                sumCashInterest: 0,
                dividend: 0,
                sumDividends: 0
            ),
        ]
        let spikePrepared = BacktestPreparedData(entries: spikeEntries, initialCash: 10_000)
        XCTAssertGreaterThan(spikePrepared.apyEntries[1].liquidAPY, 1.0)
        XCTAssertTrue(spikePrepared.apyDomain.lowerBound.isFinite)
        XCTAssertTrue(spikePrepared.apyDomain.upperBound.isFinite)
        XCTAssertLessThanOrEqual(spikePrepared.apyDomain.upperBound, 1.0)

        // initialCash <= 0 returns 0 for all APY series
        for invalidCash in [0.0, -500.0] {
            let zeroCashPrepared = BacktestPreparedData(entries: entries, initialCash: invalidCash)
            for apy in zeroCashPrepared.apyEntries {
                XCTAssertEqual(apy.liquidAPY, 0, accuracy: 1e-12)
                XCTAssertEqual(apy.realizedAPY, 0, accuracy: 1e-12)
                XCTAssertEqual(apy.unrealizedAPY, 0, accuracy: 1e-12)
            }
        }
    }

    // MARK: - APY Auto Bounds & Fund Chart Metadata

    func testApyAutoBoundsBehavior() throws {
        // Empty returns nil
        XCTAssertNil(apyAutoBounds([]))

        // Within -100%...+100% returns nil
        XCTAssertNil(apyAutoBounds([-0.5, 0.0, 0.25, 0.95]))

        // Outliers beyond +/-100% trigger clamping
        let values = [-0.2, 0.05, 0.1, 0.12, 0.15, 0.18, 0.2, 0.22, 0.25, 5.5]
        let autoBounds = try XCTUnwrap(apyAutoBounds(values))
        XCTAssertEqual(autoBounds.yMin ?? 0, -0.22, accuracy: 1e-9)
        XCTAssertEqual(autoBounds.yMax ?? 0, 1.0, accuracy: 1e-9)
    }

    func testApyAutoBoundsAndChartYDomainIgnoreNonFiniteValues() throws {
        // Only non-finite values produce nil auto-bounds and a safe 0...1 domain
        XCTAssertNil(apyAutoBounds([.infinity, -.infinity, .nan]))
        XCTAssertEqual(chartYDomain(nil, points: [.infinity, -.infinity, .nan]), 0.0...1.0)

        // Finite values within -100%...+100% paired with .infinity must not trigger auto-clamping or corrupt domain
        XCTAssertNil(apyAutoBounds([0.1, 0.2, .infinity]))
        XCTAssertEqual(chartYDomain(nil, points: [0.1, 0.25, .infinity]), 0.1...0.25)

        // Mixed finite outliers + non-finite values match finite-only bounds without NaN
        let finiteOnly = [-0.2, 0.05, 0.1, 0.12, 0.15, 0.18, 0.2, 0.22, 0.25, 5.5]
        let withNonFinite = finiteOnly + [.infinity, .nan]
        XCTAssertEqual(apyAutoBounds(withNonFinite), apyAutoBounds(finiteOnly))

        // DualSeriesChartMetadata with an overflowed point derives a finite domain from finite points
        let points = [
            makeDerivativesPoint(date: "2025-01-01", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: 999, capturedProfit: 999, liquidAPY: .infinity, realizedAPY: .infinity),
            makeDerivativesPoint(date: "2025-02-01", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: 999, capturedProfit: 999, liquidAPY: 0.25, realizedAPY: 0.15),
        ]
        let meta = DualSeriesChartMetadata(
            points: points,
            bounds: nil,
            isPercent: true,
            primary: \.liquidAPY,
            secondary: \.realizedAPY
        )
        XCTAssertFalse(meta.hasNegative)
        XCTAssertNil(meta.effectiveBounds)
        XCTAssertEqual(meta.domain, 0.15...0.25)
    }

    func testDualSeriesChartCardDescriptorOmitsOverflowDatesAndPreservesFiniteHistory() throws {
        // End-to-end derivatives history: Day 1 overflows compound APY (.infinity),
        // followed by two finite dates.
        var config = FundConfig(
            fund_type: .derivatives, status: .active,
            target_apy: 0.25, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 200, input_max_usd: 300,
            max_at_pct: -0.25, min_profit_usd: 50, cash_apy: 0.0
        )
        config.contract_multiplier = 0.01
        config.maintenance_margin_rate = 0.05

        let entries: [FundEntry] = [
            FundEntry(date: "2025-01-01", value: 100, action: .DEPOSIT, amount: 100),
            FundEntry(date: "2025-01-01", value: 1099, action: .FUNDING, amount: 999),
            FundEntry(date: "2025-01-01", value: 999.01, action: .WITHDRAW, amount: 99.99),
            FundEntry(date: "2025-02-01", value: 10999.01, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-03-01", value: 11249.01, action: .FUNDING, amount: 250),
        ]

        let points = computeDerivativesChartData(entries: entries, config: config)
        XCTAssertEqual(points.count, 3)
        XCTAssertTrue(points[0].liquidAPY.isInfinite)
        XCTAssertTrue(points[0].realizedAPY.isInfinite)
        XCTAssertTrue(points[1].liquidAPY.isFinite)
        XCTAssertTrue(points[2].liquidAPY.isFinite)

        let primary = DualSeriesSpec<DerivativesChartPoint>(label: "Liquid", color: .chartOrange, style: .solid, value: \.liquidAPY)
        let secondary = DualSeriesSpec<DerivativesChartPoint>(label: "Realized", color: .brandMint, style: .dashed, value: \.realizedAPY)
        let meta = DualSeriesChartMetadata(
            points: points,
            bounds: nil,
            isPercent: true,
            primary: primary.value,
            secondary: secondary.value
        )
        let lazy = try XCTUnwrap(
            DualSeriesChartCard.makeChartDescriptor(
                title: "APY",
                yAxisTitle: "APY",
                yFormat: .percent,
                seriesSuffix: " APY",
                bounds: nil,
                points: points,
                domain: meta.domain,
                primary: primary,
                secondary: secondary,
                formatValue: { formatPercent($0) }
            )
        )
        let ax = lazy.makeChartDescriptor()
        XCTAssertEqual(ax.series.map(\.name), ["Liquid APY", "Realized APY"])
        // Day 1 overflow date must be omitted (not fabricated as 0%); both finite dates remain.
        XCTAssertEqual(ax.series[0].dataPoints.count, 2)
        XCTAssertEqual(ax.series[1].dataPoints.count, 2)
        XCTAssertEqual(try XCTUnwrap(ax.series[0].dataPoints[0].yValue).__number, points[1].liquidAPY, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ax.series[0].dataPoints[1].yValue).__number, points[2].liquidAPY, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ax.series[1].dataPoints[0].yValue).__number, points[1].realizedAPY, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ax.series[1].dataPoints[1].yValue).__number, points[2].realizedAPY, accuracy: 1e-9)
        let overflowDateLabel = formatTooltipDate("2025-01-01")
        XCTAssertFalse(ax.series[0].dataPoints.contains { $0.label?.contains(overflowDateLabel) == true })
        XCTAssertFalse(ax.series[1].dataPoints.contains { $0.label?.contains(overflowDateLabel) == true })

        // Asymmetric non-finite: only Liquid overflows on day 1; Realized remains intact on both days.
        let asymmetricPoints = [
            makeDerivativesPoint(date: "2025-01-01", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: 999, capturedProfit: 10, liquidAPY: .infinity, realizedAPY: 0.12),
            makeDerivativesPoint(date: "2025-02-01", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: 100, capturedProfit: 20, liquidAPY: 0.25, realizedAPY: 0.18),
        ]
        let asymMeta = DualSeriesChartMetadata(
            points: asymmetricPoints,
            bounds: nil,
            isPercent: true,
            primary: primary.value,
            secondary: secondary.value
        )
        let asymLazy = try XCTUnwrap(
            DualSeriesChartCard.makeChartDescriptor(
                title: "APY",
                yAxisTitle: "APY",
                yFormat: .percent,
                seriesSuffix: " APY",
                bounds: nil,
                points: asymmetricPoints,
                domain: asymMeta.domain,
                primary: primary,
                secondary: secondary,
                formatValue: { formatPercent($0) }
            )
        )
        let asymAX = asymLazy.makeChartDescriptor()
        XCTAssertEqual(asymAX.series.map(\.name), ["Liquid APY", "Realized APY"])
        XCTAssertEqual(asymAX.series[0].dataPoints.count, 1)
        XCTAssertEqual(try XCTUnwrap(asymAX.series[0].dataPoints[0].yValue).__number, 0.25, accuracy: 1e-9)
        XCTAssertEqual(asymAX.series[1].dataPoints.count, 2)
        XCTAssertEqual(try XCTUnwrap(asymAX.series[1].dataPoints[0].yValue).__number, 0.12, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(asymAX.series[1].dataPoints[1].yValue).__number, 0.18, accuracy: 1e-9)

        // All-overflow history: summary uses honest dash and no series fabricates 0%.
        let overflowOnly = [points[0]]
        let overflowMeta = DualSeriesChartMetadata(
            points: overflowOnly,
            bounds: nil,
            isPercent: true,
            primary: primary.value,
            secondary: secondary.value
        )
        let overflowLazy = try XCTUnwrap(
            DualSeriesChartCard.makeChartDescriptor(
                title: "APY",
                yAxisTitle: "APY",
                yFormat: .percent,
                seriesSuffix: " APY",
                bounds: nil,
                points: overflowOnly,
                domain: overflowMeta.domain,
                primary: primary,
                secondary: secondary,
                formatValue: { formatPercent($0) }
            )
        )
        let overflowAX = overflowLazy.makeChartDescriptor()
        XCTAssertTrue(overflowAX.summary?.contains("—") == true)
        XCTAssertTrue(overflowAX.series.isEmpty)
    }

    func testAPYChartMetadataMatchesInlineLogic() {
        let points = [
            APYPoint(id: "2024-01-01", date: "2024-01-01", realizedAPY: 0.0, liquidAPY: 0.10),
            APYPoint(id: "2024-02-01", date: "2024-02-01", realizedAPY: -0.05, liquidAPY: 0.20),
            APYPoint(id: "2024-03-01", date: "2024-03-01", realizedAPY: 0.15, liquidAPY: 3.50),
        ]

        // Auto bounds when user bounds are nil
        let autoMeta = DualSeriesChartMetadata(
            points: points,
            bounds: nil,
            isPercent: true,
            primary: \.realizedAPY,
            secondary: \.liquidAPY
        )
        let allValues = points.flatMap { [$0.realizedAPY, $0.liquidAPY] }
        let expectedAuto = apyAutoBounds(allValues)
        XCTAssertTrue(autoMeta.hasNegative)
        XCTAssertEqual(autoMeta.effectiveBounds, expectedAuto)
        XCTAssertEqual(autoMeta.domain, chartYDomain(expectedAuto, points: allValues))

        // Explicit user bounds override auto bounds
        let customBounds = ChartBounds(yMin: -0.5, yMax: 0.8)
        let customMeta = DualSeriesChartMetadata(
            points: points,
            bounds: customBounds,
            isPercent: true,
            primary: \.realizedAPY,
            secondary: \.liquidAPY
        )
        XCTAssertEqual(customMeta.effectiveBounds, customBounds)
        XCTAssertEqual(customMeta.domain, -0.5...0.8)
    }

    func testPLChartMetadataMatchesInlineLogic() {
        let points = [
            PLPoint(id: "2024-01-01", date: "2024-01-01", realized: 100, liquid: -50),
            PLPoint(id: "2024-02-01", date: "2024-02-01", realized: 200, liquid: 400),
        ]

        let meta = DualSeriesChartMetadata(
            points: points,
            bounds: nil,
            isPercent: false,
            primary: \.realized,
            secondary: \.liquid
        )
        XCTAssertTrue(meta.hasNegative)
        XCTAssertNil(meta.effectiveBounds)
        XCTAssertEqual(meta.domain, -50.0...400.0)

        let customBounds = ChartBounds(yMin: -100, yMax: 500)
        let customMeta = DualSeriesChartMetadata(
            points: points,
            bounds: customBounds,
            isPercent: false,
            primary: \.realized,
            secondary: \.liquid
        )
        XCTAssertEqual(customMeta.effectiveBounds, customBounds)
        XCTAssertEqual(customMeta.domain, -100.0...500.0)
    }

    func testDerivativesDualSeriesMetadataAppliesAPYAutoBoundsAndClamping() throws {
        let points = [
            makeDerivativesPoint(date: "2025-01-01", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: -50, capturedProfit: 10, liquidAPY: -0.15, realizedAPY: 0.05),
            makeDerivativesPoint(date: "2025-01-02", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: 100, capturedProfit: 40, liquidAPY: 0.12, realizedAPY: 0.10),
            makeDerivativesPoint(date: "2025-01-03", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: 250, capturedProfit: 80, liquidAPY: 0.25, realizedAPY: 0.18),
            makeDerivativesPoint(date: "2025-01-04", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: 5000, capturedProfit: 120, liquidAPY: 6.50, realizedAPY: 0.22),
        ]

        // APY (isPercent: true) applies apyAutoBounds when user bounds are nil
        let apyMeta = DualSeriesChartMetadata(
            points: points,
            bounds: nil,
            isPercent: true,
            primary: \.liquidAPY,
            secondary: \.realizedAPY
        )
        let allAPY = points.flatMap { [$0.liquidAPY, $0.realizedAPY] }
        let expectedAuto = try XCTUnwrap(apyAutoBounds(allAPY))
        XCTAssertTrue(apyMeta.hasNegative)
        XCTAssertEqual(apyMeta.effectiveBounds, expectedAuto)
        XCTAssertEqual(apyMeta.domain, chartYDomain(expectedAuto, points: allAPY))
        XCTAssertEqual(apyMeta.domain.clamping(6.50), apyMeta.domain.upperBound, accuracy: 1e-9)
        XCTAssertEqual(apyMeta.domain.clamping(-5.0), apyMeta.domain.lowerBound, accuracy: 1e-9)
        XCTAssertEqual(apyMeta.domain.clamping(0.20), 0.20, accuracy: 1e-9)

        // Explicit user bounds override auto-bounds
        let userBounds = ChartBounds(yMin: -0.25, yMax: 0.75)
        let customApyMeta = DualSeriesChartMetadata(
            points: points,
            bounds: userBounds,
            isPercent: true,
            primary: \.liquidAPY,
            secondary: \.realizedAPY
        )
        XCTAssertEqual(customApyMeta.effectiveBounds, userBounds)
        XCTAssertEqual(customApyMeta.domain, -0.25...0.75)
        XCTAssertEqual(customApyMeta.domain.clamping(6.50), 0.75, accuracy: 1e-9)

        // P&L (isPercent: false) does not apply apyAutoBounds, but clamps to explicit bounds
        let plMeta = DualSeriesChartMetadata(
            points: points,
            bounds: nil,
            isPercent: false,
            primary: \.liquidPL,
            secondary: \.capturedProfit
        )
        XCTAssertTrue(plMeta.hasNegative)
        XCTAssertNil(plMeta.effectiveBounds)
        XCTAssertEqual(plMeta.domain, -50.0...5000.0)

        let clampedPlMeta = DualSeriesChartMetadata(
            points: points,
            bounds: ChartBounds(yMin: -100, yMax: 500),
            isPercent: false,
            primary: \.liquidPL,
            secondary: \.capturedProfit
        )
        XCTAssertEqual(clampedPlMeta.domain, -100.0...500.0)
        XCTAssertEqual(clampedPlMeta.domain.clamping(5000), 500.0, accuracy: 1e-9)
        XCTAssertEqual(clampedPlMeta.domain.clamping(-500), -100.0, accuracy: 1e-9)
    }

    func testChartBoundsButtonUnitLabels() {
        XCTAssertEqual(ChartBoundsButton.boundsUnit(isPercent: true), "%")
        XCTAssertEqual(ChartBoundsButton.minFieldLabel(isPercent: true), "Min (%)")
        XCTAssertEqual(ChartBoundsButton.maxFieldLabel(isPercent: true), "Max (%)")
        XCTAssertEqual(ChartBoundsButton.fieldPlaceholder(isPercent: true), "Auto (%)")

        XCTAssertEqual(ChartBoundsButton.boundsUnit(isPercent: false), "$")
        XCTAssertEqual(ChartBoundsButton.minFieldLabel(isPercent: false), "Min ($)")
        XCTAssertEqual(ChartBoundsButton.maxFieldLabel(isPercent: false), "Max ($)")
        XCTAssertEqual(ChartBoundsButton.fieldPlaceholder(isPercent: false), "Auto ($)")
    }

    // MARK: - Derivatives Chart Metadata

    func testDerivativesPriceChartDataFilteringAndClamping() {
        let points = [
            makeDerivativesPoint(date: "2025-01-01", avgEntry: 0, liqPrice: 0, position: 0, leverage: 0),
            makeDerivativesPoint(date: "2025-01-02", avgEntry: 100, liqPrice: -50, position: 2, leverage: 2.0),
            makeDerivativesPoint(date: "2025-01-03", avgEntry: 200, liqPrice: 120, position: 3, leverage: 3.5),
            makeDerivativesPoint(date: "2025-01-04", avgEntry: 150, liqPrice: 9999, position: 1, leverage: 1.5),
        ]

        let prepared = DerivativesPriceChartData(points: points, bounds: nil)

        // Filters out zero-position point
        XCTAssertEqual(prepared.withPosition.map(\.date), ["2025-01-02", "2025-01-03", "2025-01-04"])
        XCTAssertEqual(prepared.clampedPoints.count, 3)

        // maxReasonableLiq = max(100, 200, 150) * 3 = 600
        XCTAssertEqual(prepared.clampedPoints[0].liqPrice, 0, accuracy: 1e-9, "Negative liq price clamps to 0")
        XCTAssertEqual(prepared.clampedPoints[1].liqPrice, 120, accuracy: 1e-9)
        XCTAssertEqual(prepared.clampedPoints[2].liqPrice, 600, accuracy: 1e-9, "Extreme liq price clamps to 3x max avgEntry")

        // Domain matches clamped points
        XCTAssertEqual(prepared.domain, 0.0...600.0)
    }

    func testDerivativesPriceChartDataReusesParsedDate() throws {
        let sentinel = Date(timeIntervalSince1970: 1_700_000_000)
        let point = DerivativesChartPoint(
            id: "sentinel",
            date: "not-a-date",
            parsedDate: sentinel,
            costBasis: 1000,
            positionValue: 1100,
            avgEntry: 100,
            liqPrice: 50,
            position: 2,
            marginBalance: 2000,
            marginLocked: 500,
            leverage: 2.0,
            capturedProfit: 50,
            liquidPL: 150,
            realizedAPY: 0.1,
            liquidAPY: 0.2,
            sumRealized: 50,
            sumFunding: 0,
            sumInterest: 0,
            sumRebates: 0,
            sumFees: 0
        )

        let prepared = DerivativesPriceChartData(points: [point], bounds: nil)
        let clamped = try XCTUnwrap(prepared.clampedPoints.first)
        XCTAssertEqual(clamped.dateValue, sentinel,
                       "DerivativesPriceChartData must reuse pt.parsedDate instead of re-parsing pt.date")
    }

    func testDerivativesMaxLeverageMatchesInlineLogic() {
        XCTAssertEqual(derivativesMaxLeverage([]), 6.0, accuracy: 1e-9)

        let lowLev = [makeDerivativesPoint(date: "2025-01-01", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2.0)]
        XCTAssertEqual(derivativesMaxLeverage(lowLev), 5.0, accuracy: 1e-9)

        let highLev = [makeDerivativesPoint(date: "2025-01-01", avgEntry: 100, liqPrice: 50, position: 1, leverage: 8.0)]
        XCTAssertEqual(derivativesMaxLeverage(highLev), 9.6, accuracy: 1e-9)
    }

    // MARK: - Dashboard Margin Slice

    func testDashboardMarginSliceMatchesInlineLogic() {
        let noMargin = [
            makePortfolioPoint(date: "2025-01-01", marginAccess: 0, marginBorrowed: 0),
            makePortfolioPoint(date: "2025-01-02", marginAccess: 0, marginBorrowed: 0),
        ]
        XCTAssertTrue(dashboardMarginSlice(noMargin).isEmpty)

        let mixed = [
            makePortfolioPoint(date: "2025-01-01", marginAccess: 0, marginBorrowed: 0),
            makePortfolioPoint(date: "2025-01-02", marginAccess: 5000, marginBorrowed: 0),
            makePortfolioPoint(date: "2025-01-03", marginAccess: 4000, marginBorrowed: 1000),
            makePortfolioPoint(date: "2025-01-04", marginAccess: 0, marginBorrowed: 0),
        ]
        let sliced = dashboardMarginSlice(mixed)
        XCTAssertEqual(sliced.map(\.date), ["2025-01-02", "2025-01-03", "2025-01-04"])
    }

    // MARK: - Dashboard Fund Size Cumulative Tops

    func testDashboardFundSizeChartCumulativeFundTopsResolutionAndFallback() {
        let tickers = ["VOO", "TQQQ", "CASH"]
        let perFund: [String: Double] = ["VOO": 5000, "CASH": 1200] // TQQQ omitted (started later)
        let expected = tickers.indices.map { i in
            tickers.prefix(i + 1).reduce(0.0) { $0 + (perFund[$1] ?? 0) }
        }

        // 1. Default empty cumulativeFundTops falls back to O(F) computation.
        let withoutPrecomputed = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund,
            sortedTickers: ["VOO", "CASH"]
        )
        XCTAssertTrue(withoutPrecomputed.cumulativeFundTops.isEmpty)
        XCTAssertEqual(DashboardFundSizeChart.cumulativeFundTops(for: withoutPrecomputed, tickers: tickers), expected)

        // 2. Mismatched count falls back cleanly without crashing or drifting.
        let mismatched = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund,
            sortedTickers: ["VOO", "CASH"],
            cumulativeFundTops: [5000]
        )
        XCTAssertEqual(DashboardFundSizeChart.cumulativeFundTops(for: mismatched, tickers: tickers), expected)

        // 3. Same count with reordered tickers (e.g. sliced/reordered series) must recompute instead of reusing stale tops.
        let reorderedTickers = ["CASH", "TQQQ", "VOO"]
        let staleReorderedTops = computeCumulativeFundTops(for: withoutPrecomputed, tickers: reorderedTickers)
        XCTAssertNotEqual(staleReorderedTops, expected)
        let reordered = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund,
            sortedTickers: reorderedTickers,
            cumulativeFundTops: staleReorderedTops,
            cumulativeFundTopsTickers: reorderedTickers
        )
        XCTAssertEqual(DashboardFundSizeChart.cumulativeFundTops(for: reordered, tickers: tickers), expected)

        // 4. Same count with different ticker set must also fall back cleanly.
        let differentSet = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund,
            sortedTickers: tickers,
            cumulativeFundTops: [1, 2, 3],
            cumulativeFundTopsTickers: ["VOO", "SPY", "CASH"]
        )
        XCTAssertEqual(DashboardFundSizeChart.cumulativeFundTops(for: differentSet, tickers: tickers), expected)

        // 5. Exact ticker-order match reuses precomputed cumulativeFundTops directly.
        let sentinelTops = [111.0, 222.0, 333.0]
        let exactMatch = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund,
            sortedTickers: tickers,
            cumulativeFundTops: sentinelTops,
            cumulativeFundTopsTickers: tickers
        )
        XCTAssertEqual(DashboardFundSizeChart.cumulativeFundTops(for: exactMatch, tickers: tickers), sentinelTops)

        let precomputed = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund,
            sortedTickers: tickers,
            cumulativeFundTops: expected,
            cumulativeFundTopsTickers: tickers
        )
        XCTAssertEqual(DashboardFundSizeChart.cumulativeFundTops(for: precomputed, tickers: tickers), expected)
    }

    func testCumulativeFundTopsPrecomputationOutperformsQuadraticPrefixReduction() {
        let pointCount = 119
        let fundCount = 50
        let tickers = (0..<fundCount).map { String(format: "F%02d", $0) }

        var rawPoints: [PortfolioTimeSeriesPoint] = []
        rawPoints.reserveCapacity(pointCount)
        for p in 0..<pointCount {
            let month = (p / 28) % 12 + 1
            let day = (p % 28) + 1
            let year = 2024 + (p / 336)
            let date = String(format: "%04d-%02d-%02d", year, month, day)

            var perFund: [String: Double] = [:]
            perFund.reserveCapacity(fundCount)
            for f in 0..<fundCount {
                // Mix of funds starting mid-series, liquidated funds, and active funds.
                if p < f { continue }
                let value = (f % 7 == 0 && p > 80) ? 0.0 : Double((f + 1) * 100 + p * 3)
                perFund[tickers[f]] = value
            }
            rawPoints.append(
                makePortfolioPoint(
                    date: date,
                    marginAccess: 0,
                    marginBorrowed: 0,
                    perFundValues: perFund,
                    sortedTickers: tickers
                )
            )
        }

        // Precompute once in O(P * F) and verify bit-exact parity against baseline O(P * F^2).
        var precomputedPoints = rawPoints
        for idx in precomputedPoints.indices {
            precomputedPoints[idx].cumulativeFundTops = computeCumulativeFundTops(
                for: precomputedPoints[idx],
                tickers: tickers
            )
            precomputedPoints[idx].cumulativeFundTopsTickers = tickers
        }
        for pt in precomputedPoints {
            XCTAssertEqual(pt.cumulativeFundTops.count, fundCount)
            for i in tickers.indices {
                let baseline = tickers.prefix(i + 1).reduce(0.0) { $0 + (pt.perFundValues[$1] ?? 0) }
                XCTAssertEqual(pt.cumulativeFundTops[i], baseline, accuracy: 1e-12)
            }
        }

        func measureSeconds(iterations: Int, _ body: () -> Double) -> (seconds: Double, checksum: Double) {
            var checksum = 0.0
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<iterations {
                checksum += body()
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            return (Double(elapsed) / 1_000_000_000.0 / Double(iterations), checksum)
        }

        let iterations = 5
        let baseline = measureSeconds(iterations: iterations) {
            var total = 0.0
            for pt in rawPoints {
                for i in tickers.indices {
                    total += tickers.prefix(i + 1).reduce(0.0) { $0 + (pt.perFundValues[$1] ?? 0) }
                }
            }
            return total
        }

        let optimized = measureSeconds(iterations: iterations) {
            // Includes one O(P * F) precompute pass plus O(1) indexed reads across all P * F marks.
            var points = rawPoints
            for idx in points.indices {
                points[idx].cumulativeFundTops = computeCumulativeFundTops(for: points[idx], tickers: tickers)
                points[idx].cumulativeFundTopsTickers = tickers
            }
            var total = 0.0
            for pt in points {
                let tops = DashboardFundSizeChart.cumulativeFundTops(for: pt, tickers: tickers)
                for i in tickers.indices {
                    total += tops[i]
                }
            }
            return total
        }

        XCTAssertEqual(optimized.checksum, baseline.checksum, accuracy: 1e-6)
        XCTAssertLessThan(
            optimized.seconds,
            baseline.seconds,
            "Expected O(P*F) precompute + O(1) lookup (\(optimized.seconds)s) to beat O(P*F^2) prefix reduction (\(baseline.seconds)s) for P=\(pointCount), F=\(fundCount)"
        )
    }

    // MARK: - Regression Tests: No Hoisted Hover State or Eager Config Writes

    @MainActor
    func testParentChartViewsDoNotHoistHoverState() {
        let emptyPrepared = BacktestPreparedData(entries: [], initialCash: 10_000)

        assertNoHoverState(in: BacktestView(), viewName: "BacktestView")
        assertNoHoverState(in: BacktestChartsGrid(prepared: emptyPrepared), viewName: "BacktestChartsGrid")

        assertNoHoverState(in: ValueChartView(points: []), viewName: "ValueChartView")
        assertNoHoverState(in: PLChartView(points: [], fundId: "f"), viewName: "PLChartView")
        assertNoHoverState(in: APYChartView(points: [], fundId: "f"), viewName: "APYChartView")
        assertNoHoverState(in: CapturedProfitChartView(points: []), viewName: "CapturedProfitChartView")

        assertNoHoverState(in: DerivativesPLChart(points: []), viewName: "DerivativesPLChart")
        assertNoHoverState(in: DerivativesAPYChart(points: []), viewName: "DerivativesAPYChart")
        assertNoHoverState(in: DerivativesValueChart(points: []), viewName: "DerivativesValueChart")
        assertNoHoverState(in: DerivativesPriceChart(points: []), viewName: "DerivativesPriceChart")
        assertNoHoverState(in: DerivativesMarginChart(points: []), viewName: "DerivativesMarginChart")
        assertNoHoverState(in: DerivativesCapturedProfitChart(points: []), viewName: "DerivativesCapturedProfitChart")

        assertNoHoverState(in: DashboardAPYChart(points: []), viewName: "DashboardAPYChart")
        assertNoHoverState(in: DashboardGainChart(points: []), viewName: "DashboardGainChart")
        assertNoHoverState(in: DashboardValueChart(points: []), viewName: "DashboardValueChart")
        assertNoHoverState(in: DashboardFundSizeChart(points: []), viewName: "DashboardFundSizeChart")
        assertNoHoverState(in: DashboardLiquidValueChart(points: []), viewName: "DashboardLiquidValueChart")
        assertNoHoverState(in: DashboardMarginChart(marginData: []), viewName: "DashboardMarginChart")
        assertNoHoverState(in: DashboardCashVsAssetChart(points: []), viewName: "DashboardCashVsAssetChart")

        // Verify the dedicated inspection modifier owns hover state instead
        let inspectionModifier = AccessibleChartInspectionModifier<APYPoint>(
            title: "APY",
            entries: [],
            descriptor: nil,
            usesChartXSelection: true,
            readoutLines: { _ in [] }
        )
        let overlayLabels = Mirror(reflecting: inspectionModifier).children.compactMap(\.label)
        XCTAssertTrue(overlayLabels.contains { $0.hasSuffix("hoverIndex") },
                      "AccessibleChartInspectionModifier must own @State hoverIndex, got: \(overlayLabels)")
    }

    @MainActor
    func testBacktestConfigPanelOwnsLocalDraftConfigWithoutWritingParentOnInit() {
        final class Tracker: @unchecked Sendable {
            var config = BacktestConfig()
            var writeCount = 0
            var onConfigChangedCount = 0
        }
        let tracker = Tracker()

        let configBinding = Binding<BacktestConfig>(
            get: { tracker.config },
            set: { newValue in
                tracker.config = newValue
                tracker.writeCount += 1
            }
        )

        let panel = BacktestConfigPanel(
            config: configBinding,
            selectedPreset: .constant(.blend),
            onConfigChanged: { tracker.onConfigChangedCount += 1 }
        )

        XCTAssertEqual(tracker.writeCount, 0, "Initializing BacktestConfigPanel must not write to parent config")
        XCTAssertEqual(tracker.onConfigChangedCount, 0, "Initializing BacktestConfigPanel must not trigger onConfigChanged")

        let childLabels = Mirror(reflecting: panel).children.compactMap(\.label)
        XCTAssertTrue(childLabels.contains("_draftConfig"),
                      "BacktestConfigPanel must store local @State draftConfig to isolate slider drags")
    }

    // MARK: - Equatable DashboardPerformanceChart & Aligned Stacked Series

    @MainActor
    func testDashboardPerformanceChartHasNoClosuresAndConformsToEquatable() {
        let p1 = [
            makePortfolioPoint(date: "2025-01-01", marginAccess: 0, marginBorrowed: 0),
            makePortfolioPoint(date: "2025-01-02", marginAccess: 0, marginBorrowed: 0),
        ]
        let p2 = [
            makePortfolioPoint(date: "2025-01-01", marginAccess: 0, marginBorrowed: 0),
            makePortfolioPoint(date: "2025-01-03", marginAccess: 0, marginBorrowed: 0),
        ]

        let apyV1a = DashboardPerformanceChart(metric: .apy, points: p1, dataVersion: "dash:1:all")
        let apyV1b = DashboardPerformanceChart(metric: .apy, points: p1, dataVersion: "dash:1:all")
        let apyV2 = DashboardPerformanceChart(metric: .apy, points: p1, dataVersion: "dash:2:all")
        let gainV1 = DashboardPerformanceChart(metric: .gain, points: p1, dataVersion: "dash:1:all")

        // Verify zero stored closure properties on DashboardPerformanceChart.
        for child in Mirror(reflecting: apyV1a).children {
            let typeName = String(describing: type(of: child.value))
            XCTAssertFalse(
                typeName.contains("->"),
                "DashboardPerformanceChart must not store closure properties; found \(child.label ?? "unknown"): \(typeName)"
            )
        }

        // Version-keyed Equatable diffing.
        XCTAssertEqual(apyV1a, apyV1b)
        XCTAssertNotEqual(apyV1a, apyV2)
        XCTAssertNotEqual(apyV1a, gainV1)

        // Fallback value-based Equatable diffing when dataVersion is nil.
        let unversioned1 = DashboardPerformanceChart(metric: .apy, points: p1)
        let unversioned1Copy = DashboardPerformanceChart(metric: .apy, points: p1)
        let unversioned2 = DashboardPerformanceChart(metric: .apy, points: p2)
        XCTAssertEqual(unversioned1, unversioned1Copy)
        XCTAssertNotEqual(unversioned1, unversioned2)

        // Verify metric enum metadata & value extraction.
        XCTAssertEqual(DashboardPerformanceMetric.apy.title, "APY")
        XCTAssertEqual(DashboardPerformanceMetric.gain.title, "Gain ($)")
        XCTAssertEqual(DashboardPerformanceMetric.apy.realizedValue(p1[0]), p1[0].realizedAPY, accuracy: 1e-12)
        XCTAssertNil(DashboardPerformanceMetric.apy.unrealizedValue(p1[0]))
        XCTAssertEqual(DashboardPerformanceMetric.apy.liquidValue(p1[0]), p1[0].liquidAPY, accuracy: 1e-12)
        XCTAssertEqual(DashboardPerformanceMetric.gain.realizedValue(p1[0]), p1[0].realized, accuracy: 1e-12)
        XCTAssertEqual(DashboardPerformanceMetric.gain.unrealizedValue(p1[0]) ?? 0, p1[0].unrealized, accuracy: 1e-12)
        XCTAssertEqual(DashboardPerformanceMetric.gain.liquidValue(p1[0]), p1[0].liquid, accuracy: 1e-12)
    }

    // MARK: - Generic CardGrid & Equatable Dashboard Charts

    @MainActor
    func testCardGridIsGenericWithNoAnyViewOrStoredClosures() {
        let contentGrid = CardGrid(minimumWidth: 290, spacing: 10, maxColumns: 4) {
            Text("First")
            Text("Second")
        }
        assertNoStoredClosuresOrAnyView(in: contentGrid, viewName: "CardGrid<Content>")

        let emptyGrid = CardGrid(minimumWidth: 290, spacing: 10, maxColumns: 4)
        assertNoStoredClosuresOrAnyView(in: emptyGrid, viewName: "CardGrid<EmptyView>")
        XCTAssertEqual(emptyGrid.columnCapacity(width: 1238), 4)
        XCTAssertEqual(emptyGrid.rowCounts(for: 7, width: 1238), [4, 3])
        XCTAssertEqual(CardGrid.balancedColumns(count: 4, capacity: 3), 2)
    }

    @MainActor
    func testAllDashboardTimeSeriesChartsAreEquatableWithNoStoredClosures() {
        let p1 = [
            makePortfolioPoint(date: "2025-01-01", marginAccess: 1_000, marginBorrowed: 200),
            makePortfolioPoint(date: "2025-01-02", marginAccess: 1_200, marginBorrowed: 250),
        ]
        let p1ModifiedSameCount = [
            makePortfolioPoint(date: "2025-01-01", marginAccess: 1_500, marginBorrowed: 300),
            makePortfolioPoint(date: "2025-01-03", marginAccess: 1_800, marginBorrowed: 350),
        ]
        let pShorter = [
            makePortfolioPoint(date: "2025-01-01", marginAccess: 1_000, marginBorrowed: 200),
        ]

        func verifyTimeSeriesChart<ChartView: View & Equatable>(
            name: String,
            make: @MainActor ([PortfolioTimeSeriesPoint], String?) -> ChartView
        ) {
            let v1a = make(p1, "dash:1:all")
            let v1b = make(p1ModifiedSameCount, "dash:1:all")
            let v2 = make(p1, "dash:2:all")
            let v1Shorter = make(pShorter, "dash:1:all")
            let unversionedA = make(p1, nil)
            let unversionedACopy = make(p1, nil)
            let unversionedB = make(p1ModifiedSameCount, nil)

            assertNoStoredClosuresOrAnyView(in: v1a, viewName: name)

            // Version-keyed O(1) comparison: equal when version and count match.
            XCTAssertEqual(v1a, v1b, "\(name): same dataVersion and point count should compare equal")
            XCTAssertNotEqual(v1a, v2, "\(name): different dataVersion should compare not equal")
            XCTAssertNotEqual(v1a, v1Shorter, "\(name): different point count should compare not equal")
            XCTAssertNotEqual(v1a, unversionedA, "\(name): versioned vs unversioned should compare not equal")

            // Unversioned fallback compares underlying points.
            XCTAssertEqual(unversionedA, unversionedACopy, "\(name): identical unversioned points should compare equal")
            XCTAssertNotEqual(unversionedA, unversionedB, "\(name): differing unversioned points should compare not equal")
        }

        verifyTimeSeriesChart(name: "DashboardAPYChart") { DashboardAPYChart(points: $0, dataVersion: $1) }
        verifyTimeSeriesChart(name: "DashboardGainChart") { DashboardGainChart(points: $0, dataVersion: $1) }
        verifyTimeSeriesChart(name: "DashboardValueChart") { DashboardValueChart(points: $0, dataVersion: $1) }
        verifyTimeSeriesChart(name: "DashboardFundSizeChart") { DashboardFundSizeChart(points: $0, dataVersion: $1) }
        verifyTimeSeriesChart(name: "DashboardLiquidValueChart") { DashboardLiquidValueChart(points: $0, dataVersion: $1) }
        verifyTimeSeriesChart(name: "DashboardMarginChart") { DashboardMarginChart(marginData: $0, dataVersion: $1) }
        verifyTimeSeriesChart(name: "DashboardCashVsAssetChart") { DashboardCashVsAssetChart(points: $0, dataVersion: $1) }
    }

    @MainActor
    func testAllDashboardAllocationChartsAreEquatableWithNoStoredClosures() {
        let baseSummaries = [
            makeAllocationSummary(platform: "coinbase", ticker: "BTC", value: 6_000, category: .sov, marginAvailable: 1_000, marginBorrowed: 200),
            makeAllocationSummary(platform: "robinhood", ticker: "VOO", value: 4_000, category: .volatility),
        ]
        let modifiedValueSummaries = [
            makeAllocationSummary(platform: "coinbase", ticker: "BTC", value: 7_500, category: .sov, marginAvailable: 1_000, marginBorrowed: 200),
            makeAllocationSummary(platform: "robinhood", ticker: "VOO", value: 4_000, category: .volatility),
        ]
        let modifiedMarginSummaries = [
            makeAllocationSummary(platform: "coinbase", ticker: "BTC", value: 6_000, category: .sov, marginAvailable: 2_000, marginBorrowed: 500),
            makeAllocationSummary(platform: "robinhood", ticker: "VOO", value: 4_000, category: .volatility),
        ]
        let singleSummary = [baseSummaries[0]]

        // FundAllocationChart
        let fundV1a = FundAllocationChart(summaries: baseSummaries, dataVersion: "dash:1:all")
        let fundV1b = FundAllocationChart(summaries: modifiedValueSummaries, dataVersion: "dash:1:all")
        let fundV2 = FundAllocationChart(summaries: baseSummaries, dataVersion: "dash:2:all")
        let fundV1Short = FundAllocationChart(summaries: singleSummary, dataVersion: "dash:1:all")
        let fundUnvA = FundAllocationChart(summaries: baseSummaries)
        let fundUnvACopy = FundAllocationChart(summaries: baseSummaries)
        let fundUnvB = FundAllocationChart(summaries: modifiedValueSummaries)

        assertNoStoredClosuresOrAnyView(in: fundV1a, viewName: "FundAllocationChart")
        XCTAssertEqual(fundV1a, fundV1b)
        XCTAssertNotEqual(fundV1a, fundV2)
        XCTAssertNotEqual(fundV1a, fundV1Short)
        XCTAssertNotEqual(fundV1a, fundUnvA)
        XCTAssertEqual(fundUnvA, fundUnvACopy)
        XCTAssertNotEqual(fundUnvA, fundUnvB)

        // PlatformAllocationChart
        let platV1a = PlatformAllocationChart(summaries: baseSummaries, dataVersion: "dash:1:all")
        let platV1b = PlatformAllocationChart(summaries: modifiedValueSummaries, dataVersion: "dash:1:all")
        let platV2 = PlatformAllocationChart(summaries: baseSummaries, dataVersion: "dash:2:all")
        let platV1Short = PlatformAllocationChart(summaries: singleSummary, dataVersion: "dash:1:all")
        let platUnvA = PlatformAllocationChart(summaries: baseSummaries)
        let platUnvACopy = PlatformAllocationChart(summaries: baseSummaries)
        let platUnvB = PlatformAllocationChart(summaries: modifiedValueSummaries)

        assertNoStoredClosuresOrAnyView(in: platV1a, viewName: "PlatformAllocationChart")
        XCTAssertEqual(platV1a, platV1b)
        XCTAssertNotEqual(platV1a, platV2)
        XCTAssertNotEqual(platV1a, platV1Short)
        XCTAssertNotEqual(platV1a, platUnvA)
        XCTAssertEqual(platUnvA, platUnvACopy)
        XCTAssertNotEqual(platUnvA, platUnvB)

        // Deterministic tie-breaking for equal-value platforms in unversioned fallback.
        let tiedA = [
            makeAllocationSummary(platform: "alpha", ticker: "AAA", value: 5_000, category: .sov),
            makeAllocationSummary(platform: "beta", ticker: "BBB", value: 5_000, category: .sov),
        ]
        let tiedReversed = [tiedA[1], tiedA[0]]
        XCTAssertEqual(
            PlatformAllocationChart(summaries: tiedA),
            PlatformAllocationChart(summaries: tiedReversed),
            "PlatformAllocationChart fallback equality must be deterministic for equal-value platforms"
        )

        // PortfolioAllocationChart
        let portV1a = PortfolioAllocationChart(summaries: baseSummaries, dataVersion: "dash:1:all")
        let portV1b = PortfolioAllocationChart(summaries: modifiedValueSummaries, dataVersion: "dash:1:all")
        let portV2 = PortfolioAllocationChart(summaries: baseSummaries, dataVersion: "dash:2:all")
        let portV1Short = PortfolioAllocationChart(summaries: singleSummary, dataVersion: "dash:1:all")
        let portUnvA = PortfolioAllocationChart(summaries: baseSummaries)
        let portUnvACopy = PortfolioAllocationChart(summaries: baseSummaries)
        let portUnvB = PortfolioAllocationChart(summaries: modifiedValueSummaries)
        let portUnvMargin = PortfolioAllocationChart(summaries: modifiedMarginSummaries)

        assertNoStoredClosuresOrAnyView(in: portV1a, viewName: "PortfolioAllocationChart")
        XCTAssertEqual(portV1a, portV1b)
        XCTAssertNotEqual(portV1a, portV2)
        XCTAssertNotEqual(portV1a, portV1Short)
        XCTAssertNotEqual(portV1a, portUnvA)
        XCTAssertEqual(portUnvA, portUnvACopy)
        XCTAssertNotEqual(portUnvA, portUnvB)
        XCTAssertNotEqual(
            portUnvA,
            portUnvMargin,
            "PortfolioAllocationChart fallback equality must detect margin capacity changes"
        )
    }

    @MainActor
    func testCardGridSkipsEquatableChartBodyAndSliceComputationOnUnrelatedStateToggle() {
        let model = CardGridRenderHarnessModel()
        model.summaries = [
            makeAllocationSummary(platform: "coinbase", ticker: "BTC", value: 6_000, category: .sov),
            makeAllocationSummary(platform: "robinhood", ticker: "VOO", value: 4_000, category: .volatility),
        ]
        let counter = RenderProbeCounter()
        let rootView = CardGridRenderHarnessView(model: model, counter: counter)

        #if os(iOS)
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else {
            XCTFail("Expected an active UIWindowScene in iOS Simulator")
            return
        }
        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        let pumpLayout = {
            host.view.layoutIfNeeded()
            for _ in 0..<3 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                host.view.layoutIfNeeded()
            }
        }
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        #elseif os(macOS)
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        let pumpLayout = {
            host.layoutSubtreeIfNeeded()
            for _ in 0..<3 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                host.layoutSubtreeIfNeeded()
            }
        }
        defer {
            window.contentView = nil
            window.close()
        }
        #endif

        pumpLayout()
        let baselineParentCount = counter.parentBodyCount
        let baselineBodyCount = counter.chartBodyCount
        let baselineSliceCount = counter.sliceComputationCount
        XCTAssertGreaterThan(baselineParentCount, 0, "Expected initial render to evaluate parent body")
        XCTAssertGreaterThan(baselineBodyCount, 0, "Expected initial render to evaluate child chart body")
        XCTAssertGreaterThan(baselineSliceCount, 0, "Expected initial render to compute allocation slices")

        // Toggling unrelated parent state while dataVersion is unchanged must not re-evaluate child chart body.
        for _ in 0..<3 {
            model.unrelatedToggle.toggle()
            pumpLayout()
        }
        XCTAssertGreaterThan(
            counter.parentBodyCount,
            baselineParentCount,
            "Unrelated parent toggles must re-evaluate the parent view body"
        )
        XCTAssertEqual(
            counter.chartBodyCount,
            baselineBodyCount,
            "Unrelated parent toggles must trigger zero Equatable chart body evaluations through CardGrid"
        )
        XCTAssertEqual(
            counter.sliceComputationCount,
            baselineSliceCount,
            "Unrelated parent toggles must trigger zero allocation makeSlices calls when dataVersion is unchanged"
        )

        // Changing dataVersion must invalidate the chart and re-evaluate its body.
        model.dataVersion = "dash:2:all"
        pumpLayout()
        XCTAssertGreaterThan(
            counter.chartBodyCount,
            baselineBodyCount,
            "Changing dataVersion must trigger child chart body evaluation"
        )
    }

    @MainActor
    func testWarmTwoPlatformSwitchSameCountInvalidatesAllAllocationCharts() throws {
        let platforms = ["coinbase", "robinhood"]
        let scopeA = DashboardScope(revision: 1, platform: "coinbase", availablePlatforms: platforms)
        let scopeB = DashboardScope(revision: 1, platform: "robinhood", availablePlatforms: platforms)

        let summariesA = [
            makeAllocationSummary(platform: "coinbase", ticker: "BTC", value: 6_000, category: .sov, marginAvailable: 1_000, marginBorrowed: 200),
            makeAllocationSummary(platform: "coinbase", ticker: "ETH", value: 4_000, category: .volatility),
        ]
        let summariesB = [
            makeAllocationSummary(platform: "robinhood", ticker: "VOO", value: 7_500, category: .yield, marginAvailable: 3_000, marginBorrowed: 500),
            makeAllocationSummary(platform: "robinhood", ticker: "QQQ", value: 2_500, category: .liquidity),
        ]
        XCTAssertEqual(summariesA.count, summariesB.count, "Regression requires equal active summary counts")

        // Before initial onChange refresh, published dataVersion is nil (value-equality fallback).
        var published = DashboardView.PublishedActiveSummaries()
        XCTAssertNil(published.dataVersion)

        // Phase 1: Settled on platform A.
        published.update(summaries: summariesA, for: scopeA)
        let tokenA1 = try XCTUnwrap(published.dataVersion)
        let fundA = FundAllocationChart(summaries: published.summaries, dataVersion: tokenA1)
        let platformA = PlatformAllocationChart(summaries: published.summaries, dataVersion: tokenA1)
        let portfolioA = PortfolioAllocationChart(summaries: published.summaries, dataVersion: tokenA1)

        // Phase 2a: Filter scope changes immediately to cached platform B in the same revision,
        // before .onChange refreshes publishedActiveSummaries. The published token stays bound to A
        // instead of stamping B's scope token onto A's still-published summaries.
        XCTAssertNotEqual(scopeA.versionToken, scopeB.versionToken)
        let transientFund = FundAllocationChart(summaries: published.summaries, dataVersion: published.dataVersion)
        let transientPlatform = PlatformAllocationChart(summaries: published.summaries, dataVersion: published.dataVersion)
        let transientPortfolio = PortfolioAllocationChart(summaries: published.summaries, dataVersion: published.dataVersion)
        XCTAssertEqual(fundA, transientFund)
        XCTAssertEqual(platformA, transientPlatform)
        XCTAssertEqual(portfolioA, transientPortfolio)

        // Phase 2b: .onChange refreshes publishedActiveSummaries to platform B (same count, different values).
        published.update(summaries: summariesB, for: scopeB)
        let tokenB = try XCTUnwrap(published.dataVersion)
        XCTAssertNotEqual(tokenA1, tokenB)

        let fundB = FundAllocationChart(summaries: published.summaries, dataVersion: tokenB)
        let platformB = PlatformAllocationChart(summaries: published.summaries, dataVersion: tokenB)
        let portfolioB = PortfolioAllocationChart(summaries: published.summaries, dataVersion: tokenB)

        XCTAssertNotEqual(transientFund, fundB, "Equal-count switch to cached platform B must invalidate FundAllocationChart")
        XCTAssertNotEqual(transientPlatform, platformB, "Equal-count switch to cached platform B must invalidate PlatformAllocationChart")
        XCTAssertNotEqual(transientPortfolio, portfolioB, "Equal-count switch to cached platform B must invalidate PortfolioAllocationChart")
        XCTAssertEqual(FundAllocationChart.makeSlices(from: fundB.summaries).map(\.label), ["VOO", "QQQ"])
        XCTAssertEqual(PlatformAllocationChart.makeSlices(from: platformB.summaries).map(\.label), ["Robinhood"])
        XCTAssertEqual(
            PortfolioAllocationChart.makeMarginStats(from: portfolioB.summaries),
            PortfolioAllocationChart.MarginStats(available: 3_000, borrowed: 500)
        )

        // Phase 3: Warm revisit back to platform A in the same revision (same count, different values).
        published.update(summaries: summariesA, for: scopeA)
        let tokenA2 = try XCTUnwrap(published.dataVersion)
        XCTAssertNotEqual(tokenB, tokenA2)
        XCTAssertNotEqual(tokenA1, tokenA2, "Monotonic generation must distinguish revisits to the same scope")

        let fundARevisit = FundAllocationChart(summaries: published.summaries, dataVersion: tokenA2)
        let platformARevisit = PlatformAllocationChart(summaries: published.summaries, dataVersion: tokenA2)
        let portfolioARevisit = PortfolioAllocationChart(summaries: published.summaries, dataVersion: tokenA2)

        XCTAssertNotEqual(fundB, fundARevisit, "Warm revisit to platform A must invalidate FundAllocationChart")
        XCTAssertNotEqual(platformB, platformARevisit, "Warm revisit to platform A must invalidate PlatformAllocationChart")
        XCTAssertNotEqual(portfolioB, portfolioARevisit, "Warm revisit to platform A must invalidate PortfolioAllocationChart")
        XCTAssertEqual(FundAllocationChart.makeSlices(from: fundARevisit.summaries).map(\.label), ["BTC", "ETH"])
        XCTAssertEqual(PlatformAllocationChart.makeSlices(from: platformARevisit.summaries).map(\.label), ["Coinbase"])
        XCTAssertEqual(
            PortfolioAllocationChart.makeMarginStats(from: portfolioARevisit.summaries),
            PortfolioAllocationChart.MarginStats(available: 1_000, borrowed: 200)
        )
    }

    @MainActor
    func testWarmTwoPlatformSwitchThroughCardGridRendersUpdatedSlicesAndMargin() {
        let summariesA = [
            makeAllocationSummary(platform: "coinbase", ticker: "BTC", value: 6_000, category: .sov, marginAvailable: 1_000, marginBorrowed: 200),
            makeAllocationSummary(platform: "coinbase", ticker: "ETH", value: 4_000, category: .volatility),
        ]
        let summariesB = [
            makeAllocationSummary(platform: "robinhood", ticker: "VOO", value: 7_500, category: .yield, marginAvailable: 3_000, marginBorrowed: 500),
            makeAllocationSummary(platform: "robinhood", ticker: "QQQ", value: 2_500, category: .liquidity),
        ]
        let model = WarmPlatformSwitchHarnessModel(
            summariesByPlatform: [
                "coinbase": summariesA,
                "robinhood": summariesB,
            ],
            selectedPlatform: "coinbase"
        )
        let recorder = WarmSwitchRenderRecorder()
        let rootView = WarmPlatformSwitchHarnessView(model: model, recorder: recorder)

        #if os(iOS)
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else {
            XCTFail("Expected an active UIWindowScene in iOS Simulator")
            return
        }
        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        let pumpLayout = {
            host.view.layoutIfNeeded()
            for _ in 0..<4 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                host.view.layoutIfNeeded()
            }
        }
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        #elseif os(macOS)
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        let pumpLayout = {
            host.layoutSubtreeIfNeeded()
            for _ in 0..<4 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                host.layoutSubtreeIfNeeded()
            }
        }
        defer {
            window.contentView = nil
            window.close()
        }
        #endif

        // Initial render on platform A.
        pumpLayout()
        XCTAssertEqual(recorder.lastFundLabels, ["BTC", "ETH"])
        XCTAssertEqual(recorder.lastPlatformLabels, ["Coinbase"])
        XCTAssertEqual(recorder.lastMarginStats, PortfolioAllocationChart.MarginStats(available: 1_000, borrowed: 200))

        // Switch to cached platform B in the same revision (equal fund count = 2, different values).
        model.selectedPlatform = "robinhood"
        pumpLayout()
        XCTAssertEqual(
            recorder.lastFundLabels,
            ["VOO", "QQQ"],
            "Switching to cached platform B with same fund count must render B's fund allocation slices"
        )
        XCTAssertEqual(
            recorder.lastPlatformLabels,
            ["Robinhood"],
            "Switching to cached platform B with same fund count must render B's platform allocation slices"
        )
        XCTAssertEqual(
            recorder.lastMarginStats,
            PortfolioAllocationChart.MarginStats(available: 3_000, borrowed: 500),
            "Switching to cached platform B with same fund count must render B's margin stats"
        )

        // Unrelated state toggle while settled on B must skip allocation chart body evaluation.
        let bodyCountOnB = recorder.chartBodyCount
        for _ in 0..<3 {
            model.unrelatedToggle.toggle()
            pumpLayout()
        }
        XCTAssertEqual(
            recorder.chartBodyCount,
            bodyCountOnB,
            "Unrelated toggles after platform switch must still trigger zero allocation chart redraws"
        )

        // Warm revisit back to platform A in the same revision (equal fund count = 2).
        model.selectedPlatform = "coinbase"
        pumpLayout()
        XCTAssertEqual(
            recorder.lastFundLabels,
            ["BTC", "ETH"],
            "Revisiting cached platform A with same fund count must render A's fund allocation slices"
        )
        XCTAssertEqual(
            recorder.lastPlatformLabels,
            ["Coinbase"],
            "Revisiting cached platform A with same fund count must render A's platform allocation slices"
        )
        XCTAssertEqual(
            recorder.lastMarginStats,
            PortfolioAllocationChart.MarginStats(available: 1_000, borrowed: 200),
            "Revisiting cached platform A with same fund count must render A's margin stats"
        )
    }

    func testAlignedFundValuesResolutionFallbackAndDescriptorParity() throws {
        let tickers = ["VOO", "TQQQ", "CASH"]
        let perFund1: [String: Double] = ["VOO": 5_000, "CASH": 1_200]
        let perFund2: [String: Double] = ["VOO": 5_500, "TQQQ": 2_000, "CASH": 1_000]
        let expected1 = [5_000.0, 0.0, 1_200.0]
        let expected2 = [5_500.0, 2_000.0, 1_000.0]

        // 1. Default empty alignedFundValues falls back to perFundValues lookup.
        let unprecomputed = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund1,
            sortedTickers: ["VOO", "CASH"]
        )
        XCTAssertTrue(unprecomputed.alignedFundValues.isEmpty)
        XCTAssertEqual(DashboardFundSizeChart.alignedFundValues(for: unprecomputed, tickers: tickers), expected1)

        // 2. Mismatched ticker order falls back cleanly instead of returning stale alignment.
        let reorderedTickers = ["CASH", "TQQQ", "VOO"]
        let staleAligned = computeAlignedFundValues(for: unprecomputed, tickers: reorderedTickers)
        let mismatched = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund1,
            sortedTickers: reorderedTickers,
            alignedFundValues: staleAligned,
            cumulativeFundTops: computeCumulativeFundTops(for: unprecomputed, tickers: reorderedTickers),
            cumulativeFundTopsTickers: reorderedTickers
        )
        XCTAssertEqual(DashboardFundSizeChart.alignedFundValues(for: mismatched, tickers: tickers), expected1)

        // 3. Exact ticker-order match reuses alignedFundValues directly.
        let precomputed1 = makePortfolioPoint(
            date: "2025-01-01",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund1,
            sortedTickers: tickers,
            alignedFundValues: expected1,
            cumulativeFundTops: [5_000, 5_000, 6_200],
            cumulativeFundTopsTickers: tickers
        )
        let precomputed2 = makePortfolioPoint(
            date: "2025-01-02",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund2,
            sortedTickers: tickers,
            alignedFundValues: expected2,
            cumulativeFundTops: [5_500, 7_500, 8_500],
            cumulativeFundTopsTickers: tickers
        )
        XCTAssertEqual(DashboardFundSizeChart.alignedFundValues(for: precomputed1, tickers: tickers), expected1)
        XCTAssertEqual(DashboardFundSizeChart.alignedFundValues(for: precomputed2, tickers: tickers), expected2)

        // 4. Descriptor output is identical between precomputed aligned arrays and fallback dictionary lookups.
        let fallback2 = makePortfolioPoint(
            date: "2025-01-02",
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: perFund2,
            sortedTickers: tickers
        )
        let precomputedDescriptor = try XCTUnwrap(
            DashboardFundSizeChart.makeChartDescriptor(
                points: [precomputed1, precomputed2],
                tickers: tickers,
                dataVersion: "dash:1:all"
            )
        ).makeChartDescriptor()
        let fallbackDescriptor = try XCTUnwrap(
            DashboardFundSizeChart.makeChartDescriptor(
                points: [unprecomputed, fallback2],
                tickers: tickers,
                dataVersion: nil
            )
        ).makeChartDescriptor()

        XCTAssertEqual(precomputedDescriptor.series.map(\.name), fallbackDescriptor.series.map(\.name))
        XCTAssertEqual(precomputedDescriptor.yAxis?.range, fallbackDescriptor.yAxis?.range)
        for (ps, fs) in zip(precomputedDescriptor.series, fallbackDescriptor.series) {
            XCTAssertEqual(ps.dataPoints.map(\.label), fs.dataPoints.map(\.label))
        }
    }

    func testAlignedFundValuesAndVersionedDescriptorOutperformDictionaryLookupsAndFingerprinting() throws {
        let pointCount = 119
        let fundCount = 50
        let tickers = (0..<fundCount).map { String(format: "F%02d", $0) }

        var rawPoints: [PortfolioTimeSeriesPoint] = []
        rawPoints.reserveCapacity(pointCount)
        for p in 0..<pointCount {
            let month = (p / 28) % 12 + 1
            let day = (p % 28) + 1
            let year = 2024 + (p / 336)
            let date = String(format: "%04d-%02d-%02d", year, month, day)

            var perFund: [String: Double] = [:]
            perFund.reserveCapacity(fundCount)
            for f in 0..<fundCount {
                if p < f { continue }
                perFund[tickers[f]] = Double((f + 1) * 100 + p * 3)
            }
            var pt = makePortfolioPoint(
                date: date,
                marginAccess: 0,
                marginBorrowed: 0,
                perFundValues: perFund,
                sortedTickers: tickers
            )
            pt.alignedFundValues = computeAlignedFundValues(for: pt, tickers: tickers)
            pt.cumulativeFundTops = computeCumulativeFundTops(for: pt, tickers: tickers)
            pt.cumulativeFundTopsTickers = tickers
            rawPoints.append(pt)
        }

        func measureSeconds(iterations: Int, _ body: () -> Double) -> (seconds: Double, checksum: Double) {
            var checksum = 0.0
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<iterations {
                checksum += body()
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            return (Double(elapsed) / 1_000_000_000.0 / Double(iterations), checksum)
        }

        let iterations = 10
        let legacy = measureSeconds(iterations: iterations) {
            var total = 0.0
            for pt in rawPoints {
                for ticker in tickers {
                    total += pt.perFundValues[ticker] ?? 0
                }
            }
            let specs = tickers.map { ticker in
                AccessibleSeriesSpec<PortfolioTimeSeriesPoint>(name: ticker) { $0.perFundValues[ticker] ?? 0 }
            }
            _ = LazyAccessibleChartDescriptor.stackedArea(
                title: "Total Fund Size",
                summary: "50 funds",
                points: rawPoints,
                date: \.parsedDate,
                dateLabel: { formatTooltipDate($0.date) },
                yAxisTitle: "Fund Size",
                yFormat: .currency(decimals: 2),
                dataVersion: nil,
                series: specs
            )
            return total
        }

        let optimized = measureSeconds(iterations: iterations) {
            var total = 0.0
            for pt in rawPoints {
                let aligned = DashboardFundSizeChart.alignedFundValues(for: pt, tickers: tickers)
                for idx in tickers.indices {
                    total += aligned[idx]
                }
            }
            _ = DashboardFundSizeChart.makeChartDescriptor(
                points: rawPoints,
                tickers: tickers,
                dataVersion: "dash:10:all"
            )
            return total
        }

        XCTAssertEqual(optimized.checksum, legacy.checksum, accuracy: 1e-6)
        XCTAssertLessThan(
            optimized.seconds,
            legacy.seconds,
            "Expected aligned arrays + versioned descriptor (\(optimized.seconds)s) to beat dictionary lookups + content fingerprinting (\(legacy.seconds)s)"
        )
    }

    func testPreparedModeChartDataMatchesInlineSamplingAndYMax() throws {
        let entries: [BacktestResult.BacktestEntry] = (0..<400).map { i in
            let month = (i / 28) % 12 + 1
            let day = (i % 28) + 1
            let year = 2022 + (i / 336)
            let date = String(format: "%04d-%02d-%02d", year, month, day)
            let invested = Double(i) * 40
            let equity = invested + Double(i) * 12
            let cash = max(0, 10_000 - invested * 0.4)
            return BacktestResult.BacktestEntry(
                date: date,
                equity: equity,
                cash: cash,
                fundSize: cash + invested,
                invested: invested,
                totalInvested: invested,
                totalExtracted: 0,
                expectedTarget: 10_000 + Double(i) * 25,
                action: nil,
                amount: 0,
                cashInterest: 0,
                sumCashInterest: 0,
                dividend: 0,
                sumDividends: 0
            )
        }
        let result = BacktestResult(
            entries: entries,
            initialCash: 10_000,
            finalValue: entries.last?.equity ?? 0,
            totalInvested: entries.last?.totalInvested ?? 0,
            totalExtracted: 0,
            liquidAPY: 0,
            realizedAPY: 0,
            unrealizedGain: 0,
            realizedGain: 0,
            liquidGain: 0,
            totalBuys: 0,
            totalSells: 0,
            maxDrawdown: 0,
            daysElapsed: entries.count,
            sumDividends: 0,
            sumCashInterest: 0
        )

        let prepared = PreparedModeChartData(result: result, targetAPY: 0.52, title: "Harvest Mode (TQQQ)")
        let expectedSampled = sampleArray(result.entries, maxPoints: 200)
        var expectedMaxVal = 0.0
        for e in result.entries {
            expectedMaxVal = max(expectedMaxVal, e.equity, e.invested + e.cash, e.expectedTarget)
        }
        let expectedYMax = expectedMaxVal * 1.1

        XCTAssertFalse(prepared.versionToken.isEmpty)
        XCTAssertEqual(prepared.sampled.map(\.id), expectedSampled.map(\.id))
        XCTAssertEqual(prepared.yMax, expectedYMax, accuracy: 1e-9)
        let descriptor = try XCTUnwrap(prepared.descriptor)
        XCTAssertEqual(descriptor.key.dataVersion, prepared.versionToken)
    }

    @MainActor
    func testModeComparisonPreloaderHandlesNilBacktestResultsAndPreservesStablePreparedTokens() async throws {
        let testCache = BacktestCache.makeForTesting()
        testCache.setHistoricalDataForTesting([:])
        let preloader = ModeComparisonPreloader(cache: testCache)

        // When historical data lacks TQQQ, runBacktest returns nil; preloader preserves nil results
        // and nil prepared chart data without forced unwrapping or fabricating placeholder data.
        preloader.preload()
        await preloader.waitForCompletionForTesting()

        XCTAssertNil(preloader.harvestResult)
        XCTAssertNil(preloader.accumulateResult)
        XCTAssertNil(preloader.harvestPrepared)
        XCTAssertNil(preloader.accumulatePrepared)

        // Once valid TQQQ data arrives, both modes prepare once with stable version tokens.
        let prices: [HistoricalData.PricePoint] = [
            .init(date: "2024-01-01", value: 40),
            .init(date: "2024-01-08", value: 44),
            .init(date: "2024-01-15", value: 42),
            .init(date: "2024-01-22", value: 48),
            .init(date: "2024-01-29", value: 52),
        ]
        let tqqq = HistoricalData(
            ticker: "TQQQ",
            name: "TQQQ",
            type: "etf",
            startDate: "2024-01-01",
            endDate: "2024-01-29",
            dataPoints: prices.count,
            prices: prices,
            dividends: nil
        )
        testCache.setHistoricalDataForTesting(["TQQQ": tqqq])
        preloader.onHistoricalDataLoaded()
        await preloader.waitForCompletionForTesting()

        XCTAssertNotNil(preloader.harvestResult)
        XCTAssertNotNil(preloader.accumulateResult)
        let harvestPrepared = try XCTUnwrap(preloader.harvestPrepared)
        let accumulatePrepared = try XCTUnwrap(preloader.accumulatePrepared)
        XCTAssertFalse(harvestPrepared.versionToken.isEmpty)
        XCTAssertFalse(accumulatePrepared.versionToken.isEmpty)
        XCTAssertNotNil(harvestPrepared.descriptor)
        XCTAssertNotNil(accumulatePrepared.descriptor)

        // Repeated preload/load notifications must not re-prepare or rotate version tokens.
        let initialHarvestToken = harvestPrepared.versionToken
        let initialAccumulateToken = accumulatePrepared.versionToken
        preloader.preload()
        preloader.onHistoricalDataLoaded()
        await preloader.waitForCompletionForTesting()

        XCTAssertEqual(preloader.harvestPrepared?.versionToken, initialHarvestToken)
        XCTAssertEqual(preloader.accumulatePrepared?.versionToken, initialAccumulateToken)
    }

    func testDashboardScopeVersionTokenDistinguishesNilAndLiteralAllPlatform() {
        let available = ["all", "robinhood", "platform:all"]
        let allScope = DashboardScope(revision: 3, platform: nil, availablePlatforms: available)
        let literalAllScope = DashboardScope(revision: 3, platform: "all", availablePlatforms: available)
        let prefixedScope = DashboardScope(revision: 3, platform: "platform:all", availablePlatforms: available)
        let robinhoodScope = DashboardScope(revision: 3, platform: "robinhood", availablePlatforms: available)
        let nextRevAllScope = DashboardScope(revision: 4, platform: nil, availablePlatforms: available)
        let missingPlatformScope = DashboardScope(revision: 3, platform: "removed", availablePlatforms: available)

        XCTAssertNotEqual(
            allScope.versionToken,
            literalAllScope.versionToken,
            "Unfiltered (nil) dashboard scope must not collide with a user-defined platform literally named 'all'"
        )
        XCTAssertNotEqual(allScope.versionToken, prefixedScope.versionToken)
        XCTAssertNotEqual(literalAllScope.versionToken, prefixedScope.versionToken)
        XCTAssertNotEqual(literalAllScope.versionToken, robinhoodScope.versionToken)
        XCTAssertNotEqual(allScope.versionToken, nextRevAllScope.versionToken)
        // A missing platform falls back to nil (all platforms), so its token matches allScope.
        XCTAssertEqual(missingPlatformScope.versionToken, allScope.versionToken)
    }

    @MainActor
    func testFundSpotChartsBindVersionTokenAtomicallyAcrossSameBoundaryEdits() async throws {
        // Same point count and same boundary dates (2026-01-01...2026-01-10); only latest value edits $1,000 -> $1,200.
        let valueV1 = [
            ValuePoint(id: "2026-01-01", date: "2026-01-01", value: 800, invested: 800, target: 850),
            ValuePoint(id: "2026-01-05", date: "2026-01-05", value: 900, invested: 900, target: 920),
            ValuePoint(id: "2026-01-10", date: "2026-01-10", value: 1_000, invested: 950, target: 980),
        ]
        let valueV2 = [
            ValuePoint(id: "2026-01-01", date: "2026-01-01", value: 800, invested: 800, target: 850),
            ValuePoint(id: "2026-01-05", date: "2026-01-05", value: 900, invested: 900, target: 920),
            ValuePoint(id: "2026-01-10", date: "2026-01-10", value: 1_200, invested: 950, target: 980),
        ]

        // Verify FundDetailViewModel exact (fundId, version) bundle identity and cache-eviction retention.
        let cache = ChartCache()
        let vm = FundDetailViewModel(cache: cache)
        var config = FundConfig()
        config.fund_type = .stock
        let entriesV1 = [
            FundEntry(date: "2026-01-01", value: 800, action: .BUY, amount: 800, shares: 8),
            FundEntry(date: "2026-01-05", value: 900, action: .HOLD),
            FundEntry(date: "2026-01-10", value: 1_000, action: .HOLD),
        ]
        vm.updateScope(fundId: "fund-a")
        await vm.loadComputedData(fundId: "fund-a", version: 1, entries: entriesV1, config: config)
        cache.clearNonEssentialCaches()
        let retainedV1 = try XCTUnwrap(vm.spotChartBundle(fundId: "fund-a", version: 1))
        XCTAssertNil(
            vm.spotChartBundle(fundId: "fund-a", version: 2),
            "Retained v1 SpotChartBundle must never be served under v2 while recomputation is in flight"
        )
        let retainedDesc = try XCTUnwrap(
            ValueChartView.makeChartDescriptor(points: retainedV1.value, dollarDecimals: 0, dataVersion: "fund-a#1")
        )
        XCTAssertEqual(retainedDesc.key.dataVersion, "fund-a#1")
        XCTAssertTrue(retainedDesc.accessibilityLabel.contains("$1,000"))

        let staleDuringTransition = try XCTUnwrap(
            ValueChartView.makeChartDescriptor(points: valueV1, dollarDecimals: 0, dataVersion: "fund-a#1")
        )
        let freshPublished = try XCTUnwrap(
            ValueChartView.makeChartDescriptor(points: valueV2, dollarDecimals: 0, dataVersion: "fund-a#2")
        )

        XCTAssertEqual(staleDuringTransition.key.dataVersion, "fund-a#1")
        XCTAssertEqual(freshPublished.key.dataVersion, "fund-a#2")
        XCTAssertNotEqual(
            staleDuringTransition,
            freshPublished,
            "Atomic stale->fresh publication must invalidate versioned descriptor equality on same-boundary edits"
        )
        XCTAssertTrue(staleDuringTransition.accessibilityLabel.contains("$1,000"))
        XCTAssertTrue(freshPublished.accessibilityLabel.contains("$1,200"))
        let freshAX = freshPublished.makeChartDescriptor()
        XCTAssertTrue(freshAX.summary?.contains("$1,200") == true)

        // CapturedProfitChartView same-boundary edit ($1,000 -> $1,200).
        let profitV1 = [
            ProfitPoint(id: "2026-01-01", date: "2026-01-01", cumDividend: 0, cumInterest: 0, cumExtracted: 500),
            ProfitPoint(id: "2026-01-10", date: "2026-01-10", cumDividend: 0, cumInterest: 0, cumExtracted: 1_000),
        ]
        let profitV2 = [
            ProfitPoint(id: "2026-01-01", date: "2026-01-01", cumDividend: 0, cumInterest: 0, cumExtracted: 500),
            ProfitPoint(id: "2026-01-10", date: "2026-01-10", cumDividend: 0, cumInterest: 0, cumExtracted: 1_200),
        ]
        let profitDesc1 = try XCTUnwrap(
            CapturedProfitChartView.makeChartDescriptor(
                points: profitV1,
                dollarDecimals: 0,
                hasExtracted: true,
                hasDividends: false,
                hasInterest: false,
                dataVersion: "fund-a#1"
            )
        )
        let profitDesc2 = try XCTUnwrap(
            CapturedProfitChartView.makeChartDescriptor(
                points: profitV2,
                dollarDecimals: 0,
                hasExtracted: true,
                hasDividends: false,
                hasInterest: false,
                dataVersion: "fund-a#2"
            )
        )
        XCTAssertNotEqual(profitDesc1, profitDesc2)
        XCTAssertTrue(profitDesc1.accessibilityLabel.contains("$1,000"))
        XCTAssertTrue(profitDesc2.accessibilityLabel.contains("$1,200"))

        // DualSeriesChartCard same-boundary edit with identical fixed Y-domain.
        let fixedBounds = ChartBounds(yMin: 0, yMax: 2_000)
        let plV1 = [
            PLPoint(id: "2026-01-01", date: "2026-01-01", realized: 400, liquid: 500),
            PLPoint(id: "2026-01-10", date: "2026-01-10", realized: 1_000, liquid: 1_100),
        ]
        let plV2 = [
            PLPoint(id: "2026-01-01", date: "2026-01-01", realized: 400, liquid: 500),
            PLPoint(id: "2026-01-10", date: "2026-01-10", realized: 1_200, liquid: 1_300),
        ]
        let plDesc1 = try XCTUnwrap(
            DualSeriesChartCard<PLPoint>.makeChartDescriptor(
                title: "P&L Over Time",
                yAxisTitle: "P&L",
                yFormat: .currency(decimals: 0),
                seriesSuffix: "",
                bounds: fixedBounds,
                points: plV1,
                domain: 0...2_000,
                primary: DualSeriesSpec(label: "Realized", color: .brandMint, style: .solid, value: \.realized),
                secondary: DualSeriesSpec(label: "Liquid", color: .chartBlue, style: .dashed, value: \.liquid),
                formatValue: { formatCurrency($0, decimals: 0) },
                dataVersion: "fund-a#1"
            )
        )
        let plDesc2 = try XCTUnwrap(
            DualSeriesChartCard<PLPoint>.makeChartDescriptor(
                title: "P&L Over Time",
                yAxisTitle: "P&L",
                yFormat: .currency(decimals: 0),
                seriesSuffix: "",
                bounds: fixedBounds,
                points: plV2,
                domain: 0...2_000,
                primary: DualSeriesSpec(label: "Realized", color: .brandMint, style: .solid, value: \.realized),
                secondary: DualSeriesSpec(label: "Liquid", color: .chartBlue, style: .dashed, value: \.liquid),
                formatValue: { formatCurrency($0, decimals: 0) },
                dataVersion: "fund-a#2"
            )
        )
        XCTAssertNotEqual(plDesc1, plDesc2)
        XCTAssertTrue(plDesc1.accessibilityLabel.contains("$1,000"))
        XCTAssertTrue(plDesc2.accessibilityLabel.contains("$1,200"))
    }

    func testDerivativesPriceChartDataBindsVersionTokenAtomicallyAcrossSameBoundaryEdits() throws {
        // Fixed bounds keep yDomain identical across edits so invalidation relies on atomic dataVersion.
        let fixedBounds = ChartBounds(yMin: 0, yMax: 2_000)
        let ptsV1 = [
            makeDerivativesPoint(date: "2026-01-01", avgEntry: 900, liqPrice: 400, position: 1, leverage: 2),
            makeDerivativesPoint(date: "2026-01-10", avgEntry: 1_000, liqPrice: 450, position: 1, leverage: 2),
        ]
        let ptsV2 = [
            makeDerivativesPoint(date: "2026-01-01", avgEntry: 900, liqPrice: 400, position: 1, leverage: 2),
            makeDerivativesPoint(date: "2026-01-10", avgEntry: 1_200, liqPrice: 500, position: 1, leverage: 2),
        ]

        let preparedV1 = DerivativesPriceChartData(points: ptsV1, bounds: fixedBounds, dataVersion: "deriv-1#1")
        let preparedV2 = DerivativesPriceChartData(points: ptsV2, bounds: fixedBounds, dataVersion: "deriv-1#2")

        XCTAssertEqual(preparedV1.domain, preparedV2.domain)
        XCTAssertEqual(preparedV1.dataVersion, "deriv-1#1")
        XCTAssertEqual(preparedV2.dataVersion, "deriv-1#2")

        let descV1 = try XCTUnwrap(
            DerivativesPriceChart.makeChartDescriptor(prepared: preparedV1, dollarDecimals: 0, bounds: fixedBounds)
        )
        let descV2 = try XCTUnwrap(
            DerivativesPriceChart.makeChartDescriptor(prepared: preparedV2, dollarDecimals: 0, bounds: fixedBounds)
        )

        XCTAssertEqual(descV1.key.dataVersion, "deriv-1#1")
        XCTAssertEqual(descV2.key.dataVersion, "deriv-1#2")
        XCTAssertNotEqual(
            descV1,
            descV2,
            "Prepared derivatives price data must carry its own dataVersion so stale->fresh edits invalidate cache"
        )
        XCTAssertTrue(descV1.accessibilityLabel.contains("$1,000"))
        XCTAssertTrue(descV2.accessibilityLabel.contains("$1,200"))
        let axV2 = descV2.makeChartDescriptor()
        XCTAssertTrue(axV2.summary?.contains("$1,200") == true)
    }

    // MARK: - Version-Keyed Chart View Equatable Conformance

    @MainActor
    func testSpotChartViewsVersionedEquatableAndUnversionedFallback() {
        let valA = [ValuePoint(id: "2026-01-01", date: "2026-01-01", value: 1_000, invested: 900, target: 950)]
        let valB = [ValuePoint(id: "2026-01-01", date: "2026-01-01", value: 2_000, invested: 900, target: 950)]

        // 1. ValueChartView: O(1) versioned check skips point scan; scalar & loading-vs-empty changes return false
        XCTAssertEqual(
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: true, dataVersion: "f#1"),
            ValueChartView(points: valB, dollarDecimals: 2, showTarget: true, dataVersion: "f#1")
        )
        XCTAssertNotEqual(
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: true, dataVersion: "f#1"),
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: true, dataVersion: "f#2")
        )
        XCTAssertNotEqual(
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: true, dataVersion: "f#1"),
            ValueChartView(points: valA, dollarDecimals: 0, showTarget: true, dataVersion: "f#1")
        )
        XCTAssertNotEqual(
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: true, dataVersion: "f#1"),
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: false, dataVersion: "f#1")
        )
        XCTAssertNotEqual(
            ValueChartView(points: nil, dollarDecimals: 2, showTarget: true, dataVersion: "f#1"),
            ValueChartView(points: [], dollarDecimals: 2, showTarget: true, dataVersion: "f#1"),
            "Loading (nil) and empty ([]) states must not compare equal"
        )
        XCTAssertEqual(
            ValueChartView(points: nil, dollarDecimals: 2, showTarget: true, dataVersion: "f#1"),
            ValueChartView(points: nil, dollarDecimals: 2, showTarget: true, dataVersion: "f#1")
        )
        // Unversioned fallback compares points directly
        XCTAssertNotEqual(
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: true, dataVersion: nil),
            ValueChartView(points: valB, dollarDecimals: 2, showTarget: true, dataVersion: nil)
        )
        XCTAssertEqual(
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: true, dataVersion: nil),
            ValueChartView(points: valA, dollarDecimals: 2, showTarget: true, dataVersion: nil)
        )

        // 2. DualSeriesChartCard
        let plA = [PLPoint(id: "2026-01-01", date: "2026-01-01", realized: 100, liquid: 200)]
        let plB = [PLPoint(id: "2026-01-01", date: "2026-01-01", realized: 999, liquid: 888)]
        let primarySpec = DualSeriesSpec<PLPoint>(label: "Realized", color: .brandMint, style: .solid, value: \.realized)
        let secondarySpec = DualSeriesSpec<PLPoint>(label: "Liquid", color: .chartBlue, style: .dashed, value: \.liquid)
        let altSecondarySpec = DualSeriesSpec<PLPoint>(label: "Other", color: .chartBlue, style: .dashed, value: \.liquid)
        let boundsA = ChartBounds(yMin: 0, yMax: 500)
        let boundsB = ChartBounds(yMin: 0, yMax: 1_000)

        func makeDualCard(
            points: [PLPoint]?,
            dataVersion: String?,
            bounds: ChartBounds? = boundsA,
            fundId: String = "f1",
            yFormat: AccessibleChartValueFormat = .currency(decimals: 2),
            secondary: DualSeriesSpec<PLPoint>? = secondarySpec
        ) -> DualSeriesChartCard<PLPoint> {
            DualSeriesChartCard(
                title: "P&L Over Time",
                yAxisTitle: "P&L",
                boundsKey: "pnl",
                isPercent: false,
                yFormat: yFormat,
                seriesSuffix: "",
                areaMode: .secondaryBaseline,
                fundId: fundId,
                dataVersion: dataVersion,
                bounds: bounds,
                points: points,
                primary: primarySpec,
                secondary: secondary,
                formatValue: { formatCurrency($0, decimals: 2) }
            )
        }

        XCTAssertEqual(makeDualCard(points: plA, dataVersion: "f1#1"), makeDualCard(points: plB, dataVersion: "f1#1"))
        XCTAssertNotEqual(makeDualCard(points: plA, dataVersion: "f1#1"), makeDualCard(points: plA, dataVersion: "f1#2"))
        XCTAssertNotEqual(makeDualCard(points: plA, dataVersion: "f1#1", bounds: boundsA), makeDualCard(points: plA, dataVersion: "f1#1", bounds: boundsB))
        XCTAssertNotEqual(makeDualCard(points: plA, dataVersion: "f1#1", fundId: "f1"), makeDualCard(points: plA, dataVersion: "f1#1", fundId: "f2"))
        XCTAssertNotEqual(makeDualCard(points: plA, dataVersion: "f1#1", yFormat: .currency(decimals: 2)), makeDualCard(points: plA, dataVersion: "f1#1", yFormat: .currency(decimals: 0)))
        XCTAssertNotEqual(makeDualCard(points: plA, dataVersion: "f1#1", secondary: secondarySpec), makeDualCard(points: plA, dataVersion: "f1#1", secondary: nil))
        XCTAssertNotEqual(makeDualCard(points: plA, dataVersion: "f1#1", secondary: secondarySpec), makeDualCard(points: plA, dataVersion: "f1#1", secondary: altSecondarySpec))
        XCTAssertNotEqual(makeDualCard(points: nil, dataVersion: "f1#1"), makeDualCard(points: [], dataVersion: "f1#1"))
        XCTAssertNotEqual(makeDualCard(points: plA, dataVersion: nil), makeDualCard(points: plB, dataVersion: nil))
        XCTAssertEqual(makeDualCard(points: plA, dataVersion: nil), makeDualCard(points: plA, dataVersion: nil))

        // 3. PLChartView
        XCTAssertEqual(
            PLChartView(points: plA, fundId: "f1", bounds: boundsA, dollarDecimals: 2, isCash: false, dataVersion: "f1#1"),
            PLChartView(points: plB, fundId: "f1", bounds: boundsA, dollarDecimals: 2, isCash: false, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            PLChartView(points: plA, fundId: "f1", bounds: boundsA, dollarDecimals: 2, isCash: false, dataVersion: "f1#1"),
            PLChartView(points: plA, fundId: "f1", bounds: boundsB, dollarDecimals: 2, isCash: false, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            PLChartView(points: plA, fundId: "f1", bounds: boundsA, dollarDecimals: 2, isCash: false, dataVersion: "f1#1"),
            PLChartView(points: plA, fundId: "f1", bounds: boundsA, dollarDecimals: 0, isCash: false, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            PLChartView(points: plA, fundId: "f1", bounds: boundsA, dollarDecimals: 2, isCash: false, dataVersion: "f1#1"),
            PLChartView(points: plA, fundId: "f1", bounds: boundsA, dollarDecimals: 2, isCash: true, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            PLChartView(points: nil, fundId: "f1", dataVersion: "f1#1"),
            PLChartView(points: [], fundId: "f1", dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            PLChartView(points: plA, fundId: "f1", dataVersion: nil),
            PLChartView(points: plB, fundId: "f1", dataVersion: nil)
        )

        // 4. APYChartView
        let apyA = [APYPoint(id: "2026-01-01", date: "2026-01-01", realizedAPY: 0.10, liquidAPY: 0.20)]
        let apyB = [APYPoint(id: "2026-01-01", date: "2026-01-01", realizedAPY: 0.50, liquidAPY: 0.60)]
        XCTAssertEqual(
            APYChartView(points: apyA, fundId: "f1", bounds: boundsA, isCash: false, dataVersion: "f1#1"),
            APYChartView(points: apyB, fundId: "f1", bounds: boundsA, isCash: false, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            APYChartView(points: apyA, fundId: "f1", bounds: boundsA, isCash: false, dataVersion: "f1#1"),
            APYChartView(points: apyA, fundId: "f1", bounds: boundsB, isCash: false, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            APYChartView(points: apyA, fundId: "f1", bounds: boundsA, isCash: false, dataVersion: "f1#1"),
            APYChartView(points: apyA, fundId: "f1", bounds: boundsA, isCash: true, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            APYChartView(points: nil, fundId: "f1", dataVersion: "f1#1"),
            APYChartView(points: [], fundId: "f1", dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            APYChartView(points: apyA, fundId: "f1", dataVersion: nil),
            APYChartView(points: apyB, fundId: "f1", dataVersion: nil)
        )

        // 5. CapturedProfitChartView
        let profitA = [ProfitPoint(id: "2026-01-01", date: "2026-01-01", cumDividend: 10, cumInterest: 5, cumExtracted: 20)]
        let profitB = [ProfitPoint(id: "2026-01-01", date: "2026-01-01", cumDividend: 99, cumInterest: 5, cumExtracted: 20)]
        XCTAssertEqual(
            CapturedProfitChartView(points: profitA, dollarDecimals: 2, dataVersion: "f1#1"),
            CapturedProfitChartView(points: profitB, dollarDecimals: 2, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            CapturedProfitChartView(points: profitA, dollarDecimals: 2, dataVersion: "f1#1"),
            CapturedProfitChartView(points: profitA, dollarDecimals: 0, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            CapturedProfitChartView(points: nil, dollarDecimals: 2, dataVersion: "f1#1"),
            CapturedProfitChartView(points: [], dollarDecimals: 2, dataVersion: "f1#1")
        )
        XCTAssertNotEqual(
            CapturedProfitChartView(points: profitA, dollarDecimals: 2, dataVersion: nil),
            CapturedProfitChartView(points: profitB, dollarDecimals: 2, dataVersion: nil)
        )
    }

    @MainActor
    func testDerivativesChartViewsVersionedEquatableAndUnversionedFallback() {
        let derivA = [makeDerivativesPoint(date: "2026-01-01", avgEntry: 100, liqPrice: 50, position: 1, leverage: 2, liquidPL: 100)]
        let derivB = [makeDerivativesPoint(date: "2026-01-01", avgEntry: 999, liqPrice: 50, position: 1, leverage: 4, liquidPL: 900)]
        let boundsA = ChartBounds(yMin: 0, yMax: 500)
        let boundsB = ChartBounds(yMin: 0, yMax: 1_000)

        // 1. DerivativesPLChart
        XCTAssertEqual(
            DerivativesPLChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesPLChart(points: derivB, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesPLChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesPLChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#2")
        )
        XCTAssertNotEqual(
            DerivativesPLChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesPLChart(points: derivA, fundId: "d1", bounds: boundsB, dollarDecimals: 2, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesPLChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesPLChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 0, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesPLChart(points: derivA, fundId: "d1", dataVersion: nil),
            DerivativesPLChart(points: derivB, fundId: "d1", dataVersion: nil)
        )

        // 2. DerivativesAPYChart
        XCTAssertEqual(
            DerivativesAPYChart(points: derivA, fundId: "d1", bounds: boundsA, dataVersion: "d1#1"),
            DerivativesAPYChart(points: derivB, fundId: "d1", bounds: boundsA, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesAPYChart(points: derivA, fundId: "d1", bounds: boundsA, dataVersion: "d1#1"),
            DerivativesAPYChart(points: derivA, fundId: "d1", bounds: boundsB, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesAPYChart(points: derivA, fundId: "d1", dataVersion: nil),
            DerivativesAPYChart(points: derivB, fundId: "d1", dataVersion: nil)
        )

        // 3. DerivativesValueChart
        XCTAssertEqual(
            DerivativesValueChart(points: derivA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesValueChart(points: derivB, dollarDecimals: 2, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesValueChart(points: derivA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesValueChart(points: derivA, dollarDecimals: 0, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesValueChart(points: derivA, dollarDecimals: 2, dataVersion: nil),
            DerivativesValueChart(points: derivB, dollarDecimals: 2, dataVersion: nil)
        )

        // 4. DerivativesPriceChart
        XCTAssertEqual(
            DerivativesPriceChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesPriceChart(points: derivB, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesPriceChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesPriceChart(points: derivA, fundId: "d1", bounds: boundsB, dollarDecimals: 2, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesPriceChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesPriceChart(points: derivA, fundId: "d1", bounds: boundsA, dollarDecimals: 0, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesPriceChart(points: derivA, fundId: "d1", dataVersion: nil),
            DerivativesPriceChart(points: derivB, fundId: "d1", dataVersion: nil)
        )

        // 5. DerivativesMarginChart
        XCTAssertEqual(
            DerivativesMarginChart(points: derivA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesMarginChart(points: derivB, dollarDecimals: 2, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesMarginChart(points: derivA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesMarginChart(points: derivA, dollarDecimals: 0, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesMarginChart(points: derivA, dollarDecimals: 2, dataVersion: nil),
            DerivativesMarginChart(points: derivB, dollarDecimals: 2, dataVersion: nil)
        )

        // 6. DerivativesCapturedProfitChart
        XCTAssertEqual(
            DerivativesCapturedProfitChart(points: derivA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesCapturedProfitChart(points: derivB, dollarDecimals: 2, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesCapturedProfitChart(points: derivA, dollarDecimals: 2, dataVersion: "d1#1"),
            DerivativesCapturedProfitChart(points: derivA, dollarDecimals: 0, dataVersion: "d1#1")
        )
        XCTAssertNotEqual(
            DerivativesCapturedProfitChart(points: derivA, dollarDecimals: 2, dataVersion: nil),
            DerivativesCapturedProfitChart(points: derivB, dollarDecimals: 2, dataVersion: nil)
        )
    }

    @MainActor
    func testVersionedChartEqualityStaysO1OnTwoThousandPointSeries() {
        let count = 2_000
        let plSeriesA: [PLPoint] = (0..<count).map { i in
            let date = String(format: "2025-%02d-%02d", (i / 28) % 12 + 1, (i % 28) + 1)
            return PLPoint(id: "\(date)-\(i)", date: date, realized: Double(i), liquid: Double(i) * 1.1)
        }
        var plSeriesB = plSeriesA
        plSeriesB[count - 1] = PLPoint(
            id: plSeriesA[count - 1].id,
            date: plSeriesA[count - 1].date,
            realized: 999_999,
            liquid: 999_999
        )

        let derivSeriesA: [DerivativesChartPoint] = (0..<count).map { i in
            let date = String(format: "2025-%02d-%02d", (i / 28) % 12 + 1, (i % 28) + 1)
            return makeDerivativesPoint(date: date, avgEntry: 100 + Double(i), liqPrice: 50, position: 1, leverage: 2)
        }
        var derivSeriesB = derivSeriesA
        derivSeriesB[count - 1] = makeDerivativesPoint(
            date: derivSeriesA[count - 1].date,
            avgEntry: 999_999,
            liqPrice: 50,
            position: 1,
            leverage: 2
        )

        let spotLHS = PLChartView(points: plSeriesA, fundId: "f1", bounds: nil, dollarDecimals: 2, isCash: false, dataVersion: "f1#42")
        let spotRHS = PLChartView(points: plSeriesB, fundId: "f1", bounds: nil, dollarDecimals: 2, isCash: false, dataVersion: "f1#42")
        let derivLHS = DerivativesPriceChart(points: derivSeriesA, fundId: "d1", bounds: nil, dollarDecimals: 2, dataVersion: "d1#42")
        let derivRHS = DerivativesPriceChart(points: derivSeriesB, fundId: "d1", bounds: nil, dollarDecimals: 2, dataVersion: "d1#42")

        // O(1) versioned equality ignores differing tail point without scanning the 2,000-element arrays.
        let elapsed = ContinuousClock().measure {
            for _ in 0..<1_000 {
                XCTAssertTrue(spotLHS == spotRHS)
                XCTAssertTrue(derivLHS == derivRHS)
            }
        }
        XCTAssertLessThan(elapsed, .milliseconds(500), "1,000 versioned equality checks on 2,000-point series must remain O(1)")

        // Unversioned fallback still detects the single differing tail element at index 1,999.
        let unversionedSpotLHS = PLChartView(points: plSeriesA, fundId: "f1", dataVersion: nil)
        let unversionedSpotRHS = PLChartView(points: plSeriesB, fundId: "f1", dataVersion: nil)
        XCTAssertFalse(unversionedSpotLHS == unversionedSpotRHS)

        let unversionedDerivLHS = DerivativesPriceChart(points: derivSeriesA, fundId: "d1", dataVersion: nil)
        let unversionedDerivRHS = DerivativesPriceChart(points: derivSeriesB, fundId: "d1", dataVersion: nil)
        XCTAssertFalse(unversionedDerivLHS == unversionedDerivRHS)
    }

    // MARK: - Helpers

    private func assertNoStoredClosuresOrAnyView(
        in value: Any,
        viewName: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for child in Mirror(reflecting: value).children {
            let typeName = String(describing: type(of: child.value))
            XCTAssertFalse(
                typeName.contains("->"),
                "\(viewName) must not store closure properties; found \(child.label ?? "unknown"): \(typeName)",
                file: file,
                line: line
            )
            XCTAssertFalse(
                typeName.contains("AnyView"),
                "\(viewName) must not store AnyView properties; found \(child.label ?? "unknown"): \(typeName)",
                file: file,
                line: line
            )
        }
    }

    private func makeAllocationSummary(
        platform: String,
        ticker: String,
        value: Double,
        category: FundCategory,
        marginAvailable: Double? = nil,
        marginBorrowed: Double? = nil
    ) -> FundSummary {
        let entry = FundEntry(
            date: "2026-01-01",
            value: value,
            action: .HOLD,
            fund_size: value,
            margin_available: marginAvailable,
            margin_borrowed: marginBorrowed
        )
        let fund = FundData(
            platform: platform,
            ticker: ticker,
            config: FundConfig(fund_type: .stock, status: .active, category: category),
            entries: [entry]
        )
        return FundSummary(fund, asOfDate: "2026-01-15")
    }

    private func assertNoHoverState(in view: Any, viewName: String, file: StaticString = #filePath, line: UInt = #line) {
        let hoverChildren = Mirror(reflecting: view).children
            .compactMap(\.label)
            .filter { $0.localizedCaseInsensitiveContains("hover") }
        XCTAssertTrue(
            hoverChildren.isEmpty,
            "\(viewName) must not hoist hover state; found: \(hoverChildren)",
            file: file,
            line: line
        )
    }

    private func makeDerivativesPoint(
        date: String,
        avgEntry: Double,
        liqPrice: Double,
        position: Double,
        leverage: Double,
        liquidPL: Double = 150,
        capturedProfit: Double = 50,
        liquidAPY: Double = 0.2,
        realizedAPY: Double = 0.1
    ) -> DerivativesChartPoint {
        DerivativesChartPoint(
            id: date,
            date: date,
            costBasis: 1000,
            positionValue: 1100,
            avgEntry: avgEntry,
            liqPrice: liqPrice,
            position: position,
            marginBalance: 2000,
            marginLocked: 500,
            leverage: leverage,
            capturedProfit: capturedProfit,
            liquidPL: liquidPL,
            realizedAPY: realizedAPY,
            liquidAPY: liquidAPY,
            sumRealized: 50,
            sumFunding: 0,
            sumInterest: 0,
            sumRebates: 0,
            sumFees: 0
        )
    }

    private func makePortfolioPoint(
        date: String,
        marginAccess: Double,
        marginBorrowed: Double,
        perFundValues: [String: Double] = [:],
        sortedTickers: [String] = [],
        alignedFundValues: [Double] = [],
        cumulativeFundTops: [Double] = [],
        cumulativeFundTopsTickers: [String] = []
    ) -> PortfolioTimeSeriesPoint {
        PortfolioTimeSeriesPoint(
            id: date,
            date: date,
            parsedDate: parseISODate(date),
            realizedAPY: 0.05,
            liquidAPY: 0.10,
            realized: 100,
            unrealized: 200,
            liquid: 300,
            totalValue: 10_000,
            totalInvested: 9_000,
            totalFundSize: 10_500,
            cashBalance: 500,
            assetValue: 10_000,
            marginAccess: marginAccess,
            marginBorrowed: marginBorrowed,
            perFundValues: perFundValues,
            sortedTickers: sortedTickers,
            alignedFundValues: alignedFundValues,
            cumulativeFundTops: cumulativeFundTops,
            cumulativeFundTopsTickers: cumulativeFundTopsTickers
        )
    }
}

@MainActor @Observable
private final class CardGridRenderHarnessModel {
    var unrelatedToggle = false
    var dataVersion = "dash:1:all"
    var summaries: [FundSummary] = []
}

@MainActor
private final class RenderProbeCounter {
    var parentBodyCount = 0
    var chartBodyCount = 0
    var sliceComputationCount = 0
}

private struct TrackedAllocationChartProbe: View, Equatable {
    let summaries: [FundSummary]
    let dataVersion: String?
    let counter: RenderProbeCounter

    nonisolated static func == (lhs: TrackedAllocationChartProbe, rhs: TrackedAllocationChartProbe) -> Bool {
        guard lhs.dataVersion == rhs.dataVersion else { return false }
        if lhs.dataVersion != nil {
            return lhs.summaries.count == rhs.summaries.count
        }
        return FundAllocationChart.makeSlices(from: lhs.summaries) == FundAllocationChart.makeSlices(from: rhs.summaries)
    }

    var body: some View {
        counter.chartBodyCount += 1
        counter.sliceComputationCount += 1
        let slices = FundAllocationChart.makeSlices(from: summaries)
        return Text("Slices: \(slices.count)")
    }
}

private struct CardGridRenderHarnessView: View {
    let model: CardGridRenderHarnessModel
    let counter: RenderProbeCounter

    var body: some View {
        counter.parentBodyCount += 1
        return VStack {
            Text(model.unrelatedToggle ? "On" : "Off")
            CardGrid(minimumWidth: 260, spacing: 10) {
                TrackedAllocationChartProbe(
                    summaries: model.summaries,
                    dataVersion: model.dataVersion,
                    counter: counter
                )
            }
        }
    }
}

@MainActor @Observable
private final class WarmPlatformSwitchHarnessModel {
    let revision = 1
    let availablePlatforms = ["coinbase", "robinhood"]
    let summariesByPlatform: [String: [FundSummary]]
    var selectedPlatform: String
    var unrelatedToggle = false

    init(summariesByPlatform: [String: [FundSummary]], selectedPlatform: String) {
        self.summariesByPlatform = summariesByPlatform
        self.selectedPlatform = selectedPlatform
    }
}

@MainActor
private final class WarmSwitchRenderRecorder {
    var chartBodyCount = 0
    var lastFundLabels: [String] = []
    var lastPlatformLabels: [String] = []
    var lastMarginStats = PortfolioAllocationChart.MarginStats(available: 0, borrowed: 0)
}

private struct WarmSwitchAllocationProbe: View, Equatable {
    let summaries: [FundSummary]
    let dataVersion: String?
    let recorder: WarmSwitchRenderRecorder

    nonisolated static func == (lhs: WarmSwitchAllocationProbe, rhs: WarmSwitchAllocationProbe) -> Bool {
        guard lhs.dataVersion == rhs.dataVersion else { return false }
        if lhs.dataVersion != nil {
            return lhs.summaries.count == rhs.summaries.count
        }
        return FundAllocationChart.makeSlices(from: lhs.summaries) == FundAllocationChart.makeSlices(from: rhs.summaries)
            && PlatformAllocationChart.makeSlices(from: lhs.summaries) == PlatformAllocationChart.makeSlices(from: rhs.summaries)
            && PortfolioAllocationChart.makeMarginStats(from: lhs.summaries) == PortfolioAllocationChart.makeMarginStats(from: rhs.summaries)
    }

    var body: some View {
        recorder.chartBodyCount += 1
        let fundSlices = FundAllocationChart.makeSlices(from: summaries)
        let platformSlices = PlatformAllocationChart.makeSlices(from: summaries)
        let marginStats = PortfolioAllocationChart.makeMarginStats(from: summaries)
        recorder.lastFundLabels = fundSlices.map(\.label)
        recorder.lastPlatformLabels = platformSlices.map(\.label)
        recorder.lastMarginStats = marginStats
        return Text("\(fundSlices.map(\.label).joined(separator: ","))")
    }
}

private struct WarmPlatformSwitchHarnessView: View {
    let model: WarmPlatformSwitchHarnessModel
    let recorder: WarmSwitchRenderRecorder
    @State private var publishedActiveSummaries = DashboardView.PublishedActiveSummaries()

    private var dashboardScope: DashboardScope {
        DashboardScope(
            revision: model.revision,
            platform: model.selectedPlatform,
            availablePlatforms: model.availablePlatforms
        )
    }

    var body: some View {
        VStack {
            Text("\(dashboardScope.versionToken):\(model.unrelatedToggle ? "On" : "Off")")
            if !publishedActiveSummaries.summaries.isEmpty {
                CardGrid(minimumWidth: 260, spacing: 10) {
                    WarmSwitchAllocationProbe(
                        summaries: publishedActiveSummaries.summaries,
                        dataVersion: publishedActiveSummaries.dataVersion,
                        recorder: recorder
                    )
                }
            }
        }
        .onChange(of: dashboardScope, initial: true) { _, scope in
            let nextSummaries = scope.platform.flatMap { model.summariesByPlatform[$0] } ?? []
            publishedActiveSummaries.update(summaries: nextSummaries, for: scope)
        }
    }
}

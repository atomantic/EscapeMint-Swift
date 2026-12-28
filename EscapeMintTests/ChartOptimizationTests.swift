import XCTest
import SwiftUI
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

        // 3. apyEntries matches inline daysBetween computation
        let firstDate = expectedSampled.first?.date ?? ""
        XCTAssertEqual(prepared.apyEntries.count, expectedSampled.count)
        for (actual, e) in zip(prepared.apyEntries, expectedSampled) {
            let daysElapsed = daysBetween(firstDate, e.date)
            let yearsElapsed = Double(daysElapsed) / FundMath.daysPerYear
            let unrealized = e.unrealized
            let realized = e.realized
            let liquid = (e.equity + e.cash) - initialCash

            let expectedLiquidAPY = yearsElapsed > 0 && initialCash > 0 ? liquid / initialCash / yearsElapsed : 0
            let expectedRealizedAPY = yearsElapsed > 0 && initialCash > 0 ? realized / initialCash / yearsElapsed : 0
            let expectedUnrealizedAPY = yearsElapsed > 0 && initialCash > 0 ? unrealized / initialCash / yearsElapsed : 0

            XCTAssertEqual(actual.date, e.date)
            XCTAssertEqual(actual.liquidAPY, expectedLiquidAPY, accuracy: 1e-12)
            XCTAssertEqual(actual.realizedAPY, expectedRealizedAPY, accuracy: 1e-12)
            XCTAssertEqual(actual.unrealizedAPY, expectedUnrealizedAPY, accuracy: 1e-12)
        }

        // 4. Negative flags match inline scans
        let expectedHasNegativeGain = expectedSampled.contains { $0.liquidPnL < 0 || $0.unrealized < 0 || $0.realized < 0 }
        let expectedHasNegativeAPY = prepared.apyEntries.contains { $0.liquidAPY < 0 || $0.unrealizedAPY < 0 || $0.realizedAPY < 0 }
        XCTAssertEqual(prepared.hasNegativeGain, expectedHasNegativeGain)
        XCTAssertEqual(prepared.hasNegativeAPY, expectedHasNegativeAPY)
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
        let yearsElapsed = Double(daysBetween("2024-01-01", "2025-01-01")) / FundMath.daysPerYear
        let expectedLossAPY = -300.0 / 10_000.0 / yearsElapsed
        XCTAssertEqual(lastAPY.realizedAPY, expectedLossAPY, accuracy: 1e-12)
        XCTAssertEqual(lastAPY.liquidAPY, expectedLossAPY, accuracy: 1e-12)
        XCTAssertEqual(lastAPY.unrealizedAPY, 0, accuracy: 1e-12)
        XCTAssertTrue(prepared.hasNegativeGain)
        XCTAssertTrue(prepared.hasNegativeAPY)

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

    func testAPYChartMetadataMatchesInlineLogic() {
        let points = [
            APYPoint(id: "2024-01-01", date: "2024-01-01", realizedAPY: 0.0, liquidAPY: 0.10),
            APYPoint(id: "2024-02-01", date: "2024-02-01", realizedAPY: -0.05, liquidAPY: 0.20),
            APYPoint(id: "2024-03-01", date: "2024-03-01", realizedAPY: 0.15, liquidAPY: 3.50),
        ]

        // Auto bounds when user bounds are nil
        let autoMeta = APYChartMetadata(points: points, bounds: nil)
        let allValues = points.flatMap { [$0.realizedAPY, $0.liquidAPY] }
        let expectedAuto = apyAutoBounds(allValues)
        XCTAssertTrue(autoMeta.hasNegative)
        XCTAssertEqual(autoMeta.effectiveBounds, expectedAuto)
        XCTAssertEqual(autoMeta.domain, chartYDomain(expectedAuto, points: allValues))

        // Explicit user bounds override auto bounds
        let customBounds = ChartBounds(yMin: -0.5, yMax: 0.8)
        let customMeta = APYChartMetadata(points: points, bounds: customBounds)
        XCTAssertEqual(customMeta.effectiveBounds, customBounds)
        XCTAssertEqual(customMeta.domain, -0.5...0.8)
    }

    func testPLChartMetadataMatchesInlineLogic() {
        let points = [
            PLPoint(id: "2024-01-01", date: "2024-01-01", realized: 100, liquid: -50),
            PLPoint(id: "2024-02-01", date: "2024-02-01", realized: 200, liquid: 400),
        ]

        let meta = PLChartMetadata(points: points, bounds: nil)
        XCTAssertTrue(meta.hasNegative)
        XCTAssertEqual(meta.domain, -50.0...400.0)

        let customMeta = PLChartMetadata(points: points, bounds: ChartBounds(yMin: -100, yMax: 500))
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

    // MARK: - Regression Tests: No Hoisted Hover State or Eager Config Writes

    @MainActor
    func testParentChartViewsDoNotHoistHoverState() {
        let emptyPrepared = BacktestPreparedData(entries: [], initialCash: 10_000)

        assertNoHoverState(in: BacktestView(), viewName: "BacktestView")
        assertNoHoverState(in: BacktestChartsGrid(prepared: emptyPrepared), viewName: "BacktestChartsGrid")

        assertNoHoverState(in: ValueChartView(entries: [], config: FundConfig(), fundId: "f", version: 1), viewName: "ValueChartView")
        assertNoHoverState(in: PLChartView(entries: [], config: FundConfig(), fundId: "f", version: 1), viewName: "PLChartView")
        assertNoHoverState(in: APYChartView(entries: [], config: FundConfig(), fundId: "f", version: 1), viewName: "APYChartView")
        assertNoHoverState(in: CapturedProfitChartView(entries: [], config: FundConfig(), fundId: "f", version: 1), viewName: "CapturedProfitChartView")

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

    // MARK: - Helpers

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
        marginBorrowed: Double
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
            perFundValues: [:],
            sortedTickers: []
        )
    }
}

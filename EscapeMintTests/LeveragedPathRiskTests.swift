import XCTest
import os
@testable import EscapeMint

final class LeveragedPathRiskTests: XCTestCase {

    private func resourceURL(_ name: String) -> URL {
        URL(filePath: #filePath, directoryHint: .notDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "EscapeMint/Resources/\(name)", directoryHint: .notDirectory)
    }

    private func loadWeekly(_ name: String) throws -> HistoricalData {
        let url = resourceURL(name)
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(HistoricalData.self, from: data)
    }

    private func stockConfig() -> FundConfig {
        FundConfig(
            fund_type: .stock, status: .active,
            target_apy: 0.10, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.25, min_profit_usd: 100,
            manage_cash: true, margin_enabled: false, accumulate: true
        )
    }

    private func buyState(gainPct: Double, cash: Double = 5000) -> FundState {
        let cost = 1000.0
        let value = cost * (1 + gainPct)
        return FundState(
            cashAvailableUsd: cash,
            expectedTargetUsd: 500,
            actualValueUsd: value,
            startInputUsd: cost,
            gainUsd: value - cost,
            gainPct: gainPct,
            targetDiffUsd: value - 500,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )
    }

    // MARK: - Defaults stay off

    func testLegacyFundConfigLeavesFallbackOff() throws {
        let json = #"{"fund_type":"stock","status":"active","__ticker":"tqqq","margin_enabled":false}"#
        let config = try JSONDecoder().decode(FundConfig.self, from: Data(json.utf8))
        XCTAssertNil(config.fallback_enabled)
        XCTAssertFalse(config.fallbackEnabled)
        XCTAssertEqual(config.fallbackDrawdownThreshold, 0.60, accuracy: 0.0001)
        XCTAssertEqual(config.fallbackMADays, 200)
        let encoded = try JSONEncoder().encode(config)
        let again = try JSONDecoder().decode(FundConfig.self, from: encoded)
        XCTAssertNil(again.fallback_enabled)
        XCTAssertFalse(again.fallbackEnabled)
    }

    func testDisabledFallbackDoesNotChangeTheBuy() {
        var config = stockConfig()
        config.fallback_enabled = false
        let state = buyState(gainPct: -0.80)
        let plain = computeRecommendation(config: config, state: state)
        let routed = computeRecommendation(
            config: config,
            state: state,
            fallback: FallbackContext(
                routeTicker: "QQQ",
                leveragedPrices: [100, 20],
                underlyingCloses: [100, 50],
                movingAverageBars: 2,
                costBasisDrawdown: 0.80
            )
        )
        XCTAssertEqual(plain?.action, .BUY)
        XCTAssertEqual(routed?.action, .BUY)
        XCTAssertEqual(plain?.amount ?? -1, routed?.amount ?? -2, accuracy: 0.001)
        XCTAssertNil(routed?.routeTicker)
        XCTAssertEqual(plain?.reasoning, routed?.reasoning)
        XCTAssertEqual(routed?.amount ?? 0, 200, accuracy: 0.01)
    }

    func testEnabledFallbackRoutesTheSameDollarsToTheOneXFund() {
        var config = stockConfig()
        config.fallback_enabled = true
        config.fallback_ticker = "qqq"
        config.fallback_drawdown = 0.60
        config.fallback_ma_days = 200
        let state = buyState(gainPct: -0.10)
        let underlying = Array(repeating: 100.0, count: 200) + [70.0]
        let leveraged = Array(repeating: 100.0, count: underlying.count)
        let rec = computeRecommendation(
            config: config,
            state: state,
            fallback: FallbackContext(
                routeTicker: "QQQ",
                leveragedPrices: leveraged,
                underlyingCloses: underlying,
                movingAverageBars: 200,
                costBasisDrawdown: 0
            )
        )
        XCTAssertEqual(rec?.action, .BUY)
        XCTAssertEqual(rec?.amount ?? 0, 150, accuracy: 0.01)
        XCTAssertEqual(rec?.routeTicker, "QQQ")
        XCTAssertTrue(rec?.reasoning.contains("QQQ") == true)
        XCTAssertTrue(rec?.reasoning.contains("margin") == true)
    }

    func testFallbackDoesNotRedirectASell() {
        var config = stockConfig()
        config.fallback_enabled = true
        config.min_profit_usd = 10
        config.target_apy = 0.01
        let state = FundState(
            cashAvailableUsd: 5000,
            expectedTargetUsd: 100,
            actualValueUsd: 2000,
            startInputUsd: 1000,
            gainUsd: 1000,
            gainPct: 1,
            targetDiffUsd: 1900,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )
        let rec = computeRecommendation(
            config: config,
            state: state,
            fallback: FallbackContext(
                routeTicker: "QQQ",
                leveragedPrices: [100, 10],
                underlyingCloses: [100, 10],
                movingAverageBars: 2,
                costBasisDrawdown: 0.9
            )
        )
        XCTAssertEqual(rec?.action, .SELL)
        XCTAssertNil(rec?.routeTicker)
    }

    func testScaledBuyLimitMatchesComputeLimit() {
        let samples: [(Double, Double, Double)] = [
            (0, 0, 0),
            (1000, 50, 0.05),
            (1000, -100, -0.10),
            (1000, -400, -0.40),
        ]
        for sample in samples {
            let config = FundConfig(
                fund_type: .stock,
                input_min_usd: 100, input_mid_usd: 200, input_max_usd: 400,
                max_at_pct: -0.25
            )
            let state = FundState(
                actualValueUsd: sample.0 + sample.1,
                startInputUsd: sample.0,
                gainUsd: sample.1,
                gainPct: sample.2
            )
            XCTAssertEqual(
                scaledBuyLimit(
                    costBasis: sample.0, gain: sample.1, gainPct: sample.2,
                    minBuy: 100, midBuy: 200, maxBuy: 400, maxAtLoss: -0.25
                ),
                computeLimit(config: config, state: state),
                accuracy: 0.0001
            )
        }
    }

    // MARK: - Route

    func testMovingAverageBarsConvertWeeklySamples() {
        XCTAssertEqual(fallbackMovingAverageBars(days: 200, cadence: .daily), 200)
        XCTAssertEqual(fallbackMovingAverageBars(days: 200, cadence: .weekly), 40)
        XCTAssertEqual(fallbackMovingAverageBars(days: 0, cadence: .weekly), 1)
    }

    func testPythonOrdinalMatchesKnownDates() {
        XCTAssertEqual(pythonDateOrdinal("1999-03-10"), 729823)
        XCTAssertEqual(pythonDateOrdinal("2000-02-29"), 730179)
        XCTAssertEqual(pythonDateOrdinal("2012-12-31"), 734868)
    }

    func testRouteFollowsTheMovingAverageAndResetsWhenTheTrendRecovers() {
        let dip = Array(repeating: 100.0, count: 200) + Array(repeating: 70.0, count: 30) + Array(repeating: 130.0, count: 80)
        let flat = Array(repeating: 100.0, count: dip.count)
        let points = fallbackRoutePoints(
            rule: FallbackRule(enabled: true, drawdownThreshold: 0.60, movingAverageBars: 200),
            leveragedPrices: flat,
            underlyingCloses: dip
        )
        XCTAssertEqual(points.count, dip.count)
        let dipRoutes = points.enumerated().filter { dip[$0.offset] == 70 }.map(\.element.route)
        XCTAssertFalse(dipRoutes.isEmpty)
        XCTAssertTrue(dipRoutes.allSatisfy { $0 == .underlying })
        XCTAssertEqual(points.last?.route, .leveraged)
    }

    func testDeepDrawdownRoutesToTheOneXFundWhileTheTrendIsStillUp() {
        let underlying = (0..<250).map { 100.0 + Double($0) }
        var leveraged = Array(repeating: 100.0, count: 249)
        leveraged.append(30)
        let rule = FallbackRule(enabled: true, drawdownThreshold: 0.60, movingAverageBars: 200)
        let points = fallbackRoutePoints(rule: rule, leveragedPrices: leveraged, underlyingCloses: underlying)
        XCTAssertEqual(points[points.count - 2].route, .leveraged)
        XCTAssertEqual(points.last?.route, .underlying)
        XCTAssertGreaterThan(points.last?.drawdown ?? 0, 0.60)

        var looser = rule
        looser.drawdownThreshold = 0.80
        let held = fallbackRoutePoints(rule: looser, leveragedPrices: leveraged, underlyingCloses: underlying)
        XCTAssertEqual(held.last?.route, .leveraged)

        var off = rule
        off.enabled = false
        let unchanged = fallbackRoutePoints(rule: off, leveragedPrices: leveraged, underlyingCloses: underlying)
        XCTAssertTrue(unchanged.allSatisfy { $0.route == .leveraged })
    }

    func testSuggestedPairs() {
        XCTAssertEqual(LeveragedPairs.suggestedUnderlying(for: "TQQQ"), "qqq")
        XCTAssertEqual(LeveragedPairs.suggestedUnderlying(for: "soxl"), "soxx")
        XCTAssertEqual(LeveragedPairs.suggestedUnderlying(for: "SPXL"), "spy")
        XCTAssertNil(LeveragedPairs.suggestedUnderlying(for: "VTI"))
    }

    // MARK: - Wipeout

    func testSingleDayCrashApproximatelyWipesTheThreeXFund() {
        let thirtyThree = syntheticLeveragedPrices(underlying: [100, 67])
        XCTAssertEqual(thirtyThree.count, 2)
        let remaining = thirtyThree[1] / thirtyThree[0]
        XCTAssertLessThan(remaining, 0.02, "A 33% index day should leave about \(remaining) of the 3x fund")
        XCTAssertGreaterThan(remaining, 0)

        let oneThird = syntheticLeveragedPrices(underlying: [100, 100 * (1 - 1.0 / 3.0), 140])
        XCTAssertEqual(oneThird[1], 0, accuracy: 1e-9)
        XCTAssertEqual(oneThird[2], 0, accuracy: 1e-9, "A wiped fund does not resurrect")
    }

    // MARK: - 1999–2012

    func testBundledWeeklyPairsMatchTheExistingGrid() throws {
        let vti = try loadWeekly("vti-weekly.json")
        for name in ["qqq-weekly.json", "soxx-weekly.json", "soxl-weekly.json"] {
            let series = try loadWeekly(name)
            XCTAssertEqual(series.prices.count, 261, name)
            XCTAssertEqual(series.dataPoints, series.prices.count, name)
            XCTAssertEqual(series.prices.first?.date, vti.prices.first?.date, name)
            XCTAssertEqual(series.prices.last?.date, vti.prices.last?.date, name)
            XCTAssertEqual(series.startDate, "2021-01-27", name)
            XCTAssertEqual(series.endDate, "2026-01-21", name)
            XCTAssertTrue(series.source?.contains("Yahoo Finance") == true, name)
            XCTAssertGreaterThan(series.prices.first?.value ?? 0, 0, name)
            let dates = series.prices.map(\.date)
            XCTAssertEqual(dates, vti.prices.map(\.date), name)
        }
        XCTAssertNil(vti.source)
        XCTAssertEqual(try loadWeekly("qqq-weekly.json").ticker, "QQQ")
        XCTAssertEqual(try loadWeekly("soxx-weekly.json").ticker, "SOXX")
        XCTAssertEqual(try loadWeekly("soxl-weekly.json").ticker, "SOXL")
    }

    func testQQQWeeklySeriesRunsInTheBacktest() throws {
        let qqq = try loadWeekly("qqq-weekly.json")
        var config = BacktestConfig()
        config.spxlPct = 0
        config.vtiPct = 0
        config.brgnxPct = 0
        config.tqqqPct = 0
        config.btcPct = 0
        config.gldPct = 0
        config.slvPct = 0
        config.soxxPct = 0
        config.soxlPct = 0
        config.qqqPct = 1
        let result = runBacktest(config: config, historicalData: ["QQQ": qqq])
        XCTAssertNotNil(result)
        XCTAssertGreaterThan(result?.finalValue ?? 0, 0)
        XCTAssertGreaterThan(result?.totalBuys ?? 0, 0)
    }

    func testNasdaqAndSemiconductorPathsPreserveMoreWithTheFallback() throws {
        let library = try XCTUnwrap(loadPathRiskLibrary(from: resourceURL("path-risk-daily.json")))
        XCTAssertTrue(library.source.contains("Yahoo Finance"))
        XCTAssertEqual(library.assumptions.leverage, 3, accuracy: 0.0001)
        XCTAssertEqual(library.assumptions.annualExpense, 0.009, accuracy: 0.0000001)
        XCTAssertEqual(library.assumptions.drawdownThreshold, 0.60, accuracy: 0.0001)
        XCTAssertEqual(library.assumptions.movingAverageBars, 200)
        XCTAssertEqual(library.assumptions.initialCash, 10_000, accuracy: 0.01)
        XCTAssertEqual(library.assumptions.weeklyDeposit, 400, accuracy: 0.01)

        let nasdaq = try XCTUnwrap(library.scenarios.first { $0.id == "nasdaq-1999-2012" })
        let semis = try XCTUnwrap(library.scenarios.first { $0.id == "semiconductor-1999-2012" })
        let nasdaqResult = try XCTUnwrap(compareLeveragedPath(bars: nasdaq.bars, assumptions: library.assumptions))
        let semiResult = try XCTUnwrap(compareLeveragedPath(bars: semis.bars, assumptions: library.assumptions))

        assertScenario("Nasdaq-100 1999-2012", nasdaqResult, finalMultiple: 1.0, troughMultiple: 2.0, benchmarkBeatsFallback: false)
        assertScenario("Semiconductors 1999-2012", semiResult, finalMultiple: 1.5, troughMultiple: 2.0, benchmarkBeatsFallback: true)
    }

    func testBenchmarkUsesUnderlyingRoutingAndSkipsZeroPriceBars() throws {
        let assumptions = PathRiskAssumptions(
            initialCash: 1_000,
            weeklyDeposit: 0,
            buyEveryTradingDays: 1,
            minBuy: 200,
            midBuy: 300,
            maxBuy: 400,
            maxAtLoss: -0.25,
            leverage: 3,
            annualExpense: 0,
            tradingDaysPerYear: 252,
            drawdownThreshold: 0.60,
            movingAverageBars: 200
        )

        let positiveBars = [
            PathRiskBar(date: "2024-01-01", underlying: 100, oneX: 100, benchmark: 100),
            PathRiskBar(date: "2024-01-02", underlying: 100, oneX: 100, benchmark: 100),
            PathRiskBar(date: "2024-01-03", underlying: 100, oneX: 100, benchmark: 200),
        ]
        let positive = try XCTUnwrap(compareLeveragedPath(bars: positiveBars, assumptions: assumptions))
        XCTAssertEqual(positive.leveragedOnly.leveragedBuys, 3)
        XCTAssertEqual(positive.benchmark.leveragedBuys, 0)
        XCTAssertEqual(positive.benchmark.underlyingBuys, 3)
        XCTAssertEqual(positive.benchmark.totalBought, 600, accuracy: 0.01)
        XCTAssertEqual(positive.benchmark.minimumCash, 400, accuracy: 0.01)
        XCTAssertEqual(positive.benchmark.finalValue, 1_400, accuracy: 0.01)

        let barsWithZeroPrice = [
            PathRiskBar(date: "2024-01-01", underlying: 100, oneX: 100, benchmark: 100),
            PathRiskBar(date: "2024-01-02", underlying: 100, oneX: 100, benchmark: 0),
            PathRiskBar(date: "2024-01-03", underlying: 100, oneX: 100, benchmark: 200),
            PathRiskBar(date: "2024-01-04", underlying: 100, oneX: 100, benchmark: 200),
        ]
        let withZero = try XCTUnwrap(compareLeveragedPath(bars: barsWithZeroPrice, assumptions: assumptions))
        XCTAssertEqual(withZero.leveragedOnly.leveragedBuys, 4)
        XCTAssertEqual(withZero.benchmark.leveragedBuys, 0)
        XCTAssertEqual(withZero.benchmark.underlyingBuys, 3)
        XCTAssertEqual(withZero.benchmark.totalBought, 600, accuracy: 0.01)
        XCTAssertEqual(withZero.benchmark.minimumCash, 400, accuracy: 0.01)
        XCTAssertEqual(withZero.benchmark.minimumValue, 800, accuracy: 0.01)
        XCTAssertEqual(withZero.benchmark.finalValue, 1_200, accuracy: 0.01)
        XCTAssertEqual(withZero.benchmark.maxDrawdown, 0.20, accuracy: 0.0001)
        XCTAssertEqual(withZero.benchmark.points.count, 4)
        XCTAssertTrue(withZero.benchmark.points.allSatisfy { $0.value.isFinite })
    }

    func testIntroExplainsWipeoutRiskAndTheFallback() {
        XCTAssertEqual(introSteps.count, 14)
        let step = introSteps.first { $0.title == "3x Funds Can Be Wiped Out" }
        XCTAssertNotNil(step)
        XCTAssertEqual(step?.chartType, .pathRisk)
        let text = step?.content.map { item -> String in
            switch item {
            case .text(let value), .warning(let value), .quote(let value), .bullet(let value), .crossBullet(let value):
                return value
            case .boldLabel(let label, _, let value):
                return label + " " + value
            case .link(let value, let label):
                return value + label
            }
        }.joined(separator: " ") ?? ""
        XCTAssertTrue(text.contains("volatility") || text.localizedCaseInsensitiveContains("decay") || text.contains("not symmetric"))
        XCTAssertTrue(text.contains("33%"))
        XCTAssertTrue(text.contains("QQQ"))
        XCTAssertTrue(text.contains("margin"))
        XCTAssertTrue(text.contains("VTI"))
    }

    // MARK: - Sliding-window & Preloader Regression Tests

    func testFallbackRoutePointsSlidingWindowMatchesTrailingMovingAverageOnNasdaq() throws {
        let library = try XCTUnwrap(loadPathRiskLibrary(from: resourceURL("path-risk-daily.json")))
        let nasdaq = try XCTUnwrap(library.scenarios.first { $0.id == "nasdaq-1999-2012" })
        let bars = nasdaq.bars
        XCTAssertEqual(bars.count, 3_476)

        let underlying = bars.map(\.underlying)
        let leveraged = syntheticLeveragedPrices(
            underlying: underlying,
            leverage: library.assumptions.leverage,
            annualExpense: library.assumptions.annualExpense,
            tradingDaysPerYear: library.assumptions.tradingDaysPerYear
        )
        let rule = FallbackRule(
            enabled: true,
            drawdownThreshold: library.assumptions.drawdownThreshold,
            movingAverageBars: library.assumptions.movingAverageBars
        )

        let points = fallbackRoutePoints(rule: rule, leveragedPrices: leveraged, underlyingCloses: underlying)
        XCTAssertEqual(points.count, bars.count)

        var referencePeak = 0.0
        var referenceTrendIsUp = false
        for index in 0..<bars.count {
            let expectedAvg = trailingMovingAverage(underlying, endIndex: index, length: rule.movingAverageBars)
            let actualAvg = points[index].movingAverage
            if let expectedAvg {
                let unwrappedActual = try XCTUnwrap(actualAvg, "Expected moving average at index \(index)")
                XCTAssertEqual(unwrappedActual, expectedAvg, accuracy: 1e-9, "Mismatch at index \(index)")
            } else {
                XCTAssertNil(actualAvg, "Expected nil moving average at index \(index)")
            }

            let price = leveraged[index]
            let close = underlying[index]
            let above = expectedAvg.map { close >= $0 } ?? false
            if expectedAvg == nil {
                referencePeak = max(referencePeak, price)
            } else if above && !referenceTrendIsUp {
                referencePeak = price
                referenceTrendIsUp = true
            } else if above {
                referencePeak = max(referencePeak, price)
                referenceTrendIsUp = true
            } else {
                referencePeak = max(referencePeak, price)
                referenceTrendIsUp = false
            }
            let expectedDrawdown = referencePeak > 0 ? (referencePeak - price) / referencePeak : 0
            let expectedBelow = expectedAvg.map { close < $0 } ?? false
            let expectedRoute: FallbackRoute = (rule.enabled && (expectedDrawdown >= rule.drawdownThreshold || expectedBelow))
                ? .underlying
                : .leveraged
            XCTAssertEqual(points[index].route, expectedRoute, "Route mismatch at index \(index)")
            XCTAssertEqual(points[index].belowMovingAverage, expectedBelow, "Below-MA mismatch at index \(index)")
        }
    }

    func testFallbackRoutePointsHandlesNonPositiveBarsAndNonFiniteValues() throws {
        let closes = [100.0, 102.0, 104.0, 106.0]
        let nonPositive = fallbackRoutePoints(
            rule: FallbackRule(enabled: true, drawdownThreshold: 0.60, movingAverageBars: 0),
            leveragedPrices: closes,
            underlyingCloses: closes
        )
        XCTAssertEqual(nonPositive.count, closes.count)
        XCTAssertTrue(nonPositive.allSatisfy { $0.movingAverage == nil && !$0.belowMovingAverage })

        let withNonFinite: [Double] = [100, .nan, 110, 120, 130, .infinity, 140, 150, 160]
        let flatLeveraged = Array(repeating: 100.0, count: withNonFinite.count)
        let rule = FallbackRule(enabled: true, drawdownThreshold: 0.60, movingAverageBars: 3)
        let points = fallbackRoutePoints(rule: rule, leveragedPrices: flatLeveraged, underlyingCloses: withNonFinite)
        XCTAssertEqual(points.count, withNonFinite.count)
        for index in withNonFinite.indices {
            let expected = trailingMovingAverage(withNonFinite, endIndex: index, length: 3)
            let actual = points[index].movingAverage
            if let expected {
                let unwrappedActual = try XCTUnwrap(actual, "Expected moving average at index \(index)")
                if expected.isNaN {
                    XCTAssertTrue(unwrappedActual.isNaN, "Expected NaN at index \(index)")
                } else if expected.isInfinite {
                    XCTAssertEqual(unwrappedActual, expected, "Expected infinity at index \(index)")
                } else {
                    XCTAssertEqual(unwrappedActual, expected, accuracy: 1e-9, "Mismatch at index \(index)")
                }
            } else {
                XCTAssertNil(actual, "Expected nil moving average at index \(index)")
            }
        }
    }

    func testCompareLeveragedPathFastFlagsMatchDefaultMetricsAndPoints() throws {
        let library = try XCTUnwrap(loadPathRiskLibrary(from: resourceURL("path-risk-daily.json")))
        let nasdaq = try XCTUnwrap(library.scenarios.first { $0.id == "nasdaq-1999-2012" })
        let bars = nasdaq.bars

        let baseline = try XCTUnwrap(compareLeveragedPath(bars: bars, assumptions: library.assumptions))
        let fast = try XCTUnwrap(compareLeveragedPath(
            bars: bars,
            assumptions: library.assumptions,
            includeIRR: false,
            parseDates: false
        ))

        XCTAssertEqual(fast.leveragedOnly.finalValue, baseline.leveragedOnly.finalValue, accuracy: 1e-9)
        XCTAssertEqual(fast.leveragedOnly.maxDrawdown, baseline.leveragedOnly.maxDrawdown, accuracy: 1e-9)
        XCTAssertEqual(fast.fallback.finalValue, baseline.fallback.finalValue, accuracy: 1e-9)
        XCTAssertEqual(fast.fallback.maxDrawdown, baseline.fallback.maxDrawdown, accuracy: 1e-9)
        XCTAssertEqual(fast.benchmark.finalValue, baseline.benchmark.finalValue, accuracy: 1e-9)
        XCTAssertEqual(fast.benchmark.maxDrawdown, baseline.benchmark.maxDrawdown, accuracy: 1e-9)

        XCTAssertTrue(baseline.leveragedOnly.annualizedIRR.isFinite)
        XCTAssertTrue(fast.leveragedOnly.annualizedIRR.isNaN)
        XCTAssertTrue(fast.fallback.annualizedIRR.isNaN)
        XCTAssertTrue(fast.benchmark.annualizedIRR.isNaN)

        XCTAssertEqual(fast.leveragedOnly.points.count, baseline.leveragedOnly.points.count)
        XCTAssertEqual(fast.fallback.points.count, baseline.fallback.points.count)
        XCTAssertEqual(fast.benchmark.points.count, baseline.benchmark.points.count)
        for index in baseline.leveragedOnly.points.indices {
            XCTAssertEqual(fast.leveragedOnly.points[index].id, baseline.leveragedOnly.points[index].id)
            XCTAssertEqual(fast.leveragedOnly.points[index].date, baseline.leveragedOnly.points[index].date)
            XCTAssertEqual(fast.leveragedOnly.points[index].value, baseline.leveragedOnly.points[index].value, accuracy: 1e-9)
            XCTAssertEqual(fast.leveragedOnly.points[index].parsedDate, .distantPast)
            XCTAssertEqual(fast.fallback.points[index].value, baseline.fallback.points[index].value, accuracy: 1e-9)
            XCTAssertEqual(fast.benchmark.points[index].value, baseline.benchmark.points[index].value, accuracy: 1e-9)
        }
    }

    @MainActor
    func testPathRiskChartPreloaderCachesSingleBackgroundRunAndHandlesMissingLibrary() async throws {
        let url = resourceURL("path-risk-daily.json")
        let loadCount = OSAllocatedUnfairLock(initialState: 0)
        let preloader = PathRiskChartPreloader(libraryLoader: {
            loadCount.withLock { $0 += 1 }
            return loadPathRiskLibrary(from: url)
        })

        // Back-to-back preload() calls must not launch duplicate concurrent tasks.
        preloader.preload()
        preloader.preload()
        await preloader.waitForCompletionForTesting()

        // Subsequent preload() after completion must reuse cached points without reloading.
        preloader.preload()
        await preloader.waitForCompletionForTesting()

        XCTAssertEqual(loadCount.withLock { $0 }, 1)
        XCTAssertFalse(preloader.points.isEmpty)

        let library = try XCTUnwrap(loadPathRiskLibrary(from: url))
        let nasdaq = try XCTUnwrap(library.scenarios.first { $0.id == "nasdaq-1999-2012" })
        let baseline = try XCTUnwrap(compareLeveragedPath(bars: nasdaq.bars, assumptions: library.assumptions))
        let sampled = sampleArray(baseline.leveragedOnly.points, maxPoints: 160)
        XCTAssertEqual(preloader.points.count, sampled.count)
        for (index, point) in sampled.enumerated() {
            XCTAssertEqual(preloader.points[index].id, index)
            XCTAssertEqual(preloader.points[index].date, point.dateValue)
            XCTAssertEqual(preloader.points[index].leveraged, point.value, accuracy: 1e-9)
            XCTAssertEqual(preloader.points[index].fallback, baseline.fallback.points[point.id].value, accuracy: 1e-9)
            XCTAssertEqual(preloader.points[index].benchmark, baseline.benchmark.points[point.id].value, accuracy: 1e-9)
        }
        let expectedSummary = "3x-only ended near \(formatCurrency(baseline.leveragedOnly.finalValue, decimals: 0)) with a \(formatPercent(baseline.leveragedOnly.maxDrawdown)) max drawdown. The fallback ended near \(formatCurrency(baseline.fallback.finalValue, decimals: 0)). VTI ended near \(formatCurrency(baseline.benchmark.finalValue, decimals: 0)) with a \(formatPercent(baseline.benchmark.maxDrawdown)) max drawdown."
        XCTAssertEqual(preloader.summary, expectedSummary)

        let missingPreloader = PathRiskChartPreloader(libraryLoader: { nil })
        missingPreloader.preload()
        await missingPreloader.waitForCompletionForTesting()
        XCTAssertTrue(missingPreloader.points.isEmpty)
        XCTAssertEqual(missingPreloader.summary, "The 1999–2012 scenario could not be loaded.")
    }

    private func assertScenario(
        _ name: String,
        _ comparison: PathComparison,
        finalMultiple: Double,
        troughMultiple: Double,
        benchmarkBeatsFallback: Bool
    ) {
        let leveraged = comparison.leveragedOnly
        let fallback = comparison.fallback
        let benchmark = comparison.benchmark
        let report = """
        \(name)
        instrument max drawdown \(comparison.instrumentMaxDrawdown)
        3x-only final \(leveraged.finalValue) irr \(leveraged.annualizedIRR) maxDD \(leveraged.maxDrawdown) min \(leveraged.minimumValue) bought \(leveraged.totalBought) cashMin \(leveraged.minimumCash)
        fallback final \(fallback.finalValue) irr \(fallback.annualizedIRR) maxDD \(fallback.maxDrawdown) min \(fallback.minimumValue) levBuys \(fallback.leveragedBuys) oneXBuys \(fallback.underlyingBuys) bought \(fallback.totalBought) cashMin \(fallback.minimumCash)
        VTI final \(benchmark.finalValue) irr \(benchmark.annualizedIRR) maxDD \(benchmark.maxDrawdown) min \(benchmark.minimumValue) bought \(benchmark.totalBought) cashMin \(benchmark.minimumCash)
        """
        print(report)

        XCTAssertGreaterThan(comparison.instrumentMaxDrawdown, 0.99, report)
        XCTAssertGreaterThan(fallback.finalValue, leveraged.finalValue * finalMultiple, report)
        XCTAssertGreaterThan(fallback.minimumValue, leveraged.minimumValue * troughMultiple, report)
        XCTAssertGreaterThan(fallback.leveragedBuys, 0, report)
        XCTAssertGreaterThan(fallback.underlyingBuys, 0, report)
        XCTAssertEqual(fallback.totalBought, leveraged.totalBought, accuracy: 0.05, report)
        XCTAssertEqual(benchmark.totalBought, leveraged.totalBought, accuracy: 0.05, report)
        XCTAssertGreaterThanOrEqual(leveraged.minimumCash, -0.01, report)
        XCTAssertGreaterThanOrEqual(fallback.minimumCash, -0.01, report)
        XCTAssertGreaterThanOrEqual(benchmark.minimumCash, -0.01, report)
        XCTAssertLessThan(benchmark.maxDrawdown, 0.60, report)
        XCTAssertLessThan(benchmark.maxDrawdown, leveraged.maxDrawdown - 0.25, report)
        XCTAssertGreaterThan(benchmark.finalValue, leveraged.finalValue, report)
        if benchmarkBeatsFallback {
            XCTAssertGreaterThan(benchmark.finalValue, fallback.finalValue, report)
        }
        XCTAssertTrue(leveraged.annualizedIRR.isFinite, report)
        XCTAssertTrue(fallback.annualizedIRR.isFinite, report)
        XCTAssertTrue(benchmark.annualizedIRR.isFinite, report)
        XCTAssertGreaterThan(fallback.annualizedIRR, leveraged.annualizedIRR, report)
    }
}

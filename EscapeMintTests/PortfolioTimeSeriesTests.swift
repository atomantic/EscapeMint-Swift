import XCTest
@testable import EscapeMint

/// Tests for `computePortfolioTimeSeries` / `FundMetricsCursor` (#35).
///
/// The cursor carries cost-basis accumulation, full-liquidation resets, cash TWAB, and
/// per-date aggregation. Values below are hand-computed from the fixed fund datasets;
/// each assertion fails under a broken cursor (e.g. a liquidation that doesn't reset
/// cost basis, or a cash balance read from the wrong column).
final class PortfolioTimeSeriesTests: XCTestCase {

    private func stockConfig() -> FundConfig {
        FundConfig(
            fund_type: .stock, status: .active,
            target_apy: 0.10, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.25, min_profit_usd: 100,
            cash_apy: 0.04, manage_cash: true, accumulate: true
        )
    }

    private func point(_ series: [PortfolioTimeSeriesPoint], on date: String) -> PortfolioTimeSeriesPoint? {
        series.first { $0.date == date }
    }

    // MARK: - Full liquidation then rebuy (single fund)

    func testFullLiquidationThenRebuySingleFund() throws {
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10, fund_size: 1000),
            // Full liquidation: sell entire 10-share position for 1300 → realized +300.
            FundEntry(date: "2024-06-01", value: 0, action: .SELL, amount: 1300, shares: 10, fund_size: 0),
            // Rebuy a fresh position.
            FundEntry(date: "2024-07-01", value: 500, action: .BUY, amount: 500, shares: 5, fund_size: 500),
            // Held position now worth 600.
            FundEntry(date: "2024-08-01", value: 600, action: .HOLD, fund_size: 500),
        ]
        let fund = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(), entries: entries)
        let series = computePortfolioTimeSeries([fund])

        // All four entry dates are sampled (well under the 60-point cap).
        XCTAssertEqual(series.count, 4)

        // At the liquidation date: position fully closed, realized gain captured.
        let liq = try XCTUnwrap(point(series, on: "2024-06-01"))
        XCTAssertEqual(liq.totalValue, 0, accuracy: 0.01, "Full liquidation → no live value")
        XCTAssertEqual(liq.realized, 300, accuracy: 0.01, "Sold 1300 against 1000 basis → +300")
        XCTAssertEqual(liq.unrealized, 0, accuracy: 0.01, "Cost basis reset to 0 after liquidation")

        // At the final HOLD: rebought basis 500, value 600 → unrealized +100; realized stays 300.
        let end = try XCTUnwrap(point(series, on: "2024-08-01"))
        XCTAssertEqual(end.totalValue, 600, accuracy: 0.01)
        XCTAssertEqual(end.realized, 300, accuracy: 0.01, "Realized gain persists across the rebuy")
        XCTAssertEqual(end.unrealized, 100, accuracy: 0.01, "600 value − 500 rebuy basis")
        XCTAssertEqual(end.liquid, 400, accuracy: 0.01, "liquid = realized 300 + unrealized 100")
        XCTAssertEqual(end.cashBalance, 0, accuracy: 0.01, "No cash fund in this portfolio")

        // Total gain is positive → liquid APY must be positive (falsifiable vs a sign bug).
        XCTAssertGreaterThan(end.liquidAPY, 0, "Positive total gain → positive liquid APY")
        XCTAssertTrue(end.liquidAPY.isFinite)
    }

    // MARK: - Multi-fund aggregate (stock + cash)

    func testMultiFundAggregateStockPlusCash() throws {
        let stockEntries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10, fund_size: 1000),
            FundEntry(date: "2024-06-01", value: 0, action: .SELL, amount: 1300, shares: 10, fund_size: 0),
            FundEntry(date: "2024-07-01", value: 500, action: .BUY, amount: 500, shares: 5, fund_size: 500),
            FundEntry(date: "2024-08-01", value: 600, action: .HOLD, fund_size: 500),
        ]
        let stock = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(), entries: stockEntries)

        let cashConfig = FundConfig(fund_type: .cash, status: .active, cash_apy: 0.04, manage_cash: true)
        let cashEntries = [
            FundEntry(date: "2024-01-01", value: 5000, cash: 5000, action: .DEPOSIT, amount: 5000, fund_size: 5000),
            FundEntry(date: "2024-08-01", value: 5050, cash: 5050, action: .INTEREST, cash_interest: 50, fund_size: 5000),
        ]
        let cash = FundData(platform: "robinhood", ticker: "cash", config: cashConfig, entries: cashEntries)

        let series = computePortfolioTimeSeries([stock, cash])
        // Union of dates: 01-01, 06-01, 07-01, 08-01.
        XCTAssertEqual(series.count, 4)

        let end = try XCTUnwrap(point(series, on: "2024-08-01"))
        // totalValue = stock 600 + cash 5050.
        XCTAssertEqual(end.totalValue, 5650, accuracy: 0.01)
        // cashBalance is the cash fund only.
        XCTAssertEqual(end.cashBalance, 5050, accuracy: 0.01)
        // assetValue = total − cash.
        XCTAssertEqual(end.assetValue, 600, accuracy: 0.01)
        // realized = stock 300 + cash interest 50.
        XCTAssertEqual(end.realized, 350, accuracy: 0.01)
        // unrealized = stock 100 + cash 0.
        XCTAssertEqual(end.unrealized, 100, accuracy: 0.01)

        // At an intermediate date the cash cursor only sees its first (deposit) entry.
        let mid = try XCTUnwrap(point(series, on: "2024-06-01"))
        XCTAssertEqual(mid.cashBalance, 5000, accuracy: 0.01, "Cash interest not yet credited at 06-01")
        // Stock fully liquidated at 06-01 → only cash contributes value.
        XCTAssertEqual(mid.totalValue, 5000, accuracy: 0.01)
    }

    // MARK: - Closed funds excluded

    func testClosedFundsExcludedFromSeries() {
        var closedConfig = stockConfig()
        closedConfig.status = .closed
        let closed = FundData(
            platform: "robinhood", ticker: "dead", config: closedConfig,
            entries: [FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10)]
        )
        // A portfolio of only closed funds yields an empty series.
        let series = computePortfolioTimeSeries([closed])
        XCTAssertTrue(series.isEmpty, "All-closed portfolio → no time series points")
    }

    func testEmptyPortfolioYieldsEmptySeries() {
        XCTAssertTrue(computePortfolioTimeSeries([]).isEmpty)
    }

    // MARK: - Derivatives incremental cursor parity

    private func derivativesConfig(status: FundStatus = .active) -> FundConfig {
        var config = FundConfig()
        config.fund_type = .derivatives
        config.status = status
        return config
    }

    func testDerivativesTimeSeriesMatchesPerDateFundMetrics() throws {
        let entries = [
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2024-01-05", value: 0, action: .BUY, amount: 2000, price: 1000, contracts: 2, fee: 2),
            FundEntry(date: "2024-01-10", value: 0, action: .FUNDING, amount: 15),
            FundEntry(date: "2024-01-15", value: 0, action: .INTEREST, amount: 8),
            FundEntry(date: "2024-01-20", value: 0, action: .REBATE, amount: 4),
            FundEntry(date: "2024-01-25", value: 0, action: .FEE, amount: 5),
            // Partial sell of 1 of 2 contracts at a gain
            FundEntry(date: "2024-02-01", value: 0, action: .SELL, amount: 1200, price: 1200, contracts: 1, fee: 1.5),
            // Explicit cash and unrealized_pnl overrides on the same date
            FundEntry(date: "2024-02-01", value: 0, cash: 10500, action: .FUNDING, amount: -3, unrealized_pnl: 250),
            // Withdraw margin
            FundEntry(date: "2024-02-15", value: 0, action: .WITHDRAW, amount: 1000),
            // Full sell of remaining contract
            FundEntry(date: "2024-03-01", value: 0, action: .SELL, amount: 1100, price: 1100, contracts: 1, fee: 1),
            // Re-open a second cycle
            FundEntry(date: "2024-03-15", value: 0, action: .BUY, amount: 1500, price: 1500, contracts: 1, fee: 1.5),
            FundEntry(date: "2024-04-01", value: 0, action: .HOLD, unrealized_pnl: 120),
        ]
        let fund = FundData(platform: "coinbase", ticker: "perp", config: derivativesConfig(), entries: entries)
        let ordered = sortedChronologically(entries)
        let series = computePortfolioTimeSeries([fund])

        XCTAssertEqual(series.count, Set(entries.map(\.date)).count)

        for pt in series {
            var prefixFund = fund
            prefixFund.entries = ordered.filter { $0.date <= pt.date }
            let expected = computeDerivativesFundMetrics(prefixFund, asOfDate: pt.date).metrics

            XCTAssertEqual(pt.totalValue, expected.currentValue, accuracy: 0.0001, "totalValue on \(pt.date)")
            XCTAssertEqual(pt.totalFundSize, expected.fundSize, accuracy: 0.0001, "totalFundSize on \(pt.date)")
            XCTAssertEqual(pt.totalInvested, expected.startInput, accuracy: 0.0001, "totalInvested on \(pt.date)")
            XCTAssertEqual(pt.realized, expected.realizedGains, accuracy: 0.0001, "realized on \(pt.date)")
            XCTAssertEqual(pt.unrealized, expected.unrealizedGains, accuracy: 0.0001, "unrealized on \(pt.date)")
            XCTAssertEqual(pt.liquid, expected.realizedGains + expected.unrealizedGains, accuracy: 0.0001, "liquid on \(pt.date)")

            let portfolioDays = max(1, daysBetween(ordered[0].date, prefixFund.entries.last!.date))
            let expectedDollarDays = expected.timeWeightedFundSize * Double(expected.daysActive)
            let expectedRealizedAPY = computeDollarWeightedAPY(gain: expected.realizedGains, dollarDays: expectedDollarDays, days: portfolioDays)
            let expectedLiquidAPY = computeDollarWeightedAPY(gain: expected.realizedGains + expected.unrealizedGains, dollarDays: expectedDollarDays, days: portfolioDays)
            XCTAssertEqual(pt.realizedAPY, expectedRealizedAPY, accuracy: 1e-9, "realizedAPY on \(pt.date)")
            XCTAssertEqual(pt.liquidAPY, expectedLiquidAPY, accuracy: 1e-9, "liquidAPY on \(pt.date)")
        }
    }

    func testClosedDerivativesFundInMixedPortfolioMatchesPerDateMetrics() throws {
        let cashConfig = FundConfig(fund_type: .cash, status: .active, cash_apy: 0.04, manage_cash: true)
        let cash = FundData(platform: "robinhood", ticker: "cash", config: cashConfig, entries: [
            FundEntry(date: "2024-01-01", value: 5000, cash: 5000, action: .DEPOSIT, amount: 5000, fund_size: 5000),
            FundEntry(date: "2024-03-01", value: 5050, cash: 5050, action: .INTEREST, cash_interest: 50, fund_size: 5000),
        ])
        let closedDeriv = FundData(platform: "coinbase", ticker: "perp", config: derivativesConfig(status: .closed), entries: [
            FundEntry(date: "2024-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2024-01-10", value: 0, action: .BUY, amount: 2000, price: 1000, contracts: 2, fee: 2),
            FundEntry(date: "2024-02-01", value: 0, action: .SELL, amount: 2300, price: 1150, contracts: 2, unrealized_pnl: 50, fee: 2),
        ])

        let series = computePortfolioTimeSeries([cash, closedDeriv])
        XCTAssertEqual(series.count, 2)

        let end = try XCTUnwrap(point(series, on: "2024-03-01"))
        let expectedClosed = computeDerivativesFundMetrics(closedDeriv, asOfDate: "2024-03-01").metrics
        let expectedCash = computeFundMetricsForFund(cash, asOfDate: "2024-03-01").metrics

        XCTAssertEqual(expectedClosed.fundSize, 0, accuracy: 0.0001)
        XCTAssertEqual(expectedClosed.currentValue, 0, accuracy: 0.0001)
        XCTAssertEqual(expectedClosed.unrealizedGains, 0, accuracy: 0.0001)
        XCTAssertEqual(end.totalValue, expectedCash.currentValue, accuracy: 0.0001)
        XCTAssertEqual(end.totalFundSize, expectedCash.fundSize, accuracy: 0.0001)
        XCTAssertEqual(end.realized, expectedCash.realizedGains + expectedClosed.realizedGains, accuracy: 0.0001)
        XCTAssertEqual(end.unrealized, 0, accuracy: 0.0001)
        XCTAssertNil(end.perFundValues["PERP"], "Closed derivatives fund is excluded from perFundValues")
    }

    func testMixedPortfolioDerivativesEmptyPrefixBeforeFirstEntry() throws {
        let stock = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(), entries: [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10, fund_size: 1000),
            FundEntry(date: "2024-03-01", value: 1100, action: .HOLD, fund_size: 1000),
            FundEntry(date: "2024-06-01", value: 1200, action: .HOLD, fund_size: 1000),
        ])
        let deriv = FundData(platform: "coinbase", ticker: "perp", config: derivativesConfig(), entries: [
            FundEntry(date: "2024-06-01", value: 0, action: .DEPOSIT, amount: 4000),
            FundEntry(date: "2024-06-01", value: 0, action: .BUY, amount: 1000, price: 1000, contracts: 1, fee: 1),
        ])

        let series = computePortfolioTimeSeries([stock, deriv])
        let stockOnlySeries = computePortfolioTimeSeries([stock])
        XCTAssertEqual(series.count, 3)

        // Before the derivatives fund's first entry (index == 0), totals must match the stock fund alone.
        for date in ["2024-01-01", "2024-03-01"] {
            let mixedPt = try XCTUnwrap(point(series, on: date))
            let stockPt = try XCTUnwrap(point(stockOnlySeries, on: date))
            XCTAssertEqual(mixedPt.totalValue, stockPt.totalValue, accuracy: 0.0001, "totalValue before deriv starts on \(date)")
            XCTAssertEqual(mixedPt.totalFundSize, stockPt.totalFundSize, accuracy: 0.0001, "totalFundSize before deriv starts on \(date)")
            XCTAssertEqual(mixedPt.totalInvested, stockPt.totalInvested, accuracy: 0.0001, "totalInvested before deriv starts on \(date)")
            XCTAssertEqual(mixedPt.realized, stockPt.realized, accuracy: 0.0001, "realized before deriv starts on \(date)")
            XCTAssertEqual(mixedPt.unrealized, stockPt.unrealized, accuracy: 0.0001, "unrealized before deriv starts on \(date)")
            XCTAssertEqual(mixedPt.realizedAPY, stockPt.realizedAPY, accuracy: 1e-9, "realizedAPY before deriv starts on \(date)")
            XCTAssertEqual(mixedPt.liquidAPY, stockPt.liquidAPY, accuracy: 1e-9, "liquidAPY before deriv starts on \(date)")
            XCTAssertNil(mixedPt.perFundValues["PERP"])
        }

        // Once derivatives starts on 2024-06-01, both funds contribute.
        let end = try XCTUnwrap(point(series, on: "2024-06-01"))
        let derivEnd = computeDerivativesFundMetrics(deriv, asOfDate: "2024-06-01").metrics
        let stockEnd = try XCTUnwrap(point(stockOnlySeries, on: "2024-06-01"))
        XCTAssertEqual(end.totalValue, stockEnd.totalValue + derivEnd.currentValue, accuracy: 0.0001)
        XCTAssertEqual(end.totalFundSize, stockEnd.totalFundSize + derivEnd.fundSize, accuracy: 0.0001)
        XCTAssertEqual(end.totalInvested, stockEnd.totalInvested + derivEnd.startInput, accuracy: 0.0001)
        XCTAssertEqual(end.perFundValues["PERP"] ?? 0, derivEnd.currentValue, accuracy: 0.0001)
    }

    // MARK: - Scaling benchmark

    private func makeDerivativesBenchmarkFund(entryCount: Int, distinctDates: Int = 60) -> FundData {
        let baseDate = parseISODate("2020-01-01")
        let calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        var entries: [FundEntry] = []
        entries.reserveCapacity(entryCount)
        for i in 0..<entryCount {
            let dayOffset = (i * distinctDates) / entryCount
            let date = calendar.date(byAdding: .day, value: dayOffset * 7, to: baseDate)!
            let dateStr = formatter.string(from: date)
            switch i % 6 {
            case 0:
                entries.append(FundEntry(date: dateStr, value: 0, action: .DEPOSIT, amount: 1000))
            case 1:
                entries.append(FundEntry(date: dateStr, value: 0, action: .BUY, amount: 500, price: 500, contracts: 1, fee: 1))
            case 2:
                entries.append(FundEntry(date: dateStr, value: 0, action: .FUNDING, amount: 2.5))
            case 3:
                entries.append(FundEntry(date: dateStr, value: 0, action: .INTEREST, amount: 1.0))
            case 4:
                entries.append(FundEntry(date: dateStr, value: 0, action: .SELL, amount: 550, price: 550, contracts: 1, fee: 1))
            default:
                entries.append(FundEntry(date: dateStr, value: 0, action: .REBATE, amount: 0.5))
            }
        }
        return FundData(platform: "coinbase", ticker: "perp", config: derivativesConfig(), entries: entries)
    }

    func testDerivativesTimeSeriesScalesLinearly() {
        let fund500 = makeDerivativesBenchmarkFund(entryCount: 500, distinctDates: 60)
        let fund2000 = makeDerivativesBenchmarkFund(entryCount: 2000, distinctDates: 60)

        // Warm up caches and verify 60 sampled dates.
        let series500 = computePortfolioTimeSeries([fund500])
        let series2000 = computePortfolioTimeSeries([fund2000])
        XCTAssertEqual(series500.count, 60)
        XCTAssertEqual(series2000.count, 60)

        func measureSeconds(iterations: Int, _ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<iterations { body() }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            return Double(elapsed) / 1_000_000_000.0 / Double(iterations)
        }

        let lastDate = fund2000.entries.last!.date
        let t500 = measureSeconds(iterations: 3) { _ = computePortfolioTimeSeries([fund500]) }
        let t2000 = measureSeconds(iterations: 3) { _ = computePortfolioTimeSeries([fund2000]) }
        let tSinglePass2000 = measureSeconds(iterations: 3) { _ = computeDerivativesFundMetrics(fund2000, asOfDate: lastDate) }

        // 4x entries over 60 sampled dates should scale linearly.
        let sizeRatio = t2000 / max(t500, 1e-6)
        XCTAssertLessThan(
            sizeRatio, 6.0,
            "Expected linear scaling from 500 to 2,000 entries (got \(String(format: "%.2fx", sizeRatio)): \(t500)s vs \(t2000)s)"
        )

        // With an incremental cursor, 60 sampled dates cost ~1-2x a single full-fund pass,
        // whereas replaying from index 0 per sampled date costs ~25-35x.
        let replayRatio = t2000 / max(tSinglePass2000, 1e-6)
        XCTAssertLessThan(
            replayRatio, 8.0,
            "Expected O(E + D) cursor cost near a single pass (got \(String(format: "%.2fx", replayRatio)): \(t2000)s vs single-pass \(tSinglePass2000)s)"
        )
    }

    // MARK: - Precomputed Cumulative Fund Tops

    func testCumulativeFundTopsParityAcrossReorderingMidSeriesStartAndLiquidation() throws {
        // Fund A starts largest, then liquidates to 0 mid-series.
        let fundA = FundData(platform: "robinhood", ticker: "aaa", config: stockConfig(), entries: [
            FundEntry(date: "2024-01-01", value: 0, action: .BUY, amount: 3000, shares: 30, fund_size: 3000),
            FundEntry(date: "2024-03-01", value: 3500, action: .HOLD, fund_size: 3000),
            FundEntry(date: "2024-06-01", value: 0, action: .SELL, amount: 3600, shares: 30, fund_size: 0),
            FundEntry(date: "2024-09-01", value: 0, action: .HOLD, fund_size: 0),
        ])
        // Fund B starts smaller than A, then overtakes A (reordering tickers).
        let fundB = FundData(platform: "robinhood", ticker: "bbb", config: stockConfig(), entries: [
            FundEntry(date: "2024-01-01", value: 0, action: .BUY, amount: 1000, shares: 10, fund_size: 1000),
            FundEntry(date: "2024-03-01", value: 2000, action: .HOLD, fund_size: 1000),
            FundEntry(date: "2024-06-01", value: 4000, action: .HOLD, fund_size: 1000),
            FundEntry(date: "2024-09-01", value: 5000, action: .HOLD, fund_size: 1000),
        ])
        // Fund C starts mid-series (absent from earlier points' perFundValues).
        let fundC = FundData(platform: "robinhood", ticker: "ccc", config: stockConfig(), entries: [
            FundEntry(date: "2024-06-01", value: 0, action: .BUY, amount: 2500, shares: 25, fund_size: 2500),
            FundEntry(date: "2024-09-01", value: 3000, action: .HOLD, fund_size: 2500),
        ])

        let series = computePortfolioTimeSeries([fundA, fundB, fundC])
        XCTAssertEqual(series.count, 4)

        let finalTickers = try XCTUnwrap(series.last?.sortedTickers)
        XCTAssertEqual(finalTickers, ["BBB", "CCC", "AAA"])

        // Earlier point had a different sortedTickers order and omitted CCC.
        let jan = try XCTUnwrap(point(series, on: "2024-01-01"))
        XCTAssertEqual(jan.sortedTickers, ["AAA", "BBB"])
        XCTAssertNil(jan.perFundValues["CCC"])
        XCTAssertEqual(jan.cumulativeFundTops, [1000, 1000, 4000])

        let jun = try XCTUnwrap(point(series, on: "2024-06-01"))
        XCTAssertEqual(jun.cumulativeFundTops, [4000, 6500, 6500])

        let sep = try XCTUnwrap(point(series, on: "2024-09-01"))
        XCTAssertEqual(sep.cumulativeFundTops, [5000, 8000, 8000])

        // Exact parity with baseline prefix-reduction formula on every point and ticker.
        for pt in series {
            XCTAssertEqual(pt.cumulativeFundTopsTickers, finalTickers, "Ticker order mismatch on \(pt.date)")
            XCTAssertEqual(pt.cumulativeFundTops.count, finalTickers.count, "Count mismatch on \(pt.date)")
            for i in finalTickers.indices {
                let baseline = finalTickers.prefix(i + 1).reduce(0.0) { $0 + (pt.perFundValues[$1] ?? 0) }
                XCTAssertEqual(pt.cumulativeFundTops[i], baseline, accuracy: 1e-12, "Top mismatch at \(pt.date)[\(i)]")
            }
        }
    }

    func testComputeCumulativeFundTopsHelperEdgeCases() {
        let pt = PortfolioTimeSeriesPoint(
            id: "2024-01-01",
            date: "2024-01-01",
            parsedDate: parseISODate("2024-01-01"),
            realizedAPY: 0,
            liquidAPY: 0,
            realized: 0,
            unrealized: 0,
            liquid: 0,
            totalValue: 350,
            totalInvested: 300,
            totalFundSize: 350,
            cashBalance: 0,
            assetValue: 350,
            marginAccess: 0,
            marginBorrowed: 0,
            perFundValues: ["AAPL": 125.5, "MSFT": 224.5],
            sortedTickers: ["MSFT", "AAPL"]
        )

        XCTAssertEqual(computeCumulativeFundTops(for: pt, tickers: []), [])
        XCTAssertEqual(
            computeCumulativeFundTops(for: pt, tickers: ["MISSING", "AAPL", "ALSO_MISSING", "MSFT"]),
            [0.0, 125.5, 125.5, 350.0]
        )
    }
}

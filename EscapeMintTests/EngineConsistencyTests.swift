import XCTest
@testable import EscapeMint

/// The dashboard, fund header, entries table, charts, and guided entry all describe the
/// same fund, so they must agree. Each test compares two of those surfaces.
final class EngineConsistencyTests: XCTestCase {

    private func stockConfig(accumulate: Bool = true, manageCash: Bool = true) -> FundConfig {
        FundConfig(
            fund_type: .stock, status: .active,
            target_apy: 0.10, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.25, min_profit_usd: 100,
            cash_apy: 0, manage_cash: manageCash, accumulate: accumulate
        )
    }

    private func cashFund(platform: String = "robinhood", entries: [FundEntry]) -> FundData {
        FundData(platform: platform, ticker: "cash",
                 config: FundConfig(fund_type: .cash, status: .active, cash_apy: 0, manage_cash: true),
                 entries: entries)
    }

    /// Asserts the header metrics match the last table row, chart points, and dashboard series.
    private func assertSurfacesAgree(_ fund: FundData, file: StaticString = #filePath, line: UInt = #line) throws {
        let lastDate = try XCTUnwrap(fund.entries.last?.date)
        let metrics = computeFundMetricsForFund(fund, asOfDate: lastDate).metrics
        let row = try XCTUnwrap(computeEntryRows(entries: fund.entries, config: fund.config).last)
        let bundle = computeTestSpotChartBundle(entries: fund.entries, config: fund.config)
        let pl = try XCTUnwrap(bundle.pl.last)
        let value = try XCTUnwrap(bundle.value.last)
        let series = try XCTUnwrap(computePortfolioTimeSeries([fund]).last)
        let liquid = metrics.realizedGains + metrics.unrealizedGains

        XCTAssertEqual(row.realized, metrics.realizedGains, accuracy: 0.01, "table realized", file: file, line: line)
        XCTAssertEqual(row.unrealized, metrics.unrealizedGains, accuracy: 0.01, "table unrealized", file: file, line: line)
        XCTAssertEqual(row.invested, metrics.startInput, accuracy: 0.01, "table invested", file: file, line: line)
        XCTAssertEqual(pl.realized, metrics.realizedGains, accuracy: 0.01, "P&L chart realized", file: file, line: line)
        XCTAssertEqual(pl.liquid, liquid, accuracy: 0.01, "P&L chart liquid", file: file, line: line)
        XCTAssertEqual(value.invested, metrics.startInput, accuracy: 0.01, "value chart invested", file: file, line: line)
        XCTAssertEqual(series.realized, metrics.realizedGains, accuracy: 0.01, "series realized", file: file, line: line)
        XCTAssertEqual(series.unrealized, metrics.unrealizedGains, accuracy: 0.01, "series unrealized", file: file, line: line)
        XCTAssertEqual(series.totalInvested, metrics.startInput, accuracy: 0.01, "series invested", file: file, line: line)
    }

    // MARK: - One entry walk

    func testClosingAtALossIsReportedEverywhere() throws {
        let fund = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(), entries: [
            FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2025-06-01", value: 500, action: .SELL, amount: 500, shares: 10),
        ])
        try assertSurfacesAgree(fund)
        XCTAssertEqual(computeTestSpotChartBundle(entries: fund.entries, config: fund.config).pl.last?.realized ?? 0, -500, accuracy: 0.01)
    }

    func testAccumulateSaleLargerThanCostKeepsThePositionOpen() throws {
        let fund = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(), entries: [
            FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 100, shares: 10),
            FundEntry(date: "2025-06-01", value: 1000, action: .SELL, amount: 150, shares: 1.5),
        ])
        try assertSurfacesAgree(fund)
        XCTAssertEqual(computeEntryRows(entries: fund.entries, config: fund.config).last?.isClosingEntry, false)

        // The growth target follows the open $100 basis, so a position on target is not a SELL.
        let state = fundStateForLiveEquity(fund: fund, currentEquity: 110, externalCashAvailable: nil)
        XCTAssertGreaterThanOrEqual(state.expectedTargetUsd, 100)
        XCTAssertNotEqual(FundSummary.recommendation(for: fund, state: state)?.action, .SELL)
    }

    func testHarvestTargetShrinksByTheShareOfThePositionSold() {
        var config = stockConfig(accumulate: false)
        config.target_apy = 0
        // No share counts: a quarter of a $2,000 position is sold, leaving 75% of the $1,000 basis.
        let fund = FundData(platform: "robinhood", ticker: "tqqq", config: config, entries: [
            FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 1000),
            FundEntry(date: "2025-06-01", value: 2000, action: .SELL, amount: 500),
        ])
        let state = computeFundMetricsForFund(fund, asOfDate: "2025-06-01").state
        XCTAssertEqual(state.startInputUsd, 750, accuracy: 0.01)
        XCTAssertEqual(state.expectedTargetUsd, 750, accuracy: 0.01)
    }

    func testPartialSaleWithoutRecordedEquityKeepsTheRemainingBasis() throws {
        var config = stockConfig(accumulate: false)
        config.target_apy = 0
        // Half the shares are sold, then 200 of 1000 is sold with neither shares nor equity.
        for (sale, basis) in [
            (FundEntry(date: "2025-06-01", value: 0, action: .SELL, amount: 600, shares: 5), 500.0),
            (FundEntry(date: "2025-06-01", value: 0, action: .SELL, amount: 200), 800.0),
        ] {
            let fund = FundData(platform: "robinhood", ticker: "tqqq", config: config, entries: [
                FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 1000, shares: 10),
                sale,
            ])
            let state = computeFundMetricsForFund(fund, asOfDate: "2025-06-01").state
            let row = try XCTUnwrap(computeEntryRows(entries: fund.entries, config: config).last)
            XCTAssertFalse(row.isClosingEntry)
            XCTAssertEqual(row.invested, basis, accuracy: 0.01)
            XCTAssertEqual(state.startInputUsd, basis, accuracy: 0.01)
            XCTAssertEqual(state.expectedTargetUsd, basis, accuracy: 0.01)
        }
    }

    func testSaleWithoutRecordedEquityOrSharesClosesThePosition() throws {
        let fund = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(), entries: [
            FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 1000),
            FundEntry(date: "2025-06-01", value: 0, action: .SELL, amount: 1300),
        ])
        try assertSurfacesAgree(fund)
        XCTAssertEqual(computeFundMetricsForFund(fund, asOfDate: "2025-06-01").metrics.realizedGains, 300, accuracy: 0.01)
    }

    func testHarvestReturnsBasisInProportionToThePositionSold() throws {
        // Recorded equity is pre-sale: half of a $2,000 position returns half of its $1,000 cost.
        let half = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(accumulate: false), entries: [
            FundEntry(date: "2025-01-01", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2025-06-01", value: 2000, action: .SELL, amount: 1000, shares: 5),
        ])
        try assertSurfacesAgree(half)
        let metrics = computeFundMetricsForFund(half, asOfDate: "2025-06-01").metrics
        XCTAssertEqual(metrics.realizedGains, 500, accuracy: 0.01)
        XCTAssertEqual(metrics.unrealizedGains, 500, accuracy: 0.01)

        var closed = half
        closed.entries.append(FundEntry(date: "2025-09-01", value: 1200, action: .SELL, amount: 1200, shares: 5))
        try assertSurfacesAgree(closed)
        XCTAssertEqual(computeFundMetricsForFund(closed, asOfDate: "2025-09-01").metrics.realizedGains, 1200, accuracy: 0.01)
        XCTAssertEqual(computeTestSpotChartBundle(entries: closed.entries, config: closed.config).profit.last?.cumExtracted ?? 0, 1200, accuracy: 0.01)
    }

    // MARK: - One cash balance rule

    func testPlatformCashSpentToZeroIsNotStillCounted() throws {
        let stock = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(manageCash: false), entries: [])
        let cash = cashFund(entries: [
            FundEntry(date: "2025-01-01", value: 500, cash: 500, action: .DEPOSIT, amount: 500, fund_size: 500),
        ])
        let buy = FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 500)
        let write = try buildCashSyncEntry(source: stock, entry: buy, cashFund: cash).get()

        var spentCash = cash
        spentCash.entries.append(write.entry)
        var boughtStock = stock
        boughtStock.entries.append(buy)
        let funds = [boughtStock, spentCash]

        let portfolio = computePortfolioMetrics(funds, asOfDate: "2025-01-02")
        let series = try XCTUnwrap(computePortfolioTimeSeries(funds).last)
        XCTAssertEqual(portfolio.cashBalance, 0, accuracy: 0.01)
        XCTAssertEqual(portfolio.totalValue, 500, accuracy: 0.01, "The $500 moved into the stock fund")
        XCTAssertEqual(series.cashBalance, portfolio.cashBalance, accuracy: 0.01)
        XCTAssertEqual(series.totalValue, portfolio.totalValue, accuracy: 0.01)
    }

    func testUnsetCashFieldResolvesToTheSameBalanceEverywhere() throws {
        // Older cash entries carry cash=0 beside a real balance.
        let cash = cashFund(entries: [
            FundEntry(date: "2025-01-02", value: 2000, cash: 0, action: .HOLD, fund_size: 2000),
        ])
        let stock = FundData(platform: "robinhood", ticker: "tqqq", config: stockConfig(manageCash: false), entries: [
            FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 100),
        ])
        let portfolio = computePortfolioMetrics([stock, cash], asOfDate: "2025-01-02")
        XCTAssertEqual(portfolio.cashBalance, 2000, accuracy: 0.01)
        XCTAssertEqual(portfolio.states[0].cashAvailableUsd, 2000, accuracy: 0.01)
        XCTAssertEqual(computePortfolioTimeSeries([stock, cash]).last?.cashBalance ?? 0, 2000, accuracy: 0.01)

        let write = try buildCashSyncEntry(
            source: stock, entry: FundEntry(date: "2025-01-03", value: 100, action: .BUY, amount: 100), cashFund: cash
        ).get()
        XCTAssertEqual(write.entry.cash ?? 0, 1900, accuracy: 0.01)
    }

    // MARK: - One recommendation

    func testGuidedEntryRecommendationMatchesDashboard() throws {
        // Accumulate-mode profit taking above cost leaves the position open at its original basis.
        var config = stockConfig()
        config.fallback_enabled = true
        config.fallback_ticker = "QQQ"
        config.fallback_drawdown = 0.05
        let fund = FundData(platform: "robinhood", ticker: "tqqq", config: config, entries: [
            FundEntry(date: "2025-01-01", value: 0, action: .DEPOSIT, amount: 5000),
            FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 1000, shares: 100),
            FundEntry(date: "2025-02-02", value: 4000, action: .SELL, amount: 1100, shares: 27.5),
            FundEntry(date: "2025-03-02", value: 500, action: .HOLD),
        ])
        let dashboard = try XCTUnwrap(FundSummary(fund).recommendation)
        let guided = try XCTUnwrap(recommendationForLiveEquity(fund: fund, currentEquity: 500, externalCashAvailable: nil))
        XCTAssertEqual(dashboard.routeTicker, "QQQ")
        XCTAssertEqual(guided.routeTicker, dashboard.routeTicker)
        XCTAssertEqual(guided.action, dashboard.action)
        XCTAssertEqual(guided.amount, dashboard.amount, accuracy: 0.01)
    }

    // MARK: - Per-fund chart values

    func testSameTickerOnTwoPlatformsKeepsBothSeries() throws {
        let funds = ["coinbase", "robinhood"].enumerated().map { index, platform in
            cashFund(platform: platform, entries: [
                FundEntry(date: "2025-01-01", value: Double(index + 1) * 1000, cash: Double(index + 1) * 1000),
            ])
        }
        let point = try XCTUnwrap(computePortfolioTimeSeries(funds).last)
        XCTAssertEqual(point.perFundValues, ["CASH (Coinbase)": 1000, "CASH (Robinhood)": 2000])
        XCTAssertEqual(point.sortedTickers, ["CASH (Robinhood)", "CASH (Coinbase)"])
        XCTAssertEqual(point.perFundValues.values.reduce(0, +), point.totalValue, accuracy: 0.01)
    }
}

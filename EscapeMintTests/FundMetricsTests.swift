import CryptoKit
import SwiftUI
import XCTest
import os
@testable import EscapeMint

/// Tests for fund metrics computation: derivatives, cash funds, portfolio aggregates,
/// entry rows, realized gains, cash interest, and edge cases.
final class FundMetricsTests: XCTestCase {

    // MARK: - Helpers

    private func makeConfig(
        fundType: FundType = .stock,
        status: FundStatus = .active,
        targetApy: Double = 0.10,
        intervalDays: Int = 7,
        inputMin: Double = 100,
        inputMid: Double = 150,
        inputMax: Double = 200,
        maxAtPct: Double = -0.25,
        minProfit: Double = 100,
        cashApy: Double = 0.044,
        manageCash: Bool = true,
        accumulate: Bool = true
    ) -> FundConfig {
        FundConfig(
            fund_type: fundType, status: status,
            target_apy: targetApy, interval_days: intervalDays,
            input_min_usd: inputMin, input_mid_usd: inputMid, input_max_usd: inputMax,
            max_at_pct: maxAtPct, min_profit_usd: minProfit,
            cash_apy: cashApy, manage_cash: manageCash, accumulate: accumulate
        )
    }

    // MARK: - Derivatives Fund Metrics

    func testDerivativesFundMetricsBasic() {
        var config = FundConfig()
        config.fund_type = .derivatives
        config.status = .active

        let entries = [
            FundEntry(date: "2025-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-02", value: 0, cash: 9900, action: .BUY, amount: 1000,
                      price: 1000, contracts: 1, fee: 1),
            FundEntry(date: "2025-01-10", value: 0, cash: 10100, action: .SELL, amount: 1200,
                      price: 1200, contracts: 1, fee: 1),
        ]

        let fund = FundData(platform: "test", ticker: "PERP", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2025-01-15")

        XCTAssertEqual(result.metrics.fundType, FundType.derivatives)
        XCTAssertEqual(result.metrics.platform, "test")
        XCTAssertEqual(result.metrics.ticker, "PERP")
        // Realized gain: sold 1200 - bought 1000 = 200
        XCTAssertEqual(result.metrics.realizedGains, 200, accuracy: 0.01)
        // Fees: 1 + 1 = 2
        XCTAssertEqual(result.metrics.totalExpenses, 2, accuracy: 0.01)
    }

    func testDerivativesFundMetricsFunding() {
        var config = FundConfig()
        config.fund_type = .derivatives
        config.status = .active

        let entries = [
            FundEntry(date: "2025-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 1000,
                      price: 1000, contracts: 1, fee: 0.5),
            FundEntry(date: "2025-01-03", value: 0, action: .FUNDING, amount: 5),
            FundEntry(date: "2025-01-04", value: 0, action: .INTEREST, amount: 2),
            FundEntry(date: "2025-01-05", value: 0, action: .REBATE, amount: 1),
            FundEntry(date: "2025-01-06", value: 0, action: .FEE, amount: 3),
        ]

        let fund = FundData(platform: "test", ticker: "PERP", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2025-01-10")

        // Cash interest = INTEREST amount = 2
        XCTAssertEqual(result.metrics.totalCashInterest, 2, accuracy: 0.01)
        // Fees: BUY fee 0.5 + FEE action 3 = 3.5
        XCTAssertEqual(result.metrics.totalExpenses, 3.5, accuracy: 0.01)
    }

    func testDerivativesFundMetricsClosed() {
        var config = FundConfig()
        config.fund_type = .derivatives
        config.status = .closed

        let entries = [
            FundEntry(date: "2025-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 1000, price: 1000, contracts: 1, fee: 0),
            FundEntry(date: "2025-01-10", value: 0, action: .SELL, amount: 1100, price: 1100, contracts: 1, fee: 0),
        ]

        let fund = FundData(platform: "test", ticker: "PERP", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2025-01-15")

        XCTAssertEqual(result.metrics.status, FundStatus.closed)
        XCTAssertEqual(result.metrics.fundSize, 0)
        XCTAssertEqual(result.metrics.currentValue, 0)
    }

    // MARK: - Cash Fund Metrics

    func testCashFundMetrics() {
        let config = makeConfig(fundType: .cash, cashApy: 0.04, manageCash: true)
        let entries = [
            FundEntry(date: "2024-01-01", value: 10000, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2024-07-01", value: 10200, cash: 10200, action: .HOLD, cash_interest: 200),
        ]

        let fund = FundData(platform: "test", ticker: "USD", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2025-01-01")

        XCTAssertEqual(result.metrics.fundType, .cash)
        XCTAssertEqual(result.metrics.currentValue, 10200, accuracy: 0.01)
        // The only cash_interest entry records exactly 200; totalCashInterest sums those entries
        XCTAssertEqual(result.metrics.totalCashInterest, 200, accuracy: 0.01)
    }

    func testCashPLChartUsesRecordedInterestNotProjectedAPY() {
        let config = makeConfig(fundType: .cash, cashApy: 0.50, manageCash: true)
        let entries = [
            FundEntry(date: "2026-01-01", value: 1000, cash: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2026-02-01", value: 1005, cash: 1005, action: .HOLD),
            FundEntry(date: "2026-03-01", value: 1012, cash: 1012, action: .HOLD, cash_interest: 7),
            FundEntry(date: "2026-04-01", value: 1010, cash: 1010, action: .HOLD, expense: 2),
        ]

        let points = computePLPoints(entries: entries, config: config)

        XCTAssertEqual(points.map(\.realized), [0, 0, 7, 5])
        XCTAssertEqual(points.map(\.liquid), [0, 0, 7, 5])
    }

    func testCashPLChartCoalescesSameDayEntriesToFinalDailyPoint() {
        let config = makeConfig(fundType: .cash, manageCash: true)
        let entries = [
            FundEntry(date: "2026-01-01", value: 1000, cash: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2026-01-01", value: 1004, cash: 1004, action: .HOLD, cash_interest: 4),
            FundEntry(date: "2026-02-01", value: 1006, cash: 1006, action: .HOLD, cash_interest: 2),
        ]

        let points = computePLPoints(entries: entries, config: config)

        XCTAssertEqual(points.map(\.date), ["2026-01-01", "2026-02-01"])
        XCTAssertEqual(points.map(\.realized), [4, 6])
        XCTAssertEqual(Set(points.map(\.id)).count, points.count)
    }

    func testStockPLChartUsesSinglePassEntryRows() {
        let config = makeConfig(accumulate: true)
        let entries = [
            FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2026-02-01", value: 1200, action: .HOLD, dividend: 25),
            FundEntry(date: "2026-03-01", value: 1200, action: .SELL, amount: 1200, shares: 10),
        ]

        let points = computePLPoints(entries: entries, config: config)

        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(points[1].realized, 25, accuracy: 0.01)
        XCTAssertEqual(points[1].liquid, 225, accuracy: 0.01)
        XCTAssertEqual(points[2].realized, 225, accuracy: 0.01)
        XCTAssertEqual(points[2].liquid, 225, accuracy: 0.01)
    }

    func testCashFundFallbackToFundSize() {
        // When cash field is nil, engine should fall back to fund_size then value
        let config = makeConfig(fundType: .cash, cashApy: 0.04, manageCash: true, accumulate: true)
        let entries = [
            FundEntry(date: "2023-01-01", value: 0, action: .HOLD, amount: 100, fund_size: 100),
            FundEntry(date: "2023-06-01", value: 0, action: .HOLD, amount: 100, cash_interest: 50, fund_size: 245.55),
            // Latest entry: user updated equity and fund_size but cash field is nil
            FundEntry(date: "2026-03-26", value: 2012.41, action: .HOLD, amount: 100, fund_size: 2012.41),
        ]

        let fund = FundData(platform: "robinhood", ticker: "cash", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2026-03-26")

        XCTAssertEqual(result.metrics.currentValue, 2012.41, accuracy: 0.01, "currentValue should fall back to fund_size when cash is nil")
        XCTAssertEqual(result.state.startInputUsd, 2012.41, accuracy: 0.01, "startInput should equal cash balance for cash funds")
        XCTAssertEqual(result.state.cashAvailableUsd, 2012.41, accuracy: 0.01, "cashAvailable should equal cash balance for cash funds")
    }

    func testCashFundFallbackToValue() {
        // When both cash and fund_size are nil, engine should fall back to value
        let config = makeConfig(fundType: .cash, cashApy: 0.04, manageCash: true)
        let entries = [
            FundEntry(date: "2023-01-01", value: 5000, action: .HOLD, amount: 5000),
        ]

        let fund = FundData(platform: "test", ticker: "cash", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2025-01-01")

        XCTAssertEqual(result.metrics.currentValue, 5000, accuracy: 0.01, "currentValue should fall back to value when cash and fund_size are nil")
        XCTAssertEqual(result.state.startInputUsd, 5000, accuracy: 0.01)
        XCTAssertEqual(result.state.cashAvailableUsd, 5000, accuracy: 0.01)
    }

    func testCashFundExplicitZeroCashFallsThrough() {
        // Bug: cash field is explicitly 0 (not nil) — ?? doesn't fall through
        // Engine must treat 0 as "not set" and use fund_size/value instead
        let config = makeConfig(fundType: .cash, cashApy: 0.04, manageCash: true, accumulate: true)
        let entries = [
            // cash is explicitly 0.0, but fund_size and value are set
            FundEntry(date: "2026-03-26", value: 2012.41, cash: 0, action: .HOLD, amount: 100, fund_size: 2012.41),
        ]

        let fund = FundData(platform: "robinhood", ticker: "cash", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2026-03-26")

        XCTAssertEqual(result.metrics.currentValue, 2012.41, accuracy: 0.01, "Explicit cash=0 should fall through to fund_size")
        XCTAssertEqual(result.state.startInputUsd, 2012.41, accuracy: 0.01)
        XCTAssertEqual(result.state.cashAvailableUsd, 2012.41, accuracy: 0.01)
    }

    func testCashFundNoRecommendation() {
        let config = makeConfig(fundType: .cash)
        let state = FundState(cashAvailableUsd: 5000, actualValueUsd: 5000)
        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNil(rec)
    }

    // MARK: - Cash Interest Edge Cases

    func testCashInterestZeroApy() {
        let config = makeConfig(cashApy: 0)
        let trades = [Trade(date: "2025-01-01", amountUsd: 1000, type: .buy)]
        let cashflows = [CashFlow(date: "2024-12-31", amountUsd: 5000, type: .deposit)]
        let interest = computeCashInterest(config: config, trades: trades, cashflows: cashflows, asOfDate: "2025-06-01")
        XCTAssertEqual(interest, 0)
    }

    func testCashInterestNoEvents() {
        let config = makeConfig(cashApy: 0.05)
        let interest = computeCashInterest(config: config, trades: [], cashflows: [], asOfDate: "2025-01-01")
        XCTAssertEqual(interest, 0)
    }

    func testCashInterestMultipleDeposits() {
        let config = makeConfig(cashApy: 0.04)
        let cashflows = [
            CashFlow(date: "2024-01-01", amountUsd: 5000, type: .deposit),
            CashFlow(date: "2024-07-01", amountUsd: 5000, type: .deposit),
        ]
        let interest = computeCashInterest(config: config, trades: [], cashflows: cashflows, asOfDate: "2025-01-01")
        // 5000 for 365d + 5000 for ~183d at 4%
        XCTAssertGreaterThan(interest, 200)
        XCTAssertLessThan(interest, 500)
    }

    func testCashInterestWithWithdrawal() {
        let config = makeConfig(cashApy: 0.04)
        let cashflows = [
            CashFlow(date: "2024-01-01", amountUsd: 10000, type: .deposit),
            CashFlow(date: "2024-07-01", amountUsd: 10000, type: .withdrawal),
        ]
        let interest = computeCashInterest(config: config, trades: [], cashflows: cashflows, asOfDate: "2025-01-01")
        // 10000 for ~182 days at 4%, then 0 cash for remaining ~183 days
        XCTAssertGreaterThan(interest, 0)
        XCTAssertLessThan(interest, 400)
    }

    // MARK: - Cash Available

    func testCashAvailableBasic() {
        let config = makeConfig(cashApy: 0)
        let trades = [Trade(date: "2025-01-01", amountUsd: 1000, type: .buy)]
        let cashflows = [CashFlow(date: "2024-12-31", amountUsd: 5000, type: .deposit)]
        let cash = computeCashAvailable(config: config, trades: trades, cashflows: cashflows, dividends: [], expenses: [], asOfDate: "2025-06-01")
        // 5000 deposit - 1000 buy = 4000
        XCTAssertEqual(cash, 4000, accuracy: 1.0)
    }

    func testCashAvailableWithDividendReinvest() {
        var config = makeConfig(cashApy: 0)
        config.dividend_reinvest = true
        let trades = [Trade(date: "2025-01-01", amountUsd: 1000, type: .buy)]
        let cashflows = [CashFlow(date: "2024-12-31", amountUsd: 5000, type: .deposit)]
        let dividends = [Dividend(date: "2025-03-01", amountUsd: 50)]
        let cash = computeCashAvailable(config: config, trades: trades, cashflows: cashflows, dividends: dividends, expenses: [], asOfDate: "2025-06-01")
        // 5000 - 1000 + 50 = 4050
        XCTAssertEqual(cash, 4050, accuracy: 1.0)
    }

    func testCashAvailableNoNegative() {
        let config = makeConfig(cashApy: 0)
        let trades = [Trade(date: "2025-01-01", amountUsd: 6000, type: .buy)]
        let cashflows = [CashFlow(date: "2024-12-31", amountUsd: 5000, type: .deposit)]
        let cash = computeCashAvailable(config: config, trades: trades, cashflows: cashflows, dividends: [], expenses: [], asOfDate: "2025-06-01")
        // Would be -1000 but capped at 0
        XCTAssertEqual(cash, 0, accuracy: 0.01)
    }

    /// Deposit 1000, buy 1000, then sell from 2000 of equity.
    private func soldFund(accumulate: Bool, shares: Double?, sellAmount: Double) -> FundData {
        let config = makeConfig(cashApy: 0, accumulate: accumulate)
        let entries = [
            FundEntry(date: "2025-01-01", value: 0, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 1000, shares: shares == nil ? nil : 10),
            FundEntry(date: "2025-03-01", value: 2000, action: .SELL, amount: sellAmount,
                      shares: shares.map { $0 * sellAmount / 2000 }),
        ]
        return FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)
    }

    func testCashAvailableIncludesSaleProceeds() {
        for accumulate in [false, true] {
            for shares in [nil, 10.0] as [Double?] {
                for sellAmount in [500.0, 2000.0] {
                    let fund = soldFund(accumulate: accumulate, shares: shares, sellAmount: sellAmount)
                    let state = computeFundMetricsForFund(fund, asOfDate: "2025-06-01").state
                    XCTAssertEqual(state.cashAvailableUsd, sellAmount, accuracy: 0.01,
                                   "accumulate=\(accumulate) shares=\(String(describing: shares)) sell=\(sellAmount)")
                }
            }
        }
    }

    func testSaleProceedsFundFullSizeBuy() {
        var fund = soldFund(accumulate: true, shares: 10, sellAmount: 500)
        fund.entries.append(FundEntry(date: "2025-05-01", value: 600, action: .HOLD))
        let state = computeFundMetricsForFund(fund, asOfDate: "2025-05-01").state

        let recommendation = computeRecommendation(config: fund.config, state: state)

        XCTAssertEqual(recommendation?.action, .BUY)
        XCTAssertEqual(recommendation?.amount ?? 0, 200, accuracy: 0.01)
    }

    // MARK: - Entry Rows

    func testComputeEntryRowsBasic() {
        let config = makeConfig(accumulate: true)
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 20),
            FundEntry(date: "2024-04-01", value: 1100, action: .HOLD, dividend: 25),
            FundEntry(date: "2024-07-01", value: 1200, action: .HOLD),
        ]

        let rows = computeEntryRows(entries: entries, config: config)
        XCTAssertEqual(rows.count, 3)

        // First entry: just bought
        XCTAssertEqual(rows[0].invested, 1000, accuracy: 0.01)
        XCTAssertEqual(rows[0].extracted, 0, accuracy: 0.01)
        XCTAssertFalse(rows[0].isClosingEntry)

        // Dividend entry
        XCTAssertEqual(rows[1].sumDividends, 25, accuracy: 0.01)

        // Third entry: 200 unrealized + 25 realized dividends = 225 liquid
        XCTAssertEqual(rows[2].unrealized, 200, accuracy: 0.01)
    }

    func testComputeEntryRowsFullLiquidation() {
        let config = makeConfig(accumulate: true)
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 20),
            FundEntry(date: "2024-06-01", value: 500, action: .SELL, amount: 500, shares: 20),
        ]

        let rows = computeEntryRows(entries: entries, config: config)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows[1].isClosingEntry)
    }

    func testComputeEntryRowsDerivatives() {
        var config = FundConfig()
        config.fund_type = .derivatives
        let entries = [
            FundEntry(date: "2025-01-01", value: 0, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2025-01-02", value: 0, action: .BUY, amount: 1000, price: 1000, contracts: 1, fee: 1),
            FundEntry(date: "2025-01-10", value: 0, action: .SELL, amount: 1200, price: 1200, contracts: 1, fee: 1),
        ]

        let rows = computeEntryRows(entries: entries, config: config)
        XCTAssertEqual(rows.count, 3)
        // After sell: realized = 1200 - 1000 = 200
        XCTAssertEqual(rows[2].realized, 200, accuracy: 0.01)
    }

    // MARK: - Portfolio Metrics

    func testPortfolioMetricsMultipleFunds() {
        let config1 = makeConfig()
        let entries1 = [
            FundEntry(date: "2024-06-01", value: 1000, action: .BUY, amount: 1000, shares: 20, fund_size: 5000),
            FundEntry(date: "2025-01-01", value: 1200, action: .HOLD, fund_size: 5000),
        ]
        let fund1 = FundData(platform: "test", ticker: "AAPL", config: config1, entries: entries1)

        let config2 = makeConfig(fundType: .crypto, targetApy: 0.15)
        let entries2 = [
            FundEntry(date: "2024-06-01", value: 500, action: .BUY, amount: 500, shares: 0.01, fund_size: 3000),
            FundEntry(date: "2025-01-01", value: 700, action: .HOLD, fund_size: 3000),
        ]
        let fund2 = FundData(platform: "test", ticker: "BTC", config: config2, entries: entries2)

        let cashConfig = makeConfig(fundType: .cash)
        let cashEntries = [
            FundEntry(date: "2024-01-01", value: 5000, cash: 5000, action: .DEPOSIT, amount: 5000),
        ]
        let cashFund = FundData(platform: "test", ticker: "cash", config: cashConfig, entries: cashEntries)

        let portfolio = computePortfolioMetrics([fund1, fund2, cashFund], asOfDate: "2025-01-01")

        XCTAssertEqual(portfolio.activeFunds, 3)
        XCTAssertEqual(portfolio.closedFunds, 0)
        XCTAssertEqual(portfolio.funds.count, 3)
        XCTAssertEqual(portfolio.states.count, 3)
        // fund1.currentValue=1200, fund2.currentValue=700, cashFund.currentValue=5000
        XCTAssertEqual(portfolio.totalValue, 6900, accuracy: 0.01)
        // fund1.fundSize=5000 (fund_size field), fund2.fundSize=3000, cashFund.fundSize=5000 (cash value)
        XCTAssertEqual(portfolio.totalFundSize, 13000, accuracy: 0.01)
        // Cash balance should include the cash fund
        XCTAssertEqual(portfolio.cashBalance, 5000, accuracy: 0.01)
    }

    func testPortfolioMetricsWithClosedFund() {
        let config = makeConfig(status: .closed)
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000),
            FundEntry(date: "2024-06-01", value: 1200, action: .SELL, amount: 1200),
        ]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        let portfolio = computePortfolioMetrics([fund], asOfDate: "2025-01-01")
        XCTAssertEqual(portfolio.activeFunds, 0)
        XCTAssertEqual(portfolio.closedFunds, 1)
    }

    func testPortfolioMetricsEmpty() {
        let portfolio = computePortfolioMetrics([], asOfDate: "2025-01-01")
        XCTAssertEqual(portfolio.activeFunds, 0)
        XCTAssertEqual(portfolio.closedFunds, 0)
        XCTAssertEqual(portfolio.totalValue, 0)
        XCTAssertEqual(portfolio.funds.count, 0)
    }

    func testPortfolioMetricsFundShares() {
        let config = makeConfig()
        let entries1 = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 20, fund_size: 5000),
            FundEntry(date: "2025-01-01", value: 1200, action: .HOLD, fund_size: 5000),
        ]
        let fund1 = FundData(platform: "test", ticker: "A", config: config, entries: entries1)

        let entries2 = [
            FundEntry(date: "2024-01-01", value: 2000, action: .BUY, amount: 2000, shares: 40, fund_size: 8000),
            FundEntry(date: "2025-01-01", value: 2400, action: .HOLD, fund_size: 8000),
        ]
        let fund2 = FundData(platform: "test", ticker: "B", config: config, entries: entries2)

        let portfolio = computePortfolioMetrics([fund1, fund2], asOfDate: "2025-01-01")

        // Both funds should have fund share percentages that sum to ~1.0
        let totalPct = portfolio.funds.reduce(0.0) { $0 + $1.fundSharesPct }
        XCTAssertEqual(totalPct, 1.0, accuracy: 0.01)
    }

    // MARK: - resolveCashFundId

    func testResolveCashFundIdDefault() {
        let config = FundConfig()
        XCTAssertEqual(resolveCashFundId(config: config, platform: "coinbase"), "coinbase-cash")
    }

    func testResolveCashFundIdCustom() {
        var config = FundConfig()
        config.cash_fund = "robinhood-savings"
        XCTAssertEqual(resolveCashFundId(config: config, platform: "coinbase"), "robinhood-savings")
    }

    // MARK: - Manage Cash = false

    func testManageCashFalseResolution() {
        var config = makeConfig(manageCash: false)
        config.manage_cash = false

        let entries = [
            FundEntry(date: "2024-06-01", value: 1000, action: .BUY, amount: 1000, shares: 20),
            FundEntry(date: "2025-01-01", value: 1200, action: .HOLD),
        ]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        let cashConfig = makeConfig(fundType: .cash)
        let cashEntries = [
            FundEntry(date: "2024-01-01", value: 5000, cash: 5000, action: .DEPOSIT, amount: 5000),
        ]
        let cashFund = FundData(platform: "test", ticker: "cash", config: cashConfig, entries: cashEntries)

        let portfolio = computePortfolioMetrics([fund, cashFund], asOfDate: "2025-01-01")

        // The fund with manage_cash=false should resolve cash from the cash fund
        let fundState = portfolio.states[0]
        XCTAssertEqual(fundState.cashAvailableUsd, 5000, accuracy: 0.01)
    }

    // MARK: - Actionable Funds Edge Cases

    func testActionableFundsDerivativesSkipped() {
        var config = FundConfig()
        config.fund_type = .derivatives
        config.status = .active
        config.interval_days = 1
        let entries = [FundEntry(date: "2025-01-01", value: 1000)]
        let fund = FundData(platform: "test", ticker: "PERP", config: config, entries: entries)

        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-15")
        XCTAssertEqual(actionable.count, 0)
    }

    func testActionableFundsNoEntries() {
        let config = makeConfig()
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: [])

        // 2025-03-14 is a Friday (trading day for stocks)
        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-14")
        // New funds with no entries are immediately actionable (need first action)
        XCTAssertEqual(actionable.count, 1)
        XCTAssertEqual(actionable.first?.fund.id, fund.id)
    }

    func testActionableFundsNotYetDue() {
        var config = makeConfig()
        config.interval_days = 7
        let entries = [FundEntry(date: "2025-03-13", value: 1000, action: .BUY, amount: 500)]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-14")
        XCTAssertEqual(actionable.count, 0) // Only 1 day since last entry, interval is 7
    }

    func testActionableFundsDueToday() {
        var config = makeConfig()
        config.interval_days = 7
        let entries = [FundEntry(date: "2025-03-07", value: 1000, action: .BUY, amount: 500)]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        // 2025-03-14 is a Friday (trading day)
        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-14")
        XCTAssertEqual(actionable.count, 1)
        XCTAssertEqual(actionable[0].daysOverdue, 0)
    }

    func testActionableFundsSortedByOverdue() {
        let config = makeConfig()
        let fund1 = FundData(platform: "test", ticker: "A", config: config,
                             entries: [FundEntry(date: "2025-02-01", value: 1000, action: .BUY, amount: 100)])
        let fund2 = FundData(platform: "test", ticker: "B", config: config,
                             entries: [FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 100)])

        // 2025-03-14 is a Friday (trading day)
        let actionable = computeActionableFunds([fund1, fund2], asOfDate: "2025-03-14")
        XCTAssertEqual(actionable.count, 2)
        // fund2 is more overdue (older last entry)
        XCTAssertGreaterThan(actionable[0].daysOverdue, actionable[1].daysOverdue)
    }

    /// Reproduces the M1 CASH / SAVE scenario: a trading fund with manage_cash=false
    /// draws from a platform cash fund whose balance is zero, but the trading fund has
    /// margin_enabled with available margin headroom — so buys can execute without cash.
    /// The cash fund should NOT trigger a "Deposit cash to start DCA" alert in that case.
    func testActionableFundsSkipsCashDepositWhenMarginAvailable() {
        // Trading fund: manage_cash=false, margin_enabled=true, overdue buy
        var trading = makeConfig(manageCash: false)
        trading.margin_enabled = true
        let tradingEntries = [
            FundEntry(date: "2025-02-01", value: 1000, action: .BUY, amount: 100,
                      margin_available: 500),
        ]
        let tradingFund = FundData(platform: "m1", ticker: "SAVE", config: trading, entries: tradingEntries)

        // Empty cash fund on same platform
        var cash = makeConfig(fundType: .cash)
        cash.manage_cash = true
        let cashFund = FundData(platform: "m1", ticker: "cash", config: cash,
                                entries: [FundEntry(date: "2025-02-01", value: 0, cash: 0)])

        // 2025-03-14 is a Friday — SAVE is overdue
        let actionable = computeActionableFunds([tradingFund, cashFund], asOfDate: "2025-03-14")

        // SAVE should be actionable, but the cash fund should NOT be flagged for deposit
        XCTAssertTrue(actionable.contains { $0.fund.id == tradingFund.id })
        XCTAssertFalse(actionable.contains { $0.needsCashDeposit },
                       "Cash fund must not alert when dependent fund has available margin")
    }

    /// Same scenario, but the trading fund has NO margin available — the cash fund
    /// alert is expected to fire because the overdue fund genuinely needs cash.
    func testActionableFundsFiresCashDepositWhenNoMargin() {
        var trading = makeConfig(manageCash: false)
        trading.margin_enabled = false
        let tradingEntries = [
            FundEntry(date: "2025-02-01", value: 1000, action: .BUY, amount: 100),
        ]
        let tradingFund = FundData(platform: "m1", ticker: "SAVE", config: trading, entries: tradingEntries)

        var cash = makeConfig(fundType: .cash)
        cash.manage_cash = true
        let cashFund = FundData(platform: "m1", ticker: "cash", config: cash,
                                entries: [FundEntry(date: "2025-02-01", value: 0, cash: 0)])

        let actionable = computeActionableFunds([tradingFund, cashFund], asOfDate: "2025-03-14")
        XCTAssertTrue(actionable.contains { $0.needsCashDeposit && $0.fund.id == cashFund.id })
    }

    /// Regression: a same-day deposit recorded AFTER a withdrawal that zeroed the
    /// cash fund must clear the "Deposit cash to start DCA" alert. `max(by:)` keeps
    /// the first same-date entry (the $0 withdrawal), masking the later deposit.
    func testActionableFundsClearsCashDepositAfterSameDayDeposit() {
        var trading = makeConfig(manageCash: false)
        trading.margin_enabled = false
        let tradingFund = FundData(platform: "m1", ticker: "SAVE", config: trading,
                                   entries: [FundEntry(date: "2025-02-01", value: 1000, action: .BUY, amount: 100)])

        var cash = makeConfig(fundType: .cash)
        cash.manage_cash = true
        let cashEntries = [
            FundEntry(date: "2025-03-14", value: 0, cash: 0, action: .WITHDRAW, amount: 100),
            FundEntry(date: "2025-03-14", value: 10000, cash: 10000, action: .DEPOSIT, amount: 10000),
        ]
        let cashFund = FundData(platform: "m1", ticker: "cash", config: cash, entries: cashEntries)

        let actionable = computeActionableFunds([tradingFund, cashFund], asOfDate: "2025-03-14")
        XCTAssertTrue(actionable.contains { $0.fund.id == tradingFund.id })
        XCTAssertFalse(actionable.contains { $0.needsCashDeposit },
                       "Same-day deposit after a zeroing withdrawal must clear the cash-deposit alert")
    }

    // MARK: - Recommendation Edge Cases

    func testRecommendationNoFundType() {
        let config = FundConfig()
        let state = FundState()
        XCTAssertNil(computeRecommendation(config: config, state: state))
    }

    func testRecommendationManageCashFalse() {
        var config = makeConfig()
        config.manage_cash = false

        let state = FundState(
            cashAvailableUsd: 5000,
            expectedTargetUsd: 550,
            actualValueUsd: 500,
            startInputUsd: 500,
            gainUsd: 0,
            gainPct: 0,
            targetDiffUsd: -50
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .BUY)
        // When manage_cash=false, buy amount is the limit (not capped by cash)
        XCTAssertEqual(rec!.amount, 100, accuracy: 0.01)
    }

    func testRecommendationHoldWhenNoCashAndNoManage() {
        var config = makeConfig()
        config.manage_cash = false

        let state = FundState(
            cashAvailableUsd: 0,
            expectedTargetUsd: 550,
            actualValueUsd: 500,
            startInputUsd: 500,
            gainUsd: 0,
            gainPct: 0,
            targetDiffUsd: -50
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .HOLD)
    }

    // MARK: - FundSummary

    func testFundSummaryComputation() {
        let config = makeConfig()
        let entries = [
            FundEntry(date: "2024-06-01", value: 1000, action: .BUY, amount: 1000, shares: 20, fund_size: 5000),
            FundEntry(date: "2025-01-01", value: 1200, action: .HOLD, fund_size: 5000),
        ]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        let summary = FundSummary(fund, asOfDate: "2025-01-01")

        XCTAssertFalse(summary.isCash)
        XCTAssertTrue(summary.features.allowsRecommendations)
        XCTAssertEqual(summary.currentValue, 1200, accuracy: 0.01)
        XCTAssertNotNil(summary.recommendation)
        XCTAssertNil(summary.closedMetrics)
    }

    func testFundSummaryClosedFund() {
        let config = makeConfig(status: .closed)
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 20),
            FundEntry(date: "2024-06-01", value: 1200, action: .SELL, amount: 1200, shares: 20),
        ]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        let summary = FundSummary(fund, asOfDate: "2025-01-01")

        XCTAssertNil(summary.recommendation)
        XCTAssertNotNil(summary.closedMetrics)
        XCTAssertEqual(summary.closedMetrics!.totalInvestedUsd, 1000, accuracy: 0.01)
        XCTAssertEqual(summary.closedMetrics!.totalReturnedUsd, 1200, accuracy: 0.01)
    }

    func testFundSummaryEffectiveMetricsPreferClosedMetricsAndFallBackForActiveOrNilClosedMetrics() throws {
        // 1. Closed fund with closedMetrics: staggered purchases before a full sale make
        // time-weighted fund size ($1,500) diverge from closed total invested ($2,000), so
        // closedMetrics.apy differs from raw APY and effective properties must prefer closedMetrics.
        let closedConfig = makeConfig(status: .closed)
        let closedEntries = [
            FundEntry(date: "2024-01-01", value: 1_000, action: .BUY, amount: 1_000, shares: 10),
            FundEntry(date: "2024-04-01", value: 1_000, action: .BUY, amount: 1_000, shares: 10),
            FundEntry(date: "2024-07-01", value: 2_400, action: .SELL, amount: 2_400, shares: 20),
        ]
        let closedFund = FundData(platform: "test", ticker: "AAPL", config: closedConfig, entries: closedEntries)
        let closedSummary = FundSummary(closedFund, asOfDate: "2026-01-01")
        let closedMetrics = try XCTUnwrap(closedSummary.closedMetrics)

        XCTAssertNotEqual(closedMetrics.apy, closedSummary.realizedAPY)
        XCTAssertNotEqual(closedMetrics.apy, closedSummary.liquidAPY)
        XCTAssertEqual(closedSummary.effectiveRealized, closedMetrics.netGainUsd, accuracy: 0.0001)
        XCTAssertEqual(closedSummary.effectiveRealizedAPY, closedMetrics.apy, accuracy: 0.0001)
        XCTAssertEqual(closedSummary.effectiveLiquidGain, closedMetrics.netGainUsd, accuracy: 0.0001)
        XCTAssertEqual(closedSummary.effectiveLiquidAPY, closedMetrics.apy, accuracy: 0.0001)

        // 2. Closed fund without closedMetrics (empty entries): falls back to state/metrics values.
        let emptyClosedFund = FundData(platform: "test", ticker: "EMPTY", config: closedConfig, entries: [])
        let fallbackMetrics = FundMetrics(
            id: emptyClosedFund.id,
            platform: emptyClosedFund.platform,
            ticker: emptyClosedFund.ticker,
            status: .closed,
            fundType: .stock,
            category: nil,
            fundSize: 5_000,
            currentValue: 0,
            startInput: 5_000,
            daysActive: 120,
            timeWeightedFundSize: 5_000,
            realizedGains: 320,
            unrealizedGains: -40,
            realizedAPY: 0.14,
            liquidAPY: 0.11,
            projectedAnnualReturn: 0,
            gainUsd: -40,
            gainPct: 0,
            totalDividends: 0,
            totalExpenses: 0,
            totalCashInterest: 0
        )
        var fallbackState = FundState()
        fallbackState.realizedGainsUsd = 320
        let nilClosedSummary = FundSummary(
            emptyClosedFund,
            metrics: fallbackMetrics,
            state: fallbackState,
            asOfDate: "2026-01-01"
        )

        XCTAssertNil(nilClosedSummary.closedMetrics)
        XCTAssertEqual(nilClosedSummary.effectiveRealized, 320, accuracy: 0.0001)
        XCTAssertEqual(nilClosedSummary.effectiveRealizedAPY, 0.14, accuracy: 0.0001)
        XCTAssertEqual(nilClosedSummary.effectiveLiquidGain, 280, accuracy: 0.0001)
        XCTAssertEqual(nilClosedSummary.effectiveLiquidAPY, 0.11, accuracy: 0.0001)

        // 3. Active fund: closedMetrics is nil and effective metrics match active state/metrics.
        let activeConfig = makeConfig(status: .active)
        let activeEntries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-07-01", value: 1250, action: .HOLD, dividend: 50),
        ]
        let activeFund = FundData(platform: "test", ticker: "MSFT", config: activeConfig, entries: activeEntries)
        let activeSummary = FundSummary(activeFund, asOfDate: "2025-01-01")

        XCTAssertNil(activeSummary.closedMetrics)
        XCTAssertEqual(activeSummary.effectiveRealized, activeSummary.state.realizedGainsUsd, accuracy: 0.0001)
        XCTAssertEqual(activeSummary.effectiveRealizedAPY, activeSummary.realizedAPY, accuracy: 0.0001)
        XCTAssertEqual(activeSummary.effectiveLiquidGain, activeSummary.liquidGain, accuracy: 0.0001)
        XCTAssertEqual(activeSummary.effectiveLiquidAPY, activeSummary.liquidAPY, accuracy: 0.0001)
    }

    func testFundSummaryLiquidGainIncludesDerivativesFundingInterestRebates() throws {
        var derivConfig = FundConfig(fund_type: .derivatives, status: .active)
        derivConfig.contract_multiplier = 0.01
        derivConfig.initial_margin_rate = 0.25
        derivConfig.maintenance_margin_rate = 0.20

        let derivEntries: [FundEntry] = [
            FundEntry(date: "2025-01-01", value: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2025-01-02", value: 1000, action: .BUY, amount: 500, price: 50, contracts: 10, fee: 2),
            FundEntry(date: "2025-01-03", value: 1000, action: .FUNDING, amount: 15),
            FundEntry(date: "2025-01-04", value: 1000, action: .INTEREST, amount: 7),
            FundEntry(date: "2025-01-05", value: 1000, action: .REBATE, amount: 4),
            FundEntry(date: "2025-01-06", value: 1000, action: .SELL, amount: 240, price: 60, contracts: 4, fee: 1),
        ]
        let derivFund = FundData(platform: "coinbasetest", ticker: "BTC-PERP", config: derivConfig, entries: derivEntries)
        let derivSummary = FundSummary(derivFund, asOfDate: "2025-01-06")
        let chartPoints = computeDerivativesChartData(entries: derivEntries, config: derivConfig)
        let entryRows = computeDerivativesEntryRows(entries: derivEntries)
        let lastPoint = try XCTUnwrap(chartPoints.last)
        let lastRow = try XCTUnwrap(entryRows.last)

        // Trade realized = 240 - 200 = 40; unrealized = (60 - 50) * 6 = 60;
        // funding (15) + interest (7) + rebates (4) = 26 -> liquidPL = 126.
        XCTAssertEqual(derivSummary.metrics.realizedGains, 40, accuracy: 0.01)
        XCTAssertEqual(derivSummary.state.realizedGainsUsd, 40, accuracy: 0.01)
        XCTAssertEqual(derivSummary.liquidGain, 126, accuracy: 0.01)
        XCTAssertEqual(derivSummary.liquidGain, derivSummary.state.gainUsd, accuracy: 1e-9)
        XCTAssertEqual(derivSummary.liquidGain, lastPoint.liquidPL, accuracy: 1e-9)
        XCTAssertEqual(derivSummary.liquidGain, lastRow.liquidPnl, accuracy: 1e-9)

        // Non-derivatives funds keep unrealizedGains + realizedGains unchanged.
        let spotConfig = makeConfig(fundType: .stock)
        let spotEntries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10, fund_size: 2000),
            FundEntry(date: "2025-02-01", value: 1200, action: .HOLD, dividend: 25, fund_size: 2000),
        ]
        let spotFund = FundData(platform: "test", ticker: "VOO", config: spotConfig, entries: spotEntries)
        let spotSummary = FundSummary(spotFund, asOfDate: "2025-02-01")
        XCTAssertEqual(
            spotSummary.liquidGain,
            spotSummary.metrics.unrealizedGains + spotSummary.metrics.realizedGains,
            accuracy: 1e-9
        )

        // Closed derivatives funds still populate closedMetrics for ClosedFundStateCard routing.
        var closedConfig = derivConfig
        closedConfig.status = .closed
        let closedFund = FundData(platform: "coinbasetest", ticker: "BTC-PERP", config: closedConfig, entries: derivEntries)
        let closedSummary = FundSummary(closedFund, asOfDate: "2025-01-06")
        XCTAssertNotNil(closedSummary.closedMetrics)
    }

    func testActiveFundStateCardDerivativesLabelsCollateralAndRealizedColor() {
        // Derivatives vs spot/cash labels.
        XCTAssertEqual(
            ActiveFundStateCard.labels(for: .derivatives),
            ActiveFundStateCard.DisplayLabels(
                basisLabel: "Cost Basis",
                valueLabel: "Equity",
                cashLabel: "Margin Balance"
            )
        )
        for nonDerivatives in [FundType.stock, .crypto, .cash, nil] {
            XCTAssertEqual(
                ActiveFundStateCard.labels(for: nonDerivatives),
                ActiveFundStateCard.DisplayLabels(
                    basisLabel: "Invested",
                    valueLabel: "Asset Value",
                    cashLabel: "Cash"
                )
            )
        }

        // Leveraged (>1x) derivatives position: freeCollateral (metrics.cash) is negative,
        // while Margin Balance binds to summary.metrics.fundSize (positive effective margin balance).
        var derivConfig = FundConfig(fund_type: .derivatives, status: .active)
        derivConfig.initial_margin_rate = 0.25
        let leveragedEntries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2025-01-02", value: 1000, action: .BUY, amount: 2500, price: 50, contracts: 50, fee: 5),
        ]
        let leveragedFund = FundData(platform: "coinbasetest", ticker: "BTC-PERP", config: derivConfig, entries: leveragedEntries)
        let leveragedSummary = FundSummary(leveragedFund, asOfDate: "2025-01-02")
        XCTAssertLessThan(leveragedSummary.metrics.cash, 0, "Leveraged >1x freeCollateral is negative")
        XCTAssertEqual(ActiveFundStateCard.cashAmount(for: leveragedSummary) ?? -1, leveragedSummary.metrics.fundSize, accuracy: 0.01)
        XCTAssertEqual(ActiveFundStateCard.cashAmount(for: leveragedSummary) ?? -1, 995, accuracy: 0.01)

        // Flat/empty active derivatives fund shows $0.00 margin balance.
        let emptyDerivFund = FundData(platform: "coinbasetest", ticker: "ETH-PERP", config: derivConfig, entries: [])
        let emptyDerivSummary = FundSummary(emptyDerivFund, asOfDate: "2025-01-02")
        XCTAssertEqual(ActiveFundStateCard.cashAmount(for: emptyDerivSummary) ?? -1, 0, accuracy: 0.01)

        // Non-derivatives respect manage_cash and bind to metrics.cash.
        let spotManaged = FundData(
            platform: "test",
            ticker: "AAPL",
            config: makeConfig(fundType: .stock, manageCash: true),
            entries: [FundEntry(date: "2025-01-01", value: 1000, cash: 500, action: .BUY, amount: 1000, shares: 10, fund_size: 1500)]
        )
        let spotManagedSummary = FundSummary(spotManaged, asOfDate: "2025-01-01")
        XCTAssertEqual(ActiveFundStateCard.cashAmount(for: spotManagedSummary) ?? -1, spotManagedSummary.metrics.cash, accuracy: 0.01)

        let spotExternalCash = FundData(
            platform: "test",
            ticker: "MSFT",
            config: makeConfig(fundType: .stock, manageCash: false),
            entries: [FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10)]
        )
        let spotExternalSummary = FundSummary(spotExternalCash, asOfDate: "2025-01-01")
        XCTAssertNil(ActiveFundStateCard.cashAmount(for: spotExternalSummary))

        // Realized P&L color: neutral for zero (-0.0 and +0.0), mint for gains, destructive for losses.
        XCTAssertEqual(ActiveFundStateCard.realizedColor(for: 0), .textPrimary)
        XCTAssertEqual(ActiveFundStateCard.realizedColor(for: -0.0), .textPrimary)
        XCTAssertEqual(ActiveFundStateCard.realizedColor(for: 125.50), .brandMint)
        XCTAssertEqual(ActiveFundStateCard.realizedColor(for: -42.25), .destructiveText)
    }

    func testFundSummaryIsDueForAction() {
        var config = makeConfig()
        config.interval_days = 7
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        let summary = FundSummary(fund, asOfDate: "2025-01-15")
        // 14 days since last entry, interval is 7 -> due
        XCTAssertTrue(summary.isDueForAction)
    }

    func testFundSummaryIsDueForActionExcludesNonActionableFunds() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ]
        let asOfDate = "2025-01-15"

        // Cash fund with a positive interval_days (matching bundled coinbasetest-cash.json) is not due on its own.
        let cashConfig = makeConfig(fundType: .cash, intervalDays: 7)
        let cashFund = FundData(platform: "coinbasetest", ticker: "cash", config: cashConfig, entries: entries)
        XCTAssertFalse(FundSummary(cashFund, asOfDate: asOfDate).isDueForAction)

        // Derivatives fund with a positive interval_days is never due.
        let derivConfig = makeConfig(fundType: .derivatives, intervalDays: 7)
        let derivFund = FundData(platform: "coinbase", ticker: "PERP", config: derivConfig, entries: entries)
        XCTAssertFalse(FundSummary(derivFund, asOfDate: asOfDate).isDueForAction)

        // Closed fund is never due.
        let closedConfig = makeConfig(fundType: .stock, status: .closed, intervalDays: 7)
        let closedFund = FundData(platform: "broker", ticker: "AAPL", config: closedConfig, entries: entries)
        XCTAssertFalse(FundSummary(closedFund, asOfDate: asOfDate).isDueForAction)

        // Trading fund with nil interval_days is never due.
        var nilIntervalConfig = makeConfig(fundType: .crypto, intervalDays: 7)
        nilIntervalConfig.interval_days = nil
        let nilIntervalFund = FundData(platform: "coinbase", ticker: "NILINT", config: nilIntervalConfig, entries: entries)
        XCTAssertFalse(FundSummary(nilIntervalFund, asOfDate: asOfDate).isDueForAction)

        // Trading fund with zero interval_days is never due.
        let zeroIntervalConfig = makeConfig(fundType: .crypto, intervalDays: 0)
        let zeroIntervalFund = FundData(platform: "coinbase", ticker: "ZEROINT", config: zeroIntervalConfig, entries: entries)
        XCTAssertFalse(FundSummary(zeroIntervalFund, asOfDate: asOfDate).isDueForAction)

        // Active trading fund with positive interval_days past its interval remains due.
        let activeCryptoConfig = makeConfig(fundType: .crypto, intervalDays: 7)
        let activeCryptoFund = FundData(platform: "coinbase", ticker: "BTC", config: activeCryptoConfig, entries: entries)
        XCTAssertTrue(FundSummary(activeCryptoFund, asOfDate: asOfDate).isDueForAction)
    }

    // MARK: - Closed Fund Metrics Edge Cases

    func testClosedFundMetricsShortDuration() {
        let trades = [
            Trade(date: "2024-06-01", amountUsd: 1000, type: .buy),
            Trade(date: "2024-06-02", amountUsd: 1010, type: .sell),
        ]

        let metrics = computeClosedFundMetrics(
            trades: trades, dividends: [], expenses: [],
            cashInterest: 0, startDate: "2024-06-01", endDate: "2024-06-02"
        )

        XCTAssertEqual(metrics.totalInvestedUsd, 1000)
        XCTAssertEqual(metrics.totalReturnedUsd, 1010)
        XCTAssertEqual(metrics.netGainUsd, 10, accuracy: 0.01)
        XCTAssertEqual(metrics.durationDays, 1)
        // Very short duration: APY = returnPct directly (duration <= 3)
        XCTAssertEqual(metrics.apy, 0.01, accuracy: 0.001)
    }

    func testClosedFundMetricsLoss() {
        let trades = [
            Trade(date: "2024-01-01", amountUsd: 1000, type: .buy),
            Trade(date: "2024-07-01", amountUsd: 800, type: .sell),
        ]

        let metrics = computeClosedFundMetrics(
            trades: trades, dividends: [], expenses: [],
            cashInterest: 0, startDate: "2024-01-01", endDate: "2024-07-01"
        )

        XCTAssertEqual(metrics.netGainUsd, -200, accuracy: 0.01)
        XCTAssertEqual(metrics.returnPct, -0.20, accuracy: 0.001)
        XCTAssertLessThan(metrics.apy, 0)
    }

    // MARK: - Closed Fund History Cache

    /// Produces a closed-fund FundData with a small known history.
    private func makeClosedFund(cashApy: Double = 0.044) -> FundData {
        var config = makeConfig(status: .closed, cashApy: cashApy)
        config.fund_type = .stock
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-06-01", value: 1200, action: .SELL, amount: 1200, shares: 10),
        ]
        return FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)
    }

    func testHistoryFingerprintIsDeterministic() {
        // Same fund instantiated twice must produce the same fingerprint — Swift's per-process-seeded
        // `Hasher` was the original bug; this guards against regressing to it.
        let a = makeClosedFund()
        let b = makeClosedFund()
        XCTAssertEqual(FundSummary.historyFingerprint(for: a), FundSummary.historyFingerprint(for: b))
        // SHA-256 hex string.
        XCTAssertEqual(FundSummary.historyFingerprint(for: a).count, 64)
    }

    func testHistoryFingerprintIsInvariantToEntryStorageOrder() {
        // Same entries in different storage order MUST produce the same fingerprint —
        // otherwise an out-of-order edit (or a TSV that wasn't appended chronologically)
        // would invalidate the cache despite identical metrics.
        var configA = makeConfig(status: .closed)
        configA.fund_type = .stock
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-03-15", value: 1100, action: .HOLD),
            FundEntry(date: "2024-06-01", value: 1200, action: .SELL, amount: 1200, shares: 10),
        ]
        let fundA = FundData(platform: "test", ticker: "AAPL", config: configA, entries: entries)
        let fundB = FundData(platform: "test", ticker: "AAPL", config: configA, entries: entries.reversed())
        XCTAssertEqual(FundSummary.historyFingerprint(for: fundA), FundSummary.historyFingerprint(for: fundB))
    }

    func testHistoryFingerprintChangesWhenEntriesChange() {
        var fund = makeClosedFund()
        let before = FundSummary.historyFingerprint(for: fund)
        fund.entries.append(FundEntry(date: "2024-07-01", value: 0, action: .WITHDRAW, amount: 1200))
        XCTAssertNotEqual(before, FundSummary.historyFingerprint(for: fund))
    }

    func testHistoryFingerprintChangesWhenCashAPYChanges() {
        // cash_apy feeds computeCashInterest → closed metrics. Fingerprint MUST react to it.
        let a = makeClosedFund(cashApy: 0.04)
        let b = makeClosedFund(cashApy: 0.05)
        XCTAssertNotEqual(FundSummary.historyFingerprint(for: a), FundSummary.historyFingerprint(for: b))
    }

    func testHistoryFingerprintDistinguishesNilFromSentinelValue() {
        // Regression: previous encoding used `?? -1` as a nil sentinel, so an entry with
        // `amount == -1` collided with `amount == nil`. New encoding uses explicit S/N tags.
        var configA = makeConfig(status: .closed)
        configA.fund_type = .stock
        let fundA = FundData(
            platform: "test", ticker: "AAPL", config: configA,
            entries: [FundEntry(date: "2024-01-01", value: 100, action: .BUY, amount: -1)]
        )
        let fundB = FundData(
            platform: "test", ticker: "AAPL", config: configA,
            entries: [FundEntry(date: "2024-01-01", value: 100, action: .BUY, amount: nil)]
        )
        XCTAssertNotEqual(FundSummary.historyFingerprint(for: fundA), FundSummary.historyFingerprint(for: fundB))
    }

    func testEmptyHistoryClosedFundProducesNoMetricsOrFingerprint() {
        // Empty entries → no real data to compute metrics from; getFundStartDate([]) returns
        // today and endDate would fall back to asOfDate, producing a negative durationDays
        // when asOfDate < today (backtest / historical view). Skip caching AND skip emitting
        // metrics so the UI's closedMetrics-nil branch shows nothing instead of garbage.
        var config = makeConfig(status: .closed)
        config.fund_type = .stock
        let fund = FundData(platform: "test", ticker: "EMPTY", config: config, entries: [])
        let summary = FundSummary(fund, asOfDate: "2025-01-01")
        XCTAssertNil(summary.closedHistoryFingerprint)
        XCTAssertNil(summary.closedMetrics)
    }

    func testClosedMetricsCacheHitReturnsStoredValue() {
        // Stash an obviously-wrong cached value under the *correct* fingerprint — if buildClosedMetrics
        // hits the cache, we get the wrong value back, proving the cache path is taken.
        var fund = makeClosedFund()
        let fingerprint = FundSummary.historyFingerprint(for: fund)
        let sentinel = ClosedFundMetrics(
            totalInvestedUsd: 99999, totalReturnedUsd: 88888,
            totalDividendsUsd: 0, totalCashInterestUsd: 0, totalExpensesUsd: 0,
            netGainUsd: 77777, returnPct: 0.5, apy: 1.5,
            startDate: "2024-01-01", endDate: "2024-06-01", durationDays: 365
        )
        fund.config.history_cache = FundHistoryCache(entryFingerprint: fingerprint, closedMetrics: sentinel)

        let summary = FundSummary(fund, asOfDate: "2025-01-01")
        XCTAssertEqual(summary.closedMetrics?.totalInvestedUsd, 99999)
        XCTAssertEqual(summary.closedMetrics?.netGainUsd, 77777)
    }

    func testClosedMetricsCacheMissOnFingerprintMismatch() throws {
        // Stale cache with a fingerprint that no longer matches — must be ignored and recomputed.
        var fund = makeClosedFund()
        let stale = ClosedFundMetrics(
            totalInvestedUsd: 99999, totalReturnedUsd: 88888,
            totalDividendsUsd: 0, totalCashInterestUsd: 0, totalExpensesUsd: 0,
            netGainUsd: 77777, returnPct: 0.5, apy: 1.5,
            startDate: "2024-01-01", endDate: "2024-06-01", durationDays: 365
        )
        fund.config.history_cache = FundHistoryCache(entryFingerprint: "stale-hash", closedMetrics: stale)

        let summary = FundSummary(fund, asOfDate: "2025-01-01")
        let metrics = try XCTUnwrap(summary.closedMetrics)
        XCTAssertEqual(metrics.totalInvestedUsd, 1000, accuracy: 0.01)
        XCTAssertEqual(metrics.totalReturnedUsd, 1200, accuracy: 0.01)
    }

    /// Reference `Data`-based SHA-256 encoder mirroring the original `historyFingerprint`
    /// implementation (unconditional `.sorted { $0.date < $1.date }` + `Data(...)` allocations)
    /// so equivalence tests verify byte-identical digests across persisted caches.
    private func referenceDataHistoryFingerprint(for fund: FundData) -> String {
        let sortedEntries = fund.entries.sorted { $0.date < $1.date }
        var hasher = SHA256()
        func feed(_ s: String) { hasher.update(data: Data(s.utf8)) }
        func feedDouble(_ d: Double) {
            var bits = d.bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { hasher.update(data: Data($0)) }
        }
        func feedOptDouble(_ d: Double?) {
            if let v = d { feed("S"); feedDouble(v) } else { feed("N") }
        }
        func feedOptStr(_ s: String?) {
            if let v = s { feed("S"); feed(v) } else { feed("N") }
        }
        let manageCash = fund.config.manage_cash == true
        let effectiveCashApy = manageCash ? (fund.config.cash_apy ?? 0) : 0
        feed("cache_version:v1\n")
        feed("status:\(fund.config.status?.rawValue ?? "")\n")
        feed("manage_cash:\(manageCash)\n")
        feed("cash_apy:"); feedDouble(effectiveCashApy); feed("\n")
        feed("count:\(sortedEntries.count)\n")
        for e in sortedEntries {
            feed(e.date); feed("|")
            feedDouble(e.value); feed("|")
            feedOptStr(e.action?.rawValue); feed("|")
            feedOptDouble(e.amount); feed("|")
            feedOptDouble(e.shares); feed("|")
            feedOptDouble(e.dividend); feed("|")
            feedOptDouble(e.expense); feed("\n")
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func testHistoryFingerprintMatchesReferenceDataEncodingAcrossEdgeCases() {
        // Non-contiguous bridged NSString (UTF-16 backing) exercises the `withUTF8` fallback in `feed(_:)`.
        let bridgedRaw = "2024-05-01-bridged-utf16"
        let utf16Units = Array(bridgedRaw.utf16)
        let bridgedDate = NSString(characters: utf16Units, length: utf16Units.count) as String

        let entries: [FundEntry] = [
            // All optionals nil
            FundEntry(date: "2024-01-01", value: 0.0),
            // Negative values and all optionals present
            FundEntry(
                date: "2024-02-15",
                value: -125.75,
                action: .BUY,
                amount: -1.0,
                shares: -2.5,
                dividend: -0.01,
                expense: -5.25
            ),
            // Partial optionals with positive values
            FundEntry(
                date: "2024-03-10",
                value: 1500.5,
                action: .SELL,
                amount: 750.25,
                shares: nil,
                dividend: 12.34,
                expense: nil
            ),
            // Bridged NSString date with nil action and explicit 0.0 fields
            FundEntry(
                date: bridgedDate,
                value: 0.0,
                action: nil,
                amount: 0.0,
                shares: 0.0,
                dividend: 0.0,
                expense: 0.0
            ),
        ]

        // manage_cash = true vs false (including varying cash_apy while manage_cash = false)
        let configManaged = makeConfig(status: .closed, cashApy: 0.045, manageCash: true)
        let configUnmanagedA = makeConfig(status: .closed, cashApy: 0.045, manageCash: false)
        let configUnmanagedB = makeConfig(status: .closed, cashApy: 0.099, manageCash: false)

        let fundManaged = FundData(platform: "test", ticker: "EDGE", config: configManaged, entries: entries)
        let fundUnmanagedA = FundData(platform: "test", ticker: "EDGE", config: configUnmanagedA, entries: entries)
        let fundUnmanagedB = FundData(platform: "test", ticker: "EDGE", config: configUnmanagedB, entries: entries)

        XCTAssertEqual(
            FundSummary.historyFingerprint(for: fundManaged),
            referenceDataHistoryFingerprint(for: fundManaged)
        )
        XCTAssertEqual(
            FundSummary.historyFingerprint(for: fundUnmanagedA),
            referenceDataHistoryFingerprint(for: fundUnmanagedA)
        )
        XCTAssertEqual(
            FundSummary.historyFingerprint(for: fundUnmanagedB),
            referenceDataHistoryFingerprint(for: fundUnmanagedB)
        )
        // Flipping cash_apy when manage_cash == false remains a cache hit
        XCTAssertEqual(
            FundSummary.historyFingerprint(for: fundUnmanagedA),
            FundSummary.historyFingerprint(for: fundUnmanagedB)
        )
        XCTAssertNotEqual(
            FundSummary.historyFingerprint(for: fundManaged),
            FundSummary.historyFingerprint(for: fundUnmanagedA)
        )

        // -0.0 vs 0.0 must match reference bitPattern encoding and remain distinct
        let posZeroFund = FundData(
            platform: "test",
            ticker: "ZERO",
            config: configManaged,
            entries: [FundEntry(date: "2024-01-01", value: 0.0, action: .HOLD, amount: 0.0)]
        )
        let negZeroFund = FundData(
            platform: "test",
            ticker: "ZERO",
            config: configManaged,
            entries: [FundEntry(date: "2024-01-01", value: -0.0, action: .HOLD, amount: -0.0)]
        )
        XCTAssertEqual(
            FundSummary.historyFingerprint(for: posZeroFund),
            referenceDataHistoryFingerprint(for: posZeroFund)
        )
        XCTAssertEqual(
            FundSummary.historyFingerprint(for: negZeroFund),
            referenceDataHistoryFingerprint(for: negZeroFund)
        )
        XCTAssertNotEqual(
            FundSummary.historyFingerprint(for: posZeroFund),
            FundSummary.historyFingerprint(for: negZeroFund)
        )
    }

    func testHistoryFingerprintMatchesReferenceForOutOfOrderAndSameDateTies() {
        let config = makeConfig(status: .closed, cashApy: 0.04, manageCash: true)

        // Out-of-order entries with multiple same-date ties
        let outOfOrderEntries: [FundEntry] = [
            FundEntry(date: "2024-03-01", value: 1300, action: .SELL, amount: 300, shares: 3),
            FundEntry(date: "2024-01-15", value: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2024-01-15", value: 1000, action: .BUY, amount: 500, shares: 5),
            FundEntry(date: "2024-03-01", value: 1000, action: .WITHDRAW, amount: 300),
            FundEntry(date: "2024-02-01", value: 1150, action: .HOLD, dividend: 15),
        ]
        // Same-date ties already in chronological order (fast-path in sortedChronologically)
        let sortedWithTies: [FundEntry] = [
            outOfOrderEntries[1],
            outOfOrderEntries[2],
            outOfOrderEntries[4],
            outOfOrderEntries[0],
            outOfOrderEntries[3],
        ]
        // Reversed relative order for same-date ties must produce a distinct hash
        let swappedSameDateTies: [FundEntry] = [
            outOfOrderEntries[2],
            outOfOrderEntries[1],
            outOfOrderEntries[4],
            outOfOrderEntries[0],
            outOfOrderEntries[3],
        ]

        let outOfOrderFund = FundData(platform: "test", ticker: "TIES", config: config, entries: outOfOrderEntries)
        let sortedFund = FundData(platform: "test", ticker: "TIES", config: config, entries: sortedWithTies)
        let swappedFund = FundData(platform: "test", ticker: "TIES", config: config, entries: swappedSameDateTies)

        let outOfOrderDigest = FundSummary.historyFingerprint(for: outOfOrderFund)
        let sortedDigest = FundSummary.historyFingerprint(for: sortedFund)
        let swappedDigest = FundSummary.historyFingerprint(for: swappedFund)

        XCTAssertEqual(outOfOrderDigest, referenceDataHistoryFingerprint(for: outOfOrderFund))
        XCTAssertEqual(sortedDigest, referenceDataHistoryFingerprint(for: sortedFund))
        XCTAssertEqual(swappedDigest, referenceDataHistoryFingerprint(for: swappedFund))
        XCTAssertEqual(outOfOrderDigest, sortedDigest)
        XCTAssertNotEqual(sortedDigest, swappedDigest)

        // Verify FundSummary.buildClosedMetrics computes the same fingerprint and hits persisted cache
        var cachedFund = outOfOrderFund
        let sentinel = ClosedFundMetrics(
            totalInvestedUsd: 12345, totalReturnedUsd: 23456,
            totalDividendsUsd: 0, totalCashInterestUsd: 0, totalExpensesUsd: 0,
            netGainUsd: 11111, returnPct: 0.9, apy: 1.2,
            startDate: "2024-01-15", endDate: "2024-03-01", durationDays: 46
        )
        cachedFund.config.history_cache = FundHistoryCache(
            entryFingerprint: referenceDataHistoryFingerprint(for: outOfOrderFund),
            closedMetrics: sentinel
        )
        let summary = FundSummary(cachedFund, asOfDate: "2025-01-01")
        XCTAssertEqual(summary.closedHistoryFingerprint, outOfOrderDigest)
        XCTAssertEqual(summary.closedMetrics?.totalInvestedUsd, 12345)
    }

    func testClosedFundHistoryFingerprintBenchmark() {
        var config = makeConfig(status: .closed, cashApy: 0.044, manageCash: true)
        config.fund_type = .stock

        let entryCount = 5_000
        var entries: [FundEntry] = []
        entries.reserveCapacity(entryCount)

        var year = 2010
        var month = 1
        var day = 1
        var value = 1000.0
        for i in 0..<entryCount {
            let date = String(format: "%04d-%02d-%02d", year, month, day)
            if i == 0 {
                entries.append(FundEntry(date: date, value: 0, action: .DEPOSIT, amount: 100_000))
            } else if i == entryCount - 1 {
                entries.append(FundEntry(date: date, value: value, action: .SELL, amount: value, shares: 100))
            } else if i % 25 == 0 {
                entries.append(FundEntry(date: date, value: value, action: .SELL, amount: 150, shares: 1, dividend: 5))
                value = max(100, value - 140)
            } else if i % 10 == 0 {
                entries.append(FundEntry(date: date, value: value, action: .HOLD, dividend: 2.5, expense: 0.25))
            } else {
                entries.append(FundEntry(date: date, value: value, action: .BUY, amount: 100, shares: 1))
                value += 101
            }
            day += 1
            if day > 28 {
                day = 1
                month += 1
                if month > 12 {
                    month = 1
                    year += 1
                }
            }
        }

        let fund = FundData(platform: "bench", ticker: "CLOSED5K", config: config, entries: entries)
        let streamingFingerprint = FundSummary.historyFingerprint(for: fund)
        let referenceFingerprint = referenceDataHistoryFingerprint(for: fund)
        XCTAssertEqual(streamingFingerprint, referenceFingerprint)

        // Confirm FundSummary hits persisted cache on the 5,000-entry closed fund
        var cachedFund = fund
        let sentinel = ClosedFundMetrics(
            totalInvestedUsd: 50_000, totalReturnedUsd: 65_000,
            totalDividendsUsd: 500, totalCashInterestUsd: 100, totalExpensesUsd: 50,
            netGainUsd: 15_550, returnPct: 0.311, apy: 0.12,
            startDate: "2010-01-01", endDate: entries[entryCount - 1].date, durationDays: 5000
        )
        cachedFund.config.history_cache = FundHistoryCache(
            entryFingerprint: referenceFingerprint,
            closedMetrics: sentinel
        )
        let summary = FundSummary(cachedFund, asOfDate: "2026-01-01")
        XCTAssertEqual(summary.closedHistoryFingerprint, referenceFingerprint)
        XCTAssertEqual(summary.closedMetrics?.totalInvestedUsd, 50_000)

        let clock = ContinuousClock()
        let iterations = 10

        let optimizedDuration = clock.measure {
            for _ in 0..<iterations {
                _ = FundSummary.historyFingerprint(for: fund)
            }
        }
        let baselineDuration = clock.measure {
            for _ in 0..<iterations {
                _ = referenceDataHistoryFingerprint(for: fund)
            }
        }

        XCTAssertGreaterThan(optimizedDuration, .zero)
        XCTAssertGreaterThan(baselineDuration, .zero)
    }

    // MARK: - Audit Entries

    @MainActor func testBuildAuditEntries() {
        let fund1 = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
                FundEntry(date: "2025-01-08", value: 1100, action: .HOLD),
            ]
        )
        let fund2 = FundData(
            platform: "robinhood", ticker: "AAPL",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-05", value: 200, action: .BUY, amount: 200),
            ]
        )

        let auditEntries = FundDataStore.buildAuditEntries(from: [fund1, fund2])
        XCTAssertEqual(auditEntries.count, 3)
        // Sorted reverse chronological
        XCTAssertEqual(auditEntries[0].date, "2025-01-08")
        XCTAssertEqual(auditEntries[1].date, "2025-01-05")
        XCTAssertEqual(auditEntries[2].date, "2025-01-01")
    }

    @MainActor func testAuditTotalsIncludeAllMatchingRowsAndKeepRepeatedDepositsDistinct() {
        let buy = FundEntry(date: "2025-01-02", value: 100, action: .BUY, amount: 10, dividend: 1)
        let sell = FundEntry(date: "2025-01-01", value: 100, action: .SELL, amount: 40)
        let fund = FundData(platform: "one", ticker: "ABC", config: FundConfig(),
                            entries: [sell] + Array(repeating: buy, count: 501))
        let other = FundData(platform: "two", ticker: "abc", config: FundConfig(), entries: [sell])
        let rows = FundDataStore.buildAuditEntries(from: [fund, other])
        let report = AuditTrailView.Report(rows, platform: "one", ticker: "ab")
        XCTAssertEqual(report.entries.count, 502)
        XCTAssertEqual(Set(report.entries.map(\.id)).count, 502)
        XCTAssertEqual(report.buys, 5010)
        XCTAssertEqual(report.sells, 40)
        XCTAssertEqual(report.dividends, 501)
        let day = AuditTrailView.Report(rows, action: .SELL, from: "2025-01-01", to: "2025-01-01")
        XCTAssertEqual(day.sells, 80)
        XCTAssertEqual(day.buys, 0)
    }

    @MainActor func testAuditReportHoldFilterIncludesNilActions() {
        let fund = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
                FundEntry(date: "2025-01-05", value: 1050, action: nil, dividend: 12),
                FundEntry(date: "2025-01-10", value: 1100, action: .HOLD),
                FundEntry(date: "2025-01-15", value: 900, action: .SELL, amount: 200),
            ]
        )
        let rows = FundDataStore.buildAuditEntries(from: [fund])

        let holdReport = AuditTrailView.Report(rows, action: .HOLD)
        XCTAssertEqual(holdReport.entries.count, 2)
        XCTAssertEqual(Set(holdReport.entries.map(\.date)), ["2025-01-05", "2025-01-10"])
        XCTAssertEqual(holdReport.buys, 0)
        XCTAssertEqual(holdReport.sells, 0)
        XCTAssertEqual(holdReport.dividends, 12)

        let buyReport = AuditTrailView.Report(rows, action: .BUY)
        XCTAssertEqual(buyReport.entries.count, 1)
        XCTAssertEqual(buyReport.entries.first?.date, "2025-01-01")
    }

    @MainActor func testAuditDefaultFromDateUsesEarliestValidEntryDate() {
        let entries = [
            AuditEntry(id: "1", date: "2025-03-15", ticker: "btc", platform: "coinbase", fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 100, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "2", date: "not-a-date", ticker: "btc", platform: "coinbase", fundId: "coinbase-btc", value: 1000, action: nil, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "3", date: "2024-06-01", ticker: "eth", platform: "coinbase", fundId: "coinbase-eth", value: 500, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
        ]

        let defaultFrom = AuditTrailView.defaultFromDate(for: entries)
        XCTAssertEqual(isoDateFormatter.string(from: defaultFrom), "2024-06-01")
    }

    @MainActor func testAuditDefaultFromDateFallbackAndClamping() {
        let reference = parseISODate("2025-05-01")
        let fallbackNoTo = AuditTrailView.defaultFromDate(for: [], referenceDate: reference)
        XCTAssertEqual(isoDateFormatter.string(from: fallbackNoTo), "2025-04-01")

        let dateTo = parseISODate("2025-04-15")
        let fallbackWithTo = AuditTrailView.defaultFromDate(for: [], dateTo: dateTo, referenceDate: reference)
        XCTAssertEqual(isoDateFormatter.string(from: fallbackWithTo), "2025-03-16")

        let malformedOnly = [
            AuditEntry(id: "bad", date: "invalid", ticker: "btc", platform: "coinbase", fundId: "coinbase-btc", value: 100, action: nil, amount: nil, dividend: nil, expense: nil, notes: nil),
        ]
        let fallbackMalformed = AuditTrailView.defaultFromDate(for: malformedOnly, referenceDate: reference)
        XCTAssertEqual(isoDateFormatter.string(from: fallbackMalformed), "2025-04-01")

        let laterEntry = [
            AuditEntry(id: "late", date: "2025-06-01", ticker: "btc", platform: "coinbase", fundId: "coinbase-btc", value: 100, action: .BUY, amount: 50, dividend: nil, expense: nil, notes: nil),
        ]
        let clampedToDateTo = AuditTrailView.defaultFromDate(for: laterEntry, dateTo: dateTo, referenceDate: reference)
        XCTAssertEqual(isoDateFormatter.string(from: clampedToDateTo), "2025-04-15")
    }

    @MainActor func testAuditDateClampingAndInvertedRangeDetection() {
        let earlier = parseISODate("2025-01-10")
        let later = parseISODate("2025-02-20")

        XCTAssertEqual(AuditTrailView.clampedFromDate(later, dateTo: earlier), earlier)
        XCTAssertEqual(AuditTrailView.clampedFromDate(earlier, dateTo: later), earlier)
        XCTAssertEqual(AuditTrailView.clampedFromDate(later, dateTo: nil), later)

        XCTAssertEqual(AuditTrailView.clampedToDate(earlier, dateFrom: later), later)
        XCTAssertEqual(AuditTrailView.clampedToDate(later, dateFrom: earlier), later)
        XCTAssertEqual(AuditTrailView.clampedToDate(earlier, dateFrom: nil), earlier)

        XCTAssertEqual(AuditTrailView.defaultToDate(dateFrom: later, referenceDate: earlier), later)
        XCTAssertEqual(AuditTrailView.defaultToDate(dateFrom: earlier, referenceDate: later), later)

        XCTAssertTrue(AuditTrailView.isDateRangeInverted(from: later, to: earlier))
        XCTAssertFalse(AuditTrailView.isDateRangeInverted(from: earlier, to: later))
        XCTAssertFalse(AuditTrailView.isDateRangeInverted(from: earlier, to: earlier))
        XCTAssertFalse(AuditTrailView.isDateRangeInverted(from: later, to: nil))
        XCTAssertFalse(AuditTrailView.isDateRangeInverted(from: nil, to: earlier))
    }

    @MainActor func testBuildAuditEntriesEmpty() {
        let entries = FundDataStore.buildAuditEntries(from: [])
        XCTAssertEqual(entries.count, 0)
    }

    @MainActor func testAuditDebounceAppliesEmptyImmediatelyAndCancelsSupersededQuery() async {
        // Empty string must return immediately without waiting for the debounce delay.
        let immediate = await AuditTrailView.debouncedQuery(for: "", delay: .seconds(10))
        XCTAssertEqual(immediate, "")

        // Non-empty query settles after the debounce delay.
        let settled = await AuditTrailView.debouncedQuery(for: "AAPL", delay: .milliseconds(25))
        XCTAssertEqual(settled, "AAPL")

        // Rapid typing cancels prior pending debounce tasks.
        let cancelledTask = Task { @MainActor in
            await AuditTrailView.debouncedQuery(for: "A", delay: .seconds(5))
        }
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        XCTAssertNil(cancelledResult, "cancelled debounce task must discard superseded query")
    }

    @MainActor func testAuditComputeReportOffMainMatchesSyncAndRespectsCancellation() async {
        let fund1 = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, dividend: 5),
                FundEntry(date: "2025-01-08", value: 1200, action: .SELL, amount: 250, dividend: 10),
            ]
        )
        let fund2 = FundData(
            platform: "robinhood", ticker: "BTCO",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-05", value: 300, action: .BUY, amount: 300, dividend: 2),
            ]
        )
        let rows = FundDataStore.buildAuditEntries(from: [fund1, fund2])

        let syncReport = AuditTrailView.Report(
            rows,
            platform: "coinbase",
            action: nil,
            ticker: "bt",
            from: "2025-01-01",
            to: "2025-01-08"
        )
        let asyncReport = await AuditTrailView.computeReportOffMain(
            entries: rows,
            platform: "coinbase",
            action: nil,
            ticker: "bt",
            from: "2025-01-01",
            to: "2025-01-08"
        )
        XCTAssertEqual(asyncReport?.entries.map(\.id), syncReport.entries.map(\.id))
        XCTAssertEqual(asyncReport?.buys ?? -1, syncReport.buys, accuracy: 0.001)
        XCTAssertEqual(asyncReport?.sells ?? -1, syncReport.sells, accuracy: 0.001)
        XCTAssertEqual(asyncReport?.dividends ?? -1, syncReport.dividends, accuracy: 0.001)

        // Cancelled task must return nil so stale background reports never overwrite newer state.
        let cancelledTask = Task { @MainActor in
            await AuditTrailView.computeReportOffMain(entries: rows, ticker: "bt")
        }
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        XCTAssertNil(cancelledResult, "cancelled off-main report task must discard stale result")
    }

    @MainActor func testAuditLargePortfolio5000EntriesSortAndFilterParity() async {
        let platforms = ["coinbase", "robinhood", "fidelity", "schwab", "vanguard"]
        let tickers = ["AAPL", "MSFT", "NVDA", "BTC", "ETH"]
        var funds: [FundData] = []
        funds.reserveCapacity(25)

        for pIdx in 0..<5 {
            for tIdx in 0..<5 {
                var entries: [FundEntry] = []
                entries.reserveCapacity(200)
                for day in 0..<200 {
                    let year = 2020 + (day / 120)
                    let month = ((day % 120) / 10) + 1
                    let dom = (day % 10) + 1
                    let date = String(format: "%04d-%02d-%02d", year, month, dom)
                    let action: FundAction = (day % 3 == 0) ? .BUY : ((day % 3 == 1) ? .SELL : .HOLD)
                    let amount: Double? = (action == .HOLD) ? nil : Double((day % 10 + 1) * 50)
                    let dividend: Double? = (day % 5 == 0) ? 4.5 : nil
                    entries.append(FundEntry(
                        date: date,
                        value: 1000 + Double(day * 10),
                        action: action,
                        amount: amount,
                        dividend: dividend
                    ))
                }
                funds.append(FundData(
                    platform: platforms[pIdx],
                    ticker: "\(tickers[tIdx])\(pIdx)",
                    config: FundConfig(),
                    entries: entries
                ))
            }
        }

        let sorted = FundDataStore.buildAuditEntries(from: funds)
        XCTAssertEqual(sorted.count, 5000)
        XCTAssertEqual(Set(sorted.map(\.id)).count, 5000)
        for i in 1..<sorted.count {
            XCTAssertGreaterThanOrEqual(sorted[i - 1].date, sorted[i].date)
        }

        let syncReport = AuditTrailView.Report(
            sorted,
            platform: "coinbase",
            action: .BUY,
            ticker: "nvda",
            from: "2020-01-01",
            to: "2021-12-31"
        )
        let asyncReport = await AuditTrailView.computeReportOffMain(
            entries: sorted,
            platform: "coinbase",
            action: .BUY,
            ticker: "nvda",
            from: "2020-01-01",
            to: "2021-12-31"
        )
        XCTAssertEqual(asyncReport?.entries.count, syncReport.entries.count)
        XCTAssertEqual(asyncReport?.entries.map(\.id), syncReport.entries.map(\.id))
        XCTAssertEqual(asyncReport?.buys ?? -1, syncReport.buys, accuracy: 0.001)
        XCTAssertEqual(asyncReport?.sells ?? -1, syncReport.sells, accuracy: 0.001)
        XCTAssertEqual(asyncReport?.dividends ?? -1, syncReport.dividends, accuracy: 0.001)
    }

    @MainActor func testAuditReportStateOpeningPopulatedAuditAndChangingFiltersBeforeSettlement() async throws {
        let fund1 = FundData(
            platform: "coinbase", ticker: "BTC",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, dividend: 5),
                FundEntry(date: "2025-01-08", value: 1200, action: .SELL, amount: 250),
            ]
        )
        let fund2 = FundData(
            platform: "robinhood", ticker: "AAPL",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-05", value: 300, action: .BUY, amount: 300, dividend: 2),
            ]
        )
        let rows = FundDataStore.buildAuditEntries(from: [fund1, fund2])

        // 1. Opening a populated audit must not display an empty $0 report before computation settles.
        var state = AuditTrailView.ReportState()
        let initialKey = AuditTrailView.FilterKey(
            revision: 1, platform: nil, action: nil, ticker: "", dateFrom: nil, dateTo: nil
        )
        XCTAssertNil(state.currentReport(for: initialKey), "initial open must show loading instead of an empty placeholder")
        XCTAssertTrue(state.isUpdating(for: initialKey))
        XCTAssertFalse(state.hasCompletedOnce)

        let computedInitial = await AuditTrailView.computeReportOffMain(entries: rows)
        let initialReport = try XCTUnwrap(computedInitial)
        XCTAssertTrue(state.publish(initialReport, for: initialKey, currentVisibleKey: initialKey))
        XCTAssertFalse(state.isUpdating(for: initialKey))
        XCTAssertTrue(state.hasCompletedOnce)
        XCTAssertEqual(state.currentReport(for: initialKey)?.entries.count, 3)
        XCTAssertEqual(state.currentReport(for: initialKey)?.buys ?? -1, 800, accuracy: 0.001)

        // 2. Changing platform/action/date/ticker filters immediately hides the prior report
        //    so stale totals/rows are never rendered under the new filter selection.
        let coinbaseKey = AuditTrailView.FilterKey(
            revision: 1, platform: "coinbase", action: nil, ticker: "", dateFrom: nil, dateTo: nil
        )
        XCTAssertNil(state.currentReport(for: coinbaseKey), "prior unfiltered totals must not be shown under new platform filter")
        XCTAssertTrue(state.isUpdating(for: coinbaseKey))

        // 3. If the user changes filters again (action + ticker + date) before the in-flight
        //    result for `coinbaseKey` settles, publishing the stale result must be rejected.
        let computedCoinbase = await AuditTrailView.computeReportOffMain(entries: rows, platform: "coinbase")
        let coinbaseReport = try XCTUnwrap(computedCoinbase)
        let fromDate = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01
        let toDate = Date(timeIntervalSince1970: 1_736_121_600)   // 2025-01-06
        let robinhoodBuyKey = AuditTrailView.FilterKey(
            revision: 1, platform: "robinhood", action: .BUY, ticker: "aa",
            dateFrom: fromDate, dateTo: toDate
        )
        XCTAssertFalse(
            state.publish(coinbaseReport, for: coinbaseKey, currentVisibleKey: robinhoodBuyKey),
            "stale off-main report must not publish when visible filters have moved on"
        )
        XCTAssertNil(state.currentReport(for: robinhoodBuyKey))
        XCTAssertTrue(state.isUpdating(for: robinhoodBuyKey))

        // 4. Once the matching report settles, it publishes and becomes visible.
        let computedRobinhood = await AuditTrailView.computeReportOffMain(
            entries: rows,
            platform: "robinhood",
            action: .BUY,
            ticker: "aa",
            from: "2025-01-01",
            to: "2025-01-06"
        )
        let robinhoodReport = try XCTUnwrap(computedRobinhood)
        XCTAssertTrue(state.publish(robinhoodReport, for: robinhoodBuyKey, currentVisibleKey: robinhoodBuyKey))
        XCTAssertFalse(state.isUpdating(for: robinhoodBuyKey))
        XCTAssertEqual(state.currentReport(for: robinhoodBuyKey)?.entries.count, 1)
        XCTAssertEqual(state.currentReport(for: robinhoodBuyKey)?.buys ?? -1, 300, accuracy: 0.001)

        // 5. A genuinely empty completed result is distinct from loading/updating.
        let emptyFilterKey = AuditTrailView.FilterKey(
            revision: 1, platform: nil, action: nil, ticker: "ZZZZ", dateFrom: nil, dateTo: nil
        )
        XCTAssertNil(state.currentReport(for: emptyFilterKey))
        let computedEmpty = await AuditTrailView.computeReportOffMain(entries: rows, ticker: "ZZZZ")
        let emptyReport = try XCTUnwrap(computedEmpty)
        XCTAssertTrue(state.publish(emptyReport, for: emptyFilterKey, currentVisibleKey: emptyFilterKey))
        let settledEmpty = try XCTUnwrap(state.currentReport(for: emptyFilterKey))
        XCTAssertTrue(settledEmpty.entries.isEmpty)
        XCTAssertEqual(settledEmpty.buys, 0)

        // 6. Store revision bump invalidates the visible match until recomputed.
        let rev2Key = AuditTrailView.FilterKey(
            revision: 2, platform: nil, action: nil, ticker: "ZZZZ", dateFrom: nil, dateTo: nil
        )
        XCTAssertNil(state.currentReport(for: rev2Key))
        XCTAssertTrue(state.isUpdating(for: rev2Key))
    }

    @MainActor func testAuditTickerDebounceHidesPriorReportUntilSettled() async throws {
        let rows = FundDataStore.buildAuditEntries(from: [
            FundData(
                platform: "coinbase", ticker: "BTC", config: FundConfig(),
                entries: [FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500)]
            ),
            FundData(
                platform: "robinhood", ticker: "AAPL", config: FundConfig(),
                entries: [FundEntry(date: "2025-01-02", value: 400, action: .BUY, amount: 400)]
            ),
        ])

        var state = AuditTrailView.ReportState()
        let baseKey = AuditTrailView.FilterKey(
            revision: 1, platform: nil, action: nil, ticker: "", dateFrom: nil, dateTo: nil
        )
        let computedBase = await AuditTrailView.computeReportOffMain(entries: rows)
        let baseReport = try XCTUnwrap(computedBase)
        XCTAssertTrue(state.publish(baseReport, for: baseKey, currentVisibleKey: baseKey))
        XCTAssertEqual(state.currentReport(for: baseKey)?.entries.count, 2)

        // User types "B" — while debounce is still pending, visible key immediately switches to updating.
        let typingBKey = AuditTrailView.FilterKey(
            revision: 1, platform: nil, action: nil, ticker: "B", dateFrom: nil, dateTo: nil
        )
        XCTAssertNil(state.currentReport(for: typingBKey))
        XCTAssertTrue(state.isUpdating(for: typingBKey))

        // Debounce for "B" is superseded by "BTC".
        let supersededDebounce = Task { @MainActor in
            await AuditTrailView.debouncedQuery(for: "B", delay: .seconds(5))
        }
        supersededDebounce.cancel()
        let cancelledValue = await supersededDebounce.value
        XCTAssertNil(cancelledValue)

        let debouncedTicker = await AuditTrailView.debouncedQuery(for: "BTC", delay: .milliseconds(25))
        let settledTicker = try XCTUnwrap(debouncedTicker)
        let settledKey = AuditTrailView.FilterKey(
            revision: 1, platform: nil, action: nil, ticker: settledTicker, dateFrom: nil, dateTo: nil
        )
        let computedBTC = await AuditTrailView.computeReportOffMain(entries: rows, ticker: settledTicker)
        let btcReport = try XCTUnwrap(computedBTC)
        XCTAssertTrue(state.publish(btcReport, for: settledKey, currentVisibleKey: settledKey))
        XCTAssertEqual(state.currentReport(for: settledKey)?.entries.count, 1)
        XCTAssertEqual(state.currentReport(for: settledKey)?.buys ?? -1, 500, accuracy: 0.001)
    }

    @MainActor func testAuditDisplayedReportRetainsStaleReportDuringRefreshAndRejectsOutOfOrderPublish() async throws {
        let rows = FundDataStore.buildAuditEntries(from: [
            FundData(
                platform: "coinbase", ticker: "BTC", config: FundConfig(),
                entries: [FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, expense: 12.5)]
            ),
            FundData(
                platform: "robinhood", ticker: "AAPL", config: FundConfig(),
                entries: [FundEntry(date: "2025-01-02", value: 400, action: .BUY, amount: 400, expense: 3.25)]
            ),
        ])

        var state = AuditTrailView.ReportState()
        let initialKey = AuditTrailView.FilterKey(
            revision: 1, platform: nil, action: nil, ticker: "", dateFrom: nil, dateTo: nil
        )
        // Before first report settles, displayedReport and exportableEntries are nil.
        XCTAssertNil(state.displayedReport(for: initialKey))
        XCTAssertNil(state.exportableEntries(for: initialKey))
        XCTAssertFalse(state.isRefreshing(for: initialKey))
        XCTAssertTrue(state.isUpdating(for: initialKey))

        let computedInitial = await AuditTrailView.computeReportOffMain(entries: rows)
        let initialReport = try XCTUnwrap(computedInitial)
        XCTAssertTrue(state.publish(initialReport, for: initialKey, currentVisibleKey: initialKey))
        XCTAssertEqual(state.displayedReport(for: initialKey)?.entries.count, 2)
        XCTAssertEqual(state.exportableEntries(for: initialKey)?.count, 2)
        XCTAssertFalse(state.isRefreshing(for: initialKey))

        // While typing a search query, displayedReport retains the previous settled report
        // and isRefreshing becomes true, but exportableEntries is nil so stale broader data
        // cannot be exported during debounce/recomputation.
        let typingKey = AuditTrailView.FilterKey(
            revision: 1, platform: nil, action: nil, ticker: "B", dateFrom: nil, dateTo: nil
        )
        let retained = try XCTUnwrap(state.displayedReport(for: typingKey))
        XCTAssertEqual(retained.entries.count, 2)
        XCTAssertEqual(retained.expenses, 15.75, accuracy: 0.001)
        XCTAssertNil(state.exportableEntries(for: typingKey), "export must be disabled while stale during filter debounce")
        XCTAssertTrue(state.isRefreshing(for: typingKey))

        // Out-of-order stale report for "B" is discarded once user advances to "AAPL".
        let computedB = await AuditTrailView.computeReportOffMain(entries: rows, ticker: "B")
        let bReport = try XCTUnwrap(computedB)
        let finalKey = AuditTrailView.FilterKey(
            revision: 1, platform: nil, action: nil, ticker: "AAPL", dateFrom: nil, dateTo: nil
        )
        XCTAssertFalse(state.publish(bReport, for: typingKey, currentVisibleKey: finalKey))
        XCTAssertEqual(state.displayedReport(for: finalKey)?.entries.count, 2, "rejected stale publish must not overwrite displayed report")
        XCTAssertNil(state.exportableEntries(for: finalKey), "export must remain disabled until narrowed filter settles")
        XCTAssertTrue(state.isRefreshing(for: finalKey))

        // Settling the final key replaces the displayed report and re-enables export with only the narrowed entries.
        let computedAAPL = await AuditTrailView.computeReportOffMain(entries: rows, ticker: "AAPL")
        let aaplReport = try XCTUnwrap(computedAAPL)
        XCTAssertTrue(state.publish(aaplReport, for: finalKey, currentVisibleKey: finalKey))
        XCTAssertEqual(state.displayedReport(for: finalKey)?.entries.count, 1)
        XCTAssertEqual(state.exportableEntries(for: finalKey)?.map(\.ticker), ["AAPL"])
        XCTAssertEqual(state.displayedReport(for: finalKey)?.expenses ?? -1, 3.25, accuracy: 0.001)
        XCTAssertFalse(state.isRefreshing(for: finalKey))

        // Store revision bump also disables export until the new revision settles.
        let rev2Key = AuditTrailView.FilterKey(
            revision: 2, platform: nil, action: nil, ticker: "AAPL", dateFrom: nil, dateTo: nil
        )
        XCTAssertNotNil(state.displayedReport(for: rev2Key))
        XCTAssertNil(state.exportableEntries(for: rev2Key), "export must be disabled while stale across store revision bump")

        // Settling an empty filter result keeps export disabled.
        let emptyKey = AuditTrailView.FilterKey(
            revision: 2, platform: nil, action: nil, ticker: "ZZZZ", dateFrom: nil, dateTo: nil
        )
        let computedEmpty = await AuditTrailView.computeReportOffMain(entries: rows, ticker: "ZZZZ")
        let emptyReport = try XCTUnwrap(computedEmpty)
        XCTAssertTrue(state.publish(emptyReport, for: emptyKey, currentVisibleKey: emptyKey))
        XCTAssertNil(state.exportableEntries(for: emptyKey))
    }

    @MainActor func testAuditReportAggregatesExpensesAndMatchesNotesCaseInsensitively() async throws {
        let fund1 = FundData(
            platform: "coinbase", ticker: "BTC", config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, dividend: 5, expense: 12.50, notes: "Tax-loss harvest Q1"),
                FundEntry(date: "2025-01-08", value: 1200, action: .SELL, amount: 250, expense: 4.25, notes: "Wire fee"),
            ]
        )
        let fund2 = FundData(
            platform: "robinhood", ticker: "AAPL", config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-05", value: 300, action: .HOLD, dividend: 2, expense: nil, notes: "Quarterly tax review"),
            ]
        )
        let rows = FundDataStore.buildAuditEntries(from: [fund1, fund2])

        let allReport = AuditTrailView.Report(rows)
        XCTAssertEqual(allReport.entries.count, 3)
        XCTAssertEqual(allReport.expenses, 16.75, accuracy: 0.001)

        // Notes search matches case-insensitively across tickers.
        let taxReport = AuditTrailView.Report(rows, ticker: "TAX")
        XCTAssertEqual(taxReport.entries.count, 2)
        XCTAssertEqual(Set(taxReport.entries.map(\.ticker)), Set(["BTC", "AAPL"]))
        XCTAssertEqual(taxReport.expenses, 12.50, accuracy: 0.001)

        // Ticker search still matches entries with nil or unrelated notes.
        let aaplReport = AuditTrailView.Report(rows, ticker: "aapl")
        XCTAssertEqual(aaplReport.entries.count, 1)
        XCTAssertEqual(aaplReport.entries.first?.ticker, "AAPL")
        XCTAssertEqual(aaplReport.expenses, 0, accuracy: 0.001)

        // Off-main report matches synchronous report for expenses and notes search.
        let asyncTax = await AuditTrailView.computeReportOffMain(entries: rows, ticker: "wire")
        let settledTax = try XCTUnwrap(asyncTax)
        XCTAssertEqual(settledTax.entries.count, 1)
        XCTAssertEqual(settledTax.expenses, 4.25, accuracy: 0.001)
    }

    @MainActor func testAuditReportDeterministicSortingAcrossAllColumns() {
        let rows: [AuditEntry] = [
            AuditEntry(id: "e1", date: "2025-01-02", ticker: "MSFT", platform: "schwab", fundId: "schwab-msft", value: 2000, action: .SELL, amount: 300, dividend: nil, expense: 10, notes: "b"),
            AuditEntry(id: "e2", date: "2025-01-03", ticker: "AAPL", platform: "coinbase", fundId: "coinbase-aapl", value: 1000, action: .BUY, amount: 500, dividend: 15, expense: nil, notes: "a"),
            AuditEntry(id: "e3", date: "2025-01-01", ticker: "BTC", platform: "robinhood", fundId: "robinhood-btc", value: 3000, action: nil, amount: nil, dividend: 5, expense: 25, notes: "c"),
            AuditEntry(id: "e4", date: "2025-01-02", ticker: "AAPL", platform: "coinbase", fundId: "coinbase-aapl", value: 1000, action: .BUY, amount: 100, dividend: 15, expense: 5, notes: "d"),
        ]

        // Date descending (default) with deterministic id tie-break on 2025-01-02.
        let dateDesc = AuditTrailView.Report(rows, sortColumn: .date, sortDirection: .descending)
        XCTAssertEqual(dateDesc.entries.map(\.id), ["e2", "e1", "e4", "e3"])

        let dateAsc = AuditTrailView.Report(rows, sortColumn: .date, sortDirection: .ascending)
        XCTAssertEqual(dateAsc.entries.map(\.id), ["e3", "e1", "e4", "e2"])

        // Fund ascending (tie on AAPL breaks by date descending: e2 then e4).
        let fundAsc = AuditTrailView.Report(rows, sortColumn: .fund, sortDirection: .ascending)
        XCTAssertEqual(fundAsc.entries.map(\.id), ["e2", "e4", "e3", "e1"])

        let fundDesc = AuditTrailView.Report(rows, sortColumn: .fund, sortDirection: .descending)
        XCTAssertEqual(fundDesc.entries.map(\.id), ["e1", "e3", "e2", "e4"])

        // Platform ascending.
        let platformAsc = AuditTrailView.Report(rows, sortColumn: .platform, sortDirection: .ascending)
        XCTAssertEqual(platformAsc.entries.map(\.id), ["e2", "e4", "e3", "e1"])

        // Value descending & ascending.
        let valueDesc = AuditTrailView.Report(rows, sortColumn: .value, sortDirection: .descending)
        XCTAssertEqual(valueDesc.entries.map(\.id), ["e3", "e1", "e2", "e4"])

        let valueAsc = AuditTrailView.Report(rows, sortColumn: .value, sortDirection: .ascending)
        XCTAssertEqual(valueAsc.entries.map(\.id), ["e2", "e4", "e1", "e3"])

        // Action ascending (BUY, HOLD, SELL).
        let actionAsc = AuditTrailView.Report(rows, sortColumn: .action, sortDirection: .ascending)
        XCTAssertEqual(actionAsc.entries.map(\.id), ["e2", "e4", "e3", "e1"])

        // Optional numeric columns place nil last in both directions.
        let amountDesc = AuditTrailView.Report(rows, sortColumn: .amount, sortDirection: .descending)
        XCTAssertEqual(amountDesc.entries.map(\.id), ["e2", "e1", "e4", "e3"])

        let amountAsc = AuditTrailView.Report(rows, sortColumn: .amount, sortDirection: .ascending)
        XCTAssertEqual(amountAsc.entries.map(\.id), ["e4", "e1", "e2", "e3"])

        let dividendAsc = AuditTrailView.Report(rows, sortColumn: .dividend, sortDirection: .ascending)
        XCTAssertEqual(dividendAsc.entries.map(\.id), ["e3", "e2", "e4", "e1"])

        let expenseDesc = AuditTrailView.Report(rows, sortColumn: .expense, sortDirection: .descending)
        XCTAssertEqual(expenseDesc.entries.map(\.id), ["e3", "e1", "e4", "e2"])

        let expenseAsc = AuditTrailView.Report(rows, sortColumn: .expense, sortDirection: .ascending)
        XCTAssertEqual(expenseAsc.entries.map(\.id), ["e4", "e1", "e3", "e2"])
    }

    func testAuditCSVSerializationRFC4180AndFormulaInjectionNeutralization() {
        let entries: [AuditEntry] = [
            AuditEntry(
                id: "1",
                date: "2025-01-15",
                ticker: "btc",
                platform: "coinbase",
                fundId: "coinbase-btc",
                value: 1234.5,
                action: .BUY,
                amount: 500,
                dividend: 12.34,
                expense: 3.5,
                notes: "Bought \"dip\", Q1\nline2"
            ),
            AuditEntry(
                id: "2",
                date: "2025-01-10",
                ticker: "aapl",
                platform: "robinhood",
                fundId: "robinhood-aapl",
                value: -42.1,
                action: nil,
                amount: nil,
                dividend: nil,
                expense: nil,
                notes: "=SUM(A1:A2)"
            ),
            AuditEntry(
                id: "3",
                date: "2025-01-09",
                ticker: "eth",
                platform: "kraken",
                fundId: "kraken-eth",
                value: 800,
                action: .SELL,
                amount: 200,
                dividend: nil,
                expense: 1.25,
                notes: "  +1+1\r\nnext"
            ),
        ]

        let csv = AuditTrailView.serializeCSV(entries)
        let expected = [
            "Date,Fund,Platform,Value,Action,Amount,Dividend,Expense,Notes,Interest,Fee",
            "2025-01-15,BTC,Coinbase,1234.5,BUY,500,12.34,3.5,\"Bought \"\"dip\"\", Q1\nline2\",,",
            "2025-01-10,AAPL,Robinhood,-42.1,HOLD,,,,'=SUM(A1:A2),,",
            "2025-01-09,ETH,Kraken,800,SELL,200,,1.25,\"'  +1+1\r\nnext\",,",
        ].joined(separator: "\r\n") + "\r\n"

        XCTAssertEqual(csv, expected)
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("-100"), "'-100")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("@cmd"), "'@cmd")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("\tindented"), "'\tindented")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("Normal note"), "Normal note")
    }

    func testAuditCSVPreservesUpToEightDecimalMicroAmountsAndFiltersNonFiniteValues() {
        XCTAssertEqual(AuditTrailView.formatCSVNumber(0.00012345), "0.00012345")
        XCTAssertEqual(AuditTrailView.formatCSVNumber(0.00000001), "0.00000001")
        XCTAssertEqual(AuditTrailView.formatCSVNumber(-0.00012345), "-0.00012345")
        XCTAssertEqual(AuditTrailView.formatCSVNumber(0.0), "0")
        XCTAssertEqual(AuditTrailView.formatCSVNumber(-0.0), "0")
        XCTAssertEqual(AuditTrailView.formatCSVNumber(1234.5600000000002), "1234.56")
        XCTAssertEqual(AuditTrailView.formatCSVNumber(.nan), "")
        XCTAssertEqual(AuditTrailView.formatCSVNumber(.infinity), "")
        XCTAssertEqual(AuditTrailView.formatCSVNumber(-.infinity), "")

        let microEntry = AuditEntry(
            id: "micro-1",
            date: "2025-01-20",
            ticker: "shib",
            platform: "coinbase",
            fundId: "coinbase-shib",
            value: 0.00012345,
            action: .BUY,
            amount: 0.00000001,
            dividend: 0.005,
            expense: 0.0001,
            notes: nil,
            cashInterest: 0.00025,
            fee: 0.0000005
        )
        let csv = AuditTrailView.serializeCSV([microEntry])
        let expected = [
            "Date,Fund,Platform,Value,Action,Amount,Dividend,Expense,Notes,Interest,Fee",
            "2025-01-20,SHIB,Coinbase,0.00012345,BUY,0.00000001,0.005,0.0001,,0.00025,0.0000005",
        ].joined(separator: "\r\n") + "\r\n"
        XCTAssertEqual(csv, expected)
    }

    @MainActor func testAuditCSVExportCoordinatorRespectsLockAndCleansUpTempFile() async throws {
        let sampleEntries = [
            AuditEntry(
                id: "1", date: "2025-01-15", ticker: "BTC", platform: "coinbase",
                fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 500,
                dividend: nil, expense: 2.5, notes: "test"
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "audit-csv-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let destinationURL = tempDir.appending(path: "exported.csv", directoryHint: .notDirectory)
        var createdTempURL: URL?

        let ops = AuditCSVExportCoordinator.Operations(
            writeTemporaryCSV: { entries, filename in
                let url = tempDir.appending(path: "tmp-\(filename)", directoryHint: .notDirectory)
                try AuditTrailView.serializeCSV(entries).write(to: url, atomically: true, encoding: .utf8)
                return url
            },
            writeCSVAtomically: { source, dest in
                try AuditTrailView.writeCSVAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            }
        )

        let lockedCoordinator = AuditCSVExportCoordinator(
            operations: ops,
            isUnlocked: { false },
            presentSavePanel: { _, _ in destinationURL }
        )
        let blockedOutcome = try await lockedCoordinator.exportCSV(
            entries: sampleEntries,
            suggestedFilename: "audit.csv"
        )
        XCTAssertEqual(blockedOutcome, .blockedByLock)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)))

        let liveCoordinator = AuditCSVExportCoordinator(
            operations: ops,
            isUnlocked: { true },
            presentSavePanel: { filename, _ in
                createdTempURL = tempDir.appending(path: "tmp-\(filename)", directoryHint: .notDirectory)
                return destinationURL
            }
        )

        let savedOutcome = try await liveCoordinator.exportCSV(
            entries: sampleEntries,
            suggestedFilename: "audit.csv"
        )
        XCTAssertEqual(savedOutcome, .saved(destinationURL))
        let written = try String(contentsOf: destinationURL, encoding: .utf8)
        XCTAssertEqual(written, AuditTrailView.serializeCSV(sampleEntries))
        if let tempURL = createdTempURL {
            XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path(percentEncoded: false)), "temporary CSV file must be cleaned up")
        }
    }

    @MainActor func testAuditCSVShareFlowRejectsOldOperationAfterLockUnlockAndTeardown() async throws {
        let sampleEntries = [
            AuditEntry(
                id: "1", date: "2025-01-15", ticker: "BTC", platform: "coinbase",
                fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 500,
                dividend: nil, expense: 2.5, notes: "test"
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "audit-csv-share-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Deterministic gate to suspend writeTemporaryCSV across lock→unlock and teardown.
        actor WriteGate {
            private var startedContinuation: CheckedContinuation<Void, Never>?
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var hasStarted = false
            private var isReleased = false

            func waitForRelease() async {
                hasStarted = true
                startedContinuation?.resume()
                startedContinuation = nil
                if isReleased { return }
                await withCheckedContinuation { continuation in
                    releaseContinuation = continuation
                }
            }

            func waitUntilStarted() async {
                if hasStarted { return }
                await withCheckedContinuation { continuation in
                    startedContinuation = continuation
                }
            }

            func release() {
                isReleased = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        // 1. Lock -> unlock during detached write invalidates the old share operation and cleans up its file.
        let lockUnlockGate = WriteGate()
        let lockUnlockFile = tempDir.appending(path: "lock-unlock.csv", directoryHint: .notDirectory)
        let lockUnlockOps = AuditCSVExportCoordinator.Operations(
            writeTemporaryCSV: { entries, _ in
                try AuditTrailView.serializeCSV(entries).write(to: lockUnlockFile, atomically: true, encoding: .utf8)
                await lockUnlockGate.waitForRelease()
                return lockUnlockFile
            },
            writeCSVAtomically: { source, dest in
                try AuditTrailView.writeCSVAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            }
        )
        let lockUnlockCoordinator = AuditCSVExportCoordinator(operations: lockUnlockOps, isUnlocked: { true })
        let lockUnlockTask = Task { @MainActor in
            try await lockUnlockCoordinator.prepareShareCSV(entries: sampleEntries, suggestedFilename: "lock-unlock.csv")
        }
        await lockUnlockGate.waitUntilStarted()
        XCTAssertTrue(lockUnlockCoordinator.isExporting)

        // App locks and unlocks before the detached write finishes.
        lockUnlockCoordinator.setPresentationSuppressed(true)
        lockUnlockCoordinator.setPresentationSuppressed(false)
        XCTAssertFalse(lockUnlockCoordinator.isExporting)

        await lockUnlockGate.release()
        let lockUnlockOutcome = try await lockUnlockTask.value
        XCTAssertEqual(lockUnlockOutcome, .blockedByLock)
        XCTAssertNil(lockUnlockCoordinator.activeShareItem)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: lockUnlockFile.path(percentEncoded: false)),
            "invalidated lock->unlock share temp file must be removed"
        )

        // 2. View teardown (invalidateActiveExport) during detached write rejects old operation and cleans up its file.
        let teardownGate = WriteGate()
        let teardownFile = tempDir.appending(path: "teardown.csv", directoryHint: .notDirectory)
        let teardownOps = AuditCSVExportCoordinator.Operations(
            writeTemporaryCSV: { entries, _ in
                try AuditTrailView.serializeCSV(entries).write(to: teardownFile, atomically: true, encoding: .utf8)
                await teardownGate.waitForRelease()
                return teardownFile
            },
            writeCSVAtomically: { source, dest in
                try AuditTrailView.writeCSVAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            }
        )
        let teardownCoordinator = AuditCSVExportCoordinator(operations: teardownOps, isUnlocked: { true })
        let teardownTask = Task { @MainActor in
            try await teardownCoordinator.prepareShareCSV(entries: sampleEntries, suggestedFilename: "teardown.csv")
        }
        await teardownGate.waitUntilStarted()
        teardownCoordinator.invalidateActiveExport()
        await teardownGate.release()
        let teardownOutcome = try await teardownTask.value
        XCTAssertEqual(teardownOutcome, .blockedByLock)
        XCTAssertNil(teardownCoordinator.activeShareItem)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: teardownFile.path(percentEncoded: false)),
            "invalidated teardown share temp file must be removed"
        )

        // 3. Normal share sets activeShareItem, enforces identity-scoped cleanup, and cleans up on lock.
        let liveOps = AuditCSVExportCoordinator.Operations(
            writeTemporaryCSV: { entries, filename in
                let url = tempDir.appending(path: "\(UUID().uuidString)-\(filename)", directoryHint: .notDirectory)
                try AuditTrailView.serializeCSV(entries).write(to: url, atomically: true, encoding: .utf8)
                return url
            },
            writeCSVAtomically: { source, dest in
                try AuditTrailView.writeCSVAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            }
        )
        let shareCoordinator = AuditCSVExportCoordinator(operations: liveOps, isUnlocked: { true })
        let readyOutcome = try await shareCoordinator.prepareShareCSV(entries: sampleEntries, suggestedFilename: "live.csv")
        guard case let .ready(item1) = readyOutcome else {
            return XCTFail("Expected .ready share outcome, got \(readyOutcome)")
        }
        XCTAssertEqual(shareCoordinator.activeShareItem, item1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: item1.url.path(percentEncoded: false)))

        // Mismatched ID must not clear active share item or delete its file.
        shareCoordinator.clearActiveShareItem(matching: UUID())
        XCTAssertEqual(shareCoordinator.activeShareItem, item1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: item1.url.path(percentEncoded: false)))

        // Matching ID clears active share item and removes the temp file.
        shareCoordinator.clearActiveShareItem(matching: item1.id)
        XCTAssertNil(shareCoordinator.activeShareItem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item1.url.path(percentEncoded: false)))

        // Locking while a share item is presented clears it and removes the temp file.
        let readyOutcome2 = try await shareCoordinator.prepareShareCSV(entries: sampleEntries, suggestedFilename: "live2.csv")
        guard case let .ready(item2) = readyOutcome2 else {
            return XCTFail("Expected .ready share outcome, got \(readyOutcome2)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: item2.url.path(percentEncoded: false)))
        shareCoordinator.setPresentationSuppressed(true)
        XCTAssertNil(shareCoordinator.activeShareItem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item2.url.path(percentEncoded: false)))
    }

    @MainActor func testAuditCSVExportRunsLiveWriteAndCleanupOffMainThread() async throws {
        actor RemovalGate {
            private var isOpen = false
            private var waiters: [CheckedContinuation<Void, Never>] = []

            func wait() async {
                guard !isOpen else { return }
                await withCheckedContinuation { waiters.append($0) }
            }

            func open() {
                isOpen = true
                waiters.forEach { $0.resume() }
                waiters = []
            }
        }

        let sampleEntries = [
            AuditEntry(
                id: "1", date: "2025-01-15", ticker: "BTC", platform: "coinbase",
                fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 500,
                dividend: nil, expense: 2.5, notes: "off-main test"
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("audit-csv-live-offmain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let destinationURL = tempDir.appendingPathComponent("exported-live.csv")
        let writeOffMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let removeOffMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let removedURL = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let removeGate = RemovalGate()

        let coordinator = AuditCSVExportCoordinator(
            operations: .makeLive(
                writeFile: { source, dest in
                    let isOffMain = !Thread.isMainThread
                    writeOffMain.withLock { $0 = isOffMain }
                    try AuditTrailView.writeCSVAtomically(from: source, to: dest)
                },
                removeFile: { url in
                    let isOffMain = !Thread.isMainThread
                    removeOffMain.withLock { $0 = isOffMain }
                    removedURL.withLock { $0 = url }
                    try? FileManager.default.removeItem(at: url)
                    Task { await removeGate.open() }
                }
            ),
            isUnlocked: { true },
            presentSavePanel: { _, _ in destinationURL }
        )

        let outcome = try await coordinator.exportCSV(
            entries: sampleEntries,
            suggestedFilename: "audit-live.csv"
        )
        await removeGate.wait()

        XCTAssertEqual(outcome, .saved(destinationURL))
        XCTAssertEqual(writeOffMain.withLock { $0 }, true, "live writeCSVAtomically must run off the main thread")
        XCTAssertEqual(removeOffMain.withLock { $0 }, true, "live removeTemporaryFile must run off the main thread")
        let written = try String(contentsOf: destinationURL, encoding: .utf8)
        XCTAssertEqual(written, AuditTrailView.serializeCSV(sampleEntries))
        if let tempURL = removedURL.withLock({ $0 }) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path))
        } else {
            XCTFail("Expected temporary CSV file to be removed")
        }
    }

    @MainActor func testAuditCSVExportLockDuringBackgroundWriteBlocksStaleSuccessBanner() async throws {
        actor WriteGate {
            private var startedContinuation: CheckedContinuation<Void, Never>?
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var hasStarted = false
            private var isReleased = false

            func waitForRelease() async {
                hasStarted = true
                startedContinuation?.resume()
                startedContinuation = nil
                if isReleased { return }
                await withCheckedContinuation { continuation in
                    releaseContinuation = continuation
                }
            }

            func waitUntilStarted() async {
                if hasStarted { return }
                await withCheckedContinuation { continuation in
                    startedContinuation = continuation
                }
            }

            func release() {
                isReleased = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        let sampleEntries = [
            AuditEntry(
                id: "1", date: "2025-01-15", ticker: "BTC", platform: "coinbase",
                fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 500,
                dividend: nil, expense: 2.5, notes: "lock during write"
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("audit-csv-lock-write-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempCSVURL = tempDir.appendingPathComponent("temp-lock-write.csv")
        let destinationURL = tempDir.appendingPathComponent("dest-lock-write.csv")
        let writeGate = WriteGate()

        let coordinator = AuditCSVExportCoordinator(
            operations: .init(
                writeTemporaryCSV: { entries, _ in
                    try AuditTrailView.serializeCSV(entries).write(to: tempCSVURL, atomically: true, encoding: .utf8)
                    return tempCSVURL
                },
                writeCSVAtomically: { source, dest in
                    await writeGate.waitForRelease()
                    try AuditTrailView.writeCSVAtomically(from: source, to: dest)
                },
                removeTemporaryFile: { url in
                    try? FileManager.default.removeItem(at: url)
                }
            ),
            isUnlocked: { true },
            presentSavePanel: { _, _ in destinationURL }
        )

        let exportTask = Task { @MainActor in
            try await coordinator.exportCSV(entries: sampleEntries, suggestedFilename: "lock-write.csv")
        }

        await writeGate.waitUntilStarted()
        coordinator.setPresentationSuppressed(true)
        coordinator.setPresentationSuppressed(false)
        await writeGate.release()

        let outcome = try await exportTask.value
        XCTAssertEqual(outcome, .blockedByLock)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.path),
            "locked CSV export must not publish sensitive file at destinationURL"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempCSVURL.path))
    }

    @MainActor func testAuditCSVExportCancellationDuringBackgroundWritePreventsDestinationWriteAndCleansUp() async throws {
        actor WriteGate {
            private var startedContinuation: CheckedContinuation<Void, Never>?
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var hasStarted = false
            private var isReleased = false

            func waitForRelease() async {
                hasStarted = true
                startedContinuation?.resume()
                startedContinuation = nil
                if isReleased { return }
                await withCheckedContinuation { continuation in
                    releaseContinuation = continuation
                }
            }

            func waitUntilStarted() async {
                if hasStarted { return }
                await withCheckedContinuation { continuation in
                    startedContinuation = continuation
                }
            }

            func release() {
                isReleased = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        let sampleEntries = [
            AuditEntry(
                id: "1", date: "2025-01-15", ticker: "BTC", platform: "coinbase",
                fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 500,
                dividend: nil, expense: 2.5, notes: "cancel during write"
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("audit-csv-cancel-write-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempCSVURL = tempDir.appendingPathComponent("temp-cancel-write.csv")
        let destinationURL = tempDir.appendingPathComponent("dest-cancel-write.csv")
        let writeGate = WriteGate()

        let coordinator = AuditCSVExportCoordinator(
            operations: .init(
                writeTemporaryCSV: { entries, _ in
                    try AuditTrailView.serializeCSV(entries).write(to: tempCSVURL, atomically: true, encoding: .utf8)
                    return tempCSVURL
                },
                writeCSVAtomically: { source, dest in
                    await writeGate.waitForRelease()
                    try AuditTrailView.writeCSVAtomically(from: source, to: dest)
                },
                removeTemporaryFile: { url in
                    try? FileManager.default.removeItem(at: url)
                }
            ),
            isUnlocked: { true },
            presentSavePanel: { _, _ in destinationURL }
        )

        let exportTask = Task { @MainActor in
            try await coordinator.exportCSV(entries: sampleEntries, suggestedFilename: "cancel-write.csv")
        }

        await writeGate.waitUntilStarted()
        exportTask.cancel()
        await writeGate.release()

        let outcome = try await exportTask.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.path),
            "cancelled CSV export must not publish sensitive file at destinationURL"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempCSVURL.path))
    }

    @MainActor func testAuditCSVExportMissingStagedFileThrowsFailureAndDoesNotClaimSaved() async throws {
        let sampleEntries = [
            AuditEntry(
                id: "1", date: "2025-01-15", ticker: "BTC", platform: "coinbase",
                fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 500,
                dividend: nil, expense: 2.5, notes: "missing stage"
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("audit-csv-missing-stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempCSVURL = tempDir.appendingPathComponent("temp-missing-stage.csv")
        let destinationURL = tempDir.appendingPathComponent("dest-missing-stage.csv")

        let coordinator = AuditCSVExportCoordinator(
            operations: .init(
                writeTemporaryCSV: { entries, _ in
                    try AuditTrailView.serializeCSV(entries).write(to: tempCSVURL, atomically: true, encoding: .utf8)
                    return tempCSVURL
                },
                writeCSVAtomically: { _, _ in
                    // Intentionally produce no staged file to verify commit fails loudly.
                },
                removeTemporaryFile: { url in
                    try? FileManager.default.removeItem(at: url)
                }
            ),
            isUnlocked: { true },
            presentSavePanel: { _, _ in destinationURL }
        )

        do {
            let outcome = try await coordinator.exportCSV(entries: sampleEntries, suggestedFilename: "missing-stage.csv")
            XCTFail("Expected missing staged file to throw failure, got \(outcome)")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadNoSuchFile)
        } catch {
            XCTFail("Expected CocoaError.fileReadNoSuchFile, got \(error)")
        }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.path),
            "missing stage must not create destinationURL"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempCSVURL.path))
    }

    @MainActor func testAuditCSVExportCoordinatorDeinitDeletesOwnedTempFileAndPreservesUnrelated() async throws {
        let sampleEntries = [
            AuditEntry(
                id: "1", date: "2025-01-15", ticker: "BTC", platform: "coinbase",
                fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 500,
                dividend: nil, expense: 2.5, notes: "test"
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("audit-csv-deinit-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ownedCSVURL = tempDir.appendingPathComponent("audit-owned.csv")
        let unrelatedCSVURL = tempDir.appendingPathComponent("audit-unrelated.csv")
        try "keep,me\r\n".write(to: unrelatedCSVURL, atomically: true, encoding: .utf8)

        let ops = AuditCSVExportCoordinator.Operations(
            writeTemporaryCSV: { entries, _ in
                try AuditTrailView.serializeCSV(entries).write(to: ownedCSVURL, atomically: true, encoding: .utf8)
                return ownedCSVURL
            },
            writeCSVAtomically: { source, dest in
                try AuditTrailView.writeCSVAtomically(from: source, to: dest)
            },
            removeTemporaryFile: { url in
                try? FileManager.default.removeItem(at: url)
            }
        )

        var coordinator: AuditCSVExportCoordinator? = AuditCSVExportCoordinator(
            operations: ops,
            isUnlocked: { true }
        )
        let outcome = try await coordinator?.prepareShareCSV(
            entries: sampleEntries,
            suggestedFilename: "audit-owned.csv"
        )
        guard case .ready = outcome else {
            return XCTFail("Expected .ready share outcome, got \(String(describing: outcome))")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ownedCSVURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedCSVURL.path))

        // Deallocating coordinator without lock or explicit clear must delete only the owned temp file.
        coordinator = nil
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: ownedCSVURL.path),
            "deinit must delete the owned temporary CSV share file"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: unrelatedCSVURL.path),
            "deinit must preserve unrelated temporary files"
        )
    }

    @MainActor func testAuditCSVExportLockFlipAtFinalCommitWithoutSuppressionPreventsDestinationPublish() async throws {
        @MainActor
        final class UnlockedState {
            var isUnlocked = true
        }

        let sampleEntries = [
            AuditEntry(
                id: "1", date: "2025-01-15", ticker: "BTC", platform: "coinbase",
                fundId: "coinbase-btc", value: 1000, action: .BUY, amount: 500,
                dividend: nil, expense: 2.5, notes: "final commit lock flip"
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("audit-csv-final-commit-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempCSVURL = tempDir.appendingPathComponent("temp-final-lock.csv")
        let destinationURL = tempDir.appendingPathComponent("dest-final-lock.csv")
        let unlockedState = UnlockedState()
        let capturedStagingDir = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let stagedFileVerified = OSAllocatedUnfairLock<Bool>(initialState: false)

        let coordinator = AuditCSVExportCoordinator(
            operations: .init(
                writeTemporaryCSV: { entries, _ in
                    try AuditTrailView.serializeCSV(entries).write(to: tempCSVURL, atomically: true, encoding: .utf8)
                    return tempCSVURL
                },
                writeCSVAtomically: { source, dest in
                    try await Task.detached(priority: .userInitiated) {
                        try AuditTrailView.writeCSVAtomically(from: source, to: dest)
                        let exists = FileManager.default.fileExists(atPath: dest.path)
                        capturedStagingDir.withLock { $0 = dest.deletingLastPathComponent() }
                        stagedFileVerified.withLock { $0 = exists }
                    }.value
                    // Flip isUnlocked=false right after staging finishes, immediately before
                    // final commit, without calling setPresentationSuppressed or invalidateActiveExport.
                    await MainActor.run {
                        unlockedState.isUnlocked = false
                    }
                },
                removeTemporaryFile: { url in
                    try? FileManager.default.removeItem(at: url)
                }
            ),
            isUnlocked: { unlockedState.isUnlocked },
            presentSavePanel: { _, _ in destinationURL }
        )

        let outcome = try await coordinator.exportCSV(entries: sampleEntries, suggestedFilename: "final-lock.csv")
        XCTAssertEqual(outcome, .blockedByLock)
        XCTAssertTrue(
            stagedFileVerified.withLock { $0 },
            "background staging must complete before testing the final-commit lock flip"
        )
        XCTAssertFalse(
            coordinator.isPresentationSuppressed,
            "isUnlocked flip alone must block final commit before SwiftUI updates presentationSuppressed"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destinationURL.path),
            "final-commit lock flip must not publish sensitive CSV file at destinationURL"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempCSVURL.path))
        if let stagingDir = capturedStagingDir.withLock({ $0 }) {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: stagingDir.path),
                "staging directory must be cleaned up when final commit is blocked by lock"
            )
        } else {
            XCTFail("Expected staging directory to be captured")
        }
    }

    @MainActor func testBuildAuditEntriesMapsCashInterestAndFee() {
        let cashFund = FundData(
            platform: "robinhood",
            ticker: "CASH",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-01-01", value: 10000, action: .DEPOSIT, amount: 10000),
                FundEntry(date: "2025-02-01", value: 10034, action: .HOLD, cash_interest: 34),
            ]
        )
        let derivFund = FundData(
            platform: "coinbase",
            ticker: "BTC-PERP",
            config: FundConfig(),
            entries: [
                FundEntry(date: "2025-02-05", value: 5000, action: .BUY, amount: 1000, fee: 2.75),
            ]
        )

        let entries = FundDataStore.buildAuditEntries(from: [cashFund, derivFund])
        XCTAssertEqual(entries.count, 3)

        // Reverse chronological: 2025-02-05 (deriv), 2025-02-01 (cash interest), 2025-01-01 (deposit).
        XCTAssertEqual(entries[0].ticker, "BTC-PERP")
        XCTAssertNil(entries[0].cashInterest)
        XCTAssertEqual(entries[0].fee ?? -1, 2.75, accuracy: 0.0001)

        XCTAssertEqual(entries[1].ticker, "CASH")
        XCTAssertEqual(entries[1].action, .HOLD)
        XCTAssertEqual(entries[1].cashInterest ?? -1, 34, accuracy: 0.0001)
        XCTAssertNil(entries[1].fee)

        XCTAssertEqual(entries[2].ticker, "CASH")
        XCTAssertEqual(entries[2].action, .DEPOSIT)
        XCTAssertNil(entries[2].cashInterest)
        XCTAssertNil(entries[2].fee)
    }

    @MainActor func testAuditReportAggregatesAllFundActionsAndEntryFlows() {
        let cashFund = FundData(
            platform: "robinhood",
            ticker: "CASH",
            config: FundConfig(fund_type: .cash),
            entries: [
                FundEntry(date: "2025-01-01", value: 10000, action: .DEPOSIT, amount: 10000),
                FundEntry(date: "2025-01-04", value: 9000, action: .WITHDRAW, amount: 1000),
                FundEntry(date: "2025-01-05", value: 9034, action: .HOLD, cash_interest: 34),
            ]
        )
        let spotFund = FundData(
            platform: "fidelity",
            ticker: "VTI",
            config: FundConfig(fund_type: .stock),
            entries: [
                FundEntry(date: "2025-01-02", value: 10500, action: .BUY, amount: 200, dividend: 10, expense: 3),
            ]
        )
        let derivFund = FundData(
            platform: "coinbase",
            ticker: "BTC-PERP",
            config: FundConfig(fund_type: .derivatives),
            entries: [
                FundEntry(date: "2025-01-02", value: 5300, action: .BUY, amount: 300, fee: 1.5),
                FundEntry(date: "2025-01-03", value: 5100, action: .SELL, amount: 200, fee: 0.75),
                FundEntry(date: "2025-01-06", value: 5115, action: .FUNDING, amount: 15),
                FundEntry(date: "2025-01-07", value: 5090, action: .FUNDING, amount: -25),
                FundEntry(date: "2025-01-08", value: 5102, action: .INTEREST, amount: 12),
                FundEntry(date: "2025-01-09", value: 5110, action: .REBATE, amount: 8),
                FundEntry(date: "2025-01-10", value: 5105, action: .FEE, amount: 5),
                FundEntry(date: "2025-01-11", value: 5105, action: .MARGIN, amount: 250),
            ]
        )
        let rows = FundDataStore.buildAuditEntries(from: [cashFund, spotFund, derivFund])

        // Full unfiltered report aggregates every flow type across spot/cash and derivatives funds.
        let all = AuditTrailView.Report(rows)
        XCTAssertEqual(all.entries.count, 12)
        XCTAssertEqual(all.buys, 500, accuracy: 0.001)
        XCTAssertEqual(all.sells, 200, accuracy: 0.001)
        XCTAssertEqual(all.deposits, 10000, accuracy: 0.001)
        XCTAssertEqual(all.withdrawals, 1000, accuracy: 0.001)
        XCTAssertEqual(all.funding, -10, accuracy: 0.001)
        XCTAssertEqual(all.fundingInflows, 15, accuracy: 0.001)
        XCTAssertEqual(all.fundingOutflows, 25, accuracy: 0.001)
        XCTAssertEqual(all.interest, 12, accuracy: 0.001)
        XCTAssertEqual(all.rebates, 8, accuracy: 0.001)
        XCTAssertEqual(all.dividends, 10, accuracy: 0.001)
        XCTAssertEqual(all.cashInterest, 34, accuracy: 0.001)
        XCTAssertEqual(all.expenses, 3, accuracy: 0.001)
        XCTAssertEqual(all.fees, 7.25, accuracy: 0.001) // 1.5 + 0.75 + 5.0
        XCTAssertEqual(all.inflows, 10515, accuracy: 0.001) // 500 + 10000 + 15
        XCTAssertEqual(all.outflows, 1225, accuracy: 0.001) // 200 + 1000 + 25
        XCTAssertEqual(all.netFlow, 9290, accuracy: 0.001) // 10515 - 1225
        XCTAssertEqual(all.totalIncome, 64, accuracy: 0.001) // 10 + 34 + 12 + 8
        XCTAssertEqual(all.totalCosts, 10.25, accuracy: 0.001) // 3 + 7.25

        // Individual action filters produce accurate non-zero summary totals.
        let depositReport = AuditTrailView.Report(rows, action: .DEPOSIT)
        XCTAssertEqual(depositReport.inflows, 10000, accuracy: 0.001)
        XCTAssertEqual(depositReport.netFlow, 10000, accuracy: 0.001)

        let withdrawReport = AuditTrailView.Report(rows, action: .WITHDRAW)
        XCTAssertEqual(withdrawReport.outflows, 1000, accuracy: 0.001)
        XCTAssertEqual(withdrawReport.netFlow, -1000, accuracy: 0.001)

        let fundingReport = AuditTrailView.Report(rows, action: .FUNDING)
        XCTAssertEqual(fundingReport.inflows, 15, accuracy: 0.001)
        XCTAssertEqual(fundingReport.outflows, 25, accuracy: 0.001)
        XCTAssertEqual(fundingReport.netFlow, -10, accuracy: 0.001)

        let interestReport = AuditTrailView.Report(rows, action: .INTEREST)
        XCTAssertEqual(interestReport.totalIncome, 12, accuracy: 0.001)

        let rebateReport = AuditTrailView.Report(rows, action: .REBATE)
        XCTAssertEqual(rebateReport.totalIncome, 8, accuracy: 0.001)

        let feeReport = AuditTrailView.Report(rows, action: .FEE)
        XCTAssertEqual(feeReport.totalCosts, 5, accuracy: 0.001)

        let holdReport = AuditTrailView.Report(rows, action: .HOLD)
        XCTAssertEqual(holdReport.cashInterest, 34, accuracy: 0.001)
        XCTAssertEqual(holdReport.totalIncome, 34, accuracy: 0.001)
    }

    @MainActor func testAuditReportSortsByInterestAndFeeWithNilLast() {
        let rows: [AuditEntry] = [
            AuditEntry(id: "e1", date: "2025-01-02", ticker: "CASH", platform: "robinhood", fundId: "robinhood-cash", value: 10034, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: 34, fee: nil),
            AuditEntry(id: "e2", date: "2025-01-03", ticker: "BTC", platform: "coinbase", fundId: "coinbase-btc", value: 5000, action: .BUY, amount: 1000, dividend: nil, expense: nil, notes: nil, cashInterest: nil, fee: 2.5),
            AuditEntry(id: "e3", date: "2025-01-01", ticker: "CASH", platform: "robinhood", fundId: "robinhood-cash", value: 10010, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: 10, fee: 0.5),
            AuditEntry(id: "e4", date: "2025-01-04", ticker: "ETH", platform: "coinbase", fundId: "coinbase-eth", value: 3000, action: .SELL, amount: 500, dividend: nil, expense: nil, notes: nil, cashInterest: 34, fee: 10.0),
        ]

        // Interest descending: tie on 34 breaks by date descending (e4 then e1), then 10 (e3), nil last (e2).
        let interestDesc = AuditTrailView.Report(rows, sortColumn: .interest, sortDirection: .descending)
        XCTAssertEqual(interestDesc.entries.map(\.id), ["e4", "e1", "e3", "e2"])

        // Interest ascending: 10 (e3), then tie on 34 (e4 then e1), nil still last (e2).
        let interestAsc = AuditTrailView.Report(rows, sortColumn: .interest, sortDirection: .ascending)
        XCTAssertEqual(interestAsc.entries.map(\.id), ["e3", "e4", "e1", "e2"])

        // Fee descending: 10.0 (e4), 2.5 (e2), 0.5 (e3), nil last (e1).
        let feeDesc = AuditTrailView.Report(rows, sortColumn: .fee, sortDirection: .descending)
        XCTAssertEqual(feeDesc.entries.map(\.id), ["e4", "e2", "e3", "e1"])

        // Fee ascending: 0.5 (e3), 2.5 (e2), 10.0 (e4), nil still last (e1).
        let feeAsc = AuditTrailView.Report(rows, sortColumn: .fee, sortDirection: .ascending)
        XCTAssertEqual(feeAsc.entries.map(\.id), ["e3", "e2", "e4", "e1"])
    }

    func testAuditCSVAndAccessibilityColumnsIncludeInterestAndFee() {
        let cashInterestEntry = AuditEntry(
            id: "cash-1",
            date: "2025-02-01",
            ticker: "cash",
            platform: "robinhood",
            fundId: "robinhood-cash",
            value: 10034,
            action: .HOLD,
            amount: nil,
            dividend: nil,
            expense: nil,
            notes: "Monthly yield",
            cashInterest: 34,
            fee: nil
        )
        let tradeFeeEntry = AuditEntry(
            id: "perp-1",
            date: "2025-02-02",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 5000,
            action: .BUY,
            amount: 1000,
            dividend: nil,
            expense: nil,
            notes: nil,
            cashInterest: nil,
            fee: 1.75
        )

        let csv = AuditTrailView.serializeCSV([cashInterestEntry, tradeFeeEntry])
        let expected = [
            "Date,Fund,Platform,Value,Action,Amount,Dividend,Expense,Notes,Interest,Fee",
            "2025-02-01,CASH,Robinhood,10034,HOLD,,,,Monthly yield,34,",
            "2025-02-02,BTC-PERP,Coinbase,5000,BUY,1000,,,,,1.75",
        ].joined(separator: "\r\n") + "\r\n"
        XCTAssertEqual(csv, expected)

        // VoiceOver columns include Interest for cash interest rows and Fee for trade fee rows.
        let cashCols = AuditTrailView.auditRowColumns(for: cashInterestEntry)
        let cashInterestCol = cashCols.first { $0.name == "Interest" }
        XCTAssertEqual(cashInterestCol?.value, formatCurrency(34))
        XCTAssertEqual(cashCols.first { $0.name == "Fee" }?.value, "none")

        let tradeCols = AuditTrailView.auditRowColumns(for: tradeFeeEntry)
        XCTAssertEqual(tradeCols.first { $0.name == "Interest" }?.value, "none")
        XCTAssertEqual(tradeCols.first { $0.name == "Fee" }?.value, formatCurrency(1.75))
    }

    func testAuditEntryEffectiveInterestAndFeeResolution() {
        let standalonePosInterest = AuditEntry(id: "i1", date: "2025-03-01", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .INTEREST, amount: 12.5, dividend: nil, expense: nil, notes: nil, fundType: .derivatives)
        XCTAssertEqual(standalonePosInterest.effectiveInterest, 12.5)
        XCTAssertNil(standalonePosInterest.effectiveFee)

        let standaloneNegInterest = AuditEntry(id: "i2", date: "2025-03-02", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .INTEREST, amount: -4.25, dividend: nil, expense: nil, notes: nil, fundType: .derivatives)
        XCTAssertEqual(standaloneNegInterest.effectiveInterest, -4.25)
        XCTAssertNil(standaloneNegInterest.effectiveFee)

        let standaloneNegFee = AuditEntry(id: "f1", date: "2025-03-03", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .FEE, amount: -3.75, dividend: nil, expense: nil, notes: nil, fundType: .derivatives)
        XCTAssertNil(standaloneNegFee.effectiveInterest)
        XCTAssertEqual(standaloneNegFee.effectiveFee, 3.75)

        let standalonePosFee = AuditEntry(id: "f2", date: "2025-03-04", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .FEE, amount: 2.5, dividend: nil, expense: nil, notes: nil, fundType: .derivatives)
        XCTAssertNil(standalonePosFee.effectiveInterest)
        XCTAssertEqual(standalonePosFee.effectiveFee, 2.5)

        // Matching DerivativesAccumulator: standalone .INTEREST uses `amount` and ignores extra inline `cashInterest`.
        let interestWithExtraInline = AuditEntry(id: "i3", date: "2025-03-05", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .INTEREST, amount: 12.5, dividend: nil, expense: nil, notes: nil, cashInterest: 7.5, fee: nil, fundType: .derivatives)
        XCTAssertEqual(interestWithExtraInline.effectiveInterest, 12.5)
        XCTAssertNil(interestWithExtraInline.effectiveFee)

        // Matching DerivativesAccumulator: derivatives .INTEREST with nil `amount` and stale `cashInterest` contributes nil (0).
        let derivNilAmountWithStaleInterest = AuditEntry(id: "i-stale", date: "2025-03-05", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .INTEREST, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: 5, fee: nil, fundType: .derivatives)
        XCTAssertNil(derivNilAmountWithStaleInterest.effectiveInterest)
        XCTAssertNil(derivNilAmountWithStaleInterest.effectiveFee)

        // Matching DerivativesAccumulator: derivatives .HOLD/.DEPOSIT ignore stale inline `cashInterest` and `fee`.
        let derivHoldStaleFields = AuditEntry(id: "h-stale", date: "2025-03-05", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: 5, fee: 5, fundType: .derivatives)
        XCTAssertNil(derivHoldStaleFields.effectiveInterest)
        XCTAssertNil(derivHoldStaleFields.effectiveFee)

        let derivDepositStaleFee = AuditEntry(id: "d-stale", date: "2025-03-05", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .DEPOSIT, amount: 1000, dividend: nil, expense: nil, notes: nil, cashInterest: nil, fee: 5, fundType: .derivatives)
        XCTAssertNil(derivDepositStaleFee.effectiveInterest)
        XCTAssertNil(derivDepositStaleFee.effectiveFee)

        // Derivatives .BUY and .SELL recognize inline `fee`.
        let derivBuyFee = AuditEntry(id: "b-deriv", date: "2025-03-05", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .BUY, amount: 1000, dividend: nil, expense: nil, notes: nil, cashInterest: 9, fee: -2.25, fundType: .derivatives)
        XCTAssertNil(derivBuyFee.effectiveInterest)
        XCTAssertEqual(derivBuyFee.effectiveFee, 2.25)

        // Cash-fund inline `cashInterest` stays recognized on both .HOLD and .INTEREST actions.
        let cashHoldInterest = AuditEntry(id: "c1", date: "2025-03-06", ticker: "CASH", platform: "robinhood", fundId: "robinhood-cash", value: 10034, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: 34, fee: nil, fundType: .cash)
        XCTAssertEqual(cashHoldInterest.effectiveInterest, 34)
        XCTAssertNil(cashHoldInterest.effectiveFee)

        let cashInterestActionFallback = AuditEntry(id: "i4", date: "2025-03-06", ticker: "CASH", platform: "robinhood", fundId: "robinhood-cash", value: 10500, action: .INTEREST, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: 500, fee: 9, fundType: .cash)
        XCTAssertEqual(cashInterestActionFallback.effectiveInterest, 500)
        XCTAssertNil(cashInterestActionFallback.effectiveFee)

        // Stock fund inline `cashInterest` stays recognized; stale `fee` is ignored by FundAccumulator.
        let stockInlineInterest = AuditEntry(id: "s1", date: "2025-03-06", ticker: "VOO", platform: "schwab", fundId: "schwab-voo", value: 10000, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: 12, fee: 4, fundType: .stock)
        XCTAssertEqual(stockInlineInterest.effectiveInterest, 12)
        XCTAssertNil(stockInlineInterest.effectiveFee)

        // Matching DerivativesAccumulator: standalone .FEE uses abs(`amount`) and ignores extra inline `fee`.
        let feeWithExtraInline = AuditEntry(id: "f3", date: "2025-03-07", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .FEE, amount: -3.0, dividend: nil, expense: nil, notes: nil, cashInterest: nil, fee: 1.25, fundType: .derivatives)
        XCTAssertNil(feeWithExtraInline.effectiveInterest)
        XCTAssertEqual(feeWithExtraInline.effectiveFee, 3.0)

        // Standalone .FEE with nil `amount` resolves to nil (DerivativesAccumulator counts abs(amount ?? 0) = 0).
        let emptyFeeActionWithInline = AuditEntry(id: "f4", date: "2025-03-08", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .FEE, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: nil, fee: 1.25, fundType: .derivatives)
        XCTAssertNil(emptyFeeActionWithInline.effectiveInterest)
        XCTAssertNil(emptyFeeActionWithInline.effectiveFee)

        let buyWithoutInline = AuditEntry(id: "b1", date: "2025-03-09", ticker: "BTC", platform: "coinbase", fundId: "coinbase-btc", value: 5000, action: .BUY, amount: 1000, dividend: nil, expense: nil, notes: nil, fundType: .crypto)
        XCTAssertNil(buyWithoutInline.effectiveInterest)
        XCTAssertNil(buyWithoutInline.effectiveFee)

        let emptyInterestAction = AuditEntry(id: "i5", date: "2025-03-10", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .INTEREST, amount: nil, dividend: nil, expense: nil, notes: nil, fundType: .derivatives)
        XCTAssertNil(emptyInterestAction.effectiveInterest)
        XCTAssertNil(emptyInterestAction.effectiveFee)
    }

    @MainActor func testAuditReportAndEffectiveFieldsMatchDerivativesEngine() throws {
        let entries: [FundEntry] = [
            // Stale fee on DEPOSIT is ignored by DerivativesAccumulator.
            FundEntry(date: "2025-03-01", value: 5000, action: .DEPOSIT, amount: 5000, fee: 3),
            FundEntry(date: "2025-03-02", value: 5000, action: .BUY, amount: 1000, price: 100, contracts: 10, fee: 2.25),
            FundEntry(date: "2025-03-03", value: 5000, action: .INTEREST, amount: 12.5),
            FundEntry(date: "2025-03-04", value: 5000, action: .INTEREST, amount: -4.25),
            // Extra inline cash_interest on an .INTEREST action row must not be double-counted.
            FundEntry(date: "2025-03-05", value: 5000, action: .INTEREST, amount: 10, cash_interest: 5),
            // Legacy/import .INTEREST row with nil amount and stale cash_interest contributes 0 in DerivativesAccumulator.
            FundEntry(date: "2025-03-05", value: 5000, action: .INTEREST, amount: nil, cash_interest: 5),
            // Legacy/import .HOLD row with stale cash_interest and fee is ignored by DerivativesAccumulator.
            FundEntry(date: "2025-03-06", value: 5000, action: .HOLD, cash_interest: 7, fee: 5),
            FundEntry(date: "2025-03-06", value: 5000, action: .FEE, amount: -8.5),
            FundEntry(date: "2025-03-07", value: 5000, action: .FEE, amount: 3.25),
            // Extra inline fee on a .FEE action row must not be double-counted.
            FundEntry(date: "2025-03-08", value: 5000, action: .FEE, amount: -4, fee: 1.5),
            // Legacy/import .FEE row with nil amount and stale inline fee contributes 0 in DerivativesAccumulator.
            FundEntry(date: "2025-03-08", value: 5000, action: .FEE, amount: nil, fee: 2),
            FundEntry(date: "2025-03-09", value: 5000, action: .SELL, amount: 1100, price: 110, contracts: 10, fee: 1.75),
        ]
        let fund = FundData(
            platform: "coinbase",
            ticker: "BTC-PERP",
            config: FundConfig(fund_type: .derivatives, status: .active),
            entries: entries
        )

        let (metrics, state) = computeDerivativesFundMetrics(fund, asOfDate: "2025-03-09")
        let computedRows = computeDerivativesEntryRows(entries: entries)
        let lastRow = try XCTUnwrap(computedRows.last)
        let auditEntries = FundDataStore.buildAuditEntries(from: [fund])
        let report = AuditTrailView.Report(auditEntries)

        XCTAssertTrue(auditEntries.allSatisfy { $0.fundType == .derivatives })

        // Expected totals from DerivativesEngine:
        // interest = 12.5 - 4.25 + 10 = 18.25 (ignores extra/nil-amount/HOLD inline cash_interest)
        // fees = 2.25 + 8.5 + 3.25 + 4 + 1.75 = 19.75 (ignores DEPOSIT/HOLD/extra/nil-amount stale fees)
        let summedEffectiveInterest = auditEntries.compactMap(\.effectiveInterest).reduce(0, +)
        let summedEffectiveFee = auditEntries.compactMap(\.effectiveFee).reduce(0, +)

        XCTAssertEqual(metrics.totalCashInterest, 18.25, accuracy: 0.001)
        XCTAssertEqual(state.cashInterestUsd, metrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(lastRow.sumCashInterest, metrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(report.interest, metrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(report.cashInterest, 0, accuracy: 0.001)
        XCTAssertEqual(report.totalIncome, metrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(summedEffectiveInterest, metrics.totalCashInterest, accuracy: 0.001)

        XCTAssertEqual(metrics.totalExpenses, 19.75, accuracy: 0.001)
        XCTAssertEqual(lastRow.sumExpenses, metrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(report.fees, metrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(report.totalCosts, metrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(summedEffectiveFee, metrics.totalExpenses, accuracy: 0.001)
    }

    @MainActor func testAuditReportAndEffectiveFieldsMatchCashFundEngine() {
        let cashFund = FundData(
            platform: "robinhood",
            ticker: "CASH",
            config: FundConfig(fund_type: .cash, status: .active),
            entries: [
                FundEntry(date: "2025-03-01", value: 10000, action: .DEPOSIT, amount: 10000),
                FundEntry(date: "2025-03-10", value: 10034.5, action: .HOLD, cash_interest: 34.5),
                // Cash fund recording .INTEREST via inline cash_interest with nil amount.
                FundEntry(date: "2025-03-20", value: 10046.75, action: .INTEREST, amount: nil, cash_interest: 12.25),
                // Inline cash_interest alongside expense, plus stale fee ignored by FundAccumulator.
                FundEntry(date: "2025-03-31", value: 10060, action: .HOLD, expense: 2.5, cash_interest: 15.75, fee: 9),
            ]
        )

        let (cashMetrics, _) = computeFundMetricsForFund(cashFund, asOfDate: "2025-03-31")
        let cashAuditEntries = FundDataStore.buildAuditEntries(from: [cashFund])
        let cashReport = AuditTrailView.Report(cashAuditEntries)

        XCTAssertTrue(cashAuditEntries.allSatisfy { $0.fundType == .cash })
        XCTAssertEqual(cashMetrics.totalCashInterest, 62.5, accuracy: 0.001)
        XCTAssertEqual(cashReport.cashInterest, cashMetrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(cashReport.interest, 0, accuracy: 0.001)
        XCTAssertEqual(cashReport.totalIncome, cashMetrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(
            cashAuditEntries.compactMap(\.effectiveInterest).reduce(0, +),
            cashMetrics.totalCashInterest,
            accuracy: 0.001
        )

        XCTAssertEqual(cashMetrics.totalExpenses, 2.5, accuracy: 0.001)
        XCTAssertEqual(cashReport.expenses, cashMetrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(cashReport.fees, 0, accuracy: 0.001)
        XCTAssertEqual(cashReport.totalCosts, cashMetrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(cashAuditEntries.compactMap(\.effectiveFee).reduce(0, +), 0, accuracy: 0.001)

        // Mixed portfolio combining derivatives (with stale/nil fields) and cash fund stays in full parity.
        let derivFund = FundData(
            platform: "coinbase",
            ticker: "BTC-PERP",
            config: FundConfig(fund_type: .derivatives, status: .active),
            entries: [
                FundEntry(date: "2025-03-01", value: 5000, action: .DEPOSIT, amount: 5000),
                FundEntry(date: "2025-03-05", value: 5000, action: .INTEREST, amount: 15),
                FundEntry(date: "2025-03-06", value: 5000, action: .INTEREST, amount: nil, cash_interest: 5),
                FundEntry(date: "2025-03-07", value: 5000, action: .HOLD, fee: 5),
                FundEntry(date: "2025-03-08", value: 5000, action: .FEE, amount: -4),
            ]
        )
        let (derivMetrics, _) = computeFundMetricsForFund(derivFund, asOfDate: "2025-03-31")
        let combinedEntries = FundDataStore.buildAuditEntries(from: [cashFund, derivFund])
        let combinedReport = AuditTrailView.Report(combinedEntries)

        XCTAssertEqual(combinedReport.interest, derivMetrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(combinedReport.cashInterest, cashMetrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(
            combinedReport.totalIncome,
            derivMetrics.totalCashInterest + cashMetrics.totalCashInterest,
            accuracy: 0.001
        )
        XCTAssertEqual(
            combinedEntries.compactMap(\.effectiveInterest).reduce(0, +),
            combinedReport.totalIncome,
            accuracy: 0.001
        )
        XCTAssertEqual(combinedReport.fees, derivMetrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(combinedReport.expenses, cashMetrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(
            combinedReport.totalCosts,
            derivMetrics.totalExpenses + cashMetrics.totalExpenses,
            accuracy: 0.001
        )
        XCTAssertEqual(
            combinedEntries.compactMap(\.effectiveFee).reduce(0, +),
            combinedReport.fees,
            accuracy: 0.001
        )
    }

    @MainActor func testAuditReportAndEffectiveFieldsMatchLegacyNilFundTypeEngine() throws {
        // Legacy configs with `fund_type == nil` use FundAccumulator in FundEngine (`?? .stock`).
        // Standalone `.INTEREST` `amount` and inline/standalone `fee` must not be counted.
        let legacyFund = FundData(
            platform: "schwab",
            ticker: "LEGACY",
            config: FundConfig(fund_type: nil, status: .active),
            entries: [
                FundEntry(date: "2025-03-01", value: 5000, action: .DEPOSIT, amount: 5000, fee: 3),
                FundEntry(date: "2025-03-02", value: 5000, action: .BUY, amount: 1000, fee: 2.25),
                FundEntry(date: "2025-03-10", value: 5034.5, action: .HOLD, expense: 2.5, cash_interest: 34.5, fee: 5),
                FundEntry(date: "2025-03-20", value: 5046.75, action: .INTEREST, amount: 15, cash_interest: 12.25),
                FundEntry(date: "2025-03-25", value: 5046.75, action: .FEE, amount: -8.5, fee: 1.5),
            ]
        )

        let (metrics, _) = computeFundMetricsForFund(legacyFund, asOfDate: "2025-03-31")
        let auditEntries = FundDataStore.buildAuditEntries(from: [legacyFund])
        let report = AuditTrailView.Report(auditEntries)

        XCTAssertTrue(auditEntries.allSatisfy { $0.fundType == .stock })
        XCTAssertEqual(metrics.totalCashInterest, 46.75, accuracy: 0.001)
        XCTAssertEqual(report.cashInterest, metrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(report.interest, 0, accuracy: 0.001)
        XCTAssertEqual(report.totalIncome, metrics.totalCashInterest, accuracy: 0.001)
        XCTAssertEqual(
            auditEntries.compactMap(\.effectiveInterest).reduce(0, +),
            metrics.totalCashInterest,
            accuracy: 0.001
        )

        XCTAssertEqual(metrics.totalExpenses, 2.5, accuracy: 0.001)
        XCTAssertEqual(report.expenses, metrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(report.fees, 0, accuracy: 0.001)
        XCTAssertEqual(report.totalCosts, metrics.totalExpenses, accuracy: 0.001)
        XCTAssertEqual(auditEntries.compactMap(\.effectiveFee).reduce(0, +), 0, accuracy: 0.001)

        // VoiceOver reflects resolved non-derivatives values; CSV preserves raw columns.
        let interestRow = try XCTUnwrap(auditEntries.first { $0.action == .INTEREST })
        let interestCols = AuditTrailView.auditRowColumns(for: interestRow)
        XCTAssertEqual(interestCols.first { $0.name == "Interest" }?.value, formatCurrency(12.25))
        XCTAssertEqual(interestCols.first { $0.name == "Fee" }?.value, "none")

        let buyRow = try XCTUnwrap(auditEntries.first { $0.action == .BUY })
        let buyCols = AuditTrailView.auditRowColumns(for: buyRow)
        XCTAssertEqual(buyCols.first { $0.name == "Fee" }?.value, "none")
        let buyCSV = AuditTrailView.serializeCSV([buyRow])
        XCTAssertTrue(buyCSV.contains(",2.25\r\n"))
    }

    @MainActor func testAuditReportSortsStandaloneAndInlineInterestAndFee() {
        let rows: [AuditEntry] = [
            // Standalone positive INTEREST: effectiveInterest = 25
            AuditEntry(id: "int-pos", date: "2025-03-02", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .INTEREST, amount: 25, dividend: nil, expense: nil, notes: nil, fundType: .derivatives),
            // Standalone negative INTEREST (margin charge): effectiveInterest = -5
            AuditEntry(id: "int-neg", date: "2025-03-03", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .INTEREST, amount: -5, dividend: nil, expense: nil, notes: nil, fundType: .derivatives),
            // Standalone INTEREST with extra inline cashInterest: effectiveInterest = 10 (matches DerivativesAccumulator)
            AuditEntry(id: "int-extra", date: "2025-03-01", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .INTEREST, amount: 10, dividend: nil, expense: nil, notes: nil, cashInterest: 5, fee: nil, fundType: .derivatives),
            // Inline interest tie on 25 with later date (2025-03-04 > 2025-03-02)
            AuditEntry(id: "int-inline", date: "2025-03-04", ticker: "CASH", platform: "robinhood", fundId: "robinhood-cash", value: 10025, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil, cashInterest: 25, fee: nil, fundType: .cash),
            // Standalone negative FEE: effectiveFee = 8
            AuditEntry(id: "fee-neg", date: "2025-03-05", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .FEE, amount: -8, dividend: nil, expense: nil, notes: nil, fundType: .derivatives),
            // Standalone positive FEE: effectiveFee = 3
            AuditEntry(id: "fee-pos", date: "2025-03-06", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .FEE, amount: 3, dividend: nil, expense: nil, notes: nil, fundType: .derivatives),
            // Standalone FEE with extra inline fee: effectiveFee = abs(-4) = 4 (matches DerivativesAccumulator)
            AuditEntry(id: "fee-extra", date: "2025-03-07", ticker: "BTC-PERP", platform: "coinbase", fundId: "coinbase-btc-perp", value: 5000, action: .FEE, amount: -4, dividend: nil, expense: nil, notes: nil, cashInterest: nil, fee: 1.5, fundType: .derivatives),
            // HOLD with neither interest nor fee (nil in both)
            AuditEntry(id: "hold-none", date: "2025-03-08", ticker: "VOO", platform: "schwab", fundId: "schwab-voo", value: 10000, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil, fundType: .stock),
        ]

        // Interest descending: tie on 25 (int-inline 03-04 then int-pos 03-02), 10 (int-extra), -5 (int-neg), then nil rows sorted by date desc.
        let interestDesc = AuditTrailView.Report(rows, sortColumn: .interest, sortDirection: .descending)
        XCTAssertEqual(
            interestDesc.entries.map(\.id),
            ["int-inline", "int-pos", "int-extra", "int-neg", "hold-none", "fee-extra", "fee-pos", "fee-neg"]
        )

        // Interest ascending: -5 (int-neg), 10 (int-extra), tie on 25 (int-inline then int-pos), nil rows still last.
        let interestAsc = AuditTrailView.Report(rows, sortColumn: .interest, sortDirection: .ascending)
        XCTAssertEqual(
            interestAsc.entries.map(\.id),
            ["int-neg", "int-extra", "int-inline", "int-pos", "hold-none", "fee-extra", "fee-pos", "fee-neg"]
        )

        // Fee descending: 8 (fee-neg), 4 (fee-extra), 3 (fee-pos), then nil rows sorted by date desc.
        let feeDesc = AuditTrailView.Report(rows, sortColumn: .fee, sortDirection: .descending)
        XCTAssertEqual(
            feeDesc.entries.map(\.id),
            ["fee-neg", "fee-extra", "fee-pos", "hold-none", "int-inline", "int-neg", "int-pos", "int-extra"]
        )

        // Fee ascending: 3 (fee-pos), 4 (fee-extra), 8 (fee-neg), nil rows still last.
        let feeAsc = AuditTrailView.Report(rows, sortColumn: .fee, sortDirection: .ascending)
        XCTAssertEqual(
            feeAsc.entries.map(\.id),
            ["fee-pos", "fee-extra", "fee-neg", "hold-none", "int-inline", "int-neg", "int-pos", "int-extra"]
        )

        // Summary card totals agree with the sum of effectiveInterest and effectiveFee.
        let summedInterest = rows.compactMap(\.effectiveInterest).reduce(0, +)
        let summedFees = rows.compactMap(\.effectiveFee).reduce(0, +)
        XCTAssertEqual(interestDesc.totalIncome, summedInterest, accuracy: 0.001)
        XCTAssertEqual(feeDesc.totalCosts, summedFees, accuracy: 0.001)
    }

    func testAuditCSVPreservesRawColumnsWhileAccessibilityResolvesEffectiveInterestAndFee() {
        let standaloneInterest = AuditEntry(
            id: "int-1",
            date: "2025-03-01",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 5000,
            action: .INTEREST,
            amount: 12.5,
            dividend: nil,
            expense: nil,
            notes: "Staking interest",
            fundType: .derivatives
        )
        let negativeInterest = AuditEntry(
            id: "int-2",
            date: "2025-03-02",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 4995.75,
            action: .INTEREST,
            amount: -4.25,
            dividend: nil,
            expense: nil,
            notes: "Margin interest",
            fundType: .derivatives
        )
        let negativeFee = AuditEntry(
            id: "fee-1",
            date: "2025-03-03",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 4987.25,
            action: .FEE,
            amount: -8.5,
            dividend: nil,
            expense: nil,
            notes: nil,
            fundType: .derivatives
        )
        let positiveFee = AuditEntry(
            id: "fee-2",
            date: "2025-03-04",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 4984,
            action: .FEE,
            amount: 3.25,
            dividend: nil,
            expense: nil,
            notes: nil,
            fundType: .derivatives
        )
        let interestWithExtraInline = AuditEntry(
            id: "int-extra",
            date: "2025-03-05",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 5000,
            action: .INTEREST,
            amount: 10,
            dividend: nil,
            expense: nil,
            notes: nil,
            cashInterest: 5,
            fee: nil,
            fundType: .derivatives
        )
        let feeWithExtraInline = AuditEntry(
            id: "fee-extra",
            date: "2025-03-06",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 4994.5,
            action: .FEE,
            amount: -4,
            dividend: nil,
            expense: nil,
            notes: nil,
            cashInterest: nil,
            fee: 1.5,
            fundType: .derivatives
        )
        let staleDerivInterest = AuditEntry(
            id: "int-stale",
            date: "2025-03-07",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 4994.5,
            action: .INTEREST,
            amount: nil,
            dividend: nil,
            expense: nil,
            notes: nil,
            cashInterest: 5,
            fee: nil,
            fundType: .derivatives
        )
        let staleDerivHoldFee = AuditEntry(
            id: "hold-stale",
            date: "2025-03-08",
            ticker: "btc-perp",
            platform: "coinbase",
            fundId: "coinbase-btc-perp",
            value: 4994.5,
            action: .HOLD,
            amount: nil,
            dividend: nil,
            expense: nil,
            notes: nil,
            cashInterest: nil,
            fee: 5,
            fundType: .derivatives
        )

        // CSV preserves raw `Interest` (`cashInterest`) and `Fee` (`fee`) alongside `Action` and `Amount`
        // so existing CSV consumers aggregating Action/Amount with Interest/Fee do not double-count standalone rows.
        let entries = [
            standaloneInterest,
            negativeInterest,
            negativeFee,
            positiveFee,
            interestWithExtraInline,
            feeWithExtraInline,
            staleDerivInterest,
            staleDerivHoldFee,
        ]
        let csv = AuditTrailView.serializeCSV(entries)
        let expected = [
            "Date,Fund,Platform,Value,Action,Amount,Dividend,Expense,Notes,Interest,Fee",
            "2025-03-01,BTC-PERP,Coinbase,5000,INTEREST,12.5,,,Staking interest,,",
            "2025-03-02,BTC-PERP,Coinbase,4995.75,INTEREST,-4.25,,,Margin interest,,",
            "2025-03-03,BTC-PERP,Coinbase,4987.25,FEE,-8.5,,,,,",
            "2025-03-04,BTC-PERP,Coinbase,4984,FEE,3.25,,,,,",
            "2025-03-05,BTC-PERP,Coinbase,5000,INTEREST,10,,,,5,",
            "2025-03-06,BTC-PERP,Coinbase,4994.5,FEE,-4,,,,,1.5",
            "2025-03-07,BTC-PERP,Coinbase,4994.5,INTEREST,,,,,5,",
            "2025-03-08,BTC-PERP,Coinbase,4994.5,HOLD,,,,,,5",
        ].joined(separator: "\r\n") + "\r\n"
        XCTAssertEqual(csv, expected)

        // VoiceOver columns preserve raw Amount while surfacing resolved effective Interest and Fee.
        let intCols = AuditTrailView.auditRowColumns(for: standaloneInterest)
        XCTAssertEqual(intCols.first { $0.name == "Amount" }?.value, formatCurrency(12.5))
        XCTAssertEqual(intCols.first { $0.name == "Interest" }?.value, formatCurrency(12.5))
        XCTAssertEqual(intCols.first { $0.name == "Fee" }?.value, "none")

        let negIntCols = AuditTrailView.auditRowColumns(for: negativeInterest)
        XCTAssertEqual(negIntCols.first { $0.name == "Amount" }?.value, formatCurrency(-4.25))
        XCTAssertEqual(negIntCols.first { $0.name == "Interest" }?.value, formatCurrency(-4.25))
        XCTAssertEqual(negIntCols.first { $0.name == "Fee" }?.value, "none")

        let negFeeCols = AuditTrailView.auditRowColumns(for: negativeFee)
        XCTAssertEqual(negFeeCols.first { $0.name == "Amount" }?.value, formatCurrency(-8.5))
        XCTAssertEqual(negFeeCols.first { $0.name == "Interest" }?.value, "none")
        XCTAssertEqual(negFeeCols.first { $0.name == "Fee" }?.value, formatCurrency(8.5))

        let posFeeCols = AuditTrailView.auditRowColumns(for: positiveFee)
        XCTAssertEqual(posFeeCols.first { $0.name == "Amount" }?.value, formatCurrency(3.25))
        XCTAssertEqual(posFeeCols.first { $0.name == "Fee" }?.value, formatCurrency(3.25))

        let extraIntCols = AuditTrailView.auditRowColumns(for: interestWithExtraInline)
        XCTAssertEqual(extraIntCols.first { $0.name == "Amount" }?.value, formatCurrency(10))
        XCTAssertEqual(extraIntCols.first { $0.name == "Interest" }?.value, formatCurrency(10))

        let extraFeeCols = AuditTrailView.auditRowColumns(for: feeWithExtraInline)
        XCTAssertEqual(extraFeeCols.first { $0.name == "Amount" }?.value, formatCurrency(-4))
        XCTAssertEqual(extraFeeCols.first { $0.name == "Fee" }?.value, formatCurrency(4))

        // Engine-ignored stale fields on derivatives rows surface as "none" in VoiceOver.
        let staleIntCols = AuditTrailView.auditRowColumns(for: staleDerivInterest)
        XCTAssertEqual(staleIntCols.first { $0.name == "Interest" }?.value, "none")
        XCTAssertEqual(staleIntCols.first { $0.name == "Fee" }?.value, "none")

        let staleHoldCols = AuditTrailView.auditRowColumns(for: staleDerivHoldFee)
        XCTAssertEqual(staleHoldCols.first { $0.name == "Interest" }?.value, "none")
        XCTAssertEqual(staleHoldCols.first { $0.name == "Fee" }?.value, "none")
    }

    @MainActor func testAuditReportResortedPreservesTotalsAndDeterministicOrder() async throws {
        let rows: [AuditEntry] = [
            AuditEntry(id: "e5", date: "2025-01-02", ticker: "msft", platform: "Schwab", fundId: "schwab-msft", value: 2000, action: .SELL, amount: 300, dividend: nil, expense: 10, notes: "b", cashInterest: nil, fee: 1.5),
            AuditEntry(id: "e2", date: "2025-01-03", ticker: "AAPL", platform: "coinbase", fundId: "coinbase-aapl", value: 1000, action: .BUY, amount: 500, dividend: 15, expense: nil, notes: "a", cashInterest: 4.5, fee: nil),
            AuditEntry(id: "e3", date: "2025-01-01", ticker: "BTC", platform: "Robinhood", fundId: "robinhood-btc", value: 3000, action: nil, amount: nil, dividend: 5, expense: 25, notes: "c", cashInterest: 1.25, fee: 0.5),
            AuditEntry(id: "e1", date: "2025-01-02", ticker: "aapl", platform: "Coinbase", fundId: "coinbase-aapl", value: 1000, action: .DEPOSIT, amount: 250, dividend: 15, expense: 5, notes: "d", cashInterest: nil, fee: 2.0),
            AuditEntry(id: "e4", date: "2025-01-02", ticker: "ETH", platform: "coinbase", fundId: "coinbase-eth", value: 1500, action: .FUNDING, amount: -50, dividend: nil, expense: nil, notes: "e", cashInterest: nil, fee: nil),
        ]

        // Same-day ties that arrive out of id order (as from buildAuditEntries' date-only sort)
        // must still be reordered deterministically by id ascending.
        let outOfOrderSameDay = [
            AuditEntry(id: "z-row", date: "2025-01-02", ticker: "BTC", platform: "coinbase", fundId: "coinbase-btc", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "a-row", date: "2025-01-02", ticker: "BTC", platform: "coinbase", fundId: "coinbase-btc", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
        ]
        XCTAssertEqual(
            AuditTrailView.Report(outOfOrderSameDay, sortColumn: .date, sortDirection: .descending).entries.map(\.id),
            ["a-row", "z-row"]
        )
        let alreadyOrderedSameDay = [outOfOrderSameDay[1], outOfOrderSameDay[0]]
        XCTAssertEqual(
            AuditTrailView.Report(alreadyOrderedSameDay, sortColumn: .date, sortDirection: .descending).entries.map(\.id),
            ["a-row", "z-row"]
        )

        let baseReport = AuditTrailView.Report(rows, sortColumn: .date, sortDirection: .descending)
        for column in AuditTrailView.SortColumn.allCases {
            for direction in [AuditTrailView.SortDirection.ascending, .descending] {
                let fresh = AuditTrailView.Report(rows, sortColumn: column, sortDirection: direction)
                let resorted = baseReport.resorted(by: column, direction: direction)

                XCTAssertEqual(
                    resorted.entries.map(\.id),
                    fresh.entries.map(\.id),
                    "resorted mismatch for \(column.rawValue) \(direction.rawValue)"
                )
                XCTAssertEqual(resorted.buys, fresh.buys, accuracy: 0.0001)
                XCTAssertEqual(resorted.sells, fresh.sells, accuracy: 0.0001)
                XCTAssertEqual(resorted.deposits, fresh.deposits, accuracy: 0.0001)
                XCTAssertEqual(resorted.withdrawals, fresh.withdrawals, accuracy: 0.0001)
                XCTAssertEqual(resorted.funding, fresh.funding, accuracy: 0.0001)
                XCTAssertEqual(resorted.fundingInflows, fresh.fundingInflows, accuracy: 0.0001)
                XCTAssertEqual(resorted.fundingOutflows, fresh.fundingOutflows, accuracy: 0.0001)
                XCTAssertEqual(resorted.interest, fresh.interest, accuracy: 0.0001)
                XCTAssertEqual(resorted.rebates, fresh.rebates, accuracy: 0.0001)
                XCTAssertEqual(resorted.dividends, fresh.dividends, accuracy: 0.0001)
                XCTAssertEqual(resorted.cashInterest, fresh.cashInterest, accuracy: 0.0001)
                XCTAssertEqual(resorted.expenses, fresh.expenses, accuracy: 0.0001)
                XCTAssertEqual(resorted.fees, fresh.fees, accuracy: 0.0001)
            }
        }

        let offMain = await AuditTrailView.resortReportOffMain(
            baseReport,
            sortColumn: .fund,
            sortDirection: .ascending
        )
        let unwrappedOffMain = try XCTUnwrap(offMain)
        let expectedFundAsc = AuditTrailView.Report(rows, sortColumn: .fund, sortDirection: .ascending)
        XCTAssertEqual(unwrappedOffMain.entries.map(\.id), expectedFundAsc.entries.map(\.id))
        XCTAssertEqual(unwrappedOffMain.buys, expectedFundAsc.buys, accuracy: 0.0001)

        let cancelledTask = Task { @MainActor in
            await AuditTrailView.resortReportOffMain(
                baseReport,
                sortColumn: .platform,
                sortDirection: .descending
            )
        }
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        XCTAssertNil(cancelledResult, "cancelled resort task must discard stale result")
    }

    @MainActor func testAuditDefaultFromDateMixedCanonicalNonCanonicalAndMalformed() {
        let reference = parseISODate("2025-05-01")

        // Non-canonical "2024-5-9" is earlier than canonical "2024-06-01" even though
        // "2024-5-9" > "2024-06-01" lexicographically.
        let mixedNonCanonicalEarlier = [
            AuditEntry(id: "1", date: "2025-03-15", ticker: "btc", platform: "coinbase", fundId: "coinbase-btc", value: 100, action: .BUY, amount: 50, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "2", date: "2025-02-29", ticker: "btc", platform: "coinbase", fundId: "coinbase-btc", value: 100, action: nil, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "3", date: "2024-06-01", ticker: "eth", platform: "coinbase", fundId: "coinbase-eth", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "4", date: "2024-5-9", ticker: "eth", platform: "coinbase", fundId: "coinbase-eth", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "5", date: "not-a-date", ticker: "eth", platform: "coinbase", fundId: "coinbase-eth", value: 100, action: nil, amount: nil, dividend: nil, expense: nil, notes: nil),
        ]
        XCTAssertEqual(
            isoDateFormatter.string(from: AuditTrailView.defaultFromDate(for: mixedNonCanonicalEarlier, referenceDate: reference)),
            "2024-05-09"
        )

        // Canonical earlier than non-canonical.
        let mixedCanonicalEarlier = mixedNonCanonicalEarlier + [
            AuditEntry(id: "6", date: "2023-01-10", ticker: "voo", platform: "vanguard", fundId: "vanguard-voo", value: 200, action: .BUY, amount: 200, dividend: nil, expense: nil, notes: nil),
        ]
        XCTAssertEqual(
            isoDateFormatter.string(from: AuditTrailView.defaultFromDate(for: mixedCanonicalEarlier, referenceDate: reference)),
            "2023-01-10"
        )

        // Non-canonical only (no canonical entries) + malformed.
        let nonCanonicalOnly = [
            AuditEntry(id: "bad", date: "", ticker: "btc", platform: "coinbase", fundId: "coinbase-btc", value: 100, action: nil, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "nc", date: "2024-5-9", ticker: "btc", platform: "coinbase", fundId: "coinbase-btc", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
        ]
        XCTAssertEqual(
            isoDateFormatter.string(from: AuditTrailView.defaultFromDate(for: nonCanonicalOnly, referenceDate: reference)),
            "2024-05-09"
        )

        // Clamped to dateTo when earliest valid entry is after dateTo.
        let dateTo = parseISODate("2024-01-01")
        XCTAssertEqual(
            isoDateFormatter.string(from: AuditTrailView.defaultFromDate(for: nonCanonicalOnly, dateTo: dateTo, referenceDate: reference)),
            "2024-01-01"
        )
    }

    func testAuditCSVOutputRemainsByteIdenticalAcrossAllFormulaTriggers() {
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("=1+1"), "'=1+1")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("+1+1"), "'+1+1")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("-100"), "'-100")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("@cmd"), "'@cmd")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("\tindented"), "'\tindented")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("\rleading-cr"), "\"'\rleading-cr\"")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("   =SUM(A1)"), "'   =SUM(A1)")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("   "), "   ")
        XCTAssertEqual(AuditTrailView.csvEscapeTextCell("a,b\"c"), "\"a,b\"\"c\"")

        let refDate = parseISODate("2025-07-04")
        XCTAssertEqual(
            AuditTrailView.defaultCSVFilename(referenceDate: refDate),
            "escapemint-audit-trail-2025-07-04.csv"
        )
    }

    @MainActor func testAuditHotPathsMultiThousandEntryBenchmark() async throws {
        let platforms = ["coinbase", "robinhood", "fidelity", "schwab", "vanguard"]
        let tickers = ["AAPL", "MSFT", "NVDA", "BTC", "ETH", "VOO", "QQQ", "SPY", "AMZN", "GOOG"]
        let actions: [FundAction?] = [.BUY, .SELL, .HOLD, .DEPOSIT, .WITHDRAW, nil]
        let count = 3000

        var entries: [AuditEntry] = []
        entries.reserveCapacity(count)
        for index in 0..<count {
            let day = (count - 1) - index
            let year = 2016 + (day / 360)
            let month = ((day % 360) / 30) + 1
            let dom = (day % 30) + 1
            let date = String(format: "%04d-%02d-%02d", year, month, dom)
            let platform = platforms[index % platforms.count]
            let ticker = tickers[index % tickers.count]
            let action = actions[index % actions.count]
            let amount: Double? = (action == .HOLD || action == nil) ? nil : Double((index % 20 + 1) * 25)
            entries.append(AuditEntry(
                id: String(format: "bench-%05d", index),
                date: date,
                ticker: ticker,
                platform: platform,
                fundId: "\(platform)-\(ticker)",
                value: 1000.0 + Double(index),
                action: action,
                amount: amount,
                dividend: (index % 7 == 0) ? 4.25 : nil,
                expense: (index % 11 == 0) ? 1.5 : nil,
                notes: (index % 5 == 0) ? "Rebalance, \"Q1\"" : nil,
                cashInterest: (index % 9 == 0) ? 2.5 : nil,
                fee: (index % 13 == 0) ? 0.75 : nil
            ))
        }

        let clock = ContinuousClock()
        var dateReport: AuditTrailView.Report?
        let dateSortDuration = clock.measure {
            dateReport = AuditTrailView.Report(entries, sortColumn: .date, sortDirection: .descending)
        }
        let settledDateReport = try XCTUnwrap(dateReport)
        XCTAssertEqual(settledDateReport.entries.count, count)

        var fundReport: AuditTrailView.Report?
        let fundSortDuration = clock.measure {
            fundReport = AuditTrailView.Report(entries, sortColumn: .fund, sortDirection: .ascending)
        }
        let settledFundReport = try XCTUnwrap(fundReport)

        var resortedFund: AuditTrailView.Report?
        let resortOnlyDuration = clock.measure {
            resortedFund = settledDateReport.resorted(by: .fund, direction: .ascending)
        }
        let settledResorted = try XCTUnwrap(resortedFund)
        XCTAssertEqual(settledResorted.entries.map(\.id), settledFundReport.entries.map(\.id))
        XCTAssertEqual(settledResorted.buys, settledFundReport.buys, accuracy: 0.0001)

        let offMainResorted = await AuditTrailView.resortReportOffMain(
            settledDateReport,
            sortColumn: .fund,
            sortDirection: .ascending
        )
        let settledOffMainResorted = try XCTUnwrap(offMainResorted)
        XCTAssertEqual(settledOffMainResorted.entries.map(\.id), settledFundReport.entries.map(\.id))

        var csvOutput = ""
        let csvDuration = clock.measure {
            csvOutput = AuditTrailView.serializeCSV(settledDateReport.entries)
        }
        XCTAssertTrue(csvOutput.hasPrefix("Date,Fund,Platform,Value,Action,Amount,Dividend,Expense,Notes,Interest,Fee\r\n"))
        XCTAssertTrue(csvOutput.hasSuffix("\r\n"))

        var earliestFrom = Date.distantFuture
        let defaultFromDuration = clock.measure {
            earliestFrom = AuditTrailView.defaultFromDate(for: entries)
        }
        XCTAssertEqual(isoDateFormatter.string(from: earliestFrom), "2016-01-01")

        XCTAssertGreaterThanOrEqual(dateSortDuration, .zero)
        XCTAssertGreaterThanOrEqual(fundSortDuration, .zero)
        XCTAssertGreaterThanOrEqual(resortOnlyDuration, .zero)
        XCTAssertGreaterThanOrEqual(csvDuration, .zero)
        XCTAssertGreaterThanOrEqual(defaultFromDuration, .zero)
    }

    @MainActor func testAuditLocalizedCollationPreservesUnicodeAndCaseEquivalentOrder() {
        let rows: [AuditEntry] = [
            AuditEntry(id: "z-1", date: "2025-01-01", ticker: "Zebra", platform: "Zebra", fundId: "f-z", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "alpha-nfc", date: "2025-01-02", ticker: "Álpha", platform: "Álpha", fundId: "f-a1", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "alpha-nfd", date: "2025-01-03", ticker: "A\u{0301}lpha", platform: "A\u{0301}lpha", fundId: "f-a2", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "aland", date: "2025-01-04", ticker: "Åland", platform: "Åland", fundId: "f-al", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "munich", date: "2025-01-05", ticker: "München", platform: "München", fundId: "f-m", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "etoile", date: "2025-01-06", ticker: "Étoile", platform: "Étoile", fundId: "f-e", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "ss-older", date: "2025-01-01", ticker: "SSeta", platform: "SSeta", fundId: "f-ss1", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "eszett-newer", date: "2025-01-07", ticker: "ßeta", platform: "ßeta", fundId: "f-ss2", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "ss-same-day-b", date: "2025-01-07", ticker: "SSeta", platform: "SSeta", fundId: "f-ss3", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "aapl-lower", date: "2025-01-02", ticker: "aapl", platform: "aapl", fundId: "f-ap1", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
            AuditEntry(id: "aapl-upper", date: "2025-01-08", ticker: "AAPL", platform: "AAPL", fundId: "f-ap2", value: 100, action: .HOLD, amount: nil, dividend: nil, expense: nil, notes: nil),
        ]

        func referenceSort(
            _ entries: [AuditEntry],
            key: (AuditEntry) -> String,
            ascending: Bool
        ) -> [String] {
            entries.sorted { lhs, rhs in
                let order = key(lhs).localizedCaseInsensitiveCompare(key(rhs))
                if order != .orderedSame {
                    return ascending ? order == .orderedAscending : order == .orderedDescending
                }
                if lhs.date != rhs.date {
                    return lhs.date > rhs.date
                }
                return lhs.id < rhs.id
            }.map(\.id)
        }

        let baseReport = AuditTrailView.Report(rows, sortColumn: .date, sortDirection: .descending)

        for column in [AuditTrailView.SortColumn.fund, .platform] {
            let key: (AuditEntry) -> String = column == .fund ? { $0.ticker } : { $0.platform }
            for direction in [AuditTrailView.SortDirection.ascending, .descending] {
                let expected = referenceSort(rows, key: key, ascending: direction == .ascending)
                let fresh = AuditTrailView.Report(rows, sortColumn: column, sortDirection: direction)
                let resorted = baseReport.resorted(by: column, direction: direction)
                let alreadySorted = AuditTrailView.Report(fresh.entries, sortColumn: column, sortDirection: direction)

                XCTAssertEqual(
                    fresh.entries.map(\.id),
                    expected,
                    "Report.init diverged from localizedCaseInsensitiveCompare for \(column.rawValue) \(direction.rawValue)"
                )
                XCTAssertEqual(
                    resorted.entries.map(\.id),
                    expected,
                    "Report.resorted diverged from localizedCaseInsensitiveCompare for \(column.rawValue) \(direction.rawValue)"
                )
                XCTAssertEqual(
                    alreadySorted.entries.map(\.id),
                    expected,
                    "already-sorted fast path diverged for \(column.rawValue) \(direction.rawValue)"
                )
            }
        }

        // Verify case-equivalent tiebreak ("AAPL"/"aapl") places newer date first.
        let fundAscIDs = AuditTrailView.Report(rows, sortColumn: .fund, sortDirection: .ascending).entries.map(\.id)
        if let upperIdx = fundAscIDs.firstIndex(of: "aapl-upper"),
           let lowerIdx = fundAscIDs.firstIndex(of: "aapl-lower") {
            XCTAssertLessThan(upperIdx, lowerIdx, "Case-equivalent tickers must tiebreak by date descending")
        } else {
            XCTFail("Expected both AAPL entries in sorted report")
        }

        // In locales where localizedCaseInsensitiveCompare collates Latin diacritics near base letters
        // (e.g. en_US), verify Álpha/Åland < Zebra, Étoile < München, and ßeta/SSeta tiebreak by date/id.
        if "Álpha".localizedCaseInsensitiveCompare("Zebra") == .orderedAscending,
           let alphaIdx = fundAscIDs.firstIndex(of: "alpha-nfc"),
           let alandIdx = fundAscIDs.firstIndex(of: "aland"),
           let zebraIdx = fundAscIDs.firstIndex(of: "z-1") {
            XCTAssertLessThan(alphaIdx, zebraIdx)
            XCTAssertLessThan(alandIdx, zebraIdx)
        }
        if "Étoile".localizedCaseInsensitiveCompare("München") == .orderedAscending,
           let etoileIdx = fundAscIDs.firstIndex(of: "etoile"),
           let munichIdx = fundAscIDs.firstIndex(of: "munich") {
            XCTAssertLessThan(etoileIdx, munichIdx)
        }
        if "ßeta".localizedCaseInsensitiveCompare("SSeta") == .orderedSame,
           let eszettIdx = fundAscIDs.firstIndex(of: "eszett-newer"),
           let ssSameDayIdx = fundAscIDs.firstIndex(of: "ss-same-day-b"),
           let ssOlderIdx = fundAscIDs.firstIndex(of: "ss-older") {
            XCTAssertLessThan(eszettIdx, ssSameDayIdx, "ßeta/SSeta same-day tie must break by id ascending")
            XCTAssertLessThan(ssSameDayIdx, ssOlderIdx, "ßeta/SSeta must tiebreak by date descending")
        }
    }

    // MARK: - Single-Pass Fund Metrics Parity & Benchmark

    @discardableResult
    private func assertSinglePassParity(
        config: FundConfig,
        entries: [FundEntry],
        asOfDate: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> (state: FundState, recommendation: Recommendation?) {
        let fund = FundData(platform: "test", ticker: "PARITY", config: config, entries: entries)
        let state = computeFundMetricsForFund(fund, asOfDate: asOfDate).state

        let trades = entriesToTrades(entries)
        let cashflows = entriesToCashFlows(entries)
        let dividends = entriesToDividends(entries)
        let expenses = entriesToExpenses(entries)

        let expectedTarget = computeExpectedTarget(config: config, trades: trades, asOfDate: asOfDate)
        let expectedCash = computeCashAvailable(
            config: config,
            trades: trades,
            cashflows: cashflows,
            dividends: dividends,
            expenses: expenses,
            asOfDate: asOfDate
        )

        XCTAssertEqual(state.expectedTargetUsd, expectedTarget, "expectedTarget exact parity mismatch", file: file, line: line)
        XCTAssertEqual(state.cashAvailableUsd, expectedCash, "cashAvailable exact parity mismatch", file: file, line: line)

        var legacyState = FundState(
            cashAvailableUsd: expectedCash,
            expectedTargetUsd: expectedTarget,
            startInputUsd: state.startInputUsd,
            cashInterestUsd: state.cashInterestUsd,
            realizedGainsUsd: state.realizedGainsUsd
        )
        legacyState.setActualValue(state.actualValueUsd)

        let singlePassRec = computeRecommendation(config: config, state: state)
        let legacyRec = computeRecommendation(config: config, state: legacyState)
        XCTAssertEqual(singlePassRec?.action, legacyRec?.action, "recommendation action parity mismatch", file: file, line: line)
        XCTAssertEqual(singlePassRec?.amount, legacyRec?.amount, "recommendation amount parity mismatch", file: file, line: line)
        XCTAssertEqual(singlePassRec?.reasoning, legacyRec?.reasoning, "recommendation reasoning parity mismatch", file: file, line: line)
        XCTAssertEqual(singlePassRec?.routeTicker, legacyRec?.routeTicker, "recommendation routeTicker parity mismatch", file: file, line: line)

        return (state, singlePassRec)
    }

    func testSinglePassParityStrictMinProfitThreshold() {
        // Strict `>` boundary: target APY 1%, BUY $100 (2021-01-01), BUY $2,000 (2022-01-01),
        // HOLD value $2,222.01 (2023-01-01), min_profit $100.
        // Per-trade asOf arithmetic gives expectedTarget == 2122.01 exactly => targetDiff == 100.0
        // (not > 100.0), so recommendation must NOT be SELL.
        var config = makeConfig(targetApy: 0.01, cashApy: 0, manageCash: true, accumulate: false)
        config.min_profit_usd = 100
        config.input_min_usd = 100

        let entries = [
            FundEntry(date: "2021-01-01", value: 100, action: .BUY, amount: 100),
            FundEntry(date: "2022-01-01", value: 2100, action: .BUY, amount: 2000),
            FundEntry(date: "2023-01-01", value: 2222.01, action: .HOLD),
        ]

        let result = assertSinglePassParity(config: config, entries: entries, asOfDate: "2023-01-01")
        XCTAssertEqual(result.state.expectedTargetUsd, 2122.01)
        XCTAssertEqual(result.state.targetDiffUsd, 100.0)
        XCTAssertEqual(result.recommendation?.action, .HOLD)

        // Also verify with spendable cash present: must recommend BUY, never SELL.
        let entriesWithCash = [
            FundEntry(date: "2021-01-01", value: 0, action: .DEPOSIT, amount: 2500),
            FundEntry(date: "2021-01-01", value: 100, action: .BUY, amount: 100),
            FundEntry(date: "2022-01-01", value: 2100, action: .BUY, amount: 2000),
            FundEntry(date: "2023-01-01", value: 2222.01, action: .HOLD),
        ]
        let resultWithCash = assertSinglePassParity(config: config, entries: entriesWithCash, asOfDate: "2023-01-01")
        XCTAssertEqual(resultWithCash.recommendation?.action, .BUY)
    }

    func testSinglePassParityNegative100PercentTargetApy() {
        // target_apy == -1.0 (-100%) is accepted by the fund form.
        // Per-trade asOf arithmetic yields finite 0.0 (tradeDays > 0) and trade.amountUsd (tradeDays == 0),
        // never infinity * 0 == NaN.
        var config = makeConfig(targetApy: -1.0, cashApy: 0, manageCash: true, accumulate: false)
        config.min_profit_usd = 100
        config.input_min_usd = 100

        let entries = [
            FundEntry(date: "2021-01-01", value: 100, action: .BUY, amount: 100),
            FundEntry(date: "2022-01-01", value: 2100, action: .BUY, amount: 2000),
            FundEntry(date: "2023-01-01", value: 2250, action: .HOLD),
        ]

        let afterResult = assertSinglePassParity(config: config, entries: entries, asOfDate: "2023-01-01")
        XCTAssertTrue(afterResult.state.expectedTargetUsd.isFinite)
        XCTAssertEqual(afterResult.state.expectedTargetUsd, 0.0)
        XCTAssertEqual(afterResult.recommendation?.action, .SELL)

        // Same-day asOfDate (tradeDays == 0 for the second BUY): pow(0, 0) == 1.0 => expectedTarget == 2000.0
        let sameDayResult = assertSinglePassParity(config: config, entries: entries, asOfDate: "2022-01-01")
        XCTAssertTrue(sameDayResult.state.expectedTargetUsd.isFinite)
        XCTAssertEqual(sameDayResult.state.expectedTargetUsd, 2000.0)
    }

    func testSinglePassParityInterleavedCashOrderingThreshold() {
        // Interleaved deposits ($1, $0.01, $0.01) and BUYs ($1, $0.01) at cash_apy 0.
        // Category-ordered cash summation (all trades then all cashflows) yields 0.009999999999999992 (< 0.01),
        // so recommendation must be HOLD (matching legacy computeCashAvailable), not BUY.
        var config = makeConfig(targetApy: 0, cashApy: 0, manageCash: true, accumulate: false)
        config.input_min_usd = 100

        let entries = [
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 1.0),
            FundEntry(date: "2024-01-01", value: 1.0, action: .BUY, amount: 1.0),
            FundEntry(date: "2024-01-02", value: 1.0, action: .DEPOSIT, amount: 0.01),
            FundEntry(date: "2024-01-02", value: 1.01, action: .BUY, amount: 0.01),
            FundEntry(date: "2024-01-03", value: 1.01, action: .DEPOSIT, amount: 0.01),
        ]

        let result = assertSinglePassParity(config: config, entries: entries, asOfDate: "2024-01-03")
        XCTAssertLessThan(result.state.cashAvailableUsd, FundMath.currencyTolerance)
        XCTAssertEqual(result.recommendation?.action, .HOLD)
    }

    func testSinglePassMetricsParityNormalAndFutureDatedEntries() {
        let config = makeConfig(targetApy: 0.12, cashApy: 0.045, manageCash: true, accumulate: false)
        let entries = [
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 5000),
            FundEntry(date: "2024-01-15", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-02-01", value: 1050, action: .HOLD, amount: 250, dividend: 15, expense: 3),
            FundEntry(date: "2024-03-01", value: 1200, action: .HOLD, amount: -100, dividend: 0, expense: 0),
            FundEntry(date: "2024-04-01", value: 1300, action: .BUY, amount: 500, shares: 4),
            FundEntry(date: "2024-05-01", value: 1950, action: .SELL, amount: 600, shares: 4),
            FundEntry(date: "2024-06-01", value: 1400, action: .WITHDRAW, amount: 500, expense: 5),
            // Future-dated entries past asOfDate must be ignored for expectedTarget & cashAvailable
            FundEntry(date: "2024-09-01", value: 1600, action: .BUY, amount: 800, shares: 5, dividend: 50, expense: 10),
            FundEntry(date: "2024-10-01", value: 2500, action: .DEPOSIT, amount: 2000),
        ]

        assertSinglePassParity(config: config, entries: entries, asOfDate: "2024-07-01")
    }

    func testSinglePassMetricsParityBackdatedAndUnsortedEntries() {
        let config = makeConfig(targetApy: 0.15, cashApy: 0.05, manageCash: true, accumulate: false)
        // Intentionally unsorted with same-date ties
        let entries = [
            FundEntry(date: "2024-06-01", value: 1800, action: .SELL, amount: 400, shares: 3),
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 4000),
            FundEntry(date: "2024-03-01", value: 1100, action: .BUY, amount: 500, shares: 5),
            FundEntry(date: "2024-01-01", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-03-01", value: 1600, action: .HOLD, amount: 200, dividend: 20),
            FundEntry(date: "2024-02-01", value: 1050, action: .WITHDRAW, amount: 300, expense: 2),
        ]

        assertSinglePassParity(config: config, entries: entries, asOfDate: "2024-08-01")
    }

    func testSinglePassMetricsParityFullLiquidationAndReentry() {
        let config = makeConfig(targetApy: 0.20, cashApy: 0.04, manageCash: true, accumulate: false)
        let entries = [
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 3000),
            FundEntry(date: "2024-01-02", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-03-01", value: 1200, action: .SELL, amount: 1200, shares: 10), // Full share+value exit
            FundEntry(date: "2024-04-01", value: 0, action: .BUY, amount: 1500, shares: 15),
            FundEntry(date: "2024-06-01", value: 1800, action: .SELL, amount: 600, shares: 5), // Partial exit
            FundEntry(date: "2024-08-01", value: 1300, action: .SELL, amount: 1300), // Value-based full exit
            FundEntry(date: "2024-09-01", value: 0, action: .BUY, amount: 800, shares: 8),
        ]

        assertSinglePassParity(config: config, entries: entries, asOfDate: "2024-12-01")
    }

    func testSinglePassMetricsParityAccumulateModeAndConfigFlags() {
        var accumulateConfig = makeConfig(targetApy: 0.10, cashApy: 0.03, manageCash: true, accumulate: true)
        let entries = [
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 5000),
            FundEntry(date: "2024-01-10", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-03-10", value: 1400, action: .SELL, amount: 300, shares: 2, dividend: 40, expense: 12),
            FundEntry(date: "2024-05-10", value: 1300, action: .BUY, amount: 500, shares: 4, dividend: 25),
            FundEntry(date: "2024-07-10", value: 2100, action: .SELL, amount: 400, shares: 2, expense: 8),
        ]
        assertSinglePassParity(config: accumulateConfig, entries: entries, asOfDate: "2024-10-01")

        accumulateConfig.dividend_reinvest = false
        accumulateConfig.interest_reinvest = false
        accumulateConfig.expense_from_fund = false
        accumulateConfig.target_apy = 0
        assertSinglePassParity(config: accumulateConfig, entries: entries, asOfDate: "2024-10-01")
    }

    func testSinglePassMetricsParitySameDateCashInterestClamping() {
        let config = makeConfig(targetApy: 0.10, cashApy: 0.08, manageCash: true, accumulate: false)

        // Case 1: Same-day DEPOSIT before BUY — computeCashInterest processes trades before cashflows
        // on the same date, clamping BUY to 0 before applying DEPOSIT.
        let depositBeforeBuy = [
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2024-01-01", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-07-01", value: 1100, action: .HOLD),
        ]
        assertSinglePassParity(config: config, entries: depositBeforeBuy, asOfDate: "2025-01-01")

        // Case 2: Multiple interleaved same-day cashflows and trades with clamping
        let complexSameDay = [
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 500),
            FundEntry(date: "2024-01-01", value: 0, action: .WITHDRAW, amount: 900),
            FundEntry(date: "2024-01-01", value: 0, action: .DEPOSIT, amount: 300),
            FundEntry(date: "2024-01-01", value: 0, action: .BUY, amount: 400, shares: 4),
            FundEntry(date: "2024-04-01", value: 450, action: .SELL, amount: 200, shares: 2),
            FundEntry(date: "2024-04-01", value: 250, action: .WITHDRAW, amount: 600),
            FundEntry(date: "2024-04-01", value: 250, action: .HOLD, amount: 750),
            FundEntry(date: "2024-04-01", value: 250, action: .BUY, amount: 150, shares: 1.5),
            FundEntry(date: "2024-10-01", value: 500, action: .DEPOSIT, amount: 1000),
        ]
        assertSinglePassParity(config: config, entries: complexSameDay, asOfDate: "2025-01-01")
    }

    func testSinglePassAndSortedFastPathBenchmark() {
        let config = makeConfig(targetApy: 0.12, cashApy: 0.045, manageCash: true, accumulate: false)
        var entries: [FundEntry] = []
        entries.reserveCapacity(2000)

        var year = 2020
        var month = 1
        var day = 1
        var value = 1000.0
        for i in 0..<2000 {
            let date = String(format: "%04d-%02d-%02d", year, month, day)
            if i == 0 {
                entries.append(FundEntry(date: date, value: 0, action: .DEPOSIT, amount: 50_000))
            } else if i % 20 == 0 {
                entries.append(FundEntry(date: date, value: value, action: .SELL, amount: 150, shares: 1, dividend: 5))
                value = max(100, value - 140)
            } else if i % 7 == 0 {
                entries.append(FundEntry(date: date, value: value, action: .DEPOSIT, amount: 200, expense: 0.5))
            } else {
                entries.append(FundEntry(date: date, value: value, action: .BUY, amount: 100, shares: 1))
                value += 101
            }
            day += 1
            if day > 28 {
                day = 1
                month += 1
                if month > 12 {
                    month = 1
                    year += 1
                }
            }
        }

        let asOfDate = "2027-01-01"
        let fund = FundData(platform: "bench", ticker: "FAST", config: config, entries: entries)

        // Verify parity on the full 2,000-entry synthetic history
        assertSinglePassParity(config: config, entries: entries, asOfDate: asOfDate)

        // Measure pre-sorted sortedChronologically fast path vs unsorted stable sort
        let unsorted = Array(entries.reversed())
        let clock = ContinuousClock()
        let iterations = 20

        let sortedFastDuration = clock.measure {
            for _ in 0..<iterations {
                _ = sortedChronologically(entries)
            }
        }
        let unsortedSortDuration = clock.measure {
            for _ in 0..<iterations {
                _ = sortedChronologically(unsorted)
            }
        }

        // Measure single-pass computeFundMetricsForFund vs standalone multi-pass helpers
        let singlePassDuration = clock.measure {
            for _ in 0..<iterations {
                _ = computeFundMetricsForFund(fund, asOfDate: asOfDate)
            }
        }
        let multiPassHelpersDuration = clock.measure {
            for _ in 0..<iterations {
                let trades = entriesToTrades(entries)
                let cashflows = entriesToCashFlows(entries)
                let dividends = entriesToDividends(entries)
                let expenses = entriesToExpenses(entries)
                _ = computeExpectedTarget(config: config, trades: trades, asOfDate: asOfDate)
                _ = computeCashAvailable(
                    config: config,
                    trades: trades,
                    cashflows: cashflows,
                    dividends: dividends,
                    expenses: expenses,
                    asOfDate: asOfDate
                )
            }
        }

        XCTAssertGreaterThan(sortedFastDuration, .zero)
        XCTAssertGreaterThan(unsortedSortDuration, .zero)
        XCTAssertGreaterThan(singlePassDuration, .zero)
        XCTAssertGreaterThan(multiPassHelpersDuration, .zero)
    }
}

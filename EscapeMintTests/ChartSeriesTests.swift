import XCTest
@testable import EscapeMint

/// Tests for chart point computations (#36):
/// - `computeDerivativesChartData` state machine across all action branches
/// - `computeAPYPoints` / cash-APY for a single-buy fixed-gain fund
///
/// Values are hand-computed from the fixed input sequences below; substitute a broken
/// branch (e.g. drop the FUNDING credit) and the corresponding assertion fails.
final class ChartSeriesTests: XCTestCase {

    private func derivativesConfig() -> FundConfig {
        var c = FundConfig(fund_type: .derivatives, status: .active)
        c.contract_multiplier = 0.01
        c.initial_margin_rate = 0.25
        c.maintenance_margin_rate = 0.20
        return c
    }

    // MARK: - Derivatives state machine

    /// A full sequence touching every branch. We deliberately leave `cash`,
    /// `entry_price`, `unrealized_pnl`, `liquidation_price`, and `margin_locked` unset so
    /// the engine COMPUTES them (rather than echoing TSV passthrough values).
    func testDerivativesChartDataAfterFullActionSequence() throws {
        let entries: [FundEntry] = [
            FundEntry(date: "2025-01-01", value: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2025-01-02", value: 1000, action: .BUY, amount: 500,
                      price: 50, contracts: 10, fee: 2),
            FundEntry(date: "2025-01-03", value: 1000, action: .FUNDING, amount: 10),
            FundEntry(date: "2025-01-04", value: 1000, action: .INTEREST, amount: 5),
            FundEntry(date: "2025-01-05", value: 1000, action: .REBATE, amount: 3),
            FundEntry(date: "2025-01-06", value: 1000, action: .SELL, amount: 250,
                      price: 60, contracts: 4, fee: 1),
            FundEntry(date: "2025-01-07", value: 1000, action: .FEE, amount: 4),
            FundEntry(date: "2025-01-08", value: 1000, action: .WITHDRAW, amount: 100),
        ]

        let points = computeDerivativesChartData(entries: entries, config: derivativesConfig())
        XCTAssertEqual(points.count, 8, "Distinct dates, under sample cap → one point each")
        let last = try XCTUnwrap(points.last)
        XCTAssertEqual(last.date, "2025-01-08")

        // Position: bought 10, sold 4 → 6 remaining.
        XCTAssertEqual(last.position, 6, accuracy: 0.0001)
        // Realized P&L from the SELL: sold 4 contracts at avg cost 50 each (200) for 250 → +50.
        XCTAssertEqual(last.sumRealized, 50, accuracy: 0.01)
        // Captured profit excludes fees: realized 50 + funding 10 + interest 5 + rebates 3 = 68.
        // Fees remain tracked separately in sumFees.
        XCTAssertEqual(last.sumFunding, 10, accuracy: 0.01)
        XCTAssertEqual(last.sumInterest, 5, accuracy: 0.01)
        XCTAssertEqual(last.sumRebates, 3, accuracy: 0.01)
        XCTAssertEqual(last.sumFees, 7, accuracy: 0.01, "2 (buy) + 1 (sell) + 4 (FEE) = 7")
        XCTAssertEqual(last.capturedProfit, 68, accuracy: 0.01)
        // marginBalance walk: 1000 -2 +10 +5 +3 +50 -1 -4 -100 = 961.
        XCTAssertEqual(last.marginBalance, 961, accuracy: 0.01)
        // Cost basis = remaining buy cost = 300 (6 contracts × 50).
        XCTAssertEqual(last.costBasis, 300, accuracy: 0.01)
        // Unrealized = (lastTradePrice 60 - avgCost 50) × 6 = 60.
        // liquidPL = captured 68 + unrealized 60 = 128.
        XCTAssertEqual(last.liquidPL, 128, accuracy: 0.01)
        // Compound APY over 7 days with capitalBase = 961 - 128 = 833.
        XCTAssertEqual(last.realizedAPY, computeCompoundAPY(68.0 / 833.0, 7), accuracy: 1e-6)
        XCTAssertEqual(last.liquidAPY, computeCompoundAPY(128.0 / 833.0, 7), accuracy: 1e-6)
        // Leverage = currentNotional (6 × 60 = 360) / marginLocked (6 × 50 × 0.25 = 75) = 4.8.
        XCTAssertEqual(last.currentNotional, 360, accuracy: 0.01)
        XCTAssertEqual(last.leverage, 4.8, accuracy: 0.001)
        XCTAssertEqual(last.marginLocked, 75, accuracy: 0.01)
        // avgEntry = avgCostPerContract / cm = 50 / 0.01 = 5000.
        XCTAssertEqual(last.avgEntry, 5000, accuracy: 0.01)
    }

    /// `currentNotional` must reflect mark/last-trade price × position rather than
    /// duplicating `costBasis`, so `DerivativesValueChart` plots distinct Notional
    /// and Cost Basis series when price moves away from average cost.
    func testDerivativesChartDataDistinguishesNotionalFromCostBasis() throws {
        let entries: [FundEntry] = [
            FundEntry(date: "2025-01-01", value: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2025-01-02", value: 1000, action: .BUY, amount: 500,
                      price: 50, contracts: 10, fee: 0),
            FundEntry(date: "2025-01-03", value: 1000, action: .BUY, amount: 800,
                      price: 80, contracts: 10, fee: 0),
        ]

        let points = computeDerivativesChartData(entries: entries, config: derivativesConfig())
        XCTAssertEqual(points.count, 3)

        // Deposit only: no open position → both 0.
        XCTAssertEqual(points[0].currentNotional, 0, accuracy: 0.01)
        XCTAssertEqual(points[0].costBasis, 0, accuracy: 0.01)

        // First buy: 10 contracts at $50 → avg cost == last price == $50 → both $500.
        XCTAssertEqual(points[1].costBasis, 500, accuracy: 0.01)
        XCTAssertEqual(points[1].currentNotional, 500, accuracy: 0.01)

        // Second buy: 20 contracts total, costBasis = $1,300 (avg $65), mark price = $80
        // → currentNotional = 20 × $80 = $1,600, distinct from costBasis ($1,300).
        XCTAssertEqual(points[2].costBasis, 1300, accuracy: 0.01)
        XCTAssertEqual(points[2].currentNotional, 1600, accuracy: 0.01)
        XCTAssertNotEqual(points[2].currentNotional, points[2].costBasis)
    }

    /// The DEPOSIT-only first point must reflect just the deposit, with no realized P&L
    /// or position — isolating the DEPOSIT branch.
    func testDerivativesFirstPointIsDepositOnly() throws {
        let entries: [FundEntry] = [
            FundEntry(date: "2025-01-01", value: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2025-01-02", value: 1000, action: .BUY, amount: 500,
                      price: 50, contracts: 10, fee: 2),
        ]
        let points = computeDerivativesChartData(entries: entries, config: derivativesConfig())
        let first = try XCTUnwrap(points.first)
        XCTAssertEqual(first.date, "2025-01-01")
        XCTAssertEqual(first.marginBalance, 1000, accuracy: 0.01)
        XCTAssertEqual(first.position, 0, accuracy: 0.0001)
        XCTAssertEqual(first.sumRealized, 0, accuracy: 0.01)
        XCTAssertEqual(first.leverage, 0, accuracy: 0.001, "No position → no leverage")
    }

    /// `computeDerivativesChartData` must report the exact same P&L and compound APY values
    /// as `computeDerivativesEntryRows` (per entry) and `computeDerivativesFundMetrics`
    /// (for the final state when active days match calendar span).
    func testDerivativesChartDataMatchesEntryRowsAndFundMetrics() throws {
        let config = derivativesConfig()
        // Open cycle starting on day 1 so cycle-based daysActive equals calendar span
        // from the first entry to the last entry.
        let entries: [FundEntry] = [
            FundEntry(date: "2025-01-01", value: 2000, action: .DEPOSIT, amount: 2000),
            FundEntry(date: "2025-01-01", value: 2000, action: .BUY, amount: 500,
                      price: 50, contracts: 10, fee: 3),
            FundEntry(date: "2025-02-01", value: 2000, action: .FUNDING, amount: 25),
            FundEntry(date: "2025-03-01", value: 2000, action: .INTEREST, amount: 12),
            FundEntry(date: "2025-04-01", value: 2000, action: .REBATE, amount: 8),
            FundEntry(date: "2025-05-01", value: 2000, action: .FEE, amount: 6),
            FundEntry(date: "2025-06-01", value: 2000, action: .BUY, amount: 650,
                      price: 65, contracts: 10, fee: 4),
        ]

        let points = computeDerivativesChartData(entries: entries, config: config)
        let rows = computeDerivativesEntryRows(entries: entries)
        let fund = FundData(platform: "coinbasetest", ticker: "BTC-PERP", config: config, entries: entries)
        let (metrics, state) = computeDerivativesFundMetrics(fund, asOfDate: "2025-06-01")

        // Same-date collapse merges the two 2025-01-01 entries into 1 point → 6 distinct dates.
        XCTAssertEqual(points.count, 6)

        // Compare every end-of-day chart point against its corresponding entry row.
        let endOfDayRowIndices = [1, 2, 3, 4, 5, 6]
        for (point, rowIdx) in zip(points, endOfDayRowIndices) {
            let row = rows[rowIdx]
            XCTAssertEqual(point.liquidPL, row.liquidPnl, accuracy: 1e-9, "liquidPL mismatch on \(point.date)")
            XCTAssertEqual(point.realizedAPY, row.realizedApy, accuracy: 1e-9, "realizedAPY mismatch on \(point.date)")
            XCTAssertEqual(point.liquidAPY, row.liquidApy, accuracy: 1e-9, "liquidAPY mismatch on \(point.date)")
            XCTAssertEqual(point.sumFees, row.sumExpenses, accuracy: 1e-9, "sumFees mismatch on \(point.date)")
        }

        // Compare final chart point against fund metrics & state.
        let last = try XCTUnwrap(points.last)
        XCTAssertEqual(last.liquidPL, state.gainUsd, accuracy: 1e-9)
        XCTAssertEqual(last.sumRealized, metrics.realizedGains, accuracy: 1e-9)
        XCTAssertEqual(last.sumFees, metrics.totalExpenses, accuracy: 1e-9)
        XCTAssertEqual(last.realizedAPY, metrics.realizedAPY, accuracy: 1e-9)
        XCTAssertEqual(last.liquidAPY, metrics.liquidAPY, accuracy: 1e-9)
    }

    /// When `liquidPL >= effectiveMarginBalance` (e.g. principal withdrawn after large gains),
    /// `capitalBase = effectiveMarginBalance - liquidPL <= 0` must fall back to
    /// `effectiveMarginBalance` instead of clamping to `1.0`, preventing APY chart spikes.
    func testDerivativesChartDataAPYFallbackWhenLiquidPLExceedsMarginBalance() throws {
        let config = derivativesConfig()
        let entries: [FundEntry] = [
            FundEntry(date: "2025-01-01", value: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2025-01-02", value: 1000, action: .BUY, amount: 500,
                      price: 50, contracts: 10, fee: 2),
            FundEntry(date: "2025-03-01", value: 2000, action: .SELL, amount: 1500,
                      price: 150, contracts: 10, fee: 3),
            // Withdraw principal: marginBalance = 1000 - 2 + 1000 - 3 - 1200 = 795,
            // while capturedProfit = liquidPL = 1000 → capitalBase = -205 <= 0.
            FundEntry(date: "2025-04-01", value: 795, action: .WITHDRAW, amount: 1200),
        ]

        let points = computeDerivativesChartData(entries: entries, config: config)
        let rows = computeDerivativesEntryRows(entries: entries)
        let last = try XCTUnwrap(points.last)
        let lastRow = try XCTUnwrap(rows.last)

        XCTAssertEqual(last.marginBalance, 795, accuracy: 0.01)
        XCTAssertEqual(last.capturedProfit, 1000, accuracy: 0.01)
        XCTAssertEqual(last.liquidPL, 1000, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(last.liquidPL, last.marginBalance)

        let expectedAPY = computeCompoundAPY(1000.0 / 795.0, 90)
        XCTAssertEqual(last.realizedAPY, expectedAPY, accuracy: 1e-6)
        XCTAssertEqual(last.liquidAPY, expectedAPY, accuracy: 1e-6)
        XCTAssertEqual(last.realizedAPY, lastRow.realizedApy, accuracy: 1e-9)
        XCTAssertEqual(last.liquidAPY, lastRow.liquidApy, accuracy: 1e-9)
        // Old `max(1.0, ...)` linear formula would have produced ~4055 (405,500% APY).
        XCTAssertLessThan(last.liquidAPY, 100, "Fallback denominator must prevent million-percent APY spikes")
    }

    /// When `effectiveMarginBalance <= 0` or `days <= 0`, both `realizedAPY` and `liquidAPY`
    /// must return `0.0` cleanly without dividing by zero or producing NaN/Inf.
    func testDerivativesChartDataZeroOrNegativeMarginBalanceReturnsZeroAPY() throws {
        let config = derivativesConfig()
        let entries: [FundEntry] = [
            FundEntry(date: "2025-01-01", value: 500, action: .DEPOSIT, amount: 500),
            FundEntry(date: "2025-01-10", value: 550, action: .FUNDING, amount: 50),
            // Full withdrawal: effectiveMarginBalance = 0, liquidPL = 50 → denominator = 0.
            FundEntry(date: "2025-01-20", value: 0, action: .WITHDRAW, amount: 550),
            // Additional fee pushes marginBalance negative (-10) while liquidPL = 50 → denominator = -10.
            FundEntry(date: "2025-01-30", value: 0, action: .FEE, amount: 10),
        ]

        let points = computeDerivativesChartData(entries: entries, config: config)
        XCTAssertEqual(points.count, 4)

        let zeroBalancePoint = points[2]
        XCTAssertEqual(zeroBalancePoint.marginBalance, 0, accuracy: 1e-9)
        XCTAssertEqual(zeroBalancePoint.realizedAPY, 0, accuracy: 1e-9)
        XCTAssertEqual(zeroBalancePoint.liquidAPY, 0, accuracy: 1e-9)
        XCTAssertTrue(zeroBalancePoint.realizedAPY.isFinite)
        XCTAssertTrue(zeroBalancePoint.liquidAPY.isFinite)

        let negativeBalancePoint = points[3]
        XCTAssertEqual(negativeBalancePoint.marginBalance, -10, accuracy: 1e-9)
        XCTAssertEqual(negativeBalancePoint.realizedAPY, 0, accuracy: 1e-9)
        XCTAssertEqual(negativeBalancePoint.liquidAPY, 0, accuracy: 1e-9)
        XCTAssertTrue(negativeBalancePoint.realizedAPY.isFinite)
        XCTAssertTrue(negativeBalancePoint.liquidAPY.isFinite)

        // Direct guard check for days <= 0 on shared helper.
        var acc = DerivativesAccumulator()
        acc.apply(entries[0])
        acc.apply(entries[1])
        let zeroDayAPY = acc.apy(days: 0)
        XCTAssertEqual(zeroDayAPY.realized, 0, accuracy: 1e-9)
        XCTAssertEqual(zeroDayAPY.liquid, 0, accuracy: 1e-9)
        let negativeDayAPY = acc.apy(days: -5)
        XCTAssertEqual(negativeDayAPY.realized, 0, accuracy: 1e-9)
        XCTAssertEqual(negativeDayAPY.liquid, 0, accuracy: 1e-9)
    }

    // MARK: - APY points (non-cash, single buy, fixed gain)

    /// A stock fund with a single BUY and a later HOLD whose `value` reflects a gain.
    /// The APY chart points must be non-zero and positive at the gain point (falsifiable:
    /// a sign flip or zeroed gain breaks this), and the realized line stays 0 with no sells.
    func testAPYPointsForSingleBuyFixedGainFund() throws {
        var config = FundConfig(
            fund_type: .stock, status: .active,
            target_apy: 0.10, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.25, min_profit_usd: 100, cash_apy: 0.04
        )
        config.accumulate = true
        // Buy $1000 on day 0; 365 days later the position is worth $1100 (10% gain, held).
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-12-31", value: 1100, action: .HOLD),
        ]
        let points = computeAPYPoints(entries: entries, config: config)
        XCTAssertEqual(points.count, 2)

        // No sells → realized APY stays 0 across the series.
        XCTAssertEqual(points[0].realizedAPY, 0, accuracy: 0.0001)
        XCTAssertEqual(points[1].realizedAPY, 0, accuracy: 0.0001)

        // Liquid APY tracks unrealized gain. At ~1 year and +10% unrealized, it must be
        // a positive number near 0.10 (not zero, not negative).
        XCTAssertGreaterThan(points[1].liquidAPY, 0.05,
                             "A held +10% over ~1yr should yield a clearly positive liquid APY")
        XCTAssertLessThan(points[1].liquidAPY, 0.20)
    }

    // MARK: - Same-date collapse (end-of-day snapshot)

    /// Multiple entries on one date must collapse to a single end-of-day point in every
    /// chart series. Repeated x-values render as vertical spikes and self-intersecting
    /// area fills (the BTC2 chart artifacts), so this is a rendering invariant, not just
    /// a data nicety. The intra-day BUY here transiently pushes invested to $11,000; the
    /// same-day SELL brings it back down — only the post-sell state may surface.
    func testSameDateEntriesCollapseToEndOfDayPoint() throws {
        var config = FundConfig(fund_type: .stock, status: .active)
        config.accumulate = false
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-06-01", value: 11000, action: .BUY, amount: 10000, shares: 100),
            FundEntry(date: "2024-06-01", value: 5500, action: .SELL, amount: 5500, shares: 55),
            FundEntry(date: "2024-12-31", value: 5600, action: .HOLD),
        ]

        let valuePoints = computeValuePoints(entries: entries, config: config)
        XCTAssertEqual(valuePoints.map(\.date), ["2024-01-01", "2024-06-01", "2024-12-31"],
                       "Same-date entries must collapse to one point per date")
        let midDay = try XCTUnwrap(valuePoints.first { $0.date == "2024-06-01" })
        XCTAssertLessThan(midDay.invested, 11000,
                          "The intra-day invested spike must not survive the end-of-day collapse")

        let apyPoints = computeAPYPoints(entries: entries, config: config)
        XCTAssertEqual(apyPoints.map(\.date), ["2024-01-01", "2024-06-01", "2024-12-31"])

        let plPoints = computePLPoints(entries: entries, config: config)
        XCTAssertEqual(plPoints.map(\.date), ["2024-01-01", "2024-06-01", "2024-12-31"])

        let profitPoints = computeProfitPoints(entries: entries, config: config)
        XCTAssertEqual(profitPoints.map(\.date), ["2024-01-01", "2024-06-01", "2024-12-31"])
    }

    /// Cash fund APY uses TWAB. A single deposit earning a year of interest yields a
    /// positive APY at the interest entry; before any interest it is 0.
    func testCashAPYPointsForFixedInterestFund() throws {
        let config = FundConfig(fund_type: .cash, status: .active, cash_apy: 0.05)
        // $10,000 balance; one year later $500 interest credited (5% simple).
        let entries = [
            FundEntry(date: "2024-01-01", value: 10000, cash: 10000, action: .DEPOSIT, amount: 10000),
            FundEntry(date: "2024-12-31", value: 10500, cash: 10500, action: .INTEREST, cash_interest: 500),
        ]
        let points = computeAPYPoints(entries: entries, config: config)
        XCTAssertEqual(points.count, 2)
        // First entry: no interest yet → APY 0.
        XCTAssertEqual(points[0].realizedAPY, 0, accuracy: 0.0001)
        // Second entry: $500 on a ~$10k TWAB over ~365 days → positive APY near 5%.
        XCTAssertGreaterThan(points[1].realizedAPY, 0.03,
                             "A year of 5% interest must produce a clearly positive cash APY")
        XCTAssertLessThan(points[1].realizedAPY, 0.08)
        // Cash funds report the same value on realized and liquid lines.
        XCTAssertEqual(points[1].realizedAPY, points[1].liquidAPY, accuracy: 0.0001)
    }

    // MARK: - Value points expected target equivalence

    /// Verifies that every sampled `ValuePoint.target` produced by `computeValuePoints`
    /// matches `computeExpectedTarget` evaluated on the matching chronological prefix.
    private func assertValuePointTargetsMatchReference(
        entries: [FundEntry],
        config: FundConfig,
        accuracy: Double = 1e-6,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let ordered = sortedChronologically(entries)
        let points = computeValuePoints(entries: entries, config: config)

        for point in points {
            let prefixTrades = entriesToTrades(ordered.filter { $0.date <= point.date })
            let expected = computeExpectedTarget(config: config, trades: prefixTrades, asOfDate: point.date)
            XCTAssertEqual(
                point.target, expected, accuracy: accuracy,
                "Target mismatch on \(point.date)", file: file, line: line
            )
        }
    }

    func testValuePointsTargetMatchesReferenceForBuysAndHarvestPartialSells() {
        var config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.15)
        config.accumulate = false
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-03-01", value: 1600, action: .BUY, amount: 500, shares: 5),
            FundEntry(date: "2024-06-01", value: 2000, action: .SELL, amount: 600, shares: 4.5),
            FundEntry(date: "2024-09-01", value: 1800, action: .BUY, amount: 400, shares: 3),
            FundEntry(date: "2024-11-01", value: 2200, action: .SELL, amount: 550), // value-based partial sell
            FundEntry(date: "2025-01-01", value: 2400, action: .HOLD),
        ]

        assertValuePointTargetsMatchReference(entries: entries, config: config)
    }

    func testValuePointsTargetMatchesReferenceForAccumulatePartialSells() {
        var config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.12)
        config.accumulate = true
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-04-01", value: 1500, action: .BUY, amount: 500, shares: 5),
            FundEntry(date: "2024-07-01", value: 2200, action: .SELL, amount: 400, shares: 2),
            FundEntry(date: "2024-10-01", value: 2500, action: .SELL, amount: 300, shares: 1.5),
            FundEntry(date: "2025-01-01", value: 2700, action: .HOLD),
        ]

        assertValuePointTargetsMatchReference(entries: entries, config: config)
    }

    func testValuePointsTargetMatchesReferenceAcrossFullLiquidationsAndReentries() throws {
        var config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.20)
        config.accumulate = false
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-04-01", value: 1300, action: .SELL, amount: 1300, shares: 10), // share full liquidation
            FundEntry(date: "2024-05-01", value: 0, action: .HOLD),
            FundEntry(date: "2024-06-01", value: 800, action: .BUY, amount: 800, shares: 8), // fresh re-entry
            FundEntry(date: "2024-09-01", value: 950, action: .SELL, amount: 950), // value full liquidation
            FundEntry(date: "2024-10-01", value: 1200, action: .BUY, amount: 1200, shares: 12), // second re-entry
            FundEntry(date: "2025-01-01", value: 1350, action: .HOLD),
        ]

        assertValuePointTargetsMatchReference(entries: entries, config: config)

        let points = computeValuePoints(entries: entries, config: config)
        let afterClose = try XCTUnwrap(points.first { $0.date == "2024-04-01" })
        XCTAssertEqual(afterClose.target, 0, accuracy: 1e-9, "Full liquidation must reset expected target to 0")
        let reentry = try XCTUnwrap(points.first { $0.date == "2024-06-01" })
        XCTAssertEqual(reentry.target, 800, accuracy: 1e-6, "Re-entry after full liquidation must start fresh with no carried target")
    }

    func testValuePointsTargetMatchesReferenceForZeroTargetApy() {
        var config = FundConfig(fund_type: .stock, status: .active, target_apy: 0)
        config.accumulate = false
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-06-01", value: 2000, action: .SELL, amount: 500, shares: 2.5),
            FundEntry(date: "2024-09-01", value: 1800, action: .BUY, amount: 400, shares: 2),
            FundEntry(date: "2025-01-01", value: 2100, action: .HOLD),
        ]

        assertValuePointTargetsMatchReference(entries: entries, config: config)
    }

    func testValuePointsTargetMatchesReferenceForSameDateTrades() {
        var config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.18)
        config.accumulate = false
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-01-01", value: 1500, action: .BUY, amount: 500, shares: 5),
            FundEntry(date: "2024-06-01", value: 11500, action: .BUY, amount: 10000, shares: 100),
            FundEntry(date: "2024-06-01", value: 5750, action: .SELL, amount: 5750, shares: 57.5),
            FundEntry(date: "2024-09-01", value: 6000, action: .SELL, amount: 6000, shares: 57.5), // full liquidation
            FundEntry(date: "2024-09-01", value: 2000, action: .BUY, amount: 2000, shares: 20), // same-day re-entry
            FundEntry(date: "2024-12-31", value: 2200, action: .HOLD),
        ]

        assertValuePointTargetsMatchReference(entries: entries, config: config)
    }

    func testValuePointsTargetForEmptyAndTradeFreeHistories() {
        let config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.10)

        XCTAssertTrue(computeValuePoints(entries: [], config: config).isEmpty)

        let tradeFreeEntries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2024-06-01", value: 1050, action: .HOLD),
            FundEntry(date: "2024-12-31", value: 1100, action: .WITHDRAW, amount: 100),
        ]
        let points = computeValuePoints(entries: tradeFreeEntries, config: config)
        XCTAssertEqual(points.count, 3)
        for point in points {
            XCTAssertEqual(point.target, 0, accuracy: 1e-9)
        }
    }

    func testComputeValuePointsPerformance2000Entries() {
        var config = FundConfig(fund_type: .stock, status: .active, target_apy: 0.12)
        config.accumulate = false

        let cal = Calendar(identifier: .gregorian)
        let start = cal.date(from: DateComponents(year: 2020, month: 1, day: 1))!
        var entries: [FundEntry] = []
        entries.reserveCapacity(2000)

        var shares = 0.0
        var price = 100.0
        for i in 0..<2000 {
            let date = isoDateFormatter.string(from: cal.date(byAdding: .day, value: i, to: start)!)
            price = 100.0 + Double(i % 40) * 0.5
            if i % 100 == 99 && shares > 0 {
                // Periodic full liquidation
                let value = shares * price
                entries.append(FundEntry(date: date, value: value, action: .SELL, amount: value, shares: shares))
                shares = 0
            } else if i % 15 == 0 && shares > 2 {
                // Periodic partial harvest sell
                let sellShares = shares * 0.25
                let value = shares * price
                entries.append(FundEntry(date: date, value: value, action: .SELL, amount: sellShares * price, shares: sellShares))
                shares -= sellShares
            } else if i % 3 == 0 {
                // Regular buy
                let buyAmount = 200.0
                let buyShares = buyAmount / price
                let value = shares * price
                entries.append(FundEntry(date: date, value: value, action: .BUY, amount: buyAmount, shares: buyShares))
                shares += buyShares
            } else {
                entries.append(FundEntry(date: date, value: shares * price, action: .HOLD))
            }
        }

        // Guard against regressions: verify reference equivalence once, then measure runtime.
        assertValuePointTargetsMatchReference(entries: entries, config: config)

        measure {
            let points = computeValuePoints(entries: entries, config: config)
            XCTAssertFalse(points.isEmpty)
        }
    }

    // MARK: - Deferred Date Parsing & Downsampling Parity

    func testDownsampledChartSeriesPreserveParityAndParsedDates() throws {
        var stockConfig = FundConfig(fund_type: .stock, status: .active, target_apy: 0.12)
        stockConfig.accumulate = false

        let cal = Calendar(identifier: .gregorian)
        let start = cal.date(from: DateComponents(year: 2022, month: 1, day: 1))!
        var stockEntries: [FundEntry] = []
        var shares = 0.0
        for i in 0..<240 {
            // Every 4th entry shares a date with the previous entry to exercise same-day collapse
            let dayOffset = i - (i / 4)
            let date = isoDateFormatter.string(from: cal.date(byAdding: .day, value: dayOffset, to: start)!)
            let price = 100.0 + Double(i % 25)
            if i % 3 == 0 {
                let amt = 250.0
                shares += amt / price
                stockEntries.append(FundEntry(
                    date: date, value: shares * price, action: .BUY, amount: amt, shares: amt / price,
                    dividend: i % 12 == 0 ? 4.0 : nil
                ))
            } else if i % 10 == 0 && shares > 1 {
                let sellShares = shares * 0.2
                stockEntries.append(FundEntry(
                    date: date, value: shares * price, action: .SELL, amount: sellShares * price, shares: sellShares
                ))
                shares -= sellShares
            } else {
                stockEntries.append(FundEntry(
                    date: date, value: shares * price, action: .HOLD, cash_interest: i % 7 == 0 ? 1.5 : nil
                ))
            }
        }

        let orderedStock = sortedChronologically(stockEntries)
        let allRows = computeEntryRows(entries: orderedStock, config: stockConfig)
        var dailyPairs: [(FundEntry, ComputedEntryRow)] = []
        for pair in zip(orderedStock, allRows) {
            if let last = dailyPairs.last, last.0.date == pair.0.date {
                dailyPairs[dailyPairs.count - 1] = pair
            } else {
                dailyPairs.append(pair)
            }
        }
        let expectedSampledPairs = sampleArray(dailyPairs, maxPoints: 60)

        let plPoints = computePLPoints(entries: stockEntries, config: stockConfig)
        let apyPoints = computeAPYPoints(entries: stockEntries, config: stockConfig)
        let profitPoints = computeProfitPoints(entries: stockEntries, config: stockConfig)

        XCTAssertEqual(plPoints.count, expectedSampledPairs.count)
        XCTAssertEqual(apyPoints.count, expectedSampledPairs.count)
        XCTAssertEqual(profitPoints.count, expectedSampledPairs.count)
        XCTAssertLessThan(plPoints.count, dailyPairs.count, "History should exceed 60 days so downsampling runs")

        for (idx, pair) in expectedSampledPairs.enumerated() {
            let expectedDate = parseISODate(pair.0.date, fallback: .distantPast)
            XCTAssertEqual(plPoints[idx].id, pair.0.date)
            XCTAssertEqual(plPoints[idx].date, pair.0.date)
            XCTAssertEqual(plPoints[idx].parsedDate, expectedDate)
            XCTAssertEqual(plPoints[idx].realized, pair.1.realized, accuracy: 1e-9)
            XCTAssertEqual(plPoints[idx].liquid, pair.1.liquidPnl, accuracy: 1e-9)

            XCTAssertEqual(apyPoints[idx].id, pair.0.date)
            XCTAssertEqual(apyPoints[idx].date, pair.0.date)
            XCTAssertEqual(apyPoints[idx].parsedDate, expectedDate)
            XCTAssertEqual(apyPoints[idx].realizedAPY, pair.1.realizedApy, accuracy: 1e-9)
            XCTAssertEqual(apyPoints[idx].liquidAPY, pair.1.liquidApy, accuracy: 1e-9)

            XCTAssertEqual(profitPoints[idx].id, pair.0.date)
            XCTAssertEqual(profitPoints[idx].date, pair.0.date)
            XCTAssertEqual(profitPoints[idx].parsedDate, expectedDate)
        }

        // Derivatives chart series: same-day collapse + downsampling + parsedDate parity
        var derivEntries: [FundEntry] = [
            FundEntry(date: "2022-01-01", value: 5000, action: .DEPOSIT, amount: 5000),
        ]
        for i in 1..<240 {
            let dayOffset = i - (i / 4)
            let date = isoDateFormatter.string(from: cal.date(byAdding: .day, value: dayOffset, to: start)!)
            let price = 50.0 + Double(i % 20)
            if i % 3 == 0 {
                derivEntries.append(FundEntry(date: date, value: 5000, action: .BUY, amount: price * 2, price: price, contracts: 2, fee: 0.5))
            } else if i % 8 == 0 {
                derivEntries.append(FundEntry(date: date, value: 5000, action: .SELL, amount: price, price: price, contracts: 1, fee: 0.25))
            } else {
                derivEntries.append(FundEntry(date: date, value: 5000, action: .FUNDING, amount: 1.5))
            }
        }
        let derivPoints = computeDerivativesChartData(entries: derivEntries, config: derivativesConfig())
        XCTAssertEqual(derivPoints.count, expectedSampledPairs.count)
        for point in derivPoints {
            XCTAssertEqual(point.parsedDate, parseISODate(point.date, fallback: .distantPast))
            XCTAssertEqual(point.dateValue, point.parsedDate)
        }

        // Malformed dates still fall back to .distantPast
        let malformedEntries = [FundEntry(date: "not-a-date", value: 1000, action: .BUY, amount: 1000, shares: 10)]
        XCTAssertEqual(computePLPoints(entries: malformedEntries, config: stockConfig).first?.parsedDate, .distantPast)
        XCTAssertEqual(computeAPYPoints(entries: malformedEntries, config: stockConfig).first?.parsedDate, .distantPast)
        XCTAssertEqual(computeProfitPoints(entries: malformedEntries, config: stockConfig).first?.parsedDate, .distantPast)
        XCTAssertEqual(computeDerivativesChartData(entries: malformedEntries, config: derivativesConfig()).first?.parsedDate, .distantPast)
    }
}

import XCTest
import os
@testable import EscapeMint

final class EngineTests: XCTestCase {

    // MARK: - Helpers

    /// Build a minimal stock FundConfig with sensible defaults for testing
    private func makeStockConfig(
        targetApy: Double = 0.10,
        inputMin: Double = 100,
        inputMid: Double = 150,
        inputMax: Double = 200,
        maxAtPct: Double = -0.25,
        minProfit: Double = 100,
        accumulate: Bool = true,
        status: FundStatus = .active,
        cashApy: Double = 0.044,
        manageCash: Bool = true
    ) -> FundConfig {
        FundConfig(
            fund_type: .stock, status: status,
            target_apy: targetApy, interval_days: 7,
            input_min_usd: inputMin, input_mid_usd: inputMid, input_max_usd: inputMax,
            max_at_pct: maxAtPct, min_profit_usd: minProfit,
            cash_apy: cashApy, manage_cash: manageCash, accumulate: accumulate
        )
    }

    // MARK: - computeRecommendation: BUY

    func testComputeRecommendationBuy() {
        let config = makeStockConfig()
        let state = FundState(
            cashAvailableUsd: 4500,
            expectedTargetUsd: 550,
            actualValueUsd: 500,
            startInputUsd: 500,
            gainUsd: 0,
            gainPct: 0,
            targetDiffUsd: -50,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .BUY)
        // At cost basis (gainUsd == 0), should use input_min_usd
        XCTAssertEqual(rec!.amount, 100, accuracy: 0.01)
    }

    func testComputeRecommendationBuyMidWhenDown() {
        let config = makeStockConfig()
        // Loss but not below maxAtPct — should recommend mid amount
        let state = FundState(
            cashAvailableUsd: 4500,
            expectedTargetUsd: 550,
            actualValueUsd: 450,
            startInputUsd: 500,
            gainUsd: -50,
            gainPct: -0.10,
            targetDiffUsd: -100,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .BUY)
        XCTAssertEqual(rec!.amount, 150, accuracy: 0.01)
    }

    func testComputeRecommendationBuyMaxWhenDeepLoss() {
        let config = makeStockConfig()
        // Deep loss exceeding maxAtPct — should recommend max amount
        let state = FundState(
            cashAvailableUsd: 4500,
            expectedTargetUsd: 550,
            actualValueUsd: 350,
            startInputUsd: 500,
            gainUsd: -150,
            gainPct: -0.30,
            targetDiffUsd: -200,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .BUY)
        XCTAssertEqual(rec!.amount, 200, accuracy: 0.01)
    }

    func testComputeRecommendationInitialBuy() {
        let config = makeStockConfig()
        // No investment yet — should recommend initial buy
        let state = FundState(
            cashAvailableUsd: 5000,
            expectedTargetUsd: 0,
            actualValueUsd: 0,
            startInputUsd: 0,
            gainUsd: 0,
            gainPct: 0,
            targetDiffUsd: 0,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .BUY)
        // Initial buy uses input_min_usd capped by cash
        XCTAssertEqual(rec!.amount, 100, accuracy: 0.01)
    }

    // MARK: - computeRecommendation: SELL

    func testComputeRecommendationSell() {
        let config = makeStockConfig(minProfit: 100, accumulate: true)
        // Above target by more than min_profit AND in profit
        let state = FundState(
            cashAvailableUsd: 4000,
            expectedTargetUsd: 500,
            actualValueUsd: 700,
            startInputUsd: 500,
            gainUsd: 200,
            gainPct: 0.40,
            targetDiffUsd: 200,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .SELL)
        // In accumulate mode, sell amount is the DCA limit (input_min since gain > 0)
        XCTAssertEqual(rec!.amount, 100, accuracy: 0.01)
    }

    func testComputeRecommendationSellHarvestMode() {
        let config = makeStockConfig(minProfit: 100, accumulate: false)
        let state = FundState(
            cashAvailableUsd: 4000,
            expectedTargetUsd: 500,
            actualValueUsd: 700,
            startInputUsd: 500,
            gainUsd: 200,
            gainPct: 0.40,
            targetDiffUsd: 200,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .SELL)
        // In harvest mode, sell entire position
        XCTAssertEqual(rec!.amount, 700, accuracy: 0.01)
    }

    func testComputeRecommendationDoesNotSellUnrealizedLossEvenAboveTarget() {
        let config = makeStockConfig(minProfit: 100, accumulate: false)
        let state = FundState(
            cashAvailableUsd: 4000,
            expectedTargetUsd: 800,
            actualValueUsd: 1000,
            startInputUsd: 1200,
            gainUsd: -200,
            gainPct: -1.0 / 6.0,
            targetDiffUsd: 200,
            cashInterestUsd: 0,
            realizedGainsUsd: 300
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertNotEqual(rec?.action, .SELL)
        XCTAssertEqual(rec?.action, .BUY)
        XCTAssertEqual(rec!.amount, 150, accuracy: 0.01)
    }

    // MARK: - computeRecommendation: HOLD

    func testComputeRecommendationHold() {
        let config = makeStockConfig()
        // Below target but no cash available — should HOLD
        let state = FundState(
            cashAvailableUsd: 0,
            expectedTargetUsd: 550,
            actualValueUsd: 500,
            startInputUsd: 500,
            gainUsd: 0,
            gainPct: 0,
            targetDiffUsd: -50,
            cashInterestUsd: 0,
            realizedGainsUsd: 0
        )

        let rec = computeRecommendation(config: config, state: state)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .HOLD)
        XCTAssertEqual(rec!.amount, 0, accuracy: 0.01)
    }

    // MARK: - computeRecommendation: nil cases

    // These tests use *non-default* state values. A regression that returned nil for all
    // fund types regardless of config would still pass if the state were `FundState()` —
    // which defeats the point of verifying the type/status-specific nil behaviour.

    private func makeNonDefaultState() -> FundState {
        var s = FundState()
        s.actualValueUsd = 5000
        s.cashAvailableUsd = 1500
        s.startInputUsd = 4000
        s.expectedTargetUsd = 4500
        s.gainUsd = 1000
        s.realizedGainsUsd = 250
        return s
    }

    func testComputeRecommendationNilForCash() {
        var config = makeStockConfig()
        config.fund_type = .cash
        // Use populated state to verify nil is driven by fund_type, not empty state.
        XCTAssertNil(computeRecommendation(config: config, state: makeNonDefaultState()))
    }

    func testComputeRecommendationNilForDerivatives() {
        var config = makeStockConfig()
        config.fund_type = .derivatives
        XCTAssertNil(computeRecommendation(config: config, state: makeNonDefaultState()))
    }

    func testComputeRecommendationNilForClosed() {
        let config = makeStockConfig(status: .closed)
        XCTAssertNil(computeRecommendation(config: config, state: makeNonDefaultState()))
    }

    // Positive control: with the SAME non-default state and a standard stock config,
    // computeRecommendation MUST return a fully-specified, non-default recommendation.
    // Asserting the exact action and amount (rather than merely non-nil) proves the
    // recommendation engine actually evaluated this state — a regression that returned a
    // default/empty Recommendation, or short-circuited to the wrong branch, would still
    // pass a bare non-nil check. This makes the nil tests above meaningful: the same
    // state yields a concrete BUY here, so their nil results are driven purely by the
    // fund_type/status branches.
    //
    // Trace for makeNonDefaultState() with the standard stock config:
    //   startInputUsd = 4000 (not initial buy), gainUsd = +1000 (in profit),
    //   targetDiffUsd = 0 (default) which is NOT > min_profit_usd (100) -> no SELL,
    //   computeLimit -> input_min_usd (100) since gain is positive,
    //   buyAmount = min(limit 100, cashAvailableUsd 1500) = 100 -> BUY 100.
    func testComputeRecommendationNonNilForStockWithState() {
        let config = makeStockConfig()
        let rec = computeRecommendation(config: config, state: makeNonDefaultState())
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.action, .BUY)
        XCTAssertEqual(rec!.amount, 100, accuracy: 0.01)
    }

    // MARK: - computeExpectedTarget

    func testComputeExpectedTarget() {
        let config = makeStockConfig(targetApy: 0.10)
        let trades = [
            Trade(date: "2024-01-01", amountUsd: 1000, type: .buy),
        ]
        // After exactly 365 days at 10% APY, expected target = 1000 + 1000*0.10 = 1100
        let result = computeExpectedTarget(config: config, trades: trades, asOfDate: "2025-01-01")
        XCTAssertEqual(result, 1100, accuracy: 1.0)
    }

    func testComputeExpectedTargetMultipleTrades() {
        let config = makeStockConfig(targetApy: 0.10)
        let trades = [
            Trade(date: "2024-01-01", amountUsd: 500, type: .buy),
            Trade(date: "2024-07-01", amountUsd: 500, type: .buy),
        ]
        // First buy: 365 days at 10% -> gain ~50
        // Second buy: ~184 days at 10% -> gain ~24.5
        let result = computeExpectedTarget(config: config, trades: trades, asOfDate: "2025-01-01")
        // Total start input = 1000, expected gains ~ 74.5
        XCTAssertGreaterThan(result, 1050)
        XCTAssertLessThan(result, 1100)
    }

    // MARK: - APY Calculations

    func testComputeProjectedAnnualReturn() {
        let projected = computeProjectedAnnualReturn(10000, 0.12)
        XCTAssertEqual(projected, 1200, accuracy: 0.01)
    }

    // MARK: - Closed Fund Metrics

    func testComputeClosedFundMetrics() {
        let trades = [
            Trade(date: "2024-01-01", amountUsd: 1000, type: .buy),
            Trade(date: "2024-07-01", amountUsd: 1200, type: .sell),
        ]
        let dividends = [Dividend(date: "2024-04-01", amountUsd: 25)]
        let expenses = [Expense(date: "2024-03-01", amountUsd: 5)]

        let metrics = computeClosedFundMetrics(
            trades: trades, dividends: dividends, expenses: expenses,
            cashInterest: 10, startDate: "2024-01-01", endDate: "2024-07-01"
        )

        XCTAssertEqual(metrics.totalInvestedUsd, 1000, accuracy: 0.01)
        XCTAssertEqual(metrics.totalReturnedUsd, 1200, accuracy: 0.01)
        XCTAssertEqual(metrics.totalDividendsUsd, 25, accuracy: 0.01)
        XCTAssertEqual(metrics.totalExpensesUsd, 5, accuracy: 0.01)
        XCTAssertEqual(metrics.totalCashInterestUsd, 10, accuracy: 0.01)
        // netGain = 1200 + 25 + 10 - 5 - 1000 = 230
        XCTAssertEqual(metrics.netGainUsd, 230, accuracy: 0.01)
        // returnPct = 230 / 1000 = 0.23
        XCTAssertEqual(metrics.returnPct, 0.23, accuracy: 0.001)
        XCTAssertEqual(metrics.startDate, "2024-01-01")
        XCTAssertEqual(metrics.endDate, "2024-07-01")
        XCTAssertGreaterThan(metrics.durationDays, 180)
        // APY should be annualized from ~6 months of 23% return
        XCTAssertGreaterThan(metrics.apy, 0.23)
    }

    func testComputeClosedFundMetricsNoTrades() {
        let metrics = computeClosedFundMetrics(
            trades: [], dividends: [], expenses: [],
            cashInterest: 0, startDate: "2024-01-01", endDate: "2024-01-01"
        )
        XCTAssertEqual(metrics.totalInvestedUsd, 0)
        XCTAssertEqual(metrics.netGainUsd, 0)
    }

    // MARK: - Share Tracking & Liquidation

    func testTrackSharesBuy() {
        var trade = Trade(date: "2025-01-01", amountUsd: 500, type: .buy)
        trade.shares = 10
        let result = trackShares(trade: trade, currentShares: 5)
        XCTAssertEqual(result, 15, accuracy: 0.001)
    }

    func testTrackSharesSell() {
        var trade = Trade(date: "2025-01-01", amountUsd: 500, type: .sell)
        trade.shares = 3
        let result = trackShares(trade: trade, currentShares: 10)
        XCTAssertEqual(result, 7, accuracy: 0.001)
    }

    func testTrackSharesNilShares() {
        let trade = Trade(date: "2025-01-01", amountUsd: 500, type: .buy)
        // No shares set — should return current shares unchanged
        let result = trackShares(trade: trade, currentShares: 10)
        XCTAssertEqual(result, 10, accuracy: 0.001)
    }

    func testDetectFullLiquidationByShares() {
        var trade = Trade(date: "2025-01-01", amountUsd: 500, type: .sell)
        trade.shares = 10
        trade.value = 500
        // After selling, sumShares is 0 — liquidation
        let result = detectFullLiquidation(trade: trade, sumShares: 0, totalBuys: 500, totalSells: 500)
        XCTAssertTrue(result)
    }

    func testDetectFullLiquidationByValue() {
        var trade = Trade(date: "2025-01-01", amountUsd: 500, type: .sell)
        trade.value = 500
        // value <= amount + 0.01
        let result = detectFullLiquidation(trade: trade, sumShares: 5, totalBuys: 1000, totalSells: 500)
        XCTAssertTrue(result)
    }

    func testDetectFullLiquidationByDollars() {
        var trade = Trade(date: "2025-01-01", amountUsd: 600, type: .sell)
        // No recorded equity: sells covering all buys close the position.
        XCTAssertTrue(detectFullLiquidation(trade: trade, sumShares: 5, totalBuys: 500, totalSells: 600))
        // $600 sold from a recorded $1,000 leaves $400 open, even though it exceeds the cost.
        trade.value = 1000
        XCTAssertFalse(detectFullLiquidation(trade: trade, sumShares: 5, totalBuys: 500, totalSells: 600))
    }

    func testDetectNotLiquidation() {
        var trade = Trade(date: "2025-01-01", amountUsd: 200, type: .sell)
        trade.value = 800
        let result = detectFullLiquidation(trade: trade, sumShares: 5, totalBuys: 1000, totalSells: 200)
        XCTAssertFalse(result)
    }

    func testIsFullLiquidationShareBased() {
        // sumShares near zero
        XCTAssertTrue(isFullLiquidation(shares: 10, value: 500, amount: 200, sumShares: 0.00001, totalBuys: 1000, totalSells: 200))
    }

    // MARK: - computeLimit

    func testComputeLimitMinWhenGainsPositive() {
        let config = makeStockConfig(inputMin: 100, inputMid: 150, inputMax: 200)
        let state = FundState(startInputUsd: 500, gainUsd: 10, gainPct: 0.02)
        XCTAssertEqual(computeLimit(config: config, state: state), 100)
    }

    func testComputeLimitMidWhenLoss() {
        let config = makeStockConfig(inputMin: 100, inputMid: 150, inputMax: 200)
        let state = FundState(startInputUsd: 500, gainUsd: -30, gainPct: -0.06)
        XCTAssertEqual(computeLimit(config: config, state: state), 150)
    }

    func testComputeLimitMaxWhenDeepLoss() {
        let config = makeStockConfig(inputMin: 100, inputMid: 150, inputMax: 200, maxAtPct: -0.25)
        let state = FundState(startInputUsd: 500, gainUsd: -150, gainPct: -0.30)
        XCTAssertEqual(computeLimit(config: config, state: state), 200)
    }

    func testComputeLimitMinWhenNoStartInput() {
        let config = makeStockConfig(inputMin: 100)
        let state = FundState(startInputUsd: 0)
        XCTAssertEqual(computeLimit(config: config, state: state), 100)
    }

    // MARK: - Formatting

    func testFormatCurrency() {
        let result = formatCurrency(1234.56)
        XCTAssertEqual(result, "$1,234.56")
    }

    func testFormatCurrencySmallValue() {
        let result = formatCurrency(42.50)
        XCTAssertEqual(result, "$42.50")
    }

    func testFormatCurrencyZero() {
        let result = formatCurrency(0)
        XCTAssertEqual(result, "$0")
    }

    func testFormatCurrencyNegative() {
        let result = formatCurrency(-500.00)
        XCTAssertEqual(result, "-$500")
    }

    func testCurrencyOmitsOnlyZeroFractions() {
        let formats: [(Double) -> String] = [
            { formatCurrency($0) }, { formatCurrencyFull($0) }, { formatWidgetCurrency($0) }
        ]
        for format in formats {
            XCTAssertEqual(format(42), "$42")
            XCTAssertEqual(format(42.50), "$42.50")
            XCTAssertEqual(format(-42), "-$42")
            XCTAssertEqual(format(0), "$0")
            XCTAssertEqual(format(42.001), "$42")
            XCTAssertEqual(format(42.01), "$42.01")
        }
        XCTAssertEqual(formatCurrency(1_793_140), "$1,793,140")
        XCTAssertEqual(formatCurrency(42, decimals: 4), "$42")
        XCTAssertEqual(formatCurrencyFull(42, decimals: 4), "$42")
        XCTAssertEqual(formatCurrencyFull(42.5, decimals: 4), "$42.5000")
        XCTAssertEqual(formatCurrency(42.0001, decimals: 4), "$42.0001")
        XCTAssertEqual(formatCurrency(42.4, decimals: 0), "$42")

        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        XCTAssertEqual(currencyString(1234, using: formatter), "1.234 $")
        XCTAssertEqual(currencyString(1234.5, using: formatter), "1.234,50 $")
    }

    func testFormatCurrencyLargeValue() {
        let result = formatCurrency(1234567.89)
        XCTAssertEqual(result, "$1,234,567.89")
    }

    func testFormatPercent() {
        let result = formatPercent(0.1234)
        XCTAssertEqual(result, "12.34%")
    }

    func testFormatPercentZero() {
        let result = formatPercent(0)
        XCTAssertEqual(result, "0.00%")
    }

    func testFormatPercentNegative() {
        let result = formatPercent(-0.0567)
        XCTAssertEqual(result, "-5.67%")
    }

    func testFormatCurrencyCompact() {
        XCTAssertEqual(formatCurrencyCompact(1_500_000), "$1.5M")
        XCTAssertEqual(formatCurrencyCompact(25_000), "$25.0K")
        XCTAssertEqual(formatCurrencyCompact(500), "$500")
        XCTAssertEqual(formatCurrencyCompact(-2_000_000), "-$2.0M")
        XCTAssertEqual(formatCurrencyCompact(-3500), "-$3.5K")
    }

    func testFormatPercentSigned() {
        XCTAssertEqual(formatPercentSigned(0.125), "+12.5%")
        XCTAssertEqual(formatPercentSigned(-0.05), "-5.0%")
        XCTAssertEqual(formatPercentSigned(0), "+0.0%")
    }

    // MARK: - Converters

    func testEntriesToTrades() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, shares: 10),
            FundEntry(date: "2025-01-08", value: 1100, action: .HOLD),
            FundEntry(date: "2025-01-15", value: 1050, action: .SELL, amount: 200, shares: 4),
            FundEntry(date: "2025-01-22", value: 900, action: .DEPOSIT, amount: 1000),
        ]

        let trades = entriesToTrades(entries)
        XCTAssertEqual(trades.count, 2)
        XCTAssertEqual(trades[0].type, .buy)
        XCTAssertEqual(trades[0].amountUsd, 500)
        XCTAssertEqual(trades[0].shares, 10)
        XCTAssertEqual(trades[1].type, .sell)
        XCTAssertEqual(trades[1].amountUsd, 200)
    }

    func testEntriesToTradesSkipsZeroAmount() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 0),
        ]
        let trades = entriesToTrades(entries)
        XCTAssertEqual(trades.count, 0)
    }

    func testEntriesToDividends() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500, dividend: 0),
            FundEntry(date: "2025-04-01", value: 1050, action: .HOLD, dividend: 25.50),
            FundEntry(date: "2025-07-01", value: 1100, action: .HOLD, dividend: 30),
        ]

        let dividends = entriesToDividends(entries)
        XCTAssertEqual(dividends.count, 2)
        XCTAssertEqual(dividends[0].amountUsd, 25.50, accuracy: 0.01)
        XCTAssertEqual(dividends[0].date, "2025-04-01")
        XCTAssertEqual(dividends[1].amountUsd, 30, accuracy: 0.01)
    }

    func testEntriesToCashFlows() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 5000, action: .DEPOSIT, amount: 1000),
            FundEntry(date: "2025-02-01", value: 5100, action: .WITHDRAW, amount: 500),
            FundEntry(date: "2025-03-01", value: 4600, action: .BUY, amount: 200),
        ]

        let cashflows = entriesToCashFlows(entries)
        XCTAssertEqual(cashflows.count, 2)
        XCTAssertEqual(cashflows[0].type, .deposit)
        XCTAssertEqual(cashflows[0].amountUsd, 1000)
        XCTAssertEqual(cashflows[1].type, .withdrawal)
        XCTAssertEqual(cashflows[1].amountUsd, 500)
    }

    func testEntriesToCashFlowsHoldWithAmount() {
        // HOLD with non-zero amount is treated as a cash flow
        let entries = [
            FundEntry(date: "2025-01-01", value: 5000, action: .HOLD, amount: 200),
            FundEntry(date: "2025-02-01", value: 5000, action: .HOLD, amount: -100),
            FundEntry(date: "2025-03-01", value: 5000, action: .HOLD, amount: 0),
        ]
        let cashflows = entriesToCashFlows(entries)
        XCTAssertEqual(cashflows.count, 2)
        XCTAssertEqual(cashflows[0].type, .deposit)
        XCTAssertEqual(cashflows[0].amountUsd, 200)
        XCTAssertEqual(cashflows[1].type, .withdrawal)
        XCTAssertEqual(cashflows[1].amountUsd, 100)
    }

    func testEntriesToExpenses() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, expense: 5),
            FundEntry(date: "2025-02-01", value: 1000, expense: 0),
            FundEntry(date: "2025-03-01", value: 1000, expense: 10),
        ]
        let expenses = entriesToExpenses(entries)
        XCTAssertEqual(expenses.count, 2)
        XCTAssertEqual(expenses[0].amountUsd, 5)
        XCTAssertEqual(expenses[1].amountUsd, 10)
    }

    // MARK: - New Entry Equity Prefill

    func testPrefilledEquityValueResetsAfterValueBasedExit() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000),
            FundEntry(date: "2025-02-01", value: 1250, action: .SELL, amount: 1250)
        ]

        XCTAssertEqual(prefilledEquityValue(for: entries), 0)
    }

    func testPrefilledEquityValueResetsAfterShareBasedExit() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            // The sell amount differs from the recorded equity, but all shares are sold.
            FundEntry(date: "2025-02-01", value: 1200, action: .SELL, amount: 1100, shares: 10)
        ]

        XCTAssertEqual(prefilledEquityValue(for: entries), 0)
    }

    func testPrefilledEquityValueHonorsGuidedExitMarker() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000),
            FundEntry(
                date: "2025-02-01",
                value: 1200,
                action: .SELL,
                amount: 1100,
                notes: "Exited position | Market slippage"
            )
        ]

        XCTAssertEqual(prefilledEquityValue(for: entries), 0)
    }

    func testPrefilledEquityValueResetsSharesBetweenPositionCycles() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            // Value-based exit has no share count, so the running position must still reset.
            FundEntry(date: "2025-02-01", value: 1200, action: .SELL, amount: 1200),
            FundEntry(date: "2025-03-01", value: 500, action: .BUY, amount: 500, shares: 5),
            FundEntry(date: "2025-04-01", value: 600, action: .SELL, amount: 500, shares: 5)
        ]

        XCTAssertEqual(prefilledEquityValue(for: entries), 0)
    }

    func testCumulativeSharesForNewEntryIncludesSameDayExit() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2025-02-01", value: 1200, action: .SELL, amount: 1100, shares: 10)
        ]

        XCTAssertEqual(cumulativeSharesForNewEntry(entries: entries, on: "2025-02-01"), 0)
    }

    func testPrefilledEquityValueCarriesForwardAfterPartialSell() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2025-02-01", value: 1200, action: .SELL, amount: 200, shares: 2)
        ]

        XCTAssertEqual(prefilledEquityValue(for: entries), 1200, accuracy: 0.01)
    }

    func testGetFundStartDate() {
        let entries = [
            FundEntry(date: "2025-03-01", value: 300),
            FundEntry(date: "2025-01-01", value: 100),
            FundEntry(date: "2025-02-01", value: 200),
        ]
        XCTAssertEqual(getFundStartDate(entries), "2025-01-01")
    }

    // MARK: - Date Utilities

    func testDaysBetween() {
        XCTAssertEqual(daysBetween("2025-01-01", "2025-01-31"), 30)
        XCTAssertEqual(daysBetween("2025-01-01", "2025-01-01"), 0)
        XCTAssertEqual(daysBetween("2025-01-31", "2025-01-01"), -30)
    }

    func testFormatTooltipDate() {
        let result = formatTooltipDate("2025-03-15")
        XCTAssertEqual(result, "Mar 15, 2025")
    }

    // MARK: - TSV Parsing & Serialization

    func testParseTSVRoundTrip() throws {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, cash: 4000, action: .BUY, amount: 500, shares: 10, price: 50),
            FundEntry(date: "2025-01-08", value: 1050, cash: 3950, action: .HOLD),
            FundEntry(date: "2025-01-15", value: 1100, cash: 3900, action: .SELL, amount: 200, shares: 4, price: 55, dividend: 5.25),
        ]

        let tsv = buildTSV(entries)
        let parsed = try XCTUnwrap(readableTSV(tsv))

        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].date, "2025-01-01")
        XCTAssertEqual(parsed[0].value, 1000, accuracy: 0.01)
        XCTAssertEqual(parsed[0].cash, 4000)
        XCTAssertEqual(parsed[0].action, .BUY)
        XCTAssertEqual(parsed[0].amount, 500)
        XCTAssertEqual(parsed[0].shares, 10)
        XCTAssertEqual(parsed[0].price, 50)

        XCTAssertEqual(parsed[1].date, "2025-01-08")
        XCTAssertEqual(parsed[1].action, .HOLD)
        XCTAssertNil(parsed[1].amount)

        XCTAssertEqual(parsed[2].dividend, 5.25)
    }

    func testParseEntryAllFields() {
        let headers = ["date", "value", "cash", "action", "amount", "shares", "price",
                        "dividend", "expense", "cash_interest", "fund_size",
                        "margin_available", "margin_borrowed", "margin_expense",
                        "notes", "contracts", "entry_price", "liquidation_price",
                        "unrealized_pnl", "margin_locked", "fee", "margin"]
        let line = "2025-03-15\t1500.5\t3000\tBUY\t500\t10\t150.05\t\t2.5\t1.25\t5000\t1000\t200\t3.5\tsome note\t\t\t\t\t\t1.5\t"

        let entry = parseEntry(line, headers: headers)
        XCTAssertEqual(entry.date, "2025-03-15")
        XCTAssertEqual(entry.value, 1500.5, accuracy: 0.01)
        XCTAssertEqual(entry.cash, 3000)
        XCTAssertEqual(entry.action, .BUY)
        XCTAssertEqual(entry.amount, 500)
        XCTAssertEqual(entry.shares, 10)
        XCTAssertEqual(entry.price!, 150.05, accuracy: 0.01)
        XCTAssertNil(entry.dividend)
        XCTAssertEqual(entry.expense, 2.5)
        XCTAssertEqual(entry.cash_interest, 1.25)
        XCTAssertEqual(entry.fund_size, 5000)
        XCTAssertEqual(entry.margin_available, 1000)
        XCTAssertEqual(entry.margin_borrowed, 200)
        XCTAssertEqual(entry.margin_expense, 3.5)
        XCTAssertEqual(entry.notes, "some note")
        XCTAssertEqual(entry.fee, 1.5)
    }

    func testParseEntryNotesEscaping() {
        let headers = ["date", "value", "cash", "action", "amount", "shares", "price",
                        "dividend", "expense", "cash_interest", "fund_size",
                        "margin_available", "margin_borrowed", "margin_expense", "notes"]
        let line = "2025-03-15\t1000\t\t\t\t\t\t\t\t\t\t\t\t\thas\\ttab\\nnewline"

        let entry = parseEntry(line, headers: headers)
        XCTAssertEqual(entry.notes, "has\ttab\nnewline")
    }

    func testSerializeEntry() {
        let entry = FundEntry(date: "2025-01-01", value: 1000, cash: 4000, action: .BUY,
                              amount: 500, shares: 10, price: 100)
        let serialized = serializeEntry(entry)
        let parts = serialized.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(parts[0], "2025-01-01")
        XCTAssertEqual(parts[1], "1000")
        XCTAssertEqual(parts[2], "4000")
        XCTAssertEqual(parts[3], "BUY")
        XCTAssertEqual(parts[4], "500")
        XCTAssertEqual(parts[5], "10")
        XCTAssertEqual(parts[6], "100")
        // Dividend should be empty
        XCTAssertEqual(parts[7], "")
    }

    func testSerializeEntryOptionalFields() {
        let entry = FundEntry(date: "2025-01-01", value: 500)
        let serialized = serializeEntry(entry)
        let parts = serialized.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(parts[0], "2025-01-01")
        XCTAssertEqual(parts[1], "500")
        // All optional fields should be empty
        XCTAssertEqual(parts[2], "")  // cash
        XCTAssertEqual(parts[3], "")  // action
        XCTAssertEqual(parts[4], "")  // amount
    }

    func testBuildTSV() {
        let entries = [
            FundEntry(date: "2025-01-01", value: 1000, action: .BUY, amount: 500),
        ]
        let tsv = buildTSV(entries)
        let lines = tsv.split(separator: "\n")
        XCTAssertEqual(lines.count, 2) // header + 1 entry
        XCTAssertTrue(lines[0].hasPrefix("date\tvalue\t"))
        XCTAssertTrue(lines[1].hasPrefix("2025-01-01\t"))
    }

    func testParseTSVEmpty() {
        XCTAssertNil(readableTSV(""))
    }

    func testParseTSVHeaderOnly() throws {
        let result = try XCTUnwrap(readableTSV("date\tvalue\tcash\n"))
        XCTAssertEqual(result.count, 0)
    }

    // MARK: - FundConfig Codable

    func testFundConfigCodableRoundTrip() {
        let config = FundConfig(
            platform: "coinbase", ticker: "BTC",
            fund_type: .crypto, status: .active, category: .sov,
            target_apy: 0.15, interval_days: 7,
            input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
            max_at_pct: -0.30, min_profit_usd: 100,
            cash_apy: 0.05, manage_cash: true,
            accumulate: true
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try! encoder.encode(config)
        let decoded = try! JSONDecoder().decode(FundConfig.self, from: data)

        XCTAssertEqual(decoded.platform, "coinbase")
        XCTAssertEqual(decoded.ticker, "BTC")
        XCTAssertEqual(decoded.fund_type, .crypto)
        XCTAssertEqual(decoded.status, .active)
        XCTAssertEqual(decoded.category, .sov)
        XCTAssertEqual(decoded.target_apy, 0.15)
        XCTAssertEqual(decoded.interval_days, 7)
        XCTAssertEqual(decoded.input_min_usd, 100)
        XCTAssertEqual(decoded.accumulate, true)
    }

    func testFundConfigCodingKeysMapping() {
        // Verify __platform and __ticker keys in JSON
        let config = FundConfig(platform: "robinhood", ticker: "AAPL")
        let data = try! JSONEncoder().encode(config)
        let json = String(data: data, encoding: .utf8)!
        XCTAssertTrue(json.contains("\"__platform\""))
        XCTAssertTrue(json.contains("\"__ticker\""))
        XCTAssertFalse(json.contains("\"platform\""))
    }

    func testFundConfigDecodesNilFields() {
        let json = "{}"
        let data = json.data(using: .utf8)!
        let config = try! JSONDecoder().decode(FundConfig.self, from: data)
        XCTAssertNil(config.platform)
        XCTAssertNil(config.ticker)
        XCTAssertNil(config.fund_type)
    }

    // MARK: - isTestPlatform

    func testIsTestPlatformSuffix() {
        XCTAssertTrue(isTestPlatform("coinbasetest"))
        XCTAssertTrue(isTestPlatform("robinhoodtest"))
    }

    func testIsTestPlatformPrefix() {
        XCTAssertTrue(isTestPlatform("testcoinbase"))
        XCTAssertTrue(isTestPlatform("testAccount"))
    }

    func testIsTestPlatformDemo() {
        XCTAssertTrue(isTestPlatform("demoAccount"))
        XCTAssertTrue(isTestPlatform("demo"))
    }

    func testIsTestPlatformCaseInsensitive() {
        XCTAssertTrue(isTestPlatform("CoinbaseTest"))
        XCTAssertTrue(isTestPlatform("TESTACCOUNT"))
        XCTAssertTrue(isTestPlatform("DemoAccount"))
    }

    func testIsNotTestPlatform() {
        XCTAssertFalse(isTestPlatform("coinbase"))
        XCTAssertFalse(isTestPlatform("robinhood"))
        XCTAssertFalse(isTestPlatform("vanguard"))
        XCTAssertFalse(isTestPlatform("attestation"))
    }

    // MARK: - FundTypeConfig helpers

    func testIsCashFund() {
        XCTAssertTrue(isCashFund(.cash))
        XCTAssertFalse(isCashFund(.stock))
        XCTAssertFalse(isCashFund(.crypto))
        XCTAssertFalse(isCashFund(.derivatives))
        XCTAssertFalse(isCashFund(nil))
    }

    func testGetFeatures() {
        let stockFeatures = getFeatures(.stock)
        XCTAssertTrue(stockFeatures.allowsRecommendations)
        XCTAssertTrue(stockFeatures.supportsDividends)
        XCTAssertTrue(stockFeatures.supportsShares)

        let cashFeatures = getFeatures(.cash)
        XCTAssertFalse(cashFeatures.allowsRecommendations)

        let cryptoFeatures = getFeatures(.crypto)
        XCTAssertFalse(cryptoFeatures.supportsDividends)
        XCTAssertFalse(cryptoFeatures.supportsMargin)
    }

    func testFundTypeDefaultsExistForAllTypes() {
        for fundType in FundType.allCases {
            XCTAssertNotNil(fundTypeDefaults[fundType], "Missing defaults for \(fundType)")
        }
    }

    // MARK: - Backtest Presets

    func testBacktestPresetsAllocationsValid() {
        for preset in BacktestPreset.allCases {
            let config = preset.config(accumulate: true)
            let total = config.allocations.reduce(0) { $0 + $1.pct }
            XCTAssertEqual(total, 1.0, accuracy: 0.001,
                           "Preset \(preset.rawValue) accumulate allocations should sum to 1.0, got \(total)")
        }
    }

    func testBacktestPresetsHarvestAllocationsValid() {
        for preset in BacktestPreset.allCases {
            let config = preset.config(accumulate: false)
            let total = config.allocations.reduce(0) { $0 + $1.pct }
            XCTAssertEqual(total, 1.0, accuracy: 0.001,
                           "Preset \(preset.rawValue) harvest allocations should sum to 1.0, got \(total)")
        }
    }

    func testBacktestConfigAllocations() {
        var config = BacktestConfig()
        config.spxlPct = 0
        config.vtiPct = 0
        config.brgnxPct = 0
        config.tqqqPct = 0.5
        config.btcPct = 0.5
        config.gldPct = 0
        config.slvPct = 0

        let allocations = config.allocations
        XCTAssertEqual(allocations.count, 2)
        XCTAssertEqual(allocations[0].ticker, "TQQQ")
        XCTAssertEqual(allocations[0].pct, 0.5)
        XCTAssertEqual(allocations[1].ticker, "BTC")
        XCTAssertEqual(allocations[1].pct, 0.5)
    }

    func testBacktestConfigFilterZeroAllocations() {
        var config = BacktestConfig()
        config.spxlPct = 0
        config.vtiPct = 0
        config.brgnxPct = 0
        config.tqqqPct = 0
        config.btcPct = 1.0
        config.gldPct = 0
        config.slvPct = 0

        let allocations = config.allocations
        XCTAssertEqual(allocations.count, 1)
        XCTAssertEqual(allocations[0].ticker, "BTC")
    }

    func testBacktestDateRange() {
        let range = BacktestDateRange(start: "2020-01-01", end: "2025-01-01")
        XCTAssertEqual(range.daysElapsed, 1827)
        XCTAssertEqual(range.yearsElapsed, Double(1827) / 365.0, accuracy: 0.01)
    }

    // MARK: - Backtest Engine (with synthetic data)

    func testRunBacktestWithSyntheticData() {
        // Create minimal synthetic historical data for a single asset
        let prices = (0..<52).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 0.5  // Steady uptrend
            )
        }

        let hist = HistoricalData(
            ticker: "TEST", name: "Test Asset", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        // Use a custom allocation by manipulating the struct
        // Since BacktestConfig uses fixed ticker names, we need to use one of the existing ones
        // and map our test data to that ticker
        let historicalData: [String: HistoricalData] = ["BTC": hist]
        config.btcPct = 1.0
        config.initialCash = 10000
        config.targetAPY = 0.25
        config.accumulate = true

        let result = runBacktest(config: config, historicalData: historicalData)
        XCTAssertNotNil(result)

        if let result {
            XCTAssertEqual(result.entries.count, 52)
            XCTAssertGreaterThan(result.totalBuys, 0)
            // Initial cash 10000 + 52 weekly DCA of 100 = at most 15200 invested
            XCTAssertGreaterThan(result.totalInvested, 0)
            XCTAssertLessThanOrEqual(result.totalInvested, 15200)
            XCTAssertGreaterThanOrEqual(result.finalValue, 0)
            XCTAssertGreaterThan(result.daysElapsed, 350)
            // Monotonically increasing prices → no sell signals should fire
            XCTAssertEqual(result.totalSells, 0)
            // Drawdown is always non-negative
            XCTAssertGreaterThanOrEqual(result.maxDrawdown, 0)
        }
    }

    func testRunBacktestEmptyAllocations() {
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        let result = runBacktest(config: config, historicalData: [:])
        XCTAssertNil(result)
    }

    func testRunBacktestMissingHistoricalData() {
        var config = BacktestConfig()
        config.btcPct = 1.0
        // No BTC data provided
        let result = runBacktest(config: config, historicalData: [:])
        XCTAssertNil(result)
    }

    func testRunBacktestNormalizesOver100AndUnder100WeightsIdentically() {
        let spxlPrices = (0..<52).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 1.2
            )
        }
        let btcPrices = (0..<52).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 50000.0 + Double(i) * 800.0
            )
        }
        let spxlDividends = [
            HistoricalData.DividendPoint(exDate: dateByAddingWeeks(12, from: "2024-01-01"), amount: 0.75),
            HistoricalData.DividendPoint(exDate: dateByAddingWeeks(26, from: "2024-01-01"), amount: 0.80),
            HistoricalData.DividendPoint(exDate: dateByAddingWeeks(40, from: "2024-01-01"), amount: 0.85),
        ]

        let spxl = HistoricalData(
            ticker: "SPXL", name: "SPXL", type: "stock",
            startDate: spxlPrices.first!.date, endDate: spxlPrices.last!.date,
            dataPoints: spxlPrices.count, prices: spxlPrices, dividends: spxlDividends
        )
        let btc = HistoricalData(
            ticker: "BTC", name: "Bitcoin", type: "crypto",
            startDate: btcPrices.first!.date, endDate: btcPrices.last!.date,
            dataPoints: btcPrices.count, prices: btcPrices, dividends: nil
        )
        let historicalData = ["SPXL": spxl, "BTC": btc]

        func makeConfig(spxlPct: Double, btcPct: Double) -> BacktestConfig {
            var config = BacktestConfig()
            config.spxlPct = spxlPct
            config.vtiPct = 0
            config.brgnxPct = 0
            config.tqqqPct = 0
            config.btcPct = btcPct
            config.gldPct = 0
            config.slvPct = 0
            config.qqqPct = 0
            config.soxxPct = 0
            config.soxlPct = 0
            config.initialCash = 10000
            config.targetAPY = 0.20
            return config
        }

        let baseline = runBacktest(config: makeConfig(spxlPct: 0.50, btcPct: 0.50), historicalData: historicalData)
        let over100 = runBacktest(config: makeConfig(spxlPct: 0.80, btcPct: 0.80), historicalData: historicalData)
        let under100 = runBacktest(config: makeConfig(spxlPct: 0.25, btcPct: 0.25), historicalData: historicalData)

        XCTAssertNotNil(baseline)
        XCTAssertNotNil(over100)
        XCTAssertNotNil(under100)

        guard let baseline, let over100, let under100 else { return }
        XCTAssertGreaterThan(baseline.sumDividends, 0)

        for variant in [over100, under100] {
            XCTAssertEqual(variant.entries.count, baseline.entries.count)
            XCTAssertEqual(variant.finalValue, baseline.finalValue, accuracy: 1e-6)
            XCTAssertEqual(variant.liquidAPY, baseline.liquidAPY, accuracy: 1e-9)
            XCTAssertEqual(variant.realizedAPY, baseline.realizedAPY, accuracy: 1e-9)
            XCTAssertEqual(variant.totalInvested, baseline.totalInvested, accuracy: 1e-6)
            XCTAssertEqual(variant.totalExtracted, baseline.totalExtracted, accuracy: 1e-6)
            XCTAssertEqual(variant.sumDividends, baseline.sumDividends, accuracy: 1e-6)
            XCTAssertEqual(variant.sumCashInterest, baseline.sumCashInterest, accuracy: 1e-6)
            XCTAssertEqual(variant.entries.last?.equity ?? -1, baseline.entries.last?.equity ?? -2, accuracy: 1e-6)
        }
    }

    func testBacktestConfigNormalizeAllocations() {
        // 80% SPXL + 80% BTC -> 50% SPXL + 50% BTC
        var equalOver = BacktestConfig()
        equalOver.spxlPct = 0.80
        equalOver.vtiPct = 0; equalOver.brgnxPct = 0; equalOver.tqqqPct = 0
        equalOver.btcPct = 0.80
        equalOver.gldPct = 0; equalOver.slvPct = 0
        equalOver.qqqPct = 0; equalOver.soxxPct = 0; equalOver.soxlPct = 0

        equalOver.normalizeAllocations()
        XCTAssertEqual(equalOver.spxlPct, 0.50, accuracy: 1e-9)
        XCTAssertEqual(equalOver.btcPct, 0.50, accuracy: 1e-9)
        XCTAssertEqual(equalOver.totalAllocation, 1.0, accuracy: 1e-9)

        // Rounding remainder assigned to largest active asset (60/20/5/5 = 90% -> 70/20/5/5)
        var remainderCase = BacktestConfig()
        remainderCase.spxlPct = 0; remainderCase.brgnxPct = 0; remainderCase.slvPct = 0
        remainderCase.qqqPct = 0; remainderCase.soxxPct = 0; remainderCase.soxlPct = 0
        remainderCase.btcPct = 0.60
        remainderCase.tqqqPct = 0.20
        remainderCase.vtiPct = 0.05
        remainderCase.gldPct = 0.05

        remainderCase.normalizeAllocations()
        XCTAssertEqual(remainderCase.btcPct, 0.70, accuracy: 1e-9)
        XCTAssertEqual(remainderCase.tqqqPct, 0.20, accuracy: 1e-9)
        XCTAssertEqual(remainderCase.vtiPct, 0.05, accuracy: 1e-9)
        XCTAssertEqual(remainderCase.gldPct, 0.05, accuracy: 1e-9)
        XCTAssertEqual(remainderCase.totalAllocation, 1.0, accuracy: 1e-9)

        // Three-way tie (40/40/40 = 120%) sums to 100% in 5% steps
        var tieCase = BacktestConfig()
        tieCase.spxlPct = 0.40; tieCase.tqqqPct = 0.40; tieCase.btcPct = 0.40
        tieCase.vtiPct = 0; tieCase.brgnxPct = 0; tieCase.gldPct = 0; tieCase.slvPct = 0
        tieCase.qqqPct = 0; tieCase.soxxPct = 0; tieCase.soxlPct = 0

        tieCase.normalizeAllocations()
        XCTAssertEqual(tieCase.totalAllocation, 1.0, accuracy: 1e-9)
        XCTAssertEqual(tieCase.spxlPct, 0.30, accuracy: 1e-9)
        XCTAssertEqual(tieCase.tqqqPct, 0.35, accuracy: 1e-9)
        XCTAssertEqual(tieCase.btcPct, 0.35, accuracy: 1e-9)

        // Zero allocation stays zero
        var zeroCase = BacktestConfig()
        zeroCase.spxlPct = 0; zeroCase.vtiPct = 0; zeroCase.brgnxPct = 0
        zeroCase.tqqqPct = 0; zeroCase.btcPct = 0; zeroCase.gldPct = 0; zeroCase.slvPct = 0
        zeroCase.qqqPct = 0; zeroCase.soxxPct = 0; zeroCase.soxlPct = 0

        zeroCase.normalizeAllocations()
        XCTAssertEqual(zeroCase.totalAllocation, 0.0, accuracy: 1e-9)
    }

    func testRunBacktestResultTypedErrors() {
        let btcPrices = (0..<10).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 5.0
            )
        }
        let btcHist = HistoricalData(
            ticker: "BTC", name: "Bitcoin", type: "crypto",
            startDate: btcPrices.first!.date, endDate: btcPrices.last!.date,
            dataPoints: btcPrices.count, prices: btcPrices, dividends: nil
        )

        // 1. noAllocation
        var zeroConfig = BacktestConfig()
        zeroConfig.spxlPct = 0; zeroConfig.vtiPct = 0; zeroConfig.brgnxPct = 0
        zeroConfig.tqqqPct = 0; zeroConfig.btcPct = 0; zeroConfig.gldPct = 0; zeroConfig.slvPct = 0
        zeroConfig.qqqPct = 0; zeroConfig.soxxPct = 0; zeroConfig.soxlPct = 0
        if case .failure(let error) = runBacktestResult(config: zeroConfig, historicalData: ["BTC": btcHist]) {
            XCTAssertEqual(error, .noAllocation)
        } else {
            XCTFail("Expected .noAllocation failure")
        }

        // 2. invalidDateRange
        var btcConfig = zeroConfig
        btcConfig.btcPct = 1.0
        let invertedRange = BacktestDateRange(start: "2024-03-01", end: "2024-01-01")
        if case .failure(let error) = runBacktestResult(config: btcConfig, historicalData: ["BTC": btcHist], dateRange: invertedRange) {
            XCTAssertEqual(error, .invalidDateRange)
        } else {
            XCTFail("Expected .invalidDateRange failure")
        }

        // 3. missingHistoricalData
        if case .failure(let error) = runBacktestResult(config: btcConfig, historicalData: [:]) {
            XCTAssertEqual(error, .missingHistoricalData)
        } else {
            XCTFail("Expected .missingHistoricalData failure")
        }

        // 4. insufficientDateOverlap (narrow date window with < 2 points)
        let narrowRange = BacktestDateRange(start: "2024-01-01", end: "2024-01-03")
        if case .failure(let error) = runBacktestResult(config: btcConfig, historicalData: ["BTC": btcHist], dateRange: narrowRange) {
            XCTAssertEqual(error, .insufficientDateOverlap)
        } else {
            XCTFail("Expected .insufficientDateOverlap failure")
        }

        // 5. valid input succeeds
        if case .success(let result) = runBacktestResult(config: btcConfig, historicalData: ["BTC": btcHist]) {
            XCTAssertEqual(result.entries.count, 10)
        } else {
            XCTFail("Expected .success for valid backtest input")
        }
    }

    // MARK: - computeAvailableDateRange

    func testComputeAvailableDateRange() {
        let hist1 = HistoricalData(
            ticker: "A", name: "A", type: "stock",
            startDate: "2020-01-01", endDate: "2025-01-01",
            dataPoints: 100, prices: [], dividends: nil
        )
        let hist2 = HistoricalData(
            ticker: "B", name: "B", type: "stock",
            startDate: "2021-01-01", endDate: "2024-06-01",
            dataPoints: 100, prices: [], dividends: nil
        )

        let range = computeAvailableDateRange(
            historicalData: ["A": hist1, "B": hist2],
            allocations: [("A", 0.5), ("B", 0.5)]
        )

        XCTAssertNotNil(range)
        XCTAssertEqual(range?.start, "2021-01-01")
        XCTAssertEqual(range?.end, "2024-06-01")
    }

    // MARK: - Full Fund Metrics Integration

    func testComputeFundMetricsForFund() {
        let config = makeStockConfig()
        let entries = [
            FundEntry(date: "2024-06-01", value: 1000, action: .BUY, amount: 1000, shares: 20, price: 50),
            FundEntry(date: "2024-09-01", value: 1100, action: .HOLD),
            FundEntry(date: "2024-12-01", value: 1200, action: .HOLD),
        ]

        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2025-01-01")

        XCTAssertEqual(result.metrics.platform, "test")
        XCTAssertEqual(result.metrics.ticker, "AAPL")
        XCTAssertEqual(result.metrics.currentValue, 1200, accuracy: 0.01)
        XCTAssertEqual(result.metrics.startInput, 1000, accuracy: 0.01)
        // Cycle-based: BUY 2024-06-01 to last entry 2024-12-01 = 183 days
        XCTAssertGreaterThan(result.metrics.daysActive, 180)
        XCTAssertEqual(result.state.gainUsd, 200, accuracy: 0.01)
        XCTAssertEqual(result.state.gainPct, 0.20, accuracy: 0.01)
    }

    func testComputeFundMetricsStateUsesOpenCostBasisAfterHarvest() {
        let config = makeStockConfig(targetApy: 0.20, accumulate: false)
        let entries = [
            FundEntry(date: "2024-01-01", value: 0, action: .BUY, amount: 1000, shares: 10),
            FundEntry(date: "2024-06-01", value: 2000, action: .SELL, amount: 600, shares: 3),
            FundEntry(date: "2024-07-01", value: 700, action: .BUY, amount: 500, shares: 5),
            FundEntry(date: "2025-01-01", value: 1000, action: .HOLD),
        ]

        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)
        let result = computeFundMetricsForFund(fund, asOfDate: "2025-01-01")

        XCTAssertEqual(result.metrics.realizedGains, 300, accuracy: 0.01)
        XCTAssertEqual(result.metrics.unrealizedGains, -200, accuracy: 0.01)
        XCTAssertEqual(result.metrics.startInput, 1200, accuracy: 0.01)
        XCTAssertEqual(result.state.startInputUsd, 1200, accuracy: 0.01)
        XCTAssertEqual(result.state.gainUsd, -200, accuracy: 0.01)
        XCTAssertEqual(result.state.gainPct, -1.0 / 6.0, accuracy: 0.001)
    }

    // MARK: - Actionable Funds

    func testComputeActionableFunds() {
        let config = makeStockConfig()
        let entries = [
            FundEntry(date: "2025-02-01", value: 1000, action: .BUY, amount: 500),
        ]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        // 41 days since last entry, interval is 7 days -> 34 days overdue (2025-03-14 is a Friday)
        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-14")
        XCTAssertEqual(actionable.count, 1)
        XCTAssertEqual(actionable[0].daysOverdue, 34)
    }

    func testComputeActionableFundsSkipsClosed() {
        let config = makeStockConfig(status: .closed)
        let entries = [FundEntry(date: "2025-01-01", value: 1000)]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-15")
        XCTAssertEqual(actionable.count, 0)
    }

    func testComputeActionableFundsSkipsCash() {
        var config = makeStockConfig()
        config.fund_type = .cash
        let entries = [FundEntry(date: "2025-01-01", value: 5000)]
        let fund = FundData(platform: "test", ticker: "USD", config: config, entries: entries)

        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-15")
        XCTAssertEqual(actionable.count, 0)
    }

    func testComputeActionableFundsStockSkipsWeekend() {
        let config = makeStockConfig()
        let entries = [FundEntry(date: "2025-02-01", value: 1000, action: .BUY, amount: 500)]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        // 2025-03-15 is a Saturday — stock funds should not be actionable
        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-15")
        XCTAssertEqual(actionable.count, 0)
    }

    func testComputeActionableFundsCryptoNotSkippedOnWeekend() {
        var config = makeStockConfig()
        config.fund_type = .crypto
        let entries = [FundEntry(date: "2025-02-01", value: 1000, action: .BUY, amount: 500)]
        let fund = FundData(platform: "test", ticker: "BTC", config: config, entries: entries)

        // 2025-03-15 is a Saturday — crypto should still be actionable
        let actionable = computeActionableFunds([fund], asOfDate: "2025-03-15")
        XCTAssertEqual(actionable.count, 1)
    }

    func testComputeActionableFundsStockSkipsHoliday() {
        let config = makeStockConfig()
        let entries = [FundEntry(date: "2025-12-18", value: 1000, action: .BUY, amount: 500)]
        let fund = FundData(platform: "test", ticker: "AAPL", config: config, entries: entries)

        // 2025-12-25 is Christmas (Thursday) — stock market closed
        let actionable = computeActionableFunds([fund], asOfDate: "2025-12-25")
        XCTAssertEqual(actionable.count, 0)
    }

    // MARK: - Trading Day Detection

    func testIsStockTradingDayWeekday() {
        XCTAssertTrue(isStockTradingDay("2025-03-14"))  // Friday
        XCTAssertTrue(isStockTradingDay("2025-03-10"))  // Monday
        XCTAssertTrue(isStockTradingDay("2025-03-12"))  // Wednesday
    }

    func testIsStockTradingDayWeekend() {
        XCTAssertFalse(isStockTradingDay("2025-03-15")) // Saturday
        XCTAssertFalse(isStockTradingDay("2025-03-16")) // Sunday
    }

    func testIsStockTradingDayHolidays() {
        // New Year's Day 2025 (Wed Jan 1)
        XCTAssertFalse(isStockTradingDay("2025-01-01"))
        // MLK Day 2025 (Mon Jan 20)
        XCTAssertFalse(isStockTradingDay("2025-01-20"))
        // Good Friday 2025 (April 18)
        XCTAssertFalse(isStockTradingDay("2025-04-18"))
        // Christmas 2025 (Thu Dec 25)
        XCTAssertFalse(isStockTradingDay("2025-12-25"))
        // Day after Christmas is a trading day
        XCTAssertTrue(isStockTradingDay("2025-12-26"))
    }

    func testNextTradingDaySkipsWeekend() {
        // Saturday 2025-03-15 → Monday 2025-03-17
        let sat = isoDateFormatter.date(from: "2025-03-15")!
        let result = nextTradingDay(from: sat, fundType: .stock)
        XCTAssertEqual(isoDateFormatter.string(from: result), "2025-03-17")
    }

    func testNextTradingDayCryptoDoesNotSkip() {
        // Saturday — crypto doesn't skip
        let sat = isoDateFormatter.date(from: "2025-03-15")!
        let result = nextTradingDay(from: sat, fundType: .crypto)
        XCTAssertEqual(isoDateFormatter.string(from: result), "2025-03-15")
    }

    // MARK: - Holiday Cache Concurrency

    /// Stress-test the `OSAllocatedUnfairLock`-backed holiday cache under heavy
    /// concurrent access. `usMarketHolidays(year:)` is called from the main thread
    /// (DCANotificationManager) and from detached background tasks (BacktestEngine,
    /// chart computation), so many simultaneous lookups/populations for the same and
    /// different years must not race or return a wrong/partial result.
    ///
    /// Designed to surface data races when run under Thread Sanitizer, and to validate
    /// correctness: every concurrent caller must observe the fully-computed set.
    func testHolidayCacheConcurrentAccess() {
        // Years spanning the cache's special-case logic (Juneteenth from 2022, etc.).
        let years = Array(2018...2035)

        // Capture the single-threaded ground truth for each year. This also pre-warms
        // the cache for some years, so later concurrent callers exercise a mix of
        // cache-hit and cache-miss paths depending on scheduling.
        let expected: [Int: Set<String>] = Dictionary(
            uniqueKeysWithValues: years.map { ($0, usMarketHolidays(year: $0)) }
        )

        let iterations = 2_000
        let mismatches = OSAllocatedUnfairLock(initialState: 0)

        // Fan out across all available cores. Each worker hammers every year so the
        // same cache entries are read (and on a cold cache, populated) simultaneously.
        DispatchQueue.concurrentPerform(iterations: iterations) { i in
            // Vary iteration order per worker so populations and lookups interleave.
            let ordered = (i % 2 == 0) ? years : years.reversed()
            for year in ordered {
                let result = usMarketHolidays(year: year)
                if result != expected[year] {
                    mismatches.withLock { $0 += 1 }
                }
            }
        }

        XCTAssertEqual(mismatches.withLock { $0 }, 0,
                       "Concurrent holiday-cache lookups returned wrong/partial results")

        // Cache must still serve correct values after the storm.
        for year in years {
            XCTAssertEqual(usMarketHolidays(year: year), expected[year])
        }
    }

    /// Cold-start race: spawn many concurrent first-use lookups for the *same* year so
    /// multiple workers can reach the compute-then-store path before any value is
    /// cached. All must agree on the same fully-populated set.
    func testHolidayCacheConcurrentColdStartSameYear() {
        // A far-future year that no other test in this run will have cached.
        let year = 2099

        let results = OSAllocatedUnfairLock(initialState: [Set<String>]())
        DispatchQueue.concurrentPerform(iterations: 512) { _ in
            let r = usMarketHolidays(year: year)
            results.withLock { $0.append(r) }
        }

        let collected = results.withLock { $0 }
        XCTAssertEqual(collected.count, 512)

        // The cache is now warm; this is the authoritative value for the year.
        let expected = usMarketHolidays(year: year)
        XCTAssertFalse(expected.isEmpty)
        for r in collected {
            XCTAssertEqual(r, expected, "Cold-start concurrent lookup returned a divergent set")
        }
    }

    // MARK: - Entry Rows

    func testComputeEntryRows() {
        let config = makeStockConfig(accumulate: true)
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 20),
            FundEntry(date: "2024-07-01", value: 1200, action: .HOLD, dividend: 25),
            FundEntry(date: "2025-01-01", value: 1400, action: .HOLD),
        ]

        let rows = computeEntryRows(entries: entries, config: config)
        XCTAssertEqual(rows.count, 3)

        // First entry: just bought, no gains yet
        XCTAssertEqual(rows[0].extracted, 0, accuracy: 0.01)
        XCTAssertFalse(rows[0].isClosingEntry)

        // Second entry: dividend of 25
        XCTAssertEqual(rows[1].realized, 25, accuracy: 0.01)

        // Third entry: unrealized gains from 1000 to 1400 = 400, plus 25 dividend realized
        XCTAssertEqual(rows[2].liquidPnl, 425, accuracy: 0.01)
    }

    // MARK: - Chart Bounds Input

    private let boundsLocale = Locale(identifier: "en_US")

    private func parseBounds(_ min: String, _ max: String, isPercent: Bool = false, locale: Locale? = nil) -> Result<ChartBounds, ChartBoundsInputError> {
        parseChartBoundsInput(minText: min, maxText: max, isPercent: isPercent, locale: locale ?? boundsLocale)
    }

    func testChartBoundsInputParsesFormattedNumbers() {
        XCTAssertEqual(parseBounds(" 50 ", "1,000"), .success(ChartBounds(yMin: 50, yMax: 1000)))
        XCTAssertEqual(parseBounds("12,5", "1.000,5", locale: Locale(identifier: "de_DE")),
                       .success(ChartBounds(yMin: 12.5, yMax: 1000.5)))
        XCTAssertEqual(parseBounds("-50", "25", isPercent: true), .success(ChartBounds(yMin: -0.5, yMax: 0.25)))
    }

    func testChartBoundsInputTreatsBlankAsAutomatic() {
        XCTAssertEqual(parseBounds("", "  "), .success(ChartBounds()))
        XCTAssertEqual(parseBounds("", "10"), .success(ChartBounds(yMax: 10)))
        XCTAssertEqual(parseBounds("10", ""), .success(ChartBounds(yMin: 10)))
    }

    func testChartBoundsInputRejectsNonFiniteAndInvalidText() {
        for text in ["nan", "inf", "-infinity", "abc", "1,23"] {
            XCTAssertEqual(parseBounds(text, ""), .failure(.invalidMin), text)
            XCTAssertEqual(parseBounds("", text), .failure(.invalidMax), text)
        }
    }

    func testChartBoundsInputRejectsInvertedRange() {
        XCTAssertEqual(parseBounds("10", "5"), .failure(.invertedRange))
        XCTAssertEqual(parseBounds("5", "5"), .failure(.invertedRange))
    }

    func testChartBoundsInputTextRoundTripsStoredBounds() {
        for (value, isPercent) in [(12.5, false), (1_000_000.0, false), (0.125, true), (-0.1, true)] {
            let text = chartBoundsInputText(value, isPercent: isPercent)
            for locale in ["en_US", "de_DE"] {
                XCTAssertEqual(parseBounds(text, "", isPercent: isPercent, locale: Locale(identifier: locale)),
                               .success(ChartBounds(yMin: value)), "\(text) \(locale)")
            }
        }
        XCTAssertEqual(chartBoundsInputText(nil, isPercent: false), "")
    }

    func testChartYDomainFallsBackForUnusableBounds() {
        XCTAssertEqual(chartYDomain(ChartBounds(yMin: -.infinity, yMax: 10), points: [1, 2]), 0...1)
        XCTAssertEqual(chartYDomain(ChartBounds(yMin: 0, yMax: .infinity), points: [1, 2]), 0...1)
        XCTAssertEqual(chartYDomain(ChartBounds(yMin: .nan, yMax: 10), points: [1, 2]), 0...1)
        XCTAssertEqual(chartYDomain(ChartBounds(yMin: 10, yMax: 5), points: [1, 2]), 0...1)
        XCTAssertEqual(chartYDomain(ChartBounds(yMin: 0, yMax: 5), points: [1, 2]), 0...5)
    }

    func testChartYDomainKeepsSingleFixedBoundBeyondData() {
        XCTAssertEqual(chartYDomain(ChartBounds(yMin: 10), points: [1, 2]), 10...11)
        XCTAssertEqual(chartYDomain(ChartBounds(yMax: -10), points: [1, 2]), -11 ... -10)
        XCTAssertEqual(chartYDomain(ChartBounds(yMin: 1000), points: [1, 2]), 1000...1100)
        XCTAssertEqual(chartYDomain(ChartBounds(yMax: 0), points: []), -1...0)
    }

    // MARK: - ChartBounds

    func testChartBoundsIsEmpty() {
        XCTAssertTrue(ChartBounds().isEmpty)
        XCTAssertTrue(ChartBounds(yMin: nil, yMax: nil).isEmpty)
        XCTAssertFalse(ChartBounds(yMin: 0, yMax: nil).isEmpty)
        XCTAssertFalse(ChartBounds(yMin: nil, yMax: 100).isEmpty)
        XCTAssertFalse(ChartBounds(yMin: 0, yMax: 100).isEmpty)
    }

    // MARK: - Cash Interest

    func testComputeCashInterest() {
        let config = makeStockConfig(cashApy: 0.04)
        // No trades, no cashflows — full 10000 earning 4% for 365 days
        let interest = computeCashInterest(config: config, trades: [], cashflows: [], asOfDate: "2025-01-01")
        // With no events, lastDate = asOfDate, so finalDays = 0, interest = 0
        // Need at least one event or the function uses asOfDate as lastDate
        XCTAssertEqual(interest, 0, accuracy: 0.01)
    }

    func testComputeCashInterestWithTrade() {
        let config = makeStockConfig(cashApy: 0.04)
        let cashflows = [CashFlow(date: "2023-12-31", amountUsd: 10000, type: .deposit)]
        let trades = [Trade(date: "2024-01-01", amountUsd: 1000, type: .buy)]
        // Expected ≈ 10000 * (1.04^(1/365) - 1)  (1 day @ $10k)
        //         + 9000 * (1.04^(366/365) - 1)  (366 days @ $9k; 2024 is a leap year)
        // ≈ 1.07 + 361.01 ≈ 362.08
        let interest = computeCashInterest(config: config, trades: trades, cashflows: cashflows, asOfDate: "2025-01-01")
        // Previously accuracy: 5.0 (a ~1.4% slack with no floating-point justification).
        // Tightened to 0.50 (~0.14%) which catches any off-by-day regression.
        XCTAssertEqual(interest, 362.08, accuracy: 0.50)
    }

    func testComputeCashInterestExactRateAndPeriod() {
        // Precise, hand-computable interest. The engine compounds annually:
        //   interest = principal * ((1 + apy)^(days / 365) - 1)
        // Verifying the exact 5.0% APY result (rather than a loose threshold) pins down
        // both the rate and the day-count, so a wrong base, exponent, or day delta fails.
        let config = makeStockConfig(cashApy: 0.05)

        // Case 1: $10,000 at 5.0% APY held EXACTLY one year (365 days, non-leap window)
        // -> 10000 * ((1.05)^(365/365) - 1) = 10000 * 0.05 = $500.00 exactly.
        let depositedYear = [CashFlow(date: "2025-01-01", amountUsd: 10000, type: .deposit)]
        let yearInterest = computeCashInterest(
            config: config, trades: [], cashflows: depositedYear, asOfDate: "2026-01-01")
        XCTAssertEqual(yearInterest, 500.0, accuracy: 0.001)

        // Case 2: the issue's worked example — 5.0% APY producing ~$0.10 of interest.
        // $748.0516 held one day: 748.0516 * ((1.05)^(1/365) - 1) ≈ $0.10 exactly.
        // A short, small-figure case is the most sensitive to per-day compounding errors.
        let depositedDay = [CashFlow(date: "2025-01-01", amountUsd: 748.0516, type: .deposit)]
        let dayInterest = computeCashInterest(
            config: config, trades: [], cashflows: depositedDay, asOfDate: "2025-01-02")
        XCTAssertEqual(dayInterest, 0.10, accuracy: 0.0001)
    }

    // MARK: - Portfolio Metrics

    func testComputePortfolioMetrics() {
        let config1 = makeStockConfig()
        let entries1 = [
            FundEntry(date: "2024-06-01", value: 1000, action: .BUY, amount: 1000, shares: 20, fund_size: 5000),
            FundEntry(date: "2025-01-01", value: 1200, action: .HOLD, fund_size: 5000),
        ]
        let fund1 = FundData(platform: "test", ticker: "AAPL", config: config1, entries: entries1)

        let config2 = makeStockConfig()
        let entries2 = [
            FundEntry(date: "2024-06-01", value: 500, action: .BUY, amount: 500, shares: 5, fund_size: 3000),
            FundEntry(date: "2025-01-01", value: 600, action: .HOLD, fund_size: 3000),
        ]
        let fund2 = FundData(platform: "test", ticker: "GOOG", config: config2, entries: entries2)

        let portfolio = computePortfolioMetrics([fund1, fund2], asOfDate: "2025-01-01")

        XCTAssertEqual(portfolio.activeFunds, 2)
        XCTAssertEqual(portfolio.closedFunds, 0)
        XCTAssertEqual(portfolio.totalValue, 1800, accuracy: 0.01)
        XCTAssertEqual(portfolio.funds.count, 2)
        XCTAssertEqual(portfolio.states.count, 2)
        XCTAssertGreaterThan(portfolio.totalFundSize, 0)
    }

    // MARK: - TSV formatting helpers

    func testFmtCurrencyRoundTrip() {
        // Verify currency values survive parse → serialize without precision drift
        let line = "2025-01-01\t245.55\t\tHOLD\t100\t\t\t\t\t\t245.55\t\t\t\t\t\t\t\t\t\t\t"
        let headers = ["date","value","cash","action","amount","shares","price","dividend","expense","cash_interest","fund_size","margin_available","margin_borrowed","margin_expense","notes","contracts","entry_price","liquidation_price","unrealized_pnl","margin_locked","fee","margin"]
        let entry = parseEntry(line, headers: headers)
        XCTAssertEqual(entry.value, 245.55, accuracy: 0.001)
        XCTAssertEqual(entry.fund_size, 245.55)
        let serialized = serializeEntry(entry)
        XCTAssertTrue(serialized.contains("245.55"), "Serialized value should be clean: \(serialized)")
        XCTAssertFalse(serialized.contains("245.55000000000001"), "Should not contain precision artifacts")
    }

    // MARK: - BacktestEngine: Declining Market

    func testRunBacktestDecliningMarket() {
        // Price series monotonically declining → sell signals should fire
        let prices = (0..<52).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 200.0 - Double(i) * 2.0  // Steady downtrend: 200 → 98
            )
        }

        let hist = HistoricalData(
            ticker: "TEST", name: "Test Asset", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10000
        config.targetAPY = 0.10
        config.accumulate = true

        let result = runBacktest(config: config, historicalData: ["BTC": hist])
        XCTAssertNotNil(result)

        if let result {
            XCTAssertEqual(result.entries.count, 52)
            // DCA buys every week regardless of price direction
            XCTAssertGreaterThan(result.totalBuys, 0)
            XCTAssertGreaterThan(result.totalInvested, 0)
            // DCA in a declining market: final value reflects cost averaging effect
            XCTAssertGreaterThan(result.finalValue, 0)
            XCTAssertEqual(result.initialCash, config.initialCash)
            // Liquid drawdown tracks peak-to-trough drops in (cash + equity) even without sells
            XCTAssertGreaterThan(result.maxDrawdown, 0)
        }
    }

    // MARK: - BacktestEngine: Harvest Mode

    func testRunBacktestHarvestMode() {
        // Same price data as synthetic uptrend, but accumulate = false (harvest mode)
        let prices = (0..<52).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 2.0  // Uptrend
            )
        }

        let hist = HistoricalData(
            ticker: "TEST", name: "Test Asset", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var configAccumulate = BacktestConfig()
        configAccumulate.spxlPct = 0; configAccumulate.vtiPct = 0; configAccumulate.brgnxPct = 0
        configAccumulate.tqqqPct = 0; configAccumulate.btcPct = 1.0; configAccumulate.gldPct = 0; configAccumulate.slvPct = 0
        configAccumulate.initialCash = 10000
        configAccumulate.targetAPY = 0.25
        configAccumulate.accumulate = true

        var configHarvest = configAccumulate
        configHarvest.accumulate = false

        let accResult = runBacktest(config: configAccumulate, historicalData: ["BTC": hist])
        let harvestResult = runBacktest(config: configHarvest, historicalData: ["BTC": hist])

        XCTAssertNotNil(accResult)
        XCTAssertNotNil(harvestResult)

        if let acc = accResult, let harvest = harvestResult {
            // Harvest mode sells the entire position; accumulate only sells a portion.
            // Harvest should therefore extract more or equal than accumulate.
            XCTAssertGreaterThanOrEqual(harvest.totalExtracted, acc.totalExtracted)
            // Both modes should see at least one buy on an uptrend
            XCTAssertGreaterThan(harvest.totalBuys, 0)
        }
    }

    // MARK: - BacktestEngine: Entry & APY Parity with Summary Metrics

    private func assertBacktestEntryAndAPYParity(
        _ result: BacktestResult,
        initialCash: Double,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let lastEntry = try XCTUnwrap(result.entries.last, file: file, line: line)
        XCTAssertEqual(result.initialCash, initialCash, accuracy: 1e-12, "BacktestResult must snapshot initialCash", file: file, line: line)
        XCTAssertEqual(lastEntry.realized, result.realizedGain, accuracy: 1e-9, "Final entry realized must match summary realizedGain", file: file, line: line)
        XCTAssertEqual(lastEntry.unrealized, result.unrealizedGain, accuracy: 1e-9, "Final entry unrealized must match summary unrealizedGain", file: file, line: line)
        XCTAssertEqual(lastEntry.liquidPnL, result.liquidGain, accuracy: 1e-9, "Final entry liquidPnL must match summary liquidGain", file: file, line: line)

        for entry in result.entries {
            let expectedLiquid = (entry.equity + entry.cash) - initialCash
            XCTAssertEqual(entry.liquidPnL, expectedLiquid, accuracy: 1e-6, "Entry liquidPnL on \(entry.date) must equal (equity + cash) - initialCash", file: file, line: line)
        }

        let expectedRealizedAPY = initialCash > 0
            ? computeCompoundAPY(result.realizedGain / initialCash, result.daysElapsed)
            : 0
        let expectedLiquidAPY = initialCash > 0
            ? computeCompoundAPY(result.liquidGain / initialCash, result.daysElapsed)
            : 0
        XCTAssertEqual(result.realizedAPY, expectedRealizedAPY, accuracy: 1e-9, "Summary realizedAPY must match computeCompoundAPY", file: file, line: line)
        XCTAssertEqual(result.liquidAPY, expectedLiquidAPY, accuracy: 1e-9, "Summary liquidAPY must match computeCompoundAPY", file: file, line: line)

        let prepared = BacktestPreparedData(entries: result.entries, initialCash: initialCash)
        let firstAPY = try XCTUnwrap(prepared.apyEntries.first, file: file, line: line)
        XCTAssertEqual(firstAPY.realizedAPY, 0, accuracy: 1e-12, "Initial entry has daysElapsed == 0", file: file, line: line)
        XCTAssertEqual(firstAPY.liquidAPY, 0, accuracy: 1e-12, "Initial entry has daysElapsed == 0", file: file, line: line)
        XCTAssertEqual(firstAPY.unrealizedAPY, 0, accuracy: 1e-12, "Initial entry has daysElapsed == 0", file: file, line: line)

        let lastAPY = try XCTUnwrap(prepared.apyEntries.last, file: file, line: line)
        XCTAssertEqual(lastAPY.realizedAPY, result.realizedAPY, accuracy: 1e-9, "Final APY entry realizedAPY must match summary realizedAPY", file: file, line: line)
        XCTAssertEqual(lastAPY.liquidAPY, result.liquidAPY, accuracy: 1e-9, "Final APY entry liquidAPY must match summary liquidAPY", file: file, line: line)

        let expectedUnrealizedAPY = initialCash > 0
            ? computeCompoundAPY(result.unrealizedGain / initialCash, result.daysElapsed)
            : 0
        XCTAssertEqual(lastAPY.unrealizedAPY, expectedUnrealizedAPY, accuracy: 1e-9, "Final APY entry unrealizedAPY must match summary unrealizedGain compound APY", file: file, line: line)
    }

    func testBacktestParityAccumulatePartialSellsWithDividendsAndInterest() throws {
        // Strong uptrend triggers partial sells in accumulate mode while retaining invested position
        let prices = (0..<60).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 * pow(1.03, Double(i))
            )
        }
        let dividends = [12, 24, 36, 48].map { i in
            HistoricalData.DividendPoint(exDate: dateByAddingWeeks(i, from: "2024-01-01"), amount: 2.5)
        }
        let hist = HistoricalData(
            ticker: "VTI", name: "VTI Test", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: dividends
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 1.0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10_000
        config.targetAPY = 0.10
        config.minProfitUSD = 50
        config.cashAPY = 0.045
        config.accumulate = true

        let result = try XCTUnwrap(runBacktest(config: config, historicalData: ["VTI": hist]))
        XCTAssertGreaterThan(result.totalSells, 0, "Expected partial sells in accumulate mode")
        XCTAssertGreaterThan(result.sumDividends, 0, "Expected dividends to accrue")
        XCTAssertGreaterThan(result.sumCashInterest, 0, "Expected cash interest to accrue")
        XCTAssertGreaterThan(result.entries.last?.invested ?? 0, 0, "Accumulate mode should retain open position")

        try assertBacktestEntryAndAPYParity(result, initialCash: config.initialCash)
    }

    func testBacktestParityHarvestFullLiquidationWithDividendsAndInterest() throws {
        // Strong uptrend triggers full liquidations in harvest mode (accumulate == false)
        let prices = (0..<60).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 * pow(1.03, Double(i))
            )
        }
        let dividends = [10, 20, 30, 40, 50].map { i in
            HistoricalData.DividendPoint(exDate: dateByAddingWeeks(i, from: "2024-01-01"), amount: 2.0)
        }
        let hist = HistoricalData(
            ticker: "VTI", name: "VTI Test", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: dividends
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 1.0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10_000
        config.targetAPY = 0.10
        config.minProfitUSD = 50
        config.cashAPY = 0.045
        config.accumulate = false

        let result = try XCTUnwrap(runBacktest(config: config, historicalData: ["VTI": hist]))
        XCTAssertGreaterThan(result.totalSells, 0, "Expected full liquidation sells in harvest mode")
        XCTAssertGreaterThan(result.sumDividends, 0, "Expected dividends to accrue")
        XCTAssertGreaterThan(result.sumCashInterest, 0, "Expected cash interest to accrue")
        let hasFullLiquidation = result.entries.contains { entry in
            entry.action == .SELL && entry.invested == 0 && entry.totalInvested > 0
        }
        XCTAssertTrue(hasFullLiquidation, "Harvest mode should fully liquidate cost basis on sell")

        try assertBacktestEntryAndAPYParity(result, initialCash: config.initialCash)
    }

    func testBacktestParityZeroSellRun() throws {
        // Steadily declining market produces buys only and zero sells (totalInvested == invested)
        let prices = (0..<40).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 200.0 - Double(i) * 2.5
            )
        }
        let hist = HistoricalData(
            ticker: "BTC", name: "BTC Test", type: "crypto",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10_000
        config.targetAPY = 0.15
        config.cashAPY = 0.04
        config.accumulate = true

        let result = try XCTUnwrap(runBacktest(config: config, historicalData: ["BTC": hist]))
        XCTAssertEqual(result.totalSells, 0)
        let lastEntry = try XCTUnwrap(result.entries.last)
        XCTAssertEqual(lastEntry.totalInvested, lastEntry.invested, accuracy: 1e-9)
        XCTAssertEqual(lastEntry.totalExtracted, 0, accuracy: 1e-9)

        try assertBacktestEntryAndAPYParity(result, initialCash: config.initialCash)
    }

    func testBacktestCompoundAPYMatchesLiveFundHelperAcrossMultiYearRun() throws {
        // Multi-year uptrend (3 years) where linear annualization diverges significantly from compounding
        let prices = (0..<156).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2022-01-01"),
                value: 100.0 * pow(1.01, Double(i))
            )
        }
        let hist = HistoricalData(
            ticker: "VTI", name: "VTI Test", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 1.0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10_000
        config.targetAPY = 0.10
        config.cashAPY = 0.04
        config.accumulate = true

        let result = try runBacktestResult(config: config, historicalData: ["VTI": hist]).get()
        XCTAssertGreaterThan(result.daysElapsed, 1000)
        XCTAssertGreaterThan(result.liquidGain, 0)

        let expectedLiquidAPY = computeCompoundAPY(result.liquidGain / config.initialCash, result.daysElapsed)
        let expectedRealizedAPY = computeCompoundAPY(result.realizedGain / config.initialCash, result.daysElapsed)
        XCTAssertEqual(result.liquidAPY, expectedLiquidAPY, accuracy: 1e-12)
        XCTAssertEqual(result.realizedAPY, expectedRealizedAPY, accuracy: 1e-12)

        // Over >1 year with positive gain, compound APY is strictly lower than linear annualization
        let linearLiquidAPY = (result.liquidGain / config.initialCash) * (FundMath.daysPerYear / Double(result.daysElapsed))
        XCTAssertLessThan(result.liquidAPY, linearLiquidAPY)

        try assertBacktestEntryAndAPYParity(result, initialCash: config.initialCash)
    }

    func testBacktestMaxDrawdownTracksLiquidPortfolioValueWithoutSells() throws {
        // Declining market with no sells: cost-basis fundSize never drops, but liquid (cash + equity) does
        let prices = (0..<40).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 200.0 - Double(i) * 3.0
            )
        }
        let hist = HistoricalData(
            ticker: "BTC", name: "BTC Test", type: "crypto",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10_000
        config.targetAPY = 0.20
        config.cashAPY = 0.0
        config.accumulate = true

        let result = try runBacktestResult(config: config, historicalData: ["BTC": hist]).get()
        XCTAssertEqual(result.totalSells, 0, "Expected zero sells during steady decline")

        var peakLiquid = 0.0
        var expectedMaxDrawdown = 0.0
        for entry in result.entries {
            let liquid = entry.cash + entry.equity
            peakLiquid = max(peakLiquid, liquid)
            if peakLiquid > 0 {
                expectedMaxDrawdown = max(expectedMaxDrawdown, (peakLiquid - liquid) / peakLiquid)
            }
        }

        XCTAssertGreaterThan(expectedMaxDrawdown, 0)
        XCTAssertEqual(result.maxDrawdown, expectedMaxDrawdown, accuracy: 1e-12)
    }

    func testBacktestResultSnapshotsInitialCashIndependentlyOfConfigEdits() throws {
        let prices = (0..<20).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 2.0
            )
        }
        let hist = HistoricalData(
            ticker: "VTI", name: "VTI Test", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 1.0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10_000

        let result = try runBacktestResult(config: config, historicalData: ["VTI": hist]).get()
        config.initialCash = 50_000

        XCTAssertEqual(result.initialCash, 10_000, accuracy: 1e-12)
        XCTAssertEqual(result.liquidGain / max(1, result.initialCash), result.liquidGain / 10_000, accuracy: 1e-12)
    }

    // MARK: - computeAvailableDateRange: Edge Cases

    func testComputeAvailableDateRangeSingleAsset() {
        let hist = HistoricalData(
            ticker: "A", name: "A", type: "stock",
            startDate: "2020-01-01", endDate: "2025-01-01",
            dataPoints: 10, prices: [], dividends: nil
        )

        let range = computeAvailableDateRange(
            historicalData: ["A": hist],
            allocations: [("A", 1.0)]
        )

        XCTAssertNotNil(range)
        XCTAssertEqual(range?.start, "2020-01-01")
        XCTAssertEqual(range?.end, "2025-01-01")
    }

    func testComputeAvailableDateRangeEmpty() {
        let range = computeAvailableDateRange(
            historicalData: [:],
            allocations: []
        )
        XCTAssertNil(range)
    }

    func testComputeAvailableDateRangeAllZeroPct() {
        let hist = HistoricalData(
            ticker: "A", name: "A", type: "stock",
            startDate: "2020-01-01", endDate: "2025-01-01",
            dataPoints: 10, prices: [], dividends: nil
        )

        // All allocations are 0 pct — treated as no active allocations
        let range = computeAvailableDateRange(
            historicalData: ["A": hist],
            allocations: [("A", 0.0)]
        )
        XCTAssertNil(range)
    }

    // MARK: - BacktestEngine: Volatile Market (exercises SELL path)

    func testRunBacktestVolatileMarketTriggersSells() {
        // The earlier `testRunBacktestWithSyntheticData` deliberately uses a monotonic
        // uptrend, which never crosses the SELL threshold (gain vs expectedTarget).
        // This test covers the missing branch: a strong rally followed by a pullback,
        // with a *low* targetAPY so equity quickly exceeds the expected target by
        // more than min_profit_usd (the SELL trigger in computeRecommendation).
        // Without this, sell-side accounting (totalExtracted, harvest-mode cost-basis
        // reset, equivShares scaling, full-liquidation reset) was untested.
        var prices: [HistoricalData.PricePoint] = []
        for i in 0..<26 {
            // Steep ramp up: 100 → 350 over 26 weeks
            prices.append(HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 10.0
            ))
        }
        for i in 0..<26 {
            // Pullback then mild recovery
            prices.append(HistoricalData.PricePoint(
                date: dateByAddingWeeks(i + 26, from: "2024-01-01"),
                value: 350.0 - Double(i) * 4.0
            ))
        }

        let hist = HistoricalData(
            ticker: "TEST", name: "Test Asset", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 5000
        config.targetAPY = 0.05  // Low target — actual gains exceed it quickly
        config.accumulate = false

        let result = runBacktest(config: config, historicalData: ["BTC": hist])
        XCTAssertNotNil(result)

        guard let result else { return }
        // Both buys and sells must occur in this scenario
        XCTAssertGreaterThan(result.totalBuys, 0, "DCA should buy on dips")
        XCTAssertGreaterThan(result.totalSells, 0, "Rally should trigger sell signal")
        // totalExtracted reflects sell-side cash returned to the account
        XCTAssertGreaterThan(result.totalExtracted, 0)
        // Drawdown is non-negative
        XCTAssertGreaterThanOrEqual(result.maxDrawdown, 0)
    }

    // MARK: - BacktestEngine: Edge Cases (negative prices, zero dividends)

    func testRunBacktestNegativePricesProducesFiniteResult() {
        // Some data sources can emit malformed (negative) price points. The engine
        // normalizes each asset to 100 at the start date, so a negative price feeds a
        // negative blended price. This pins the behavior: the run must still complete
        // and produce finite, non-NaN aggregates rather than crashing or returning NaN.
        // Series starts positive (so basePrice > 0, normalization is well-defined),
        // then declines into negative territory.
        var prices: [HistoricalData.PricePoint] = []
        for i in 0..<52 {
            let value = 100.0 - Double(i) * 6.0  // 100 → -206 over 52 weeks
            prices.append(HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: value
            ))
        }

        let hist = HistoricalData(
            ticker: "TEST", name: "Test Asset", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: nil
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10000
        config.targetAPY = 0.10
        config.accumulate = true

        let result = runBacktest(config: config, historicalData: ["BTC": hist])
        XCTAssertNotNil(result)

        guard let result else { return }
        XCTAssertEqual(result.entries.count, 52)
        // All aggregate outputs must be finite (no NaN/Inf leaking from negative prices).
        XCTAssertTrue(result.finalValue.isFinite, "finalValue must be finite")
        XCTAssertTrue(result.liquidGain.isFinite, "liquidGain must be finite")
        XCTAssertTrue(result.liquidAPY.isFinite, "liquidAPY must be finite")
        XCTAssertTrue(result.realizedAPY.isFinite, "realizedAPY must be finite")
        XCTAssertTrue(result.unrealizedGain.isFinite, "unrealizedGain must be finite")
        XCTAssertTrue(result.maxDrawdown.isFinite, "maxDrawdown must be finite")
        // Per-entry values must also be finite.
        for entry in result.entries {
            XCTAssertTrue(entry.equity.isFinite, "entry equity must be finite")
            XCTAssertTrue(entry.cash.isFinite, "entry cash must be finite")
            XCTAssertTrue(entry.fundSize.isFinite, "entry fundSize must be finite")
        }
        // maxDrawdown is a ratio and is always reported as non-negative.
        XCTAssertGreaterThanOrEqual(result.maxDrawdown, 0)
    }

    func testRunBacktestZeroDividendsYieldsNoDividendIncome() {
        // A dividends array present but containing only zero-amount entries must
        // contribute exactly nothing to dividend income. This pins that zero-amount
        // dividend points are summed (eqShares * 0 == 0) and never alter cash.
        let prices = (0..<52).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 0.5  // gentle uptrend so buys occur
            )
        }
        let zeroDivs = (0..<52).map { i in
            HistoricalData.DividendPoint(
                exDate: dateByAddingWeeks(i, from: "2024-01-01"),
                amount: 0.0
            )
        }

        let hist = HistoricalData(
            ticker: "TEST", name: "Test Asset", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: zeroDivs
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10000
        config.targetAPY = 0.25
        config.accumulate = true

        let result = runBacktest(config: config, historicalData: ["BTC": hist])
        XCTAssertNotNil(result)

        guard let result else { return }
        XCTAssertEqual(result.entries.count, 52)
        // Zero-amount dividends contribute zero income.
        XCTAssertEqual(result.sumDividends, 0, accuracy: 1e-9)
        for entry in result.entries {
            XCTAssertEqual(entry.dividend, 0, accuracy: 1e-9)
            XCTAssertEqual(entry.sumDividends, 0, accuracy: 1e-9)
        }
    }

    func testRunBacktestNilDividendsMatchesEmptyDividendsBehavior() {
        // `dividends: nil` and `dividends: []` must behave identically — both mean
        // "no dividend income". This guards the `hist.dividends ?? []` fallback.
        let prices = (0..<52).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 0.5
            )
        }

        func makeHist(_ divs: [HistoricalData.DividendPoint]?) -> HistoricalData {
            HistoricalData(
                ticker: "TEST", name: "Test Asset", type: "stock",
                startDate: prices.first!.date, endDate: prices.last!.date,
                dataPoints: prices.count, prices: prices, dividends: divs
            )
        }

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10000
        config.targetAPY = 0.25
        config.accumulate = true

        let nilResult = runBacktest(config: config, historicalData: ["BTC": makeHist(nil)])
        let emptyResult = runBacktest(config: config, historicalData: ["BTC": makeHist([])])

        XCTAssertNotNil(nilResult)
        XCTAssertNotNil(emptyResult)
        guard let nilResult, let emptyResult else { return }

        XCTAssertEqual(nilResult.sumDividends, 0, accuracy: 1e-9)
        XCTAssertEqual(emptyResult.sumDividends, 0, accuracy: 1e-9)
        // Both runs should produce identical aggregates.
        XCTAssertEqual(nilResult.finalValue, emptyResult.finalValue, accuracy: 1e-6)
        XCTAssertEqual(nilResult.totalInvested, emptyResult.totalInvested, accuracy: 1e-6)
        XCTAssertEqual(nilResult.totalBuys, emptyResult.totalBuys)
    }

    func testRunBacktestPositiveDividendsAddIncome() {
        // Contrast case: with a real (positive) dividend the engine must accrue income,
        // confirming the zero/nil cases above are meaningfully distinct from the path
        // that actually pays dividends.
        let prices = (0..<52).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0 + Double(i) * 0.5
            )
        }
        // One mid-series dividend, after shares have been accumulated.
        let divs = [
            HistoricalData.DividendPoint(exDate: dateByAddingWeeks(30, from: "2024-01-01"), amount: 1.0)
        ]

        let hist = HistoricalData(
            ticker: "TEST", name: "Test Asset", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: divs
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10000
        config.targetAPY = 0.25
        config.accumulate = true

        let result = runBacktest(config: config, historicalData: ["BTC": hist])
        XCTAssertNotNil(result)

        guard let result else { return }
        // Positive dividend on accumulated shares produces positive dividend income.
        XCTAssertGreaterThan(result.sumDividends, 0, "positive dividend should accrue income")
    }

    // MARK: - Harvest-Mode Partial Sell Cost Basis

    func testComputeEntryRowsHarvestPartialSell() {
        // Harvest mode (accumulate: false): partial sell reduces cost basis proportionally.
        // Recorded equity is pre-sale, so selling 200 of 1000 returns 20% of the basis.
        let config = makeStockConfig(accumulate: false)
        let entries = [
            FundEntry(date: "2024-01-01", value: 1000, action: .BUY, amount: 1000, shares: 20),
            FundEntry(date: "2024-06-01", value: 1000, action: .SELL, amount: 200, shares: 4),
        ]

        let rows = computeEntryRows(entries: entries, config: config)
        XCTAssertEqual(rows.count, 2)

        let sellRow = rows[1]
        // Cost basis after proportional reduction: 1000 * (1 - 0.20) = 800
        XCTAssertEqual(sellRow.invested, 800, accuracy: 0.01)
        // No profit yet (sold at cost)
        XCTAssertEqual(sellRow.extracted, 0, accuracy: 0.01)
        // Remaining equity 1000 - 200 = 800 equals the remaining basis
        XCTAssertEqual(sellRow.unrealized, 0, accuracy: 0.01)
        // Not a closing entry (shares remain)
        XCTAssertFalse(sellRow.isClosingEntry)
    }

    // MARK: - ISO Date Arithmetic & Cached Chart Dates

    func testDaysBetweenParityWithICU() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let calendar = Calendar.current

        func icuDaysBetween(_ start: String, _ end: String) -> Int {
            guard let s = formatter.date(from: start), let e = formatter.date(from: end) else {
                return 0
            }
            return calendar.dateComponents([.day], from: s, to: e).day ?? 0
        }

        let pairs: [(String, String)] = [
            // Normal spans
            ("2025-01-01", "2025-01-31"),
            ("2025-01-01", "2025-01-01"),
            ("2024-01-01", "2025-01-01"),
            ("1999-12-31", "2000-01-01"),
            ("2000-01-01", "2026-12-25"),
            // Leap years (including 400-year and 100-year rules)
            ("2024-02-28", "2024-02-29"),
            ("2024-02-29", "2024-03-01"),
            ("2024-02-28", "2024-03-01"),
            ("2024-01-01", "2024-12-31"),
            ("2000-02-28", "2000-03-01"),
            ("1900-02-28", "1900-03-01"),
            // DST spring-forward and fall-back transitions (US & EU)
            ("2024-03-09", "2024-03-11"),
            ("2025-03-08", "2025-03-10"),
            ("2025-03-09", "2025-03-10"),
            ("2024-11-02", "2024-11-04"),
            ("2025-11-01", "2025-11-03"),
            ("2025-11-02", "2025-11-03"),
            ("2025-03-29", "2025-03-31"),
            ("2025-10-25", "2025-10-27"),
            // Negative spans
            ("2025-01-31", "2025-01-01"),
            ("2025-03-10", "2025-03-08"),
            ("2025-11-03", "2025-11-01"),
            ("2025-01-01", "2024-02-29"),
            // Non-leap Feb 29 and out-of-range / malformed strings
            ("2025-02-29", "2025-03-01"),
            ("2025-02-28", "2025-02-29"),
            ("1900-02-29", "1900-03-01"),
            ("2025-13-01", "2025-12-31"),
            ("2025-00-10", "2025-01-10"),
            ("2025-01-00", "2025-01-10"),
            ("2025-04-31", "2025-05-01"),
            ("", "2025-01-01"),
            ("2025-01-01", ""),
            ("not-a-date", "2025-01-01"),
        ]

        for (start, end) in pairs {
            XCTAssertEqual(
                daysBetween(start, end),
                icuDaysBetween(start, end),
                "daysBetween(\(start), \(end)) diverged from DateFormatter + Calendar.current"
            )
        }

        // Strict yyyy-MM-dd format validation (ICU DateFormatter can accept `/` separators)
        XCTAssertEqual(daysBetween("2025/01/01", "2025/01/02"), 0)
        XCTAssertEqual(daysBetween("0000-01-01", "0001-01-01"), 0)
        XCTAssertEqual(daysBetween("2025-2-9", "2025-02-10"), 0)
        XCTAssertEqual(daysBetween("25-01-01", "2025-01-02"), 0)
        XCTAssertEqual(daysBetween("2025-01-01T00:00:00Z", "2025-01-02"), 0)

        // Shared Gregorian ordinal helper used by pythonDateOrdinal
        XCTAssertEqual(gregorianDayOrdinal("1999-03-10"), 729823)
        XCTAssertEqual(gregorianDayOrdinal("2000-02-29"), 730179)
        XCTAssertNil(gregorianDayOrdinal("2025-02-29"))
        XCTAssertEqual(pythonDateOrdinal("2025-02-29"), 0)
    }

    func testISODateUtilitiesConcurrentAccess() async {
        let dates = [
            "2024-01-01", "2024-02-29", "2024-03-10",
            "2024-11-03", "2025-01-15", "2025-06-30", "2025-12-31"
        ]
        let expectedDates = dates.map { parseISODate($0, fallback: .distantPast) }

        await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    await Task.detached(priority: .userInitiated) {
                        var ok = true
                        for i in 0..<400 {
                            let idx = (worker + i) % dates.count
                            let nextIdx = (idx + 1) % dates.count
                            let dateStr = dates[idx]
                            if parseISODate(dateStr, fallback: .distantPast) != expectedDates[idx] {
                                ok = false
                            }
                            if todayString().count != 10 {
                                ok = false
                            }
                            _ = daysBetween(dateStr, dates[nextIdx])
                            if formatTooltipDate(dateStr).isEmpty {
                                ok = false
                            }
                            _ = isStockTradingDay(dateStr)
                        }
                        return ok
                    }.value
                }
            }

            let mainActorOk = await MainActor.run {
                let points = dates.map { PLPoint(id: $0, date: $0, realized: 10, liquid: 20) }
                var ok = true
                for _ in 0..<400 {
                    for (idx, point) in points.enumerated() where point.dateValue != expectedDates[idx] {
                        ok = false
                    }
                }
                return ok
            }
            XCTAssertTrue(mainActorOk, "MainActor dateValue reads returned unexpected dates")

            for await workerOk in group {
                XCTAssertTrue(workerOk, "Detached ISO date utility worker returned an unexpected result")
            }
        }
    }

    func testChartPointsCacheParsedDate() {
        func readViaProtocol<T: DateIdentifiable>(_ point: T) -> Date {
            point.dateValue
        }

        let sentinel = Date(timeIntervalSince1970: 1_700_000_000)
        let validDateStr = "2025-03-15"
        let expectedValidDate = parseISODate(validDateStr, fallback: .distantPast)

        // Default initialization parses once and caches; malformed dates fall back to .distantPast
        let defaultPL = PLPoint(id: validDateStr, date: validDateStr, realized: 1, liquid: 2)
        XCTAssertEqual(defaultPL.parsedDate, expectedValidDate)
        XCTAssertEqual(defaultPL.dateValue, expectedValidDate)
        XCTAssertEqual(readViaProtocol(defaultPL), expectedValidDate)
        let malformedPL = PLPoint(id: "bad", date: "2025-02-29", realized: 0, liquid: 0)
        XCTAssertEqual(malformedPL.parsedDate, .distantPast)
        XCTAssertEqual(malformedPL.dateValue, .distantPast)

        // Injecting a distinct sentinel parsedDate with an unparseable date string proves
        // repeated dateValue reads return the stored parsedDate rather than re-parsing `date`.
        let pl = PLPoint(id: "pl", date: "not-a-date", parsedDate: sentinel, realized: 10, liquid: 20)
        let apy = APYPoint(id: "apy", date: "not-a-date", parsedDate: sentinel, realizedAPY: 0.1, liquidAPY: 0.2)
        let profit = ProfitPoint(
            id: "profit", date: "not-a-date", parsedDate: sentinel,
            cumDividend: 1, cumInterest: 2, cumExtracted: 3
        )
        let value = ValuePoint(
            id: "value", date: "not-a-date", parsedDate: sentinel,
            value: 1000, invested: 800, target: 900
        )
        let deriv = DerivativesChartPoint(
            id: "deriv", date: "not-a-date", parsedDate: sentinel,
            costBasis: 100, positionValue: 110,
            avgEntry: 50, liqPrice: 20, position: 2,
            marginBalance: 200, marginLocked: 50, leverage: 2,
            capturedProfit: 10, liquidPL: 20,
            realizedAPY: 0.1, liquidAPY: 0.2,
            sumRealized: 5, sumFunding: 2, sumInterest: 1, sumRebates: 3, sumFees: 1
        )
        let backtestEntry = BacktestResult.BacktestEntry(
            date: "not-a-date", parsedDate: sentinel,
            equity: 1000, cash: 500, fundSize: 1500,
            invested: 900, totalInvested: 900, totalExtracted: 0,
            expectedTarget: 950, action: .BUY, amount: 100,
            cashInterest: 1, sumCashInterest: 10, dividend: 0, sumDividends: 0
        )
        let pathRisk = PathRiskPoint(id: 0, date: "not-a-date", parsedDate: sentinel, value: 1200)

        for _ in 0..<5 {
            XCTAssertEqual(pl.dateValue, sentinel)
            XCTAssertEqual(readViaProtocol(pl), sentinel)
            XCTAssertEqual(apy.dateValue, sentinel)
            XCTAssertEqual(readViaProtocol(apy), sentinel)
            XCTAssertEqual(profit.dateValue, sentinel)
            XCTAssertEqual(readViaProtocol(profit), sentinel)
            XCTAssertEqual(value.dateValue, sentinel)
            XCTAssertEqual(readViaProtocol(value), sentinel)
            XCTAssertEqual(deriv.dateValue, sentinel)
            XCTAssertEqual(readViaProtocol(deriv), sentinel)
            XCTAssertEqual(backtestEntry.dateValue, sentinel)
            XCTAssertEqual(readViaProtocol(backtestEntry), sentinel)
            XCTAssertEqual(pathRisk.dateValue, sentinel)
            XCTAssertEqual(readViaProtocol(pathRisk), sentinel)
        }
    }

    func testParseISODateMatchesIsoDateFormatterParity() {
        let sentinel = Date(timeIntervalSince1970: 123_456_789)
        let samples = [
            // Standard dates and boundaries
            "1970-01-01", "1999-12-31", "2020-01-01", "2024-06-15", "2025-12-31", "2038-01-19",
            // Leap days and century rules
            "2000-02-29", "2024-02-29", "1900-02-29", "2025-02-29",
            // DST spring-forward and fall-back transition dates (US / Europe)
            "2024-03-10", "2024-11-03", "2025-03-09", "2025-11-02",
            "2024-03-31", "2024-10-27",
            // Noncanonical strings handled by DateFormatter fallback
            "2025-1-5", "2025-03-7",
            // Malformed and out-of-range inputs
            "", "not-a-date", "2025-00-10", "2025-13-01", "2025-04-31", "2025-02-30",
        ]

        var localCal = Calendar(identifier: .gregorian)
        localCal.timeZone = isoDateFormatter.timeZone

        for input in samples {
            let actual = parseISODate(input, fallback: sentinel)
            if let expected = isoDateFormatter.date(from: input) {
                if actual != expected, let parts = parseISODateComponents(input) {
                    // In midnight-DST fall-back zones (e.g. America/Havana on 2024-11-03),
                    // 00:00 occurs twice and Calendar vs DateFormatter may pick different folds
                    // on the same calendar day.
                    let comps = localCal.dateComponents([.year, .month, .day], from: actual)
                    XCTAssertEqual(comps.year, parts.year, "year mismatch for '\(input)'")
                    XCTAssertEqual(comps.month, parts.month, "month mismatch for '\(input)'")
                    XCTAssertEqual(comps.day, parts.day, "day mismatch for '\(input)'")
                } else {
                    XCTAssertEqual(actual, expected, "parseISODate parity mismatch for '\(input)'")
                }
            } else if let parts = parseISODateComponents(input) {
                // In midnight-DST spring-forward zones (e.g. America/Havana on 2024-03-10),
                // DateFormatter returns nil because 00:00 does not exist; Calendar resolves
                // to the first valid instant on that same calendar day.
                XCTAssertNotEqual(actual, sentinel, "Expected valid date for '\(input)'")
                let comps = localCal.dateComponents([.year, .month, .day], from: actual)
                XCTAssertEqual(comps.year, parts.year, "year mismatch for '\(input)'")
                XCTAssertEqual(comps.month, parts.month, "month mismatch for '\(input)'")
                XCTAssertEqual(comps.day, parts.day, "day mismatch for '\(input)'")
            } else {
                XCTAssertEqual(actual, sentinel, "Expected fallback sentinel for '\(input)'")
            }
        }
    }

    func testParseCanonicalISODateMidnightDSTZones() throws {
        // Time zones that spring forward or fall back at local midnight (00:00).
        // On spring-forward dates local 00:00 does not exist: Calendar.date(from:) resolves
        // to the first valid instant on that calendar day instead of returning nil.
        let fixtures: [(zoneId: String, transitionDates: [String], regularDates: [String])] = [
            ("America/Havana", ["2024-03-10", "2024-11-03", "2025-03-09"], ["2024-06-15", "2025-01-15"]),
            ("America/Sao_Paulo", ["2018-11-04", "2019-02-17"], ["2024-06-15", "2025-01-15"]),
            ("America/Santiago", ["2024-09-08", "2024-04-07"], ["2024-06-15", "2025-01-15"]),
            ("Asia/Beirut", ["2024-03-31", "2024-10-27"], ["2024-06-15", "2025-01-15"]),
        ]

        for fixture in fixtures {
            let timeZone = try XCTUnwrap(TimeZone(identifier: fixture.zoneId))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone

            for dateStr in fixture.transitionDates {
                let parsed = try XCTUnwrap(
                    parseCanonicalISODate(dateStr, calendar: calendar),
                    "Expected valid date for \(dateStr) in \(fixture.zoneId)"
                )
                let components = calendar.dateComponents([.year, .month, .day], from: parsed)
                let expectedParts = try XCTUnwrap(parseISODateComponents(dateStr))
                XCTAssertEqual(components.year, expectedParts.year, "\(fixture.zoneId) \(dateStr) year")
                XCTAssertEqual(components.month, expectedParts.month, "\(fixture.zoneId) \(dateStr) month")
                XCTAssertEqual(components.day, expectedParts.day, "\(fixture.zoneId) \(dateStr) day")
            }

            for dateStr in fixture.regularDates {
                let parsed = parseCanonicalISODate(dateStr, calendar: calendar)
                let expected = formatter.date(from: dateStr)
                XCTAssertEqual(parsed, expected, "Parity mismatch for \(dateStr) in \(fixture.zoneId)")
            }

            XCTAssertNil(parseCanonicalISODate("2025-02-29", calendar: calendar))
            XCTAssertNil(parseCanonicalISODate("2025-1-5", calendar: calendar))
            XCTAssertNil(parseCanonicalISODate("not-a-date", calendar: calendar))
        }
    }

    func testRunBacktestResultDefersEntryDateParsing() throws {
        let prices = (0..<260).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2020-01-01"),
                value: 100.0 + Double(i) * 0.5
            )
        }
        let hist = HistoricalData(
            ticker: "VTI", name: "VTI", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: []
        )
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 1.0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0

        let result = try runBacktestResult(config: config, historicalData: ["VTI": hist]).get()
        XCTAssertEqual(result.entries.count, 260)
        XCTAssertTrue(
            result.entries.allSatisfy { $0.parsedDate == nil },
            "runBacktestResult must not eagerly parse dates for every simulated week"
        )
        let first = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(first.dateValue, parseISODate(first.date, fallback: .distantPast))
    }

    // MARK: - BacktestEngine: Accounting & Liquidation Rules

    func testRunBacktestAccumulateRetainsPositionAfterDollarRecovery() throws {
        // Strong bull market where cumulative partial sells exceed totalInvested
        // while substantial equity remains in the position.
        let prices = (0..<80).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2022-01-01"),
                value: 100.0 * pow(1.045, Double(i))
            )
        }
        let hist = HistoricalData(
            ticker: "BTC", name: "BTC Bull", type: "crypto",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: []
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        config.initialCash = 10_000
        config.targetAPY = 0.10
        config.inputMin = 100
        config.inputMid = 150
        config.inputMax = 200
        config.minProfitUSD = 50
        config.cashAPY = 0
        config.accumulate = true

        let result = try runBacktestResult(config: config, historicalData: ["BTC": hist]).get()

        let recoveryEntry = try XCTUnwrap(
            result.entries.first { $0.totalInvested > 0 && $0.totalExtracted >= $0.totalInvested },
            "Expected Accumulate partial sells to eventually exceed totalInvested"
        )
        XCTAssertGreaterThan(
            recoveryEntry.equity, 0,
            "Remaining shares and equity must not be wiped out on dollar recovery"
        )
        XCTAssertGreaterThan(
            recoveryEntry.invested, 0,
            "Accumulate partial sell must retain active cost basis after dollar recovery"
        )

        let lastEntry = try XCTUnwrap(result.entries.last)
        XCTAssertGreaterThan(lastEntry.equity, 0, "Position should remain open through end of bull run")
        XCTAssertGreaterThan(lastEntry.invested, 0, "Cost basis should remain non-zero")

        // Verify total portfolio value (equity + cash) never drops on a sell step in a rising market
        for i in 1..<result.entries.count where result.entries[i].action == .SELL {
            let prevTotal = result.entries[i - 1].equity + result.entries[i - 1].cash
            let currTotal = result.entries[i].equity + result.entries[i].cash
            XCTAssertGreaterThanOrEqual(
                currTotal, prevTotal - FundMath.currencyTolerance,
                "Sell on \(result.entries[i].date) must not wipe out equity without crediting cash"
            )
        }

        try assertBacktestEntryAndAPYParity(result, initialCash: config.initialCash)
    }

    func testRunBacktestNonReinvestCashCapAndPrincipalRecycling() throws {
        // Part 1: Verify cashAvailable starts at initialCash (not 2x), and dividends/interest
        // cannot be reinvested once initialCash is fully deployed.
        let flatPrices = (0..<12).map { i in
            HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2024-01-01"),
                value: 100.0
            )
        }
        let dividends = [2, 4, 6, 8].map { i in
            HistoricalData.DividendPoint(exDate: dateByAddingWeeks(i, from: "2024-01-01"), amount: 20.0)
        }
        let flatHist = HistoricalData(
            ticker: "VTI", name: "VTI Flat", type: "stock",
            startDate: flatPrices.first!.date, endDate: flatPrices.last!.date,
            dataPoints: flatPrices.count, prices: flatPrices, dividends: dividends
        )

        var flatConfig = BacktestConfig()
        flatConfig.spxlPct = 0; flatConfig.vtiPct = 1.0; flatConfig.brgnxPct = 0
        flatConfig.tqqqPct = 0; flatConfig.btcPct = 0; flatConfig.gldPct = 0; flatConfig.slvPct = 0
        flatConfig.qqqPct = 0; flatConfig.soxxPct = 0; flatConfig.soxlPct = 0
        flatConfig.initialCash = 300
        flatConfig.inputMin = 100
        flatConfig.inputMid = 150
        flatConfig.inputMax = 200
        flatConfig.targetAPY = 0.25
        flatConfig.minProfitUSD = 500
        flatConfig.cashAPY = 0.20
        flatConfig.accumulate = true
        flatConfig.reinvest = false

        let flatResult = try runBacktestResult(config: flatConfig, historicalData: ["VTI": flatHist]).get()
        XCTAssertEqual(flatResult.totalBuys, 3, "Should only deploy initialCash (3 x $100), not double-count or reinvest")
        XCTAssertEqual(flatResult.totalInvested, 300, accuracy: 0.01)
        XCTAssertGreaterThan(flatResult.sumDividends + flatResult.sumCashInterest, 0)
        let flatLast = try XCTUnwrap(flatResult.entries.last)
        XCTAssertEqual(flatLast.invested, 300, accuracy: 0.01)
        XCTAssertGreaterThan(flatLast.cash, 0, "Dividends and interest remain in cash uninvested")

        // Part 2: In Harvest mode with reinvest = false, profitable full liquidation sets costBasis = 0,
        // recycling principal up to initialCash while keeping harvested profits out of future buys.
        let cyclePrices = (0..<24).map { i -> HistoricalData.PricePoint in
            let price: Double
            if i < 6 {
                price = 100.0 * pow(1.25, Double(i))
            } else {
                price = 250.0 // Flat after initial rally so subsequent buys stay below target
            }
            return HistoricalData.PricePoint(date: dateByAddingWeeks(i, from: "2024-01-01"), value: price)
        }
        let cycleHist = HistoricalData(
            ticker: "VTI", name: "VTI Cycle", type: "stock",
            startDate: cyclePrices.first!.date, endDate: cyclePrices.last!.date,
            dataPoints: cyclePrices.count, prices: cyclePrices, dividends: []
        )

        var cycleConfig = flatConfig
        cycleConfig.initialCash = 300
        cycleConfig.inputMin = 100
        cycleConfig.targetAPY = 0.10
        cycleConfig.minProfitUSD = 50
        cycleConfig.cashAPY = 0
        cycleConfig.accumulate = false
        cycleConfig.reinvest = false

        let cycleResult = try runBacktestResult(config: cycleConfig, historicalData: ["VTI": cycleHist]).get()
        let firstSellIndex = try XCTUnwrap(
            cycleResult.entries.firstIndex { $0.action == .SELL },
            "Expected a harvest sell during initial rally"
        )
        XCTAssertEqual(cycleResult.entries[firstSellIndex].invested, 0, accuracy: 0.01)
        XCTAssertGreaterThan(
            cycleResult.entries[firstSellIndex].cash, cycleConfig.initialCash,
            "Harvest sell should realize profit above initialCash"
        )

        let postSellBuys = cycleResult.entries[(firstSellIndex + 1)...].filter { $0.action == .BUY }
        XCTAssertGreaterThan(postSellBuys.count, 0, "Recycled principal must allow buying again after harvest")
        for entry in cycleResult.entries {
            XCTAssertLessThanOrEqual(
                entry.invested, cycleConfig.initialCash + FundMath.currencyTolerance,
                "Active cost basis on \(entry.date) must never exceed initialCash when reinvest is false"
            )
        }
    }

    func testRunBacktestDividendsUseBuyDatePrices() throws {
        // Appreciating asset: week 0 price = 100, week 1 price = 200, week 2 price = 200.
        // With inputMin = 100 and high target/minProfit so weeks 0 and 1 both buy $100:
        //   Week 0 buy: $100 / $100 = 1.0 equiv share
        //   Week 1 buy: $100 / $200 = 0.5 equiv share (less than week 0!)
        //   Week 2 dividend of $10/share -> 1.5 * $10 = $15.0 (not 2.0 * $10 = $20.0).
        let risingPrices = [
            HistoricalData.PricePoint(date: dateByAddingWeeks(0, from: "2024-01-01"), value: 100.0),
            HistoricalData.PricePoint(date: dateByAddingWeeks(1, from: "2024-01-01"), value: 200.0),
            HistoricalData.PricePoint(date: dateByAddingWeeks(2, from: "2024-01-01"), value: 200.0),
        ]
        let exDate = risingPrices[2].date
        let risingHist = HistoricalData(
            ticker: "VTI", name: "VTI Rising", type: "stock",
            startDate: risingPrices.first!.date, endDate: risingPrices.last!.date,
            dataPoints: risingPrices.count, prices: risingPrices,
            dividends: [HistoricalData.DividendPoint(exDate: exDate, amount: 10.0)]
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 1.0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        config.initialCash = 10_000
        config.inputMin = 100
        config.inputMid = 100
        config.inputMax = 100
        config.targetAPY = 5.0
        config.minProfitUSD = 10_000
        config.cashAPY = 0
        config.accumulate = true

        let risingResult = try runBacktestResult(config: config, historicalData: ["VTI": risingHist]).get()
        XCTAssertEqual(risingResult.entries[0].action, .BUY)
        XCTAssertEqual(risingResult.entries[1].action, .BUY)
        XCTAssertEqual(risingResult.entries[2].dividend, 15.0, accuracy: 1e-6)
        XCTAssertEqual(risingResult.sumDividends, 15.0, accuracy: 1e-6)

        // Declining asset: week 0 price = 100 (1.0 share), week 1 price = 50 (2.0 shares) -> 3.0 * $10 = $30.0.
        let dippingPrices = [
            HistoricalData.PricePoint(date: dateByAddingWeeks(0, from: "2024-01-01"), value: 100.0),
            HistoricalData.PricePoint(date: dateByAddingWeeks(1, from: "2024-01-01"), value: 50.0),
            HistoricalData.PricePoint(date: dateByAddingWeeks(2, from: "2024-01-01"), value: 50.0),
        ]
        let dippingHist = HistoricalData(
            ticker: "VTI", name: "VTI Dipping", type: "stock",
            startDate: dippingPrices.first!.date, endDate: dippingPrices.last!.date,
            dataPoints: dippingPrices.count, prices: dippingPrices,
            dividends: [HistoricalData.DividendPoint(exDate: exDate, amount: 10.0)]
        )

        let dippingResult = try runBacktestResult(config: config, historicalData: ["VTI": dippingHist]).get()
        XCTAssertEqual(dippingResult.entries[0].action, .BUY)
        XCTAssertEqual(dippingResult.entries[1].action, .BUY)
        XCTAssertEqual(dippingResult.entries[2].dividend, 30.0, accuracy: 1e-6)
        XCTAssertEqual(dippingResult.sumDividends, 30.0, accuracy: 1e-6)

        // Multi-asset fixed-basket allocation (50% VTI rising 100->200, 50% GLD dipping 100->50):
        //   1 index unit holds 0.5 VTI + 0.5 GLD (base prices 100 each).
        //   Week 0 blended price = 100 -> $100 buys 1.0 index unit (0.5 VTI, 0.5 GLD).
        //   Week 1 blended price = 125 -> $100 buys 0.8 index unit (0.4 VTI, 0.4 GLD).
        //   Total = 1.8 index units = 0.9 VTI + 0.9 GLD; equity = 0.9*200 + 0.9*50 = $225.
        //   Week 2 dividends ($10/share each): 0.9*$10 + 0.9*$10 = $18.0.
        var blendedConfig = config
        blendedConfig.vtiPct = 0.5
        blendedConfig.gldPct = 0.5
        let blendedResult = try runBacktestResult(
            config: blendedConfig,
            historicalData: ["VTI": risingHist, "GLD": dippingHist]
        ).get()
        XCTAssertEqual(blendedResult.entries[0].equity, 100.0, accuracy: 1e-6)
        XCTAssertEqual(blendedResult.entries[1].equity, 225.0, accuracy: 1e-6)
        XCTAssertEqual(blendedResult.entries[2].dividend, 18.0, accuracy: 1e-6)
        XCTAssertEqual(blendedResult.sumDividends, 18.0, accuracy: 1e-6)
    }

    func testRunBacktestDivergentMultiAssetConsistency() throws {
        // Divergent 60/40 basket with unequal base prices (VTI base 200, GLD base 50):
        //   1 synthetic index unit holds:
        //     qVTI = 100 * 0.6 / 200 = 0.3 shares of VTI
        //     qGLD = 100 * 0.4 / 50  = 0.8 shares of GLD
        // Verify buys, dividends, equity valuation, partial sell, and post-sell dividend/equity
        // all remain mutually consistent with the fixed-basket constituent holdings.
        let weeks = (0..<5).map { dateByAddingWeeks($0, from: "2024-01-01") }
        let vtiPriceValues = [200.0, 400.0, 400.0, 800.0, 800.0]
        let gldPriceValues = [50.0, 25.0, 25.0, 50.0, 50.0]
        let vtiDivPerShare = 12.0
        let gldDivPerShare = 6.0

        let vtiHist = HistoricalData(
            ticker: "VTI", name: "VTI Divergent", type: "stock",
            startDate: weeks.first!, endDate: weeks.last!,
            dataPoints: weeks.count,
            prices: zip(weeks, vtiPriceValues).map { HistoricalData.PricePoint(date: $0, value: $1) },
            dividends: [
                HistoricalData.DividendPoint(exDate: weeks[2], amount: vtiDivPerShare),
                HistoricalData.DividendPoint(exDate: weeks[4], amount: vtiDivPerShare),
            ]
        )
        let gldHist = HistoricalData(
            ticker: "GLD", name: "GLD Divergent", type: "commodity",
            startDate: weeks.first!, endDate: weeks.last!,
            dataPoints: weeks.count,
            prices: zip(weeks, gldPriceValues).map { HistoricalData.PricePoint(date: $0, value: $1) },
            dividends: [
                HistoricalData.DividendPoint(exDate: weeks[2], amount: gldDivPerShare),
                HistoricalData.DividendPoint(exDate: weeks[4], amount: gldDivPerShare),
            ]
        )

        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0.6; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 0; config.gldPct = 0.4; config.slvPct = 0
        config.qqqPct = 0; config.soxxPct = 0; config.soxlPct = 0
        config.initialCash = 10_000
        config.inputMin = 100
        config.inputMid = 100
        config.inputMax = 100
        config.targetAPY = 0.10
        config.minProfitUSD = 50
        config.cashAPY = 0
        config.accumulate = true

        let result = try runBacktestResult(
            config: config,
            historicalData: ["VTI": vtiHist, "GLD": gldHist]
        ).get()

        let qVTI = (100.0 * 0.6) / 200.0 // 0.3
        let qGLD = (100.0 * 0.4) / 50.0  // 0.8
        let blended = zip(vtiPriceValues, gldPriceValues).map { vti, gld in
            qVTI * vti + qGLD * gld
        }
        // Blended prices: [100, 140, 140, 280, 280]
        XCTAssertEqual(blended[0], 100.0, accuracy: 1e-9)
        XCTAssertEqual(blended[1], 140.0, accuracy: 1e-9)
        XCTAssertEqual(blended[3], 280.0, accuracy: 1e-9)

        // Week 0: BUY $100 at blended 100 -> 1.0 unit
        XCTAssertEqual(result.entries[0].action, .BUY)
        XCTAssertEqual(result.entries[0].amount, 100.0, accuracy: 1e-6)
        let units0 = 100.0 / blended[0]
        XCTAssertEqual(
            result.entries[0].equity,
            (units0 * qVTI) * vtiPriceValues[0] + (units0 * qGLD) * gldPriceValues[0],
            accuracy: 1e-6
        )

        // Week 1: equity before buy = 140 (gain $40 < minProfit $50), so BUY $100 at blended 140
        XCTAssertEqual(result.entries[1].action, .BUY)
        XCTAssertEqual(result.entries[1].amount, 100.0, accuracy: 1e-6)
        let units1 = units0 + (100.0 / blended[1])
        XCTAssertEqual(
            result.entries[1].equity,
            (units1 * qVTI) * vtiPriceValues[1] + (units1 * qGLD) * gldPriceValues[1],
            accuracy: 1e-6
        )

        // Week 2: dividends paid on units1 constituent holdings before week-2 buy
        let expectedDiv2 = (units1 * qVTI) * vtiDivPerShare + (units1 * qGLD) * gldDivPerShare
        XCTAssertEqual(result.entries[2].dividend, expectedDiv2, accuracy: 1e-6)
        XCTAssertEqual(result.entries[2].action, .BUY)
        let units2 = units1 + (result.entries[2].amount / blended[2])
        XCTAssertEqual(
            result.entries[2].equity,
            (units2 * qVTI) * vtiPriceValues[2] + (units2 * qGLD) * gldPriceValues[2],
            accuracy: 1e-6
        )

        // Week 3: rally to blended 280 triggers partial SELL in Accumulate mode
        XCTAssertEqual(result.entries[3].action, .SELL)
        let sellAmount = result.entries[3].amount
        XCTAssertGreaterThan(sellAmount, 0)
        let preSellEquity = units2 * blended[3]
        XCTAssertLessThan(sellAmount, preSellEquity)
        let units3 = units2 - (sellAmount / blended[3])
        XCTAssertEqual(
            result.entries[3].equity,
            (units3 * qVTI) * vtiPriceValues[3] + (units3 * qGLD) * gldPriceValues[3],
            accuracy: 1e-6
        )
        XCTAssertEqual(result.entries[3].equity, preSellEquity - sellAmount, accuracy: 1e-6)

        // Week 4: post-sell dividends match reduced constituent holdings
        let expectedDiv4 = (units3 * qVTI) * vtiDivPerShare + (units3 * qGLD) * gldDivPerShare
        XCTAssertEqual(result.entries[4].dividend, expectedDiv4, accuracy: 1e-6)
        XCTAssertEqual(result.sumDividends, expectedDiv2 + expectedDiv4, accuracy: 1e-6)

        try assertBacktestEntryAndAPYParity(result, initialCash: config.initialCash)
    }

    // MARK: - Performance Benchmarks

    func testBenchmarkDaysBetween10k() {
        let dates = (0..<100).map { dateByAddingWeeks($0, from: "2020-01-01") }
        measure(metrics: [XCTClockMetric()]) {
            var total = 0
            for i in 0..<10_000 {
                let idx = i % 80
                total += daysBetween(dates[idx], dates[idx + 17])
            }
            XCTAssertEqual(total, 1_190_000)
        }
    }

    func testBenchmarkComputeEntryRows500Entries() {
        let config = makeStockConfig(accumulate: true)
        let entries: [FundEntry] = (0..<500).map { i in
            let isSell = i % 10 == 9
            return FundEntry(
                date: dateByAddingWeeks(i, from: "2016-01-01"),
                value: 1000.0 + Double(i) * 125.0,
                action: isSell ? .SELL : .BUY,
                amount: isSell ? 200.0 : 100.0,
                shares: isSell ? 2.0 : 1.0
            )
        }

        measure(metrics: [XCTClockMetric()]) {
            let rows = computeEntryRows(entries: entries, config: config)
            XCTAssertEqual(rows.count, 500)
        }
    }

    func testBenchmarkRunBacktestFiveYearSeries() {
        let prices = (0..<260).map { i in
            let wave = sin(Double(i) / 12.0) * 15.0
            return HistoricalData.PricePoint(
                date: dateByAddingWeeks(i, from: "2020-01-01"),
                value: max(20.0, 100.0 + Double(i) * 0.6 + wave)
            )
        }
        let hist = HistoricalData(
            ticker: "BENCH", name: "Benchmark Asset", type: "stock",
            startDate: prices.first!.date, endDate: prices.last!.date,
            dataPoints: prices.count, prices: prices, dividends: []
        )
        var config = BacktestConfig()
        config.spxlPct = 0; config.vtiPct = 0; config.brgnxPct = 0
        config.tqqqPct = 0; config.btcPct = 1.0; config.gldPct = 0; config.slvPct = 0
        config.initialCash = 10000
        config.targetAPY = 0.25
        config.accumulate = true

        measure(metrics: [XCTClockMetric()]) {
            let result = runBacktest(config: config, historicalData: ["BTC": hist])
            XCTAssertEqual(result?.entries.count, 260)
        }
    }
}

// MARK: - Test Utilities

private func dateByAddingWeeks(_ weeks: Int, from startDate: String) -> String {
    guard let date = isoDateFormatter.date(from: startDate) else { return startDate }
    let newDate = Calendar.current.date(byAdding: .day, value: weeks * 7, to: date)!
    return isoDateFormatter.string(from: newDate)
}

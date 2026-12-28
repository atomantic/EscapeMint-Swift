import XCTest
@testable import EscapeMint

@MainActor
final class EntryFormModelTests: XCTestCase {

    // MARK: - Fixtures

    private func stockFund(
        entries: [FundEntry]? = nil,
        accumulate: Bool = true,
        manageCash: Bool = true,
        equityInput: EquityInputMethod = .direct
    ) -> FundData {
        let config = FundConfig(
            fund_type: .stock,
            status: .active,
            target_apy: 0.10,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 100,
            cash_apy: 0,
            manage_cash: manageCash,
            accumulate: accumulate,
            equity_input: equityInput
        )
        let defaultEntries = [
            FundEntry(date: "2026-01-01", value: 0, action: .DEPOSIT, amount: 1500, fund_size: 1500),
            FundEntry(date: "2026-01-02", value: 1000, action: .BUY, amount: 1000, shares: 10, price: 100, fund_size: 1500)
        ]
        return FundData(platform: "robinhood", ticker: "tqqq", config: config, entries: entries ?? defaultEntries)
    }

    private func cashFund(balance: Double = 500) -> FundData {
        let config = FundConfig(fund_type: .cash, status: .active)
        let entries = [
            FundEntry(date: "2026-01-01", value: balance, cash: balance, action: .DEPOSIT, amount: balance, fund_size: balance)
        ]
        return FundData(platform: "robinhood", ticker: "cash", config: config, entries: entries)
    }

    // MARK: - Unified Layout Switching

    func testSwitchingBetweenGuidedAndQuickPreservesTradingFields() {
        let fund = stockFund()
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
        let customDate = parseISODate("2026-02-15")

        model.date = customDate
        model.equity = "1125.50"
        model.markEquityEdited()
        model.action = .SELL
        model.amount = "250.25"
        model.shares = "2.5"
        model.price = "100.10"
        model.setExitedPosition(true)
        model.deposit = "300"
        model.withdrawal = "50"
        model.dividend = "12.34"
        model.fee = "1.25"
        model.marginAvailable = "400"
        model.marginBorrowed = "25"
        model.notes = "Rebalance note"

        model.switchLayout(toQuick: true)
        XCTAssertEqual(model.layout, .quick)
        XCTAssertEqual(model.date, customDate)
        XCTAssertEqual(model.equity, "1125.50")
        XCTAssertEqual(model.action, .SELL)
        XCTAssertEqual(model.amount, "250.25")
        XCTAssertEqual(model.shares, "2.5")
        XCTAssertEqual(model.price, "100.10")
        XCTAssertTrue(model.exitedPosition)
        XCTAssertEqual(model.deposit, "300")
        XCTAssertEqual(model.withdrawal, "50")
        XCTAssertEqual(model.dividend, "12.34")
        XCTAssertEqual(model.fee, "1.25")
        XCTAssertEqual(model.marginAvailable, "400")
        XCTAssertEqual(model.marginBorrowed, "25")
        XCTAssertEqual(model.notes, "Rebalance note")

        model.switchLayout(toQuick: false)
        XCTAssertEqual(model.layout, .guided)
        XCTAssertEqual(model.date, customDate)
        XCTAssertEqual(model.equity, "1125.50")
        XCTAssertEqual(model.action, .SELL)
        XCTAssertEqual(model.amount, "250.25")
        XCTAssertEqual(model.deposit, "300")
        XCTAssertEqual(model.withdrawal, "50")
        XCTAssertEqual(model.fee, "1.25")
        XCTAssertEqual(model.notes, "Rebalance note")
        XCTAssertTrue(model.exitedPosition)
    }

    func testSwitchingBetweenGuidedAndQuickPreservesCashSignedSemantics() {
        let fund = cashFund(balance: 500)
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)

        model.action = .WITHDRAW
        model.amount = "75.50"
        model.cashInterest = "4.20"
        model.fee = "1.00"
        model.notes = "ATM"
        XCTAssertEqual(model.cashChange, -75.50, accuracy: 0.001)

        model.switchLayout(toQuick: true)
        XCTAssertEqual(model.layout, .quick)
        XCTAssertEqual(model.amount, "-75.50")
        XCTAssertEqual(model.cashChange, -75.50, accuracy: 0.001)
        XCTAssertEqual(model.projectedCashBalanceAfter ?? -1, 424.50, accuracy: 0.001)
        XCTAssertEqual(model.cashInterest, "4.20")
        XCTAssertEqual(model.fee, "1.00")
        XCTAssertEqual(model.notes, "ATM")

        model.amount = "+120"
        model.switchLayout(toQuick: false)
        XCTAssertEqual(model.layout, .guided)
        XCTAssertEqual(model.action, .DEPOSIT)
        XCTAssertEqual(model.amount, "120")
        XCTAssertEqual(model.cashChange, 120, accuracy: 0.001)
        XCTAssertEqual(model.projectedCashBalanceAfter ?? -1, 620, accuracy: 0.001)
    }

    // MARK: - Live Recommendations

    func testQuickLayoutComputesLiveRecommendationRegardlessOfDueState() throws {
        // Latest entry is dated today, so the fund is NOT due for action on a 7-day interval.
        let today = todayString()
        let fund = stockFund(entries: [
            FundEntry(date: today, value: 0, action: .DEPOSIT, amount: 1500, fund_size: 1500),
            FundEntry(date: today, value: 1000, action: .BUY, amount: 1000, shares: 10, price: 100, fund_size: 1500)
        ])
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        let rec = try XCTUnwrap(model.liveRecommendation)
        XCTAssertEqual(rec.action, .BUY)
        XCTAssertGreaterThan(rec.amount, 0)

        // Updating equity recomputes live recommendation in Quick mode.
        model.equity = "1400"
        model.markEquityEdited()
        let updatedRec = try XCTUnwrap(model.liveRecommendation)
        XCTAssertEqual(updatedRec.action, .SELL)

        model.applyLiveRecommendation()
        XCTAssertEqual(model.action, .SELL)
        XCTAssertEqual(parseFormulaValue(model.amount), updatedRec.amount, accuracy: 0.01)
    }

    func testCashFundHasNoLiveRecommendation() {
        let fund = cashFund(balance: 1000)
        let quick = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        XCTAssertNil(quick.liveRecommendation)

        let guided = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
        guided.advanceGuidedStep()
        XCTAssertNil(guided.liveRecommendation)
    }

    // MARK: - Full Position Exits

    func testFullExitInQuickAndGuidedLayoutsMatchesLiquidationRules() throws {
        let fund = stockFund(accumulate: false)

        for startQuick in [false, true] {
            let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: startQuick)
            model.date = parseISODate("2026-03-01")
            model.equity = "1500.00"
            model.markEquityEdited()
            model.action = .SELL
            model.amount = "1495.50"
            model.setExitedPosition(true)

            XCTAssertTrue(model.isFullExit)
            let entry = try XCTUnwrap(model.buildNewEntry())
            XCTAssertEqual(entry.action, .SELL)
            XCTAssertEqual(entry.value, 1495.50, accuracy: 0.001, "Full exit aligns pre-action equity to sold amount")
            XCTAssertEqual(entry.amount ?? 0, 1495.50, accuracy: 0.001)
            XCTAssertEqual(entry.shares ?? 0, 10, accuracy: 0.001, "Full exit closes all held shares")
            XCTAssertEqual(entry.notes, "Exited position")
            XCTAssertEqual(entry.fund_size ?? -1, 0, accuracy: 0.001)
        }
    }

    // MARK: - Trading Cash Movements

    func testTradingDepositAndWithdrawalAppendCashMovementNotesInBothLayouts() throws {
        let fund = stockFund(entries: [
            FundEntry(date: "2026-01-01", value: 5000, action: .HOLD, fund_size: 5000)
        ])

        for startQuick in [false, true] {
            let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: startQuick)
            model.date = parseISODate("2026-01-02")
            model.action = .HOLD
            model.equity = "5000"
            model.deposit = "1000"
            model.withdrawal = "250.50"
            model.fee = "3.25"
            model.notes = "Monthly transfer"

            let entry = try XCTUnwrap(model.buildNewEntry())
            XCTAssertEqual(entry.notes, "Monthly transfer | Deposit: $1000.00 | Withdrawal: $250.50")
            XCTAssertEqual(model.notes, "Monthly transfer", "buildNewEntry must not mutate model.notes")
            XCTAssertEqual(entry.expense ?? 0, 3.25, accuracy: 0.001)
            XCTAssertEqual(entry.fund_size ?? 0, 5746.25, accuracy: 0.01)
        }
    }

    // MARK: - Cash Overdraw Validation (Create & Edit)

    func testCashOverdrawBlockedInGuidedAndQuickCreate() throws {
        let fund = cashFund(balance: 100)

        let quick = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        quick.amount = "-150"
        XCTAssertTrue(quick.withdrawalIsTooLarge)
        XCTAssertFalse(quick.canSave)
        XCTAssertNil(quick.projectedCashBalanceAfter)
        XCTAssertNil(quick.buildNewEntry())

        quick.amount = "-100"
        XCTAssertFalse(quick.withdrawalIsTooLarge)
        XCTAssertTrue(quick.canSave)
        let exact = try XCTUnwrap(quick.buildNewEntry())
        XCTAssertEqual(exact.value, 0)
        XCTAssertEqual(exact.cash, 0)
        XCTAssertEqual(exact.action, .WITHDRAW)
        XCTAssertEqual(exact.amount, 100)

        let guided = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
        guided.action = .WITHDRAW
        guided.amount = "100.01"
        XCTAssertTrue(guided.withdrawalIsTooLarge)
        XCTAssertFalse(guided.canSave)
        XCTAssertNil(guided.buildNewEntry())
    }

    func testCashEditSeedsPreActionBalanceAndBlocksOverdraw() throws {
        // Post-action balance 100 after withdrawing 25.75 => pre-action balance was 125.75.
        let original = FundEntry(date: "2026-01-10", value: 100, cash: 100, action: .WITHDRAW, amount: 25.75, expense: 1.50)
        let model = EntryFormModel.forEdit(
            entry: original,
            entryIndex: 0,
            fundId: "robinhood-cash",
            fundType: .cash,
            fundConfig: FundConfig(fund_type: .cash)
        )

        XCTAssertEqual(parseFormulaValue(model.equity), 125.75, accuracy: 0.001)
        XCTAssertEqual(model.amount, "-25.75")
        XCTAssertEqual(model.fee, "1.50")
        XCTAssertEqual(model.projectedCashBalanceAfter ?? -1, 100, accuracy: 0.001)

        // Round-trip preserves original values.
        let roundTrip = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(roundTrip.value, 100, accuracy: 0.001)
        XCTAssertEqual(roundTrip.cash ?? -1, 100, accuracy: 0.001)
        XCTAssertEqual(roundTrip.action, .WITHDRAW)
        XCTAssertEqual(roundTrip.amount ?? 0, 25.75, accuracy: 0.001)
        XCTAssertEqual(roundTrip.expense ?? 0, 1.50, accuracy: 0.001)

        // Overdrawing pre-action balance (125.75) is blocked.
        model.amount = "-150"
        XCTAssertTrue(model.withdrawalIsTooLarge)
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.projectedCashBalanceAfter)
        XCTAssertNil(model.buildEditedEntry())
    }

    func testCanAdvanceFromStep2CashWithdrawalValidation() {
        let fund = cashFund(balance: 100)
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
        model.advanceGuidedStep()
        XCTAssertEqual(model.step, 2)

        // Valid partial withdrawal
        model.action = .WITHDRAW
        model.amount = "40"
        XCTAssertTrue(model.canAdvanceFromStep2)
        XCTAssertFalse(model.withdrawalIsTooLarge)
        XCTAssertEqual(model.projectedCashBalanceAfter ?? -1, 60, accuracy: 0.001)

        // Exact-balance withdrawal stays valid and projects 0.00
        model.amount = "100"
        XCTAssertTrue(model.canAdvanceFromStep2)
        XCTAssertFalse(model.withdrawalIsTooLarge)
        XCTAssertEqual(model.projectedCashBalanceAfter ?? -1, 0, accuracy: 0.001)

        // Overdraw blocks Step 2 Next
        model.amount = "100.01"
        XCTAssertFalse(model.canAdvanceFromStep2)
        XCTAssertTrue(model.withdrawalIsTooLarge)
        XCTAssertNil(model.projectedCashBalanceAfter)

        // Negative withdrawal string exceeding balance also blocks Step 2 Next
        model.amount = "-150"
        XCTAssertFalse(model.canAdvanceFromStep2)
        XCTAssertTrue(model.withdrawalIsTooLarge)

        // Switching to DEPOSIT clears overdraw
        model.action = .DEPOSIT
        model.amount = "150"
        XCTAssertTrue(model.canAdvanceFromStep2)
        XCTAssertFalse(model.withdrawalIsTooLarge)
        XCTAssertEqual(model.projectedCashBalanceAfter ?? -1, 250, accuracy: 0.001)

        // Switching to HOLD ignores amount text and stays valid
        model.action = .HOLD
        model.amount = "500"
        XCTAssertTrue(model.canAdvanceFromStep2)
        XCTAssertFalse(model.withdrawalIsTooLarge)
        XCTAssertEqual(model.projectedCashBalanceAfter ?? -1, 100, accuracy: 0.001)

        // Trading funds are never blocked by cash overdraw validation
        let trading = EntryFormModel.forCreate(fund: stockFund(), startInQuickLayout: false)
        trading.advanceGuidedStep()
        XCTAssertTrue(trading.canAdvanceFromStep2)
    }

    func testSyncEquityAfterFromAmountAndBeforeCashOverdrawAndNegativeWithdrawal() {
        let fund = cashFund(balance: 100)
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
        model.advanceGuidedStep()

        // Valid withdrawal updates equityAfter
        model.action = .WITHDRAW
        model.amount = "40"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "60.00")

        // Negative withdrawal string uses abs() and subtracts rather than adding
        model.amount = "-50"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "50.00")
        XCTAssertFalse(model.withdrawalIsTooLarge)

        // Exact-balance withdrawal displays 0.00 without triggering overdraw
        model.amount = "100"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "0.00")
        XCTAssertFalse(model.withdrawalIsTooLarge)

        // Overdrawn withdrawal clears equityAfter instead of clamping to 0.00
        model.amount = "150"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "")
        XCTAssertTrue(model.withdrawalIsTooLarge)

        // Negative overdrawn withdrawal also clears equityAfter
        model.amount = "-150"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "")
        XCTAssertTrue(model.withdrawalIsTooLarge)

        // Lowering Cash Balance Before on Step 3 into an overdraw clears equityAfter and blocks save
        model.equity = "100"
        model.amount = "80"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "20.00")
        XCTAssertTrue(model.canSave)

        model.equity = "50"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "")
        XCTAssertTrue(model.withdrawalIsTooLarge)
        XCTAssertFalse(model.canSave)

        // Switching to DEPOSIT restores projected balance and re-enables save
        model.action = .DEPOSIT
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "130.00")
        XCTAssertFalse(model.withdrawalIsTooLarge)
        XCTAssertTrue(model.canSave)
    }

    // MARK: - Dollar Decimals Clamping & Calc Price/Equity

    func testDollarDecimalsClampingProtectsModelAndFormatters() {
        XCTAssertEqual(FundConfig(dollar_decimals: nil).dollarDec, 2)
        XCTAssertEqual(FundConfig(dollar_decimals: -1).dollarDec, 0)
        XCTAssertEqual(FundConfig(dollar_decimals: 0).dollarDec, 0)
        XCTAssertEqual(FundConfig(dollar_decimals: 5).dollarDec, 5)
        XCTAssertEqual(FundConfig(dollar_decimals: 8).dollarDec, 8)
        XCTAssertEqual(FundConfig(dollar_decimals: 99).dollarDec, 8)

        // Clamping prevents cache-key collision at -1 and keeps output well-formed.
        XCTAssertEqual(formatCurrency(12.34, decimals: -1), formatCurrency(12.34, decimals: 0))
        XCTAssertEqual(formatCurrencyFull(12.34, decimals: -1), formatCurrencyFull(12.34, decimals: 0))
        XCTAssertEqual(formatCurrency(1.123456789, decimals: 99), formatCurrency(1.123456789, decimals: 8))
        XCTAssertEqual(formatCurrencyFull(1.123456789, decimals: 99), formatCurrencyFull(1.123456789, decimals: 8))

        // EntryFormModel.formatDecimal and calcPriceAndEquity clamp out-of-range stored values.
        let negFund = FundData(platform: "robinhood", ticker: "tqqq", config: FundConfig(fund_type: .stock, dollar_decimals: -5), entries: [])
        let negModel = EntryFormModel.forCreate(fund: negFund, startInQuickLayout: true)
        XCTAssertEqual(negModel.formatDecimal(12.34), "12")

        let highFund = FundData(platform: "robinhood", ticker: "doge", config: FundConfig(fund_type: .crypto, dollar_decimals: 99), entries: [])
        let highModel = EntryFormModel.forCreate(fund: highFund, startInQuickLayout: true)
        XCTAssertEqual(highModel.formatDecimal(0.123456789), "0.12345679")

        let calcLow = calcPriceAndEquity(amount: "100", shares: "3", existingEntries: [], date: parseISODate("2026-01-10"), dollarDecimals: -1)
        XCTAssertEqual(calcLow?.price, "33")
        let calcHigh = calcPriceAndEquity(amount: "1", shares: "8", existingEntries: [], date: parseISODate("2026-01-10"), dollarDecimals: 99)
        XCTAssertEqual(calcHigh?.price, "0.12500000")
    }

    func testCanCalcPriceEquityOnModel() {
        let fund = stockFund()
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        model.date = parseISODate("2026-01-10")

        model.action = .HOLD
        model.amount = "200"
        model.shares = "2"
        XCTAssertFalse(model.canCalcPriceEquity)
        model.calcPriceEquity()
        XCTAssertEqual(model.price, "")

        model.action = .BUY
        model.amount = "0"
        XCTAssertFalse(model.canCalcPriceEquity)

        model.amount = "200"
        model.shares = ""
        XCTAssertFalse(model.canCalcPriceEquity)

        model.shares = "2"
        XCTAssertTrue(model.canCalcPriceEquity)
        model.calcPriceEquity()
        XCTAssertEqual(model.price, "100.00")
        XCTAssertEqual(model.equity, "1000.00")
    }

    // MARK: - Cached Base FundState for Live Equity Updates

    func testCachedLiveRecommendationsMatchUncachedAcrossFundTypes() {
        let selfCash = stockFund(manageCash: true)
        let externalCash = stockFund(manageCash: false)

        var marginFund = stockFund(
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .DEPOSIT, amount: 1030, fund_size: 1030),
                FundEntry(date: "2026-01-02", value: 1000, action: .BUY, amount: 1000, shares: 10, price: 100, fund_size: 1030, margin_available: 500)
            ],
            manageCash: true
        )
        marginFund.config.margin_enabled = true

        let derivatives = FundData(
            platform: "coinbase",
            ticker: "btc-perp",
            config: FundConfig(
                fund_type: .derivatives,
                status: .active,
                target_apy: 0.10,
                interval_days: 7,
                input_min_usd: 100,
                input_mid_usd: 150,
                input_max_usd: 200,
                max_at_pct: -0.25,
                min_profit_usd: 100,
                cash_apy: 0,
                manage_cash: true,
                accumulate: true
            ),
            entries: [
                FundEntry(date: "2026-01-01", value: 1000, action: .DEPOSIT, amount: 1000),
                FundEntry(date: "2026-01-02", value: 1050, action: .BUY, amount: 500, price: 100, contracts: 5)
            ]
        )

        let cases: [(name: String, fund: FundData, externalCash: Double?)] = [
            ("self-cash", selfCash, nil),
            ("external-cash", externalCash, 75),
            ("margin-enabled", marginFund, nil),
            ("derivatives", derivatives, nil),
        ]
        let equityInputs = ["650", "900", "1050", "1600", "2500"]

        for testCase in cases {
            let model = EntryFormModel.forCreate(
                fund: testCase.fund,
                externalCashAvailable: testCase.externalCash,
                startInQuickLayout: true
            )
            XCTAssertEqual(model.cachedBaseFundStateDate, todayString(), testCase.name)

            for eqText in equityInputs {
                model.equity = eqText
                model.markEquityEdited()
                let expected = recommendationForLiveEquity(
                    fund: testCase.fund,
                    currentEquity: parseFormulaValue(eqText),
                    externalCashAvailable: testCase.externalCash
                )
                XCTAssertEqual(model.liveRecommendation?.action, expected?.action, "\(testCase.name) @ \(eqText)")
                XCTAssertEqual(
                    model.liveRecommendation?.amount ?? -1,
                    expected?.amount ?? -1,
                    accuracy: 1e-9,
                    "\(testCase.name) @ \(eqText)"
                )
                XCTAssertEqual(model.liveRecommendation?.reasoning, expected?.reasoning, "\(testCase.name) @ \(eqText)")
                XCTAssertEqual(model.liveRecommendation?.routeTicker, expected?.routeTicker, "\(testCase.name) @ \(eqText)")
            }
        }
    }

    func testCachedBaseFundStateInvalidatesOnDateRollover() throws {
        let fund = stockFund(entries: [
            FundEntry(date: "2025-01-01", value: 0, action: .DEPOSIT, amount: 1500, fund_size: 1500),
            FundEntry(date: "2025-01-02", value: 1000, action: .BUY, amount: 1000, shares: 10, price: 100, fund_size: 1500)
        ])
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        XCTAssertEqual(model.cachedBaseFundStateDate, todayString())

        // Compute a date 10 years beyond today so the compounded target rises above the test equity.
        let todayDate = parseISODate(todayString())
        let futureDate = Calendar(identifier: .gregorian).date(byAdding: .year, value: 10, to: todayDate) ?? todayDate
        let futureDateStr = isoDateFormatter.string(from: futureDate)

        // Pick an equity comfortably above today's expected target (so SELL today) but below the 10-year target (so BUY then).
        let todayBase = baseFundStateForLiveEquity(fund: fund, externalCashAvailable: nil, asOfDate: todayString())
        let futureBase = baseFundStateForLiveEquity(fund: fund, externalCashAvailable: nil, asOfDate: futureDateStr)
        XCTAssertGreaterThan(futureBase.expectedTargetUsd, todayBase.expectedTargetUsd + 250)

        let probeEquity = (todayBase.expectedTargetUsd + futureBase.expectedTargetUsd) / 2
        model.equity = String(format: "%.2f", probeEquity)
        model.markEquityEdited()
        let beforeRollover = try XCTUnwrap(model.liveRecommendation)
        XCTAssertEqual(beforeRollover.action, .SELL)

        model.todayDateProvider = { futureDateStr }
        model.markEquityEdited()
        XCTAssertEqual(model.cachedBaseFundStateDate, futureDateStr)

        let afterRollover = try XCTUnwrap(model.liveRecommendation)
        let expectedFuture = try XCTUnwrap(
            recommendationForLiveEquity(fund: fund, baseState: futureBase, currentEquity: probeEquity)
        )
        XCTAssertEqual(afterRollover.action, .BUY)
        XCTAssertEqual(afterRollover.action, expectedFuture.action)
        XCTAssertEqual(afterRollover.amount, expectedFuture.amount, accuracy: 1e-9)
    }

    func testCashFundAndEditModeNeverPopulateBaseFundStateCache() {
        let cash = EntryFormModel.forCreate(fund: cashFund(balance: 500), startInQuickLayout: false)
        XCTAssertNil(cash.cachedBaseFundStateDate)
        cash.refreshLiveRecommendation(applyToFields: false)
        cash.advanceGuidedStep()
        XCTAssertNil(cash.cachedBaseFundStateDate)

        let fund = stockFund()
        let editModel = EntryFormModel.forEdit(
            entry: fund.entries[1],
            entryIndex: 1,
            fundId: fund.id,
            fundType: .stock,
            fundConfig: fund.config,
            existingEntries: fund.entries,
            platform: fund.platform,
            ticker: fund.ticker
        )
        XCTAssertNil(editModel.cachedBaseFundStateDate)
    }

    func testCachedLiveEquityUpdatesFasterThanUncachedOverLargeHistory() {
        var entries: [FundEntry] = [
            FundEntry(date: "2020-01-01", value: 0, action: .DEPOSIT, amount: 100_000, fund_size: 100_000)
        ]
        let calendar = Calendar(identifier: .gregorian)
        let start = parseISODate("2020-01-02")
        for dayOffset in 0..<750 {
            let entryDate = calendar.date(byAdding: .day, value: dayOffset * 2, to: start) ?? start
            let dateStr = isoDateFormatter.string(from: entryDate)
            let value = 10_000.0 + Double(dayOffset) * 25.0
            entries.append(
                FundEntry(date: dateStr, value: value, action: .BUY, amount: 100, shares: 1, price: 100, fund_size: 100_000)
            )
        }
        let fund = stockFund(entries: entries)
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        let keystrokes = (0..<60).map { String(format: "%.2f", 30_000.0 + Double($0) * 10.0) }

        let cachedStart = Date()
        for text in keystrokes {
            model.equity = text
            model.markEquityEdited()
        }
        let cachedElapsed = Date().timeIntervalSince(cachedStart)

        let uncachedStart = Date()
        var lastUncached: Recommendation?
        for text in keystrokes {
            lastUncached = recommendationForLiveEquity(
                fund: fund,
                currentEquity: parseFormulaValue(text),
                externalCashAvailable: nil
            )
        }
        let uncachedElapsed = Date().timeIntervalSince(uncachedStart)

        XCTAssertEqual(model.liveRecommendation?.action, lastUncached?.action)
        XCTAssertEqual(model.liveRecommendation?.amount ?? -1, lastUncached?.amount ?? -1, accuracy: 1e-9)
        XCTAssertLessThan(cachedElapsed, uncachedElapsed, "Cached keystroke updates (\(cachedElapsed)s) should beat uncached (\(uncachedElapsed)s)")
    }
}

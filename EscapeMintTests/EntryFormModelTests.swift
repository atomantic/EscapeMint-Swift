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

    func testCleanNumRespectsDecimalsAndEdgeCases() {
        // Zero, negative zero, and nil return empty string.
        XCTAssertEqual(cleanNum(0.0), "")
        XCTAssertEqual(cleanNum(-0.0), "")
        XCTAssertEqual(cleanNum(nil), "")
        XCTAssertEqual(cleanNum(nil, decimals: 5), "")
        XCTAssertEqual(cleanNum(Optional(0.0), decimals: 5), "")

        // decimals == 0 uses shared roundedCurrency (ties away from zero), preserving integer trailing zeros and normalizing 0 / -0 to "".
        XCTAssertEqual(cleanNum(10.0, decimals: 0), "10")
        XCTAssertEqual(cleanNum(10.4, decimals: 0), "10")
        XCTAssertEqual(cleanNum(10.5, decimals: 0), "11")
        XCTAssertEqual(cleanNum(10.6, decimals: 0), "11")
        XCTAssertEqual(cleanNum(11.5, decimals: 0), "12")
        XCTAssertEqual(cleanNum(-10.0, decimals: 0), "-10")
        XCTAssertEqual(cleanNum(-10.5, decimals: 0), "-11")
        XCTAssertEqual(cleanNum(-11.5, decimals: 0), "-12")
        XCTAssertEqual(cleanNum(0.5, decimals: 0), "1")
        XCTAssertEqual(cleanNum(-0.5, decimals: 0), "-1")
        XCTAssertEqual(cleanNum(0.4, decimals: 0), "")
        XCTAssertEqual(cleanNum(-0.4, decimals: 0), "")

        // decimals == 2 (default) keeps %.2f for non-integers and %.0f for whole numbers.
        XCTAssertEqual(cleanNum(1.5), "1.50")
        XCTAssertEqual(cleanNum(1.5, decimals: 2), "1.50")
        XCTAssertEqual(cleanNum(12.346, decimals: 2), "12.35")
        XCTAssertEqual(cleanNum(0.005, decimals: 2), "0.01")
        XCTAssertEqual(cleanNum(-0.005, decimals: 2), "-0.01")
        XCTAssertEqual(cleanNum(10.0, decimals: 2), "10")
        XCTAssertEqual(cleanNum(-10.0, decimals: 2), "-10")
        XCTAssertEqual(cleanNum(-0.001, decimals: 2), "")

        // decimals == 5 preserves up to 5 fractional digits and trims trailing zeros.
        XCTAssertEqual(cleanNum(0.09424, decimals: 5), "0.09424")
        XCTAssertEqual(cleanNum(0.09420, decimals: 5), "0.0942")
        XCTAssertEqual(cleanNum(Optional(0.09424), decimals: 5), "0.09424")
        XCTAssertEqual(cleanNum(10.0, decimals: 5), "10")
        XCTAssertEqual(cleanNum(-0.000001, decimals: 5), "")

        // decimals == 8 preserves up to 8 fractional digits and trims trailing zeros.
        XCTAssertEqual(cleanNum(0.00000005, decimals: 8), "0.00000005")
        XCTAssertEqual(cleanNum(0.12345678, decimals: 8), "0.12345678")
        XCTAssertEqual(cleanNum(0.12340000, decimals: 8), "0.1234")

        // Out-of-range decimals clamp to FundConfig.dollarDecimalsRange (0...8).
        XCTAssertEqual(cleanNum(10.4, decimals: -3), "10")
        XCTAssertEqual(cleanNum(0.123456789, decimals: 99), "0.12345679")
    }

    func testHighPrecisionTradingEditRoundTripPreservesDollarDecimals() throws {
        let config = FundConfig(fund_type: .stock, dollar_decimals: 5)
        let original = FundEntry(
            date: "2026-01-15",
            value: 12.34567,
            action: .BUY,
            amount: 0.09424,
            shares: 100,
            price: 0.0009424,
            dividend: 0.01234,
            expense: 0.00567,
            fund_size: 25.12345,
            margin_available: 100.00456,
            margin_borrowed: 5.00789,
            notes: "High precision edit"
        )
        let model = EntryFormModel.forEdit(
            entry: original,
            entryIndex: 0,
            fundId: "robinhood-doge",
            fundType: .stock,
            fundConfig: config
        )

        XCTAssertEqual(model.equity, "12.34567")
        XCTAssertEqual(model.amount, "0.09424")
        XCTAssertEqual(model.dividend, "0.01234")
        XCTAssertEqual(model.fee, "0.00567")
        XCTAssertEqual(model.fundSizeText, "25.12345")
        XCTAssertEqual(model.marginAvailable, "100.00456")
        XCTAssertEqual(model.marginBorrowed, "5.00789")

        let roundTrip = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(roundTrip.value, 12.34567, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.amount ?? 0, 0.09424, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.dividend ?? 0, 0.01234, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.expense ?? 0, 0.00567, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.fund_size ?? 0, 25.12345, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.margin_available ?? 0, 100.00456, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.margin_borrowed ?? 0, 5.00789, accuracy: 0.000001)
    }

    func testHighPrecisionCashEditAndLayoutSwitchPreserveDollarDecimals() throws {
        let config = FundConfig(fund_type: .cash, dollar_decimals: 5)
        // Post-action balance 1.23456 after withdrawing 0.09424 => pre-action balance 1.3288.
        let original = FundEntry(
            date: "2026-01-15",
            value: 1.23456,
            cash: 1.23456,
            action: .WITHDRAW,
            amount: 0.09424,
            expense: 0.00125,
            cash_interest: 0.00345
        )
        let model = EntryFormModel.forEdit(
            entry: original,
            entryIndex: 0,
            fundId: "robinhood-cash",
            fundType: .cash,
            fundConfig: config
        )

        XCTAssertEqual(model.equity, "1.3288")
        XCTAssertEqual(model.amount, "-0.09424")
        XCTAssertEqual(model.fee, "0.00125")
        XCTAssertEqual(model.cashInterest, "0.00345")

        let roundTrip = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(roundTrip.value, 1.23456, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.cash ?? -1, 1.23456, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.action, .WITHDRAW)
        XCTAssertEqual(roundTrip.amount ?? 0, 0.09424, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.expense ?? 0, 0.00125, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.cash_interest ?? 0, 0.00345, accuracy: 0.000001)

        // Switching Quick -> Guided on a negative cash formula preserves 5-decimal precision.
        model.amount = "0 - 0.09424"
        model.switchLayout(toQuick: false)
        XCTAssertEqual(model.action, .WITHDRAW)
        XCTAssertEqual(model.amount, "0.09424")
    }

    func testZeroDecimalImportedTieRoundTripPreservesRoundingPolicy() throws {
        // Imported/legacy trading entry with fractional .5 ties edited under dollar_decimals == 0
        // must match roundedCurrency (ties away from zero) rather than printf ties-to-even.
        let tradingConfig = FundConfig(fund_type: .stock, dollar_decimals: 0)
        let importedTrade = FundEntry(
            date: "2026-01-15",
            value: 10.5,
            action: .BUY,
            amount: 0.5,
            dividend: 0.5,
            expense: 10.5,
            fund_size: 100.5,
            margin_available: 20.5,
            margin_borrowed: 0.5
        )
        let tradeModel = EntryFormModel.forEdit(
            entry: importedTrade,
            entryIndex: 0,
            fundId: "robinhood-spy",
            fundType: .stock,
            fundConfig: tradingConfig
        )
        XCTAssertEqual(tradeModel.equity, "11")
        XCTAssertEqual(tradeModel.amount, "1")
        XCTAssertEqual(tradeModel.dividend, "1")
        XCTAssertEqual(tradeModel.fee, "11")
        XCTAssertEqual(tradeModel.fundSizeText, "101")
        XCTAssertEqual(tradeModel.marginAvailable, "21")
        XCTAssertEqual(tradeModel.marginBorrowed, "1")

        let savedTrade = try XCTUnwrap(tradeModel.buildEditedEntry())
        XCTAssertEqual(savedTrade.value, 11)
        XCTAssertEqual(savedTrade.amount, 1)
        XCTAssertEqual(savedTrade.dividend, 1)
        XCTAssertEqual(savedTrade.expense, 11)
        XCTAssertEqual(savedTrade.fund_size, 101)
        XCTAssertEqual(savedTrade.margin_available, 21)
        XCTAssertEqual(savedTrade.margin_borrowed, 1)

        // Signed negative valid HOLD amounts (-0.5, -10.5) display rounded away from zero (-1, -11).
        // Ordinary edits preserve the original deliberate amount; an explicit override rounds.
        for (rawAmount, expectedSeed, expectedSaved) in [(-0.5, "-1", -1.0), (-10.5, "-11", -11.0)] {
            let holdEntry = FundEntry(
                date: "2026-01-16",
                value: 10.5,
                action: .HOLD,
                amount: rawAmount
            )
            let holdModel = EntryFormModel.forEdit(
                entry: holdEntry,
                entryIndex: 1,
                fundId: "robinhood-spy",
                fundType: .stock,
                fundConfig: tradingConfig
            )
            XCTAssertEqual(holdModel.equity, "11")
            XCTAssertEqual(holdModel.amount, expectedSeed)

            let savedHold = try XCTUnwrap(holdModel.buildEditedEntry())
            XCTAssertEqual(savedHold.value, 11)
            XCTAssertEqual(savedHold.action, .HOLD)
            XCTAssertEqual(savedHold.amount, rawAmount)

            let overriddenHold = try XCTUnwrap(holdModel.buildEditedEntry(amountOverride: expectedSeed))
            XCTAssertEqual(overriddenHold.amount, expectedSaved)
        }

        // Imported/legacy cash fund entries at dollar_decimals == 0 with signed withdrawal ties (-0.5, -10.5)
        // and deposit tie (10.5) round consistently with cashBalanceEntry.
        let cashConfig = FundConfig(fund_type: .cash, dollar_decimals: 0)
        let smallWithdraw = FundEntry(
            date: "2026-01-17",
            value: 10.0,
            cash: 10.0,
            action: .WITHDRAW,
            amount: 0.5,
            expense: 0.5,
            cash_interest: 10.5
        )
        let smallWithdrawModel = EntryFormModel.forEdit(
            entry: smallWithdraw,
            entryIndex: 0,
            fundId: "robinhood-cash",
            fundType: .cash,
            fundConfig: cashConfig
        )
        XCTAssertEqual(smallWithdrawModel.equity, "11")
        XCTAssertEqual(smallWithdrawModel.amount, "-1")
        XCTAssertEqual(smallWithdrawModel.fee, "1")
        XCTAssertEqual(smallWithdrawModel.cashInterest, "11")

        let savedSmallWithdraw = try XCTUnwrap(smallWithdrawModel.buildEditedEntry())
        XCTAssertEqual(savedSmallWithdraw.value, 10)
        XCTAssertEqual(savedSmallWithdraw.cash, 10)
        XCTAssertEqual(savedSmallWithdraw.action, .WITHDRAW)
        XCTAssertEqual(savedSmallWithdraw.amount, 1)
        XCTAssertEqual(savedSmallWithdraw.expense, 1)
        XCTAssertEqual(savedSmallWithdraw.cash_interest, 11)

        let largerWithdraw = FundEntry(
            date: "2026-01-18",
            value: 20.0,
            cash: 20.0,
            action: .WITHDRAW,
            amount: 10.5
        )
        let largerWithdrawModel = EntryFormModel.forEdit(
            entry: largerWithdraw,
            entryIndex: 1,
            fundId: "robinhood-cash",
            fundType: .cash,
            fundConfig: cashConfig
        )
        XCTAssertEqual(largerWithdrawModel.equity, "31")
        XCTAssertEqual(largerWithdrawModel.amount, "-11")

        let savedLargerWithdraw = try XCTUnwrap(largerWithdrawModel.buildEditedEntry())
        XCTAssertEqual(savedLargerWithdraw.value, 20)
        XCTAssertEqual(savedLargerWithdraw.cash, 20)
        XCTAssertEqual(savedLargerWithdraw.action, .WITHDRAW)
        XCTAssertEqual(savedLargerWithdraw.amount, 11)

        let depositEntry = FundEntry(
            date: "2026-01-19",
            value: 20.5,
            cash: 20.5,
            action: .DEPOSIT,
            amount: 10.5
        )
        let depositModel = EntryFormModel.forEdit(
            entry: depositEntry,
            entryIndex: 2,
            fundId: "robinhood-cash",
            fundType: .cash,
            fundConfig: cashConfig
        )
        XCTAssertEqual(depositModel.equity, "10")
        XCTAssertEqual(depositModel.amount, "11")

        let savedDeposit = try XCTUnwrap(depositModel.buildEditedEntry())
        XCTAssertEqual(savedDeposit.value, 21)
        XCTAssertEqual(savedDeposit.cash, 21)
        XCTAssertEqual(savedDeposit.action, .DEPOSIT)
        XCTAssertEqual(savedDeposit.amount, 11)

        // Quick -> Guided layout switch on negative tie formulas at dollar_decimals == 0.
        depositModel.amount = "0 - 0.5"
        depositModel.switchLayout(toQuick: false)
        XCTAssertEqual(depositModel.action, .WITHDRAW)
        XCTAssertEqual(depositModel.amount, "1")

        depositModel.switchLayout(toQuick: true)
        depositModel.amount = "0 - 10.5"
        depositModel.switchLayout(toQuick: false)
        XCTAssertEqual(depositModel.action, .WITHDRAW)
        XCTAssertEqual(depositModel.amount, "11")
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

    func testCalcPriceEquityInCreateModeTriggersMarkEquityEditedAndRefreshesRecommendation() throws {
        let fund = stockFund()
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        model.date = parseISODate("2026-01-10")

        // Initial seeded equity (1000) yields a BUY recommendation.
        let initialRec = try XCTUnwrap(model.liveRecommendation)
        XCTAssertEqual(initialRec.action, .BUY)

        // Prior 10 shares * calculated price ($140) => equity $1400, which refreshes recommendation to SELL.
        model.action = .BUY
        model.amount = "280"
        model.shares = "2"
        model.calcPriceEquity()

        XCTAssertEqual(model.price, "140.00")
        XCTAssertEqual(model.equity, "1400.00")
        let updatedRec = try XCTUnwrap(model.liveRecommendation)
        XCTAssertEqual(updatedRec.action, .SELL)
    }

    func testCalcPriceEquityInEditModeUpdatesFieldsAndDirtyStateWithoutRecommendation() {
        let fund = stockFund()
        let editedEntry = FundEntry(
            date: "2026-01-10",
            value: 1000,
            action: .BUY,
            amount: 280,
            shares: 2,
            price: 100,
            fund_size: 1500
        )
        let model = EntryFormModel.forEdit(
            entry: editedEntry,
            entryIndex: fund.entries.count,
            fundId: fund.id,
            fundType: .stock,
            fundConfig: fund.config,
            existingEntries: fund.entries + [editedEntry],
            platform: fund.platform,
            ticker: fund.ticker
        )

        XCTAssertTrue(model.isEditing)
        XCTAssertNil(model.liveRecommendation)
        XCTAssertFalse(model.isDirty)
        XCTAssertTrue(model.canCalcPriceEquity)

        model.calcPriceEquity()

        XCTAssertEqual(model.price, "140.00")
        XCTAssertEqual(model.equity, "1400.00")
        XCTAssertTrue(model.isDirty, "Editing price/equity via calcPriceEquity must mark the form dirty")
        XCTAssertNil(model.liveRecommendation, "Edit mode must not compute live recommendations on calcPriceEquity")
    }

    // MARK: - Derivatives Entry Form Mode

    private func derivativesFund(entries: [FundEntry] = []) -> FundData {
        let config = FundConfig(
            fund_type: .derivatives,
            status: .active,
            cash_apy: 0.05,
            manage_cash: true,
            margin_enabled: true,
            accumulate: false
        )
        return FundData(platform: "coinbase", ticker: "btc-perp", config: config, entries: entries)
    }

    func testDerivativesCreateDefaultsToQuickWithNoRecommendation() {
        let fund = derivativesFund(entries: [
            FundEntry(date: "2026-01-01", value: 0, action: .DEPOSIT, amount: 5000, margin_available: 4000, margin_borrowed: 250)
        ])
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)

        XCTAssertTrue(model.isDerivatives)
        XCTAssertFalse(model.isCash)
        XCTAssertEqual(model.layout, .quick)
        XCTAssertEqual(model.action, .BUY)
        XCTAssertTrue(model.isDerivativesTradeAction)
        XCTAssertNil(model.liveRecommendation)
        XCTAssertEqual(model.marginAvailable, "4000.00")
        XCTAssertEqual(model.marginBorrowed, "250.00")
        XCTAssertFalse(model.isDirty)

        // Layout switching is a no-op for derivatives.
        model.switchLayout(toQuick: false)
        XCTAssertEqual(model.layout, .quick)

        model.refreshLiveRecommendation(applyToFields: true)
        XCTAssertNil(model.liveRecommendation)

        XCTAssertEqual(
            EntryFormModel.derivativesActions,
            [.BUY, .SELL, .DEPOSIT, .WITHDRAW, .FUNDING, .INTEREST, .REBATE, .FEE]
        )
    }

    func testDerivativesCreateBuyAndSellPopulateContractsPriceAmountAndFee() throws {
        let fund = derivativesFund()
        let buyModel = EntryFormModel.forCreate(fund: fund)
        buyModel.date = parseISODate("2026-02-01")
        buyModel.action = .BUY
        buyModel.contracts = "2.5"
        buyModel.price = "40000.5"
        buyModel.amount = "100001.25"
        buyModel.fee = "12.50"
        buyModel.deposit = "500"      // Hidden stock field must be ignored
        buyModel.withdrawal = "100"   // Hidden stock field must be ignored
        buyModel.notes = "Long BTC"

        XCTAssertTrue(buyModel.isDirty)
        XCTAssertTrue(buyModel.canSave)

        let buyEntry = try XCTUnwrap(buyModel.buildNewEntry())
        XCTAssertEqual(buyEntry.action, .BUY)
        XCTAssertEqual(buyEntry.contracts ?? 0, 2.5, accuracy: 0.0001)
        XCTAssertEqual(buyEntry.price ?? 0, 40000.5, accuracy: 0.0001)
        XCTAssertEqual(buyEntry.amount ?? 0, 100001.25, accuracy: 0.001)
        XCTAssertEqual(buyEntry.fee ?? 0, 12.50, accuracy: 0.001)
        XCTAssertNil(buyEntry.expense, "Derivatives fee must write to entry.fee, not entry.expense")
        XCTAssertNil(buyEntry.shares)
        XCTAssertNil(buyEntry.fund_size, "Derivatives must not invoke stock computeFundSizeForEntry")
        XCTAssertEqual(buyEntry.notes, "Long BTC", "Derivatives must not append Deposit/Withdrawal notes")

        let sellModel = EntryFormModel.forCreate(fund: derivativesFund(entries: [buyEntry]))
        sellModel.date = parseISODate("2026-02-05")
        sellModel.action = .SELL
        sellModel.contracts = "1.5"
        sellModel.price = "42000"
        sellModel.amount = "63000"
        sellModel.fee = "7.50"

        let sellEntry = try XCTUnwrap(sellModel.buildNewEntry())
        XCTAssertEqual(sellEntry.action, .SELL)
        XCTAssertEqual(sellEntry.contracts ?? 0, 1.5, accuracy: 0.0001)
        XCTAssertEqual(sellEntry.price ?? 0, 42000, accuracy: 0.0001)
        XCTAssertEqual(sellEntry.amount ?? 0, 63000, accuracy: 0.001)
        XCTAssertEqual(sellEntry.fee ?? 0, 7.50, accuracy: 0.001)
        XCTAssertNil(sellEntry.expense)

        // Verify DerivativesAccumulator reflects saved contracts, price, and fees immediately.
        var acc = DerivativesAccumulator()
        acc.apply(FundEntry(date: "2026-01-31", value: 0, action: .DEPOSIT, amount: 50000))
        acc.apply(buyEntry)
        acc.apply(sellEntry)
        XCTAssertEqual(acc.position, 1.0, accuracy: 0.0001)
        XCTAssertEqual(acc.cumFees, 20.0, accuracy: 0.001)
        XCTAssertEqual(acc.lastTradePrice, 42000, accuracy: 0.001)
    }

    func testDerivativesNonTradeActionsPreserveSignedAmountsAndUpdateAccumulator() throws {
        let fund = derivativesFund()
        let cases: [(FundAction, String, Double)] = [
            (.DEPOSIT, "10000", 10000),
            (.WITHDRAW, "1500", 1500),
            (.FUNDING, "-45.25", -45.25),
            (.INTEREST, "12.50", 12.50),
            (.REBATE, "-3.10", -3.10),
            (.FEE, "8.00", 8.00),
        ]

        var acc = DerivativesAccumulator()
        for (index, (action, amountText, expectedAmount)) in cases.enumerated() {
            let model = EntryFormModel.forCreate(fund: fund)
            model.date = parseISODate(String(format: "2026-02-%02d", index + 1))
            model.action = action
            model.amount = amountText
            // Stale trade values must not be written for non-trade actions.
            model.contracts = "5"
            model.price = "50000"
            model.fee = "9.99"

            XCTAssertFalse(model.isDerivativesTradeAction)
            XCTAssertTrue(model.canSave)

            let entry = try XCTUnwrap(model.buildNewEntry())
            XCTAssertEqual(entry.action, action)
            XCTAssertEqual(entry.amount ?? 0, expectedAmount, accuracy: 0.001)
            XCTAssertNil(entry.contracts)
            XCTAssertNil(entry.price)
            XCTAssertNil(entry.fee)
            XCTAssertNil(entry.expense)
            acc.apply(entry)
        }

        XCTAssertEqual(acc.cumFunding, -45.25, accuracy: 0.001)
        XCTAssertEqual(acc.cumInterest, 12.50, accuracy: 0.001)
        XCTAssertEqual(acc.cumRebates, -3.10, accuracy: 0.001)
        XCTAssertEqual(acc.cumFees, 8.00, accuracy: 0.001)
        // 10000 - 1500 - 45.25 + 12.50 - 3.10 - 8.00 = 8456.15
        XCTAssertEqual(acc.marginBalance, 8456.15, accuracy: 0.001)
    }

    func testDerivativesEditRoundTripsFieldsAndLeavesExpenseUnchanged() throws {
        let original = FundEntry(
            date: "2026-02-10",
            value: 0,
            cash: 9500.25,
            action: .BUY,
            amount: 40000,
            price: 40000,
            expense: 99.00,
            margin_available: 3200.50,
            margin_borrowed: 150.00,
            notes: "Initial fill",
            contracts: 1.25,
            liquidation_price: 28500.75,
            unrealized_pnl: -120.40,
            margin_locked: 4000.00,
            fee: 14.25
        )
        let model = EntryFormModel.forEdit(
            entry: original,
            entryIndex: 0,
            fundId: "coinbase-btc-perp",
            fundType: .derivatives,
            fundConfig: FundConfig(fund_type: .derivatives, margin_enabled: true)
        )

        XCTAssertTrue(model.isDerivatives)
        XCTAssertFalse(model.isDirty)
        XCTAssertEqual(model.action, .BUY)
        XCTAssertEqual(model.contracts, "1.25")
        XCTAssertEqual(model.price, "40000")
        XCTAssertEqual(model.amount, "40000")
        XCTAssertEqual(model.fee, "14.25")
        XCTAssertEqual(model.cashOverride, "9500.25")
        XCTAssertEqual(model.unrealizedPnl, "-120.40")
        XCTAssertEqual(model.marginLocked, "4000")
        XCTAssertEqual(model.liquidationPrice, "28500.75")
        XCTAssertEqual(model.marginAvailable, "3200.50")
        XCTAssertEqual(model.marginBorrowed, "150")
        XCTAssertEqual(model.notes, "Initial fill")

        // Modify fields and verify dirty tracking + save.
        model.contracts = "1.5"
        model.fee = "16.00"
        model.unrealizedPnl = "250.50"
        XCTAssertTrue(model.isDirty)

        let edited = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(edited.action, .BUY)
        XCTAssertEqual(edited.contracts ?? 0, 1.5, accuracy: 0.0001)
        XCTAssertEqual(edited.price ?? 0, 40000, accuracy: 0.0001)
        XCTAssertEqual(edited.amount ?? 0, 40000, accuracy: 0.001)
        XCTAssertEqual(edited.fee ?? 0, 16.00, accuracy: 0.001)
        XCTAssertEqual(edited.expense ?? 0, 99.00, accuracy: 0.001, "Editing derivatives must leave entry.expense unchanged")
        XCTAssertEqual(edited.cash ?? 0, 9500.25, accuracy: 0.001)
        XCTAssertEqual(edited.unrealized_pnl ?? 0, 250.50, accuracy: 0.001)
        XCTAssertEqual(edited.margin_locked ?? 0, 4000.00, accuracy: 0.001)
        XCTAssertEqual(edited.liquidation_price ?? 0, 28500.75, accuracy: 0.0001)
        XCTAssertEqual(edited.margin_available ?? 0, 3200.50, accuracy: 0.001)
        XCTAssertEqual(edited.margin_borrowed ?? 0, 150.00, accuracy: 0.001)
        XCTAssertEqual(edited.notes, "Initial fill")
    }

    func testDerivativesActionSwitchingAndValidation() throws {
        let original = FundEntry(
            date: "2026-02-10",
            value: 0,
            action: .BUY,
            amount: 1000,
            price: 500,
            contracts: 2,
            fee: 3.50
        )
        let model = EntryFormModel.forEdit(
            entry: original,
            entryIndex: 0,
            fundId: "coinbase-btc-perp",
            fundType: .derivatives,
            fundConfig: FundConfig(fund_type: .derivatives, margin_enabled: true)
        )

        // Invalid contracts blocks Save while action is BUY.
        model.contracts = "bad"
        XCTAssertFalse(model.canSave)

        // Switching to a non-trade action deactivates contracts/price/fee so hidden invalid input does not block Save.
        model.action = .FUNDING
        model.amount = "-12.75"
        XCTAssertFalse(model.isDerivativesTradeAction)
        XCTAssertTrue(model.canSave)

        let switched = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(switched.action, .FUNDING)
        XCTAssertEqual(switched.amount ?? 0, -12.75, accuracy: 0.001)
        XCTAssertNil(switched.contracts)
        XCTAssertNil(switched.price)
        XCTAssertNil(switched.fee)

        // Switching back to SELL re-activates trade validation (bad contracts and negative amount from FUNDING).
        model.action = .SELL
        XCTAssertTrue(model.isDerivativesTradeAction)
        XCTAssertFalse(model.canSave)

        model.contracts = "2"
        XCTAssertFalse(model.canSave, "Negative amount from FUNDING must block SELL")
        model.amount = "1000"
        XCTAssertTrue(model.canSave)

        // Invalid optional override fields surface in invalidOptionalFieldNames and block Save.
        model.liquidationPrice = "not-a-number"
        model.unrealizedPnl = "oops"
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.invalidOptionalFieldNames, ["Unrealized P&L ($)", "Liquidation Price ($)"])
        XCTAssertNotNil(model.collapsedOptionalValidationMessage)
    }

    func testDerivativesActionSpecificValidationBlocksEmptyAndInvalidValues() throws {
        let fund = derivativesFund()
        let model = EntryFormModel.forCreate(fund: fund)

        // Default empty BUY must not be saveable.
        XCTAssertEqual(model.action, .BUY)
        XCTAssertFalse(model.canSave)
        XCTAssertNotNil(model.derivativesValidationError)
        XCTAssertNil(model.buildNewEntry())

        // BUY/SELL require positive contracts, price, and amount, and non-negative optional fee.
        for tradeAction in [FundAction.BUY, .SELL] {
            model.action = tradeAction
            model.contracts = "1"
            model.price = "50000"
            model.amount = ""
            model.fee = ""
            XCTAssertFalse(model.canSave)
            XCTAssertNil(model.buildNewEntry())

            model.amount = "0"
            XCTAssertFalse(model.canSave)

            model.amount = "-100"
            XCTAssertFalse(model.canSave)

            model.amount = "50000"
            model.contracts = "0"
            XCTAssertFalse(model.canSave)

            model.contracts = "-1"
            XCTAssertFalse(model.canSave)

            model.contracts = "1"
            model.price = "0"
            XCTAssertFalse(model.canSave)

            model.price = "-100"
            XCTAssertFalse(model.canSave)

            model.price = "50000"
            model.fee = "-2"
            XCTAssertFalse(model.canSave)

            model.fee = "0"
            XCTAssertTrue(model.canSave)
            let saved = try XCTUnwrap(model.buildNewEntry())
            XCTAssertEqual(saved.action, tradeAction)
            XCTAssertEqual(saved.fee, 0)
        }

        // DEPOSIT/WITHDRAW/FEE require a positive amount.
        for positiveAction in [FundAction.DEPOSIT, .WITHDRAW, .FEE] {
            model.action = positiveAction
            model.amount = ""
            XCTAssertFalse(model.canSave)
            XCTAssertNil(model.buildNewEntry())

            model.amount = "0"
            XCTAssertFalse(model.canSave)

            model.amount = "-25"
            XCTAssertFalse(model.canSave)

            model.amount = "25"
            XCTAssertTrue(model.canSave)
            XCTAssertNotNil(model.buildNewEntry())
        }

        // FUNDING/INTEREST/REBATE require a non-zero signed amount.
        for signedAction in [FundAction.FUNDING, .INTEREST, .REBATE] {
            model.action = signedAction
            model.amount = ""
            XCTAssertFalse(model.canSave)
            XCTAssertNil(model.buildNewEntry())

            model.amount = "0"
            XCTAssertFalse(model.canSave)
            XCTAssertNil(model.buildNewEntry())

            model.amount = "-10.50"
            XCTAssertTrue(model.canSave)
            XCTAssertEqual(model.buildNewEntry()?.amount, -10.50)

            model.amount = "10.50"
            XCTAssertTrue(model.canSave)
            XCTAssertEqual(model.buildNewEntry()?.amount, 10.50)
        }

        // Edit mode also rejects invalid required fields.
        let original = FundEntry(date: "2026-02-10", value: 0, action: .BUY, amount: 1000, price: 500, contracts: 2)
        let editModel = EntryFormModel.forEdit(
            entry: original,
            entryIndex: 0,
            fundId: "coinbase-btc-perp",
            fundType: .derivatives,
            fundConfig: FundConfig(fund_type: .derivatives, margin_enabled: true)
        )
        editModel.contracts = ""
        XCTAssertFalse(editModel.canSave)
        XCTAssertNil(editModel.buildEditedEntry())
    }

    func testDerivativesExplicitZeroOverridesCreateEditAndNoteOnlyPreservation() throws {
        // 1. Create a closing/liquidation SELL with explicit zero overrides and blank liquidationPrice.
        let fund = derivativesFund()
        let createModel = EntryFormModel.forCreate(fund: fund)
        createModel.date = parseISODate("2026-02-20")
        createModel.action = .SELL
        createModel.contracts = "1"
        createModel.price = "35000"
        createModel.amount = "35000"
        createModel.fee = "0"
        createModel.cashOverride = "0"
        createModel.unrealizedPnl = "0"
        createModel.marginLocked = "0"
        createModel.liquidationPrice = ""
        createModel.marginAvailable = "0"
        createModel.marginBorrowed = "0"
        createModel.notes = "Liquidation reset"

        XCTAssertTrue(createModel.canSave)
        let created = try XCTUnwrap(createModel.buildNewEntry())
        XCTAssertEqual(created.cash, 0, "Explicit zero cash override must not collapse to nil")
        XCTAssertEqual(created.unrealized_pnl, 0, "Explicit zero uPnL override must not collapse to nil")
        XCTAssertEqual(created.margin_locked, 0, "Explicit zero margin_locked must not collapse to nil")
        XCTAssertEqual(created.margin_available, 0, "Explicit zero margin_available must not collapse to nil")
        XCTAssertEqual(created.margin_borrowed, 0, "Explicit zero margin_borrowed must not collapse to nil")
        XCTAssertEqual(created.fee, 0, "Explicit zero fee must not collapse to nil")
        XCTAssertNil(created.liquidation_price, "Blank liquidationPrice must stay nil")

        // Verify DerivativesAccumulator honors explicit zero cash & uPnL rather than falling back.
        var acc = DerivativesAccumulator()
        acc.apply(FundEntry(date: "2026-02-01", value: 0, action: .DEPOSIT, amount: 10000))
        acc.apply(FundEntry(date: "2026-02-02", value: 0, action: .BUY, amount: 40000, price: 40000, contracts: 2))
        acc.apply(created)
        XCTAssertEqual(acc.effectiveMarginBalance, 0, accuracy: 0.001)
        XCTAssertEqual(acc.unrealized, 0, accuracy: 0.001)

        // 2. Edit seeding preserves explicit zero as "0" and nil as "".
        var entryWithExpense = created
        entryWithExpense.expense = 42.0
        let editModel = EntryFormModel.forEdit(
            entry: entryWithExpense,
            entryIndex: 0,
            fundId: "coinbase-btc-perp",
            fundType: .derivatives,
            fundConfig: FundConfig(fund_type: .derivatives, margin_enabled: true)
        )
        XCTAssertEqual(editModel.cashOverride, "0")
        XCTAssertEqual(editModel.unrealizedPnl, "0")
        XCTAssertEqual(editModel.marginLocked, "0")
        XCTAssertEqual(editModel.marginAvailable, "0")
        XCTAssertEqual(editModel.marginBorrowed, "0")
        XCTAssertEqual(editModel.fee, "0")
        XCTAssertEqual(editModel.liquidationPrice, "")
        XCTAssertFalse(editModel.isDirty)

        // 3. Note-only edit preserves all observed zero fields and untouched fields.
        editModel.notes = "Liquidation reset confirmed"
        XCTAssertTrue(editModel.isDirty)
        let noteOnlyEdited = try XCTUnwrap(editModel.buildEditedEntry())
        XCTAssertEqual(noteOnlyEdited.notes, "Liquidation reset confirmed")
        XCTAssertEqual(noteOnlyEdited.cash, 0)
        XCTAssertEqual(noteOnlyEdited.unrealized_pnl, 0)
        XCTAssertEqual(noteOnlyEdited.margin_locked, 0)
        XCTAssertEqual(noteOnlyEdited.margin_available, 0)
        XCTAssertEqual(noteOnlyEdited.margin_borrowed, 0)
        XCTAssertEqual(noteOnlyEdited.fee, 0)
        XCTAssertNil(noteOnlyEdited.liquidation_price)
        XCTAssertEqual(noteOnlyEdited.expense, 42.0)

        // 4. Clearing a zero field to blank turns only that field into nil.
        editModel.cashOverride = ""
        editModel.unrealizedPnl = ""
        let clearedEdited = try XCTUnwrap(editModel.buildEditedEntry())
        XCTAssertNil(clearedEdited.cash)
        XCTAssertNil(clearedEdited.unrealized_pnl)
        XCTAssertEqual(clearedEdited.margin_locked, 0)
        XCTAssertEqual(clearedEdited.margin_available, 0)
        XCTAssertEqual(clearedEdited.margin_borrowed, 0)
    }

    func testDerivativesSignedFundingInterestRebateCreateAndEdit() throws {
        let fund = derivativesFund()
        let signedCases: [(FundAction, String, Double, String, Double)] = [
            (.FUNDING, "-18.75", -18.75, "22.50", 22.50),
            (.INTEREST, "9.40", 9.40, "-4.15", -4.15),
            (.REBATE, "-2.25", -2.25, "6.80", 6.80),
        ]

        var acc = DerivativesAccumulator()
        acc.apply(FundEntry(date: "2026-02-01", value: 0, action: .DEPOSIT, amount: 1000))

        for (index, (action, createText, expectedCreate, editText, expectedEdit)) in signedCases.enumerated() {
            let createModel = EntryFormModel.forCreate(fund: fund)
            createModel.date = parseISODate(String(format: "2026-02-%02d", index + 2))
            createModel.action = action
            createModel.amount = createText

            XCTAssertTrue(createModel.canSave)
            let created = try XCTUnwrap(createModel.buildNewEntry())
            XCTAssertEqual(created.action, action)
            XCTAssertEqual(created.amount ?? 0, expectedCreate, accuracy: 0.001)

            // Round-trip through edit: verify seeded signed text and flipping sign on edit.
            let editModel = EntryFormModel.forEdit(
                entry: created,
                entryIndex: index,
                fundId: "coinbase-btc-perp",
                fundType: .derivatives,
                fundConfig: FundConfig(fund_type: .derivatives, margin_enabled: true)
            )
            XCTAssertEqual(editModel.amount, createText)
            XCTAssertTrue(editModel.canSave)

            let unchanged = try XCTUnwrap(editModel.buildEditedEntry())
            XCTAssertEqual(unchanged.amount ?? 0, expectedCreate, accuracy: 0.001)

            editModel.amount = editText
            XCTAssertTrue(editModel.canSave)
            let flipped = try XCTUnwrap(editModel.buildEditedEntry())
            XCTAssertEqual(flipped.amount ?? 0, expectedEdit, accuracy: 0.001)
            acc.apply(flipped)
        }

        XCTAssertEqual(acc.cumFunding, 22.50, accuracy: 0.001)
        XCTAssertEqual(acc.cumInterest, -4.15, accuracy: 0.001)
        XCTAssertEqual(acc.cumRebates, 6.80, accuracy: 0.001)
        // 1000 + 22.50 - 4.15 + 6.80 = 1025.15
        XCTAssertEqual(acc.marginBalance, 1025.15, accuracy: 0.001)
    }

    func testDerivativesLegacyNilAndHoldSnapshotsAllowNoteOnlyEditsAndRequireFieldsOnActionChange() throws {
        for originalAction: FundAction? in [nil, .HOLD] {
            let snapshot = FundEntry(
                date: "2026-02-15",
                value: 0,
                cash: 4250.50,
                action: originalAction,
                notes: "Daily mark",
                liquidation_price: 29000,
                unrealized_pnl: -85.25,
                margin_locked: 1500
            )
            let model = EntryFormModel.forEdit(
                entry: snapshot,
                entryIndex: 0,
                fundId: "coinbase-btc-perp",
                fundType: .derivatives,
                fundConfig: FundConfig(fund_type: .derivatives, margin_enabled: true)
            )

            XCTAssertEqual(model.action, .HOLD, "Legacy nil/HOLD snapshots must not be remapped to BUY")
            XCTAssertTrue(model.derivativesPickerActions.contains(.HOLD))
            XCTAssertFalse(model.isDerivativesTradeAction)
            XCTAssertTrue(model.canSave)
            XCTAssertNil(model.derivativesValidationError)
            XCTAssertFalse(model.isDirty)

            // Note-only edit preserves original nil vs HOLD action and all snapshot fields.
            model.notes = "Daily mark verified"
            XCTAssertTrue(model.isDirty)
            XCTAssertTrue(model.canSave)
            let noteEdited = try XCTUnwrap(model.buildEditedEntry())
            XCTAssertEqual(noteEdited.action, originalAction)
            XCTAssertNil(noteEdited.amount)
            XCTAssertNil(noteEdited.contracts)
            XCTAssertNil(noteEdited.price)
            XCTAssertEqual(noteEdited.cash ?? 0, 4250.50, accuracy: 0.001)
            XCTAssertEqual(noteEdited.unrealized_pnl ?? 0, -85.25, accuracy: 0.001)
            XCTAssertEqual(noteEdited.margin_locked ?? 0, 1500, accuracy: 0.001)
            XCTAssertEqual(noteEdited.liquidation_price ?? 0, 29000, accuracy: 0.001)
            XCTAssertEqual(noteEdited.notes, "Daily mark verified")

            // Switching to BUY enforces required trade fields.
            model.action = .BUY
            XCTAssertTrue(model.isDerivativesTradeAction)
            XCTAssertFalse(model.canSave)
            XCTAssertNotNil(model.derivativesValidationError)
            XCTAssertNil(model.buildEditedEntry())

            model.contracts = "1"
            model.price = "41000"
            model.amount = "41000"
            XCTAssertTrue(model.canSave)
            let promoted = try XCTUnwrap(model.buildEditedEntry())
            XCTAssertEqual(promoted.action, .BUY)
            XCTAssertEqual(promoted.contracts, 1)
            XCTAssertEqual(promoted.price, 41000)
            XCTAssertEqual(promoted.amount, 41000)
        }
    }

    func testDerivativesLegacyBuyWithoutPriceAllowsNoteOnlyEditWithoutInventingPrice() throws {
        let legacyBuy = FundEntry(
            date: "2026-02-12",
            value: 0,
            action: .BUY,
            amount: 20000,
            price: nil,
            notes: "Imported fill",
            contracts: 0.5,
            fee: 5.0
        )
        let model = EntryFormModel.forEdit(
            entry: legacyBuy,
            entryIndex: 0,
            fundId: "coinbase-btc-perp",
            fundType: .derivatives,
            fundConfig: FundConfig(fund_type: .derivatives, margin_enabled: true)
        )

        XCTAssertEqual(model.action, .BUY)
        XCTAssertEqual(model.contracts, "0.5")
        XCTAssertEqual(model.price, "")
        XCTAssertEqual(model.amount, "20000")
        XCTAssertTrue(model.canSave)
        XCTAssertNil(model.derivativesValidationError)

        // Note-only edit succeeds and keeps price nil (allowing engine lastTradePrice fallback).
        model.notes = "Imported fill checked"
        XCTAssertTrue(model.canSave)
        let edited = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(edited.action, .BUY)
        XCTAssertEqual(edited.contracts ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(edited.amount ?? 0, 20000, accuracy: 0.001)
        XCTAssertNil(edited.price)
        XCTAssertEqual(edited.fee ?? 0, 5.0, accuracy: 0.001)
        XCTAssertEqual(edited.notes, "Imported fill checked")

        // Changing action to SELL enforces required price on the changed trade action.
        model.action = .SELL
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.buildEditedEntry())
        model.price = "40000"
        XCTAssertTrue(model.canSave)
        let switched = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(switched.action, .SELL)
        XCTAssertEqual(switched.price ?? 0, 40000, accuracy: 0.001)
    }

    func testDerivativesDollarDecimalsZeroPreservesCentsOnSignedAndCashNoteOnlyEdits() throws {
        let dd0Config = FundConfig(fund_type: .derivatives, margin_enabled: true, dollar_decimals: 0)
        let original = FundEntry(
            date: "2026-02-18",
            value: 0,
            cash: 0.49,
            action: .FUNDING,
            amount: -0.49,
            notes: "Small funding"
        )
        let model = EntryFormModel.forEdit(
            entry: original,
            entryIndex: 0,
            fundId: "coinbase-btc-perp",
            fundType: .derivatives,
            fundConfig: dd0Config
        )

        XCTAssertEqual(model.amount, "-0.49")
        XCTAssertEqual(model.cashOverride, "0.49")
        XCTAssertFalse(model.isDirty)
        XCTAssertTrue(model.canSave)
        XCTAssertNil(model.derivativesValidationError)

        // Note-only edit must save and preserve exact persisted cents without rounding to 0.
        model.notes = "Small funding verified"
        XCTAssertTrue(model.isDirty)
        XCTAssertTrue(model.canSave)
        let edited = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(edited.action, .FUNDING)
        XCTAssertEqual(edited.amount ?? 0, -0.49, accuracy: 0.0001)
        XCTAssertEqual(edited.cash ?? 0, 0.49, accuracy: 0.0001)
        XCTAssertEqual(edited.notes, "Small funding verified")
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

        // Derivatives funds use a dedicated entry form mode without live DCA recommendations.
        let derivativesModel = EntryFormModel.forCreate(fund: derivatives, startInQuickLayout: true)
        XCTAssertNil(derivativesModel.cachedBaseFundStateDate, "derivatives should not compute cached DCA state")
        XCTAssertNil(derivativesModel.liveRecommendation, "derivatives should not produce live DCA recommendations")
        derivativesModel.equity = "1050"
        derivativesModel.markEquityEdited()
        XCTAssertNil(derivativesModel.cachedBaseFundStateDate)
        XCTAssertNil(derivativesModel.liveRecommendation)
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

    // MARK: - Non-Negative Trade Amounts and Equity

    func testQuickTradingRejectsNegativeEquityAndAmountIncludingFormulas() throws {
        let fund = stockFund()
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        model.action = .BUY
        model.equity = "1000"
        model.amount = "150"
        XCTAssertTrue(model.canSave)
        XCTAssertNil(model.equityValidationError)
        XCTAssertNil(model.tradeAmountValidationError)

        // Negative plain trade amount
        model.amount = "-50"
        XCTAssertFalse(model.numbersAreValid)
        XCTAssertFalse(model.canSave)
        XCTAssertNotNil(model.tradeAmountValidationError)
        XCTAssertNil(model.buildNewEntry())

        // Negative formula trade amount
        model.amount = "=100-250"
        XCTAssertFalse(model.numbersAreValid)
        XCTAssertFalse(model.canSave)
        XCTAssertNotNil(model.tradeAmountValidationError)
        XCTAssertNil(model.buildNewEntry())

        // Negative equity (plain and formula)
        model.amount = "150"
        model.equity = "-10"
        XCTAssertFalse(model.canSave)
        XCTAssertNotNil(model.equityValidationError)
        XCTAssertNil(model.buildNewEntry())

        model.equity = "=10-50"
        XCTAssertFalse(model.canSave)
        XCTAssertNotNil(model.equityValidationError)
        XCTAssertNil(model.buildNewEntry())

        // Valid zero equity and positive amount saves cleanly
        model.equity = "0"
        model.amount = "150"
        XCTAssertTrue(model.canSave)
        let entry = try XCTUnwrap(model.buildNewEntry())
        XCTAssertEqual(entry.value, 0)
        XCTAssertEqual(entry.amount, 150)
    }

    func testTradingHoldIgnoresDisabledNegativeAmountText() throws {
        let fund = stockFund()
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        model.equity = "1000"
        model.action = .BUY
        model.amount = "-150"
        XCTAssertFalse(model.canSave)

        // Switching to HOLD disables Amount ($) so stale negative text must not block Save.
        model.action = .HOLD
        XCTAssertNil(model.tradeAmountValidationError)
        XCTAssertTrue(model.numbersAreValid)
        XCTAssertTrue(model.canSave)
        let entry = try XCTUnwrap(model.buildNewEntry())
        XCTAssertEqual(entry.action, .HOLD)
        XCTAssertNil(entry.amount)

        // Same behavior in Guided Step 2 and Step 3 preview sync.
        let guided = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
        guided.equity = "1000"
        guided.advanceGuidedStep()
        guided.action = .HOLD
        guided.amount = "=10-50"
        XCTAssertTrue(guided.canAdvanceFromStep2)
        XCTAssertTrue(guided.currentStepNumbersValid)
        XCTAssertNil(guided.step2AmountValidationError)
        guided.advanceGuidedStep()
        XCTAssertEqual(guided.equityAfter, "1000.00")
        XCTAssertTrue(guided.canSave)
    }

    func testGuidedTradingStep2AndStep3RejectNegativeAmountsAndAlignPreview() {
        let fund = stockFund()
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
        model.equity = "1000"
        model.advanceGuidedStep()
        XCTAssertEqual(model.step, 2)

        model.action = .BUY
        model.amount = "-100"
        XCTAssertFalse(model.canAdvanceFromStep2)
        XCTAssertFalse(model.currentStepNumbersValid)
        XCTAssertNotNil(model.step2AmountValidationError)

        model.amount = "=10-50"
        XCTAssertFalse(model.canAdvanceFromStep2)
        XCTAssertFalse(model.currentStepNumbersValid)
        XCTAssertNotNil(model.step2AmountValidationError)

        // Step 3 preview must not mask negative trading amounts with abs().
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "")
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.buildNewEntry())

        // Valid positive amount restores preview and allows advancing/saving.
        model.amount = "150"
        XCTAssertTrue(model.canAdvanceFromStep2)
        XCTAssertTrue(model.currentStepNumbersValid)
        XCTAssertNil(model.step2AmountValidationError)
        model.advanceGuidedStep()
        XCTAssertEqual(model.step, 3)
        XCTAssertEqual(model.equityAfter, "1150.00")
        XCTAssertTrue(model.canSave)

        // Negative equity before or equity after on Step 3 clears preview and blocks Save.
        model.equity = "-100"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "")
        XCTAssertNotNil(model.equityValidationError)
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.buildNewEntry())

        model.equity = "1000"
        model.syncEquityAfterFromAmountAndBefore()
        XCTAssertEqual(model.equityAfter, "1150.00")
        model.equityAfter = "-25"
        XCTAssertNotNil(model.equityAfterValidationError)
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.buildNewEntry())
    }

    func testEditModeRejectsLegacyAndEditedNegativeTradingValues() throws {
        // Legacy entry with negative equity disables Save with inline error.
        let legacyNegativeEquity = FundEntry(date: "2026-01-10", value: -250, action: .BUY, amount: 100)
        let legacyEquityModel = EntryFormModel.forEdit(
            entry: legacyNegativeEquity,
            entryIndex: 0,
            fundId: "robinhood-tqqq",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        XCTAssertNotNil(legacyEquityModel.equityValidationError)
        XCTAssertFalse(legacyEquityModel.canSave)
        XCTAssertNil(legacyEquityModel.buildEditedEntry())

        // Fixing equity re-enables Save and persists non-negative value.
        legacyEquityModel.equity = "250"
        XCTAssertNil(legacyEquityModel.equityValidationError)
        XCTAssertTrue(legacyEquityModel.canSave)
        let fixedEquity = try XCTUnwrap(legacyEquityModel.buildEditedEntry())
        XCTAssertEqual(fixedEquity.value, 250)
        XCTAssertEqual(fixedEquity.amount, 100)

        // Legacy entry with negative trade amount disables Save and rejects negative amountOverride.
        let legacyNegativeAmount = FundEntry(date: "2026-01-10", value: 1000, action: .SELL, amount: -75)
        let legacyAmountModel = EntryFormModel.forEdit(
            entry: legacyNegativeAmount,
            entryIndex: 0,
            fundId: "robinhood-tqqq",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        XCTAssertNotNil(legacyAmountModel.tradeAmountValidationError)
        XCTAssertFalse(legacyAmountModel.canSave)
        XCTAssertNil(legacyAmountModel.buildEditedEntry())

        legacyAmountModel.amount = "75"
        XCTAssertTrue(legacyAmountModel.canSave)
        XCTAssertNil(legacyAmountModel.buildEditedEntry(amountOverride: "=10-50"))
        let fixedAmount = try XCTUnwrap(legacyAmountModel.buildEditedEntry())
        XCTAssertEqual(fixedAmount.amount, 75)
    }

    func testEditNoteOnlyOnHoldPreservesDeliberateNegativeAmount() throws {
        let holdWithNegativeAmount = FundEntry(
            date: "2026-01-10",
            value: 1000,
            action: .HOLD,
            amount: -150,
            notes: "Original note"
        )
        let model = EntryFormModel.forEdit(
            entry: holdWithNegativeAmount,
            entryIndex: 0,
            fundId: "robinhood-tqqq",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )

        // Note-only edit on an existing HOLD preserves its deliberate signed negative amount.
        model.notes = "Updated note"
        XCTAssertNil(model.tradeAmountValidationError)
        XCTAssertTrue(model.canSave)
        let saved = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(saved.action, .HOLD)
        XCTAssertEqual(saved.amount, -150)
        XCTAssertEqual(saved.notes, "Updated note")

        // Explicit amountOverride with HOLD also retains signed semantics.
        let savedWithOverride = try XCTUnwrap(
            model.buildEditedEntry(amountOverride: model.amount, notesOverride: "Override note")
        )
        XCTAssertEqual(savedWithOverride.action, .HOLD)
        XCTAssertEqual(savedWithOverride.amount, -150)
        XCTAssertEqual(savedWithOverride.notes, "Override note")

        // Switching to BUY re-enables non-negative validation on the negative amount.
        model.action = .BUY
        XCTAssertNotNil(model.tradeAmountValidationError)
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.buildEditedEntry())

        model.amount = "150"
        XCTAssertNil(model.tradeAmountValidationError)
        XCTAssertTrue(model.canSave)
        let savedBuy = try XCTUnwrap(model.buildEditedEntry())
        XCTAssertEqual(savedBuy.action, .BUY)
        XCTAssertEqual(savedBuy.amount, 150)

        // Switching a BUY entry to HOLD still clears the leftover trade amount.
        let buyModel = EntryFormModel.forEdit(
            entry: FundEntry(date: "2026-01-10", value: 1000, action: .BUY, amount: 150),
            entryIndex: 0,
            fundId: "robinhood-tqqq",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        buyModel.action = .HOLD
        let convertedHold = try XCTUnwrap(buyModel.buildEditedEntry())
        XCTAssertEqual(convertedHold.action, .HOLD)
        XCTAssertNil(convertedHold.amount)
    }

    func testCashQuickAndEditKeepSignedAmountsWhileRejectingNegativeBalanceBefore() throws {
        let fund = cashFund(balance: 500)
        let quick = EntryFormModel.forCreate(fund: fund, startInQuickLayout: true)
        quick.equity = "-100"
        quick.amount = "50"
        XCTAssertNotNil(quick.equityValidationError)
        XCTAssertFalse(quick.withdrawalIsTooLarge)
        XCTAssertNil(quick.projectedCashBalanceAfter)
        XCTAssertFalse(quick.canSave)
        XCTAssertNil(quick.buildNewEntry())

        // Signed negative cash withdrawal remains valid when balance is non-negative.
        quick.equity = "500"
        quick.amount = "=10-60"
        XCTAssertNil(quick.equityValidationError)
        XCTAssertNil(quick.tradeAmountValidationError)
        XCTAssertTrue(quick.canSave)
        let withdrawal = try XCTUnwrap(quick.buildNewEntry())
        XCTAssertEqual(withdrawal.action, .WITHDRAW)
        XCTAssertEqual(withdrawal.amount, 50)
        XCTAssertEqual(withdrawal.cashFundBalance, 450)
    }

    func testSavedTradeEntriesSatisfyCashSyncParity() throws {
        let trading = stockFund(manageCash: false)
        let cash = cashFund(balance: 1000)
        let model = EntryFormModel.forCreate(fund: trading, startInQuickLayout: true)
        model.date = parseISODate("2026-01-10")
        model.equity = "1100"
        model.action = .BUY

        // Negative trade amount cannot be built (never reaches buildCashSyncEntry).
        model.amount = "-200"
        XCTAssertNil(model.buildNewEntry())

        // Positive trade amount builds an entry that cash sync mirrors cleanly.
        model.amount = "200"
        let tradeEntry = try XCTUnwrap(model.buildNewEntry())
        let syncResult = buildCashSyncEntry(source: trading, entry: tradeEntry, cashFund: cash)
        switch syncResult {
        case .success(let write):
            XCTAssertEqual(write.fundId, cash.id)
            XCTAssertEqual(write.entry.action, .WITHDRAW)
            XCTAssertEqual(write.entry.amount, 200)
            XCTAssertEqual(write.entry.cashFundBalance, 800)
        case .failure(let reason):
            XCTFail("Expected cash sync to succeed for valid positive trade, got \(reason)")
        }
    }
}

extension EntryFormModelTests {
    private func editing(_ entry: FundEntry, fund: FundData) -> EntryFormModel {
        EntryFormModel.forEdit(entry: entry, entryIndex: 0, fundId: fund.id,
                               fundType: fund.config.fund_type ?? .stock, fundConfig: fund.config)
    }

    func testSavedSumsReopenAsEnteredAndCanBeAmendedOrRemoved() throws {
        let fund = stockFund()
        for quick in [true, false] {
            let add = EntryFormModel.forCreate(fund: fund, startInQuickLayout: quick)
            add.action = .BUY
            add.amount = "100 + 25"
            add.equity = "900+100"
            add.dividend = "=1.26+3.45"
            add.fee = "0.05+0.05"
            add.marginAvailable = "200+120"
            add.deposit = "=30+50"
            add.notes = "Settlement"
            let entry = try XCTUnwrap(add.buildNewEntry())
            XCTAssertEqual(entry.dividend, 4.71)
            XCTAssertEqual(entry.expense, 0.10)
            XCTAssertEqual(entry.notes, "Settlement | Deposit: $80.00")
            let saved = try XCTUnwrap(readableTSV(buildTSV([entry]))?.first)
            let edit = editing(saved, fund: fund)
            XCTAssertFalse(edit.isDirty)
            XCTAssertEqual(edit.dividend, "=1.26+3.45")
            XCTAssertEqual(edit.amount, "100 + 25")
            XCTAssertEqual(edit.equity, "900+100")
            XCTAssertEqual(edit.marginAvailable, "200+120")
            XCTAssertEqual(edit.fee, "0.05+0.05")
            XCTAssertEqual(edit.deposit, "=30+50")
            edit.notes += " checked"
            XCTAssertEqual(edit.buildEditedEntry()?.formulas, entry.formulas)
            edit.dividend += "+1.26"
            let amended = try XCTUnwrap(edit.buildEditedEntry())
            XCTAssertEqual(amended.dividend, 5.97)
            XCTAssertEqual(amended.formulas?["dividend"], "=1.26+3.45+1.26")
            edit.dividend = "5.97"
            edit.fee = ""
            edit.notes = ""
            let simplified = try XCTUnwrap(edit.buildEditedEntry())
            XCTAssertNil(simplified.formulas?["dividend"])
            XCTAssertNil(simplified.formulas?["expense"])
            XCTAssertNil(simplified.formulas?["deposit"])
            XCTAssertEqual(simplified.formulas?["amount"], "100 + 25")
            XCTAssertNil(simplified.expense)
        }
    }

    func testSubcentDividendReopensAtFundPrecision() throws {
        var fund = stockFund()
        fund.config.dollar_decimals = 6
        let original = FundEntry(date: "2026-01-02", value: 500, action: .HOLD)
        let edit = editing(original, fund: fund)
        edit.dividend = "=0.007500+0.001234"
        let saved = try XCTUnwrap(edit.buildEditedEntry())
        let reopened = try XCTUnwrap(readableTSV(buildTSV([saved]))?.first)
        XCTAssertEqual(reopened.dividend, 0.008734)
        XCTAssertEqual(editing(reopened, fund: fund).dividend, edit.dividend)
    }

    func testLegacyEntryAndStaleFormulasUseRecordedNumbers() throws {
        let fund = stockFund()
        var original = FundEntry(date: "2026-01-01", value: 42, action: .BUY, amount: 5, dividend: 3)
        let edit = editing(original, fund: fund)
        XCTAssertEqual(edit.dividend, "3")
        XCTAssertNil(edit.buildEditedEntry()?.formulas)
        original.formulas = ["dividend": "=3+7", "amount": "1/0", "value": "bad"]
        let stale = editing(original, fund: fund)
        XCTAssertEqual(stale.dividend, "3")
        XCTAssertEqual(stale.equity, "42")
        XCTAssertEqual(stale.amount, "5")
        XCTAssertNil(stale.buildEditedEntry()?.formulas)
        stale.dividend = "=1.26+"
        XCTAssertFalse(stale.canSave)
        stale.dividend = "=1+2"
        let changed = try XCTUnwrap(stale.buildEditedEntry())
        XCTAssertEqual(changed.dividend, 3)
        XCTAssertEqual(changed.formulas, ["dividend": "=1+2"])
        XCTAssertNotEqual(changed, original)
        XCTAssertEqual(changed.id, original.id)
    }

    func testCashFormulaReopensWithCorrectWithdrawalDirection() throws {
        let fund = cashFund()
        let add = EntryFormModel.forCreate(fund: fund)
        add.action = .WITHDRAW
        add.amount = "=2.25+4.75"
        add.equity = "200+300"
        add.cashInterest = "=1.26+3.45"
        let saved = try XCTUnwrap(add.buildNewEntry())
        XCTAssertEqual(saved.cash, 493)
        let edit = editing(saved, fund: fund)
        XCTAssertEqual(edit.cashInterest, "=1.26+3.45")
        XCTAssertEqual(edit.equity, "200+300")
        XCTAssertEqual(edit.cashChange, -7)
        XCTAssertEqual(edit.amount, "=-2.25-4.75")
        XCTAssertEqual(edit.buildEditedEntry(), saved)
        add.switchLayout(toQuick: true)
        XCTAssertEqual(add.cashChange, -7)
        add.switchLayout(toQuick: false)
        XCTAssertEqual(add.amount, "=2.25+4.75")
    }

    func testDerivativesFormulaAndInactiveTradeFields() throws {
        let fund = derivativesFund()
        let add = EntryFormModel.forCreate(fund: fund)
        add.action = .BUY
        add.contracts = "1+2"
        add.price = "1.125+2.25"
        add.amount = "10+20"
        add.fee = "=0.05+0.01"
        add.dividend = "=99+1"
        let saved = try XCTUnwrap(add.buildNewEntry())
        XCTAssertNil(saved.formulas?["dividend"])
        let edit = editing(saved, fund: fund)
        XCTAssertEqual(edit.price, add.price)
        XCTAssertEqual(edit.contracts, add.contracts)
        XCTAssertEqual(edit.fee, add.fee)
        edit.action = .DEPOSIT
        let deposit = try XCTUnwrap(edit.buildEditedEntry())
        XCTAssertEqual(deposit.formulas, ["amount": "10+20"])
    }

    func testGuidedDirectStockAndCryptoSharesValidationAndSaving() throws {
        let cryptoConfig = FundConfig(
            fund_type: .crypto,
            status: .active,
            target_apy: 0.25,
            interval_days: 7,
            input_min_usd: 100,
            input_mid_usd: 150,
            input_max_usd: 200,
            max_at_pct: -0.25,
            min_profit_usd: 100,
            cash_apy: 0,
            manage_cash: true,
            accumulate: true
        )
        let cryptoFund = FundData(
            platform: "coinbase",
            ticker: "btc",
            config: cryptoConfig,
            entries: [
                FundEntry(date: "2026-01-01", value: 0, action: .DEPOSIT, amount: 1500, fund_size: 1500),
                FundEntry(date: "2026-01-02", value: 1000, action: .BUY, amount: 1000, shares: 0.02, price: 50000, fund_size: 1500)
            ]
        )

        for fund in [stockFund(equityInput: .direct), cryptoFund] {
            XCTAssertEqual(fund.config.effectiveEquityInput, .direct)

            // BUY and SELL persist entered shares (including formulas) and allow blank shares.
            for tradeAction in [FundAction.BUY, .SELL] {
                let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
                model.date = parseISODate("2026-02-01")
                model.equity = "1200"
                model.markEquityEdited()
                model.advanceGuidedStep()
                model.action = tradeAction
                model.amount = "200"
                model.advanceGuidedStep()

                // Blank shares passes validation and saves entry.shares as nil.
                model.shares = ""
                XCTAssertTrue(model.canSave)
                let blankEntry = try XCTUnwrap(model.buildNewEntry())
                XCTAssertEqual(blankEntry.action, tradeAction)
                XCTAssertNil(blankEntry.shares)
                XCTAssertNil(blankEntry.formulas?["shares"])

                // Invalid shares disables Save and blocks buildNewEntry.
                model.shares = "=1+"
                XCTAssertFalse(model.numbersAreValid)
                XCTAssertFalse(model.canSave)
                XCTAssertNil(model.buildNewEntry())

                // Valid plain shares persists on save.
                model.shares = "2.5"
                XCTAssertTrue(model.canSave)
                let savedEntry = try XCTUnwrap(model.buildNewEntry())
                XCTAssertEqual(savedEntry.action, tradeAction)
                XCTAssertEqual(savedEntry.shares ?? 0, 2.5, accuracy: 0.0001)
                XCTAssertNil(savedEntry.formulas?["shares"])

                // Valid formula shares persists both value and formula.
                model.shares = "=1.25+0.75"
                XCTAssertTrue(model.canSave)
                let formulaEntry = try XCTUnwrap(model.buildNewEntry())
                XCTAssertEqual(formulaEntry.shares ?? 0, 2.0, accuracy: 0.0001)
                XCTAssertEqual(formulaEntry.formulas?["shares"], "=1.25+0.75")
            }

            // Switching to HOLD ignores stale invalid shares text and omits shares on save.
            let holdModel = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)
            holdModel.date = parseISODate("2026-02-01")
            holdModel.equity = "1200"
            holdModel.markEquityEdited()
            holdModel.advanceGuidedStep()
            holdModel.action = .BUY
            holdModel.amount = "200"
            holdModel.advanceGuidedStep()
            holdModel.shares = "not-a-number"
            XCTAssertFalse(holdModel.canSave)

            holdModel.action = .HOLD
            XCTAssertTrue(holdModel.numbersAreValid)
            XCTAssertTrue(holdModel.canSave)
            let holdEntry = try XCTUnwrap(holdModel.buildNewEntry())
            XCTAssertEqual(holdEntry.action, .HOLD)
            XCTAssertNil(holdEntry.shares)
            XCTAssertNil(holdEntry.formulas?["shares"])
        }

        // Full exit on a guided .direct SELL preserves explicit non-zero shares.
        let exitModel = EntryFormModel.forCreate(fund: stockFund(accumulate: false, equityInput: .direct), startInQuickLayout: false)
        exitModel.date = parseISODate("2026-03-01")
        exitModel.equity = "1500"
        exitModel.markEquityEdited()
        exitModel.advanceGuidedStep()
        exitModel.action = .SELL
        exitModel.amount = "1495.50"
        exitModel.setExitedPosition(true)
        exitModel.advanceGuidedStep()
        exitModel.shares = "9.75"
        XCTAssertTrue(exitModel.canSave)
        let exitEntry = try XCTUnwrap(exitModel.buildNewEntry())
        XCTAssertEqual(exitEntry.shares ?? 0, 9.75, accuracy: 0.0001)
    }

    // MARK: - Per-Field Derivatives Validation & Disabled Hints

    func testDerivativesPerFieldValidationErrorsAndAntiDuplicateSheetAnnouncement() {
        let fund = derivativesFund()
        let model = EntryFormModel.forCreate(fund: fund)

        // Blank initial trade fields: sheet-level error is present, per-field errors stay nil.
        XCTAssertEqual(model.action, .BUY)
        XCTAssertNil(model.derivativesContractsValidationError)
        XCTAssertNil(model.derivativesPriceValidationError)
        XCTAssertNil(model.derivativesAmountValidationError)
        XCTAssertNil(model.derivativesFeeValidationError)
        XCTAssertFalse(model.hasDerivativesFieldValidationError)
        XCTAssertEqual(model.derivativesSheetValidationError, model.derivativesValidationError)
        XCTAssertEqual(model.saveDisabledReason, model.derivativesValidationError)

        // Invalid contracts highlights Contracts field and suppresses duplicate sheet announcement.
        model.contracts = "0"
        XCTAssertEqual(model.derivativesContractsValidationError, "Must be greater than 0")
        XCTAssertTrue(model.hasDerivativesFieldValidationError)
        XCTAssertNil(model.derivativesSheetValidationError)

        model.contracts = "2"
        XCTAssertNil(model.derivativesContractsValidationError)

        // Invalid price highlights Price field and suppresses duplicate sheet announcement.
        model.price = "-100"
        XCTAssertEqual(model.derivativesPriceValidationError, "Must be greater than 0")
        XCTAssertNil(model.derivativesSheetValidationError)

        model.price = "50000"
        XCTAssertNil(model.derivativesPriceValidationError)

        // Invalid amount highlights Amount field.
        model.amount = "abc"
        XCTAssertEqual(model.derivativesAmountValidationError, "Check number")
        XCTAssertNil(model.derivativesSheetValidationError)

        model.amount = "100000"
        XCTAssertNil(model.derivativesAmountValidationError)
        XCTAssertTrue(model.canSave)
        XCTAssertNil(model.saveDisabledReason)

        // Negative fee highlights Fee field and blocks Save.
        model.fee = "-2.5"
        XCTAssertEqual(model.derivativesFeeValidationError, "Cannot be negative")
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.saveDisabledReason, "Fee cannot be negative.")
        XCTAssertNil(model.derivativesSheetValidationError)

        model.fee = "2.5"
        XCTAssertNil(model.derivativesFeeValidationError)
        XCTAssertTrue(model.canSave)

        // Funding action allows negative amounts and rejects zero.
        model.action = .FUNDING
        model.amount = "0"
        XCTAssertEqual(model.derivativesAmountValidationError, "Must be non-zero")
        XCTAssertNil(model.derivativesSheetValidationError)

        model.amount = "-12.50"
        XCTAssertNil(model.derivativesAmountValidationError)
        XCTAssertTrue(model.canSave)

        // Clearing Funding amount falls back to sheet-level announcement.
        model.amount = ""
        XCTAssertNil(model.derivativesAmountValidationError)
        XCTAssertNotNil(model.derivativesSheetValidationError)
    }

    func testDerivativesEditModeLegacyNegativeValuesAvoidRowFallbackError() {
        let legacyEntry = FundEntry(
            date: "2026-02-10",
            value: 0,
            action: .BUY,
            amount: -1000,
            price: -500,
            notes: "Legacy negative",
            contracts: -2,
            fee: -1.5
        )
        let model = EntryFormModel.forEdit(
            entry: legacyEntry,
            entryIndex: 0,
            fundId: "coinbase-btc-perp",
            fundType: .derivatives,
            fundConfig: FundConfig(fund_type: .derivatives, margin_enabled: true)
        )

        // Note-only edit preserves untouched legacy negative fields without false row errors.
        model.notes = "Updated note"
        XCTAssertTrue(model.canSave)
        XCTAssertNil(model.derivativesContractsValidationError)
        XCTAssertNil(model.derivativesPriceValidationError)
        XCTAssertNil(model.derivativesAmountValidationError)
        XCTAssertNil(model.derivativesFeeValidationError)
        XCTAssertNil(
            NumericFieldRow.resolvedValidationError(
                text: model.contracts,
                externalError: model.derivativesContractsValidationError,
                fallbackToFormulaValidation: false
            )
        )
        XCTAssertNil(
            NumericFieldRow.resolvedValidationError(
                text: model.price,
                externalError: model.derivativesPriceValidationError,
                fallbackToFormulaValidation: false
            )
        )
        XCTAssertNil(
            NumericFieldRow.resolvedValidationError(
                text: model.amount,
                externalError: model.derivativesAmountValidationError,
                fallbackToFormulaValidation: false
            )
        )
        XCTAssertNil(
            NumericFieldRow.resolvedValidationError(
                text: model.fee,
                externalError: model.derivativesFeeValidationError,
                fallbackToFormulaValidation: false
            )
        )

        // Editing fee to a negative value surfaces the model's error; sub-cent -0.001 rounds to 0 and stays valid.
        model.fee = "-2.5"
        XCTAssertEqual(model.derivativesFeeValidationError, "Cannot be negative")
        XCTAssertEqual(
            NumericFieldRow.resolvedValidationError(
                text: model.fee,
                externalError: model.derivativesFeeValidationError,
                fallbackToFormulaValidation: false
            ),
            "Cannot be negative"
        )

        model.fee = "-0.001"
        XCTAssertNil(model.derivativesFeeValidationError)
        XCTAssertTrue(model.canSave)
        XCTAssertNil(
            NumericFieldRow.resolvedValidationError(
                text: model.fee,
                externalError: model.derivativesFeeValidationError,
                fallbackToFormulaValidation: false
            )
        )
    }

    func testGuidedNextAndSaveDisabledReasonsExposeClearExplanations() {
        let fund = stockFund()
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)

        // Step 1: blank equity explains why Next is disabled.
        model.equity = ""
        XCTAssertFalse(model.canAdvanceFromStep1)
        XCTAssertEqual(model.guidedNextDisabledReason, "Enter your current equity to continue.")

        model.equity = "1200"
        model.markEquityEdited()
        XCTAssertTrue(model.canAdvanceFromStep1)
        XCTAssertNil(model.guidedNextDisabledReason)

        // Step 2: negative trade amount explains why Next is disabled.
        model.advanceGuidedStep()
        model.action = .BUY
        model.amount = "-50"
        XCTAssertFalse(model.canAdvanceFromStep2)
        XCTAssertEqual(model.guidedNextDisabledReason, "Trade amount cannot be negative.")

        model.amount = "150"
        XCTAssertTrue(model.canAdvanceFromStep2)
        XCTAssertNil(model.guidedNextDisabledReason)
    }

    func testDerivativesValidationTierStartsCalmOnCreateAndEscalatesAfterInteraction() {
        let fund = derivativesFund()
        let model = EntryFormModel.forCreate(fund: fund)

        // Initial untouched blank Futures create form: Tier 1 guidance while Save remains disabled with specific reason.
        XCTAssertEqual(model.action, .BUY)
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.derivativesValidationTier, .guidance)
        XCTAssertEqual(model.saveDisabledReason, "Enter positive contracts, price, and amount to save.")

        // Switching to a cash-flow action while inputs remain untouched stays calm Tier 1 guidance.
        model.action = .DEPOSIT
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.derivativesValidationTier, .guidance)
        XCTAssertEqual(model.saveDisabledReason, "Enter a positive amount to save.")

        // Entering invalid amount escalates to Tier 2 error.
        model.amount = "0"
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.derivativesValidationTier, .error)

        // Clearing amount after interaction stays Tier 2 error.
        model.amount = ""
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.derivativesValidationTier, .error)

        // Separate create model: partial trade edit (contracts filled, price & amount blank) escalates to Tier 2 error.
        let tradeModel = EntryFormModel.forCreate(fund: fund)
        XCTAssertEqual(tradeModel.derivativesValidationTier, .guidance)
        tradeModel.contracts = "2"
        XCTAssertFalse(tradeModel.canSave)
        XCTAssertEqual(tradeModel.derivativesValidationTier, .error)

        // Clearing contracts after interaction remains Tier 2 error.
        tradeModel.contracts = ""
        XCTAssertEqual(tradeModel.derivativesValidationTier, .error)

        // Completing all required fields clears validation error and enables Save.
        tradeModel.contracts = "2"
        tradeModel.price = "50000"
        tradeModel.amount = "100000"
        XCTAssertTrue(tradeModel.canSave)
        XCTAssertNil(tradeModel.derivativesValidationError)

        // Negative fee escalates to Tier 2 error.
        tradeModel.fee = "-2.5"
        XCTAssertFalse(tradeModel.canSave)
        XCTAssertEqual(tradeModel.derivativesValidationTier, .error)

        // Edit mode always uses Tier 2 error styling when a validation error is present.
        let original = FundEntry(date: "2026-02-10", value: 1000, action: .HOLD)
        let editModel = EntryFormModel.forEdit(
            entry: original,
            entryIndex: 0,
            fundId: fund.id,
            fundType: .derivatives,
            fundConfig: fund.config
        )
        editModel.action = .DEPOSIT
        XCTAssertNotNil(editModel.derivativesValidationError)
        XCTAssertEqual(editModel.derivativesValidationTier, .error)
    }

    func testGuidedStep1SharesPriceUntouchedBlankBlocksAdvanceWithClearReason() {
        let fund = stockFund(equityInput: .shares_price)
        let model = EntryFormModel.forCreate(fund: fund, startInQuickLayout: false)

        // Untouched blank sharesForDca keeps Next disabled with a specific reason.
        XCTAssertEqual(model.sharesForDca, "")
        XCTAssertFalse(model.canAdvanceFromStep1)
        XCTAssertEqual(model.step1ValidationError, "Enter the number of shares to continue.")
        XCTAssertEqual(model.guidedNextDisabledReason, "Enter the number of shares to continue.")

        // Entering 0 or non-numeric input keeps Next disabled with specific errors.
        model.sharesForDca = "0"
        XCTAssertFalse(model.canAdvanceFromStep1)
        XCTAssertEqual(model.step1ValidationError, "Enter a share count greater than 0 to continue.")

        model.sharesForDca = "abc"
        XCTAssertFalse(model.canAdvanceFromStep1)
        XCTAssertEqual(model.step1ValidationError, "Enter a valid number of shares to continue.")

        // Positive share count enables Next.
        model.sharesForDca = "2.5"
        XCTAssertTrue(model.canAdvanceFromStep1)
        XCTAssertNil(model.step1ValidationError)
        XCTAssertNil(model.guidedNextDisabledReason)
    }
}

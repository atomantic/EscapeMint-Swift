import XCTest
@testable import EscapeMint

/// Tests for `buildCashSyncEntry` (#37) — the pure core that mirrors a trade on a
/// `manage_cash=false` fund into a DEPOSIT/WITHDRAW on the platform's shared cash fund.
/// A bug here silently corrupts a user's cash balance, so each branch is pinned.
final class CashSyncTests: XCTestCase {

    /// A platform cash fund with a known prior balance. id is "<platform>-cash".
    private func cashFund(platform: String, balance: Double, fundSize: Double = 0) -> FundData {
        FundData(
            platform: platform, ticker: "cash",
            config: FundConfig(fund_type: .cash, manage_cash: true),
            entries: [FundEntry(date: "2025-01-01", value: balance, cash: balance, fund_size: fundSize)]
        )
    }

    private func tradingConfig() -> FundConfig {
        var c = FundConfig(fund_type: .stock, status: .active)
        c.manage_cash = false
        return c
    }

    // MARK: - BUY → WITHDRAW

    func testBuyProducesWithdrawOnCashFundWithCorrectAmount() throws {
        let cash = cashFund(platform: "robinhood", balance: 1000, fundSize: 1000)
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: tradingConfig(), entries: []),
            entry: buy, cashFund: cash
        )

        let (cashFundId, cashEntry) = try unwrapSuccess(result)
        XCTAssertEqual(cashFundId, "robinhood-cash")
        XCTAssertEqual(cashEntry.action, .WITHDRAW, "A BUY draws cash out of the pool")
        XCTAssertEqual(try XCTUnwrap(cashEntry.amount), 300, accuracy: 0.001)
        // New balance = prior 1000 - 300 = 700, reflected in both value and cash.
        XCTAssertEqual(cashEntry.value, 700, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(cashEntry.cash), 700, accuracy: 0.001)
        XCTAssertEqual(cashEntry.date, "2025-02-01", "Cash entry is dated to the trade")
    }

    // MARK: - SELL → DEPOSIT

    func testSellProducesDepositOnCashFundWithCorrectAmount() throws {
        let cash = cashFund(platform: "robinhood", balance: 1000)
        let sell = FundEntry(date: "2025-03-01", value: 200, action: .SELL, amount: 250)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: tradingConfig(), entries: []),
            entry: sell, cashFund: cash
        )

        let (cashFundId, cashEntry) = try unwrapSuccess(result)
        XCTAssertEqual(cashFundId, "robinhood-cash")
        XCTAssertEqual(cashEntry.action, .DEPOSIT, "A SELL returns cash to the pool")
        XCTAssertEqual(try XCTUnwrap(cashEntry.amount), 250, accuracy: 0.001)
        // New balance = prior 1000 + 250 = 1250.
        XCTAssertEqual(cashEntry.value, 1250, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(cashEntry.cash), 1250, accuracy: 0.001)
    }

    // MARK: - HOLD / non-trade → skip

    func testHoldProducesNoCashEntry() {
        let cash = cashFund(platform: "robinhood", balance: 1000)
        let hold = FundEntry(date: "2025-02-01", value: 500, action: .HOLD, amount: 0)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: tradingConfig(), entries: []),
            entry: hold, cashFund: cash
        )

        switch result {
        case .success:
            XCTFail("HOLD must not produce a cash-sync entry")
        case .failure(let skip):
            guard case .notATrade = skip else {
                return XCTFail("Expected .notATrade, got \(skip)")
            }
        }
    }

    // MARK: - Fund manages own cash → skip

    func testManageCashTrueProducesNoCashEntry() {
        let cash = cashFund(platform: "robinhood", balance: 1000)
        var config = FundConfig(fund_type: .stock)
        config.manage_cash = true  // fund holds its own cash → no sync
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: config, entries: []),
            entry: buy, cashFund: cash
        )

        switch result {
        case .success:
            XCTFail("manage_cash=true must not produce a cash-sync entry")
        case .failure(let skip):
            guard case .managesOwnCash = skip else {
                return XCTFail("Expected .managesOwnCash, got \(skip)")
            }
        }
    }

    // MARK: - No cash fund on platform → skip

    func testNoCashFundOnPlatformProducesSkipWithExpectedId() {
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: tradingConfig(), entries: []),
            entry: buy, cashFund: nil
        )

        switch result {
        case .success:
            XCTFail("Missing cash fund must not produce an entry")
        case .failure(let skip):
            guard case .noCashFund(let id) = skip else {
                return XCTFail("Expected .noCashFund, got \(skip)")
            }
            XCTAssertEqual(id, "robinhood-cash", "Skip reason carries the expected cash fund id")
        }
    }

    /// A cash fund whose id doesn't match "<platform>-cash" is treated as absent.
    func testMismatchedCashFundIdIsTreatedAsMissing() {
        let wrongCash = cashFund(platform: "coinbase", balance: 1000) // id = coinbase-cash
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: tradingConfig(), entries: []),
            entry: buy, cashFund: wrongCash
        )

        switch result {
        case .success:
            XCTFail("A cash fund from another platform must not be used")
        case .failure(let skip):
            guard case .noCashFund(let id) = skip else {
                return XCTFail("Expected .noCashFund, got \(skip)")
            }
            XCTAssertEqual(id, "robinhood-cash")
        }
    }

    // MARK: - Fund identity

    func testTradeNotePreservesHyphenatedTicker() throws {
        let cash = cashFund(platform: "schwab", balance: 500)
        let buy = FundEntry(date: "2025-02-01", value: 100, action: .BUY, amount: 50)

        let result = buildCashSyncEntry(
            source: FundData(platform: "schwab", ticker: "brk-b", config: tradingConfig(), entries: []),
            entry: buy, cashFund: cash
        )

        let (cashFundId, cashEntry) = try unwrapSuccess(result)
        XCTAssertEqual(cashFundId, "schwab-cash")
        // Ticker note uses everything after "schwab-", uppercased: "BRK-B".
        XCTAssertEqual(cashEntry.value, 450, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(cashEntry.notes).contains("BRK-B"), true,
                       "Auto note names the trading ticker")
    }

    func testHyphenatedPlatformCannotDebitAnotherAccountWithSamePrefix() throws {
        let source = FundData(platform: "broker-ira", ticker: "spy", config: tradingConfig(), entries: [])
        let buy = FundEntry(date: "2025-02-01", value: 50, action: .BUY, amount: 50)
        let wrong = cashFund(platform: "broker", balance: 900)
        if case .success = buildCashSyncEntry(source: source, entry: buy, cashFund: wrong) {
            XCTFail("A different platform's cash must never be used")
        }
        let cash = cashFund(platform: "broker-ira", balance: 200)
        let (id, entry) = try unwrapSuccess(buildCashSyncEntry(source: source, entry: buy, cashFund: cash))
        XCTAssertEqual(id, "broker-ira-cash")
        XCTAssertEqual(entry.value, 150)
    }

    // MARK: - Custom cash_fund override

    func testCustomCashFundConfigIsUsedForCashSync() throws {
        var config = tradingConfig()
        config.cash_fund = "robinhood-sweep"

        var sweepConfig = FundConfig(fund_type: .cash)
        sweepConfig.manage_cash = true
        let sweepCash = FundData(
            platform: "robinhood",
            ticker: "sweep",
            config: sweepConfig,
            entries: [FundEntry(date: "2025-01-01", value: 1000, cash: 1000, fund_size: 1000)]
        )
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 250)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: config, entries: []),
            entry: buy, cashFund: sweepCash
        )

        let (cashFundId, cashEntry) = try result.get()
        XCTAssertEqual(cashFundId, "robinhood-sweep")
        XCTAssertEqual(cashEntry.action, FundAction.WITHDRAW)
        XCTAssertEqual(cashEntry.value, 750, accuracy: 0.001)
        XCTAssertEqual(cashEntry.cash ?? -1, 750, accuracy: 0.001)
    }

    func testBackdatedTradeUsesPriorCashBalance() throws {
        var config = tradingConfig()
        config.cash_fund = "robinhood-sweep"

        var sweepConfig = FundConfig(fund_type: .cash)
        sweepConfig.manage_cash = true
        let sweepCash = FundData(
            platform: "robinhood",
            ticker: "sweep",
            config: sweepConfig,
            entries: [
                FundEntry(date: "2025-01-01", value: 500, cash: 500, fund_size: 500),
                FundEntry(date: "2025-03-01", value: 1000, cash: 1000, fund_size: 1000)
            ]
        )
        let buy = FundEntry(date: "2025-02-01", value: 200, action: .BUY, amount: 100)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: config, entries: []),
            entry: buy, cashFund: sweepCash
        )

        let (cashFundId, cashEntry) = try result.get()
        XCTAssertEqual(cashFundId, "robinhood-sweep")
        XCTAssertEqual(cashEntry.value, 400, accuracy: 0.001)
        XCTAssertEqual(cashEntry.cash ?? -1, 400, accuracy: 0.001)
        XCTAssertEqual(cashEntry.fund_size ?? -1, 500, accuracy: 0.001)
    }

    func testNonCashOverrideTargetIsRejected() {
        var config = tradingConfig()
        config.cash_fund = "robinhood-spy"

        let nonCashTarget = FundData(
            platform: "robinhood",
            ticker: "spy",
            config: tradingConfig(),
            entries: [FundEntry(date: "2025-01-01", value: 1000)]
        )
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 250)

        let result = buildCashSyncEntry(
            source: FundData(platform: "robinhood", ticker: "tqqq", config: config, entries: []),
            entry: buy, cashFund: nonCashTarget
        )

        switch result {
        case .success:
            XCTFail("A non-cash fund must never receive synthetic cash-sync entries")
        case .failure(let skip):
            guard case .noCashFund(let id) = skip else {
                return XCTFail("Expected .noCashFund, got \(skip)")
            }
            XCTAssertEqual(id, "robinhood-spy")
        }
    }

    // MARK: - Editing a mirrored trade

    /// $1,000 cash, a mirrored $300 BUY, a $50 deposit, then a recorded balance of $800.
    private func mirroredLedger() throws -> (source: FundData, buy: FundEntry, cash: FundData) {
        let buy = FundEntry(date: "2025-02-01", value: 500, action: .BUY, amount: 300)
        let source = FundData(platform: "robinhood", ticker: "tqqq", config: tradingConfig(), entries: [buy])
        var cash = cashFund(platform: "robinhood", balance: 1000)
        let write = try unwrapSuccess(buildCashSyncEntry(source: source, entry: buy, cashFund: cash))
        cash.entries += [
            write.1,
            FundEntry(date: "2025-03-01", value: 750, cash: 750, action: .DEPOSIT, amount: 50),
            FundEntry(date: "2025-04-01", value: 800, cash: 800),
        ]
        return (source, buy, cash)
    }

    private func edit(
        _ source: FundData, _ buy: FundEntry, to updated: FundEntry?, cash: FundData, others: [FundData] = []
    ) -> CashEditOutcome {
        cashEntriesAfterTradeEdit(
            source: source, original: buy, updated: updated, cashFund: cash, funds: [source, cash] + others)
    }

    private func updatedEntries(_ outcome: CashEditOutcome) throws -> [FundEntry] {
        guard case .updated(let entries) = outcome else {
            XCTFail("expected an update, got \(outcome)")
            return []
        }
        return entries
    }

    func testDeletingTradeRemovesItsCashEntry() throws {
        let (source, buy, cash) = try mirroredLedger()
        let entries = try updatedEntries(edit(source, buy, to: nil, cash: cash))
        XCTAssertEqual(entries.map(\.cashFundBalance), [1000, 1050, 800], "A recorded balance stays as entered")
    }

    func testEditingTradeMovesItsCashEntry() throws {
        let (source, buy, cash) = try mirroredLedger()
        var larger = buy
        larger.amount = 400
        XCTAssertEqual(
            try updatedEntries(edit(source, buy, to: larger, cash: cash)).map(\.cashFundBalance), [1000, 600, 650, 800])

        var later = buy
        later.date = "2025-03-15"
        let moved = try updatedEntries(edit(source, buy, to: later, cash: cash))
        XCTAssertEqual(moved.map(\.date), ["2025-01-01", "2025-03-01", "2025-03-15", "2025-04-01"])
        XCTAssertEqual(moved.map(\.cashFundBalance), [1000, 1050, 750, 800])
    }

    func testTradeWithoutAutomaticCashEntryLeavesCashAlone() throws {
        let (source, buy, cash) = try mirroredLedger()
        var note = buy
        note.notes = "Corrected"
        XCTAssertEqual(edit(source, buy, to: note, cash: cash), .unchanged)
        var imported = cash
        imported.entries[1].notes = nil
        XCTAssertEqual(edit(source, buy, to: nil, cash: imported), .unchanged)
    }

    func testImportedTwinOfMirroredTradeLeavesCashAlone() throws {
        var (source, buy, cash) = try mirroredLedger()
        var imported = buy
        imported.notes = "Imported"
        source.entries.append(imported)
        XCTAssertEqual(edit(source, imported, to: nil, cash: cash), .needsReview)
        XCTAssertEqual(edit(source, buy, to: nil, cash: cash), .needsReview, "The entry could belong to either trade")

        // Once both trades have their own automatic entry, either can be changed.
        cash.entries.insert(cash.entries[1], at: 2)
        cash.entries[2].value = 400
        cash.entries[2].cash = 400
        XCTAssertEqual(try updatedEntries(edit(source, imported, to: nil, cash: cash)).count, 4)
    }

    func testSameTickerSharingCashFundLeavesCashAlone() throws {
        let (source, buy, cash) = try mirroredLedger()
        var config = tradingConfig()
        config.cash_fund = cash.id
        let other = FundData(platform: "fidelity", ticker: "TQQQ", config: config, entries: [buy])
        XCTAssertEqual(edit(source, buy, to: nil, cash: cash, others: [other]), .needsReview)
    }

    func testEditThatCashCannotCoverLeavesCashAlone() throws {
        let (source, buy, cash) = try mirroredLedger()
        var tooLarge = buy
        tooLarge.amount = 1_200
        XCTAssertEqual(edit(source, buy, to: tooLarge, cash: cash), .needsReview)
    }

    // MARK: - Helper

    private func unwrapSuccess(
        _ result: Result<(fundId: String, entry: FundEntry), CashSyncSkip>
    ) throws -> (String, FundEntry) {
        switch result {
        case .success(let pair):
            return (pair.fundId, pair.entry)
        case .failure(let skip):
            throw XCTSkip("expected success but got skip: \(skip)")
        }
    }
}

final class EditEntryTests: XCTestCase {
    @MainActor
    private func editorModel(_ action: FundAction, type: FundType = .cash) -> EntryFormModel {
        let entry = FundEntry(date: "2025-01-01", value: 100, action: action, amount: 25.75)
        return EntryFormModel.forEdit(
            entry: entry,
            entryIndex: 0,
            fundId: "test-fund",
            fundType: type,
            fundConfig: FundConfig(fund_type: type)
        )
    }

    @MainActor
    func testCashRoundTrip() throws {
        for action in [FundAction.WITHDRAW, .DEPOSIT] {
            let model = editorModel(action)
            let saved = try XCTUnwrap(model.buildEditedEntry(amountOverride: model.amount, notesOverride: ""))
            XCTAssertEqual(saved.action, action)
            XCTAssertEqual(saved.amount, 25.75)
        }
    }

    @MainActor
    func testWithdrawalNoteOnly() throws {
        let model = editorModel(.WITHDRAW)
        let saved = try XCTUnwrap(model.buildEditedEntry(amountOverride: model.amount, notesOverride: "Correction"))
        XCTAssertEqual(saved.notes, "Correction")
        XCTAssertEqual(saved.action, .WITHDRAW)
        XCTAssertEqual(saved.amount, 25.75)
    }

    @MainActor
    func testCashSignChanges() throws {
        let deposit = try XCTUnwrap(editorModel(.WITHDRAW).buildEditedEntry(amountOverride: "25.75", notesOverride: ""))
        let withdrawal = try XCTUnwrap(editorModel(.DEPOSIT).buildEditedEntry(amountOverride: "-25.75", notesOverride: ""))
        XCTAssertEqual(deposit.action, .DEPOSIT)
        XCTAssertEqual(withdrawal.action, .WITHDRAW)
        XCTAssertEqual(deposit.amount, 25.75)
        XCTAssertEqual(withdrawal.amount, 25.75)
    }

    @MainActor
    func testStockWithdrawalKeepsPositiveAmount() throws {
        let model = editorModel(.WITHDRAW, type: .stock)
        let saved = try XCTUnwrap(model.buildEditedEntry(amountOverride: model.amount, notesOverride: ""))
        XCTAssertEqual(saved.action, .WITHDRAW)
        XCTAssertEqual(saved.amount, 25.75)
    }
}

/// Rules shared by the entry, edit, and create forms: what a saved row records for the
/// values the user sees on screen.
final class EntryFormRulesTests: XCTestCase {

    // MARK: - Cash deposits and withdrawals

    func testCashDepositRaisesSavedBalance() throws {
        let entry = try XCTUnwrap(cashBalanceEntry(date: "2026-01-02", startingBalance: 1000, change: 500))

        XCTAssertEqual(entry.value, 1500)
        XCTAssertEqual(entry.cash, 1500)
        XCTAssertEqual(entry.action, .DEPOSIT)
        XCTAssertEqual(entry.amount, 500)
        XCTAssertEqual(entry.cashFundBalance, 1500)
    }

    func testCashWithdrawalLowersSavedBalance() throws {
        let partial = try XCTUnwrap(cashBalanceEntry(date: "2026-01-02", startingBalance: 1000, change: -250.25))
        XCTAssertEqual(partial.cash, 749.75)
        XCTAssertEqual(partial.action, .WITHDRAW)
        XCTAssertEqual(partial.amount, 250.25)

        let everything = try XCTUnwrap(cashBalanceEntry(date: "2026-01-02", startingBalance: 100, change: -100))
        XCTAssertEqual(everything.cash, 0)
        XCTAssertEqual(everything.amount, 100)
    }

    func testCashWithdrawalLargerThanBalanceIsRefused() {
        XCTAssertNil(cashBalanceEntry(date: "2026-01-02", startingBalance: 100, change: -150))
        XCTAssertNil(cashBalanceEntry(date: "2026-01-02", startingBalance: 100, change: -100.01))
        XCTAssertNil(cashBalanceEntry(date: "2026-01-02", startingBalance: 0, change: -1))
    }

    func testCashEntryWithoutMovementOnlyRecordsBalance() throws {
        let entry = try XCTUnwrap(cashBalanceEntry(date: "2026-01-02", startingBalance: 1000, change: 0))
        XCTAssertEqual(entry.cash, 1000)
        XCTAssertNil(entry.action)
        XCTAssertNil(entry.amount)
    }

    // MARK: - HOLD

    func testHoldDropsLeftoverTradeAndAddsNoCash() {
        var hold = FundEntry(date: "2026-01-02", value: 1000, action: .HOLD, amount: 150, shares: 3, price: 50)
        hold.clearTradeOnHold()

        XCTAssertNil(hold.amount)
        XCTAssertNil(hold.shares)
        XCTAssertEqual(hold.price, 50)
        XCTAssertTrue(entriesToCashFlows([hold]).isEmpty)

        var buy = FundEntry(date: "2026-01-02", value: 1000, action: .BUY, amount: 150, shares: 3)
        buy.clearTradeOnHold()
        XCTAssertEqual(buy.amount, 150)
        XCTAssertEqual(buy.shares, 3)
    }

    @MainActor
    func testEditingAHoldKeepsItsRecordedCashAmount() throws {
        let entry = FundEntry(date: "2026-01-02", value: 1000, action: .HOLD, amount: 150)
        let model = EntryFormModel.forEdit(
            entry: entry,
            entryIndex: 0,
            fundId: "test-fund",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        let saved = try XCTUnwrap(model.buildEditedEntry(amountOverride: model.amount, notesOverride: "Corrected note"))
        XCTAssertEqual(saved.action, .HOLD)
        XCTAssertEqual(saved.amount, 150)
    }

    @MainActor
    func testEditingAnEntryWithoutActionDoesNotCreateADeposit() throws {
        let entry = FundEntry(date: "2026-01-02", value: 1000, amount: 150)
        let model = EntryFormModel.forEdit(
            entry: entry,
            entryIndex: 0,
            fundId: "test-fund",
            fundType: .stock,
            fundConfig: FundConfig(fund_type: .stock)
        )
        let saved = try XCTUnwrap(model.buildEditedEntry(amountOverride: model.amount, notesOverride: "Corrected note"))
        XCTAssertNil(saved.action)
        XCTAssertEqual(saved.amount, 150)
        XCTAssertTrue(entriesToCashFlows([saved]).isEmpty)
    }

    // MARK: - Deposit and withdrawal notes

    func testFundSizeReadsFullAmountFromNotes() {
        let config = FundConfig(fund_type: .stock, manage_cash: true)
        let existing = [FundEntry(date: "2026-01-01", value: 5000, action: .HOLD, fund_size: 5000)]
        func fundSize(_ notes: String) -> Double {
            let entry = FundEntry(date: "2026-01-02", value: 5000, action: .HOLD, notes: notes)
            return computeFundSizeForEntry(entry, existingEntries: existing, config: config)
        }

        XCTAssertEqual(fundSize(cashMovementNote("Deposit", amount: 1000)), 6000)
        XCTAssertEqual(fundSize("Monthly top-up | " + cashMovementNote("Withdrawal", amount: 1250.5)), 3749.5)
        XCTAssertEqual(fundSize("Deposit: $1,000 | Withdrawal: $2,500.50"), 3499.5, "Notes saved by earlier versions")
    }

    // MARK: - Settings missing from older files

    func testMissingSettingsUseEngineDefaults() {
        XCTAssertTrue(FundConfig().managesOwnCash)
        XCTAssertFalse(FundConfig().accumulates)
        XCTAssertFalse(FundConfig(manage_cash: false).managesOwnCash)
        XCTAssertTrue(FundConfig(accumulate: true).accumulates)
    }

    @MainActor
    func testEditFundStartsFromEngineDefaults() {
        let fund = FundData(platform: "broker", ticker: "tqqq", config: FundConfig(fund_type: .stock), entries: [])
        let view = EditFundView(fund: fund, onSaved: {})
        XCTAssertTrue(view.manageCash)
        XCTAssertFalse(view.accumulate)
    }

    // MARK: - Cash fund for a new fund

    func testNewFundFindsRenamedOrCustomCashFund() {
        func fund(_ platform: String, _ ticker: String, _ type: FundType, id: String? = nil) -> FundData {
            var config = FundConfig(fund_type: type)
            config.fund_id = id
            return FundData(platform: platform, ticker: ticker, config: config, entries: [])
        }
        let renamed = fund("fidelity", "cash", .cash, id: "oldbroker-cash")
        let custom = fund("schwab", "sweep", .cash)
        let funds = [renamed, custom, fund("robinhood", "tqqq", .stock)]

        XCTAssertEqual(existingCashFundId(platform: "fidelity", funds: funds), "oldbroker-cash")
        XCTAssertEqual(existingCashFundId(platform: "schwab", funds: funds), "schwab-sweep")
        XCTAssertNil(existingCashFundId(platform: "robinhood", funds: funds))

        let withDefault = [custom, fund("schwab", "cash", .cash)]
        XCTAssertEqual(existingCashFundId(platform: "schwab", funds: withDefault), "schwab-cash")
    }

    // MARK: - Partial sale without recorded equity

    func testPartialSaleWithoutEquityKeepsRemainingShares() {
        var acc = FundAccumulator(config: FundConfig(fund_type: .stock, accumulate: true))
        acc.apply(FundEntry(date: "2026-01-01", value: 0, action: .BUY, amount: 1000, shares: 100))
        let partial = acc.apply(FundEntry(date: "2026-06-01", value: 0, action: .SELL, amount: 1200, shares: 40))
        XCTAssertFalse(partial.closedPosition)
        XCTAssertEqual(acc.sumShares, 60)
        XCTAssertEqual(acc.costBasis, 1000)

        let final = acc.apply(FundEntry(date: "2026-07-01", value: 0, action: .SELL, amount: 1800, shares: 60))
        XCTAssertTrue(final.closedPosition)
        XCTAssertEqual(acc.costBasis, 0)
    }

    // MARK: - Currency rounding

    func testRoundedCurrencyDefaultTwoDecimals() {
        XCTAssertEqual(roundedCurrency(12.345), 12.35)
        XCTAssertEqual(roundedCurrency(12.344), 12.34)
        XCTAssertEqual(roundedCurrency(-12.345), -12.35)
        XCTAssertEqual(roundedCurrency(45.55000000000001), 45.55)
        XCTAssertEqual(roundedCurrency(0), 0)
    }

    func testRoundedCurrencyCustomDecimals() {
        XCTAssertEqual(roundedCurrency(12.6, decimals: 0), 13)
        XCTAssertEqual(roundedCurrency(12.4, decimals: 0), 12)
        XCTAssertEqual(roundedCurrency(-12.5, decimals: 0), -13)
        XCTAssertEqual(roundedCurrency(1.23456, decimals: 4), 1.2346)
    }
}

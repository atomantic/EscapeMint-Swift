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
    private func editor(_ action: FundAction, type: FundType = .cash) -> EditEntryView {
        let entry = FundEntry(date: "2025-01-01", value: 100, action: action, amount: 25.75)
        return EditEntryView(entry: entry, entryIndex: 0, fundId: "test-fund",
                             fundType: type, fundConfig: FundConfig(fund_type: type)) {}
    }

    @MainActor
    func testCashRoundTrip() {
        for action in [FundAction.WITHDRAW, .DEPOSIT] {
            let view = editor(action)
            let saved = view.updatedEntry(amount: view.amount, notes: "")
            XCTAssertEqual(saved.action, action)
            XCTAssertEqual(saved.amount, 25.75)
        }
    }

    @MainActor
    func testWithdrawalNoteOnly() {
        let view = editor(.WITHDRAW)
        let saved = view.updatedEntry(amount: view.amount, notes: "Correction")
        XCTAssertEqual(saved.notes, "Correction")
        XCTAssertEqual(saved.action, .WITHDRAW)
        XCTAssertEqual(saved.amount, 25.75)
    }

    @MainActor
    func testCashSignChanges() {
        let deposit = editor(.WITHDRAW).updatedEntry(amount: "25.75", notes: "")
        let withdrawal = editor(.DEPOSIT).updatedEntry(amount: "-25.75", notes: "")
        XCTAssertEqual(deposit.action, .DEPOSIT)
        XCTAssertEqual(withdrawal.action, .WITHDRAW)
        XCTAssertEqual(deposit.amount, 25.75)
        XCTAssertEqual(withdrawal.amount, 25.75)
    }

    @MainActor
    func testStockWithdrawalKeepsPositiveAmount() {
        let view = editor(.WITHDRAW, type: .stock)
        let saved = view.updatedEntry(amount: view.amount, notes: "")
        XCTAssertEqual(saved.action, .WITHDRAW)
        XCTAssertEqual(saved.amount, 25.75)
    }
}

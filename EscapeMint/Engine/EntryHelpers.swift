import Foundation

// MARK: - Latest Entry

extension Array where Element == FundEntry {
    /// Latest entry by date, with same-date ties resolving to the last-appended
    /// entry (matching `entries.last` semantics used when writing). `max(by:)`
    /// keeps the FIRST same-date entry, which masks a later intraday deposit
    /// behind an earlier same-day withdrawal.
    var latestByDate: FundEntry? {
        reduce(nil) { best, entry in
            guard let best else { return entry }
            return entry.date >= best.date ? entry : best
        }
    }
}

// MARK: - Chronological Order

/// Entries sorted by date, stable: same-date entries keep the order they were added.
/// Stored histories hold this order so `entries.last` is the newest entry (#161).
func sortedChronologically(_ entries: [FundEntry]) -> [FundEntry] {
    if entries.count <= 1 { return entries }
    var isSorted = true
    for i in 1..<entries.count where entries[i - 1].date > entries[i].date {
        isSorted = false
        break
    }
    if isSorted { return entries }
    return entries.enumerated()
        .sorted {
            if $0.element.date != $1.element.date {
                return $0.element.date < $1.element.date
            }
            return $0.offset < $1.offset
        }
        .map(\.element)
}

/// Inserts `entry` after the last entry dated on or before it, so a backdated entry
/// lands in date position and a same-date entry follows the ones already recorded.
func insertChronologically(_ entry: FundEntry, into entries: inout [FundEntry]) {
    let index = entries.lastIndex(where: { $0.date <= entry.date }).map { $0 + 1 } ?? 0
    entries.insert(entry, at: index)
}

// MARK: - Offline Merge

/// Combines entries changed on this device while iCloud was unavailable (`local`) with the
/// iCloud history (`cloud`), given the history both started from (`base`).
///
/// Rows are compared by content. A row added or removed on either side stays added or
/// removed, and the same change made on both sides counts once, so merging twice is safe.
///
/// Returns nil when both sides removed the same row and either has a new row the other lacks.
/// That may be two different edits of one trade, which would count twice, or an edit of a
/// trade the other side deleted. The caller must keep the versions apart. An edited row is a
/// removal plus an addition, so an unrelated new row beside a shared deletion is also refused.
func mergeOfflineEntries(base: [FundEntry], local: [FundEntry], cloud: [FundEntry]) -> [FundEntry]? {
    func counts(_ entries: [FundEntry]) -> [String: Int] {
        entries.reduce(into: [:]) { $0[serializeEntry($1), default: 0] += 1 }
    }
    let baseCounts = counts(base)
    let localCounts = counts(local)
    let cloudCounts = counts(cloud)

    // How many copies of each row to add to (or remove from) the iCloud history.
    var pending: [String: Int] = [:]
    var bothRemoved = false, onlyLocalAdded = false, onlyCloudAdded = false
    for key in Set(baseCounts.keys).union(localCounts.keys).union(cloudCounts.keys) {
        let localChange = localCounts[key, default: 0] - baseCounts[key, default: 0]
        let cloudChange = cloudCounts[key, default: 0] - baseCounts[key, default: 0]
        if localChange > 0 { pending[key] = max(0, localChange - max(0, cloudChange)) }
        if localChange < 0 { pending[key] = min(0, localChange - min(0, cloudChange)) }
        if localChange < 0 && cloudChange < 0 { bothRemoved = true }
        if localChange > max(0, cloudChange) { onlyLocalAdded = true }
        if cloudChange > max(0, localChange) { onlyCloudAdded = true }
    }
    if bothRemoved && (onlyLocalAdded || onlyCloudAdded) { return nil }

    var merged: [FundEntry] = []
    for entry in cloud {
        let key = serializeEntry(entry)
        if let change = pending[key], change < 0 {
            pending[key] = change + 1
        } else {
            merged.append(entry)
        }
    }
    for entry in sortedChronologically(local) {
        let key = serializeEntry(entry)
        if let change = pending[key], change > 0 {
            pending[key] = change - 1
            insertChronologically(entry, into: &merged)
        }
    }
    return merged
}

// MARK: - New Entry Defaults

/// Shown by the entry forms when `cashBalanceEntry` refuses a withdrawal.
let cashWithdrawalTooLargeMessage = "Withdrawal is more than the cash balance"

/// Entry for a cash fund that held `startingBalance` before a deposit (positive `change`)
/// or withdrawal (negative). `value` and `cash` record the balance afterwards.
///
/// Returns nil when the withdrawal is larger than the balance. Saving it with a zero balance
/// would record more money leaving than was there; the forms refuse it instead.
func cashBalanceEntry(date: String, startingBalance: Double, change: Double, decimals: Int = 2) -> FundEntry? {
    let scale = pow(10.0, Double(decimals))
    func r(_ v: Double) -> Double { (v * scale).rounded() / scale }
    let amount = r(change)
    let balance = r(r(max(0, startingBalance)) + amount)
    guard balance >= 0 else { return nil }
    return FundEntry(
        date: date,
        value: balance,
        cash: balance,
        action: amount > 0 ? .DEPOSIT : amount < 0 ? .WITHDRAW : nil,
        amount: amount != 0 ? abs(amount) : nil
    )
}

extension FundEntry {
    /// Drops the traded amount and shares from a HOLD. The entry forms disable those fields
    /// on HOLD but keep their text, and a HOLD amount is read as a cash deposit.
    mutating func clearTradeOnHold() {
        guard action == .HOLD else { return }
        amount = nil
        shares = nil
    }
}

/// Shares held after `entry`. Only trades change the balance.
func shareBalance(after entry: FundEntry, current: Double) -> Double {
    guard let shares = entry.shares else { return current }
    switch entry.action {
    case .BUY: return current + abs(shares)
    case .SELL: return current - abs(shares)
    default: return current
    }
}

private func isMarkedFullExit(_ entry: FundEntry, remainingShares: Double) -> Bool {
    guard entry.action == .SELL else { return false }
    return entry.notes?.contains("Exited position") == true
        || isShareOrValueLiquidation(
            shares: entry.shares,
            remainingShares: remainingShares,
            value: entry.value,
            amount: entry.amount ?? 0
        )
}

/// Return the equity value to seed a new trading entry.
///
/// Trading-entry values are recorded before the action is applied, so the last
/// row still contains the pre-sale equity after a full exit. In that case the
/// next position starts at zero. Partial sells continue to carry forward the
/// last recorded value, matching the existing entry form behavior.
func prefilledEquityValue(for entries: [FundEntry]) -> Double {
    let orderedEntries = sortedChronologically(entries)
    guard let latest = orderedEntries.last else { return 0 }
    guard latest.action == .SELL else { return latest.value }

    var remainingShares = 0.0
    var latestWasFullExit = false
    for entry in orderedEntries {
        remainingShares = shareBalance(after: entry, current: remainingShares)
        if entry.action == .SELL {
            latestWasFullExit = isMarkedFullExit(entry, remainingShares: remainingShares)
            if latestWasFullExit {
                remainingShares = 0
            }
        }
    }

    return latestWasFullExit ? 0 : latest.value
}

/// Compute the position shares held before a new entry on `date`.
///
/// Existing entries on the selected date are already recorded actions and
/// therefore precede the new entry appended by the form. Full exits reset the
/// running position just as they do in the fund engine.
func cumulativeSharesForNewEntry(entries: [FundEntry], on date: String) -> Double {
    var shares = 0.0
    for entry in sortedChronologically(entries) where entry.date <= date {
        shares = shareBalance(after: entry, current: shares)
        if isMarkedFullExit(entry, remainingShares: shares) {
            shares = 0
        }
    }
    return shares
}

// MARK: - Cumulative Shares

/// Compute cumulative shares from entries before a given date
func getCumulativeShares(entries: [FundEntry], beforeDate: String) -> Double {
    let sorted = entries.sorted { $0.date < $1.date }
    var total: Double = 0
    for entry in sorted {
        if entry.date >= beforeDate { break }
        if let s = entry.shares {
            total += entry.action == .SELL ? -abs(s) : abs(s)
        }
    }
    return total
}

// MARK: - Fund Size

/// Note text recording cash moved by an entry. Written without a thousands separator so
/// every version of the parser below reads the full amount.
func cashMovementNote(_ label: String, amount: Double) -> String {
    "\(label): $" + String(format: "%.2f", amount)
}

/// Parse explicit `Deposit: $X` / `Withdrawal: $Y` amounts embedded in an entry's
/// notes. Returns zeros when the marker is absent or unparseable.
func parseDepositWithdrawal(from notes: String?) -> (deposit: Double, withdrawal: Double) {
    guard let notes else { return (0, 0) }
    func amount(after label: String) -> Double {
        guard let match = notes.range(of: "\(label):\\s*\\$?([\\d.,]+)", options: .regularExpression) else { return 0 }
        let numStr = notes[match]
            .replacingOccurrences(of: "\(label):", with: "")
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
        return Double(numStr) ?? 0
    }
    return (amount(after: "Deposit"), amount(after: "Withdrawal"))
}

/// Compute fund_size for an entry based on all entries up to and including it.
/// For manage_cash=false: fund_size = net invested (BUYs - SELLs), resets on full liquidation.
/// For manage_cash=true: fund_size = previous fund_size + deposits - withdrawals (carried forward).
func computeFundSizeForEntry(_ newEntry: FundEntry, existingEntries: [FundEntry], config: FundConfig) -> Double {
    let manageCash = config.manage_cash != false
    let isAccumulate = config.accumulate == true

    // Build the full entry list including the new one, sorted by date
    let allEntries = (existingEntries + [newEntry]).sorted { $0.date < $1.date }
    let priorEntries = existingEntries
        .filter { $0.date <= newEntry.date }
        .sorted { $0.date < $1.date }

    if let previousFundSize = priorEntries.last?.fund_size {
        var fundSize = previousFundSize
        let amount = newEntry.amount ?? 0

        var (depositAmount, withdrawalAmount) = parseDepositWithdrawal(from: newEntry.notes)

        if newEntry.action == .BUY {
            fundSize += amount
        } else if newEntry.action == .SELL {
            var sharesAfter = 0.0
            for entry in priorEntries {
                if let shares = entry.shares {
                    sharesAfter += entry.action == .SELL ? -abs(shares) : abs(shares)
                }
            }
            if let shares = newEntry.shares {
                sharesAfter -= abs(shares)
            }

            if isShareOrValueLiquidation(shares: newEntry.shares, remainingShares: sharesAfter, value: newEntry.value, amount: amount) {
                fundSize = 0
            } else if !isAccumulate {
                fundSize -= amount
            }
        } else if newEntry.action == .DEPOSIT {
            depositAmount = amount
        } else if newEntry.action == .WITHDRAW {
            withdrawalAmount = amount
        }

        if let div = newEntry.dividend, config.dividend_reinvest != false {
            fundSize += abs(div)
        }
        if let ci = newEntry.cash_interest, config.interest_reinvest != false {
            fundSize += abs(ci)
        }
        if let exp = newEntry.expense, config.expense_from_fund != false {
            fundSize -= abs(exp)
        }

        fundSize += depositAmount - withdrawalAmount
        return max(0, (fundSize * 100).rounded() / 100)
    }

    if !manageCash {
        // Non-cash managing: fund_size = cumulative BUYs - SELLs
        var invested = 0.0
        var sumShares = 0.0
        for e in allEntries {
            if e.date > newEntry.date { break }
            if let s = e.shares {
                sumShares += e.action == .SELL ? -abs(s) : abs(s)
            }
            if e.action == .BUY, let amt = e.amount {
                invested += amt
            } else if e.action == .SELL, let amt = e.amount {
                if !isAccumulate {
                    invested -= amt
                }
                // Check full liquidation (share-dust OR value-within-a-cent triggers)
                if isShareOrValueLiquidation(shares: e.shares, remainingShares: sumShares, value: e.value, amount: amt) {
                    invested = 0
                    sumShares = 0
                }
            }
        }
        return max(0, invested)
    } else {
        // Cash managing: carry forward from previous entry, adjust for deposits/withdrawals
        let entriesBefore = allEntries.filter { $0.date < newEntry.date }
        let prevFundSize = entriesBefore.last?.fund_size ?? 0

        // Check for deposit/withdrawal in notes
        var (depositAmount, withdrawalAmount) = parseDepositWithdrawal(from: newEntry.notes)
        if newEntry.action == .DEPOSIT, let amt = newEntry.amount { depositAmount = amt }
        if newEntry.action == .WITHDRAW, let amt = newEntry.amount { withdrawalAmount = amt }

        let adjustment = depositAmount - withdrawalAmount
        return adjustment != 0 ? prevFundSize + adjustment : prevFundSize
    }
}

// MARK: - Cash Sync

/// Why a cash-sync write was not produced — lets the UI layer log a diagnostic
/// without the engine reaching for a Logger.
enum CashSyncSkip: Error {
    case managesOwnCash
    case notATrade
    case noCashFund(cashFundId: String)
}

/// Build the auto-sync cash-fund entry for a trade when the trading fund doesn't
/// manage its own cash. BUY → WITHDRAW from cash, SELL → DEPOSIT to cash.
///
/// Pure core: the caller resolves the platform's cash fund and passes it in. Returns
/// either the pending write (so it can be batched with the trade entry into a single
/// `appendEntries` call) or a `CashSyncSkip` reason for diagnostics.
func buildCashSyncEntry(
    source: FundData,
    entry: FundEntry,
    cashFund: FundData?
) -> Result<(fundId: String, entry: FundEntry), CashSyncSkip> {
    let manageCash = source.config.manage_cash != false
    guard !manageCash, let amt = entry.amount, amt > 0,
          entry.action == .BUY || entry.action == .SELL else {
        return .failure(manageCash ? .managesOwnCash : .notATrade)
    }

    let cashFundId = resolveCashFundId(config: source.config, platform: source.platform)
    guard let cashFund,
          cashFund.id == cashFundId,
          cashFund.id != source.id,
          cashFund.config.fund_type == .cash else {
        return .failure(.noCashFund(cashFundId: cashFundId))
    }

    let ticker = source.ticker.uppercased()
    let isBuy = entry.action == .BUY
    let priorCash = cashFund.entries
        .filter { $0.date <= entry.date }
        .enumerated()
        .max { lhs, rhs in
            lhs.element.date < rhs.element.date ||
                (lhs.element.date == rhs.element.date && lhs.offset < rhs.offset)
        }?
        .element
    let prevCash = priorCash?.cashFundBalance ?? 0
    let newCash = isBuy ? prevCash - amt : prevCash + amt
    var cashEntry = FundEntry(
        date: entry.date,
        value: max(0, newCash),
        cash: max(0, newCash),
        action: isBuy ? .WITHDRAW : .DEPOSIT,
        amount: amt
    )
    cashEntry.fund_size = priorCash?.fund_size ?? 0
    cashEntry.notes = "Auto: \(entry.action?.rawValue ?? "") \(ticker) \(formatCurrency(amt))"
    return .success((cashFundId, cashEntry))
}

/// What editing or deleting a trade means for the cash fund it was mirrored to.
enum CashEditOutcome: Equatable {
    /// The cash moved is the same, or the trade has no automatic cash entry (it was
    /// imported, or the entry was edited by hand).
    case unchanged
    case updated([FundEntry])
    /// The right change can't be worked out. Cash is left alone and the user should check it.
    case needsReview
}

/// Cash-fund entries after a trade that was mirrored there by `buildCashSyncEntry` is edited
/// (`updated`) or deleted (`updated == nil`). Later balances move by the difference, up to
/// the next row that records a balance without a deposit or withdrawal.
///
/// Automatic entries don't name the trade that made them, so they are matched by date, ticker,
/// action, and amount. `funds` (as before the edit) shows whether every matching trade has its
/// own entry. If not, one was imported, and the entry may belong to the other trade.
func cashEntriesAfterTradeEdit(
    source: FundData, original: FundEntry, updated: FundEntry?, cashFund: FundData, funds: [FundData]
) -> CashEditOutcome {
    guard !source.config.managesOwnCash,
          cashFund.id == resolveCashFundId(config: source.config, platform: source.platform),
          cashFund.id != source.id, cashFund.config.fund_type == .cash,
          let amount = original.amount, amount > 0,
          let action = original.action, action == .BUY || action == .SELL else { return .unchanged }
    if let updated, updated.date == original.date, updated.action == action, updated.amount == amount { return .unchanged }

    let ticker = source.ticker.uppercased()
    func matches(_ entry: FundEntry, _ action: FundAction) -> Bool {
        entry.date == original.date && entry.action == action
            && abs((entry.amount ?? 0) - amount) < FundMath.currencyTolerance / 2
    }
    var entries = sortedChronologically(cashFund.entries)
    let mirrored: FundAction = action == .BUY ? .WITHDRAW : .DEPOSIT
    let candidates = entries.indices.filter {
        matches(entries[$0], mirrored) && entries[$0].notes?.hasPrefix("Auto: \(action.rawValue) \(ticker) ") == true
    }
    guard let index = candidates.last else { return .unchanged }
    let trades = funds.filter {
        !$0.config.managesOwnCash && $0.ticker.uppercased() == ticker
            && resolveCashFundId(config: $0.config, platform: $0.platform) == cashFund.id
    }.reduce(0) { $0 + $1.entries.filter { matches($0, action) }.count }
    guard trades == candidates.count else { return .needsReview }

    func shiftBalances(from start: Int, by change: Double) {
        for i in entries.indices.dropFirst(start) {
            guard entries[i].action != nil else { return }
            let balance = ((entries[i].cashFundBalance + change) * 100).rounded() / 100
            entries[i].value = balance
            entries[i].cash = balance
        }
    }
    /// A withdrawal larger than the cash held is saved with a zero balance, so the balances
    /// after it don't reflect its full amount.
    func isClamped(at index: Int) -> Bool {
        let before = index > 0 ? entries[index - 1].cashFundBalance : 0
        return entries[index].action == .WITHDRAW && entries[index].cashFundBalance == 0
            && before + FundMath.currencyTolerance / 2 < (entries[index].amount ?? 0)
    }
    guard !isClamped(at: index) else { return .needsReview }
    entries.remove(at: index)
    shiftBalances(from: index, by: action == .BUY ? amount : -amount)

    if let updated {
        var adjusted = cashFund
        adjusted.entries = entries
        if case .success(let write) = buildCashSyncEntry(source: source, entry: updated, cashFund: adjusted) {
            insertChronologically(write.entry, into: &entries)
            let position = (entries.lastIndex { $0.date <= write.entry.date } ?? entries.count - 1) + 1
            guard !isClamped(at: position - 1) else { return .needsReview }
            let moved = write.entry.amount ?? 0
            shiftBalances(from: position, by: write.entry.action == .WITHDRAW ? -moved : moved)
        }
    }
    // Recorded amounts that can't explain the balances need a person to look.
    return entries.contains { $0.cashFundBalance < 0 } ? .needsReview : .updated(entries)
}

// MARK: - Live Recommendation

/// Compute `fund`'s base state as of `asOfDate` for live-equity recommendations,
/// applying `externalCashAvailable` when the fund does not manage its own cash.
func baseFundStateForLiveEquity(
    fund: FundData,
    externalCashAvailable: Double?,
    asOfDate: String = todayString()
) -> FundState {
    var state = computeFundMetricsForFund(fund, asOfDate: asOfDate).state
    if !fund.config.managesOwnCash {
        state.cashAvailableUsd = externalCashAvailable ?? 0
    }
    return state
}

/// Apply a user-supplied `currentEquity` to a precomputed base `FundState` in O(1) time.
func fundStateForLiveEquity(baseState: FundState, currentEquity: Double) -> FundState {
    var state = baseState
    state.setActualValue(currentEquity)
    return state
}

/// `fund`'s state with a user-supplied current equity in place of the last recorded value,
/// so guided entry can recommend an action before the user records it. Cross-fund cash
/// (for `manage_cash=false` funds) is resolved by the caller.
func fundStateForLiveEquity(fund: FundData, currentEquity: Double, externalCashAvailable: Double?) -> FundState {
    let baseState = baseFundStateForLiveEquity(
        fund: fund,
        externalCashAvailable: externalCashAvailable
    )
    return fundStateForLiveEquity(baseState: baseState, currentEquity: currentEquity)
}

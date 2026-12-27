import Foundation

// MARK: - Interpolatable Columns

enum InterpolatableColumn: String, CaseIterable {
    case margin_available
    case margin_borrowed
    case fund_size
    case value

    var label: String {
        switch self {
        case .margin_available: return "Margin Available"
        case .margin_borrowed: return "Margin Borrowed"
        case .fund_size: return "Fund Size"
        case .value: return "Value"
        }
    }
}

struct InterpolateResult {
    let column: InterpolatableColumn
    let interpolated: Int
    let totalEntries: Int
    let knownValues: Int
}

// MARK: - Recalculate Fund Size

/// Recalculate fund_size and value for all entries based on trading activity and config.
/// Follows the web app's POST /funds/:id/recalculate, except that `value` is the equity
/// before each trade, which is what the rest of the engine expects.
func recalculateFundSize(entries: [FundEntry], config: FundConfig) -> [FundEntry] {
    let isAccumulate = config.accumulate == true
    let dividendReinvest = config.dividend_reinvest != false
    let interestReinvest = config.interest_reinvest != false
    let expenseFromFund = config.expense_from_fund != false

    // Pair each entry with its original index, then sort by date
    var indexed = entries.enumerated().map { (origIdx: $0.offset, entry: $0.element) }
    indexed.sort { $0.entry.date < $1.entry.date }

    var sumBuys = 0.0
    var sumSells = 0.0
    var sumDeposits = 0.0
    var sumWithdrawals = 0.0
    var sumDividends = 0.0
    var sumCashInterest = 0.0
    var sumExpenses = 0.0
    var sumShares = 0.0
    var tracksShares = false
    var baseFundSize = 0.0

    for i in 0..<indexed.count {
        let entry = indexed[i].entry

        // Equity is recorded BEFORE the trade: shares already held × price. The engine
        // applies the trade itself. Without share records there is nothing to compute it from.
        let sharesBefore = sumShares
        sumShares = shareBalance(after: entry, current: sumShares)
        tracksShares = tracksShares || sharesBefore != sumShares
        if tracksShares, let price = entry.price, price > 0 {
            indexed[i].entry.value = (sharesBefore * price * 100).rounded() / 100
        }

        // Check for full liquidation
        let isFullLiq = entry.action == .SELL && isShareOrValueLiquidation(shares: entry.shares, remainingShares: sumShares, value: indexed[i].entry.value, amount: entry.amount ?? 0)

        // Track action amounts
        if entry.action == .BUY, let amt = entry.amount {
            sumBuys += amt
        } else if entry.action == .SELL, let amt = entry.amount {
            if !isAccumulate || isFullLiq {
                sumSells += amt
            }
        } else if entry.action == .DEPOSIT, let amt = entry.amount {
            sumDeposits += amt
        } else if entry.action == .WITHDRAW, let amt = entry.amount {
            sumWithdrawals += amt
        }

        // Track dividends, interest, expenses
        if let div = entry.dividend, dividendReinvest {
            sumDividends += abs(div)
        }
        if let ci = entry.cash_interest, interestReinvest {
            sumCashInterest += abs(ci)
        }
        if let exp = entry.expense, expenseFromFund {
            sumExpenses += abs(exp)
        }

        let newFundSize = baseFundSize
            + sumBuys - sumSells
            + sumDeposits - sumWithdrawals
            + sumDividends + sumCashInterest
            - sumExpenses

        indexed[i].entry.fund_size = max(0, (newFundSize * 100).rounded() / 100)

        // After full liquidation, reset all cumulative values
        if isFullLiq {
            sumBuys = 0; sumSells = 0
            sumDeposits = 0; sumWithdrawals = 0
            sumDividends = 0; sumCashInterest = 0
            sumExpenses = 0; sumShares = 0
            baseFundSize = 0
        }
    }

    // Write results back to original positions by index
    var result = entries
    for item in indexed {
        result[item.origIdx].fund_size = item.entry.fund_size
        result[item.origIdx].value = item.entry.value
    }
    return result
}

// MARK: - Recalculate Prices

/// Recalculate price for all entries that have both amount and shares.
/// price = amount / |shares|, rounded to the fund's dollar_decimals.
func recalculateEntryPrices(entries: [FundEntry], dollarDecimals: Int) -> (entries: [FundEntry], updated: Int) {
    var result = entries
    var updated = 0
    let multiplier = pow(10.0, Double(dollarDecimals))
    for i in 0..<result.count {
        guard let amount = result[i].amount, amount > 0,
              let shares = result[i].shares, abs(shares) > 0 else { continue }
        let price = (amount / abs(shares) * multiplier).rounded() / multiplier
        if result[i].price != price {
            result[i].price = price
            updated += 1
        }
    }
    return (result, updated)
}

// MARK: - Interpolate Column

/// Interpolate missing values for a numeric column using linear interpolation by date.
/// Matches the web app's POST /funds/:id/interpolate logic.
func interpolateColumn(_ column: InterpolatableColumn, entries: [FundEntry]) -> (entries: [FundEntry], result: InterpolateResult) {
    guard !entries.isEmpty else {
        return (entries, InterpolateResult(column: column, interpolated: 0, totalEntries: 0, knownValues: 0))
    }

    // Pair each entry with a parseable date with its original index and day ordinal,
    // then sort monotonically. Entries with truly invalid dates are skipped rather than
    // silently mapped to day 0 and extrapolated.
    var indexed: [(origIdx: Int, day: Int, entry: FundEntry)] = entries.enumerated().compactMap { offset, entry in
        guard let day = flexibleGregorianDayOrdinal(entry.date) else { return nil }
        return (origIdx: offset, day: day, entry: entry)
    }
    indexed.sort { lhs, rhs in
        if lhs.day != rhs.day {
            return lhs.day < rhs.day
        }
        return lhs.origIdx < rhs.origIdx
    }

    // Collect known points in monotonic day order
    let knownPoints: [(day: Double, value: Double)] = indexed.compactMap { item in
        guard let value = getValue(item.entry, column: column) else { return nil }
        return (day: Double(item.day), value: value)
    }

    guard !knownPoints.isEmpty else {
        return (entries, InterpolateResult(column: column, interpolated: 0, totalEntries: entries.count, knownValues: 0))
    }

    var interpolated = 0
    var knownCursor = 0

    for i in 0..<indexed.count {
        if getValue(indexed[i].entry, column: column) != nil {
            continue
        }

        let entryDay = Double(indexed[i].day)

        // Advance cursor past all known points on or before entryDay
        while knownCursor < knownPoints.count && knownPoints[knownCursor].day <= entryDay {
            knownCursor += 1
        }

        let prevKnown = knownCursor > 0 ? knownPoints[knownCursor - 1] : nil
        let nextKnown = knownCursor < knownPoints.count ? knownPoints[knownCursor] : nil

        var interpolatedValue: Double?
        if let prev = prevKnown, let next = nextKnown {
            let dayDiff = next.day - prev.day
            let valueDiff = next.value - prev.value
            let entryDayDiff = entryDay - prev.day
            interpolatedValue = dayDiff > 0
                ? prev.value + (valueDiff * entryDayDiff / dayDiff)
                : prev.value
        } else if let prev = prevKnown {
            interpolatedValue = prev.value
        } else if let next = nextKnown {
            interpolatedValue = next.value
        }

        if let val = interpolatedValue {
            let rounded = (val * 100).rounded() / 100
            setValue(&indexed[i].entry, column: column, value: rounded)
            interpolated += 1
        }
    }

    // Write results back to original positions by index
    var result = entries
    for item in indexed {
        if let val = getValue(item.entry, column: column) {
            setValue(&result[item.origIdx], column: column, value: val)
        }
    }

    return (result, InterpolateResult(column: column, interpolated: interpolated, totalEntries: entries.count, knownValues: knownPoints.count))
}

// MARK: - Column Accessors

private func getValue(_ entry: FundEntry, column: InterpolatableColumn) -> Double? {
    switch column {
    case .margin_available: return entry.margin_available
    case .margin_borrowed: return entry.margin_borrowed
    case .fund_size: return entry.fund_size
    case .value: return entry.value
    }
}

private func setValue(_ entry: inout FundEntry, column: InterpolatableColumn, value: Double) {
    switch column {
    case .margin_available: entry.margin_available = value
    case .margin_borrowed: entry.margin_borrowed = value
    case .fund_size: entry.fund_size = value
    case .value: entry.value = value
    }
}

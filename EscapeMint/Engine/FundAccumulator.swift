import Foundation

// MARK: - Recorded Entry Values

extension FundEntry {
    /// Balance held by a cash fund after this entry. An explicit 0 is a real empty
    /// account, except on older entries that recorded cash=0 beside a non-zero value and
    /// fund_size, where 0 means "not set". A missing cash field uses fund_size, then value.
    var cashFundBalance: Double {
        let size = fund_size ?? 0
        guard let cash else { return size > 0 ? size : value }
        let isUnset = cash == 0 && value > 0 && size > 0
        return isUnset ? size : cash
    }

    /// Equity after this entry's trade. `value` is recorded before the action is applied.
    var postActionValue: Double {
        switch action {
        case .BUY: return value + (amount ?? 0)
        case .SELL: return max(0, value - (amount ?? 0))
        default: return value
        }
    }
}

// MARK: - Shared Fund Entry Accumulator

/// Running cost basis, income, and time-weighting shared by every cash, stock, and crypto
/// entry walk (fund metrics, entries table, charts, dashboard series), so those surfaces
/// cannot disagree. Derivatives funds use `DerivativesAccumulator`.
/// Entries must be applied in date order.
struct FundAccumulator {
    /// What one entry did to the position.
    struct Step {
        var extracted = 0.0
        var closedPosition = false
    }

    private let isCash: Bool
    private let isAccumulate: Bool

    private(set) var costBasis = 0.0
    private(set) var sumShares = 0.0
    private(set) var sumDividends = 0.0
    private(set) var sumExpenses = 0.0
    private(set) var sumCashInterest = 0.0
    private(set) var sumExtracted = 0.0
    private(set) var latestEntry: FundEntry?
    /// Capital × days up to `latestEntry`.
    private(set) var weightedCapital = 0.0

    private var totalBuys = 0.0
    private var totalSells = 0.0
    private var firstDate: String?
    private var cycleStartDate: String?
    private var closedCycleDays = 0
    private var hadFirstBuy = false

    init(config: FundConfig) {
        isCash = isCashFund(config.fund_type)
        isAccumulate = config.accumulate == true
    }

    @discardableResult
    mutating func apply(_ entry: FundEntry) -> Step {
        if let latestEntry {
            weightedCapital += capital * Double(max(0, daysBetween(latestEntry.date, entry.date)))
        }

        sumDividends += entry.dividend ?? 0
        sumExpenses += entry.expense ?? 0
        sumCashInterest += entry.cash_interest ?? 0

        var step = Step()
        switch entry.action {
        case .BUY:
            sumShares += abs(entry.shares ?? 0)
            if let amount = entry.amount {
                totalBuys += amount
                costBasis += amount
                if cycleStartDate == nil {
                    cycleStartDate = entry.date
                    hadFirstBuy = true
                }
            }
        case .SELL:
            sumShares -= abs(entry.shares ?? 0)
            if let amount = entry.amount { step = sell(entry, amount: amount) }
        default:
            break
        }

        firstDate = firstDate ?? entry.date
        latestEntry = entry
        return step
    }

    private mutating func sell(_ entry: FundEntry, amount: Double) -> Step {
        let isFullExit = isFullLiquidation(
            shares: entry.shares, value: entry.value, amount: amount,
            sumShares: sumShares, totalBuys: costBasis, totalSells: amount
        )
        let extracted: Double

        if isFullExit {
            extracted = amount - costBasis
            costBasis = 0
            totalBuys = 0
            totalSells = 0
            sumShares = 0
            if let start = cycleStartDate {
                closedCycleDays += max(0, daysBetween(start, entry.date))
                cycleStartDate = nil
            }
        } else if isAccumulate {
            extracted = amount
        } else {
            // Harvest mode returns cost in proportion to the share of the position sold.
            let basisReturned = costBasis * soldFraction(
                shares: entry.shares, remainingShares: sumShares,
                value: entry.value, amount: amount, costBasis: costBasis
            )
            extracted = amount - basisReturned
            costBasis -= basisReturned
            totalSells += amount
        }

        sumExtracted += extracted
        return Step(extracted: extracted, closedPosition: isFullExit)
    }

    // MARK: Derived values

    /// Capital at work now: the balance of a cash fund, or a trading fund's open cost basis.
    var capital: Double { isCash ? (latestEntry?.cashFundBalance ?? 0) : costBasis }

    private var netInvested: Double { max(0, totalBuys - totalSells) }

    /// Cash funds realize only interest, net of expenses.
    var realized: Double {
        sumCashInterest - sumExpenses + (isCash ? 0 : sumDividends + sumExtracted)
    }

    /// Days with capital deployed, or calendar days before the first buy.
    func activeDays(asOf date: String) -> Int {
        guard hadFirstBuy else { return max(1, daysBetween(firstDate ?? date, date)) }
        let openDays = cycleStartDate.map { max(0, daysBetween($0, date)) } ?? 0
        return max(1, closedCycleDays + openDays)
    }

    /// Fund totals as of `asOfDate`, after every applied entry.
    func position(config: FundConfig, asOfDate: String) -> FundPosition {
        let isClosed = config.status == .closed
        // No capital is deployed after a closed fund's last entry.
        let endDate = isClosed ? (latestEntry?.date ?? asOfDate) : asOfDate

        var fundSize = 0.0
        var currentValue = 0.0
        var cash = 0.0
        if !isClosed, isCash {
            cash = latestEntry?.cashFundBalance ?? 0
            currentValue = cash
            fundSize = latestEntry?.fund_size ?? cash
        } else if !isClosed {
            currentValue = latestEntry?.postActionValue ?? 0
            fundSize = latestEntry?.fund_size ?? (config.managesOwnCash ? 0 : netInvested)
            cash = config.managesOwnCash ? (latestEntry?.cash ?? max(0, fundSize - netInvested)) : 0
        }

        // Cash balances are weighted only up to the last recorded balance.
        var weighted = weightedCapital
        if !isCash, let latestEntry {
            weighted += costBasis * Double(max(0, daysBetween(latestEntry.date, endDate)))
        }

        return FundPosition(
            fundSize: fundSize,
            currentValue: currentValue,
            cash: cash,
            startInput: isCash ? cash : costBasis,
            realized: realized,
            unrealized: isCash ? 0 : currentValue - costBasis,
            weightedCapital: weighted,
            daysActive: activeDays(asOf: endDate)
        )
    }
}

/// Fund totals at one date.
struct FundPosition {
    let fundSize: Double
    let currentValue: Double
    let cash: Double
    let startInput: Double
    let realized: Double
    let unrealized: Double
    /// Capital × days; divide by `daysActive` for the time-weighted fund size.
    let weightedCapital: Double
    let daysActive: Int
}

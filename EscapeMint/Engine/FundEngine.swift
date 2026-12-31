import Foundation

// MARK: - Financial Constants

/// Shared thresholds and conversion factors used across fund computations.
/// Named here so the same tolerance/period is applied consistently everywhere.
enum FundMath {
    /// Days per year used for all APY annualization.
    static let daysPerYear = 365.0
    /// Share/contract balance below this magnitude is treated as a fully-closed position.
    static let shareDustThreshold = 0.0001
    /// Currency tolerance (1 cent) for value-based liquidation and cash-availability checks.
    static let currencyTolerance = 0.01
    /// Floor for a return rate before annualizing — caps a total loss at -99% so `pow` stays finite.
    static let minReturnRate = -0.99
}

// MARK: - Share Tracking & Liquidation Detection

func trackShares(trade: Trade, currentShares: Double) -> Double {
    guard let shares = trade.shares else { return currentShares }
    let sharesAbs = abs(shares)
    return currentShares + (trade.type == .sell ? -sharesAbs : sharesAbs)
}

/// Share/value-based liquidation test (no dollar-flow condition) used while walking
/// entries one cycle at a time. A SELL fully closes the position when the remaining
/// share balance is dust OR the sale covers all of the equity recorded before it.
func isShareOrValueLiquidation(shares: Double?, remainingShares: Double, value: Double, amount: Double) -> Bool {
    let hasShareTracking = shares != nil && (shares ?? 0) != 0
    let sharesLiquidated = hasShareTracking && abs(remainingShares) < FundMath.shareDustThreshold
    let valueLiquidated = value > 0 && value <= amount + FundMath.currencyTolerance
    return sharesLiquidated || valueLiquidated
}

/// Whether a SELL closes the position. When no equity was recorded, it is also closed once
/// sells meet or exceed buys. With recorded equity that dollar test is skipped: taking out
/// more than the original cost leaves a profitable position open. It is also skipped when
/// the sale recorded its shares and some are still held.
func isFullLiquidation(shares: Double?, value: Double, amount: Double, sumShares: Double, totalBuys: Double, totalSells: Double) -> Bool {
    if isShareOrValueLiquidation(shares: shares, remainingShares: sumShares, value: value, amount: amount) { return true }
    let stillHoldsShares = (shares ?? 0) != 0 && sumShares >= FundMath.shareDustThreshold
    return value <= 0 && totalSells >= totalBuys && !stillHoldsShares
}

func detectFullLiquidation(trade: Trade, sumShares: Double, totalBuys: Double, totalSells: Double) -> Bool {
    isFullLiquidation(shares: trade.shares, value: trade.value ?? 0, amount: trade.amountUsd, sumShares: sumShares, totalBuys: totalBuys, totalSells: totalSells)
}

/// Share of an open position sold by a partial SELL (0...1): by share count when tracked,
/// else by the equity recorded before the sale, else as if the sale was at cost.
func soldFraction(shares: Double?, remainingShares: Double, value: Double, amount: Double, costBasis: Double) -> Double {
    let sold = abs(shares ?? 0)
    if sold > 0, remainingShares > 0 { return sold / (remainingShares + sold) }
    let equity = value > 0 ? value : costBasis
    return equity > 0 ? min(1, amount / equity) : 1
}

// MARK: - Core Computations

/// Incremental expected-target accumulator using a discount-factor sum so each
/// chronological trade updates state in O(1) and `target(asOf:)` evaluates in O(1).
/// Trades must be applied in chronological order.
struct ExpectedTargetAccumulator {
    private let targetApy: Double
    private let isAccumulateMode: Bool
    private var epochDate: String?
    private var discountedSum = 0.0
    private var startInput = 0.0
    private var totalBuys = 0.0
    private var totalSells = 0.0
    private var sumShares = 0.0

    init(config: FundConfig) {
        self.targetApy = config.target_apy ?? 0
        self.isAccumulateMode = config.accumulate == true
    }

    mutating func apply(_ trade: Trade) {
        sumShares = trackShares(trade: trade, currentShares: sumShares)

        if trade.type == .buy {
            totalBuys += trade.amountUsd
            startInput += trade.amountUsd
            if targetApy != 0 {
                if let epoch = epochDate {
                    let days = Double(daysBetween(epoch, trade.date))
                    let contribution = days == 0
                        ? trade.amountUsd
                        : trade.amountUsd * pow(1.0 + targetApy, -days / FundMath.daysPerYear)
                    discountedSum += contribution
                } else {
                    epochDate = trade.date
                    discountedSum = trade.amountUsd
                }
            }
        } else {
            totalSells += trade.amountUsd
            if detectFullLiquidation(trade: trade, sumShares: sumShares, totalBuys: totalBuys, totalSells: totalSells) {
                epochDate = nil
                discountedSum = 0
                startInput = 0
                totalBuys = 0
                totalSells = 0
                sumShares = 0
            } else if isAccumulateMode {
                totalSells = 0
            } else if startInput > 0 {
                let sellFraction = soldFraction(
                    shares: trade.shares, remainingShares: sumShares,
                    value: trade.value ?? 0, amount: trade.amountUsd, costBasis: startInput
                )
                discountedSum *= (1 - sellFraction)
                startInput = max(0, startInput * (1 - sellFraction))
            }
        }
    }

    func target(asOf date: String) -> Double {
        if targetApy == 0 { return startInput }
        guard let epochDate, discountedSum != 0 else { return 0 }
        let days = Double(daysBetween(epochDate, date))
        return days == 0 ? discountedSum : discountedSum * pow(1.0 + targetApy, days / FundMath.daysPerYear)
    }
}

func computeExpectedTarget(config: FundConfig, trades: [Trade], asOfDate: String) -> Double {
    let targetApy = config.target_apy ?? 0
    var startInput = 0.0
    var expectedGain = 0.0
    var totalBuys = 0.0
    var totalSells = 0.0
    var sumShares = 0.0

    let sorted = trades.sorted { $0.date < $1.date }

    for trade in sorted {
        let tradeDays = daysBetween(trade.date, asOfDate)
        if tradeDays < 0 { continue }

        sumShares = trackShares(trade: trade, currentShares: sumShares)

        if trade.type == .buy {
            totalBuys += trade.amountUsd
            startInput += trade.amountUsd
            let gain = trade.amountUsd * (pow(1.0 + targetApy, Double(tradeDays) / FundMath.daysPerYear) - 1.0)
            expectedGain += gain
        } else {
            totalSells += trade.amountUsd
            if detectFullLiquidation(trade: trade, sumShares: sumShares, totalBuys: totalBuys, totalSells: totalSells) {
                startInput = 0
                expectedGain = 0
                totalBuys = 0
                totalSells = 0
                sumShares = 0
            } else {
                let isAccumulateMode = config.accumulate == true
                if isAccumulateMode {
                    totalSells = 0
                } else if startInput > 0 {
                    let sellFraction = soldFraction(
                        shares: trade.shares, remainingShares: sumShares,
                        value: trade.value ?? 0, amount: trade.amountUsd, costBasis: startInput
                    )
                    expectedGain *= (1 - sellFraction)
                    startInput = max(0, startInput * (1 - sellFraction))
                }
            }
        }
    }

    return startInput + expectedGain
}

func computeCashAvailable(config: FundConfig, trades: [Trade], cashflows: [CashFlow], dividends: [Dividend], expenses: [Expense], asOfDate: String) -> Double {
    var cash = 0.0

    // A ledger of what was paid and received, not cost basis: sale profit is spendable cash.
    for trade in trades where daysBetween(trade.date, asOfDate) >= 0 {
        cash += trade.type == .buy ? -trade.amountUsd : trade.amountUsd
    }

    for cf in cashflows where daysBetween(cf.date, asOfDate) >= 0 {
        if cf.type == .deposit { cash += cf.amountUsd }
        else { cash -= cf.amountUsd }
    }

    let dividendReinvest = config.dividend_reinvest != false
    let interestReinvest = config.interest_reinvest != false
    let expenseFromFund = config.expense_from_fund != false

    if dividendReinvest {
        for d in dividends where daysBetween(d.date, asOfDate) >= 0 {
            cash += d.amountUsd
        }
    }

    if interestReinvest {
        cash += computeCashInterest(config: config, trades: trades, cashflows: cashflows, asOfDate: asOfDate)
    }

    if expenseFromFund {
        for e in expenses where daysBetween(e.date, asOfDate) >= 0 {
            cash -= e.amountUsd
        }
    }

    return max(0, cash)
}

func computeCashInterest(config: FundConfig, trades: [Trade], cashflows: [CashFlow], asOfDate: String) -> Double {
    let cashApy = config.cash_apy ?? 0
    if cashApy == 0 { return 0 }

    var events: [(date: String, sign: Double, amount: Double)] = []

    for trade in trades {
        events.append((trade.date, trade.type == .buy ? -1 : 1, trade.amountUsd))
    }
    for cf in cashflows {
        events.append((cf.date, cf.type == .deposit ? 1 : -1, cf.amountUsd))
    }

    events.sort { $0.date < $1.date }

    var totalInterest = 0.0
    var currentCash = 0.0
    var lastDate = events.first?.date ?? asOfDate

    for event in events {
        if daysBetween(event.date, asOfDate) < 0 { continue }
        let periodDays = daysBetween(lastDate, event.date)
        if periodDays < 0 { continue }

        if periodDays > 0 && currentCash > 0 {
            totalInterest += currentCash * (pow(1.0 + cashApy, Double(periodDays) / FundMath.daysPerYear) - 1.0)
        }

        currentCash += event.sign * event.amount
        currentCash = max(0, currentCash)
        lastDate = event.date
    }

    let finalDays = daysBetween(lastDate, asOfDate)
    if finalDays > 0 && currentCash > 0 {
        totalInterest += currentCash * (pow(1.0 + cashApy, Double(finalDays) / FundMath.daysPerYear) - 1.0)
    }

    return totalInterest
}

// MARK: - Closed Fund Metrics

func computeClosedFundMetrics(trades: [Trade], dividends: [Dividend], expenses: [Expense], cashInterest: Double, startDate: String, endDate: String) -> ClosedFundMetrics {
    var totalInvested = 0.0
    var totalReturned = 0.0

    for trade in trades {
        if trade.type == .buy { totalInvested += trade.amountUsd }
        else { totalReturned += trade.amountUsd }
    }

    let totalDividends = dividends.reduce(0.0) { $0 + $1.amountUsd }
    let totalExpenses = expenses.reduce(0.0) { $0 + $1.amountUsd }
    let netGain = totalReturned + totalDividends + cashInterest - totalExpenses - totalInvested
    let returnPct = totalInvested > 0 ? netGain / totalInvested : 0
    let durationDays = daysBetween(startDate, endDate)
    let clampedReturn = max(FundMath.minReturnRate, returnPct)
    let apy = durationDays > 3 ? pow(1.0 + clampedReturn, FundMath.daysPerYear / Double(durationDays)) - 1.0 : clampedReturn

    return ClosedFundMetrics(
        totalInvestedUsd: totalInvested,
        totalReturnedUsd: totalReturned,
        totalDividendsUsd: totalDividends,
        totalCashInterestUsd: cashInterest,
        totalExpensesUsd: totalExpenses,
        netGainUsd: netGain,
        returnPct: returnPct,
        apy: apy,
        startDate: startDate,
        endDate: endDate,
        durationDays: durationDays
    )
}

// MARK: - Recommendation

func computeLimit(config: FundConfig, state: FundState) -> Double {
    let minUsd = config.input_min_usd ?? 0
    let midUsd = config.input_mid_usd ?? 0
    let maxUsd = config.input_max_usd ?? 0
    let maxAtPct = config.max_at_pct ?? -0.25

    if state.startInputUsd == 0 { return minUsd }
    if state.gainUsd < 0 && state.gainPct <= maxAtPct { return maxUsd }
    if state.gainUsd < 0 { return midUsd }
    return minUsd
}

func computeRecommendation(config: FundConfig, state: FundState, fallback: FallbackContext? = nil) -> Recommendation? {
    guard let fundType = config.fund_type else { return nil }
    if isCashFund(fundType) { return nil }
    if fundType == .derivatives { return nil }
    if config.status == .closed { return nil }

    let features = getFeatures(fundType)
    guard features.allowsRecommendations else { return nil }

    let limit = computeLimit(config: config, state: state)

    // Special case: no investment yet, recommend initial BUY
    if state.startInputUsd == 0 && state.actualValueUsd == 0 {
        // Check if cash is available (either in-fund or platform-level)
        if state.cashAvailableUsd < FundMath.currencyTolerance {
            return Recommendation(action: .HOLD, amount: 0,
                                  reasoning: "No cash available. Deposit funds to your platform cash account before your first DCA purchase.")
        }
        let buyAmount = min(limit, state.cashAvailableUsd)
        return routedBuy(
            Recommendation(action: .BUY, amount: buyAmount,
                           reasoning: "No position yet. System calculates initial DCA of \(formatCurrency(buyAmount))."),
            config: config,
            fallback: fallback
        )
    }

    // SELL: above target by more than min_profit AND in profit
    let minProfit = config.min_profit_usd ?? 0
    if state.targetDiffUsd > minProfit && state.gainUsd > 0 {
        let accumulate = config.accumulate == true
        let sellAmount = accumulate ? limit : state.actualValueUsd
        let prefix = "Above target by \(formatCurrency(state.targetDiffUsd)) (> \(formatCurrency(minProfit)) threshold)."
        let reasoning = accumulate
            ? "\(prefix) Rules calculate sell of \(formatCurrency(sellAmount))."
            : "\(prefix) Rules calculate full harvest of \(formatCurrency(state.actualValueUsd))."
        return Recommendation(action: .SELL, amount: sellAmount, reasoning: reasoning)
    }

    // BUY: below or at target
    let buyAmount = min(limit, state.cashAvailableUsd)

    // No cash available — HOLD
    if buyAmount < FundMath.currencyTolerance {
        return Recommendation(action: .HOLD, amount: 0, reasoning: "No cash available for DCA. Deposit funds to your platform cash account.")
    }

    let reasoning: String
    if state.gainUsd < 0 && state.gainPct < (config.max_at_pct ?? -0.25) {
        reasoning = "Significant loss (\(formatPercent(state.gainPct))). Rules calculate max DCA of \(formatCurrency(limit))."
    } else if state.gainUsd < 0 {
        reasoning = "Below cost basis (\(formatPercent(state.gainPct)) loss). Rules calculate mid DCA of \(formatCurrency(limit))."
    } else {
        reasoning = "On track or above cost. Rules calculate min DCA of \(formatCurrency(limit))."
    }

    return routedBuy(
        Recommendation(action: .BUY, amount: buyAmount, reasoning: reasoning),
        config: config,
        fallback: fallback
    )
}

/// Leaves the dollar amount alone. A routed buy is the same size, placed in the 1x ticker.
/// Sells are not redirected, and nothing here borrows.
private func routedBuy(_ recommendation: Recommendation, config: FundConfig, fallback: FallbackContext?) -> Recommendation {
    guard recommendation.action == .BUY, recommendation.amount > 0, config.fallbackEnabled, let fallback else {
        return recommendation
    }
    let decision = evaluateFallback(
        rule: FallbackRule(
            enabled: true,
            drawdownThreshold: config.fallbackDrawdownThreshold,
            movingAverageBars: fallback.movingAverageBars
        ),
        leveragedPrices: fallback.leveragedPrices,
        underlyingCloses: fallback.underlyingCloses,
        costBasisDrawdown: fallback.costBasisDrawdown
    )
    guard decision.route == .underlying else { return recommendation }
    let ticker = fallback.routeTicker.uppercased()
    let reason: String
    if decision.belowMovingAverage {
        reason = "the underlying is below its moving average"
    } else {
        reason = "the 3x fund is down \(formatPercent(decision.priceDrawdown)) from its trend peak or cost basis"
    }
    return Recommendation(
        action: recommendation.action,
        amount: recommendation.amount,
        reasoning: recommendation.reasoning + " 1x fallback: route this buy to \(ticker) because \(reason). This does not use margin.",
        routeTicker: ticker
    )
}

// MARK: - Per-Fund APY

func computeCompoundAPY(_ returnPct: Double, _ days: Int) -> Double {
    guard days > 0 else { return 0 }
    return pow(1.0 + max(FundMath.minReturnRate, returnPct), FundMath.daysPerYear / Double(days)) - 1.0
}

func computeProjectedAnnualReturn(_ currentValue: Double, _ realizedAPY: Double) -> Double {
    currentValue * realizedAPY
}

/// Single-pass expected-target accumulator for a fixed `asOfDate`.
/// Uses the exact per-trade `asOfDate` gain arithmetic of `computeExpectedTarget` so
/// floating-point rounding at strict recommendation thresholds and edge cases (such as
/// `target_apy == -1.0`, i.e. -100%) are bit-for-bit identical to `computeExpectedTarget`
/// without allocating or re-sorting a `[Trade]` array.
/// Trades must be applied in chronological order with `tradeDays = daysBetween(trade.date, asOfDate) >= 0`.
private struct AsOfExpectedTargetAccumulator {
    private let targetApy: Double
    private let isAccumulateMode: Bool
    private var startInput = 0.0
    private var expectedGain = 0.0
    private var totalBuys = 0.0
    private var totalSells = 0.0
    private var sumShares = 0.0

    init(config: FundConfig) {
        self.targetApy = config.target_apy ?? 0
        self.isAccumulateMode = config.accumulate == true
    }

    mutating func apply(_ trade: Trade, tradeDays: Int) {
        sumShares = trackShares(trade: trade, currentShares: sumShares)

        if trade.type == .buy {
            totalBuys += trade.amountUsd
            startInput += trade.amountUsd
            let gain = trade.amountUsd * (pow(1.0 + targetApy, Double(tradeDays) / FundMath.daysPerYear) - 1.0)
            expectedGain += gain
        } else {
            totalSells += trade.amountUsd
            if detectFullLiquidation(trade: trade, sumShares: sumShares, totalBuys: totalBuys, totalSells: totalSells) {
                startInput = 0
                expectedGain = 0
                totalBuys = 0
                totalSells = 0
                sumShares = 0
            } else if isAccumulateMode {
                totalSells = 0
            } else if startInput > 0 {
                let sellFraction = soldFraction(
                    shares: trade.shares, remainingShares: sumShares,
                    value: trade.value ?? 0, amount: trade.amountUsd, costBasis: startInput
                )
                expectedGain *= (1 - sellFraction)
                startInput = max(0, startInput * (1 - sellFraction))
            }
        }
    }

    var target: Double { startInput + expectedGain }
}

/// Single-pass cash-interest accumulator matching `computeCashInterest` without allocating
/// or sorting an `[events]` array.
/// Entries must be applied in chronological order and already filtered to `daysBetween(entry.date, asOfDate) >= 0`.
/// Because `computeCashInterest` appends all trades before all cashflows and stably sorts by date,
/// same-date cashflows are buffered in a reused array and applied in exact order with per-event
/// `max(0, currentCash)` clamping before advancing to the next date (or `asOfDate`).
private struct CashInterestAccumulator {
    let isActive: Bool
    private let cashApy: Double

    private var totalInterest = 0.0
    private var currentCash = 0.0
    private var lastEventDate: String?
    private var sameDayCashFlows: [Double] = []

    init(config: FundConfig) {
        let interestReinvest = config.interest_reinvest != false
        let apy = config.cash_apy ?? 0
        self.cashApy = apy
        self.isActive = interestReinvest && apy != 0
    }

    mutating func apply(_ entry: FundEntry) {
        guard isActive, let amount = entry.amount, amount != 0 else { return }
        switch entry.action {
        case .BUY:
            applyInterestEvent(date: entry.date, delta: -amount, isTrade: true)
        case .SELL:
            applyInterestEvent(date: entry.date, delta: amount, isTrade: true)
        case .HOLD:
            // Matches entriesToCashFlows: amount > 0 => deposit(+abs), amount < 0 => withdrawal(-abs).
            applyInterestEvent(date: entry.date, delta: amount > 0 ? abs(amount) : -abs(amount), isTrade: false)
        case .DEPOSIT:
            applyInterestEvent(date: entry.date, delta: amount, isTrade: false)
        case .WITHDRAW:
            applyInterestEvent(date: entry.date, delta: -amount, isTrade: false)
        default:
            break
        }
    }

    private mutating func flushPendingCashFlows() {
        guard !sameDayCashFlows.isEmpty else { return }
        for delta in sameDayCashFlows {
            currentCash += delta
            currentCash = max(0, currentCash)
        }
        sameDayCashFlows.removeAll(keepingCapacity: true)
    }

    private mutating func applyInterestEvent(date: String, delta: Double, isTrade: Bool) {
        if let lastDate = lastEventDate {
            if date != lastDate {
                let periodDays = daysBetween(lastDate, date)
                if periodDays < 0 { return }
                flushPendingCashFlows()
                if periodDays > 0 && currentCash > 0 {
                    totalInterest += currentCash * (pow(1.0 + cashApy, Double(periodDays) / FundMath.daysPerYear) - 1.0)
                }
                lastEventDate = date
            }
        } else {
            lastEventDate = date
        }

        if isTrade {
            currentCash += delta
            currentCash = max(0, currentCash)
        } else {
            sameDayCashFlows.append(delta)
        }
    }

    func interest(asOf asOfDate: String) -> Double {
        guard isActive, let lastDate = lastEventDate else { return 0 }
        var finalCash = currentCash
        for delta in sameDayCashFlows {
            finalCash += delta
            finalCash = max(0, finalCash)
        }
        var interest = totalInterest
        let finalDays = daysBetween(lastDate, asOfDate)
        if finalDays > 0 && finalCash > 0 {
            interest += finalCash * (pow(1.0 + cashApy, Double(finalDays) / FundMath.daysPerYear) - 1.0)
        }
        return interest
    }
}

/// Computes cash available directly over `entries` in the exact category order of
/// `computeCashAvailable` (trades, cashflows, dividends, cash interest, expenses, then
/// `max(0, cash)`) without allocating intermediate `[Trade]`, `[CashFlow]`, `[Dividend]`,
/// or `[Expense]` arrays.
private func computeCashAvailableDirect(
    config: FundConfig,
    entries: [FundEntry],
    asOfOrdinal: Int?,
    cashInterest: Double
) -> Double {
    @inline(__always)
    func isOnOrBeforeAsOf(_ date: String) -> Bool {
        guard let asOfOrdinal, let entryOrdinal = gregorianDayOrdinal(date) else {
            return true
        }
        return asOfOrdinal - entryOrdinal >= 0
    }

    var cash = 0.0

    for entry in entries {
        guard let amount = entry.amount, amount != 0,
              entry.action == .BUY || entry.action == .SELL,
              isOnOrBeforeAsOf(entry.date) else { continue }
        cash += entry.action == .BUY ? -amount : amount
    }

    for entry in entries {
        guard let amount = entry.amount, amount != 0 else { continue }
        switch entry.action {
        case .HOLD:
            guard isOnOrBeforeAsOf(entry.date) else { continue }
            cash += amount > 0 ? abs(amount) : -abs(amount)
        case .DEPOSIT:
            guard isOnOrBeforeAsOf(entry.date) else { continue }
            cash += amount
        case .WITHDRAW:
            guard isOnOrBeforeAsOf(entry.date) else { continue }
            cash -= amount
        default:
            continue
        }
    }

    if config.dividend_reinvest != false {
        for entry in entries {
            guard let dividend = entry.dividend, dividend > 0,
                  isOnOrBeforeAsOf(entry.date) else { continue }
            cash += dividend
        }
    }

    if config.interest_reinvest != false {
        cash += cashInterest
    }

    if config.expense_from_fund != false {
        for entry in entries {
            guard let expense = entry.expense, expense > 0,
                  isOnOrBeforeAsOf(entry.date) else { continue }
            cash -= expense
        }
    }

    return max(0, cash)
}

// MARK: - Full Fund Metrics

func computeFundMetricsForFund(_ fund: FundData, asOfDate: String) -> (metrics: FundMetrics, state: FundState) {
    let config = fund.config

    // Derivatives funds have entirely different semantics — handle separately
    if config.fund_type == .derivatives {
        return computeDerivativesFundMetrics(fund, asOfDate: asOfDate)
    }

    let isCash = isCashFund(config.fund_type)
    // Only compute expectedTarget/cashAvailable for recommendation engine (active non-cash funds)
    let needsRecommendation = config.status != .closed && !isCash && config.fund_type != .derivatives
    let asOfOrdinal = needsRecommendation ? gregorianDayOrdinal(asOfDate) : nil
    var acc = FundAccumulator(config: config)
    var expectedTargetAcc = AsOfExpectedTargetAccumulator(config: config)
    var cashInterestAcc = CashInterestAccumulator(config: config)

    for entry in sortedChronologically(fund.entries) {
        acc.apply(entry)
        if needsRecommendation {
            let entryDays: Int
            if let asOfOrdinal, let entryOrdinal = gregorianDayOrdinal(entry.date) {
                entryDays = asOfOrdinal - entryOrdinal
            } else {
                entryDays = 0
            }
            if entryDays >= 0 {
                if let trade = entryToTrade(entry) {
                    expectedTargetAcc.apply(trade, tradeDays: entryDays)
                }
                if cashInterestAcc.isActive {
                    cashInterestAcc.apply(entry)
                }
            }
        }
    }

    let position = acc.position(config: config, asOfDate: asOfDate)
    let currentValue = position.currentValue
    let costBasis = acc.costBasis
    let realized = position.realized
    let daysActive = position.daysActive
    let twfs = position.weightedCapital / Double(daysActive)

    // APY
    var realizedAPY = 0.0
    var liquidAPY = 0.0

    if isCash {
        let denominator = twfs > 0 ? twfs : (position.fundSize > 0 ? position.fundSize : 1)
        if abs(realized) >= FundMath.currencyTolerance {
            realizedAPY = computeCompoundAPY(realized / denominator, daysActive)
            liquidAPY = realizedAPY
        }
    } else {
        let denominator = twfs > 0 ? twfs : (costBasis > 0 ? costBasis : 1)
        realizedAPY = computeCompoundAPY(realized / denominator, daysActive)
        liquidAPY = computeCompoundAPY((realized + position.unrealized) / denominator, daysActive)
    }

    let gainUsd = isCash ? realized : position.unrealized
    let projectedAnnualReturn = computeProjectedAnnualReturn(currentValue, realizedAPY)

    let expectedTarget = needsRecommendation ? expectedTargetAcc.target : 0.0
    let cashAvailable = needsRecommendation
        ? computeCashAvailableDirect(
            config: config,
            entries: fund.entries,
            asOfOrdinal: asOfOrdinal,
            cashInterest: cashInterestAcc.interest(asOf: asOfDate)
        )
        : position.cash

    // Recommendation decisions must use the open position's cost basis, not net
    // invested after prior harvests. Otherwise realized profit can mask a current
    // unrealized loss and incorrectly permit a SELL recommendation.
    var state = FundState(
        cashAvailableUsd: cashAvailable,
        expectedTargetUsd: expectedTarget,
        startInputUsd: position.startInput,
        cashInterestUsd: acc.sumCashInterest,
        realizedGainsUsd: realized
    )
    state.setActualValue(currentValue)

    let metrics = FundMetrics(
        id: fund.id,
        platform: fund.platform,
        ticker: fund.ticker,
        status: config.status ?? .active,
        fundType: config.fund_type ?? .stock,
        category: config.category,
        fundSize: position.fundSize,
        currentValue: currentValue,
        startInput: position.startInput,
        daysActive: daysActive,
        timeWeightedFundSize: twfs,
        realizedGains: realized,
        unrealizedGains: position.unrealized,
        realizedAPY: realizedAPY,
        liquidAPY: liquidAPY,
        projectedAnnualReturn: projectedAnnualReturn,
        gainUsd: gainUsd,
        gainPct: state.gainPct,
        totalDividends: acc.sumDividends,
        totalExpenses: acc.sumExpenses,
        totalCashInterest: acc.sumCashInterest,
        cash: position.cash,
        fundShares: 0,
        fundSharesPct: 0
    )
    return (metrics, state)
}

// MARK: - Cash Fund Resolution

/// Existing cash fund that a new fund on `platform` should use, or nil when the platform
/// has none. The default id wins; a renamed or custom-named cash fund is used otherwise.
func existingCashFundId(platform: String, funds: [FundData]) -> String? {
    let cashFunds = funds.filter { $0.platform.lowercased() == platform && $0.config.fund_type == .cash }
    let defaultId = resolveCashFundId(config: FundConfig(), platform: platform)
    return (cashFunds.first { $0.id == defaultId } ?? cashFunds.first)?.id
}

/// Resolve the cash fund ID for a fund that doesn't manage its own cash.
func resolveCashFundId(config: FundConfig, platform: String) -> String {
    config.cash_fund ?? "\(platform)-cash"
}

/// Cash available in a platform's cash fund; 0 when the platform has none.
func platformCashBalance(_ cashFund: FundData?) -> Double {
    cashFund?.entries.latestByDate?.cashFundBalance ?? 0
}

// MARK: - Actionable Funds (Attention Alerts)

struct ActionableFund: Identifiable {
    let id: String
    let fund: FundData
    let daysOverdue: Int      // positive = overdue, 0 = due today, negative = upcoming
    let intervalDays: Int
    let needsCashDeposit: Bool // true = this is a cash fund that needs funding

    init(id: String, fund: FundData, daysOverdue: Int, intervalDays: Int, needsCashDeposit: Bool = false) {
        self.id = id
        self.fund = fund
        self.daysOverdue = daysOverdue
        self.intervalDays = intervalDays
        self.needsCashDeposit = needsCashDeposit
    }

    var urgency: Urgency {
        if needsCashDeposit { return .overdue }
        if daysOverdue > 0 { return .overdue }
        if daysOverdue == 0 { return .dueToday }
        return .upcoming
    }

    enum Urgency {
        case overdue, dueToday, upcoming
    }
}

/// Evaluates whether a single trading fund is due for a DCA action on `today`,
/// returning `(daysOverdue, intervalDays)` when due or `nil` when not actionable.
/// Closed, cash, derivatives, non-positive-interval, and non-trading-day stock funds
/// are never due by schedule (cash deposit needs are derived across funds in `computeActionableFunds`).
func tradingFundDueStatus(_ fund: FundData, today: String) -> (daysOverdue: Int, intervalDays: Int)? {
    let config = fund.config
    guard config.status != .closed,
          !isCashFund(config.fund_type),
          config.fund_type != .derivatives,
          let intervalDays = config.interval_days,
          intervalDays > 0 else { return nil }

    // Stock funds: skip on weekends and US market holidays
    if config.fund_type == .stock && !isStockTradingDay(today) { return nil }

    let daysOverdue: Int
    if let lastEntry = fund.entries.last {
        daysOverdue = daysBetween(lastEntry.date, today) - intervalDays
    } else {
        // New fund with no entries — always due
        daysOverdue = 0
    }
    guard daysOverdue >= 0 else { return nil }
    return (daysOverdue, intervalDays)
}

func computeActionableFunds(
    _ funds: [FundData],
    asOfDate: String? = nil,
    latestEntryByFundId: [String: FundEntry]? = nil
) -> [ActionableFund] {
    let today = asOfDate ?? todayString()
    let fundById = Dictionary(uniqueKeysWithValues: funds.map { ($0.id, $0) })
    var lazyLatestByFundId: [String: FundEntry?] = [:]

    func latestEntry(for fundId: String) -> FundEntry? {
        if let latestEntryByFundId {
            return latestEntryByFundId[fundId]
        }
        if let cached = lazyLatestByFundId[fundId] {
            return cached
        }
        let computed = fundById[fundId]?.entries.latestByDate
        lazyLatestByFundId[fundId] = computed
        return computed
    }

    var results: [ActionableFund] = []
    var cashFundsNeeded: Set<String> = [] // platform cash fund IDs that need deposits

    // First pass: find trading funds that are actionable
    for fund in funds {
        guard let due = tradingFundDueStatus(fund, today: today) else { continue }
        let config = fund.config

        // Check if this fund needs platform cash.
        // A fund only requires the cash fund to be funded if it can't cover
        // the buy from other sources (e.g. available margin). If margin is
        // enabled and has headroom, the trading fund can execute without the
        // cash fund holding a balance, so don't trigger a cash-deposit alert.
        if config.manage_cash == false {
            let cashFundId = resolveCashFundId(config: config, platform: fund.platform)
            var effectiveAvailable = latestEntry(for: cashFundId)?.cashFundBalance ?? 0
            if config.margin_enabled == true,
               let latestEntry = latestEntry(for: fund.id),
               let marginAvail = latestEntry.margin_available, marginAvail > 0 {
                effectiveAvailable += marginAvail
            }

            if effectiveAvailable < FundMath.currencyTolerance {
                cashFundsNeeded.insert(cashFundId)
            }
        }

        results.append(ActionableFund(id: fund.id, fund: fund, daysOverdue: due.daysOverdue, intervalDays: due.intervalDays))
    }

    // Second pass: add cash funds that need deposits (at the top)
    var cashActions: [ActionableFund] = []
    for cashId in cashFundsNeeded {
        if let cashFund = fundById[cashId] {
            cashActions.append(ActionableFund(id: cashFund.id, fund: cashFund, daysOverdue: 0, intervalDays: 1, needsCashDeposit: true))
        }
    }

    // Cash funds needing deposits first, then trading funds sorted by overdue
    return cashActions.sorted { $0.fund.platform < $1.fund.platform }
        + results.sorted { $0.daysOverdue > $1.daysOverdue }
}

// MARK: - Per-Entry Computed Data (for entries table columns)

struct ComputedEntryRow: Equatable {
    let extracted: Double
    let realized: Double
    let liquidPnl: Double
    let realizedApy: Double
    let liquidApy: Double
    let isClosingEntry: Bool
    let invested: Double
    let unrealized: Double
    let sumShares: Double
    let sumExtracted: Double
    let sumExpenses: Double
    let sumCashInterest: Double
    let sumDividends: Double
}

func computeEntryRows(entries: [FundEntry], config: FundConfig) -> [ComputedEntryRow] {
    // Derivatives funds use chart data for per-entry metrics
    if config.fund_type == .derivatives {
        return computeDerivativesEntryRows(entries: entries)
    }

    let isCash = isCashFund(config.fund_type)
    var acc = FundAccumulator(config: config)

    return entries.enumerated().map { index, entry in
        // Days are counted before the entry so a first buy or a closing sale is still
        // measured over the period that led up to it.
        let activeDays = acc.activeDays(asOf: entry.date)
        let step = acc.apply(entry)

        let realized = acc.realized
        let unrealized = isCash ? 0 : entry.postActionValue - acc.costBasis
        let liquidPnl = unrealized + realized

        // Compound APY on time-weighted capital
        let timeWeighted = acc.weightedCapital / Double(activeDays)
        let basis = timeWeighted > 0 ? timeWeighted : acc.capital
        let hasBasis = index > 0 && basis > 0

        return ComputedEntryRow(
            extracted: step.extracted,
            realized: realized,
            liquidPnl: liquidPnl,
            realizedApy: hasBasis ? computeCompoundAPY(realized / basis, activeDays) : 0,
            liquidApy: hasBasis ? computeCompoundAPY(liquidPnl / basis, activeDays) : 0,
            isClosingEntry: step.closedPosition,
            invested: acc.costBasis,
            unrealized: unrealized,
            sumShares: acc.sumShares,
            sumExtracted: acc.sumExtracted,
            sumExpenses: acc.sumExpenses,
            sumCashInterest: acc.sumCashInterest,
            sumDividends: acc.sumDividends
        )
    }
}

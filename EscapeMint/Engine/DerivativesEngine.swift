// MARK: - Shared Derivatives Entry Accumulator

/// Running position/PnL state shared by every derivatives entry walk (fund metrics,
/// per-entry rows, and chart data). `apply(_:)` advances the accumulator over a single
/// entry, applying the one canonical action switch so a new action type or rule change
/// lives in exactly one place.
struct DerivativesAccumulator {
    var position = 0.0
    var marginBalance = 0.0
    var lastTradePrice = 0.0 // per-contract price for unrealized estimation
    var cumFunding = 0.0
    var cumInterest = 0.0
    var cumRebates = 0.0
    var cumFees = 0.0
    var cumRealized = 0.0
    var totalBuyCost = 0.0
    var totalBuyContracts = 0.0

    private(set) var firstDate: String?
    private(set) var latestEntry: FundEntry?
    // Cycle-based daysActive (derivatives: a BUY opens a cycle, every SELL closes it)
    private var cycleStartDate: String?
    private var cumulativeActiveDays = 0.0

    /// Advance the accumulator over one entry. Pure with respect to external state —
    /// it only mutates `self`. Entries must be applied in chronological order.
    mutating func apply(_ entry: FundEntry) {
        let contracts = entry.contracts ?? 0
        let amount = entry.amount ?? 0
        let fee = entry.fee ?? 0
        let tradePrice = entry.price ?? 0

        switch entry.action {
        case .DEPOSIT:
            marginBalance += abs(amount)
        case .WITHDRAW:
            marginBalance -= abs(amount)
        case .BUY:
            position += contracts
            totalBuyCost += abs(amount)
            totalBuyContracts += contracts
            let absFee = abs(fee)
            cumFees += absFee
            marginBalance -= absFee
            if tradePrice > 0 { lastTradePrice = tradePrice }
            if cycleStartDate == nil { cycleStartDate = entry.date }
        case .SELL:
            let sellContracts = min(contracts, totalBuyContracts)
            if sellContracts > 0 {
                let avgCostPerContract = totalBuyCost / totalBuyContracts
                let costOfSold = avgCostPerContract * sellContracts
                let pnl = abs(amount) - costOfSold
                cumRealized += pnl
                marginBalance += pnl
                totalBuyCost -= costOfSold
                totalBuyContracts -= sellContracts
            }
            position = max(0, position - contracts)
            let absFee = abs(fee)
            cumFees += absFee
            marginBalance -= absFee
            if tradePrice > 0 { lastTradePrice = tradePrice }
            if let csd = cycleStartDate {
                cumulativeActiveDays += max(0, Double(daysBetween(csd, entry.date)))
                cycleStartDate = nil
            }
        case .FUNDING:
            cumFunding += amount
            marginBalance += amount
        case .INTEREST:
            cumInterest += amount
            marginBalance += amount
        case .REBATE:
            cumRebates += amount
            marginBalance += amount
        case .FEE:
            let absFee = abs(amount)
            cumFees += absFee
            marginBalance -= absFee
        default:
            break
        }

        firstDate = firstDate ?? entry.date
        latestEntry = entry
    }

    /// Volume-weighted average cost per contract of the currently open position.
    var avgCostPerContract: Double {
        totalBuyContracts > 0 ? totalBuyCost / totalBuyContracts : 0
    }

    /// Margin balance using the latest recorded cash override when present.
    var effectiveMarginBalance: Double {
        latestEntry?.cash ?? marginBalance
    }

    /// Unrealized P&L using the latest recorded override when present, else estimated from `lastTradePrice`.
    var unrealized: Double {
        latestEntry?.unrealized_pnl ?? ((lastTradePrice - avgCostPerContract) * position)
    }

    /// Cumulative captured profit (realized trade P&L + funding + interest + rebates), excluding fees.
    var capturedProfit: Double {
        cumRealized + cumFunding + cumInterest + cumRebates
    }

    /// Liquid P&L (captured profit + unrealized P&L), excluding fees.
    var liquidPL: Double {
        capturedProfit + unrealized
    }

    /// Compound realized and liquid APY over `days`, falling back to `effectiveMarginBalance`
    /// when `effectiveMarginBalance - liquidPL <= 0`. Returns `(0, 0)` when `days <= 0` or
    /// the resulting denominator `<= 0`.
    func apy(days: Int) -> (realized: Double, liquid: Double) {
        let effectiveMB = effectiveMarginBalance
        let captured = capturedProfit
        let liquid = captured + unrealized
        let capitalBase = effectiveMB - liquid
        let denominator = capitalBase > 0 ? capitalBase : effectiveMB
        guard days > 0 && denominator > 0 else { return (0.0, 0.0) }
        return (
            realized: computeCompoundAPY(captured / denominator, days),
            liquid: computeCompoundAPY(liquid / denominator, days)
        )
    }

    /// Days active across closed and currently open trade cycles, or calendar span before the first buy.
    func daysActive(asOf asOfDate: String) -> Int {
        let endDate = latestEntry?.date ?? asOfDate
        let currentCycleDays = cycleStartDate.map { max(0, Double(daysBetween($0, endDate))) } ?? 0
        let hasActiveHistory = cycleStartDate != nil || cumulativeActiveDays > 0
        return hasActiveHistory
            ? max(1, Int(cumulativeActiveDays + currentCycleDays))
            : max(1, daysBetween(firstDate ?? asOfDate, endDate))
    }

    /// Fund totals as of `asOfDate`, after every applied entry.
    func position(config: FundConfig, asOfDate: String) -> FundPosition {
        let days = daysActive(asOf: asOfDate)
        let effectiveMB = effectiveMarginBalance
        let unrealizedPnl = unrealized
        let isClosed = config.status == .closed
        let freeCollateral = effectiveMB - totalBuyCost
        let equity = effectiveMB + unrealizedPnl
        return FundPosition(
            fundSize: isClosed ? 0 : effectiveMB,
            currentValue: isClosed ? 0 : equity,
            cash: isClosed ? 0 : freeCollateral,
            startInput: totalBuyCost,
            realized: cumRealized,
            unrealized: isClosed ? 0 : unrealizedPnl,
            weightedCapital: effectiveMB * Double(days),
            daysActive: days
        )
    }
}

// MARK: - Derivatives Fund Metrics (matches web app fund-metrics.ts derivatives branch)

func computeDerivativesFundMetrics(_ fund: FundData, asOfDate: String) -> (metrics: FundMetrics, state: FundState) {
    let config = fund.config
    var acc = DerivativesAccumulator()
    for entry in sortedChronologically(fund.entries) {
        acc.apply(entry)
    }

    let pos = acc.position(config: config, asOfDate: asOfDate)
    let daysActive = pos.daysActive
    let effectiveMarginBalance = acc.effectiveMarginBalance
    let unrealized = acc.unrealized
    // Web app: realized = trade P&L only; funding/interest/rebates are separate
    let realized = pos.realized
    // Web app: liquidPnl includes funding/interest/rebates but NOT fees
    let liquidPL = acc.liquidPL
    let equity = effectiveMarginBalance + unrealized
    let costBasis = pos.startInput

    // APY from capital base — matches web app fund-metrics.ts derivatives branch
    let apy = acc.apy(days: daysActive)
    let realizedAPY = apy.realized
    let liquidAPY = apy.liquid

    let freeCollateral = effectiveMarginBalance - costBasis
    let projAnnual = computeProjectedAnnualReturn(pos.currentValue, realizedAPY)

    // TWFS: use marginBalance as the "deployed capital" basis
    let twfs = effectiveMarginBalance

    let metrics = FundMetrics(
        id: fund.id, platform: fund.platform, ticker: fund.ticker,
        status: config.status ?? .active, fundType: config.fund_type ?? .stock,
        category: config.category,
        fundSize: pos.fundSize, currentValue: pos.currentValue,
        startInput: pos.startInput, daysActive: daysActive,
        timeWeightedFundSize: twfs,
        realizedGains: realized, unrealizedGains: pos.unrealized,
        realizedAPY: realizedAPY, liquidAPY: liquidAPY,
        projectedAnnualReturn: projAnnual,
        gainUsd: unrealized, gainPct: costBasis > 0 ? unrealized / costBasis : 0,
        totalDividends: 0, totalExpenses: acc.cumFees, totalCashInterest: acc.cumInterest,
        cash: pos.cash
    )

    let state = FundState(
        cashAvailableUsd: freeCollateral,
        expectedTargetUsd: equity,
        actualValueUsd: equity,
        startInputUsd: costBasis,
        gainUsd: liquidPL,
        gainPct: costBasis > 0 ? liquidPL / costBasis : 0,
        targetDiffUsd: 0,
        cashInterestUsd: acc.cumInterest,
        realizedGainsUsd: realized
    )

    return (metrics, state)
}

// MARK: - Derivatives Per-Entry Computed Data

func computeDerivativesEntryRows(entries: [FundEntry]) -> [ComputedEntryRow] {
    let startDate = entries.first?.date ?? ""
    var acc = DerivativesAccumulator()

    return entries.map { entry in
        acc.apply(entry)

        let unrealized = acc.unrealized
        // Match fund metrics: realized = trade P&L only
        let realized = acc.cumRealized
        // Match fund metrics: liquidPL includes funding/interest/rebates but NOT fees
        let liquidPL = acc.liquidPL

        // Compound APY (matches computeDerivativesFundMetrics)
        let days = max(1, daysBetween(startDate, entry.date))
        let apy = acc.apy(days: days)

        return ComputedEntryRow(
            extracted: 0, realized: realized, liquidPnl: liquidPL,
            realizedApy: apy.realized, liquidApy: apy.liquid,
            isClosingEntry: false, invested: acc.totalBuyCost, unrealized: unrealized,
            sumShares: acc.position, sumExtracted: acc.cumRealized,
            sumExpenses: acc.cumFees, sumCashInterest: acc.cumInterest, sumDividends: 0
        )
    }
}

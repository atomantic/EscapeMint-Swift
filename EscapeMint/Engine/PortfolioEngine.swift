// MARK: - Portfolio Aggregate

/// Build FundSummary array from pre-computed portfolio metrics, avoiding double computation.
/// Uses the metrics and states already computed by computePortfolioMetrics.
/// When `cachedSummaries` is provided (parallel with `funds`), unchanged funds reuse their
/// cached `FundSummary` instead of re-running closed-metrics hashing and recommendation fallback.
func computeSummariesFromPortfolio(
    funds: [FundData],
    portfolio: PortfolioMetrics,
    asOfDate: String? = nil,
    cachedSummaries: [FundSummary?]? = nil
) -> [FundSummary] {
    let today = asOfDate ?? todayString()
    guard funds.count == portfolio.funds.count, funds.count == portfolio.states.count else {
        // Fallback if sizes mismatch
        return funds.map { FundSummary($0, asOfDate: today, allFunds: funds) }
    }
    let validCache = cachedSummaries?.count == funds.count ? cachedSummaries : nil
    return funds.indices.map { i in
        let fund = funds[i]
        let metrics = portfolio.funds[i]
        let state = portfolio.states[i]
        if let cached = validCache?[i] {
            return FundSummary(reusing: cached, fund: fund, metrics: metrics, state: state)
        }
        return FundSummary(fund, metrics: metrics, state: state, asOfDate: today)
    }
}

/// Single-pass entry date bounds and latest entry metadata for a fund.
struct FundEntryMetadata: Sendable, Equatable {
    let earliestDate: String?
    let latestDate: String?
    let latestEntry: FundEntry?
}

/// Compute the earliest entry date, latest entry date, and latest entry (with
/// same-date ties resolved to the last-appended entry, matching `Array.latestByDate`)
/// for a single fund in one O(E) pass.
func computeFundEntryMetadata(_ fund: FundData) -> FundEntryMetadata {
    var earliest: String?
    var latestEntry: FundEntry?
    for entry in fund.entries {
        if let currentEarliest = earliest {
            if entry.date < currentEarliest {
                earliest = entry.date
            }
        } else {
            earliest = entry.date
        }
        if let best = latestEntry {
            if entry.date >= best.date {
                latestEntry = entry
            }
        } else {
            latestEntry = entry
        }
    }
    return FundEntryMetadata(
        earliestDate: earliest,
        latestDate: latestEntry?.date,
        latestEntry: latestEntry
    )
}

/// Compute the earliest and latest entry dates for a single fund in O(E) time.
/// Returns `(nil, nil)` for funds with no entries.
func computeFundDateBounds(_ fund: FundData) -> (earliest: String?, latest: String?) {
    let metadata = computeFundEntryMetadata(fund)
    return (metadata.earliestDate, metadata.latestDate)
}

func computePortfolioMetrics(_ funds: [FundData], asOfDate: String? = nil) -> PortfolioMetrics {
    let today = asOfDate ?? todayString()
    let computed: [(FundMetrics, FundState)] = funds.map { computeFundMetricsForFund($0, asOfDate: today) }
    return computePortfolioAggregate(funds, perFundMetrics: computed)
}

/// Aggregate pre-computed per-fund metrics into portfolio totals.
/// Split from `computePortfolioMetrics` so callers (FundDataStore) can cache
/// per-fund metrics and reuse them when only a subset of funds has changed.
/// `perFundMetrics` must be parallel with `funds`.
func computePortfolioAggregate(
    _ funds: [FundData],
    perFundMetrics: [(FundMetrics, FundState)],
    perFundDateBounds: [(earliest: String?, latest: String?)]? = nil,
    latestEntryByFundId: [String: FundEntry]? = nil
) -> PortfolioMetrics {
    var computed = perFundMetrics

    // Resolve cash from platform cash funds for manage_cash=false funds.
    // When callers supply `latestEntryByFundId`, resolve each balance in O(1).
    // Otherwise memoize `platformCashBalance` per `cashFundId` so each cash fund
    // is scanned at most once across all dependent trading funds.
    if let latestEntryByFundId {
        for i in funds.indices {
            let fund = funds[i]
            if fund.config.manage_cash == false {
                let cashFundId = resolveCashFundId(config: fund.config, platform: fund.platform)
                computed[i].1.cashAvailableUsd = latestEntryByFundId[cashFundId]?.cashFundBalance ?? 0
            }
        }
    } else {
        let fundById = Dictionary(uniqueKeysWithValues: funds.map { ($0.id, $0) })
        var cashBalanceByFundId: [String: Double] = [:]
        for i in funds.indices {
            let fund = funds[i]
            if fund.config.manage_cash == false {
                let cashFundId = resolveCashFundId(config: fund.config, platform: fund.platform)
                let balance: Double
                if let cached = cashBalanceByFundId[cashFundId] {
                    balance = cached
                } else {
                    balance = platformCashBalance(fundById[cashFundId])
                    cashBalanceByFundId[cashFundId] = balance
                }
                computed[i].1.cashAvailableUsd = balance
            }
        }
    }

    let fundMetrics = computed.map(\.0)

    var totalFundSize = 0.0
    var totalValue = 0.0
    var totalStartInput = 0.0
    var totalTWFS = 0.0
    var totalDaysActive = 0
    var totalRealizedGains = 0.0
    var totalUnrealizedGains = 0.0
    var activeFunds = 0
    var closedFunds = 0
    var cashBalance = 0.0
    var totalInterest = 0.0

    for (fm, state) in computed {
        totalFundSize += fm.fundSize
        totalValue += fm.currentValue
        totalStartInput += fm.startInput
        totalTWFS += fm.timeWeightedFundSize
        totalDaysActive += fm.daysActive
        totalRealizedGains += fm.realizedGains
        totalUnrealizedGains += fm.unrealizedGains
        totalInterest += state.cashInterestUsd

        if fm.status == .closed { closedFunds += 1 }
        else { activeFunds += 1 }

        if isCashFund(fm.fundType) && fm.status != .closed {
            cashBalance += fm.currentValue
        }
    }

    // Fund shares calculation (single pass)
    let dollarsPerDay = totalTWFS > 0 && totalDaysActive > 0 ? totalTWFS / Double(totalDaysActive) : 0
    var totalFundShares = 0.0
    var fundsWithShares = fundMetrics.map { fm -> FundMetrics in
        var updated = fm
        updated.fundShares = dollarsPerDay > 0 && fm.daysActive > 0
            ? (fm.timeWeightedFundSize / dollarsPerDay) * Double(fm.daysActive)
            : 0
        totalFundShares += updated.fundShares
        return updated
    }

    for i in fundsWithShares.indices {
        fundsWithShares[i].fundSharesPct = totalFundShares > 0 ? fundsWithShares[i].fundShares / totalFundShares : 0
    }

    // Compute portfolioDays without flattening every entry date into a temporary
    // array. When callers supply cached per-fund date bounds, reduce in O(F) time;
    // otherwise fall back to streaming all entries in O(F * E) time.
    var earliestDate: String?
    var latestDate: String?
    if let bounds = perFundDateBounds, bounds.count == funds.count {
        for bound in bounds {
            if let e = bound.earliest, earliestDate == nil || e < earliestDate! { earliestDate = e }
            if let l = bound.latest, latestDate == nil || l > latestDate! { latestDate = l }
        }
    } else {
        for fund in funds {
            for entry in fund.entries {
                if earliestDate == nil || entry.date < earliestDate! { earliestDate = entry.date }
                if latestDate == nil || entry.date > latestDate! { latestDate = entry.date }
            }
        }
    }
    let portfolioDays: Int? = if let earliest = earliestDate, let latest = latestDate {
        max(1, daysBetween(earliest, latest))
    } else {
        nil
    }

    // Dollar-weighted compound APY
    var totalDollarDays = 0.0
    var maxDaysActive = 0
    for fm in fundsWithShares {
        totalDollarDays += fm.timeWeightedFundSize * Double(fm.daysActive)
        maxDaysActive = max(maxDaysActive, fm.daysActive)
    }
    let effectivePortfolioDays = portfolioDays ?? maxDaysActive
    let totalGainUsd = totalRealizedGains + totalUnrealizedGains
    let weightedRealizedAPY = computeDollarWeightedAPY(gain: totalRealizedGains, dollarDays: totalDollarDays, days: effectivePortfolioDays)
    let aggregateLiquidAPY = computeDollarWeightedAPY(gain: totalGainUsd, dollarDays: totalDollarDays, days: effectivePortfolioDays)

    let totalActiveValue = fundsWithShares
        .filter { $0.status != .closed && $0.currentValue > 0 }
        .reduce(0.0) { $0 + $1.currentValue }
    let projectedAnnualReturn = totalActiveValue * weightedRealizedAPY

    let totalGainPct = totalStartInput > 0 ? (totalValue / totalStartInput - 1.0) : 0

    return PortfolioMetrics(
        totalFundSize: totalFundSize,
        totalValue: totalValue,
        totalStartInput: totalStartInput,
        totalTimeWeightedFundSize: totalTWFS,
        totalDaysActive: totalDaysActive,
        totalRealizedGains: totalRealizedGains,
        totalUnrealizedGains: totalUnrealizedGains,
        realizedAPY: weightedRealizedAPY,
        liquidAPY: aggregateLiquidAPY,
        projectedAnnualReturn: projectedAnnualReturn,
        totalGainUsd: totalGainUsd,
        totalGainPct: totalGainPct,
        activeFunds: activeFunds,
        closedFunds: closedFunds,
        portfolioDays: effectivePortfolioDays,
        cashBalance: cashBalance,
        totalInterest: totalInterest,
        funds: fundsWithShares,
        states: computed.map(\.1)
    )
}

/// Compound APY of a portfolio gain on its average capital (`dollarDays / days`).
func computeDollarWeightedAPY(gain: Double, dollarDays: Double, days: Int) -> Double {
    guard dollarDays > 0, days > 0 else { return 0 }
    return computeCompoundAPY(gain / (dollarDays / Double(days)), days)
}

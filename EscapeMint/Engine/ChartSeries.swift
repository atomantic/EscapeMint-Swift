import Foundation

// MARK: - DateIdentifiable Protocol

/// Common protocol for chart series points keyed by an ISO date string.
/// Pure data abstraction (no SwiftUI dependency) so chart computations live in Engine.
protocol DateIdentifiable: Identifiable {
    var date: String { get }
    var dateValue: Date { get }
}

extension DateIdentifiable {
    var dateValue: Date {
        parseISODate(date, fallback: .distantPast)
    }
}

// MARK: - Sampling

/// Downsample a series to at most `maxPoints` evenly spaced points, always keeping the last.
func sampleArray<T>(_ items: [T], maxPoints: Int = 60) -> [T] {
    let step = max(1, items.count / maxPoints)
    return items.enumerated()
        .filter { $0.offset % step == 0 || $0.offset == items.count - 1 }
        .map(\.element)
}

/// Collapse same-date items to the last one (end-of-day snapshot). Input must be
/// date-sorted: only adjacent duplicates collapse. Charts need at most one point
/// per date — repeated x-values from intra-day entries degenerate area fills into
/// self-intersecting polygons and duplicate ForEach ids.
private func latestPerDate<S: Sequence>(_ items: S, date: (S.Element) -> String) -> [S.Element] {
    var daily: [S.Element] = []
    daily.reserveCapacity(items.underestimatedCount)

    for item in items {
        if let last = daily.last, date(last) == date(item) {
            daily[daily.count - 1] = item
        } else {
            daily.append(item)
        }
    }

    return daily
}

// MARK: - Chart Data Point Structs

struct PLPoint: DateIdentifiable, Equatable {
    let id: String
    let date: String
    let parsedDate: Date
    var dateValue: Date { parsedDate }
    let realized: Double
    let liquid: Double

    init(id: String, date: String, parsedDate: Date? = nil, realized: Double, liquid: Double) {
        self.id = id
        self.date = date
        self.parsedDate = parsedDate ?? parseISODate(date, fallback: .distantPast)
        self.realized = realized
        self.liquid = liquid
    }
}

struct APYPoint: DateIdentifiable, Equatable {
    let id: String
    let date: String
    let parsedDate: Date
    var dateValue: Date { parsedDate }
    let realizedAPY: Double
    let liquidAPY: Double

    init(id: String, date: String, parsedDate: Date? = nil, realizedAPY: Double, liquidAPY: Double) {
        self.id = id
        self.date = date
        self.parsedDate = parsedDate ?? parseISODate(date, fallback: .distantPast)
        self.realizedAPY = realizedAPY
        self.liquidAPY = liquidAPY
    }
}

struct ProfitPoint: DateIdentifiable, Equatable {
    let id: String
    let date: String
    let parsedDate: Date
    var dateValue: Date { parsedDate }
    let cumDividend: Double
    let cumInterest: Double
    let cumExtracted: Double
    var total: Double { cumDividend + cumInterest + cumExtracted }

    init(
        id: String,
        date: String,
        parsedDate: Date? = nil,
        cumDividend: Double,
        cumInterest: Double,
        cumExtracted: Double
    ) {
        self.id = id
        self.date = date
        self.parsedDate = parsedDate ?? parseISODate(date, fallback: .distantPast)
        self.cumDividend = cumDividend
        self.cumInterest = cumInterest
        self.cumExtracted = cumExtracted
    }
}

struct ValuePoint: DateIdentifiable, Equatable {
    let id: String
    let date: String
    let parsedDate: Date
    var dateValue: Date { parsedDate }
    let value: Double
    let invested: Double
    let target: Double

    init(
        id: String,
        date: String,
        parsedDate: Date? = nil,
        value: Double,
        invested: Double,
        target: Double
    ) {
        self.id = id
        self.date = date
        self.parsedDate = parsedDate ?? parseISODate(date, fallback: .distantPast)
        self.value = value
        self.invested = invested
        self.target = target
    }
}

struct DerivativesChartPoint: DateIdentifiable, Equatable {
    let id: String
    let date: String
    let parsedDate: Date
    var dateValue: Date { parsedDate }
    // Value & Allocation
    let currentNotional: Double
    let costBasis: Double
    let positionValue: Double
    // Price & Liquidation
    let avgEntry: Double
    let liqPrice: Double
    let position: Double
    // Capital & Leverage
    let marginBalance: Double
    let marginLocked: Double
    let leverage: Double
    // P&L
    let capturedProfit: Double
    let liquidPL: Double
    // APY
    let realizedAPY: Double
    let liquidAPY: Double
    // Captured Profit breakdown
    let sumRealized: Double
    let sumFunding: Double
    let sumInterest: Double
    let sumRebates: Double
    let sumFees: Double

    init(
        id: String,
        date: String,
        parsedDate: Date? = nil,
        currentNotional: Double = 0,
        costBasis: Double,
        positionValue: Double,
        avgEntry: Double,
        liqPrice: Double,
        position: Double,
        marginBalance: Double,
        marginLocked: Double,
        leverage: Double,
        capturedProfit: Double,
        liquidPL: Double,
        realizedAPY: Double,
        liquidAPY: Double,
        sumRealized: Double,
        sumFunding: Double,
        sumInterest: Double,
        sumRebates: Double,
        sumFees: Double
    ) {
        self.id = id
        self.date = date
        self.parsedDate = parsedDate ?? parseISODate(date, fallback: .distantPast)
        self.currentNotional = currentNotional
        self.costBasis = costBasis
        self.positionValue = positionValue
        self.avgEntry = avgEntry
        self.liqPrice = liqPrice
        self.position = position
        self.marginBalance = marginBalance
        self.marginLocked = marginLocked
        self.leverage = leverage
        self.capturedProfit = capturedProfit
        self.liquidPL = liquidPL
        self.realizedAPY = realizedAPY
        self.liquidAPY = liquidAPY
        self.sumRealized = sumRealized
        self.sumFunding = sumFunding
        self.sumInterest = sumInterest
        self.sumRebates = sumRebates
        self.sumFees = sumFees
    }
}

struct SpotChartBundle: Equatable, Sendable {
    let value: [ValuePoint]
    let pl: [PLPoint]
    let apy: [APYPoint]
    let profit: [ProfitPoint]
}

// MARK: - Chart Computation Helpers

/// Build all four spot chart series in a single pass from chronologically ordered entries
/// and their precomputed `ComputedEntryRow`s. Produces outputs identical to the standalone
/// `computeValuePoints`, `computePLPoints`, `computeAPYPoints`, and `computeProfitPoints`
/// functions without re-sorting entries or running extra `FundAccumulator` walks.
func computeSpotChartBundle(
    orderedEntries: [FundEntry],
    rows: [ComputedEntryRow],
    config: FundConfig
) -> SpotChartBundle {
    var captured = 0.0
    var snapshots: [(entry: FundEntry, row: ComputedEntryRow, captured: Double)] = []
    snapshots.reserveCapacity(min(orderedEntries.count, rows.count))

    for (entry, row) in zip(orderedEntries, rows) {
        // Captured profit counts gains only; losses show on the P&L chart.
        captured += max(0, row.extracted)
        snapshots.append((entry: entry, row: row, captured: captured))
    }

    let sampled = sampleArray(latestPerDate(snapshots) { $0.entry.date })

    var valuePoints: [ValuePoint] = []
    var plPoints: [PLPoint] = []
    var apyPoints: [APYPoint] = []
    var profitPoints: [ProfitPoint] = []
    valuePoints.reserveCapacity(sampled.count)
    plPoints.reserveCapacity(sampled.count)
    apyPoints.reserveCapacity(sampled.count)
    profitPoints.reserveCapacity(sampled.count)

    var targetAcc = ExpectedTargetAccumulator(config: config)
    var cursor = 0

    for item in sampled {
        let date = item.entry.date
        let parsedDate = parseISODate(date, fallback: .distantPast)

        while cursor < orderedEntries.count && orderedEntries[cursor].date <= date {
            if let trade = entryToTrade(orderedEntries[cursor]) {
                targetAcc.apply(trade)
            }
            cursor += 1
        }
        let target = targetAcc.target(asOf: date)

        valuePoints.append(ValuePoint(
            id: date,
            date: date,
            parsedDate: parsedDate,
            value: item.entry.value,
            invested: item.row.invested,
            target: target
        ))
        plPoints.append(PLPoint(
            id: date,
            date: date,
            parsedDate: parsedDate,
            realized: item.row.realized,
            liquid: item.row.liquidPnl
        ))
        apyPoints.append(APYPoint(
            id: date,
            date: date,
            parsedDate: parsedDate,
            realizedAPY: item.row.realizedApy,
            liquidAPY: item.row.liquidApy
        ))
        profitPoints.append(ProfitPoint(
            id: date,
            date: date,
            parsedDate: parsedDate,
            cumDividend: item.row.sumDividends,
            cumInterest: item.row.sumCashInterest,
            cumExtracted: item.captured
        ))
    }

    return SpotChartBundle(
        value: valuePoints,
        pl: plPoints,
        apy: apyPoints,
        profit: profitPoints
    )
}

/// One point per date from the entries table's rows, so charts match the table.
private func entryRowPoints<T: DateIdentifiable>(
    entries: [FundEntry], config: FundConfig, point: (String, ComputedEntryRow) -> T
) -> [T] {
    let ordered = sortedChronologically(entries)
    let rows = computeEntryRows(entries: ordered, config: config)
    let sampled = sampleArray(latestPerDate(zip(ordered, rows)) { $0.0.date })
    return sampled.map { point($0.0.date, $0.1) }
}

func computePLPoints(entries: [FundEntry], config: FundConfig) -> [PLPoint] {
    entryRowPoints(entries: entries, config: config) { date, row in
        PLPoint(id: date, date: date, realized: row.realized, liquid: row.liquidPnl)
    }
}

func computeAPYPoints(entries: [FundEntry], config: FundConfig) -> [APYPoint] {
    entryRowPoints(entries: entries, config: config) { date, row in
        APYPoint(id: date, date: date, realizedAPY: row.realizedApy, liquidAPY: row.liquidApy)
    }
}

func computeProfitPoints(entries: [FundEntry], config: FundConfig) -> [ProfitPoint] {
    var acc = FundAccumulator(config: config)
    var captured = 0.0
    let all: [(date: String, cumDividend: Double, cumInterest: Double, cumExtracted: Double)] =
        sortedChronologically(entries).map { entry in
            // Captured profit counts gains only; losses show on the P&L chart.
            captured += max(0, acc.apply(entry).extracted)
            return (entry.date, acc.sumDividends, acc.sumCashInterest, captured)
        }
    return sampleArray(latestPerDate(all) { $0.date }).map { item in
        ProfitPoint(
            id: item.date,
            date: item.date,
            cumDividend: item.cumDividend,
            cumInterest: item.cumInterest,
            cumExtracted: item.cumExtracted
        )
    }
}

func computeValuePoints(entries: [FundEntry], config: FundConfig) -> [ValuePoint] {
    let ordered = sortedChronologically(entries)
    var acc = FundAccumulator(config: config)
    let allWithInvested: [(entry: FundEntry, invested: Double)] = ordered.map { entry in
        acc.apply(entry)
        return (entry, acc.costBasis)
    }

    // Collapse to end-of-day, sample, then compute target per sampled point
    let sampled = sampleArray(latestPerDate(allWithInvested) { $0.entry.date })

    // Walk ordered entries once alongside the sampled dates, updating expected target incrementally.
    var targetAcc = ExpectedTargetAccumulator(config: config)
    var cursor = 0
    return sampled.map { item in
        while cursor < ordered.count && ordered[cursor].date <= item.entry.date {
            if let trade = entryToTrade(ordered[cursor]) {
                targetAcc.apply(trade)
            }
            cursor += 1
        }
        let target = targetAcc.target(asOf: item.entry.date)
        return ValuePoint(id: item.entry.date, date: item.entry.date, value: item.entry.value, invested: item.invested, target: target)
    }
}

func computeDerivativesChartData(entries: [FundEntry], config: FundConfig) -> [DerivativesChartPoint] {
    let cm = config.contract_multiplier ?? 0.01
    let imr = config.initial_margin_rate ?? 0.25
    let mmr = config.maintenance_margin_rate ?? 0.20
    let ordered = sortedChronologically(entries)
    var acc = DerivativesAccumulator()

    let snapshots: [(entry: FundEntry, state: DerivativesAccumulator)] = ordered.map { entry in
        acc.apply(entry)
        return (entry, acc)
    }

    // Aggregate by date — keep only the last entry per date (end-of-day snapshot), then sample
    let sampled = sampleArray(latestPerDate(snapshots) { $0.entry.date })

    return sampled.map { snapshot -> DerivativesChartPoint in
        let entry = snapshot.entry
        let state = snapshot.state

        // Use TSV values if available, otherwise compute from trade data
        let avgCostPerContract = state.avgCostPerContract
        let position = state.position
        let lastTradePrice = state.lastTradePrice
        let avgEntry = entry.entry_price ?? (position > 0 ? avgCostPerContract / cm : 0)
        let costBasis = state.totalBuyCost
        let marginLocked = entry.margin_locked ?? (position > 0 ? position * avgCostPerContract * imr : 0)

        // Dynamic leverage = Current Notional / Margin Locked (matches Coinbase's display)
        // Note: lastTradePrice and avgCostPerContract are already per-contract USD, no cm needed
        let currentNotional = position * (lastTradePrice > 0 ? lastTradePrice : avgCostPerContract)
        let leverage = marginLocked > 0 ? currentNotional / marginLocked : 0

        // Unrealized P&L: use TSV if available, else estimate from last trade price
        let unrealized = state.unrealized
        let positionValue = costBasis + unrealized

        // Liquidation price: use TSV if available, else compute
        // Negative = over-collateralized (safe), shown below zero on chart
        let liqPrice: Double = entry.liquidation_price ?? {
            guard position > 0 else { return 0 }
            let notionalSize = position * cm
            return (costBasis - state.marginBalance) / (notionalSize * (1.0 - mmr))
        }()

        // Margin balance: prefer TSV cash if available
        let effectiveMarginBalance = state.effectiveMarginBalance

        // Match DerivativesEngine: exclude fees from capturedProfit and liquidPL
        // (sumFees remains populated separately on DerivativesChartPoint).
        let capturedProfit = state.capturedProfit
        let liquidPL = state.liquidPL

        let days = state.daysActive(asOf: entry.date)
        let apy = state.apy(days: days)
        let realizedAPY = apy.realized
        let liquidAPY = apy.liquid

        return DerivativesChartPoint(
            id: entry.date,
            date: entry.date,
            currentNotional: currentNotional,
            costBasis: costBasis,
            positionValue: positionValue,
            avgEntry: avgEntry,
            liqPrice: liqPrice,
            position: position,
            marginBalance: effectiveMarginBalance,
            marginLocked: marginLocked,
            leverage: leverage,
            capturedProfit: capturedProfit,
            liquidPL: liquidPL,
            realizedAPY: realizedAPY,
            liquidAPY: liquidAPY,
            sumRealized: state.cumRealized,
            sumFunding: state.cumFunding,
            sumInterest: state.cumInterest,
            sumRebates: state.cumRebates,
            sumFees: state.cumFees
        )
    }
}

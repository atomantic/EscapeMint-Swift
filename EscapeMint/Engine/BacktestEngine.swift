import Foundation

// MARK: - Backtest Types

struct HistoricalData: Codable, Sendable {
    let ticker: String
    let name: String
    let type: String
    let startDate: String
    let endDate: String
    let dataPoints: Int
    let prices: [PricePoint]
    let dividends: [DividendPoint]?
    /// Where the bundled series came from. Older files omit the key.
    var source: String?

    struct PricePoint: Codable, Sendable {
        let date: String
        let value: Double
    }

    struct DividendPoint: Codable, Sendable {
        let exDate: String
        let amount: Double
    }

    init(
        ticker: String,
        name: String,
        type: String,
        startDate: String,
        endDate: String,
        dataPoints: Int,
        prices: [PricePoint],
        dividends: [DividendPoint]?,
        source: String? = nil
    ) {
        self.ticker = ticker
        self.name = name
        self.type = type
        self.startDate = startDate
        self.endDate = endDate
        self.dataPoints = dataPoints
        self.prices = prices
        self.dividends = dividends
        self.source = source
    }
}

struct BacktestConfig: Equatable {
    // Allocation percentages (must sum to 1.0)
    var spxlPct: Double = 0
    var vtiPct: Double = 0.05
    var brgnxPct: Double = 0
    var tqqqPct: Double = 0.15
    var btcPct: Double = 0.70
    var gldPct: Double = 0.05
    var slvPct: Double = 0.05
    var qqqPct: Double = 0
    var soxxPct: Double = 0
    var soxlPct: Double = 0

    // DCA Strategy
    var initialCash: Double = 10000
    var targetAPY: Double = 0.25
    var minProfitUSD: Double = 1000
    var accumulate: Bool = true
    var reinvest: Bool = true

    // DCA Tiers
    var inputMin: Double = 100
    var inputMid: Double = 100
    var inputMax: Double = 100
    var maxAtPct: Double = -0.25

    // Optional
    var cashAPY: Double = 0.04

    var totalAllocation: Double {
        spxlPct + vtiPct + brgnxPct + tqqqPct + btcPct + gldPct + slvPct + qqqPct + soxxPct + soxlPct
    }

    var allocations: [(ticker: String, pct: Double)] {
        [
            ("SPXL", spxlPct), ("VTI", vtiPct), ("BRGNX", brgnxPct),
            ("TQQQ", tqqqPct), ("BTC", btcPct), ("GLD", gldPct), ("SLV", slvPct),
            ("QQQ", qqqPct), ("SOXX", soxxPct), ("SOXL", soxlPct)
        ].filter { $0.pct > 0 }
    }

    /// Scales active allocation weights proportionally to sum to 1.0 in 5% steps,
    /// assigning any rounding remainder to the largest active asset.
    mutating func normalizeAllocations() {
        let total = totalAllocation
        guard total > 0 else { return }

        let keyPaths: [WritableKeyPath<BacktestConfig, Double>] = [
            \.spxlPct, \.vtiPct, \.brgnxPct, \.tqqqPct, \.btcPct,
            \.gldPct, \.slvPct, \.qqqPct, \.soxxPct, \.soxlPct
        ]

        let totalSteps = 20 // 20 * 5% = 100%
        var steps = [Int](repeating: 0, count: keyPaths.count)
        var largestIndex: Int?
        var largestRawValue = 0.0

        for (index, keyPath) in keyPaths.enumerated() {
            let raw = self[keyPath: keyPath]
            guard raw > 0 else { continue }
            if largestIndex == nil || raw > largestRawValue {
                largestIndex = index
                largestRawValue = raw
            }
            steps[index] = Int(((raw / total) * Double(totalSteps)).rounded())
        }

        var remainder = totalSteps - steps.reduce(0, +)
        if let largestIndex, remainder != 0 {
            let adjusted = steps[largestIndex] + remainder
            if adjusted >= 0 {
                steps[largestIndex] = adjusted
                remainder = 0
            } else {
                remainder += steps[largestIndex]
                steps[largestIndex] = 0
            }
        }

        // Defensive fallback if a negative remainder exceeds the largest single bucket.
        if remainder < 0 {
            let descending = steps.indices.sorted { steps[$0] > steps[$1] }
            for index in descending where remainder < 0 && steps[index] > 0 {
                let take = min(steps[index], -remainder)
                steps[index] -= take
                remainder += take
            }
        }

        for (index, keyPath) in keyPaths.enumerated() {
            self[keyPath: keyPath] = Double(steps[index]) * 0.05
        }
    }
}

enum BacktestError: Error, Equatable, Sendable {
    case noAllocation
    case invalidDateRange
    case insufficientDateOverlap
    case missingHistoricalData
}

struct BacktestResult {
    let entries: [BacktestEntry]
    let trades: [TradeRecord]
    let finalValue: Double
    let totalInvested: Double
    let totalExtracted: Double
    let liquidAPY: Double
    let realizedAPY: Double
    let unrealizedGain: Double
    let realizedGain: Double
    let liquidGain: Double
    let totalBuys: Int
    let totalSells: Int
    let maxDrawdown: Double
    let daysElapsed: Int
    let sumDividends: Double
    let sumCashInterest: Double

    // Legacy convenience
    var gainPct: Double { totalInvested > 0 ? liquidGain / totalInvested : 0 }
    var apy: Double { liquidAPY }

    struct BacktestEntry: Identifiable {
        let id: UUID
        let date: String
        var parsedDate: Date?
        var dateValue: Date { parsedDate ?? parseISODate(date, fallback: .distantPast) }
        let equity: Double
        let cash: Double
        let fundSize: Double
        let invested: Double
        let totalInvested: Double
        let totalExtracted: Double
        let expectedTarget: Double
        let action: FundAction?
        let amount: Double
        let cashInterest: Double
        let sumCashInterest: Double
        let dividend: Double
        let sumDividends: Double

        init(
            id: UUID = UUID(),
            date: String,
            parsedDate: Date? = nil,
            equity: Double,
            cash: Double,
            fundSize: Double,
            invested: Double,
            totalInvested: Double,
            totalExtracted: Double,
            expectedTarget: Double,
            action: FundAction?,
            amount: Double,
            cashInterest: Double,
            sumCashInterest: Double,
            dividend: Double,
            sumDividends: Double
        ) {
            self.id = id
            self.date = date
            self.parsedDate = parsedDate
            self.equity = equity
            self.cash = cash
            self.fundSize = fundSize
            self.invested = invested
            self.totalInvested = totalInvested
            self.totalExtracted = totalExtracted
            self.expectedTarget = expectedTarget
            self.action = action
            self.amount = amount
            self.cashInterest = cashInterest
            self.sumCashInterest = sumCashInterest
            self.dividend = dividend
            self.sumDividends = sumDividends
        }

        // Convenience - matches runBacktestResult gain formulas
        var unrealized: Double { equity - max(0, invested) }
        var realized: Double { (totalExtracted - (totalInvested - invested)) + sumCashInterest + sumDividends }
        var liquidPnL: Double { realized + unrealized }
    }

    struct TradeRecord {
        let date: String
        let action: FundAction
        let amount: Double
        let equity: Double
        let price: Double
        let reason: String
    }
}

// MARK: - Presets

enum BacktestPreset: String, CaseIterable, Identifiable {
    case blend = "Blend"
    case tqqq = "TQQQ"
    case spxl = "SPXL"
    case vti = "VTI"
    case brgnx = "BRGNX"
    case btc = "BTC"
    case gld = "GLD"
    case slv = "SLV"
    case qqq = "QQQ"
    case soxx = "SOXX"
    case soxl = "SOXL"

    var id: String { rawValue }

    func config(accumulate: Bool) -> BacktestConfig {
        var c = BacktestConfig()
        c.accumulate = accumulate

        switch self {
        case .blend:
            // Blend uses base defaults; harvest overrides match web's getDefaultConfig
            if !accumulate {
                c.targetAPY = 0.40
                c.inputMid = 200
                c.inputMax = 250
            }
        case .tqqq:
            c.spxlPct = 0; c.vtiPct = 0; c.brgnxPct = 0
            c.tqqqPct = 1.0; c.btcPct = 0; c.gldPct = 0; c.slvPct = 0
            c.targetAPY = accumulate ? 0.20 : 0.52
            if !accumulate { c.inputMax = 350 }
        case .spxl:
            c.spxlPct = 1.0; c.vtiPct = 0; c.brgnxPct = 0
            c.tqqqPct = 0; c.btcPct = 0; c.gldPct = 0; c.slvPct = 0
            c.targetAPY = 0.10
            if !accumulate { c.inputMax = 200 }
        case .vti:
            c.spxlPct = 0; c.vtiPct = 1.0; c.brgnxPct = 0
            c.tqqqPct = 0; c.btcPct = 0; c.gldPct = 0; c.slvPct = 0
            c.targetAPY = 0.10
            if !accumulate { c.inputMax = 150 }
        case .brgnx:
            c.spxlPct = 0; c.vtiPct = 0; c.brgnxPct = 1.0
            c.tqqqPct = 0; c.btcPct = 0; c.gldPct = 0; c.slvPct = 0
            c.targetAPY = 0.10
            if !accumulate { c.inputMax = 150 }
        case .btc:
            c.spxlPct = 0; c.vtiPct = 0; c.brgnxPct = 0
            c.tqqqPct = 0; c.btcPct = 1.0; c.gldPct = 0; c.slvPct = 0
            c.targetAPY = accumulate ? 0.30 : 0.80
            if !accumulate { c.inputMax = 200 }
        case .gld:
            c.spxlPct = 0; c.vtiPct = 0; c.brgnxPct = 0
            c.tqqqPct = 0; c.btcPct = 0; c.gldPct = 1.0; c.slvPct = 0
            c.targetAPY = 0.08
            if !accumulate { c.inputMax = 150 }
        case .slv:
            c.spxlPct = 0; c.vtiPct = 0; c.brgnxPct = 0
            c.tqqqPct = 0; c.btcPct = 0; c.gldPct = 0; c.slvPct = 1.0
            c.targetAPY = 0.10
            if !accumulate { c.inputMax = 150 }
        case .qqq:
            c.spxlPct = 0; c.vtiPct = 0; c.brgnxPct = 0
            c.tqqqPct = 0; c.btcPct = 0; c.gldPct = 0; c.slvPct = 0
            c.qqqPct = 1.0; c.soxxPct = 0; c.soxlPct = 0
            c.targetAPY = 0.10
            if !accumulate { c.inputMax = 150 }
        case .soxx:
            c.spxlPct = 0; c.vtiPct = 0; c.brgnxPct = 0
            c.tqqqPct = 0; c.btcPct = 0; c.gldPct = 0; c.slvPct = 0
            c.qqqPct = 0; c.soxxPct = 1.0; c.soxlPct = 0
            c.targetAPY = 0.10
            if !accumulate { c.inputMax = 150 }
        case .soxl:
            c.spxlPct = 0; c.vtiPct = 0; c.brgnxPct = 0
            c.tqqqPct = 0; c.btcPct = 0; c.gldPct = 0; c.slvPct = 0
            c.qqqPct = 0; c.soxxPct = 0; c.soxlPct = 1.0
            c.targetAPY = accumulate ? 0.20 : 0.52
            if !accumulate { c.inputMax = 350 }
        }

        return c
    }

    // Legacy compatibility
    var config: BacktestConfig { config(accumulate: true) }
}

// MARK: - Date Range

struct BacktestDateRange: Equatable {
    var start: String
    var end: String

    var daysElapsed: Int {
        daysBetween(start, end)
    }

    var yearsElapsed: Double {
        Double(daysElapsed) / 365.0
    }
}

// Historical data loading (bundle I/O) lives in Services/HistoricalDataLoader.swift
// so the Engine layer stays pure. runBacktest / computeAvailableDateRange take the
// loaded data as a parameter.

func computeAvailableDateRange(historicalData: [String: HistoricalData], allocations: [(ticker: String, pct: Double)]) -> BacktestDateRange? {
    var latestStart: String?
    var earliestEnd: String?

    for (ticker, pct) in allocations where pct > 0 {
        guard let hist = historicalData[ticker] else { continue }
        if let ls = latestStart {
            if hist.startDate > ls { latestStart = hist.startDate }
        } else {
            latestStart = hist.startDate
        }
        if let ee = earliestEnd {
            if hist.endDate < ee { earliestEnd = hist.endDate }
        } else {
            earliestEnd = hist.endDate
        }
    }

    guard let start = latestStart, let end = earliestEnd, start < end else { return nil }
    return BacktestDateRange(start: start, end: end)
}

// MARK: - Backtest Runner

func runBacktest(config: BacktestConfig, historicalData: [String: HistoricalData], dateRange: BacktestDateRange? = nil) -> BacktestResult? {
    try? runBacktestResult(config: config, historicalData: historicalData, dateRange: dateRange).get()
}

func runBacktestResult(config: BacktestConfig, historicalData: [String: HistoricalData], dateRange: BacktestDateRange? = nil) -> Result<BacktestResult, BacktestError> {
    let allocations = config.allocations
    let totalWeight = config.totalAllocation
    guard !allocations.isEmpty, totalWeight > 0 else { return .failure(.noAllocation) }

    if let range = dateRange, range.start > range.end {
        return .failure(.invalidDateRange)
    }

    let normalizedAllocations = allocations.map { (ticker: $0.ticker, weight: $0.pct / totalWeight) }

    // Find common date range
    var commonDates: [String]?
    for (ticker, _) in normalizedAllocations {
        guard let hist = historicalData[ticker], !hist.prices.isEmpty else {
            return .failure(.missingHistoricalData)
        }
        let dates = hist.prices.map(\.date)
        if let existing = commonDates {
            let dateSet = Set(dates)
            commonDates = existing.filter { dateSet.contains($0) }
        } else {
            commonDates = dates
        }
    }
    guard var dates = commonDates?.sorted(), dates.count >= 2 else {
        return .failure(.insufficientDateOverlap)
    }

    // Apply date range filter
    if let range = dateRange {
        dates = dates.filter { $0 >= range.start && $0 <= range.end }
        guard dates.count >= 2 else { return .failure(.insufficientDateOverlap) }
    }

    // Build price lookup dictionaries for O(1) access
    var priceLookups: [String: [String: Double]] = [:]
    for (ticker, _) in normalizedAllocations {
        guard let hist = historicalData[ticker] else { return .failure(.missingHistoricalData) }
        priceLookups[ticker] = Dictionary(uniqueKeysWithValues: hist.prices.map { ($0.date, $0.value) })
    }

    // Build dividend lookup
    var dividendLookups: [String: [HistoricalData.DividendPoint]] = [:]
    for (ticker, _) in normalizedAllocations {
        guard let hist = historicalData[ticker] else { continue }
        dividendLookups[ticker] = hist.dividends ?? []
    }

    // Build blended price series (normalized to 100 at start)
    var basePrices: [String: Double] = [:]
    for (ticker, _) in normalizedAllocations {
        guard let firstPrice = priceLookups[ticker]?[dates[0]], firstPrice > 0 else {
            return .failure(.missingHistoricalData)
        }
        basePrices[ticker] = firstPrice
    }

    var blendedPrices: [(date: String, price: Double)] = []
    for date in dates {
        var blended = 0.0
        for (ticker, weight) in normalizedAllocations {
            guard let base = basePrices[ticker],
                  let priceValue = priceLookups[ticker]?[date] else { continue }
            let normalized = (priceValue / base) * 100.0
            blended += normalized * weight
        }
        blendedPrices.append((date, blended))
    }

    // Run DCA simulation
    var cash = config.initialCash
    var shares = 0.0
    var totalInvested = 0.0
    var totalExtracted = 0.0
    var costBasis = 0.0
    var sumCashInterest = 0.0
    var sumDividends = 0.0
    var entries: [BacktestResult.BacktestEntry] = []
    var trades: [BacktestResult.TradeRecord] = []

    // Equivalent shares for dividend tracking
    var equivShares: [String: Double] = [:]
    for (ticker, _) in allocations {
        equivShares[ticker] = 0
    }

    let weeklyInterestRate = config.cashAPY / 52.0

    let fundConfig = FundConfig(
        fund_type: .stock, status: .active,
        target_apy: config.targetAPY,
        interval_days: 7,
        input_min_usd: config.inputMin,
        input_mid_usd: config.inputMid,
        input_max_usd: config.inputMax,
        max_at_pct: config.maxAtPct,
        min_profit_usd: config.minProfitUSD,
        cash_apy: config.cashAPY,
        manage_cash: true,
        accumulate: config.accumulate,
        dividend_reinvest: false,
        interest_reinvest: false,
        expense_from_fund: false
    )

    // Incremental expected target using discount-factor accumulator (O(1) per step)
    // expectedTarget(D) = pow(1+r, daysFromEpoch(D)/365) * discountedSum
    // where discountedSum += buyAmount * pow(1+r, -daysFromEpoch(buyDate)/365)
    let epochDate = dates[0]
    let targetAPY = config.targetAPY
    var discountedSum = 0.0

    for (i, pp) in blendedPrices.enumerated() {
        let price = pp.price
        let equity = shares * price

        // Cash interest (weekly, skip first week)
        let weeklyInterest = i > 0 ? cash * weeklyInterestRate : 0
        sumCashInterest += weeklyInterest
        cash += weeklyInterest

        // Dividend collection
        var weeklyDividend = 0.0
        if i > 0 {
            let prevDate = blendedPrices[i - 1].date
            for (ticker, _) in allocations {
                let eqShares = equivShares[ticker] ?? 0
                guard eqShares > 0 else { continue }
                let divs = dividendLookups[ticker] ?? []
                for div in divs where div.exDate > prevDate && div.exDate <= pp.date {
                    weeklyDividend += eqShares * div.amount
                }
            }
            cash += weeklyDividend
            sumDividends += weeklyDividend
        }

        // Expected target: grows naturally as time passes (O(1) per step)
        let daysFromEpoch = Double(daysBetween(epochDate, pp.date))
        let expectedTarget = pow(1.0 + targetAPY, daysFromEpoch / 365.0) * discountedSum
        let gainUsd = costBasis > 0 ? equity - costBasis : 0.0
        let rawGainPct = costBasis > 0 ? (equity / costBasis) - 1.0 : 0.0
        let gainPct = rawGainPct.isFinite ? rawGainPct : 0.0
        let targetDiff = equity - expectedTarget

        let cashAvailable = config.reinvest ? cash : max(0, (config.initialCash + cash - totalInvested) - costBasis)

        let state = FundState(
            cashAvailableUsd: cashAvailable,
            expectedTargetUsd: expectedTarget,
            actualValueUsd: equity,
            startInputUsd: costBasis,
            gainUsd: gainUsd,
            gainPct: gainPct,
            targetDiffUsd: targetDiff,
            cashInterestUsd: sumCashInterest,
            realizedGainsUsd: 0
        )

        let rec = computeRecommendation(config: fundConfig, state: state)
        var action: FundAction?
        var amount = 0.0

        if let rec, rec.action != .HOLD, rec.amount > 0 {
            if rec.action == .BUY && cash >= rec.amount {
                let buyAmount = min(rec.amount, cash)
                let buyShares = buyAmount / price
                shares += buyShares
                cash -= buyAmount
                totalInvested += buyAmount
                costBasis += buyAmount

                // Track equivalent shares per asset for dividends
                for (ticker, weight) in normalizedAllocations {
                    guard let basePrice = basePrices[ticker], basePrice > 0 else { continue }
                    equivShares[ticker] = (equivShares[ticker] ?? 0) + (buyAmount * weight) / basePrice
                }

                // Add this buy to the discount-factor accumulator
                discountedSum += buyAmount * pow(1.0 + targetAPY, -daysFromEpoch / 365.0)

                action = .BUY
                amount = buyAmount

                trades.append(.init(date: pp.date, action: .BUY, amount: buyAmount,
                                    equity: equity, price: price, reason: rec.reasoning))
            } else if rec.action == .SELL && shares > 0 {
                let sellAmount: Double
                if config.accumulate {
                    sellAmount = min(rec.amount, equity)
                } else {
                    sellAmount = equity
                }

                let sellShares = sellAmount / price
                let sellProportion = shares > 0 ? sellShares / shares : 1.0
                shares = max(0, shares - sellShares)
                cash += sellAmount
                totalExtracted += sellAmount

                // Reduce equivalent shares proportionally
                for (ticker, _) in allocations {
                    equivShares[ticker] = (equivShares[ticker] ?? 0) * (1 - sellProportion)
                }

                // Liquidation detection
                let sharesLiquidated = shares < FundMath.shareDustThreshold
                let valueLiquidated = equity <= sellAmount + FundMath.currencyTolerance
                let dollarsLiquidated = totalExtracted >= totalInvested
                let isFullLiquidation = sharesLiquidated || valueLiquidated || dollarsLiquidated

                if isFullLiquidation {
                    costBasis = 0
                    shares = 0
                    discountedSum = 0
                    for (ticker, _) in allocations {
                        equivShares[ticker] = 0
                    }
                } else if !config.accumulate {
                    let sf = sellProportion
                    costBasis *= (1 - sf)
                    discountedSum *= (1 - sf)
                }

                action = .SELL
                amount = sellAmount

                trades.append(.init(date: pp.date, action: .SELL, amount: sellAmount,
                                    equity: equity, price: price, reason: rec.reasoning))
            }
        }

        let currentEquity = shares * price
        let fundSize = cash + costBasis

        entries.append(BacktestResult.BacktestEntry(
            date: pp.date,
            equity: currentEquity,
            cash: cash,
            fundSize: fundSize,
            invested: costBasis,
            totalInvested: totalInvested,
            totalExtracted: totalExtracted,
            expectedTarget: state.expectedTargetUsd,
            action: action,
            amount: amount,
            cashInterest: weeklyInterest,
            sumCashInterest: sumCashInterest,
            dividend: weeklyDividend,
            sumDividends: sumDividends
        ))
    }

    let finalEquity = entries.last.map { $0.equity } ?? 0
    let finalValue = (entries.last?.cash ?? cash) + finalEquity
    let daysElapsed = dates.count >= 2 ? daysBetween(dates[0], dates[dates.count - 1]) : 0

    let unrealizedGain = finalEquity - costBasis
    let soldCostBasis = totalInvested - costBasis
    let realizedGain = (totalExtracted - soldCostBasis) + sumCashInterest + sumDividends
    let liquidGain = finalValue - config.initialCash

    let realizedAPY = daysElapsed > 0 && config.initialCash > 0
        ? (realizedGain / config.initialCash) * (365.0 / Double(daysElapsed)) : 0
    let liquidAPY = daysElapsed > 0 && config.initialCash > 0
        ? (liquidGain / config.initialCash) * (365.0 / Double(daysElapsed)) : 0

    let totalBuys = trades.filter { $0.action == .BUY }.count
    let totalSells = trades.filter { $0.action == .SELL }.count

    // Compute max drawdown from time series
    var peak = 0.0
    var maxDrawdown = 0.0
    for entry in entries {
        peak = max(peak, entry.fundSize)
        if peak > 0 {
            let drawdown = (peak - entry.fundSize) / peak
            maxDrawdown = max(maxDrawdown, drawdown)
        }
    }

    return .success(BacktestResult(
        entries: entries, trades: trades,
        finalValue: finalValue,
        totalInvested: totalInvested,
        totalExtracted: totalExtracted,
        liquidAPY: liquidAPY,
        realizedAPY: realizedAPY,
        unrealizedGain: unrealizedGain,
        realizedGain: realizedGain,
        liquidGain: liquidGain,
        totalBuys: totalBuys,
        totalSells: totalSells,
        maxDrawdown: maxDrawdown,
        daysElapsed: daysElapsed,
        sumDividends: sumDividends,
        sumCashInterest: sumCashInterest
    ))
}

import Foundation

// MARK: - Portfolio Time Series Data

struct PortfolioTimeSeriesPoint: DateIdentifiable, Equatable {
    let id: String
    let date: String
    let parsedDate: Date
    var dateValue: Date { parsedDate }
    let realizedAPY: Double
    let liquidAPY: Double
    let realized: Double
    let unrealized: Double
    let liquid: Double
    let totalValue: Double
    let totalInvested: Double
    let totalFundSize: Double
    let cashBalance: Double
    let assetValue: Double
    let marginAccess: Double
    let marginBorrowed: Double
    /// Equity of each active fund, keyed by its chart label (see `fundChartLabels`).
    let perFundValues: [String: Double]
    let sortedTickers: [String]
    /// Precomputed per-fund values aligned with `cumulativeFundTopsTickers`.
    var alignedFundValues: [Double] = []
    /// Precomputed cumulative stacked top values aligned with `cumulativeFundTopsTickers`.
    var cumulativeFundTops: [Double] = []
    /// Exact ordered tickers used to precompute `alignedFundValues` and `cumulativeFundTops`.
    var cumulativeFundTopsTickers: [String] = []
}

/// Computes ordered per-fund values for `point.perFundValues` in `tickers` order
/// in a single O(F) pass, matching `tickers.map { point.perFundValues[$0] ?? 0 }`.
func computeAlignedFundValues(for point: PortfolioTimeSeriesPoint, tickers: [String]) -> [Double] {
    var values: [Double] = []
    values.reserveCapacity(tickers.count)
    for ticker in tickers {
        values.append(point.perFundValues[ticker] ?? 0)
    }
    return values
}

/// Computes cumulative stacked top values for `point.perFundValues` in `tickers` order
/// in a single O(F) pass, matching `tickers.prefix(i + 1).reduce(0.0)`.
func computeCumulativeFundTops(for point: PortfolioTimeSeriesPoint, tickers: [String]) -> [Double] {
    var tops: [Double] = []
    tops.reserveCapacity(tickers.count)
    var runningTotal = 0.0
    for ticker in tickers {
        runningTotal += point.perFundValues[ticker] ?? 0
        tops.append(runningTotal)
    }
    return tops
}

/// Slice portfolio time-series points starting from the first point with non-zero margin
/// access or borrowed balance. Returns an empty array when no margin activity exists.
func dashboardMarginSlice(_ points: [PortfolioTimeSeriesPoint]) -> [PortfolioTimeSeriesPoint] {
    guard let firstMarginIdx = points.firstIndex(where: { $0.marginAccess > 0 || $0.marginBorrowed > 0 }) else {
        return []
    }
    return Array(points[firstMarginIdx...])
}

// MARK: - Incremental Fund Metrics Cursor

/// Tracks running state for a single fund's entries, enabling O(total_entries)
/// computation across all sampled dates instead of O(dates × entries) per fund.
private struct FundMetricsCursor {
    private enum Accumulator {
        case standard(FundAccumulator)
        case derivatives(DerivativesAccumulator)

        func position(config: FundConfig, asOfDate: String) -> FundPosition {
            switch self {
            case .standard(let acc):
                return acc.position(config: config, asOfDate: asOfDate)
            case .derivatives(let acc):
                return acc.position(config: config, asOfDate: asOfDate)
            }
        }
    }

    let fund: FundData
    let sortedEntries: [FundEntry]
    private(set) var index = 0
    private var accumulator: Accumulator

    init(fund: FundData) {
        self.fund = fund
        self.sortedEntries = sortedChronologically(fund.entries)
        if fund.config.fund_type == .derivatives {
            self.accumulator = .derivatives(DerivativesAccumulator())
        } else {
            self.accumulator = .standard(FundAccumulator(config: fund.config))
        }
    }

    /// Advance cursor to include all entries with date <= target date
    mutating func advance(to date: String) {
        switch accumulator {
        case .standard(var acc):
            while index < sortedEntries.count && sortedEntries[index].date <= date {
                acc.apply(sortedEntries[index])
                index += 1
            }
            accumulator = .standard(acc)
        case .derivatives(var acc):
            while index < sortedEntries.count && sortedEntries[index].date <= date {
                acc.apply(sortedEntries[index])
                index += 1
            }
            accumulator = .derivatives(acc)
        }
    }

    /// Fund totals at the current cursor position.
    func position(asOfDate: String) -> FundPosition {
        accumulator.position(config: fund.config, asOfDate: asOfDate)
    }
}

/// Chart label per fund id: the ticker, qualified by platform when funds share it
/// (every platform's cash fund is "CASH").
private func fundChartLabels(_ funds: [FundData]) -> [String: String] {
    let sharing = Dictionary(grouping: funds) { $0.ticker.uppercased() }
    return Dictionary(uniqueKeysWithValues: funds.map { fund in
        let ticker = fund.ticker.uppercased()
        return (fund.id, sharing[ticker, default: []].count > 1 ? "\(ticker) (\(fund.platform.capitalized))" : ticker)
    })
}

// MARK: - Optimized Portfolio Time Series

func computePortfolioTimeSeries(_ funds: [FundData]) -> [PortfolioTimeSeriesPoint] {
    let activeFunds = funds.filter { $0.config.status != .closed }
    guard !activeFunds.isEmpty else { return [] }

    // Collect all unique dates from active funds and sample
    var allDates = Set<String>()
    for fund in activeFunds {
        for entry in fund.entries { allDates.insert(entry.date) }
    }
    let sortedDates = allDates.sorted()
    let sampled = sampleArray(sortedDates)
    guard !sampled.isEmpty else { return [] }

    // Initialize cursors — entries are sorted once per fund (not per date)
    var cursors = funds.map { FundMetricsCursor(fund: $0) }
    let labels = fundChartLabels(activeFunds)

    var points = sampled.map { date in
        // Advance all cursors — each entry is visited at most once across all dates
        for i in cursors.indices { cursors[i].advance(to: date) }

        // Aggregate per-fund snapshots directly. Avoiding a separate snapshot
        // array keeps the chart rebuild path allocation-light on every sampled date.
        var totalFundSize = 0.0, totalValue = 0.0, totalStartInput = 0.0
        var totalRealizedGains = 0.0, totalUnrealizedGains = 0.0
        var cashBalance = 0.0
        var totalDollarDays = 0.0
        var maxDaysActive = 0
        // Per-fund values and margin (active funds only)
        var perFund: [String: Double] = [:]
        var marginAccess = 0.0
        var marginBorrowed = 0.0

        for cursor in cursors {
            let position = cursor.position(asOfDate: date)
            totalFundSize += position.fundSize
            totalValue += position.currentValue
            totalStartInput += position.startInput
            totalRealizedGains += position.realized
            totalUnrealizedGains += position.unrealized
            totalDollarDays += position.weightedCapital
            maxDaysActive = max(maxDaysActive, position.daysActive)

            guard cursor.fund.config.status != .closed, cursor.index > 0 else { continue }
            if isCashFund(cursor.fund.config.fund_type) { cashBalance += position.currentValue }
            if let label = labels[cursor.fund.id] { perFund[label, default: 0] += position.currentValue }
            let lastEntry = cursor.sortedEntries[cursor.index - 1]
            marginAccess += lastEntry.margin_available ?? 0
            marginBorrowed += lastEntry.margin_borrowed ?? 0
        }

        // Portfolio days: calendar span from earliest to latest entry across all funds
        var earliestDate: String?
        var latestDate: String?
        for cursor in cursors {
            guard cursor.index > 0 else { continue }
            let first = cursor.sortedEntries[0].date
            let last = cursor.sortedEntries[cursor.index - 1].date
            if earliestDate == nil || first < earliestDate! { earliestDate = first }
            if latestDate == nil || last > latestDate! { latestDate = last }
        }
        let portfolioDays: Int
        if let e = earliestDate, let l = latestDate {
            portfolioDays = max(1, daysBetween(e, l))
        } else {
            portfolioDays = maxDaysActive
        }
        let effectivePortfolioDays = portfolioDays > 0 ? portfolioDays : maxDaysActive

        let totalGainUsd = totalRealizedGains + totalUnrealizedGains
        let realizedAPY = computeDollarWeightedAPY(gain: totalRealizedGains, dollarDays: totalDollarDays, days: effectivePortfolioDays)
        let liquidAPY = computeDollarWeightedAPY(gain: totalGainUsd, dollarDays: totalDollarDays, days: effectivePortfolioDays)
        let tickers = perFund.sorted { $0.value > $1.value }.map(\.key)

        return PortfolioTimeSeriesPoint(
            id: date, date: date,
            parsedDate: parseISODate(date),
            realizedAPY: realizedAPY, liquidAPY: liquidAPY,
            realized: totalRealizedGains, unrealized: totalUnrealizedGains,
            liquid: totalGainUsd,
            totalValue: totalValue, totalInvested: totalStartInput,
            totalFundSize: totalFundSize,
            cashBalance: cashBalance, assetValue: totalValue - cashBalance,
            marginAccess: marginAccess, marginBorrowed: marginBorrowed,
            perFundValues: perFund, sortedTickers: tickers
        )
    }

    let finalTickers = points.last?.sortedTickers ?? []
    for i in points.indices {
        var aligned: [Double] = []
        var tops: [Double] = []
        aligned.reserveCapacity(finalTickers.count)
        tops.reserveCapacity(finalTickers.count)
        var runningTotal = 0.0
        for ticker in finalTickers {
            let value = points[i].perFundValues[ticker] ?? 0
            aligned.append(value)
            runningTotal += value
            tops.append(runningTotal)
        }
        points[i].alignedFundValues = aligned
        points[i].cumulativeFundTops = tops
        points[i].cumulativeFundTopsTickers = finalTickers
    }
    return points
}

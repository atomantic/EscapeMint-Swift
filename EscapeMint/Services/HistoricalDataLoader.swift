import Foundation
import os

// MARK: - Historical Data Loading

/// Bundled `*-weekly.json` resource stems (lowercase).
/// Kept as a fixed set so lookups for unbundled tickers (e.g. `SPY`, custom tickers)
/// short-circuit without touching `Bundle.main`.
private let bundledHistoricalTickers: [String] = [
    "btc", "tqqq", "spxl", "vti", "brgnx", "gld", "slv", "qqq", "soxx", "soxl"
]
private let bundledHistoricalTickerSet: Set<String> = Set(bundledHistoricalTickers)

private struct HistoricalDataCacheEntry: Sendable {
    let data: HistoricalData?
    let closes: [Double]
}

private struct HistoricalDataCacheState: Sendable {
    var entries: [String: HistoricalDataCacheEntry] = [:]
    var decodeCounts: [String: Int] = [:]
}

/// Thread-safe per-ticker cache for static bundled `*-weekly.json` files.
/// Mirrors `holidayCacheLock` in `Converters.swift`: the lock is released before
/// disk I/O / JSON decoding and acquired only to read or update the dictionary.
private let historicalDataCacheLock = OSAllocatedUnfairLock(initialState: HistoricalDataCacheState())

/// Loads and caches a single bundled ticker's historical series and close array on demand.
/// Unknown tickers return `nil` immediately without touching `bundle`.
/// Missing or unreadable bundled files return an empty entry gracefully without crashing.
private func loadCachedHistoricalEntry(for ticker: String, bundle: Bundle = .main) -> HistoricalDataCacheEntry? {
    let lower = ticker.lowercased()
    guard bundledHistoricalTickerSet.contains(lower) else { return nil }
    let key = lower.uppercased()

    if let cached = historicalDataCacheLock.withLock({ $0.entries[key] }) {
        return cached
    }

    let decoded: HistoricalData?
    let didAttemptDecode: Bool
    if let url = bundle.url(forResource: "\(lower)-weekly", withExtension: "json") {
        decoded = decodeJSONFile(url, as: HistoricalData.self)
        didAttemptDecode = true
    } else {
        decoded = nil
        didAttemptDecode = false
    }

    let entry = HistoricalDataCacheEntry(
        data: decoded,
        closes: decoded?.prices.map(\.value) ?? []
    )

    return historicalDataCacheLock.withLock { state in
        if didAttemptDecode {
            state.decodeCounts[key, default: 0] += 1
        }
        if let existing = state.entries[key] {
            return existing
        }
        state.entries[key] = entry
        return entry
    }
}

/// Loads a single bundled ticker's historical series through the shared per-ticker cache.
/// Returns `nil` for unknown tickers without touching `bundle`, or if the resource is missing/unreadable.
func loadHistoricalData(for ticker: String, bundle: Bundle = .main) -> HistoricalData? {
    loadCachedHistoricalEntry(for: ticker, bundle: bundle)?.data
}

/// Loads a single bundled ticker's weekly close prices through the shared per-ticker cache.
/// Returns `[]` for unknown tickers without touching `bundle`, or if the resource is missing/unreadable.
func loadHistoricalCloses(for ticker: String, bundle: Bundle = .main) -> [Double] {
    loadCachedHistoricalEntry(for: ticker, bundle: bundle)?.closes ?? []
}

/// Resets the in-memory historical data cache and decode counters. For unit tests only.
func resetHistoricalDataCacheForTesting() {
    historicalDataCacheLock.withLock { state in
        state.entries.removeAll()
        state.decodeCounts.removeAll()
    }
}

/// Returns the number of bundle JSON decodes performed per uppercased ticker since process start
/// or the last `resetHistoricalDataCacheForTesting()` call. For unit tests only.
func historicalDataDecodeCountsForTesting() -> [String: Int] {
    historicalDataCacheLock.withLock { $0.decodeCounts }
}

/// Loads the bundled weekly historical price series used by the backtest engine.
///
/// This performs bundle I/O (reading JSON resources), so it lives in Services rather
/// than Engine — the Engine layer stays pure and receives the loaded data as a parameter.
/// QQQ, SOXX, and SOXL use the same Wednesday grid as the older files. Each JSON file
/// records that the prices are Yahoo Finance split-adjusted closes.
func loadHistoricalData() -> [String: HistoricalData] {
    var result: [String: HistoricalData] = [:]
    result.reserveCapacity(bundledHistoricalTickers.count)
    for ticker in bundledHistoricalTickers {
        guard let hist = loadCachedHistoricalEntry(for: ticker)?.data else {
            continue
        }
        result[ticker.uppercased()] = hist
    }
    return result
}

/// Price history for an opted-in fund. Ordinary funds never reach this.
/// Weekly bundled closes are the sample series; 200 days is read as 40 weeks.
func fallbackContext(for fund: FundData, state: FundState) -> FallbackContext? {
    guard fund.config.fallbackEnabled else { return nil }
    let typed = fund.config.fallback_ticker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let ticker = typed.isEmpty ? LeveragedPairs.suggestedUnderlying(for: fund.ticker) : typed
    guard let ticker, !ticker.isEmpty else { return nil }
    let routeTicker = ticker.uppercased()
    let underlying = loadHistoricalCloses(for: routeTicker)
    let bundledLeveraged = loadHistoricalCloses(for: fund.ticker)
    let entryPrices = fund.entries.compactMap(\.price).filter { $0 > 0 }
    let leveraged = bundledLeveraged.count >= 2 ? bundledLeveraged : (entryPrices.count >= 2 ? entryPrices : [])
    let costDrawdown = state.startInputUsd > 0 && state.gainPct < 0 ? -state.gainPct : 0
    return FallbackContext(
        routeTicker: routeTicker,
        leveragedPrices: leveraged,
        underlyingCloses: underlying,
        movingAverageBars: fallbackMovingAverageBars(days: fund.config.fallbackMADays, cadence: .weekly),
        costBasisDrawdown: costDrawdown
    )
}

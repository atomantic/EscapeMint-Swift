import Foundation
import SwiftUI

/// The dashboard can show different platforms in different windows at the same
/// revision. A platform that disappeared during sync falls back to All.
struct DashboardScope: Hashable, Sendable {
    let revision: Int
    let platform: String?

    init(revision: Int, platform: String?, availablePlatforms: [String]) {
        self.revision = revision
        self.platform = platform.flatMap { availablePlatforms.contains($0) ? $0 : nil }
    }

    func includes(_ fund: FundData) -> Bool {
        platform == nil || platform == fund.platform
    }

    /// Stable O(1) version token capturing dashboard data revision and active platform filter.
    /// Encodes `nil` (all platforms) and `.some(platform)` with distinct prefixes so a literal
    /// user-defined platform named `"all"` never collides with the unfiltered scope.
    var versionToken: String {
        if let platform {
            return "dash:\(revision):platform:\(platform)"
        }
        return "dash:\(revision):all"
    }
}

/// Caches expensive chart/table computations that would otherwise be lost when
/// NavigationSplitView destroys and recreates detail views. Covers the dashboard
/// time series plus the per-fund detail artifacts (entry rows, derivatives points,
/// and line-chart series). Invalidated only when the underlying data changes.
///
/// `@MainActor`-isolated: all storage is read and written on the main actor, which is
/// what lets the off-actor compute tasks below hand their results back without data
/// races (see the #42 audit note on the main-actor invariant). Because the cache never
/// escapes the main actor, the stored value types need no `Sendable` conformance.
/// Per-fund observable cache slot so writes for an off-screen fund only notify
/// views reading that fund's rows or derivatives points.
@MainActor @Observable
private final class FundCacheSlot {
    var rowsByVersion: [Int: [ComputedEntryRow]] = [:]
    var derivPointsByVersion: [Int: [DerivativesChartPoint]] = [:]
    var spotChartBundleByVersion: [Int: SpotChartBundle] = [:]
}

@MainActor @Observable
final class ChartCache {
    static let shared: ChartCache = {
        let cache = ChartCache()
        #if os(iOS)
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak cache] _ in
            MainActor.assumeIsolated { cache?.clearNonEssentialCaches() }
        }
        #endif
        return cache
    }()

    /// Clear chart and row caches on memory pressure (historical data is kept by `BacktestCache`)
    func clearNonEssentialCaches() {
        for slot in fundSlots.values {
            slot.rowsByVersion.removeAll()
            slot.derivPointsByVersion.removeAll()
            slot.spotChartBundleByVersion.removeAll()
        }
        fundSlots.removeAll()
    }

    // MARK: - Dashboard Time Series

    // Only completed results are shared. Each view owns its own cancellable
    // .task so changing one window's filter never cancels another's work.
    private(set) var dashboardTimeSeries: [DashboardScope: [PortfolioTimeSeriesPoint]] = [:]
    private(set) var dashboardMarginSeries: [DashboardScope: [PortfolioTimeSeriesPoint]] = [:]

    func loadDashboardTimeSeries(funds: [FundData], for scope: DashboardScope) async {
        guard dashboardTimeSeries[scope] == nil else { return }
        // Coalesce rapid edits and filter changes before doing expensive work.
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        guard dashboardTimeSeries[scope] == nil else { return }
        let (result, marginResult) = await Task.detached(priority: .utility) {
            let points = computePortfolioTimeSeries(funds.filter { scope.includes($0) })
            return (points, dashboardMarginSlice(points))
        }.value
        guard !Task.isCancelled else { return }
        // A slower window finishing an older revision must not evict newer results.
        if let cached = dashboardTimeSeries.keys.first, cached.revision != scope.revision {
            guard cached.revision < scope.revision else { return }
            dashboardTimeSeries.removeAll()
            dashboardMarginSeries.removeAll()
        }
        dashboardTimeSeries[scope] = result
        dashboardMarginSeries[scope] = marginResult
    }

    // MARK: - Fund Detail

    /// Lookup table of per-fund observable slots. Ignored by `ChartCache` observation
    /// so inserting or removing sibling funds never invalidates unrelated fund views.
    @ObservationIgnored
    private var fundSlots: [String: FundCacheSlot] = [:]

    private func slot(for fundId: String) -> FundCacheSlot {
        if let existing = fundSlots[fundId] {
            return existing
        }
        let created = FundCacheSlot()
        fundSlots[fundId] = created
        return created
    }

    func cachedRows(fundId: String, version: Int) -> [ComputedEntryRow]? {
        slot(for: fundId).rowsByVersion[version]
    }

    func cacheRows(_ rows: [ComputedEntryRow], fundId: String, version: Int) {
        slot(for: fundId).rowsByVersion[version] = rows
    }

    func cachedDerivPoints(fundId: String, version: Int) -> [DerivativesChartPoint]? {
        slot(for: fundId).derivPointsByVersion[version]
    }

    func cacheDerivPoints(_ points: [DerivativesChartPoint]?, fundId: String, version: Int) {
        if let points {
            slot(for: fundId).derivPointsByVersion[version] = points
        } else if let slot = fundSlots[fundId], slot.derivPointsByVersion[version] != nil {
            slot.derivPointsByVersion.removeValue(forKey: version)
        }
    }

    func cachedSpotChartBundle(fundId: String, version: Int) -> SpotChartBundle? {
        slot(for: fundId).spotChartBundleByVersion[version]
    }

    func cacheSpotChartBundle(_ bundle: SpotChartBundle?, fundId: String, version: Int) {
        if let bundle {
            slot(for: fundId).spotChartBundleByVersion[version] = bundle
        } else if let slot = fundSlots[fundId], slot.spotChartBundleByVersion[version] != nil {
            slot.spotChartBundleByVersion.removeValue(forKey: version)
        }
    }

    func invalidateFundCache(fundId: String) {
        if let slot = fundSlots[fundId] {
            if !slot.rowsByVersion.isEmpty {
                slot.rowsByVersion.removeAll()
            }
            if !slot.derivPointsByVersion.isEmpty {
                slot.derivPointsByVersion.removeAll()
            }
            if !slot.spotChartBundleByVersion.isEmpty {
                slot.spotChartBundleByVersion.removeAll()
            }
        }
    }

    // MARK: - Background Pre-computation

    @ObservationIgnored
    private var precomputeTask: Task<Void, Never>?

    /// Pre-compute only the shared row/derivatives data in the background.
    /// Eagerly building every chart for every fund makes visible chart tasks
    /// compete with off-screen work, which can leave fund detail charts sitting
    /// on their loading placeholders for large portfolios.
    func precomputeFundCharts(_ funds: [FundData], versions: [String: Int]) {
        precomputeTask?.cancel()
        precomputeTask = Task {
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            for fund in funds {
                guard !Task.isCancelled else { return }
                let fid = fund.id
                let ver = versions[fid, default: 0]
                guard fund.entries.count >= 3 else { continue }
                let entries = fund.entries
                let config = fund.config

                if cachedRows(fundId: fid, version: ver) == nil {
                    let rows = await bgCompute { computeEntryRows(entries: entries, config: config) }
                    guard !Task.isCancelled else { return }
                    cacheRows(rows, fundId: fid, version: ver)
                }

                if config.fund_type == .derivatives, cachedDerivPoints(fundId: fid, version: ver) == nil {
                    let pts = await bgCompute { computeDerivativesChartData(entries: entries, config: config) }
                    guard !Task.isCancelled else { return }
                    cacheDerivPoints(pts, fundId: fid, version: ver)
                }
                await Task.yield()
            }
        }
    }

    /// Run a computation on a background thread
    private func bgCompute<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .background) { work() }.value
    }
}

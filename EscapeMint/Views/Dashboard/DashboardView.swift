import SwiftUI

struct DashboardMetricDescriptor: Identifiable {
    let label: String
    let value: String
    var sub: String? = nil
    var color: Color? = nil
    let tooltip: String
    var trend: MetricTrend = .neutral

    var id: String { label }
}

func dashboardMetricDescriptors(
    for portfolio: PortfolioMetrics,
    cashFundCount: Int
) -> [DashboardMetricDescriptor] {
    let fundCount = portfolio.funds.count
    let avgDays = fundCount > 0 ? portfolio.totalDaysActive / fundCount : 0
    let unrealizedPct = portfolio.totalStartInput > 0 ? portfolio.totalUnrealizedGains / portfolio.totalStartInput : 0
    let liquidPct = portfolio.totalStartInput > 0 ? portfolio.totalGainUsd / portfolio.totalStartInput : 0
    var items: [DashboardMetricDescriptor] = [
        DashboardMetricDescriptor(
            label: "Total Fund Size",
            value: formatCurrency(portfolio.totalFundSize),
            sub: "\(fundCount) funds",
            tooltip: "Total capital allocated across all funds"
        ),
        DashboardMetricDescriptor(
            label: "Current Value",
            value: formatCurrency(portfolio.totalValue),
            sub: "\(portfolio.activeFunds) active",
            tooltip: "Current market value of all positions"
        ),
        DashboardMetricDescriptor(
            label: "Realized Gain",
            value: formatCurrencySigned(portfolio.totalRealizedGains),
            sub: "Divs + Interest + Sells",
            color: Color.gain(portfolio.totalRealizedGains, includingZero: false),
            tooltip: "Profits already extracted: dividends, interest, and sell profits minus expenses",
            trend: MetricTrend.forValue(portfolio.totalRealizedGains)
        ),
        DashboardMetricDescriptor(
            label: "Realized APY",
            value: formatPercentSigned(portfolio.realizedAPY),
            sub: "\(avgDays) avg days",
            color: Color.gain(portfolio.realizedAPY, includingZero: false),
            tooltip: "Annualized realized return. Time-Weighted Fund Size: \(formatCurrency(portfolio.totalTimeWeightedFundSize))",
            trend: MetricTrend.forValue(portfolio.realizedAPY)
        ),
        DashboardMetricDescriptor(
            label: "Unrealized Gain",
            value: formatCurrencySigned(portfolio.totalUnrealizedGains),
            sub: formatPercentSigned(unrealizedPct),
            color: Color.gain(portfolio.totalUnrealizedGains),
            tooltip: "Paper gains: Current Value minus Cost Basis (not yet realized)",
            trend: MetricTrend.forValue(portfolio.totalUnrealizedGains)
        ),
        DashboardMetricDescriptor(
            label: "Liquid Gain",
            value: formatCurrencySigned(portfolio.totalGainUsd),
            sub: formatPercentSigned(liquidPct),
            color: Color.gain(portfolio.totalGainUsd),
            tooltip: "Total lifetime gain: Unrealized + Realized (if liquidated now)",
            trend: MetricTrend.forValue(portfolio.totalGainUsd)
        ),
        DashboardMetricDescriptor(
            label: "Liquid APY",
            value: formatPercentSigned(portfolio.liquidAPY),
            sub: "If liquidated now",
            color: Color.gain(portfolio.liquidAPY, includingZero: false),
            tooltip: "Annualized return based on total liquid gain",
            trend: MetricTrend.forValue(portfolio.liquidAPY)
        ),
        DashboardMetricDescriptor(
            label: "Projected Annual",
            value: formatCurrencySigned(portfolio.projectedAnnualReturn),
            sub: "Based on realized APY",
            color: Color.gain(portfolio.projectedAnnualReturn, includingZero: false),
            tooltip: "Expected annual return if current realized APY continues",
            trend: MetricTrend.forValue(portfolio.projectedAnnualReturn)
        ),
    ]
    if portfolio.cashBalance > 0.01 {
        items.append(
            DashboardMetricDescriptor(
                label: "Cash Balance",
                value: formatCurrency(portfolio.cashBalance),
                sub: "Interest: \(formatCurrency(portfolio.totalInterest))",
                tooltip: "Total cash across \(cashFundCount) platform cash funds"
            )
        )
    }
    return items
}

func dashboardFundsSummaryDescriptors(
    for portfolio: PortfolioMetrics
) -> [DashboardMetricDescriptor] {
    let canonicalTooltips = Dictionary(
        uniqueKeysWithValues: dashboardMetricDescriptors(for: portfolio, cashFundCount: 0).map { ($0.label, $0.tooltip) }
    )
    return [
        DashboardMetricDescriptor(
            label: "Fund Size",
            value: formatCurrency(portfolio.totalFundSize),
            sub: "\(portfolio.funds.count) funds",
            tooltip: canonicalTooltips["Total Fund Size"] ?? ""
        ),
        DashboardMetricDescriptor(
            label: "Value",
            value: formatCurrency(portfolio.totalValue),
            sub: "\(portfolio.activeFunds) active",
            tooltip: canonicalTooltips["Current Value"] ?? ""
        ),
        DashboardMetricDescriptor(
            label: "Realized",
            value: formatCurrencySigned(portfolio.totalRealizedGains),
            color: Color.gain(portfolio.totalRealizedGains, includingZero: false),
            tooltip: canonicalTooltips["Realized Gain"] ?? "",
            trend: MetricTrend.forValue(portfolio.totalRealizedGains)
        ),
        DashboardMetricDescriptor(
            label: "Liquid",
            value: formatCurrencySigned(portfolio.totalGainUsd),
            color: Color.gain(portfolio.totalGainUsd),
            tooltip: canonicalTooltips["Liquid Gain"] ?? "",
            trend: MetricTrend.forValue(portfolio.totalGainUsd)
        ),
    ]
}

private struct MetricsGridWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 900
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Loads and persists collapsed platform section keys (`active:<platform>` / `closed:<platform>`).
/// When no preference is saved yet, waits for a complete portfolio snapshot (loaded, no read
/// error, no pending iCloud funds, and summaries synchronized with the current fund generation)
/// before seeding default-collapsed closed platforms, merging any pre-seed user toggles.
enum CollapsedPlatformsStore {
    static func sectionKey(platform: String, closed: Bool) -> String {
        "\(closed ? "closed" : "active"):\(platform)"
    }

    static func isCompletePortfolioSnapshot(
        isLoaded: Bool,
        readError: String?,
        pendingFundCount: Int,
        hasSyncedSummaries: Bool
    ) -> Bool {
        isLoaded && readError == nil && pendingFundCount == 0 && hasSyncedSummaries
    }

    static func loadOrSeedDefault(
        forKey key: String,
        closedPlatforms: some Sequence<String>,
        isCompleteSnapshot: Bool,
        pendingOverrides: [String: Bool] = [:],
        defaults: UserDefaults = .standard
    ) -> (keys: Set<String>, didResolve: Bool) {
        if let saved = defaults.stringArray(forKey: key) {
            return (Set(saved), true)
        }
        guard isCompleteSnapshot else {
            return (Set(pendingOverrides.compactMap { $0.value ? $0.key : nil }), false)
        }
        var initial = Set(closedPlatforms.map { sectionKey(platform: $0, closed: true) })
        for (overrideKey, isCollapsed) in pendingOverrides {
            if isCollapsed {
                initial.insert(overrideKey)
            } else {
                initial.remove(overrideKey)
            }
        }
        defaults.set(Array(initial), forKey: key)
        return (initial, true)
    }

    static func save(_ keys: Set<String>, forKey key: String, defaults: UserDefaults = .standard) {
        defaults.set(Array(keys), forKey: key)
    }
}

/// Resolves a persisted dashboard platform filter against currently available platforms.
/// Waits for a complete portfolio snapshot before resetting a missing platform to All (`nil`),
/// preventing cold launches or partial iCloud loads from wiping the saved selection.
enum DashboardFilterPersistence {
    static func resolvePersistedPlatform(
        stored: String,
        availablePlatforms: [String],
        isCompleteSnapshot: Bool
    ) -> (effectivePlatform: String?, shouldResetStored: Bool) {
        guard !stored.isEmpty else {
            return (nil, false)
        }
        if availablePlatforms.contains(stored) {
            return (stored, false)
        }
        return (nil, isCompleteSnapshot)
    }
}

/// Reason why portfolio charts cannot currently be rendered for the active dashboard scope.
enum DashboardChartsEmptyReason: Equatable, Sendable {
    case closedOnly(platform: String?)
    case noEntries

    var icon: String {
        switch self {
        case .closedOnly: return "archivebox"
        case .noEntries: return "chart.pie"
        }
    }

    var title: String {
        switch self {
        case .closedOnly: return "Charts Unavailable for Closed Funds"
        case .noEntries: return "No Analytics Data Yet"
        }
    }

    var message: String {
        switch self {
        case .closedOnly(let platform):
            if let platform {
                return "\(platform.capitalized) only has closed funds. Charts require active funds with entries."
            }
            return "All funds are closed. Charts require active funds with entries."
        case .noEntries:
            return "Add entries to your active funds to view allocation breakdowns and performance trends."
        }
    }
}

struct DashboardView: View, SizeClassAware {
    nonisolated static let defaultShowCharts = false

    private var store: FundDataStore { .shared }
    private var cache: ChartCache { .shared }
    @State private var showCreateFund = false
    @State private var showStrategyGuide = false
    @State private var importCoordinator = PortfolioImportCoordinator()
    @State private var activity = DataActivityTracker.shared
    @State private var isLoadingSampleData = false
    @State private var activeBanner: BannerMessage?
    @AppStorage(AppStorageKeys.sampleDataBannerDismissed) private var sampleDataBannerDismissed = false
    @AppStorage(AppStorageKeys.dashboardShowCharts) private var showCharts = DashboardView.defaultShowCharts
    @AppStorage(AppStorageKeys.dashboardSegment) private var selectedSegment: DashboardSegment = .funds
    @AppStorage(AppStorageKeys.dashboardPlatformFilter) private var storedPlatformFilter = ""
    @AppStorage(AppStorageKeys.dashboardViewMode) private var viewMode: ViewMode = .grid
    @State private var closedTableCollapsedOverride: Bool? = nil
    @State private var dismissedAlertIds: Set<String> = DismissedAlertsStore.load()
    @State private var alertStatusAnnouncement: String?
    @State private var alertStatusToken = 0
    @State private var collapsedDashPlatforms: Set<String> = []
    @State private var pendingCollapseOverrides: [String: Bool] = [:]
    @State private var didLoadCollapsedState = false
    // Cached groupings, refreshed only on revision/platformFilter changes so
    // unrelated view invalidations (e.g. scrolling, nav) don't re-filter/re-group.
    @State private var activeSummaries: [FundSummary] = []
    @State private var closedSummaries: [FundSummary] = []
    @State private var activeSummariesByPlatform: [String: [FundSummary]] = [:]
    @State private var closedSummariesByPlatform: [String: [FundSummary]] = [:]
    @State private var filteredAlerts: [ActionableFund] = []
    @State private var filteredPortfolio = PortfolioMetrics()
    @State private var cashFundCount: Int = 0
    @State private var metricsGridWidth: CGFloat = 900
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var tableColumnScaleMetric: CGFloat = 100
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    enum DashboardSegment: String, CaseIterable, Sendable {
        case funds = "Funds"
        case analytics = "Analytics"
    }

    enum ViewMode: String, CaseIterable, Sendable {
        case grid = "Grid"
        case table = "Table"
    }

    private var resolvedPlatformFilter: (effectivePlatform: String?, shouldResetStored: Bool) {
        DashboardFilterPersistence.resolvePersistedPlatform(
            stored: storedPlatformFilter,
            availablePlatforms: platforms,
            isCompleteSnapshot: hasCompleteCollapsedSnapshot
        )
    }

    private var dashboardScope: DashboardScope {
        DashboardScope(
            revision: store.revision,
            platform: resolvedPlatformFilter.effectivePlatform,
            availablePlatforms: platforms
        )
    }

    private var platformSelection: Binding<String?> {
        Binding(
            get: { dashboardScope.platform },
            set: { storedPlatformFilter = $0 ?? "" }
        )
    }

    private func refreshGroupings(for scope: DashboardScope) {
        if resolvedPlatformFilter.shouldResetStored {
            storedPlatformFilter = ""
        }
        let allSummaries = store.summaries
        var active: [FundSummary] = []
        var closed: [FundSummary] = []
        active.reserveCapacity(allSummaries.count)
        for s in allSummaries where scope.includes(s.fund) {
            if s.fund.config.status == .closed { closed.append(s) } else { active.append(s) }
        }
        activeSummaries = active
        closedSummaries = closed
        activeSummariesByPlatform = Dictionary(grouping: active, by: { $0.fund.platform })
        closedSummariesByPlatform = Dictionary(grouping: closed, by: { $0.fund.platform })
        let allFiltered = active + closed
        filteredAlerts = store.actionableFunds.filter { scope.includes($0.fund) }
        filteredPortfolio = store.filteredPortfolio(platform: scope.platform)
        cashFundCount = allFiltered.filter { $0.isCash }.count
    }

    var platforms: [String] { store.platforms }

    private var sampleFundCount: Int {
        store.funds.filter { isTestPlatform($0.platform) }.count
    }

    /// True when at least one fund has entry data worth showing metrics for
    private var hasEntryData: Bool {
        chartDataAvailable || (store.isLoaded && closedSummaries.contains { !$0.fund.entries.isEmpty })
    }

    private var chartDataAvailable: Bool {
        store.isLoaded && activeSummaries.contains { !$0.fund.entries.isEmpty }
    }

    nonisolated static func chartsEmptyReason(
        isLoaded: Bool,
        hasActiveFunds: Bool,
        hasClosedFunds: Bool,
        chartDataAvailable: Bool,
        platformFilter: String?
    ) -> DashboardChartsEmptyReason? {
        guard isLoaded, !chartDataAvailable else { return nil }
        if !hasActiveFunds && hasClosedFunds {
            return .closedOnly(platform: platformFilter)
        }
        if hasActiveFunds || hasClosedFunds {
            return .noEntries
        }
        return nil
    }

    private var currentChartsEmptyReason: DashboardChartsEmptyReason? {
        Self.chartsEmptyReason(
            isLoaded: store.isLoaded,
            hasActiveFunds: !activeSummaries.isEmpty,
            hasClosedFunds: !closedSummaries.isEmpty,
            chartDataAvailable: chartDataAvailable,
            platformFilter: dashboardScope.platform
        )
    }

    private var isTableMode: Bool {
        #if os(macOS)
        viewMode == .table
        #else
        false
        #endif
    }

    private var isClosedTableCollapsed: Bool {
        closedTableCollapsedOverride ?? !activeSummaries.isEmpty
    }

    private var dismissedAlertCount: Int {
        filteredAlerts.filter { dismissedAlertIds.contains($0.id) }.count
    }

    private var visibleAlertCount: Int {
        filteredAlerts.filter { !dismissedAlertIds.contains($0.id) }.count
    }

    private var hasAllAlertsDismissed: Bool {
        dismissedAlertCount > 0 && visibleAlertCount == 0
    }

    private func restoreDismissedAlerts() {
        let restoredCount = dismissedAlertCount
        dismissedAlertIds.subtract(filteredAlerts.map(\.id))
        if restoredCount > 0 {
            alertStatusAnnouncement = StatusAnnouncementFormatter.alertsRestored(count: restoredCount)
            alertStatusToken += 1
        }
    }

    nonisolated static func shouldLoadCharts(isMacOS: Bool, showCharts: Bool, segment: DashboardSegment) -> Bool {
        isMacOS ? showCharts : segment == .analytics
    }

    private var shouldLoadCharts: Bool {
        #if os(macOS)
        Self.shouldLoadCharts(isMacOS: true, showCharts: showCharts, segment: selectedSegment)
        #else
        Self.shouldLoadCharts(isMacOS: false, showCharts: showCharts, segment: selectedSegment)
        #endif
    }

    private var chartScope: DashboardScope? {
        shouldLoadCharts && chartDataAvailable ? dashboardScope : nil
    }

    var body: some View {
        Group {
        #if os(macOS)
        macDashboard
        #else
        iosDashboard
            .navigationTitle("EscapeMint")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button { showCreateFund = true } label: {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(.mint)
                        .accessibilityLabel("Add Fund")
                }
            }
            .sheet(isPresented: $showCreateFund) {
                CreateFundView {}
            }
        #endif
        }
        .onChange(of: dashboardScope, initial: true) { _, scope in
            refreshGroupings(for: scope)
        }
        .task(id: chartScope) { [chartScope] in
            guard let chartScope else { return }
            await cache.loadDashboardTimeSeries(funds: store.funds, for: chartScope)
        }
        .onChange(of: dismissedAlertIds) { _, newValue in
            DismissedAlertsStore.save(newValue)
        }
        .statusAnnouncement(of: alertStatusToken) {
            alertStatusAnnouncement
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                let loaded = DismissedAlertsStore.load()
                if loaded != dismissedAlertIds {
                    dismissedAlertIds = loaded
                }
            }
        }
        .onAppear {
            loadDashCollapsedState()
            let loaded = DismissedAlertsStore.load()
            if loaded != dismissedAlertIds {
                dismissedAlertIds = loaded
            }
        }
        .onChange(of: hasCompleteCollapsedSnapshot, initial: true) { _, complete in
            if complete {
                loadDashCollapsedState()
                if resolvedPlatformFilter.shouldResetStored {
                    storedPlatformFilter = ""
                }
            }
        }
        .portfolioImportPresenter(coordinator: importCoordinator)
        .sheet(isPresented: $showStrategyGuide) {
            IntroGuideView(isPresented: $showStrategyGuide)
        }
        .banner($activeBanner)
    }

    @ViewBuilder
    private var chartLoadingIndicator: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Computing charts\u{2026}").font(.caption).foregroundStyle(.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }

    private var showsLoadingBanner: Bool {
        !store.isLoaded || store.pendingFundCount > 0 || store.readError != nil
    }

    @ViewBuilder
    private var loadingBanner: some View {
        if let error = store.readError {
            HStack {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Retry") {
                    Task { await ICloudSyncMonitor.shared.syncNow() }
                }
                .buttonStyle(.bordered)
                .disabled(ICloudSyncMonitor.shared.isSyncing)
            }
            .padding(12)
            .cardStyle()
        } else if !store.isLoaded {
            EscapeMintLoadingBanner(
                message: store.loadingPhase.message,
                progress: store.funds.isEmpty ? nil : store.loadProgress,
                loadedCount: store.loadedFundCount,
                totalCount: store.funds.count
            )
        } else if store.pendingFundCount > 0 {
            let unreadable = store.isICloud ? store.unreadableFundIds.sorted() : store.pendingFundIds.sorted()
            let waiting = store.pendingFundCount - unreadable.count
            if waiting > 0 {
                EscapeMintLoadingBanner(
                    message: "Waiting for \(waiting) \(waiting == 1 ? "fund" : "funds") in iCloud Drive",
                    progress: nil,
                    loadedCount: store.funds.count,
                    totalCount: store.funds.count + store.pendingFundCount
                )
            }
            if !unreadable.isEmpty {
                Label(
                    "Couldn’t read \(unreadable.count) \(unreadable.count == 1 ? "fund" : "funds"). Check the fund files: \(unreadable.joined(separator: ", "))",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .cardStyle()
            }
        }
    }

    @ViewBuilder
    private var macDashboard: some View {
        ScrollView {
            VStack(spacing: 10) {
                dashboardHeader
                loadingBanner
                if store.isLoaded && !store.funds.isEmpty {
                    if sampleFundCount > 0 && !sampleDataBannerDismissed {
                        SampleDataBanner(
                            sampleFundCount: sampleFundCount,
                            isDismissed: $sampleDataBannerDismissed,
                            onRemoved: { deleted in
                                presentBanner(BannerMessage(
                                    message: "Removed \(deleted) sample \(deleted == 1 ? "fund" : "funds")",
                                    severity: .success
                                ))
                            },
                            onError: { error, retry in
                                let message = "Failed to remove sample data. \(error.localizedDescription)"
                                presentBanner(BannerMessage(
                                    message: message,
                                    severity: .error,
                                    copyText: message,
                                    copyLabel: "Copy Error",
                                    retryLabel: "Retry",
                                    onRetry: retry
                                ))
                            }
                        )
                    }
                    if !filteredAlerts.isEmpty {
                        ActionableFundsBanner(actionableFunds: filteredAlerts, dismissedIds: $dismissedAlertIds)
                    }
                    if hasEntryData {
                        metricsGrid
                    }
                }
                if !activeSummaries.isEmpty || !closedSummaries.isEmpty { toolbarRow }
                fundList
                if store.isLoaded && !store.funds.isEmpty {
                    if let chartScope {
                        if let points = cache.dashboardTimeSeries[chartScope] {
                            let marginPoints = cache.dashboardMarginSeries[chartScope] ?? []
                            dashboardCharts(points: points, marginPoints: marginPoints)
                        } else {
                            chartLoadingIndicator
                        }
                    } else if let reason = currentChartsEmptyReason, shouldDisplayMacChartsEmptyState(for: reason) {
                        chartsEmptyStateCard(for: reason)
                    }
                }
            }
            .padding()
        }
        .background(Color.bg, ignoresSafeAreaEdges: .all)
    }

    private func shouldDisplayMacChartsEmptyState(for reason: DashboardChartsEmptyReason) -> Bool {
        if showCharts { return true }
        if case .closedOnly = reason { return true }
        return false
    }

    // MARK: - iOS Dashboard

    @ViewBuilder
    private var iosDashboard: some View {
        ScrollView {
            VStack(spacing: 12) {
                if showsLoadingBanner {
                    loadingBanner.padding(.horizontal)
                }
                if store.isLoaded && !store.funds.isEmpty {
                    // iOS header controls
                    iosHeaderControls
                    if sampleFundCount > 0 && !sampleDataBannerDismissed {
                        SampleDataBanner(
                            sampleFundCount: sampleFundCount,
                            isDismissed: $sampleDataBannerDismissed,
                            onRemoved: { deleted in
                                presentBanner(BannerMessage(
                                    message: "Removed \(deleted) sample \(deleted == 1 ? "fund" : "funds")",
                                    severity: .success
                                ))
                            },
                            onError: { error, retry in
                                let message = "Failed to remove sample data. \(error.localizedDescription)"
                                presentBanner(BannerMessage(
                                    message: message,
                                    severity: .error,
                                    copyText: message,
                                    copyLabel: "Copy Error",
                                    retryLabel: "Retry",
                                    onRetry: retry
                                ))
                            }
                        )
                        .padding(.horizontal)
                    }
                    switch selectedSegment {
                    case .funds:
                        if !filteredAlerts.isEmpty {
                            ActionableFundsBanner(actionableFunds: filteredAlerts, dismissedIds: $dismissedAlertIds)
                                .padding(.horizontal)
                        }
                        if hasEntryData {
                            iosFundsSummaryGrid
                        }
                        fundList
                            .padding(.horizontal)
                    case .analytics:
                        if hasEntryData {
                            iosMetricsGrid
                        }
                        if let chartScope {
                            if let points = cache.dashboardTimeSeries[chartScope] {
                                let marginPoints = cache.dashboardMarginSeries[chartScope] ?? []
                                iosDashboardCharts(points: points, marginPoints: marginPoints)
                            } else {
                                chartLoadingIndicator
                            }
                        } else if let reason = currentChartsEmptyReason {
                            chartsEmptyStateCard(for: reason)
                                .padding(.horizontal)
                        }
                    }
                } else {
                    fundList
                        .padding(.horizontal)
                }
            }
            .padding(.bottom, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.bg, ignoresSafeAreaEdges: .all)
        #if os(iOS)
        .toolbarBackground(Color.bgCard, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        #endif
        .refreshable { await ICloudSyncMonitor.shared.syncNow() }
    }

    // MARK: - iOS Header Controls

    @ViewBuilder
    private var iosSegmentPicker: some View {
        Picker("Dashboard section", selection: $selectedSegment) {
            ForEach(DashboardSegment.allCases, id: \.self) { segment in
                Text(segment.rawValue).tag(segment)
            }
        }
        .pickerStyle(.segmented)
        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
        .accessibilityLabel("Dashboard section")
    }

    @ViewBuilder
    private var iosHeaderControls: some View {
        VStack(spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(filteredPortfolio.activeFunds) active \u{2022} \(filteredPortfolio.closedFunds) closed")
                        .font(.caption).foregroundStyle(.textSecondary)
                    iosSegmentPicker
                }
            } else {
                HStack {
                    Text("\(filteredPortfolio.activeFunds) active \u{2022} \(filteredPortfolio.closedFunds) closed")
                        .font(.caption).foregroundStyle(.textSecondary)
                    Spacer()
                    iosSegmentPicker
                }
            }
            if platforms.count > 1 {
                ViewThatFits(in: .horizontal) {
                    Picker("Platform", selection: platformSelection) {
                        Text("All").tag(nil as String?)
                        ForEach(platforms, id: \.self) { p in
                            Text(p.capitalized).tag(p as String?)
                        }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize(horizontal: true, vertical: false)

                    Picker("Platform", selection: platformSelection) {
                        Text("All Platforms").tag(nil as String?)
                        ForEach(platforms, id: \.self) { p in
                            Text(p.capitalized).tag(p as String?)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if selectedSegment == .funds && hasAllAlertsDismissed {
                HStack {
                    Button(action: restoreDismissedAlerts) {
                        Label(
                            "Restore \(dismissedAlertCount) snoozed alert\(dismissedAlertCount == 1 ? "" : "s")",
                            systemImage: "bell.badge"
                        )
                        .font(.caption)
                        .foregroundStyle(.warningText)
                    }
                    .buttonStyle(.accessiblePlain(alignment: .leading))
                    .accessibilityLabel("Restore \(dismissedAlertCount) snoozed \(dismissedAlertCount == 1 ? "reminder" : "reminders")")
                    Spacer()
                }
            }
        }
        .padding(.horizontal)
        .padding(.top, 4)
    }

    // MARK: - iOS Metrics Grids

    @ViewBuilder
    private var iosFundsSummaryGrid: some View {
        let descriptors = dashboardFundsSummaryDescriptors(for: filteredPortfolio)
        let colCount = typeSize.isAccessibilitySize ? 1 : (isWide ? 4 : 2)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: colCount)
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(descriptors) { metric in
                MetricCard(
                    label: metric.label,
                    value: metric.value,
                    sub: metric.sub,
                    color: metric.color,
                    tooltip: metric.tooltip,
                    trend: metric.trend
                )
            }
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private var iosMetricsGrid: some View {
        let descriptors = dashboardMetricDescriptors(for: filteredPortfolio, cashFundCount: cashFundCount)
        let colCount = typeSize.isAccessibilitySize ? 1 : (isWide ? 3 : 2)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: colCount)
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(descriptors) { metric in
                MetricCard(
                    label: metric.label,
                    value: metric.value,
                    sub: metric.sub,
                    color: metric.color,
                    tooltip: metric.tooltip,
                    trend: metric.trend
                )
            }
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private func timeSeriesCharts(points: [PortfolioTimeSeriesPoint], marginPoints: [PortfolioTimeSeriesPoint]) -> some View {
        DashboardAPYChart(points: points)
        DashboardGainChart(points: points)
        DashboardFundSizeChart(points: points)
        DashboardLiquidValueChart(points: points)
        DashboardValueChart(points: points)
        DashboardMarginChart(marginData: marginPoints)
        DashboardCashVsAssetChart(points: points)
    }

    // MARK: - iOS Dashboard Charts

    @ViewBuilder
    private func iosDashboardCharts(points: [PortfolioTimeSeriesPoint], marginPoints: [PortfolioTimeSeriesPoint]) -> some View {
        let hasActive = !activeSummaries.isEmpty
        VStack(spacing: 12) {
            if isWide {
                // iPad: pie charts in a row (only when there are active funds)
                if hasActive {
                    HStack(alignment: .top, spacing: 8) {
                        FundAllocationChart(summaries: activeSummaries)
                        PortfolioAllocationChart(summaries: activeSummaries)
                        PlatformAllocationChart(summaries: activeSummaries)
                    }
                }
                // iPad: time series in 2-column grid
                LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 8) {
                    timeSeriesCharts(points: points, marginPoints: marginPoints)
                }
            } else {
                // iPhone: single column
                if hasActive {
                    FundAllocationChart(summaries: activeSummaries)
                    PortfolioAllocationChart(summaries: activeSummaries)
                    PlatformAllocationChart(summaries: activeSummaries)
                }
                timeSeriesCharts(points: points, marginPoints: marginPoints)
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Dashboard Header

    @ViewBuilder
    private var dashboardHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Dashboard")
                    .font(.largeTitle).fontWeight(.bold)
                    .foregroundStyle(.textPrimary)
                    .sectionHeading()
                if store.isLoaded && !store.funds.isEmpty {
                    Text("\(filteredPortfolio.activeFunds) active \u{2022} \(filteredPortfolio.closedFunds) closed")
                        .font(.subheadline).foregroundStyle(.textSecondary)
                }
            }

            Spacer()

            ViewThatFits(in: .horizontal) {
                headerControls(compact: false)
                headerControls(compact: true)
            }
            .sheet(isPresented: $showCreateFund) {
                CreateFundView {}
            }
        }
    }

    @ViewBuilder
    private func headerControls(compact: Bool) -> some View {
        HStack {
            if hasAllAlertsDismissed {
                Button(action: restoreDismissedAlerts) {
                    if compact {
                        Image(systemName: "bell.badge")
                            .font(.callout)
                    } else {
                        Label(
                            "Restore \(dismissedAlertCount) alert\(dismissedAlertCount == 1 ? "" : "s")",
                            systemImage: "bell.badge"
                        )
                        .font(.callout)
                    }
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .help("Restore \(dismissedAlertCount) snoozed reminder\(dismissedAlertCount == 1 ? "" : "s")")
                .accessibilityLabel("Restore \(dismissedAlertCount) snoozed \(dismissedAlertCount == 1 ? "reminder" : "reminders")")
            }

            if store.isLoaded && !store.funds.isEmpty {
                // Charts toggle
                Toggle(isOn: $showCharts) {
                    if !compact {
                        Text("Charts")
                            .font(.callout).foregroundStyle(.textSecondary)
                    }
                }
                .toggleStyle(.switch)
                .tint(.mint)
                .frame(width: compact ? nil : 110)
                .help("Show charts")
                .accessibilityLabel("Show charts")
            }

            // Platform filter
            if store.isLoaded && platforms.count > 1 {
                Picker("Platform", selection: platformSelection) {
                    Text("All").tag(nil as String?)
                    ForEach(platforms, id: \.self) { p in
                        Text(p.capitalized).tag(p as String?)
                    }
                }
                .labelsHidden()
                .frame(minWidth: compact ? nil : 150)
            }

            // Add Fund
            Button { showCreateFund = true } label: {
                if compact {
                    Image(systemName: "plus.circle.fill")
                        .font(.callout)
                } else {
                    Label("Add Fund", systemImage: "plus.circle.fill")
                        .font(.callout).fontWeight(.medium)
                }
            }
            .prominentMintButton()
            .help("Add Fund")
            .accessibilityLabel("Add Fund")
        }
    }

    // MARK: - Metrics Grid (macOS)

    @ViewBuilder
    private var metricsGrid: some View {
        let descriptors = dashboardMetricDescriptors(for: filteredPortfolio, cashFundCount: cashFundCount)
        let fullColCount = descriptors.count
        // Narrow detail panes (e.g. Stage Manager) squeeze ~62pt cards that truncate
        // every value; step the column count down so cards stay legible.
        let colCount = metricsGridWidth >= 900 ? fullColCount : (metricsGridWidth >= 600 ? 4 : 2)
        metricsGridContent(descriptors: descriptors, colCount: colCount)
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: MetricsGridWidthKey.self, value: geo.size.width)
                }
            }
            .onPreferenceChange(MetricsGridWidthKey.self) { metricsGridWidth = $0 }
    }

    @ViewBuilder
    private func metricsGridContent(descriptors: [DashboardMetricDescriptor], colCount: Int) -> some View {
        LazyVGrid(columns: Array(repeating: .init(.flexible(), spacing: 10), count: colCount), spacing: 10) {
            ForEach(descriptors) { metric in
                MetricCard(
                    label: metric.label,
                    value: metric.value,
                    sub: metric.sub,
                    color: metric.color,
                    tooltip: metric.tooltip,
                    trend: metric.trend
                )
            }
        }
    }

    // MARK: - Dashboard Charts

    @ViewBuilder
    private func dashboardCharts(points: [PortfolioTimeSeriesPoint], marginPoints: [PortfolioTimeSeriesPoint]) -> some View {
        // Allocation pie charts — adaptive grid so columns reflow cleanly on narrow macOS panes
        if !activeSummaries.isEmpty {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 260), spacing: 8, alignment: .top)],
                alignment: .leading,
                spacing: 8
            ) {
                FundAllocationChart(summaries: activeSummaries)
                PortfolioAllocationChart(summaries: activeSummaries)
                PlatformAllocationChart(summaries: activeSummaries)
            }
        }

        // Time series charts — adaptive grid so columns reflow on narrow detail panes
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 8)], spacing: 8) {
            timeSeriesCharts(points: points, marginPoints: marginPoints)
        }
    }

    @ViewBuilder
    private func chartsEmptyStateCard(for reason: DashboardChartsEmptyReason) -> some View {
        VStack(spacing: 10) {
            Image(systemName: reason.icon)
                .font(.title2)
                .foregroundStyle(.textMuted)
                .accessibilityHidden(true)

            Text(reason.title)
                .font(.headline)
                .foregroundStyle(.textPrimary)
                .multilineTextAlignment(.center)
                .sectionHeading()

            Text(reason.message)
                .font(.subheadline)
                .foregroundStyle(.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)

            if case .closedOnly(let platform) = reason, platform != nil {
                Button("Show All Platforms") {
                    storedPlatformFilter = ""
                }
                .buttonStyle(.bordered)
                .tint(.mint)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .cardStyle()
    }

    // MARK: - Toolbar Row

    @ViewBuilder
    private var toolbarRow: some View {
        HStack {
            Picker("View", selection: $viewMode) {
                ForEach(ViewMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 140)
            Spacer()
        }
    }

    // MARK: - Fund List

    @ViewBuilder
    private var fundList: some View {
        if store.funds.isEmpty {
            if !showsLoadingBanner { emptyState }
        } else if isTableMode {
            if !activeSummaries.isEmpty {
                fundTable(summaries: activeSummaries)
            }
            if !closedSummaries.isEmpty {
                closedFundTableSection
            }
        } else {
            fundCardSections(grouped: activeSummariesByPlatform, closed: false)
            if !closedSummaries.isEmpty {
                fundCardSections(grouped: closedSummariesByPlatform, closed: true)
            }
        }
    }

    @ViewBuilder
    private var closedFundTableSection: some View {
        let collapsed = isClosedTableCollapsed
        Section {
            if !collapsed {
                fundTable(summaries: closedSummaries)
            }
        } header: {
            CollapsibleSectionHeader(isExpanded: !collapsed) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    closedTableCollapsedOverride = !collapsed
                }
            } label: {
                HStack {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.caption2).foregroundStyle(.textMuted)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    Text("Closed Funds")
                        .font(.caption).fontWeight(.semibold)
                        .foregroundStyle(.textMuted)
                    Spacer()
                    Text("\(closedSummaries.count) \(closedSummaries.count == 1 ? "fund" : "funds")")
                        .font(.caption2).foregroundStyle(.textMuted)
                }
            }
            .sectionHeading()
            .padding(.top, 8)
        }
    }

    @ViewBuilder
    private func fundCardSections(grouped: [String: [FundSummary]], closed: Bool) -> some View {
        ForEach(grouped.keys.sorted(), id: \.self) { platform in
            if let platformFunds = grouped[platform] {
                let collapsed = isDashCollapsed(platform, closed: closed)
                Section {
                    if !collapsed {
                        #if os(macOS)
                        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: max(1, min(3, platformFunds.count)))
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(platformFunds, id: \.fund.id) { summary in
                                Button {
                                    navigateToFund(summary.fund.id)
                                } label: {
                                    FundCardView(summary: summary)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        #else
                        if isWide {
                            LazyVGrid(columns: [.init(.flexible(), spacing: 10), .init(.flexible(), spacing: 10)], spacing: 10) {
                                ForEach(platformFunds, id: \.fund.id) { summary in
                                    NavigationLink(value: FundDestination(fundId: summary.fund.id)) {
                                        FundCardView(summary: summary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else {
                            ForEach(platformFunds, id: \.fund.id) { summary in
                                NavigationLink(value: FundDestination(fundId: summary.fund.id)) {
                                    FundCardView(summary: summary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        #endif
                    }
                } header: {
                    CollapsibleSectionHeader(isExpanded: !collapsed) {
                        toggleDashPlatform(platform, closed: closed)
                    } label: {
                        HStack {
                            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                .font(.caption2).foregroundStyle(.textMuted)
                                .frame(width: 12)
                                .accessibilityHidden(true)
                            Text(closed ? "\(platform.capitalized) (Closed)" : platform.capitalized)
                                .font(.caption).fontWeight(.semibold)
                                .foregroundStyle(closed ? .textMuted : .textSecondary)
                            Spacer()
                            Text("\(platformFunds.count) funds")
                                .font(.caption2).foregroundStyle(.textMuted)
                        }
                    }
                    .sectionHeading()
                    .padding(.top, 8)
                }
            }
        }
    }

    @ViewBuilder
    private func fundTable(summaries: [FundSummary]) -> some View {
        if !summaries.isEmpty {
            let cols = tableColumns
            let scale = tableColumnScaleMetric / 100
            let scaledWidths = cols.map { ($0.minWidth * scale).rounded() }
            let totalMinWidth = max(
                (Self.fundTableMinWidth * scale).rounded(),
                scaledWidths.reduce(CGFloat(0), +)
                    + CGFloat(max(cols.count - 1, 0)) * 8
                    + 24
            )
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(spacing: 0) {
                    // Header
                    Grid(horizontalSpacing: 8) {
                        GridRow {
                            ForEach(Array(cols.enumerated()), id: \.offset) { index, col in
                                Text(col.label)
                                    .lineLimit(1)
                                    .frame(minWidth: scaledWidths[index], maxWidth: .infinity, alignment: col.alignment)
                            }
                        }
                    }
                    .font(.caption2).fontWeight(.semibold)
                    .foregroundStyle(.textMuted)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.bgInput.opacity(0.5))
                    .accessibilityHidden(true)

                    ForEach(summaries, id: \.fund.id) { s in
                        Button {
                            navigateToFund(s.fund.id)
                        } label: {
                            Grid(horizontalSpacing: 8) {
                                GridRow {
                                    HStack(spacing: 4) {
                                        Text(s.fund.ticker.uppercased()).fontWeight(.medium)
                                            .lineLimit(1)
                                        if s.fund.config.status == .closed {
                                            Text("Closed").font(.caption2).foregroundStyle(.textMuted)
                                                .padding(.horizontal, 4).padding(.vertical, 1)
                                                .background(Color.bgInput, in: .rect(cornerRadius: 3))
                                        }
                                    }
                                    .frame(minWidth: scaledWidths[0], maxWidth: .infinity, alignment: .leading)
                                    Text(s.fund.platform)
                                        .foregroundStyle(.textSecondary)
                                        .lineLimit(1)
                                        .frame(minWidth: scaledWidths[1], maxWidth: .infinity, alignment: .leading)
                                    Text(s.features.label)
                                        .foregroundStyle(.textMuted)
                                        .lineLimit(1)
                                        .frame(minWidth: scaledWidths[2], maxWidth: .infinity, alignment: .leading)
                                    Text(formatCurrency(s.metrics.fundSize))
                                        .lineLimit(1)
                                        .monospacedDigit()
                                        .frame(minWidth: scaledWidths[3], maxWidth: .infinity, alignment: .trailing)
                                    Text(formatCurrency(s.currentValue))
                                        .lineLimit(1)
                                        .monospacedDigit()
                                        .frame(minWidth: scaledWidths[4], maxWidth: .infinity, alignment: .trailing)
                                    TrendTableCell(
                                        value: formatCurrencySigned(s.metrics.realizedGains),
                                        color: Color.gain(s.metrics.realizedGains, includingZero: false),
                                        trend: MetricTrend.forValue(s.metrics.realizedGains),
                                        minWidth: scaledWidths[5]
                                    )
                                    TrendTableCell(
                                        value: formatPercentSigned(s.realizedAPY),
                                        color: Color.gain(s.realizedAPY, includingZero: false),
                                        trend: MetricTrend.forValue(s.realizedAPY),
                                        minWidth: scaledWidths[6]
                                    )
                                    TrendTableCell(
                                        value: formatCurrencySigned(s.liquidGain),
                                        color: Color.gain(s.liquidGain),
                                        trend: MetricTrend.forValue(s.liquidGain),
                                        minWidth: scaledWidths[7]
                                    )
                                    TrendTableCell(
                                        value: formatPercentSigned(s.liquidAPY),
                                        color: Color.gain(s.liquidAPY, includingZero: false),
                                        trend: MetricTrend.forValue(s.liquidAPY),
                                        minWidth: scaledWidths[8]
                                    )
                                    Text("\(s.fund.entries.count)")
                                        .foregroundStyle(.textMuted)
                                        .lineLimit(1)
                                        .monospacedDigit()
                                        .frame(minWidth: scaledWidths[9], maxWidth: .infinity, alignment: .trailing)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.textPrimary)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.bgCard)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibleTableRow(columns: fundTableRowColumns(s), isButton: true)

                        Divider().background(Color.bgInput)
                    }
                }
                .containerRelativeFrame(.horizontal, alignment: .leading) { length, _ in
                    max(length, totalMinWidth)
                }
            }
            .scrollIndicators(.visible)
            .clipShape(.rect(cornerRadius: 8))
        }
    }

    private func fundTableRowColumns(_ s: FundSummary) -> [AccessibleTableColumn] {
        var columns: [AccessibleTableColumn] = [
            AccessibleTableColumn("Fund", value: s.fund.ticker.uppercased()),
            AccessibleTableColumn("Platform", value: s.fund.platform),
        ]
        if s.fund.config.status == .closed {
            columns.append(AccessibleTableColumn("Status", value: "Closed"))
        }
        columns.append(contentsOf: [
            AccessibleTableColumn("Type", value: s.features.label),
            AccessibleTableColumn("Size", value: formatCurrency(s.metrics.fundSize)),
            AccessibleTableColumn("Value", value: formatCurrency(s.currentValue)),
            .signed("Realized", formattedValue: formatCurrencySigned(s.metrics.realizedGains), numericValue: s.metrics.realizedGains),
            .signed("Realized APY", formattedValue: formatPercentSigned(s.realizedAPY), numericValue: s.realizedAPY),
            .signed("Liquid", formattedValue: formatCurrencySigned(s.liquidGain), numericValue: s.liquidGain),
            .signed("Liquid APY", formattedValue: formatPercentSigned(s.liquidAPY), numericValue: s.liquidAPY),
            AccessibleTableColumn("Entries", value: "\(s.fund.entries.count)")
        ])
        return columns
    }

    private static let fundTableMinWidth: CGFloat = 1000

    static let fundTableColumnSpecs: [(label: String, alignment: Alignment, minWidth: CGFloat)] = [
        ("Fund", .leading, 90), ("Platform", .leading, 100), ("Type", .leading, 85),
        ("Size", .trailing, 85), ("Value", .trailing, 85), ("Realized", .trailing, 100),
        ("Realized APY", .trailing, 95), ("Liquid", .trailing, 100), ("Liquid APY", .trailing, 95),
        ("Entries", .trailing, 55)
    ]

    private var tableColumns: [(label: String, alignment: Alignment, minWidth: CGFloat)] {
        Self.fundTableColumnSpecs
    }

    private var emptyState: some View {
        PortfolioEmptyStateView(
            isImporting: importCoordinator.isCheckingBackup || importCoordinator.isImporting || activity.activeOperation == .importBackup,
            isLoadingSampleData: isLoadingSampleData || activity.activeOperation == .loadTestData,
            onCreateFund: { showCreateFund = true },
            onImport: { importCoordinator.pickImport(mode: .backupOrFolder) },
            onExploreSampleData: { exploreSampleData() },
            onOpenStrategyGuide: { showStrategyGuide = true }
        )
    }

    // MARK: - Platform Collapse

    private func dashPlatformKey(_ platform: String, closed: Bool) -> String {
        CollapsedPlatformsStore.sectionKey(platform: platform, closed: closed)
    }

    private func isDashCollapsed(_ platform: String, closed: Bool) -> Bool {
        collapsedDashPlatforms.contains(dashPlatformKey(platform, closed: closed))
    }

    private func toggleDashPlatform(_ platform: String, closed: Bool) {
        let key = dashPlatformKey(platform, closed: closed)
        let isNowCollapsed = !collapsedDashPlatforms.contains(key)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            if isNowCollapsed {
                collapsedDashPlatforms.insert(key)
            } else {
                collapsedDashPlatforms.remove(key)
            }
        }
        if didLoadCollapsedState {
            CollapsedPlatformsStore.save(collapsedDashPlatforms, forKey: AppStorageKeys.dashboardCollapsed)
        } else {
            pendingCollapseOverrides[key] = isNowCollapsed
        }
    }

    private var hasCompleteCollapsedSnapshot: Bool {
        CollapsedPlatformsStore.isCompletePortfolioSnapshot(
            isLoaded: store.isLoaded,
            readError: store.readError,
            pendingFundCount: store.pendingFundCount,
            hasSyncedSummaries: store.hasSyncedSummaries
        )
    }

    private func loadDashCollapsedState() {
        guard !didLoadCollapsedState else { return }
        let result = CollapsedPlatformsStore.loadOrSeedDefault(
            forKey: AppStorageKeys.dashboardCollapsed,
            closedPlatforms: store.summaries
                .filter { $0.fund.config.status == .closed }
                .map(\.fund.platform),
            isCompleteSnapshot: hasCompleteCollapsedSnapshot,
            pendingOverrides: pendingCollapseOverrides
        )
        collapsedDashPlatforms = result.keys
        didLoadCollapsedState = result.didResolve
        if result.didResolve {
            pendingCollapseOverrides.removeAll()
        }
    }

    // MARK: - Actions

    private func presentBanner(_ incoming: BannerMessage) {
        if BannerMessage.shouldReplace(current: activeBanner, with: incoming) {
            activeBanner = incoming
        }
    }

    private func exploreSampleData() {
        guard !isLoadingSampleData, !activity.isCheckingBackup, activity.begin(.loadTestData) else { return }
        isLoadingSampleData = true
        Task {
            defer {
                isLoadingSampleData = false
                activity.end()
            }
            do {
                let count = try await store.loadTestData()
                sampleDataBannerDismissed = false
                presentBanner(BannerMessage(
                    message: "Loaded \(count) sample \(count == 1 ? "fund" : "funds")",
                    severity: .success
                ))
            } catch {
                let message = "Failed to load sample data. \(error.localizedDescription)"
                presentBanner(BannerMessage(
                    message: message,
                    severity: .error,
                    copyText: message,
                    copyLabel: "Copy Error",
                    retryLabel: "Retry",
                    onRetry: { exploreSampleData() }
                ))
            }
        }
    }

    private func navigateToFund(_ id: String) {
        #if os(macOS)
        NotificationCenter.default.postSelectFund(id: id)
        #endif
    }
}

#if DEBUG
#Preview("Dashboard") {
    PreviewData.seedStore()
    return NavigationStack { DashboardView() }
}

#Preview("Dashboard — Dark") {
    PreviewData.seedStore()
    return NavigationStack { DashboardView() }
        .preferredColorScheme(.dark)
}
#endif

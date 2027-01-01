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
    private var dismissedAlerts: DismissedAlertsStore { .shared }
    @State private var alertStatusAnnouncement: String?
    @State private var alertStatusToken = 0
    @State private var collapsedDashPlatforms: Set<String> = []
    @State private var pendingCollapseOverrides: [String: Bool] = [:]
    @State private var didLoadCollapsedState = false
    /// Pairs published `activeSummaries` with the scope and monotonic generation they were
    /// computed for, keeping allocation chart `Equatable` version tokens coherent with the
    /// rendered summaries even during a transient frame where `dashboardScope` changes before
    /// `.onChange` refreshes groupings.
    struct PublishedActiveSummaries {
        var summaries: [FundSummary] = []
        var scope: DashboardScope?
        var generation = 0

        var dataVersion: String? {
            DashboardView.allocationDataVersion(for: scope, generation: generation)
        }

        mutating func update(summaries: [FundSummary], for scope: DashboardScope) {
            self.summaries = summaries
            self.scope = scope
            self.generation += 1
        }
    }

    nonisolated static func allocationDataVersion(
        for publishedScope: DashboardScope?,
        generation: Int
    ) -> String? {
        guard let publishedScope else { return nil }
        return "\(publishedScope.versionToken):summaries:\(generation)"
    }

    // Cached groupings, refreshed only on revision/platformFilter changes so
    // unrelated view invalidations (e.g. scrolling, nav) don't re-filter/re-group.
    @State private var groupingsRevision = 0
    @State private var publishedActiveSummaries = PublishedActiveSummaries()
    private var activeSummaries: [FundSummary] { publishedActiveSummaries.summaries }
    private var allocationDataVersion: String? { publishedActiveSummaries.dataVersion }
    @State private var closedSummaries: [FundSummary] = []
    @State private var activeSummariesByPlatform: [String: [FundSummary]] = [:]
    @State private var closedSummariesByPlatform: [String: [FundSummary]] = [:]
    @State private var filteredAlerts: [ActionableFund] = []
    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true
    @State private var chartCursor = ChartCursor()
    @State private var mix = PortfolioMix(active: [])
    @State private var filteredPortfolio = PortfolioMetrics()
    @State private var cashFundCount: Int = 0
    #if os(macOS)
    @State private var fundColumnCapacity = 1
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var tableColumnScaleMetric: CGFloat = 100
    @ScaledMetric(relativeTo: .callout) private var chartsToggleMinWidth: CGFloat = 110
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
        publishedActiveSummaries.update(summaries: active, for: scope)
        mix = PortfolioMix(active: active)
        closedSummaries = closed
        groupingsRevision += 1
        activeSummariesByPlatform = Dictionary(grouping: active, by: { $0.fund.platform })
        closedSummariesByPlatform = Dictionary(grouping: closed, by: { $0.fund.platform })
        let allFiltered = active + closed
        filteredAlerts = store.actionableFunds.filter { scope.includes($0.fund) }
        filteredPortfolio = store.filteredPortfolio(platform: scope.platform)
        cashFundCount = allFiltered.filter { $0.isCash }.count
    }

    var platforms: [String] { store.platforms }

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

    private var dismissedAlertIdsBinding: Binding<Set<String>> {
        Binding(
            get: { dismissedAlerts.dismissedIds },
            set: { dismissedAlerts.setDismissedIds($0) }
        )
    }

    private var dismissedAlertCount: Int {
        filteredAlerts.filter { dismissedAlerts.dismissedIds.contains($0.id) }.count
    }

    private var visibleAlertCount: Int {
        dismissedAlerts.unsnoozedCount(for: filteredAlerts)
    }

    private var hasAllAlertsDismissed: Bool {
        dismissedAlertCount > 0 && visibleAlertCount == 0
    }

    private func restoreDismissedAlerts() {
        let restoredCount = dismissedAlertCount
        dismissedAlerts.restore(ids: filteredAlerts.map(\.id))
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
                CreateFundView { fundId in
                    notifyFundCreated(id: fundId)
                }
            }
        #endif
        }
        .environment(\.chartCursor, chartCursor)
        .onChange(of: dashboardScope, initial: true) { _, scope in
            refreshGroupings(for: scope)
        }
        .task(id: chartScope) { [chartScope] in
            guard let chartScope else { return }
            await cache.loadDashboardTimeSeries(funds: store.funds, for: chartScope)
        }
        .statusAnnouncement(of: alertStatusToken) {
            alertStatusAnnouncement
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                dismissedAlerts.refresh()
            }
        }
        .onAppear {
            loadDashCollapsedState()
            dismissedAlerts.refresh()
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

    private var loadingBanner: some View {
        PortfolioStatusBanner(store: store)
    }

    @ViewBuilder
    private var macDashboard: some View {
        ScrollView {
            VStack(spacing: 10) {
                dashboardHeader
                loadingBanner
                if store.isLoaded && !store.funds.isEmpty {
                    SampleDataBanner(
                        sampleFundCount: store.sampleFundCount,
                        isDismissed: $sampleDataBannerDismissed,
                        onBanner: { presentBanner($0) }
                    )
                    if !filteredAlerts.isEmpty {
                        ActionableFundsBanner(actionableFunds: filteredAlerts, dismissedIds: dismissedAlertIdsBinding)
                    }
                    if hasEntryData {
                        if showInstruments { overview(compact: false) }
                        metricsGrid
                    }
                    if let chartScope {
                        if let points = cache.dashboardTimeSeries[chartScope] {
                            let marginPoints = cache.dashboardMarginSeries[chartScope] ?? []
                            dashboardCharts(
                                points: points,
                                marginPoints: marginPoints,
                                dataVersion: chartScope.versionToken,
                                allocationDataVersion: allocationDataVersion
                            )
                        } else {
                            chartLoadingIndicator
                        }
                    } else if let reason = currentChartsEmptyReason, shouldDisplayMacChartsEmptyState(for: reason) {
                        chartsEmptyStateCard(for: reason)
                    }
                }
                if !activeSummaries.isEmpty || !closedSummaries.isEmpty { toolbarRow }
                fundList
            }
            #if os(macOS)
            .onGeometryChange(for: Int.self) { proxy in
                CardGrid(minimumWidth: 355, spacing: 10, maxColumns: 3).columnCapacity(width: proxy.size.width)
            } action: { fundColumnCapacity = $0 }
            #endif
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
                    SampleDataBanner(
                        sampleFundCount: store.sampleFundCount,
                        isDismissed: $sampleDataBannerDismissed,
                        horizontalPadding: true,
                        onBanner: { presentBanner($0) }
                    )
                    switch selectedSegment {
                    case .funds:
                        if !filteredAlerts.isEmpty {
                            ActionableFundsBanner(actionableFunds: filteredAlerts, dismissedIds: dismissedAlertIdsBinding)
                                .padding(.horizontal)
                        }
                        if hasEntryData {
                            if showInstruments { overview(compact: true).padding(.horizontal) }
                            iosFundsSummaryGrid
                        }
                        fundList
                            .padding(.horizontal)
                    case .analytics:
                        if hasEntryData {
                            if showInstruments { overview(compact: false).padding(.horizontal) }
                            iosMetricsGrid
                        }
                        if let chartScope {
                            if let points = cache.dashboardTimeSeries[chartScope] {
                                let marginPoints = cache.dashboardMarginSeries[chartScope] ?? []
                                iosDashboardCharts(
                                    points: points,
                                    marginPoints: marginPoints,
                                    dataVersion: chartScope.versionToken,
                                    allocationDataVersion: allocationDataVersion
                                )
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
        let colCount = typeSize.isAccessibilitySize ? 1 : (isWide && !showInstruments ? 4 : 2)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: colCount)
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(descriptors.dropFirst(showInstruments ? 2 : 0)) { metric in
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
            ForEach(descriptors.dropFirst(showInstruments ? 2 : 0)) { metric in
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
    private func timeSeriesCharts(
        points: [PortfolioTimeSeriesPoint],
        marginPoints: [PortfolioTimeSeriesPoint],
        dataVersion: String
    ) -> some View {
        DashboardAPYChart(points: points, dataVersion: dataVersion)
        DashboardGainChart(points: points, dataVersion: dataVersion)
        DashboardFundSizeChart(points: points, dataVersion: dataVersion)
        DashboardLiquidValueChart(points: points, dataVersion: dataVersion)
        DashboardValueChart(points: points, dataVersion: dataVersion)
        if !marginPoints.isEmpty { DashboardMarginChart(marginData: marginPoints, dataVersion: dataVersion) }
        DashboardCashVsAssetChart(points: points, dataVersion: dataVersion)
    }

    // MARK: - iOS Dashboard Charts

    @ViewBuilder
    private func iosDashboardCharts(
        points: [PortfolioTimeSeriesPoint],
        marginPoints: [PortfolioTimeSeriesPoint],
        dataVersion: String,
        allocationDataVersion: String?
    ) -> some View {
        let hasActive = !activeSummaries.isEmpty
        VStack(spacing: 12) {
            if isWide && !typeSize.isAccessibilitySize {
                // iPad: pie charts in a row (only when there are active funds)
                if hasActive {
                    HStack(alignment: .top, spacing: 8) {
                        FundAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
                        PortfolioAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
                        PlatformAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
                    }
                }
                // iPad: time series in 2-column grid
                LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 8) {
                    timeSeriesCharts(points: points, marginPoints: marginPoints, dataVersion: dataVersion)
                }
            } else {
                // iPhone: single column
                if hasActive {
                    FundAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
                    PortfolioAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
                    PlatformAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
                }
                timeSeriesCharts(points: points, marginPoints: marginPoints, dataVersion: dataVersion)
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
                CreateFundView { fundId in
                    notifyFundCreated(id: fundId)
                }
            }
        }
    }

    @ViewBuilder
    private func headerControls(compact: Bool) -> some View {
        HStack {
            if hasAllAlertsDismissed {
                Button(action: restoreDismissedAlerts) {
                    Group {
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
                    .actionBadge(tone: .warning)
                }
                .buttonStyle(.accessiblePlain)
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
                .frame(minWidth: compact ? nil : chartsToggleMinWidth)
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

    @ViewBuilder
    private func overview(compact: Bool) -> some View {
        let metrics = compact ? dashboardFundsSummaryDescriptors(for: filteredPortfolio)
            : dashboardMetricDescriptors(for: filteredPortfolio, cashFundCount: cashFundCount)
        let resolvedScope = chartScope
        let cachedPoints = resolvedScope.flatMap { cache.dashboardTimeSeries[$0] }
        let points = cachedPoints ?? []
        let dataVersion = cachedPoints != nil ? resolvedScope?.versionToken : nil
        PortfolioOverview(metrics: metrics, mix: mix, points: points, dataVersion: dataVersion)
    }

    // MARK: - Metrics Grid (macOS)

    @ViewBuilder
    private var metricsGrid: some View {
        let descriptors = dashboardMetricDescriptors(for: filteredPortfolio, cashFundCount: cashFundCount)
        CardGrid(minimumWidth: 148, spacing: 10) {
            ForEach(descriptors.dropFirst(showInstruments ? 2 : 0)) { metric in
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
    private func dashboardCharts(
        points: [PortfolioTimeSeriesPoint],
        marginPoints: [PortfolioTimeSeriesPoint],
        dataVersion: String,
        allocationDataVersion: String?
    ) -> some View {
        Text("Portfolio charts")
            .font(.headline).foregroundStyle(.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sectionHeading()
        if !activeSummaries.isEmpty {
            CardGrid(minimumWidth: 260, spacing: 10) {
                FundAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
                PortfolioAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
                PlatformAllocationChart(summaries: activeSummaries, dataVersion: allocationDataVersion)
            }
        }

        CardGrid(minimumWidth: 290, spacing: 10, maxColumns: 4) {
            timeSeriesCharts(points: points, marginPoints: marginPoints, dataVersion: dataVersion)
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
        let isAccessibility = typeSize.isAccessibilitySize
        HStack {
            Picker("View", selection: $viewMode) {
                ForEach(ViewMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(
                minWidth: isAccessibility ? nil : 140,
                maxWidth: isAccessibility ? .infinity : nil
            )
            .fixedSize(horizontal: !isAccessibility, vertical: false)
            if !isAccessibility {
                Spacer()
            }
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
                        // Keep large portfolios lazy, with enough rows to avoid squeezing cards.
                        let capacity = typeSize.isAccessibilitySize ? 1 : fundColumnCapacity
                        let count = CardGrid.balancedColumns(count: platformFunds.count, capacity: capacity)
                        let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: count)
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(platformFunds, id: \.fund.id) { summary in
                                Button {
                                    navigateToFund(summary.fund.id)
                                } label: {
                                    FundCardView(summary: summary)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 12))
                            }
                        }
                        #else
                        if isWide && !typeSize.isAccessibilitySize {
                            LazyVGrid(columns: [.init(.flexible(), spacing: 10), .init(.flexible(), spacing: 10)], spacing: 10) {
                                ForEach(platformFunds, id: \.fund.id) { summary in
                                    NavigationLink(value: FundDestination(fundId: summary.fund.id)) {
                                        FundCardView(summary: summary)
                                    }
                                    .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 12))
                                }
                            }
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(platformFunds, id: \.fund.id) { summary in
                                    NavigationLink(value: FundDestination(fundId: summary.fund.id)) {
                                        FundCardView(summary: summary)
                                    }
                                    .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 12))
                                }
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
            DashboardFundTableView(
                revision: groupingsRevision,
                platformFilter: dashboardScope.platform,
                summaries: summaries,
                columnScale: tableColumnScaleMetric / 100,
                onSelectFund: navigateToFund
            )
            .equatable()
        }
    }

    struct FundTableRowMetrics: Equatable, Sendable {
        let realized: Double
        let realizedAPY: Double
        let liquidGain: Double
        let liquidAPY: Double
    }

    nonisolated static func fundTableRowMetrics(for s: FundSummary) -> FundTableRowMetrics {
        FundTableRowMetrics(
            realized: s.effectiveRealized,
            realizedAPY: s.effectiveRealizedAPY,
            liquidGain: s.effectiveLiquidGain,
            liquidAPY: s.effectiveLiquidAPY
        )
    }

    nonisolated static func fundTableRowColumns(_ s: FundSummary) -> [AccessibleTableColumn] {
        let rowMetrics = fundTableRowMetrics(for: s)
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
            .signed("Realized", formattedValue: formatCurrencySigned(rowMetrics.realized), numericValue: rowMetrics.realized),
            .signed("Realized APY", formattedValue: formatPercentSigned(rowMetrics.realizedAPY), numericValue: rowMetrics.realizedAPY),
            .signed("Liquid", formattedValue: formatCurrencySigned(rowMetrics.liquidGain), numericValue: rowMetrics.liquidGain),
            .signed("Liquid APY", formattedValue: formatPercentSigned(rowMetrics.liquidAPY), numericValue: rowMetrics.liquidAPY),
            AccessibleTableColumn("Entries", value: "\(s.fund.entries.count)")
        ])
        return columns
    }

    nonisolated static let fundTableMinWidth: CGFloat = 1000

    nonisolated static let fundTableColumnSpecs: [(label: String, alignment: Alignment, minWidth: CGFloat)] = [
        ("Fund", .leading, 90), ("Platform", .leading, 100), ("Type", .leading, 85),
        ("Size", .trailing, 85), ("Value", .trailing, 85), ("Realized", .trailing, 100),
        ("Realized APY", .trailing, 95), ("Liquid", .trailing, 100), ("Liquid APY", .trailing, 95),
        ("Entries", .trailing, 55)
    ]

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
        guard !isLoadingSampleData, !activity.isBusy, !activity.isCheckingBackup else { return }
        isLoadingSampleData = true
        Task {
            defer { isLoadingSampleData = false }
            await SampleDataBanner.performLoad(
                activity: activity,
                onBanner: { presentBanner($0) }
            )
        }
    }

    private func navigateToFund(_ id: String) {
        #if os(macOS)
        NotificationCenter.default.postSelectFund(id: id)
        #endif
    }
}

struct DashboardFundTableView: View, Equatable {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let revision: Int
    let platformFilter: String?
    let summaries: [FundSummary]
    let columnScale: CGFloat
    let onSelectFund: (String) -> Void

    nonisolated static var maxViewportHeight: CGFloat {
        #if os(macOS)
        520
        #else
        440
        #endif
    }

    nonisolated static func viewportHeight(
        rowCount: Int,
        scale: CGFloat = 1,
        isAccessibilitySize: Bool = false,
        maxHeight: CGFloat = maxViewportHeight
    ) -> CGFloat {
        let effectiveScale = scale.isFinite ? max(1, scale) : 1
        let lineMultiplier: CGFloat = isAccessibilitySize ? 1.5 : 1
        let headerHeight = (32 * effectiveScale * lineMultiplier).rounded()
        let rowHeight = (32 * effectiveScale * lineMultiplier).rounded()
        let estimatedContentHeight = headerHeight + CGFloat(max(rowCount, 1)) * rowHeight
        return min(estimatedContentHeight, maxHeight)
    }

    nonisolated static func == (lhs: DashboardFundTableView, rhs: DashboardFundTableView) -> Bool {
        lhs.revision == rhs.revision
            && lhs.platformFilter == rhs.platformFilter
            && lhs.summaries.count == rhs.summaries.count
            && lhs.columnScale == rhs.columnScale
    }

    var body: some View {
        let cols = DashboardView.fundTableColumnSpecs
        let scale = columnScale
        let scaledWidths = cols.map { ($0.minWidth * scale).rounded() }
        let totalMinWidth = max(
            (DashboardView.fundTableMinWidth * scale).rounded(),
            scaledWidths.reduce(CGFloat(0), +)
                + CGFloat(max(cols.count - 1, 0)) * 8
                + 24
        )
        let viewportHeight = Self.viewportHeight(
            rowCount: summaries.count,
            scale: scale,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )

        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(summaries, id: \.fund.id) { summary in
                        DashboardFundRowView(
                            summary: summary,
                            scaledWidths: scaledWidths,
                            onSelectFund: onSelectFund
                        )
                        .equatable()

                        Divider().background(Color.bgInput)
                    }
                } header: {
                    Grid(horizontalSpacing: 8) {
                        GridRow {
                            ForEach(Array(cols.enumerated()), id: \.offset) { index, col in
                                Text(col.label)
                                    .dynamicTypeLineLimit(standardLimit: 1)
                                    .frame(minWidth: scaledWidths[index], maxWidth: .infinity, alignment: col.alignment)
                            }
                        }
                    }
                    .font(.caption2).fontWeight(.semibold)
                    .foregroundStyle(.textMuted)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.bgInput.opacity(0.5))
                    .background(Color.bgCard)
                    .accessibilityHidden(true)
                }
            }
            .containerRelativeFrame(.horizontal, alignment: .leading) { length, _ in
                max(length, totalMinWidth)
            }
        }
        .frame(height: viewportHeight)
        .scrollIndicators(.visible)
        .clipShape(.rect(cornerRadius: 8))
    }
}

struct DashboardFundRowView: View, Equatable {
    let summary: FundSummary
    let scaledWidths: [CGFloat]
    let onSelectFund: (String) -> Void

    nonisolated static func == (lhs: DashboardFundRowView, rhs: DashboardFundRowView) -> Bool {
        lhs.summary.fund.id == rhs.summary.fund.id
            && lhs.summary.fund.ticker == rhs.summary.fund.ticker
            && lhs.summary.fund.platform == rhs.summary.fund.platform
            && lhs.summary.fund.config.status == rhs.summary.fund.config.status
            && lhs.summary.features.label == rhs.summary.features.label
            && lhs.summary.metrics.fundSize == rhs.summary.metrics.fundSize
            && lhs.summary.currentValue == rhs.summary.currentValue
            && lhs.summary.effectiveRealized == rhs.summary.effectiveRealized
            && lhs.summary.effectiveRealizedAPY == rhs.summary.effectiveRealizedAPY
            && lhs.summary.effectiveLiquidGain == rhs.summary.effectiveLiquidGain
            && lhs.summary.effectiveLiquidAPY == rhs.summary.effectiveLiquidAPY
            && lhs.summary.fund.entries.count == rhs.summary.fund.entries.count
            && lhs.scaledWidths == rhs.scaledWidths
    }

    var body: some View {
        let rowMetrics = DashboardView.fundTableRowMetrics(for: summary)
        Button {
            onSelectFund(summary.fund.id)
        } label: {
            Grid(horizontalSpacing: 8) {
                GridRow {
                    HStack(spacing: 4) {
                        Text(summary.fund.ticker.uppercased()).fontWeight(.medium)
                            .dynamicTypeLineLimit(standardLimit: 1)
                        if summary.fund.config.status == .closed {
                            Text("Closed").font(.caption2).foregroundStyle(.textMuted)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Color.bgInput, in: .rect(cornerRadius: 3))
                        }
                    }
                    .frame(minWidth: scaledWidths[0], maxWidth: .infinity, alignment: .leading)
                    Text(summary.fund.platform)
                        .foregroundStyle(.textSecondary)
                        .dynamicTypeLineLimit(standardLimit: 1)
                        .frame(minWidth: scaledWidths[1], maxWidth: .infinity, alignment: .leading)
                    Text(summary.features.label)
                        .foregroundStyle(.textMuted)
                        .dynamicTypeLineLimit(standardLimit: 1)
                        .frame(minWidth: scaledWidths[2], maxWidth: .infinity, alignment: .leading)
                    Text(formatCurrency(summary.metrics.fundSize))
                        .dynamicTypeLineLimit(standardLimit: 1)
                        .monospacedDigit()
                        .frame(minWidth: scaledWidths[3], maxWidth: .infinity, alignment: .trailing)
                    Text(formatCurrency(summary.currentValue))
                        .dynamicTypeLineLimit(standardLimit: 1)
                        .monospacedDigit()
                        .frame(minWidth: scaledWidths[4], maxWidth: .infinity, alignment: .trailing)
                    TrendTableCell(
                        value: formatCurrencySigned(rowMetrics.realized),
                        color: Color.gain(rowMetrics.realized, includingZero: false),
                        trend: MetricTrend.forValue(rowMetrics.realized),
                        minWidth: scaledWidths[5]
                    )
                    TrendTableCell(
                        value: formatPercentSigned(rowMetrics.realizedAPY),
                        color: Color.gain(rowMetrics.realizedAPY, includingZero: false),
                        trend: MetricTrend.forValue(rowMetrics.realizedAPY),
                        minWidth: scaledWidths[6]
                    )
                    TrendTableCell(
                        value: formatCurrencySigned(rowMetrics.liquidGain),
                        color: Color.gain(rowMetrics.liquidGain),
                        trend: MetricTrend.forValue(rowMetrics.liquidGain),
                        minWidth: scaledWidths[7]
                    )
                    TrendTableCell(
                        value: formatPercentSigned(rowMetrics.liquidAPY),
                        color: Color.gain(rowMetrics.liquidAPY, includingZero: false),
                        trend: MetricTrend.forValue(rowMetrics.liquidAPY),
                        minWidth: scaledWidths[8]
                    )
                    Text("\(summary.fund.entries.count)")
                        .foregroundStyle(.textMuted)
                        .dynamicTypeLineLimit(standardLimit: 1)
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
        .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 4))
        .accessibleTableRow(isButton: true) {
            DashboardView.fundTableRowColumns(summary)
        }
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

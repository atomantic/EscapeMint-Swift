import SwiftUI
import Charts
import UniformTypeIdentifiers
import os

private let dashboardLogger = Logger(subsystem: "net.shadowpuppet.EscapeMint", category: "Dashboard")

private struct MetricsGridWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 900
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct DashboardView: View, SizeClassAware {
    private var store: FundDataStore { .shared }
    private var cache: ChartCache { .shared }
    @State private var showCreateFund = false
    @State private var showImport = false
    @State private var showCharts = true
    @State private var platformFilter: String? = nil
    @State private var viewMode: ViewMode = .grid
    @State private var dismissedAlertIds: Set<String> = []
    @State private var collapsedDashPlatforms: Set<String> = []
    @State private var importErrorMessage: String?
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
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum ViewMode: String, CaseIterable {
        case grid = "Grid"
        case table = "Table"
    }

    private var dashboardScope: DashboardScope {
        DashboardScope(revision: store.revision, platform: platformFilter, availablePlatforms: platforms)
    }

    private var platformSelection: Binding<String?> {
        Binding(get: { dashboardScope.platform }, set: { platformFilter = $0 })
    }

    private func refreshGroupings(for scope: DashboardScope) {
        platformFilter = scope.platform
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

    /// True when at least one fund has entry data worth showing metrics for
    private var hasEntryData: Bool {
        chartDataAvailable || (store.isLoaded && closedSummaries.contains { !$0.fund.entries.isEmpty })
    }

    private var chartDataAvailable: Bool {
        store.isLoaded && activeSummaries.contains { !$0.fund.entries.isEmpty }
    }

    private var chartScope: DashboardScope? {
        showCharts && chartDataAvailable ? dashboardScope : nil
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
                        .foregroundColor(.mint)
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
        .onAppear { loadDashCollapsedState() }
        .alert("Import failed", isPresented: Binding(
            get: { importErrorMessage != nil },
            set: { if !$0 { importErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { importErrorMessage = nil }
        } message: {
            Text("\(importErrorMessage ?? "")\n\nChoose the folder containing the EscapeMint .tsv and .json fund files, then try again.")
        }
    }

    @ViewBuilder
    private var chartLoadingIndicator: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Computing charts\u{2026}").font(.caption).foregroundColor(.textSecondary)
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
                    if !filteredAlerts.isEmpty {
                        ActionableFundsBanner(actionableFunds: filteredAlerts, dismissedIds: $dismissedAlertIds)
                    }
                    if hasEntryData {
                        metricsGrid
                    }
                }
                if let chartScope {
                    if let points = cache.dashboardTimeSeries[chartScope] {
                        let marginPoints = cache.dashboardMarginSeries[chartScope] ?? []
                        dashboardCharts(points: points, marginPoints: marginPoints)
                    } else {
                        chartLoadingIndicator
                    }
                }
                if !activeSummaries.isEmpty { toolbarRow }
                fundList
            }
            .padding()
        }
        .background(Color.bg.ignoresSafeArea())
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
                    if !filteredAlerts.isEmpty {
                        ActionableFundsBanner(actionableFunds: filteredAlerts, dismissedIds: $dismissedAlertIds)
                            .padding(.horizontal)
                    }
                    if hasEntryData {
                        iosMetricsGrid
                    }
                }
                if let chartScope {
                    if let points = cache.dashboardTimeSeries[chartScope] {
                        let marginPoints = cache.dashboardMarginSeries[chartScope] ?? []
                        iosDashboardCharts(points: points, marginPoints: marginPoints)
                    } else {
                        chartLoadingIndicator
                    }
                }
                fundList
                    .padding(.horizontal)
            }
            .padding(.bottom, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.bg.ignoresSafeArea())
        #if os(iOS)
        .toolbarBackground(Color.bgCard, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        #endif
        .refreshable { await ICloudSyncMonitor.shared.syncNow() }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                importFunds(from: url)
            }
        }
    }

    // MARK: - iOS Header Controls

    @ViewBuilder
    private var iosHeaderControls: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(filteredPortfolio.activeFunds) active \u{2022} \(filteredPortfolio.closedFunds) closed")
                    .font(.caption).foregroundColor(.textSecondary)
                Spacer()
                if chartDataAvailable {
                    Toggle("Show charts", isOn: $showCharts)
                    .toggleStyle(.switch)
                    .tint(.mint)
                    .labelsHidden()
                    .accessibilityLabel("Show charts")
                    Text("Charts")
                        .font(.caption).foregroundColor(.textSecondary)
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
        }
        .padding(.horizontal)
        .padding(.top, 4)
    }

    // MARK: - iOS Metrics Grid

    @ViewBuilder
    private var iosMetricsGrid: some View {
        let p = filteredPortfolio
        let colCount = typeSize.isAccessibilitySize ? 1 : (isWide ? 3 : 2)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: colCount)
        LazyVGrid(columns: columns, spacing: 8) {
            MetricCard(label: "Fund Size", value: formatCurrency(p.totalFundSize), sub: "\(p.funds.count) funds", tooltip: "Total capital allocated across all funds")
            MetricCard(label: "Value", value: formatCurrency(p.totalValue), sub: "\(p.activeFunds) active", tooltip: "Current market value of all positions")
            MetricCard(label: "Realized", value: formatCurrencySigned(p.totalRealizedGains), color: Color.gain(p.totalRealizedGains, includingZero: false), tooltip: "Profits already extracted: dividends, interest, and sell profits minus expenses", trend: MetricTrend.forValue(p.totalRealizedGains))
            MetricCard(label: "R.APY", value: formatPercentSigned(p.realizedAPY), color: Color.gain(p.realizedAPY, includingZero: false), tooltip: "Annualized realized return. Time-Weighted Fund Size: \(formatCurrency(p.totalTimeWeightedFundSize))", trend: MetricTrend.forValue(p.realizedAPY))
            MetricCard(label: "Unrealized", value: formatCurrencySigned(p.totalUnrealizedGains), color: Color.gain(p.totalUnrealizedGains), tooltip: "Paper gains: Current Value minus Cost Basis (not yet realized)", trend: MetricTrend.forValue(p.totalUnrealizedGains))
            MetricCard(label: "Liquid", value: formatCurrencySigned(p.totalGainUsd), color: Color.gain(p.totalGainUsd), tooltip: "Total lifetime gain: Unrealized + Realized (if liquidated now)", trend: MetricTrend.forValue(p.totalGainUsd))
            MetricCard(label: "L.APY", value: formatPercentSigned(p.liquidAPY), color: Color.gain(p.liquidAPY, includingZero: false), tooltip: "Annualized return based on total liquid gain", trend: MetricTrend.forValue(p.liquidAPY))
            MetricCard(label: "Projected", value: formatCurrencySigned(p.projectedAnnualReturn), color: Color.gain(p.projectedAnnualReturn, includingZero: false), tooltip: "Expected annual return if current realized APY continues", trend: MetricTrend.forValue(p.projectedAnnualReturn))
            MetricCard(label: "Cash", value: formatCurrency(p.cashBalance), sub: "\(cashFundCount) cash funds", tooltip: "Total cash across \(cashFundCount) platform cash funds")
            MetricCard(label: "Interest", value: formatCurrency(p.totalInterest), sub: "Earned to date", trend: p.totalInterest > 0 ? .inflow : .neutral)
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
                    .foregroundColor(.textPrimary)
                    .sectionHeading()
                if store.isLoaded && !store.funds.isEmpty {
                    Text("\(filteredPortfolio.activeFunds) active \u{2022} \(filteredPortfolio.closedFunds) closed")
                        .font(.subheadline).foregroundColor(.textSecondary)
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
            if chartDataAvailable {
                // Charts toggle
                Toggle(isOn: $showCharts) {
                    if !compact {
                        Text("Charts")
                            .font(.callout).foregroundColor(.textSecondary)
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
            .buttonStyle(.borderedProminent)
            .tint(.mint)
            .help("Add Fund")
            .accessibilityLabel("Add Fund")
        }
    }

    // MARK: - Metrics Grid (macOS)

    @ViewBuilder
    private var metricsGrid: some View {
        let p = filteredPortfolio
        let fundCount = p.funds.count
        let avgDays = fundCount > 0 ? p.totalDaysActive / fundCount : 0
        let unrealizedPct = p.totalStartInput > 0 ? p.totalUnrealizedGains / p.totalStartInput : 0
        let liquidPct = p.totalStartInput > 0 ? p.totalGainUsd / p.totalStartInput : 0
        let hasCash = p.cashBalance > 0.01
        let fullColCount = hasCash ? 9 : 8
        // Narrow detail panes (e.g. Stage Manager) squeeze ~62pt cards that truncate
        // every value; step the column count down so cards stay legible.
        let colCount = metricsGridWidth >= 900 ? fullColCount : (metricsGridWidth >= 600 ? 4 : 2)
        metricsGridContent(p: p, fundCount: fundCount, avgDays: avgDays, unrealizedPct: unrealizedPct, liquidPct: liquidPct, hasCash: hasCash, colCount: colCount)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: MetricsGridWidthKey.self, value: geo.size.width)
                }
            )
            .onPreferenceChange(MetricsGridWidthKey.self) { metricsGridWidth = $0 }
    }

    @ViewBuilder
    private func metricsGridContent(p: PortfolioMetrics, fundCount: Int, avgDays: Int, unrealizedPct: Double, liquidPct: Double, hasCash: Bool, colCount: Int) -> some View {
        LazyVGrid(columns: Array(repeating: .init(.flexible(), spacing: 10), count: colCount), spacing: 10) {
            MetricCard(label: "Total Fund Size", value: formatCurrency(p.totalFundSize), sub: "\(fundCount) funds", tooltip: "Total capital allocated across all funds")
            MetricCard(label: "Current Value", value: formatCurrency(p.totalValue), sub: "\(p.activeFunds) active", tooltip: "Current market value of all positions")
            MetricCard(label: "Realized Gain", value: formatCurrencySigned(p.totalRealizedGains), sub: "Divs + Interest + Sells", color: Color.gain(p.totalRealizedGains, includingZero: false), tooltip: "Profits already extracted: dividends, interest, and sell profits minus expenses", trend: MetricTrend.forValue(p.totalRealizedGains))
            MetricCard(label: "Realized APY", value: formatPercentSigned(p.realizedAPY), sub: "\(avgDays) avg days", color: Color.gain(p.realizedAPY, includingZero: false), tooltip: "Annualized realized return. Time-Weighted Fund Size: \(formatCurrency(p.totalTimeWeightedFundSize))", trend: MetricTrend.forValue(p.realizedAPY))
            MetricCard(label: "Unrealized Gain", value: formatCurrencySigned(p.totalUnrealizedGains), sub: formatPercentSigned(unrealizedPct), color: Color.gain(p.totalUnrealizedGains), tooltip: "Paper gains: Current Value minus Cost Basis (not yet realized)", trend: MetricTrend.forValue(p.totalUnrealizedGains))
            MetricCard(label: "Liquid Gain", value: formatCurrencySigned(p.totalGainUsd), sub: formatPercentSigned(liquidPct), color: Color.gain(p.totalGainUsd), tooltip: "Total lifetime gain: Unrealized + Realized (if liquidated now)", trend: MetricTrend.forValue(p.totalGainUsd))
            MetricCard(label: "Liquid APY", value: formatPercentSigned(p.liquidAPY), sub: "If liquidated now", color: Color.gain(p.liquidAPY, includingZero: false), tooltip: "Annualized return based on total liquid gain", trend: MetricTrend.forValue(p.liquidAPY))
            MetricCard(label: "Projected Annual", value: formatCurrencySigned(p.projectedAnnualReturn), sub: "Based on realized APY", color: Color.gain(p.projectedAnnualReturn, includingZero: false), tooltip: "Expected annual return if current realized APY continues", trend: MetricTrend.forValue(p.projectedAnnualReturn))
            if hasCash {
                MetricCard(label: "Cash Balance", value: formatCurrency(p.cashBalance), sub: "Interest: \(formatCurrency(p.totalInterest))", tooltip: "Total cash across \(cashFundCount) platform cash funds")
            }
        }
    }

    // MARK: - Dashboard Charts

    @ViewBuilder
    private func dashboardCharts(points: [PortfolioTimeSeriesPoint], marginPoints: [PortfolioTimeSeriesPoint]) -> some View {
        // Allocation pie charts row (only when there are active funds)
        if !activeSummaries.isEmpty {
            HStack(alignment: .top, spacing: 8) {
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
        } else {
            if viewMode == .table {
                fundTable
            } else {
                fundCards
            }
            closedFundCards
        }
    }

    @ViewBuilder
    private var fundCards: some View {
        let grouped = activeSummariesByPlatform
        ForEach(grouped.keys.sorted(), id: \.self) { platform in
            if let platformFunds = grouped[platform] {
                Section {
                    if !isDashCollapsed(platform, closed: false) {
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
                                    NavigationLink(destination: FundDetailView(fundId: summary.fund.id)) {
                                        FundCardView(summary: summary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else {
                            ForEach(platformFunds, id: \.fund.id) { summary in
                                NavigationLink(destination: FundDetailView(fundId: summary.fund.id)) {
                                    FundCardView(summary: summary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        #endif
                    }
                } header: {
                    CollapsibleSectionHeader(isExpanded: !isDashCollapsed(platform, closed: false)) {
                        toggleDashPlatform(platform, closed: false)
                    } label: {
                        HStack {
                            Image(systemName: isDashCollapsed(platform, closed: false) ? "chevron.right" : "chevron.down")
                                .font(.caption2).foregroundColor(.textMuted)
                                .frame(width: 12)
                                .accessibilityHidden(true)
                            Text(platform.capitalized)
                                .font(.caption).fontWeight(.semibold)
                                .foregroundColor(.textSecondary)
                            Spacer()
                            Text("\(platformFunds.count) funds")
                                .font(.caption2).foregroundColor(.textMuted)
                        }
                    }
                    .sectionHeading()
                    .padding(.top, 8)
                }
            }
        }
    }

    @ViewBuilder
    private var closedFundCards: some View {
        if !closedSummaries.isEmpty {
            ForEach(closedSummariesByPlatform.keys.sorted(), id: \.self) { platform in
                if let platformFunds = closedSummariesByPlatform[platform] {
                    Section {
                        if !isDashCollapsed(platform, closed: true) {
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
                                        NavigationLink(destination: FundDetailView(fundId: summary.fund.id)) {
                                            FundCardView(summary: summary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            } else {
                                ForEach(platformFunds, id: \.fund.id) { summary in
                                    NavigationLink(destination: FundDetailView(fundId: summary.fund.id)) {
                                        FundCardView(summary: summary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            #endif
                        }
                    } header: {
                        CollapsibleSectionHeader(isExpanded: !isDashCollapsed(platform, closed: true)) {
                            toggleDashPlatform(platform, closed: true)
                        } label: {
                            HStack {
                                Image(systemName: isDashCollapsed(platform, closed: true) ? "chevron.right" : "chevron.down")
                                    .font(.caption2).foregroundColor(.textMuted)
                                    .frame(width: 12)
                                    .accessibilityHidden(true)
                                Text("\(platform.capitalized) (Closed)")
                                    .font(.caption).fontWeight(.semibold)
                                    .foregroundColor(.textMuted)
                                Spacer()
                                Text("\(platformFunds.count) funds")
                                    .font(.caption2).foregroundColor(.textMuted)
                            }
                        }
                        .sectionHeading()
                        .padding(.top, 8)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var fundTable: some View {
        if !activeSummaries.isEmpty {
            let cols = tableColumns
            VStack(spacing: 0) {
                // Header
                Grid(horizontalSpacing: 8) {
                    GridRow {
                        ForEach(cols, id: \.label) { col in
                            Text(col.label)
                                .frame(maxWidth: .infinity, alignment: col.alignment)
                        }
                    }
                }
                .font(.caption2).fontWeight(.semibold)
                .foregroundColor(.textMuted)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.bgInput.opacity(0.5))
                .accessibilityHidden(true)

                ForEach(activeSummaries, id: \.fund.id) { s in
                    Button {
                        navigateToFund(s.fund.id)
                    } label: {
                        Grid(horizontalSpacing: 8) {
                            GridRow {
                                Text(s.fund.ticker.uppercased()).fontWeight(.medium)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(s.fund.platform)
                                    .foregroundColor(.textSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(s.features.label)
                                    .foregroundColor(.textMuted)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(formatCurrency(s.metrics.fundSize))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(formatCurrency(s.currentValue))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(formatCurrency(s.metrics.realizedGains))
                                    .foregroundColor(Color.gain(s.metrics.realizedGains, includingZero: false))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(formatPercent(s.realizedAPY))
                                    .foregroundColor(Color.gain(s.realizedAPY, includingZero: false))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(formatCurrency(s.liquidGain))
                                    .foregroundColor(Color.gain(s.liquidGain))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(formatPercent(s.liquidAPY))
                                    .foregroundColor(Color.gain(s.liquidAPY, includingZero: false))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text("\(s.fund.entries.count)")
                                    .foregroundColor(.textMuted)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                        .font(.caption)
                        .foregroundColor(.textPrimary)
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
            .cornerRadius(8)
        }
    }

    private func fundTableRowColumns(_ s: FundSummary) -> [AccessibleTableColumn] {
        [
            AccessibleTableColumn("Fund", value: s.fund.ticker.uppercased()),
            AccessibleTableColumn("Platform", value: s.fund.platform),
            AccessibleTableColumn("Type", value: s.features.label),
            AccessibleTableColumn("Size", value: formatCurrency(s.metrics.fundSize)),
            AccessibleTableColumn("Value", value: formatCurrency(s.currentValue)),
            .signed("Realized", formattedValue: formatCurrency(s.metrics.realizedGains), numericValue: s.metrics.realizedGains),
            .signed("Realized APY", formattedValue: formatPercent(s.realizedAPY), numericValue: s.realizedAPY),
            .signed("Liquid", formattedValue: formatCurrency(s.liquidGain), numericValue: s.liquidGain),
            .signed("Liquid APY", formattedValue: formatPercent(s.liquidAPY), numericValue: s.liquidAPY),
            AccessibleTableColumn("Entries", value: "\(s.fund.entries.count)")
        ]
    }

    private var tableColumns: [(label: String, alignment: Alignment)] {
        [
            ("Fund", .leading), ("Platform", .leading), ("Type", .leading),
            ("Size", .trailing), ("Value", .trailing), ("Realized", .trailing),
            ("R.APY", .trailing), ("Liquid", .trailing), ("L.APY", .trailing),
            ("Entries", .trailing)
        ]
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "leaf.fill")
                .font(.largeTitle).foregroundColor(.mint)
                .accessibilityHidden(true)
            Text("No funds yet")
                .font(.title2).fontWeight(.semibold).foregroundColor(.textPrimary)
                .sectionHeading()
            Text("Create a fund or import a folder of fund files. To restore a JSON backup, open Settings.")
                .font(.subheadline).foregroundColor(.textSecondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button { showCreateFund = true } label: {
                    Label("Add Fund", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.mint)
                Button { pickAndImport() } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .tint(.textSecondary)
            }
            .padding(.top, 4)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 400)
    }

    // MARK: - Platform Collapse

    private func dashPlatformKey(_ platform: String, closed: Bool) -> String {
        "\(closed ? "closed" : "active"):\(platform)"
    }

    private func isDashCollapsed(_ platform: String, closed: Bool) -> Bool {
        collapsedDashPlatforms.contains(dashPlatformKey(platform, closed: closed))
    }

    private func toggleDashPlatform(_ platform: String, closed: Bool) {
        let key = dashPlatformKey(platform, closed: closed)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            if collapsedDashPlatforms.contains(key) {
                collapsedDashPlatforms.remove(key)
            } else {
                collapsedDashPlatforms.insert(key)
            }
        }
        UserDefaults.standard.set(Array(collapsedDashPlatforms), forKey: AppStorageKeys.dashboardCollapsed)
    }

    private func loadDashCollapsedState() {
        if let saved = UserDefaults.standard.stringArray(forKey: AppStorageKeys.dashboardCollapsed) {
            collapsedDashPlatforms = Set(saved)
        } else {
            let closedGrouped = Dictionary(grouping: closedSummaries, by: { $0.fund.platform })
            for platform in closedGrouped.keys {
                collapsedDashPlatforms.insert(dashPlatformKey(platform, closed: true))
            }
            UserDefaults.standard.set(Array(collapsedDashPlatforms), forKey: AppStorageKeys.dashboardCollapsed)
        }
    }

    // MARK: - Actions

    private func pickAndImport() {
        #if os(macOS)
        showOpenPanel(
            title: "Select funds directory",
            message: "Choose the folder containing your .tsv and .json fund files",
            canChooseFiles: false,
            canChooseDirectories: true,
            allowedContentTypes: [],
            canCreateDirectories: false,
            treatsFilePackagesAsDirectories: true
        ) { url in
            self.importFunds(from: url)
        }
        #else
        showImport = true
        #endif
    }

    private func importFunds(from url: URL) {
        Task {
            let gotAccess = url.startAccessingSecurityScopedResource()
            defer { if gotAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await store.importFromDirectory(url)
            } catch {
                dashboardLogger.error("Import failed: \(error.localizedDescription)")
                let message = error.localizedDescription
                await MainActor.run {
                    importErrorMessage = message
                }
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

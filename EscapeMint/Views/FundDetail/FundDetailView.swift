import SwiftUI

private struct EditTarget: Identifiable {
    let id = UUID()
    let entry: FundEntry
    let index: Int
}

struct FundDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let fundId: String
    private let autoShowAddEntry: Bool
    private let onAutoShowAddEntryConsumed: (() -> Void)?
    private var store: FundDataStore { .shared }
    private var cache: ChartCache { .shared }
    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true
    @State private var chartCursor = ChartCursor()
    @State private var activeFundId: String
    @State private var showAddEntry = false
    /// One-shot: cleared once the entry sheet has been auto-presented.
    @State private var pendingAutoShowAddEntry: Bool
    @State private var wasDeleted = false
    #if os(macOS)
    @Environment(\.fundEditor) private var editor
    #else
    private let onFundRemoved: ((String, Bool) -> Void)?
    private let onFundRenamed: ((String, String) -> Void)?
    @State private var showEditFund = false
    @State private var editTarget: EditTarget?
    #endif
    @State private var visibleColumns: Set<String> = []
    @State private var columnOrder: [String] = []
    @State private var showColumnConfig = false
    @State private var showStats = true
    @State private var isRecalculating = false
    @State private var showReopenConfirm = false
    @State private var activeBanner: BannerMessage?
    @State private var summaryLoadTimedOut = false
    @State private var summaryRetryToken = 0
    @State private var isRetryingLoad = false
    @AppStorage(AppStorageKeys.advancedTools) private var advancedToolsEnabled = false
    @State private var viewModel = FundDetailViewModel()

    #if os(iOS)
    init(
        fundId: String,
        autoShowAddEntry: Bool = false,
        onAutoShowAddEntryConsumed: (() -> Void)? = nil,
        onFundRemoved: ((String, Bool) -> Void)? = nil,
        onFundRenamed: ((String, String) -> Void)? = nil
    ) {
        self.fundId = fundId
        self.autoShowAddEntry = autoShowAddEntry
        self.onAutoShowAddEntryConsumed = onAutoShowAddEntryConsumed
        self.onFundRemoved = onFundRemoved
        self.onFundRenamed = onFundRenamed
        _activeFundId = State(initialValue: fundId)
        _pendingAutoShowAddEntry = State(initialValue: autoShowAddEntry)
    }
    #else
    init(
        fundId: String,
        autoShowAddEntry: Bool = false,
        onAutoShowAddEntryConsumed: (() -> Void)? = nil
    ) {
        self.fundId = fundId
        self.autoShowAddEntry = autoShowAddEntry
        self.onAutoShowAddEntryConsumed = onAutoShowAddEntryConsumed
        _activeFundId = State(initialValue: fundId)
        _pendingAutoShowAddEntry = State(initialValue: autoShowAddEntry)
    }
    #endif

    nonisolated static func canTakeAction(status: FundStatus?) -> Bool {
        status != .closed
    }

    nonisolated static func shouldAutoShowAddEntry(
        pending: Bool,
        status: FundStatus?,
        isEditorActive: Bool = false
    ) -> Bool {
        pending && !isEditorActive && canTakeAction(status: status)
    }

    private var isEditorActive: Bool {
        #if os(macOS)
        editor.wrappedValue != nil
        #else
        false
        #endif
    }

    nonisolated static func canReopen(isReopening: Bool, isRenaming: Bool) -> Bool {
        !isReopening && !isRenaming
    }

    enum DetailUnavailableState: Equatable, Sendable {
        case loading
        case waitingForICloud
        case summaryUnavailable
        case unreadablePending
        case readError(String)
    }

    nonisolated static func shouldHandleExternalDeletion(
        isLoaded: Bool,
        wasDeleted: Bool,
        hasFund: Bool,
        isRenaming: Bool,
        isPending: Bool = false,
        hasReadError: Bool = false
    ) -> Bool {
        !wasDeleted && !hasFund && isLoaded && !isRenaming && !isPending && !hasReadError
    }

    nonisolated static func unavailableState(
        hasFund: Bool,
        isPending: Bool,
        isUnreadablePending: Bool,
        readError: String?,
        summaryLoadTimedOut: Bool
    ) -> DetailUnavailableState {
        if let readError {
            return .readError(readError)
        }
        if isPending {
            return isUnreadablePending ? .unreadablePending : .waitingForICloud
        }
        if hasFund, summaryLoadTimedOut {
            return .summaryUnavailable
        }
        return .loading
    }

    private var fund: FundData? { store.fund(byId: activeFundId) }
    private var summary: FundSummary? { store.summary(byId: activeFundId) }
    private var isPendingFund: Bool { store.pendingFundIds.contains(activeFundId) }
    private var isUnreadablePendingFund: Bool {
        guard isPendingFund else { return false }
        return store.isICloud ? store.unreadableFundIds.contains(activeFundId) : true
    }
    private var dd: Int { fund?.config.dollarDec ?? 2 }
    private var derivSeries: VersionedChartSeries<DerivativesChartPoint>? {
        guard let fund else { return nil }
        let version = store.contentVersion(for: fund.id)
        guard let pts = cache.cachedDerivPoints(fundId: fund.id, version: version) else { return nil }
        return VersionedChartSeries(points: pts, dataVersion: "\(fund.id)#\(version)")
    }
    private var versionedSpotBundle: (bundle: SpotChartBundle, dataVersion: String)? {
        guard let fund else { return nil }
        let version = store.contentVersion(for: fund.id)
        guard let bundle = viewModel.spotChartBundle(fundId: fund.id, version: version) else { return nil }
        return (bundle: bundle, dataVersion: "\(fund.id)#\(version)")
    }

    var body: some View {
        Group {
            if wasDeleted {
                Color.bg.ignoresSafeArea()
            } else if let fund, let summary {
                fundContent(fund, summary: summary)
            } else if Self.shouldHandleExternalDeletion(
                isLoaded: store.isLoaded,
                wasDeleted: wasDeleted,
                hasFund: fund != nil,
                isRenaming: store.isRenaming(fundId: activeFundId),
                isPending: isPendingFund,
                hasReadError: store.readError != nil
            ) {
                // Fund doesn't exist (was deleted externally)
                Color.bg.ignoresSafeArea()
                    .onAppear {
                        #if os(macOS)
                        // dismiss() is a no-op in the split-view detail column.
                        NotificationCenter.default.postSelectDashboard()
                        #else
                        if let onFundRemoved {
                            onFundRemoved(activeFundId, false)
                        } else {
                            dismiss()
                        }
                        #endif
                    }
            } else {
                unavailableContent
                    .task(id: summaryWaitTaskID) {
                        guard fund != nil, summary == nil, !summaryLoadTimedOut else { return }
                        do {
                            try await Task.sleep(for: .seconds(3))
                        } catch {
                            return
                        }
                        if fund != nil, summary == nil {
                            summaryLoadTimedOut = true
                        }
                    }
            }
        }
        .navigationTitle(fund.map { "\($0.ticker.uppercased()) (\($0.platform))" } ?? "Fund")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if fund != nil {
                #if os(iOS)
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showEditFund = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Edit Fund")
                    .disabled(store.isRenaming(fundId: activeFundId))
                }
                #endif
            }
        }
        .onChange(of: fundId) { _, newId in
            activeFundId = newId
            // A still-pending auto-open belonged to the previous fund.
            pendingAutoShowAddEntry = false
            showReopenConfirm = false
            summaryLoadTimedOut = false
            viewModel.updateScope(fundId: newId)
        }
        .onChange(of: activeFundId, initial: true) { _, newId in
            showReopenConfirm = false
            summaryLoadTimedOut = false
            viewModel.updateScope(fundId: newId)
        }
        .onChange(of: summary != nil) { _, hasSummary in
            if hasSummary {
                summaryLoadTimedOut = false
            }
        }
        .onChange(of: autoShowAddEntry) { _, shouldAutoShow in
            if shouldAutoShow {
                pendingAutoShowAddEntry = true
            }
        }
        // Waits for the fund to load and any active editor overlay to close so sheets never stack.
        .onChange(of: fund != nil && !isEditorActive && pendingAutoShowAddEntry, initial: true) { _, canPresent in
            guard canPresent, let currentFund = fund, pendingAutoShowAddEntry else { return }
            pendingAutoShowAddEntry = false
            onAutoShowAddEntryConsumed?()
            if Self.shouldAutoShowAddEntry(
                pending: true,
                status: currentFund.config.status,
                isEditorActive: isEditorActive
            ) {
                showAddEntry = true
            }
        }
        .confirmationDialog(
            "Reopen \(fund?.ticker.uppercased() ?? "Fund")?",
            isPresented: $showReopenConfirm,
            titleVisibility: .visible
        ) {
            Button("Reopen Fund") {
                if let fund {
                    reopenFund(fund)
                }
            }
        } message: {
            Text("This marks the fund active again so you can resume tracking and take actions.")
        }
        .sheet(isPresented: $showAddEntry) {
            if let fund {
                EntrySheetView(fund: fund) {}
            }
        }
        #if os(iOS)
        .sheet(isPresented: $showEditFund) {
            if let fund {
                EditFundView(fund: fund, onSaved: { newFundId in
                    if newFundId != activeFundId {
                        let previousFundId = activeFundId
                        activeFundId = newFundId
                        onFundRenamed?(previousFundId, newFundId)
                    }
                }, onDeleted: {
                    wasDeleted = true
                    if let onFundRemoved {
                        onFundRemoved(activeFundId, true)
                    } else {
                        dismiss()
                    }
                })
            }
        }
        .sheet(item: $editTarget) { target in
            EditEntryView(entry: target.entry, entryIndex: target.index, fundId: activeFundId, fundType: fund?.config.fund_type ?? .stock, fundConfig: fund?.config ?? FundConfig(), existingEntries: fund?.entries ?? []) {}
        }
        #endif
        .banner($activeBanner)
    }

    private var summaryWaitTaskID: String {
        "\(activeFundId)-\(summaryRetryToken)-\(fund != nil)-\(summary == nil)"
    }

    @ViewBuilder
    private var unavailableContent: some View {
        let state = Self.unavailableState(
            hasFund: fund != nil,
            isPending: isPendingFund,
            isUnreadablePending: isUnreadablePendingFund,
            readError: store.readError,
            summaryLoadTimedOut: summaryLoadTimedOut
        )
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch state {
                case .loading:
                    EscapeMintLoadingBanner(message: "Loading fund\u{2026}")
                case .waitingForICloud:
                    EscapeMintLoadingBanner(message: "Waiting for fund in iCloud Drive\u{2026}")
                    StorageRecoveryActionBar(
                        actions: [
                            StorageRecoveryAction(
                                id: "retry-icloud-fund",
                                title: "Retry",
                                isDisabled: isRetryingLoad,
                                action: { retryFundLoad(fullSync: false) }
                            )
                        ],
                        style: .bordered
                    )
                case .summaryUnavailable:
                    retryCard(
                        message: "Couldn’t prepare this fund’s summary. Try reloading the fund.",
                        fullSync: false
                    )
                case .unreadablePending:
                    retryCard(
                        message: "Couldn’t read this fund’s files. Check storage or iCloud Drive and try again.",
                        fullSync: false
                    )
                case .readError(let message):
                    retryCard(message: message, fullSync: true)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.bg, ignoresSafeAreaEdges: .all)
        .statusAnnouncement(of: state) {
            if case .waitingForICloud = state {
                return "Waiting for fund in iCloud Drive."
            }
            return nil
        }
    }

    private func retryCard(message: String, fullSync: Bool) -> some View {
        StorageRecoveryCard(
            message: message,
            severity: .error,
            surfaceStyle: .card,
            layout: .inlineAdaptive,
            actionStyle: .bordered,
            announceError: true,
            announceInitial: true,
            actions: [
                StorageRecoveryAction(
                    id: "retry-fund-load",
                    title: "Retry",
                    isDisabled: isRetryingLoad || (fullSync && ICloudSyncMonitor.shared.isSyncing),
                    action: { retryFundLoad(fullSync: fullSync) }
                )
            ]
        )
    }

    private func retryFundLoad(fullSync: Bool) {
        guard !isRetryingLoad else { return }
        isRetryingLoad = true
        summaryLoadTimedOut = false
        summaryRetryToken += 1
        let targetId = activeFundId
        Task {
            defer { isRetryingLoad = false }
            if fullSync {
                await ICloudSyncMonitor.shared.syncNow()
            } else {
                await store.refreshFund(id: targetId)
            }
        }
    }

    @ViewBuilder
    private func fundContent(_ fund: FundData, summary: FundSummary) -> some View {
        let state = summary.state
        let rec = summary.recommendation
        let features = summary.features

        ScrollView {
            VStack(spacing: 12) {
                // Breadcrumb (macOS)
                #if os(macOS)
                HStack(spacing: 4) {
                    Button {
                        NotificationCenter.default.postSelectDashboard()
                    } label: {
                        Text("Dashboard").font(.caption).foregroundStyle(.mint)
                    }
                    .buttonStyle(.accessiblePlain(alignment: .leading))
                    Text("/").font(.caption).foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                    Button {
                        NotificationCenter.default.postSelectPlatform(name: fund.platform)
                    } label: {
                        Text(fund.platform.capitalized).font(.caption).foregroundStyle(.mint)
                    }
                    .buttonStyle(.accessiblePlain(alignment: .leading))
                    Text("/").font(.caption).foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                    Text(fund.ticker.uppercased()).font(.caption).foregroundStyle(.textPrimary).fontWeight(.medium)
                    Spacer()
                    Button { editor.wrappedValue = .fund(fund) } label: {
                        Label("Edit Fund", systemImage: "gearshape")
                            .font(.callout).fontWeight(.medium)
                            .foregroundStyle(.textSecondary)
                    }
                    .buttonStyle(.accessiblePlain)
                    .disabled(store.isRenaming(fundId: fund.id))
                    .padding(.trailing, 10)
                    if !Self.canTakeAction(status: fund.config.status) {
                        Button { showReopenConfirm = true } label: {
                            Label("Reopen Fund", systemImage: "arrow.uturn.backward.circle.fill")
                                .font(.callout).fontWeight(.medium)
                                .foregroundStyle(.mint)
                        }
                        .buttonStyle(.accessiblePlain)
                        .disabled(!Self.canReopen(isReopening: viewModel.isReopening, isRenaming: store.isRenaming(fundId: fund.id)))
                    } else {
                        Button { showAddEntry = true } label: {
                            Label("Take Action", systemImage: "plus.circle.fill")
                                .font(.callout).fontWeight(.medium)
                                .foregroundStyle(.mint)
                        }
                        .buttonStyle(.accessiblePlain)
                    }
                }
                .padding(.bottom, 4)
                #endif

                // Config summary
                configSummary(fund, features: features, state: state)

                // Recommendation (only when fund is due for action per interval)
                if summary.isDueForAction, let rec {
                    recommendationCard(rec)
                }

                if showInstruments { FundInstruments(summary: summary) }

                // Collapsible Stats section
                DisclosureGroup(isExpanded: $showStats) {
                    VStack(spacing: 12) {
                        #if os(macOS)
                        chartsGridMac(fund: fund, summary: summary)
                        #else
                        stateCard(summary: summary)
                        if shouldShowCharts(fund: fund, summary: summary) {
                            chartsStackIOS(fund: fund, summary: summary)
                        }
                        #endif
                    }
                } label: {
                    Text("Stats & Charts")
                        .font(.headline).foregroundStyle(.textPrimary)
                        .sectionHeading()
                }
                .tint(.textSecondary)
                .environment(\.chartCursor, chartCursor)
                .task(id: "\(fund.id)-\(store.contentVersion(for: fund.id))") {
                    await viewModel.loadComputedData(fundId: fund.id, version: store.contentVersion(for: fund.id), entries: fund.entries, config: fund.config)
                }

                // Entries table
                entriesTable(fund, summary: summary)
            }
            .padding()
        }
        .background(Color.bg, ignoresSafeAreaEdges: .all)
        #if os(iOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !Self.canTakeAction(status: fund.config.status) {
                Button { showReopenConfirm = true } label: {
                    Label("Reopen Fund", systemImage: "arrow.uturn.backward.circle.fill")
                        .font(.callout).fontWeight(.semibold)
                        .foregroundStyle(.onAccentFill)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .background(Color.accentFill)
                        .clipShape(.rect(cornerRadius: 20))
                }
                .disabled(!Self.canReopen(isReopening: viewModel.isReopening, isRenaming: store.isRenaming(fundId: fund.id)))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(.bar)
            } else {
                Button { showAddEntry = true } label: {
                    Label("Take Action", systemImage: "plus.circle.fill")
                        .font(.callout).fontWeight(.semibold)
                        .foregroundStyle(.onAccentFill)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .background(Color.accentFill)
                        .clipShape(.rect(cornerRadius: 20))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(.bar)
            }
        }
        #endif
    }

    // MARK: - Config Summary

    struct ConfigSummaryPresentation: Equatable {
        let showAccumulateBadge: Bool
        let showStrategyLeadingDetails: Bool
        let showCashDetail: Bool
        let showMarginDetail: Bool

        var showStrategyTrailingDetails: Bool {
            showCashDetail || showMarginDetail
        }

        var showStrategyRow: Bool {
            showStrategyLeadingDetails || showStrategyTrailingDetails
        }
    }

    nonisolated static func configSummaryPresentation(
        config: FundConfig,
        features: FundTypeFeatures,
        state: FundState,
        lastMarginAvailable: Double?
    ) -> ConfigSummaryPresentation {
        let allowsDCA = features.allowsRecommendations
        let isCash = isCashFund(config.fund_type)
        return ConfigSummaryPresentation(
            showAccumulateBadge: allowsDCA && config.accumulate != nil,
            showStrategyLeadingDetails: allowsDCA && !isCash,
            showCashDetail: !isCash && state.cashAvailableUsd > 0,
            showMarginDetail: !isCash && config.margin_enabled == true && (lastMarginAvailable ?? 0) > 0
        )
    }

    @ViewBuilder
    private func configSummary(_ fund: FundData, features: FundTypeFeatures, state: FundState) -> some View {
        let config = fund.config
        let presentation = Self.configSummaryPresentation(
            config: config,
            features: features,
            state: state,
            lastMarginAvailable: fund.entries.last?.margin_available
        )
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    configSummaryBadges(config: config, features: features, presentation: presentation)
                    Spacer()
                    if config.status == .closed, let lastCash = fund.entries.last?.cash {
                        Text("Cash: \(formatCurrency(lastCash, decimals: config.dollarDec))")
                            .fontWeight(.medium)
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 8)], alignment: .leading, spacing: 6) {
                    configSummaryBadges(config: config, features: features, presentation: presentation)
                    if config.status == .closed, let lastCash = fund.entries.last?.cash {
                        Text("Cash: \(formatCurrency(lastCash, decimals: config.dollarDec))")
                            .fontWeight(.medium)
                    }
                }
            }
            if presentation.showStrategyRow {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        if presentation.showStrategyLeadingDetails {
                            configStrategyLeadingDetails(config: config)
                        }
                        if presentation.showStrategyLeadingDetails && presentation.showStrategyTrailingDetails {
                            Spacer()
                        }
                        if presentation.showStrategyTrailingDetails {
                            configStrategyTrailingDetails(config: config, state: state, fund: fund)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], alignment: .leading, spacing: 6) {
                        if presentation.showStrategyLeadingDetails {
                            configStrategyLeadingDetails(config: config)
                        }
                        if presentation.showStrategyTrailingDetails {
                            configStrategyTrailingDetails(config: config, state: state, fund: fund)
                        }
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.textMuted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .cardStyle()
    }

    @ViewBuilder
    private func configSummaryBadges(
        config: FundConfig,
        features: FundTypeFeatures,
        presentation: ConfigSummaryPresentation
    ) -> some View {
        Text(features.label)
            .fontWeight(.medium)
        if let cat = config.category, let catInfo = categoryConfig[cat] {
            Text(catInfo.shortLabel)
                .tagBadge(tone: BadgeTone.forCategory(cat))
        }
        if config.status == .closed {
            Text("Closed")
                .tagBadge(background: .bgInput)
        }
        if config.margin_enabled == true {
            Text("Margin")
                .tagBadge(tone: .info)
        }
        if presentation.showAccumulateBadge, let acc = config.accumulate {
            Text(acc ? "Accumulate" : "Harvest")
                .foregroundStyle(acc ? .mint : .warningText)
        }
    }

    @ViewBuilder
    private func configStrategyLeadingDetails(config: FundConfig) -> some View {
        Text("\(formatPercent(config.target_apy ?? 0)) target")
        Text("\(config.interval_days ?? 7)d interval")
        if let min = config.input_min_usd, let mid = config.input_mid_usd, let max = config.input_max_usd {
            Text("DCA $\(Int(min))/$\(Int(mid))/$\(Int(max))")
        }
    }

    @ViewBuilder
    private func configStrategyTrailingDetails(config: FundConfig, state: FundState, fund: FundData) -> some View {
        if state.cashAvailableUsd > 0 {
            // For manage_cash=false funds this balance comes from the platform cash fund.
            Text("\(config.managesOwnCash ? "Cash" : "Platform cash"): \(formatCurrency(state.cashAvailableUsd, decimals: config.dollarDec))")
        }
        if config.margin_enabled == true,
           let marginAvail = fund.entries.last?.margin_available, marginAvail > 0 {
            Text("Margin: \(formatCurrency(marginAvail, decimals: config.dollarDec))")
                .foregroundStyle(.infoText)
        }
    }

    // MARK: - Recommendation Card

    @ViewBuilder
    private func recommendationCard(_ rec: Recommendation) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(recommendationTitle(rec, decimals: dd))
                    .font(.title2).fontWeight(.bold)
                    .foregroundStyle(Color.forAction(rec.action))
                Text(rec.reasoning)
                    .font(.caption).foregroundStyle(.textSecondary)
                Text("Based on your configured rules — not financial advice.")
                    .font(.caption2).foregroundStyle(.textMuted)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.bgCard)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.forAction(rec.action))
                .frame(width: 4)
        }
        .clipShape(.rect(cornerRadius: 12))
    }

    // MARK: - Stats Grid

    @ViewBuilder
    private func stateCard(summary: FundSummary) -> some View {
        if let cm = summary.closedMetrics {
            ClosedFundStateCard(closedMetrics: cm, dollarDecimals: dd)
        } else if summary.isCash {
            CashFundStateCard(summary: summary, dollarDecimals: dd)
        } else {
            ActiveFundStateCard(state: summary.state, summary: summary, dollarDecimals: dd)
        }
    }

    // MARK: - Charts

    @ViewBuilder
    private func derivativesChartContent() -> some View {
        if let series = derivSeries, let fund {
            let cb = fund.config.chart_bounds
            let d = dd
            let pts = series.points
            let ver = series.dataVersion
            DerivativesPLChart(points: pts, fundId: fund.id, bounds: cb?["pnl"], dollarDecimals: d, dataVersion: ver)
                .equatable()
            DerivativesAPYChart(points: pts, fundId: fund.id, bounds: cb?["apy"], dataVersion: ver)
                .equatable()
            DerivativesValueChart(points: pts, dollarDecimals: d, dataVersion: ver)
                .equatable()
            DerivativesPriceChart(points: pts, fundId: fund.id, bounds: cb?["derivativesPrice"], dollarDecimals: d, dataVersion: ver)
                .equatable()
            DerivativesMarginChart(points: pts, dollarDecimals: d, dataVersion: ver)
                .equatable()
            DerivativesCapturedProfitChart(points: pts, dollarDecimals: d, dataVersion: ver)
                .equatable()
        } else {
            EMChartLoadingPlaceholder()
        }
    }

    @ViewBuilder
    private func standardChartContent(fund: FundData, summary: FundSummary) -> some View {
        let spot = versionedSpotBundle
        let bundle = spot?.bundle
        let ver = spot?.dataVersion
        let cb = fund.config.chart_bounds
        let d = dd
        let isCash = summary.isCash
        ValueChartView(points: bundle?.value, dollarDecimals: d, showTarget: !isCash, dataVersion: ver)
            .equatable()
        PLChartView(points: bundle?.pl, fundId: fund.id, bounds: cb?["pnl"], dollarDecimals: d, isCash: isCash, dataVersion: ver)
            .equatable()
        APYChartView(points: bundle?.apy, fundId: fund.id, bounds: cb?["apy"], isCash: isCash, dataVersion: ver)
            .equatable()
        if FundSummary.hasCapturedProfitEntries(
            for: fund,
            summary: summary,
            hasSyncedSummaries: store.hasSyncedSummaries
        ) {
            CapturedProfitChartView(points: bundle?.profit, dollarDecimals: d, dataVersion: ver)
                .equatable()
        }
    }

    // MARK: - Charts (macOS)

    private func shouldShowCharts(fund: FundData, summary: FundSummary) -> Bool {
        fund.entries.count >= 3 || summary.closedMetrics != nil
    }

    private func loadingChartCard(title: String) -> some View {
        EMChartCard(title: title) {
            EmptyView()
        } chart: {
            EMChartLoadingPlaceholder()
        }
    }

    @ViewBuilder
    private func chartsGridMac(fund: FundData, summary: FundSummary) -> some View {
        if shouldShowCharts(fund: fund, summary: summary) {
            // Reflow the charts when the detail pane narrows.
            CardGrid(minimumWidth: 290) {
                stateCard(summary: summary)
                if fund.config.fund_type == .derivatives {
                    if let series = derivSeries {
                        let cb = fund.config.chart_bounds
                        let d = dd
                        let pts = series.points
                        let ver = series.dataVersion
                        DerivativesPLChart(points: pts, fundId: fund.id, bounds: cb?["pnl"], dollarDecimals: d, dataVersion: ver)
                            .equatable()
                        DerivativesAPYChart(points: pts, fundId: fund.id, bounds: cb?["apy"], dataVersion: ver)
                            .equatable()
                    } else {
                        loadingChartCard(title: "P&L")
                        loadingChartCard(title: "APY")
                    }
                } else {
                    let spot = versionedSpotBundle
                    let bundle = spot?.bundle
                    let ver = spot?.dataVersion
                    let cb = fund.config.chart_bounds
                    let isCash = summary.isCash
                    PLChartView(points: bundle?.pl, fundId: fund.id, bounds: cb?["pnl"], dollarDecimals: dd, isCash: isCash, dataVersion: ver)
                        .equatable()
                    APYChartView(points: bundle?.apy, fundId: fund.id, bounds: cb?["apy"], isCash: isCash, dataVersion: ver)
                        .equatable()
                }
            }
            CardGrid(minimumWidth: 390) {
                if fund.config.fund_type == .derivatives {
                    if let series = derivSeries {
                        let cb = fund.config.chart_bounds
                        let d = dd
                        let pts = series.points
                        let ver = series.dataVersion
                        DerivativesValueChart(points: pts, dollarDecimals: d, dataVersion: ver)
                            .equatable()
                        DerivativesPriceChart(points: pts, fundId: fund.id, bounds: cb?["derivativesPrice"], dollarDecimals: d, dataVersion: ver)
                            .equatable()
                        DerivativesMarginChart(points: pts, dollarDecimals: d, dataVersion: ver)
                            .equatable()
                        DerivativesCapturedProfitChart(points: pts, dollarDecimals: d, dataVersion: ver)
                            .equatable()
                    } else {
                        loadingChartCard(title: "Value & Allocation")
                        loadingChartCard(title: "Price & Liquidation")
                        loadingChartCard(title: "Capital & Leverage")
                        loadingChartCard(title: "Captured Profit")
                    }
                } else {
                    let spot = versionedSpotBundle
                    let bundle = spot?.bundle
                    let ver = spot?.dataVersion
                    ValueChartView(points: bundle?.value, dollarDecimals: dd, showTarget: !summary.isCash, dataVersion: ver)
                        .equatable()
                    if FundSummary.hasCapturedProfitEntries(
                        for: fund,
                        summary: summary,
                        hasSyncedSummaries: store.hasSyncedSummaries
                    ) {
                        CapturedProfitChartView(points: bundle?.profit, dollarDecimals: dd, dataVersion: ver)
                            .equatable()
                    }
                }
            }
        } else {
            stateCard(summary: summary)
        }
    }

    // MARK: - Charts (iOS - stacked)

    @ViewBuilder
    private func chartsStackIOS(fund: FundData, summary: FundSummary) -> some View {
        if fund.config.fund_type == .derivatives {
            derivativesChartContent()
        } else {
            standardChartContent(fund: fund, summary: summary)
        }
    }

    // MARK: - Advanced Tools

    @ViewBuilder
    private func recalcPricesButton(_ fund: FundData) -> some View {
        Button {
            guard !isRecalculating else { return }
            isRecalculating = true
            Task {
                let (success, msg) = await store.recalculatePrices(fundId: fund.id)
                isRecalculating = false
                presentAdvancedBanner(success: success, message: msg)
            }
        } label: {
            Label(isRecalculating ? "..." : "Recalc Prices", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption2).fontWeight(.medium)
                .foregroundStyle(.mint)
        }
        .buttonStyle(.accessiblePlain)
        .disabled(isRecalculating)
    }

    @ViewBuilder
    private func advancedToolsButtons(_ fund: FundData) -> some View {
        Button {
            guard !isRecalculating else { return }
            isRecalculating = true
            Task {
                let (success, msg) = await store.recalculateFund(fundId: fund.id)
                isRecalculating = false
                presentAdvancedBanner(success: success, message: msg)
            }
        } label: {
            Text(isRecalculating ? "..." : "Recalculate")
                .font(.caption2).fontWeight(.medium)
                .actionBadge(tone: .neutralAction, interactive: true)
        }
        .disabled(isRecalculating)
        #if os(macOS)
        .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 6))
        #endif

        Menu {
            ForEach(InterpolatableColumn.allCases, id: \.rawValue) { column in
                Button(column.label) {
                    guard !isRecalculating else { return }
                    isRecalculating = true
                    Task {
                        let (success, msg) = await store.interpolateFundColumn(fundId: fund.id, column: column)
                        isRecalculating = false
                        presentAdvancedBanner(success: success, message: msg)
                    }
                }
            }
        } label: {
            Text("Interpolate")
                .font(.caption2).fontWeight(.medium)
                .actionBadge(tone: .neutralAction, interactive: true)
        }
        .disabled(isRecalculating)
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
    }

    // MARK: - Entries Table

    private func availableColumns(for fundType: FundType?) -> [EntryTableColumn] {
        EntryColumnPreferences.availableColumns(for: fundType)
            .map { EntryTableColumn(id: $0.id, label: $0.label) }
    }

    private func saveColumnPrefs() {
        EntryColumnPreferences.save(visible: visibleColumns, order: columnOrder, fundId: activeFundId)
    }

    private func loadColumnPrefs(for fund: FundData) {
        let loaded = EntryColumnPreferences.load(fundId: fund.id, fundType: fund.config.fund_type)
        visibleColumns = loaded.visible
        columnOrder = loaded.order
    }

    private func resetColumns(for fundType: FundType?) {
        let defaults = EntryColumnPreferences.reset(fundId: activeFundId, fundType: fundType)
        visibleColumns = defaults.visible
        columnOrder = defaults.order
    }

    /// Columns in user-defined order, filtered to visible + available
    private func orderedVisibleColumns(for fundType: FundType?) -> [EntryTableColumn] {
        let available = availableColumns(for: fundType)
        let availableMap = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0.label) })
        // Start with ordered columns that are visible and available
        var result: [EntryTableColumn] = columnOrder.compactMap { id in
            guard visibleColumns.contains(id), let label = availableMap[id] else { return nil }
            return EntryTableColumn(id: id, label: label)
        }
        // Append any visible columns not yet in the order
        let orderedSet = Set(result.map(\.id))
        for col in available where visibleColumns.contains(col.id) && !orderedSet.contains(col.id) {
            result.append(col)
        }
        return result
    }

    @ViewBuilder
    private func entriesTable(_ fund: FundData, summary: FundSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Entries (\(fund.entries.count))")
                    .font(.headline).foregroundStyle(.textPrimary)
                    .sectionHeading()
                Spacer()
                let supportsShares = store.hasSyncedSummaries
                    ? summary.features.supportsShares
                    : getFeatures(fund.config.fund_type).supportsShares
                if supportsShares && FundSummary.hasNonzeroShares(
                    for: fund,
                    summary: summary,
                    hasSyncedSummaries: store.hasSyncedSummaries
                ) {
                    recalcPricesButton(fund)
                }
                if advancedToolsEnabled {
                    advancedToolsButtons(fund)
                }
                #if os(macOS)
                Button {
                    showColumnConfig.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.callout).foregroundStyle(.mint)
                }
                .buttonStyle(.accessiblePlain)
                .accessibilityLabel("Configure Columns")
                .popover(isPresented: $showColumnConfig) {
                    columnConfigPopover(fund)
                }
                #else
                Button {
                    showColumnConfig = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.callout).foregroundStyle(.mint)
                }
                .buttonStyle(.accessiblePlain)
                .accessibilityLabel("Configure Columns")
                .sheet(isPresented: $showColumnConfig) {
                    columnConfigSheet(fund)
                }
                #endif
            }

            if fund.entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.title2).foregroundStyle(.mint)
                        .accessibilityHidden(true)
                    Text("No entries yet")
                        .font(.callout).fontWeight(.semibold).foregroundStyle(.textPrimary)
                    Text("Add your first entry to start tracking this fund.")
                        .font(.caption).foregroundStyle(.textSecondary)
                        .multilineTextAlignment(.center)
                    Button { showAddEntry = true } label: {
                        Label("Add Entry", systemImage: "plus.circle.fill")
                            .font(.caption).fontWeight(.medium)
                    }
                    .prominentMintButton()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                let version = store.contentVersion(for: fund.id)
                let cachedRowsCount = cache.cachedRows(fundId: fund.id, version: version)?.count ?? -1
                FundEntriesTableView(
                    fundId: fund.id,
                    entries: fund.entries,
                    contentVersion: version,
                    dollarDecimals: fund.config.dollarDec,
                    columns: orderedVisibleColumns(for: fund.config.fund_type),
                    computedRowsCount: cachedRowsCount,
                    onEdit: { entry, index in
                        #if os(macOS)
                        editor.wrappedValue = .entry(fund, entry, index)
                        #else
                        editTarget = EditTarget(entry: entry, index: index)
                        #endif
                    }
                )
                .equatable()
            }
        }
        .padding(12)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 12))
        .onChange(of: fund.id, initial: true) { loadColumnPrefs(for: fund) }
    }

    private func reopenFund(_ fund: FundData) {
        Task {
            if let banner = await viewModel.reopenFund(fund, in: store) {
                presentBanner(banner)
            }
        }
    }

    private func presentBanner(_ incoming: BannerMessage) {
        if BannerMessage.shouldReplace(current: activeBanner, with: incoming) {
            activeBanner = incoming
        }
    }

    private func presentAdvancedBanner(success: Bool, message: String) {
        let incoming = BannerMessage(
            message: message,
            severity: success ? .success : .error,
            copyText: success ? nil : message
        )
        presentBanner(incoming)
    }

    /// All available columns in user-defined order (for the config UI)
    private func orderedAllColumns(for fundType: FundType?) -> [EntryTableColumn] {
        let available = availableColumns(for: fundType)
        let availableMap = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0.label) })
        var result: [EntryTableColumn] = columnOrder.compactMap { id in
            guard let label = availableMap[id] else { return nil }
            return EntryTableColumn(id: id, label: label)
        }
        let orderedSet = Set(result.map(\.id))
        for col in available where !orderedSet.contains(col.id) {
            result.append(col)
        }
        return result
    }

    private func toggleColumn(_ id: String, on: Bool) {
        let updated = EntryColumnPreferences.toggling(id, on: on, in: visibleColumns)
        guard updated != visibleColumns else { return }
        visibleColumns = updated
        saveColumnPrefs()
    }

    private func moveColumns(from source: IndexSet, to destination: Int, fundType: FundType?) {
        var ordered = orderedAllColumns(for: fundType).map(\.id)
        ordered.move(fromOffsets: source, toOffset: destination)
        columnOrder = ordered
        saveColumnPrefs()
    }

    @ViewBuilder
    private func columnRow(
        _ col: EntryTableColumn,
        index: Int,
        totalCount: Int,
        fundType: FundType?
    ) -> some View {
        let isLastVisible = !EntryColumnPreferences.canHide(col.id, in: visibleColumns)
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.textMuted)
                .font(.caption)
                .accessibilityHidden(true)
            Toggle(col.label, isOn: Binding(
                get: { visibleColumns.contains(col.id) },
                set: { toggleColumn(col.id, on: $0) }
            ))
            .disabled(isLastVisible)
            #if os(macOS)
            .toggleStyle(.checkbox)
            .font(.caption)
            #endif
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                Button {
                    guard index > 0 else { return }
                    moveColumns(from: IndexSet(integer: index), to: index - 1, fundType: fundType)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption2)
                }
                .buttonStyle(.accessiblePlain)
                .disabled(index <= 0)
                .opacity(index <= 0 ? 0.3 : 1)
                .accessibilityLabel("Move \(col.label) up")

                Button {
                    guard index < totalCount - 1 else { return }
                    moveColumns(from: IndexSet(integer: index), to: index + 2, fundType: fundType)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .buttonStyle(.accessiblePlain)
                .disabled(index >= totalCount - 1)
                .opacity(index >= totalCount - 1 ? 0.3 : 1)
                .accessibilityLabel("Move \(col.label) down")
            }
            .foregroundStyle(.textMuted)
        }
    }

    #if os(macOS)
    @ViewBuilder
    private func columnConfigPopover(_ fund: FundData) -> some View {
        let columns = orderedAllColumns(for: fund.config.fund_type)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Columns (drag to reorder)")
                    .font(.caption).fontWeight(.semibold).foregroundStyle(.textMuted)
                Spacer()
                Button("Reset Defaults") {
                    resetColumns(for: fund.config.fund_type)
                }
                .font(.caption)
                .foregroundStyle(.mint)
                .buttonStyle(.accessiblePlain)
            }
            .padding(.bottom, 4)
            List {
                ForEach(Array(columns.enumerated()), id: \.element.id) { index, col in
                    columnRow(col, index: index, totalCount: columns.count, fundType: fund.config.fund_type)
                }
                .onMove { source, dest in
                    moveColumns(from: source, to: dest, fundType: fund.config.fund_type)
                }
            }
            .listStyle(.plain)
        }
        .padding(12)
        .frame(minWidth: 260, minHeight: 300, maxHeight: 500)
    }
    #endif

    @ViewBuilder
    private func columnConfigSheet(_ fund: FundData) -> some View {
        let columns = orderedAllColumns(for: fund.config.fund_type)
        #if os(iOS)
        let resetPlacement: ToolbarItemPlacement = .topBarLeading
        #else
        let resetPlacement: ToolbarItemPlacement = .automatic
        #endif
        NavigationStack {
            List {
                ForEach(Array(columns.enumerated()), id: \.element.id) { index, col in
                    columnRow(col, index: index, totalCount: columns.count, fundType: fund.config.fund_type)
                }
                .onMove { source, dest in
                    moveColumns(from: source, to: dest, fundType: fund.config.fund_type)
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .navigationTitle("Columns")
            .toolbar {
                ToolbarItem(placement: resetPlacement) {
                    Button("Reset Defaults") {
                        resetColumns(for: fund.config.fund_type)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showColumnConfig = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

}

// MARK: - Isolated Entries Table

struct EntryTableColumn: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
}

enum EntryTableLayout {
    static let columnSpacing: CGFloat = 6
    static let rowInset: CGFloat = 4
    static var editColumnWidth: CGFloat {
        max(30, Layout.minAccessibleTargetSize)
    }

    static func columnWidth(_ id: String, scale: CGFloat = 1) -> CGFloat {
        let base: CGFloat
        switch id {
        case "date": base = 85
        case "action": base = 60
        case "notes": base = 120
        case "realized_apy": base = 90
        case "liquid_apy": base = 80
        case "liquid_pnl": base = 85
        case "sum_shares": base = 80
        case "sum_extracted", "sum_dividends": base = 90
        case "margin_available", "margin_borrowed": base = 95
        default: base = 80
        }
        return (base * scale).rounded()
    }

    static func columnAlignment(_ id: String) -> Alignment {
        switch id {
        case "date", "action", "notes": return .leading
        default: return .trailing
        }
    }

    static func contentWidth(for columns: [EntryTableColumn], scale: CGFloat = 1) -> CGFloat {
        columns.reduce(CGFloat(0)) { $0 + columnWidth($1.id, scale: scale) }
            + CGFloat(max(columns.count - 1, 0)) * columnSpacing
            + editColumnWidth
    }

    static var maxViewportHeight: CGFloat {
        #if os(macOS)
        520
        #else
        440
        #endif
    }

    /// Computes a finite vertical viewport height for the bidirectional entries table so
    /// `LazyVStack` virtualizes rows on large datasets while keeping compact tables snug
    /// and preserving outer scroll reachability on iOS.
    static func viewportHeight(
        rowCount: Int,
        scale: CGFloat = 1,
        maxHeight: CGFloat = maxViewportHeight
    ) -> CGFloat {
        let headerHeight = (28 * scale).rounded()
        let rowHeight = max(Layout.minAccessibleTargetSize + 6, (34 * scale).rounded())
        let estimatedContentHeight = headerHeight + CGFloat(max(rowCount, 1)) * rowHeight
        return min(estimatedContentHeight, maxHeight)
    }

    /// Resolves the displayed Unrealized P&L for a derivatives entry row:
    /// broker-supplied `entry.unrealized_pnl` takes precedence when present,
    /// otherwise falls back to the engine's mark-to-market `computed.unrealized`.
    static func resolvedDerivativesUnrealizedPnL(
        entry: FundEntry,
        computed: ComputedEntryRow?
    ) -> Double? {
        entry.unrealized_pnl ?? computed?.unrealized
    }
}

/// Lightweight `RandomAccessCollection` over reversed entry indices so `ForEach`
/// can lazily visit entries in reverse chronological order without allocating a
/// reversed/enumerated copy, while preserving `entry.id` as the row identity.
struct ReversedFundEntries: RandomAccessCollection {
    struct Element: Identifiable, Equatable {
        let reverseIndex: Int
        let actualIndex: Int
        let entry: FundEntry

        var id: FundEntry.ID { entry.id }
        var isEven: Bool { reverseIndex.isMultiple(of: 2) }
    }

    private let entries: [FundEntry]

    init(_ entries: [FundEntry]) {
        self.entries = entries
    }

    var startIndex: Int { 0 }
    var endIndex: Int { entries.count }

    subscript(position: Int) -> Element {
        let actualIndex = entries.count - 1 - position
        return Element(
            reverseIndex: position,
            actualIndex: actualIndex,
            entry: entries[actualIndex]
        )
    }
}

enum EntryTableAccessibility {
    static func accessibleColumnName(for column: EntryTableColumn) -> String {
        switch column.id {
        case "sum_shares": return "Total Shares"
        case "cash_interest": return "Cash Interest"
        case "liquid_apy": return "Liquid APY"
        case "sum_expense": return "Total Expenses"
        case "sum_dividends": return "Total Dividends"
        case "sum_extracted": return "Total Extracted"
        case "sum_cash_int": return "Total Interest"
        case "margin_available": return "Margin Available"
        case "entry_price": return "Average Entry"
        case "liquidation_price": return "Liquidation Price"
        default: return column.label
        }
    }

    static func columns(
        for entry: FundEntry,
        computed: ComputedEntryRow?,
        columns: [EntryTableColumn],
        dollarDecimals: Int
    ) -> [AccessibleTableColumn] {
        columns.map { column(for: $0, entry: entry, computed: computed, dollarDecimals: dollarDecimals) }
    }

    static func column(
        for col: EntryTableColumn,
        entry: FundEntry,
        computed: ComputedEntryRow?,
        dollarDecimals d: Int
    ) -> AccessibleTableColumn {
        let name = accessibleColumnName(for: col)
        switch col.id {
        case "date":
            return AccessibleTableColumn(name, value: entry.date)
        case "action":
            let value = computed?.isClosingEntry == true ? "Close" : (entry.action?.rawValue ?? "HOLD")
            return AccessibleTableColumn(name, value: value)
        case "value":
            return AccessibleTableColumn(name, value: formatCurrency(entry.value, decimals: d))
        case "amount":
            return AccessibleTableColumn(name, value: entry.amount.map { formatCurrency($0, decimals: d) })
        case "extracted":
            let value = computed.flatMap { $0.extracted > 0 ? formatCurrency($0.extracted, decimals: d) : nil }
            return AccessibleTableColumn(name, value: value)
        case "realized":
            guard let c = computed else { return AccessibleTableColumn(name, value: nil) }
            return .signed(name, formattedValue: formatCurrencySigned(c.realized, decimals: d), numericValue: c.realized)
        case "liquid_pnl":
            guard let c = computed else { return AccessibleTableColumn(name, value: nil) }
            return .signed(name, formattedValue: formatCurrencySigned(c.liquidPnl, decimals: d), numericValue: c.liquidPnl)
        case "realized_apy":
            guard let c = computed else { return AccessibleTableColumn(name, value: nil) }
            return .signed(name, formattedValue: formatPercentSigned(c.realizedApy), numericValue: c.realizedApy)
        case "liquid_apy":
            guard let c = computed else { return AccessibleTableColumn(name, value: nil) }
            return .signed(name, formattedValue: formatPercentSigned(c.liquidApy), numericValue: c.liquidApy)
        case "shares":
            return AccessibleTableColumn(name, value: entry.shares.map { String(format: "%.4f", $0) })
        case "price":
            return AccessibleTableColumn(name, value: entry.price.map { formatCurrency($0, decimals: d) })
        case "dividend":
            return AccessibleTableColumn(name, value: entry.dividend.map { formatCurrency($0, decimals: d) })
        case "expense":
            return AccessibleTableColumn(name, value: entry.expense.map { formatCurrency($0, decimals: d) })
        case "cash_interest":
            return AccessibleTableColumn(name, value: entry.cash_interest.map { formatCurrency($0, decimals: d) })
        case "fund_size":
            if computed?.isClosingEntry == true {
                return AccessibleTableColumn(name, value: "closed")
            }
            return AccessibleTableColumn(name, value: entry.fund_size.map { formatCurrency($0, decimals: d) })
        case "cash":
            return AccessibleTableColumn(name, value: entry.cash.map { formatCurrency($0, decimals: d) })
        case "margin_available":
            return AccessibleTableColumn(name, value: entry.margin_available.map { formatCurrency($0, decimals: d) })
        case "margin_borrowed":
            return AccessibleTableColumn(name, value: entry.margin_borrowed.map { formatCurrency($0, decimals: d) })
        case "notes":
            return AccessibleTableColumn(name, value: entry.notes)
        case "contracts":
            return AccessibleTableColumn(name, value: entry.contracts.map { String(format: "%.2f", $0) })
        case "entry_price":
            return AccessibleTableColumn(name, value: entry.entry_price.map { formatCurrency($0, decimals: d) })
        case "fee":
            return AccessibleTableColumn(name, value: entry.fee.map { formatCurrency($0, decimals: d) })
        case "margin_locked":
            return AccessibleTableColumn(name, value: entry.margin_locked.map { formatCurrency($0, decimals: d) })
        case "liquidation_price":
            return AccessibleTableColumn(name, value: entry.liquidation_price.map { formatCurrency($0, decimals: d) })
        case "unrealized_pnl":
            guard let up = EntryTableLayout.resolvedDerivativesUnrealizedPnL(entry: entry, computed: computed) else {
                return AccessibleTableColumn(name, value: nil)
            }
            return .signed(name, formattedValue: formatCurrencySigned(up, decimals: d), numericValue: up)
        case "position":
            return AccessibleTableColumn(name, value: computed.map { String(format: "%.0f", $0.sumShares) })
        case "deriv_cash":
            return AccessibleTableColumn(name, value: entry.cash.map { formatCurrency($0, decimals: d) })
        case "deriv_equity":
            guard let cash = entry.cash, let c = computed else { return AccessibleTableColumn(name, value: nil) }
            return AccessibleTableColumn(name, value: formatCurrency(cash + c.unrealized, decimals: d))
        case "invested":
            return AccessibleTableColumn(name, value: computed.map { formatCurrency($0.invested, decimals: d) })
        case "unrealized":
            guard let c = computed else { return AccessibleTableColumn(name, value: nil) }
            return .signed(name, formattedValue: formatCurrencySigned(c.unrealized, decimals: d), numericValue: c.unrealized)
        case "sum_shares":
            let value = computed.flatMap { $0.sumShares != 0 ? String(format: "%.1f", $0.sumShares) : nil }
            return AccessibleTableColumn(name, value: value)
        case "sum_expense":
            let value = computed.flatMap { $0.sumExpenses > 0 ? formatCurrency($0.sumExpenses, decimals: d) : nil }
            return AccessibleTableColumn(name, value: value)
        case "sum_extracted":
            let value = computed.flatMap { $0.sumExtracted > 0 ? formatCurrency($0.sumExtracted, decimals: d) : nil }
            return AccessibleTableColumn(name, value: value)
        case "sum_cash_int":
            let value = computed.flatMap { $0.sumCashInterest > 0 ? formatCurrency($0.sumCashInterest, decimals: d) : nil }
            return AccessibleTableColumn(name, value: value)
        case "sum_dividends":
            let value = computed.flatMap { $0.sumDividends > 0 ? formatCurrency($0.sumDividends, decimals: d) : nil }
            return AccessibleTableColumn(name, value: value)
        default:
            return AccessibleTableColumn(name, value: nil)
        }
    }
}

private extension View {
    func entryColumn(_ column: EntryTableColumn, scale: CGFloat) -> some View {
        frame(minWidth: EntryTableLayout.columnWidth(column.id, scale: scale), maxWidth: .infinity,
              alignment: EntryTableLayout.columnAlignment(column.id))
    }
}

struct FundEntriesTableView: View, Equatable {
    let fundId: String
    let entries: [FundEntry]
    let contentVersion: Int
    let dollarDecimals: Int
    let columns: [EntryTableColumn]
    let computedRowsCount: Int
    let onEdit: (FundEntry, Int) -> Void
    @ScaledMetric(relativeTo: .caption) private var columnScaleMetric: CGFloat = 100

    private var columnScale: CGFloat { columnScaleMetric / 100 }

    nonisolated static func == (lhs: FundEntriesTableView, rhs: FundEntriesTableView) -> Bool {
        lhs.fundId == rhs.fundId
            && lhs.contentVersion == rhs.contentVersion
            && lhs.entries.count == rhs.entries.count
            && lhs.dollarDecimals == rhs.dollarDecimals
            && lhs.columns == rhs.columns
            && lhs.computedRowsCount == rhs.computedRowsCount
    }

    private var computedRows: [ComputedEntryRow] {
        ChartCache.shared.cachedRows(fundId: fundId, version: contentVersion) ?? []
    }

    var body: some View {
        let scale = columnScale
        let contentWidth = EntryTableLayout.contentWidth(for: columns, scale: scale)
            + EntryTableLayout.columnSpacing + 2 * EntryTableLayout.rowInset
        let rows = computedRows
        let viewportHeight = EntryTableLayout.viewportHeight(
            rowCount: entries.count,
            scale: scale
        )

        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            // Use entry.id (computed composite of date + value + action + amount + shares +
            // cash) for ForEach identity. Stable across reloads because it's derived from
            // durable content fields. Offset would NOT be stable here: since the array is
            // reversed, appending a new entry shifts every existing row's offset and causes
            // SwiftUI to rebuild the entire visible list.
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(ReversedFundEntries(entries)) { item in
                        let computed = item.actualIndex < rows.count ? rows[item.actualIndex] : nil
                        EntryRowView(
                            entry: item.entry,
                            entryIndex: item.actualIndex,
                            columns: columns,
                            dollarDecimals: dollarDecimals,
                            columnScale: scale,
                            isEven: item.isEven,
                            computed: computed,
                            onEdit: onEdit
                        )
                        .equatable()
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: EntryTableLayout.columnSpacing) {
                            ForEach(columns) { col in
                                Text(col.label)
                                    .entryColumn(col, scale: scale)
                            }
                            Text("").frame(width: EntryTableLayout.editColumnWidth) // Edit column
                        }
                        .font(.caption2).fontWeight(.semibold)
                        .foregroundStyle(.textMuted)
                        .padding(.vertical, 4)
                        .padding(.horizontal, EntryTableLayout.rowInset)
                        .accessibilityHidden(true)

                        Divider().background(Color.bgInput)
                    }
                    .background(Color.bgCard)
                }
            }
            .containerRelativeFrame(.horizontal) { width, _ in max(width, contentWidth) }
        }
        .frame(height: viewportHeight)
        .scrollIndicators(.visible)
    }
}

private struct EntryRowView: View, Equatable {
    let entry: FundEntry
    let entryIndex: Int
    let columns: [EntryTableColumn]
    let dollarDecimals: Int
    let columnScale: CGFloat
    let isEven: Bool
    let computed: ComputedEntryRow?
    let onEdit: (FundEntry, Int) -> Void

    nonisolated static func == (lhs: EntryRowView, rhs: EntryRowView) -> Bool {
        lhs.entry == rhs.entry
            && lhs.entryIndex == rhs.entryIndex
            && lhs.columns == rhs.columns
            && lhs.dollarDecimals == rhs.dollarDecimals
            && lhs.columnScale == rhs.columnScale
            && lhs.isEven == rhs.isEven
            && lhs.computed == rhs.computed
    }

    private static let dash = Text("-").foregroundStyle(.textMuted)

    var body: some View {
        Button {
            onEdit(entry, entryIndex)
        } label: {
            HStack(spacing: EntryTableLayout.columnSpacing) {
                ForEach(columns) { col in
                    entryCell(columnId: col.id)
                        .entryColumn(col, scale: columnScale)
                }
                Image(systemName: "ellipsis.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(width: EntryTableLayout.editColumnWidth)
                    .accessibilityHidden(true)
            }
            .font(.caption)
            .foregroundStyle(.textPrimary)
            .padding(.vertical, 3).padding(.horizontal, EntryTableLayout.rowInset)
            .frame(maxWidth: .infinity, minHeight: Layout.minAccessibleTargetSize)
            .background(isEven ? Color.clear : Color.textPrimary.opacity(0.04))
            .clipShape(.rect(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.accessiblePlain(alignment: .leading))
        .accessibleTableRow(isButton: true) {
            EntryTableAccessibility.columns(
                for: entry,
                computed: computed,
                columns: columns,
                dollarDecimals: dollarDecimals
            )
        }
        .accessibilityHint("Edit this entry")
        #if os(macOS)
        .help("Edit Entry for \(entry.date)")
        #endif
    }

    @ViewBuilder
    private func entryCell(columnId: String) -> some View {
        let d = dollarDecimals
        switch columnId {
        case "date":
            Text(entry.date)
        case "action":
            if computed?.isClosingEntry == true {
                Text("Close").italic().foregroundStyle(.textMuted)
            } else {
                Text(entry.action?.rawValue ?? "HOLD")
                    .foregroundStyle(Color.forAction(entry.action))
            }
        case "value":
            Text(formatCurrency(entry.value, decimals: d))
        case "amount":
            if let amt = entry.amount { Text(formatCurrency(amt, decimals: d)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "extracted":
            if let c = computed, c.extracted > 0 {
                Text(formatCurrency(c.extracted, decimals: d)).foregroundStyle(.mint)
            } else { Self.dash }
        case "realized":
            if let c = computed {
                TrendTableCell(
                    value: formatCurrencySigned(c.realized, decimals: d),
                    color: Color.gain(c.realized),
                    trend: MetricTrend.forValue(c.realized)
                )
            } else { Self.dash }
        case "liquid_pnl":
            if let c = computed {
                TrendTableCell(
                    value: formatCurrencySigned(c.liquidPnl, decimals: d),
                    color: Color.gain(c.liquidPnl),
                    trend: MetricTrend.forValue(c.liquidPnl)
                )
            } else { Self.dash }
        case "realized_apy":
            if let c = computed {
                TrendTableCell(
                    value: formatPercentSigned(c.realizedApy),
                    color: Color.gain(c.realizedApy),
                    trend: MetricTrend.forValue(c.realizedApy)
                )
            } else { Self.dash }
        case "liquid_apy":
            if let c = computed {
                TrendTableCell(
                    value: formatPercentSigned(c.liquidApy),
                    color: Color.gain(c.liquidApy),
                    trend: MetricTrend.forValue(c.liquidApy)
                )
            } else { Self.dash }
        case "shares":
            if let s = entry.shares { Text(String(format: "%.4f", s)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "price":
            if let p = entry.price { Text(formatCurrency(p, decimals: d)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "dividend":
            if let div = entry.dividend { Text(formatCurrency(div, decimals: d)).foregroundStyle(.mint) }
            else { Self.dash }
        case "expense":
            if let e = entry.expense { Text(formatCurrency(e, decimals: d)).foregroundStyle(.destructiveText) }
            else { Self.dash }
        case "cash_interest":
            if let ci = entry.cash_interest { Text(formatCurrency(ci, decimals: d)).foregroundStyle(.mint) }
            else { Self.dash }
        case "fund_size":
            if computed?.isClosingEntry == true {
                Text("closed").italic().foregroundStyle(.textMuted)
            } else if let fs = entry.fund_size {
                Text(formatCurrency(fs, decimals: d)).foregroundStyle(.textSecondary)
            } else { Self.dash }
        case "cash":
            if let c = entry.cash { Text(formatCurrency(c, decimals: d)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "margin_available":
            if let ma = entry.margin_available { Text(formatCurrency(ma, decimals: d)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "margin_borrowed":
            if let mb = entry.margin_borrowed { Text(formatCurrency(mb, decimals: d)).foregroundStyle(.warningText) }
            else { Self.dash }
        case "notes":
            if let n = entry.notes, !n.isEmpty { Text(n).foregroundStyle(.textMuted).lineLimit(3) }
            else { Self.dash }
        case "contracts":
            if let c = entry.contracts { Text(String(format: "%.2f", c)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "entry_price":
            if let ep = entry.entry_price { Text(formatCurrency(ep, decimals: d)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "fee":
            if let f = entry.fee { Text(formatCurrency(f, decimals: d)).foregroundStyle(.destructiveText) }
            else { Self.dash }
        case "margin_locked":
            if let ml = entry.margin_locked { Text(formatCurrency(ml, decimals: d)).foregroundStyle(.warningText) }
            else { Self.dash }
        case "liquidation_price":
            if let lp = entry.liquidation_price { Text(formatCurrency(lp, decimals: d)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "unrealized_pnl":
            if let up = EntryTableLayout.resolvedDerivativesUnrealizedPnL(entry: entry, computed: computed) {
                TrendTableCell(
                    value: formatCurrencySigned(up, decimals: d),
                    color: Color.gain(up),
                    trend: MetricTrend.forValue(up)
                )
            } else { Self.dash }
        case "position":
            if let c = computed { Text(String(format: "%.0f", c.sumShares)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "deriv_cash":
            if let cash = entry.cash { Text(formatCurrency(cash, decimals: d)).foregroundStyle(.textSecondary) }
            else { Self.dash }
        case "deriv_equity":
            if let cash = entry.cash, let c = computed {
                let equity = cash + c.unrealized
                Text(formatCurrency(equity, decimals: d)).foregroundStyle(.textSecondary)
            } else { Self.dash }
        case "invested":
            if let c = computed {
                Text(formatCurrency(c.invested, decimals: d)).foregroundStyle(.textSecondary)
            } else { Self.dash }
        case "unrealized":
            if let c = computed {
                TrendTableCell(
                    value: formatCurrencySigned(c.unrealized, decimals: d),
                    color: Color.gain(c.unrealized),
                    trend: MetricTrend.forValue(c.unrealized)
                )
            } else { Self.dash }
        case "sum_shares":
            if let c = computed, c.sumShares != 0 {
                Text(String(format: "%.1f", c.sumShares)).foregroundStyle(.textSecondary)
            } else { Self.dash }
        case "sum_expense":
            if let c = computed, c.sumExpenses > 0 {
                Text(formatCurrency(c.sumExpenses, decimals: d)).foregroundStyle(.destructiveText)
            } else { Self.dash }
        case "sum_extracted":
            if let c = computed, c.sumExtracted > 0 {
                Text(formatCurrency(c.sumExtracted, decimals: d)).foregroundStyle(.mint)
            } else { Self.dash }
        case "sum_cash_int":
            if let c = computed, c.sumCashInterest > 0 {
                Text(formatCurrency(c.sumCashInterest, decimals: d)).foregroundStyle(.mint)
            } else { Self.dash }
        case "sum_dividends":
            if let c = computed, c.sumDividends > 0 {
                Text(formatCurrency(c.sumDividends, decimals: d)).foregroundStyle(.mint)
            } else { Self.dash }
        default:
            Self.dash
        }
    }
}

#if DEBUG
#Preview("FundDetail — Stock") {
    PreviewData.seedStore()
    return NavigationStack { FundDetailView(fundId: PreviewData.stockFund.id) }
}

#Preview("FundDetail — Closed (Dark)") {
    PreviewData.seedStore()
    return NavigationStack { FundDetailView(fundId: PreviewData.closedFund.id) }
        .preferredColorScheme(.dark)
}
#endif

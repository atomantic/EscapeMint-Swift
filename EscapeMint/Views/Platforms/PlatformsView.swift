import SwiftUI

struct PlatformsView: View {
    private var store: FundDataStore { .shared }
    @State private var platformToDelete: PlatformInfo? = nil
    @State private var showCreateFund = false
    @State private var showStrategyGuide = false
    @State private var importCoordinator = PortfolioImportCoordinator()
    @State private var isLoadingSampleData = false
    @State private var toastMessage: String?
    @AppStorage(AppStorageKeys.sampleDataBannerDismissed) private var sampleDataBannerDismissed = false
    @State private var editingPlatform: String? = nil
    @State private var editName: String = ""
    @State private var showRenameError = false
    @State private var renameErrorMessage = ""
    @State private var isDeletingPlatform = false

    struct PlatformInfo: Identifiable {
        var id: String { name }
        let name: String
        let fundCount: Int
        let activeFundCount: Int
        let totalValue: Double
        let totalFundSize: Double
        let totalRealized: Double
        let totalUnrealized: Double
        let cashBalance: Double
    }

    var platformInfos: [PlatformInfo] {
        let grouped = Dictionary(grouping: store.summaries, by: { $0.fund.platform })
        return grouped.map { platform, summaries in
            let active = summaries.filter { $0.fund.config.status != .closed }
            return PlatformInfo(
                name: platform,
                fundCount: summaries.count,
                activeFundCount: active.count,
                totalValue: active.reduce(0) { $0 + $1.currentValue },
                totalFundSize: active.reduce(0) { $0 + $1.metrics.fundSize },
                totalRealized: summaries.reduce(0) { $0 + $1.effectiveRealized },
                totalUnrealized: summaries.reduce(0) { $0 + $1.unrealizedGains },
                // In-fund cash (see FundMetrics.cash) so shared platform cash is counted once
                cashBalance: active.reduce(0) { $0 + $1.metrics.cash }
            )
        }.sorted { $0.totalValue > $1.totalValue }
    }

    private var sampleFundCount: Int {
        store.funds.filter { isTestPlatform($0.platform) }.count
    }

    var body: some View {
        let infos = platformInfos
        return ScrollView {
            VStack(spacing: 16) {
                #if os(macOS)
                header(count: infos.count)
                #endif
                if infos.isEmpty {
                    emptyState
                } else {
                    if sampleFundCount > 0 && !sampleDataBannerDismissed {
                        SampleDataBanner(
                            sampleFundCount: sampleFundCount,
                            isDismissed: $sampleDataBannerDismissed
                        ) { deleted in
                            toastMessage = "Removed \(deleted) sample \(deleted == 1 ? "fund" : "funds")"
                        }
                    }
                    platformList(infos)
                }
            }
            .padding()
        }
        .background(Color.bg, ignoresSafeAreaEdges: .all)
        #if os(iOS)
        .navigationTitle("Platforms")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { showCreateFund = true } label: {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(.mint)
            }
            .accessibilityLabel("Add Fund")
        }
        #endif
        .confirmationDialog(
            "Delete Platform?",
            isPresented: Binding(
                get: { platformToDelete != nil },
                set: { if !$0 { platformToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let info = platformToDelete {
                Button("Delete \(info.fundCount) Fund\(info.fundCount == 1 ? "" : "s")", role: .destructive) {
                    deletePlatform(info)
                }
            }
        } message: {
            if let info = platformToDelete {
                Text("This permanently deletes every fund and entry on \(info.name.capitalized), including old synced files that can reappear from iCloud.")
            }
        }
        .alert("Rename Failed", isPresented: $showRenameError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(renameErrorMessage)
        }
        .sheet(isPresented: $showCreateFund) {
            CreateFundView {}
        }
        .sheet(isPresented: $showStrategyGuide) {
            IntroGuideView(isPresented: $showStrategyGuide)
        }
        .portfolioImportPresenter(coordinator: importCoordinator)
        .banner(
            isPresented: Binding(
                get: { toastMessage != nil },
                set: { if !$0 { toastMessage = nil } }
            ),
            message: toastMessage ?? "",
            severity: (toastMessage ?? "").lowercased().contains("fail") ? .error : .success
        )
    }

    // MARK: - Header (macOS only)

    @ViewBuilder
    private func header(count: Int) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Platforms")
                    .font(.largeTitle).fontWeight(.bold)
                    .foregroundStyle(.textPrimary)
                    .sectionHeading()
                Text("\(count) platform\(count == 1 ? "" : "s")")
                    .font(.subheadline).foregroundStyle(.textSecondary)
            }
            Spacer()
            Button { showCreateFund = true } label: {
                Label("Add Fund", systemImage: "plus.circle.fill")
                    .font(.callout).fontWeight(.medium)
            }
            .buttonStyle(.borderedProminent).tint(.mint)
        }
    }

    // MARK: - Platform List

    @ViewBuilder
    private func platformList(_ infos: [PlatformInfo]) -> some View {
        ForEach(infos) { info in
            platformCard(info)
        }
    }

    // MARK: - Platform Card

    @ViewBuilder
    private func platformCard(_ info: PlatformInfo) -> some View {
        if editingPlatform == info.name {
            VStack(spacing: 8) {
                HStack {
                    TextField("Platform name", text: $editName)
                        .textFieldStyle(.roundedBorder)
                        .font(.headline)
                    Button("Save") { renamePlatform(from: info.name, to: editName) }
                        .buttonStyle(.borderedProminent).tint(.mint)
                        .disabled(editName.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { editingPlatform = nil }
                        .buttonStyle(.bordered)
                }
            }
            .padding(14)
            .background(Color.bgCard)
            .clipShape(.rect(cornerRadius: 12))
        } else {
            #if os(macOS)
            Button {
                NotificationCenter.default.postSelectPlatform(name: info.name)
            } label: {
                platformCardContent(info)
            }
            .buttonStyle(.plain)
            .contextMenu {
                platformContextMenu(info)
            }
            #else
            NavigationLink(destination: PlatformDetailView(platform: info.name)) {
                platformCardContent(info)
            }
            .buttonStyle(.plain)
            .contextMenu {
                platformContextMenu(info)
            }
            #endif
        }
    }

    @ViewBuilder
    private func platformCardContent(_ info: PlatformInfo) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.name.capitalized)
                        .font(.headline).fontWeight(.semibold)
                        .foregroundStyle(.textPrimary)
                        .sectionHeading()
                    Text("\(info.activeFundCount) active / \(info.fundCount) total fund\(info.fundCount == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundStyle(.textMuted)
                    .padding(.top, 4)
            }

            Divider()
                .background(Color.bgInput)
                .padding(.vertical, 10)

            #if os(macOS)
            LazyVGrid(columns: platformCardMetricColumns, alignment: .leading, spacing: 14) {
                platformMetric("Fund Size", formatCurrency(info.totalFundSize))
                platformMetric("Current Value", formatCurrency(info.totalValue), color: .mint)
                platformMetric("Realized Gain", formatCurrencySigned(info.totalRealized), color: Color.gain(info.totalRealized), trend: MetricTrend.forValue(info.totalRealized))
                platformMetric("Unrealized Gain", formatCurrencySigned(info.totalUnrealized), color: Color.gain(info.totalUnrealized), trend: MetricTrend.forValue(info.totalUnrealized))
                platformMetric("Cash", formatCurrency(info.cashBalance))
            }
            #else
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 8) {
                StatBox(label: "Fund Size", value: formatCurrency(info.totalFundSize), showCard: false)
                StatBox(label: "Value", value: formatCurrency(info.totalValue), color: .mint, showCard: false)
                StatBox(label: "Realized", value: formatCurrencySigned(info.totalRealized),
                        color: Color.gain(info.totalRealized), showCard: false, trend: MetricTrend.forValue(info.totalRealized))
                StatBox(label: "Unrealized", value: formatCurrencySigned(info.totalUnrealized),
                        color: Color.gain(info.totalUnrealized), showCard: false, trend: MetricTrend.forValue(info.totalUnrealized))
            }
            #endif
        }
        .padding(14)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 12))
    }

    #if os(macOS)
    private var platformCardMetricColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 150), spacing: 18, alignment: .leading)]
    }

    private func platformMetric(_ label: String, _ value: String, color: Color = .textPrimary, trend: MetricTrend = .neutral) -> some View {
        StatBox(label: label, value: value, color: color, showCard: false, trend: trend)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    @ViewBuilder
    private func platformContextMenu(_ info: PlatformInfo) -> some View {
        Button {
            editName = info.name
            editingPlatform = info.name
        } label: {
            Label("Rename Platform", systemImage: "pencil")
        }
        Button(role: .destructive) {
            attemptDelete(info)
        } label: {
            Label("Delete Platform", systemImage: "trash")
        }
        .disabled(isDeletingPlatform)
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyState: some View {
        PortfolioEmptyStateView(
            isImporting: importCoordinator.isCheckingBackup || importCoordinator.isImporting,
            isLoadingSampleData: isLoadingSampleData,
            onCreateFund: { showCreateFund = true },
            onImport: { importCoordinator.pickImport(mode: .backupOrFolder) },
            onExploreSampleData: { exploreSampleData() },
            onOpenStrategyGuide: { showStrategyGuide = true }
        )
    }

    // MARK: - Actions

    private func exploreSampleData() {
        guard !isLoadingSampleData else { return }
        isLoadingSampleData = true
        Task {
            defer { isLoadingSampleData = false }
            do {
                let count = try await store.loadTestData()
                sampleDataBannerDismissed = false
                toastMessage = "Loaded \(count) sample funds"
            } catch {
                toastMessage = "Failed to load sample data"
            }
        }
    }

    private func attemptDelete(_ info: PlatformInfo) {
        platformToDelete = info
    }

    private func deletePlatform(_ info: PlatformInfo) {
        platformToDelete = nil
        isDeletingPlatform = true
        Task {
            await store.deletePlatform(named: info.name)
            editingPlatform = nil
            isDeletingPlatform = false
        }
    }

    private func renamePlatform(from oldName: String, to newName: String) {
        let cleanName = newName.trimmingCharacters(in: .whitespaces).lowercased()
        guard !cleanName.isEmpty else { return }

        guard cleanName != oldName else {
            editingPlatform = nil
            return
        }

        if platformInfos.contains(where: { $0.name == cleanName })
            || store.pendingFunds.values.contains(where: { $0.platform == cleanName }) {
            renameErrorMessage = "A platform named '\(cleanName)' already exists."
            showRenameError = true
            return
        }

        // A fund still downloading from iCloud can't be renamed yet; renaming the rest
        // would split the platform once it arrives.
        if store.pendingFunds.values.contains(where: { $0.platform == oldName }) {
            renameErrorMessage = "Some funds on '\(oldName)' are still downloading from iCloud. Try again once they finish."
            showRenameError = true
            return
        }

        Task {
            let renames = store.funds
                .filter { $0.platform == oldName }
                .map { FundDataStore.FundRename(oldId: $0.id, platform: cleanName, ticker: $0.ticker, config: $0.config) }
            await store.renameFunds(renames)
            editingPlatform = nil
        }
    }
}

#if DEBUG
#Preview("Platforms") {
    PreviewData.seedStore()
    return NavigationStack { PlatformsView() }
}

#Preview("Platforms — Dark") {
    PreviewData.seedStore()
    return NavigationStack { PlatformsView() }
        .preferredColorScheme(.dark)
}
#endif

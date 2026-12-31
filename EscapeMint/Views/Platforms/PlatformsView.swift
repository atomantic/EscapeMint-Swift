import SwiftUI
#if os(macOS)
import AppKit
#endif

struct PlatformsView: View {
    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true

    private var store: FundDataStore { .shared }
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif
    @State private var platformToDelete: PlatformInfo? = nil
    @State private var showCreateFund = false
    @State private var showStrategyGuide = false
    @State private var importCoordinator = PortfolioImportCoordinator()
    @State private var activity = DataActivityTracker.shared
    @State private var isLoadingSampleData = false
    @State private var activeBanner: BannerMessage?
    @AppStorage(AppStorageKeys.sampleDataBannerDismissed) private var sampleDataBannerDismissed = false
    @State private var editingPlatform: String? = nil
    @State private var editName: String = ""
    @State private var focusReturnPlatform: String? = nil
    @FocusState private var isRenameFieldFocused: Bool
    @FocusState private var focusedPlatformCard: String?
    @State private var showRenameError = false
    @State private var renameErrorMessage = ""
    @State private var isDeletingPlatform = false
    @State private var isRenamingPlatform = false
    @State private var cachedPlatformInfos: [PlatformInfo] = []
    @State private var cachedRevision: Int? = nil

    struct PlatformInfo: Identifiable, Equatable {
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

    private struct PlatformAccumulator {
        var fundCount = 0
        var activeFundCount = 0
        var totalValue = 0.0
        var totalFundSize = 0.0
        var totalRealized = 0.0
        var totalUnrealized = 0.0
        var cashBalance = 0.0
    }

    nonisolated static func buildPlatformInfos(from summaries: [FundSummary]) -> [PlatformInfo] {
        var accumulators: [String: PlatformAccumulator] = [:]
        for summary in summaries {
            let platform = summary.fund.platform
            var acc = accumulators[platform] ?? PlatformAccumulator()
            acc.fundCount += 1
            acc.totalRealized += summary.effectiveRealized
            acc.totalUnrealized += summary.unrealizedGains
            if summary.fund.config.status != .closed {
                acc.activeFundCount += 1
                acc.totalValue += summary.currentValue
                acc.totalFundSize += summary.metrics.fundSize
                // In-fund cash (see FundMetrics.cash) so shared platform cash is counted once
                acc.cashBalance += summary.metrics.cash
            }
            accumulators[platform] = acc
        }

        return accumulators.map { platform, acc in
            PlatformInfo(
                name: platform,
                fundCount: acc.fundCount,
                activeFundCount: acc.activeFundCount,
                totalValue: acc.totalValue,
                totalFundSize: acc.totalFundSize,
                totalRealized: acc.totalRealized,
                totalUnrealized: acc.totalUnrealized,
                cashBalance: acc.cashBalance
            )
        }.sorted {
            if $0.totalValue == $1.totalValue {
                return $0.name < $1.name
            }
            return $0.totalValue > $1.totalValue
        }
    }

    nonisolated static func shouldShowEmptyState(
        isEmpty: Bool,
        isLoaded: Bool,
        pendingFundCount: Int,
        readError: String?
    ) -> Bool {
        isEmpty && isLoaded && pendingFundCount == 0 && readError == nil
    }

    private var currentPlatformInfos: [PlatformInfo] {
        if cachedRevision == store.revision {
            return cachedPlatformInfos
        }
        return Self.buildPlatformInfos(from: store.summaries)
    }

    var body: some View {
        let infos = currentPlatformInfos
        let showEmptyState = Self.shouldShowEmptyState(
            isEmpty: infos.isEmpty,
            isLoaded: store.isLoaded,
            pendingFundCount: store.pendingFundCount,
            readError: store.readError
        )
        return ScrollView {
            VStack(spacing: 16) {
                #if os(macOS)
                header(count: infos.count)
                #endif
                PortfolioStatusBanner(store: store)
                if showEmptyState {
                    emptyState
                } else if !infos.isEmpty {
                    SampleDataBanner(
                        sampleFundCount: store.sampleFundCount,
                        isDismissed: $sampleDataBannerDismissed,
                        onBanner: { presentBanner($0) }
                    )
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
        .onChange(of: store.revision, initial: true) { _, revision in
            cachedPlatformInfos = Self.buildPlatformInfos(from: store.summaries)
            cachedRevision = revision
        }
        .onChange(of: editingPlatform) { _, newPlatform in
            if newPlatform != nil {
                Task { @MainActor in
                    guard editingPlatform == newPlatform else { return }
                    isRenameFieldFocused = true
                }
            } else {
                #if os(macOS)
                // The editor is being removed. Release its focus before the
                // replacement card consumes the still-pending return request.
                isRenameFieldFocused = false
                #else
                if let target = focusReturnPlatform {
                    focusReturnPlatform = nil
                    Task { @MainActor in
                        focusedPlatformCard = target
                    }
                }
                #endif
            }
        }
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
            CreateFundView { fundId in
                notifyFundCreated(id: fundId)
            }
        }
        .sheet(isPresented: $showStrategyGuide) {
            IntroGuideView(isPresented: $showStrategyGuide)
        }
        .portfolioImportPresenter(coordinator: importCoordinator)
        .banner($activeBanner)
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
            .prominentMintButton()
        }
    }

    // MARK: - Platform List

    @ViewBuilder
    private func platformList(_ infos: [PlatformInfo]) -> some View {
        LazyVStack(spacing: 16) {
            ForEach(infos) { info in
                platformCard(info)
            }
        }
    }

    // MARK: - Platform Card

    @ViewBuilder
    private func platformCard(_ info: PlatformInfo) -> some View {
        if editingPlatform == info.name {
            let isEmptyName = editName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isSaveDisabled = isRenamingPlatform || isEmptyName
            VStack(alignment: .leading, spacing: 8) {
                Text("Platform name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.textSecondary)
                    .accessibilityHidden(true)
                HStack {
                    TextField("", text: $editName, prompt: Text("Platform name").foregroundStyle(.placeholderText))
                        .textFieldStyle(.roundedBorder)
                        .font(.headline)
                        .focused($isRenameFieldFocused)
                        .disabled(isRenamingPlatform)
                        .accessibilityLabel("Platform name")
                        .onSubmit {
                            renamePlatform(from: info.name, to: editName)
                        }
                        .onKeyPress(.escape) {
                            guard !isRenamingPlatform else { return .ignored }
                            cancelRename(for: info.name)
                            return .handled
                        }
                    Button("Save") { renamePlatform(from: info.name, to: editName) }
                        .prominentMintButton()
                        .disabled(isSaveDisabled)
                        .disabledReasonHint(
                            isRenamingPlatform ? "Renaming platform." : "Enter a platform name to save.",
                            isDisabled: isSaveDisabled
                        )
                    Button("Cancel") { cancelRename(for: info.name) }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isRenamingPlatform)
                }
            }
            .padding(14)
            .background(Color.bgCard)
            .clipShape(.rect(cornerRadius: 12))
        } else {
            Group {
                #if os(macOS)
                MacPlatformCardButton(
                    name: info.name,
                    focus: $focusedPlatformCard,
                    pendingFocusRestoration: $focusReturnPlatform,
                    renameFieldFocused: isRenameFieldFocused
                ) {
                    NotificationCenter.default.postSelectPlatform(name: info.name)
                } label: {
                    platformCardContent(info)
                }
                #else
                NavigationLink(value: PlatformTabDestination.platform(PlatformDestination(platform: info.name))) {
                    platformCardContent(info)
                }
                .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 12))
                .focused($focusedPlatformCard, equals: info.name)
                #endif
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    platformActionsMenu(info)
                    Image(systemName: "chevron.right")
                        .font(.caption).foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                .padding(.top, 10)
                .padding(.trailing, 14)
            }
            .contextMenu {
                platformContextMenu(info)
            }
        }
    }

    @ViewBuilder
    private func platformActionsMenu(_ info: PlatformInfo) -> some View {
        Menu {
            platformContextMenu(info)
        } label: {
            Image(systemName: "ellipsis")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.textSecondary)
                .frame(width: 28, height: 28)
                .background(Color.bgInput.opacity(0.6), in: Circle())
                .minAccessibleTarget()
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Platform actions for \(info.name.capitalized)")
        .help("Platform actions for \(info.name.capitalized)")
    }

    @ViewBuilder
    private func platformCardContent(_ info: PlatformInfo) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.name.capitalized)
                        .font(.headline).fontWeight(.semibold)
                        .foregroundStyle(.textPrimary)
                    Text("\(info.activeFundCount) active / \(info.fundCount) total fund\(info.fundCount == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.textSecondary)
                }
                Spacer()
            }
            .padding(.trailing, 64)

            if showInstruments, info.activeFundCount > 0 {
                ValueComparison(label: "Value", amount: info.totalValue, referenceLabel: "Fund size", reference: info.totalFundSize, showAmounts: false)
                    .padding(.top, 12)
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
            VStack(alignment: .leading, spacing: 8) {
                let columns = dynamicTypeSize.isAccessibilitySize
                    ? [GridItem(.flexible())]
                    : [GridItem(.flexible()), GridItem(.flexible())]
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    StatBox(label: "Fund Size", value: formatCurrency(info.totalFundSize), showCard: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StatBox(label: "Value", value: formatCurrency(info.totalValue), color: .mint, showCard: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StatBox(label: "Realized", value: formatCurrencySigned(info.totalRealized),
                            color: Color.gain(info.totalRealized), showCard: false, trend: MetricTrend.forValue(info.totalRealized))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    StatBox(label: "Unrealized", value: formatCurrencySigned(info.totalUnrealized),
                            color: Color.gain(info.totalUnrealized), showCard: false, trend: MetricTrend.forValue(info.totalUnrealized))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()
                    .background(Color.bgInput)

                if dynamicTypeSize.isAccessibilitySize {
                    StatBox(label: "Cash", value: formatCurrency(info.cashBalance), showCard: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack {
                        Text("Cash")
                            .font(.caption2).foregroundStyle(.textMuted)
                        Spacer()
                        Text(formatCurrency(info.cashBalance))
                            .font(.callout).fontWeight(.semibold).foregroundStyle(.textPrimary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Cash")
                    .accessibilityValue(formatCurrency(info.cashBalance))
                }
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
            focusReturnPlatform = nil
            editName = info.name
            editingPlatform = info.name
        } label: {
            Label("Rename Platform", systemImage: "pencil")
        }
        .disabled(isRenamingPlatform || store.isRenaming(platform: info.name))
        Button(role: .destructive) {
            attemptDelete(info)
        } label: {
            Label("Delete Platform", systemImage: "trash")
        }
        .disabled(isDeletingPlatform || isRenamingPlatform || store.isRenaming(platform: info.name))
    }

    // MARK: - Empty State

    @ViewBuilder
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

    private func attemptDelete(_ info: PlatformInfo) {
        platformToDelete = info
    }

    private func deletePlatform(_ info: PlatformInfo) {
        platformToDelete = nil
        guard !isDeletingPlatform, !store.isRenaming(platform: info.name) else { return }
        isDeletingPlatform = true
        Task {
            if await store.deletePlatform(named: info.name) {
                focusReturnPlatform = nil
                editingPlatform = nil
            }
            isDeletingPlatform = false
        }
    }

    private func cancelRename(for platform: String) {
        focusReturnPlatform = platform
        editingPlatform = nil
    }

    private func renamePlatform(from oldName: String, to newName: String) {
        guard !isRenamingPlatform else { return }
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanName.isEmpty else { return }

        guard cleanName != oldName else {
            focusReturnPlatform = oldName
            editingPlatform = nil
            return
        }

        isRenamingPlatform = true
        Task {
            defer { isRenamingPlatform = false }
            // Validate here, with no suspension before the batch is applied, so an
            // iCloud update can't change the portfolio in between.
            if let problem = Self.renameProblem(
                from: oldName,
                to: cleanName,
                existingPlatforms: store.funds.map(\.platform),
                pendingFunds: store.pendingFunds,
                pendingFundIds: store.pendingFundIds
            ) {
                showRenameFailure(problem)
                return
            }

            let renames = store.funds
                .filter { $0.platform == oldName }
                .map { FundDataStore.FundRename(oldId: $0.id, platform: cleanName, ticker: $0.ticker, config: $0.config) }
            if await store.renameFunds(renames) {
                focusReturnPlatform = cleanName
                editingPlatform = nil
            } else if store.funds.contains(where: { $0.platform == cleanName }) {
                // The rollback couldn't finish, and the reload shows funds under both names.
                showRenameFailure("Some funds moved to '\(cleanName)' and could not be moved back to '\(oldName)'. Check both platforms.")
            } else {
                showRenameFailure("Couldn't rename '\(oldName)' to '\(cleanName)'. Check available storage and try again.")
            }
        }
    }

    private func showRenameFailure(_ message: String) {
        renameErrorMessage = message
        showRenameError = true
    }

    /// Why `oldName` can't be renamed to the already-normalized `cleanName`, or `nil` when it can.
    nonisolated static func renameProblem(
        from oldName: String,
        to cleanName: String,
        existingPlatforms: [String],
        pendingFunds: [String: FundData],
        pendingFundIds: Set<String>
    ) -> String? {
        // Platform names become part of fund file names.
        guard FundStore.isSafeFundID(cleanName) else {
            return "Platform names can't be '.' or '..', or contain slashes or null characters."
        }

        // A pending fund with no readable config is only identifiable by its
        // "{platform}-{ticker}" id.
        let unreadIds = pendingFundIds.subtracting(pendingFunds.keys).map { $0.lowercased() }
        func hasPendingFunds(on platform: String) -> Bool {
            let platform = platform.lowercased()
            return pendingFunds.values.contains { $0.platform.lowercased() == platform }
        }
        func mayHaveUnreadFunds(on platform: String) -> Bool {
            unreadIds.contains { $0.hasPrefix("\(platform.lowercased())-") }
        }

        // A fund still downloading from iCloud can't be renamed yet; renaming the rest
        // would split the platform once it arrives.
        // An id alone can't separate "a-b" + "c" from "a" + "b-c", so block on either.
        if hasPendingFunds(on: oldName) || mayHaveUnreadFunds(on: oldName) {
            return "Some funds that may be on '\(oldName)' are still downloading from iCloud. Try again once they finish."
        }
        // A case-only rename stays on the same platform, so it isn't a collision.
        if existingPlatforms.contains(where: { $0 != oldName && $0.lowercased() == cleanName })
            || (cleanName != oldName.lowercased() && hasPendingFunds(on: cleanName)) {
            return "A platform named '\(cleanName)' already exists."
        }
        if cleanName != oldName.lowercased() && mayHaveUnreadFunds(on: cleanName) {
            return "Funds that may be on '\(cleanName)' are still downloading from iCloud. Try again once they finish."
        }
        return nil
    }
}

#if os(macOS)
/// Keep the real platform card and its native focus regression harness on the
/// same keyboard path. A native Button already participates in the keyboard
/// loop when full keyboard access is enabled; adding another focus target
/// there would risk a duplicate stop. Otherwise make the card focusable so
/// programmatic rename restoration and keyboard navigation still work.
struct MacPlatformCardButton<Label: View>: View {
    let name: String
    let focus: FocusState<String?>.Binding
    @Binding var pendingFocusRestoration: String?
    let renameFieldFocused: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.isEnabled) private var isEnabled
    @State private var hasAppeared = false

    private var shouldRestoreFocus: Bool {
        hasAppeared && !renameFieldFocused && pendingFocusRestoration == name
    }

    var body: some View {
        keyboardButton
            .onAppear { hasAppeared = true }
            .onDisappear { hasAppeared = false }
            .task(id: shouldRestoreFocus) { @MainActor in
                guard shouldRestoreFocus else { return }
                // The matching card must have appeared and the TextField must
                // have released focus. Defer past this view update so SwiftUI
                // can register the replacement keyboard focus target.
                await Task.yield()
                guard !Task.isCancelled, shouldRestoreFocus else { return }
                focus.wrappedValue = name
            }
            .onChange(of: focus.wrappedValue) { _, focused in
                // Acknowledge restoration when its destination receives focus,
                // or cancel it when a different card gains focus. Nil during
                // editor dismissal must not discard the pending destination.
                if focused == name && !renameFieldFocused && pendingFocusRestoration != nil {
                    pendingFocusRestoration = nil
                }
            }
    }

    private func activate() {
        // A clicked/activated card may not receive keyboard focus first.
        // Never let a later lazy mount override that explicit selection.
        pendingFocusRestoration = nil
        action()
    }

    @ViewBuilder
    private var keyboardButton: some View {
        let button = Button(action: activate, label: label)
            .buttonStyle(.accessiblePlain(
                enforceMinTarget: false,
                focusRingCornerRadius: 12,
                isExternallyFocused: focus.wrappedValue == name
            ))

        if NSApplication.shared.isFullKeyboardAccessEnabled {
            button.focused(focus, equals: name)
        } else {
            button
                .focusable()
                .focused(focus, equals: name)
                // The explicit focus surface owns activation when the native
                // button is not in the keyboard loop. Consume the complete
                // keystroke, including repeats, and invoke the same button
                // action once on release. Mouse and accessibility activation
                // are still handled by the native Button.
                .onKeyPress(keys: [.space, .return], phases: [.down, .repeat, .up]) { press in
                    guard isEnabled else { return .ignored }
                    if press.phase == .up { activate() }
                    return .handled
                }
        }
    }
}
#endif

#if DEBUG
#Preview("Platforms") {
    PreviewData.seedStore()
    return NavigationStack {
        PlatformsView()
            .navigationDestination(for: PlatformTabDestination.self) { destination in
                switch destination {
                case .platform(let platformDestination):
                    PlatformDetailView(platform: platformDestination.platform)
                case .fund(let fundDestination):
                    FundDetailView(
                        fundId: fundDestination.fundId,
                        autoShowAddEntry: fundDestination.autoShowAddEntry
                    )
                }
            }
    }
}

#Preview("Platforms — Dark") {
    PreviewData.seedStore()
    return NavigationStack {
        PlatformsView()
            .navigationDestination(for: PlatformTabDestination.self) { destination in
                switch destination {
                case .platform(let platformDestination):
                    PlatformDetailView(platform: platformDestination.platform)
                case .fund(let fundDestination):
                    FundDetailView(
                        fundId: fundDestination.fundId,
                        autoShowAddEntry: fundDestination.autoShowAddEntry
                    )
                }
            }
    }
    .preferredColorScheme(.dark)
}
#endif

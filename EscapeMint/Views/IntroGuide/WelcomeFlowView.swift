import SwiftUI

enum WelcomeStep: Int, CaseIterable, Identifiable, Sendable {
    case overview = 1
    case trackingAndModes = 2
    case getStarted = 3

    var id: Int { rawValue }
}

enum WelcomeAction: Equatable, Sendable {
    case createFund
    case importBackup
    case exploreSampleData
    case openStrategyGuide
}

enum WelcomeDismissOutcome: Equatable, Sendable {
    case createFund
    case importBackup
    case loadSampleData
    case confirmLoadSampleData
    case openStrategyGuide
    case ignored
}

/// 3-card first-run welcome sheet:
/// 1. Core two-way DCA summary + financial disclaimer
/// 2. Interval tracking & Harvest vs. Accumulate modes
/// 3. Direct action launchpad (Create First Fund, Import Backup or Folder, Explore Sample Data)
struct WelcomeFlowView: View {
    @Binding var isPresented: Bool
    var existingFundCount: Int = 0
    var onAction: ((WelcomeAction) -> Void)? = nil
    var onExploreSampleData: (@MainActor () async -> Void)? = nil

    var hasExistingFunds: Bool {
        existingFundCount > 0
    }

    nonisolated static let existingPortfolioTitle = "Continue with your portfolio"
    nonisolated static let existingPortfolioCreateFundTitle = "Add New Fund"
    nonisolated static let existingPortfolioSampleDataSubtitle =
        "Load 5 demo funds alongside your real funds (replaces any existing demo funds)"

    nonisolated static func shouldRunInlineSampleData(
        hasExistingFunds: Bool,
        hasInlineHandler: Bool
    ) -> Bool {
        !hasExistingFunds && hasInlineHandler
    }

    nonisolated static func welcomeDismissOutcome(
        for action: WelcomeAction,
        requiresSampleDataConfirmation: Bool,
        isDataBusy: Bool
    ) -> WelcomeDismissOutcome {
        switch action {
        case .createFund:
            return .createFund
        case .importBackup:
            return isDataBusy ? .ignored : .importBackup
        case .exploreSampleData:
            guard !isDataBusy else { return .ignored }
            return requiresSampleDataConfirmation ? .confirmLoadSampleData : .loadSampleData
        case .openStrategyGuide:
            return .openStrategyGuide
        }
    }

    @MainActor
    static func dispatchWelcomeDismiss(
        _ outcome: WelcomeDismissOutcome,
        onCreateFund: @MainActor () -> Void,
        onImportBackup: @MainActor () -> Void,
        onLoadSampleData: @MainActor () -> Void = {},
        onConfirmLoadSampleData: @MainActor () -> Void,
        onOpenStrategyGuide: @MainActor () -> Void
    ) {
        switch outcome {
        case .createFund:
            onCreateFund()
        case .importBackup:
            onImportBackup()
        case .loadSampleData:
            onLoadSampleData()
        case .confirmLoadSampleData:
            onConfirmLoadSampleData()
        case .openStrategyGuide:
            onOpenStrategyGuide()
        case .ignored:
            break
        }
    }

    nonisolated static func existingPortfolioSubtitle(fundCount: Int) -> String {
        let noun = fundCount == 1 ? "fund" : "funds"
        return "You already have \(fundCount) \(noun) tracked. Add another fund, import a backup, or load sample data."
    }

    @State private var currentStep: WelcomeStep = .overview
    @State private var isLoadingSampleData = false
    @AccessibilityFocusState private var isStepTitleFocused: Bool
    @AppStorage(AppStorageKeys.introCompleted) private var introCompleted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let totalSteps = WelcomeStep.allCases.count

    var body: some View {
        VStack(spacing: 0) {
            header
            stepIndicator
            Divider().overlay(Color.textMuted.opacity(0.2))

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch currentStep {
                    case .overview:
                        overviewCard
                    case .trackingAndModes:
                        trackingAndModesCard
                    case .getStarted:
                        getStartedCard
                    }
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .id(currentStep)
            }

            Divider().overlay(Color.textMuted.opacity(0.2))
            footer
        }
        .background(Color.bg)
        .interactiveDismissDisabled(isLoadingSampleData)
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 540, idealHeight: 620)
        #endif
        .onChange(of: currentStep) { _, _ in
            Task { @MainActor in
                isStepTitleFocused = true
            }
        }
    }

    // MARK: - Header & Progress

    @ViewBuilder
    private var header: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "leaf.fill")
                    .foregroundStyle(.mint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("EscapeMint")
                        .font(.headline).fontWeight(.bold)
                        .foregroundStyle(.textPrimary)
                        .sectionHeading()
                    Text("Welcome")
                        .font(.caption)
                        .foregroundStyle(.textMuted)
                }
            }
            Spacer()
            Text("Step \(currentStep.rawValue) of \(totalSteps)")
                .font(.caption)
                .foregroundStyle(.textSecondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.bgCard.opacity(0.5))
    }

    @ViewBuilder
    private var stepIndicator: some View {
        HStack(spacing: 8) {
            ForEach(WelcomeStep.allCases) { step in
                StepProgressButton(
                    step: step.rawValue,
                    totalSteps: totalSteps,
                    currentStep: currentStep.rawValue,
                    currentWidth: 28
                ) {
                    setStep(step)
                }
                .disabled(isLoadingSampleData)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color.bgCard.opacity(0.3))
    }

    // MARK: - Card 1: Core DCA Summary & Disclaimer

    @ViewBuilder
    private var overviewCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.mint.opacity(0.18))
                        .frame(width: 52, height: 52)
                    Image(systemName: "leaf.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.mint)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Rules-based DCA, in both directions")
                        .font(.title3).fontWeight(.bold)
                        .foregroundStyle(.textPrimary)
                        .sectionHeading()
                        .accessibilityFocused($isStepTitleFocused)
                    Text("Remove emotion from buying dips and taking profits.")
                        .font(.subheadline)
                        .foregroundStyle(.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                welcomeFeatureRow(
                    icon: "arrow.down.circle.fill",
                    color: .mint,
                    title: "Buy more when prices dip",
                    detail: "Scale your DCA buys up automatically when a fund falls below your target annualized return."
                )
                welcomeFeatureRow(
                    icon: "arrow.up.circle.fill",
                    color: .infoText,
                    title: "Harvest gains above target",
                    detail: "Lock in profits when rallies push a position ahead of your goal, building dry powder for the next dip."
                )
                welcomeFeatureRow(
                    icon: "lock.shield.fill",
                    color: .mint,
                    title: "Private, portable files",
                    detail: "Your portfolio stays in plain .json and .tsv files on your device or iCloud Drive with one-tap backups."
                )
            }
            .padding(14)
            .cardStyle()

            FinancialDisclaimerBanner()
        }
    }

    // MARK: - Card 2: Interval Tracking & Modes

    @ViewBuilder
    private var trackingAndModesCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Check on your schedule")
                    .font(.title3).fontWeight(.bold)
                    .foregroundStyle(.textPrimary)
                    .sectionHeading()
                    .accessibilityFocused($isStepTitleFocused)
                Text("Set a daily, weekly, or monthly interval for each fund. Enter your current equity and EscapeMint calculates a clear BUY, SELL, or HOLD recommendation.")
                    .font(.subheadline)
                    .foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                modeCard(
                    badge: "Harvest Mode",
                    color: .mint,
                    icon: "dollarsign.arrow.circlepath",
                    summary: "Optimized for cash flow",
                    detail: "Fully exit positions that exceed your target return, then rebuild from a lower cost basis. Common for volatile assets."
                )

                modeCard(
                    badge: "Accumulate Mode",
                    color: .infoText,
                    icon: "chart.line.uptrend.xyaxis",
                    summary: "Optimized for long-term growth",
                    detail: "Take partial profits above your target while keeping your core position compounding. Ideal for broad index funds."
                )
            }

            Button {
                trigger(.openStrategyGuide)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "book")
                        .foregroundStyle(.mint)
                        .accessibilityHidden(true)
                    Text("Want the deep dive? Read the 14-step Strategy Guide")
                        .font(.subheadline).fontWeight(.medium)
                        .foregroundStyle(.mint)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.mint)
                        .accessibilityHidden(true)
                }
                .padding(12)
                .cardStyle(borderColor: Color.mint.opacity(0.3))
            }
            .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 12))
        }
    }

    // MARK: - Card 3: Direct Actions

    @ViewBuilder
    private var getStartedCard: some View {
        if hasExistingFunds {
            existingPortfolioActionsCard
        } else {
            PortfolioEmptyStateView(
                isLoadingSampleData: isLoadingSampleData,
                showsFooterDisclaimer: false,
                usesCompactLayout: true,
                titleFocus: $isStepTitleFocused,
                onCreateFund: { trigger(.createFund) },
                onImport: { trigger(.importBackup) },
                onExploreSampleData: { handleExploreSampleData() },
                onOpenStrategyGuide: { trigger(.openStrategyGuide) }
            )
        }
    }

    @ViewBuilder
    private var existingPortfolioActionsCard: some View {
        VStack(spacing: 20) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.mint.opacity(0.18))
                        .frame(width: 60, height: 60)
                    Image(systemName: "leaf.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.mint)
                }
                .accessibilityHidden(true)

                Text(Self.existingPortfolioTitle)
                    .font(.title2).fontWeight(.bold)
                    .foregroundStyle(.textPrimary)
                    .multilineTextAlignment(.center)
                    .sectionHeading()
                    .accessibilityFocused($isStepTitleFocused)

                Text(Self.existingPortfolioSubtitle(fundCount: existingFundCount))
                    .font(.subheadline)
                    .foregroundStyle(.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                PortfolioActionCard(
                    title: Self.existingPortfolioCreateFundTitle,
                    subtitle: "Set up another fund with your target return and DCA rules",
                    systemImage: "plus.circle",
                    isPrimary: true,
                    action: { trigger(.createFund) }
                )
                .disabled(isLoadingSampleData)

                PortfolioActionCard(
                    title: "Import Backup or Folder",
                    subtitle: "Merge or restore a .json backup or folder of fund files",
                    systemImage: "square.and.arrow.down",
                    action: { trigger(.importBackup) }
                )
                .disabled(isLoadingSampleData)

                PortfolioActionCard(
                    title: isLoadingSampleData ? "Loading Sample Data…" : "Load Sample Data",
                    subtitle: isLoadingSampleData
                        ? "Creating 5 demo funds with 5 years of simulated history"
                        : Self.existingPortfolioSampleDataSubtitle,
                    systemImage: "flask",
                    isLoading: isLoadingSampleData,
                    action: { handleExploreSampleData() }
                )
            }
            .frame(maxWidth: .infinity)

            Button {
                trigger(.openStrategyGuide)
            } label: {
                Label("Read the 14-step Strategy Guide", systemImage: "book")
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundStyle(.mint)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.accessiblePlain)
            .disabled(isLoadingSampleData)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Subviews

    @ViewBuilder
    private func welcomeFeatureRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundStyle(.textPrimary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func modeCard(badge: String, color: Color, icon: String, summary: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
                Text(badge)
                    .font(.subheadline).fontWeight(.bold)
                    .foregroundStyle(color)
                Spacer()
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.textMuted)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 0) {
            HStack {
                if let previous = WelcomeStep(rawValue: currentStep.rawValue - 1) {
                    Button {
                        setStep(previous)
                    } label: {
                        Text("\u{2190} Back")
                            .font(.callout)
                            .foregroundStyle(.textSecondary)
                    }
                    .buttonStyle(.accessiblePlain(alignment: .leading))
                    .disabled(isLoadingSampleData)
                }

                Spacer()

                if let next = WelcomeStep(rawValue: currentStep.rawValue + 1) {
                    Button {
                        dismissWelcome()
                    } label: {
                        Text("Skip")
                            .font(.callout)
                            .foregroundStyle(.textMuted)
                    }
                    .buttonStyle(.accessiblePlain)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isLoadingSampleData)
                    .padding(.trailing, 12)

                    Button {
                        setStep(next)
                    } label: {
                        Text("Next \u{2192}")
                            .font(.callout).fontWeight(.medium)
                    }
                    .prominentMintButton()
                    .disabled(isLoadingSampleData)
                } else {
                    Button {
                        dismissWelcome()
                    } label: {
                        Text("Done")
                            .font(.callout).fontWeight(.medium)
                    }
                    .prominentMintButton()
                    .keyboardShortcut(.cancelAction)
                    .disabled(isLoadingSampleData)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Text("Not financial advice. Use at your own risk.")
                .font(.caption2)
                .foregroundStyle(.textMuted)
                .padding(.bottom, 8)
        }
        .background(Color.bgCard.opacity(0.5))
    }

    // MARK: - Helpers

    private func setStep(_ step: WelcomeStep) {
        if reduceMotion {
            currentStep = step
        } else {
            withAnimation(.easeInOut(duration: 0.25)) {
                currentStep = step
            }
        }
    }

    private func dismissWelcome() {
        guard !isLoadingSampleData else { return }
        introCompleted = true
        isPresented = false
    }

    private func trigger(_ action: WelcomeAction) {
        guard !isLoadingSampleData else { return }
        introCompleted = true
        onAction?(action)
        isPresented = false
    }

    private func handleExploreSampleData() {
        guard !isLoadingSampleData else { return }
        guard Self.shouldRunInlineSampleData(
            hasExistingFunds: hasExistingFunds,
            hasInlineHandler: onExploreSampleData != nil
        ), let onExploreSampleData else {
            trigger(.exploreSampleData)
            return
        }
        isLoadingSampleData = true
        Task {
            await onExploreSampleData()
            isLoadingSampleData = false
            introCompleted = true
            isPresented = false
        }
    }
}

#if DEBUG
#Preview("Welcome Flow") {
    WelcomeFlowView(isPresented: .constant(true))
}

#Preview("Welcome Flow — Dark") {
    WelcomeFlowView(isPresented: .constant(true))
        .preferredColorScheme(.dark)
}
#endif

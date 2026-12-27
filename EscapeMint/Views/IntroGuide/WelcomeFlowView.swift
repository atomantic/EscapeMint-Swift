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

/// 3-card first-run welcome sheet:
/// 1. Core two-way DCA summary + financial disclaimer
/// 2. Interval tracking & Harvest vs. Accumulate modes
/// 3. Direct action launchpad (Create First Fund, Import JSON Backup, Explore Sample Data)
struct WelcomeFlowView: View {
    @Binding var isPresented: Bool
    var onAction: ((WelcomeAction) -> Void)?

    @State private var currentStep: WelcomeStep = .overview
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
                let state = IntroStepState.state(for: step.rawValue, currentStep: currentStep.rawValue)
                Button {
                    setStep(step)
                } label: {
                    StepProgressIndicator(state: state, currentWidth: 28)
                        .frame(minWidth: 36, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Step \(step.rawValue) of \(totalSteps)")
                .accessibilityValue(state.accessibilityValue)
                .accessibilityAddTraits(state == .current ? .isSelected : [])
                #if os(macOS)
                .focusable()
                #endif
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
                        .foregroundStyle(.mintDark)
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
                    color: .blue,
                    title: "Harvest gains above target",
                    detail: "Lock in profits when rallies push a position ahead of your goal, building dry powder for the next dip."
                )
                welcomeFeatureRow(
                    icon: "lock.shield.fill",
                    color: .mintDark,
                    title: "Private, portable files",
                    detail: "Your portfolio stays in plain .json and .tsv files on your device or iCloud Drive with one-tap backups."
                )
            }
            .padding(14)
            .cardStyle()

            financialDisclaimerBanner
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
                    color: .blue,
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
                        .foregroundStyle(.mintDark)
                        .accessibilityHidden(true)
                    Text("Want the deep dive? Read the 14-step Strategy Guide")
                        .font(.subheadline).fontWeight(.medium)
                        .foregroundStyle(.mintDark)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.mintDark.opacity(0.8))
                        .accessibilityHidden(true)
                }
                .padding(12)
                .cardStyle(borderColor: Color.mint.opacity(0.3))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Card 3: Direct Actions

    @ViewBuilder
    private var getStartedCard: some View {
        VStack(spacing: 20) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.mint.opacity(0.18))
                        .frame(width: 60, height: 60)
                    Image(systemName: "leaf.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.mintDark)
                }
                .accessibilityHidden(true)

                Text("Start your portfolio")
                    .font(.title2).fontWeight(.bold)
                    .foregroundStyle(.textPrimary)
                    .multilineTextAlignment(.center)
                    .sectionHeading()
                    .accessibilityFocused($isStepTitleFocused)

                Text("Create your first fund, restore a backup, or explore with sample data.")
                    .font(.subheadline)
                    .foregroundStyle(.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }

            VStack(spacing: 12) {
                PortfolioActionCard(
                    title: "Create First Fund",
                    subtitle: "Set up a fund with your target return and DCA rules",
                    systemImage: "plus.circle",
                    isPrimary: true
                ) {
                    trigger(.createFund)
                }

                PortfolioActionCard(
                    title: "Import JSON Backup",
                    subtitle: "Restore a .json backup or folder of fund files",
                    systemImage: "square.and.arrow.down"
                ) {
                    trigger(.importBackup)
                }

                PortfolioActionCard(
                    title: "Explore Sample Data",
                    subtitle: "Load 5 demo funds with 5 years of simulated history",
                    systemImage: "flask"
                ) {
                    trigger(.exploreSampleData)
                }
            }

            Button {
                trigger(.openStrategyGuide)
            } label: {
                Label("Read the 14-step Strategy Guide", systemImage: "book")
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundStyle(.mintDark)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        }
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

    @ViewBuilder
    private var financialDisclaimerBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Financial Disclaimer")
                    .font(.callout).fontWeight(.semibold)
                    .foregroundStyle(.orange)
                Text("EscapeMint provides tools for tracking and simulating investment strategies. It does not provide financial advice. All investment decisions — including fund selection, strategy configuration, and verification of results — are your responsibility.")
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("By using this app, you accept full responsibility for your investment decisions. The developers and distributors of EscapeMint accept no liability for any financial losses.")
                    .font(.caption).fontWeight(.medium)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.1))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.3), lineWidth: 1) }
        .clipShape(.rect(cornerRadius: 8))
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
                    .buttonStyle(.plain)
                }

                Spacer()

                Button {
                    dismissWelcome()
                } label: {
                    Text(currentStep == .getStarted ? "Close" : "Skip")
                        .font(.callout)
                        .foregroundStyle(.textMuted)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 12)

                if let next = WelcomeStep(rawValue: currentStep.rawValue + 1) {
                    Button {
                        setStep(next)
                    } label: {
                        Text("Next \u{2192}")
                            .font(.callout).fontWeight(.medium)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.mint)
                } else {
                    Button {
                        dismissWelcome()
                    } label: {
                        Text("Done")
                            .font(.callout).fontWeight(.medium)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.mint)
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
        introCompleted = true
        isPresented = false
    }

    private func trigger(_ action: WelcomeAction) {
        introCompleted = true
        onAction?(action)
        isPresented = false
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

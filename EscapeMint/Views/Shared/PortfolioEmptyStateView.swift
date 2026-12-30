import SwiftUI

/// Action card button used across the Welcome launchpad and unified empty states.
struct PortfolioActionCard: View {
    let title: String
    let subtitle: String
    let systemImage: String
    var isPrimary: Bool = false
    var isLoading: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(isPrimary ? Color.onAccentFill.opacity(0.2) : Color.mint.opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: systemImage)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isPrimary ? .onAccentFill : .mint)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundStyle(isPrimary ? .onAccentFill : .textPrimary)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(isPrimary ? .onAccentFill : .textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(isPrimary ? .onAccentFill : .mint)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isPrimary ? .onAccentFill : .textMuted)
                        .accessibilityHidden(true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isPrimary ? Color.accentFill : Color.bgCard)
            .clipShape(.rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isPrimary ? Color.clear : Color.controlBorder, lineWidth: 1)
            }
            .shadow(
                color: isPrimary ? Color.accentFill.opacity(0.22) : Color.clear,
                radius: isPrimary ? 8 : 0,
                y: isPrimary ? 2 : 0
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 12))
        .disabled(isLoading)
    }
}

/// Shared empty state used by DashboardView, PlatformsView, and WelcomeFlowView so users can create a fund,
/// import a .json backup or fund folder, load sample data, or open the 14-step Strategy Guide.
struct PortfolioEmptyStateView: View {
    var isImporting: Bool = false
    var isLoadingSampleData: Bool = false
    var showsFooterDisclaimer: Bool = true
    var usesCompactLayout: Bool = false
    var titleFocus: AccessibilityFocusState<Bool>.Binding? = nil
    let onCreateFund: () -> Void
    let onImport: () -> Void
    let onExploreSampleData: () -> Void
    let onOpenStrategyGuide: () -> Void

    var body: some View {
        let heroCircleSize: CGFloat = usesCompactLayout ? 60 : 64
        let heroIconSize: CGFloat = usesCompactLayout ? 26 : 28

        VStack(spacing: usesCompactLayout ? 20 : 24) {
            // Centered Hero Header
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.mint.opacity(0.18))
                        .frame(width: heroCircleSize, height: heroCircleSize)
                    Image(systemName: "leaf.fill")
                        .font(.system(size: heroIconSize, weight: .semibold))
                        .foregroundStyle(.mint)
                }
                .accessibilityHidden(true)
                .padding(.bottom, usesCompactLayout ? 0 : 4)

                heroTitle

                Text("Create your first fund, restore a backup, or explore with sample data.")
                    .font(.subheadline)
                    .foregroundStyle(.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, usesCompactLayout ? 0 : 12)

            // Action Cards Stack
            VStack(spacing: 12) {
                PortfolioActionCard(
                    title: "Create First Fund",
                    subtitle: "Set up a fund with your target return and DCA rules",
                    systemImage: "plus.circle",
                    isPrimary: true,
                    action: onCreateFund
                )
                .disabled(isLoadingSampleData)

                PortfolioActionCard(
                    title: "Import Backup or Folder",
                    subtitle: "Restore a .json backup or folder of fund files",
                    systemImage: "square.and.arrow.down",
                    isLoading: isImporting,
                    action: onImport
                )
                .disabled(isLoadingSampleData)

                PortfolioActionCard(
                    title: isLoadingSampleData ? "Loading Sample Data…" : "Explore Sample Data",
                    subtitle: isLoadingSampleData
                        ? "Creating 5 demo funds with 5 years of simulated history"
                        : "Load 5 demo funds with 5 years of simulated history",
                    systemImage: "flask",
                    isLoading: isLoadingSampleData,
                    action: onExploreSampleData
                )
            }
            .frame(maxWidth: usesCompactLayout ? .infinity : 460)

            // Strategy Guide Link & Optional Disclaimer
            VStack(spacing: 10) {
                Button(action: onOpenStrategyGuide) {
                    Label("Read the 14-step Strategy Guide", systemImage: "book")
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundStyle(.mint)
                        .padding(.vertical, 6)
                        .padding(.horizontal, usesCompactLayout ? 0 : 12)
                }
                .buttonStyle(.accessiblePlain)
                .disabled(isLoadingSampleData)

                if showsFooterDisclaimer {
                    Text("Not financial advice. Use at your own risk.")
                        .font(.caption2)
                        .foregroundStyle(.textMuted)
                }
            }
            .padding(.top, usesCompactLayout ? 0 : 4)
        }
        .padding(.vertical, usesCompactLayout ? 0 : 24)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var heroTitle: some View {
        let title = Text("Start your portfolio")
            .font(.title2).fontWeight(.bold)
            .foregroundStyle(.textPrimary)
            .multilineTextAlignment(.center)
            .sectionHeading()

        if let titleFocus {
            title.accessibilityFocused(titleFocus)
        } else {
            title
        }
    }
}

/// Shared two-paragraph financial disclaimer banner used by WelcomeFlowView and IntroGuideView.
struct FinancialDisclaimerBanner: View {
    static let title = "Financial Disclaimer"
    static let summary = "EscapeMint provides tools for tracking and simulating investment strategies. It does not provide financial advice. All investment decisions — including fund selection, strategy configuration, and verification of results — are your responsibility."
    static let liabilityNotice = "By using this app, you accept full responsibility for your investment decisions. The developers and distributors of EscapeMint accept no liability for any financial losses."

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.warningText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.title)
                    .font(.callout).fontWeight(.semibold)
                    .foregroundStyle(.warningText)
                Text(Self.summary)
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Self.liabilityNotice)
                    .font(.caption).fontWeight(.medium)
                    .foregroundStyle(.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Color.warningText.opacity(0.1))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(Color.warningText.opacity(0.35), lineWidth: 1) }
        .clipShape(.rect(cornerRadius: 8))
    }
}

#if DEBUG
#Preview("Portfolio Empty State") {
    ScrollView {
        PortfolioEmptyStateView(
            onCreateFund: {},
            onImport: {},
            onExploreSampleData: {},
            onOpenStrategyGuide: {}
        )
        .padding()
    }
    .background(Color.bg)
}

#Preview("Portfolio Empty State — Compact") {
    ScrollView {
        PortfolioEmptyStateView(
            showsFooterDisclaimer: false,
            usesCompactLayout: true,
            onCreateFund: {},
            onImport: {},
            onExploreSampleData: {},
            onOpenStrategyGuide: {}
        )
        .padding()
    }
    .background(Color.bg)
}

#Preview("Portfolio Empty State — Dark") {
    ScrollView {
        PortfolioEmptyStateView(
            onCreateFund: {},
            onImport: {},
            onExploreSampleData: {},
            onOpenStrategyGuide: {}
        )
        .padding()
    }
    .background(Color.bg)
    .preferredColorScheme(.dark)
}

#Preview("Financial Disclaimer Banner") {
    FinancialDisclaimerBanner()
        .padding()
        .background(Color.bg)
}
#endif

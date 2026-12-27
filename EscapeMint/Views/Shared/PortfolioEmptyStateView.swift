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
        .buttonStyle(.plain)
        .disabled(isLoading)
    }
}

/// Shared empty state used by DashboardView and PlatformsView so users can create a fund,
/// import a .json backup or fund folder, load sample data, or open the 14-step Strategy Guide.
struct PortfolioEmptyStateView: View {
    var isImporting: Bool = false
    var isLoadingSampleData: Bool = false
    let onCreateFund: () -> Void
    let onImport: () -> Void
    let onExploreSampleData: () -> Void
    let onOpenStrategyGuide: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            // Centered Hero Header
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.mint.opacity(0.18))
                        .frame(width: 64, height: 64)
                    Image(systemName: "leaf.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.mint)
                }
                .accessibilityHidden(true)
                .padding(.bottom, 4)

                Text("Start your portfolio")
                    .font(.title2).fontWeight(.bold)
                    .foregroundStyle(.textPrimary)
                    .multilineTextAlignment(.center)
                    .sectionHeading()

                Text("Create your first fund, restore a backup, or explore with sample data.")
                    .font(.subheadline)
                    .foregroundStyle(.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 12)

            // Action Cards Stack
            VStack(spacing: 12) {
                PortfolioActionCard(
                    title: "Create First Fund",
                    subtitle: "Set up a fund with your target return and DCA rules",
                    systemImage: "plus.circle",
                    isPrimary: true,
                    action: onCreateFund
                )

                PortfolioActionCard(
                    title: "Import Backup or Folder",
                    subtitle: "Restore a .json backup or folder of fund files",
                    systemImage: "square.and.arrow.down",
                    isLoading: isImporting,
                    action: onImport
                )

                PortfolioActionCard(
                    title: "Explore Sample Data",
                    subtitle: "Load 5 demo funds with 5 years of simulated history",
                    systemImage: "flask",
                    isLoading: isLoadingSampleData,
                    action: onExploreSampleData
                )
            }
            .frame(maxWidth: 460)

            // Strategy Guide Link & Disclaimer
            VStack(spacing: 10) {
                Button(action: onOpenStrategyGuide) {
                    Label("Read the 14-step Strategy Guide", systemImage: "book")
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundStyle(.mint)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 12)
                }
                .buttonStyle(.plain)

                Text("Not financial advice. Use at your own risk.")
                    .font(.caption2)
                    .foregroundStyle(.textMuted)
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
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
#endif

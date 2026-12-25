import SwiftUI

struct MetricCard: View {
    let label: String
    let value: String
    var sub: String? = nil
    var color: Color? = nil
    var tooltip: String? = nil
    var trend: MetricTrend = .neutral
    @State private var showTooltip = false

    private var hasTooltip: Bool {
        guard let tooltip else { return false }
        return !tooltip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var accessibilityLabelText: String {
        let trendSuffix = trend.accessibilityWord.map { ", \($0)" } ?? ""
        let subSuffix = sub.map { ", \($0)" } ?? ""
        return "\(label): \(value)\(trendSuffix)\(subSuffix)"
    }

    var accessibilityHintText: String {
        hasTooltip ? (tooltip ?? "") : ""
    }

    private var identifier: String {
        "metric-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))"
    }

    @ViewBuilder
    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(label).font(.caption2).foregroundColor(.textSecondary)
                    .lineLimit(1)
                if hasTooltip {
                    Spacer(minLength: 2)
                    Image(systemName: "info.circle")
                        .font(.caption2)
                        .foregroundColor(.textMuted)
                        .accessibilityHidden(true)
                }
            }
            HStack(spacing: 3) {
                if let symbolName = trend.symbolName {
                    Image(systemName: symbolName)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(color ?? .textPrimary)
                        .accessibilityHidden(true)
                }
                Text(value).font(.callout).fontWeight(.bold).foregroundColor(color ?? .textPrimary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            if let sub { Text(sub).font(.caption2).foregroundColor(.textSecondary) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    var body: some View {
        if hasTooltip, let tooltip {
            Button {
                showTooltip = true
            } label: {
                cardContent
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .help(tooltip)
            .popover(isPresented: $showTooltip) {
                Text(tooltip)
                    .font(.callout)
                    .foregroundColor(.textPrimary)
                    .padding()
                    .frame(maxWidth: 300)
            }
            #else
            .popover(isPresented: $showTooltip) {
                Text(tooltip)
                    .font(.callout)
                    .foregroundColor(.textPrimary)
                    .padding()
                    .frame(maxWidth: 300)
                    .presentationCompactAdaptation(.popover)
            }
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabelText)
            .accessibilityHint(accessibilityHintText)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(identifier)
        } else {
            cardContent
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabelText)
                .accessibilityIdentifier(identifier)
        }
    }
}

#if DEBUG
#Preview("MetricCard") {
    HStack {
        MetricCard(label: "Total Value", value: "$12,480", sub: "+$1,240", tooltip: "Current market value of all positions")
        MetricCard(label: "Liquid APY", value: "24.8%", color: .mint, trend: .gain)
        MetricCard(label: "Drawdown", value: "-8.2%", color: .red, trend: .loss)
    }
    .padding()
    .background(Color.bg)
}

#Preview("MetricCard — Dark") {
    HStack {
        MetricCard(label: "Total Value", value: "$12,480", sub: "+$1,240")
        MetricCard(label: "Liquid APY", value: "24.8%", color: .mint, trend: .gain)
    }
    .padding()
    .background(Color.bg)
    .preferredColorScheme(.dark)
}

#Preview("MetricCard — XXL Type") {
    MetricCard(label: "Total Value", value: "$12,480", sub: "+$1,240")
        .padding()
        .background(Color.bg)
        .environment(\.dynamicTypeSize, .accessibility3)
}
#endif

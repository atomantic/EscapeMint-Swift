import SwiftUI

// MARK: - Shared Metric Accessibility & Surface Helpers

enum MetricAccessibility {
    /// VoiceOver announces gain/loss direction so it isn't conveyed by color alone.
    /// When the value is colored `.mint` (gain) or `.red` (loss), append a spoken
    /// direction derived from the leading `"-"` in the value string. Callers that
    /// want explicit wording can pass `explicitDirection`.
    static func directionSuffix(
        value: String,
        color: Color?,
        explicitDirection: String? = nil
    ) -> String {
        if let explicitDirection { return ", \(explicitDirection)" }
        guard color == .mint || color == .red else { return "" }
        return value.trimmingCharacters(in: .whitespaces).hasPrefix("-") ? ", loss" : ", gain"
    }

    static func identifier(for label: String) -> String {
        "metric-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))"
    }
}

extension View {
    /// Shared card chrome for metric/stat components (`MetricCard` and `StatBox`).
    /// Uses default `.cardStyle()` (12pt radius, `.cardBorder`) when `showCard` is
    /// true and preserves a borderless inline layout when `showCard` is false.
    @ViewBuilder
    func metricCardSurface(showCard: Bool = true, padding: CGFloat = 10) -> some View {
        if showCard {
            self
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(padding)
                .cardStyle()
        } else {
            self
        }
    }
}

// MARK: - Metric Card

struct MetricCard: View {
    let label: String
    let value: String
    var sub: String? = nil
    var color: Color? = nil
    var tooltip: String? = nil
    var trend: MetricTrend = .neutral
    var accessibilityDirection: String? = nil
    @State private var showTooltip = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var hasTooltip: Bool {
        guard let tooltip else { return false }
        return !tooltip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var accessibilityLabelText: String {
        let trendSuffix: String
        if let accessibilityDirection {
            trendSuffix = ", \(accessibilityDirection)"
        } else if let word = trend.accessibilityWord {
            trendSuffix = ", \(word)"
        } else {
            trendSuffix = ""
        }
        let subSuffix = sub.map { ", \($0)" } ?? ""
        return "\(label): \(value)\(trendSuffix)\(subSuffix)"
    }

    var accessibilityHintText: String {
        hasTooltip ? (tooltip ?? "") : ""
    }

    private var identifier: String {
        MetricAccessibility.identifier(for: label)
    }

    @ViewBuilder
    private var cardContent: some View {
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: isAccessibility ? 4 : 2) {
            HStack(alignment: .top, spacing: 4) {
                Text(label).font(.caption2).foregroundStyle(.textSecondary)
                    .lineLimit(isAccessibility ? nil : 1)
                    .minimumScaleFactor(isAccessibility ? 1.0 : 0.85)
                    .fixedSize(horizontal: false, vertical: isAccessibility)
                if hasTooltip {
                    Spacer(minLength: 2)
                    Image(systemName: "info.circle")
                        .font(.caption2)
                        .foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                }
            }
            HStack(spacing: 3) {
                if let symbolName = trend.symbolName {
                    Image(systemName: symbolName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(color ?? .textPrimary)
                        .accessibilityHidden(true)
                }
                Text(value).font(.callout).fontWeight(.bold).foregroundStyle(color ?? .textPrimary)
                    .monospacedDigit()
                    .lineLimit(isAccessibility ? nil : 1)
                    .minimumScaleFactor(isAccessibility ? 1.0 : 0.65)
                    .fixedSize(horizontal: false, vertical: isAccessibility)
            }
            if let sub {
                Text(sub).font(.caption2).foregroundStyle(.textSecondary)
                    .lineLimit(isAccessibility ? nil : 1)
                    .minimumScaleFactor(isAccessibility ? 1.0 : 0.8)
                    .fixedSize(horizontal: false, vertical: isAccessibility)
            }
        }
        .metricCardSurface(showCard: true, padding: 8)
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
                    .foregroundStyle(.textPrimary)
                    .padding()
                    .frame(maxWidth: 300)
            }
            #else
            .popover(isPresented: $showTooltip) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(label)
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundStyle(.textPrimary)
                    Text(tooltip)
                        .font(.callout)
                        .foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 300, alignment: .leading)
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

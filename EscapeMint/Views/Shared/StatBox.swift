import SwiftUI

// MARK: - Stat Box

struct StatBox: View {
    let label: String
    let value: String
    var color: Color = .textPrimary
    var showCard: Bool = true
    var trend: MetricTrend = .neutral

    /// Optional explicit VoiceOver direction override. When omitted, spoken
    /// direction comes strictly from `trend` (never inferred from `color`).
    var accessibilityDirection: String? = nil

    var directionSuffix: String {
        if let accessibilityDirection { return ", \(accessibilityDirection)" }
        if let word = trend.accessibilityWord { return ", \(word)" }
        return ""
    }

    var accessibilityValueText: String {
        "\(value)\(directionSuffix)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundColor(.textMuted)
            HStack(spacing: 3) {
                if let symbolName = trend.symbolName {
                    Image(systemName: symbolName)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(color)
                        .accessibilityHidden(true)
                }
                Text(value).font(.callout).fontWeight(.semibold).foregroundColor(color)
            }
        }
        .frame(maxWidth: showCard ? .infinity : nil, alignment: .leading)
        .padding(showCard ? 10 : 0)
        .background(showCard ? Color.bgCard : .clear)
        .cornerRadius(showCard ? 8 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValueText)
    }
}

#if DEBUG
#Preview("StatBox") {
    HStack {
        StatBox(label: "Size", value: "$1,510")
        StatBox(label: "Realized", value: "+18.4%", color: .mint, trend: .gain)
        StatBox(label: "Liquid", value: "-3.1%", color: .red, trend: .loss)
    }
    .padding()
    .background(Color.bg)
}

#Preview("StatBox — Dark") {
    HStack {
        StatBox(label: "Size", value: "$1,510")
        StatBox(label: "Realized", value: "+18.4%", color: .mint, trend: .gain)
    }
    .padding()
    .background(Color.bg)
    .preferredColorScheme(.dark)
}
#endif

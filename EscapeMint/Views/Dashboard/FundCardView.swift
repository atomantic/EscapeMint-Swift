import SwiftUI

struct FundCardView: View {
    let summary: FundSummary

    var body: some View {
        let fund = summary.fund
        let value = summary.currentValue
        let state = summary.state
        let rec = summary.recommendation
        let features = summary.features
        let realizedAPY = summary.realizedAPY
        let liquidAPY = summary.liquidAPY

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                CategoryBadge(category: fund.config.category, size: 10)
                Text(fund.ticker.uppercased())
                    .font(.headline).foregroundStyle(.textPrimary)
                Text(features.label)
                    .font(.caption2).foregroundStyle(.textMuted)
                if isTestPlatform(fund.platform) {
                    Text("Demo")
                        .font(.caption2).fontWeight(.semibold)
                        .tagBadge(background: Color.mint.opacity(0.18))
                        .foregroundStyle(.mintDark)
                }
                if fund.config.status == .closed {
                    Text("Closed").font(.caption2)
                        .tagBadge(background: .bgInput)
                        .foregroundStyle(.textMuted)
                }
                if summary.fundSharesPct > 0 {
                    Text(formatPercent(summary.fundSharesPct))
                        .font(.caption2).foregroundStyle(.textMuted)
                }
                Spacer()
                if let rec {
                    let isHold = rec.action == .HOLD
                    Text("\(rec.action.rawValue) \(formatCurrency(rec.amount))")
                        .font(.caption2).fontWeight(.semibold)
                        .foregroundStyle(isHold ? .textMuted : .onAccentFill)
                        .actionBadge(background: Color.backgroundForAction(rec.action))
                }
            }

            HStack(spacing: 12) {
                if fund.config.status == .closed {
                    StatBox(label: "Size", value: formatCurrency(summary.metrics.fundSize), showCard: false)
                    StatBox(label: "Realized $", value: formatCurrencySigned(summary.effectiveRealized),
                            color: Color.gain(summary.effectiveRealized), showCard: false, trend: MetricTrend.forValue(summary.effectiveRealized))
                    StatBox(label: "Realized %", value: formatPercentSigned(summary.effectiveRealizedAPY),
                            color: Color.gain(summary.effectiveRealizedAPY), showCard: false, trend: MetricTrend.forValue(summary.effectiveRealizedAPY))
                } else if summary.isCash {
                    StatBox(label: "Balance", value: formatCurrency(value), showCard: false)
                    StatBox(label: "Interest", value: "+\(formatCurrency(state.cashInterestUsd))",
                            color: .mint, showCard: false, trend: state.cashInterestUsd > 0 ? .inflow : .neutral)
                    StatBox(label: "APY", value: formatPercent(realizedAPY),
                            color: realizedAPY > 0 ? .mint : .textMuted, showCard: false, trend: MetricTrend.forValue(realizedAPY))
                } else {
                    StatBox(label: "Size", value: formatCurrency(summary.metrics.fundSize), showCard: false)
                    StatBox(label: "Value", value: formatCurrency(value), showCard: false)
                    StatBox(label: "Realized %", value: formatPercentSigned(realizedAPY),
                            color: Color.gain(realizedAPY, includingZero: false), showCard: false, trend: MetricTrend.forValue(realizedAPY))
                    StatBox(label: "Liquid %", value: formatPercentSigned(liquidAPY),
                            color: Color.gain(liquidAPY, includingZero: false), showCard: false, trend: MetricTrend.forValue(liquidAPY))
                }
            }

            HStack {
                Text("\(fund.entries.count) entries").font(.caption2).foregroundStyle(.textMuted)
                Spacer()
                if let first = fund.entries.first, let last = fund.entries.last {
                    Text("\(first.date) \u{2192} \(last.date)").font(.caption2).foregroundStyle(.textMuted)
                }
            }
        }
        .padding(12)
        .cardStyle()
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview("FundCardView — Active") {
    FundCardView(summary: PreviewData.stockSummary)
        .padding()
        .background(Color.bg)
        .frame(maxWidth: 360)
}

#Preview("FundCardView — Cash") {
    FundCardView(summary: PreviewData.cashSummary)
        .padding()
        .background(Color.bg)
        .frame(maxWidth: 360)
}

#Preview("FundCardView — Closed (Dark)") {
    FundCardView(summary: PreviewData.closedSummary)
        .padding()
        .background(Color.bg)
        .frame(maxWidth: 360)
        .preferredColorScheme(.dark)
}

#Preview("FundCardView — XXL Type") {
    FundCardView(summary: PreviewData.stockSummary)
        .padding()
        .background(Color.bg)
        .frame(maxWidth: 360)
        .environment(\.dynamicTypeSize, .accessibility2)
}
#endif

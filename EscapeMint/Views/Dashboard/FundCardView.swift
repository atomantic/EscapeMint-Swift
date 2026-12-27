import SwiftUI

struct FundCardView: View {
    let summary: FundSummary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let fund = summary.fund
        let value = summary.currentValue
        let state = summary.state
        let rec = summary.recommendation
        let features = summary.features
        let realizedAPY = summary.realizedAPY
        let liquidAPY = summary.liquidAPY

        VStack(alignment: .leading, spacing: dynamicTypeSize.isAccessibilitySize ? 10 : 6) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        CategoryBadge(category: fund.config.category, size: 10)
                        Text(fund.ticker.uppercased())
                            .font(.headline).foregroundStyle(.textPrimary)
                    }
                    FlowLayout(spacing: 6, lineSpacing: 4, alignment: .leading) {
                        Text(features.label)
                            .font(.caption2).foregroundStyle(.textMuted)
                            .tagBadge(background: .bgInput)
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
                        if let rec {
                            let isHold = rec.action == .HOLD
                            Text("\(rec.action.rawValue) \(formatCurrency(rec.amount))")
                                .font(.caption2).fontWeight(.semibold)
                                .foregroundStyle(isHold ? .textMuted : .onAccentFill)
                                .actionBadge(background: Color.backgroundForAction(rec.action))
                        }
                    }
                }
            } else {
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
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    if fund.config.status == .closed {
                        accessibilityStatRow(label: "Size", value: formatCurrency(summary.metrics.fundSize))
                        Divider().background(Color.bgInput)
                        accessibilityStatRow(
                            label: "Realized $",
                            value: formatCurrencySigned(summary.effectiveRealized),
                            color: Color.gain(summary.effectiveRealized),
                            trend: MetricTrend.forValue(summary.effectiveRealized)
                        )
                        Divider().background(Color.bgInput)
                        accessibilityStatRow(
                            label: "Realized %",
                            value: formatPercentSigned(summary.effectiveRealizedAPY),
                            color: Color.gain(summary.effectiveRealizedAPY),
                            trend: MetricTrend.forValue(summary.effectiveRealizedAPY)
                        )
                    } else if summary.isCash {
                        accessibilityStatRow(label: "Balance", value: formatCurrency(value))
                        Divider().background(Color.bgInput)
                        accessibilityStatRow(
                            label: "Interest",
                            value: "+\(formatCurrency(state.cashInterestUsd))",
                            color: .mint,
                            trend: state.cashInterestUsd > 0 ? .inflow : .neutral
                        )
                        Divider().background(Color.bgInput)
                        accessibilityStatRow(
                            label: "APY",
                            value: formatPercent(realizedAPY),
                            color: realizedAPY > 0 ? .mint : .textMuted,
                            trend: MetricTrend.forValue(realizedAPY)
                        )
                    } else {
                        accessibilityStatRow(label: "Size", value: formatCurrency(summary.metrics.fundSize))
                        Divider().background(Color.bgInput)
                        accessibilityStatRow(label: "Value", value: formatCurrency(value))
                        Divider().background(Color.bgInput)
                        accessibilityStatRow(
                            label: "Realized %",
                            value: formatPercentSigned(realizedAPY),
                            color: Color.gain(realizedAPY, includingZero: false),
                            trend: MetricTrend.forValue(realizedAPY)
                        )
                        Divider().background(Color.bgInput)
                        accessibilityStatRow(
                            label: "Liquid %",
                            value: formatPercentSigned(liquidAPY),
                            color: Color.gain(liquidAPY, includingZero: false),
                            trend: MetricTrend.forValue(liquidAPY)
                        )
                    }
                }
            } else {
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
            }

            AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, horizontalSpacing: 8, verticalSpacing: 2) {
                Text("\(fund.entries.count) entries").font(.caption2).foregroundStyle(.textMuted)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer()
                }
                if let first = fund.entries.first, let last = fund.entries.last {
                    Text("\(first.date) \u{2192} \(last.date)").font(.caption2).foregroundStyle(.textMuted)
                }
            }
        }
        .padding(12)
        .cardStyle()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func accessibilityStatRow(
        label: String,
        value: String,
        color: Color = .textPrimary,
        trend: MetricTrend = .neutral
    ) -> some View {
        let directionSuffix = trend.accessibilityWord.map { ", \($0)" } ?? ""
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .font(.caption2).foregroundStyle(.textMuted)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                statValueView(value: value, color: color, trend: trend)
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption2).foregroundStyle(.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                statValueView(value: value, color: color, trend: trend)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(value)\(directionSuffix)")
    }

    private func statValueView(value: String, color: Color, trend: MetricTrend) -> some View {
        HStack(spacing: 3) {
            if let symbolName = trend.symbolName {
                Image(systemName: symbolName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
            }
            Text(value)
                .font(.callout).fontWeight(.semibold).foregroundStyle(color)
                .monospacedDigit()
        }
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
        .frame(maxWidth: 390)
        .environment(\.dynamicTypeSize, .accessibility3)
        .preferredColorScheme(.dark)
}
#endif

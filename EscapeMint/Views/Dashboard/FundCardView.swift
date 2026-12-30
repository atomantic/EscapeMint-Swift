import SwiftUI

struct FundCardView: View {
    struct CardStat: Equatable {
        let label: String
        let value: String
        var color: Color = .textPrimary
        var trend: MetricTrend = .neutral
    }

    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true
    let summary: FundSummary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func stats(for summary: FundSummary) -> [CardStat] {
        if summary.fund.config.status == .closed {
            return [
                CardStat(label: "Size", value: formatCurrency(summary.metrics.fundSize)),
                CardStat(
                    label: "Realized $",
                    value: formatCurrencySigned(summary.effectiveRealized),
                    color: Color.gain(summary.effectiveRealized),
                    trend: MetricTrend.forValue(summary.effectiveRealized)
                ),
                CardStat(
                    label: "Realized %",
                    value: formatPercentSigned(summary.effectiveRealizedAPY),
                    color: Color.gain(summary.effectiveRealizedAPY),
                    trend: MetricTrend.forValue(summary.effectiveRealizedAPY)
                ),
            ]
        } else if summary.isCash {
            return [
                CardStat(label: "Balance", value: formatCurrency(summary.currentValue)),
                CardStat(
                    label: "Interest",
                    value: "+\(formatCurrency(summary.state.cashInterestUsd))",
                    color: .mint,
                    trend: summary.state.cashInterestUsd > 0 ? .inflow : .neutral
                ),
                CardStat(
                    label: "APY",
                    value: formatPercent(summary.realizedAPY),
                    color: summary.realizedAPY > 0 ? .mint : .textMuted,
                    trend: MetricTrend.forValue(summary.realizedAPY)
                ),
            ]
        } else {
            return [
                CardStat(label: "Size", value: formatCurrency(summary.metrics.fundSize)),
                CardStat(label: "Value", value: formatCurrency(summary.currentValue)),
                CardStat(
                    label: "Realized %",
                    value: formatPercentSigned(summary.realizedAPY),
                    color: Color.gain(summary.realizedAPY, includingZero: false),
                    trend: MetricTrend.forValue(summary.realizedAPY)
                ),
                CardStat(
                    label: "Liquid %",
                    value: formatPercentSigned(summary.liquidAPY),
                    color: Color.gain(summary.liquidAPY, includingZero: false),
                    trend: MetricTrend.forValue(summary.liquidAPY)
                ),
            ]
        }
    }

    var body: some View {
        let fund = summary.fund
        let stats = Self.stats(for: summary)

        VStack(alignment: .leading, spacing: dynamicTypeSize.isAccessibilitySize ? 10 : 6) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        tickerHeader
                    }
                    FlowLayout(spacing: 6, lineSpacing: 4, alignment: .leading) {
                        Text(summary.features.label)
                            .font(.caption2).foregroundStyle(.textMuted)
                            .tagBadge(background: .bgInput)
                        statusBadges
                        actionBadge
                    }
                }
            } else {
                HStack {
                    tickerHeader
                    Text(summary.features.label)
                        .font(.caption2).foregroundStyle(.textMuted)
                    statusBadges
                    Spacer()
                    actionBadge
                }
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(stats.enumerated()), id: \.offset) { index, stat in
                        if index > 0 {
                            Divider().background(Color.bgInput)
                        }
                        accessibilityStatRow(
                            label: stat.label,
                            value: stat.value,
                            color: stat.color,
                            trend: stat.trend
                        )
                    }
                }
            } else {
                HStack(spacing: 12) {
                    ForEach(stats, id: \.label) { stat in
                        StatBox(
                            label: stat.label,
                            value: stat.value,
                            color: stat.color,
                            showCard: false,
                            trend: stat.trend
                        )
                        #if os(macOS)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #endif
                    }
                }
            }

            if showInstruments, fund.config.status != .closed {
                if fund.config.fund_type != .derivatives, fund.entries.count >= 2 {
                    AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, horizontalSpacing: 12, verticalSpacing: 4) {
                        Text("\(summary.isCash ? "Balance" : "Value") · last \(min(24, fund.entries.count)) entries")
                            .font(.caption2).foregroundStyle(.textSecondary)
                            .accessibilityHidden(true)
                        EntryTrace(entries: fund.entries, isCash: summary.isCash).frame(minWidth: 48)
                    }
                }
                if let interval = ReviewInterval(fund: fund, today: todayString()) {
                    ReviewMeter(interval: interval, due: summary.isDueForAction)
                }
            }

            #if os(macOS)
            Spacer(minLength: 0)
            #endif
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
    private var tickerHeader: some View {
        CategoryBadge(category: summary.fund.config.category, size: 10)
        Text(summary.fund.ticker.uppercased())
            .font(.headline).foregroundStyle(.textPrimary)
    }

    @ViewBuilder
    private var statusBadges: some View {
        if isTestPlatform(summary.fund.platform) {
            Text("Demo")
                .font(.caption2).fontWeight(.semibold)
                .tagBadge(tone: .mint)
        }
        if summary.fund.config.status == .closed {
            Text("Closed").font(.caption2)
                .tagBadge(background: .bgInput)
                .foregroundStyle(.textMuted)
        }
        if summary.fundSharesPct > 0 {
            Text(formatPercent(summary.fundSharesPct))
                .font(.caption2).foregroundStyle(.textMuted)
        }
    }

    @ViewBuilder
    private var actionBadge: some View {
        if let rec = summary.recommendation {
            let isHold = rec.action == .HOLD
            Text("\(rec.action.rawValue) \(formatCurrency(rec.amount))")
                .font(.caption2).fontWeight(.semibold)
                .foregroundStyle(isHold ? .textMuted : .onAccentFill)
                .actionBadge(background: Color.backgroundForAction(rec.action))
        }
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

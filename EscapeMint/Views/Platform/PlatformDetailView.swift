import SwiftUI

struct PlatformDetailSnapshot {
    let activeSummaries: [FundSummary]
    let closedSummaries: [FundSummary]
    let orderedSummaries: [FundSummary]
    let totalFundSize: Double
    let totalValue: Double
    let totalInvested: Double
    let totalCash: Double
    let totalUnrealized: Double
    let totalRealized: Double
    let totalDividends: Double
    let totalExpenses: Double
    let totalInterest: Double

    var isEmpty: Bool { orderedSummaries.isEmpty }
    var liquidPL: Double { totalUnrealized + totalRealized }
    var liquidPct: Double { totalInvested > 0 ? liquidPL / totalInvested : 0 }

    static func build(from summaries: [FundSummary], platform: String) -> PlatformDetailSnapshot {
        var active: [FundSummary] = []
        var closed: [FundSummary] = []
        // Match web app: fundSize/value/invested/cash only from active funds;
        // realized/unrealized/dividends/expenses/interest from all.
        // In-fund cash (see FundMetrics.cash) so shared platform cash is counted once.
        var totalFundSize = 0.0
        var totalValue = 0.0
        var totalInvested = 0.0
        var totalCash = 0.0
        var totalUnrealized = 0.0
        var totalRealized = 0.0
        var totalDividends = 0.0
        var totalExpenses = 0.0
        var totalInterest = 0.0

        for summary in summaries where summary.fund.platform == platform {
            totalUnrealized += summary.unrealizedGains
            totalRealized += summary.effectiveRealized
            totalDividends += summary.metrics.totalDividends
            totalExpenses += summary.metrics.totalExpenses
            totalInterest += summary.metrics.totalCashInterest

            if summary.fund.config.status == .closed {
                closed.append(summary)
            } else {
                active.append(summary)
                totalFundSize += summary.metrics.fundSize
                totalValue += summary.currentValue
                totalInvested += summary.metrics.startInput
                totalCash += summary.metrics.cash
            }
        }

        active.sort { $0.currentValue > $1.currentValue }
        closed.sort { $0.currentValue > $1.currentValue }

        var ordered: [FundSummary] = []
        ordered.reserveCapacity(active.count + closed.count)
        ordered.append(contentsOf: active)
        ordered.append(contentsOf: closed)

        return PlatformDetailSnapshot(
            activeSummaries: active,
            closedSummaries: closed,
            orderedSummaries: ordered,
            totalFundSize: totalFundSize,
            totalValue: totalValue,
            totalInvested: totalInvested,
            totalCash: totalCash,
            totalUnrealized: totalUnrealized,
            totalRealized: totalRealized,
            totalDividends: totalDividends,
            totalExpenses: totalExpenses,
            totalInterest: totalInterest
        )
    }
}

struct PlatformDetailView: View {
    let platform: String
    private var store: FundDataStore { .shared }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showCreateFund = false
    @State private var cachedSnapshot: PlatformDetailSnapshot? = nil
    @State private var cachedKey: SnapshotKey? = nil

    private struct SnapshotKey: Equatable {
        let revision: Int
        let platform: String
    }

    private var currentKey: SnapshotKey {
        SnapshotKey(revision: store.revision, platform: platform)
    }

    private var currentSnapshot: PlatformDetailSnapshot {
        if cachedKey == currentKey, let cachedSnapshot {
            return cachedSnapshot
        }
        return PlatformDetailSnapshot.build(from: store.summaries, platform: platform)
    }

    var body: some View {
        let snapshot = currentSnapshot
        ScrollView {
            VStack(spacing: 16) {
                #if os(macOS)
                header(snapshot)
                #endif
                if !snapshot.isEmpty {
                    metricsPanel(snapshot)
                    breakdownPanel(snapshot)
                    #if os(macOS)
                    fundsTable(snapshot)
                    #else
                    iosFundsList(snapshot)
                    #endif
                } else {
                    emptyState
                }
            }
            .padding()
        }
        .background(Color.bg, ignoresSafeAreaEdges: .all)
        .navigationTitle(platform.capitalized)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { showCreateFund = true } label: {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(.mint)
            }
            .accessibilityLabel("Add Fund")
        }
        #endif
        .onChange(of: currentKey, initial: true) { _, key in
            cachedSnapshot = PlatformDetailSnapshot.build(from: store.summaries, platform: key.platform)
            cachedKey = key
        }
        .sheet(isPresented: $showCreateFund) {
            CreateFundView(initialPlatform: platform) {}
        }
    }

    // MARK: - Header (macOS)

    @ViewBuilder
    private func header(_ snapshot: PlatformDetailSnapshot) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Button {
                        NotificationCenter.default.postSelectPlatforms()
                    } label: {
                        Text("Platforms").font(.caption).foregroundStyle(.mint)
                    }
                    .buttonStyle(.plain)
                    Text("/").font(.caption).foregroundStyle(.textMuted)
                    Text(platform.capitalized).font(.caption).foregroundStyle(.textPrimary).fontWeight(.medium)
                }
                Text(platform.capitalized)
                    .font(.largeTitle).fontWeight(.bold).foregroundStyle(.textPrimary)
                    .sectionHeading()
                Text("\(snapshot.activeSummaries.count) active \u{2022} \(snapshot.closedSummaries.count) closed")
                    .font(.subheadline).foregroundStyle(.textSecondary)
            }
            Spacer()
            Button { showCreateFund = true } label: {
                Label("Add Fund", systemImage: "plus.circle.fill")
                    .font(.callout).fontWeight(.medium)
            }
            .buttonStyle(.borderedProminent)
            .tint(.mint)
        }
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "building.2")
                .font(.largeTitle).foregroundStyle(.mint)
                .accessibilityHidden(true)
            Text("No funds on \(platform.capitalized)")
                .font(.title2).fontWeight(.semibold).foregroundStyle(.textPrimary)
                .sectionHeading()
            Text("Add a fund to start tracking positions on this platform.")
                .font(.subheadline).foregroundStyle(.textSecondary)
                .multilineTextAlignment(.center)
            Button { showCreateFund = true } label: {
                Label("Add Fund", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.mint)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .padding()
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 12))
    }

    // MARK: - P&L Summary

    @ViewBuilder
    private func metricsPanel(_ snapshot: PlatformDetailSnapshot) -> some View {
        let cols = platformAdaptiveColumns()
        VStack(alignment: .leading, spacing: 8) {
            Text("P&L Summary")
                .font(.headline).foregroundStyle(.textPrimary)
                .sectionHeading()

            LazyVGrid(columns: cols, spacing: 10) {
                StatBox(label: "Total Fund Size", value: formatCurrency(snapshot.totalFundSize))
                StatBox(label: "Current Value", value: formatCurrency(snapshot.totalValue), color: .mint)
                StatBox(label: "Total Invested", value: formatCurrency(snapshot.totalInvested))
                StatBox(label: "Unrealized", value: formatCurrencySigned(snapshot.totalUnrealized), color: Color.gain(snapshot.totalUnrealized), trend: MetricTrend.forValue(snapshot.totalUnrealized))
                StatBox(label: "Realized", value: formatCurrencySigned(snapshot.totalRealized), color: Color.gain(snapshot.totalRealized, includingZero: false), trend: MetricTrend.forValue(snapshot.totalRealized))
                StatBox(label: "Liquid P&L", value: "\(formatCurrencySigned(snapshot.liquidPL)) (\(formatPercentSigned(snapshot.liquidPct)))", color: Color.gain(snapshot.liquidPL), trend: MetricTrend.forValue(snapshot.liquidPL))
            }
        }
        .padding(12)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 12))
    }

    // MARK: - Breakdown

    @ViewBuilder
    private func breakdownPanel(_ snapshot: PlatformDetailSnapshot) -> some View {
        let cols = platformAdaptiveColumns()
        LazyVGrid(columns: cols, spacing: 10) {
            StatBox(label: "Cash", value: formatCurrency(snapshot.totalCash))
            StatBox(label: "Dividends", value: formatCurrency(snapshot.totalDividends), color: snapshot.totalDividends > 0 ? .mint : .textMuted, trend: snapshot.totalDividends > 0 ? .inflow : .neutral)
            StatBox(label: "Expenses", value: formatCurrency(snapshot.totalExpenses), color: snapshot.totalExpenses > 0 ? .red : .textMuted, trend: snapshot.totalExpenses > 0 ? .outflow : .neutral)
            StatBox(label: "Interest", value: formatCurrency(snapshot.totalInterest), color: snapshot.totalInterest > 0 ? .mint : .textMuted, trend: snapshot.totalInterest > 0 ? .inflow : .neutral)
            StatBox(label: "Funds", value: "\(snapshot.activeSummaries.count) / \(snapshot.closedSummaries.count)")
        }
    }

    // MARK: - macOS Funds Table

    @ViewBuilder
    private func fundsTable(_ snapshot: PlatformDetailSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Funds")
                .font(.headline).foregroundStyle(.textPrimary)
                .sectionHeading()

            ScrollView(.horizontal, showsIndicators: true) {
            VStack(spacing: 0) {
                Grid(horizontalSpacing: 8) {
                    GridRow {
                        Text("Fund").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Type").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Size").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Value").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Invested").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Unrealized").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Realized").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("R.APY").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("L.APY").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Entries").frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .font(.caption2).fontWeight(.semibold)
                .foregroundStyle(.textMuted)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.bgInput.opacity(0.5))
                .accessibilityHidden(true)

                ForEach(snapshot.orderedSummaries, id: \.fund.id) { s in
                    Button {
                        NotificationCenter.default.postSelectFund(id: s.fund.id)
                    } label: {
                        Grid(horizontalSpacing: 8) {
                            GridRow {
                                HStack(spacing: 4) {
                                    CategoryBadge(category: s.fund.config.category, size: 9)
                                    Text(s.fund.ticker.uppercased()).fontWeight(.medium)
                                    if s.fund.config.status == .closed {
                                        Text("Closed").font(.caption2).foregroundStyle(.textMuted)
                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                            .background(Color.bgInput, in: .rect(cornerRadius: 3))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(s.features.label).foregroundStyle(.textMuted)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(formatCurrency(s.metrics.fundSize))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(formatCurrency(s.currentValue))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(formatCurrency(s.metrics.startInput))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                trendTableCell(
                                    value: formatCurrencySigned(s.unrealizedGains),
                                    color: Color.gain(s.unrealizedGains),
                                    trend: MetricTrend.forValue(s.unrealizedGains)
                                )
                                trendTableCell(
                                    value: formatCurrencySigned(s.effectiveRealized),
                                    color: Color.gain(s.effectiveRealized, includingZero: false),
                                    trend: MetricTrend.forValue(s.effectiveRealized)
                                )
                                trendTableCell(
                                    value: formatPercentSigned(s.effectiveRealizedAPY),
                                    color: Color.gain(s.effectiveRealizedAPY, includingZero: false),
                                    trend: MetricTrend.forValue(s.effectiveRealizedAPY)
                                )
                                trendTableCell(
                                    value: formatPercentSigned(s.effectiveLiquidAPY),
                                    color: Color.gain(s.effectiveLiquidAPY, includingZero: false),
                                    trend: MetricTrend.forValue(s.effectiveLiquidAPY)
                                )
                                Text("\(s.fund.entries.count)").foregroundStyle(.textMuted)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.textPrimary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.bgCard)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        #if os(macOS)
                        if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                        #endif
                    }
                    .accessibleTableRow(columns: platformFundRowColumns(s), isButton: true)

                    Divider().background(Color.bgInput)
                }
            }
            .frame(minWidth: 960, alignment: .leading)
            }
            .clipShape(.rect(cornerRadius: 8))
        }
    }

    private func platformFundRowColumns(_ s: FundSummary) -> [AccessibleTableColumn] {
        var columns: [AccessibleTableColumn] = [
            AccessibleTableColumn("Fund", value: s.fund.ticker.uppercased())
        ]
        if s.fund.config.status == .closed {
            columns.append(AccessibleTableColumn("Status", value: "Closed"))
        }
        columns.append(contentsOf: [
            AccessibleTableColumn("Type", value: s.features.label),
            AccessibleTableColumn("Size", value: formatCurrency(s.metrics.fundSize)),
            AccessibleTableColumn("Value", value: formatCurrency(s.currentValue)),
            AccessibleTableColumn("Invested", value: formatCurrency(s.metrics.startInput)),
            .signed("Unrealized", formattedValue: formatCurrency(s.unrealizedGains), numericValue: s.unrealizedGains),
            .signed("Realized", formattedValue: formatCurrency(s.effectiveRealized), numericValue: s.effectiveRealized),
            .signed("Realized APY", formattedValue: formatPercent(s.effectiveRealizedAPY), numericValue: s.effectiveRealizedAPY),
            .signed("Liquid APY", formattedValue: formatPercent(s.effectiveLiquidAPY), numericValue: s.effectiveLiquidAPY),
            AccessibleTableColumn("Entries", value: "\(s.fund.entries.count)")
        ])
        return columns
    }

    // MARK: - iOS Funds List (card-based)

    @ViewBuilder
    private func iosFundsList(_ snapshot: PlatformDetailSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Funds")
                .font(.headline).foregroundStyle(.textPrimary)
                .sectionHeading()

            ForEach(snapshot.orderedSummaries, id: \.fund.id) { s in
                NavigationLink(destination: FundDetailView(fundId: s.fund.id)) {
                    VStack(spacing: 6) {
                        HStack {
                            CategoryBadge(category: s.fund.config.category, size: 10)
                            Text(s.fund.ticker.uppercased())
                                .font(.callout).fontWeight(.semibold).foregroundStyle(.textPrimary)
                            Text(s.features.label)
                                .font(.caption2).foregroundStyle(.textMuted)
                            if s.fund.config.status == .closed {
                                Text("Closed").font(.caption2)
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Color.bgInput, in: .rect(cornerRadius: 3))
                                    .foregroundStyle(.textMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2).foregroundStyle(.textMuted)
                                .accessibilityHidden(true)
                        }

                        let miniStatColumns = dynamicTypeSize.isAccessibilitySize
                            ? [GridItem(.flexible())]
                            : [GridItem(.flexible()), GridItem(.flexible())]
                        LazyVGrid(columns: miniStatColumns, spacing: 4) {
                            fundMiniStat("Value", formatCurrency(s.currentValue))
                            fundMiniStat("Unrealized", formatCurrencySigned(s.unrealizedGains),
                                         color: Color.gain(s.unrealizedGains),
                                         trend: MetricTrend.forValue(s.unrealizedGains))
                            fundMiniStat("Realized", formatCurrencySigned(s.effectiveRealized),
                                         color: Color.gain(s.effectiveRealized, includingZero: false),
                                         trend: MetricTrend.forValue(s.effectiveRealized))
                            fundMiniStat("L.APY", formatPercentSigned(s.effectiveLiquidAPY),
                                         color: Color.gain(s.effectiveLiquidAPY, includingZero: false),
                                         trend: MetricTrend.forValue(s.effectiveLiquidAPY),
                                         accessibilityLabel: "Liquid APY")
                        }
                    }
                    .padding(12)
                    .background(Color.bgCard)
                    .clipShape(.rect(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func trendTableCell(value: String, color: Color, trend: MetricTrend) -> some View {
        let suffix = trend.accessibilityWord.map { ", \($0)" } ?? ""
        HStack(spacing: 2) {
            if let symbolName = trend.symbolName {
                Image(systemName: symbolName)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(value)
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value)\(suffix)")
    }

    @ViewBuilder
    private func fundMiniStat(_ label: String, _ value: String, color: Color = .textPrimary, trend: MetricTrend = .neutral, accessibilityLabel: String? = nil) -> some View {
        let suffix = trend.accessibilityWord.map { ", \($0)" } ?? ""
        VStack(spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.textMuted)
            HStack(spacing: 2) {
                if let symbolName = trend.symbolName {
                    Image(systemName: symbolName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                }
                Text(value).font(.caption).fontWeight(.medium).foregroundStyle(color)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel ?? label)
        .accessibilityValue("\(value)\(suffix)")
    }

    private func platformAdaptiveColumns() -> [GridItem] {
        #if os(macOS)
        [GridItem(.adaptive(minimum: 140), spacing: 10)]
        #else
        [GridItem(.adaptive(minimum: 130), spacing: 10)]
        #endif
    }

}

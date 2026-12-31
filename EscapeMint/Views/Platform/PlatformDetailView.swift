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
    var activeFundCount: Int { activeSummaries.count }
    var totalFundCount: Int { orderedSummaries.count }
    var fundsSummaryText: String { "\(activeFundCount) active / \(totalFundCount) total" }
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
    nonisolated static let fundTableHeaders: [String] = [
        "Fund",
        "Type",
        "Size",
        "Value",
        "Invested",
        "Unrealized",
        "Realized",
        "Realized APY",
        "Liquid APY",
        "Entries",
    ]
    nonisolated static let fundTableMinWidth: CGFloat = 1020
    nonisolated static let realizedAPYColumnMinWidth: CGFloat = 90
    nonisolated static let liquidAPYColumnMinWidth: CGFloat = 85

    nonisolated static func scaledTableWidth(_ baseWidth: CGFloat, scaleMetric: CGFloat) -> CGFloat {
        guard scaleMetric.isFinite else { return baseWidth }
        let scale = max(1, scaleMetric / 100)
        return (baseWidth * scale).rounded()
    }

    let platform: String
    private var store: FundDataStore { .shared }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var tableScaleMetric: CGFloat = 100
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
            CreateFundView(initialPlatform: platform) { fundId in
                notifyFundCreated(id: fundId)
            }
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
                    .buttonStyle(.accessiblePlain(alignment: .leading))
                    Text("/").font(.caption).foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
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
            .prominentMintButton()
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
            .prominentMintButton()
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
            StatBox(label: "Expenses", value: formatCurrency(snapshot.totalExpenses), color: snapshot.totalExpenses > 0 ? .destructiveText : .textMuted, trend: snapshot.totalExpenses > 0 ? .outflow : .neutral)
            StatBox(label: "Interest", value: formatCurrency(snapshot.totalInterest), color: snapshot.totalInterest > 0 ? .mint : .textMuted, trend: snapshot.totalInterest > 0 ? .inflow : .neutral)
            StatBox(label: "Funds", value: snapshot.fundsSummaryText)
        }
    }

    // MARK: - macOS Funds Table

    @ViewBuilder
    private func fundsTable(_ snapshot: PlatformDetailSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Funds")
                .font(.headline).foregroundStyle(.textPrimary)
                .sectionHeading()

            PlatformFundsTableView(
                revision: currentKey.revision,
                platform: platform,
                summaries: snapshot.orderedSummaries,
                tableScaleMetric: tableScaleMetric,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                onSelectFund: { NotificationCenter.default.postSelectFund(id: $0) }
            )
            .equatable()
        }
    }

    nonisolated static func platformFundRowColumns(_ s: FundSummary) -> [AccessibleTableColumn] {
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

            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(snapshot.orderedSummaries, id: \.fund.id) { s in
                    NavigationLink(value: PlatformTabDestination.fund(FundDestination(fundId: s.fund.id))) {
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
                                fundMiniStat("Liquid APY", formatPercentSigned(s.effectiveLiquidAPY),
                                             color: Color.gain(s.effectiveLiquidAPY, includingZero: false),
                                             trend: MetricTrend.forValue(s.effectiveLiquidAPY))
                            }
                        }
                        .padding(12)
                        .background(Color.bgCard)
                        .clipShape(.rect(cornerRadius: 10))
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 10))
                }
            }
        }
    }

    @ViewBuilder
    private func fundMiniStat(_ label: String, _ value: String, color: Color = .textPrimary, trend: MetricTrend = .neutral, accessibilityLabel: String? = nil) -> some View {
        let suffix = trend.accessibilityWord.map { ", \($0)" } ?? ""
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        VStack(spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.textMuted)
                .lineLimit(isAccessibility ? nil : 1)
                .minimumScaleFactor(isAccessibility ? 1.0 : 0.85)
                .fixedSize(horizontal: false, vertical: isAccessibility)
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

struct PlatformFundsTableView: View, Equatable {
    let revision: Int
    let platform: String
    let summaries: [FundSummary]
    let tableScaleMetric: CGFloat
    let isAccessibilitySize: Bool
    let onSelectFund: (String) -> Void

    nonisolated static var maxViewportHeight: CGFloat {
        #if os(macOS)
        520
        #else
        440
        #endif
    }

    nonisolated static func viewportHeight(
        rowCount: Int,
        scale: CGFloat = 1,
        maxHeight: CGFloat = maxViewportHeight
    ) -> CGFloat {
        let effectiveScale = scale.isFinite ? max(1, scale) : 1
        let headerHeight = (32 * effectiveScale).rounded()
        let rowHeight = (32 * effectiveScale).rounded()
        let estimatedContentHeight = headerHeight + CGFloat(max(rowCount, 1)) * rowHeight
        return min(estimatedContentHeight, maxHeight)
    }

    nonisolated static func == (lhs: PlatformFundsTableView, rhs: PlatformFundsTableView) -> Bool {
        lhs.revision == rhs.revision
            && lhs.platform == rhs.platform
            && lhs.summaries.count == rhs.summaries.count
            && lhs.tableScaleMetric == rhs.tableScaleMetric
            && lhs.isAccessibilitySize == rhs.isAccessibilitySize
    }

    var body: some View {
        let headerLineLimit: Int? = isAccessibilitySize ? nil : 1
        let realizedAPYMinWidth = PlatformDetailView.scaledTableWidth(
            PlatformDetailView.realizedAPYColumnMinWidth,
            scaleMetric: tableScaleMetric
        )
        let liquidAPYMinWidth = PlatformDetailView.scaledTableWidth(
            PlatformDetailView.liquidAPYColumnMinWidth,
            scaleMetric: tableScaleMetric
        )
        let tableMinWidth = PlatformDetailView.scaledTableWidth(
            PlatformDetailView.fundTableMinWidth,
            scaleMetric: tableScaleMetric
        )
        let scale = tableScaleMetric.isFinite ? max(1, tableScaleMetric / 100) : 1
        let viewportHeight = Self.viewportHeight(rowCount: summaries.count, scale: scale)

        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(summaries, id: \.fund.id) { summary in
                        PlatformFundsRowView(
                            summary: summary,
                            realizedAPYMinWidth: realizedAPYMinWidth,
                            liquidAPYMinWidth: liquidAPYMinWidth,
                            onSelectFund: onSelectFund
                        )
                        .equatable()

                        Divider().background(Color.bgInput)
                    }
                } header: {
                    Grid(horizontalSpacing: 8) {
                        GridRow {
                            ForEach(Array(PlatformDetailView.fundTableHeaders.enumerated()), id: \.offset) { index, header in
                                Text(header)
                                    .lineLimit(headerLineLimit)
                                    .frame(
                                        minWidth: index == 7 ? realizedAPYMinWidth : (index == 8 ? liquidAPYMinWidth : nil),
                                        maxWidth: .infinity,
                                        alignment: index < 2 ? .leading : .trailing
                                    )
                            }
                        }
                    }
                    .font(.caption2).fontWeight(.semibold)
                    .foregroundStyle(.textMuted)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.bgInput.opacity(0.5))
                    .background(Color.bgCard)
                    .accessibilityHidden(true)
                }
            }
            .containerRelativeFrame(.horizontal, alignment: .leading) { length, _ in
                max(length, tableMinWidth)
            }
        }
        .frame(height: viewportHeight)
        .scrollIndicators(.visible)
        .clipShape(.rect(cornerRadius: 8))
    }
}

struct PlatformFundsRowView: View, Equatable {
    let summary: FundSummary
    let realizedAPYMinWidth: CGFloat
    let liquidAPYMinWidth: CGFloat
    let onSelectFund: (String) -> Void

    nonisolated static func == (lhs: PlatformFundsRowView, rhs: PlatformFundsRowView) -> Bool {
        lhs.summary.fund.id == rhs.summary.fund.id
            && lhs.summary.fund.ticker == rhs.summary.fund.ticker
            && lhs.summary.fund.config.category == rhs.summary.fund.config.category
            && lhs.summary.fund.config.status == rhs.summary.fund.config.status
            && lhs.summary.features.label == rhs.summary.features.label
            && lhs.summary.metrics.fundSize == rhs.summary.metrics.fundSize
            && lhs.summary.currentValue == rhs.summary.currentValue
            && lhs.summary.metrics.startInput == rhs.summary.metrics.startInput
            && lhs.summary.unrealizedGains == rhs.summary.unrealizedGains
            && lhs.summary.effectiveRealized == rhs.summary.effectiveRealized
            && lhs.summary.effectiveRealizedAPY == rhs.summary.effectiveRealizedAPY
            && lhs.summary.effectiveLiquidAPY == rhs.summary.effectiveLiquidAPY
            && lhs.summary.fund.entries.count == rhs.summary.fund.entries.count
            && lhs.realizedAPYMinWidth == rhs.realizedAPYMinWidth
            && lhs.liquidAPYMinWidth == rhs.liquidAPYMinWidth
    }

    var body: some View {
        Button {
            onSelectFund(summary.fund.id)
        } label: {
            Grid(horizontalSpacing: 8) {
                GridRow {
                    HStack(spacing: 4) {
                        CategoryBadge(category: summary.fund.config.category, size: 9)
                        Text(summary.fund.ticker.uppercased()).fontWeight(.medium)
                        if summary.fund.config.status == .closed {
                            Text("Closed").font(.caption2).foregroundStyle(.textMuted)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Color.bgInput, in: .rect(cornerRadius: 3))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(summary.features.label).foregroundStyle(.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(formatCurrency(summary.metrics.fundSize))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Text(formatCurrency(summary.currentValue))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Text(formatCurrency(summary.metrics.startInput))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    TrendTableCell(
                        value: formatCurrencySigned(summary.unrealizedGains),
                        color: Color.gain(summary.unrealizedGains),
                        trend: MetricTrend.forValue(summary.unrealizedGains)
                    )
                    TrendTableCell(
                        value: formatCurrencySigned(summary.effectiveRealized),
                        color: Color.gain(summary.effectiveRealized, includingZero: false),
                        trend: MetricTrend.forValue(summary.effectiveRealized)
                    )
                    TrendTableCell(
                        value: formatPercentSigned(summary.effectiveRealizedAPY),
                        color: Color.gain(summary.effectiveRealizedAPY, includingZero: false),
                        trend: MetricTrend.forValue(summary.effectiveRealizedAPY),
                        minWidth: realizedAPYMinWidth
                    )
                    TrendTableCell(
                        value: formatPercentSigned(summary.effectiveLiquidAPY),
                        color: Color.gain(summary.effectiveLiquidAPY, includingZero: false),
                        trend: MetricTrend.forValue(summary.effectiveLiquidAPY),
                        minWidth: liquidAPYMinWidth
                    )
                    Text("\(summary.fund.entries.count)").foregroundStyle(.textMuted)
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
        .buttonStyle(.accessiblePlain(enforceMinTarget: false, focusRingCornerRadius: 4))
        .onHover { hovering in
            #if os(macOS)
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            #endif
        }
        .accessibleTableRow(isButton: true) {
            PlatformDetailView.platformFundRowColumns(summary)
        }
    }
}

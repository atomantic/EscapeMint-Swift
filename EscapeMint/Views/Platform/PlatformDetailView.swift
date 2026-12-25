import SwiftUI

struct PlatformDetailView: View {
    let platform: String
    private var store: FundDataStore { .shared }
    @State private var showCreateFund = false

    var platformSummaries: [FundSummary] {
        store.summaries.filter { $0.fund.platform == platform }
            .sorted { $0.currentValue > $1.currentValue }
    }
    var activeSummaries: [FundSummary] { platformSummaries.filter { $0.fund.config.status != .closed } }
    var closedSummaries: [FundSummary] { platformSummaries.filter { $0.fund.config.status == .closed } }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                #if os(macOS)
                header
                #endif
                if !platformSummaries.isEmpty {
                    metricsPanel
                    breakdownPanel
                    #if os(macOS)
                    fundsTable
                    #else
                    iosFundsList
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
                    .foregroundColor(.mint)
            }
            .accessibilityLabel("Add Fund")
        }
        #endif
        .sheet(isPresented: $showCreateFund) {
            CreateFundView(initialPlatform: platform) {}
        }
    }

    // MARK: - Header (macOS)

    @ViewBuilder
    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Button {
                        NotificationCenter.default.postSelectDashboard()
                    } label: {
                        Text("Dashboard").font(.caption).foregroundColor(.mint)
                    }
                    .buttonStyle(.plain)
                    Text("/").font(.caption).foregroundColor(.textMuted)
                    Text(platform.capitalized).font(.caption).foregroundColor(.textPrimary).fontWeight(.medium)
                }
                Text(platform.capitalized)
                    .font(.largeTitle).fontWeight(.bold).foregroundColor(.textPrimary)
                    .sectionHeading()
                Text("\(activeSummaries.count) active \u{2022} \(closedSummaries.count) closed")
                    .font(.subheadline).foregroundColor(.textSecondary)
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
                .font(.largeTitle).foregroundColor(.mint)
                .accessibilityHidden(true)
            Text("No funds on \(platform.capitalized)")
                .font(.title2).fontWeight(.semibold).foregroundColor(.textPrimary)
            Text("Add a fund to start tracking positions on this platform.")
                .font(.subheadline).foregroundColor(.textSecondary)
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
    private var metricsPanel: some View {
        // Match web app: fundSize/value/invested only from active funds; realized/unrealized from all
        let totalFundSize = activeSummaries.reduce(0.0) { $0 + $1.metrics.fundSize }
        let totalValue = activeSummaries.reduce(0.0) { $0 + $1.currentValue }
        let totalInvested = activeSummaries.reduce(0.0) { $0 + $1.metrics.startInput }
        let totalUnrealized = platformSummaries.reduce(0.0) { $0 + $1.unrealizedGains }
        let totalRealized = platformSummaries.reduce(0.0) { $0 + $1.effectiveRealized }
        let liquidPL = totalUnrealized + totalRealized
        let liquidPct = totalInvested > 0 ? liquidPL / totalInvested : 0

        let cols = platformAdaptiveColumns()
        VStack(alignment: .leading, spacing: 8) {
            Text("P&L Summary")
                .font(.headline).foregroundColor(.textPrimary)
                .sectionHeading()

            LazyVGrid(columns: cols, spacing: 10) {
                StatBox(label: "Total Fund Size", value: formatCurrency(totalFundSize))
                StatBox(label: "Current Value", value: formatCurrency(totalValue), color: .mint)
                StatBox(label: "Total Invested", value: formatCurrency(totalInvested))
                StatBox(label: "Unrealized", value: formatCurrencySigned(totalUnrealized), color: Color.gain(totalUnrealized), trend: MetricTrend.forValue(totalUnrealized))
                StatBox(label: "Realized", value: formatCurrencySigned(totalRealized), color: Color.gain(totalRealized, includingZero: false), trend: MetricTrend.forValue(totalRealized))
                StatBox(label: "Liquid P&L", value: "\(formatCurrencySigned(liquidPL)) (\(formatPercentSigned(liquidPct)))", color: Color.gain(liquidPL), trend: MetricTrend.forValue(liquidPL))
            }
        }
        .padding(12)
        .background(Color.bgCard)
        .clipShape(.rect(cornerRadius: 12))
    }

    // MARK: - Breakdown

    @ViewBuilder
    private var breakdownPanel: some View {
        // Cash only from active funds; dividends/expenses/interest from all.
        // In-fund cash (see FundMetrics.cash) so shared platform cash is counted once.
        let totalCash = activeSummaries.reduce(0.0) { $0 + $1.metrics.cash }
        let totalDividends = platformSummaries.reduce(0.0) { $0 + $1.metrics.totalDividends }
        let totalExpenses = platformSummaries.reduce(0.0) { $0 + $1.metrics.totalExpenses }
        let totalInterest = platformSummaries.reduce(0.0) { $0 + $1.metrics.totalCashInterest }

        let cols = platformAdaptiveColumns()
        LazyVGrid(columns: cols, spacing: 10) {
            StatBox(label: "Cash", value: formatCurrency(totalCash))
            StatBox(label: "Dividends", value: formatCurrency(totalDividends), color: totalDividends > 0 ? .mint : .textMuted, trend: totalDividends > 0 ? .inflow : .neutral)
            StatBox(label: "Expenses", value: formatCurrency(totalExpenses), color: totalExpenses > 0 ? .red : .textMuted, trend: totalExpenses > 0 ? .outflow : .neutral)
            StatBox(label: "Interest", value: formatCurrency(totalInterest), color: totalInterest > 0 ? .mint : .textMuted, trend: totalInterest > 0 ? .inflow : .neutral)
            StatBox(label: "Funds", value: "\(activeSummaries.count) / \(closedSummaries.count)")
        }
    }

    // MARK: - macOS Funds Table

    @ViewBuilder
    private var fundsTable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Funds")
                .font(.headline).foregroundColor(.textPrimary)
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
                .foregroundColor(.textMuted)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.bgInput.opacity(0.5))
                .accessibilityHidden(true)

                ForEach(activeSummaries + closedSummaries, id: \.fund.id) { s in
                    Button {
                        NotificationCenter.default.postSelectFund(id: s.fund.id)
                    } label: {
                        Grid(horizontalSpacing: 8) {
                            GridRow {
                                HStack(spacing: 4) {
                                    CategoryBadge(category: s.fund.config.category, size: 9)
                                    Text(s.fund.ticker.uppercased()).fontWeight(.medium)
                                    if s.fund.config.status == .closed {
                                        Text("Closed").font(.caption2).foregroundColor(.textMuted)
                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                            .background(Color.bgInput, in: .rect(cornerRadius: 3))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(s.features.label).foregroundColor(.textMuted)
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
                                Text("\(s.fund.entries.count)").foregroundColor(.textMuted)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                        .font(.caption)
                        .foregroundColor(.textPrimary)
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
    private var iosFundsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Funds")
                .font(.headline).foregroundColor(.textPrimary)
                .sectionHeading()

            ForEach(activeSummaries + closedSummaries, id: \.fund.id) { s in
                NavigationLink(destination: FundDetailView(fundId: s.fund.id)) {
                    VStack(spacing: 6) {
                        HStack {
                            CategoryBadge(category: s.fund.config.category, size: 10)
                            Text(s.fund.ticker.uppercased())
                                .font(.callout).fontWeight(.semibold).foregroundColor(.textPrimary)
                            Text(s.features.label)
                                .font(.caption2).foregroundColor(.textMuted)
                            if s.fund.config.status == .closed {
                                Text("Closed").font(.caption2)
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Color.bgInput, in: .rect(cornerRadius: 3))
                                    .foregroundColor(.textMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2).foregroundColor(.textMuted)
                                .accessibilityHidden(true)
                        }

                        LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 4) {
                            fundMiniStat("Value", formatCurrency(s.currentValue))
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
        .foregroundColor(color)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value)\(suffix)")
    }

    @ViewBuilder
    private func fundMiniStat(_ label: String, _ value: String, color: Color = .textPrimary, trend: MetricTrend = .neutral, accessibilityLabel: String? = nil) -> some View {
        let suffix = trend.accessibilityWord.map { ", \($0)" } ?? ""
        VStack(spacing: 1) {
            Text(label).font(.caption2).foregroundColor(.textMuted)
            HStack(spacing: 2) {
                if let symbolName = trend.symbolName {
                    Image(systemName: symbolName)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(color)
                        .accessibilityHidden(true)
                }
                Text(value).font(.caption).fontWeight(.medium).foregroundColor(color)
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

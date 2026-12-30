import SwiftUI
import Charts

/// The same scale is used for portfolio weights and the backtest allocation editor.
struct AllocationScale: View {
    var maximum: Double = 1
    var body: some View {
        VStack(spacing: 1) {
            Canvas { context, size in
                var path = Path()
                for index in 0...20 {
                    let x = (size.width - 1) * CGFloat(index) / 20 + 0.5
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: index.isMultiple(of: 5) ? 6 : 3))
                }
                context.stroke(path, with: .color(.textMuted), lineWidth: 1)
            }
            .frame(height: 6)
            ZStack {
                HStack {
                    Text("0%")
                    Spacer()
                    Text(formatPercentCompact(maximum))
                }
                Text(formatPercentCompact(maximum / 2))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.textSecondary)
        }
        .accessibilityHidden(true)
    }
}

struct PortfolioMix {
    struct Part: Identifiable {
        let id: FundCategory
        let members: [FundSummary]
        let value: Double
        let fraction: Double
        var color: Color { Color.forCategory(id) }
        var name: String { categoryConfig[id]?.label ?? id.rawValue }
    }
    let parts: [Part]

    init(active: [FundSummary]) {
        let values = active.map(\.currentValue)
        let total = values.reduce(0, +)
        guard total.isFinite, total > 0, values.allSatisfy({ $0 >= 0 }) else {
            parts = []
            return
        }
        let grouped = Dictionary(grouping: active) { $0.isCash ? .liquidity : $0.fund.config.category ?? .volatility }
        parts = FundCategory.allCases.compactMap { category in
            guard let members = grouped[category] else { return nil }
            let amount = members.reduce(0) { $0 + $1.currentValue }
            guard amount > 0 else { return nil }
            return Part(id: category, members: members, value: amount, fraction: amount / total)
        }
    }
}

struct AllocationInstrument: View {
    let mix: PortfolioMix
    var showsAmounts = false
    @State private var selected: FundCategory?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Active allocation").font(.subheadline.weight(.semibold)).sectionHeading()
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(mix.parts) { part in
                        Rectangle().fill(part.color)
                            .overlay { Rectangle().strokeBorder(Color.bgCard, lineWidth: 0.5) }
                            .frame(width: proxy.size.width * part.fraction)
                    }
                }
            }
            .frame(height: 12)
            .clipShape(.rect(cornerRadius: 4))
            .accessibilityHidden(true)
            AllocationScale()
            let layout = showsAmounts ? AnyLayout(VStackLayout(spacing: 4))
                : AnyLayout(FlowLayout(spacing: 12, lineSpacing: 4, alignment: .leading))
            layout {
                ForEach(mix.parts) { part in
                    Button {
                        selected = selected == part.id ? nil : part.id
                    } label: {
                        HStack(spacing: 5) {
                            CategoryBadge(category: part.id, size: 9)
                            Text(part.name)
                            if showsAmounts {
                                Spacer()
                                Text(formatCurrency(part.value)).monospacedDigit().foregroundStyle(.textSecondary)
                            }
                            Text(formatPercent(part.fraction)).monospacedDigit().fontWeight(.semibold)
                                .frame(minWidth: showsAmounts ? 60 : nil, alignment: .trailing)
                            Image(systemName: selected == part.id ? "chevron.up" : "chevron.down")
                                .font(.caption2).accessibilityHidden(true)
                        }
                        .font(.caption)
                        .foregroundStyle(.textPrimary)
                    }
                    .buttonStyle(.accessiblePlain)
                    .accessibilityIdentifier("allocation-\(part.id.rawValue)")
                    .accessibilityLabel("\(part.name), \(formatPercent(part.fraction)), \(formatCurrency(part.value))")
                    .accessibilityValue(selected == part.id ? "Expanded" : "Collapsed")
                }
            }
            if let part = mix.parts.first(where: { $0.id == selected }) {
                Divider()
                LabeledContent(part.name, value: formatCurrency(part.value)).fontWeight(.semibold)
                ForEach(part.members, id: \.fund.id) { member in
                    LabeledContent("\(member.fund.ticker.uppercased()) · \(member.fund.platform.capitalized)",
                                   value: formatCurrency(member.currentValue))
                }
            }
        }
        .font(.callout.monospacedDigit())
    }
}

struct PortfolioHistory: View {
    let points: [PortfolioTimeSeriesPoint]
    var dataVersion: String? = nil

    private var descriptor: LazyAccessibleChartDescriptor? {
        guard let first = points.first, let last = points.last else { return nil }
        let firstDate = first.date
        let lastDate = last.date
        let lastTotalValue = last.totalValue
        let lastTotalFundSize = last.totalFundSize
        return LazyAccessibleChartDescriptor.timeSeries(
            title: "Portfolio value and fund size",
            summary: {
                "From \(formatTooltipDate(firstDate)) to \(formatTooltipDate(lastDate)). Latest value \(formatCurrency(lastTotalValue)), fund size \(formatCurrency(lastTotalFundSize))."
            },
            points: points, minPoints: 2, date: \.parsedDate, dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Value", yFormat: .currency(decimals: 2),
            dataVersion: dataVersion,
            series: [
                AccessibleSeriesSpec(name: "Value", value: \.totalValue),
                AccessibleSeriesSpec(name: "Fund size", value: \.totalFundSize),
            ]
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 14, lineSpacing: 4, alignment: .leading) {
                LegendLine(color: .mint, style: .solid, label: "Value")
                LegendLine(color: .chartBlue, style: .dashed, label: "Fund size")
            }
            Chart(points) { point in
                LineMark(x: .value("Date", point.parsedDate), y: .value("Value", point.totalValue),
                         series: .value("Series", "Value"))
                    .foregroundStyle(Color.mint)
                    .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                LineMark(x: .value("Date", point.parsedDate), y: .value("Fund size", point.totalFundSize),
                         series: .value("Series", "Fund size"))
                    .foregroundStyle(Color.chartBlue)
                    .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis { emDateAxisTemporal(spanDays: chartSpanDays(points)) }
            .chartYAxis { emCurrencyAxis() }
            .scaledChartHeight(128)
            .accessibleChartInspection(title: "Portfolio value and fund size", entries: points, lazyDescriptor: descriptor) { point in
                [
                    ChartReadoutLine(label: "Value", value: formatCurrency(point.totalValue), color: .mint, style: .solid),
                    ChartReadoutLine(label: "Fund size", value: formatCurrency(point.totalFundSize), color: .chartBlue, style: .dashed)
                ]
            }
        }
    }
}

/// Recent recorded values, evenly spaced by entry, not by calendar day.
struct EntryTrace: View {
    let entries: [FundEntry]
    var isCash = false

    static func samples(_ entries: [FundEntry], isCash: Bool = false) -> [Double] {
        let values = entries.suffix(24).map { isCash ? $0.cashFundBalance : $0.postActionValue }
        guard values.count > 1, values.allSatisfy(\.isFinite),
              let low = values.min(), let high = values.max(), (high - low).isFinite else { return [] }
        return values.map { high == low ? 0.5 : ($0 - low) / (high - low) }
    }

    private static func tracePath(_ values: [Double], in size: CGSize) -> Path {
        var path = Path()
        let width = size.width - 6
        let height = size.height - 6
        for (index, value) in values.enumerated() {
            let x = 3 + width * CGFloat(index) / CGFloat(values.count - 1)
            let y = 3 + height * CGFloat(1 - value)
            let point = CGPoint(x: x, y: y)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    private func formattedValue(_ entry: FundEntry) -> String {
        formatCurrency(isCash ? entry.cashFundBalance : entry.postActionValue)
    }

    var body: some View {
        let values = Self.samples(entries, isCash: isCash)
        if values.count > 1 {
            let kind = isCash ? "balance" : "value"
            let first = formattedValue(entries[entries.count - values.count])
            let last = formattedValue(entries[entries.count - 1])
            Canvas { context, size in
                let path = Self.tracePath(values, in: size)
                context.stroke(path, with: .color(.chartBlue), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                if let end = path.currentPoint {
                    let dot = CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)
                    context.fill(Path(ellipseIn: dot), with: .color(.chartBlue))
                }
            }
            .frame(height: 26)
            .accessibilityLabel("Recorded \(kind) over \(values.count) entries")
            .accessibilityValue("\(first) to \(last)")
        }
    }
}

struct ReviewInterval: Equatable {
    let elapsed: Int
    let days: Int

    init?(fund: FundData, today: String) {
        guard fund.config.status != .closed, !isCashFund(fund.config.fund_type),
              fund.config.fund_type != .derivatives, let days = fund.config.interval_days, days > 0,
              let last = fund.entries.last, last.date <= today else { return nil }
        self.days = days
        elapsed = max(0, daysBetween(last.date, today))
    }

    func status(due: Bool) -> String {
        if due {
            if elapsed == days { return "Due today" }
            if elapsed > days {
                let late = elapsed - days
                return "\(late) \(late == 1 ? "day" : "days") overdue"
            }
        }
        return "\(elapsed) \(elapsed == 1 ? "day" : "days") elapsed"
    }

    var progress: Double { min(1, Double(elapsed) / Double(days)) }
}

struct ReviewMeter: View {
    let interval: ReviewInterval
    let due: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let color: Color = due ? (interval.elapsed > interval.days ? .destructiveText : .warningText) : .chartBlue
        VStack(alignment: .leading, spacing: 5) {
            AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, horizontalSpacing: 8, verticalSpacing: 2) {
                Text("\(interval.days)-day interval")
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer()
                }
                Text(interval.status(due: due)).monospacedDigit().fontWeight(.semibold)
                    .foregroundStyle(due ? color : Color.textSecondary)
            }
            .font(.caption).foregroundStyle(.textSecondary)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.bgInput)
                        .overlay {
                            RoundedRectangle(cornerRadius: 2)
                                .strokeBorder(Color.controlBorder, lineWidth: 1)
                        }
                    Rectangle().fill(color).frame(width: proxy.size.width * interval.progress)
                    if interval.days <= 14 {
                        ForEach(1..<interval.days, id: \.self) { day in
                            Rectangle().fill(Color.bgCard).frame(width: 2)
                                .offset(x: proxy.size.width * CGFloat(day) / CGFloat(interval.days) - 1)
                        }
                    }
                }
            }
            .frame(height: 6).clipShape(.rect(cornerRadius: 2))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Review interval")
        .accessibilityValue("\(interval.days) day interval, \(interval.status(due: due))")
    }
}

/// Zero-based comparison with a tick for the reference. Leave headroom above
/// both amounts so exceeding a target is visible rather than clamped to 100%.
struct ValueComparison: View {
    let label: String
    let amount: Double
    let referenceLabel: String
    let reference: Double
    var decimals = 2
    var showAmounts = true

    var body: some View {
        let ceiling = max(amount, reference)
        if amount.isFinite, reference.isFinite, min(amount, reference) >= 0, ceiling > 0 {
            VStack(alignment: .leading, spacing: 6) {
                FlowLayout(spacing: 12, lineSpacing: 6, alignment: .leading) {
                    HStack(spacing: 5) {
                        Circle().frame(width: 8, height: 8)
                        Text(showAmounts ? "\(label) \(formatCurrency(amount, decimals: decimals))" : label)
                    }.foregroundStyle(.mint)
                    HStack(spacing: 5) {
                        Capsule().frame(width: 2, height: 12)
                        Text(showAmounts ? "\(referenceLabel) \(formatCurrency(reference, decimals: decimals))" : referenceLabel)
                    }.foregroundStyle(.textSecondary)
                }
                .font(.caption.weight(.medium).monospacedDigit())
                GeometryReader { proxy in
                    let scale = proxy.size.width * 0.94
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.bgInput)
                            .overlay {
                                Capsule()
                                    .strokeBorder(Color.controlBorder, lineWidth: 1)
                            }
                            .frame(height: 6)
                        Capsule().fill(Color.mint).frame(width: scale * (amount / ceiling), height: 6)
                        RoundedRectangle(cornerRadius: 1).fill(Color.textPrimary)
                            .frame(width: 2, height: 14)
                            .offset(x: max(0, scale * (reference / ceiling) - 1))
                    }
                }
                .frame(height: 14)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label) \(formatCurrency(amount, decimals: decimals)), \(referenceLabel) \(formatCurrency(reference, decimals: decimals))")
        }
    }
}

struct FundInstruments: View {
    let summary: FundSummary

    var body: some View {
        let state = summary.state
        let fund = summary.fund
        let interval = ReviewInterval(fund: fund, today: todayString())
        let showTarget = state.expectedTargetUsd > 0 && state.actualValueUsd >= 0 && !fund.entries.isEmpty
        if !summary.isCash, fund.config.fund_type != .derivatives, fund.config.status != .closed, showTarget || interval != nil {
            CardGrid(minimumWidth: 275, spacing: 16) {
                if showTarget {
                    ValueComparison(label: "Equity", amount: state.actualValueUsd, referenceLabel: "Target",
                                    reference: state.expectedTargetUsd, decimals: fund.config.dollarDec)
                }
                if let interval { ReviewMeter(interval: interval, due: summary.isDueForAction) }
            }
            .padding(12)
            .cardStyle()
        }
    }
}

struct PortfolioOverview: View {
    let metrics: [DashboardMetricDescriptor]
    let mix: PortfolioMix
    let points: [PortfolioTimeSeriesPoint]
    var dataVersion: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var wide = false

    var body: some View {
        let horizontal = wide && !typeSize.isAccessibilitySize
        let layout = horizontal ? AnyLayout(HStackLayout(alignment: .top, spacing: 22)) : AnyLayout(VStackLayout(spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 10) {
                let values = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
                values {
                    ForEach(metrics.prefix(2).reversed()) { metric in
                        MetricCard(label: metric.label, value: metric.value, sub: metric.sub,
                                   tooltip: metric.tooltip, featured: true)
                    }
                }
                if points.count >= 2 {
                    PortfolioHistory(points: points, dataVersion: dataVersion)
                }
            }
            if !mix.parts.isEmpty {
                if !horizontal { Divider() }
                AllocationInstrument(mix: mix, showsAmounts: horizontal && points.count >= 2)
                    .frame(maxWidth: horizontal ? 340 : .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .background(LinearGradient(colors: [Color.mint.opacity(0.07), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        .cardStyle(cornerRadius: 16)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 790 } action: { wide = $0 }
    }
}

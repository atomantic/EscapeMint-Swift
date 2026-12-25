import SwiftUI
import Charts

// Portfolio time-series computation (FundMetricsCursor, computePortfolioTimeSeries,
// PortfolioTimeSeriesPoint) lives in Engine/PortfolioTimeSeries.swift.

// MARK: - Allocation Pie Charts

struct FundAllocationChart: View {
    let summaries: [FundSummary]

    private var slices: [(label: String, value: Double, color: Color)] {
        summaries
            .filter { $0.currentValue > 0 }
            .sorted { $0.currentValue > $1.currentValue }
            .prefix(10)
            .map { s in
                (
                    label: s.fund.ticker.uppercased(),
                    value: s.currentValue,
                    color: Color.forCategory(s.fund.config.category)
                )
            }
    }

    var body: some View {
        AllocationPieChart(title: "Fund Allocation", slices: slices)
    }
}

struct PlatformAllocationChart: View {
    let summaries: [FundSummary]

    private var slices: [(label: String, value: Double, color: Color)] {
        let palette = Color.platformPalette
        let grouped = Dictionary(grouping: summaries, by: { $0.fund.platform })
        return grouped.map { platform, sums in
            (platform.capitalized, sums.reduce(0.0) { $0 + $1.currentValue })
        }
        .filter { $0.1 > 0 }
        .sorted { $0.1 > $1.1 }
        .enumerated()
        .map { i, item in
            (
                label: item.0,
                value: item.1,
                color: palette[i % palette.count]
            )
        }
    }

    var body: some View {
        AllocationPieChart(title: "Platform Allocation", slices: slices)
    }
}

struct PortfolioAllocationChart: View {
    let summaries: [FundSummary]

    private static let categoryOrder: [FundCategory] = [.liquidity, .yield, .sov, .volatility]

    private var categories: [(category: FundCategory, label: String, value: Double, color: Color)] {
        let grouped = Dictionary(grouping: summaries, by: { s -> FundCategory in
            if s.isCash { return .liquidity }
            return s.fund.config.category ?? .volatility
        })
        return Self.categoryOrder.compactMap { cat in
            guard let sums = grouped[cat] else { return nil }
            let info = categoryConfig[cat]
            let value = sums.reduce(0.0) { $0 + $1.currentValue }
            guard value > 0 else { return nil }
            return (
                category: cat,
                label: info?.label ?? cat.rawValue,
                value: value,
                color: info?.color ?? .gray
            )
        }
    }

    private var marginStats: (available: Double, borrowed: Double) {
        summaries.reduce((0.0, 0.0)) { acc, s in
            let entry = s.fund.entries.last
            return (acc.0 + (entry?.margin_available ?? 0), acc.1 + (entry?.margin_borrowed ?? 0))
        }
    }

    var body: some View {
        // Compute the category grouping once; `categories` builds a Dictionary(grouping:)
        // and was previously re-evaluated for every ForEach iteration and by `total`.
        let categories = self.categories
        let total = categories.reduce(0) { $0 + $1.value }
        let margin = marginStats
        VStack(alignment: .leading, spacing: 8) {
            Text("Portfolio Allocation")
                .font(.subheadline).fontWeight(.medium).foregroundColor(.textPrimary)

            ForEach(categories.indices, id: \.self) { i in
                let cat = categories[i]
                let pct = total > 0 ? cat.value / total : 0
                VStack(alignment: .leading, spacing: 3) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            CategoryBadge(category: cat.category, size: 9)
                            Text(cat.label)
                                .font(.caption).foregroundColor(.textSecondary)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 8)
                            Text(formatCurrency(cat.value))
                                .font(.caption).fontWeight(.medium).foregroundColor(.textPrimary)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(formatPercent(pct))
                                .font(.caption2).foregroundColor(.textMuted)
                                .monospacedDigit()
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minWidth: 44, alignment: .trailing)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                CategoryBadge(category: cat.category, size: 9)
                                Text(cat.label)
                                    .font(.caption).foregroundColor(.textSecondary)
                            }
                            HStack(spacing: 8) {
                                Text(formatCurrency(cat.value))
                                    .font(.caption).fontWeight(.medium).foregroundColor(.textPrimary)
                                Text(formatPercent(pct))
                                    .font(.caption2).foregroundColor(.textMuted)
                                    .monospacedDigit()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(cat.color)
                            .frame(width: geo.size.width * pct, height: 6)
                    }
                    .frame(height: 6)
                }
            }

            if margin.available > 0 || margin.borrowed > 0 {
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text("Margin Capacity")
                                .font(.caption).foregroundColor(.textSecondary)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 8)
                            Text(formatCurrency(margin.available))
                                .font(.caption).fontWeight(.medium).foregroundColor(.textPrimary)
                                .fixedSize(horizontal: true, vertical: false)
                            if margin.borrowed > 0 {
                                Text("(\(formatCurrency(margin.borrowed)) used)")
                                    .font(.caption2).foregroundColor(.textMuted)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Margin Capacity")
                                .font(.caption).foregroundColor(.textSecondary)
                            FlowLayout(spacing: 6, lineSpacing: 2, alignment: .leading) {
                                Text(formatCurrency(margin.available))
                                    .font(.caption).fontWeight(.medium).foregroundColor(.textPrimary)
                                if margin.borrowed > 0 {
                                    Text("(\(formatCurrency(margin.borrowed)) used)")
                                        .font(.caption2).foregroundColor(.textMuted)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GeometryReader { geo in
                        let totalMargin = margin.available + margin.borrowed
                        let borrowedPct = totalMargin > 0 ? margin.borrowed / totalMargin : 0
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(Color.purple, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .frame(height: 6)
                            if borrowedPct > 0 {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color.purple)
                                    .frame(width: geo.size.width * borrowedPct, height: 6)
                            }
                        }
                    }
                    .frame(height: 6)
                    Text("Borrowing capacity from holdings (not an allocation)")
                        .font(.caption2).foregroundColor(.textMuted)
                }
            }
        }
        .padding(8)
        .cardStyle()
    }
}

private struct AllocationPieChart: View {
    let title: String
    let slices: [(label: String, value: Double, color: Color)]

    private var total: Double { slices.reduce(0) { $0 + $1.value } }

    private var chartDescriptor: AccessibleChartDescriptor? {
        AccessibleChartDescriptor.categorical(
            title: title,
            categoryAxisTitle: "Allocation",
            yAxisTitle: "Value",
            yFormat: .currency(decimals: 2),
            slices: slices.map { (label: $0.label, value: $0.value) }
        )
    }

    var body: some View {
        let descriptor = chartDescriptor
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline).fontWeight(.medium).foregroundColor(.textPrimary)

            HStack(spacing: 12) {
                Chart(slices.indices, id: \.self) { i in
                    let slice = slices[i]
                    SectorMark(
                        angle: .value(slice.label, slice.value),
                        innerRadius: .ratio(0.55),
                        angularInset: 1
                    )
                    .foregroundStyle(slice.color)
                }
                .frame(width: 80, height: 80)
                .accessibleChart(
                    label: descriptor?.accessibilityLabel ?? "\(title). No allocation data.",
                    descriptor: descriptor
                )

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(slices.prefix(6).indices, id: \.self) { i in
                        let slice = slices[i]
                        let pct = total > 0 ? slice.value / total : 0
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(slice.label)
                                    .font(.caption).foregroundColor(.textSecondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(formatCurrency(slice.value))
                                    .font(.caption).fontWeight(.medium).foregroundColor(.textPrimary)
                            }
                            GeometryReader { geo in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(slice.color)
                                    .frame(width: geo.size.width * pct, height: 4)
                            }
                            .frame(height: 4)
                        }
                    }
                    if slices.count > 6 {
                        Text("+ \(slices.count - 6) more")
                            .font(.caption2).foregroundColor(.textMuted)
                    }
                }
            }
        }
        .padding(8)
        .cardStyle()
    }
}

// MARK: - Dashboard Time Series Charts

struct DashboardAPYChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Realized APY \(formatPercent(last.realizedAPY)), Liquid APY \(formatPercent(last.liquidAPY))."
        return AccessibleChartDescriptor.timeSeries(
            title: "APY",
            summary: summary,
            points: points,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "APY",
            yFormat: .percent,
            series: [
                AccessibleSeriesSpec(name: "Realized APY", value: \.realizedAPY),
                AccessibleSeriesSpec(name: "Liquid APY", value: \.liquidAPY),
            ]
        )
    }

    var body: some View {
        let data = points
        let hasNegative = data.contains { $0.realizedAPY < 0 || $0.liquidAPY < 0 }

        EMChartCard(title: "APY") {
            if let last = data.last {
                LegendLine(color: .mint, style: .solid, label: "Realized \(formatPercent(last.realizedAPY))")
                LegendLine(color: .blue, style: .dashed, label: "Liquid \(formatPercent(last.liquidAPY))")
            }
        } chart: {
            if data.count >= 2 {
                Chart {
                    ForEach(data) { pt in
                        let d = pt.parsedDate
                        AreaMark(x: .value("Date", d), y: .value("L.APY", pt.liquidAPY))
                            .foregroundStyle(Color.blue.opacity(0.1))
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("R.APY", pt.realizedAPY))
                            .foregroundStyle(by: .value("Type", "Realized"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("L.APY", pt.liquidAPY))
                            .foregroundStyle(by: .value("Type", "Liquid"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if hasNegative { emZeroLine() }
                }
                .chartForegroundStyleScale(["Realized": Color.mint, "Liquid": Color.blue])
                .chartXAxis { emDateAxisTemporal() }
                .chartYAxis { emPercentAxis() }
                .chartLegend(.hidden)
                .frame(height: Layout.dashboardChartHeight)
                .accessibleChartInspection(title: "APY (%)", entries: data, descriptor: chartDescriptor) { pt in
                    [
                        ChartReadoutLine(label: "Realized", value: formatPercent(pt.realizedAPY), color: .mint),
                        ChartReadoutLine(label: "Liquid", value: formatPercent(pt.liquidAPY), color: .blue),
                    ]
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

struct DashboardGainChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Realized \(formatCurrency(last.realized)), Unrealized \(formatCurrency(last.unrealized)), Liquid \(formatCurrency(last.liquid))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Gain ($)",
            summary: summary,
            points: points,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Gain",
            yFormat: .currency(decimals: 2),
            series: [
                AccessibleSeriesSpec(name: "Realized", value: \.realized),
                AccessibleSeriesSpec(name: "Unrealized", value: \.unrealized),
                AccessibleSeriesSpec(name: "Liquid", value: \.liquid),
            ]
        )
    }

    var body: some View {
        let data = points
        let hasNegative = data.contains { $0.realized < 0 || $0.liquid < 0 }

        EMChartCard(title: "Gain ($)") {
            if let last = data.last {
                LegendLine(color: .mint, style: .solid, label: "Realized \(formatCurrency(last.realized))")
                LegendLine(color: .orange, style: .dashed, label: "Unrealized \(formatCurrency(last.unrealized))")
                LegendLine(color: .blue, style: .dotted, label: "Liquid \(formatCurrency(last.liquid))")
            }
        } chart: {
            if data.count >= 2 {
                Chart {
                    ForEach(data) { pt in
                        let d = pt.parsedDate
                        AreaMark(x: .value("Date", d), y: .value("Liquid", pt.liquid))
                            .foregroundStyle(Color.blue.opacity(0.1))
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("Realized", pt.realized))
                            .foregroundStyle(by: .value("Type", "Realized"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Unrealized", pt.unrealized))
                            .foregroundStyle(by: .value("Type", "Unrealized"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Liquid", pt.liquid))
                            .foregroundStyle(by: .value("Type", "Liquid"))
                            .lineStyle(ChartSeriesStyle.dotted.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    if hasNegative { emZeroLine() }
                }
                .chartForegroundStyleScale(["Realized": Color.mint, "Unrealized": Color.orange, "Liquid": Color.blue])
                .chartXAxis { emDateAxisTemporal() }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .frame(height: Layout.dashboardChartHeight)
                .accessibleChartInspection(title: "Gain ($)", entries: data, descriptor: chartDescriptor) { pt in
                    [
                        ChartReadoutLine(label: "Realized", value: formatCurrency(pt.realized), color: .mint),
                        ChartReadoutLine(label: "Unrealized", value: formatCurrency(pt.unrealized), color: .orange),
                        ChartReadoutLine(label: "Liquid", value: formatCurrency(pt.liquid), color: .blue),
                    ]
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

struct DashboardValueChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Value \(formatCurrency(last.totalValue)), Invested \(formatCurrency(last.totalInvested))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Value & Allocation",
            summary: summary,
            points: points,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Value",
            yFormat: .currency(decimals: 2),
            series: [
                AccessibleSeriesSpec(name: "Value", value: \.totalValue),
                AccessibleSeriesSpec(name: "Invested", value: \.totalInvested),
            ]
        )
    }

    var body: some View {
        let data = points

        EMChartCard(title: "Value & Allocation") {
            if let last = data.last {
                LegendLine(color: .orange, style: .solid, label: "Value \(formatCurrency(last.totalValue))")
                LegendLine(color: .purple, style: .dashed, label: "Invested \(formatCurrency(last.totalInvested))")
            }
        } chart: {
            if data.count >= 2 {
                Chart(data) { pt in
                    let d = pt.parsedDate
                    AreaMark(x: .value("Date", d), y: .value("Invested", pt.totalInvested))
                        .foregroundStyle(
                            .linearGradient(
                                colors: [Color.purple.opacity(0.2), Color.purple.opacity(0.0)],
                                startPoint: .top, endPoint: .bottom
                            )
                        )
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", d), y: .value("Invested", pt.totalInvested), series: .value("Series", "Invested"))
                        .foregroundStyle(Color.purple)
                        .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Date", d), y: .value("Value", pt.totalValue), series: .value("Series", "Value"))
                        .foregroundStyle(Color.orange)
                        .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        .interpolationMethod(.monotone)
                }
                .chartXAxis { emDateAxisTemporal() }
                .chartYAxis { emCurrencyAxis() }
                .frame(height: Layout.dashboardChartHeight)
                .accessibleChartInspection(title: "Value & Allocation", entries: data, descriptor: chartDescriptor) { pt in
                    [
                        ChartReadoutLine(label: "Value", value: formatCurrency(pt.totalValue), color: .orange),
                        ChartReadoutLine(label: "Invested", value: formatCurrency(pt.totalInvested), color: .purple),
                    ]
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

struct DashboardFundSizeChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private let fundColors = Color.fundPalette

    private func makeChartDescriptor(data: [PortfolioTimeSeriesPoint], tickers: [String]) -> AccessibleChartDescriptor? {
        guard data.count >= 2, !tickers.isEmpty, let first = data.first, let last = data.last else { return nil }
        let breakdown = tickers.map { ticker in
            "\(ticker) \(formatCurrency(last.perFundValues[ticker] ?? 0))"
        }.joined(separator: ", ")
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)) across \(tickers.count) funds totaling \(formatCurrency(last.totalFundSize)): \(breakdown)."
        let specs = tickers.map { ticker in
            AccessibleSeriesSpec<PortfolioTimeSeriesPoint>(name: ticker) { pt in
                pt.perFundValues[ticker] ?? 0
            }
        }
        return AccessibleChartDescriptor.stackedArea(
            title: "Total Fund Size",
            summary: summary,
            points: data,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Fund Size",
            yFormat: .currency(decimals: 2),
            series: specs
        )
    }

    var body: some View {
        let data = points
        // Collect unique fund tickers across all points (ordered by final value)
        let tickers: [String] = data.last?.sortedTickers ?? []

        EMChartCard(title: "Total Fund Size") {
            ForEach(tickers.prefix(5).indices, id: \.self) { i in
                LegendLine(color: fundColors[i % fundColors.count], style: ChartSeriesStyle.style(for: i), label: tickers[i])
            }
        } chart: {
            if data.count >= 2 && !tickers.isEmpty {
                Chart {
                    ForEach(data) { pt in
                        ForEach(tickers.indices, id: \.self) { i in
                            let ticker = tickers[i]
                            let cumulativeTop = tickers.prefix(i + 1).reduce(0.0) { $0 + (pt.perFundValues[$1] ?? 0) }
                            AreaMark(
                                x: .value("Date", pt.parsedDate),
                                y: .value("Value", pt.perFundValues[ticker] ?? 0),
                                stacking: .standard
                            )
                            .foregroundStyle(by: .value("Fund", ticker))
                            .interpolationMethod(.linear)
                            LineMark(
                                x: .value("Date", pt.parsedDate),
                                y: .value("Top", cumulativeTop),
                                series: .value("Boundary", ticker)
                            )
                            .foregroundStyle(fundColors[i % fundColors.count])
                            .lineStyle(ChartSeriesStyle.style(for: i).strokeStyle)
                            .interpolationMethod(.linear)
                        }
                    }
                }
                .chartForegroundStyleScale(
                    domain: tickers,
                    range: tickers.indices.map { fundColors[$0 % fundColors.count] }
                )
                .chartXAxis { emDateAxisTemporal() }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .frame(height: Layout.dashboardChartHeight)
                .accessibleChartInspection(title: "Total Fund Size", entries: data, descriptor: makeChartDescriptor(data: data, tickers: tickers)) { pt in
                    tickers.prefix(5).enumerated().map { i, ticker in
                        ChartReadoutLine(
                            label: ticker,
                            value: formatCurrency(pt.perFundValues[ticker] ?? 0),
                            color: fundColors[i % fundColors.count]
                        )
                    }
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

struct DashboardLiquidValueChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let total = last.cashBalance + last.assetValue
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Cash \(formatCurrency(last.cashBalance)), Assets \(formatCurrency(last.assetValue)), Total \(formatCurrency(total))."
        return AccessibleChartDescriptor.stackedArea(
            title: "Liquid Value",
            summary: summary,
            points: points,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Liquid Value",
            yFormat: .currency(decimals: 2),
            series: [
                AccessibleSeriesSpec(name: "Cash", value: \.cashBalance),
                AccessibleSeriesSpec(name: "Assets", value: \.assetValue),
            ]
        )
    }

    var body: some View {
        let data = points

        EMChartCard(title: "Liquid Value") {
            LegendLine(color: .mint, style: .solid, label: "Cash")
            LegendLine(color: .purple, style: .dashed, label: "Assets")
        } chart: {
            if data.count >= 2 {
                Chart(data) { pt in
                    let d = pt.parsedDate
                    AreaMark(
                        x: .value("Date", d),
                        y: .value("Value", pt.cashBalance),
                        stacking: .standard
                    )
                    .foregroundStyle(by: .value("Type", "Cash"))
                    .interpolationMethod(.linear)
                    AreaMark(
                        x: .value("Date", d),
                        y: .value("Value", pt.assetValue),
                        stacking: .standard
                    )
                    .foregroundStyle(by: .value("Type", "Assets"))
                    .interpolationMethod(.linear)
                    LineMark(x: .value("Date", d), y: .value("Boundary", pt.cashBalance), series: .value("Boundary", "Cash"))
                        .foregroundStyle(Color.mint)
                        .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", d), y: .value("Boundary", pt.cashBalance + pt.assetValue), series: .value("Boundary", "Assets"))
                        .foregroundStyle(Color.purple)
                        .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        .interpolationMethod(.linear)
                }
                .chartForegroundStyleScale(["Cash": Color.mint.opacity(0.6), "Assets": Color.purple.opacity(0.6)])
                .chartXAxis { emDateAxisTemporal() }
                .chartYAxis { emCurrencyAxis() }
                .chartLegend(.hidden)
                .frame(height: Layout.dashboardChartHeight)
                .accessibleChartInspection(title: "Liquid Value", entries: data, descriptor: chartDescriptor) { pt in
                    [
                        ChartReadoutLine(label: "Cash", value: formatCurrency(pt.cashBalance), color: .mint),
                        ChartReadoutLine(label: "Assets", value: formatCurrency(pt.assetValue), color: .purple),
                    ]
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

struct DashboardMarginChart: View {
    let marginData: [PortfolioTimeSeriesPoint]

    init(points: [PortfolioTimeSeriesPoint]) {
        self.marginData = dashboardMarginSlice(points)
    }

    init(marginData: [PortfolioTimeSeriesPoint]) {
        self.marginData = marginData
    }

    private func makeChartDescriptor(data: [PortfolioTimeSeriesPoint]) -> AccessibleChartDescriptor? {
        guard data.count >= 2, let first = data.first, let last = data.last else { return nil }
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Available \(formatCurrency(last.marginAccess)), Borrowed \(formatCurrency(last.marginBorrowed))."
        return AccessibleChartDescriptor.timeSeries(
            title: "Margin",
            summary: summary,
            points: data,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Margin",
            yFormat: .currency(decimals: 2),
            series: [
                AccessibleSeriesSpec(name: "Available", value: \.marginAccess),
                AccessibleSeriesSpec(name: "Borrowed", value: \.marginBorrowed),
            ]
        )
    }

    @ViewBuilder
    var body: some View {
        if !marginData.isEmpty {
            EMChartCard(title: "Margin") {
                if let last = marginData.last {
                    LegendLine(color: .green, style: .solid, label: "Avail: \(formatCurrency(last.marginAccess))")
                    LegendLine(color: .red, style: .dashed, label: "Borrow: \(formatCurrency(last.marginBorrowed))")
                }
            } chart: {
                if marginData.count >= 2 {
                    Chart(marginData) { pt in
                        let d = pt.parsedDate
                        AreaMark(x: .value("Date", d), y: .value("Amount", pt.marginAccess), stacking: .unstacked)
                            .foregroundStyle(by: .value("Series", "Avail"))
                            .interpolationMethod(.linear)
                        AreaMark(x: .value("Date", d), y: .value("Amount", pt.marginBorrowed), stacking: .unstacked)
                            .foregroundStyle(by: .value("Series", "Borrow"))
                            .interpolationMethod(.linear)
                        LineMark(x: .value("Date", d), y: .value("Amount", pt.marginAccess))
                            .foregroundStyle(by: .value("Series", "Avail"))
                            .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Date", d), y: .value("Amount", pt.marginBorrowed))
                            .foregroundStyle(by: .value("Series", "Borrow"))
                            .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                            .interpolationMethod(.monotone)
                    }
                    .chartForegroundStyleScale(["Avail": Color.green.opacity(0.6), "Borrow": Color.red.opacity(0.6)])
                    .chartXAxis { emDateAxisTemporal() }
                    .chartYAxis { emCurrencyAxis() }
                    .chartLegend(.hidden)
                    .frame(height: Layout.dashboardChartHeight)
                    .accessibleChartInspection(title: "Margin", entries: marginData, descriptor: makeChartDescriptor(data: marginData)) { pt in
                        [
                            ChartReadoutLine(label: "Available", value: formatCurrency(pt.marginAccess), color: .green),
                            ChartReadoutLine(label: "Borrowed", value: formatCurrency(pt.marginBorrowed), color: .red),
                        ]
                    }
                } else {
                    emChartPlaceholder
                }
            }
        }
    }
}

struct DashboardCashVsAssetChart: View {
    let points: [PortfolioTimeSeriesPoint]

    private var chartDescriptor: AccessibleChartDescriptor? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let total = last.cashBalance + last.assetValue
        let cashPct = total > 0 ? last.cashBalance / total : 0
        let assetPct = total > 0 ? last.assetValue / total : 0
        let summary = "From \(formatTooltipDate(first.date)) to \(formatTooltipDate(last.date)). Latest Cash \(formatPercent(cashPct)), Asset \(formatPercent(assetPct))."
        return AccessibleChartDescriptor.stackedArea(
            title: "Cash vs Asset",
            summary: summary,
            points: points,
            date: \.parsedDate,
            dateLabel: { formatTooltipDate($0.date) },
            yAxisTitle: "Allocation",
            yFormat: .percent,
            yDomain: 0.0...1.0,
            series: [
                AccessibleSeriesSpec(name: "Cash") { pt in
                    let t = pt.cashBalance + pt.assetValue
                    return t > 0 ? pt.cashBalance / t : 0
                },
                AccessibleSeriesSpec(name: "Asset") { pt in
                    let t = pt.cashBalance + pt.assetValue
                    return t > 0 ? pt.assetValue / t : 0
                },
            ]
        )
    }

    var body: some View {
        let data = points

        EMChartCard(title: "Cash vs Asset") {
            if let last = data.last {
                let total = last.cashBalance + last.assetValue
                let cashPct = total > 0 ? last.cashBalance / total : 0
                let assetPct = total > 0 ? last.assetValue / total : 0
                LegendLine(color: .mint, style: .solid, label: "Cash \(formatPercent(cashPct))")
                LegendLine(color: .purple, style: .dashed, label: "Asset \(formatPercent(assetPct))")
            }
        } chart: {
            if data.count >= 2 {
                Chart(data) { pt in
                    let d = pt.parsedDate
                    let total = pt.cashBalance + pt.assetValue
                    let cashPct = total > 0 ? pt.cashBalance / total : 0
                    let assetPct = total > 0 ? pt.assetValue / total : 0
                    AreaMark(
                        x: .value("Date", d),
                        y: .value("Pct", cashPct),
                        stacking: .standard
                    )
                    .foregroundStyle(by: .value("Type", "Cash"))
                    .interpolationMethod(.linear)
                    AreaMark(
                        x: .value("Date", d),
                        y: .value("Pct", assetPct),
                        stacking: .standard
                    )
                    .foregroundStyle(by: .value("Type", "Asset"))
                    .interpolationMethod(.linear)
                    LineMark(x: .value("Date", d), y: .value("Boundary", cashPct), series: .value("Boundary", "Cash"))
                        .foregroundStyle(Color.mint)
                        .lineStyle(ChartSeriesStyle.solid.strokeStyle)
                        .interpolationMethod(.linear)
                    LineMark(x: .value("Date", d), y: .value("Boundary", cashPct + assetPct), series: .value("Boundary", "Asset"))
                        .foregroundStyle(Color.purple)
                        .lineStyle(ChartSeriesStyle.dashed.strokeStyle)
                        .interpolationMethod(.linear)
                }
                .chartForegroundStyleScale(["Cash": Color.mint.opacity(0.6), "Asset": Color.purple.opacity(0.6)])
                .chartXAxis { emDateAxisTemporal() }
                .chartYAxis { emPercentAxis() }
                .chartYScale(domain: 0.0...1.0)
                .chartLegend(.hidden)
                .frame(height: Layout.dashboardChartHeight)
                .accessibleChartInspection(title: "Cash vs Asset", entries: data, descriptor: chartDescriptor) { pt in
                    let total = pt.cashBalance + pt.assetValue
                    let cashPct = total > 0 ? pt.cashBalance / total : 0
                    let assetPct = total > 0 ? pt.assetValue / total : 0
                    return [
                        ChartReadoutLine(label: "Cash", value: formatPercent(cashPct), color: .mint),
                        ChartReadoutLine(label: "Asset", value: formatPercent(assetPct), color: .purple),
                    ]
                }
            } else {
                emChartPlaceholder
            }
        }
    }
}

// MARK: - Shared Chart Components

struct EMChartCard<Legend: View, ChartContent: View>: View {
    let title: String
    var accessibilityLabel: String? = nil
    var chartDescriptor: AccessibleChartDescriptor? = nil
    @ViewBuilder let legend: () -> Legend
    @ViewBuilder let chart: () -> ChartContent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    Text(title)
                        .font(.subheadline).fontWeight(.medium).foregroundColor(.textPrimary)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    HStack(spacing: 6) { legend() }
                        .fixedSize(horizontal: true, vertical: false)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.subheadline).fontWeight(.medium).foregroundColor(.textPrimary)
                    FlowLayout(spacing: 6, lineSpacing: 4, alignment: .leading) {
                        legend()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            chart()
                .accessibleChart(label: accessibilityLabel, descriptor: chartDescriptor)
        }
        .padding(8)
        .cardStyle()
    }
}

struct LegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.caption2).foregroundColor(.textSecondary)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct LegendLine: View {
    let color: Color
    let dash: [CGFloat]
    let label: String
    var lineWidth: CGFloat = 1.5
    var symbolName: String? = nil

    init(color: Color, dash: [CGFloat] = [], label: String, lineWidth: CGFloat = 1.5, symbolName: String? = nil) {
        self.color = color
        self.dash = dash
        self.label = label
        self.lineWidth = lineWidth
        self.symbolName = symbolName
    }

    init(color: Color, style: ChartSeriesStyle, label: String) {
        self.color = color
        self.dash = style.dash
        self.label = label
        self.lineWidth = style.lineWidth
        self.symbolName = style.symbol?.sfSymbolName
    }

    var body: some View {
        HStack(spacing: 3) {
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 4))
                    path.addLine(to: CGPoint(x: 14, y: 4))
                }
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, dash: dash))
                if let symbolName {
                    Image(systemName: symbolName)
                        .font(.system(size: 6, weight: .bold))
                        .foregroundColor(color)
                }
            }
            .frame(width: 14, height: 8)
            .accessibilityHidden(true)
            Text(label).font(.caption2).foregroundColor(.textSecondary)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private var emChartPlaceholder: some View {
    Text("Not enough data for chart")
        .font(.caption).foregroundColor(.textMuted)
        .frame(maxWidth: .infinity)
        .frame(height: Layout.dashboardChartHeight)
}

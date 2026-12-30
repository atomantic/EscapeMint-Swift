import SwiftUI

// Column definition shared between header and rows
private struct Col {
    let title: String
    let width: CGFloat
    let leading: Bool

    init(_ title: String, _ width: CGFloat, leading: Bool = false) {
        self.title = title
        self.width = width
        self.leading = leading
    }
}

private let columns: [Col] = [
    Col("Date", 78, leading: true),
    Col("Fund Size", 70),
    Col("Equity", 70),
    Col("Cash", 65),
    Col("Interest", 58),
    Col("\u{03A3} Int", 58),
    Col("Dividend", 58),
    Col("\u{03A3} Div", 58),
    Col("Action", 45),
    Col("Amount", 65),
    Col("Invested", 65),
    Col("Unrealized", 72),
    Col("Realized", 70),
    Col("Liquid P&L", 72),
    Col("Target", 70),
]

enum BacktestTransactionsAccessibility {
    static func signedActionAmount(_ entry: BacktestResult.BacktestEntry) -> String {
        guard entry.amount > 0 else { return "-" }
        let sign = entry.action == .BUY ? "+" : "-"
        return "\(sign)\(formatCurrency(entry.amount))"
    }

    static func columns(for entry: BacktestResult.BacktestEntry) -> [AccessibleTableColumn] {
        let amountValue: String?
        if entry.amount > 0 {
            let direction = entry.action == .BUY ? "inflow" : "outflow"
            amountValue = "\(signedActionAmount(entry)), \(direction)"
        } else {
            amountValue = "-"
        }

        return [
            AccessibleTableColumn("Date", value: entry.date),
            AccessibleTableColumn("Fund Size", value: formatCurrency(entry.fundSize)),
            AccessibleTableColumn("Equity", value: formatCurrency(entry.equity)),
            AccessibleTableColumn("Cash", value: formatCurrency(entry.cash)),
            AccessibleTableColumn("Interest", value: entry.cashInterest > 0.01 ? formatCurrency(entry.cashInterest) : "-"),
            AccessibleTableColumn("Total Interest", value: formatCurrency(entry.sumCashInterest)),
            AccessibleTableColumn("Dividend", value: entry.dividend > 0.01 ? formatCurrency(entry.dividend) : "-"),
            AccessibleTableColumn("Total Dividends", value: formatCurrency(entry.sumDividends)),
            AccessibleTableColumn("Action", value: entry.action?.rawValue ?? "HOLD"),
            AccessibleTableColumn("Amount", value: amountValue),
            AccessibleTableColumn("Invested", value: formatCurrency(max(0, entry.invested))),
            .signed("Unrealized", formattedValue: formatCurrencySigned(entry.unrealized), numericValue: entry.unrealized),
            .signed("Realized", formattedValue: formatCurrencySigned(entry.realized), numericValue: entry.realized),
            .signed("Liquid P&L", formattedValue: formatCurrencySigned(entry.liquidPnL), numericValue: entry.liquidPnL),
            AccessibleTableColumn("Target", value: formatCurrency(entry.expectedTarget))
        ]
    }
}

struct BacktestTransactions: View {
    let entries: [BacktestResult.BacktestEntry]
    let reversedEntries: [BacktestResult.BacktestEntry]
    @Binding var sortOrder: BacktestView.SortOrder
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var columnScaleMetric: CGFloat = 100

    private var columnScale: CGFloat { columnScaleMetric / 100 }

    private func scaledWidth(_ width: CGFloat) -> CGFloat {
        (width * columnScale).rounded()
    }

    var body: some View {
        let sorted = sortOrder == .asc ? entries : reversedEntries
        let isAccessibility = dynamicTypeSize.isAccessibilitySize

        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(spacing: 0) {
                    // Header
                    HStack(spacing: 0) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { i, col in
                            if i == 0 {
                                // Sortable Date header
                                Button {
                                    let nextOrder: BacktestView.SortOrder = sortOrder == .asc ? .desc : .asc
                                    sortOrder = nextOrder
                                    BacktestCache.shared.updateBacktestSortOrder(nextOrder == .asc ? .asc : .desc)
                                } label: {
                                    HStack(spacing: 2) {
                                        Text(col.title)
                                        Text(sortOrder == .asc ? "\u{25B2}" : "\u{25BC}")
                                            .font(.caption2)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .buttonStyle(.accessiblePlain(alignment: .leading))
                                .accessibilityLabel("Date")
                                .accessibilityValue(sortOrder == .asc ? "Ascending" : "Descending")
                                .accessibilityHint("Toggles sort order")
                                .statusAnnouncement(of: sortOrder) {
                                    StatusAnnouncementFormatter.sortChanged(
                                        column: "Date",
                                        direction: sortOrder == .asc ? "Ascending" : "Descending"
                                    )
                                }
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(isAccessibility ? 1.0 : 0.7)
                                .foregroundStyle(.textMuted)
                                .frame(width: scaledWidth(col.width), alignment: .leading)
                            } else {
                                Text(col.title)
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(isAccessibility ? 1.0 : 0.7)
                                    .foregroundStyle(.textMuted)
                                    .frame(width: scaledWidth(col.width), alignment: .trailing)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .background(Color.bgCard)

                    Divider().background(Color.textMuted.opacity(0.3))

                    // Rows
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 0) {
                            ForEach(sorted) { entry in
                                entryRow(entry)
                                Divider().background(Color.textMuted.opacity(0.15))
                            }
                        }
                    }
                    .frame(maxHeight: 500)
                }
            }
            .scrollIndicators(.visible)
            .defaultScrollAnchor(.leading)

            // Footer
            HStack {
                Text("\(entries.count) entries")
                    .font(.caption2).foregroundStyle(.textMuted)
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.bg.opacity(0.5))
        }
        .cardStyle()
    }

    // MARK: - Entry Row

    @ViewBuilder
    private func entryRow(_ entry: BacktestResult.BacktestEntry) -> some View {
        let bgColor: Color = {
            switch entry.action {
            case .BUY: return Color.forAction(.BUY).opacity(0.05)
            case .SELL: return Color.forAction(.SELL).opacity(0.05)
            default: return Color.clear
            }
        }()

        HStack(spacing: 0) {
            cell(entry.date, width: columns[0].width, alignment: .leading, color: .textPrimary)
            cell(formatCurrency(entry.fundSize), width: columns[1].width, color: .textSecondary)
            cell(formatCurrency(entry.equity), width: columns[2].width, color: .mint)
            cell(formatCurrency(entry.cash), width: columns[3].width, color: .mint)
            cell(entry.cashInterest > 0.01 ? formatCurrency(entry.cashInterest) : "-", width: columns[4].width, color: .chartCyan)
            cell(formatCurrency(entry.sumCashInterest), width: columns[5].width, color: .chartCyan)
            cell(entry.dividend > 0.01 ? formatCurrency(entry.dividend) : "-", width: columns[6].width, color: .mint)
            cell(formatCurrency(entry.sumDividends), width: columns[7].width, color: .mint)
            cell(entry.action?.rawValue ?? "HOLD", width: columns[8].width, color: Color.forAction(entry.action ?? .HOLD))
            cell(
                BacktestTransactionsAccessibility.signedActionAmount(entry),
                width: columns[9].width,
                color: entry.amount > 0 ? Color.forAction(entry.action ?? .HOLD) : .textMuted
            )
            cell(formatCurrency(max(0, entry.invested)), width: columns[10].width, color: .investedPurple)
            cell(formatCurrencySigned(entry.unrealized), width: columns[11].width, color: Color.gain(entry.unrealized))
            cell(formatCurrencySigned(entry.realized), width: columns[12].width, color: Color.gain(entry.realized))
            cell(formatCurrencySigned(entry.liquidPnL), width: columns[13].width, color: Color.gain(entry.liquidPnL))
            cell(formatCurrency(entry.expectedTarget), width: columns[14].width, color: .chartCyan)
        }
        .font(.caption2.monospaced())
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(bgColor)
        .accessibleTableRow(
            columns: BacktestTransactionsAccessibility.columns(for: entry),
            isButton: false
        )
    }

    private func cell(_ text: String, width: CGFloat, alignment: Alignment = .trailing, color: Color) -> some View {
        Text(text)
            .lineLimit(1)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1.0 : 0.7)
            .frame(width: scaledWidth(width), alignment: alignment)
            .foregroundStyle(color)
    }
}

// MARK: - Table Placeholder

struct BacktestTablePlaceholder: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var columnScaleMetric: CGFloat = 100

    private var columnScale: CGFloat { columnScaleMetric / 100 }

    private func scaledWidth(_ width: CGFloat) -> CGFloat {
        (width * columnScale).rounded()
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(Array(columns.prefix(9).enumerated()), id: \.offset) { _, col in
                            Text(col.title)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1.0 : 0.7)
                                .foregroundStyle(.textMuted)
                                .frame(width: scaledWidth(col.width), alignment: col.leading ? .leading : .trailing)
                        }
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .background(Color.bgCard)

                    Divider().background(Color.textMuted.opacity(0.3))

                    VStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { _ in
                            HStack(spacing: 0) {
                                ForEach(Array(columns.prefix(9).enumerated()), id: \.offset) { _, col in
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.textMuted.opacity(0.1))
                                        .frame(width: max(30, scaledWidth(col.width) - 8), height: 10)
                                        .padding(.horizontal, 4)
                                }
                            }
                            .padding(.vertical, 6)
                            Divider().background(Color.textMuted.opacity(0.15))
                        }
                    }
                    .shimmer()
                }
            }

            HStack {
                ProgressView().scaleEffect(0.7)
                Text("Loading entries...")
                    .font(.caption2).foregroundStyle(.textMuted)
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.bg.opacity(0.5))
        }
        .cardStyle()
        .accessibleLoadingPlaceholder("Loading backtest transactions")
    }
}

// MARK: - Shimmer Effect

struct ShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                LinearGradient(
                    colors: [.clear, Color.white.opacity(0.15), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .offset(x: phase * 300)
                .mask { content }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
            .onDisappear {
                phase = -1
            }
    }
}

extension View {
    func shimmer() -> some View {
        modifier(ShimmerModifier())
    }
}

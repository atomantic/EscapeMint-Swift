import WidgetKit
import SwiftUI

// MARK: - Timeline Provider

struct EscapeMintTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> PortfolioEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (PortfolioEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PortfolioEntry>) -> Void) {
        let entry = loadEntry()
        let nextUpdate = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date()
        completion(Timeline(entries: [entry], policy: .after(nextUpdate)))
    }

    private func loadEntry() -> PortfolioEntry {
        // Check the lock first: while it is on, the snapshot is redacted and
        // opening the app cannot change that, so "open the app" would mislead.
        if WidgetSnapshotTransport.externalPortfolioAccessIsLocked { return .locked }
        guard let snapshot = WidgetSnapshotTransport.readSnapshot() else { return .noData }
        return PortfolioEntry(snapshot: snapshot)
    }
}

// MARK: - Widget Entry

struct PortfolioEntry: TimelineEntry {
    let date: Date
    let totalValue: Double
    let totalGainUsd: Double
    let totalGainPct: Double
    let activeFunds: Int
    let actionableCount: Int
    let topFunds: [WidgetFundSnapshot]
    let state: WidgetEntryState
    private let snapshot: WidgetSnapshot?

    init(snapshot: WidgetSnapshot) {
        self.date = snapshot.updatedAt
        self.totalValue = snapshot.totalValue
        self.totalGainUsd = snapshot.totalGainUsd
        self.totalGainPct = snapshot.totalGainPct
        self.activeFunds = snapshot.activeFunds
        self.actionableCount = snapshot.actionableCount
        self.topFunds = snapshot.topFunds
        self.state = .loaded
        self.snapshot = snapshot
    }

    private init(state: WidgetEntryState) {
        self.date = Date()
        self.totalValue = state == .placeholder ? 12345.67 : 0
        self.totalGainUsd = state == .placeholder ? 1234.56 : 0
        self.totalGainPct = state == .placeholder ? 11.1 : 0
        self.activeFunds = state == .placeholder ? 5 : 0
        self.actionableCount = state == .placeholder ? 2 : 0
        self.topFunds = state == .placeholder ? [
            WidgetFundSnapshot(ticker: "BTC", platform: "Coinbase", value: 5000, gainPct: 15.2, isDueForAction: true, recommendedAction: "BUY", recommendedAmount: 150),
            WidgetFundSnapshot(ticker: "TQQQ", platform: "Robinhood", value: 3000, gainPct: 8.5, isDueForAction: false, recommendedAction: nil, recommendedAmount: nil),
            WidgetFundSnapshot(ticker: "SPXL", platform: "Robinhood", value: 2500, gainPct: 5.3, isDueForAction: true, recommendedAction: "BUY", recommendedAmount: 100),
            WidgetFundSnapshot(ticker: "CASH", platform: "Robinhood", value: 2000, gainPct: 3.2, isDueForAction: false, recommendedAction: nil, recommendedAmount: nil),
            WidgetFundSnapshot(ticker: "ETH", platform: "Coinbase", value: 1500, gainPct: -2.1, isDueForAction: true, recommendedAction: "BUY", recommendedAmount: 75),
        ] : []
        self.state = state
        self.snapshot = nil
    }

    static let placeholder = PortfolioEntry(state: .placeholder)
    static let noData = PortfolioEntry(state: .noData)
    static let locked = PortfolioEntry(state: .locked)

    var showsEmptyState: Bool {
        state.showsEmptyState(snapshot: snapshot)
    }

    var emptyMessage: String {
        state.emptyMessage(snapshot: snapshot)
    }

    var fundCountLabel: String {
        if let snapshot {
            return snapshot.widgetFundCountLabel
        }
        return "\(activeFunds) fund\(activeFunds == 1 ? "" : "s")"
    }

    var noActiveFundsMessage: String {
        snapshot?.widgetNoActiveFundsMessage ?? "All funds closed"
    }
}

// WidgetSnapshot and WidgetFundSnapshot are defined in Shared/WidgetSnapshotModels.swift

// MARK: - Widget Due Indicator Palette
// Brand (.mint, .mintDark), gain/loss (Color.gain), and action badge colors
// (Color.backgroundForAction) are shared from Shared/DesignTokens.swift.

private enum WidgetPalette {
    // High-contrast "due" warning foreground and badge fill for widget surfaces.
    static let due = Color.widgetDue
    static let dueBadge = Color.widgetDueBadge
}

private extension View {
    /// Group a fund row into a single VoiceOver element with a concise spoken label,
    /// while preserving `.redacted(reason: .placeholder)` behavior so placeholder rows
    /// do not leak unredacted custom labels.
    @ViewBuilder
    func widgetFundAccessibility(fund: WidgetFundSnapshot, isPlaceholder: Bool) -> some View {
        if isPlaceholder {
            self.accessibilityElement(children: .combine)
        } else {
            self
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(widgetFundAccessibilityLabel(fund))
        }
    }
}

@MainActor
@ViewBuilder
private func widgetFundRowLink<Content: View>(
    for fund: WidgetFundSnapshot,
    isPlaceholder: Bool,
    @ViewBuilder content: () -> Content
) -> some View {
    if !isPlaceholder, let fundId = fund.fundId, !fundId.isEmpty {
        Link(destination: EscapeMintDeepLink.fundURL(id: fundId)) {
            content()
                .foregroundStyle(.primary)
        }
        .widgetFundAccessibility(fund: fund, isPlaceholder: false)
    } else {
        content()
            .widgetFundAccessibility(fund: fund, isPlaceholder: isPlaceholder)
    }
}

// MARK: - Empty State View

private struct WidgetEmptyState: View {
    @Environment(\.widgetFamily) var family
    let entry: PortfolioEntry

    var body: some View {
        VStack(spacing: family == .systemSmall ? 8 : 12) {
            Group {
                if entry.state == .locked {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "leaf.fill")
                        .foregroundStyle(.mint)
                }
            }
            .font(family == .systemSmall ? .title3 : .title2)
            .accessibilityHidden(true)
            Text("EscapeMint")
                .font(family == .systemSmall ? .caption : .callout)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            Text(entry.emptyMessage)
                .font(family == .systemSmall ? .caption2 : .caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shared Components

private struct WidgetBranding: View {
    var font: Font = .caption
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "leaf.fill")
                .foregroundStyle(.mint)
                .font(.subheadline)
                .accessibilityHidden(true)
            Text("EscapeMint")
                .font(font).fontWeight(.semibold)
                .foregroundStyle(.secondary)
        }
    }
}

private struct GainChangeView: View {
    let pct: Double
    var font: Font = .subheadline
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: pct >= 0 ? "arrow.up.right" : "arrow.down.right")
                .font(.caption)
                .accessibilityHidden(true)
            Text(formatWidgetGainPct(pct))
                .font(font).fontWeight(.medium)
        }
        .foregroundStyle(Color.gain(pct))
    }
}

// Compact currency formatting is provided by formatWidgetCurrency in
// Shared/WidgetSnapshotModels.swift (shared with the main app target).

// MARK: - Widget Views

struct SmallWidgetView: View {
    let entry: PortfolioEntry

    var body: some View {
        Group {
            if entry.showsEmptyState {
                WidgetEmptyState(entry: entry)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "leaf.fill")
                            .foregroundStyle(.mint)
                            .font(.caption2)
                            .accessibilityHidden(true)
                        if entry.actionableCount > 0 {
                            Spacer()
                            Text("\(entry.actionableCount) due")
                                .font(.caption2).fontWeight(.semibold)
                                .foregroundStyle(WidgetPalette.due)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(formatWidgetCurrency(entry.totalValue))
                        .font(.largeTitle).fontWeight(.bold)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    HStack(spacing: 3) {
                        Image(systemName: entry.totalGainPct >= 0 ? "arrow.up.right" : "arrow.down.right")
                            .font(.caption2)
                            .accessibilityHidden(true)
                        Text(formatWidgetGainPct(entry.totalGainPct))
                            .font(.subheadline).fontWeight(.medium)
                    }
                    .foregroundStyle(Color.gain(entry.totalGainPct))
                    Spacer(minLength: 0)
                    Text(entry.fundCountLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .redacted(reason: entry.state == .placeholder ? .placeholder : [])
            }
        }
    }
}

struct MediumWidgetView: View {
    let entry: PortfolioEntry
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if entry.showsEmptyState {
                WidgetEmptyState(entry: entry)
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        WidgetBranding()
                        Spacer()
                        Text(formatWidgetCurrency(entry.totalValue))
                            .font(.title).fontWeight(.bold)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        GainChangeView(pct: entry.totalGainPct)
                        if entry.actionableCount > 0 {
                            Text("\(entry.actionableCount) action\(entry.actionableCount == 1 ? "" : "s") due")
                                .font(.caption)
                                .foregroundStyle(WidgetPalette.due)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        let rowLimit = WidgetLayoutBudget.mediumRowLimit(for: dynamicTypeSize)
                        ForEach(Array(entry.topFunds.prefix(rowLimit).enumerated()), id: \.offset) { _, fund in
                            widgetFundRowLink(for: fund, isPlaceholder: entry.state == .placeholder) {
                                HStack(spacing: 4) {
                                    if fund.isDueForAction {
                                        Image(systemName: "exclamationmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(WidgetPalette.due)
                                            .accessibilityHidden(true)
                                    }
                                    Text(fund.ticker)
                                        .font(.subheadline).fontWeight(.semibold)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                    Spacer(minLength: 4)
                                    Text(formatWidgetCurrency(fund.value))
                                        .font(.caption)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                    Text(formatWidgetGainPct(fund.gainPct))
                                        .font(.caption)
                                        .foregroundStyle(Color.gain(fund.gainPct))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                }
                            }
                        }
                        if entry.topFunds.isEmpty {
                            Text(entry.noActiveFundsMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .redacted(reason: entry.state == .placeholder ? .placeholder : [])
            }
        }
    }
}

struct LargeWidgetView: View {
    let entry: PortfolioEntry
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if entry.showsEmptyState {
                WidgetEmptyState(entry: entry)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            WidgetBranding(font: .subheadline)
                            Spacer()
                            if entry.actionableCount > 0 {
                                Text("\(entry.actionableCount) due")
                                    .font(.subheadline).fontWeight(.medium)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(WidgetPalette.dueBadge, in: .rect(cornerRadius: 8))
                            }
                        }

                        Text(formatWidgetCurrency(entry.totalValue))
                            .font(.largeTitle).fontWeight(.bold)
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Image(systemName: entry.totalGainPct >= 0 ? "arrow.up.right" : "arrow.down.right")
                                .font(.subheadline)
                                .accessibilityHidden(true)
                            Text(formatWidgetSignedCurrency(entry.totalGainUsd))
                                .font(.title3)
                            Text("(\(formatWidgetGainPct(entry.totalGainPct)))")
                                .font(.title3)
                        }
                        .foregroundStyle(Color.gain(entry.totalGainPct))
                    }
                    .accessibilityElement(children: .combine)

                    Divider()

                    let rowLimit = WidgetLayoutBudget.largeRowLimit(for: dynamicTypeSize)
                    ForEach(Array(entry.topFunds.prefix(rowLimit).enumerated()), id: \.offset) { _, fund in
                        widgetFundRowLink(for: fund, isPlaceholder: entry.state == .placeholder) {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(fund.ticker)
                                        .font(.body).fontWeight(.semibold)
                                    Text(fund.platform)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(formatWidgetCurrency(fund.value))
                                        .font(.body)
                                    Text(formatWidgetGainPct(fund.gainPct))
                                        .font(.caption)
                                        .foregroundStyle(Color.gain(fund.gainPct))
                                }
                                if fund.isDueForAction, let action = fund.recommendedAction {
                                    let isNeutral = !["BUY", "DEPOSIT", "SELL", "WITHDRAW"].contains(action.uppercased())
                                    Text(action)
                                        .font(.caption).fontWeight(.bold)
                                        .foregroundStyle(isNeutral ? Color.primary : Color.onAccentFill)
                                        .padding(.horizontal, 6).padding(.vertical, 3)
                                        .background(Color.backgroundForAction(action))
                                        .clipShape(.rect(cornerRadius: 4))
                                }
                            }
                        }
                    }

                    if entry.topFunds.isEmpty {
                        Spacer()
                        Text(entry.noActiveFundsMessage)
                            .font(.body).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                        Spacer()
                    } else {
                        Spacer(minLength: 0)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text(entry.fundCountLabel)
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(formatWidgetFreshness(entry.date))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.fundCountLabel)
                                .font(.caption).foregroundStyle(.secondary)
                            Text(formatWidgetFreshness(entry.date))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .redacted(reason: entry.state == .placeholder ? .placeholder : [])
            }
        }
    }
}

// MARK: - Widget Configuration

struct EscapeMintWidget: Widget {
    let kind: String = "EscapeMintWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: EscapeMintTimelineProvider()) { entry in
            WidgetContentView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Portfolio")
        .description("Track your portfolio value and DCA actions.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct WidgetContentView: View {
    let entry: PortfolioEntry
    @Environment(\.widgetFamily) var family

    var body: some View {
        Group {
            switch family {
            case .systemSmall: SmallWidgetView(entry: entry)
            case .systemMedium: MediumWidgetView(entry: entry)
            case .systemLarge: LargeWidgetView(entry: entry)
            default: SmallWidgetView(entry: entry)
            }
        }
        .widgetURL(EscapeMintDeepLink.dashboardURL)
    }
}

// MARK: - Widget Bundle

@main
struct EscapeMintWidgetBundle: WidgetBundle {
    var body: some Widget {
        EscapeMintWidget()
    }
}

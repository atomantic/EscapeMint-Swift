import WidgetKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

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
    let state: EntryState

    enum EntryState {
        case loaded
        case noData
        case locked
        case placeholder

        var isEmpty: Bool { self == .noData || self == .locked }
    }

    init(snapshot: WidgetSnapshot) {
        self.date = snapshot.updatedAt
        self.totalValue = snapshot.totalValue
        self.totalGainUsd = snapshot.totalGainUsd
        self.totalGainPct = snapshot.totalGainPct
        self.activeFunds = snapshot.activeFunds
        self.actionableCount = snapshot.actionableCount
        self.topFunds = snapshot.topFunds
        self.state = .loaded
    }

    private init(state: EntryState) {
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
    }

    static let placeholder = PortfolioEntry(state: .placeholder)
    static let noData = PortfolioEntry(state: .noData)
    static let locked = PortfolioEntry(state: .locked)

    var emptyMessage: String {
        state == .locked ? "Portfolio hidden while app lock is on" : "Open the app to\nload your portfolio"
    }
}

// WidgetSnapshot and WidgetFundSnapshot are defined in Shared/WidgetSnapshotModels.swift

// MARK: - Adaptive AA Color Palette

private enum WidgetPalette {
    private static func adaptive(
        light: (r: CGFloat, g: CGFloat, b: CGFloat),
        dark: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) -> Color {
        #if canImport(UIKit)
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: 1)
        })
        #elseif canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: 1)
        })
        #else
        Color(red: light.r / 255, green: light.g / 255, blue: light.b / 255)
        #endif
    }

    // Foreground colors meeting WCAG 2.2 AA (>= 4.5:1) on light (#F2F2F7, #FFFFFF)
    // and dark (#2C2C2E, #1C1C1E) widget surfaces.
    static let positive = adaptive(light: (4, 120, 87), dark: (74, 222, 128))
    static let negative = adaptive(light: (185, 28, 28), dark: (248, 113, 113))
    static let due = adaptive(light: (194, 65, 12), dark: (251, 191, 36))

    // High-contrast badge fills behind `.white` text (>= 4.5:1).
    static let dueBadge = Color(red: 194 / 255, green: 65 / 255, blue: 12 / 255)
    static let buyBadge = Color(red: 4 / 255, green: 120 / 255, blue: 87 / 255)
    static let sellBadge = Color(red: 185 / 255, green: 28 / 255, blue: 28 / 255)
    static let neutralBadge = Color(red: 75 / 255, green: 85 / 255, blue: 99 / 255)

    static func gain(_ value: Double) -> Color {
        value >= 0 ? positive : negative
    }

    static func actionBadge(for action: String) -> Color {
        switch action {
        case "BUY": return buyBadge
        case "SELL": return sellBadge
        default: return neutralBadge
        }
    }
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
                .foregroundColor(.primary)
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
    let message: String

    var body: some View {
        VStack(spacing: family == .systemSmall ? 8 : 12) {
            Image(systemName: "leaf.fill")
                .font(family == .systemSmall ? .title3 : .title2)
                .foregroundColor(.mint)
                .accessibilityHidden(true)
            Text("EscapeMint")
                .font(family == .systemSmall ? .caption : .callout)
                .fontWeight(.semibold)
                .foregroundColor(.secondary)
            Text(message)
                .font(family == .systemSmall ? .caption2 : .caption)
                .foregroundColor(.secondary)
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
                .foregroundColor(.mint)
                .font(.subheadline)
                .accessibilityHidden(true)
            Text("EscapeMint")
                .font(font).fontWeight(.semibold)
                .foregroundColor(.secondary)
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
        .foregroundColor(WidgetPalette.gain(pct))
    }
}

// Compact currency formatting is provided by formatWidgetCurrency in
// Shared/WidgetSnapshotModels.swift (shared with the main app target).

// MARK: - Widget Views

struct SmallWidgetView: View {
    let entry: PortfolioEntry

    var body: some View {
        Group {
            if entry.state.isEmpty {
                WidgetEmptyState(message: entry.emptyMessage)
            } else if entry.state == .loaded && entry.activeFunds == 0 {
                WidgetEmptyState(message: "Open the app to\nadd funds")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "leaf.fill")
                            .foregroundColor(.mint)
                            .font(.caption2)
                            .accessibilityHidden(true)
                        if entry.actionableCount > 0 {
                            Spacer()
                            Text("\(entry.actionableCount) due")
                                .font(.caption2).fontWeight(.semibold)
                                .foregroundColor(WidgetPalette.due)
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
                    .foregroundColor(WidgetPalette.gain(entry.totalGainPct))
                    Spacer(minLength: 0)
                    Text("\(entry.activeFunds) fund\(entry.activeFunds == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .accessibilityElement(children: .combine)
                .redacted(reason: entry.state == .placeholder ? .placeholder : [])
            }
        }
    }
}

struct MediumWidgetView: View {
    let entry: PortfolioEntry

    var body: some View {
        Group {
            if entry.state.isEmpty {
                WidgetEmptyState(message: entry.emptyMessage)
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
                                .foregroundColor(WidgetPalette.due)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(entry.topFunds.prefix(3).enumerated()), id: \.offset) { _, fund in
                            widgetFundRowLink(for: fund, isPlaceholder: entry.state == .placeholder) {
                                HStack {
                                    Text(fund.ticker)
                                        .font(.subheadline).fontWeight(.semibold)
                                    Spacer()
                                    Text(formatWidgetCurrency(fund.value))
                                        .font(.caption)
                                    Text(formatWidgetGainPct(fund.gainPct))
                                        .font(.caption)
                                        .foregroundColor(WidgetPalette.gain(fund.gainPct))
                                }
                            }
                        }
                        if entry.topFunds.isEmpty {
                            Text("No funds yet")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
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

    var body: some View {
        Group {
            if entry.state.isEmpty {
                WidgetEmptyState(message: entry.emptyMessage)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            WidgetBranding(font: .subheadline)
                            Spacer()
                            if entry.actionableCount > 0 {
                                Text("\(entry.actionableCount) due")
                                    .font(.subheadline).fontWeight(.medium)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(WidgetPalette.dueBadge).cornerRadius(8)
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
                        .foregroundColor(WidgetPalette.gain(entry.totalGainPct))
                    }
                    .accessibilityElement(children: .combine)

                    Divider()

                    ForEach(Array(entry.topFunds.prefix(7).enumerated()), id: \.offset) { _, fund in
                        widgetFundRowLink(for: fund, isPlaceholder: entry.state == .placeholder) {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(fund.ticker)
                                        .font(.body).fontWeight(.semibold)
                                    Text(fund.platform)
                                        .font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(formatWidgetCurrency(fund.value))
                                        .font(.body)
                                    Text(formatWidgetGainPct(fund.gainPct))
                                        .font(.caption)
                                        .foregroundColor(WidgetPalette.gain(fund.gainPct))
                                }
                                if fund.isDueForAction, let action = fund.recommendedAction {
                                    Text(action)
                                        .font(.caption).fontWeight(.bold)
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 6).padding(.vertical, 3)
                                        .background(WidgetPalette.actionBadge(for: action))
                                        .cornerRadius(4)
                                }
                            }
                        }
                    }

                    if entry.topFunds.isEmpty {
                        Spacer()
                        Text("Open the app to add funds")
                            .font(.body).foregroundColor(.secondary)
                            .frame(maxWidth: .infinity)
                        Spacer()
                    } else {
                        Spacer(minLength: 0)
                        HStack {
                            Text("\(entry.activeFunds) fund\(entry.activeFunds == 1 ? "" : "s")")
                                .font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text(entry.date, style: .relative)
                                .font(.caption).foregroundColor(.secondary)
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

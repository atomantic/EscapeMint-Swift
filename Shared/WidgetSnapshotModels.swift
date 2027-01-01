import Foundation
import SwiftUI

// MARK: - Shared Widget Snapshot Models
//
// Single source of truth for the data written by WidgetDataProvider (main app)
// and read by EscapeMintTimelineProvider (widget extension).
//
// JSON wire format: default synthesized CodingKeys (camelCase field names).
// Do NOT rename fields without migrating stored snapshots in the App Group container.

/// Lifecycle state of a portfolio represented by a `WidgetSnapshot`, shared
/// across widgets and Siri / App Intents so empty, all-closed, and active
/// portfolios are classified consistently.
enum WidgetPortfolioState: Equatable, Sendable {
    case empty
    case allClosed
    case active
}

/// Shared snapshot freshness metadata used by both widgets and Siri / App Intents.
struct WidgetSnapshotFreshness: Equatable, Sendable {
    /// `true` when `updatedAt` falls on the same calendar day as `now`.
    let isSameDay: Bool
    /// Human-readable label formatted via `formatWidgetFreshness(_:relativeTo:calendar:locale:)`,
    /// e.g. `"Updated 9:05 AM"` (same day) or `"Updated Oct 14"` (prior day).
    let label: String

    var isStale: Bool { !isSameDay }

    init(
        updatedAt: Date,
        relativeTo now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) {
        self.isSameDay = calendar.isDate(updatedAt, inSameDayAs: now)
        self.label = formatWidgetFreshness(
            updatedAt,
            relativeTo: now,
            calendar: calendar,
            locale: locale
        )
    }
}

struct WidgetSnapshot: Codable, Sendable {
    let totalValue: Double
    let totalGainUsd: Double
    /// Whole percent: 15 means 15%.
    let totalGainPct: Double
    let activeFunds: Int
    /// Optional for backward compatibility with App Group snapshots written before
    /// all-closed portfolios were distinguished from genuinely empty portfolios.
    let totalFunds: Int?
    let actionableCount: Int
    let topFunds: [WidgetFundSnapshot]
    /// Optional for backward compatibility with App Group snapshots written before
    /// the portfolio-wide top performer was stored separately from `topFunds`.
    let topPerformer: WidgetFundSnapshot?
    let updatedAt: Date

    init(
        totalValue: Double,
        totalGainUsd: Double,
        totalGainPct: Double,
        activeFunds: Int,
        totalFunds: Int? = nil,
        actionableCount: Int,
        topFunds: [WidgetFundSnapshot],
        topPerformer: WidgetFundSnapshot? = nil,
        updatedAt: Date
    ) {
        self.totalValue = totalValue
        self.totalGainUsd = totalGainUsd
        self.totalGainPct = totalGainPct
        self.activeFunds = activeFunds
        self.totalFunds = totalFunds
        self.actionableCount = actionableCount
        self.topFunds = topFunds
        self.topPerformer = topPerformer
        self.updatedAt = updatedAt
    }

    /// Classifies the portfolio represented by this snapshot:
    /// - `.active`: at least one active fund or non-empty `topFunds`
    /// - `.allClosed`: no active funds, but either `totalFunds > 0` or legacy
    ///   non-zero historical totals (`totalValue != 0 || totalGainUsd != 0 || totalGainPct != 0`)
    /// - `.empty`: no active funds, no closed funds, and all totals are zero
    var portfolioState: WidgetPortfolioState {
        if activeFunds > 0 || !topFunds.isEmpty {
            return .active
        }
        if let totalFunds, totalFunds > 0 {
            return .allClosed
        }
        if totalValue != 0 || totalGainUsd != 0 || totalGainPct != 0 {
            return .allClosed
        }
        return .empty
    }

    /// Number of closed funds when `totalFunds` is recorded in the snapshot.
    var closedFunds: Int {
        guard let totalFunds else { return 0 }
        return max(0, totalFunds - activeFunds)
    }

    /// Returns `true` only when the portfolio has no funds and no historical totals to display.
    /// Distinguishes a genuinely empty portfolio from an all-closed portfolio that still carries
    /// closed funds or historical gains (`totalGainUsd`, `totalValue`, `totalGainPct`).
    var isPortfolioEmpty: Bool {
        portfolioState == .empty
    }

    /// Concise fund count / status label for compact widget footers (`SmallWidgetView`, `LargeWidgetView`).
    var widgetFundCountLabel: String {
        switch portfolioState {
        case .active:
            let count = max(activeFunds, topFunds.count)
            return "\(count) fund\(count == 1 ? "" : "s")"
        case .allClosed:
            if closedFunds > 0 {
                return "\(closedFunds) closed fund\(closedFunds == 1 ? "" : "s")"
            }
            return "All funds closed"
        case .empty:
            return "0 funds"
        }
    }

    /// Secondary copy shown in `MediumWidgetView` and `LargeWidgetView` when the
    /// portfolio is not empty (`showsEmptyState == false`) but has no active rows in `topFunds`.
    var widgetNoActiveFundsMessage: String {
        switch portfolioState {
        case .allClosed:
            return "All funds closed"
        case .active:
            return "No active holdings"
        case .empty:
            return "Open the app to add funds"
        }
    }

    /// Evaluates whether this snapshot was updated on the same calendar day as `now`
    /// and formats its freshness label via `formatWidgetFreshness`.
    func freshness(
        relativeTo now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> WidgetSnapshotFreshness {
        WidgetSnapshotFreshness(
            updatedAt: updatedAt,
            relativeTo: now,
            calendar: calendar,
            locale: locale
        )
    }

    /// Compares all payload fields except `updatedAt` so unchanged snapshots skip disk I/O.
    func hasSameContent(as other: WidgetSnapshot) -> Bool {
        totalValue == other.totalValue
            && totalGainUsd == other.totalGainUsd
            && totalGainPct == other.totalGainPct
            && activeFunds == other.activeFunds
            && totalFunds == other.totalFunds
            && actionableCount == other.actionableCount
            && topFunds == other.topFunds
            && topPerformer == other.topPerformer
    }
}

/// Lifecycle state of a widget timeline entry, shared between the widget extension
/// and unit tests so empty-state and message routing are tested directly.
enum WidgetEntryState: Equatable, Sendable {
    case loaded
    case noData
    case locked
    case placeholder

    var isEmpty: Bool { self == .noData || self == .locked }

    /// Whether the widget should render its empty/locked state instead of portfolio metrics.
    func showsEmptyState(snapshot: WidgetSnapshot?) -> Bool {
        switch self {
        case .noData, .locked:
            return true
        case .placeholder:
            return false
        case .loaded:
            return snapshot?.isPortfolioEmpty ?? true
        }
    }

    /// Copy displayed inside `WidgetEmptyState` for this entry state.
    func emptyMessage(snapshot: WidgetSnapshot?) -> String {
        switch self {
        case .locked:
            return "Portfolio hidden while app lock is on"
        case .loaded where snapshot?.isPortfolioEmpty ?? true:
            return "Open the app to\nadd funds"
        case .noData, .loaded, .placeholder:
            return "Open the app to\nload your portfolio"
        }
    }
}

struct WidgetFundSnapshot: Codable, Equatable, Sendable {
    /// Optional for backward compatibility with App Group snapshots written before deep linking.
    let fundId: String?
    let ticker: String
    let platform: String
    let value: Double
    /// Whole percent: 15 means 15%.
    let gainPct: Double
    let isDueForAction: Bool
    let recommendedAction: String?
    let recommendedAmount: Double?

    init(
        fundId: String? = nil,
        ticker: String,
        platform: String,
        value: Double,
        gainPct: Double,
        isDueForAction: Bool,
        recommendedAction: String?,
        recommendedAmount: Double?
    ) {
        self.fundId = fundId
        self.ticker = ticker
        self.platform = platform
        self.value = value
        self.gainPct = gainPct
        self.isDueForAction = isDueForAction
        self.recommendedAction = recommendedAction
        self.recommendedAmount = recommendedAmount
    }
}

// MARK: - Widget & App Deep Links

/// Shared custom-URL routing between the widget extension and main app.
enum EscapeMintDeepLink: Equatable, Sendable {
    static let scheme = "escapemint"

    case dashboard
    case fund(id: String)

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .dashboard:
            components.host = "dashboard"
        case .fund(let id):
            components.host = "fund"
            components.path = "/\(id)"
        }
        return components.url ?? URL(string: "\(Self.scheme)://dashboard")!
    }

    static var dashboardURL: URL { EscapeMintDeepLink.dashboard.url }

    static func fundURL(id: String) -> URL {
        EscapeMintDeepLink.fund(id: id).url
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        switch url.host(percentEncoded: false)?.lowercased() {
        case "dashboard", nil, "":
            self = .dashboard
        case "fund":
            let rawId = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rawId.isEmpty else { return nil }
            self = .fund(id: rawId)
        default:
            return nil
        }
    }
}

// MARK: - Widget Currency Formatter
//
// Compact currency display for space-constrained widget surfaces.
// Values >= $1,000 are shown without cents ($1,234); smaller values show nonzero cents ($9.99).
// Uses NumberFormatter (not the K/M suffix approach in app's formatCurrencyCompact)
// to preserve the locale-correct currency symbol and thousands separator.
//
// NumberFormatter is documented as thread-safe for reads after initial construction.
// Formatters are module-private statics so they are initialised once at first use.

private let _widgetCurrencyFormatterFull: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.currencyCode = "USD"
    f.maximumFractionDigits = 2
    return f
}()

private let _widgetCurrencyFormatterCompact: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.currencyCode = "USD"
    f.maximumFractionDigits = 0
    return f
}()

/// Format a dollar amount for compact widget display.
/// - Values ≥ $1,000 drop the cents for brevity (e.g. "$1,234").
/// - Values < $1,000 keep nonzero cents (e.g. "$9.99", "$42").
func formatWidgetCurrency(_ value: Double) -> String {
    let formatter = value >= 1000 ? _widgetCurrencyFormatterCompact : _widgetCurrencyFormatterFull
    return currencyString(value, using: formatter)
}

// MARK: - Widget Accessibility & Signed Value Formatters

/// Format a percentage gain/loss with an explicit leading `+` or `-` sign
/// (e.g. `"+15.2%"`, `"-2.1%"`, `"+0.0%"`) so direction is conveyed without relying
/// solely on color or decorative arrows.
func formatWidgetGainPct(_ pct: Double) -> String {
    let normalized = abs(pct) < 0.05 ? 0.0 : pct
    return String(format: "%+.1f%%", normalized)
}

/// Format a currency delta with an explicit leading `+` or `-` sign using compact
/// widget currency formatting for the magnitude (e.g. `"+$1,235"`, `"-$800"`, `"+$42.50"`).
func formatWidgetSignedCurrency(_ value: Double) -> String {
    let magnitude = formatWidgetCurrency(abs(value))
    if value < 0 && abs(value) >= 0.005 {
        return "-\(magnitude)"
    }
    return "+\(magnitude)"
}

/// Build a concise VoiceOver label for a widget fund row covering ticker,
/// platform (when present), value, signed gain percentage, and due action.
func widgetFundAccessibilityLabel(_ fund: WidgetFundSnapshot) -> String {
    var parts: [String] = [fund.ticker]
    let platform = fund.platform.trimmingCharacters(in: .whitespacesAndNewlines)
    if !platform.isEmpty {
        parts.append(platform)
    }
    parts.append(formatWidgetCurrency(fund.value))
    parts.append(formatWidgetGainPct(fund.gainPct))
    if fund.isDueForAction {
        let action = fund.recommendedAction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        parts.append(action.isEmpty ? "action due" : "\(action) due")
    }
    return parts.joined(separator: ", ")
}

/// Format a widget snapshot timestamp as a clear freshness label:
/// `"Updated <short time>"` when `updatedAt` is on the same calendar day as `now`,
/// or `"Updated <month day>"` for older dates.
func formatWidgetFreshness(
    _ updatedAt: Date,
    relativeTo now: Date = Date(),
    calendar: Calendar = .current,
    locale: Locale = .current
) -> String {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.locale = locale
    if calendar.isDate(updatedAt, inSameDayAs: now) {
        formatter.dateStyle = .none
        formatter.timeStyle = .short
    } else {
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
    }
    return "Updated \(formatter.string(from: updatedAt))"
}

// MARK: - Widget Dynamic Type Layout Budget

/// Adaptive row budget for fixed-frame widgets so enlarged Dynamic Type text
/// never clips the footer metadata (WCAG 2.2 SC 1.4.4 / SC 1.4.10).
enum WidgetLayoutBudget {
    static let defaultMediumRowCount = 3
    static let defaultLargeRowCount = 7

    static func mediumRowLimit(for dynamicTypeSize: DynamicTypeSize) -> Int {
        switch dynamicTypeSize {
        case .accessibility3, .accessibility4, .accessibility5:
            return 1
        case .accessibility1, .accessibility2:
            return 2
        default:
            return defaultMediumRowCount
        }
    }

    static func largeRowLimit(for dynamicTypeSize: DynamicTypeSize) -> Int {
        switch dynamicTypeSize {
        case .accessibility3, .accessibility4, .accessibility5:
            return 3
        case .accessibility1, .accessibility2:
            return 4
        default:
            return defaultLargeRowCount
        }
    }
}

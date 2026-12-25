import Foundation

// MARK: - Shared Widget Snapshot Models
//
// Single source of truth for the data written by WidgetDataProvider (main app)
// and read by EscapeMintTimelineProvider (widget extension).
//
// JSON wire format: default synthesized CodingKeys (camelCase field names).
// Do NOT rename fields without migrating stored snapshots in the App Group container.

struct WidgetSnapshot: Codable, Sendable {
    let totalValue: Double
    let totalGainUsd: Double
    /// Whole percent: 15 means 15%.
    let totalGainPct: Double
    let activeFunds: Int
    let actionableCount: Int
    let topFunds: [WidgetFundSnapshot]
    let updatedAt: Date

    /// Compares all payload fields except `updatedAt` so unchanged snapshots skip disk I/O.
    func hasSameContent(as other: WidgetSnapshot) -> Bool {
        totalValue == other.totalValue
            && totalGainUsd == other.totalGainUsd
            && totalGainPct == other.totalGainPct
            && activeFunds == other.activeFunds
            && actionableCount == other.actionableCount
            && topFunds == other.topFunds
    }
}

struct WidgetFundSnapshot: Codable, Equatable, Sendable {
    let ticker: String
    let platform: String
    let value: Double
    /// Whole percent: 15 means 15%.
    let gainPct: Double
    let isDueForAction: Bool
    let recommendedAction: String?
    let recommendedAmount: Double?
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

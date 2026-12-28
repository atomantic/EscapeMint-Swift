import Foundation

/// Pure presentation logic for the App Intents / Siri Shortcuts surfaces.
///
/// The intents themselves are thin wrappers that read the shared `WidgetSnapshot`
/// from the App Group container and hand it here for phrasing. Keeping the wording
/// in pure functions lets us unit-test the spoken/displayed strings without the
/// AppIntents framework or a live store, and keeps the intent files trivial.
enum PortfolioVoiceSummary {
    /// Spoken/written answer for "What's my portfolio value?".
    static func portfolioValue(_ snapshot: WidgetSnapshot?) -> String {
        guard let snapshot, hasData(snapshot) else { return noDataMessage }
        let value = formatWidgetCurrency(snapshot.totalValue)
        let direction = snapshot.totalGainUsd >= 0 ? "up" : "down"
        let gain = formatWidgetCurrency(abs(snapshot.totalGainUsd))
        let pct = String(format: "%.1f%%", abs(snapshot.totalGainPct))
        return "Your portfolio is worth \(value), \(direction) \(gain) (\(pct)) overall."
    }

    /// Spoken/written answer for "Show my top performer". Picks the fund with the
    /// highest gain percentage among the snapshot's tracked funds.
    static func topPerformer(_ snapshot: WidgetSnapshot?) -> String {
        guard let top = topPerformingFund(snapshot) else { return noDataMessage }
        let value = formatWidgetCurrency(top.value)
        let pct = String(format: "%+.1f%%", top.gainPct)
        return "Your top performer is \(top.ticker) on \(top.platform), \(pct) at \(value)."
    }

    /// The fund used by `topPerformer`, exposed so the intent can also surface
    /// structured fields if it wants. Prefers the portfolio-wide `topPerformer`
    /// stored in the snapshot, falling back to scanning `topFunds` for legacy snapshots.
    static func topPerformingFund(_ snapshot: WidgetSnapshot?) -> WidgetFundSnapshot? {
        if let topPerformer = snapshot?.topPerformer {
            return topPerformer
        }
        return snapshot?.topFunds.max { lhs, rhs in
            if lhs.gainPct == rhs.gainPct { return lhs.value < rhs.value }
            return lhs.gainPct < rhs.gainPct
        }
    }

    /// Spoken/written answer for the portfolio briefing: time-of-day greeting,
    /// value, overall gain, and how many funds are due for a DCA action today.
    static func morningSummary(
        _ snapshot: WidgetSnapshot?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        guard let snapshot, hasData(snapshot) else { return noDataMessage }
        let value = formatWidgetCurrency(snapshot.totalValue)
        let direction = snapshot.totalGainPct >= 0 ? "up" : "down"
        let pct = String(format: "%.1f%%", abs(snapshot.totalGainPct))
        let fundsWord = snapshot.activeFunds == 1 ? "fund" : "funds"

        var summary = "\(greeting(for: now, calendar: calendar)). Your portfolio is worth \(value), \(direction) \(pct), across \(snapshot.activeFunds) \(fundsWord)."

        if snapshot.actionableCount > 0 {
            let actionWord = snapshot.actionableCount == 1 ? "action is" : "actions are"
            summary += " \(snapshot.actionableCount) \(actionWord) due today."
            if let example = dueActionExample(in: snapshot.topFunds) {
                summary += example
            }
        } else {
            summary += " No DCA actions are due today."
        }
        return summary
    }

    private static func greeting(for date: Date, calendar: Calendar) -> String {
        switch calendar.component(.hour, from: date) {
        case ..<12:
            return "Good morning"
        case 12..<17:
            return "Good afternoon"
        default:
            return "Good evening"
        }
    }

    private static func dueActionExample(in topFunds: [WidgetFundSnapshot]) -> String? {
        for fund in topFunds where fund.isDueForAction {
            guard let rawAction = fund.recommendedAction else { continue }
            let action = rawAction.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { continue }
            let amount = fund.recommendedAmount.map { ", around \(formatWidgetCurrency($0))" } ?? ""
            return " For example, \(action) \(fund.ticker)\(amount)."
        }
        return nil
    }

    /// A snapshot is meaningful once the user has any funds or a non-zero value.
    private static func hasData(_ snapshot: WidgetSnapshot) -> Bool {
        snapshot.activeFunds > 0 || snapshot.totalValue != 0
    }

    static let noDataMessage = "Open EscapeMint to load your portfolio first, then ask again."
}

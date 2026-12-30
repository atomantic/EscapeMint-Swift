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
        portfolioValue(snapshot, now: Date(), calendar: .current, locale: .current)
    }

    /// Spoken/written answer for "What's my portfolio value?" evaluated relative to `now`.
    static func portfolioValue(
        _ snapshot: WidgetSnapshot?,
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        guard let snapshot else { return noDataMessage }
        let freshness = snapshot.freshness(relativeTo: now, calendar: calendar, locale: locale)

        var phrase: String
        switch snapshot.portfolioState {
        case .empty:
            return noDataMessage
        case .allClosed:
            if snapshot.totalValue != 0 {
                let value = formatWidgetCurrency(snapshot.totalValue)
                let direction = snapshot.totalGainUsd >= 0 ? "up" : "down"
                let gain = formatWidgetCurrency(abs(snapshot.totalGainUsd))
                let pct = String(format: "%.1f%%", abs(snapshot.totalGainPct))
                phrase = "All funds in your portfolio are closed. Your portfolio value is \(value), \(direction) \(gain) (\(pct)) overall."
            } else {
                phrase = "All funds in your portfolio are closed, \(closedRealizedGainPhrase(for: snapshot))."
            }
        case .active:
            let value = formatWidgetCurrency(snapshot.totalValue)
            let direction = snapshot.totalGainUsd >= 0 ? "up" : "down"
            let gain = formatWidgetCurrency(abs(snapshot.totalGainUsd))
            let pct = String(format: "%.1f%%", abs(snapshot.totalGainPct))
            phrase = "Your portfolio is worth \(value), \(direction) \(gain) (\(pct)) overall."
        }

        if freshness.isStale {
            phrase += " \(freshness.label). Open EscapeMint to refresh."
        }
        return phrase
    }

    /// Spoken/written answer for "Show my top performer". Picks the fund with the
    /// highest gain percentage among the snapshot's tracked funds.
    static func topPerformer(_ snapshot: WidgetSnapshot?) -> String {
        topPerformer(snapshot, now: Date(), calendar: .current, locale: .current)
    }

    /// Spoken/written answer for "Show my top performer" evaluated relative to `now`.
    static func topPerformer(
        _ snapshot: WidgetSnapshot?,
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        guard let snapshot else { return noDataMessage }
        let freshness = snapshot.freshness(relativeTo: now, calendar: calendar, locale: locale)

        var phrase: String
        switch snapshot.portfolioState {
        case .empty:
            return noDataMessage
        case .allClosed:
            phrase = noActiveFundsMessage
        case .active:
            guard let top = topPerformingFund(snapshot) else { return noDataMessage }
            let value = formatWidgetCurrency(top.value)
            let pct = String(format: "%+.1f%%", top.gainPct)
            phrase = "Your top performer is \(top.ticker) on \(top.platform), \(pct) at \(value)."
        }

        if freshness.isStale {
            phrase += " \(freshness.label). Open EscapeMint to refresh."
        }
        return phrase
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
    /// value, overall gain, and how many funds are due for a DCA action.
    static func morningSummary(
        _ snapshot: WidgetSnapshot?,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        guard let snapshot else { return noDataMessage }
        let state = snapshot.portfolioState
        guard state != .empty else { return noDataMessage }

        let freshness = snapshot.freshness(relativeTo: now, calendar: calendar, locale: locale)
        var summary = "\(greeting(for: now, calendar: calendar))."
        if freshness.isStale {
            summary += " \(freshness.label)."
        }

        switch state {
        case .empty:
            return noDataMessage
        case .allClosed:
            if snapshot.totalValue != 0 {
                let value = formatWidgetCurrency(snapshot.totalValue)
                let direction = snapshot.totalGainPct >= 0 ? "up" : "down"
                let pct = String(format: "%.1f%%", abs(snapshot.totalGainPct))
                summary += " All funds in your portfolio are closed. Your portfolio value is \(value), \(direction) \(pct)."
            } else {
                summary += " All funds in your portfolio are closed, \(closedRealizedGainPhrase(for: snapshot))."
            }
        case .active:
            let value = formatWidgetCurrency(snapshot.totalValue)
            let direction = snapshot.totalGainPct >= 0 ? "up" : "down"
            let pct = String(format: "%.1f%%", abs(snapshot.totalGainPct))
            let activeCount = max(snapshot.activeFunds, snapshot.topFunds.count)
            let fundsWord = activeCount == 1 ? "fund" : "funds"
            summary += " Your portfolio is worth \(value), \(direction) \(pct), across \(activeCount) \(fundsWord)."

            if snapshot.actionableCount > 0 {
                if freshness.isStale {
                    let actionWord = snapshot.actionableCount == 1 ? "action was" : "actions were"
                    summary += " As of that update, \(snapshot.actionableCount) \(actionWord) due."
                } else {
                    let actionWord = snapshot.actionableCount == 1 ? "action is" : "actions are"
                    summary += " \(snapshot.actionableCount) \(actionWord) due today."
                }
                if let example = dueActionExample(
                    in: snapshot.topFunds,
                    isStale: freshness.isStale,
                    actionableCount: snapshot.actionableCount
                ) {
                    summary += example
                }
            } else {
                if freshness.isStale {
                    summary += " As of that update, no DCA actions were due."
                } else {
                    summary += " No DCA actions are due today."
                }
            }
        }

        if freshness.isStale {
            summary += " Open EscapeMint to refresh."
        }
        return summary
    }

    /// Snippet headline aligned with the spoken time-of-day greeting.
    static func summaryHeadline(
        for date: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        switch calendar.component(.hour, from: date) {
        case ..<12:
            return "Morning Summary"
        case 12..<17:
            return "Afternoon Summary"
        default:
            return "Evening Summary"
        }
    }

    /// Returns a formatted freshness caption when a non-empty snapshot was last
    /// updated on a prior calendar day, or `nil` when fresh or empty.
    static func staleFreshnessCaption(
        for snapshot: WidgetSnapshot?,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String? {
        guard let snapshot, snapshot.portfolioState != .empty else { return nil }
        let freshness = snapshot.freshness(relativeTo: now, calendar: calendar, locale: locale)
        return freshness.isStale ? freshness.label : nil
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

    private static func closedRealizedGainPhrase(for snapshot: WidgetSnapshot) -> String {
        let gainMagnitude = formatWidgetCurrency(abs(snapshot.totalGainUsd))
        if snapshot.totalGainUsd < 0 {
            return "with \(gainMagnitude) in realized losses overall"
        }
        return "with \(gainMagnitude) in realized gains overall"
    }

    private static func dueActionExample(
        in topFunds: [WidgetFundSnapshot],
        isStale: Bool,
        actionableCount: Int
    ) -> String? {
        for fund in topFunds where fund.isDueForAction {
            guard let rawAction = fund.recommendedAction else { continue }
            let action = rawAction.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { continue }
            let amount = fund.recommendedAmount.map { ", around \(formatWidgetCurrency($0))" } ?? ""
            if isStale {
                let label = actionableCount == 1 ? "the recommendation" : "one recommendation"
                return " At that time, \(label) was \(action) \(fund.ticker)\(amount)."
            }
            return " For example, \(action) \(fund.ticker)\(amount)."
        }
        return nil
    }

    static let noDataMessage = "Open EscapeMint to load your portfolio first, then ask again."
    static let noActiveFundsMessage = "All funds in your portfolio are closed, so there are no active funds to rank."
}

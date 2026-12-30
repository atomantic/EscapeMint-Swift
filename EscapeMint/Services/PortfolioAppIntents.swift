#if os(iOS)
import AppIntents
import Foundation
import SwiftUI

// MARK: - Siri Shortcuts / App Intents
//
// Exposes voice-/Shortcuts-accessible portfolio queries. Each intent reads the
// same App Group snapshot the widget consumes (written by WidgetDataProvider on
// every recompute) rather than spinning up the MainActor store, because intents
// can run in a separate process where the store isn't loaded — the snapshot file
// is the established cross-process data path.
//
// Phrasing lives in PortfolioVoiceSummary (pure, unit-tested); these wrappers just
// load the snapshot and return the result as both spoken dialog and a glanceable
// snippet view.

private func loadSnapshot() -> WidgetSnapshot? {
    WidgetSnapshotTransport.readSnapshot()
}

let lockedPortfolioMessage = "EscapeMint portfolio sharing is locked while biometric authentication is enabled. Turn off biometric authentication in Settings to use widgets, Siri, or Shortcuts."

struct PortfolioIntentPayload: Equatable, Sendable {
    let message: String
    let freshnessCaption: String?
}

func portfolioResponse(
    isExternalPortfolioLocked: Bool? = nil,
    _ summary: (WidgetSnapshot?) -> String
) -> String {
    guard !(isExternalPortfolioLocked ?? WidgetSnapshotTransport.externalPortfolioAccessIsLocked) else {
        return lockedPortfolioMessage
    }
    return summary(loadSnapshot())
}

func portfolioIntentPayload(
    snapshot: WidgetSnapshot? = nil,
    useProvidedSnapshot: Bool = false,
    isExternalPortfolioLocked: Bool? = nil,
    now: Date = Date(),
    calendar: Calendar = .current,
    locale: Locale = .current,
    _ summary: (WidgetSnapshot?) -> String
) -> PortfolioIntentPayload {
    guard !(isExternalPortfolioLocked ?? WidgetSnapshotTransport.externalPortfolioAccessIsLocked) else {
        return PortfolioIntentPayload(message: lockedPortfolioMessage, freshnessCaption: nil)
    }
    let resolvedSnapshot = useProvidedSnapshot ? snapshot : loadSnapshot()
    let caption = PortfolioVoiceSummary.staleFreshnessCaption(
        for: resolvedSnapshot,
        now: now,
        calendar: calendar,
        locale: locale
    )
    return PortfolioIntentPayload(message: summary(resolvedSnapshot), freshnessCaption: caption)
}

/// "What's my portfolio value?"
struct PortfolioValueIntent: AppIntent {
    static let title: LocalizedStringResource = "Portfolio Value"
    static let description = IntentDescription(
        "Reports your total portfolio value and overall gain or loss."
    )
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let now = Date()
        let payload = portfolioIntentPayload(now: now) {
            PortfolioVoiceSummary.portfolioValue($0, now: now)
        }
        return .result(
            dialog: IntentDialog(stringLiteral: payload.message),
            view: IntentSnippetView(
                headline: "Portfolio Value",
                message: payload.message,
                freshnessCaption: payload.freshnessCaption
            )
        )
    }
}

/// "Show my top performer"
struct TopPerformerIntent: AppIntent {
    static let title: LocalizedStringResource = "Top Performer"
    static let description = IntentDescription(
        "Shows the fund with the highest gain in your portfolio."
    )
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let now = Date()
        let payload = portfolioIntentPayload(now: now) {
            PortfolioVoiceSummary.topPerformer($0, now: now)
        }
        return .result(
            dialog: IntentDialog(stringLiteral: payload.message),
            view: IntentSnippetView(
                headline: "Top Performer",
                message: payload.message,
                freshnessCaption: payload.freshnessCaption
            )
        )
    }
}

/// Morning portfolio summary — value, overall gain, and DCA actions due today.
struct MorningSummaryIntent: AppIntent {
    static let title: LocalizedStringResource = "Morning Portfolio Summary"
    static let description = IntentDescription(
        "A morning briefing: portfolio value, overall gain, and any DCA actions due today."
    )
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    static func snippetHeadline(
        for date: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        PortfolioVoiceSummary.summaryHeadline(for: date, calendar: calendar)
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let now = Date()
        let payload = portfolioIntentPayload(now: now) {
            PortfolioVoiceSummary.morningSummary($0, now: now)
        }
        return .result(
            dialog: IntentDialog(stringLiteral: payload.message),
            view: IntentSnippetView(
                headline: Self.snippetHeadline(for: now),
                message: payload.message,
                freshnessCaption: payload.freshnessCaption
            )
        )
    }
}

// MARK: - Snippet View

/// Compact result card shown by Siri / Shortcuts alongside the spoken dialog.
private struct IntentSnippetView: View {
    let headline: String
    let message: String
    var freshnessCaption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(headline, systemImage: "leaf.fill")
                .font(.headline)
                .foregroundStyle(.mint)
            Text(message)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            if let freshnessCaption {
                Text(freshnessCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - App Shortcuts

/// Registers the intents as App Shortcuts so they appear in the Shortcuts app and
/// are invocable by voice without manual setup. Phrases must include the app name
/// token `\(.applicationName)` per AppIntents requirements.
struct EscapeMintShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PortfolioValueIntent(),
            phrases: [
                "What's my \(.applicationName) portfolio value",
                "How much is my \(.applicationName) portfolio worth",
                "Check my \(.applicationName) portfolio"
            ],
            shortTitle: "Portfolio Value",
            systemImageName: "dollarsign.circle"
        )
        AppShortcut(
            intent: TopPerformerIntent(),
            phrases: [
                "Show my \(.applicationName) top performer",
                "What's my best \(.applicationName) fund"
            ],
            shortTitle: "Top Performer",
            systemImageName: "chart.line.uptrend.xyaxis"
        )
        AppShortcut(
            intent: MorningSummaryIntent(),
            phrases: [
                "Give me my \(.applicationName) morning summary",
                "\(.applicationName) morning briefing"
            ],
            shortTitle: "Morning Summary",
            systemImageName: "sun.max"
        )
    }
}

#endif

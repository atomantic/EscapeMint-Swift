import SwiftUI
import Accessibility
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Accessibility Announcements

enum ToastSeverity: Equatable, Sendable {
    case info
    case error
}

/// Deduplicates identical VoiceOver announcements posted within a short time window
/// so multiple mounted views observing the same shared storage or sync error do not
/// speak duplicate announcements (WCAG 2.2 SC 4.1.3).
struct AccessibilityAnnouncementDeduplicator: Sendable {
    let window: TimeInterval
    private var lastAnnouncedAt: [String: TimeInterval] = [:]

    init(window: TimeInterval = 1.0) {
        self.window = max(0, window)
    }

    mutating func shouldAnnounce(_ message: String, at timestamp: TimeInterval) -> Bool {
        let key = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        if let previous = lastAnnouncedAt[key], timestamp - previous < window {
            return false
        }
        // Prune stale entries so the table stays bounded across long sessions.
        if lastAnnouncedAt.count >= 32 {
            lastAnnouncedAt = lastAnnouncedAt.filter { timestamp - $0.value < window }
        }
        lastAnnouncedAt[key] = timestamp
        return true
    }

    mutating func reset() {
        lastAnnouncedAt.removeAll()
    }
}

@MainActor
private var recentAnnouncementDeduplicator = AccessibilityAnnouncementDeduplicator()

/// Posts a VoiceOver announcement without moving keyboard or VoiceOver focus (WCAG 2.2 SC 4.1.3).
/// Uses high announcement priority for `.error` messages and suppresses duplicate announcements
/// posted within a short window by multiple mounted observers.
@MainActor
func postAccessibilityAnnouncement(_ message: String, priority: ToastSeverity = .info) {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let now = ProcessInfo.processInfo.systemUptime
    guard recentAnnouncementDeduplicator.shouldAnnounce(trimmed, at: now) else { return }
    var attributed = AttributedString(trimmed)
    if priority == .error {
        attributed.accessibilitySpeechAnnouncementPriority = .high
    }
    AccessibilityNotification.Announcement(attributed).post()
}

/// Debounces VoiceOver error announcements so typing intermediate characters (such as "-" or ".")
/// does not interrupt the user on every keystroke.
struct DebouncedErrorAnnouncementModifier: ViewModifier {
    let errorMessage: String?
    var delay: Duration = .milliseconds(600)
    var announceInitial: Bool = false

    @State private var announcementTask: Task<Void, Never>?
    @State private var lastAnnouncedError: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: errorMessage, initial: announceInitial) { _, newError in
                announcementTask?.cancel()
                announcementTask = nil
                guard let newError, !newError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    lastAnnouncedError = nil
                    return
                }
                guard newError != lastAnnouncedError else { return }
                announcementTask = Task {
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                    lastAnnouncedError = newError
                    postAccessibilityAnnouncement(newError, priority: .error)
                }
            }
            .onDisappear {
                announcementTask?.cancel()
                announcementTask = nil
            }
    }
}

extension View {
    func debouncedErrorAnnouncement(
        _ errorMessage: String?,
        delay: Duration = .milliseconds(600),
        announceInitial: Bool = false
    ) -> some View {
        modifier(DebouncedErrorAnnouncementModifier(
            errorMessage: errorMessage,
            delay: delay,
            announceInitial: announceInitial
        ))
    }
}

// MARK: - isWide helper

/// Views that drive multi-column layouts off the horizontal size class.
///
/// `horizontalSizeClass` is valid on every platform — on macOS it is always
/// `.regular`, so the single `isWide` default below works everywhere and
/// replaces the per-view `#if os(macOS)` wrappers. Conformers just declare
/// `@Environment(\.horizontalSizeClass) var horizontalSizeClass`.
@MainActor
protocol SizeClassAware {
    var horizontalSizeClass: UserInterfaceSizeClass? { get }
}

extension SizeClassAware {
    /// True when the horizontal size class is regular (iPad landscape/split
    /// view, or macOS — which is always `.regular`).
    var isWide: Bool {
        horizontalSizeClass == .regular
    }
}

// MARK: - Severity-Typed Banner

/// Semantic severity levels for in-app status and error banners.
/// Ordered by display precedence so higher-severity notices are not
/// overwritten by lower-severity transient toasts.
enum BannerSeverity: Int, CaseIterable, Comparable, Hashable, Sendable {
    case success = 0
    case info = 1
    case warning = 2
    case error = 3

    static func < (lhs: BannerSeverity, rhs: BannerSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var backgroundColor: Color {
        switch self {
        case .success: return .bannerSuccess
        case .info: return .bannerInfo
        case .warning: return .bannerWarning
        case .error: return .bannerError
        }
    }

    var foregroundColor: Color { .white }

    /// Foreground color when rendered inline on standard list/card surfaces
    /// (as opposed to white text on filled banner backgrounds).
    var inlineForegroundColor: Color {
        switch self {
        case .success: return .mint
        case .info: return .textSecondary
        case .warning: return .warningText
        case .error: return .destructiveText
        }
    }

    var iconName: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "exclamationmark.octagon.fill"
        }
    }

    var accessibilityPrefix: String {
        switch self {
        case .success: return "Success"
        case .info: return "Info"
        case .warning: return "Warning"
        case .error: return "Error"
        }
    }

    /// Errors and warnings are announced immediately to VoiceOver when shown.
    var announcesImmediately: Bool {
        self == .warning || self == .error
    }

    /// Default auto-dismiss interval for transient banners; `nil` means persistent.
    var defaultAutoDismissDuration: Duration? {
        switch self {
        case .success: return .seconds(2.5)
        case .info: return .seconds(3.5)
        case .warning, .error: return nil
        }
    }
}

/// Model for a single banner displayed in a container overlay.
struct BannerMessage: Identifiable {
    /// Informational messages at or above this length (such as backup file paths)
    /// stay visible until explicitly dismissed so users have time to read them.
    static let longInfoThreshold = 90

    let id: UUID
    let sourceID: String?
    let message: String
    let severity: BannerSeverity
    let isPersistent: Bool
    let copyText: String?
    let copyLabel: String
    let retryLabel: String
    let onRetry: (@MainActor () -> Void)?
    let onDismiss: (@MainActor () -> Void)?

    init(
        id: UUID = UUID(),
        sourceID: String? = nil,
        message: String,
        severity: BannerSeverity,
        persistent: Bool? = nil,
        copyText: String? = nil,
        copyLabel: String = "Copy",
        retryLabel: String = "Retry",
        onRetry: (@MainActor () -> Void)? = nil,
        onDismiss: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.message = message
        self.severity = severity
        self.copyText = copyText
        self.copyLabel = copyLabel
        self.retryLabel = retryLabel
        self.onRetry = onRetry
        self.onDismiss = onDismiss
        self.isPersistent = Self.shouldPersist(
            severity: severity,
            message: message,
            explicitPersistence: persistent,
            hasActions: copyText != nil || onRetry != nil
        )
    }

    /// Determines whether a banner must stay visible until the user dismisses it.
    static func shouldPersist(
        severity: BannerSeverity,
        message: String,
        explicitPersistence: Bool? = nil,
        hasActions: Bool = false
    ) -> Bool {
        switch severity {
        case .error, .warning:
            return true
        case .info:
            if explicitPersistence == true || hasActions { return true }
            return message.count >= longInfoThreshold
        case .success:
            return explicitPersistence == true || hasActions
        }
    }

    /// Precedence rule for a single-banner container: higher-severity persistent
    /// banners (such as errors or warnings) are not clobbered by lower-severity
    /// transient notices.
    static func shouldReplace(current: BannerMessage?, with incoming: BannerMessage) -> Bool {
        guard let current else { return true }
        if !current.isPersistent { return true }
        return incoming.severity >= current.severity
    }

    var autoDismissDuration: Duration? {
        guard !isPersistent else { return nil }
        return severity.defaultAutoDismissDuration
    }
}

/// Coordinates app-level status and error banners through a single overlay host
/// using `BannerMessage.shouldReplace` precedence so concurrent notices never
/// stack or allow lower-severity toasts to overwrite active errors.
///
/// Persistent banners presented with a `sourceID` are retained by source
/// identity when replaced by a same-or-higher-severity notice or deferred under
/// an active higher-severity notice, and the highest-priority remaining
/// persistent banner is promoted automatically upon dismissal or source clear.
@MainActor
@Observable
final class BannerCoordinator {
    private struct RetainedEntry {
        let banner: BannerMessage
        let sequence: UInt64
    }

    var activeBanner: BannerMessage?
    @ObservationIgnored private var retainedBySource: [String: RetainedEntry] = [:]
    @ObservationIgnored private var nextSequence: UInt64 = 0

    init(activeBanner: BannerMessage? = nil) {
        self.activeBanner = activeBanner
        if let activeBanner, let sourceID = activeBanner.sourceID, activeBanner.isPersistent {
            nextSequence += 1
            retainedBySource[sourceID] = RetainedEntry(banner: activeBanner, sequence: nextSequence)
        }
    }

    @discardableResult
    func present(_ incoming: BannerMessage) -> Bool {
        if let sourceID = incoming.sourceID {
            if incoming.isPersistent {
                nextSequence += 1
                retainedBySource[sourceID] = RetainedEntry(banner: incoming, sequence: nextSequence)

                if activeBanner?.sourceID == sourceID {
                    activeBanner = highestPriorityRetained()
                    return activeBanner?.id == incoming.id
                }

                if BannerMessage.shouldReplace(current: activeBanner, with: incoming) {
                    activeBanner = incoming
                    return true
                }
                return false
            } else {
                // A transient update from a tracked source supersedes any prior retained
                // persistent notice from that same source.
                let removedPrior = retainedBySource.removeValue(forKey: sourceID) != nil
                if activeBanner?.sourceID == sourceID || (removedPrior && activeBanner == nil) {
                    activeBanner = highestPriorityRetained()
                }
            }
        }

        guard BannerMessage.shouldReplace(current: activeBanner, with: incoming) else {
            return false
        }
        activeBanner = incoming
        return true
    }

    @discardableResult
    func present(
        _ message: String,
        severity: BannerSeverity,
        sourceID: String? = nil,
        persistent: Bool? = nil,
        copyText: String? = nil,
        copyLabel: String = "Copy",
        retryLabel: String = "Retry",
        onRetry: (@MainActor () -> Void)? = nil,
        onDismiss: (@MainActor () -> Void)? = nil
    ) -> Bool {
        present(BannerMessage(
            sourceID: sourceID,
            message: message,
            severity: severity,
            persistent: persistent,
            copyText: copyText,
            copyLabel: copyLabel,
            retryLabel: retryLabel,
            onRetry: onRetry,
            onDismiss: onDismiss
        ))
    }

    /// Dismisses the active banner, promotes the highest-priority remaining
    /// persistent banner (if any), and invokes the dismissed banner's `onDismiss`.
    func dismiss() {
        guard let current = activeBanner else { return }
        let dismissCallback = current.onDismiss
        removeActiveBanner(current)
        dismissCallback?()
    }

    /// Removes the active banner and promotes the next retained persistent banner
    /// without invoking `onDismiss` (used by `BannerModifier`, which invokes
    /// `onDismiss` itself after clearing its binding).
    func finishHostDismissal() {
        guard let current = activeBanner else { return }
        removeActiveBanner(current)
    }

    /// Silently removes any active or retained banner for `sourceID` without
    /// invoking its `onDismiss` callback, promoting the next highest-priority
    /// retained persistent banner if that source was active.
    func clearSource(_ sourceID: String) {
        retainedBySource.removeValue(forKey: sourceID)
        if activeBanner?.sourceID == sourceID {
            activeBanner = highestPriorityRetained()
        }
    }

    /// Binding for `.banner(...)` hosts that respects lock-screen suppression and
    /// routes host dismissals through `finishHostDismissal()`.
    func binding(isSuppressed: Bool = false) -> Binding<BannerMessage?> {
        Binding(
            get: { isSuppressed ? nil : self.activeBanner },
            set: { newValue in
                guard !isSuppressed else { return }
                if let newValue {
                    self.present(newValue)
                } else {
                    self.finishHostDismissal()
                }
            }
        )
    }

    private func removeActiveBanner(_ current: BannerMessage) {
        if let sourceID = current.sourceID, retainedBySource[sourceID]?.banner.id == current.id {
            retainedBySource.removeValue(forKey: sourceID)
        }
        activeBanner = highestPriorityRetained()
    }

    private func highestPriorityRetained() -> BannerMessage? {
        retainedBySource.values.max { lhs, rhs in
            if lhs.banner.severity != rhs.banner.severity {
                return lhs.banner.severity < rhs.banner.severity
            }
            return lhs.sequence < rhs.sequence
        }?.banner
    }
}

/// Shared inline status/feedback row for Settings and form sections.
/// Pairs a semantic severity icon and color with footnote typography so
/// errors and warnings are never conveyed by muted text or color alone.
struct InlineFeedbackView: View {
    let message: String
    let severity: BannerSeverity
    var font: Font = .footnote

    var accessibilityText: String {
        "\(severity.accessibilityPrefix): \(message)"
    }

    var body: some View {
        Label {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: severity.iconName)
                .accessibilityHidden(true)
        }
        .font(font)
        .foregroundStyle(severity.inlineForegroundColor)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }
}

enum BannerClipboard {
    @MainActor
    static func copy(_ text: String) {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// Shared platform-specific storage recovery guidance and diagnostic formatting
/// used across sync conflict alerts, portfolio status banners, and Settings.
enum StorageRecoveryGuidance {
    @MainActor
    static var backupsLocationDescription: String {
        #if os(macOS)
        "the app's Documents/Backups folder (shown in Finder)"
        #elseif canImport(UIKit)
        "Files › On My \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") › EscapeMint › Backups"
        #else
        "the app's Documents/Backups folder"
        #endif
    }

    #if os(macOS)
    @MainActor
    static func revealInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
    #endif

    nonisolated static func conflictBackupPaths(for conflicts: [SyncConflictRecord]) -> String {
        conflicts
            .map { $0.backupFolderURL.path(percentEncoded: false) }
            .joined(separator: "\n")
    }

    nonisolated static func unreadableFundsDetails(
        fundIds: [String],
        labelForId: (String) -> String
    ) -> String {
        let lines = fundIds.map { id in
            "- \(labelForId(id)) [\(id).json / \(id).tsv]"
        }
        return (["Unreadable fund files:"] + lines).joined(separator: "\n")
    }
}

private struct BannerCardView: View {
    let message: String
    let severity: BannerSeverity
    let isPersistent: Bool
    let copyText: String?
    let copyLabel: String
    let retryLabel: String
    let onRetry: (@MainActor () -> Void)?
    let onDismiss: @MainActor () -> Void

    @State private var didCopy = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: severity.iconName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(severity.foregroundColor)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                Text(message)
                    .font(.callout).fontWeight(.medium)
                    .foregroundStyle(severity.foregroundColor)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("\(severity.accessibilityPrefix): \(message)")

                if isPersistent {
                    Button {
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(severity.foregroundColor)
                            .minAccessibleTarget()
                    }
                    .buttonStyle(.accessiblePlain(enforceMinTarget: false))
                    .accessibilityLabel("Dismiss")
                    .help("Dismiss")
                }
            }

            if copyText != nil || onRetry != nil {
                HStack(spacing: 8) {
                    if let copyText {
                        Button {
                            BannerClipboard.copy(copyText)
                            didCopy = true
                            copyResetTask?.cancel()
                            copyResetTask = Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                guard !Task.isCancelled else { return }
                                didCopy = false
                            }
                        } label: {
                            Label(didCopy ? "Copied" : copyLabel, systemImage: didCopy ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(severity.foregroundColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.bannerPillFill, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.accessiblePlain)
                        .accessibilityLabel(didCopy ? "Copied to clipboard" : copyLabel)
                    }

                    if let onRetry {
                        Button {
                            onDismiss()
                            onRetry()
                        } label: {
                            Label(retryLabel, systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(severity.foregroundColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.bannerPillEmphasisFill, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.accessiblePlain)
                        .accessibilityLabel(retryLabel)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 560, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(severity.backgroundColor)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.bannerBorder, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .onChange(of: message) { _, _ in
            copyResetTask?.cancel()
            didCopy = false
        }
        .onDisappear {
            copyResetTask?.cancel()
        }
    }
}

private struct BannerOverlayPayload {
    let message: String
    let severity: BannerSeverity
    let isPersistent: Bool
    let copyText: String?
    let copyLabel: String
    let retryLabel: String
    let onRetry: (@MainActor () -> Void)?
}

private extension BannerOverlayPayload {
    init(_ banner: BannerMessage) {
        self.init(
            message: banner.message,
            severity: banner.severity,
            isPersistent: banner.isPersistent,
            copyText: banner.copyText,
            copyLabel: banner.copyLabel,
            retryLabel: banner.retryLabel,
            onRetry: banner.onRetry
        )
    }
}

private struct BannerOverlayModifier<PresentationID: Equatable>: ViewModifier {
    let payload: BannerOverlayPayload?
    let presentationID: PresentationID
    let autoDismissDuration: Duration?
    let onDismiss: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    func body(content: Content) -> some View {
        let effectivePersistent = (payload?.isPersistent ?? false) || voiceOverEnabled
        content
            .overlay(alignment: .bottom) {
                if let payload {
                    BannerCardView(
                        message: payload.message,
                        severity: payload.severity,
                        isPersistent: effectivePersistent,
                        copyText: payload.copyText,
                        copyLabel: payload.copyLabel,
                        retryLabel: payload.retryLabel,
                        onRetry: payload.onRetry,
                        onDismiss: onDismiss
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .none : .easeInOut(duration: 0.25), value: presentationID)
            .task(id: presentationID) {
                guard payload != nil, !effectivePersistent, let duration = autoDismissDuration else { return }
                try? await Task.sleep(for: duration)
                guard !Task.isCancelled else { return }
                onDismiss()
            }
            .onChange(of: presentationID, initial: true) { _, _ in
                guard let payload else { return }
                postAccessibilityAnnouncement(
                    "\(payload.severity.accessibilityPrefix): \(payload.message)",
                    priority: payload.severity.announcesImmediately ? .error : .info
                )
            }
    }
}

struct BannerModifier: ViewModifier {
    @Binding var banner: BannerMessage?

    func body(content: Content) -> some View {
        let active = banner
        content.modifier(BannerOverlayModifier(
            payload: active.map(BannerOverlayPayload.init),
            presentationID: active?.id,
            autoDismissDuration: active?.autoDismissDuration,
            onDismiss: {
                guard let active, banner?.id == active.id else { return }
                let dismissCallback = active.onDismiss
                banner = nil
                dismissCallback?()
            }
        ))
    }
}

struct BooleanBannerModifier: ViewModifier {
    @Binding var isPresented: Bool
    let message: String
    let severity: BannerSeverity
    let persistent: Bool?
    let copyText: String?
    let copyLabel: String
    let retryLabel: String
    let onRetry: (@MainActor () -> Void)?

    private var isPersistent: Bool {
        BannerMessage.shouldPersist(
            severity: severity,
            message: message,
            explicitPersistence: persistent,
            hasActions: copyText != nil || onRetry != nil
        )
    }

    private var presentationKey: String? {
        guard isPresented else { return nil }
        return "\(severity.rawValue)|\(message)"
    }

    func body(content: Content) -> some View {
        content.modifier(BannerOverlayModifier(
            payload: isPresented ? BannerOverlayPayload(
                message: message,
                severity: severity,
                isPersistent: isPersistent,
                copyText: copyText,
                copyLabel: copyLabel,
                retryLabel: retryLabel,
                onRetry: onRetry
            ) : nil,
            presentationID: presentationKey,
            autoDismissDuration: severity.defaultAutoDismissDuration,
            onDismiss: {
                isPresented = false
            }
        ))
    }
}

extension View {
    func banner(_ banner: Binding<BannerMessage?>) -> some View {
        modifier(BannerModifier(banner: banner))
    }

    func banner(
        isPresented: Binding<Bool>,
        message: String,
        severity: BannerSeverity,
        persistent: Bool? = nil,
        copyText: String? = nil,
        copyLabel: String = "Copy",
        retryLabel: String = "Retry",
        onRetry: (@MainActor () -> Void)? = nil
    ) -> some View {
        modifier(BooleanBannerModifier(
            isPresented: isPresented,
            message: message,
            severity: severity,
            persistent: persistent,
            copyText: copyText,
            copyLabel: copyLabel,
            retryLabel: retryLabel,
            onRetry: onRetry
        ))
    }
}

// MARK: - Keyboard / Input Modifiers

extension View {
    @ViewBuilder
    func numericKeyboard() -> some View {
        #if os(iOS)
        self.keyboardType(.decimalPad)
        #else
        self
        #endif
    }

    /// Keyboard for numeric fields that also support formula input (+, -, *, /).
    @ViewBuilder
    func formulaKeyboard() -> some View {
        #if os(iOS)
        self.keyboardType(.numbersAndPunctuation)
            .autocorrectionDisabled()
        #else
        self
        #endif
    }

    /// On iOS, selects all text when a numeric input gains focus unless it contains a formula.
    @ViewBuilder
    func selectPlainNumberOnFocus(_ isFocused: Bool, text: String) -> some View {
        #if os(iOS)
        self.onChange(of: isFocused) { _, focused in
            if shouldSelectAllOnFocus(isFocused: focused, text: text) {
                UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
            }
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func noAutoCapitalization() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    @ViewBuilder
    func uppercaseCapitalization() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.characters)
        #else
        self
        #endif
    }
}

import SwiftUI

// MARK: - Section Heading (WCAG 2.2 SC 1.3.1: G115, G141)

/// Marks a page, section, or empty-state title as a semantic heading so it
/// appears in the VoiceOver Headings rotor without altering visual styling.
struct SectionHeading: ViewModifier {
    func body(content: Content) -> some View {
        content.accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func sectionHeading() -> some View {
        modifier(SectionHeading())
    }
}

// MARK: - Accessible Loading Placeholder (WCAG 2.2 SC 1.1.1, SC 1.3.1)

/// Collapses decorative loading skeletons (shimmer bars, placeholder rows,
/// and inline spinners) into a single concise VoiceOver loading element.
struct AccessibleLoadingPlaceholder: ViewModifier {
    let label: String

    nonisolated static let defaultLabel = "Loading"

    nonisolated static func normalizedLabel(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultLabel : trimmed
    }

    init(label: String) {
        self.label = Self.normalizedLabel(label)
    }

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }
}

extension View {
    /// Collapses decorative loading skeleton children into a single accessible
    /// element with a concise spoken loading label.
    func accessibleLoadingPlaceholder(_ label: String) -> some View {
        modifier(AccessibleLoadingPlaceholder(label: label))
    }
}

// MARK: - Accessible Table Row (WCAG 2.2 SC 1.3.1: G117, G140, F2, F91)

/// A single column entry in a spoken table-row summary.
/// Normalizes empty strings and "-" placeholders to "none" and supports
/// explicit gain/loss direction wording so color is never the sole indicator.
struct AccessibleTableColumn: Sendable, Equatable {
    let name: String
    let value: String

    init(_ name: String, value: String?) {
        self.name = name
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.value = (trimmed.isEmpty || trimmed == "-") ? "none" : trimmed
    }

    static func signed(_ name: String, formattedValue: String, numericValue: Double) -> AccessibleTableColumn {
        guard numericValue.isFinite,
              let direction = MetricTrend.forValue(numericValue).accessibilityWord else {
            return AccessibleTableColumn(name, value: formattedValue)
        }
        return AccessibleTableColumn(name, value: "\(formattedValue), \(direction)")
    }
}

/// Pure formatter for combining table columns into a single VoiceOver row label.
enum AccessibleTableRowSummary {
    static func label(columns: [AccessibleTableColumn]) -> String {
        columns.map { "\($0.name): \($0.value)" }.joined(separator: ", ")
    }
}

struct AccessibleTableRowModifier: ViewModifier {
    @Environment(\.accessibilityEnabled) private var accessibilityEnabled
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled
    private let eagerLabel: String?
    private let lazyColumns: (() -> [AccessibleTableColumn])?
    let isButton: Bool

    init(label: String, isButton: Bool) {
        self.eagerLabel = label
        self.lazyColumns = nil
        self.isButton = isButton
    }

    init(isButton: Bool, columns: @escaping () -> [AccessibleTableColumn]) {
        self.eagerLabel = nil
        self.lazyColumns = columns
        self.isButton = isButton
    }

    /// Returns `true` when any assistive technology that consumes semantic row names
    /// (VoiceOver, Switch Control, Voice Control, Full Keyboard Access, etc.) is active.
    static func shouldBuildAccessibleLabel(
        accessibilityEnabled: Bool,
        voiceOverEnabled: Bool,
        switchControlEnabled: Bool
    ) -> Bool {
        accessibilityEnabled || voiceOverEnabled || switchControlEnabled
    }

    func resolvedLabel(
        accessibilityEnabled: Bool = false,
        voiceOverEnabled: Bool = false,
        switchControlEnabled: Bool = false
    ) -> String? {
        if let eagerLabel {
            return eagerLabel
        }
        guard Self.shouldBuildAccessibleLabel(
            accessibilityEnabled: accessibilityEnabled,
            voiceOverEnabled: voiceOverEnabled,
            switchControlEnabled: switchControlEnabled
        ), let lazyColumns else {
            return nil
        }
        return AccessibleTableRowSummary.label(columns: lazyColumns())
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if let label = resolvedLabel(
            accessibilityEnabled: accessibilityEnabled,
            voiceOverEnabled: voiceOverEnabled,
            switchControlEnabled: switchControlEnabled
        ) {
            if isButton {
                content
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(.isButton)
            } else {
                content
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
            }
        } else {
            content
        }
    }
}

extension View {
    /// Lazily combines a custom `Grid` or `HStack` table row into a single accessible
    /// element when an assistive technology (`accessibilityEnabled`, VoiceOver, or
    /// Switch Control) is active, skipping column array construction and duplicate
    /// cell formatting during normal rendering.
    func accessibleTableRow(
        isButton: Bool = true,
        columns: @escaping () -> [AccessibleTableColumn]
    ) -> some View {
        modifier(AccessibleTableRowModifier(
            isButton: isButton,
            columns: columns
        ))
    }
}

// MARK: - Status Announcements (WCAG 2.2 SC 4.1.3: ARIA22)

/// Pure formatting helpers for concise VoiceOver status announcements.
enum StatusAnnouncementFormatter {
    /// Formats a filtered result-count update without moving focus.
    static func filteredCount(
        matching: Int,
        total: Int,
        singular: String,
        plural: String,
        hasActiveFilters: Bool
    ) -> String {
        if matching == 0 {
            return "No \(plural) match current filters"
        }
        let totalWord = total == 1 ? singular : plural
        if hasActiveFilters {
            return "Showing \(matching) of \(total) \(totalWord)"
        }
        return "Showing all \(total) \(totalWord)"
    }

    /// Formats an alert snooze or restore announcement for a single fund reminder.
    static func alertToggled(ticker: String, snoozed: Bool, remainingVisible: Int) -> String {
        let normalizedTicker = ticker.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if snoozed {
            if remainingVisible == 0 {
                return "\(normalizedTicker) reminder snoozed. All alerts snoozed."
            }
            let suffix = remainingVisible == 1 ? "alert remaining" : "alerts remaining"
            return "\(normalizedTicker) reminder snoozed. \(remainingVisible) \(suffix)."
        }
        return "\(normalizedTicker) reminder restored."
    }

    /// Formats a toggle for showing or hiding snoozed alerts in the banner.
    static func dismissedVisibilityChanged(showingDismissed: Bool, dismissedCount: Int) -> String {
        let word = dismissedCount == 1 ? "snoozed alert" : "snoozed alerts"
        return showingDismissed
            ? "Showing \(dismissedCount) \(word)."
            : "Hid \(dismissedCount) \(word)."
    }

    /// Formats a bulk restore of snoozed alerts.
    static func alertsRestored(count: Int) -> String {
        let word = count == 1 ? "snoozed alert" : "snoozed alerts"
        return "Restored \(count) \(word)."
    }

    /// Formats a table sort-order change announcement without moving focus.
    static func sortChanged(column: String, direction: String) -> String {
        let normalizedColumn = column.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDirection = direction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "Sorted by \(normalizedColumn), \(normalizedDirection)."
    }

    /// Formats a background refresh start or completion announcement without moving focus.
    static func refreshStatus(isUpdating: Bool, context: String) -> String {
        let normalizedContext = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedContext.isEmpty else {
            return isUpdating ? "Updating." : "Updated."
        }
        if isUpdating {
            return "Updating \(normalizedContext)."
        }
        let capitalized = normalizedContext.prefix(1).uppercased() + normalizedContext.dropFirst()
        return "\(capitalized) updated."
    }
}

/// Announces concise status changes to VoiceOver without moving keyboard or
/// VoiceOver focus (WCAG 2.2 SC 4.1.3: ARIA22), with optional debouncing for
/// rapid updates such as live filter search.
struct StatusAnnouncementModifier<Trigger: Equatable>: ViewModifier {
    let trigger: Trigger
    let message: () -> String?
    var debounce: Duration? = nil
    var priority: ToastSeverity = .info

    @State private var announcementTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onChange(of: trigger) { _, _ in
                announcementTask?.cancel()
                announcementTask = nil
                guard let raw = message() else { return }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }

                if let debounce {
                    announcementTask = Task {
                        try? await Task.sleep(for: debounce)
                        guard !Task.isCancelled else { return }
                        postAccessibilityAnnouncement(trimmed, priority: priority)
                    }
                } else {
                    postAccessibilityAnnouncement(trimmed, priority: priority)
                }
            }
            .onDisappear {
                announcementTask?.cancel()
                announcementTask = nil
            }
    }
}

extension View {
    /// Announces a status message whenever `trigger` changes, optionally debounced.
    func statusAnnouncement<Trigger: Equatable>(
        of trigger: Trigger,
        debounce: Duration? = nil,
        priority: ToastSeverity = .info,
        message: @escaping () -> String?
    ) -> some View {
        modifier(StatusAnnouncementModifier(
            trigger: trigger,
            message: message,
            debounce: debounce,
            priority: priority
        ))
    }

    /// Announces a non-empty status message whenever `message` changes, optionally debounced.
    func statusAnnouncement(
        _ message: String?,
        debounce: Duration? = nil,
        priority: ToastSeverity = .info
    ) -> some View {
        modifier(StatusAnnouncementModifier(
            trigger: message,
            message: { message },
            debounce: debounce,
            priority: priority
        ))
    }
}

// MARK: - Disabled Reason Hint (WCAG 2.2 SC 3.3.1, SC 3.3.2)

/// Exposes an accessibility hint explaining why a control is disabled,
/// clearing the hint when the control is enabled.
struct DisabledReasonHintModifier: ViewModifier {
    let reason: String?
    let isDisabled: Bool

    nonisolated static func resolvedHint(reason: String?, isDisabled: Bool) -> String {
        guard isDisabled, let reason else { return "" }
        return reason.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func body(content: Content) -> some View {
        content.accessibilityHint(Self.resolvedHint(reason: reason, isDisabled: isDisabled))
    }
}

extension View {
    /// Sets `.accessibilityHint` to `reason` while `isDisabled` is `true`, and clears it otherwise.
    func disabledReasonHint(_ reason: String?, isDisabled: Bool) -> some View {
        modifier(DisabledReasonHintModifier(reason: reason, isDisabled: isDisabled))
    }
}

// MARK: - Dynamic Type Line Limit (WCAG 2.2 SC 1.4.4: G179, SC 1.4.10)

/// Keeps an optional compact line limit at standard Dynamic Type sizes while
/// removing line limits and allowing vertical expansion at accessibility text sizes.
struct DynamicTypeLineLimitModifier: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let standardLimit: Int?
    let fixedHorizontalAtStandardSize: Bool

    nonisolated static func resolvedLineLimit(
        standardLimit: Int?,
        dynamicTypeSize: DynamicTypeSize
    ) -> Int? {
        guard !dynamicTypeSize.isAccessibilitySize else { return nil }
        return standardLimit.map { max(1, $0) }
    }

    nonisolated static func resolvedFixedSize(
        dynamicTypeSize: DynamicTypeSize,
        fixedHorizontalAtStandardSize: Bool = false
    ) -> (horizontal: Bool, vertical: Bool) {
        if dynamicTypeSize.isAccessibilitySize {
            return (horizontal: false, vertical: true)
        }
        return (horizontal: fixedHorizontalAtStandardSize, vertical: false)
    }

    func body(content: Content) -> some View {
        let fixed = Self.resolvedFixedSize(
            dynamicTypeSize: dynamicTypeSize,
            fixedHorizontalAtStandardSize: fixedHorizontalAtStandardSize
        )
        content
            .lineLimit(Self.resolvedLineLimit(standardLimit: standardLimit, dynamicTypeSize: dynamicTypeSize))
            .fixedSize(horizontal: fixed.horizontal, vertical: fixed.vertical)
    }
}

extension View {
    /// Applies `standardLimit` (when non-nil) at standard Dynamic Type sizes and
    /// removes the line limit with vertical expansion when an accessibility text
    /// size is active.
    func dynamicTypeLineLimit(
        standardLimit: Int? = nil,
        fixedHorizontalAtStandardSize: Bool = false
    ) -> some View {
        modifier(DynamicTypeLineLimitModifier(
            standardLimit: standardLimit,
            fixedHorizontalAtStandardSize: fixedHorizontalAtStandardSize
        ))
    }
}

// MARK: - Storage Recovery Primitives (WCAG 2.2 SC 1.4.4, 1.4.10, 2.4.6, 2.5.8, 4.1.2, 4.1.3)

/// Standard conflict backup actions rendered in Settings sync conflict rows.
enum StorageRecoveryConflictAction: Equatable, Sendable {
    case revealInFinder
    case copyFolderPath
    case clear

    var buttonTitle: String {
        switch self {
        case .revealInFinder: return "Reveal in Finder"
        case .copyFolderPath: return "Copy Folder Path"
        case .clear: return "Clear"
        }
    }
}

/// Pure formatting helpers for storage recovery announcements and accessible button labels.
enum StorageRecoveryAnnouncementFormatter {
    /// Formats a recovery message with its semantic severity prefix (e.g. `Error:` or `Warning:`).
    static func severityMessage(_ message: String?, severity: BannerSeverity) -> String? {
        guard let message else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return "\(severity.accessibilityPrefix): \(trimmed)"
    }

    /// Formats the user-visible summary for unreadable funds.
    static func unreadableFundsMessage(labels: [String]) -> String? {
        let cleaned = labels
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        let word = cleaned.count == 1 ? "fund" : "funds"
        return "Couldn’t read \(cleaned.count) \(word): \(cleaned.joined(separator: ", "))."
    }

    /// Formats the severity-prefixed VoiceOver announcement for unreadable funds.
    static func unreadableFundsAnnouncement(labels: [String]) -> String? {
        severityMessage(unreadableFundsMessage(labels: labels), severity: .error)
    }

    /// Formats the clipboard confirmation status announcement when details are copied.
    static func copiedToClipboardAnnouncement(didCopy: Bool) -> String? {
        didCopy ? "Copied to clipboard" : nil
    }

    /// Returns the accessible label for a copy-details button in its normal or copied state.
    static func copyButtonAccessibilityLabel(
        didCopy: Bool,
        defaultLabel: String = "Copy Details"
    ) -> String {
        didCopy ? "Copied to clipboard" : defaultLabel
    }

    /// Formats slow-startup or recovery-action status updates for `LoadingStatusPanel`.
    static func loadingStatusAnnouncement(detail: String?, hasRecoveryAction: Bool) -> String? {
        let trimmedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch (trimmedDetail.isEmpty, hasRecoveryAction) {
        case (true, false):
            return nil
        case (true, true):
            return "Retry iCloud downloads available."
        case (false, false):
            return trimmedDetail
        case (false, true):
            let separator = trimmedDetail.hasSuffix(".") ? " " : ". "
            return "\(trimmedDetail)\(separator)Retry iCloud downloads available."
        }
    }

    /// Formats a status announcement when the number of saved sync conflict backups changes.
    static func syncConflictsAnnouncement(count: Int) -> String? {
        guard count >= 0 else { return nil }
        if count == 0 {
            return "All sync conflict backups cleared."
        }
        let word = count == 1 ? "backup" : "backups"
        return "Warning: \(count) sync conflict \(word) saved."
    }

    /// Produces a unique, descriptive accessible name for repeated conflict backup buttons
    /// combining the action name with `displayLabel`, a concise timestamp, and backup folder
    /// identifier so multiple backups for the same fund are unambiguous in the VoiceOver rotor
    /// (WCAG 2.2 SC 2.4.6, SC 4.1.2).
    static func conflictButtonLabel(
        action: StorageRecoveryConflictAction,
        displayLabel: String,
        timestampText: String? = nil,
        backupFolderName: String? = nil
    ) -> String {
        let normalizedLabel = displayLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTimestamp = timestampText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawFolder = backupFolderName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedFolder = rawFolder == "/" ? "" : rawFolder

        var qualifiers: [String] = []
        if !normalizedTimestamp.isEmpty {
            qualifiers.append("from \(normalizedTimestamp)")
        }
        if !normalizedFolder.isEmpty {
            qualifiers.append("folder \(normalizedFolder)")
        }

        if normalizedLabel.isEmpty && qualifiers.isEmpty {
            switch action {
            case .revealInFinder: return "Reveal conflict backup in Finder"
            case .copyFolderPath: return "Copy conflict backup folder path"
            case .clear: return "Clear conflict backup"
            }
        }

        let baseSubject = normalizedLabel.isEmpty ? "conflict backup" : "\(normalizedLabel) conflict backup"
        let qualifiedSubject: String
        if qualifiers.isEmpty {
            qualifiedSubject = baseSubject
        } else if !normalizedTimestamp.isEmpty {
            qualifiedSubject = "\(baseSubject) \(qualifiers.joined(separator: ", "))"
        } else {
            qualifiedSubject = "\(baseSubject), \(qualifiers.joined(separator: ", "))"
        }

        switch action {
        case .revealInFinder:
            return "Reveal in Finder for \(qualifiedSubject)"
        case .copyFolderPath:
            return "Copy Folder Path for \(qualifiedSubject)"
        case .clear:
            return "Clear \(qualifiedSubject)"
        }
    }

    /// Formats a conflict backup button's accessible name directly from a `SyncConflictRecord`,
    /// matching the concise timestamp and backup folder shown in the Settings conflict row.
    static func conflictButtonLabel(
        action: StorageRecoveryConflictAction,
        for conflict: SyncConflictRecord
    ) -> String {
        let timestampText = conflict.timestamp.formatted(
            .dateTime.month(.abbreviated).day().hour().minute()
        )
        return conflictButtonLabel(
            action: action,
            displayLabel: conflict.displayLabel,
            timestampText: timestampText,
            backupFolderName: conflict.backupFolderURL.lastPathComponent
        )
    }
}

/// Visual presentation style for `StorageRecoveryActionBar` buttons.
enum StorageRecoveryActionStyle {
    case bordered
    case footnote
}

/// Single action item rendered inside `StorageRecoveryActionBar`.
struct StorageRecoveryAction: Identifiable {
    let id: String
    let title: String
    let accessibilityLabel: String?
    let isDisabled: Bool
    let action: @MainActor () -> Void

    init(
        id: String,
        title: String,
        accessibilityLabel: String? = nil,
        isDisabled: Bool = false,
        action: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.accessibilityLabel = accessibilityLabel
        self.isDisabled = isDisabled
        self.action = action
    }
}

/// Wrapping action bar for storage and iCloud recovery controls.
/// Uses `FlowLayout` so buttons wrap cleanly at AX1–AX5 Dynamic Type sizes without clipping
/// and applies `.minAccessibleTarget(alignment: .leading)` to footnote buttons.
struct StorageRecoveryActionBar: View {
    let actions: [StorageRecoveryAction]
    var style: StorageRecoveryActionStyle = .bordered
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    var body: some View {
        FlowLayout(spacing: spacing, lineSpacing: lineSpacing) {
            ForEach(actions) { item in
                actionButton(for: item)
            }
        }
    }

    @ViewBuilder
    private func actionButton(for item: StorageRecoveryAction) -> some View {
        let baseButton = Button(action: item.action) {
            Text(item.title)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(item.isDisabled)

        switch style {
        case .bordered:
            if let label = item.accessibilityLabel {
                baseButton
                    .buttonStyle(.bordered)
                    .accessibilityLabel(label)
            } else {
                baseButton
                    .buttonStyle(.bordered)
            }
        case .footnote:
            if let label = item.accessibilityLabel {
                baseButton
                    .font(.footnote)
                    .minAccessibleTarget(alignment: .leading)
                    .accessibilityLabel(label)
            } else {
                baseButton
                    .font(.footnote)
                    .minAccessibleTarget(alignment: .leading)
            }
        }
    }
}

/// Surface chrome for `StorageRecoveryCard`, preserving card chrome in banners/retry cards
/// and plain inline rows in Settings and the macOS sidebar.
enum StorageRecoverySurfaceStyle {
    case card
    case inline
}

/// Content arrangement for `StorageRecoveryCard`.
enum StorageRecoveryLayout {
    case stacked
    case inlineAdaptive
}

/// Shared storage and iCloud recovery card composing `InlineFeedbackView`, `AdaptiveStack`,
/// `StorageRecoveryActionBar`, and `.debouncedErrorAnnouncement`.
struct StorageRecoveryCard: View {
    let message: String
    var severity: BannerSeverity = .error
    var font: Font? = nil
    var surfaceStyle: StorageRecoverySurfaceStyle = .card
    var layout: StorageRecoveryLayout = .stacked
    var actionStyle: StorageRecoveryActionStyle = .bordered
    var actionSpacing: CGFloat = 8
    var announceError: Bool = true
    var announceInitial: Bool = true
    let actions: [StorageRecoveryAction]

    private var resolvedFont: Font {
        if let font { return font }
        return surfaceStyle == .card ? .callout : .footnote
    }

    private var announcementText: String? {
        guard announceError else { return nil }
        return StorageRecoveryAnnouncementFormatter.severityMessage(message, severity: severity)
    }

    var body: some View {
        styledSurface
            .debouncedErrorAnnouncement(announcementText, announceInitial: announceInitial)
    }

    @ViewBuilder
    private var contentLayout: some View {
        switch layout {
        case .stacked:
            VStack(alignment: .leading, spacing: surfaceStyle == .card ? 8 : 6) {
                InlineFeedbackView(message: message, severity: severity, font: resolvedFont)
                if !actions.isEmpty {
                    StorageRecoveryActionBar(
                        actions: actions,
                        style: actionStyle,
                        spacing: actionSpacing
                    )
                }
            }
        case .inlineAdaptive:
            AdaptiveStack(
                horizontalAlignment: .leading,
                verticalAlignment: .center,
                horizontalSpacing: 12,
                verticalSpacing: 8
            ) {
                InlineFeedbackView(message: message, severity: severity, font: resolvedFont)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !actions.isEmpty {
                    StorageRecoveryActionBar(
                        actions: actions,
                        style: actionStyle,
                        spacing: actionSpacing
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var styledSurface: some View {
        switch surfaceStyle {
        case .card:
            contentLayout
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .cardStyle()
        case .inline:
            contentLayout
        }
    }
}

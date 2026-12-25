import SwiftUI
import Accessibility

// MARK: - Accessibility Announcements

enum ToastSeverity: Equatable, Sendable {
    case info
    case error
}

/// Posts a VoiceOver announcement without moving keyboard or VoiceOver focus (WCAG 2.2 SC 4.1.3).
/// Uses high announcement priority for `.error` messages.
@MainActor
func postAccessibilityAnnouncement(_ message: String, priority: ToastSeverity = .info) {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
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

    @State private var announcementTask: Task<Void, Never>?
    @State private var lastAnnouncedError: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: errorMessage) { _, newError in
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
    func debouncedErrorAnnouncement(_ errorMessage: String?, delay: Duration = .milliseconds(600)) -> some View {
        modifier(DebouncedErrorAnnouncementModifier(errorMessage: errorMessage, delay: delay))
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

// MARK: - Toast Modifier

struct ToastModifier: ViewModifier {
    @Binding var isPresented: Bool
    let message: String
    var severity: ToastSeverity = .info
    var persistent: Bool? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @AccessibilityFocusState private var isToastFocused: Bool
    @State private var isHovered = false
    @State private var toastTask: Task<Void, Never>?

    /// Determines whether a toast should auto-dismiss after the timeout.
    /// Error toasts, explicitly persistent toasts, VoiceOver-active toasts, and hovered/focused
    /// toasts stay visible until dismissed or until hover/focus leaves (WCAG 2.2 SC 2.2.1).
    nonisolated static func shouldAutoDismiss(
        severity: ToastSeverity,
        persistent: Bool?,
        voiceOverEnabled: Bool,
        isHovered: Bool,
        isFocused: Bool
    ) -> Bool {
        let staysOpen = (persistent ?? false) || severity == .error || voiceOverEnabled
        return !staysOpen && !isHovered && !isFocused
    }

    private var canAutoDismiss: Bool {
        Self.shouldAutoDismiss(
            severity: severity,
            persistent: persistent,
            voiceOverEnabled: voiceOverEnabled,
            isHovered: isHovered,
            isFocused: isToastFocused
        )
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if isPresented {
                    HStack(spacing: 12) {
                        if severity == .error {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .accessibilityHidden(true)
                        }
                        Text(message)
                            .font(.callout).fontWeight(.medium)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Dismiss") {
                            dismissToast()
                        }
                        .font(.callout.weight(.semibold))
                        .buttonStyle(.plain)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.15))
                        )
                        .minAccessibleTarget()
                        .accessibilityHint("Dismisses this notification")
                    }
                    .foregroundColor(severity == .error ? .white : .onAccentFill)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(severity == .error ? Color.red : Color.accentFill)
                    )
                    .shadow(radius: 4)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                    .accessibilityElement(children: .contain)
                    .accessibilityFocused($isToastFocused)
                    .onHover { hovering in
                        isHovered = hovering
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .none : .easeInOut(duration: 0.3), value: isPresented)
            .onChange(of: isPresented, initial: true) { _, show in
                if show {
                    postAccessibilityAnnouncement(message, priority: severity)
                    updateAutoDismissTimer()
                } else {
                    cancelAutoDismissTimer()
                    isHovered = false
                }
            }
            .onChange(of: message) { _, newMessage in
                guard isPresented else { return }
                postAccessibilityAnnouncement(newMessage, priority: severity)
                updateAutoDismissTimer()
            }
            .onChange(of: isHovered) { _, _ in
                updateAutoDismissTimer()
            }
            .onChange(of: isToastFocused) { _, _ in
                updateAutoDismissTimer()
            }
            .onChange(of: voiceOverEnabled) { _, _ in
                updateAutoDismissTimer()
            }
            .onChange(of: severity) { _, _ in
                updateAutoDismissTimer()
            }
            .onChange(of: persistent) { _, _ in
                updateAutoDismissTimer()
            }
            .onDisappear {
                cancelAutoDismissTimer()
            }
    }

    private func dismissToast() {
        cancelAutoDismissTimer()
        isHovered = false
        isPresented = false
    }

    private func cancelAutoDismissTimer() {
        toastTask?.cancel()
        toastTask = nil
    }

    private func updateAutoDismissTimer() {
        cancelAutoDismissTimer()
        guard isPresented, canAutoDismiss else { return }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            isPresented = false
        }
    }
}

extension View {
    func toast(
        isPresented: Binding<Bool>,
        message: String,
        severity: ToastSeverity = .info,
        persistent: Bool? = nil
    ) -> some View {
        modifier(ToastModifier(
            isPresented: isPresented,
            message: message,
            severity: severity,
            persistent: persistent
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

    @ViewBuilder
    func numberKeyboard() -> some View {
        #if os(iOS)
        self.keyboardType(.numberPad)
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

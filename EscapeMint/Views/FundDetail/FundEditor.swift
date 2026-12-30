import SwiftUI

#if os(macOS)
/// Capture the target at open time so an incoming deep link cannot redirect a save.
enum FundEditor {
    case fund(FundData)
    case entry(FundData, FundEntry, Int)

    static let backdropOpacity: Double = 0.28

    static func width(in available: CGFloat) -> CGFloat {
        min(available, max(480, min(680, available * 0.46)))
    }

    @MainActor @ViewBuilder
    var panel: some View {
        switch self {
        case .fund(let fund):
            EditFundView(fund: fund, onSaved: { id in
                if id != fund.id { NotificationCenter.default.postSelectFund(id: id) }
            }, onDeleted: {
                NotificationCenter.default.postSelectDashboard()
            })
        case .entry(let fund, let entry, let index):
            EditEntryView(entry: entry, entryIndex: index, fundId: fund.id,
                          fundType: fund.config.fund_type ?? .stock, fundConfig: fund.config,
                          existingEntries: fund.entries) {}
        }
    }
}

extension EnvironmentValues {
    @Entry var fundEditor: Binding<FundEditor?> = .constant(nil)
    @Entry var fundEditorCancelRequestCount = 0
}

private struct FundEditorActiveFocusedKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var isFundEditorActive: Bool? {
        get { self[FundEditorActiveFocusedKey.self] }
        set { self[FundEditorActiveFocusedKey.self] = newValue }
    }
}

/// Present above the split view so sidebar navigation can't silently discard a draft.
struct FundEditorOverlay: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var editor: FundEditor?
    @State private var cancelRequestCount = 0

    func body(content: Content) -> some View {
        content
            .disabled(editor != nil)
            .accessibilityHidden(editor != nil)
            .overlay {
                GeometryReader { proxy in
                    ZStack(alignment: .trailing) {
                        if editor != nil {
                            Color.black.opacity(FundEditor.backdropOpacity)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    cancelRequestCount += 1
                                }
                                .accessibilityLabel("Dismiss editor")
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction {
                                    cancelRequestCount += 1
                                }
                                .transition(.opacity)
                                .zIndex(0)
                        }
                        if let editor {
                            editor.panel
                                .environment(\.fundEditorCancelRequestCount, cancelRequestCount)
                                .frame(width: FundEditor.width(in: proxy.size.width), height: proxy.size.height)
                                .background(.regularMaterial)
                                .overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 1) }
                                .shadow(color: .black.opacity(0.16), radius: 16, x: -4)
                                .accessibilityAddTraits(.isModal)
                                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                                .zIndex(1)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .trailing)
                }
                .clipped()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: editor != nil)
            }
            .environment(\.fundEditor, $editor)
    }
}
#endif

struct FundEditorForm<Content: View>: View {
    let title: String
    let isSaving: Bool
    let canSave: Bool
    let isDirty: Bool
    let saveDisabledReason: String?
    @State private var showDiscardConfirm = false
    #if os(macOS)
    @Environment(\.fundEditorCancelRequestCount) private var cancelRequestCount
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif
    private var dismiss = DismissFundEditor()
    let save: () -> Void
    @ViewBuilder let content: () -> Content

    init(title: String, isSaving: Bool, canSave: Bool, isDirty: Bool,
         saveDisabledReason: String? = nil,
         save: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.isSaving = isSaving
        self.canSave = canSave
        self.isDirty = isDirty
        self.saveDisabledReason = saveDisabledReason
        self.save = save
        self.content = content
    }

    var body: some View {
        #if os(macOS)
        layout
            .formSheetGuard(isDirty: isDirty, isSaving: isSaving, showDiscardConfirm: $showDiscardConfirm, onDiscard: { dismiss() })
            .onChange(of: cancelRequestCount) { _, _ in
                cancel()
            }
        #else
        layout.formSheetGuard(isDirty: isDirty, isSaving: isSaving, showDiscardConfirm: $showDiscardConfirm, onDiscard: { dismiss() })
        #endif
    }

    @ViewBuilder
    private var layout: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                cancelButton.keyboardShortcut(.cancelAction)
                saveButton.buttonStyle(.borderedProminent).keyboardShortcut("s")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            content()
                .scrollContentBackground(.hidden)
        }
        #else
        NavigationStack {
            content()
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { cancelButton }
                    ToolbarItem(placement: .confirmationAction) { saveButton }
                }
        }
        #endif
    }

    private func cancel() {
        dismissIfNotSaving(isDirty: isDirty, isSaving: isSaving, showDiscardConfirm: &showDiscardConfirm) {
            dismiss()
        }
    }

    private var cancelButton: some View {
        Button("Cancel", action: cancel).disabled(isSaving)
    }

    private var saveButton: some View {
        let isSaveDisabled = isSaving || !canSave
        let resolvedReason: String? = isSaving
            ? "Saving changes."
            : (saveDisabledReason ?? (!canSave ? "Fix invalid or missing fields to save." : nil))
        return Button("Save", action: save)
            .disabled(isSaveDisabled)
            .disabledReasonHint(resolvedReason, isDisabled: isSaveDisabled)
    }
}

struct DismissFundEditor: DynamicProperty {
    #if os(macOS)
    @Environment(\.fundEditor) private var editor
    #else
    @Environment(\.dismiss) private var dismiss
    #endif

    @MainActor func callAsFunction() {
        #if os(macOS)
        editor.wrappedValue = nil
        #else
        dismiss()
        #endif
    }
}

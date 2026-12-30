import SwiftUI

#if os(macOS)
/// Capture the target at open time so an incoming deep link cannot redirect a save.
enum FundEditor: Identifiable {
    case fund(FundData)
    case entry(FundData, FundEntry, Int)

    static let sheetMinWidth: CGFloat = 480
    static let sheetIdealWidth: CGFloat = 560
    static let sheetMinHeight: CGFloat = 520
    static let sheetIdealHeight: CGFloat = 620

    var id: String {
        switch self {
        case .fund(let fund):
            "fund:\(fund.id)"
        case .entry(let fund, let entry, let index):
            "entry:\(fund.id):\(index):\(entry.id)"
        }
    }

    @MainActor @ViewBuilder
    var panel: some View {
        Group {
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
        .frame(
            minWidth: Self.sheetMinWidth,
            idealWidth: Self.sheetIdealWidth,
            minHeight: Self.sheetMinHeight,
            idealHeight: Self.sheetIdealHeight
        )
    }
}

extension EnvironmentValues {
    @Entry var fundEditor: Binding<FundEditor?> = .constant(nil)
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
    @Binding var editor: FundEditor?

    func body(content: Content) -> some View {
        content
            .sheet(item: $editor) { activeEditor in
                activeEditor.panel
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
        layout.formSheetGuard(
            isDirty: isDirty,
            isSaving: isSaving,
            showDiscardConfirm: $showDiscardConfirm,
            onDiscard: { dismiss() }
        )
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
    @Environment(\.dismiss) private var dismiss

    @MainActor func callAsFunction() {
        dismiss()
    }
}

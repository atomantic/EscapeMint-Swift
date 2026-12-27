import SwiftUI

/// Shared modal sheet guard that blocks interactive swipe-to-dismiss whenever a form
/// has unsaved edits or is actively saving, and presents a discard confirmation dialog
/// when the user taps Cancel on a dirty form.
struct FormSheetGuard: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let isDirty: Bool
    let isSaving: Bool
    @Binding var showDiscardConfirm: Bool
    var onDiscard: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(isDirty || isSaving)
            .confirmationDialog("Discard changes?", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) {
                    if let onDiscard {
                        onDiscard()
                    } else {
                        dismiss()
                    }
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("You have unsaved changes that will be lost.")
            }
    }
}

/// Shared cancel-guard logic for modal form sheets.
/// Does nothing while saving; prompts to discard when dirty; otherwise dismisses immediately.
func dismissIfNotSaving(
    isDirty: Bool,
    isSaving: Bool,
    showDiscardConfirm: inout Bool,
    dismiss: () -> Void
) {
    guard !isSaving else { return }
    if isDirty {
        showDiscardConfirm = true
    } else {
        dismiss()
    }
}

extension View {
    /// Guard a modal form sheet against accidental swipe dismissal or unconfirmed Cancel
    /// while it has unsaved edits or an in-flight save.
    func formSheetGuard(
        isDirty: Bool,
        isSaving: Bool,
        showDiscardConfirm: Binding<Bool>,
        onDiscard: (() -> Void)? = nil
    ) -> some View {
        modifier(FormSheetGuard(
            isDirty: isDirty,
            isSaving: isSaving,
            showDiscardConfirm: showDiscardConfirm,
            onDiscard: onDiscard
        ))
    }
}

import SwiftUI

/// A keyboard-accessible collapsible section header built on a native `Button`.
/// Exposes button role and `"Expanded"` / `"Collapsed"` state to assistive technologies
/// via `.accessibilityValue` (WCAG 2.2 SC 2.1.1, SC 4.1.2, Technique G135).
struct CollapsibleSectionHeader<Label: View>: View {
    let isExpanded: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    init(
        isExpanded: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.isExpanded = isExpanded
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

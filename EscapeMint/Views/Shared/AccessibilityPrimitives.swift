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
        let direction = numericValue >= 0 ? "gain" : "loss"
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
    let label: String
    let isButton: Bool

    func body(content: Content) -> some View {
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
    }
}

extension View {
    /// Combines a custom `Grid` or `HStack` table row into a single accessible
    /// element with explicit column names and optional `.isButton` trait.
    func accessibleTableRow(columns: [AccessibleTableColumn], isButton: Bool = true) -> some View {
        modifier(AccessibleTableRowModifier(
            label: AccessibleTableRowSummary.label(columns: columns),
            isButton: isButton
        ))
    }
}

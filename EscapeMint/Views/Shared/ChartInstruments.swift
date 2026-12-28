import SwiftUI

/// One cursor per screen. A chart can only release the cursor it owns.
@Observable final class ChartCursor {
    private(set) var date: String?
    private var owner: UUID?

    func update(_ date: String?, from source: UUID) {
        guard date != nil || owner == source else { return }
        owner = date == nil ? nil : source
        self.date = date
    }

    func matchingIndex<T: DateIdentifiable>(in entries: [T]) -> Int? {
        guard let date else { return nil }
        // A cropped margin series or a differently sampled chart may lack this observation.
        return entries.firstIndex { $0.date == date }
    }
}

extension EnvironmentValues {
    @Entry var chartCursor: ChartCursor?
    @Entry var expandedPlotHeight: CGFloat?
}

struct ChartFocusButton<Plot: View>: View {
    let title: String
    @ViewBuilder let plot: () -> Plot
    @State private var expanded = false

    var body: some View {
        Button { expanded = true } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.callout.weight(.medium))
                .foregroundStyle(.textSecondary)
        }
        .buttonStyle(.accessiblePlain)
        .accessibilityIdentifier("expand-\(title)")
        .accessibilityLabel("Expand \(title)")
        .help("Expand \(title)")
        .sheet(isPresented: $expanded) {
            NavigationStack {
                GeometryReader { proxy in
                    ScrollView {
                        plot()
                            .environment(\.expandedPlotHeight, max(240, proxy.size.height - 154))
                            .environment(\.chartCursor, nil)
                            .padding()
                    }
                }
                .background(Color.bg)
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { expanded = false }
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            #if os(macOS)
            .frame(minWidth: 520, idealWidth: 900, minHeight: 420, idealHeight: 620)
            #endif
        }
    }
}

struct InstrumentPlotHeight: ViewModifier {
    @Environment(\.expandedPlotHeight) private var expanded
    let minimum: CGFloat

    func body(content: Content) -> some View {
        content.frame(minHeight: max(minimum, expanded ?? 0))
    }
}

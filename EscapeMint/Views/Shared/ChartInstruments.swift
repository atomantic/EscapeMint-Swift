import SwiftUI

/// One cursor per screen. A chart can only release the cursor it owns.
@Observable final class ChartCursor {
    private(set) var date: String?
    @ObservationIgnored private var owner: UUID?

    func update(_ date: String?, from source: UUID) {
        guard date != nil || owner == source else { return }
        let nextOwner: UUID? = date == nil ? nil : source
        guard self.date != date || owner != nextOwner else { return }
        owner = nextOwner
        if self.date != date {
            self.date = date
        }
    }

    func matchingIndex<T: DateIdentifiable>(in entries: [T]) -> Int? {
        guard let target = date, !entries.isEmpty else { return nil }
        // A cropped margin series or a differently sampled chart may lack this observation.
        if entries.count <= 4 {
            return entries.firstIndex { $0.date == target }
        }

        var minBound = entries[0].date
        var maxBound = entries[entries.count - 1].date
        if minBound > maxBound {
            return entries.firstIndex { $0.date == target }
        }

        var low = 0
        var high = entries.count
        while low < high {
            let mid = low + (high - low) / 2
            let midDate = entries[mid].date
            if midDate < minBound || midDate > maxBound {
                return entries.firstIndex { $0.date == target }
            }
            if midDate < target {
                low = mid + 1
                minBound = midDate
            } else {
                high = mid
                maxBound = midDate
            }
        }

        if low < entries.count {
            let candidateDate = entries[low].date
            if candidateDate < minBound || candidateDate > maxBound {
                return entries.firstIndex { $0.date == target }
            }
            if low > 0, entries[low - 1].date > candidateDate {
                return entries.firstIndex { $0.date == target }
            }
            return candidateDate == target ? low : nil
        }

        if low > 0, entries[low - 1].date > maxBound {
            return entries.firstIndex { $0.date == target }
        }
        return nil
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

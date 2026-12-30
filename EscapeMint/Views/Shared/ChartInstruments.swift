import SwiftUI

/// Pre-validated ordering metadata for a `DateIdentifiable` series.
/// Validates raw `date` (lexical) and parsed `dateValue` (chronological) ordering
/// independently in a single O(N) pass so binary searches are only used when proven valid.
struct ChartDateSearchIndex: Equatable, Sendable {
    static let empty = ChartDateSearchIndex(count: 0, isRawDateSorted: true, isParsedDateSorted: true)

    let count: Int
    let isRawDateSorted: Bool
    let isParsedDateSorted: Bool

    private init(count: Int, isRawDateSorted: Bool, isParsedDateSorted: Bool) {
        self.count = count
        self.isRawDateSorted = isRawDateSorted
        self.isParsedDateSorted = isParsedDateSorted
    }

    init<T: DateIdentifiable>(entries: [T]) {
        let count = entries.count
        var rawSorted = true
        var parsedSorted = true

        if count > 1 {
            var prevRaw = entries[0].date
            var prevParsed = entries[0].dateValue.timeIntervalSinceReferenceDate
            for idx in 1..<count {
                let raw = entries[idx].date
                let parsed = entries[idx].dateValue.timeIntervalSinceReferenceDate
                if raw < prevRaw {
                    rawSorted = false
                }
                if !(prevParsed <= parsed) {
                    parsedSorted = false
                }
                if !rawSorted && !parsedSorted {
                    break
                }
                prevRaw = raw
                prevParsed = parsed
            }
        }

        self.count = count
        self.isRawDateSorted = rawSorted
        self.isParsedDateSorted = parsedSorted
    }
}

/// Non-observable per-view cache that validates a chart series' date ordering once per
/// backing array buffer so repeated 60–120 Hz scrub lookups stay O(log N) without
/// mutating SwiftUI `@State` during `body` evaluation.
@MainActor
final class ChartDateIndexCache<T: DateIdentifiable> {
    private var cachedEntries: [T] = []
    private var cachedAddress: UnsafePointer<T>?
    private var cachedCount = -1
    private var cachedIndex = ChartDateSearchIndex.empty

    nonisolated init() {}

    func index(for entries: [T]) -> ChartDateSearchIndex {
        let count = entries.count
        if count == 0 {
            if cachedCount != 0 {
                cachedEntries = []
                cachedAddress = nil
                cachedCount = 0
                cachedIndex = .empty
            }
            return .empty
        }

        let address: UnsafePointer<T>? = entries.withContiguousStorageIfAvailable { $0.baseAddress } ?? nil
        if let address, cachedCount == count, cachedAddress == address {
            return cachedIndex
        }

        let validated = ChartDateSearchIndex(entries: entries)
        // Retain a CoW reference to `entries` while cached so its backing buffer cannot
        // be freed and reallocated at the same address for a different array.
        cachedEntries = entries
        cachedAddress = address
        cachedCount = count
        cachedIndex = validated
        return validated
    }
}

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

    /// Returns the first index whose `date` matches `self.date`.
    /// Uses O(log N) lower-bound binary search when `searchIndex` confirms `entries` is
    /// non-decreasing by raw `date`; otherwise falls back to exact O(N) linear `firstIndex`.
    func matchingIndex<T: DateIdentifiable>(
        in entries: [T],
        searchIndex: ChartDateSearchIndex? = nil
    ) -> Int? {
        guard let target = date, !entries.isEmpty else { return nil }
        // A cropped margin series or a differently sampled chart may lack this observation.
        guard let searchIndex, searchIndex.count == entries.count, searchIndex.isRawDateSorted else {
            return entries.firstIndex { $0.date == target }
        }

        var low = 0
        var high = entries.count
        while low < high {
            let mid = low + (high - low) / 2
            if entries[mid].date < target {
                low = mid + 1
            } else {
                high = mid
            }
        }

        guard low < entries.count, entries[low].date == target else { return nil }
        return low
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

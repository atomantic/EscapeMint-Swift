import SwiftUI

/// Underlying `SwiftUI.Layout` for `CardGrid`. Compact groups of cards share
/// the actual pane width, balance incomplete rows (e.g. 7 charts become 4 + 3),
/// and give each row its own column width.
struct CardGridLayout: SwiftUI.Layout {
    var minimumWidth: CGFloat
    var spacing: CGFloat = 12
    var maxColumns: Int = .max

    /// Collapses multi-column grids to a single column at accessibility Dynamic Type sizes
    /// so cards reflow cleanly without horizontal crowding (WCAG 2.2 SC 1.4.10).
    static func effectiveMaxColumns(_ maxColumns: Int, for dynamicTypeSize: DynamicTypeSize) -> Int {
        dynamicTypeSize.isAccessibilitySize ? 1 : maxColumns
    }

    func columnCapacity(width: CGFloat) -> Int {
        guard width.isFinite else { return maxColumns }
        return min(maxColumns, max(1, Int((width + spacing) / (minimumWidth + spacing))))
    }

    /// LazyVGrid needs one column count for the whole group. Four funds
    /// in a three-column pane should form two pairs.
    static func balancedColumns(count: Int, capacity: Int) -> Int {
        let rows = rowCount(count: count, capacity: capacity)
        return rows == 0 ? 1 : (count + rows - 1) / rows
    }

    private static func rowCount(count: Int, capacity: Int) -> Int {
        let columns = max(1, min(count, capacity))
        return (count + columns - 1) / columns
    }

    func rowCounts(for count: Int, width: CGFloat) -> [Int] {
        let rows = Self.rowCount(count: count, capacity: columnCapacity(width: width))
        return (0..<rows).map { count / rows + ($0 < count % rows ? 1 : 0) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minimumWidth
        let height = arrange(subviews, width: width, origin: nil)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(subviews, width: bounds.width, origin: bounds.origin)
    }

    private func arrange(_ subviews: Subviews, width: CGFloat, origin: CGPoint?) -> CGFloat {
        var start = 0
        var y: CGFloat = 0
        for count in rowCounts(for: subviews.count, width: width) {
            if start > 0 { y += spacing }
            let cellWidth = (width - CGFloat(count - 1) * spacing) / CGFloat(count)
            let proposal = ProposedViewSize(width: cellWidth, height: nil)
            let row = subviews[start..<(start + count)]
            let height = row.reduce(CGFloat.zero) { max($0, $1.sizeThatFits(proposal).height) }
            if let origin {
                for (column, cell) in row.enumerated() {
                    let x = origin.x + CGFloat(column) * (cellWidth + spacing)
                    cell.place(at: CGPoint(x: x, y: origin.y + y), anchor: .topLeading,
                               proposal: ProposedViewSize(width: cellWidth, height: height))
                }
            }
            y += height
            start += count
        }
        return y
    }
}

/// Dynamic Type-aware grid wrapper backed by `CardGridLayout`.
/// Automatically collapses to a single full-width column when `dynamicTypeSize.isAccessibilitySize` is true.
struct CardGrid: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let minimumWidth: CGFloat
    let spacing: CGFloat
    let maxColumns: Int
    private let renderContent: (@MainActor (CardGridLayout) -> AnyView)?

    init<Content: View>(
        minimumWidth: CGFloat,
        spacing: CGFloat = 12,
        maxColumns: Int = .max,
        @ViewBuilder content: () -> Content
    ) {
        let builtContent = content()
        self.minimumWidth = minimumWidth
        self.spacing = spacing
        self.maxColumns = maxColumns
        self.renderContent = { layout in
            AnyView(layout { builtContent })
        }
    }

    nonisolated init(minimumWidth: CGFloat, spacing: CGFloat = 12, maxColumns: Int = .max) {
        self.minimumWidth = minimumWidth
        self.spacing = spacing
        self.maxColumns = maxColumns
        self.renderContent = nil
    }

    nonisolated private var baseLayout: CardGridLayout {
        CardGridLayout(minimumWidth: minimumWidth, spacing: spacing, maxColumns: maxColumns)
    }

    nonisolated func columnCapacity(width: CGFloat) -> Int {
        baseLayout.columnCapacity(width: width)
    }

    nonisolated func rowCounts(for count: Int, width: CGFloat) -> [Int] {
        baseLayout.rowCounts(for: count, width: width)
    }

    nonisolated static func balancedColumns(count: Int, capacity: Int) -> Int {
        CardGridLayout.balancedColumns(count: count, capacity: capacity)
    }

    var body: some View {
        let effectiveLayout = CardGridLayout(
            minimumWidth: minimumWidth,
            spacing: spacing,
            maxColumns: CardGridLayout.effectiveMaxColumns(maxColumns, for: dynamicTypeSize)
        )
        if let renderContent {
            renderContent(effectiveLayout)
        }
    }
}

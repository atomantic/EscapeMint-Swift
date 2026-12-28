import SwiftUI

/// Compact groups of cards share the actual pane width. Balance incomplete
/// rows (e.g. 7 charts become 4 + 3) and give each row its own column width.
struct CardGrid: SwiftUI.Layout {
    var minimumWidth: CGFloat
    var spacing: CGFloat = 12
    var maxColumns: Int = .max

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

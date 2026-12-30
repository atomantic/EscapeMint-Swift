import SwiftUI
import Charts

// MARK: - Chart Readout Line

/// A single labeled series value displayed in the pinned chart readout banner
/// and spoken by VoiceOver.
struct ChartReadoutLine: Equatable, Sendable {
    let label: String
    let value: String
    let color: Color
    let style: ChartSeriesStyle
}

// MARK: - Chart Hover Rule Line

struct ChartHoverLine: Shape {
    let xPos: CGFloat
    let yStart: CGFloat
    let yEnd: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: xPos, y: yStart))
        path.addLine(to: CGPoint(x: xPos, y: yEnd))
        return path
    }
}

// MARK: - Pure Scrubbing & Accessibility Helpers

/// Pure index navigation, date snapping, and VoiceOver formatting logic shared
/// across all interactive charts and covered by unit tests.
enum ChartScrubbing {
    /// Steps `current` by `delta` clamped to `0..<(count)`.
    /// When `current` is `nil`, stepping forward selects `0` and stepping backward selects `count - 1`.
    static func stepIndex(current: Int?, delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        if let current {
            return min(count - 1, max(0, current + delta))
        }
        return delta >= 0 ? 0 : count - 1
    }

    /// Jumps to the first (`0`) or last (`count - 1`) entry.
    static func boundaryIndex(isEnd: Bool, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return isEnd ? count - 1 : 0
    }

    /// Returns the index of the entry whose `dateValue` is closest to `targetDate`.
    /// Uses O(log N) binary search when `searchIndex` confirms `entries` is non-decreasing
    /// by parsed `dateValue` (preserving earlier-index tie-breaking and first-occurrence
    /// semantics for duplicate dates); otherwise falls back to exact O(N) linear scan.
    static func nearestIndex<T: DateIdentifiable>(
        for targetDate: Date,
        in entries: [T],
        searchIndex: ChartDateSearchIndex? = nil
    ) -> Int? {
        guard !entries.isEmpty else { return nil }
        guard entries.count > 1 else { return 0 }
        guard let searchIndex, searchIndex.count == entries.count, searchIndex.isParsedDateSorted else {
            return linearNearestIndex(for: targetDate, in: entries)
        }

        let targetTime = targetDate.timeIntervalSinceReferenceDate
        var low = 0
        var high = entries.count
        while low < high {
            let mid = low + (high - low) / 2
            if entries[mid].dateValue.timeIntervalSinceReferenceDate < targetTime {
                low = mid + 1
            } else {
                high = mid
            }
        }

        if low == 0 {
            return 0
        }
        if low == entries.count {
            let lastIndex = entries.count - 1
            let lastTime = entries[lastIndex].dateValue.timeIntervalSinceReferenceDate
            return firstIndexOfSameTimestamp(endingAt: lastIndex, timestamp: lastTime, in: entries)
        }

        let left = low - 1
        let right = low
        let leftTime = entries[left].dateValue.timeIntervalSinceReferenceDate
        let rightTime = entries[right].dateValue.timeIntervalSinceReferenceDate

        let leftDistance = abs(leftTime - targetTime)
        let rightDistance = abs(rightTime - targetTime)
        if rightDistance < leftDistance {
            return right
        }
        return firstIndexOfSameTimestamp(endingAt: left, timestamp: leftTime, in: entries)
    }

    private static func firstIndexOfSameTimestamp<T: DateIdentifiable>(
        endingAt index: Int,
        timestamp: TimeInterval,
        in entries: [T]
    ) -> Int {
        guard index > 0, entries[index - 1].dateValue.timeIntervalSinceReferenceDate == timestamp else {
            return index
        }
        var low = 0
        var high = index
        while low < high {
            let mid = low + (high - low) / 2
            if entries[mid].dateValue.timeIntervalSinceReferenceDate < timestamp {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private static func linearNearestIndex<T: DateIdentifiable>(for targetDate: Date, in entries: [T]) -> Int {
        var bestIndex = 0
        var bestDistance = abs(entries[0].dateValue.timeIntervalSince(targetDate))
        for idx in 1..<entries.count {
            let distance = abs(entries[idx].dateValue.timeIntervalSince(targetDate))
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = idx
            }
        }
        return bestIndex
    }

    /// Maps a normalized horizontal position `fraction` in `[0, 1]` onto the nearest
    /// entry along the temporal X-axis (falling back to index interpolation if dates match).
    static func nearestIndex<T: DateIdentifiable>(
        forFraction fraction: Double,
        in entries: [T],
        searchIndex: ChartDateSearchIndex? = nil
    ) -> Int? {
        guard !entries.isEmpty else { return nil }
        guard entries.count > 1 else { return 0 }
        let clamped = min(max(fraction, 0), 1)
        let minTime = entries[0].dateValue.timeIntervalSinceReferenceDate
        let maxTime = entries[entries.count - 1].dateValue.timeIntervalSinceReferenceDate
        let span = maxTime - minTime
        if span > 0 {
            let targetDate = Date(timeIntervalSinceReferenceDate: minTime + clamped * span)
            return nearestIndex(for: targetDate, in: entries, searchIndex: searchIndex)
        }
        return min(entries.count - 1, max(0, Int((clamped * Double(entries.count - 1)).rounded())))
    }

    /// Normalized `[0, 1]` X position for `index` along the temporal X-axis.
    static func xFraction<T: DateIdentifiable>(for index: Int, in entries: [T]) -> Double {
        guard entries.count > 1, index >= 0, index < entries.count else { return 0 }
        let minTime = entries[0].dateValue.timeIntervalSinceReferenceDate
        let maxTime = entries[entries.count - 1].dateValue.timeIntervalSinceReferenceDate
        let span = maxTime - minTime
        if span > 0 {
            let t = entries[index].dateValue.timeIntervalSinceReferenceDate
            return min(max((t - minTime) / span, 0), 1)
        }
        return Double(index) / Double(entries.count - 1)
    }

    /// Formats the VoiceOver `.accessibilityValue` for the selected point (or latest point
    /// when no point is actively selected), preserving true unclamped values.
    static func accessibilityValue<T: DateIdentifiable>(
        entries: [T],
        selectedIndex: Int?,
        linesForEntry: (T) -> [ChartReadoutLine]
    ) -> String {
        guard !entries.isEmpty else { return "No data" }
        if let idx = selectedIndex, idx >= 0, idx < entries.count {
            let entry = entries[idx]
            let dateText = formatTooltipDate(entry.date)
            let seriesText = linesForEntry(entry)
                .map { "\($0.label) \($0.value)" }
                .joined(separator: ", ")
            return seriesText.isEmpty ? dateText : "\(dateText), \(seriesText)"
        }
        if let last = entries.last {
            let dateText = formatTooltipDate(last.date)
            let seriesText = linesForEntry(last)
                .map { "\($0.label) \($0.value)" }
                .joined(separator: ", ")
            return seriesText.isEmpty ? "Latest \(dateText)" : "Latest \(dateText), \(seriesText)"
        }
        return "No data"
    }
}

// MARK: - Plot Frame Preference Key

private struct ChartPlotFramePreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}

// MARK: - Pinned Chart Readout Banner

/// Hover-safe inline readout bar rendered outside the chart plot's hover hit-test region.
/// Moving the pointer onto this banner never alters `hoverIndex` or obscures chart marks
/// (WCAG 2.2 SC 1.4.13). The Clear button is excluded from keyboard Tab order so users
/// tab cleanly between charts and dismiss via Escape.
struct ChartReadoutBanner: View {
    let date: String
    let lines: [ChartReadoutLine]
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(formatTooltipDate(date))
                .font(.caption2)
                .fontWeight(.semibold)
                .foregroundStyle(.textPrimary)
                .fixedSize()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        HStack(spacing: 4) {
                            readoutSwatch(for: line)
                            Text("\(line.label):")
                                .font(.caption2)
                                .foregroundStyle(.textMuted)
                            Text(line.value)
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.textPrimary)
                        }
                        .fixedSize()
                    }
                }
            }

            Button(action: onClear) {
                HStack(spacing: 2) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption2)
                    Text("Clear")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(.textSecondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.bgCard.opacity(0.8))
                .clipShape(.rect(cornerRadius: 4))
            }
            .buttonStyle(.accessiblePlain)
            .focusable(false)
            .keyboardShortcut(.escape, modifiers: [])
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.bgInput)
        .clipShape(.rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.cardBorder, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private func readoutSwatch(for line: ChartReadoutLine) -> some View {
        let style = line.style
        return ZStack {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 4))
                path.addLine(to: CGPoint(x: 10, y: 4))
            }
            .stroke(line.color, style: StrokeStyle(lineWidth: style.lineWidth, dash: style.dash))
            if let symbolName = style.symbol?.sfSymbolName {
                Image(systemName: symbolName)
                    .font(.system(size: 5, weight: .bold))
                    .foregroundStyle(line.color)
            }
        }
        .frame(width: 10, height: 8)
        .accessibilityHidden(true)
    }
}

// MARK: - Linked Cursor Rule Overlay

/// Leaf overlay that owns observing `ChartCursor` and rendering `ChartHoverLine`.
/// Keeping `cursor?.matchingIndex(in:)` inside this leaf view prevents linked hover
/// updates from invalidating `AccessibleChartInspectionModifier.body` or sibling chart content.
struct ChartLinkedRuleOverlay<T: DateIdentifiable>: View {
    let entries: [T]
    let activeIndex: Int?
    let cursor: ChartCursor?
    let searchIndex: ChartDateSearchIndex?
    let frame: CGRect
    let xPosition: (T, Int) -> CGFloat
    let clampToFrame: Bool

    init(
        entries: [T],
        activeIndex: Int?,
        cursor: ChartCursor?,
        searchIndex: ChartDateSearchIndex? = nil,
        frame: CGRect,
        xPosition: @escaping (T, Int) -> CGFloat,
        clampToFrame: Bool
    ) {
        self.entries = entries
        self.activeIndex = activeIndex
        self.cursor = cursor
        self.searchIndex = searchIndex
        self.frame = frame
        self.xPosition = xPosition
        self.clampToFrame = clampToFrame
    }

    var ruleIndex: Int? {
        activeIndex ?? cursor?.matchingIndex(in: entries, searchIndex: searchIndex)
    }

    var body: some View {
        if let idx = ruleIndex, idx >= 0, idx < entries.count {
            let rawX = xPosition(entries[idx], idx)
            let xPos = clampToFrame ? min(max(rawX, frame.minX), frame.maxX) : rawX
            ChartHoverLine(xPos: xPos, yStart: frame.minY, yEnd: frame.maxY)
                .stroke(
                    Color.chartReferenceLine,
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )
        }
    }
}

// MARK: - Accessible Chart Inspection Modifier

/// Unified interactive inspection modifier for both single `Chart` views and composite
/// dual-axis charts (such as `DerivativesMarginChart`).
///
/// Provides:
/// - Keyboard focus + focus ring, Left/Right Arrow (±1), Shift+Arrow (±10), Home/End, Escape (SC 2.1.1)
/// - VoiceOver single adjustable element with full date + unclamped series announcement
/// - Scroll-safe touch scrubbing on iOS/iPadOS via `.chartXSelection(value:)` (or horizontal-only drag on composite charts)
/// - Pointer hover via `.onContinuousHover` with a hover-safe pinned readout banner (SC 1.4.13)
struct AccessibleChartInspectionModifier<T: DateIdentifiable>: ViewModifier {
    let title: String
    let entries: [T]
    let descriptor: AccessibleChartDescriptor?
    let lazyDescriptor: LazyAccessibleChartDescriptor?
    let usesChartXSelection: Bool
    let readoutLines: (T) -> [ChartReadoutLine]

    @Environment(\.chartCursor) private var cursor
    @State private var source = UUID()
    @State private var indexCache = ChartDateIndexCache<T>()
    @State private var hoverIndex: Int?
    @State private var selectedDate: Date?
    @State private var plotFrame: CGRect = .zero
    @State private var isHoveringContainer = false
    @State private var isSelectionPinned = false
    @State private var cachedLabelDescriptor: LazyAccessibleChartDescriptor?
    @State private var cachedAccessibilityLabel: String?
    @FocusState private var isFocused: Bool

    init(
        title: String,
        entries: [T],
        descriptor: AccessibleChartDescriptor? = nil,
        usesChartXSelection: Bool = true,
        readoutLines: @escaping (T) -> [ChartReadoutLine]
    ) {
        self.title = title
        self.entries = entries
        self.descriptor = descriptor
        self.lazyDescriptor = nil
        self.usesChartXSelection = usesChartXSelection
        self.readoutLines = readoutLines
    }

    init(
        title: String,
        entries: [T],
        lazyDescriptor: LazyAccessibleChartDescriptor?,
        usesChartXSelection: Bool = true,
        readoutLines: @escaping (T) -> [ChartReadoutLine]
    ) {
        self.title = title
        self.entries = entries
        self.descriptor = nil
        self.lazyDescriptor = lazyDescriptor
        self.usesChartXSelection = usesChartXSelection
        self.readoutLines = readoutLines
    }

    private var activeIndex: Int? {
        guard let idx = hoverIndex, idx >= 0, idx < entries.count else { return nil }
        return idx
    }

    private var resolvedAccessibilityLabel: String {
        if let lazyDescriptor {
            if cachedLabelDescriptor == lazyDescriptor, let cachedAccessibilityLabel {
                return cachedAccessibilityLabel
            }
            return lazyDescriptor.accessibilityLabel
        }
        return descriptor?.accessibilityLabel ?? title
    }

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            interactivePlot(content)
                .focusable()
                .focused($isFocused)
                .focusEffectDisabled()
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isFocused ? Color.mint : Color.clear, lineWidth: 2)
                        .allowsHitTesting(false)
                }
                .onKeyPress(phases: [.down, .repeat]) { press in
                    handleKeyPress(press)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(resolvedAccessibilityLabel)
                .accessibilityValue(
                    ChartScrubbing.accessibilityValue(
                        entries: entries,
                        selectedIndex: activeIndex,
                        linesForEntry: readoutLines
                    )
                )
                .accessibilityHint(
                    entries.isEmpty
                        ? ""
                        : "Swipe up or down to inspect values across \(entries.count) dates."
                )
                .accessibilityAdjustableAction { direction in
                    handleAdjustableAction(direction)
                }
                .accessibilityAction(named: "Clear selection") {
                    clearSelection()
                }
                .optionalChartDescriptor(descriptor, lazyDescriptor: lazyDescriptor)
                .onChange(of: lazyDescriptor, initial: true) { _, newDescriptor in
                    cachedLabelDescriptor = newDescriptor
                    cachedAccessibilityLabel = newDescriptor?.accessibilityLabel
                }

            if let idx = activeIndex {
                let entry = entries[idx]
                ChartReadoutBanner(
                    date: entry.date,
                    lines: readoutLines(entry),
                    onClear: clearSelection
                )
            }
        }
        .contentShape(Rectangle())
        .onChange(of: activeIndex.map { entries[$0].date }) { _, date in
            cursor?.update(date, from: source)
        }
        .onDisappear { cursor?.update(nil, from: source) }
        .onHover { hovering in
            isHoveringContainer = hovering
            if !hovering && !isSelectionPinned && !isFocused {
                hoverIndex = nil
            }
        }
        .onChange(of: isFocused) { _, focused in
            if !focused && !isHoveringContainer {
                clearSelection()
            }
        }
        .onChange(of: entries.count) { _, newCount in
            if let idx = hoverIndex, idx >= newCount {
                hoverIndex = newCount > 0 ? newCount - 1 : nil
            }
        }
    }

    @ViewBuilder
    private func interactivePlot(_ content: Content) -> some View {
        let searchIndex = indexCache.index(for: entries)
        if usesChartXSelection {
            content
                .chartXSelection(value: $selectedDate)
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        if let anchor = proxy.plotFrame {
                            let frame = geo[anchor]
                            Color.clear
                                .preference(key: ChartPlotFramePreferenceKey.self, value: frame)
                                .overlay {
                                    ChartLinkedRuleOverlay(
                                        entries: entries,
                                        activeIndex: activeIndex,
                                        cursor: cursor,
                                        searchIndex: searchIndex,
                                        frame: frame,
                                        xPosition: { entry, idx in
                                            if let pos = proxy.position(forX: entry.dateValue) {
                                                return frame.origin.x + pos
                                            }
                                            let frac = ChartScrubbing.xFraction(for: idx, in: entries)
                                            return frame.origin.x + CGFloat(frac) * frame.width
                                        },
                                        clampToFrame: true
                                    )
                                }
                        }
                    }
                    .allowsHitTesting(false)
                }
                .onPreferenceChange(ChartPlotFramePreferenceKey.self) { frame in
                    plotFrame = frame
                }
                .onContinuousHover { phase in
                    handleContinuousHover(phase)
                }
                .onChange(of: selectedDate) { _, newDate in
                    guard let newDate else { return }
                    let currentSearchIndex = indexCache.index(for: entries)
                    if let idx = ChartScrubbing.nearestIndex(for: newDate, in: entries, searchIndex: currentSearchIndex) {
                        if hoverIndex != idx {
                            hoverIndex = idx
                        }
                        isSelectionPinned = true
                    }
                }
        } else {
            content
                .overlay {
                    GeometryReader { geo in
                        let frame = CGRect(origin: .zero, size: geo.size)
                        Color.clear
                            .preference(key: ChartPlotFramePreferenceKey.self, value: frame)
                            .overlay {
                                ChartLinkedRuleOverlay(
                                    entries: entries,
                                    activeIndex: activeIndex,
                                    cursor: cursor,
                                    searchIndex: searchIndex,
                                    frame: frame,
                                    xPosition: { _, idx in
                                        let frac = ChartScrubbing.xFraction(for: idx, in: entries)
                                        return CGFloat(frac) * frame.width
                                    },
                                    clampToFrame: false
                                )
                            }
                    }
                    .allowsHitTesting(false)
                }
                .onPreferenceChange(ChartPlotFramePreferenceKey.self) { frame in
                    plotFrame = frame
                }
                .onContinuousHover { phase in
                    handleContinuousHover(phase)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            updateSelection(forX: value.location.x, pin: true)
                        }
                )
        }
    }

    private func handleContinuousHover(_ phase: HoverPhase) {
        switch phase {
        case .active(let loc):
            updateSelection(forX: loc.x, pin: false)
        case .ended:
            // Preserve selection while pointer transitions from plot onto the pinned readout banner.
            // Outer container `.onHover` clears selection once the pointer leaves both regions.
            break
        @unknown default:
            break
        }
    }

    private func updateSelection(forX x: CGFloat, pin: Bool) {
        guard !entries.isEmpty, plotFrame.width > 0 else { return }
        let frac = Double((x - plotFrame.minX) / plotFrame.width)
        let searchIndex = indexCache.index(for: entries)
        if let idx = ChartScrubbing.nearestIndex(forFraction: frac, in: entries, searchIndex: searchIndex) {
            if hoverIndex != idx {
                hoverIndex = idx
            }
            if pin {
                isSelectionPinned = true
            } else if !isFocused {
                isSelectionPinned = false
            }
        }
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard !entries.isEmpty else { return .ignored }
        let step = press.modifiers.contains(.shift) ? 10 : 1
        switch press.key {
        case .leftArrow:
            hoverIndex = ChartScrubbing.stepIndex(current: hoverIndex, delta: -step, count: entries.count)
            isSelectionPinned = true
            return .handled
        case .rightArrow:
            hoverIndex = ChartScrubbing.stepIndex(current: hoverIndex, delta: step, count: entries.count)
            isSelectionPinned = true
            return .handled
        case .home:
            hoverIndex = ChartScrubbing.boundaryIndex(isEnd: false, count: entries.count)
            isSelectionPinned = true
            return .handled
        case .end:
            hoverIndex = ChartScrubbing.boundaryIndex(isEnd: true, count: entries.count)
            isSelectionPinned = true
            return .handled
        case .escape:
            guard hoverIndex != nil else { return .ignored }
            clearSelection()
            return .handled
        default:
            return .ignored
        }
    }

    private func handleAdjustableAction(_ direction: AccessibilityAdjustmentDirection) {
        switch direction {
        case .increment:
            hoverIndex = ChartScrubbing.stepIndex(current: hoverIndex, delta: 1, count: entries.count)
            isSelectionPinned = true
        case .decrement:
            hoverIndex = ChartScrubbing.stepIndex(current: hoverIndex, delta: -1, count: entries.count)
            isSelectionPinned = true
        @unknown default:
            break
        }
    }

    private func clearSelection() {
        hoverIndex = nil
        selectedDate = nil
        isSelectionPinned = false
    }
}

private extension View {
    @ViewBuilder
    func optionalChartDescriptor(
        _ descriptor: AccessibleChartDescriptor?,
        lazyDescriptor: LazyAccessibleChartDescriptor?
    ) -> some View {
        if let lazyDescriptor {
            self.accessibilityChartDescriptor(lazyDescriptor)
        } else if let descriptor {
            self.accessibilityChartDescriptor(descriptor)
        } else {
            self
        }
    }
}

extension View {
    /// Attaches unified keyboard, VoiceOver, touch, and hover-safe pointer inspection
    /// (plus optional Audio Graphs `AXChartDescriptor`) to an interactive chart plot.
    func accessibleChartInspection<T: DateIdentifiable>(
        title: String,
        entries: [T],
        descriptor: AccessibleChartDescriptor? = nil,
        usesChartXSelection: Bool = true,
        readoutLines: @escaping (T) -> [ChartReadoutLine]
    ) -> some View {
        modifier(
            AccessibleChartInspectionModifier(
                title: title,
                entries: entries,
                descriptor: descriptor,
                usesChartXSelection: usesChartXSelection,
                readoutLines: readoutLines
            )
        )
    }

    /// Attaches unified keyboard, VoiceOver, touch, and hover-safe pointer inspection
    /// (plus optional lazily constructed Audio Graphs `AXChartDescriptor`) to an interactive chart plot.
    func accessibleChartInspection<T: DateIdentifiable>(
        title: String,
        entries: [T],
        lazyDescriptor: LazyAccessibleChartDescriptor?,
        usesChartXSelection: Bool = true,
        readoutLines: @escaping (T) -> [ChartReadoutLine]
    ) -> some View {
        modifier(
            AccessibleChartInspectionModifier(
                title: title,
                entries: entries,
                lazyDescriptor: lazyDescriptor,
                usesChartXSelection: usesChartXSelection,
                readoutLines: readoutLines
            )
        )
    }
}

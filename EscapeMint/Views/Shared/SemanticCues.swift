import SwiftUI

// MARK: - Metric Trend Semantics

/// Explicit financial direction for metrics so visual cues and VoiceOver never
/// infer gain or loss from color alone (WCAG 2.2 SC 1.4.1 / SC 1.3.1).
enum MetricTrend: Equatable, Sendable {
    case neutral
    case gain
    case loss
    case inflow
    case outflow

    /// Derives `.gain`, `.loss`, or `.neutral` from a signed numeric value.
    static func forValue(_ value: Double) -> MetricTrend {
        guard value.isFinite else { return .neutral }
        if value > 0 { return .gain }
        if value < 0 { return .loss }
        return .neutral
    }

    /// Compact SF Symbol rendered alongside colored values so direction is
    /// legible without relying on hue.
    var symbolName: String? {
        switch self {
        case .neutral: return nil
        case .gain: return "arrow.up.right"
        case .loss: return "arrow.down.right"
        case .inflow: return "plus.circle"
        case .outflow: return "minus.circle"
        }
    }

    /// Spoken VoiceOver suffix appended to metric values.
    var accessibilityWord: String? {
        switch self {
        case .neutral: return nil
        case .gain: return "gain"
        case .loss: return "loss"
        case .inflow: return "inflow"
        case .outflow: return "outflow"
        }
    }
}

/// Shared table cell pairing a signed metric string with an optional `MetricTrend`
/// SF Symbol and spoken direction so gain/loss is never conveyed by color alone
/// (WCAG 2.2 SC 1.4.1 / SC 1.3.1).
struct TrendTableCell: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let value: String
    let color: Color
    let trend: MetricTrend
    var alignment: Alignment = .trailing
    var minWidth: CGFloat?

    nonisolated static func minimumScaleFactor(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 1.0 : 0.75
    }

    var accessibilityText: String {
        let suffix = trend.accessibilityWord.map { ", \($0)" } ?? ""
        return "\(value)\(suffix)"
    }

    private var multilineAlignment: TextAlignment {
        switch alignment.horizontal {
        case .leading: return .leading
        case .center: return .center
        default: return .trailing
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            if let symbolName = trend.symbolName {
                Image(systemName: symbolName)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(value)
                .monospacedDigit()
                .dynamicTypeLineLimit(standardLimit: 1)
                .minimumScaleFactor(Self.minimumScaleFactor(for: dynamicTypeSize))
                .multilineTextAlignment(multilineAlignment)
        }
        .foregroundStyle(color)
        .frame(minWidth: minWidth, maxWidth: .infinity, alignment: alignment)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}

// MARK: - Fund Category Badge

extension FundCategory {
    var displayName: String {
        categoryConfig[self]?.label ?? rawValue.capitalized
    }

    /// Distinct non-color SF Symbol shape for each fund category.
    var badgeSymbolName: String {
        switch self {
        case .liquidity: return "drop.fill"
        case .yield: return "diamond.fill"
        case .sov: return "shield.fill"
        case .volatility: return "triangle.fill"
        }
    }
}

/// Shared category indicator pairing `FundCategory` color with a distinct
/// geometric shape and accessible category name, scaled with Dynamic Type.
struct CategoryBadge: View {
    let category: FundCategory?
    let size: CGFloat
    @ScaledMetric private var scaledSize: CGFloat

    init(category: FundCategory?, size: CGFloat = 10) {
        self.category = category
        self.size = size
        self._scaledSize = ScaledMetric(wrappedValue: size, relativeTo: .caption2)
    }

    var symbolName: String {
        category?.badgeSymbolName ?? "circle"
    }

    var accessibilityText: String {
        if let category {
            return "\(category.displayName) category"
        }
        return "Uncategorized"
    }

    var body: some View {
        Image(systemName: symbolName)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .foregroundStyle(Color.forCategory(category))
            .frame(width: scaledSize, height: scaledSize)
            .padding(1)
            .accessibilityLabel(accessibilityText)
    }
}

// MARK: - Scaled Rank & Step Badge

/// Shared circular numbered badge using `.caption2` typography and `@ScaledMetric`
/// dimensions so rank and onboarding step indicators scale with Dynamic Type
/// (WCAG 2.2 SC 1.4.4). Pass `maxDiameter` for chart overlays so inline badges
/// grow with text size without crowding adjacent pie sectors.
struct ScaledRankBadge: View {
    let number: Int
    let baseDiameter: CGFloat
    let maxDiameter: CGFloat?
    let foregroundColor: Color
    let backgroundColor: Color
    let borderColor: Color?
    let fontWeight: Font.Weight

    @ScaledMetric private var scaledDiameter: CGFloat

    init(
        _ number: Int,
        baseDiameter: CGFloat = 16,
        maxDiameter: CGFloat? = nil,
        foregroundColor: Color = .textPrimary,
        backgroundColor: Color = .bgInput,
        borderColor: Color? = .cardBorder,
        fontWeight: Font.Weight = .semibold
    ) {
        self.number = number
        self.baseDiameter = baseDiameter
        self.maxDiameter = maxDiameter
        self.foregroundColor = foregroundColor
        self.backgroundColor = backgroundColor
        self.borderColor = borderColor
        self.fontWeight = fontWeight
        self._scaledDiameter = ScaledMetric(wrappedValue: baseDiameter, relativeTo: .caption2)
    }

    nonisolated static func effectiveDiameter(scaled: CGFloat, maxDiameter: CGFloat?) -> CGFloat {
        guard let maxDiameter else { return scaled }
        return min(scaled, maxDiameter)
    }

    private var diameter: CGFloat {
        Self.effectiveDiameter(scaled: scaledDiameter, maxDiameter: maxDiameter)
    }

    var body: some View {
        Text("\(number)")
            .font(.caption2.weight(fontWeight))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(foregroundColor)
            .frame(width: diameter, height: diameter)
            .background(backgroundColor, in: Circle())
            .overlay {
                if let borderColor {
                    Circle().stroke(borderColor, lineWidth: 1)
                }
            }
    }
}

// MARK: - Chart Series Styles

/// Sendable symbol identifier mapped to SF Symbols for matched legends.
enum ChartSymbolKind: String, CaseIterable, Equatable, Sendable {
    case circle
    case square
    case triangle
    case diamond
    case cross
    case plus

    var sfSymbolName: String {
        switch self {
        case .circle: return "circle.fill"
        case .square: return "square.fill"
        case .triangle: return "triangle.fill"
        case .diamond: return "diamond.fill"
        case .cross: return "xmark"
        case .plus: return "plus"
        }
    }
}

/// Non-color stroke style (dash pattern + optional symbol) shared across all
/// multi-series Swift Charts and their legends (WCAG 2.2 G111).
struct ChartSeriesStyle: Equatable, Sendable {
    let dash: [CGFloat]
    let lineWidth: CGFloat
    let symbol: ChartSymbolKind?

    init(dash: [CGFloat], lineWidth: CGFloat = 2, symbol: ChartSymbolKind? = nil) {
        self.dash = dash
        self.lineWidth = lineWidth
        self.symbol = symbol
    }

    var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: lineWidth, dash: dash)
    }

    static let solid = ChartSeriesStyle(dash: [], lineWidth: 2)
    static let dashed = ChartSeriesStyle(dash: [6, 3], lineWidth: 2)
    static let dotted = ChartSeriesStyle(dash: [2, 2.5], lineWidth: 2)
    static let dashDot = ChartSeriesStyle(dash: [7, 2.5, 2, 2.5], lineWidth: 2)
    static let longDash = ChartSeriesStyle(dash: [10, 4], lineWidth: 2)

    /// Ordered palette of 5 distinct stroke patterns for multi-series charts.
    static let palette: [ChartSeriesStyle] = [
        .solid,
        .dashed,
        .dotted,
        .dashDot,
        .longDash,
    ]

    static func style(for index: Int) -> ChartSeriesStyle {
        palette[abs(index) % palette.count]
    }
}

// MARK: - Area / Zone Legend Swatch

enum LegendHatchDirection: Equatable, Sendable {
    case none
    case forwardSlash
    case backSlash
}

/// Compact patterned swatch for filled area and zone chart legends.
struct LegendAreaSwatch: View {
    let color: Color
    let label: String
    var dash: [CGFloat] = []
    var hatch: LegendHatchDirection = .none

    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 2)
                    .fill(color.opacity(0.35))
                if hatch != .none {
                    Canvas { context, size in
                        var path = Path()
                        let step: CGFloat = 4
                        if hatch == .forwardSlash {
                            var x: CGFloat = -size.height
                            while x < size.width + size.height {
                                path.move(to: CGPoint(x: x, y: size.height))
                                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                                x += step
                            }
                        } else {
                            var x: CGFloat = -size.height
                            while x < size.width + size.height {
                                path.move(to: CGPoint(x: x, y: 0))
                                path.addLine(to: CGPoint(x: x + size.height, y: size.height))
                                x += step
                            }
                        }
                        context.stroke(path, with: .color(color), lineWidth: 1)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                }
                RoundedRectangle(cornerRadius: 2)
                    .stroke(color, style: StrokeStyle(lineWidth: 1, dash: dash))
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)

            Text(label)
                .font(.caption2)
                .foregroundStyle(.textMuted)
                .dynamicTypeLineLimit(standardLimit: 1)
        }
    }
}

// MARK: - Intro Step Progress State

enum IntroStepState: Equatable, Sendable {
    case completed
    case current
    case upcoming

    static func state(for step: Int, currentStep: Int) -> IntroStepState {
        if step < currentStep { return .completed }
        if step == currentStep { return .current }
        return .upcoming
    }

    var accessibilityValue: String {
        switch self {
        case .completed: return "Completed"
        case .current: return "Current step"
        case .upcoming: return "Upcoming"
        }
    }
}

/// Shared non-color step indicator rendering `IntroStepState` as a stroked
/// capsule for current, a checkmark icon for completed, and an outlined circle
/// for upcoming (WCAG 2.2 SC 1.4.1: G14, G182).
struct StepProgressIndicator: View {
    let state: IntroStepState
    var currentWidth: CGFloat = 20

    var body: some View {
        switch state {
        case .current:
            Capsule()
                .fill(Color.mint)
                .overlay { Capsule().stroke(Color.controlBorder, lineWidth: 1) }
                .frame(width: currentWidth, height: 8)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.mint)
        case .upcoming:
            Circle()
                .stroke(Color.textMuted, lineWidth: 1.5)
                .frame(width: 8, height: 8)
        }
    }
}

/// Shared interactive step button wrapping `StepProgressIndicator` in a native
/// `Button` styled with `.accessiblePlain(...)`. Relies on native button focus,
/// Space/Return activation, and the 2pt `AccessiblePlainButtonStyle` focus ring
/// without bare `.focusable()` (WCAG 2.2 SC 2.1.1 G202, SC 2.4.3 G59/F44,
/// SC 2.4.7 G149/G195).
struct StepProgressButton: View {
    let step: Int
    let totalSteps: Int
    let currentStep: Int
    var currentWidth: CGFloat = 20
    var fixedTargetSize: CGFloat? = nil
    let action: () -> Void

    var state: IntroStepState {
        IntroStepState.state(for: step, currentStep: currentStep)
    }

    var body: some View {
        Button(action: action) {
            if let fixedTargetSize {
                StepProgressIndicator(state: state, currentWidth: currentWidth)
                    .frame(width: fixedTargetSize, height: fixedTargetSize)
                    .contentShape(Rectangle())
            } else {
                StepProgressIndicator(state: state, currentWidth: currentWidth)
            }
        }
        .buttonStyle(.accessiblePlain(enforceMinTarget: fixedTargetSize == nil))
        .accessibilityLabel("Step \(step) of \(totalSteps)")
        .accessibilityValue(state.accessibilityValue)
        .accessibilityAddTraits(state == .current ? .isSelected : [])
    }
}

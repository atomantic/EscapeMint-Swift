import SwiftUI

// MARK: - Adaptive Colors (light + dark mode)
// Shared brand, gain, high-contrast, and action color tokens (Color(light:dark:...),
// .mint, .brandMint, .accentFill, .onAccentFill, .mintDark, .bgInput, .textSecondary,
// Color.gain, Color.forAction, Color.backgroundForAction) live in Shared/DesignTokens.swift
// so iOS, macOS, and EscapeMintWidget share them.

extension Color {
    // Backgrounds
    static let bg = Color(
        light: Color(red: 248/255, green: 250/255, blue: 252/255),  // slate-50
        dark: Color(red: 15/255, green: 23/255, blue: 42/255)       // slate-900
    )
    static let bgCard = Color(
        light: .white,
        dark: Color(red: 30/255, green: 41/255, blue: 59/255)       // slate-800
    )

    // Borders
    private static let controlBorderLight = Color(red: 124/255, green: 139/255, blue: 158/255) // #7C8B9E
    private static let controlBorderDark = Color(red: 110/255, green: 128/255, blue: 152/255)  // #6E8098

    /// Interactive container/control border meeting WCAG 2.2 SC 1.4.11 (>= 3:1).
    static let controlBorder = Color(
        light: controlBorderLight,
        dark: controlBorderDark
    )

    // Card border — subtle in standard mode, raised to controlBorder in Increase Contrast
    static let cardBorder = Color(
        light: Color(red: 226/255, green: 232/255, blue: 240/255),          // slate-200
        dark: Color(red: 51/255, green: 65/255, blue: 85/255).opacity(0.5), // slate-600 faint
        lightHighContrast: controlBorderLight,
        darkHighContrast: controlBorderDark
    )

    // Text
    static let textPrimary = Color(
        light: Color(red: 15/255, green: 23/255, blue: 42/255),     // slate-900
        dark: .white
    )
    static let textMuted = Color(
        light: Color(red: 90/255, green: 103/255, blue: 122/255),   // #5A677A
        dark: Color(red: 159/255, green: 176/255, blue: 196/255),   // #9FB0C4
        lightHighContrast: Color(red: 71/255, green: 85/255, blue: 105/255),   // #475569
        darkHighContrast: Color(red: 203/255, green: 213/255, blue: 225/255)   // #CBD5E1
    )

    /// Adaptive "invested" purple used by the intro/backtest area fills.
    static let investedPurple = Color(
        light: Color(red: 106/255, green: 58/255, blue: 210/255),   // #6A3AD2
        dark: Color(red: 167/255, green: 139/255, blue: 250/255)    // #A78BFA
    )

    // Semantic banner backgrounds (all >= 5.0:1 contrast with white text in light & dark modes)
    static let bannerSuccess = Color(
        light: Color(red: 4/255, green: 120/255, blue: 87/255),     // emerald-700
        dark: Color(red: 6/255, green: 95/255, blue: 70/255)       // emerald-800
    )
    static let bannerInfo = Color(
        light: Color(red: 29/255, green: 78/255, blue: 216/255),    // blue-700
        dark: Color(red: 30/255, green: 64/255, blue: 175/255)     // blue-800
    )
    static let bannerWarning = Color(
        light: Color(red: 180/255, green: 83/255, blue: 9/255),     // amber-700
        dark: Color(red: 146/255, green: 64/255, blue: 14/255)     // amber-800
    )
    static let bannerError = Color(
        light: Color(red: 185/255, green: 28/255, blue: 28/255),    // red-700
        dark: Color(red: 153/255, green: 27/255, blue: 27/255)     // red-800
    )
    static let bannerBorder = Color.white.opacity(0.18)
}

// MARK: - ShapeStyle Theme Accessors

/// Forward app `Color` palette tokens onto `ShapeStyle` so callers can use
/// concise dot-syntax in `ShapeStyle`-based modifiers (e.g. `.foregroundStyle(.textPrimary)`).
/// Shared tokens (`mint`, `brandMint`, `accentFill`, `onAccentFill`, `mintDark`,
/// `bgInput`, `textSecondary`) are forwarded in `Shared/DesignTokens.swift`.
extension ShapeStyle where Self == Color {
    // Backgrounds
    static var bg: Color { Color.bg }
    static var bgCard: Color { Color.bgCard }

    // Borders
    static var controlBorder: Color { Color.controlBorder }
    static var cardBorder: Color { Color.cardBorder }

    // Text
    static var textPrimary: Color { Color.textPrimary }
    static var textMuted: Color { Color.textMuted }

    // Charts
    static var investedPurple: Color { Color.investedPurple }

    // Semantic banners
    static var bannerSuccess: Color { Color.bannerSuccess }
    static var bannerInfo: Color { Color.bannerInfo }
    static var bannerWarning: Color { Color.bannerWarning }
    static var bannerError: Color { Color.bannerError }
    static var bannerBorder: Color { Color.bannerBorder }
}

// MARK: - Chart Color Palettes

extension Color {
    /// Distinct hues for platform-allocation slices, cycled by index.
    static let platformPalette: [Color] = [
        .blue, .green, .orange, .purple, .pink, .cyan, .brown, .indigo
    ]

    /// Distinct hues for per-fund time-series series, cycled by index.
    static let fundPalette: [Color] = [
        .blue, .mint, .orange, .purple, .pink, .cyan, .yellow, .green, .red, .indigo
    ]
}

// MARK: - Layout Constants

enum Layout {
    static let chartFrameHeight: CGFloat = 160
    /// Height of the compact dashboard time-series charts (shorter than the
    /// fund-detail `chartFrameHeight` since several stack on one screen).
    static let dashboardChartHeight: CGFloat = 150
    /// Minimum interactive target dimension (WCAG 2.2 SC 2.5.8 / Apple HIG):
    /// 44pt on iOS, 28pt on macOS.
    #if os(macOS)
    static let minAccessibleTargetSize: CGFloat = 28
    #else
    static let minAccessibleTargetSize: CGFloat = 44
    #endif
}

// MARK: - Wrapping Flow Layout

/// Horizontal wrapping layout for chart legends and chip groups so items stay
/// on one line at default Dynamic Type sizes and wrap cleanly when text grows.
struct FlowLayout: SwiftUI.Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.enumerated().reduce(CGFloat(0)) { acc, pair in
            acc + pair.element.height + (pair.offset > 0 ? lineSpacing : 0)
        }
        return CGSize(width: min(width, maxWidth), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            let xOffset: CGFloat
            switch alignment {
            case .center:
                xOffset = (bounds.width - row.width) / 2
            case .trailing:
                xOffset = bounds.width - row.width
            default:
                xOffset = 0
            }
            var x = bounds.minX + max(0, xOffset)
            for item in row.items {
                let itemY = y + (row.height - item.size.height) / 2
                subviews[item.index].place(
                    at: CGPoint(x: x, y: itemY),
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowItem {
        let index: Int
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var currentRow = Row()
        let itemProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)

        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(itemProposal)
            let neededWidth = currentRow.items.isEmpty ? size.width : currentRow.width + spacing + size.width
            if !currentRow.items.isEmpty && neededWidth > maxWidth {
                rows.append(currentRow)
                currentRow = Row(items: [RowItem(index: index, size: size)], width: size.width, height: size.height)
            } else {
                currentRow.items.append(RowItem(index: index, size: size))
                currentRow.width = neededWidth
                currentRow.height = max(currentRow.height, size.height)
            }
        }
        if !currentRow.items.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }
}

// MARK: - Card Style Modifier

struct CardStyle: ViewModifier {
    var cornerRadius: CGFloat = 12
    var borderColor: Color = .cardBorder

    func body(content: Content) -> some View {
        content
            .background(Color.bgCard)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(borderColor, lineWidth: 1)
            }
    }
}

extension View {
    /// Standard card chrome: card background, rounded corners, and a 1pt border.
    /// - Parameters:
    ///   - cornerRadius: corner radius for background and stroke (default 12).
    ///   - borderColor: stroke color (default `.cardBorder`). Some hand-rolled
    ///     cards use `.textMuted.opacity(0.2)`; pass it explicitly to preserve output.
    func cardStyle(cornerRadius: CGFloat = 12, borderColor: Color = .cardBorder) -> some View {
        modifier(CardStyle(cornerRadius: cornerRadius, borderColor: borderColor))
    }
}

extension View {
    /// Intro-guide chart card: 12pt inset + standard card chrome. Used by the
    /// six step charts in IntroCharts to avoid repeating `.padding(12).cardStyle()`.
    func introCardStyle() -> some View {
        self.padding(12).cardStyle()
    }
}

// MARK: - Accessible Hit Targets

extension View {
    /// Enforces WCAG 2.2 SC 2.5.8 (and Apple HIG on iOS) minimum interactive
    /// target dimensions: 44x44pt on iOS, 28x28pt on macOS, paired with a
    /// rectangular hit-testing shape so the full target frame responds to taps
    /// and pointer clicks.
    func minAccessibleTarget(alignment: Alignment = .center) -> some View {
        self
            .frame(
                minWidth: Layout.minAccessibleTargetSize,
                minHeight: Layout.minAccessibleTargetSize,
                alignment: alignment
            )
            .contentShape(Rectangle())
    }
}

/// Plain button style that enforces WCAG 2.2 SC 2.5.8 / Apple HIG minimum
/// interactive target dimensions (`Layout.minAccessibleTargetSize`) and a
/// rectangular hit-testing shape without adding bordered chrome, while
/// preserving pressed and disabled visual feedback.
struct AccessiblePlainButtonStyle: ButtonStyle {
    var alignment: Alignment = .center

    /// Label opacity for a given enabled/pressed state.
    /// Keeps full emphasis at rest, dims during press, and dims further when
    /// disabled — preserving native `.plain` feedback without altering target
    /// geometry.
    nonisolated static func labelOpacity(isEnabled: Bool, isPressed: Bool) -> Double {
        if !isEnabled {
            return 0.4
        }
        return isPressed ? 0.55 : 1.0
    }

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            label: configuration.label,
            isPressed: configuration.isPressed,
            alignment: alignment
        )
    }

    struct BodyView<Label: View>: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let isPressed: Bool
        let alignment: Alignment

        var body: some View {
            label
                .opacity(
                    AccessiblePlainButtonStyle.labelOpacity(
                        isEnabled: isEnabled,
                        isPressed: isPressed
                    )
                )
                .minAccessibleTarget(alignment: alignment)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressed)
        }
    }
}

extension ButtonStyle where Self == AccessiblePlainButtonStyle {
    /// Plain button style enforcing `Layout.minAccessibleTargetSize` with centered alignment.
    static var accessiblePlain: AccessiblePlainButtonStyle {
        AccessiblePlainButtonStyle()
    }

    /// Plain button style enforcing `Layout.minAccessibleTargetSize` with custom alignment.
    static func accessiblePlain(alignment: Alignment = .center) -> AccessiblePlainButtonStyle {
        AccessiblePlainButtonStyle(alignment: alignment)
    }
}

// MARK: - Status / Action Badges

extension View {
    /// Small inline status chip (e.g. "Closed", category labels). Horizontal 6 /
    /// vertical 2 padding, rounded 4. Caller supplies the background fill.
    func tagBadge(background: Color) -> some View {
        self
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(background)
            .clipShape(.rect(cornerRadius: 4))
    }

    /// Larger action chip (e.g. BUY/SELL/recalc buttons). Horizontal 8 /
    /// vertical 4 padding, rounded 6. Caller supplies the background fill.
    /// Pass `interactive: true` on buttons or menus to enforce minimum
    /// accessible target dimensions while keeping the compact chip chrome.
    @ViewBuilder
    func actionBadge(background: Color, interactive: Bool = false) -> some View {
        let badge = self
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(background)
            .clipShape(.rect(cornerRadius: 6))
        if interactive {
            badge.minAccessibleTarget()
        } else {
            badge
        }
    }
}

extension Color {
    static func forCategory(_ cat: FundCategory?) -> Color {
        guard let cat else { return .gray }
        return categoryConfig[cat]?.color ?? .gray
    }

    static func forAction(_ action: FundAction?) -> Color {
        forAction(action?.rawValue)
    }

    static func backgroundForAction(_ action: FundAction?) -> Color {
        backgroundForAction(action?.rawValue)
    }
}

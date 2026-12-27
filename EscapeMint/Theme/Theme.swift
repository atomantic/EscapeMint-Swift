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

    /// Dark translucent pill fills over semantic banner backgrounds so Copy and Retry
    /// pills exceed WCAG 2.2 SC 1.4.3 (>= 8.12:1 with white text across all severities).
    static let bannerPillFill = Color(
        light: Color.black.opacity(0.28),
        dark: Color.black.opacity(0.28),
        lightHighContrast: Color.black.opacity(0.42),
        darkHighContrast: Color.black.opacity(0.42)
    )
    static let bannerPillEmphasisFill = Color(
        light: Color.black.opacity(0.40),
        dark: Color.black.opacity(0.40),
        lightHighContrast: Color.black.opacity(0.55),
        darkHighContrast: Color.black.opacity(0.55)
    )

    /// Unfilled track color for custom sliders and inactive step indicators
    /// (>= 3.63:1 against `bg` and `bgCard` in Light and Dark modes).
    static let sliderTrackBackground = Color(
        light: Color(red: 118/255, green: 132/255, blue: 152/255),          // #768498
        dark: Color(red: 110/255, green: 128/255, blue: 152/255),           // #6E8098
        lightHighContrast: Color(red: 71/255, green: 85/255, blue: 105/255), // #475569
        darkHighContrast: Color(red: 148/255, green: 163/255, blue: 184/255) // #94A3B8
    )

    // Adaptive chart series tokens (>= 3.0:1 SC 1.4.11 on bg and bgCard)
    static let chartGold = Color(
        light: Color(red: 161/255, green: 98/255, blue: 7/255),     // #A16207 (yellow-700)
        dark: Color(red: 250/255, green: 204/255, blue: 21/255)     // #FACC15 (yellow-400)
    )
    private static let chartPink = Color(
        light: Color(red: 190/255, green: 24/255, blue: 93/255),    // #BE185D (pink-700)
        dark: Color(red: 244/255, green: 114/255, blue: 182/255)    // #F472B6 (pink-400)
    )
    private static let chartCyan = Color(
        light: Color(red: 14/255, green: 116/255, blue: 144/255),   // #0E7490 (cyan-700)
        dark: Color(red: 34/255, green: 211/255, blue: 238/255)     // #22D3EE (cyan-400)
    )
    private static let chartGreen = Color(
        light: Color(red: 21/255, green: 128/255, blue: 61/255),    // #15803D (green-700)
        dark: Color(red: 74/255, green: 222/255, blue: 128/255)     // #4ADE80 (green-400)
    )
    private static let chartIndigo = Color(
        light: Color(red: 67/255, green: 56/255, blue: 202/255),    // #4338CA (indigo-700)
        dark: Color(red: 129/255, green: 140/255, blue: 248/255)    // #818CF8 (indigo-400)
    )
}

// MARK: - ShapeStyle Theme Accessors

/// Forward app `Color` palette tokens onto `ShapeStyle` so callers can use
/// concise dot-syntax in `ShapeStyle`-based modifiers (e.g. `.foregroundStyle(.textPrimary)`).
/// Shared tokens (`mint`, `brandMint`, `accentFill`, `onAccentFill`, `mintDark`,
/// `destructiveText`, `destructiveFill`, `warningText`, `infoText`, `bgInput`,
/// `textSecondary`) are forwarded in `Shared/DesignTokens.swift`.
extension ShapeStyle where Self == Color {
    // Backgrounds
    static var bg: Color { Color.bg }
    static var bgCard: Color { Color.bgCard }

    // Borders & tracks
    static var controlBorder: Color { Color.controlBorder }
    static var cardBorder: Color { Color.cardBorder }
    static var sliderTrackBackground: Color { Color.sliderTrackBackground }

    // Text
    static var textPrimary: Color { Color.textPrimary }
    static var textMuted: Color { Color.textMuted }

    // Charts
    static var investedPurple: Color { Color.investedPurple }
    static var chartGold: Color { Color.chartGold }

    // Semantic banners
    static var bannerSuccess: Color { Color.bannerSuccess }
    static var bannerInfo: Color { Color.bannerInfo }
    static var bannerWarning: Color { Color.bannerWarning }
    static var bannerError: Color { Color.bannerError }
    static var bannerBorder: Color { Color.bannerBorder }
    static var bannerPillFill: Color { Color.bannerPillFill }
    static var bannerPillEmphasisFill: Color { Color.bannerPillEmphasisFill }
}

// MARK: - Chart Color Palettes

extension Color {
    /// Distinct hues for platform-allocation slices, cycled by index.
    static let platformPalette: [Color] = [
        .blue, .green, .orange, .purple, .pink, .cyan, .brown, .indigo
    ]

    /// Distinct adaptive hues for per-fund time-series series, cycled by index.
    /// Every entry meets WCAG 2.2 SC 1.4.11 (>= 3.0:1) on `bg` and `bgCard`.
    static let fundPalette: [Color] = [
        .infoText, .mint, .warningText, .investedPurple, .chartPink,
        .chartCyan, .chartGold, .chartGreen, .destructiveText, .chartIndigo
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

// MARK: - Prominent Accent Buttons

extension View {
    /// Standardized prominent primary button using `accentFill` background and
    /// `onAccentFill` foreground (>= 6.44:1 standard, >= 6.99:1 Increase Contrast).
    func prominentMintButton() -> some View {
        self
            .buttonStyle(.borderedProminent)
            .tint(.accentFill)
            .foregroundStyle(.onAccentFill)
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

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

    // Adaptive chart series & category tokens (all >= 4.5:1 on bgCard in light & dark modes,
    // strengthened further under Increase Contrast)
    static let chartBlue = Color(
        light: Color(red: 29/255, green: 78/255, blue: 216/255),    // #1D4ED8 (blue-700)
        dark: Color(red: 96/255, green: 165/255, blue: 250/255),    // #60A5FA (blue-400)
        lightHighContrast: Color(red: 30/255, green: 64/255, blue: 175/255),  // #1E40AF (blue-800)
        darkHighContrast: Color(red: 147/255, green: 197/255, blue: 253/255)  // #93C5FD (blue-300)
    )
    static let chartGreen = Color(
        light: Color(red: 21/255, green: 128/255, blue: 61/255),    // #15803D (green-700)
        dark: Color(red: 74/255, green: 222/255, blue: 128/255),    // #4ADE80 (green-400)
        lightHighContrast: Color(red: 22/255, green: 101/255, blue: 52/255),  // #166534 (green-800)
        darkHighContrast: Color(red: 134/255, green: 239/255, blue: 172/255)  // #86EFAC (green-300)
    )
    static let chartOrange = Color(
        light: Color(red: 194/255, green: 65/255, blue: 12/255),    // #C2410C (orange-700)
        dark: Color(red: 251/255, green: 146/255, blue: 60/255),    // #FB923C (orange-400)
        lightHighContrast: Color(red: 154/255, green: 52/255, blue: 18/255),  // #9A3412 (orange-800)
        darkHighContrast: Color(red: 253/255, green: 186/255, blue: 116/255)  // #FDBA74 (orange-300)
    )
    static let chartPurple = Color(
        light: Color(red: 124/255, green: 58/255, blue: 237/255),   // #7C3AED (violet-600)
        dark: Color(red: 192/255, green: 132/255, blue: 252/255),   // #C084FC (purple-400)
        lightHighContrast: Color(red: 109/255, green: 40/255, blue: 217/255), // #6D28D9 (violet-700)
        darkHighContrast: Color(red: 216/255, green: 180/255, blue: 254/255)  // #D8B4FE (purple-300)
    )
    static let chartPink = Color(
        light: Color(red: 190/255, green: 24/255, blue: 93/255),    // #BE185D (pink-700)
        dark: Color(red: 244/255, green: 114/255, blue: 182/255),   // #F472B6 (pink-400)
        lightHighContrast: Color(red: 157/255, green: 23/255, blue: 77/255),  // #9D174D (pink-800)
        darkHighContrast: Color(red: 249/255, green: 168/255, blue: 212/255)  // #F9A8D4 (pink-300)
    )
    static let chartCyan = Color(
        light: Color(red: 14/255, green: 116/255, blue: 144/255),   // #0E7490 (cyan-700)
        dark: Color(red: 34/255, green: 211/255, blue: 238/255),    // #22D3EE (cyan-400)
        lightHighContrast: Color(red: 21/255, green: 94/255, blue: 117/255),  // #155E75 (cyan-800)
        darkHighContrast: Color(red: 103/255, green: 232/255, blue: 249/255)  // #67E8F9 (cyan-300)
    )
    static let chartAmber = Color(
        light: Color(red: 161/255, green: 98/255, blue: 7/255),     // #A16207 (yellow-700)
        dark: Color(red: 250/255, green: 204/255, blue: 21/255),    // #FACC15 (yellow-400)
        lightHighContrast: Color(red: 133/255, green: 77/255, blue: 14/255),  // #854D0E (yellow-800)
        darkHighContrast: Color(red: 253/255, green: 224/255, blue: 71/255)   // #FDE047 (yellow-300)
    )
    static let chartRed = Color(
        light: Color(red: 220/255, green: 38/255, blue: 38/255),    // #DC2626 (red-600)
        dark: Color(red: 248/255, green: 113/255, blue: 113/255),   // #F87171 (red-400)
        lightHighContrast: Color(red: 185/255, green: 28/255, blue: 28/255),  // #B91C1C (red-700)
        darkHighContrast: Color(red: 252/255, green: 165/255, blue: 165/255)  // #FCA5A5 (red-300)
    )
    static let chartBrown = Color(
        light: Color(red: 146/255, green: 64/255, blue: 14/255),    // #92400E (amber-800)
        dark: Color(red: 217/255, green: 119/255, blue: 6/255),     // #D97706 (amber-600)
        lightHighContrast: Color(red: 120/255, green: 53/255, blue: 15/255),  // #78350F (amber-900)
        darkHighContrast: Color(red: 245/255, green: 158/255, blue: 11/255)   // #F59E0B (amber-500)
    )
    static let chartIndigo = Color(
        light: Color(red: 67/255, green: 56/255, blue: 202/255),    // #4338CA (indigo-700)
        dark: Color(red: 129/255, green: 140/255, blue: 248/255),   // #818CF8 (indigo-400)
        lightHighContrast: Color(red: 55/255, green: 48/255, blue: 163/255),  // #3730A3 (indigo-800)
        darkHighContrast: Color(red: 165/255, green: 180/255, blue: 252/255)  // #A5B4FC (indigo-300)
    )

    /// Subtle opacity for decorative chart area fills so overlapping areas do not
    /// occlude each other and overlaid non-color `LineMark` strokes retain >= 3.0:1
    /// contrast against the composited fill across Light, Dark, and Increase Contrast modes.
    static let chartAreaFillOpacity: Double = 0.14

    // Decorative translucent chart area fill tokens pairing with full-contrast,
    // pattern-differentiated `LineMark` strokes (`ChartSeriesStyle`).
    static let chartMintAreaFill = Color.mint.opacity(chartAreaFillOpacity)
    static let chartPurpleAreaFill = Color.chartPurple.opacity(chartAreaFillOpacity)
    static let chartGreenAreaFill = Color.chartGreen.opacity(chartAreaFillOpacity)
    static let chartRedAreaFill = Color.chartRed.opacity(chartAreaFillOpacity)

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

    /// Chart zero-reference line and hover inspection crosshair meeting WCAG 2.2 SC 1.4.11
    /// (>= 3.63:1 against `bg` and `bgCard` in Light and Dark modes, strengthened in Increase Contrast).
    static let chartReferenceLine = Color(
        light: Color(red: 118/255, green: 132/255, blue: 152/255),          // #768498
        dark: Color(red: 120/255, green: 138/255, blue: 162/255),           // #788AA2
        lightHighContrast: Color(red: 71/255, green: 85/255, blue: 105/255), // #475569
        darkHighContrast: Color(red: 168/255, green: 183/255, blue: 202/255) // #A8B7CA
    )

    // Backtest allocation asset colors (all >= 4.55:1 on bg and bgCard across Light, Dark, and Increase Contrast)
    static let assetSPXL = Color(
        light: Color(red: 37/255, green: 99/255, blue: 235/255),            // #2563EB (blue-600)
        dark: Color(red: 96/255, green: 165/255, blue: 250/255),            // #60A5FA (blue-400)
        lightHighContrast: Color(red: 29/255, green: 78/255, blue: 216/255), // #1D4ED8 (blue-700)
        darkHighContrast: Color(red: 147/255, green: 197/255, blue: 253/255) // #93C5FD (blue-300)
    )
    static let assetVTI = Color(
        light: Color(red: 124/255, green: 58/255, blue: 237/255),           // #7C3AED (violet-600)
        dark: Color(red: 167/255, green: 139/255, blue: 250/255),           // #A78BFA (violet-400)
        lightHighContrast: Color(red: 109/255, green: 40/255, blue: 217/255), // #6D28D9 (violet-700)
        darkHighContrast: Color(red: 196/255, green: 181/255, blue: 253/255) // #C4B5FD (violet-300)
    )
    static let assetBRGNX = Color(
        light: Color(red: 14/255, green: 116/255, blue: 144/255),           // #0E7490 (cyan-700)
        dark: Color(red: 34/255, green: 211/255, blue: 238/255),            // #22D3EE (cyan-400)
        lightHighContrast: Color(red: 21/255, green: 94/255, blue: 117/255), // #155E75 (cyan-800)
        darkHighContrast: Color(red: 103/255, green: 232/255, blue: 249/255) // #67E8F9 (cyan-300)
    )
    static let assetTQQQ = Color(
        light: Color(red: 21/255, green: 128/255, blue: 61/255),            // #15803D (green-700)
        dark: Color(red: 74/255, green: 222/255, blue: 128/255),            // #4ADE80 (green-400)
        lightHighContrast: Color(red: 22/255, green: 101/255, blue: 52/255), // #166534 (green-800)
        darkHighContrast: Color(red: 134/255, green: 239/255, blue: 172/255) // #86EFAC (green-300)
    )
    static let assetBTC = Color(
        light: Color(red: 194/255, green: 65/255, blue: 12/255),            // #C2410C (orange-700)
        dark: Color(red: 251/255, green: 146/255, blue: 60/255),            // #FB923C (orange-400)
        lightHighContrast: Color(red: 154/255, green: 52/255, blue: 18/255), // #9A3412 (orange-800)
        darkHighContrast: Color(red: 253/255, green: 186/255, blue: 116/255) // #FDBA74 (orange-300)
    )
    static let assetGLD = Color(
        light: Color(red: 161/255, green: 98/255, blue: 7/255),             // #A16207 (yellow-700)
        dark: Color(red: 250/255, green: 204/255, blue: 21/255),            // #FACC15 (yellow-400)
        lightHighContrast: Color(red: 133/255, green: 77/255, blue: 14/255), // #854D0E (yellow-800)
        darkHighContrast: Color(red: 253/255, green: 224/255, blue: 71/255) // #FDE047 (yellow-300)
    )
    static let assetSLV = Color(
        light: Color(red: 100/255, green: 116/255, blue: 139/255),          // #64748B (slate-500)
        dark: Color(red: 203/255, green: 213/255, blue: 225/255),           // #CBD5E1 (slate-300)
        lightHighContrast: Color(red: 71/255, green: 85/255, blue: 105/255), // #475569 (slate-600)
        darkHighContrast: Color(red: 226/255, green: 232/255, blue: 240/255) // #E2E8F0 (slate-200)
    )
    static let assetQQQ = Color(
        light: Color(red: 15/255, green: 118/255, blue: 110/255),           // #0F766E (teal-700)
        dark: Color(red: 56/255, green: 189/255, blue: 248/255),            // #38BDF8 (sky-400)
        lightHighContrast: Color(red: 17/255, green: 94/255, blue: 89/255), // #115E59 (teal-800)
        darkHighContrast: Color(red: 125/255, green: 211/255, blue: 252/255) // #7DD3FC (sky-300)
    )
    static let assetSOXX = Color(
        light: Color(red: 190/255, green: 24/255, blue: 93/255),            // #BE185D (pink-700)
        dark: Color(red: 244/255, green: 114/255, blue: 182/255),           // #F472B6 (pink-400)
        lightHighContrast: Color(red: 157/255, green: 23/255, blue: 77/255), // #9D174D (pink-800)
        darkHighContrast: Color(red: 249/255, green: 168/255, blue: 212/255) // #F9A8D4 (pink-300)
    )
    static let assetSOXL = Color(
        light: Color(red: 185/255, green: 28/255, blue: 28/255),            // #B91C1C (red-700)
        dark: Color(red: 248/255, green: 113/255, blue: 113/255),           // #F87171 (red-400)
        lightHighContrast: Color(red: 153/255, green: 27/255, blue: 27/255), // #991B1B (red-800)
        darkHighContrast: Color(red: 252/255, green: 165/255, blue: 165/255) // #FCA5A5 (red-300)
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
    static var chartReferenceLine: Color { Color.chartReferenceLine }

    // Text
    static var textPrimary: Color { Color.textPrimary }
    static var textMuted: Color { Color.textMuted }

    // Charts
    static var investedPurple: Color { Color.investedPurple }
    static var chartBlue: Color { Color.chartBlue }
    static var chartGreen: Color { Color.chartGreen }
    static var chartOrange: Color { Color.chartOrange }
    static var chartPurple: Color { Color.chartPurple }
    static var chartPink: Color { Color.chartPink }
    static var chartCyan: Color { Color.chartCyan }
    static var chartAmber: Color { Color.chartAmber }
    static var chartRed: Color { Color.chartRed }
    static var chartBrown: Color { Color.chartBrown }
    static var chartIndigo: Color { Color.chartIndigo }
    static var chartMintAreaFill: Color { Color.chartMintAreaFill }
    static var chartPurpleAreaFill: Color { Color.chartPurpleAreaFill }
    static var chartGreenAreaFill: Color { Color.chartGreenAreaFill }
    static var chartRedAreaFill: Color { Color.chartRedAreaFill }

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
    /// Distinct adaptive hues for platform-allocation slices, cycled by index.
    static let platformPalette: [Color] = [
        .chartBlue, .chartGreen, .chartOrange, .chartPurple,
        .chartPink, .chartCyan, .chartBrown, .chartIndigo
    ]

    /// Distinct adaptive hues for per-fund time-series series, cycled by index.
    /// Every entry meets WCAG 2.2 SC 1.4.11 (>= 3.0:1) on `bg` and `bgCard`.
    static let fundPalette: [Color] = [
        .chartBlue, .mint, .chartOrange, .chartPurple, .chartPink,
        .chartCyan, .chartAmber, .chartGreen, .chartRed, .chartIndigo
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

// MARK: - Scaled Chart Height

/// Scales a chart plot or placeholder minimum height with Dynamic Type so
/// plots expand vertically when text grows instead of clipping axis labels.
struct ScaledChartHeight: ViewModifier {
    @ScaledMetric private var minHeight: CGFloat

    init(_ baseHeight: CGFloat, relativeTo textStyle: Font.TextStyle = .body) {
        self._minHeight = ScaledMetric(wrappedValue: baseHeight, relativeTo: textStyle)
    }

    func body(content: Content) -> some View {
        content.modifier(InstrumentPlotHeight(minimum: minHeight))
    }
}

extension View {
    /// Applies a Dynamic Type-scaled `minHeight:` to a chart plot or placeholder.
    func scaledChartHeight(_ baseHeight: CGFloat, relativeTo textStyle: Font.TextStyle = .body) -> some View {
        modifier(ScaledChartHeight(baseHeight, relativeTo: textStyle))
    }
}

// MARK: - Adaptive Stack

/// Horizontal stack at standard Dynamic Type sizes that automatically reflows
/// into a vertical stack when an accessibility text size is active.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let horizontalAlignment: HorizontalAlignment
    let verticalAlignment: VerticalAlignment
    let horizontalSpacing: CGFloat?
    let verticalSpacing: CGFloat?
    let content: Content

    init(
        horizontalAlignment: HorizontalAlignment = .leading,
        verticalAlignment: VerticalAlignment = .center,
        spacing: CGFloat?,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.horizontalSpacing = spacing
        self.verticalSpacing = spacing
        self.content = content()
    }

    init(
        horizontalAlignment: HorizontalAlignment = .leading,
        verticalAlignment: VerticalAlignment = .center,
        horizontalSpacing: CGFloat? = nil,
        verticalSpacing: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        self.content = content()
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: horizontalAlignment, spacing: verticalSpacing) {
                content
            }
        } else {
            HStack(alignment: verticalAlignment, spacing: horizontalSpacing) {
                content
            }
        }
    }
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

// The ring publishes its target opacity from the actual styled view. An
// ancestor can observe this presentation without adding a second focus target.
struct AccessiblePlainFocusRingOpacityKey: PreferenceKey {
    nonisolated static let defaultValue: Double = 0

    nonisolated static func reduce(value: inout Double, nextValue: () -> Double) {
        value = max(value, nextValue())
    }
}

/// Plain button style that enforces WCAG 2.2 SC 2.5.8 / Apple HIG minimum
/// interactive target dimensions (`Layout.minAccessibleTargetSize`) and a
/// rectangular hit-testing shape without adding bordered chrome, while
/// preserving pressed and disabled visual feedback and rendering a high-contrast
/// 2pt keyboard focus ring (WCAG 2.2 SC 2.4.7 / Technique G195).
struct AccessiblePlainButtonStyle: ButtonStyle {
    var alignment: Alignment = .center
    var enforceMinTarget: Bool = true
    var focusRingCornerRadius: CGFloat = 6
    /// Some macOS controls have an outer interaction focus surface. Their
    /// native Button label's isFocused environment does not inherit that focus.
    var isExternallyFocused: Bool = false

    /// Stroke width for the keyboard focus ring (WCAG 2.2 SC 2.4.7 / Technique G195).
    nonisolated static let focusRingLineWidth: CGFloat = 2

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

    /// Focus ring opacity for a given focus and enabled state.
    /// Displays the focus ring only when the control is both enabled and keyboard-focused.
    nonisolated static func focusRingOpacity(isFocused: Bool, isEnabled: Bool) -> Double {
        (isFocused && isEnabled) ? 1.0 : 0.0
    }

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            label: configuration.label,
            isPressed: configuration.isPressed,
            alignment: alignment,
            enforceMinTarget: enforceMinTarget,
            focusRingCornerRadius: focusRingCornerRadius,
            isExternallyFocused: isExternallyFocused
        )
    }

    struct BodyView<Label: View>: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let isPressed: Bool
        let alignment: Alignment
        let enforceMinTarget: Bool
        let focusRingCornerRadius: CGFloat
        let isExternallyFocused: Bool

        init(
            label: Label,
            isPressed: Bool,
            alignment: Alignment,
            enforceMinTarget: Bool = true,
            focusRingCornerRadius: CGFloat = 6,
            isExternallyFocused: Bool = false
        ) {
            self.label = label
            self.isPressed = isPressed
            self.alignment = alignment
            self.enforceMinTarget = enforceMinTarget
            self.focusRingCornerRadius = focusRingCornerRadius
            self.isExternallyFocused = isExternallyFocused
        }

        private var styledLabel: some View {
            label
                .opacity(
                    AccessiblePlainButtonStyle.labelOpacity(
                        isEnabled: isEnabled,
                        isPressed: isPressed
                    )
                )
        }

        @ViewBuilder
        private var targetLabel: some View {
            if enforceMinTarget {
                styledLabel.minAccessibleTarget(alignment: alignment)
            } else {
                styledLabel.contentShape(Rectangle())
            }
        }

        var body: some View {
            let ringOpacity = AccessiblePlainButtonStyle.focusRingOpacity(
                isFocused: isFocused || isExternallyFocused,
                isEnabled: isEnabled
            )
            targetLabel
                .overlay {
                    RoundedRectangle(cornerRadius: focusRingCornerRadius)
                        .strokeBorder(Color.mint, lineWidth: AccessiblePlainButtonStyle.focusRingLineWidth)
                        .opacity(ringOpacity)
                        .preference(key: AccessiblePlainFocusRingOpacityKey.self, value: ringOpacity)
                        .allowsHitTesting(false)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: ringOpacity)
        }
    }
}

extension ButtonStyle where Self == AccessiblePlainButtonStyle {
    /// Plain button style enforcing `Layout.minAccessibleTargetSize` with centered alignment.
    static var accessiblePlain: AccessiblePlainButtonStyle {
        AccessiblePlainButtonStyle()
    }

    /// Plain button style with configurable alignment, minimum target enforcement,
    /// and focus ring corner radius.
    static func accessiblePlain(
        alignment: Alignment = .center,
        enforceMinTarget: Bool = true,
        focusRingCornerRadius: CGFloat = 6,
        isExternallyFocused: Bool = false
    ) -> AccessiblePlainButtonStyle {
        AccessiblePlainButtonStyle(
            alignment: alignment,
            enforceMinTarget: enforceMinTarget,
            focusRingCornerRadius: focusRingCornerRadius,
            isExternallyFocused: isExternallyFocused
        )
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

/// Semantic foreground/background pairings for status and action badges,
/// guaranteed to meet WCAG 2.2 SC 1.4.3 (>= 4.5:1) across Light, Dark, and
/// Increase Contrast modes without fragile `.opacity(...)` tints.
enum BadgeTone: CaseIterable, Sendable {
    case mint
    case warning
    case destructive
    case info
    case caution
    case neutralAction

    var foreground: Color {
        switch self {
        case .mint: return .brandMint
        case .warning: return .warningText
        case .destructive: return .destructiveText
        case .info: return .infoText
        case .caution: return .cautionText
        case .neutralAction: return .onAccentFill
        }
    }

    var background: Color {
        switch self {
        case .mint: return .mintBadgeFill
        case .warning: return .warningBadgeFill
        case .destructive: return .destructiveBadgeFill
        case .info: return .infoBadgeFill
        case .caution: return .cautionBadgeFill
        case .neutralAction: return .neutralActionFill
        }
    }

    /// Semantic opaque badge tone for each `FundCategory` (WCAG 2.2 SC 1.4.3).
    static func forCategory(_ category: FundCategory) -> BadgeTone {
        switch category {
        case .liquidity: return .info
        case .yield: return .mint
        case .sov: return .caution
        case .volatility: return .destructive
        }
    }
}

extension View {
    /// Small inline status chip (e.g. "Closed", category labels). Horizontal 6 /
    /// vertical 2 padding, rounded 4. Caller supplies the background fill.
    func tagBadge(background: Color) -> some View {
        self
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(background)
            .clipShape(.rect(cornerRadius: 4))
    }

    /// Small inline semantic status chip pairing compliant foreground and background tokens.
    func tagBadge(tone: BadgeTone) -> some View {
        self
            .foregroundStyle(tone.foreground)
            .tagBadge(background: tone.background)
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

    /// Larger semantic action chip pairing compliant foreground and background tokens.
    func actionBadge(tone: BadgeTone, interactive: Bool = false) -> some View {
        self
            .foregroundStyle(tone.foreground)
            .actionBadge(background: tone.background, interactive: interactive)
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

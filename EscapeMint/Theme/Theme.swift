import SwiftUI
#if os(macOS)
import os
#endif

// MARK: - Adaptive Colors (light + dark mode)

#if os(macOS)
private let macHighContrastOverrideLock = OSAllocatedUnfairLock<Bool?>(initialState: nil)
#endif

extension Color {
    #if os(macOS)
    /// Test seam for simulating macOS Increase Contrast in unit tests on macOS 26+,
    /// where `NSAppearance(named: .accessibilityHighContrastAqua)` resolves to `.aqua`
    /// unless system Increase Contrast is enabled.
    static func setHighContrastOverrideForTesting(_ enabled: Bool?) {
        macHighContrastOverrideLock.withLock { $0 = enabled }
    }
    #endif

    init(
        light: Color,
        dark: Color,
        lightHighContrast: Color? = nil,
        darkHighContrast: Color? = nil
    ) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let isHighContrast: Bool
            if let override = macHighContrastOverrideLock.withLock({ $0 }) {
                isHighContrast = override
            } else {
                let appearanceIsHighContrast: Bool
                switch appearance.name {
                case .accessibilityHighContrastAqua,
                     .accessibilityHighContrastDarkAqua,
                     .accessibilityHighContrastVibrantLight,
                     .accessibilityHighContrastVibrantDark:
                    appearanceIsHighContrast = true
                default:
                    appearanceIsHighContrast = false
                }
                isHighContrast = appearanceIsHighContrast || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            }
            if isDark {
                return NSColor(isHighContrast ? (darkHighContrast ?? dark) : dark)
            } else {
                return NSColor(isHighContrast ? (lightHighContrast ?? light) : light)
            }
        })
        #else
        self.init(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHighContrast = traits.accessibilityContrast == .high
            if isDark {
                return UIColor(isHighContrast ? (darkHighContrast ?? dark) : dark)
            } else {
                return UIColor(isHighContrast ? (lightHighContrast ?? light) : light)
            }
        })
        #endif
    }
}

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
    static let bgInput = Color(
        light: Color(red: 241/255, green: 245/255, blue: 249/255),  // slate-100
        dark: Color(red: 51/255, green: 65/255, blue: 85/255)       // slate-600
    )

    // Brand & Accent Surfaces
    /// Adaptive foreground accent for text, icons, and positive metric values
    /// (5.48:1 on light bgCard, 7.61:1 on dark bgCard).
    static let mint = Color(
        light: Color(red: 4/255, green: 120/255, blue: 87/255),     // #047857 (emerald-700)
        dark: Color(red: 52/255, green: 211/255, blue: 153/255)     // #34D399 (emerald-400)
    )
    /// Unambiguous alias for `Color.mint` in test targets that import both `SwiftUI` and `EscapeMint`.
    static var brandMint: Color { mint }
    /// Solid accent surface for buttons, toasts, and action badges
    /// (6.44:1 standard, 6.99:1 in Increase Contrast with `onAccentFill`).
    static let accentFill = Color(
        light: Color(red: 4/255, green: 108/255, blue: 78/255),     // #046C4E
        dark: Color(red: 4/255, green: 108/255, blue: 78/255),      // #046C4E
        lightHighContrast: Color(red: 3/255, green: 102/255, blue: 74/255), // #03664A
        darkHighContrast: Color(red: 3/255, green: 102/255, blue: 74/255)   // #03664A
    )
    /// High-contrast foreground text/icon color on top of `accentFill`.
    static let onAccentFill = Color(red: 1, green: 1, blue: 1)      // #FFFFFF
    static let mintDark = Color.accentFill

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
    static let textSecondary = Color(
        light: Color(red: 71/255, green: 85/255, blue: 105/255),    // #475569 (slate-600)
        dark: Color(red: 203/255, green: 213/255, blue: 225/255)    // #CBD5E1 (slate-300)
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
            .cornerRadius(cornerRadius)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(borderColor, lineWidth: 1)
            )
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

// MARK: - Status / Action Badges

extension View {
    /// Small inline status chip (e.g. "Closed", category labels). Horizontal 6 /
    /// vertical 2 padding, rounded 4. Caller supplies the background fill.
    func tagBadge(background: Color) -> some View {
        self
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(background)
            .cornerRadius(4)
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
            .cornerRadius(6)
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
        switch action {
        case .BUY, .DEPOSIT: return .mint
        case .SELL, .WITHDRAW: return .red
        case .HOLD: return .textSecondary
        default: return .orange
        }
    }

    static func backgroundForAction(_ action: FundAction?) -> Color {
        switch action {
        case .BUY, .DEPOSIT: return .accentFill
        case .SELL, .WITHDRAW: return .red
        default: return .bgInput
        }
    }

    /// Gain/loss tint used throughout the metrics UI: `.mint` for non-negative
    /// values, `.red` otherwise. Pass `includingZero: false` when exactly zero
    /// should read as a loss (matches the call sites that used `> 0`).
    static func gain(_ value: Double, includingZero: Bool = true) -> Color {
        let isPositive = includingZero ? value >= 0 : value > 0
        return isPositive ? .mint : .red
    }
}

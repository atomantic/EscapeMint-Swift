import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if os(macOS)
import os
#endif

// MARK: - Shared Adaptive Color Helper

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

// MARK: - Shared Brand & Semantic Tokens

extension Color {
    // Brand & Accent Surfaces
    /// Adaptive foreground accent for text, icons, and positive metric values
    /// (5.48:1 on light bgCard, 7.61:1 on dark bgCard, strengthened in Increase Contrast).
    static let mint = Color(
        light: Color(red: 4/255, green: 120/255, blue: 87/255),             // #047857 (emerald-700)
        dark: Color(red: 52/255, green: 211/255, blue: 153/255),            // #34D399 (emerald-400)
        lightHighContrast: Color(red: 6/255, green: 95/255, blue: 70/255),  // #065F46 (emerald-800)
        darkHighContrast: Color(red: 110/255, green: 231/255, blue: 183/255) // #6EE7B7 (emerald-300)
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

    /// Adaptive foreground text/icon token for losses, fees, expenses, and errors
    /// (>= 5.46:1 on bg, bgCard, and bgInput in Light and Dark modes).
    static let destructiveText = Color(
        light: Color(red: 185/255, green: 28/255, blue: 28/255),            // #B91C1C (red-700)
        dark: Color(red: 252/255, green: 165/255, blue: 165/255),           // #FCA5A5 (red-300)
        lightHighContrast: Color(red: 153/255, green: 27/255, blue: 27/255), // #991B1B (red-800)
        darkHighContrast: Color(red: 254/255, green: 202/255, blue: 202/255) // #FECACA (red-200)
    )
    /// Solid destructive surface for error counters and SELL/WITHDRAW badges
    /// (6.47:1 standard, 8.31:1 in Increase Contrast with `onAccentFill`).
    static let destructiveFill = Color(
        light: Color(red: 185/255, green: 28/255, blue: 28/255),            // #B91C1C (red-700)
        dark: Color(red: 185/255, green: 28/255, blue: 28/255),             // #B91C1C (red-700)
        lightHighContrast: Color(red: 153/255, green: 27/255, blue: 27/255), // #991B1B (red-800)
        darkHighContrast: Color(red: 153/255, green: 27/255, blue: 27/255)   // #991B1B (red-800)
    )
    /// Adaptive foreground text/icon token for warnings, disclaimers, and alerts
    /// (>= 6.14:1 on bg, bgCard, bgInput, and >= 5.96:1 on tinted warning surfaces).
    static let warningText = Color(
        light: Color(red: 154/255, green: 52/255, blue: 18/255),            // #9A3412 (orange-800)
        dark: Color(red: 253/255, green: 186/255, blue: 116/255),           // #FDBA74 (orange-300)
        lightHighContrast: Color(red: 124/255, green: 45/255, blue: 18/255), // #7C2D12 (orange-900)
        darkHighContrast: Color(red: 254/255, green: 215/255, blue: 170/255) // #FED7AA (orange-200)
    )
    /// Adaptive foreground text/icon token for informational labels, links, and highlights
    /// (>= 5.74:1 on bg, bgCard, and bgInput in Light and Dark modes).
    static let infoText = Color(
        light: Color(red: 29/255, green: 78/255, blue: 216/255),            // #1D4ED8 (blue-700)
        dark: Color(red: 147/255, green: 197/255, blue: 253/255),           // #93C5FD (blue-300)
        lightHighContrast: Color(red: 30/255, green: 64/255, blue: 175/255), // #1E40AF (blue-800)
        darkHighContrast: Color(red: 191/255, green: 219/255, blue: 254/255) // #BFDBFE (blue-200)
    )
    /// Adaptive foreground text/icon token for amber/gold caution and Store of Value labels
    /// (>= 6.25:1 on bg, bgCard, and bgInput, and >= 6.62:1 on `cautionBadgeFill`).
    static let cautionText = Color(
        light: Color(red: 133/255, green: 77/255, blue: 14/255),            // #854D0E (yellow-800)
        dark: Color(red: 253/255, green: 224/255, blue: 71/255),            // #FDE047 (yellow-300)
        lightHighContrast: Color(red: 113/255, green: 63/255, blue: 18/255), // #713F12 (yellow-900)
        darkHighContrast: Color(red: 254/255, green: 240/255, blue: 138/255) // #FEF08A (yellow-200)
    )

    // Tinted badge surfaces (opaque adaptive fills pairing with semantic foregrounds >= 5.21:1)
    /// Tinted emerald badge fill pairing with `mint` (>= 5.21:1 Light, >= 6.23:1 Dark).
    static let mintBadgeFill = Color(
        light: Color(red: 236/255, green: 253/255, blue: 245/255),         // #ECFDF5 (emerald-50)
        dark: Color(red: 12/255, green: 62/255, blue: 52/255),             // #0C3E34
        lightHighContrast: Color(red: 240/255, green: 253/255, blue: 244/255), // #F0FDF4
        darkHighContrast: Color(red: 6/255, green: 46/255, blue: 39/255)   // #062E27
    )
    /// Tinted warning badge fill pairing with `warningText` (>= 6.88:1 Light, >= 8.95:1 Dark).
    static let warningBadgeFill = Color(
        light: Color(red: 255/255, green: 247/255, blue: 237/255),         // #FFF7ED (orange-50)
        dark: Color(red: 67/255, green: 26/255, blue: 12/255),             // #431A0C
        lightHighContrast: Color(red: 255/255, green: 251/255, blue: 235/255), // #FFFBEB
        darkHighContrast: Color(red: 51/255, green: 18/255, blue: 8/255)   // #331208
    )
    /// Tinted destructive badge fill pairing with `destructiveText` (>= 5.91:1 Light, >= 8.30:1 Dark).
    static let destructiveBadgeFill = Color(
        light: Color(red: 254/255, green: 242/255, blue: 242/255),         // #FEF2F2 (red-50)
        dark: Color(red: 69/255, green: 15/255, blue: 22/255),             // #450F16
        lightHighContrast: Color(red: 255/255, green: 245/255, blue: 245/255), // #FFF5F5
        darkHighContrast: Color(red: 51/255, green: 10/255, blue: 15/255)  // #330A0F
    )
    /// Tinted info badge fill pairing with `infoText` (>= 6.16:1 Light, >= 8.15:1 Dark).
    static let infoBadgeFill = Color(
        light: Color(red: 239/255, green: 246/255, blue: 255/255),         // #EFF6FF (blue-50)
        dark: Color(red: 23/255, green: 37/255, blue: 84/255),             // #172554 (blue-950)
        lightHighContrast: Color(red: 245/255, green: 249/255, blue: 255/255), // #F5F9FF
        darkHighContrast: Color(red: 15/255, green: 28/255, blue: 66/255)  // #0F1C42
    )
    /// Tinted amber badge fill pairing with `cautionText` (>= 6.62:1 Light, >= 11.06:1 Dark).
    static let cautionBadgeFill = Color(
        light: Color(red: 254/255, green: 252/255, blue: 232/255),         // #FEFCE8 (yellow-50)
        dark: Color(red: 66/255, green: 32/255, blue: 6/255),              // #422006 (yellow-950)
        lightHighContrast: Color(red: 255/255, green: 254/255, blue: 242/255), // #FFFEF2
        darkHighContrast: Color(red: 48/255, green: 22/255, blue: 4/255)   // #301604
    )
    /// High-contrast "due" warning foreground for widget surfaces
    /// (>= 4.95:1 Light, >= 8.76:1 Dark, strengthened in Increase Contrast).
    static let widgetDue = Color(
        light: Color(red: 194/255, green: 65/255, blue: 12/255),           // #C2410C (orange-700)
        dark: Color(red: 251/255, green: 191/255, blue: 36/255),           // #FBBF24 (amber-400)
        lightHighContrast: Color(red: 154/255, green: 52/255, blue: 18/255), // #9A3412 (orange-800)
        darkHighContrast: Color(red: 253/255, green: 224/255, blue: 71/255) // #FDE047 (yellow-300)
    )
    /// Solid "due" badge fill for widget headers pairing with `onAccentFill`
    /// (5.18:1 standard, 7.31:1 in Increase Contrast).
    static let widgetDueBadge = Color(
        light: Color(red: 194/255, green: 65/255, blue: 12/255),           // #C2410C (orange-700)
        dark: Color(red: 194/255, green: 65/255, blue: 12/255),            // #C2410C (orange-700)
        lightHighContrast: Color(red: 154/255, green: 52/255, blue: 18/255), // #9A3412 (orange-800)
        darkHighContrast: Color(red: 154/255, green: 52/255, blue: 18/255) // #9A3412 (orange-800)
    )
    /// Solid neutral action fill for secondary action chips (Recalculate, Interpolate)
    /// pairing with `onAccentFill` (7.58:1 standard, 10.35:1 in Increase Contrast).
    static let neutralActionFill = Color(
        light: Color(red: 71/255, green: 85/255, blue: 105/255),           // #475569 (slate-600)
        dark: Color(red: 71/255, green: 85/255, blue: 105/255),            // #475569 (slate-600)
        lightHighContrast: Color(red: 51/255, green: 65/255, blue: 85/255), // #334155 (slate-700)
        darkHighContrast: Color(red: 51/255, green: 65/255, blue: 85/255)  // #334155 (slate-700)
    )

    // Form placeholder & semantic border tokens
    /// Adaptive form placeholder text meeting WCAG 2.2 SC 1.4.3 (>= 4.68:1 on bg, bgCard, bgInput).
    static let placeholderText = Color(
        light: Color(red: 90/255, green: 103/255, blue: 122/255),          // #5A677A
        dark: Color(red: 159/255, green: 176/255, blue: 196/255),          // #9FB0C4
        lightHighContrast: Color(red: 71/255, green: 85/255, blue: 105/255), // #475569
        darkHighContrast: Color(red: 203/255, green: 213/255, blue: 225/255) // #CBD5E1
    )
    /// Validation error and overdue urgency border (>= 4.62:1 on bg and bgCard).
    static let errorBorder = Color(
        light: Color(red: 220/255, green: 38/255, blue: 38/255),           // #DC2626 (red-600)
        dark: Color(red: 248/255, green: 113/255, blue: 113/255),          // #F87171 (red-400)
        lightHighContrast: Color(red: 185/255, green: 28/255, blue: 28/255), // #B91C1C (red-700)
        darkHighContrast: Color(red: 252/255, green: 165/255, blue: 165/255) // #FCA5A5 (red-300)
    )
    /// Due-today urgency and warning border (>= 4.95:1 on bg and bgCard).
    static let warningBorder = Color(
        light: Color(red: 194/255, green: 65/255, blue: 12/255),           // #C2410C (orange-700)
        dark: Color(red: 251/255, green: 146/255, blue: 60/255),           // #FB923C (orange-400)
        lightHighContrast: Color(red: 154/255, green: 52/255, blue: 18/255), // #9A3412 (orange-800)
        darkHighContrast: Color(red: 253/255, green: 186/255, blue: 116/255) // #FDBA74 (orange-300)
    )
    /// Upcoming urgency caution border (>= 4.71:1 on bg and bgCard).
    static let cautionBorder = Color(
        light: Color(red: 161/255, green: 98/255, blue: 7/255),            // #A16207 (yellow-700)
        dark: Color(red: 250/255, green: 204/255, blue: 21/255),           // #FACC15 (yellow-400)
        lightHighContrast: Color(red: 133/255, green: 77/255, blue: 14/255), // #854D0E (yellow-800)
        darkHighContrast: Color(red: 253/255, green: 224/255, blue: 71/255) // #FDE047 (yellow-300)
    )

    // Shared surface & neutral text tokens used by action helpers
    static let bgInput = Color(
        light: Color(red: 241/255, green: 245/255, blue: 249/255),  // slate-100
        dark: Color(red: 51/255, green: 65/255, blue: 85/255)       // slate-600
    )
    static let textSecondary = Color(
        light: Color(red: 71/255, green: 85/255, blue: 105/255),    // #475569 (slate-600)
        dark: Color(red: 203/255, green: 213/255, blue: 225/255)    // #CBD5E1 (slate-300)
    )

    /// Gain/loss tint used throughout the metrics and widget UI: `.mint` for
    /// non-negative values, `.destructiveText` otherwise. Pass `includingZero: false`
    /// when exactly zero should read as a loss (matches the call sites that used `> 0`).
    static func gain(_ value: Double, includingZero: Bool = true) -> Color {
        let isPositive = includingZero ? value >= 0 : value > 0
        return isPositive ? .mint : .destructiveText
    }

    /// Foreground tint for an action name (`"BUY"`, `"DEPOSIT"`, `"SELL"`,
    /// `"WITHDRAW"`, `"HOLD"`). Lightweight string-based helper shared across
    /// the main app and widget targets without pulling in app models.
    static func forAction(_ actionName: String?) -> Color {
        switch actionName?.uppercased() {
        case "BUY", "DEPOSIT": return .mint
        case "SELL", "WITHDRAW": return .destructiveText
        case "HOLD": return .textSecondary
        default: return .warningText
        }
    }

    /// Badge background fill for an action name (`"BUY"`, `"DEPOSIT"`, `"SELL"`,
    /// `"WITHDRAW"`, or neutral fallback).
    static func backgroundForAction(_ actionName: String?) -> Color {
        switch actionName?.uppercased() {
        case "BUY", "DEPOSIT": return .accentFill
        case "SELL", "WITHDRAW": return .destructiveFill
        default: return .bgInput
        }
    }
}

// MARK: - Shared ShapeStyle Theme Accessors

extension ShapeStyle where Self == Color {
    // Brand & Accent Surfaces
    static var mint: Color { Color.mint }
    static var brandMint: Color { Color.brandMint }
    static var accentFill: Color { Color.accentFill }
    static var onAccentFill: Color { Color.onAccentFill }
    static var mintDark: Color { Color.mintDark }

    // Semantic status tokens
    static var destructiveText: Color { Color.destructiveText }
    static var destructiveFill: Color { Color.destructiveFill }
    static var warningText: Color { Color.warningText }
    static var infoText: Color { Color.infoText }
    static var cautionText: Color { Color.cautionText }
    static var mintBadgeFill: Color { Color.mintBadgeFill }
    static var warningBadgeFill: Color { Color.warningBadgeFill }
    static var destructiveBadgeFill: Color { Color.destructiveBadgeFill }
    static var infoBadgeFill: Color { Color.infoBadgeFill }
    static var cautionBadgeFill: Color { Color.cautionBadgeFill }
    static var widgetDue: Color { Color.widgetDue }
    static var widgetDueBadge: Color { Color.widgetDueBadge }
    static var neutralActionFill: Color { Color.neutralActionFill }
    static var placeholderText: Color { Color.placeholderText }
    static var errorBorder: Color { Color.errorBorder }
    static var warningBorder: Color { Color.warningBorder }
    static var cautionBorder: Color { Color.cautionBorder }

    // Shared surface & neutral text tokens
    static var bgInput: Color { Color.bgInput }
    static var textSecondary: Color { Color.textSecondary }
}

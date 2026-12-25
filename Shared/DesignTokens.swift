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
    /// non-negative values, `.red` otherwise. Pass `includingZero: false` when
    /// exactly zero should read as a loss (matches the call sites that used `> 0`).
    static func gain(_ value: Double, includingZero: Bool = true) -> Color {
        let isPositive = includingZero ? value >= 0 : value > 0
        return isPositive ? .mint : .red
    }

    /// Foreground tint for an action name (`"BUY"`, `"DEPOSIT"`, `"SELL"`,
    /// `"WITHDRAW"`, `"HOLD"`). Lightweight string-based helper shared across
    /// the main app and widget targets without pulling in app models.
    static func forAction(_ actionName: String?) -> Color {
        switch actionName?.uppercased() {
        case "BUY", "DEPOSIT": return .mint
        case "SELL", "WITHDRAW": return .red
        case "HOLD": return .textSecondary
        default: return .orange
        }
    }

    /// Badge background fill for an action name (`"BUY"`, `"DEPOSIT"`, `"SELL"`,
    /// `"WITHDRAW"`, or neutral fallback).
    static func backgroundForAction(_ actionName: String?) -> Color {
        switch actionName?.uppercased() {
        case "BUY", "DEPOSIT": return .accentFill
        case "SELL", "WITHDRAW": return .red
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

    // Shared surface & neutral text tokens
    static var bgInput: Color { Color.bgInput }
    static var textSecondary: Color { Color.textSecondary }
}

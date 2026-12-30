import SwiftUI
import XCTest
#if os(macOS)
import AppKit
#else
import UIKit
#endif
@testable import EscapeMint

/// Verifies WCAG 2.2 Level AA contrast ratios for all semantic color tokens in
/// `Theme.swift` across light, dark, and Increase Contrast traits on both iOS
/// and macOS.
@MainActor
final class ThemeContrastTests: XCTestCase {

    // MARK: - Trait Modes & Color Resolution

    private enum AppearanceMode: CaseIterable, CustomStringConvertible {
        case light
        case dark
        case lightHighContrast
        case darkHighContrast

        var isDark: Bool {
            switch self {
            case .dark, .darkHighContrast: return true
            case .light, .lightHighContrast: return false
            }
        }

        var isHighContrast: Bool {
            switch self {
            case .lightHighContrast, .darkHighContrast: return true
            case .light, .dark: return false
            }
        }

        var description: String {
            switch self {
            case .light: return "light"
            case .dark: return "dark"
            case .lightHighContrast: return "lightHighContrast"
            case .darkHighContrast: return "darkHighContrast"
            }
        }
    }

    private struct RGBA {
        let r: Double
        let g: Double
        let b: Double
        let a: Double
    }

    private func resolveSRGB(_ color: Color, mode: AppearanceMode) -> RGBA {
        #if os(macOS)
        let appearanceName: NSAppearance.Name
        switch mode {
        case .light:             appearanceName = .aqua
        case .dark:              appearanceName = .darkAqua
        case .lightHighContrast: appearanceName = .accessibilityHighContrastAqua
        case .darkHighContrast:  appearanceName = .accessibilityHighContrastDarkAqua
        }
        guard let appearance = NSAppearance(named: appearanceName) else {
            XCTFail("Failed to create NSAppearance(\(appearanceName.rawValue))")
            return RGBA(r: 0, g: 0, b: 0, a: 1)
        }
        var resolved: NSColor?
        Color.setHighContrastOverrideForTesting(mode.isHighContrast)
        defer { Color.setHighContrastOverrideForTesting(nil) }
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB)
        }
        guard let srgb = resolved else {
            XCTFail("Failed to convert NSColor to sRGB for \(appearanceName.rawValue)")
            return RGBA(r: 0, g: 0, b: 0, a: 1)
        }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGBA(r: Double(r), g: Double(g), b: Double(b), a: Double(a))
        #else
        let traits = UITraitCollection { mutableTraits in
            mutableTraits.userInterfaceStyle = mode.isDark ? .dark : .light
            mutableTraits.accessibilityContrast = mode.isHighContrast ? .high : .normal
        }
        let resolved = UIColor(color).resolvedColor(with: traits)
        guard let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = resolved.cgColor.converted(
                  to: srgbSpace,
                  intent: .defaultIntent,
                  options: nil
              ),
              let components = converted.components,
              components.count >= 3 else {
            XCTFail("Failed to convert UIColor to sRGB for \(mode)")
            return RGBA(r: 0, g: 0, b: 0, a: 1)
        }
        let alpha = components.count >= 4 ? Double(components[3]) : Double(converted.alpha)
        return RGBA(
            r: Double(components[0]),
            g: Double(components[1]),
            b: Double(components[2]),
            a: alpha
        )
        #endif
    }

    /// WCAG 2.2 relative luminance from linearized sRGB channels.
    private func relativeLuminance(_ c: RGBA) -> Double {
        func linearize(_ channel: Double) -> Double {
            let clamped = min(max(channel, 0), 1)
            return clamped <= 0.04045
                ? clamped / 12.92
                : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(c.r)
             + 0.7152 * linearize(c.g)
             + 0.0722 * linearize(c.b)
    }

    /// Composites a potentially translucent foreground over an opaque background in sRGB.
    private func composite(_ fg: RGBA, over bg: RGBA) -> RGBA {
        let alpha = min(max(fg.a, 0), 1)
        return RGBA(
            r: fg.r * alpha + bg.r * (1 - alpha),
            g: fg.g * alpha + bg.g * (1 - alpha),
            b: fg.b * alpha + bg.b * (1 - alpha),
            a: 1
        )
    }

    private func contrastRatio(foreground: Color, background: Color, mode: AppearanceMode) -> Double {
        let bg = resolveSRGB(background, mode: mode)
        let fgRaw = resolveSRGB(foreground, mode: mode)
        let fg = fgRaw.a < 1.0 ? composite(fgRaw, over: bg) : fgRaw
        let l1 = relativeLuminance(fg)
        let l2 = relativeLuminance(bg)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func contrastRatio(
        foreground: Color,
        overOverlays overlays: [Color],
        onBackground background: Color,
        mode: AppearanceMode
    ) -> Double {
        var compositeBg = resolveSRGB(background, mode: mode)
        for overlay in overlays {
            let layer = resolveSRGB(overlay, mode: mode)
            compositeBg = layer.a < 1.0 ? composite(layer, over: compositeBg) : layer
        }
        let fgRaw = resolveSRGB(foreground, mode: mode)
        let fg = fgRaw.a < 1.0 ? composite(fgRaw, over: compositeBg) : fgRaw
        let l1 = relativeLuminance(fg)
        let l2 = relativeLuminance(compositeBg)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func contrastRatio(
        foreground: Color,
        overOverlay overlay: Color,
        onBackground background: Color,
        mode: AppearanceMode
    ) -> Double {
        contrastRatio(
            foreground: foreground,
            overOverlays: [overlay],
            onBackground: background,
            mode: mode
        )
    }

    // MARK: - WCAG 2.2 SC 1.4.3 (Normal Text >= 4.5:1)

    func testTextPairingsPassWCAGAAInLightAndDarkModes() {
        let foregrounds: [(String, Color)] = [
            ("textPrimary", .textPrimary),
            ("textSecondary", .textSecondary),
            ("textMuted", .textMuted),
            ("mint", .brandMint),
            ("destructiveText", .destructiveText),
            ("warningText", .warningText),
            ("infoText", .infoText),
            ("cautionText", .cautionText)
        ]
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard),
            ("bgInput", .bgInput)
        ]

        for mode in [AppearanceMode.light, .dark] {
            for (fgName, fg) in foregrounds {
                for (bgName, bg) in backgrounds {
                    let ratio = contrastRatio(foreground: fg, background: bg, mode: mode)
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        4.5,
                        "\(mode): \(fgName) on \(bgName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG AA (4.5:1)"
                    )
                }
            }
        }
    }

    func testSemanticTextOnTintedSurfacesPassesWCAGAA() {
        let tintedSurfaces: [(String, Color, Color, Color)] = [
            ("warningText on warningTint(bg)", .warningText, Color.warningText.opacity(0.1), .bg),
            ("warningText on warningTint(bgCard)", .warningText, Color.warningText.opacity(0.1), .bgCard),
            ("infoText on infoTint(bgCard)", .infoText, Color.infoText.opacity(0.15), .bgCard)
        ]

        for mode in [AppearanceMode.light, .dark] {
            for (label, fg, overlay, base) in tintedSurfaces {
                let ratio = contrastRatio(foreground: fg, overOverlay: overlay, onBackground: base, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    4.5,
                    "\(mode): \(label) contrast \(String(format: "%.2f", ratio)):1 failed WCAG AA (4.5:1)"
                )
            }
        }
    }

    // MARK: - Solid Accent & Destructive Surfaces (>= 4.5:1)

    func testSolidAccentControlsPassWCAGAA() {
        let surfaces: [(String, Color)] = [
            ("accentFill", .accentFill),
            ("mintDark", .mintDark),
            ("backgroundForAction(.BUY)", Color.backgroundForAction(.BUY)),
            ("backgroundForAction(.DEPOSIT)", Color.backgroundForAction(.DEPOSIT))
        ]

        for (name, surface) in surfaces {
            for mode in [AppearanceMode.light, .dark] {
                let ratio = contrastRatio(foreground: .onAccentFill, background: surface, mode: mode)
                XCTAssertEqual(
                    ratio,
                    6.44,
                    accuracy: 0.05,
                    "\(mode): onAccentFill on \(name) expected ~6.44:1, got \(String(format: "%.2f", ratio)):1"
                )
            }

            for mode in [AppearanceMode.lightHighContrast, .darkHighContrast] {
                let ratio = contrastRatio(foreground: .onAccentFill, background: surface, mode: mode)
                XCTAssertEqual(
                    ratio,
                    6.99,
                    accuracy: 0.05,
                    "\(mode): onAccentFill on \(name) expected ~6.99:1, got \(String(format: "%.2f", ratio)):1"
                )
            }
        }
    }

    func testSolidDestructiveControlsPassWCAGAA() {
        let surfaces: [(String, Color)] = [
            ("destructiveFill", .destructiveFill),
            ("backgroundForAction(.SELL)", Color.backgroundForAction(.SELL)),
            ("backgroundForAction(.WITHDRAW)", Color.backgroundForAction(.WITHDRAW))
        ]

        for (name, surface) in surfaces {
            for mode in AppearanceMode.allCases {
                let ratio = contrastRatio(foreground: .onAccentFill, background: surface, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    4.5,
                    "\(mode): onAccentFill on \(name) contrast \(String(format: "%.2f", ratio)):1 failed WCAG AA (4.5:1)"
                )
            }
        }
    }

    func testBannerPillPairingsPassWCAGAA() {
        let banners: [(String, Color)] = [
            ("bannerSuccess", .bannerSuccess),
            ("bannerInfo", .bannerInfo),
            ("bannerWarning", .bannerWarning),
            ("bannerError", .bannerError)
        ]
        let pills: [(String, Color)] = [
            ("bannerPillFill", .bannerPillFill),
            ("bannerPillEmphasisFill", .bannerPillEmphasisFill)
        ]

        for mode in AppearanceMode.allCases {
            for (bannerName, bannerBg) in banners {
                for (pillName, pillFill) in pills {
                    let ratio = contrastRatio(
                        foreground: .onAccentFill,
                        overOverlay: pillFill,
                        onBackground: bannerBg,
                        mode: mode
                    )
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        4.5,
                        "\(mode): white on \(pillName) over \(bannerName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG AA (4.5:1)"
                    )
                }
            }
        }
    }

    // MARK: - WCAG 2.2 SC 1.4.11 (Non-Text Graphics & Borders >= 3.0:1)

    func testNonTextGraphicsAndControlBordersPassWCAGSC1411() {
        let graphics: [(String, Color)] = [
            ("investedPurple", .investedPurple),
            ("controlBorder", .controlBorder),
            ("sliderTrackBackground", .sliderTrackBackground),
            ("stepIndicatorActive", .brandMint),
            ("stepIndicatorInactive", .sliderTrackBackground)
        ]
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard)
        ]

        for mode in [AppearanceMode.light, .dark] {
            for (name, token) in graphics {
                for (bgName, bg) in backgrounds {
                    let ratio = contrastRatio(foreground: token, background: bg, mode: mode)
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        3.0,
                        "\(mode): \(name) on \(bgName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                    )
                }
            }
        }
    }

    func testFundPalettePassesWCAGSC1411() {
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard)
        ]

        for mode in [AppearanceMode.light, .dark] {
            for (index, seriesColor) in Color.fundPalette.enumerated() {
                for (bgName, bg) in backgrounds {
                    let ratio = contrastRatio(foreground: seriesColor, background: bg, mode: mode)
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        3.0,
                        "\(mode): fundPalette[\(index)] on \(bgName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                    )
                }
            }
        }
    }

    func testChartPalettesAndCategoryTokensPassWCAGSC1411() {
        var tokens: [(String, Color)] = []
        for (i, color) in Color.platformPalette.enumerated() {
            tokens.append(("platformPalette[\(i)]", color))
        }
        for (i, color) in Color.fundPalette.enumerated() {
            tokens.append(("fundPalette[\(i)]", color))
        }
        for category in FundCategory.allCases {
            if let entry = categoryConfig[category] {
                tokens.append(("categoryConfig[\(category.rawValue)]", entry.color))
            } else {
                XCTFail("Missing categoryConfig entry for \(category.rawValue)")
            }
        }
        for fundType in FundType.allCases {
            if let features = fundTypeFeatures[fundType] {
                tokens.append(("fundTypeFeatures[\(fundType.rawValue)]", features.color))
            } else {
                XCTFail("Missing fundTypeFeatures entry for \(fundType.rawValue)")
            }
        }

        for mode in AppearanceMode.allCases {
            for (name, token) in tokens {
                let ratio = contrastRatio(foreground: token, background: .bgCard, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    3.0,
                    "\(mode): \(name) on bgCard contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                )
            }
        }
    }

    func testChartReadoutBannerTextContrastPassesWCAGAA() {
        for mode in AppearanceMode.allCases {
            let valueRatio = contrastRatio(foreground: .textPrimary, background: .bgInput, mode: mode)
            XCTAssertGreaterThanOrEqual(
                valueRatio,
                4.5,
                "\(mode): textPrimary on bgInput contrast \(String(format: "%.2f", valueRatio)):1 failed WCAG SC 1.4.3 (4.5:1)"
            )
        }
    }
    // MARK: - System Increase Contrast Adaptation

    func testIncreaseContrastStrengthensSemanticTokens() {
        let pairs: [(standard: AppearanceMode, highContrast: AppearanceMode)] = [
            (.light, .lightHighContrast),
            (.dark, .darkHighContrast)
        ]

        for (standard, highContrast) in pairs {
            // 1. accentFill & destructiveFill strengthen under Increase Contrast
            let standardAccent = contrastRatio(foreground: .onAccentFill, background: .accentFill, mode: standard)
            let highAccent = contrastRatio(foreground: .onAccentFill, background: .accentFill, mode: highContrast)
            XCTAssertGreaterThan(
                highAccent,
                standardAccent,
                "\(highContrast): accentFill contrast (\(highAccent)) should exceed \(standard) (\(standardAccent))"
            )

            let standardDestructiveFill = contrastRatio(foreground: .onAccentFill, background: .destructiveFill, mode: standard)
            let highDestructiveFill = contrastRatio(foreground: .onAccentFill, background: .destructiveFill, mode: highContrast)
            XCTAssertGreaterThan(
                highDestructiveFill,
                standardDestructiveFill,
                "\(highContrast): destructiveFill contrast (\(highDestructiveFill)) should exceed \(standard) (\(standardDestructiveFill))"
            )

            // 2. Semantic text tokens strengthen on all surfaces under Increase Contrast
            let adaptiveTextTokens: [(String, Color)] = [
                ("textMuted", .textMuted),
                ("destructiveText", .destructiveText),
                ("warningText", .warningText),
                ("infoText", .infoText),
                ("cautionText", .cautionText)
            ]
            for (tokenName, token) in adaptiveTextTokens {
                for (bgName, bg) in [("bg", Color.bg), ("bgCard", Color.bgCard), ("bgInput", Color.bgInput)] {
                    let standardRatio = contrastRatio(foreground: token, background: bg, mode: standard)
                    let highRatio = contrastRatio(foreground: token, background: bg, mode: highContrast)
                    XCTAssertGreaterThan(
                        highRatio,
                        standardRatio,
                        "\(highContrast): \(tokenName) on \(bgName) (\(highRatio)) should exceed \(standard) (\(standardRatio))"
                    )
                }
            }

            // 3. sliderTrackBackground strengthens on bg and bgCard under Increase Contrast
            for (bgName, bg) in [("bg", Color.bg), ("bgCard", Color.bgCard)] {
                let standardTrack = contrastRatio(foreground: .sliderTrackBackground, background: bg, mode: standard)
                let highTrack = contrastRatio(foreground: .sliderTrackBackground, background: bg, mode: highContrast)
                XCTAssertGreaterThan(
                    highTrack,
                    standardTrack,
                    "\(highContrast): sliderTrackBackground on \(bgName) (\(highTrack)) should exceed \(standard) (\(standardTrack))"
                )
            }

            // 4. Banner pills strengthen under Increase Contrast
            for (bannerName, bannerBg) in [("bannerSuccess", Color.bannerSuccess), ("bannerWarning", Color.bannerWarning)] {
                let standardPill = contrastRatio(
                    foreground: .onAccentFill,
                    overOverlay: .bannerPillFill,
                    onBackground: bannerBg,
                    mode: standard
                )
                let highPill = contrastRatio(
                    foreground: .onAccentFill,
                    overOverlay: .bannerPillFill,
                    onBackground: bannerBg,
                    mode: highContrast
                )
                XCTAssertGreaterThan(
                    highPill,
                    standardPill,
                    "\(highContrast): bannerPillFill on \(bannerName) (\(highPill)) should exceed \(standard) (\(standardPill))"
                )
            }

            // 5. cardBorder raises to match controlBorder and meets >= 3:1 under Increase Contrast
            let highCardBorder = resolveSRGB(.cardBorder, mode: highContrast)
            let controlBorder = resolveSRGB(.controlBorder, mode: highContrast)
            XCTAssertEqual(highCardBorder.r, controlBorder.r, accuracy: 0.005, "\(highContrast): cardBorder.r should match controlBorder.r")
            XCTAssertEqual(highCardBorder.g, controlBorder.g, accuracy: 0.005, "\(highContrast): cardBorder.g should match controlBorder.g")
            XCTAssertEqual(highCardBorder.b, controlBorder.b, accuracy: 0.005, "\(highContrast): cardBorder.b should match controlBorder.b")
            XCTAssertEqual(highCardBorder.a, controlBorder.a, accuracy: 0.005, "\(highContrast): cardBorder.a should match controlBorder.a")

            for (bgName, bg) in [("bg", Color.bg), ("bgCard", Color.bgCard)] {
                let standardBorder = contrastRatio(foreground: .cardBorder, background: bg, mode: standard)
                let highBorder = contrastRatio(foreground: .cardBorder, background: bg, mode: highContrast)
                XCTAssertGreaterThan(
                    highBorder,
                    standardBorder,
                    "\(highContrast): cardBorder on \(bgName) (\(highBorder)) should exceed \(standard) (\(standardBorder))"
                )
                XCTAssertGreaterThanOrEqual(
                    highBorder,
                    3.0,
                    "\(highContrast): cardBorder on \(bgName) (\(highBorder)) must reach >= 3.0:1"
                )
            }
        }
    }

    // MARK: - New Semantic Tokens, Badges, Borders, and Asset Colors

    func testBadgeTonesPassWCAGAAAcrossAllModes() {
        for mode in AppearanceMode.allCases {
            for tone in BadgeTone.allCases {
                let ratio = contrastRatio(foreground: tone.foreground, background: tone.background, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    4.5,
                    "\(mode): BadgeTone.\(tone) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.3 (4.5:1)"
                )
            }
        }

        let pairs: [(standard: AppearanceMode, highContrast: AppearanceMode)] = [
            (.light, .lightHighContrast),
            (.dark, .darkHighContrast)
        ]
        for (standard, highContrast) in pairs {
            for tone in BadgeTone.allCases {
                let standardRatio = contrastRatio(foreground: tone.foreground, background: tone.background, mode: standard)
                let highRatio = contrastRatio(foreground: tone.foreground, background: tone.background, mode: highContrast)
                XCTAssertGreaterThan(
                    highRatio,
                    standardRatio,
                    "\(highContrast): BadgeTone.\(tone) (\(String(format: "%.2f", highRatio)):1) should exceed \(standard) (\(String(format: "%.2f", standardRatio)):1)"
                )
            }
        }
    }

    func testCategoryBadgeTonesPassWCAGAAAcrossAllModes() {
        for mode in AppearanceMode.allCases {
            for category in FundCategory.allCases {
                let tone = BadgeTone.forCategory(category)
                let ratio = contrastRatio(foreground: tone.foreground, background: tone.background, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    4.5,
                    "\(mode): category BadgeTone(\(category.rawValue)) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.3 (4.5:1)"
                )
            }
        }

        let pairs: [(standard: AppearanceMode, highContrast: AppearanceMode)] = [
            (.light, .lightHighContrast),
            (.dark, .darkHighContrast)
        ]
        for (standard, highContrast) in pairs {
            for category in FundCategory.allCases {
                let tone = BadgeTone.forCategory(category)
                let standardRatio = contrastRatio(foreground: tone.foreground, background: tone.background, mode: standard)
                let highRatio = contrastRatio(foreground: tone.foreground, background: tone.background, mode: highContrast)
                XCTAssertGreaterThan(
                    highRatio,
                    standardRatio,
                    "\(highContrast): category BadgeTone(\(category.rawValue)) (\(String(format: "%.2f", highRatio)):1) should exceed \(standard) (\(String(format: "%.2f", standardRatio)):1)"
                )
            }
        }
    }

    func testChartLineStrokesOverCompositedAreaFillsPassWCAGSC1411AcrossAllModes() {
        let singleOverlayPairings: [(label: String, stroke: Color, fill: Color, strengthensInHC: Bool)] = [
            // DashboardMarginChart: unstacked Avail/Borrow lines over their own and opposing area fills
            ("Margin chartGreen on chartGreenAreaFill", .chartGreen, .chartGreenAreaFill, true),
            ("Margin chartRed on chartRedAreaFill", .chartRed, .chartRedAreaFill, true),
            ("Margin chartGreen on chartRedAreaFill", .chartGreen, .chartRedAreaFill, true),
            ("Margin chartRed on chartGreenAreaFill", .chartRed, .chartGreenAreaFill, true),
            // DashboardCashAssetStackedChart (Liquid Value & Cash vs Asset)
            ("CashAsset brandMint on chartMintAreaFill", .brandMint, .chartMintAreaFill, true),
            ("CashAsset chartPurple on chartPurpleAreaFill", .chartPurple, .chartPurpleAreaFill, true),
            // BacktestChartsGrid.valueAllocationChart
            ("Backtest chartPurple on chartPurpleAreaFill", .chartPurple, .chartPurpleAreaFill, true),
            ("Backtest chartGreen on chartGreenAreaFill", .chartGreen, .chartGreenAreaFill, true),
            ("Backtest chartOrange on chartPurpleAreaFill", .chartOrange, .chartPurpleAreaFill, true),
            ("Backtest chartOrange on chartGreenAreaFill", .chartOrange, .chartGreenAreaFill, true),
            ("Backtest chartCyan on chartPurpleAreaFill", .chartCyan, .chartPurpleAreaFill, true),
            ("Backtest chartCyan on chartGreenAreaFill", .chartCyan, .chartGreenAreaFill, true),
            // ModeComparisonChart (IntroCharts)
            (
                "Intro investedPurple on translucent investedPurple",
                .investedPurple,
                Color.investedPurple.opacity(Color.chartAreaFillOpacity),
                false
            ),
            ("Intro brandMint on chartGreenAreaFill", .brandMint, .chartGreenAreaFill, true),
            (
                "Intro chartOrange on translucent investedPurple",
                .chartOrange,
                Color.investedPurple.opacity(Color.chartAreaFillOpacity),
                true
            ),
            (
                "Intro chartCyan on translucent investedPurple",
                .chartCyan,
                Color.investedPurple.opacity(Color.chartAreaFillOpacity),
                true
            )
        ]

        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard)
        ]

        for mode in AppearanceMode.allCases {
            for (bgName, bg) in backgrounds {
                for pairing in singleOverlayPairings {
                    let ratio = contrastRatio(
                        foreground: pairing.stroke,
                        overOverlay: pairing.fill,
                        onBackground: bg,
                        mode: mode
                    )
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        3.0,
                        "\(mode): \(pairing.label) over \(bgName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                    )
                }

                // DashboardMarginChart worst-case double-composited overlapping unstacked AreaMarks
                let overlapOrders: [(String, [Color])] = [
                    ("chartGreenAreaFill+chartRedAreaFill", [.chartGreenAreaFill, .chartRedAreaFill]),
                    ("chartRedAreaFill+chartGreenAreaFill", [.chartRedAreaFill, .chartGreenAreaFill])
                ]
                for (orderName, overlays) in overlapOrders {
                    for (strokeName, stroke) in [("chartGreen", Color.chartGreen), ("chartRed", Color.chartRed)] {
                        let ratio = contrastRatio(
                            foreground: stroke,
                            overOverlays: overlays,
                            onBackground: bg,
                            mode: mode
                        )
                        XCTAssertGreaterThanOrEqual(
                            ratio,
                            3.0,
                            "\(mode): Margin \(strokeName) over \(orderName) on \(bgName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                        )
                    }
                }
            }
        }

        let pairs: [(standard: AppearanceMode, highContrast: AppearanceMode)] = [
            (.light, .lightHighContrast),
            (.dark, .darkHighContrast)
        ]
        for (standard, highContrast) in pairs {
            for pairing in singleOverlayPairings where pairing.strengthensInHC {
                let standardRatio = contrastRatio(
                    foreground: pairing.stroke,
                    overOverlay: pairing.fill,
                    onBackground: .bgCard,
                    mode: standard
                )
                let highRatio = contrastRatio(
                    foreground: pairing.stroke,
                    overOverlay: pairing.fill,
                    onBackground: .bgCard,
                    mode: highContrast
                )
                XCTAssertGreaterThan(
                    highRatio,
                    standardRatio,
                    "\(highContrast): \(pairing.label) on bgCard (\(String(format: "%.2f", highRatio)):1) should exceed \(standard) (\(String(format: "%.2f", standardRatio)):1)"
                )
            }

            for (strokeName, stroke) in [("chartGreen", Color.chartGreen), ("chartRed", Color.chartRed)] {
                let overlays: [Color] = [.chartGreenAreaFill, .chartRedAreaFill]
                let standardRatio = contrastRatio(
                    foreground: stroke,
                    overOverlays: overlays,
                    onBackground: .bgCard,
                    mode: standard
                )
                let highRatio = contrastRatio(
                    foreground: stroke,
                    overOverlays: overlays,
                    onBackground: .bgCard,
                    mode: highContrast
                )
                XCTAssertGreaterThan(
                    highRatio,
                    standardRatio,
                    "\(highContrast): Margin \(strokeName) over overlap on bgCard (\(String(format: "%.2f", highRatio)):1) should exceed \(standard) (\(String(format: "%.2f", standardRatio)):1)"
                )
            }
        }
    }

    func testProgressMeterAdjacentPairingsPassWCAGSC1411AcrossAllModes() {
        let filledTokens: [(String, Color)] = [
            ("ValueComparison brandMint", .brandMint),
            ("ReviewMeter chartBlue", .chartBlue),
            ("ReviewMeter warningText", .warningText),
            ("ReviewMeter destructiveText", .destructiveText)
        ]
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard)
        ]

        for mode in AppearanceMode.allCases {
            // Unfilled track outline (controlBorder) against card/page surfaces
            for (bgName, bg) in backgrounds {
                let borderRatio = contrastRatio(foreground: .controlBorder, background: bg, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    borderRatio,
                    3.0,
                    "\(mode): progress meter track border (controlBorder) on \(bgName) contrast \(String(format: "%.2f", borderRatio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                )
            }

            // Filled bar directly adjacent to unfilled track interior (bgInput)
            for (name, fillColor) in filledTokens {
                let adjacentRatio = contrastRatio(foreground: fillColor, background: .bgInput, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    adjacentRatio,
                    3.0,
                    "\(mode): \(name) adjacent to unfilled track (bgInput) contrast \(String(format: "%.2f", adjacentRatio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                )
            }

            // ReviewMeter day tick dividers (bgCard) against filled bar colors
            for (name, fillColor) in [
                ("chartBlue", Color.chartBlue),
                ("warningText", Color.warningText),
                ("destructiveText", Color.destructiveText)
            ] {
                let tickRatio = contrastRatio(foreground: .bgCard, background: fillColor, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    tickRatio,
                    3.0,
                    "\(mode): ReviewMeter day tick (bgCard) on \(name) contrast \(String(format: "%.2f", tickRatio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                )
            }

            // ValueComparison reference tick (textPrimary) against card and unfilled track
            for (surfaceName, surface) in [("bgCard", Color.bgCard), ("bgInput", Color.bgInput)] {
                let refTickRatio = contrastRatio(foreground: .textPrimary, background: surface, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    refTickRatio,
                    3.0,
                    "\(mode): ValueComparison reference tick (textPrimary) on \(surfaceName) contrast \(String(format: "%.2f", refTickRatio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                )
            }
        }

        let pairs: [(standard: AppearanceMode, highContrast: AppearanceMode)] = [
            (.light, .lightHighContrast),
            (.dark, .darkHighContrast)
        ]
        for (standard, highContrast) in pairs {
            for (name, fillColor) in filledTokens {
                let standardRatio = contrastRatio(foreground: fillColor, background: .bgInput, mode: standard)
                let highRatio = contrastRatio(foreground: fillColor, background: .bgInput, mode: highContrast)
                XCTAssertGreaterThan(
                    highRatio,
                    standardRatio,
                    "\(highContrast): \(name) vs bgInput (\(String(format: "%.2f", highRatio)):1) should exceed \(standard) (\(String(format: "%.2f", standardRatio)):1)"
                )
            }
        }
    }

    func testStepStrokeAndLoadingViewPairingsPassWCAGAcrossAllModes() {
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard)
        ]

        for mode in AppearanceMode.allCases {
            // StepProgressIndicator current-step border stroke (SC 1.4.11 >= 3.0:1)
            for (bgName, bg) in backgrounds {
                let strokeRatio = contrastRatio(foreground: .controlBorder, background: bg, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    strokeRatio,
                    3.0,
                    "\(mode): StepProgressIndicator stroke (controlBorder) on \(bgName) contrast \(String(format: "%.2f", strokeRatio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                )
            }

            // EscapeMintLoadingView ticker moves on opaque bgInput (SC 1.4.3 >= 4.5:1)
            for (name, token) in [("brandMint", Color.brandMint), ("destructiveText", Color.destructiveText)] {
                let tickerRatio = contrastRatio(foreground: token, background: .bgInput, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    tickerRatio,
                    4.5,
                    "\(mode): loading ticker \(name) on bgInput contrast \(String(format: "%.2f", tickerRatio)):1 failed WCAG SC 1.4.3 (4.5:1)"
                )
            }

            // EscapeMintLoadingView candle and signal graphics (SC 1.4.11 >= 3.0:1)
            for (name, token) in [("chartCyan", Color.chartCyan), ("chartRed", Color.chartRed)] {
                for (bgName, bg) in backgrounds {
                    let graphicRatio = contrastRatio(foreground: token, background: bg, mode: mode)
                    XCTAssertGreaterThanOrEqual(
                        graphicRatio,
                        3.0,
                        "\(mode): loading graphic \(name) on \(bgName) contrast \(String(format: "%.2f", graphicRatio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                    )
                }
            }
        }
    }

    func testWidgetDueTokensPassWCAGAAAcrossAllModes() {
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard)
        ]

        for mode in AppearanceMode.allCases {
            for (bgName, bg) in backgrounds {
                let dueRatio = contrastRatio(foreground: .widgetDue, background: bg, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    dueRatio,
                    4.5,
                    "\(mode): widgetDue on \(bgName) contrast \(String(format: "%.2f", dueRatio)):1 failed WCAG SC 1.4.3 (4.5:1)"
                )
            }
            let badgeRatio = contrastRatio(foreground: .onAccentFill, background: .widgetDueBadge, mode: mode)
            XCTAssertGreaterThanOrEqual(
                badgeRatio,
                4.5,
                "\(mode): onAccentFill on widgetDueBadge contrast \(String(format: "%.2f", badgeRatio)):1 failed WCAG SC 1.4.3 (4.5:1)"
            )
        }

        let pairs: [(standard: AppearanceMode, highContrast: AppearanceMode)] = [
            (.light, .lightHighContrast),
            (.dark, .darkHighContrast)
        ]
        for (standard, highContrast) in pairs {
            for (bgName, bg) in backgrounds {
                let standardDue = contrastRatio(foreground: .widgetDue, background: bg, mode: standard)
                let highDue = contrastRatio(foreground: .widgetDue, background: bg, mode: highContrast)
                XCTAssertGreaterThan(
                    highDue,
                    standardDue,
                    "\(highContrast): widgetDue on \(bgName) (\(String(format: "%.2f", highDue)):1) should exceed \(standard) (\(String(format: "%.2f", standardDue)):1)"
                )
            }
            let standardBadge = contrastRatio(foreground: .onAccentFill, background: .widgetDueBadge, mode: standard)
            let highBadge = contrastRatio(foreground: .onAccentFill, background: .widgetDueBadge, mode: highContrast)
            XCTAssertGreaterThan(
                highBadge,
                standardBadge,
                "\(highContrast): onAccentFill on widgetDueBadge (\(String(format: "%.2f", highBadge)):1) should exceed \(standard) (\(String(format: "%.2f", standardBadge)):1)"
            )
        }
    }

    func testPlaceholderTextPassesWCAGAAAcrossAllModes() {
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard),
            ("bgInput", .bgInput)
        ]

        for mode in AppearanceMode.allCases {
            for (bgName, bg) in backgrounds {
                let ratio = contrastRatio(foreground: .placeholderText, background: bg, mode: mode)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    4.5,
                    "\(mode): placeholderText on \(bgName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.3 (4.5:1)"
                )
            }
        }

        for (standard, highContrast) in [(AppearanceMode.light, AppearanceMode.lightHighContrast), (.dark, .darkHighContrast)] {
            for (bgName, bg) in backgrounds {
                let standardRatio = contrastRatio(foreground: .placeholderText, background: bg, mode: standard)
                let highRatio = contrastRatio(foreground: .placeholderText, background: bg, mode: highContrast)
                XCTAssertGreaterThan(
                    highRatio,
                    standardRatio,
                    "\(highContrast): placeholderText on \(bgName) (\(String(format: "%.2f", highRatio)):1) should exceed \(standard) (\(String(format: "%.2f", standardRatio)):1)"
                )
            }
        }
    }

    func testChartReferenceUrgencyBordersAndSliderThumbPassWCAGSC1411() {
        let adaptiveNonTextTokens: [(String, Color)] = [
            ("chartReferenceLine", .chartReferenceLine),
            ("errorBorder", .errorBorder),
            ("warningBorder", .warningBorder),
            ("cautionBorder", .cautionBorder)
        ]
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard)
        ]

        for mode in AppearanceMode.allCases {
            for (name, token) in adaptiveNonTextTokens {
                for (bgName, bg) in backgrounds {
                    let ratio = contrastRatio(foreground: token, background: bg, mode: mode)
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        3.0,
                        "\(mode): \(name) on \(bgName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                    )
                }
            }

            // CompactSlider white thumb stroked with 1pt controlBorder against bgCard and white thumb fill (G209)
            let strokeOnCard = contrastRatio(foreground: .controlBorder, background: .bgCard, mode: mode)
            XCTAssertGreaterThanOrEqual(
                strokeOnCard,
                3.0,
                "\(mode): CompactSlider thumb stroke (controlBorder) on bgCard contrast \(String(format: "%.2f", strokeOnCard)):1 failed WCAG SC 1.4.11 (3.0:1)"
            )
            let strokeOnThumb = contrastRatio(foreground: .controlBorder, background: .onAccentFill, mode: mode)
            XCTAssertGreaterThanOrEqual(
                strokeOnThumb,
                3.0,
                "\(mode): CompactSlider thumb stroke (controlBorder) on white thumb fill contrast \(String(format: "%.2f", strokeOnThumb)):1 failed WCAG SC 1.4.11 (3.0:1)"
            )
        }

        for (standard, highContrast) in [(AppearanceMode.light, AppearanceMode.lightHighContrast), (.dark, .darkHighContrast)] {
            for (name, token) in adaptiveNonTextTokens {
                for (bgName, bg) in backgrounds {
                    let standardRatio = contrastRatio(foreground: token, background: bg, mode: standard)
                    let highRatio = contrastRatio(foreground: token, background: bg, mode: highContrast)
                    XCTAssertGreaterThan(
                        highRatio,
                        standardRatio,
                        "\(highContrast): \(name) on \(bgName) (\(String(format: "%.2f", highRatio)):1) should exceed \(standard) (\(String(format: "%.2f", standardRatio)):1)"
                    )
                }
            }
        }
    }

    func testBacktestAssetColorsPassWCAGSC1411() {
        let assetColors: [(String, Color)] = [
            ("assetSPXL", .assetSPXL),
            ("assetVTI", .assetVTI),
            ("assetBRGNX", .assetBRGNX),
            ("assetTQQQ", .assetTQQQ),
            ("assetBTC", .assetBTC),
            ("assetGLD", .assetGLD),
            ("assetSLV", .assetSLV),
            ("assetQQQ", .assetQQQ),
            ("assetSOXX", .assetSOXX),
            ("assetSOXL", .assetSOXL)
        ]
        let backgrounds: [(String, Color)] = [
            ("bg", .bg),
            ("bgCard", .bgCard)
        ]

        for mode in AppearanceMode.allCases {
            for (name, color) in assetColors {
                for (bgName, bg) in backgrounds {
                    let ratio = contrastRatio(foreground: color, background: bg, mode: mode)
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        3.0,
                        "\(mode): \(name) on \(bgName) contrast \(String(format: "%.2f", ratio)):1 failed WCAG SC 1.4.11 (3.0:1)"
                    )
                }
            }
        }

        for (standard, highContrast) in [(AppearanceMode.light, AppearanceMode.lightHighContrast), (.dark, .darkHighContrast)] {
            for (name, color) in assetColors {
                for (bgName, bg) in backgrounds {
                    let standardRatio = contrastRatio(foreground: color, background: bg, mode: standard)
                    let highRatio = contrastRatio(foreground: color, background: bg, mode: highContrast)
                    XCTAssertGreaterThan(
                        highRatio,
                        standardRatio,
                        "\(highContrast): \(name) on \(bgName) (\(String(format: "%.2f", highRatio)):1) should exceed \(standard) (\(String(format: "%.2f", standardRatio)):1)"
                    )
                }
            }
        }
    }

    // MARK: - Color Equality (StatBox / MetricCard VoiceOver Guard)

    func testColorEqualityPreservedForVoiceOverAnnouncements() {
        XCTAssertEqual(Color.brandMint, .brandMint)
        XCTAssertEqual(Color.gain(10), .brandMint)
        XCTAssertEqual(Color.gain(0, includingZero: true), .brandMint)
        XCTAssertEqual(Color.gain(-10), .destructiveText)
        XCTAssertEqual(Color.forAction(.BUY), .brandMint)
        XCTAssertEqual(Color.forAction(.DEPOSIT), .brandMint)
        XCTAssertEqual(Color.forAction(.SELL), .destructiveText)
        XCTAssertEqual(Color.forAction(.WITHDRAW), .destructiveText)
        XCTAssertEqual(Color.forAction(nil as FundAction?), .warningText)
        XCTAssertEqual(Color.mintDark, .accentFill)
        XCTAssertEqual(Color.backgroundForAction(.BUY), .accentFill)
        XCTAssertEqual(Color.backgroundForAction(.DEPOSIT), .accentFill)
        XCTAssertEqual(Color.backgroundForAction(.SELL), .destructiveFill)
        XCTAssertEqual(Color.backgroundForAction(.WITHDRAW), .destructiveFill)
        XCTAssertEqual(MetricAccessibility.directionSuffix(value: "+5.0%", color: Color.gain(5)), ", gain")
        XCTAssertEqual(MetricAccessibility.directionSuffix(value: "-5.0%", color: Color.gain(-5)), ", loss")
    }
}

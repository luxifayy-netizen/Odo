// INPUT: ProviderID, external provider slugs, QuotaHealthLevel, AppearanceThemeMode (10 themes), AccentColorPreference (4 modes), system ColorScheme, and TokenBarIconKind.
// OUTPUT: Centralized UILayoutMetrics, calibrated 10-theme Clocker × Stocker palettes with exact sRGB ΔRGB=0 AppKit canvas sync, live accent overrides, SF Symbols TokenBarIcon, and card surface modifier.
// POS: Unified design token, theme engine, and icon layer in Sources/TokenMonitorApp/Views/DesignSystem.swift.

import SwiftUI
import AppKit
import TokenMonitorCore

public enum UILayoutMetrics {
    public static let popoverWidth: CGFloat = 316, popoverMaxBodyHeight: CGFloat = 460, popoverCornerRadius: CGFloat = 10
    public static let mainWindowDefaultSize = NSSize(width: 920, height: 664), mainWindowMinSize = NSSize(width: 800, height: 580), mainSidebarWidth: CGFloat = 196
    public static let settingsWindowSize = NSSize(width: 650, height: 540), settingsSidebarWidth: CGFloat = 172
    public static let alertCardWidth: CGFloat = 310, cardRadius: CGFloat = 12, insetRadius: CGFloat = 8, pillRadius: CGFloat = 6
}

public struct TokenBarPalette: Equatable, Sendable {
    public let isDark: Bool
    public let canvas, sidebarSurface, sidebarDivider, cardSurface, cardElevated: Color
    public let cardBorder, cardBorderHover, iconTileBg, iconTileBorder: Color
    public let insetSurface, footerSurface, rowHover, sidebarSelectedBg, hairline: Color
    public let primaryInk, secondaryInk, tertiaryInk: Color
    public let accent, accentOnFillInk, accentSoft, meterTrack: Color
    public let okInk, okBg, okBar, warnInk, warnBg, warnBar, critInk, critBg, critBar: Color
    public let neutralPillBg, neutralPillInk, heartAccent, clockTint: Color
    public let skylineLevels: [Color]
    public let skylineBarTint: Color
}

private struct RGB: Sendable {
    let r, g, b: Double
    var color: Color { Color(red: r, green: g, blue: b) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0) }
    func opacity(_ a: Double) -> Color { Color(red: r, green: g, blue: b).opacity(a) }
    var relativeLuminance: Double {
        func lin(_ x: Double) -> Double { x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    func blended(toward o: RGB, fraction t: Double) -> RGB {
        let k = max(0, min(1, t))
        return RGB(r: r + (o.r - r) * k, g: g + (o.g - g) * k, b: b + (o.b - b) * k)
    }
}

private func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1.0) -> Color {
    a == 1.0 ? Color(red: r, green: g, blue: b) : Color(red: r, green: g, blue: b).opacity(a)
}

public enum ThemeTokens {
    private static let canvasRGBs: [AppearanceThemeMode: RGB] = [
        .light: RGB(r: 0.961, g: 0.961, b: 0.969), .dark: RGB(r: 0.102, g: 0.102, b: 0.110),
        .solarizedLight: RGB(r: 0.988, g: 0.965, b: 0.894), .solarizedDark: RGB(r: 0.000, g: 0.169, b: 0.212),
        .nordLight: RGB(r: 0.925, g: 0.937, b: 0.957), .nordDark: RGB(r: 0.180, g: 0.204, b: 0.251),
        .catppuccinLatte: RGB(r: 0.937, g: 0.945, b: 0.961), .catppuccinMocha: RGB(r: 0.118, g: 0.118, b: 0.180),
        .trueBlack: RGB(r: 0.000, g: 0.000, b: 0.000)
    ]
    private static let skylineBaseRGBs: [AppearanceThemeMode: RGB] = [
        .light: RGB(r: 0.922, g: 0.929, b: 0.941), .dark: RGB(r: 0.153, g: 0.153, b: 0.169),
        .solarizedLight: RGB(r: 0.918, g: 0.890, b: 0.812), .solarizedDark: RGB(r: 0.043, g: 0.231, b: 0.278),
        .nordLight: RGB(r: 0.875, g: 0.898, b: 0.933), .nordDark: RGB(r: 0.227, g: 0.255, b: 0.314),
        .catppuccinLatte: RGB(r: 0.863, g: 0.878, b: 0.910), .catppuccinMocha: RGB(r: 0.169, g: 0.173, b: 0.239),
        .trueBlack: RGB(r: 0.106, g: 0.106, b: 0.122)
    ]
    private static let appleBlueL = RGB(r: 0.000, g: 0.443, b: 0.890), appleBlueD = RGB(r: 0.180, g: 0.545, b: 1.000)
    private static let graphiteL = RGB(r: 0.294, g: 0.333, b: 0.388), graphiteD = RGB(r: 0.784, g: 0.816, b: 0.855)
    private static let solBlueL = RGB(r: 0.149, g: 0.545, b: 0.824), solBlueD = RGB(r: 0.200, g: 0.596, b: 0.863)
    private static let nordL = RGB(r: 0.306, g: 0.455, b: 0.635), nordD = RGB(r: 0.533, g: 0.753, b: 0.816)
    private static let catL = RGB(r: 0.118, g: 0.400, b: 0.961), catD = RGB(r: 0.537, g: 0.706, b: 0.980)

    public static func systemIsDark(appearance: NSAppearance? = nil) -> Bool {
        (appearance ?? (NSApp != nil ? NSApp.effectiveAppearance : NSAppearance.currentDrawing()))?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
    public static func resolveIsDark(mode: AppearanceThemeMode, systemScheme: ColorScheme? = nil) -> Bool {
        switch mode {
        case .light, .solarizedLight, .nordLight, .catppuccinLatte: return false
        case .dark, .solarizedDark, .nordDark, .catppuccinMocha, .trueBlack: return true
        case .system: return systemScheme.map { $0 == .dark } ?? systemIsDark()
        }
    }
    public static func appKitAppearance(for mode: AppearanceThemeMode) -> NSAppearance? {
        mode == .system ? nil : NSAppearance(named: resolveIsDark(mode: mode) ? .darkAqua : .aqua)
    }
    private static func resolvedMode(_ mode: AppearanceThemeMode, systemScheme: ColorScheme? = nil) -> AppearanceThemeMode {
        mode == .system ? (resolveIsDark(mode: .system, systemScheme: systemScheme) ? .dark : .light) : mode
    }
    public static func nsCanvasColor(for mode: AppearanceThemeMode) -> NSColor { (canvasRGBs[resolvedMode(mode)] ?? canvasRGBs[.light]!).nsColor }

    public static func shareCardBackdropColor(for mode: AppearanceThemeMode, systemScheme: ColorScheme? = nil) -> Color {
        let map: [AppearanceThemeMode: Color] = [
            .light: c(0.914, 0.918, 0.933), .dark: c(0.063, 0.063, 0.071), .solarizedLight: c(0.933, 0.906, 0.831),
            .solarizedDark: c(0.000, 0.125, 0.161), .nordLight: c(0.855, 0.878, 0.914), .nordDark: c(0.137, 0.157, 0.196),
            .catppuccinLatte: c(0.875, 0.886, 0.918), .catppuccinMocha: c(0.078, 0.078, 0.122), .trueBlack: c(0.043, 0.043, 0.047)
        ]
        return map[resolvedMode(mode, systemScheme: systemScheme)] ?? c(0.914, 0.918, 0.933)
    }

    public static func palette(for mode: AppearanceThemeMode, accent: AccentColorPreference = .theme, systemScheme: ColorScheme) -> TokenBarPalette {
        let eff = resolvedMode(mode, systemScheme: systemScheme)
        let base = basePalettes[eff] ?? basePalettes[.light]!
        return accent == .theme ? base : applyingAccent(accent, to: base, resolvedMode: eff)
    }

    public static func accentSwatchColor(for accent: AccentColorPreference, mode: AppearanceThemeMode, systemScheme: ColorScheme) -> Color {
        let dark = resolveIsDark(mode: mode, systemScheme: systemScheme)
        switch accent {
        case .theme: return palette(for: mode, accent: .theme, systemScheme: systemScheme).accent
        case .system: return resolvedSystemAccentRGB(isDark: dark).color
        case .blue: return (dark ? appleBlueD : appleBlueL).color
        case .graphite: return dark ? c(0.620, 0.647, 0.690) : c(0.302, 0.322, 0.365)
        }
    }

    private static func resolvedSystemAccentRGB(isDark: Bool) -> RGB {
        var ns = NSColor.controlAccentColor
        NSAppearance(named: isDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { ns = NSColor.controlAccentColor }
        if let s = ns.usingColorSpace(.sRGB) { return RGB(r: Double(s.redComponent), g: Double(s.greenComponent), b: Double(s.blueComponent)) }
        return isDark ? appleBlueD : appleBlueL
    }

    private static func applyingAccent(_ pref: AccentColorPreference, to b: TokenBarPalette, resolvedMode eff: AppearanceThemeMode) -> TokenBarPalette {
        let t: RGB, onFill: Color, sa: Double, ha: Double, sba: Double, peak: RGB, barTint: RGB
        switch pref {
        case .theme: return b
        case .blue:
            t = b.isDark ? appleBlueD : appleBlueL; onFill = .white; sa = b.isDark ? 0.17 : 0.115; ha = b.isDark ? 0.085 : 0.055; sba = b.isDark ? 0.16 : 0.115
            peak = b.isDark ? RGB(r: 0.231, g: 0.588, b: 1.000) : RGB(r: 0.000, g: 0.384, b: 0.800); barTint = t
        case .graphite:
            t = b.isDark ? graphiteD : graphiteL; onFill = b.isDark ? c(0.078, 0.082, 0.098) : .white; sa = b.isDark ? 0.13 : 0.09; ha = b.isDark ? 0.075 : 0.05; sba = b.isDark ? 0.13 : 0.095
            peak = b.isDark ? appleBlueD : appleBlueL; barTint = peak
        case .system:
            t = resolvedSystemAccentRGB(isDark: b.isDark); onFill = t.relativeLuminance > 0.42 ? c(0.078, 0.082, 0.098) : .white
            sa = b.isDark ? 0.17 : 0.12; ha = b.isDark ? 0.085 : 0.06; sba = b.isDark ? 0.16 : 0.12; peak = t; barTint = t
        }
        let empty = skylineBaseRGBs[eff] ?? skylineBaseRGBs[.light]!
        let levels = (b.isDark ? [0.0, 0.26, 0.50, 0.75, 1.0] : [0.0, 0.25, 0.50, 0.76, 1.0]).map { empty.blended(toward: peak, fraction: $0).color }
        return TokenBarPalette(
            isDark: b.isDark, canvas: b.canvas, sidebarSurface: b.sidebarSurface, sidebarDivider: b.sidebarDivider, cardSurface: b.cardSurface, cardElevated: b.cardElevated,
            cardBorder: b.cardBorder, cardBorderHover: b.cardBorderHover, iconTileBg: b.iconTileBg, iconTileBorder: b.iconTileBorder, insetSurface: b.insetSurface,
            footerSurface: b.footerSurface, rowHover: t.opacity(ha), sidebarSelectedBg: t.opacity(sba), hairline: b.hairline, primaryInk: b.primaryInk, secondaryInk: b.secondaryInk,
            tertiaryInk: b.tertiaryInk, accent: t.color, accentOnFillInk: onFill, accentSoft: t.opacity(sa), meterTrack: b.meterTrack,
            okInk: b.okInk, okBg: b.okBg, okBar: b.okBar, warnInk: b.warnInk, warnBg: b.warnBg, warnBar: b.warnBar, critInk: b.critInk, critBg: b.critBg, critBar: b.critBar,
            neutralPillBg: b.neutralPillBg, neutralPillInk: b.neutralPillInk, heartAccent: b.heartAccent, clockTint: b.clockTint, skylineLevels: levels, skylineBarTint: barTint.color
        )
    }

    public static func estimatedWindowDuration(for label: String) -> TimeInterval {
        let l = label.lowercased()
        if l.contains("5h") { return 18_000 }
        if l.contains("24h") || l.contains("day") || l.contains("daily") { return 86_400 }
        if l.contains("month") || l.contains("30d") { return 2_592_000 }
        return 604_800
    }

    // MARK: - 9 Bit-Exact Calibrated Theme Palettes

    private static func makePal(
        _ mode: AppearanceThemeMode, _ dark: Bool,
        surf: (Color, Color, Color, Color, Color, Color, Color, Color, Color, Color, Color), // sidebar, div, card, elev, border, borderHov, tileBg, tileBdr, inset, footer, hairline
        ink: (Color, Color, Color), // primary, secondary, tertiary
        acc: (RGB, Color, Double, Double, Double), // rgb, onFill, softA, hoverA, sideA
        track: Color,
        ok: (Color, Color, Color), warn: (Color, Color, Color), crit: (Color, Color, Color),
        misc: (Color, Color, Color, Color), // pillBg, pillInk, heart, clock
        sky: [Color]
    ) -> TokenBarPalette {
        TokenBarPalette(
            isDark: dark, canvas: canvasRGBs[mode]!.color, sidebarSurface: surf.0, sidebarDivider: surf.1, cardSurface: surf.2, cardElevated: surf.3,
            cardBorder: surf.4, cardBorderHover: surf.5, iconTileBg: surf.6, iconTileBorder: surf.7, insetSurface: surf.8, footerSurface: surf.9,
            rowHover: acc.0.opacity(acc.3), sidebarSelectedBg: acc.0.opacity(acc.4), hairline: surf.10, primaryInk: ink.0, secondaryInk: ink.1, tertiaryInk: ink.2,
            accent: acc.0.color, accentOnFillInk: acc.1, accentSoft: acc.0.opacity(acc.2), meterTrack: track,
            okInk: ok.0, okBg: ok.1, okBar: ok.2, warnInk: warn.0, warnBg: warn.1, warnBar: warn.2, critInk: crit.0, critBg: crit.1, critBar: crit.2,
            neutralPillBg: misc.0, neutralPillInk: misc.1, heartAccent: misc.2, clockTint: misc.3,
            skylineLevels: [skylineBaseRGBs[mode]!.color] + sky, skylineBarTint: acc.0.color
        )
    }

    private static let basePalettes: [AppearanceThemeMode: TokenBarPalette] = [
        .light: makePal(.light, false,
            surf: (c(0.941,0.941,0.953), c(0.878,0.878,0.894), .white, c(0.976,0.976,0.984), .black.opacity(0.068), .black.opacity(0.155), c(0.949,0.949,0.961), .black.opacity(0.065), c(0.922,0.922,0.937), c(0.937,0.937,0.949), .black.opacity(0.08)),
            ink: (c(0.078,0.082,0.090), c(0.345,0.357,0.388), c(0.510,0.525,0.561)), acc: (appleBlueL, .white, 0.11, 0.055, 0.115), track: .black.opacity(0.085),
            ok: (c(0.114,0.478,0.310), c(0.910,0.961,0.933), c(0.141,0.541,0.357)), warn: (c(0.706,0.325,0.035), c(0.996,0.953,0.863), c(0.851,0.467,0.024)), crit: (c(0.769,0.169,0.216), c(0.992,0.925,0.933), c(0.863,0.208,0.271)),
            misc: (.black.opacity(0.055), c(0.345,0.357,0.388), c(0.898,0.282,0.396), c(0.722,0.525,0.086)),
            sky: [c(0.812,0.894,0.980), c(0.557,0.753,0.961), c(0.231,0.549,0.902), c(0.000,0.384,0.800)]),
        .dark: makePal(.dark, true,
            surf: (c(0.122,0.122,0.133), c(0.184,0.184,0.204), c(0.141,0.141,0.153), c(0.173,0.173,0.188), .white.opacity(0.09), .white.opacity(0.18), c(0.176,0.176,0.192), .white.opacity(0.08), c(0.176,0.176,0.196), c(0.118,0.118,0.129), c(0.192,0.192,0.212)),
            ink: (c(0.949,0.949,0.961), c(0.620,0.620,0.659), c(0.486,0.486,0.525)), acc: (appleBlueD, .white, 0.17, 0.085, 0.16), track: .white.opacity(0.105),
            ok: (c(0.290,0.792,0.533), c(0.290,0.792,0.533,0.15), c(0.255,0.745,0.494)), warn: (c(0.984,0.749,0.141), c(0.984,0.749,0.141,0.16), c(0.961,0.620,0.043)), crit: (c(0.973,0.443,0.443), c(0.973,0.443,0.443,0.17), c(0.937,0.267,0.267)),
            misc: (.white.opacity(0.09), c(0.733,0.733,0.769), c(0.984,0.443,0.522), c(0.890,0.737,0.333)),
            sky: [c(0.102,0.196,0.302), c(0.118,0.302,0.478), c(0.145,0.431,0.722), c(0.231,0.588,1.000)]),
        .solarizedLight: makePal(.solarizedLight, false,
            surf: (c(0.945,0.918,0.843), c(0.859,0.827,0.749), c(0.996,0.984,0.941), c(0.969,0.945,0.875), c(0.576,0.631,0.631,0.28), c(0.576,0.631,0.631,0.48), c(0.933,0.906,0.835), c(0.576,0.631,0.631,0.24), c(0.929,0.902,0.827), c(0.953,0.925,0.855), c(0.865,0.839,0.769)),
            ink: (c(0.027,0.212,0.259), c(0.345,0.431,0.459), c(0.482,0.549,0.557)), acc: (solBlueL, .white, 0.135, 0.075, 0.145), track: c(0.576,0.631,0.631,0.22),
            ok: (c(0.420,0.525,0.000), c(0.522,0.600,0.000,0.13), c(0.478,0.569,0.020)), warn: (c(0.710,0.450,0.000), c(0.710,0.537,0.000,0.14), c(0.796,0.294,0.086)), crit: (c(0.780,0.180,0.180), c(0.863,0.196,0.184,0.13), c(0.863,0.196,0.184)),
            misc: (c(0.576,0.631,0.631,0.16), c(0.345,0.431,0.459), c(0.827,0.212,0.510), c(0.710,0.537,0.000)),
            sky: [c(0.788,0.875,0.918), c(0.549,0.753,0.875), c(0.290,0.624,0.839), c(0.125,0.463,0.722)]),
        .solarizedDark: makePal(.solarizedDark, true,
            surf: (c(0.000,0.137,0.176), c(0.086,0.267,0.314), c(0.027,0.212,0.259), c(0.047,0.251,0.302), c(0.576,0.631,0.631,0.24), c(0.576,0.631,0.631,0.42), c(0.055,0.255,0.305), .white.opacity(0.08), c(0.055,0.255,0.305), c(0.000,0.145,0.184), c(0.086,0.267,0.314)),
            ink: (c(0.933,0.910,0.835), c(0.576,0.631,0.631), c(0.447,0.533,0.557)), acc: (solBlueD, .white, 0.19, 0.11, 0.19), track: .white.opacity(0.11),
            ok: (c(0.580,0.690,0.160), c(0.522,0.600,0.000,0.18), c(0.560,0.660,0.130)), warn: (c(0.875,0.710,0.280), c(0.710,0.537,0.000,0.22), c(0.830,0.590,0.120)), crit: (c(0.920,0.430,0.420), c(0.863,0.196,0.184,0.22), c(0.863,0.260,0.250)),
            misc: (.white.opacity(0.09), c(0.68,0.74,0.74), c(0.94,0.38,0.58), c(0.875,0.725,0.310)),
            sky: [c(0.067,0.302,0.388), c(0.102,0.404,0.541), c(0.141,0.514,0.710), c(0.220,0.639,0.922)]),
        .nordLight: makePal(.nordLight, false,
            surf: (c(0.898,0.914,0.941), c(0.824,0.851,0.898), c(0.969,0.976,0.988), c(0.898,0.914,0.941), c(0.298,0.337,0.416,0.13), c(0.298,0.337,0.416,0.25), c(0.898,0.914,0.941), c(0.298,0.337,0.416,0.10), c(0.882,0.902,0.937), c(0.898,0.914,0.941), c(0.298,0.337,0.416,0.11)),
            ink: (c(0.180,0.204,0.251), c(0.298,0.337,0.416), c(0.427,0.467,0.545)), acc: (nordL, .white, 0.14, 0.075, 0.145), track: c(0.298,0.337,0.416,0.12),
            ok: (c(0.310,0.478,0.282), c(0.639,0.745,0.549,0.22), c(0.369,0.549,0.333)), warn: (c(0.651,0.416,0.125), c(0.922,0.796,0.545,0.28), c(0.816,0.529,0.220)), crit: (c(0.690,0.259,0.302), c(0.749,0.380,0.416,0.16), c(0.749,0.380,0.416)),
            misc: (c(0.298,0.337,0.416,0.09), c(0.298,0.337,0.416), c(0.749,0.380,0.416), c(0.710,0.522,0.173)),
            sky: [c(0.773,0.839,0.910), c(0.580,0.706,0.831), c(0.400,0.565,0.737), c(0.271,0.420,0.588)]),
        .nordDark: makePal(.nordDark, true,
            surf: (c(0.153,0.173,0.212), c(0.243,0.275,0.337), c(0.231,0.259,0.322), c(0.263,0.298,0.369), c(0.847,0.871,0.914,0.12), c(0.847,0.871,0.914,0.24), c(0.263,0.298,0.369), .white.opacity(0.08), c(0.263,0.298,0.369), c(0.153,0.173,0.212), c(0.275,0.310,0.380)),
            ink: (c(0.925,0.937,0.957), c(0.729,0.765,0.831), c(0.561,0.608,0.690)), acc: (nordD, c(0.122,0.145,0.188), 0.16, 0.10, 0.16), track: .white.opacity(0.11),
            ok: (c(0.639,0.745,0.549), c(0.639,0.745,0.549,0.16), c(0.639,0.745,0.549)), warn: (c(0.922,0.796,0.545), c(0.922,0.796,0.545,0.16), c(0.816,0.529,0.439)), crit: (c(0.878,0.478,0.510), c(0.749,0.380,0.416,0.22), c(0.749,0.380,0.416)),
            misc: (.white.opacity(0.09), c(0.780,0.812,0.867), c(0.847,0.439,0.490), c(0.922,0.796,0.545)),
            sky: [c(0.231,0.333,0.408), c(0.290,0.447,0.537), c(0.396,0.596,0.690), c(0.533,0.753,0.816)]),
        .catppuccinLatte: makePal(.catppuccinLatte, false,
            surf: (c(0.902,0.914,0.937), c(0.800,0.816,0.855), c(0.980,0.984,0.992), c(0.902,0.914,0.937), c(0.298,0.310,0.412,0.11), c(0.298,0.310,0.412,0.22), c(0.902,0.914,0.937), c(0.298,0.310,0.412,0.09), c(0.863,0.878,0.910), c(0.902,0.914,0.937), c(0.298,0.310,0.412,0.10)),
            ink: (c(0.298,0.310,0.412), c(0.424,0.435,0.522), c(0.486,0.498,0.576)), acc: (catL, .white, 0.12, 0.06, 0.12), track: c(0.298,0.310,0.412,0.11),
            ok: (c(0.180,0.522,0.204), c(0.251,0.627,0.169,0.13), c(0.251,0.627,0.169)), warn: (c(0.769,0.435,0.063), c(0.875,0.557,0.114,0.15), c(0.875,0.557,0.114)), crit: (c(0.824,0.059,0.224), c(0.824,0.059,0.224,0.12), c(0.824,0.059,0.224)),
            misc: (c(0.298,0.310,0.412,0.08), c(0.424,0.435,0.522), c(0.902,0.271,0.325), c(0.875,0.557,0.114)),
            sky: [c(0.761,0.835,0.980), c(0.553,0.706,0.969), c(0.325,0.549,0.965), c(0.118,0.400,0.961)]),
        .catppuccinMocha: makePal(.catppuccinMocha, true,
            surf: (c(0.094,0.094,0.145), c(0.192,0.196,0.267), c(0.149,0.149,0.216), c(0.192,0.196,0.267), c(0.804,0.839,0.957,0.10), c(0.804,0.839,0.957,0.20), c(0.192,0.196,0.267), .white.opacity(0.08), c(0.192,0.196,0.267), c(0.094,0.094,0.145), c(0.212,0.216,0.294)),
            ink: (c(0.804,0.839,0.957), c(0.651,0.678,0.784), c(0.545,0.573,0.678)), acc: (catD, c(0.067,0.067,0.106), 0.16, 0.09, 0.16), track: .white.opacity(0.105),
            ok: (c(0.651,0.890,0.631), c(0.651,0.890,0.631,0.15), c(0.651,0.890,0.631)), warn: (c(0.976,0.886,0.686), c(0.976,0.886,0.686,0.16), c(0.980,0.702,0.529)), crit: (c(0.953,0.545,0.659), c(0.953,0.545,0.659,0.18), c(0.953,0.545,0.659)),
            misc: (.white.opacity(0.085), c(0.729,0.761,0.871), c(0.953,0.545,0.659), c(0.976,0.886,0.686)),
            sky: [c(0.180,0.247,0.388), c(0.255,0.365,0.580), c(0.384,0.525,0.792), c(0.537,0.706,0.980)]),
        .trueBlack: makePal(.trueBlack, true,
            surf: (c(0.031,0.031,0.035), c(0.145,0.145,0.161), c(0.075,0.075,0.082), c(0.110,0.110,0.122), .white.opacity(0.115), .white.opacity(0.22), c(0.114,0.114,0.125), .white.opacity(0.10), c(0.106,0.106,0.118), c(0.035,0.035,0.043), c(0.145,0.145,0.161)),
            ink: (.white, c(0.631,0.631,0.667), c(0.463,0.463,0.498)), acc: (appleBlueD, .white, 0.18, 0.10, 0.18), track: .white.opacity(0.12),
            ok: (c(0.290,0.820,0.545), c(0.290,0.820,0.545,0.16), c(0.255,0.765,0.506)), warn: (c(0.992,0.765,0.169), c(0.992,0.765,0.169,0.17), c(0.961,0.620,0.043)), crit: (c(0.980,0.451,0.451), c(0.980,0.451,0.451,0.19), c(0.937,0.267,0.267)),
            misc: (.white.opacity(0.10), c(0.753,0.753,0.788), c(0.984,0.443,0.522), c(0.910,0.757,0.349)),
            sky: [c(0.082,0.169,0.275), c(0.102,0.271,0.451), c(0.133,0.404,0.678), c(0.231,0.588,1.000)])
    ]

    // MARK: - Semantic Helpers

    public static func statusColors(for level: QuotaHealthLevel, palette: TokenBarPalette) -> (ink: Color, bg: Color, bar: Color) {
        switch level {
        case .ok: return (palette.okInk, palette.okBg, palette.okBar)
        case .warning: return (palette.warnInk, palette.warnBg, palette.warnBar)
        case .critical, .exhausted: return (palette.critInk, palette.critBg, palette.critBar)
        case .unknown: return (palette.secondaryInk, palette.neutralPillBg, palette.tertiaryInk)
        }
    }

    public static func providerAccent(_ p: ProviderID) -> Color {
        switch p { case .claude: return c(0.851,0.467,0.341); case .codex: return c(0.086,0.580,0.471); case .antigravity: return c(0.259,0.522,0.957) }
    }

    private static let keyAccents: [String: Color] = [
        "grok": c(0.42,0.50,0.62), "mistral": c(0.86,0.52,0.18), "deepseek": c(0.30,0.42,0.96), "zcode": c(0.23,0.40,0.96), "zhipu": c(0.23,0.40,0.96),
        "zai": c(0.38,0.46,0.62), "kimi-code": c(0.16,0.56,0.72), "moonshot": c(0.16,0.56,0.72), "kimi": c(0.16,0.56,0.72), "minimax": c(0.91,0.30,0.37),
        "volcengine": c(0.11,0.48,0.96), "tencent-cloud": c(0.00,0.55,0.96), "stepfun": c(0.34,0.48,0.68), "siliconflow": c(0.42,0.36,0.90),
        "ollama-cloud": c(0.14,0.58,0.46), "opencode-go": c(0.14,0.58,0.46), "cline": c(0.14,0.58,0.46), "commandcode": c(0.14,0.58,0.46),
        "copilot": c(0.38,0.45,0.88), "aihubmix": c(0.39,0.40,0.94), "new-api": c(0.06,0.65,0.91), "sub2api": c(0.06,0.72,0.51),
        "openrouter": c(0.14,0.46,0.78), "openai-billing": c(0.14,0.46,0.78)
    ]
    public static func appKeyAccent(_ appKey: String) -> Color {
        let k = appKey.lowercased(); return ProviderID(rawValue: k).map(providerAccent) ?? keyAccents[k] ?? appleBlueL.color
    }
    public static func cardProgressFill(slug: String, level: QuotaHealthLevel, palette: TokenBarPalette) -> Color {
        (level >= .critical ? palette.critBar : (level == .warning ? palette.warnBar : appKeyAccent(slug))).opacity(palette.isDark ? 0.17 : 0.11)
    }
    public static let activeAccountDot = c(0.133, 0.773, 0.369)

    private static let displayNames: [String: String] = [
        "claude": "Claude", "codex": "Codex", "antigravity": "Antigravity", "zcode": "ZCode", "zhipu": "Zhipu GLM", "zai": "Z.ai",
        "kimi-code": "Kimi Code", "moonshot": "Kimi", "kimi": "Kimi", "minimax": "MiniMax", "volcengine": "Volcengine Ark",
        "tencent-cloud": "Tencent Cloud", "stepfun": "StepFun", "siliconflow": "SiliconFlow", "ollama-cloud": "Ollama Cloud",
        "opencode-go": "OpenCode Go", "cline": "ClinePass", "commandcode": "Command Code", "aihubmix": "AiHubMix", "new-api": "New-API",
        "sub2api": "Sub2API", "openai-billing": "OpenAI Billing", "deepseek": "DeepSeek", "openrouter": "OpenRouter",
        "grok": "Grok", "copilot": "Copilot", "cursor": "Cursor", "mistral": "Mistral"
    ]
    public static func appDisplayName(_ appKey: String) -> String { displayNames[appKey.lowercased()] ?? appKey.capitalized }
}

// MARK: - SF Symbols Functional Icon Layer & Card Modifier

public enum TokenBarIconKind: String, Sendable {
    case quotas, usage, relay, appWindow, floatPanel, refresh, eye, eyeOff, sun, moon
    case settings, more, power, heart, general, providers, appearance, menuBar, info, search, plus, trash, copy
}
public enum TokenBarIconTone: Sendable { case accent, muted, rose, alert }

public struct TokenBarIcon: View {
    public let kind: TokenBarIconKind; public let palette: TokenBarPalette; public var tone: TokenBarIconTone = .accent; public var size: CGFloat = 16
    public init(_ kind: TokenBarIconKind, palette: TokenBarPalette, tone: TokenBarIconTone = .accent, size: CGFloat = 16) {
        self.kind = kind; self.palette = palette; self.tone = tone; self.size = size
    }
    private static let symbols: [TokenBarIconKind: String] = [
        .quotas: "gauge.with.dots.needle.67percent", .usage: "chart.xyaxis.line", .relay: "arrow.left.arrow.right",
        .appWindow: "macwindow", .refresh: "arrow.2.circlepath", .eye: "eye", .eyeOff: "eye.slash", .sun: "sun.max",
        .moon: "moon", .settings: "gearshape", .more: "ellipsis", .power: "power", .general: "slider.horizontal.3",
        .providers: "square.grid.2x2", .appearance: "circle.lefthalf.filled", .menuBar: "menubar.rectangle",
        .info: "info.circle", .search: "magnifyingglass", .plus: "plus", .trash: "trash", .copy: "doc.on.doc"
    ]
    public var body: some View {
        let name = kind == .floatPanel ? (tone == .accent ? "pip.fill" : "pip") : (kind == .heart ? (tone == .rose ? "heart.fill" : "heart") : (Self.symbols[kind] ?? "circle"))
        let tint: Color = switch tone { case .accent: palette.accent; case .muted: palette.secondaryInk; case .rose: palette.heartAccent; case .alert: palette.critInk }
        Image(systemName: name).font(.system(size: max(10, size * 0.82), weight: (tone == .accent || tone == .rose) ? .medium : .regular))
            .symbolRenderingMode(.monochrome).foregroundStyle(tint).frame(width: size, height: size).accessibilityHidden(true)
    }
}

extension View {
    func odoCard(palette: TokenBarPalette, hovered: Bool = false, radius: CGFloat = UILayoutMetrics.cardRadius) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(palette.cardSurface))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(hovered ? palette.cardBorderHover : palette.cardBorder, lineWidth: 1))
    }
}

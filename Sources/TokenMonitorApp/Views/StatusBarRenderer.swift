// INPUT: AppPreferences, [ProviderID: ProviderQuotaSnapshot], ExternalProviderSnapshot array, TokenLedgerSnapshot, and optional NSAppearance.
// OUTPUT: Headless-safe, horizontally centered Retina NSImage for NSStatusItem across all 5 styles and light/dark macOS menu bars.
// POS: Menu bar status item renderer in Sources/TokenMonitorApp/Views/StatusBarRenderer.swift.

import AppKit
import TokenMonitorCore

public enum StatusBarRenderer {
    private static func safeAppearance(_ appearance: NSAppearance?) -> NSAppearance {
        appearance ?? (NSApp != nil ? NSApp.effectiveAppearance : nil) ?? NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
    }

    private struct PinnedBarItem {
        let badge: String
        let usedPercent, remainingPercent: Double?
        let fallbackValue: String?
        let level: QuotaHealthLevel
        let brandColor: NSColor

        func displayText(mode: QuotaMetricMode) -> String {
            if level == .exhausted && (usedPercent != nil || fallbackValue == nil) { return mode == .remaining ? "0%" : "100%" }
            if let pct = (mode == .remaining ? remainingPercent : usedPercent) { return "\(Int(pct.rounded()))%" }
            return (fallbackValue?.isEmpty == false) ? fallbackValue! : "—"
        }

        func barFraction(mode: QuotaMetricMode) -> CGFloat {
            if level == .exhausted { return mode == .remaining ? 0.06 : 1.0 }
            if let pct = (mode == .remaining ? remainingPercent : usedPercent) { return CGFloat(max(0.06, min(1.0, pct / 100.0))) }
            return fallbackValue != nil ? 0.85 : 0.08
        }

        func isTighter(than other: PinnedBarItem) -> Bool {
            level != other.level ? level > other.level : (usedPercent ?? -1) > (other.usedPercent ?? -1)
        }
    }

    public static func renderStatusImage(
        preferences: AppPreferences, quotas: [ProviderID: ProviderQuotaSnapshot],
        extraProviders: [ExternalProviderSnapshot] = [], ledger: TokenLedgerSnapshot, appearance: NSAppearance? = nil
    ) -> NSImage {
        let items = buildPinnedItems(preferences: preferences, quotas: quotas, extraProviders: extraProviders)
        let ap = safeAppearance(appearance)
        let isDark = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if items.isEmpty && preferences.menuBarStyle != .todayTokens {
            return renderMinimalGlyph(alertLevel: .unknown, template: true, appearance: ap, isDarkBar: isDark)
        }
        switch preferences.menuBarStyle {
        case .twoLinePills: return renderTwoLinePills(items: items, prefs: preferences, appearance: ap, isDark: isDark)
        case .miniBars: return renderMiniBars(items: items, prefs: preferences, appearance: ap, isDark: isDark)
        case .singleBottleneck:
            let t = items.max { $1.isTighter(than: $0) }
            return renderPlainText(text: t.map { "\($0.badge) \($0.displayText(mode: preferences.quotaMetricMode))" } ?? "AI —", level: t?.level ?? .ok, template: preferences.useSystemMenuBarTextColor, appearance: ap, isDark: isDark)
        case .todayTokens:
            let today = ledger.summary(for: .today, cloudOnly: preferences.cloudModelsOnly).total
            return renderPlainText(text: "\(L10n.formatCompactTokens(today.totalTokens, lang: preferences.language)) · \(L10n.formatCost(today.estimatedCostUSD, currency: preferences.displayCurrency))", level: .ok, template: true, appearance: ap, isDark: isDark)
        case .iconOnly:
            let hi = items.map(\.level).max() ?? .unknown
            return renderMinimalGlyph(alertLevel: hi, template: hi < .critical || preferences.useSystemMenuBarTextColor, appearance: ap, isDarkBar: isDark)
        }
    }

    private static func buildPinnedItems(preferences: AppPreferences, quotas: [ProviderID: ProviderQuotaSnapshot], extraProviders: [ExternalProviderSnapshot]) -> [PinnedBarItem] {
        var items: [PinnedBarItem] = []
        let hidden = Set(preferences.hiddenNativeProviders)
        for p in preferences.pinnedProviders where !hidden.contains(p) {
            let s = quotas[p]
            if preferences.showOnlyActiveProviders && s?.hasActiveUsage != true { continue }
            let w = s?.effectiveWindow
            items.append(PinnedBarItem(badge: p.shortBadge, usedPercent: w?.usedPercent, remainingPercent: w?.remainingPercent, fallbackValue: nil, level: w?.level ?? s?.effectiveLevel ?? .unknown, brandColor: nsBrandColor(p)))
        }
        let disabled = Set(preferences.disabledExtraProviderIDs.map { $0.lowercased() })
        for extID in preferences.pinnedExtraProviderIDs where !disabled.contains(extID.lowercased()) {
            guard let s = extraProviders.first(where: { $0.id.caseInsensitiveCompare(extID) == .orderedSame || $0.providerKey.caseInsensitiveCompare(extID) == .orderedSame }),
                  !disabled.contains(s.id.lowercased()), !disabled.contains(s.providerKey.lowercased()),
                  (!preferences.showOnlyActiveProviders || s.hasActiveUsage || s.kind != .magpieSync || s.errorMessage != nil || s.effectiveLevel == .exhausted) else { continue }
            let qm = s.metrics.filter { $0.kind != .balance }
            let nonAside = qm.filter { !$0.isAside }
            let pool = nonAside.isEmpty ? qm : nonAside
            let q = pool.max { $0.level != $1.level ? $0.level < $1.level : ($0.usedPercent ?? -1) < ($1.usedPercent ?? -1) }
            let cleaned = s.shortBadge.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let badge = !cleaned.isEmpty ? String(cleaned.prefix(4)) : {
                let f = String(String.UnicodeScalarView(s.displayName.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).prefix(3))
                return f.isEmpty ? "API" : f
            }()
            items.append(PinnedBarItem(badge: badge, usedPercent: q?.usedPercent, remainingPercent: q?.remainingPercent, fallbackValue: s.metrics.first(where: { $0.kind == .balance })?.formattedValue, level: s.effectiveLevel, brandColor: nsExternalBrandColor(slug: s.providerKey)))
        }
        return items
    }

    private static func renderTwoLinePills(items: [PinnedBarItem], prefs: AppPreferences, appearance: NSAppearance, isDark: Bool) -> NSImage {
        let topFont = NSFont.monospacedSystemFont(ofSize: 7.5, weight: .bold)
        let botFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let colSpacing: CGFloat = 7.5, sidePad: CGFloat = 2.0
        let cols = items.map { item -> (String, String, QuotaHealthLevel, CGFloat, CGFloat, CGFloat) in
            let bot = item.displayText(mode: prefs.quotaMetricMode)
            let tw = (item.badge as NSString).size(withAttributes: [.font: topFont]).width
            let bw = (bot as NSString).size(withAttributes: [.font: botFont]).width
            return (item.badge, bot, item.level, tw, bw, ceil(max(tw, bw) + 2.0))
        }
        let totalW = ceil(cols.reduce(0) { $0 + $1.5 } + CGFloat(max(0, cols.count - 1)) * colSpacing + sidePad * 2)
        let img = NSImage(size: NSSize(width: totalW, height: 22), flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                var x = sidePad
                let topCol = NSColor.labelColor.withAlphaComponent(isDark ? 0.74 : 0.80)
                for c in cols {
                    (c.0 as NSString).draw(at: NSPoint(x: x + floor((c.5 - c.3) / 2), y: 11.8), withAttributes: [.font: topFont, .foregroundColor: topCol])
                    let valCol = prefs.useSystemMenuBarTextColor ? NSColor.labelColor : healthTextColor(c.2, isDark: isDark)
                    (c.1 as NSString).draw(at: NSPoint(x: x + floor((c.5 - c.4) / 2), y: 1.0), withAttributes: [.font: botFont, .foregroundColor: valCol])
                    x += c.5 + colSpacing
                }
            }
            return true
        }
        img.isTemplate = prefs.useSystemMenuBarTextColor
        return img
    }

    private static func renderMiniBars(items: [PinnedBarItem], prefs: AppPreferences, appearance: NSAppearance, isDark: Bool) -> NSImage {
        let barW: CGFloat = 22, barH: CGFloat = 3, gap: CGFloat = 2.4
        let shown = Array(items.prefix(3))
        let tightest = shown.max { $1.isTighter(than: $0) }
        let label = tightest?.displayText(mode: prefs.quotaMetricMode) ?? "—"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let totalW = ceil(barW + 5.5 + ceil((label as NSString).size(withAttributes: [.font: font]).width) + 2)
        let img = NSImage(size: NSSize(width: totalW, height: 22), flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                let count = min(3, items.count)
                var topY = (22 + CGFloat(count) * barH + CGFloat(max(0, count - 1)) * gap) / 2 - barH
                for item in items.prefix(3) {
                    NSColor.labelColor.withAlphaComponent(isDark ? 0.18 : 0.22).setFill()
                    NSBezierPath(roundedRect: NSRect(x: 1, y: topY, width: barW, height: barH), xRadius: 1.5, yRadius: 1.5).fill()
                    let fill: NSColor = prefs.useSystemMenuBarTextColor ? .labelColor : (item.level == .ok ? item.brandColor : (item.level == .unknown ? NSColor.labelColor.withAlphaComponent(0.28) : healthTextColor(item.level, isDark: isDark)))
                    fill.setFill()
                    NSBezierPath(roundedRect: NSRect(x: 1, y: topY, width: barW * item.barFraction(mode: prefs.quotaMetricMode), height: barH), xRadius: 1.5, yRadius: 1.5).fill()
                    topY -= (barH + gap)
                }
                let tc = prefs.useSystemMenuBarTextColor ? NSColor.labelColor : healthTextColor(tightest?.level ?? .ok, isDark: isDark)
                (label as NSString).draw(at: NSPoint(x: barW + 5.5, y: 4), withAttributes: [.font: font, .foregroundColor: tc])
            }
            return true
        }
        img.isTemplate = prefs.useSystemMenuBarTextColor
        return img
    }

    private static func renderPlainText(text: String, level: QuotaHealthLevel, template: Bool, appearance: NSAppearance, isDark: Bool) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let tw = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let img = NSImage(size: NSSize(width: tw + 4, height: 22), flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                (text as NSString).draw(at: NSPoint(x: 2, y: 3.8), withAttributes: [.font: font, .foregroundColor: template ? NSColor.labelColor : healthTextColor(level, isDark: isDark)])
            }
            return true
        }
        img.isTemplate = template; return img
    }

    private static func renderMinimalGlyph(alertLevel: QuotaHealthLevel, template: Bool, appearance: NSAppearance, isDarkBar: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 22), flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                (template ? NSColor.labelColor : healthTextColor(alertLevel, isDark: isDarkBar)).setFill()
                var y: CGFloat = 13.8
                for w in [11.5, 8.0, 10.0] as [CGFloat] {
                    NSBezierPath(roundedRect: NSRect(x: 2.25, y: y, width: w, height: 2.3), xRadius: 1.15, yRadius: 1.15).fill()
                    y -= 4.2
                }
            }
            return true
        }
        img.isTemplate = template; return img
    }

    private static func healthTextColor(_ level: QuotaHealthLevel, isDark: Bool) -> NSColor {
        switch level {
        case .exhausted, .critical: return isDark ? NSColor(srgbRed: 1, green: 0.42, blue: 0.40, alpha: 1) : NSColor(srgbRed: 0.68, green: 0.08, blue: 0.12, alpha: 1)
        case .warning: return isDark ? NSColor(srgbRed: 1, green: 0.72, blue: 0.24, alpha: 1) : NSColor(srgbRed: 0.58, green: 0.26, blue: 0, alpha: 1)
        case .ok: return isDark ? NSColor(srgbRed: 0.28, green: 0.86, blue: 0.65, alpha: 1) : NSColor(srgbRed: 0.08, green: 0.42, blue: 0.33, alpha: 1)
        case .unknown: return NSColor.labelColor.withAlphaComponent(0.55)
        }
    }

    private static func nsBrandColor(_ provider: ProviderID) -> NSColor {
        switch provider {
        case .claude: return NSColor(srgbRed: 0.85, green: 0.46, blue: 0.34, alpha: 1)
        case .codex: return NSColor(srgbRed: 0.08, green: 0.60, blue: 0.48, alpha: 1)
        case .antigravity: return NSColor(srgbRed: 0.24, green: 0.52, blue: 0.96, alpha: 1)
        }
    }

    private static func nsExternalBrandColor(slug: String) -> NSColor {
        let s = slug.lowercased()
        if s.contains("zcode") || s.contains("glm") || s.contains("deepseek") { return NSColor(srgbRed: 0.24, green: 0.50, blue: 0.96, alpha: 1) }
        if s.contains("mistral") { return NSColor(srgbRed: 0.95, green: 0.48, blue: 0.16, alpha: 1) }
        if s.contains("grok") || s.contains("xai") { return NSColor(srgbRed: 0.35, green: 0.40, blue: 0.46, alpha: 1) }
        return NSColor(srgbRed: 0.00, green: 0.44, blue: 0.89, alpha: 1)
    }
}

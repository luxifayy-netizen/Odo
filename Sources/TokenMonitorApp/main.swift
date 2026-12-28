// INPUT: CommandLine arguments (--selftest, --snapshot-dir <dir>), AppKit NSApplication runtime, and MonitorStore.
// OUTPUT: Launches Odo as a native LSUIElement menu bar app, exports 2x Retina share-card screenshots (PopoverScreenshotExporter), and runs headless diagnostics/24-snapshot verification.
// POS: Application entry point & offscreen PNG exporter in Sources/TokenMonitorApp/main.swift.

import AppKit
import SwiftUI
import Foundation
import TokenMonitorCore

@MainActor
enum OffscreenPNGRenderer {
    static func renderPNGData<V: View>(view: V, width: CGFloat, fixedHeight: CGFloat? = nil, maxAutoHeight: CGFloat = 640, settleRunLoop: Bool = true, appearance: AppearanceThemeMode) -> Data? {
        let hosting = NSHostingView(rootView: view)
        let resolvedAp = ThemeTokens.appKitAppearance(for: appearance) ?? (NSApp?.effectiveAppearance) ?? NSAppearance(named: .aqua)
        hosting.appearance = resolvedAp

        let initialH: CGFloat
        if let fixedHeight {
            initialH = fixedHeight
        } else {
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: 1400)
            hosting.layoutSubtreeIfNeeded()
            initialH = max(120, min(max(900, maxAutoHeight), ceil(hosting.fittingSize.height)))
        }

        let size = NSSize(width: width, height: initialH)
        let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = resolvedAp; win.backgroundColor = ThemeTokens.nsCanvasColor(for: appearance)
        win.isOpaque = true; win.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size); hosting.layoutSubtreeIfNeeded()
        if settleRunLoop {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
            if fixedHeight == nil {
                let settled = NSSize(width: width, height: max(140, min(maxAutoHeight, ceil(hosting.fittingSize.height))))
                win.setContentSize(settled); hosting.frame = NSRect(origin: .zero, size: settled); hosting.layoutSubtreeIfNeeded()
            }
        }
        win.displayIfNeeded()

        let finalSize = hosting.bounds.size
        let pw = Int(finalSize.width * 2), ph = Int(finalSize.height * 2)
        guard pw > 0, ph > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            win.orderOut(nil); return nil
        }
        rep.size = finalSize
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            resolvedAp?.performAsCurrentDrawingAppearance { hosting.cacheDisplay(in: hosting.bounds, to: rep) }
        }
        NSGraphicsContext.restoreGraphicsState()
        win.orderOut(nil)
        return rep.representation(using: .png, properties: [:])
    }
}

@MainActor
enum PopoverScreenshotExporter {
    static func copyToClipboard(from store: MonitorStore) {
        let mode = store.preferences.appearance, isDark = ThemeTokens.resolveIsDark(mode: mode)
        let pal = ThemeTokens.palette(for: mode, accent: store.preferences.accentColor, systemScheme: isDark ? .dark : .light)
        let ephemeral = MonitorStore(ephemeralPreferences: store.preferences, quotas: store.quotas, extraProviders: store.extraProviders, ledger: store.ledger, relay: store.relay, lastUpdatedAt: store.lastUpdatedAt)
        ephemeral.selectedPanelModule = store.selectedPanelModule; ephemeral.selectedTokenRange = store.selectedTokenRange
        if let rec = store.relay.smartRecommendation, store.activeSmartRecommendation == nil { ephemeral.dismissSmartRecommendation(rec) }
        let pad: CGFloat = 18
        let shareView = PopoverRootView(store: ephemeral, isShareSnapshot: true)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(pal.cardBorder, lineWidth: 1))
            .shadow(color: Color.black.opacity(isDark ? 0.42 : 0.12), radius: 14, y: 6)
            .padding(pad)
            .background(ThemeTokens.shareCardBackdropColor(for: mode, systemScheme: isDark ? .dark : .light))
            .environment(\.colorScheme, isDark ? .dark : .light)

        guard let png = OffscreenPNGRenderer.renderPNGData(view: shareView, width: UILayoutMetrics.popoverWidth + pad * 2, maxAutoHeight: 1200, settleRunLoop: false, appearance: mode) else {
            store.showNotice(isError: true, text: L10n.tr("Could not render screenshot", "生成分享截图失败", lang: store.lang)); return
        }
        let pb = NSPasteboard.general; pb.clearContents(); pb.setData(png, forType: .png)
        if let tiff = NSImage(data: png)?.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
        store.showNotice(isError: false, text: L10n.tr("Copied screenshot to clipboard", "已复制截图到剪贴板", lang: store.lang))
    }
}

// MARK: - Headless --snapshot-dir Exporter (24 Regression Snapshots)

if let snapIdx = CommandLine.arguments.firstIndex(of: "--snapshot-dir"), snapIdx + 1 < CommandLine.arguments.count {
    let outDir = URL(fileURLWithPath: CommandLine.arguments[snapIdx + 1], isDirectory: true)
    NSApplication.shared.setActivationPolicy(.prohibited)

    Task { @MainActor in
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let quotaActor = QuotaMonitorActor(), ledgerActor = TokenLedgerActor(), ccxActor = CcxBridgeActor()
        var base = AppPreferences.default
        base.language = .chinese; base.showOnlyActiveProviders = true; base.syncMagpieQuotas = true; base.pinnedProviders = [.antigravity]
        base.panelLayoutMode = .stacked; base.showSessionsSection = false

        let quotas = await quotaActor.cachedSnapshots()
        let extra = await quotaActor.cachedExtraProviders()
        let ledger = await ledgerActor.refresh(forceRescanDirs: false)
        let relay = await ccxActor.refresh(quotas: quotas, force: false)

        @MainActor func makeStore(appearance: AppearanceThemeMode = .light, accent: AccentColorPreference = .theme, lang: AppLanguage = .chinese, layout: PanelLayoutMode = .stacked, showSessions: Bool = false, relayMode: RelayViewMode = .byProject, module: PanelModule = .quotas, dashRange: TokenTimeRange = .today, relayOverride: CcxRelaySnapshot? = nil, extraOverride: [ExternalProviderSnapshot]? = nil, hiddenNative: [ProviderID] = [], disabledExtra: [String] = []) -> MonitorStore {
            var p = base; p.appearance = appearance; p.accentColor = accent; p.language = lang; p.panelLayoutMode = layout
            p.showSessionsSection = showSessions; p.relayViewMode = relayMode; p.hiddenNativeProviders = hiddenNative; p.disabledExtraProviderIDs = disabledExtra
            let s = MonitorStore(ephemeralPreferences: p, quotas: quotas, extraProviders: extraOverride ?? extra, ledger: ledger, relay: relayOverride ?? relay)
            s.selectedPanelModule = module; s.selectedDashboardRange = dashRange; return s
        }
        var renderedCount = 0
        @MainActor func snap<V: View>(_ name: String, width: CGFloat, height: CGFloat? = nil, appearance: AppearanceThemeMode, _ view: V) {
            if let png = OffscreenPNGRenderer.renderPNGData(view: view, width: width, fixedHeight: height, appearance: appearance) {
                try? png.write(to: outDir.appendingPathComponent(name))
                renderedCount += 1
            }
        }

        let pw = UILayoutMetrics.popoverWidth, mw = UILayoutMetrics.mainWindowDefaultSize, mMin = UILayoutMetrics.mainWindowMinSize, sw = UILayoutMetrics.settingsWindowSize
        let sLight = makeStore(appearance: .light), sDark = makeStore(appearance: .dark)
        let lightPal = ThemeTokens.palette(for: .light, accent: base.accentColor, systemScheme: .light)
        let darkPal = ThemeTokens.palette(for: .dark, accent: base.accentColor, systemScheme: .dark)

        // 1–3d: Popover Stacked & Tabbed (Quotas / Usage / Relay / Timeline)
        snap("01_popover_stacked_light.png", width: pw, appearance: .light, PopoverRootView(store: sLight))
        snap("02_popover_stacked_dark.png", width: pw, appearance: .dark, PopoverRootView(store: sDark))
        snap("02b_popover_tabbed_quotas_dark.png", width: pw, appearance: .dark, PopoverRootView(store: makeStore(appearance: .dark, layout: .tabbed, showSessions: true, module: .quotas)))
        snap("02c_popover_tabbed_quotas_light.png", width: pw, appearance: .light, PopoverRootView(store: makeStore(appearance: .light, layout: .tabbed, showSessions: true, module: .quotas)))
        snap("03_popover_tabbed_usage_light.png", width: pw, appearance: .light, PopoverRootView(store: makeStore(appearance: .light, layout: .tabbed, showSessions: true, module: .tokens)))
        snap("03a_popover_tabbed_usage_dark.png", width: pw, appearance: .dark, PopoverRootView(store: makeStore(appearance: .dark, layout: .tabbed, showSessions: true, module: .tokens)))
        snap("03b_popover_tabbed_relay_light.png", width: pw, appearance: .light, PopoverRootView(store: makeStore(appearance: .light, layout: .tabbed, showSessions: true, module: .sessions)))
        snap("03c_popover_tabbed_relay_dark.png", width: pw, appearance: .dark, PopoverRootView(store: makeStore(appearance: .dark, layout: .tabbed, showSessions: true, module: .sessions)))
        snap("03d_popover_tabbed_relay_timeline_dark.png", width: pw, appearance: .dark, PopoverRootView(store: makeStore(appearance: .dark, layout: .tabbed, showSessions: true, relayMode: .byTimeline, module: .sessions)))

        // 4–7: Main Window (Usage / Quotas Light+Dark / Sessions)
        snap("04_main_usage_light.png", width: mw.width, height: mw.height, appearance: .light, MainWindowView(store: sLight, initialTab: .usage))
        snap("05_main_quotas_light.png", width: mw.width, height: mw.height, appearance: .light, MainWindowView(store: sLight, initialTab: .quotas))
        snap("06_main_quotas_dark.png", width: mw.width, height: mw.height, appearance: .dark, MainWindowView(store: sDark, initialTab: .quotas))
        snap("07_main_sessions_light.png", width: mw.width, height: mw.height, appearance: .light, MainWindowView(store: sLight, initialTab: .sessions))

        // 8–9: Settings Window
        snap("08_settings_appearance_light.png", width: sw.width, height: sw.height, appearance: .light, ClockerSettingsView(store: sLight, initialTab: .appearance))
        snap("08b_settings_appearance_dark.png", width: sw.width, height: sw.height, appearance: .dark, ClockerSettingsView(store: sDark, initialTab: .appearance))
        snap("09_settings_general_dark.png", width: sw.width, height: sw.height, appearance: .dark, ClockerSettingsView(store: sDark, initialTab: .general))

        // 10–12: Add Provider Sheets
        snap("10_add_provider_catalog_light.png", width: 648, height: 604, appearance: .light, AddProviderSheet(store: sLight, palette: lightPal, editingConfig: nil, onDismiss: {}))
        snap("11_add_provider_catalog_dark.png", width: 648, height: 604, appearance: .dark, AddProviderSheet(store: sDark, palette: darkPal, editingConfig: nil, onDismiss: {}))
        snap("12_add_provider_config_dark.png", width: 648, height: 604, appearance: .dark, AddProviderSheet(store: sDark, palette: darkPal, editingConfig: nil, initialKind: .volcengine, onDismiss: {}))

        // 13–17: Edge Cases, All-Time Spline & Expanded Quota Card
        snap("13_main_usage_dark.png", width: mw.width, height: mw.height, appearance: .dark, MainWindowView(store: sDark, initialTab: .usage))
        snap("14_main_quotas_en_800_light.png", width: mMin.width, height: mMin.height, appearance: .light, MainWindowView(store: makeStore(appearance: .light, lang: .english), initialTab: .quotas))
        let rec = relay.smartRecommendation ?? SmartRelayRecommendation(fromApp: "claude", toApp: "codex", sessionId: "sample-session", sessionTitle: "Refactor menu bar quota polling & add 21 providers", cwd: "/Users/dev/odo", reasonLevel: .critical, fromUsedPercent: 95, toRemainingPercent: 92)
        let relayWithRec = CcxRelaySnapshot(isInstalled: relay.isInstalled, binaryPath: relay.binaryPath, version: relay.version, availableApps: relay.availableApps, projects: relay.projects, standaloneAutostartEnabled: relay.standaloneAutostartEnabled, pendingHistoryRepairs: relay.pendingHistoryRepairs, smartRecommendation: rec, lastError: relay.lastError, updatedAt: relay.updatedAt)
        snap("15_main_sessions_en_800_dark_rec.png", width: mMin.width, height: mMin.height, appearance: .dark, MainWindowView(store: makeStore(appearance: .dark, lang: .english, relayOverride: relayWithRec), initialTab: .sessions))
        snap("16_main_usage_alltime_light.png", width: mw.width, height: mw.height, appearance: .light, MainWindowView(store: makeStore(appearance: .light, dashRange: .allTime), initialTab: .usage))
        snap("17_main_quotas_expanded_light.png", width: mw.width, height: mw.height, appearance: .light, MainWindowView(store: sLight, initialTab: .quotas, initialExpandedQuotaID: "native:antigravity"))

        // 18–21: Themes & Graphite Accent
        snap("18_main_usage_nord_dark.png", width: mw.width, height: mw.height, appearance: .nordDark, MainWindowView(store: makeStore(appearance: .nordDark), initialTab: .usage))
        snap("19_popover_catppuccin_mocha.png", width: pw, appearance: .catppuccinMocha, PopoverRootView(store: makeStore(appearance: .catppuccinMocha)))
        snap("20_popover_true_black.png", width: pw, appearance: .trueBlack, PopoverRootView(store: makeStore(appearance: .trueBlack)))
        snap("21_main_usage_dark_graphite.png", width: mw.width, height: mw.height, appearance: .dark, MainWindowView(store: makeStore(appearance: .dark, accent: .graphite), initialTab: .usage))

        // 22–23: Collapsible Hidden Providers Section
        let allDiscovered = await quotaActor.allDiscoveredExtraProviders()
        let hiddenStore = makeStore(appearance: .light, accent: .graphite, extraOverride: allDiscovered, hiddenNative: [.claude], disabledExtra: [allDiscovered.first?.id ?? "deepseek/user@example.com"])
        snap("22_main_quotas_hidden_collapsed_light.png", width: mw.width, height: mw.height, appearance: .light, MainWindowView(store: hiddenStore, initialTab: .quotas, initialExpandHiddenProviders: false))
        snap("23_main_quotas_hidden_expanded_light.png", width: mw.width, height: mw.height, appearance: .light, MainWindowView(store: hiddenStore, initialTab: .quotas, initialExpandHiddenProviders: true))

        print("✓ Rendered \(renderedCount) UI snapshots to \(outDir.path)")
        fflush(stdout); exit(0)
    }
    RunLoop.main.run()
}

// MARK: - Headless --selftest Diagnostics

if CommandLine.arguments.contains("--selftest") {
    Task { @MainActor in
        let quotaActor = QuotaMonitorActor(), ledgerActor = TokenLedgerActor(), ccxActor = CcxBridgeActor()
        async let qTask = quotaActor.refresh(forceSlowCLI: false)
        async let lTask = ledgerActor.refresh()
        let (quotas, ledger) = await (qTask, lTask)
        let relay = await ccxActor.refresh(quotas: quotas, force: false)

        let renderedSizes = Dictionary(uniqueKeysWithValues: MenuBarDisplayStyle.allCases.map { style -> (String, String) in
            var p = AppPreferences.default; p.menuBarStyle = style
            let img = StatusBarRenderer.renderStatusImage(preferences: p, quotas: quotas, ledger: ledger)
            return (style.rawValue, "\(Int(img.size.width))x\(Int(img.size.height))")
        })
        let tC = ledger.summary(for: .today, cloudOnly: true).total, sC = ledger.summary(for: .sevenDays, cloudOnly: true).total
        let mC = ledger.summary(for: .thirtyDays, cloudOnly: true).total, tA = ledger.summary(for: .today, cloudOnly: false).total
        let mA = ledger.summary(for: .thirtyDays, cloudOnly: false).total
        let report: [String: Any] = [
            "ok": true, "scannedSessions": ledger.scannedSessionCount,
            "todayCloudTokens": tC.totalTokens, "todayAllTokens": tA.totalTokens, "todayCostUSD": (tC.estimatedCostUSD * 1000).rounded() / 1000,
            "sevenDayCloudTokens": sC.totalTokens, "sevenDayCostUSD": (sC.estimatedCostUSD * 1000).rounded() / 1000,
            "thirtyDayCloudTokens": mC.totalTokens, "thirtyDayAllTokens": mA.totalTokens, "thirtyDayCostUSD": (mC.estimatedCostUSD * 1000).rounded() / 1000,
            "quotas": Dictionary(uniqueKeysWithValues: ProviderID.allCases.map { p in
                let q = quotas[p]
                return (p.rawValue, ["installed": q?.isInstalled ?? false, "source": q?.sourceName ?? "none", "fiveHourUsed": q?.fiveHour?.usedPercent ?? NSNull(), "weeklyUsed": q?.weekly?.usedPercent ?? NSNull(), "agyxAccounts": q?.agyxAccounts.count ?? 0] as [String: Any])
            }),
            "ccx": ["installed": relay.isInstalled, "version": relay.version ?? NSNull(), "projects": relay.projects.count] as [String: Any],
            "statusBarSizes": renderedSizes
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), let text = String(data: data, encoding: .utf8) { print(text) }
        await ledgerActor.flushIndexIfNeeded()
        await CodexAppServerActor.shared.shutdown()
        fflush(stdout); exit(0)
    }
    RunLoop.main.run()
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()

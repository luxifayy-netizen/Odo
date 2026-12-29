// INPUT: NSApplication lifecycle callbacks, MonitorStore observable state, UILayoutMetrics, and status item clicks.
// OUTPUT: Manages NSStatusItem, auto-sizing NSPopover, Desktop Main Window, Settings NSWindow, Stocker top-right alert card, and wake refresh.
// POS: AppKit lifecycle & window coordinator in Sources/TokenMonitorApp/AppDelegate.swift.

import AppKit
import SwiftUI
import Combine
import TokenMonitorCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public let store = MonitorStore()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var alertPanel: NSPanel?
    private var alertDismissTask: Task<Void, Never>?
    private var buttonAppearanceObs: NSKeyValueObservation?
    private var lastMenuBarDark: Bool?
    private var cancellables = Set<AnyCancellable>()

    public func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        popover.behavior = .transient; popover.animates = true
        popover.appearance = ThemeTokens.appKitAppearance(for: store.preferences.appearance)
        let hosting = NSHostingController(rootView: PopoverRootView(store: store))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting

        store.onMenuBarAppearanceChanged = { [weak self] in self?.updateStatusBarButton() }
        store.onPanelAppearanceChanged = { [weak self] in self?.syncWindowAppearances() }
        store.onOpenSettingsRequested = { [weak self] in self?.showSettingsWindow() }
        store.onOpenMainWindowRequested = { [weak self] in self?.showMainWindow() }
        store.onShowFloatingAlertCard = { [weak self] in self?.presentTopRightAlertCard($0) }
        store.$quotas.combineLatest(store.$extraProviders, store.$ledger).receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in self?.updateStatusBarButton() }.store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.store.refreshAll(forceSlowCLI: true) }
        }
        updateStatusBarButton()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        let sema = DispatchSemaphore(value: 0)
        Task.detached { [store] in await store.flushCachesOnExit(); sema.signal() }
        _ = sema.wait(timeout: .now() + 2.0)
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let button = statusItem?.button, let btnWin = button.window, btnWin.frame.minX >= 0 {
            if !popover.isShown {
                syncWindowAppearances(); NSApp.activate(ignoringOtherApps: true)
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                popover.contentViewController?.view.window?.makeKey()
            }
        } else { showMainWindow() }
        return true
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let btn = statusItem.button else { return }
        btn.imagePosition = .imageOnly; btn.target = self; btn.action = #selector(handleStatusItemClick(_:))
        btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        buttonAppearanceObs = btn.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            // AppKit can emit effectiveAppearance while drawing its status-item replicas.
            // Replacing the image for each event causes an endless redraw loop.
            Task { @MainActor [weak self] in
                guard let self, let button = self.statusItem?.button,
                      button.image?.isTemplate != true else { return }
                let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                guard self.lastMenuBarDark != dark else { return }
                self.updateStatusBarButton()
            }
        }
    }

    public func updateStatusBarButton() {
        guard let btn = statusItem?.button else { return }
        lastMenuBarDark = btn.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        btn.toolTip = L10n.tr("Odo — Click to open panel, right-click for menu", "Odo — 左键打开面板，右键更多操作", lang: store.lang)
        btn.image = StatusBarRenderer.renderStatusImage(preferences: store.preferences, quotas: store.quotas, extraProviders: store.extraProviders, ledger: store.ledger, appearance: btn.effectiveAppearance)
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let ev = NSApp.currentEvent
        if ev?.type == .rightMouseUp || ev?.modifierFlags.contains(.control) == true {
            presentRightClickMenu(from: sender); return
        }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            syncWindowAppearances(); NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            if let win = popover.contentViewController?.view.window {
                win.appearance = ThemeTokens.appKitAppearance(for: store.preferences.appearance)
                win.allowsToolTipsWhenApplicationIsInactive = true; win.makeKey()
            }
        }
    }

    private func syncWindowAppearances() {
        let ap = ThemeTokens.appKitAppearance(for: store.preferences.appearance)
        popover.appearance = ap; popover.contentViewController?.view.window?.appearance = ap
        mainWindow?.appearance = ap; settingsWindow?.appearance = ap; alertPanel?.appearance = ap
    }

    private func presentWindow<V: View>(existing: inout NSWindow?, title: String, size: NSSize, minSize: NSSize? = nil, resizable: Bool, rootView: () -> V) {
        if popover.isShown { popover.performClose(nil) }
        let ap = ThemeTokens.appKitAppearance(for: store.preferences.appearance)
        if let win = existing {
            win.title = title; win.appearance = ap; NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil); return
        }
        let hosting = NSHostingController(rootView: rootView()); hosting.sizingOptions = []
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { mask.insert(.resizable) }
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: mask, backing: .buffered, defer: false)
        win.title = title; win.titleVisibility = .hidden; win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true; win.isReleasedWhenClosed = false
        win.allowsToolTipsWhenApplicationIsInactive = true; win.appearance = ap
        if let minSize { win.minSize = minSize }
        win.contentViewController = hosting; win.setContentSize(size); win.center()
        NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil)
        existing = win
    }

    public func showSettingsWindow(tab: SettingsSidebarTab? = nil) {
        if let tab { store.requestedSettingsTab = tab }
        presentWindow(existing: &settingsWindow, title: L10n.tr("Odo Settings", "Odo 设置", lang: store.lang), size: UILayoutMetrics.settingsWindowSize, resizable: false) {
            ClockerSettingsView(store: store)
        }
    }

    public func showMainWindow(tab: MainWindowTab? = nil) {
        if let tab { store.requestedMainTab = tab }
        presentWindow(existing: &mainWindow, title: "Odo", size: UILayoutMetrics.mainWindowDefaultSize, minSize: UILayoutMetrics.mainWindowMinSize, resizable: true) {
            MainWindowView(store: store)
        }
    }

    private func presentRightClickMenu(from button: NSStatusBarButton) {
        let lang = store.lang, menu = NSMenu()
        func add(_ title: String, _ fn: @escaping () -> Void) {
            menu.addItem(ActionMenuItem(title: title, handler: fn))
        }
        add(L10n.tr("Open Main Window", "打开主窗口", lang: lang)) { [weak self] in self?.showMainWindow(tab: .usage) }
        add(L10n.tr("Refresh Now", "立即刷新", lang: lang)) { [weak self] in Task { await self?.store.refreshAll(forceSlowCLI: true) } }
        add(L10n.tr("Copy Usage Summary", "复制用量摘要", lang: lang)) { [weak self] in self?.store.copyUsageSnapshotToClipboard() }
        add(L10n.tr("Settings…", "设置…", lang: lang)) { [weak self] in self?.showSettingsWindow() }
        menu.addItem(.separator())
        add(L10n.tr("Quit Odo", "退出 Odo", lang: lang)) { NSApplication.shared.terminate(nil) }
        statusItem.menu = menu; button.performClick(nil); statusItem.menu = nil
    }

    public func presentTopRightAlertCard(_ alert: FloatingQuotaAlert) {
        alertDismissTask?.cancel(); alertPanel?.close()
        let w = UILayoutMetrics.alertCardWidth
        let hosting = NSHostingController(rootView: TopRightAlertCardView(alert: alert, store: store) { [weak self] in
            self?.alertDismissTask?.cancel(); self?.alertDismissTask = nil
            self?.alertPanel?.close(); self?.alertPanel = nil
        })
        let panelH = max(60, ceil(hosting.view.fittingSize.height))
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: panelH), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true; p.level = .statusBar; p.appearance = ThemeTokens.appKitAppearance(for: store.preferences.appearance)
        p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = true; p.collectionBehavior = [.canJoinAllSpaces, .transient]
        p.contentViewController = hosting
        if let vf = NSScreen.main?.visibleFrame { p.setFrameOrigin(NSPoint(x: vf.maxX - w - 16, y: vf.maxY - panelH - 16)) }
        alertPanel = p; p.orderFrontRegardless()
        alertDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 7_500_000_000)
            guard !Task.isCancelled else { return }
            self?.alertPanel?.close(); self?.alertPanel = nil
        }
    }
}

private struct TopRightAlertCardView: View {
    @Environment(\.colorScheme) private var scheme
    let alert: FloatingQuotaAlert
    @ObservedObject var store: MonitorStore
    let onClose: () -> Void

    var body: some View {
        let pal = ThemeTokens.palette(for: store.preferences.appearance, accent: store.preferences.accentColor, systemScheme: scheme)
        let borderCol = ThemeTokens.statusColors(for: alert.level, palette: pal).bar.opacity(0.45)
        HStack(alignment: .center, spacing: 10) {
            ProviderIconTile(slug: alert.providerSlug, level: alert.level, palette: pal, tileSize: 32, iconSize: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(alert.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(pal.primaryInk).lineLimit(1)
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(pal.tertiaryInk).frame(width: 18, height: 18).contentShape(Rectangle()) }
                        .buttonStyle(.plain).odoTooltip(L10n.tr("Dismiss alert", "关闭提醒", lang: store.lang), palette: pal, edge: .bottom)
                }
                HStack {
                    Text(alert.detail).font(.system(size: 11).monospacedDigit()).foregroundStyle(pal.secondaryInk).lineLimit(1)
                    Spacer()
                    if let rec = alert.recommendation {
                        Button { store.executeSmartRecommendation(rec); onClose() } label: {
                            Text(L10n.tr("Relay → \(ThemeTokens.appDisplayName(rec.toApp))", "接力 \(ThemeTokens.appDisplayName(rec.toApp)) →", lang: store.lang))
                                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(pal.accent).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7.5).padding(.vertical, 2.5).background(Capsule().fill(pal.accentSoft))
                        }.buttonStyle(.plain).layoutPriority(1)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10).frame(width: UILayoutMetrics.alertCardWidth)
        .background(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).fill(pal.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(borderCol, lineWidth: 1))
    }
}

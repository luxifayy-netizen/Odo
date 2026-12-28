// INPUT: MonitorStore observable state, QuotaListView, UsageCompactCardView, SessionsCardView, and AppKitMenuBridge.
// OUTPUT: Shared StatusToastPill, TokenBarBrandBadge, and Surface 1 316pt Menu Bar Popover shell with clamped ScrollView, segmented tab bar, smart handoff banner, and 4-slot floating utility dock.
// POS: Surface 1 Popover & Floating Panel root view in Sources/TokenMonitorApp/Views/PopoverRootView.swift.

import SwiftUI
import AppKit
import TokenMonitorCore

private struct PopoverBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct StatusToastPill: View {
    let message: (isError: Bool, text: String)
    let palette: TokenBarPalette
    var fontSize: CGFloat = 11
    var hPad: CGFloat = 11
    var vPad: CGFloat = 5

    var body: some View {
        Text(message.text)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(message.isError ? Color.white : palette.primaryInk)
            .lineLimit(1)
            .padding(.horizontal, hPad).padding(.vertical, vPad)
            .background(
                Capsule().fill(message.isError ? palette.critBar : palette.cardSurface)
                    .overlay(Capsule().strokeBorder(message.isError ? Color.clear : palette.cardBorder, lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2)
            )
            .allowsHitTesting(false)
    }
}

public struct PopoverRootView: View {
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    public var isShareSnapshot: Bool
    @State private var moreHovered = false
    @State private var dismissBannerHovered = false
    @State private var hoveredTab: PanelModule? = nil
    @State private var measuredBodyHeight: CGFloat = 0
    @Namespace private var tabNamespace

    public init(store: MonitorStore, isShareSnapshot: Bool = false) {
        self.store = store; self.isShareSnapshot = isShareSnapshot
    }

    private var lang: AppLanguage { store.lang }
    private var palette: TokenBarPalette { ThemeTokens.palette(for: store.preferences.appearance, accent: store.preferences.accentColor, systemScheme: systemScheme) }

    public var body: some View {
        let enabledModules = store.preferences.enabledPanelModules
        let isTabbed = store.preferences.panelLayoutMode == .tabbed
        let activeTab = enabledModules.contains(store.selectedPanelModule) ? store.selectedPanelModule : (enabledModules.first ?? .quotas)
        let hasTopChrome = (isTabbed && enabledModules.count > 1) || store.activeSmartRecommendation != nil

        VStack(alignment: .leading, spacing: 0) {
            if isTabbed && enabledModules.count > 1 {
                tabbedBar(enabledModules: enabledModules, activeTab: activeTab)
                    .padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 9)
            }
            if let rec = store.activeSmartRecommendation {
                smartHandoffBanner(rec)
                    .padding(.horizontal, 12).padding(.top, isTabbed && enabledModules.count > 1 ? 0 : 11).padding(.bottom, 8)
            }
            if isShareSnapshot {
                middleContent(isTabbed: isTabbed, activeTab: activeTab)
                    .padding(.horizontal, 12).padding(.top, hasTopChrome ? 0 : 11).padding(.bottom, 12)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: measuredBodyHeight > UILayoutMetrics.popoverMaxBodyHeight + 2) {
                        middleContent(isTabbed: isTabbed, activeTab: activeTab)
                            .padding(.horizontal, 12).padding(.top, hasTopChrome ? 0 : 11).padding(.bottom, 6)
                            .background(GeometryReader { Color.clear.preference(key: PopoverBodyHeightKey.self, value: $0.size.height) })
                    }
                    .frame(height: clampedBodyHeight(isTabbed: isTabbed, activeTab: activeTab))
                    .onPreferenceChange(PopoverBodyHeightKey.self) { h in if h > 10 && abs(h - measuredBodyHeight) > 1 { measuredBodyHeight = h } }
                    .onChange(of: store.preferences.showTokensSection) { _, shown in scrollToModule(.tokens, ifShown: shown, proxy: scrollProxy) }
                    .onChange(of: store.preferences.showSessionsSection) { _, shown in scrollToModule(.sessions, ifShown: shown, proxy: scrollProxy) }
                }
                bottomUtilityDock(activeTab: activeTab, isTabbed: isTabbed).padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 11)
            }
        }
        .frame(width: UILayoutMetrics.popoverWidth)
        .background(palette.canvas)
        .overlay(alignment: .bottom) {
            if let msg = store.statusMessage { StatusToastPill(message: msg, palette: palette).padding(.bottom, 44).transition(.opacity) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.statusMessage?.text)
        .background(PopoverChromeSyncView(mode: store.preferences.appearance))
        .preferredColorScheme(store.preferences.appearance == .system ? nil : (palette.isDark ? .dark : .light))
    }

    private func scrollToModule(_ mod: PanelModule, ifShown: Bool, proxy: ScrollViewProxy) {
        guard ifShown, store.preferences.panelLayoutMode == .stacked else { return }
        DispatchQueue.main.async { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo(mod, anchor: .bottom) } }
    }

    private func clampedBodyHeight(isTabbed: Bool, activeTab: PanelModule) -> CGFloat {
        let cap = UILayoutMetrics.popoverMaxBodyHeight
        if measuredBodyHeight > 10 { return min(cap, max(68, ceil(measuredBodyHeight))) }
        let rows = max(1, store.visibleProviderCount)
        if isTabbed {
            switch activeTab {
            case .quotas: return min(cap, CGFloat(rows) * 66 + 10)
            case .tokens: return min(cap, 404)
            case .sessions: return min(cap, CGFloat(max(1, store.relay.projects.count)) * 66 + 26)
            }
        }
        var est: CGFloat = 0
        if store.preferences.showQuotasSection { est += CGFloat(rows) * 66 + 10 }
        if store.preferences.showTokensSection { est += 164 }
        if store.preferences.showSessionsSection { est += 142 }
        return min(cap, max(160, est))
    }

    private func tabbedBar(enabledModules: [PanelModule], activeTab: PanelModule) -> some View {
        let relaySessionCount = store.relay.projects.reduce(0) { $0 + $1.sessions.filter { $0.status != "mirror" }.count }
        return HStack(spacing: 3) {
            ForEach(enabledModules) { mod in
                let selected = mod == activeTab, isHovered = hoveredTab == mod
                let count: Int? = mod == .quotas ? store.visibleProviderCount : (mod == .sessions ? relaySessionCount : nil)
                let title: String = mod == .quotas ? L10n.tr("Quotas", "配额", lang: lang) : (mod == .tokens ? L10n.tr("Usage", "用量", lang: lang) : L10n.tr("Relay", "接力", lang: lang))
                Button { withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) { store.selectedPanelModule = mod } } label: {
                    HStack(spacing: 4) {
                        Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? palette.primaryInk : (isHovered ? palette.primaryInk.opacity(0.84) : palette.secondaryInk))
                        if let count, count > 0 {
                            Text("\(count)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(selected ? palette.secondaryInk : palette.tertiaryInk)
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: 28)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(palette.isDark ? Color.white.opacity(0.11) : palette.cardSurface)
                                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(palette.isDark ? Color.white.opacity(0.09) : palette.cardBorder, lineWidth: 0.75))
                                .shadow(color: !palette.isDark ? Color.black.opacity(0.06) : .clear, radius: 1.5, y: 0.5)
                                .matchedGeometryEffect(id: "popoverTabActivePill", in: tabNamespace)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(palette.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.035))
                        }
                    }.contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                }
                .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
                .onHover { over in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { hoveredTab = over ? mod : (hoveredTab == mod ? nil : hoveredTab) } }
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(palette.isDark ? Color.white.opacity(0.04) : palette.insetSurface))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
    }

    @ViewBuilder
    private func middleContent(isTabbed: Bool, activeTab: PanelModule) -> some View {
        if isTabbed {
            Group {
                switch activeTab {
                case .quotas: QuotaListView(store: store, palette: palette, hideAccountLabels: isShareSnapshot).transition(.opacity)
                case .tokens: UsageCompactCardView(store: store, palette: palette, isExpandedTab: true).transition(.opacity)
                case .sessions: SessionsCardView(store: store, palette: palette, isExpandedTab: true).transition(.opacity)
                }
            }.animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: activeTab)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                if store.preferences.showQuotasSection { QuotaListView(store: store, palette: palette, hideAccountLabels: isShareSnapshot).id(PanelModule.quotas) }
                if store.preferences.showTokensSection { UsageCompactCardView(store: store, palette: palette, isExpandedTab: false).id(PanelModule.tokens) }
                if store.preferences.showSessionsSection { SessionsCardView(store: store, palette: palette, isExpandedTab: false, maxRows: isShareSnapshot ? 4 : 24).id(PanelModule.sessions) }
            }
        }
    }

    private func smartHandoffBanner(_ rec: SmartRelayRecommendation) -> some View {
        let fromName = ThemeTokens.appDisplayName(rec.fromApp), toName = ThemeTokens.appDisplayName(rec.toApp)
        let statusText: String = {
            if rec.reasonLevel == .exhausted { return L10n.tr("\(fromName) exhausted", "\(fromName) 已耗尽", lang: lang) }
            let used = Int(max(0, min(100, rec.fromUsedPercent ?? 95)).rounded())
            if store.preferences.quotaMetricMode == .remaining {
                return L10n.tr("\(fromName) \(max(0, 100 - used))% left", "\(fromName) 仅剩 \(max(0, 100 - used))%", lang: lang)
            }
            return L10n.tr("\(fromName) \(used)% used", "\(fromName) 已用 \(used)%", lang: lang)
        }()
        return HStack(spacing: 6) {
            Circle().fill(palette.critBar).frame(width: 6, height: 6)
            Text(statusText)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit()).foregroundStyle(palette.primaryInk).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { store.executeSmartRecommendation(rec) } } label: {
                    Text(L10n.tr("Relay → \(toName)", "接力 \(toName) →", lang: lang)).font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.critInk)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 7.5).padding(.vertical, 3.5).background(Capsule().fill(palette.cardSurface))
                }.buttonStyle(.plain)
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { store.dismissSmartRecommendation(rec) } } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(palette.critInk.opacity(dismissBannerHovered ? 0.9 : 0.55))
                        .frame(width: 18, height: 18).background(Circle().fill(dismissBannerHovered ? palette.critBar.opacity(0.14) : Color.clear)).contentShape(Circle())
                }.buttonStyle(.plain).onHover { dismissBannerHovered = $0 }.odoTooltip(L10n.tr("Dismiss", "关闭", lang: lang), palette: palette, edge: .bottom)
            }.layoutPriority(1)
        }
        .padding(.leading, 10).padding(.trailing, 7).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.critBg))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.critBar.opacity(0.25), lineWidth: 1))
    }

    private func bottomUtilityDock(activeTab: PanelModule, isTabbed: Bool) -> some View {
        let targetMainTab: MainWindowTab = isTabbed ? (activeTab == .quotas ? .quotas : (activeTab == .sessions ? .sessions : .usage)) : .usage
        return HStack(spacing: 2) {
            StockerDockSlotButton(systemName: "macwindow", palette: palette, helpText: L10n.tr("Open Odo Main Window", "打开 Odo 主窗口", lang: lang)) { store.openMainWindow(tab: targetMainTab) }
            StockerDockSlotButton(systemName: palette.isDark ? "sun.max" : "moon", palette: palette, helpText: palette.isDark ? L10n.tr("Switch to Light Theme", "切换浅色主题", lang: lang) : L10n.tr("Switch to Dark Theme", "切换深色主题", lang: lang)) { store.toggleLightDark() }
            StockerDockSlotButton(systemName: "arrow.2.circlepath", palette: palette, spinOnClick: true, isDisabled: store.isRefreshing, helpText: L10n.formatSyncTooltip(lastUpdatedAt: store.lastUpdatedAt, refreshIntervalSeconds: store.preferences.refreshIntervalSeconds, lang: lang)) { Task { await store.refreshAll(forceSlowCLI: true) } }
            NativeMenuTrigger(alignment: .trailing(inset: 0), onHoverChanged: { moreHovered = $0 }) { buildMoreMenu() } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 14.5))
                    .foregroundStyle(moreHovered ? palette.primaryInk : palette.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Capsule().fill(moreHovered ? (palette.isDark ? Color.white.opacity(0.11) : palette.insetSurface) : Color.clear))
                    .contentShape(Capsule())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .odoTooltip(L10n.tr("More & Settings", "更多与设置", lang: lang), palette: palette, edge: .top)
        }
        .padding(3).frame(height: 38)
        .background(Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            let pill = Path(roundedRect: r, cornerRadius: r.height / 2)
            ctx.fill(pill, with: .color(palette.isDark ? Color.white.opacity(0.04) : palette.cardSurface))
            ctx.stroke(pill, with: .color(palette.cardBorder), lineWidth: 1)
        }).clipShape(Capsule())
    }

    private func buildMoreMenu() -> NSMenu {
        let menu = NSMenu(), isStacked = store.preferences.panelLayoutMode == .stacked, enabledCount = store.preferences.enabledPanelModules.count
        menu.addItem(ActionMenuItem(title: L10n.tr("Settings…", "设置…", lang: lang)) { store.openSettings(tab: .general) })
        menu.addItem(ActionMenuItem(title: L10n.tr("Add Provider…", "添加服务商…", lang: lang)) { store.openAddProviderSheet() })
        menu.addItem(.separator())

        let layoutItem = NSMenuItem(title: L10n.tr("View & Layout", "显示与布局", lang: lang), action: nil, keyEquivalent: "")
        let sub = NSMenu(); sub.autoenablesItems = false
        let mods: [(PanelModule, String, Bool)] = [
            (.quotas, L10n.tr("Subscription Quotas", "订阅配额", lang: lang), store.preferences.showQuotasSection),
            (.tokens, L10n.tr("Token Usage", "用量统计", lang: lang), store.preferences.showTokensSection),
            (.sessions, L10n.tr("Session Relay", "跨端接力", lang: lang), store.preferences.showSessionsSection)
        ]
        for (m, t, on) in mods {
            sub.addItem(ActionMenuItem(title: t, isChecked: on, isEnabled: !(on && enabledCount <= 1)) { store.setModuleEnabled(m, !on) })
        }
        sub.addItem(.separator())
        sub.addItem(ActionMenuItem(title: L10n.tr("Tabbed View", "标签分页", lang: lang), isChecked: !isStacked) { store.preferences.panelLayoutMode = .tabbed })
        sub.addItem(ActionMenuItem(title: L10n.tr("Stacked View", "平铺展开", lang: lang), isChecked: isStacked) { store.preferences.panelLayoutMode = .stacked })
        layoutItem.submenu = sub; menu.addItem(layoutItem)

        menu.addItem(ActionMenuItem(title: L10n.tr("Copy Usage Summary", "复制用量摘要", lang: lang)) { store.copyUsageSnapshotToClipboard() })
        menu.addItem(ActionMenuItem(title: L10n.tr("Copy Screenshot to Clipboard", "复制截图到剪贴板", lang: lang)) { PopoverScreenshotExporter.copyToClipboard(from: store) })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(title: L10n.tr("Quit Odo", "退出 Odo", lang: lang)) { NSApplication.shared.terminate(nil) })
        return menu
    }
}

private struct StockerDockSlotButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let systemName: String
    let palette: TokenBarPalette
    var spinOnClick: Bool = false
    var isDisabled: Bool = false
    let helpText: String
    let action: () -> Void
    @State private var hovered = false
    @State private var spinCount = 0

    var body: some View {
        Button {
            guard !isDisabled else { return }
            if spinOnClick && !reduceMotion { withAnimation(.easeInOut(duration: 0.5)) { spinCount += 1 } }
            action()
        } label: {
            Image(systemName: systemName).font(.system(size: 14.5))
                .foregroundStyle(hovered && !isDisabled ? palette.primaryInk : palette.secondaryInk)
                .opacity(isDisabled ? 0.45 : 1.0)
                .rotationEffect(.degrees(Double(spinCount) * 360))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Capsule().fill(hovered && !isDisabled ? (palette.isDark ? Color.white.opacity(0.11) : palette.insetSurface) : Color.clear))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
                .contentShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))
        .disabled(isDisabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { hovered = $0 }
        .odoTooltip(helpText, palette: palette, edge: .top)
    }
}

struct TokenBarBrandBadge: View {
    let palette: TokenBarPalette
    var size: CGFloat = 20

    var body: some View {
        if Bundle.main.bundlePath.hasSuffix(".app"), let appIcon = NSApp.applicationIconImage, appIcon.isValid {
            Image(nsImage: appIcon).resizable().interpolation(.high).frame(width: size, height: size).accessibilityHidden(true)
        } else {
            Canvas { ctx, sz in
                let bg = Path(roundedRect: CGRect(origin: .zero, size: sz), cornerRadius: sz.width * 0.24)
                ctx.fill(bg, with: .color(Color(red: 0.96, green: 0.96, blue: 0.97)))
                ctx.stroke(bg, with: .color(Color.black.opacity(0.14)), lineWidth: max(0.5, sz.width * 0.03))
                let padX = sz.width * 0.20, w = sz.width - padX * 2, h = sz.height * 0.13
                let ink = Color(red: 0.23, green: 0.24, blue: 0.27), track = Color(red: 0.85, green: 0.86, blue: 0.87)
                for (yf, wf, pip) in [(0.24, 0.76, false), (0.435, 0.46, true), (0.63, 0.88, false)] as [(CGFloat, CGFloat, Bool)] {
                    let tr = CGRect(x: padX, y: sz.height * yf, width: w, height: h)
                    ctx.fill(Path(roundedRect: tr, cornerRadius: h * 0.5), with: .color(track))
                    ctx.fill(Path(roundedRect: CGRect(x: padX, y: tr.minY, width: max(h, w * wf), height: h), cornerRadius: h * 0.5), with: .color(ink))
                    if pip { ctx.fill(Path(ellipseIn: CGRect(x: tr.maxX - h, y: tr.minY, width: h, height: h)), with: .color(ink)) }
                }
            }.frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

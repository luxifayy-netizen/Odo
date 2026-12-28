// INPUT: MonitorStore observable preferences, quotas, relay state, and TokenBarPalette.
// OUTPUT: Unified Clocker × Stocker Settings window (650×486pt) with 4-item sidebar, 4-mode Accent picker, 10-theme live preview grid, and reusable SettingsCardGroup/SettingsRow/SettingsSwitch primitives.
// POS: Surface 3 Dedicated Settings Window in Sources/TokenMonitorApp/Views/ClockerSettingsView.swift.

import SwiftUI
import AppKit
import TokenMonitorCore

public enum SettingsSidebarTab: String, CaseIterable, Identifiable {
    case general, appearance, menuBar, about
    public var id: String { rawValue }

    func title(lang: AppLanguage) -> String {
        switch self {
        case .general: return L10n.tr("General", "通用", lang: lang)
        case .appearance: return L10n.tr("Appearance", "外观", lang: lang)
        case .menuBar: return L10n.tr("Menu Bar", "菜单栏", lang: lang)
        case .about: return L10n.tr("About", "关于", lang: lang)
        }
    }

    var icon: TokenBarIconKind {
        switch self {
        case .general: return .general
        case .appearance: return .appearance
        case .menuBar: return .menuBar
        case .about: return .info
        }
    }
}

public struct ClockerSettingsView: View {
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    @State private var selectedTab: SettingsSidebarTab
    @State private var hoveredTab: SettingsSidebarTab? = nil
    @Namespace private var sidebarNamespace

    public init(store: MonitorStore, initialTab: SettingsSidebarTab = .general) {
        self.store = store; self._selectedTab = State(initialValue: initialTab)
    }

    private var lang: AppLanguage { store.lang }
    private var palette: TokenBarPalette { ThemeTokens.palette(for: store.preferences.appearance, accent: store.preferences.accentColor, systemScheme: systemScheme) }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Spacer().frame(height: 44)
                ForEach([SettingsSidebarTab.general, .appearance, .menuBar]) { sidebarButton($0) }
                Spacer()
                Rectangle().fill(palette.hairline).frame(height: 0.75).padding(.horizontal, 8).padding(.bottom, 6)
                sidebarButton(.about).padding(.bottom, 14)
            }
            .padding(.horizontal, 10)
            .frame(width: UILayoutMetrics.settingsSidebarWidth).frame(maxHeight: .infinity)
            .background(palette.sidebarSurface)

            Rectangle().fill(palette.sidebarDivider).frame(width: 1).frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(selectedTab.title(lang: lang)).font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.primaryInk)
                    Spacer()
                }.padding(.horizontal, 20).padding(.top, 13).padding(.bottom, 10)
                Rectangle().fill(palette.hairline).frame(height: 0.75)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        switch selectedTab {
                        case .general: generalPane
                        case .appearance: appearancePane
                        case .menuBar: menuBarPane
                        case .about: aboutPane
                        }
                    }.padding(.horizontal, 20).padding(.top, 13).padding(.bottom, 20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(palette.canvas)
        }
        .background(palette.canvas)
        .frame(minWidth: UILayoutMetrics.settingsWindowSize.width, maxWidth: .infinity, minHeight: UILayoutMetrics.settingsWindowSize.height, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear { if let r = store.requestedSettingsTab { selectedTab = r; store.requestedSettingsTab = nil } }
        .onChange(of: store.requestedSettingsTab) { _, r in if let r { selectedTab = r; store.requestedSettingsTab = nil } }
        .preferredColorScheme(store.preferences.appearance == .system ? nil : (palette.isDark ? .dark : .light))
    }

    private func sidebarButton(_ tab: SettingsSidebarTab) -> some View {
        let isSelected = selectedTab == tab, isHovered = hoveredTab == tab
        return Button { withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) { selectedTab = tab } } label: {
            HStack(spacing: 9) {
                TokenBarIcon(tab.icon, palette: palette, tone: isSelected ? .accent : .muted, size: 16)
                Text(tab.title(lang: lang)).font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.primaryInk : (isHovered ? palette.primaryInk.opacity(0.86) : palette.secondaryInk))
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 7.5)
            .background {
                if isSelected { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.sidebarSelectedBg).matchedGeometryEffect(id: "settingsSidebarActivePill", in: sidebarNamespace) }
                else if isHovered { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.rowHover) }
            }.contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
        .onHover { over in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.13)) { hoveredTab = over ? tab : (hoveredTab == tab ? nil : hoveredTab) } }
    }

    // MARK: - 1. General Pane

    private var generalPane: some View {
        Group {
            SettingsCardGroup(title: L10n.tr("App & Refresh", "应用与刷新", lang: lang), footer: nil, palette: palette) {
                SettingsRow(label: L10n.tr("Launch at Login", "登录时启动 Odo", lang: lang), palette: palette) {
                    SettingsSwitch(isOn: Binding(get: { store.launchAtLoginEnabled }, set: { store.setLaunchAtLogin($0) }), palette: palette)
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(label: L10n.tr("Language", "界面语言", lang: lang), palette: palette) {
                    Picker("", selection: $store.preferences.language) { Text("English").tag(AppLanguage.english); Text("简体中文").tag(AppLanguage.chinese) }
                        .labelsHidden().pickerStyle(.menu).frame(width: 152)
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(label: L10n.tr("Refresh Interval", "刷新频率", lang: lang), palette: palette) {
                    Picker("", selection: $store.preferences.refreshIntervalSeconds) {
                        Text(L10n.tr("Every 30 seconds", "每 30 秒", lang: lang)).tag(30)
                        Text(L10n.tr("Every 1 minute", "每 1 分钟", lang: lang)).tag(60)
                        Text(L10n.tr("Every 2 minutes", "每 2 分钟", lang: lang)).tag(120)
                        Text(L10n.tr("Every 5 minutes", "每 5 分钟", lang: lang)).tag(300)
                    }.labelsHidden().pickerStyle(.menu).frame(width: 152).onChange(of: store.preferences.refreshIntervalSeconds) { _, _ in store.scheduleTimer() }
                }
            }

            SettingsCardGroup(title: L10n.tr("Quotas & Alerts", "配额与提醒", lang: lang), footer: nil, palette: palette) {
                SettingsRow(label: L10n.tr("Quota Display", "配额显示方式", lang: lang), palette: palette) {
                    TokenBarSegmentedControl(
                        options: [QuotaMetricMode.remaining, .used], selection: $store.preferences.quotaMetricMode,
                        titleForOption: { $0 == .remaining ? L10n.tr("Remaining %", "剩余 %", lang: lang) : L10n.tr("Used %", "已用 %", lang: lang) },
                        palette: palette, height: 24, horizontalPadding: 10, fontSize: 11
                    )
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(
                    label: L10n.tr("Critical Threshold", "高危预警阈值", lang: lang),
                    subtitle: L10n.tr("Turns red & alerts at this usage", "达到此已用比例时标红并触发提醒", lang: lang),
                    palette: palette
                ) {
                    Picker("", selection: $store.preferences.criticalThresholdPercent) {
                        ForEach([80.0, 85.0, 90.0, 95.0], id: \.self) { used in
                            let u = Int(used), left = 100 - u
                            Text(L10n.tr("\(u)% used (\(left)% left)", "已用 \(u)%（剩 \(left)%）", lang: lang)).tag(used)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).frame(width: 176)
                    .onChange(of: store.preferences.criticalThresholdPercent) { _, _ in store.reapplyQuotaThresholds() }
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(
                    label: L10n.tr("Low-Quota Alerts", "低额度提醒", lang: lang),
                    subtitle: L10n.tr("Top-right banner when critical or exhausted", "进入高危或耗尽时在右上角弹出提醒", lang: lang),
                    palette: palette
                ) { SettingsSwitch(isOn: $store.preferences.showFloatingAlertPopup, palette: palette) }
            }

            SettingsCardGroup(title: L10n.tr("Usage & Cost", "用量与费用", lang: lang), footer: nil, palette: palette) {
                SettingsRow(label: L10n.tr("Currency", "费用货币", lang: lang), palette: palette) {
                    TokenBarSegmentedControl(options: CurrencyDisplayMode.allCases, selection: $store.preferences.displayCurrency, titleForOption: { "\($0.code) (\($0.symbol))" }, palette: palette, height: 24, horizontalPadding: 10, fontSize: 11)
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(
                    label: L10n.tr("Cloud Models Only", "仅统计云端模型", lang: lang),
                    subtitle: L10n.tr("Exclude local Ollama from usage & cost", "统计用量与估算费用时排除本地 Ollama", lang: lang),
                    palette: palette
                ) { SettingsSwitch(isOn: $store.preferences.cloudModelsOnly, palette: palette) }
            }

            dataSourcesGroup
        }
    }

    private var dataSourcesGroup: some View {
        let activeCount = store.magpieSyncedSnapshots.filter(\.hasActiveUsage).count
        let magpieSub: String = !store.isMagpieDetected
            ? L10n.tr("~/.config/magpie/quotas.json not detected", "未检测到 ~/.config/magpie/quotas.json", lang: lang)
            : (!store.preferences.syncMagpieQuotas
                ? L10n.tr("Local file detected · Sync off", "已检测到本地文件 · 同步已关闭", lang: lang)
                : L10n.tr("\(activeCount) active \(activeCount == 1 ? "provider" : "providers") synced from ~/.config/magpie/quotas.json", "已从 ~/.config/magpie/quotas.json 同步 \(activeCount) 个活跃服务商", lang: lang))
        let hiddenCount = store.hiddenProviderCount

        return SettingsCardGroup(
            title: L10n.tr("Data Sources", "数据源", lang: lang),
            footer: L10n.tr("Manage providers, API keys, and Antigravity accounts in the Main Window Quotas tab.", "添加/编辑服务商、管理密钥与 Antigravity 多账号均可在主窗口「订阅配额」中直接操作。", lang: lang),
            palette: palette
        ) {
            SettingsRow(label: L10n.tr("Sync Magpie Quotas", "同步 Magpie 额度", lang: lang), subtitle: magpieSub, palette: palette) {
                SettingsSwitch(isOn: Binding(get: { store.preferences.syncMagpieQuotas }, set: { store.setSyncMagpieQuotas($0) }), palette: palette)
            }
            SettingsRowDivider(palette: palette)
            SettingsRow(
                label: L10n.tr("Active Providers Only", "仅显示活跃服务商", lang: lang),
                subtitle: L10n.tr("Hide providers with no active quota or balance", "自动隐藏当前无活跃配额或零余额的服务商", lang: lang),
                palette: palette
            ) {
                SettingsSwitch(isOn: Binding(get: { store.preferences.showOnlyActiveProviders }, set: { store.setShowOnlyActiveProviders($0) }), palette: palette)
            }
            if hiddenCount > 0 {
                SettingsRowDivider(palette: palette)
                SettingsRow(
                    label: L10n.tr("Hidden Providers", "已隐藏服务商", lang: lang),
                    subtitle: L10n.tr("\(hiddenCount) \(hiddenCount == 1 ? "provider" : "providers") currently hidden", "当前已隐藏 \(hiddenCount) 个服务商", lang: lang),
                    palette: palette
                ) {
                    Button { store.restoreAllHiddenProviders() } label: {
                        Text(L10n.tr("Restore All", "全部恢复", lang: lang)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.accent)
                            .padding(.horizontal, 10).padding(.vertical, 4).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.accentSoft))
                    }.buttonStyle(TactilePressButtonStyle(pressedScale: 0.97))
                }
            }
        }
    }

    // MARK: - 2. Appearance Pane

    private func themeDisplayName(_ mode: AppearanceThemeMode) -> String {
        switch mode {
        case .light: return L10n.tr("Light", "浅色", lang: lang)
        case .dark: return L10n.tr("Dark", "深色", lang: lang)
        case .system: return L10n.tr("System", "跟随系统", lang: lang)
        case .solarizedLight: return "Solarized Light"
        case .solarizedDark: return "Solarized Dark"
        case .nordLight: return "Nord Light"
        case .nordDark: return "Nord Dark"
        case .catppuccinLatte: return "Catppuccin Latte"
        case .catppuccinMocha: return "Catppuccin Mocha"
        case .trueBlack: return "True Black"
        }
    }

    private func accentMeta(_ accent: AccentColorPreference) -> (name: String, tip: String) {
        switch accent {
        case .theme: return (L10n.tr("Theme", "主题原色", lang: lang), L10n.tr("Uses the active theme's native accent", "使用当前主题的默认强调色", lang: lang))
        case .system: return (L10n.tr("System", "跟随系统", lang: lang), L10n.tr("Follows macOS System Accent Color", "跟随 macOS 系统强调色", lang: lang))
        case .blue: return (L10n.tr("Blue", "经典蓝", lang: lang), L10n.tr("Uses classic macOS Blue across all themes", "所有主题统一使用经典苹果蓝", lang: lang))
        case .graphite: return (L10n.tr("Graphite", "石墨灰", lang: lang), L10n.tr("Low-saturation monochrome graphite", "低饱和单色石墨灰", lang: lang))
        }
    }

    private var appearancePane: some View {
        Group {
            SettingsCardGroup(title: L10n.tr("Accent Color", "强调色", lang: lang), footer: nil, palette: palette) {
                SettingsRow(label: L10n.tr("Interface Accent", "全局强调色", lang: lang), subtitle: accentMeta(store.preferences.accentColor).name, palette: palette) {
                    HStack(spacing: 10) { ForEach(AccentColorPreference.allCases) { accentSwatchButton($0) } }
                }
            }
            SettingsCardGroup(
                title: L10n.tr("Theme", "视觉主题", lang: lang),
                footer: L10n.tr("Applies immediately across the menu bar popover, Main Window, and Settings.", "切换后立即应用到菜单栏面板、主窗口与设置。", lang: lang),
                palette: palette
            ) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(AppearanceThemeMode.allCases) { themePreviewCard($0) }
                }.padding(12)
            }
        }
    }

    private func accentSwatchButton(_ option: AccentColorPreference) -> some View {
        let isSelected = store.preferences.accentColor == option
        let swatch = ThemeTokens.accentSwatchColor(for: option, mode: store.preferences.appearance, systemScheme: systemScheme)
        let optionPal = ThemeTokens.palette(for: store.preferences.appearance, accent: option, systemScheme: systemScheme)
        let meta = accentMeta(option)
        return Button { store.preferences.accentColor = option } label: {
            ZStack {
                if option == .system {
                    Circle().strokeBorder(AngularGradient(colors: [Color(red: 0, green: 0.48, blue: 1), Color(red: 0.35, green: 0.78, blue: 0.98), Color(red: 0.95, green: 0.55, blue: 0.2), Color(red: 0.9, green: 0.3, blue: 0.45), Color(red: 0, green: 0.48, blue: 1)], center: .center), lineWidth: 2).frame(width: 20, height: 20)
                    Circle().fill(swatch).frame(width: 13.5, height: 13.5)
                } else {
                    let ringStroke = Circle().strokeBorder(Color.black.opacity(palette.isDark ? 0.25 : 0.12), lineWidth: 0.6)
                    if option == .theme {
                        Circle().fill(LinearGradient(colors: [swatch, swatch.opacity(0.62)], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 20, height: 20).overlay(ringStroke)
                    } else {
                        Circle().fill(swatch).frame(width: 20, height: 20).overlay(ringStroke)
                    }
                }
                if isSelected { Circle().fill(optionPal.accentOnFillInk).frame(width: 6, height: 6).shadow(color: Color.black.opacity(0.22), radius: 0.8) }
            }
            .padding(2.5)
            .overlay(Circle().strokeBorder(isSelected ? swatch.opacity(0.70) : Color.clear, lineWidth: 1.5))
            .contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(meta.name).odoTooltip(meta.tip, palette: palette, edge: .top)
    }

    private func themePreviewCard(_ mode: AppearanceThemeMode) -> some View {
        let selected = store.preferences.appearance == mode
        let p = ThemeTokens.palette(for: mode, accent: store.preferences.accentColor, systemScheme: systemScheme)
        let idleBorder = p.isDark ? Color.white.opacity(mode == .trueBlack ? 0.18 : 0.12) : Color.black.opacity(0.11)
        return Button { store.preferences.appearance = mode } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Text(themeDisplayName(mode)).font(.system(size: 12, weight: .semibold)).foregroundStyle(p.primaryInk).lineLimit(1)
                    Spacer(minLength: 4)
                    if mode == .system {
                        HStack(spacing: 3.5) {
                            Image(systemName: "sun.max.fill").font(.system(size: 9.5, weight: .medium))
                            Image(systemName: "moon.fill").font(.system(size: 9, weight: .medium))
                        }.foregroundStyle(p.primaryInk.opacity(0.82))
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("Claude").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.primaryInk).lineLimit(1)
                        Spacer(minLength: 4)
                        Text("85%").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(p.primaryInk)
                    }
                    HStack(spacing: 6) {
                        Text(L10n.tr("5h · 3h left", "5h · 剩 3h", lang: lang)).font(.system(size: 9).monospacedDigit()).foregroundStyle(p.secondaryInk).lineLimit(1)
                        Spacer(minLength: 4)
                        ZStack(alignment: .leading) {
                            Capsule().fill(p.meterTrack).frame(width: 26, height: 3.5)
                            Capsule().fill(p.accent).frame(width: 21, height: 3.5)
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(p.cardSurface))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(p.cardBorder, lineWidth: 0.9))
            }
            .padding(.horizontal, 9.5).padding(.vertical, 8.5).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.canvas))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? palette.accent : idleBorder, lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }.buttonStyle(.plain)
    }

    // MARK: - 3. Menu Bar & 4. About Panes

    private func menuBarStyleFooter(_ style: MenuBarDisplayStyle) -> String {
        switch style {
        case .twoLinePills: return L10n.tr("Stacks each pinned provider's badge and quota on two compact lines to save menu bar space.", "在菜单栏以上下双行紧凑排布已置顶服务商的余量，节省刘海屏空间。", lang: lang)
        case .miniBars: return L10n.tr("Shows up to three mini progress bars alongside the tightest pinned quota.", "以最多 3 条迷你进度条并排展示置顶服务商，并在右侧显示最紧缺比例。", lang: lang)
        case .singleBottleneck: return L10n.tr("Shows only the single tightest pinned provider to keep the menu bar minimal.", "仅显示当前最紧缺的单个置顶服务商，保持菜单栏最精简。", lang: lang)
        case .todayTokens: return L10n.tr("Displays today's token total and estimated cost in monochrome system text.", "以系统单色文字显示今日 Token 总量与估算费用。", lang: lang)
        case .iconOnly: return L10n.tr("Shows a minimal meter icon that turns red only when a pinned quota is critical.", "仅显示极简仪表图标，仅在置顶服务商进入高危或耗尽时标红。", lang: lang)
        }
    }

    private var menuBarPane: some View {
        let isTodayTokensStyle = store.preferences.menuBarStyle == .todayTokens
        let enabledCount = store.preferences.enabledPanelModules.count
        return Group {
            SettingsCardGroup(
                title: L10n.tr("Menu Bar Display", "顶部菜单栏", lang: lang),
                footer: menuBarStyleFooter(store.preferences.menuBarStyle),
                palette: palette
            ) {
                SettingsRow(label: L10n.tr("Display Style", "显示样式", lang: lang), palette: palette) {
                    Picker("", selection: $store.preferences.menuBarStyle) {
                        Text(L10n.tr("Compact Two-Line", "双行紧凑", lang: lang)).tag(MenuBarDisplayStyle.twoLinePills)
                        Text(L10n.tr("Mini Bars", "迷你进度条", lang: lang)).tag(MenuBarDisplayStyle.miniBars)
                        Text(L10n.tr("Tightest Quota", "最紧缺单项", lang: lang)).tag(MenuBarDisplayStyle.singleBottleneck)
                        Text(L10n.tr("Today's Tokens", "今日消耗", lang: lang)).tag(MenuBarDisplayStyle.todayTokens)
                        Text(L10n.tr("Icon Only", "仅图标", lang: lang)).tag(MenuBarDisplayStyle.iconOnly)
                    }.labelsHidden().pickerStyle(.menu).frame(width: 170)
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(
                    label: L10n.tr("Monochrome Menu Bar", "菜单栏单色显示", lang: lang),
                    subtitle: isTodayTokensStyle ? L10n.tr("Always monochrome in Today's Tokens mode", "「今日消耗」模式下固定为单色", lang: lang) : nil,
                    palette: palette
                ) { SettingsSwitch(isOn: $store.preferences.useSystemMenuBarTextColor, isDisabled: isTodayTokensStyle, palette: palette) }
            }

            SettingsCardGroup(
                title: L10n.tr("Popover Layout & Modules", "面板布局与模块", lang: lang),
                footer: L10n.tr("Choose Stacked for an all-in-one view or Tabbed to switch sections. At least one module must remain enabled.", "平铺展开适合一屏总览，标签分页适合在各模块间快速切换；至少需保留一个启用模块。", lang: lang),
                palette: palette
            ) {
                SettingsRow(label: L10n.tr("Layout Mode", "布局模式", lang: lang), palette: palette) {
                    TokenBarSegmentedControl(
                        options: [PanelLayoutMode.stacked, .tabbed], selection: $store.preferences.panelLayoutMode,
                        titleForOption: { $0 == .stacked ? L10n.tr("Stacked", "平铺展开", lang: lang) : L10n.tr("Tabbed", "标签分页", lang: lang) },
                        palette: palette, height: 25, horizontalPadding: 11, fontSize: 11.5
                    )
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(label: L10n.tr("Subscription Quotas", "订阅配额", lang: lang), palette: palette) {
                    SettingsSwitch(isOn: Binding(get: { store.preferences.showQuotasSection }, set: { store.setModuleEnabled(.quotas, $0) }), isDisabled: store.preferences.showQuotasSection && enabledCount <= 1, palette: palette)
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(label: L10n.tr("Token Usage", "用量统计", lang: lang), palette: palette) {
                    SettingsSwitch(isOn: Binding(get: { store.preferences.showTokensSection }, set: { store.setModuleEnabled(.tokens, $0) }), isDisabled: store.preferences.showTokensSection && enabledCount <= 1, palette: palette)
                }
                SettingsRowDivider(palette: palette)
                SettingsRow(label: L10n.tr("Session Relay", "跨端接力", lang: lang), palette: palette) {
                    SettingsSwitch(isOn: Binding(get: { store.preferences.showSessionsSection }, set: { store.setModuleEnabled(.sessions, $0) }), isDisabled: store.preferences.showSessionsSection && enabledCount <= 1, palette: palette)
                }
            }
        }
    }

    private var aboutPane: some View {
        let ver = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        let verNum = build.isEmpty ? ver : "\(ver) (\(build))"
        let verLabel = L10n.tr("Version \(verNum)", "版本 \(verNum)", lang: lang)
        return SettingsCardGroup(title: L10n.tr("Application", "应用信息", lang: lang), footer: nil, palette: palette) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 64, height: 64)
                VStack(spacing: 3) {
                    Text("Odo").font(.system(size: 17, weight: .semibold)).foregroundStyle(palette.primaryInk)
                    Text(verLabel).font(.system(size: 11.5, weight: .medium).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                }
                Text(L10n.tr("Native macOS menu bar app for AI quotas, token ledger, and cross-agent session relay.", "原生 macOS AI 额度监控、Token 账本与跨端会话接力。", lang: lang))
                    .font(.system(size: 12)).foregroundStyle(palette.secondaryInk).multilineTextAlignment(.center)
                Text(L10n.tr("Claude · Codex · Antigravity · Magpie · 20+ Providers", "Claude · Codex · Antigravity · Magpie · 20+ 服务商", lang: lang))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(palette.tertiaryInk).padding(.top, 2)
            }.frame(maxWidth: .infinity).padding(.vertical, 22).padding(.horizontal, 16)
        }
    }
}

// MARK: - Settings Primitives

struct SettingsRowDivider: View {
    let palette: TokenBarPalette
    var body: some View { Rectangle().fill(palette.hairline).frame(height: 0.75).padding(.horizontal, 14) }
}

struct SettingsCardGroup<Content: View>: View {
    let title: String; let footer: String?; let palette: TokenBarPalette; @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(palette.primaryInk).padding(.leading, 3)
            VStack(spacing: 0) { content() }.odoCard(palette: palette, radius: 10)
            if let footer { Text(footer).font(.system(size: 11)).foregroundStyle(palette.secondaryInk).padding(.leading, 3) }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let label: String; var subtitle: String? = nil; let palette: TokenBarPalette; @ViewBuilder let control: () -> Control
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 12.5)).foregroundStyle(palette.primaryInk)
                if let subtitle { Text(subtitle).font(.system(size: 11)).foregroundStyle(palette.secondaryInk) }
            }
            Spacer(minLength: 10)
            control()
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }
}

struct SettingsSwitch: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isOn: Bool
    var isDisabled: Bool = false
    let palette: TokenBarPalette
    var body: some View {
        Button { guard !isDisabled else { return }; withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { isOn.toggle() } } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? palette.accent : palette.meterTrack)
                    .overlay(Capsule().strokeBorder(isOn ? Color.clear : palette.cardBorderHover, lineWidth: 0.75)).frame(width: 34, height: 19)
                Circle().fill(isOn ? palette.accentOnFillInk : Color.white)
                    .shadow(color: Color.black.opacity(0.20), radius: 1.5, y: 0.75).frame(width: 15, height: 15).padding(.horizontal, 2)
            }.contentShape(Capsule()).opacity(isDisabled ? 0.45 : 1.0)
        }.buttonStyle(.plain).disabled(isDisabled).accessibilityAddTraits(.isButton).accessibilityValue(isOn ? "On" : "Off")
    }
}

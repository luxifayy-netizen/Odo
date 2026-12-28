// INPUT: MonitorStore observable state, MainUsageDashboardView, MainQuotasView, MainSessionsView, and TokenBarPalette.
// OUTPUT: Desktop Main Window shell (920×664pt, min 800×580pt) with collapsible SF Symbols sidebar, contextual toolbar, and toast overlay.
// POS: Surface 2 Desktop Main Window shell in Sources/TokenMonitorApp/Views/MainWindowView.swift.

import SwiftUI
import TokenMonitorCore

public enum MainWindowTab: String, CaseIterable, Identifiable {
    case usage, quotas, sessions
    public var id: String { rawValue }

    func title(lang: AppLanguage) -> String {
        switch self {
        case .usage: return L10n.tr("Usage", "用量统计", lang: lang)
        case .quotas: return L10n.tr("Quotas", "订阅配额", lang: lang)
        case .sessions: return L10n.tr("Sessions", "跨端接力", lang: lang)
        }
    }

    var icon: TokenBarIconKind {
        switch self {
        case .usage: return .usage
        case .quotas: return .quotas
        case .sessions: return .relay
        }
    }
}

public struct MainWindowView: View {
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    @State private var selectedTab: MainWindowTab
    @State private var hoveredTab: MainWindowTab? = nil
    @State private var isSidebarVisible = true
    @State private var sidebarToggleHovered = false
    @State private var settingsBtnHovered = false
    @State private var themeBtnHovered = false
    @State private var addBtnHovered = false
    @Namespace private var sidebarNamespace
    @State private var showingAddProviderSheet = false
    @State private var sessionSearchText = ""
    @State private var sessionSourceFilter: SessionSourceFilter = .all

    private var initialExpandedQuotaID: String?
    private var initialExpandHiddenProviders: Bool
    private static let usageRanges: [TokenTimeRange] = [.today, .sevenDays, .thirtyDays, .allTime]

    public init(store: MonitorStore, initialTab: MainWindowTab = .usage, initialExpandedQuotaID: String? = nil, initialExpandHiddenProviders: Bool = false) {
        self.store = store; self._selectedTab = State(initialValue: initialTab)
        self.initialExpandedQuotaID = initialExpandedQuotaID; self.initialExpandHiddenProviders = initialExpandHiddenProviders
    }

    private var lang: AppLanguage { store.lang }
    private var palette: TokenBarPalette { ThemeTokens.palette(for: store.preferences.appearance, accent: store.preferences.accentColor, systemScheme: systemScheme) }
    private var appVersion: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0" }

    public var body: some View {
        HStack(spacing: 0) {
            if isSidebarVisible {
                sidebar
                    .frame(width: UILayoutMetrics.mainSidebarWidth).frame(maxHeight: .infinity)
                    .background(palette.sidebarSurface).transition(.move(edge: .leading).combined(with: .opacity))
                Rectangle().fill(palette.sidebarDivider).frame(width: 1).frame(maxHeight: .infinity)
            }
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(palette.canvas)
                .overlay(alignment: .bottom) {
                    if let msg = store.statusMessage {
                        StatusToastPill(message: msg, palette: palette, fontSize: 11.5, hPad: 12, vPad: 6)
                            .padding(.bottom, 18).transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.statusMessage?.text)
        }
        .background(palette.canvas)
        .background {
            Group {
                Button("") { selectedTab = .usage }.keyboardShortcut("1", modifiers: .command)
                Button("") { selectedTab = .quotas }.keyboardShortcut("2", modifiers: .command)
                Button("") { selectedTab = .sessions }.keyboardShortcut("3", modifiers: .command)
                Button("") { Task { await store.refreshAll(forceSlowCLI: true) } }.keyboardShortcut("r", modifiers: .command)
                Button("") { store.openSettings(tab: .general) }.keyboardShortcut(",", modifiers: .command)
                Button("") { showingAddProviderSheet = true }.keyboardShortcut("n", modifiers: .command)
            }
            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .frame(minWidth: UILayoutMetrics.mainWindowMinSize.width, maxWidth: .infinity, minHeight: UILayoutMetrics.mainWindowMinSize.height, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear { consumeRequestedNavigation() }
        .onChange(of: store.requestedMainTab) { _, _ in consumeRequestedNavigation() }
        .onChange(of: store.requestedAddProviderSheet) { _, _ in consumeRequestedNavigation() }
        .sheet(isPresented: $showingAddProviderSheet) { AddProviderSheet(store: store, palette: palette, editingConfig: nil) { showingAddProviderSheet = false } }
        .preferredColorScheme(store.preferences.appearance == .system ? nil : (palette.isDark ? .dark : .light))
    }

    private func consumeRequestedNavigation() {
        if let req = store.requestedMainTab { selectedTab = req; store.requestedMainTab = nil }
        if store.requestedAddProviderSheet { store.requestedAddProviderSheet = false; showingAddProviderSheet = true }
    }

    // MARK: - Left Sidebar

    private var sidebarToggleButton: some View {
        Button { withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.9)) { isSidebarVisible.toggle() } } label: {
            Image(systemName: "sidebar.left").font(.system(size: 13.5))
                .foregroundStyle(sidebarToggleHovered ? palette.primaryInk : palette.secondaryInk)
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(sidebarToggleHovered ? palette.rowHover : Color.clear))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain).onHover { sidebarToggleHovered = $0 }
        .odoTooltip(isSidebarVisible ? L10n.tr("Hide Sidebar", "收起侧边栏", lang: lang) : L10n.tr("Show Sidebar", "展开侧边栏", lang: lang), palette: palette, edge: .bottom)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { sidebarToggleButton; Spacer() }.frame(height: 26).padding(.leading, 76).padding(.top, 14)
            HStack(spacing: 10) {
                TokenBarBrandBadge(palette: palette, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Odo").font(.system(size: 15.5, weight: .bold)).foregroundStyle(palette.primaryInk)
                    Text("v\(appVersion)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                }
            }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 16)

            VStack(alignment: .leading, spacing: 3) { ForEach(MainWindowTab.allCases) { sidebarButton($0) } }.padding(.horizontal, 12)
            Spacer(minLength: 12)

            HStack(spacing: 6) {
                Button { store.openSettings(tab: .general) } label: {
                    HStack(spacing: 7) {
                        TokenBarIcon(.settings, palette: palette, tone: settingsBtnHovered ? .accent : .muted, size: 14.5)
                        Text(L10n.tr("Settings", "设置", lang: lang)).font(.system(size: 13)).foregroundStyle(settingsBtnHovered ? palette.primaryInk : palette.secondaryInk)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(settingsBtnHovered ? palette.rowHover : Color.clear))
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }.buttonStyle(.plain).onHover { settingsBtnHovered = $0 }
                Spacer()
                Button { store.toggleLightDark() } label: {
                    TokenBarIcon(palette.isDark ? .sun : .moon, palette: palette, tone: themeBtnHovered ? .accent : .muted, size: 14.5)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(themeBtnHovered ? palette.rowHover : Color.clear))
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain).onHover { themeBtnHovered = $0 }
                .odoTooltip(palette.isDark ? L10n.tr("Switch to Light Theme", "切换浅色主题", lang: lang) : L10n.tr("Switch to Dark Theme", "切换深色主题", lang: lang), palette: palette, edge: .top)
            }.padding(.horizontal, 12).padding(.bottom, 12)
        }
    }

    private func sidebarButton(_ tab: MainWindowTab) -> some View {
        let isSelected = selectedTab == tab, isHovered = hoveredTab == tab
        let badgeCount: Int? = switch tab {
        case .quotas: store.visibleProviderCount > 0 ? store.visibleProviderCount : nil
        case .sessions: { let n = store.relay.projects.reduce(0) { $0 + $1.sessions.filter { $0.status != "mirror" }.count }; return n > 0 ? n : nil }()
        case .usage: nil
        }
        return Button { withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) { selectedTab = tab } } label: {
            HStack(spacing: 10) {
                TokenBarIcon(tab.icon, palette: palette, tone: isSelected ? .accent : .muted, size: 16)
                Text(tab.title(lang: lang)).font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.primaryInk : (isHovered ? palette.primaryInk.opacity(0.88) : palette.secondaryInk))
                Spacer()
                if let badgeCount { Text("\(badgeCount)").font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(palette.tertiaryInk) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background {
                if isSelected { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.sidebarSelectedBg).matchedGeometryEffect(id: "sidebarActivePill", in: sidebarNamespace) }
                else if isHovered { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.rowHover) }
            }.contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
        .onHover { over in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.13)) { hoveredTab = over ? tab : (hoveredTab == tab ? nil : hoveredTab) } }
    }

    // MARK: - Detail Pane & Contextual Toolbar

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                if !isSidebarVisible { sidebarToggleButton }
                Text(selectedTab.title(lang: lang)).font(.system(size: 17, weight: .semibold)).foregroundStyle(palette.primaryInk).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                contextualToolbarControl
                Rectangle().fill(palette.hairline).frame(width: 0.75, height: 13).padding(.horizontal, 1)
                DSDockButton(icon: .refresh, palette: palette, spinOnClick: true, tooltipEdge: .bottom, helpText: L10n.formatSyncTooltip(lastUpdatedAt: store.lastUpdatedAt, refreshIntervalSeconds: store.preferences.refreshIntervalSeconds, lang: lang)) {
                    Task { await store.refreshAll(forceSlowCLI: true) }
                }
                if selectedTab == .quotas {
                    Button { showingAddProviderSheet = true } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus").font(.system(size: 10.5, weight: .bold))
                            Text(L10n.tr("Add", "添加", lang: lang)).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundStyle(palette.accentOnFillInk).padding(.horizontal, 10).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.accent.opacity(addBtnHovered ? 0.88 : 1.0)))
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(TactilePressButtonStyle(pressedScale: 0.97)).fixedSize(horizontal: true, vertical: false)
                    .onHover { addBtnHovered = $0 }
                    .odoTooltip(L10n.tr("Add plan quota, vendor balance, or relay provider", "添加套餐额度、模型厂商余额或中转站监控", lang: lang), palette: palette, edge: .bottom)
                }
            }
            .padding(.leading, isSidebarVisible ? 20 : 76).padding(.trailing, 20).padding(.top, 14).padding(.bottom, 12)
            Rectangle().fill(palette.hairline).frame(height: 0.75)

            if selectedTab == .sessions {
                MainSessionsFilterBar(searchText: $sessionSearchText, sourceFilter: $sessionSourceFilter, palette: palette, lang: lang)
                    .padding(.horizontal, 20).padding(.vertical, 9).background(palette.canvas)
                Rectangle().fill(palette.hairline).frame(height: 0.75)
            }

            ZStack(alignment: .topLeading) {
                ScrollView {
                    MainUsageDashboardView(store: store, palette: palette)
                        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 20)
                }
                .opacity(selectedTab == .usage ? 1 : 0)
                .allowsHitTesting(selectedTab == .usage)
                .zIndex(selectedTab == .usage ? 1 : 0)

                ScrollView {
                    MainQuotasView(
                        store: store, palette: palette,
                        initialExpandedRowID: initialExpandedQuotaID,
                        initialHiddenExpanded: initialExpandHiddenProviders
                    )
                    .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 20)
                }
                .opacity(selectedTab == .quotas ? 1 : 0)
                .allowsHitTesting(selectedTab == .quotas)
                .zIndex(selectedTab == .quotas ? 1 : 0)

                ScrollView {
                    MainSessionsView(store: store, palette: palette, searchText: $sessionSearchText, sourceFilter: $sessionSourceFilter)
                        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 20)
                }
                .opacity(selectedTab == .sessions ? 1 : 0)
                .allowsHitTesting(selectedTab == .sessions)
                .zIndex(selectedTab == .sessions ? 1 : 0)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selectedTab)
        }
    }

    @ViewBuilder
    private var contextualToolbarControl: some View {
        switch selectedTab {
        case .usage:
            HStack(spacing: 6) {
                TokenBarSegmentedControl(options: Self.usageRanges, selection: $store.selectedDashboardRange, titleForOption: { $0.localizedShortLabel(lang: lang) }, palette: palette, height: 26, horizontalPadding: 9.5, fontSize: 11.5)
                TokenBarSegmentedControl(options: CurrencyDisplayMode.allCases, selection: $store.preferences.displayCurrency, titleForOption: \.code, palette: palette, height: 26, horizontalPadding: 8, fontSize: 11)
            }
        case .quotas:
            TokenBarSegmentedControl(options: [QuotaMetricMode.remaining, .used], selection: $store.preferences.quotaMetricMode, titleForOption: { $0 == .remaining ? L10n.tr("Left", "剩余", lang: lang) : L10n.tr("Used", "已用", lang: lang) }, palette: palette, height: 26, horizontalPadding: 9, fontSize: 11.5)
        case .sessions:
            HStack(spacing: 2) {
                ForEach(RelayViewMode.allCases) { mode in
                    let active = store.preferences.relayViewMode == mode
                    Button { store.preferences.relayViewMode = mode } label: {
                        Image(systemName: mode == .byProject ? "folder" : "clock").font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? palette.primaryInk : palette.secondaryInk).frame(width: 25, height: 21)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? (palette.isDark ? Color.white.opacity(0.12) : palette.cardSurface) : Color.clear)
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(active && palette.isDark ? Color.white.opacity(0.10) : Color.clear, lineWidth: 0.5))
                                    .shadow(color: active && !palette.isDark ? Color.black.opacity(0.06) : .clear, radius: 1, y: 0.5)
                            ).contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .odoTooltip(mode == .byProject ? L10n.tr("Group by Project", "按项目分组", lang: lang) : L10n.tr("Sort by Timeline", "按时间排序", lang: lang), palette: palette, edge: .bottom)
                }
            }.padding(2.5).frame(height: 26).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.insetSurface))
        }
    }
}

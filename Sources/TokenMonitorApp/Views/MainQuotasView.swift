// INPUT: MonitorStore native & external quota snapshots, TokenBarPalette, SmoothQuotaBar, ProviderIconTile, PaceAssessment, and Antigravity shared components.
// OUTPUT: Desktop-native 2/3-column Bento Quotas workspace (DesktopQuotaCard) with flat precision cards, visible 5h/7d windows + Pace pills, Antigravity pool strip, and click-to-expand details.
// POS: Surface 2 Quotas tab in Sources/TokenMonitorApp/Views/MainQuotasView.swift.

import AppKit
import SwiftUI
import TokenMonitorCore

private struct QuotaCanvasWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct MainQuotasView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    let palette: TokenBarPalette

    @State private var expandedRowID: String?
    @State private var editingConfig: CustomProviderConfig? = nil
    @State private var canvasWidth: CGFloat = 700
    @State private var isHiddenSectionExpanded: Bool
    @State private var hiddenHeaderHovered = false

    init(
        store: MonitorStore,
        palette: TokenBarPalette,
        initialExpandedRowID: String? = nil,
        initialHiddenExpanded: Bool = false
    ) {
        self.store = store
        self.palette = palette
        self._expandedRowID = State(initialValue: initialExpandedRowID)
        self._isHiddenSectionExpanded = State(initialValue: initialHiddenExpanded)
    }

    private var lang: AppLanguage { store.lang }
    private var columnCount: Int { canvasWidth >= 900 ? 3 : 2 }

    var body: some View {
        let items = store.orderedVisibleQuotaItems
        let hiddenItems = store.orderedHiddenQuotaItems

        VStack(alignment: .leading, spacing: 14) {
            if items.isEmpty {
                emptyStateCard(hasHiddenProviders: !hiddenItems.isEmpty)
            } else {
                adaptiveBentoGrid(items: items, columns: columnCount, isHidden: false)
            }

            if !hiddenItems.isEmpty {
                hiddenProvidersSection(hiddenItems: hiddenItems)
            }
        }
        .background(GeometryReader { Color.clear.preference(key: QuotaCanvasWidthKey.self, value: $0.size.width) })
        .onPreferenceChange(QuotaCanvasWidthKey.self) { w in if w > 100 && abs(w - canvasWidth) > 4 { canvasWidth = w } }
        .onChange(of: hiddenItems.isEmpty) { _, isEmpty in
            if isEmpty && isHiddenSectionExpanded { isHiddenSectionExpanded = false }
        }
        .sheet(item: $editingConfig) { cfg in
            AddProviderSheet(store: store, palette: palette, editingConfig: cfg) { editingConfig = nil }
        }
    }

    private func toggleHiddenSection() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.20)) {
            isHiddenSectionExpanded.toggle()
        }
    }

    private func hiddenProvidersSection(hiddenItems: [MonitorStore.OrderedQuotaItem]) -> some View {
        let hiddenCount = hiddenItems.count
        let headerTitle = hiddenCount == 1
            ? L10n.tr("1 hidden provider", "已隐藏 1 个服务商", lang: lang)
            : L10n.tr("\(hiddenCount) hidden providers", "已隐藏 \(hiddenCount) 个服务商", lang: lang)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button(action: toggleHiddenSection) {
                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 11))
                            .foregroundStyle(hiddenHeaderHovered ? palette.secondaryInk : palette.tertiaryInk)
                        Text(headerTitle)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(hiddenHeaderHovered ? palette.primaryInk : palette.secondaryInk)
                        Spacer(minLength: 4)
                    }
                    .frame(minHeight: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isHiddenSectionExpanded && hiddenCount > 1 {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            store.restoreAllHiddenProviders()
                            isHiddenSectionExpanded = false
                        }
                    } label: {
                        Text(L10n.tr("Restore All", "全部恢复", lang: lang))
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(palette.accent)
                            .padding(.horizontal, 8).padding(.vertical, 3.5)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.accentSoft))
                    }
                    .buttonStyle(TactilePressButtonStyle(pressedScale: 0.97))
                    .transition(.opacity)
                }

                Button(action: toggleHiddenSection) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(hiddenHeaderHovered ? palette.primaryInk : palette.tertiaryInk)
                        .rotationEffect(.degrees(isHiddenSectionExpanded ? 180 : 0))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 13).padding(.trailing, 9).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.cardSurface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(hiddenHeaderHovered ? palette.cardBorderHover : palette.cardBorder, lineWidth: 1))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hiddenHeaderHovered)
            .onHover { hiddenHeaderHovered = $0 }
            .zIndex(1)
            .odoTooltip(
                isHiddenSectionExpanded
                    ? L10n.tr("Click to collapse", "点击收起", lang: lang)
                    : L10n.tr("Click to expand hidden providers", "点击展开已隐藏的服务商", lang: lang),
                palette: palette
            )

            if isHiddenSectionExpanded {
                adaptiveBentoGrid(items: hiddenItems, columns: columnCount, isHidden: true)
                    .zIndex(0)
                    .transition(.opacity)
            }
        }
    }

    private func adaptiveBentoGrid(items: [MonitorStore.OrderedQuotaItem], columns: Int, isHidden: Bool) -> some View {
        let cols = max(2, min(3, columns))
        return HStack(alignment: .top, spacing: 12) {
            ForEach(0..<cols, id: \.self) { colIdx in
                let colItems = items.enumerated().compactMap { $0.offset % cols == colIdx ? $0.element : nil }
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(colItems) { quotaCardView($0, isHidden: isHidden) }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private func quotaCardView(_ item: MonitorStore.OrderedQuotaItem, isHidden: Bool = false) -> some View {
        let rowID = item.id
        let isPinned = store.isQuotaItemPinned(item)
        let isExpanded = expandedRowID == rowID
        let togglePin: () -> Void = { withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) { store.togglePinQuotaItem(item) } }
        let toggleExp: () -> Void = { withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.92)) { expandedRowID = (expandedRowID == rowID) ? nil : rowID } }
        let hideAction: (() -> Void)? = isHidden ? nil : { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { store.hideQuotaItem(item) } }
        let restoreAction: (() -> Void)? = isHidden ? { withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.90)) { store.unhideQuotaItem(item) } } : nil

        switch item {
        case .native(let provider):
            DesktopQuotaCard(
                source: .native(provider: provider, snapshot: store.quotas[provider]),
                isPinned: isPinned, isHidden: isHidden, isExpanded: isExpanded, isSwitching: store.isPerformingAction,
                isAddingAccount: provider == .antigravity && store.isAddingAntigravityAccount,
                metricMode: store.preferences.quotaMetricMode,
                nearThreshold: store.preferences.criticalThresholdPercent,
                warnThreshold: store.preferences.warningThresholdPercent,
                palette: palette, lang: lang,
                onToggleExpand: toggleExp, onTogglePin: togglePin, onHide: hideAction, onRestore: restoreAction,
                onSwitchAccount: { store.switchAgyxAccount($0) },
                onAddAccount: provider == .antigravity ? { store.addAntigravityAccount() } : nil,
                onImportAccount: provider == .antigravity ? { store.importCurrentAntigravityAccount() } : nil,
                onRemoveAccount: provider == .antigravity ? { store.removeAntigravityAccount(email: $0) } : nil
            )
        case .external(let snap):
            let cfg = store.preferences.customProviders.first { snap.id == "custom:\($0.id)" || snap.id.hasPrefix("custom:\($0.id):") || snap.id == $0.id }
            DesktopQuotaCard(
                source: .external(snap), isPinned: isPinned, isHidden: isHidden, isExpanded: isExpanded,
                isSwitching: false, isAddingAccount: false,
                metricMode: store.preferences.quotaMetricMode,
                nearThreshold: store.preferences.criticalThresholdPercent,
                warnThreshold: store.preferences.warningThresholdPercent,
                palette: palette, lang: lang,
                onToggleExpand: toggleExp, onTogglePin: togglePin,
                onEdit: cfg.map { c in { editingConfig = c } },
                onHide: hideAction, onRestore: restoreAction,
                onRemove: cfg.map { c in { confirmRemoveProvider(c) } }
            )
        }
    }

    private func confirmRemoveProvider(_ cfg: CustomProviderConfig) {
        let name = cfg.displayName.isEmpty ? cfg.kind.displayName : cfg.displayName
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("Remove \(name)?", "移除 \(name)？", lang: lang)
        alert.informativeText = L10n.tr("This removes \(name) and deletes its saved credentials from Keychain.", "将移除 \(name) 并从钥匙串中删除其已保存的密钥。", lang: lang)
        alert.addButton(withTitle: L10n.tr("Remove", "移除", lang: lang))
        alert.addButton(withTitle: L10n.tr("Cancel", "取消", lang: lang))
        if alert.runModal() == .alertFirstButtonReturn { store.removeCustomProvider(id: cfg.id) }
    }

    private func emptyStateCard(hasHiddenProviders: Bool) -> some View {
        let onlyActive = store.preferences.showOnlyActiveProviders
        return VStack(spacing: 10) {
            TokenBarIcon(.quotas, palette: palette, tone: .accent, size: 26)
            Text(
                (!onlyActive && hasHiddenProviders)
                    ? L10n.tr("All providers are hidden", "所有服务商均已隐藏", lang: lang)
                    : L10n.tr("No active providers right now", "当前没有活跃服务商", lang: lang)
            )
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.primaryInk)
            Text(
                hasHiddenProviders
                    ? L10n.tr("Expand hidden providers below to restore, or add a new provider.", "可展开下方已隐藏服务商恢复显示，或直接添加新的服务商。", lang: lang)
                    : L10n.tr("Show all providers or add a plan, API balance, or relay provider.", "可以切换显示全部服务商，或直接添加套餐、厂商余额或中转站监控。", lang: lang)
            )
                .font(.system(size: 12)).foregroundStyle(palette.secondaryInk)
            HStack(spacing: 8) {
                if hasHiddenProviders {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            store.restoreAllHiddenProviders()
                            isHiddenSectionExpanded = false
                        }
                    } label: {
                        Text(L10n.tr("Restore All", "全部恢复", lang: lang))
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.primaryInk)
                            .padding(.horizontal, 13).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.insetSurface))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
                    }.buttonStyle(.plain)
                }
                if onlyActive {
                    Button { store.setShowOnlyActiveProviders(false) } label: {
                        Text(L10n.tr("Show All Providers", "显示全部服务商", lang: lang))
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.primaryInk)
                            .padding(.horizontal, 13).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.insetSurface))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
                    }.buttonStyle(.plain)
                }
                Button { store.openAddProviderSheet() } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "plus").font(.system(size: 10.5, weight: .bold))
                        Text(L10n.tr("Add Provider", "添加服务商", lang: lang)).font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(palette.accent).padding(.horizontal, 13).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.accentSoft))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.accent.opacity(0.24), lineWidth: 1))
                }.buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 36).odoCard(palette: palette)
    }
}

// MARK: - Unified Desktop Bento Quota Card (Native + External)

private struct DesktopQuotaCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let source: QuotaCardSource
    let isPinned: Bool
    var isHidden: Bool = false
    let isExpanded, isSwitching, isAddingAccount: Bool
    let metricMode: QuotaMetricMode
    var nearThreshold: Double = 90.0
    var warnThreshold: Double = 75.0
    let palette: TokenBarPalette
    let lang: AppLanguage
    let onToggleExpand, onTogglePin: () -> Void
    var onEdit: (() -> Void)? = nil
    var onHide: (() -> Void)? = nil
    var onRestore: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
    var onSwitchAccount: ((String) -> Void)? = nil
    var onAddAccount: (() -> Void)? = nil
    var onImportAccount: (() -> Void)? = nil
    var onRemoveAccount: ((String) -> Void)? = nil

    @State private var hovered = false
    @State private var accountSwitcherHovered = false
    @State private var revealFullAccount = false
    @State private var inspectedKey: String? = nil

    private struct WindowRowData: Identifiable {
        let id, title: String
        let usedPercent: Double?
        let resetsAt: Date?
        let durationSeconds: TimeInterval
        let level: QuotaHealthLevel
        let pace: PaceAssessment?
        var metaOverride: String? = nil
    }

    private struct CardModel {
        let slug, title: String
        let planLabel, fullAccount, sourceName, errorMessage, balanceHero, planRaw: String?
        let isAntigravity, isBalanceOnly, hasExpandableDetails: Bool
        let effectiveLevel: QuotaHealthLevel
        let heroPercent: Double?
        let windowRows: [WindowRowData]
        let balanceMetrics, overflowMetrics: [ProviderMetricLine]
        let sortedAccounts: [AgyxAccountQuota]
        let activeAccount, selectedAccount: AgyxAccountQuota?
        let currentKey: String?
        let nativeSnapshot: ProviderQuotaSnapshot?
    }

    private func buildModel() -> CardModel {
        let toDisp: (Double) -> Double = { u in let c = max(0, min(100, u)); return metricMode == .remaining ? 100 - c : c }
        switch source {
        case .native(let provider, let snap):
            let accounts = (snap?.agyxAccounts ?? []).sorted { ($0.isCurrent ? 0 : 1) < ($1.isCurrent ? 0 : 1) }
            let active = accounts.first(where: \.isCurrent) ?? accounts.first
            let selected = accounts.first(where: { $0.accountKey == inspectedKey }) ?? active
            var rows: [WindowRowData] = []
            if provider == .antigravity, let acct = active {
                if let u5 = acct.fiveHourUsedPercent {
                    rows.append(WindowRowData(id: "5h", title: L10n.tr("5h Window", "5h 窗口", lang: lang), usedPercent: u5, resetsAt: acct.fiveHourResetsAt, durationSeconds: 18_000, level: QuotaHealthLevel.from(usedPercent: u5, nearThreshold: nearThreshold, warnThreshold: warnThreshold), pace: PaceAssessment.evaluate(usedPercent: u5, resetsAt: acct.fiveHourResetsAt, windowSeconds: 18_000)))
                }
                if let u7 = acct.weeklyUsedPercent {
                    rows.append(WindowRowData(id: "7d", title: L10n.tr("7d Window", "7d 窗口", lang: lang), usedPercent: u7, resetsAt: acct.weeklyResetsAt, durationSeconds: 604_800, level: QuotaHealthLevel.from(usedPercent: u7, nearThreshold: nearThreshold, warnThreshold: warnThreshold), pace: PaceAssessment.evaluate(usedPercent: u7, resetsAt: acct.weeklyResetsAt, windowSeconds: 604_800)))
                }
            }
            if rows.isEmpty {
                if let f = snap?.fiveHour, let u = f.usedPercent {
                    rows.append(WindowRowData(id: "5h", title: L10n.tr("5h Window", "5h 窗口", lang: lang), usedPercent: u, resetsAt: f.resetsAt, durationSeconds: f.durationSeconds > 0 ? f.durationSeconds : 18_000, level: f.level, pace: f.pace))
                }
                if let w = snap?.weekly, let u = w.usedPercent {
                    rows.append(WindowRowData(id: "7d", title: L10n.tr("7d Window", "7d 窗口", lang: lang), usedPercent: u, resetsAt: w.resetsAt, durationSeconds: w.durationSeconds > 0 ? w.durationSeconds : 604_800, level: w.level, pace: w.pace))
                }
            }
            let hero: WindowRowData? = {
                let r5 = rows.first(where: { $0.id == "5h" }), r7 = rows.first(where: { $0.id == "7d" })
                switch (r5, r7) {
                case let (f?, w?): return (w.level == .exhausted || w.level > f.level) ? w : f
                default: return r5 ?? r7 ?? rows.first
                }
            }()
            let rawAcct = (provider == .antigravity ? (active?.email ?? snap?.accountLabel) : snap?.accountLabel)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let canExp = provider == .antigravity
                ? (!accounts.isEmpty || !buildAntigravityModelRows(snapshot: snap, selectedAccount: selected).isEmpty || onAddAccount != nil)
                : !(snap?.extraBuckets.isEmpty ?? true)
            return CardModel(
                slug: provider.rawValue, title: provider.quotaDisplayName,
                planLabel: cleanPlanLabel(provider == .antigravity ? (active?.planName ?? snap?.planName) : snap?.planName, compact: true),
                fullAccount: rawAcct?.isEmpty == false ? rawAcct : nil, sourceName: snap?.sourceName, errorMessage: nil, balanceHero: nil, planRaw: nil,
                isAntigravity: provider == .antigravity, isBalanceOnly: false, hasExpandableDetails: canExp,
                effectiveLevel: hero?.level ?? snap?.effectiveLevel ?? .unknown,
                heroPercent: hero?.usedPercent.map(toDisp), windowRows: rows, balanceMetrics: [], overflowMetrics: [],
                sortedAccounts: accounts, activeAccount: active, selectedAccount: selected,
                currentKey: accounts.first(where: \.isCurrent)?.accountKey, nativeSnapshot: snap
            )

        case .external(let snap):
            let isBal = !snap.metrics.isEmpty && snap.metrics.allSatisfy { $0.kind == .balance }
            let rawQm = snap.metrics.filter { $0.kind != .balance }, bm = snap.metrics.filter { $0.kind == .balance }
            let qm = rawQm.filter { !$0.isAside } + rawQm.filter(\.isAside)
            let primaryPool = rawQm.filter { !$0.isAside }
            let heroCandidates = primaryPool.isEmpty ? rawQm : primaryPool
            let primary = heroCandidates.max { $0.level != $1.level ? $0.level < $1.level : ($0.usedPercent ?? -1) < ($1.usedPercent ?? -1) }
            let rawAcct = snap.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fullAcct = rawAcct?.isEmpty == false ? rawAcct : nil
            let overflow = qm.count > 2 ? Array(qm.dropFirst(2)) : []
            let rows = qm.prefix(2).map { m -> WindowRowData in
                let dur = externalWindowDuration(for: m.label)
                let pace = dur > 0 ? PaceAssessment.evaluate(usedPercent: m.usedPercent, resetsAt: m.resetsAt, windowSeconds: dur) : nil
                return WindowRowData(
                    id: m.id, title: localizedWindowTitle(m.label, lang: lang), usedPercent: m.usedPercent,
                    resetsAt: m.resetsAt, durationSeconds: dur,
                    level: m.level == .unknown ? QuotaHealthLevel.from(usedPercent: m.usedPercent, nearThreshold: nearThreshold, warnThreshold: warnThreshold) : m.level,
                    pace: pace, metaOverride: m.kind == .countQuota ? m.formattedValue : nil
                )
            }
            return CardModel(
                slug: snap.providerKey, title: snap.displayName, planLabel: cleanPlanLabel(L10n.localizedPlanName(snap.planName, lang: lang), compact: true),
                fullAccount: fullAcct, sourceName: snap.sourceName, errorMessage: snap.errorMessage,
                balanceHero: isBal ? (snap.metrics.first?.formattedValue ?? "—") : nil, planRaw: L10n.localizedPlanName(snap.planName, lang: lang),
                isAntigravity: false, isBalanceOnly: isBal, hasExpandableDetails: !overflow.isEmpty || (!snap.sourceName.isEmpty && fullAcct != nil),
                effectiveLevel: primary?.level ?? snap.effectiveLevel, heroPercent: primary?.usedPercent.map(toDisp),
                windowRows: rows, balanceMetrics: bm, overflowMetrics: overflow,
                sortedAccounts: [], activeAccount: nil, selectedAccount: nil, currentKey: nil, nativeSnapshot: nil
            )
        }
    }

    var body: some View {
        let m = buildModel()
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                headerRow(m)
                Rectangle().fill(palette.hairline).frame(height: 0.75)
                cardBody(m)
                if m.isAntigravity, !m.sortedAccounts.isEmpty || onAddAccount != nil { antigravityPoolStrip(m) }
            }
            .padding(14).contentShape(Rectangle())
            .onTapGesture { if m.hasExpandableDetails { onToggleExpand() } }

            if isExpanded && m.hasExpandableDetails {
                Rectangle().fill(palette.hairline).frame(height: 0.75)
                expandedTray(m).padding(.horizontal, 14).padding(.vertical, 10).background(palette.cardElevated)
            }
        }
        .background(palette.cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(hovered || isExpanded ? palette.cardBorderHover : palette.cardBorder, lineWidth: 1))
        .shadow(color: Color.black.opacity(palette.isDark ? (hovered ? 0.22 : 0) : (hovered ? 0.07 : 0.032)), radius: hovered ? 8 : 3.5, y: hovered ? 3 : 1)
        .opacity(isHidden ? (hovered || isExpanded ? 0.96 : 0.76) : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
        .onHover { hovered = $0 }
        .onChange(of: m.currentKey) { _, _ in inspectedKey = nil }
        .contextMenu {
            if isHidden, let onRestore {
                Button(action: onRestore) {
                    Label(L10n.tr("Show Provider", "恢复显示", lang: lang), systemImage: "eye")
                }
            } else {
                Button(action: onTogglePin) {
                    Label(isPinned ? L10n.tr("Unpin", "取消置顶", lang: lang) : L10n.tr("Pin to Menu Bar", "置顶到菜单栏", lang: lang), systemImage: isPinned ? "pin.slash" : "pin")
                }
            }
            if m.hasExpandableDetails {
                Divider()
                Button(action: onToggleExpand) {
                    Label(isExpanded ? L10n.tr("Hide Details", "收起详情", lang: lang) : L10n.tr("Show Details", "展开详情", lang: lang), systemImage: isExpanded ? "chevron.up" : "chevron.down")
                }
            }
            if onEdit != nil || onHide != nil || onRemove != nil {
                Divider()
                if let onEdit { Button(action: onEdit) { Label(L10n.tr("Edit Configuration…", "编辑配置…", lang: lang), systemImage: "slider.horizontal.3") } }
                if let onHide { Button(action: onHide) { Label(L10n.tr("Hide Provider", "隐藏服务商", lang: lang), systemImage: "eye.slash") } }
                if let onRemove { Button(role: .destructive, action: onRemove) { Label(L10n.tr("Remove Provider", "移除服务商", lang: lang), systemImage: "trash") } }
            }
        }
    }

    private func headerRow(_ m: CardModel) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ProviderIconTile(slug: m.slug, level: m.effectiveLevel, palette: palette, tileSize: 32, iconSize: 17.5, showStatusBadge: false, tintBackground: true).fixedSize()

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(alignment: .center, spacing: 6) {
                    Text(m.title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(palette.primaryInk).lineLimit(1).truncationMode(.tail).layoutPriority(2)
                    if let plan = m.planLabel { compactPlanPill(plan, palette: palette) }
                }
                HStack(spacing: 4) {
                    if let acct = m.fullAccount {
                        AccountRevealButton(fullEmail: acct, revealFull: $revealFullAccount, palette: palette, lang: lang)
                    } else if let src = m.sourceName, !src.isEmpty {
                        Text(L10n.localizedSourceName(src, lang: lang)).font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk).lineLimit(1).truncationMode(.tail)
                    }
                    if m.hasExpandableDetails {
                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(hovered || isExpanded ? palette.secondaryInk : palette.tertiaryInk.opacity(0.7))
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .center, spacing: 6) {
                if let bal = m.balanceHero {
                    Text(bal).font(.system(size: 18.5, weight: .bold).monospacedDigit()).foregroundStyle(heroStatusColor(level: m.effectiveLevel, palette: palette)).lineLimit(1).minimumScaleFactor(0.75)
                } else if let pct = m.heroPercent {
                    let col = heroStatusColor(level: m.effectiveLevel, palette: palette)
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text("\(Int(pct.rounded()))").font(.system(size: 20, weight: .bold).monospacedDigit()).foregroundStyle(col)
                            .contentTransition(.numericText()).animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: Int(pct.rounded()))
                        Text("%").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(col.opacity(0.75))
                    }.lineLimit(1)
                } else {
                    Text("—").font(.system(size: 18, weight: .medium)).foregroundStyle(palette.tertiaryInk)
                }
                if isHidden, let onRestore {
                    DesktopRestoreEyeButton(palette: palette, lang: lang, action: onRestore)
                } else {
                    DesktopPinStarButton(isPinned: isPinned, isCardHovered: hovered, palette: palette, lang: lang, action: onTogglePin)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func cardBody(_ m: CardModel) -> some View {
        if let err = m.errorMessage, !err.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(palette.critInk)
                Text(err).font(.system(size: 11.5)).foregroundStyle(palette.critInk).lineLimit(2)
            }
        } else if m.isBalanceOnly {
            let subMetrics = Array(m.balanceMetrics.dropFirst())
            let fallbackMetrics = subMetrics.isEmpty && (m.planRaw?.isEmpty ?? true) ? m.balanceMetrics : subMetrics
            VStack(alignment: .leading, spacing: 6) {
                ForEach(fallbackMetrics) { metric in
                    HStack(spacing: 8) {
                        Text(L10n.localizedWindowLabel(metric.label, lang: lang)).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.secondaryInk).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(metric.formattedValue ?? "—").font(.system(size: 12.5, weight: .semibold).monospacedDigit()).foregroundStyle(palette.primaryInk).lineLimit(1)
                    }
                }
                if let plan = m.planRaw, !plan.isEmpty {
                    HStack(spacing: 8) {
                        Text(L10n.tr("Plan", "套餐", lang: lang)).font(.system(size: 11.5)).foregroundStyle(palette.tertiaryInk)
                        Spacer(minLength: 4)
                        Text(plan).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.secondaryInk).lineLimit(1)
                    }
                }
            }
        } else if m.windowRows.isEmpty && m.balanceMetrics.isEmpty {
            Text(
                m.nativeSnapshot != nil
                    ? L10n.tr("No active quota window", "暂无活跃配额窗口", lang: lang)
                    : (isHidden
                        ? L10n.tr("Hidden · Click eye icon to restore", "已隐藏 · 点击恢复显示", lang: lang)
                        : L10n.tr("No quota data available", "暂无配额数据", lang: lang))
            )
                .font(.system(size: 11.5)).foregroundStyle(palette.tertiaryInk).padding(.vertical, 2)
        } else {
            let tint = ThemeTokens.appKeyAccent(m.slug)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(m.windowRows) { row in
                    windowMetricRow(row, brandTint: tint)
                }
                if !m.balanceMetrics.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(m.balanceMetrics) { bal in
                            HStack(spacing: 5) {
                                Text(L10n.localizedWindowLabel(bal.label, lang: lang)).font(.system(size: 11)).foregroundStyle(palette.secondaryInk)
                                Text(bal.formattedValue ?? "—").font(.system(size: 11.5, weight: .semibold).monospacedDigit()).foregroundStyle(palette.primaryInk)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.insetSurface))
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func windowMetricRow(_ row: WindowRowData, brandTint: Color) -> some View {
        let displayPct = row.usedPercent.map { u -> Double in let c = max(0, min(100, u)); return metricMode == .remaining ? 100 - c : c }
        let countdown = row.metaOverride ?? row.resetsAt.map { L10n.formatCountdown(to: $0, lang: lang) }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                Text(row.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.primaryInk).lineLimit(1).truncationMode(.tail)
                if let pt = paceLabel(row.pace, lang: lang), let v = row.pace?.verdict {
                    let (ink, bg): (Color, Color) = switch v {
                    case .fast: (palette.warnInk, palette.warnBg)
                    case .comfortable: (palette.okInk, palette.okBg)
                    case .onTrack, .unknown: (palette.neutralPillInk, palette.neutralPillBg)
                    }
                    Text(pt).font(.system(size: 9.5, weight: .medium)).foregroundStyle(ink)
                        .padding(.horizontal, 5.5).padding(.vertical, 1.5).background(Capsule().fill(bg))
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 4)
                if let cd = countdown, !cd.isEmpty {
                    HStack(spacing: 3) {
                        if row.metaOverride == nil { Image(systemName: "clock.arrow.circlepath").font(.system(size: 9.5, weight: .medium)).foregroundStyle(palette.tertiaryInk) }
                        Text(cd).font(.system(size: 11).monospacedDigit()).foregroundStyle(palette.secondaryInk)
                    }
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    .odoTooltip(L10n.formatResetTime(to: row.resetsAt, lang: lang) ?? "", palette: palette)
                }
                Text(displayPct.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(heroStatusColor(level: row.level, palette: palette))
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false).frame(minWidth: 36, alignment: .trailing)
            }
            SmoothQuotaBar(
                usedPercent: row.usedPercent, resetsAt: row.resetsAt, windowDurationSec: row.durationSeconds,
                metricMode: metricMode, level: row.level, palette: palette, height: 6,
                barColorOverride: row.level < .warning ? brandTint : nil
            )
        }
    }

    private func antigravityPoolStrip(_ m: CardModel) -> some View {
        let count = m.sortedAccounts.count
        let btnTitle = count > 1 ? L10n.tr("Switch", "切换", lang: lang) : L10n.tr("Manage", "管理", lang: lang)
        return HStack(spacing: 6) {
            Circle().fill(count > 0 ? ThemeTokens.activeAccountDot : palette.tertiaryInk.opacity(0.45)).frame(width: 6, height: 6)
            Text(count == 1 ? L10n.tr("1 account", "1 个账号", lang: lang) : L10n.tr("\(count) accounts", "\(count) 个账号", lang: lang))
                .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(palette.primaryInk).fixedSize(horizontal: true, vertical: false)
            if let active = m.activeAccount {
                Text("·").font(.system(size: 11)).foregroundStyle(palette.tertiaryInk)
                Text(revealFullAccount ? active.email : AccountMasker.mask(active.email))
                    .font(.system(size: 11)).foregroundStyle(palette.secondaryInk).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            NativeMenuTrigger(isDisabled: isSwitching) { buildAccountMenu(m.sortedAccounts) } label: {
                HStack(spacing: 3) {
                    Text(btnTitle).font(.system(size: 10.5, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(palette.accent).padding(.horizontal, 7).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(palette.accentSoft))
            }.fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: UILayoutMetrics.insetRadius, style: .continuous).fill(palette.insetSurface))
    }

    @ViewBuilder
    private func expandedTray(_ m: CardModel) -> some View {
        if m.isAntigravity {
            AntigravityDisclosureTray(
                snapshot: m.nativeSnapshot, accounts: m.sortedAccounts, selectedAccount: m.selectedAccount,
                inspectedKey: $inspectedKey, revealFullAccount: $revealFullAccount,
                metricMode: metricMode, nearThreshold: nearThreshold, warnThreshold: warnThreshold,
                isSwitching: isSwitching, isAddingAccount: isAddingAccount,
                palette: palette, lang: lang, spacing: 8,
                onSwitchAccount: onSwitchAccount, onAddAccount: onAddAccount, onRemoveAccount: onRemoveAccount
            )
        } else if let snap = m.nativeSnapshot {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(snap.extraBuckets) { b in
                    DisclosureMetricLine(label: "\(b.groupName) · \(b.windowLabel)", usedPercent: b.usedPercent, resetsAt: b.resetsAt, nearThreshold: nearThreshold, warnThreshold: warnThreshold, metricMode: metricMode, palette: palette, lang: lang)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(m.overflowMetrics) { ov in
                    DisclosureMetricLine(
                        label: ov.label, usedPercent: ov.usedPercent, resetsAt: ov.resetsAt,
                        metaOverride: ov.kind == .countQuota ? ov.formattedValue : nil,
                        balanceValue: ov.kind == .balance ? (ov.formattedValue ?? "—") : nil,
                        levelOverride: ov.level, nearThreshold: nearThreshold, warnThreshold: warnThreshold,
                        metricMode: metricMode, palette: palette, lang: lang
                    )
                }
                if let src = m.sourceName, !src.isEmpty, m.fullAccount != nil {
                    HStack(spacing: 6) {
                        Text(L10n.tr("Source", "数据来源", lang: lang)).font(.system(size: 11)).foregroundStyle(palette.secondaryInk)
                        Spacer(minLength: 4)
                        Text(L10n.localizedSourceName(src, lang: lang)).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.tertiaryInk).lineLimit(1)
                    }
                }
            }
        }
    }

    private func buildAccountMenu(_ accounts: [AgyxAccountQuota]) -> NSMenu {
        AntigravityAccountMenuBuilder.build(
            accounts: accounts, revealFullAccount: revealFullAccount, metricMode: metricMode,
            isSwitching: isSwitching, isAddingAccount: isAddingAccount, lang: lang,
            onSwitchAccount: onSwitchAccount, onAddAccount: onAddAccount, onImportAccount: onImportAccount
        )
    }

    private func localizedWindowTitle(_ raw: String, lang: AppLanguage) -> String {
        let base = L10n.localizedWindowLabel(raw, lang: lang)
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "5h", "5 hours", "5 hour": return L10n.tr("5h Window", "5h 窗口", lang: lang)
        case "7d", "7 days", "7 day", "weekly": return L10n.tr("7d Window", "7d 窗口", lang: lang)
        case "24h", "24 hours", "1 day", "daily": return L10n.tr("24h Window", "24h 窗口", lang: lang)
        case "month", "monthly": return L10n.tr("Monthly", "月度窗口", lang: lang)
        default: return base
        }
    }

    private func externalWindowDuration(for label: String) -> TimeInterval {
        let l = label.lowercased()
        if l.contains("5h") || l.contains("5 hour") { return 18_000 }
        if l.contains("7d") || l.contains("week") { return 604_800 }
        if l.contains("24h") || l.contains("day") || l.contains("daily") { return 86_400 }
        if l.contains("month") || l.contains("30d") { return 2_592_000 }
        return 0
    }
}

private struct DesktopRestoreEyeButton: View {
    let palette: TokenBarPalette
    let lang: AppLanguage
    let action: () -> Void
    @State private var buttonHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "eye")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(buttonHovered ? palette.accent : palette.secondaryInk)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(buttonHovered ? palette.accentSoft : palette.insetSurface))
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))
        .onHover { buttonHovered = $0 }
        .odoTooltip(L10n.tr("Show Provider", "恢复显示", lang: lang), palette: palette)
    }
}

private struct DesktopPinStarButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPinned, isCardHovered: Bool
    let palette: TokenBarPalette
    let lang: AppLanguage
    let action: () -> Void
    @State private var buttonHovered = false

    var body: some View {
        let visible = isPinned || isCardHovered || buttonHovered
        Button(action: action) {
            Image(systemName: isPinned ? "pin.fill" : "pin").font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isPinned ? palette.accent : (buttonHovered ? palette.primaryInk : palette.tertiaryInk))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(buttonHovered ? palette.rowHover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(visible ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: visible)
        .onHover { buttonHovered = $0 }
        .odoTooltip(isPinned ? L10n.tr("Unpin from Menu Bar", "取消置顶", lang: lang) : L10n.tr("Pin to Menu Bar", "置顶到菜单栏", lang: lang), palette: palette)
    }
}

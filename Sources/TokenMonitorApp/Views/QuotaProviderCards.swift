// INPUT: MonitorStore native & external quota snapshots, TokenBarPalette, QuotaMetricMode, FullCardProgressFill, DisclosureMetricLine, and ClockerRowViews shared primitives.
// OUTPUT: Surface 1 Popover QuotaListView and unified Clocker-style full-card progress-fill QuotaCard for all native and external providers.
// POS: Popover quota list & Clocker card component in Sources/TokenMonitorApp/Views/QuotaProviderCards.swift.

import SwiftUI
import AppKit
import TokenMonitorCore

// MARK: - Surface 1 Popover Quota List

struct QuotaListView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    let palette: TokenBarPalette
    var hideAccountLabels: Bool = false
    @State private var expandedRowID: String? = nil

    private var lang: AppLanguage { store.lang }

    var body: some View {
        let items = store.orderedVisibleQuotaItems
        let hiddenItems = store.orderedHiddenQuotaItems
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                emptyActiveCard(hasHiddenProviders: !hiddenItems.isEmpty)
            } else {
                ForEach(items) { quotaCardRow($0, isHidden: false) }
            }
        }
    }

    @ViewBuilder
    private func quotaCardRow(_ item: MonitorStore.OrderedQuotaItem, isHidden: Bool) -> some View {
        let rowID = item.id
        let source: QuotaCardSource = switch item {
        case .native(let p): .native(provider: p, snapshot: store.quotas[p])
        case .external(let e): .external(e)
        }
        QuotaCard(
            source: source,
            isPinned: store.isQuotaItemPinned(item),
            isHidden: isHidden,
            isExpanded: expandedRowID == rowID,
            isSwitching: store.isPerformingAction,
            hideAccountLabels: hideAccountLabels,
            metricMode: store.preferences.quotaMetricMode,
            nearThreshold: store.preferences.criticalThresholdPercent,
            warnThreshold: store.preferences.warningThresholdPercent,
            palette: palette,
            lang: lang,
            onToggleExpand: {
                withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.92)) {
                    expandedRowID = (expandedRowID == rowID) ? nil : rowID
                }
            },
            onTogglePin: {
                withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) {
                    store.togglePinQuotaItem(item)
                }
            },
            onHide: isHidden ? nil : {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { store.hideQuotaItem(item) }
            },
            onRestore: isHidden ? {
                withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.90)) { store.unhideQuotaItem(item) }
            } : nil,
            onSwitchAccount: { store.switchAgyxAccount($0) }
        )
    }

    private func emptyActiveCard(hasHiddenProviders: Bool) -> some View {
        let onlyActive = store.preferences.showOnlyActiveProviders
        return VStack(spacing: 8) {
            TokenBarIcon(.quotas, palette: palette, tone: .accent, size: 22)
            Text(
                (!onlyActive && hasHiddenProviders)
                    ? L10n.tr("All providers are hidden", "所有服务商均已隐藏", lang: lang)
                    : L10n.tr("No active quotas detected", "当前暂无活跃订阅配额", lang: lang)
            )
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.primaryInk)
            Text(
                hasHiddenProviders
                    ? L10n.tr("Restore hidden providers, or manage them in the Main Window.", "可恢复已隐藏的服务商，或在主窗口中管理。", lang: lang)
                    : L10n.tr("Providers with live usage or positive balances appear automatically.", "检测到活跃配额或正余额的服务商会自动显示。", lang: lang)
            )
                .font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                if hasHiddenProviders {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            store.restoreAllHiddenProviders()
                        }
                    } label: {
                        Text(L10n.tr("Restore All", "全部恢复", lang: lang))
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.primaryInk)
                            .padding(.horizontal, 11).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.insetSurface))
                    }.buttonStyle(.plain)
                }
                if onlyActive {
                    Button { store.setShowOnlyActiveProviders(false) } label: {
                        Text(L10n.tr("Show All", "显示全部", lang: lang))
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.primaryInk)
                            .padding(.horizontal, 11).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.insetSurface))
                    }.buttonStyle(.plain)
                }
                Button { store.openAddProviderSheet() } label: {
                    Text(L10n.tr("Add Provider", "添加服务商", lang: lang))
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.accent)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.accentSoft))
                }.buttonStyle(.plain)
            }.padding(.top, 2)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 18).padding(.horizontal, 16)
        .odoCard(palette: palette)
    }
}

// MARK: - Unified Clocker Row Card (Native + External Providers)

enum QuotaCardSource {
    case native(provider: ProviderID, snapshot: ProviderQuotaSnapshot?)
    case external(ExternalProviderSnapshot)
}

struct QuotaCard: View {
    let source: QuotaCardSource
    let isPinned: Bool
    var isHidden: Bool = false
    let isExpanded: Bool
    var isSwitching: Bool = false
    var hideAccountLabels: Bool = false
    let metricMode: QuotaMetricMode
    var nearThreshold: Double = 90.0
    var warnThreshold: Double = 75.0
    let palette: TokenBarPalette
    let lang: AppLanguage
    var isAddingAccount: Bool = false
    var onAddAccount: (() -> Void)? = nil
    let onToggleExpand: () -> Void
    let onTogglePin: () -> Void
    var onHide: (() -> Void)? = nil
    var onRestore: (() -> Void)? = nil
    var onSwitchAccount: ((String) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inspectedKey: String? = nil
    @State private var hovered = false
    @State private var accountSwitcherHovered = false
    @State private var revealFullAccount = false
    @State private var showSecondaryReset = false

    private struct Presentation {
        let slug, title: String
        let planLabel, fullAccount, errorLine, fallbackSubtitle, balanceHeroText: String?
        let displayPct: Double?
        let isBalanceOnly, isAntigravity, hasExpandableDetails: Bool
        let resetAt, secondaryResetAt: Date?
        let primaryResetLabel, secondaryResetLabel: String?
        let effLevel: QuotaHealthLevel
        let agyxAccounts: [AgyxAccountQuota]
        let currentKey: String?
        let activeAccount, selectedAccount: AgyxAccountQuota?
        let nativeFiveH, nativeSevenD: (used: Double, reset: Date?, level: QuotaHealthLevel)?
    }

    private func buildPresentation() -> Presentation {
        let toDisplay: (Double) -> Double = { u in
            let c = max(0.0, min(100.0, u))
            return metricMode == .remaining ? (100.0 - c) : c
        }
        switch source {
        case .native(let provider, let snap):
            let accounts = (snap?.agyxAccounts ?? []).sorted { ($0.isCurrent ? 0 : 1) < ($1.isCurrent ? 0 : 1) }
            let active = accounts.first(where: \.isCurrent) ?? accounts.first
            let selected = accounts.first(where: { $0.accountKey == inspectedKey }) ?? active
            let fiveH: (used: Double, reset: Date?, level: QuotaHealthLevel)? = (provider == .antigravity ? active?.fiveHourUsedPercent.map { ($0, active?.fiveHourResetsAt, QuotaHealthLevel.from(usedPercent: $0, nearThreshold: nearThreshold, warnThreshold: warnThreshold)) } : nil)
                ?? snap?.fiveHour.flatMap { w in w.usedPercent.map { ($0, w.resetsAt, w.level) } }
            let sevenD: (used: Double, reset: Date?, level: QuotaHealthLevel)? = (provider == .antigravity ? active?.weeklyUsedPercent.map { ($0, active?.weeklyResetsAt, QuotaHealthLevel.from(usedPercent: $0, nearThreshold: nearThreshold, warnThreshold: warnThreshold)) } : nil)
                ?? snap?.weekly.flatMap { w in w.usedPercent.map { ($0, w.resetsAt, w.level) } }
            let primary: (label: String, used: Double, reset: Date?, level: QuotaHealthLevel)? = {
                switch (fiveH, sevenD) {
                case let (f?, w?): return (w.level == .exhausted || w.level > f.level) ? ("7d", w.used, w.reset, w.level) : ("5h", f.used, f.reset, f.level)
                case let (f?, nil): return ("5h", f.used, f.reset, f.level)
                case let (nil, w?): return ("7d", w.used, w.reset, w.level)
                case (nil, nil): return nil
                }
            }()
            let secWin: (label: String, used: Double)? = (primary?.label == "5h") ? sevenD.map { ("7d", $0.used) }
                : ((primary?.label == "7d") ? fiveH.map { ("5h", $0.used) } : nil)
            let secReset: (String, Date)? = primary?.label == "5h" ? sevenD?.reset.map { ("7d", $0) }
                : (primary?.label == "7d" ? fiveH?.reset.map { ("5h", $0) } : nil)
            let rawAcct = hideAccountLabels ? nil : (provider == .antigravity ? (active?.email ?? snap?.accountLabel) : snap?.accountLabel)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let canExpand = provider == .antigravity
                ? (!accounts.isEmpty || !buildAntigravityModelRows(snapshot: snap, selectedAccount: selected).isEmpty || onAddAccount != nil)
                : (fiveH != nil || sevenD != nil)
            return Presentation(
                slug: provider.rawValue, title: provider.quotaDisplayName,
                planLabel: cleanPlanLabel(provider == .antigravity ? (active?.planName ?? snap?.planName) : snap?.planName, compact: true),
                fullAccount: rawAcct?.isEmpty == false ? rawAcct : nil, errorLine: nil,
                fallbackSubtitle: L10n.formatQuotaSubtitle(primaryLabel: primary?.label, secondaryLabel: secWin?.label, secondaryUsedPercent: secWin?.used, secondaryFormattedValue: nil, isBalanceOnly: false, metricMode: metricMode, lang: lang),
                balanceHeroText: nil, displayPct: primary.map { toDisplay($0.used) },
                isBalanceOnly: false, isAntigravity: provider == .antigravity, hasExpandableDetails: canExpand,
                resetAt: primary?.reset, secondaryResetAt: secReset?.1,
                primaryResetLabel: primary?.label, secondaryResetLabel: secReset?.0,
                effLevel: primary?.level ?? snap?.effectiveLevel ?? .unknown,
                agyxAccounts: accounts, currentKey: accounts.first(where: \.isCurrent)?.accountKey,
                activeAccount: active, selectedAccount: selected, nativeFiveH: fiveH, nativeSevenD: sevenD
            )

        case .external(let snap):
            let isBal = !snap.metrics.isEmpty && snap.metrics.allSatisfy { $0.kind == .balance }
            let qm = snap.metrics.filter { $0.kind != .balance }
            let nonAside = qm.filter { !$0.isAside }
            let primaryPool = nonAside.isEmpty ? qm : nonAside
            let primary = primaryPool.max { $0.level != $1.level ? $0.level < $1.level : ($0.usedPercent ?? -1) < ($1.usedPercent ?? -1) }
            let rest = qm.filter { $0.id != primary?.id }
            let secondary = rest.first(where: { !$0.isAside }) ?? rest.first
            let rawAcct = hideAccountLabels ? nil : snap.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let errLine = snap.errorMessage?.isEmpty == false ? snap.errorMessage : nil
            return Presentation(
                slug: snap.providerKey, title: snap.displayName,
                planLabel: cleanPlanLabel(L10n.localizedPlanName(snap.planName, lang: lang), compact: true),
                fullAccount: rawAcct?.isEmpty == false ? rawAcct : nil,
                errorLine: errLine,
                fallbackSubtitle: L10n.formatQuotaSubtitle(primaryLabel: primary?.label, secondaryLabel: secondary?.label, secondaryUsedPercent: secondary?.usedPercent, secondaryFormattedValue: secondary?.formattedValue, isBalanceOnly: isBal, metricMode: metricMode, lang: lang),
                balanceHeroText: isBal ? (snap.metrics.first?.formattedValue ?? "—") : nil,
                displayPct: primary?.usedPercent.map(toDisplay),
                isBalanceOnly: isBal, isAntigravity: false, hasExpandableDetails: !snap.metrics.isEmpty || errLine != nil,
                resetAt: primary?.resetsAt, secondaryResetAt: secondary?.resetsAt,
                primaryResetLabel: primary?.label, secondaryResetLabel: secondary?.resetsAt != nil ? secondary?.label : nil,
                effLevel: primary?.level ?? snap.effectiveLevel, agyxAccounts: [], currentKey: nil,
                activeAccount: nil, selectedAccount: nil, nativeFiveH: nil, nativeSevenD: nil
            )
        }
    }

    var body: some View {
        let model = buildPresentation()
        let canToggleReset = model.secondaryResetAt != nil
        let showingSec = showSecondaryReset && canToggleReset
        let activeResetAt = showingSec ? model.secondaryResetAt : model.resetAt
        let activeResetLabel = showingSec ? model.secondaryResetLabel : model.primaryResetLabel
        let resetCountdown = activeResetAt.map { L10n.formatCountdown(to: $0, lang: lang) }

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                ProviderIconPinButton(slug: model.slug, level: model.effLevel, isPinned: isPinned, isHidden: isHidden, palette: palette, lang: lang) {
                    if isHidden, let onRestore {
                        onRestore()
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) { onTogglePin() }
                    }
                }.fixedSize()

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(alignment: .center, spacing: 5) {
                        Text(model.title)
                            .font(.system(size: 14.5, weight: .bold)).foregroundStyle(palette.primaryInk)
                            .lineLimit(1).truncationMode(.tail).layoutPriority(2)
                        if let plan = model.planLabel { compactPlanPill(plan, palette: palette) }
                    }

                    if let err = model.errorLine {
                        Text(err).font(.system(size: 11.5)).foregroundStyle(palette.critInk).lineLimit(1).truncationMode(.tail)
                            .odoTooltip(err, palette: palette)
                    } else if !hideAccountLabels, model.isAntigravity, let active = model.activeAccount,
                              (model.agyxAccounts.count > 1 || onAddAccount != nil) {
                        antigravityInlineSwitcher(accounts: model.agyxAccounts, active: active)
                    } else if let fullAcct = model.fullAccount {
                        AccountRevealButton(fullEmail: fullAcct, revealFull: $revealFullAccount, palette: palette, lang: lang)
                    } else if let sub = model.fallbackSubtitle {
                        Text(sub).font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk).lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 2) {
                    if model.isBalanceOnly, let bal = model.balanceHeroText {
                        Text(bal).font(.system(size: 17, weight: .bold).monospacedDigit()).foregroundStyle(heroStatusColor(level: model.effLevel, palette: palette)).lineLimit(1).minimumScaleFactor(0.80)
                    } else if let pct = model.displayPct {
                        let heroCol = heroStatusColor(level: model.effLevel, palette: palette)
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text("\(Int(pct.rounded()))")
                                .font(.system(size: 18.5, weight: .bold).monospacedDigit()).foregroundStyle(heroCol)
                                .contentTransition(.numericText())
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: Int(pct.rounded()))
                            Text("%").font(.system(size: 11, weight: .semibold)).foregroundStyle(heroCol.opacity(0.75))
                        }
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)

                        if let cd = resetCountdown {
                            let baseTip = L10n.formatResetTime(to: activeResetAt, lang: lang) ?? ""
                            let switchHint = canToggleReset ? L10n.tr(" · Click to switch", " · 点击切换窗口", lang: lang) : ""
                            let tip = ((canToggleReset ? activeResetLabel.map { lbl in
                                let loc = L10n.localizedWindowLabel(lbl, lang: lang)
                                return baseTip.isEmpty ? loc : "\(loc) · \(baseTip)"
                            } : nil) ?? baseTip) + switchHint
                            let cdText = (showingSec ? activeResetLabel.map { "\(L10n.localizedWindowLabel($0, lang: lang)) \(cd)" } : nil) ?? cd
                            let cdInk = model.effLevel >= .critical ? palette.critInk.opacity(0.90) : (model.effLevel == .warning ? palette.warnInk.opacity(0.90) : palette.secondaryInk)
                            let label = HStack(spacing: 3) {
                                Image(systemName: "clock.arrow.circlepath").font(.system(size: 9.5, weight: .medium)).foregroundStyle(palette.clockTint)
                                Text(cdText).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(cdInk)
                            }.lineLimit(1).fixedSize(horizontal: true, vertical: false).contentShape(Rectangle())

                            if canToggleReset {
                                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { showSecondaryReset.toggle() } } label: { label }
                                    .buttonStyle(.plain).odoTooltip(tip, palette: palette)
                            } else {
                                label.odoTooltip(tip, palette: palette)
                            }
                        }
                    } else {
                        Text("—").font(.system(size: 18, weight: .medium)).foregroundStyle(palette.tertiaryInk)
                    }
                }
            }
            .frame(minHeight: 38).padding(.horizontal, 11).padding(.vertical, 9.5)
            .contentShape(Rectangle()).onTapGesture { if model.hasExpandableDetails { onToggleExpand() } }
            .background(FullCardProgressFill(fraction: model.isBalanceOnly ? nil : model.displayPct.map { $0 / 100.0 }, slug: model.slug, level: model.effLevel, palette: palette))

            if isExpanded && model.hasExpandableDetails {
                Rectangle().fill(palette.hairline).frame(height: 0.75)
                disclosureContent(for: model)
                    .padding(.horizontal, 11).padding(.vertical, 8).background(palette.cardElevated)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(hovered || isExpanded ? palette.cardBorderHover : palette.cardBorder, lineWidth: 1))
        .opacity(isHidden ? (hovered || isExpanded ? 0.96 : 0.74) : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        .onHover { hovered = $0 }
        .onChange(of: model.currentKey) { _, _ in inspectedKey = nil }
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
            if model.hasExpandableDetails {
                Divider()
                Button(action: onToggleExpand) {
                    Label(isExpanded ? L10n.tr("Hide Details", "收起详情", lang: lang) : L10n.tr("Show Details", "展开详情", lang: lang), systemImage: isExpanded ? "chevron.up" : "chevron.down")
                }
            }
            if let onHide {
                Divider()
                Button(action: onHide) { Label(L10n.tr("Hide", "隐藏", lang: lang), systemImage: "eye.slash") }
            }
        }
    }

    @ViewBuilder
    private func disclosureContent(for model: Presentation) -> some View {
        switch source {
        case .native(let provider, let snap):
            if provider == .antigravity {
                AntigravityDisclosureTray(
                    snapshot: snap, accounts: model.agyxAccounts, selectedAccount: model.selectedAccount,
                    inspectedKey: $inspectedKey, revealFullAccount: $revealFullAccount,
                    metricMode: metricMode, nearThreshold: nearThreshold, warnThreshold: warnThreshold,
                    isSwitching: isSwitching, isAddingAccount: isAddingAccount,
                    palette: palette, lang: lang, spacing: 7,
                    onSwitchAccount: onSwitchAccount, onAddAccount: onAddAccount
                )
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let paceStr = paceLabel(snap?.effectiveWindow?.pace, lang: lang) {
                        HStack(spacing: 6) {
                            Text(L10n.tr("Burn Pace", "消耗节奏", lang: lang)).font(.system(size: 10.5)).foregroundStyle(palette.secondaryInk)
                            Spacer(minLength: 4)
                            compactPlanPill(paceStr, palette: palette)
                        }
                    }
                    if let f = model.nativeFiveH { DisclosureMetricLine(label: "5h", usedPercent: f.used, resetsAt: f.reset, levelOverride: f.level, nearThreshold: nearThreshold, warnThreshold: warnThreshold, metricMode: metricMode, palette: palette, lang: lang) }
                    if let w = model.nativeSevenD { DisclosureMetricLine(label: "7d", usedPercent: w.used, resetsAt: w.reset, levelOverride: w.level, nearThreshold: nearThreshold, warnThreshold: warnThreshold, metricMode: metricMode, palette: palette, lang: lang) }
                }
            }
        case .external(let snap):
            VStack(alignment: .leading, spacing: 5.5) {
                if let err = model.errorLine {
                    Text(err).font(.system(size: 11)).foregroundStyle(palette.critInk).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(snap.metrics) { m in
                    DisclosureMetricLine(
                        label: m.label, usedPercent: m.usedPercent, resetsAt: m.resetsAt,
                        metaOverride: m.kind == .countQuota ? m.formattedValue : nil,
                        balanceValue: m.kind == .balance ? (m.formattedValue ?? "—") : nil,
                        levelOverride: m.level, nearThreshold: nearThreshold, warnThreshold: warnThreshold,
                        metricMode: metricMode, palette: palette, lang: lang
                    )
                }
            }
        }
    }

    private func antigravityInlineSwitcher(accounts: [AgyxAccountQuota], active: AgyxAccountQuota) -> some View {
        HStack(spacing: 3) {
            AccountRevealButton(fullEmail: active.email.trimmingCharacters(in: .whitespacesAndNewlines), revealFull: $revealFullAccount, palette: palette, lang: lang)
            NativeMenuTrigger(isDisabled: isSwitching, onHoverChanged: { accountSwitcherHovered = $0 }) {
                AntigravityAccountMenuBuilder.build(
                    accounts: accounts, revealFullAccount: revealFullAccount, metricMode: metricMode,
                    isSwitching: isSwitching, isAddingAccount: isAddingAccount, lang: lang,
                    onSwitchAccount: onSwitchAccount, onAddAccount: onAddAccount
                )
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(accountSwitcherHovered ? palette.accent : palette.tertiaryInk)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(accountSwitcherHovered ? palette.rowHover : Color.clear))
                    .contentShape(Rectangle())
            }
            .odoTooltip(L10n.tr("Switch Antigravity account", "切换 Antigravity 账号", lang: lang), palette: palette)
        }
    }
}

// MARK: - Stocker-Style Icon Tile Pin Button

private struct ProviderIconPinButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let slug: String
    let level: QuotaHealthLevel
    let isPinned: Bool
    var isHidden: Bool = false
    let palette: TokenBarPalette
    let lang: AppLanguage
    let action: () -> Void
    @State private var hoveringIcon = false
    private let tileSize: CGFloat = 30

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            ZStack(alignment: .bottomTrailing) {
                ProviderIconTile(slug: slug, level: level, palette: palette, tileSize: tileSize, iconSize: 16.5, showStatusBadge: false)
                if hoveringIcon {
                    shape.fill(Color.black.opacity(palette.isDark ? 0.62 : 0.52))
                        .overlay(
                            Image(systemName: isHidden ? "eye" : (isPinned ? "pin.fill" : "pin"))
                                .font(.system(size: tileSize * 0.45, weight: .semibold))
                                .foregroundStyle(isHidden ? Color.white : (isPinned ? palette.accent : Color.white))
                        )
                        .transition(.opacity)
                } else if !isHidden && isPinned {
                    Circle().fill(palette.cardSurface).frame(width: 12, height: 12)
                        .overlay(Image(systemName: "pin.fill").font(.system(size: 7, weight: .bold)).foregroundStyle(palette.accent))
                        .offset(x: 2.5, y: 2.5)
                }
            }
            .frame(width: tileSize, height: tileSize).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { hoveringIcon = inside } }
        .odoTooltip(
            isHidden
                ? L10n.tr("Show Provider", "恢复显示", lang: lang)
                : (isPinned ? L10n.tr("Unpin from Menu Bar", "取消置顶", lang: lang) : L10n.tr("Pin to Menu Bar", "置顶到菜单栏", lang: lang)),
            palette: palette
        )
    }
}

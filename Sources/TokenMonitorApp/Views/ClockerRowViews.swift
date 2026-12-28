// INPUT: ProviderID, QuotaHealthLevel, PaceAssessment, RelaySessionRow, TokenBarPalette, AgyxAccountQuota, and user action closures.
// OUTPUT: Shared Clocker × Stocker UI primitives (ProviderIconTile, SmoothQuotaBar, DSDockButton, TokenBarSegmentedControl, AccountMasker, AccountRevealButton, AntigravityAccountMenu, AntigravityDisclosureTray, SessionRelayRow, and cached formatters).
// POS: Shared SwiftUI component library in Sources/TokenMonitorApp/Views/ClockerRowViews.swift.

import AppKit
import SwiftUI
import TokenMonitorCore

// MARK: - Formatting & Metric Helpers

func cleanPlanLabel(_ raw: String?, compact: Bool = false) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    let l = raw.lowercased()
    if l.contains("ultra") { return "AI Ultra" }
    if l.contains("coding lite") { return "Coding Lite" }
    if l.contains("coding pro") { return "Coding Pro" }
    if l == "pro" || l.hasSuffix(" pro") { return "Pro" }
    if l.contains("plus") { return "Plus" }
    if l.contains("max") { return "Max" }
    if l.contains("team") { return "Team" }
    if l.contains("student") { return "Student" }
    if l.contains("free") { return "Free" }
    return raw.count <= 18 ? raw : String(raw.prefix(17)) + "…"
}

func formatGroupedCost(_ usd: Double, currency: CurrencyDisplayMode = .usd, decimals: Int? = nil) -> String {
    L10n.formatGroupedCost(usd, currency: currency, decimals: decimals)
}

func paceLabel(_ pace: PaceAssessment?, lang: AppLanguage) -> String? {
    switch pace?.verdict {
    case .comfortable: return L10n.tr("Steady", "充裕", lang: lang)
    case .onTrack: return L10n.tr("On track", "适中", lang: lang)
    case .fast: return L10n.tr("Fast burn", "偏快", lang: lang)
    case .unknown, nil: return nil
    }
}

func compactPlanPill(_ text: String, palette: TokenBarPalette) -> some View {
    Text(text)
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(palette.neutralPillInk)
        .padding(.horizontal, 5.5).padding(.vertical, 1.5)
        .background(Capsule().fill(palette.neutralPillBg))
        .fixedSize(horizontal: true, vertical: false)
}

func heroStatusColor(level: QuotaHealthLevel, palette: TokenBarPalette) -> Color {
    switch level {
    case .critical, .exhausted: return palette.critInk
    case .warning: return palette.warnInk
    case .ok, .unknown: return palette.primaryInk
    }
}

enum AccountMasker {
    static func mask(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return t }
        if let at = t.firstIndex(of: "@") {
            let local = String(t[..<at]), domain = String(t[t.index(after: at)...])
            return "\(local.prefix(local.count <= 2 ? 1 : 2))***@\(domain)"
        }
        return t.count <= 4 ? "\(t.prefix(1))***" : "\(t.prefix(2))***\(t.suffix(2))"
    }
}

struct AccountRevealButton: View {
    let fullEmail: String
    @Binding var revealFull: Bool
    let palette: TokenBarPalette
    let lang: AppLanguage
    var fontSize: CGFloat = 11.5

    var body: some View {
        Button { revealFull.toggle() } label: {
            Text(revealFull ? fullEmail : AccountMasker.mask(fullEmail))
                .font(.system(size: fontSize, weight: .regular))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1).truncationMode(.middle)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .odoTooltip(
            revealFull
                ? L10n.tr("Click to mask account", "点击遮罩账号", lang: lang)
                : L10n.tr("Click to show full account", "点击显示完整账号", lang: lang),
            palette: palette
        )
    }
}

// MARK: - Unified App-Wide Segmented Control

struct TactilePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: configuration.isPressed)
    }
}

struct TokenBarSegmentedControl<Option: Hashable & Identifiable>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let options: [Option]
    @Binding var selection: Option
    let titleForOption: (Option) -> String
    let palette: TokenBarPalette
    var height: CGFloat = 28
    var horizontalPadding: CGFloat = 10
    var fontSize: CGFloat = 11.5

    @Namespace private var pillNamespace
    @State private var hoveredOption: Option? = nil

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { opt in
                let active = (selection == opt)
                let isHovered = (hoveredOption == opt)
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) { selection = opt }
                } label: {
                    Text(titleForOption(opt))
                        .font(.system(size: fontSize, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? palette.primaryInk : (isHovered ? palette.primaryInk.opacity(0.82) : palette.secondaryInk))
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, horizontalPadding)
                        .frame(maxHeight: .infinity)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.isDark ? Color.white.opacity(0.12) : palette.cardSurface)
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.isDark ? Color.white.opacity(0.10) : Color.clear, lineWidth: 0.5))
                                    .shadow(color: !palette.isDark ? Color.black.opacity(0.06) : .clear, radius: 1, y: 0.5)
                                    .matchedGeometryEffect(id: "segmentedActivePill", in: pillNamespace)
                            } else if isHovered {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.035))
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(TactilePressButtonStyle(pressedScale: 0.975))
                .onHover { over in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        hoveredOption = over ? opt : (hoveredOption == opt ? nil : hoveredOption)
                    }
                }
            }
        }
        .padding(2.5)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.insetSurface))
    }
}

// MARK: - Provider Brand Icon Tile & Smooth Quota Bar

struct ProviderIconTile: View {
    let slug: String
    let level: QuotaHealthLevel
    let palette: TokenBarPalette
    var tileSize: CGFloat = 30
    var iconSize: CGFloat = 16
    var showStatusBadge: Bool = true
    var tintBackground: Bool = false

    var body: some View {
        let brandHue = ThemeTokens.appKeyAccent(slug)
        ZStack(alignment: .topTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tintBackground ? brandHue.opacity(palette.isDark ? 0.16 : 0.09) : palette.iconTileBg)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(tintBackground ? brandHue.opacity(palette.isDark ? 0.24 : 0.16) : palette.iconTileBorder, lineWidth: 1)
                ProviderBrandIcon(slug: slug, palette: palette, size: iconSize, monochromeTint: nil)
            }
            .frame(width: tileSize, height: tileSize)

            if showStatusBadge && level >= .warning {
                Circle()
                    .fill(level >= .critical ? palette.critBar : palette.warnBar)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(palette.cardSurface, lineWidth: 1.5))
                    .offset(x: 2, y: -2)
            }
        }
        .frame(width: tileSize, height: tileSize)
    }
}

struct SmoothQuotaBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let usedPercent: Double?
    let resetsAt: Date?
    let windowDurationSec: TimeInterval
    let metricMode: QuotaMetricMode
    let level: QuotaHealthLevel
    let palette: TokenBarPalette
    var height: CGFloat = 5.5
    var barColorOverride: Color? = nil

    var body: some View {
        let displayPct = usedPercent.map { u -> Double in
            let c = max(0, min(100, u))
            return metricMode == .remaining ? (100 - c) : c
        } ?? 0
        let fillFraction = CGFloat(displayPct / 100.0)
        let fillColor = barColorOverride ?? ThemeTokens.statusColors(for: level, palette: palette).bar
        let paceFraction: Double? = {
            guard let resetsAt, windowDurationSec > 0 else { return nil }
            let rem = resetsAt.timeIntervalSinceNow
            guard rem > 0, rem < windowDurationSec else { return nil }
            let elapsed = max(0.0, min(1.0, 1.0 - rem / windowDurationSec))
            return metricMode == .remaining ? (1.0 - elapsed) : elapsed
        }()

        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(palette.meterTrack).frame(height: height)
                if usedPercent != nil {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: max(fillFraction > 0 ? height : 0, w * fillFraction), height: height)
                        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.88), value: fillFraction)
                }
                if let pf = paceFraction, pf >= 0.04, pf <= 0.96, (usedPercent ?? 0) > 0.5, (usedPercent ?? 0) < 99.5 {
                    RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                        .fill(palette.primaryInk.opacity(palette.isDark ? 0.52 : 0.36))
                        .frame(width: 1.5, height: height + 2.5)
                        .offset(x: w * CGFloat(pf) - 0.75)
                        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.88), value: pf)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: height + 3)
    }
}

// MARK: - Bottom Dock Button

struct DSDockButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: TokenBarIconKind
    let palette: TokenBarPalette
    var isActive: Bool = false
    var isDestructive: Bool = false
    var spinOnClick: Bool = false
    var tooltipEdge: OdoTooltipEdge = .auto
    let helpText: String
    let action: () -> Void

    @State private var hovered = false
    @State private var spinCount = 0

    var body: some View {
        let tone: TokenBarIconTone = (isDestructive && hovered) ? .alert : ((isActive || hovered) ? .accent : .muted)
        Button {
            if spinOnClick && !reduceMotion { withAnimation(.easeInOut(duration: 0.5)) { spinCount += 1 } }
            action()
        } label: {
            TokenBarIcon(icon, palette: palette, tone: tone, size: 14)
                .rotationEffect(.degrees(Double(spinCount) * 360))
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isActive ? palette.accentSoft : (hovered ? palette.rowHover : Color.clear)))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .odoTooltip(helpText, palette: palette, edge: tooltipEdge)
    }
}

// MARK: - Shared Metric & Antigravity Pool Components

struct QuotaMetricRowItem: Identifiable {
    let id: String
    let label: String
    let usedPercent: Double?
    let resetsAt: Date?
    var durationSeconds: TimeInterval = 18_000
    var metaOverride: String? = nil
    var balanceValue: String? = nil
}

func buildAntigravityModelRows(snapshot: ProviderQuotaSnapshot?, selectedAccount: AgyxAccountQuota?) -> [QuotaMetricRowItem] {
    let buckets = selectedAccount?.buckets ?? snapshot?.extraBuckets ?? []
    let fb5 = selectedAccount.flatMap { a in a.fiveHourUsedPercent.map { ($0, a.fiveHourResetsAt) } }
        ?? snapshot?.fiveHour?.usedPercent.map { ($0, snapshot?.fiveHour?.resetsAt) }
    let fb7 = selectedAccount.flatMap { a in a.weeklyUsedPercent.map { ($0, a.weeklyResetsAt) } }
        ?? snapshot?.weekly?.usedPercent.map { ($0, snapshot?.weekly?.resetsAt) }
    var gem5: (Double, Date?)?, gem7: (Double, Date?)?, tp5: (Double, Date?)?, tp7: (Double, Date?)?
    for b in buckets {
        let lower = b.groupName.lowercased(), wl = b.windowLabel.lowercased()
        let is5h = wl.contains("5h"), is7d = wl.contains("7d") || wl.contains("week")
        if lower.contains("gemini") {
            if is5h { gem5 = (b.usedPercent, b.resetsAt) } else if is7d { gem7 = (b.usedPercent, b.resetsAt) }
        } else if lower.contains("claude") || lower.contains("gpt") || lower.contains("3p") {
            if is5h { tp5 = (b.usedPercent, b.resetsAt) } else if is7d { tp7 = (b.usedPercent, b.resetsAt) }
        }
    }
    gem5 = gem5 ?? fb5; gem7 = gem7 ?? fb7
    var out: [QuotaMetricRowItem] = []
    if let g5 = gem5 { out.append(QuotaMetricRowItem(id: "g5", label: "Gemini · 5h", usedPercent: g5.0, resetsAt: g5.1, durationSeconds: 18_000)) }
    if let g7 = gem7 { out.append(QuotaMetricRowItem(id: "g7", label: "Gemini · 7d", usedPercent: g7.0, resetsAt: g7.1, durationSeconds: 604_800)) }
    if let c5 = tp5 { out.append(QuotaMetricRowItem(id: "c5", label: "Claude · 5h", usedPercent: c5.0, resetsAt: c5.1, durationSeconds: 18_000)) }
    if let c7 = tp7 { out.append(QuotaMetricRowItem(id: "c7", label: "Claude · 7d", usedPercent: c7.0, resetsAt: c7.1, durationSeconds: 604_800)) }
    return out
}

@MainActor
enum AntigravityAccountMenuBuilder {
    static func build(
        accounts: [AgyxAccountQuota],
        revealFullAccount: Bool,
        metricMode: QuotaMetricMode,
        isSwitching: Bool,
        isAddingAccount: Bool,
        lang: AppLanguage,
        onSwitchAccount: ((String) -> Void)?,
        onAddAccount: (() -> Void)? = nil,
        onImportAccount: (() -> Void)? = nil
    ) -> NSMenu {
        let menu = NSMenu()
        for acct in accounts {
            let name = revealFullAccount ? acct.email : AccountMasker.mask(acct.email)
            let fmt: (Double) -> Int = { u in Int((metricMode == .remaining ? max(0, min(100, 100 - u)) : max(0, min(100, u))).rounded()) }
            let meta = [acct.fiveHourUsedPercent.map { "5h \(fmt($0))%" }, acct.weeklyUsedPercent.map { "7d \(fmt($0))%" }].compactMap { $0 }.joined(separator: " · ")
            menu.addItem(ActionMenuItem(title: meta.isEmpty ? name : "\(name)  (\(meta))", isChecked: acct.isCurrent, isEnabled: !acct.isCurrent) {
                onSwitchAccount?(acct.accountKey)
            })
        }
        if onAddAccount != nil || onImportAccount != nil {
            if !accounts.isEmpty { menu.addItem(.separator()) }
            if let onAddAccount {
                menu.addItem(ActionMenuItem(title: isAddingAccount ? L10n.tr("Signing in…", "登录中…", lang: lang) : L10n.tr("Add Account…", "添加账号…", lang: lang), isEnabled: !isAddingAccount, handler: onAddAccount))
            }
            if let onImportAccount {
                menu.addItem(ActionMenuItem(title: L10n.tr("Import Active Login", "导入当前登录账号", lang: lang), isEnabled: !isSwitching, handler: onImportAccount))
            }
        }
        return menu
    }
}

struct AntigravityDisclosureTray: View {
    let snapshot: ProviderQuotaSnapshot?
    let accounts: [AgyxAccountQuota]
    let selectedAccount: AgyxAccountQuota?
    @Binding var inspectedKey: String?
    @Binding var revealFullAccount: Bool
    let metricMode: QuotaMetricMode
    var nearThreshold: Double = 90.0
    var warnThreshold: Double = 75.0
    let isSwitching: Bool
    let isAddingAccount: Bool
    let palette: TokenBarPalette
    let lang: AppLanguage
    var spacing: CGFloat = 7
    let onSwitchAccount: ((String) -> Void)?
    var onAddAccount: (() -> Void)? = nil
    var onRemoveAccount: ((String) -> Void)? = nil
    @State private var forgetHovered = false

    private func accountPillButton(_ acct: AgyxAccountQuota, flexible: Bool) -> some View {
        let isViewing = acct.accountKey == selectedAccount?.accountKey
        let fullEmail = acct.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayEmail = revealFullAccount ? fullEmail : AccountMasker.mask(fullEmail)
        let worstUsed: Double? = (acct.weeklyUsedPercent.flatMap { $0 >= 100 ? $0 : nil }) ?? acct.fiveHourUsedPercent ?? acct.weeklyUsedPercent
        let pctText = worstUsed.map { u -> String in
            let v = metricMode == .remaining ? max(0, min(100, 100 - u)) : max(0, min(100, u))
            return "\(Int(v.rounded()))%"
        }
        return Button { inspectedKey = acct.accountKey } label: {
            HStack(spacing: 4) {
                if acct.isCurrent { Circle().fill(ThemeTokens.activeAccountDot).frame(width: 5, height: 5) }
                Text(displayEmail)
                    .font(.system(size: 10.5, weight: isViewing ? .semibold : .regular))
                    .foregroundStyle(isViewing ? palette.primaryInk : palette.secondaryInk)
                    .lineLimit(1).truncationMode(.middle)
                if let pctText {
                    Text(pctText).font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(isViewing ? palette.accent : palette.tertiaryInk)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: flexible ? 0 : 112, maxWidth: flexible ? .infinity : nil, minHeight: 24, maxHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isViewing ? palette.cardSurface : palette.insetSurface))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(isViewing ? palette.cardBorder : Color.clear, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .odoTooltip(displayEmail, palette: palette)
    }

    var body: some View {
        let rows = buildAntigravityModelRows(snapshot: snapshot, selectedAccount: selectedAccount)
        let hasContentAbove = accounts.count > 1 || !rows.isEmpty
        VStack(alignment: .leading, spacing: spacing) {
            if accounts.count > 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: spacing > 7 ? 5 : 4) {
                        ForEach(accounts) { accountPillButton($0, flexible: false) }
                    }
                }
            } else if accounts.count == 2 {
                HStack(spacing: spacing > 7 ? 5 : 4) {
                    ForEach(accounts) { accountPillButton($0, flexible: true) }
                }
            }

            if !rows.isEmpty {
                VStack(spacing: spacing > 7 ? 6 : 5.5) {
                    ForEach(rows) { row in
                        DisclosureMetricLine(
                            label: row.label, usedPercent: row.usedPercent, resetsAt: row.resetsAt,
                            nearThreshold: nearThreshold, warnThreshold: warnThreshold,
                            metricMode: metricMode, palette: palette, lang: lang
                        )
                    }
                }
            }

            if let sel = selectedAccount, !sel.isCurrent {
                if hasContentAbove { Rectangle().fill(palette.hairline).frame(height: 0.5) }
                HStack(spacing: 8) {
                    AccountRevealButton(fullEmail: sel.email, revealFull: $revealFullAccount, palette: palette, lang: lang, fontSize: 10.5)
                    Spacer()
                    if let onRemoveAccount { forgetAccountButton(email: sel.email, action: onRemoveAccount) }
                    if let onAddAccount { addAccountButton(action: onAddAccount) }
                    Button { onSwitchAccount?(sel.accountKey) } label: {
                        Text(L10n.tr("Switch Account", "切换账号", lang: lang))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.accentOnFillInk)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.accent))
                    }
                    .buttonStyle(TactilePressButtonStyle(pressedScale: 0.97))
                    .disabled(isSwitching)
                }
            } else if onAddAccount != nil || (selectedAccount != nil && onRemoveAccount != nil) {
                if hasContentAbove { Rectangle().fill(palette.hairline).frame(height: 0.5) }
                HStack(spacing: 6) {
                    if let email = selectedAccount?.email {
                        AccountRevealButton(fullEmail: email, revealFull: $revealFullAccount, palette: palette, lang: lang, fontSize: 10.5)
                    }
                    Spacer()
                    if let email = selectedAccount?.email, let onRemoveAccount { forgetAccountButton(email: email, action: onRemoveAccount) }
                    if let onAddAccount { addAccountButton(action: onAddAccount) }
                }
            }
        }
    }

    private func addAccountButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: "plus").font(.system(size: 9.5, weight: .bold))
                Text(isAddingAccount ? L10n.tr("Signing in…", "登录中…", lang: lang) : L10n.tr("Add Account", "添加账号", lang: lang))
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 8).padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(palette.accentSoft))
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.97))
        .disabled(isAddingAccount)
    }

    private func forgetAccountButton(email: String, action: @escaping (String) -> Void) -> some View {
        Button {
            guard !isSwitching else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.tr("Remove Antigravity account?", "移除 Antigravity 账号？", lang: lang)
            alert.informativeText = L10n.tr("This removes \(AccountMasker.mask(email)) and its saved token from Odo.", "将从 Odo 中移除 \(AccountMasker.mask(email)) 及已保存的令牌。", lang: lang)
            alert.addButton(withTitle: L10n.tr("Remove", "移除", lang: lang))
            alert.addButton(withTitle: L10n.tr("Cancel", "取消", lang: lang))
            if alert.runModal() == .alertFirstButtonReturn { action(email) }
        } label: {
            Image(systemName: "trash").font(.system(size: 11))
                .foregroundStyle(forgetHovered && !isSwitching ? palette.critInk : palette.tertiaryInk)
                .opacity(isSwitching ? 0.45 : 1.0)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(forgetHovered && !isSwitching ? palette.rowHover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSwitching)
        .onHover { forgetHovered = $0 }
        .odoTooltip(L10n.tr("Forget saved account", "移除此已保存账号", lang: lang), palette: palette)
    }
}

// MARK: - Relay Destination Menu & Session Hover Row

@MainActor
enum RelayMenuBuilder {
    private static var iconCache: [String: NSImage] = [:]

    static func buildMenu(
        row: RelaySessionRow, targets: [String], palette: TokenBarPalette, lang: AppLanguage,
        onRelay: @escaping (String) -> Void, onUnlink: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu(); menu.minimumWidth = 148
        for dst in targets {
            let name = ThemeTokens.appDisplayName(dst)
            let title: String = switch row.destinationBadge(to: dst) {
            case "↻": L10n.tr("Sync to \(name) · Updated", "同步至 \(name) · 有更新", lang: lang)
            case "✓": L10n.tr("Open in \(name) · Linked", "切换至 \(name) · 已关联", lang: lang)
            default: L10n.tr("Relay to \(name)", "接力至 \(name)", lang: lang)
            }
            menu.addItem(ActionMenuItem(title: title, image: brandMenuImage(slug: dst, palette: palette)) { onRelay(dst) })
        }
        if !row.links.isEmpty || row.linkedTo != nil {
            menu.addItem(.separator())
            let icon = NSImage(systemSymbolName: "link.badge.minus", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
            menu.addItem(ActionMenuItem(title: L10n.tr("Unlink Session", "取消关联", lang: lang), image: icon, handler: onUnlink))
        }
        return menu
    }

    private static func brandMenuImage(slug: String, palette: TokenBarPalette) -> NSImage? {
        let key = "\(slug.lowercased()):\(palette.isDark ? "dark" : "light")"
        if let cached = iconCache[key] { return cached }
        let renderer = ImageRenderer(content: ProviderBrandIcon(slug: slug, palette: palette, size: 14).frame(width: 15, height: 15))
        renderer.scale = 2.0
        guard let img = renderer.nsImage else { return nil }
        img.size = NSSize(width: 15, height: 15); iconCache[key] = img; return img
    }
}

struct ClockerSessionHoverRow: View {
    let projectName: String
    let row: RelaySessionRow
    let destinations: [String]
    let palette: TokenBarPalette
    let lang: AppLanguage
    let isDisabled: Bool
    var showProjectName: Bool = true
    var shortIDTag: String? = nil
    var showExtendedMeta: Bool = false
    var bareSourceIcon: Bool = true
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5.5
    let onRelay: (String) -> Void
    let onUnlink: () -> Void
    @State private var isHovered = false

    var body: some View {
        let targets = destinations.filter { $0 != row.sourceApp && !(row.isCloud && row.sourceApp == "codex" && $0 != "claude") }
        let isLinked = !row.links.isEmpty || row.linkedTo != nil
        let canRelay = !targets.isEmpty || isLinked
        let hasUpdates = row.status == "updated" || row.links.values.contains { $0.status == "updated" }
        let locTime = RelayTimelineHelper.localizedUpdatedLabel(row.updatedLabel, lang: lang)

        NativeMenuTrigger(
            isDisabled: isDisabled || !canRelay, alignment: .trailing(inset: horizontalPadding), onHoverChanged: { isHovered = $0 },
            buildMenu: { RelayMenuBuilder.buildMenu(row: row, targets: targets, palette: palette, lang: lang, onRelay: onRelay, onUnlink: onUnlink) }
        ) {
            HStack(alignment: .center, spacing: showExtendedMeta ? 10 : 8) {
                ProviderBrandIcon(slug: row.sourceApp, palette: palette, size: showExtendedMeta ? 15.5 : 14.5)
                    .frame(width: showExtendedMeta ? 20 : 18, height: showExtendedMeta ? 20 : 18)

                VStack(alignment: .leading, spacing: showExtendedMeta ? 2 : 1) {
                    HStack(spacing: 6) {
                        Text(row.title)
                            .font(.system(size: showExtendedMeta ? 12.5 : 11.5, weight: .medium))
                            .foregroundStyle(palette.primaryInk).lineLimit(1).truncationMode(.tail)
                        if let shortIDTag {
                            Text("#\(shortIDTag)").font(.system(size: 9.5, weight: .medium, design: .monospaced)).foregroundStyle(palette.tertiaryInk)
                        }
                        if showExtendedMeta {
                            if hasUpdates {
                                Text(L10n.tr("Updated", "有新进展", lang: lang))
                                    .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.accent)
                                    .padding(.horizontal, 5.5).padding(.vertical, 1.5).background(Capsule().fill(palette.accentSoft))
                            } else if isLinked {
                                Text(L10n.tr("Linked", "已关联", lang: lang))
                                    .font(.system(size: 9.5, weight: .medium)).foregroundStyle(palette.secondaryInk)
                                    .padding(.horizontal, 5.5).padding(.vertical, 1.5).background(Capsule().fill(palette.neutralPillBg))
                            }
                        }
                    }

                    if showExtendedMeta {
                        HStack(spacing: 5) {
                            if showProjectName && !projectName.isEmpty {
                                Text(projectName).font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.secondaryInk).lineLimit(1)
                                Text("·").font(.system(size: 10.5)).foregroundStyle(palette.tertiaryInk)
                            }
                            Text(ThemeTokens.appDisplayName(row.sourceApp)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.secondaryInk)
                            if !locTime.isEmpty {
                                Text("· \(locTime)").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                            }
                            if let tok = row.ownTokens, tok > 0 {
                                Text("· \(L10n.formatCompactTokens(tok, lang: lang))").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                            }
                        }
                    } else {
                        let appName = ThemeTokens.appDisplayName(row.sourceApp)
                        Text(showProjectName ? "\(projectName) · \(appName)" : (locTime.isEmpty ? appName : "\(appName) · \(locTime)"))
                            .font(.system(size: 10)).foregroundStyle(palette.secondaryInk).lineLimit(1)
                    }
                }

                Spacer(minLength: 6)
                if hasUpdates && !showExtendedMeta { Text("↻").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(palette.accent) }

                if canRelay {
                    HStack(spacing: 3) {
                        Text(L10n.tr("Relay", "接力", lang: lang)).font(.system(size: showExtendedMeta ? 10.5 : 10, weight: .medium))
                        if showExtendedMeta { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.7) }
                    }
                    .foregroundStyle(isHovered ? palette.accent : palette.secondaryInk)
                    .padding(.horizontal, showExtendedMeta ? 8 : 6.5).padding(.vertical, showExtendedMeta ? 3.5 : 2.5)
                    .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(isHovered ? palette.accentSoft : palette.neutralPillBg))
                }
            }
            .padding(.horizontal, horizontalPadding).padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(canRelay && isHovered ? palette.rowHover : Color.clear)
            .contentShape(Rectangle())
        }
    }
}

// MARK: - Full-Card Progress Fill & Disclosure Metric Line

struct FullCardProgressFill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let fraction: Double?
    let slug: String
    let level: QuotaHealthLevel
    let palette: TokenBarPalette

    var body: some View {
        let clamped = CGFloat(max(0.0, min(1.0, fraction ?? 0.0)))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                palette.cardSurface
                if fraction != nil, clamped > 0.005 {
                    Rectangle()
                        .fill(ThemeTokens.cardProgressFill(slug: slug, level: level, palette: palette))
                        .frame(width: geo.size.width * clamped)
                        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.88), value: clamped)
                }
            }
        }
    }
}

struct DisclosureMetricLine: View {
    let label: String
    let usedPercent: Double?
    let resetsAt: Date?
    var metaOverride: String? = nil
    var balanceValue: String? = nil
    var levelOverride: QuotaHealthLevel? = nil
    var nearThreshold: Double = 90.0
    var warnThreshold: Double = 75.0
    let metricMode: QuotaMetricMode
    let palette: TokenBarPalette
    let lang: AppLanguage

    var body: some View {
        if let balanceValue {
            let balCol = levelOverride.map { heroStatusColor(level: $0, palette: palette) } ?? palette.primaryInk
            HStack {
                Text(L10n.localizedWindowLabel(label, lang: lang)).font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(balanceValue).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(balCol)
            }
        } else {
            let displayPct = usedPercent.map { metricMode == .remaining ? max(0, min(100, 100 - $0)) : max(0, min(100, $0)) }
            let fraction = displayPct.map { CGFloat(max(0, min(1, $0 / 100))) } ?? 0
            let level = (levelOverride != nil && levelOverride != .unknown)
                ? levelOverride!
                : QuotaHealthLevel.from(usedPercent: usedPercent, nearThreshold: nearThreshold, warnThreshold: warnThreshold)
            let colors = ThemeTokens.statusColors(for: level, palette: palette)
            let meta = metaOverride ?? resetsAt.map { L10n.formatCountdown(to: $0, lang: lang) }

            HStack(spacing: 8) {
                Text(L10n.localizedWindowLabel(label, lang: lang))
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.primaryInk.opacity(0.90)).lineLimit(1)
                Spacer(minLength: 4)
                if let meta, !meta.isEmpty {
                    Text(meta).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(palette.secondaryInk).lineLimit(1)
                        .odoTooltip(L10n.formatResetTime(to: resetsAt, lang: lang) ?? "", palette: palette)
                }
                if displayPct != nil {
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.meterTrack).frame(width: 52, height: 4)
                        if fraction > 0.01 { Capsule().fill(colors.bar).frame(width: max(4, 52 * fraction), height: 4) }
                    }
                    .frame(width: 52, height: 4)
                }
                Text(displayPct.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(level >= .warning ? colors.ink : palette.primaryInk)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false).frame(minWidth: 40, alignment: .trailing)
            }
        }
    }
}

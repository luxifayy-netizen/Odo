// INPUT: MonitorStore relay snapshot, TokenBarPalette, density mode (Tabbed collapsible project cards vs Stacked compact summary), and handoff/unlink callbacks.
// OUTPUT: Shared RelayTimelineHelper and Surface 1 Session Relay view (By Project accordion cards, By Timeline cards, and Stacked compact card).
// POS: Surface 1 Session Relay component in Sources/TokenMonitorApp/Views/SessionsCardView.swift.

import SwiftUI
import AppKit
import TokenMonitorCore

enum RelayTimelineHelper {
    struct Entry {
        let projectName: String
        let cwd: String
        let row: RelaySessionRow
        let orderIdx: Int
    }

    static func sortedTimeline(projects: [RelayProjectGroup]) -> [Entry] {
        var flat: [Entry] = []
        var idx = 0
        for p in projects {
            for r in p.sessions { flat.append(Entry(projectName: p.name, cwd: p.cwd, row: r, orderIdx: idx)); idx += 1 }
        }
        return flat.sorted { l, r in
            let le = l.row.updatedAtEpoch ?? -1, re = r.row.updatedAtEpoch ?? -1
            return le != re ? le > re : l.orderIdx < r.orderIdx
        }
    }

    static func duplicateTitleSet(in rows: [RelaySessionRow]) -> Set<String> {
        var counts: [String: Int] = [:]
        for r in rows { counts[r.title, default: 0] += 1 }
        return Set(counts.compactMap { $0.value > 1 ? $0.key : nil })
    }

    static func localizedUpdatedLabel(_ raw: String, lang: AppLanguage) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard lang == .chinese, !trimmed.isEmpty else { return raw }
        let lower = trimmed.lowercased()
        if lower == "now" || lower == "just now" { return "刚刚" }
        let cleaned = lower.hasSuffix(" ago") ? String(lower.dropLast(4)).trimmingCharacters(in: .whitespaces) : lower
        if cleaned.hasSuffix("mo"), let val = Int(cleaned.dropLast(2)) { return "\(val) 个月前" }
        if let unit = cleaned.last, let val = Int(cleaned.dropLast()) {
            switch unit {
            case "s": return "\(val) 秒前"
            case "m": return "\(val) 分钟前"
            case "h": return "\(val) 小时前"
            case "d": return "\(val) 天前"
            case "w": return "\(val) 周前"
            case "y": return "\(val) 年前"
            default: break
            }
        }
        return raw
    }

    static func localizedRow(_ row: RelaySessionRow, lang: AppLanguage) -> RelaySessionRow {
        let label = localizedUpdatedLabel(row.updatedLabel, lang: lang)
        guard label != row.updatedLabel else { return row }
        return RelaySessionRow(
            sourceApp: row.sourceApp, sessionId: row.sessionId, title: row.title, updatedLabel: label,
            status: row.status, linkedTo: row.linkedTo, links: row.links, cwd: row.cwd,
            partnerTokens: row.partnerTokens, partnerIdleMinutes: row.partnerIdleMinutes,
            ownTokens: row.ownTokens, isCloud: row.isCloud, updatedAtEpoch: row.updatedAtEpoch
        )
    }
}

struct SessionsCardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    let palette: TokenBarPalette
    var isExpandedTab: Bool = true
    var maxRows: Int = 24
    @State private var expandedProjectID: String? = nil

    private var lang: AppLanguage { store.lang }

    var body: some View {
        let projects = store.relay.projects.compactMap { proj -> RelayProjectGroup? in
            let rows = proj.sessions.filter { $0.status != "mirror" }
            return rows.isEmpty ? nil : RelayProjectGroup(cwd: proj.cwd, name: proj.name, updatedLabel: proj.updatedLabel, sessions: rows)
        }
        let destinations = store.relay.availableApps.isEmpty ? ["claude", "codex", "antigravity"] : store.relay.availableApps
        if isExpandedTab { tabbedProjectCardsView(projects: projects, destinations: destinations) }
        else { stackedCompactCardView(projects: projects, destinations: destinations) }
    }

    // MARK: - Tabbed Mode

    @ViewBuilder
    private func tabbedProjectCardsView(projects: [RelayProjectGroup], destinations: [String]) -> some View {
        if !store.hasLoadedRelay {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("Scanning local sessions…", "正在扫描本地会话…", lang: lang)).font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk)
            }.frame(maxWidth: .infinity).padding(.vertical, 22).padding(.horizontal, 16).odoCard(palette: palette)
        } else if !store.relay.isInstalled {
            VStack(spacing: 8) {
                TokenBarIcon(.relay, palette: palette, tone: .accent, size: 22)
                Text(store.relay.lastError ?? L10n.tr("Session relay is not ready yet. Refresh to retry scanning local sessions.", "跨端接力暂未就绪，可点击重试重新扫描本地会话。", lang: lang))
                    .font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk).multilineTextAlignment(.center)
                Button { Task { await store.refreshAll(forceSlowCLI: true) } } label: {
                    Text(L10n.tr("Retry", "重新扫描", lang: lang)).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.primaryInk)
                        .padding(.horizontal, 10).padding(.vertical, 4).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.insetSurface))
                }.buttonStyle(.plain).disabled(store.isRefreshing)
            }.frame(maxWidth: .infinity).padding(.vertical, 20).padding(.horizontal, 16).odoCard(palette: palette)
        } else if projects.isEmpty {
            emptyStateCard(L10n.tr("No recent sessions yet", "暂无可接力的最近会话", lang: lang))
        } else {
            let totalSessions = projects.reduce(0) { $0 + $1.sessions.count }
            let totalLabel = totalSessions == 1 ? L10n.tr("1 session", "1 条会话", lang: lang) : L10n.tr("\(totalSessions) sessions", "\(totalSessions) 条会话", lang: lang)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TokenBarSegmentedControl(
                        options: RelayViewMode.allCases, selection: $store.preferences.relayViewMode,
                        titleForOption: { $0 == .byProject ? L10n.tr("By Project", "按项目", lang: lang) : L10n.tr("Timeline", "按时间", lang: lang) },
                        palette: palette, height: 24, horizontalPadding: 9, fontSize: 11
                    )
                    Spacer(minLength: 4)
                    Text(totalLabel)
                        .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                }

                if store.preferences.relayViewMode == .byProject {
                    ForEach(projects, id: \.id) { proj in
                        RelayProjectAccordionCard(
                            project: proj, destinations: destinations, palette: palette, lang: lang,
                            isExpanded: expandedProjectID == proj.id, isDisabled: store.isPerformingAction,
                            onToggleExpand: {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.92)) {
                                    expandedProjectID = (expandedProjectID == proj.id) ? nil : proj.id
                                }
                            },
                            onRelay: { store.initiateRelay(row: $0, to: $1) }, onUnlink: { store.unlinkSession($0) },
                            onViewAll: { store.openMainWindow(tab: .sessions) }
                        )
                    }
                } else {
                    let allTimeline = RelayTimelineHelper.sortedTimeline(projects: projects)
                    let shown = Array(allTimeline.prefix(24))
                    let dupTitles = RelayTimelineHelper.duplicateTitleSet(in: shown.map(\.row))
                    ForEach(shown, id: \.row.id) { item in
                        RelayTimelineSessionCard(
                            projectName: item.projectName, fullPathTooltip: item.cwd,
                            row: RelayTimelineHelper.localizedRow(item.row, lang: lang),
                            shortIDTag: dupTitles.contains(item.row.title) ? String(item.row.sessionId.suffix(5)) : nil,
                            destinations: destinations, palette: palette, lang: lang, isDisabled: store.isPerformingAction,
                            onRelay: { store.initiateRelay(row: item.row, to: $0) }, onUnlink: { store.unlinkSession(item.row) }
                        )
                    }
                    if allTimeline.count > shown.count {
                        Button { store.openMainWindow(tab: .sessions) } label: {
                            HStack(spacing: 4) {
                                Spacer()
                                Text(L10n.tr("View all \(allTimeline.count) sessions", "查看全部 \(allTimeline.count) 条会话", lang: lang)).font(.system(size: 11, weight: .medium))
                                Image(systemName: "arrow.up.right").font(.system(size: 9.5, weight: .semibold))
                                Spacer()
                            }.foregroundStyle(palette.secondaryInk).padding(.vertical, 6).odoCard(palette: palette)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Stacked Mode

    private func stackedCompactCardView(projects: [RelayProjectGroup], destinations: [String]) -> some View {
        let timeline = RelayTimelineHelper.sortedTimeline(projects: projects)
        let visible = Array(timeline.prefix(maxRows))
        let dupTitles = RelayTimelineHelper.duplicateTitleSet(in: visible.map(\.row))

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.tr("Session Relay", "跨端接力", lang: lang)).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primaryInk)
                if !timeline.isEmpty {
                    Text("\(timeline.count)").font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(palette.accent)
                        .padding(.horizontal, 6).padding(.vertical, 1.5).background(Capsule().fill(palette.accentSoft))
                } else if !store.hasLoadedRelay {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: 10, height: 10)
                        Text(L10n.tr("Scanning", "扫描中", lang: lang)).font(.system(size: 10, weight: .medium)).foregroundStyle(palette.secondaryInk)
                    }.padding(.horizontal, 6).padding(.vertical, 1.5).background(Capsule().fill(palette.insetSurface))
                } else {
                    HStack(spacing: 4) {
                        Circle().fill(store.relay.isInstalled ? palette.okBar : palette.tertiaryInk).frame(width: 5.5, height: 5.5)
                        Text(store.relay.isInstalled ? L10n.tr("Ready", "已就绪", lang: lang) : L10n.tr("Unavailable", "未就绪", lang: lang))
                            .font(.system(size: 10, weight: .medium)).foregroundStyle(store.relay.isInstalled ? palette.okInk : palette.secondaryInk)
                    }.padding(.horizontal, 6).padding(.vertical, 1.5).background(Capsule().fill(palette.insetSurface))
                }
                Spacer()
            }.padding(.horizontal, 10)

            if !store.hasLoadedRelay {
                stackedNotice(title: L10n.tr("Scanning local sessions…", "正在扫描本地会话…", lang: lang), subtitle: L10n.tr("Checking Claude, Codex, and Antigravity workspaces.", "正在检索 Claude、Codex 与 Antigravity 的本地工作区。", lang: lang))
            } else if !store.relay.isInstalled {
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.relay.lastError ?? L10n.tr("Session relay is not ready yet. Refresh to retry scanning local sessions.", "跨端接力暂未就绪，可点击重试重新扫描本地会话。", lang: lang))
                        .font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk)
                    Button { Task { await store.refreshAll(forceSlowCLI: true) } } label: {
                        Text(L10n.tr("Retry", "重新扫描", lang: lang)).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.primaryInk)
                            .padding(.horizontal, 9).padding(.vertical, 3.5).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.insetSurface))
                    }.buttonStyle(.plain).disabled(store.isRefreshing)
                }.padding(.horizontal, 10).padding(.bottom, 4)
            } else if visible.isEmpty {
                stackedNotice(title: L10n.tr("No recent sessions found", "暂未发现可接力会话", lang: lang), subtitle: L10n.tr("Start a conversation in Claude, Codex, or Antigravity to continue it here.", "在 Claude、Codex 或 Antigravity 中开始对话后，会自动出现在这里。", lang: lang))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.row.id) { idx, item in
                        if idx > 0 { Rectangle().fill(palette.hairline).frame(height: 0.5).padding(.horizontal, 12) }
                        ClockerSessionHoverRow(
                            projectName: item.projectName, row: RelayTimelineHelper.localizedRow(item.row, lang: lang), destinations: destinations, palette: palette, lang: lang,
                            isDisabled: store.isPerformingAction, shortIDTag: dupTitles.contains(item.row.title) ? String(item.row.sessionId.suffix(5)) : nil,
                            onRelay: { store.initiateRelay(row: item.row, to: $0) }, onUnlink: { store.unlinkSession(item.row) }
                        )
                    }
                    if timeline.count > visible.count {
                        Rectangle().fill(palette.hairline).frame(height: 0.5).padding(.horizontal, 12)
                        Button { store.openMainWindow(tab: .sessions) } label: {
                            HStack(spacing: 3) {
                                Spacer()
                                Text(L10n.tr("View all \(timeline.count) sessions", "查看全部 \(timeline.count) 条会话", lang: lang)).font(.system(size: 10.5, weight: .medium))
                                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                                Spacer()
                            }.foregroundStyle(palette.secondaryInk).padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.vertical, 8).odoCard(palette: palette)
    }

    private func stackedNotice(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.primaryInk)
            Text(subtitle).font(.system(size: 11)).foregroundStyle(palette.secondaryInk)
        }.padding(.horizontal, 10).padding(.bottom, 4)
    }

    private func emptyStateCard(_ message: String) -> some View {
        VStack(spacing: 8) {
            TokenBarIcon(.relay, palette: palette, tone: .accent, size: 22)
            Text(message).font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 22).padding(.horizontal, 16).odoCard(palette: palette)
    }
}

// MARK: - Collapsible Project Accordion & Chronological Timeline Cards

private struct RelayProjectAccordionCard: View {
    let project: RelayProjectGroup
    let destinations: [String]
    let palette: TokenBarPalette
    let lang: AppLanguage
    let isExpanded, isDisabled: Bool
    let onToggleExpand: () -> Void
    let onRelay: (RelaySessionRow, String) -> Void
    let onUnlink: (RelaySessionRow) -> Void
    let onViewAll: () -> Void
    @State private var hovered = false

    var body: some View {
        let newest = project.sessions[0]
        let hasUpdates = project.sessions.contains { $0.status == "updated" || $0.links.values.contains { $0.status == "updated" } }
        let dupTitles = RelayTimelineHelper.duplicateTitleSet(in: project.sessions)
        let locProjectTime = RelayTimelineHelper.localizedUpdatedLabel(project.updatedLabel, lang: lang)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                ProviderIconTile(slug: newest.sourceApp, level: .ok, palette: palette, tileSize: 30, iconSize: 16, showStatusBadge: false)
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        Text(project.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(palette.primaryInk).lineLimit(1).truncationMode(.tail).odoTooltip(project.cwd, palette: palette)
                        Text("\(project.sessions.count)").font(.system(size: 9.5, weight: .semibold).monospacedDigit()).foregroundStyle(palette.neutralPillInk)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(palette.neutralPillBg)).fixedSize(horizontal: true, vertical: false)
                    }
                    Text(newest.title).font(.system(size: 11.5)).foregroundStyle(palette.secondaryInk).lineLimit(1).truncationMode(.tail)
                }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    if hasUpdates { Text("↻").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.accent) }
                    if !locProjectTime.isEmpty { Text(locProjectTime).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(palette.tertiaryInk).lineLimit(1).fixedSize(horizontal: true, vertical: false) }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(hovered || isExpanded ? palette.secondaryInk : palette.tertiaryInk).rotationEffect(.degrees(isExpanded ? 180 : 0))
                }.fixedSize(horizontal: true, vertical: false)
            }
            .frame(minHeight: 38).padding(.horizontal, 11).padding(.vertical, 9).contentShape(Rectangle()).onTapGesture(perform: onToggleExpand)

            if isExpanded {
                Rectangle().fill(palette.hairline).frame(height: 0.75)
                VStack(spacing: 0) {
                    ForEach(Array(project.sessions.prefix(10).enumerated()), id: \.element.id) { idx, row in
                        if idx > 0 { Rectangle().fill(palette.hairline).frame(height: 0.5).padding(.horizontal, 11) }
                        ClockerSessionHoverRow(
                            projectName: project.name, row: RelayTimelineHelper.localizedRow(row, lang: lang), destinations: destinations, palette: palette, lang: lang,
                            isDisabled: isDisabled, showProjectName: false, shortIDTag: dupTitles.contains(row.title) ? String(row.sessionId.suffix(5)) : nil,
                            showExtendedMeta: false, bareSourceIcon: true, horizontalPadding: 11, verticalPadding: 6.5,
                            onRelay: { onRelay(row, $0) }, onUnlink: { onUnlink(row) }
                        )
                    }
                    if project.sessions.count > 10 {
                        Rectangle().fill(palette.hairline).frame(height: 0.5).padding(.horizontal, 11)
                        Button(action: onViewAll) {
                            HStack(spacing: 3) {
                                Spacer()
                                Text(L10n.tr("View all \(project.sessions.count) sessions", "查看全部 \(project.sessions.count) 条会话", lang: lang)).font(.system(size: 10.5, weight: .medium))
                                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                                Spacer()
                            }.foregroundStyle(palette.secondaryInk).padding(.vertical, 6.5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.background(palette.cardElevated)
            }
        }
        .background(palette.cardSurface).clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(hovered || isExpanded ? palette.cardBorderHover : palette.cardBorder, lineWidth: 1))
        .onHover { hovered = $0 }
    }
}

private struct RelayTimelineSessionCard: View {
    let projectName: String
    var fullPathTooltip: String? = nil
    let row: RelaySessionRow
    var shortIDTag: String? = nil
    let destinations: [String]
    let palette: TokenBarPalette
    let lang: AppLanguage
    let isDisabled: Bool
    let onRelay: (String) -> Void
    let onUnlink: () -> Void
    @State private var hovered = false

    var body: some View {
        let targets = destinations.filter { $0 != row.sourceApp && !(row.isCloud && row.sourceApp == "codex" && $0 != "claude") }
        let isLinked = !row.links.isEmpty || row.linkedTo != nil
        let canRelay = !targets.isEmpty || isLinked
        let hasUpdates = row.status == "updated" || row.links.values.contains { $0.status == "updated" }
        let locTime = RelayTimelineHelper.localizedUpdatedLabel(row.updatedLabel, lang: lang)
        NativeMenuTrigger(isDisabled: isDisabled || !canRelay, alignment: .trailing(inset: 11), onHoverChanged: { hovered = $0 }) {
            RelayMenuBuilder.buildMenu(row: row, targets: targets, palette: palette, lang: lang, onRelay: onRelay, onUnlink: onUnlink)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                ProviderIconTile(slug: row.sourceApp, level: .ok, palette: palette, tileSize: 30, iconSize: 16, showStatusBadge: false)
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        Text(row.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.primaryInk).lineLimit(1).truncationMode(.tail)
                        if let shortIDTag {
                            Text("#\(shortIDTag)").font(.system(size: 9.5, weight: .medium, design: .monospaced)).foregroundStyle(palette.tertiaryInk)
                        }
                    }
                    Text("\(projectName) · \(ThemeTokens.appDisplayName(row.sourceApp))").font(.system(size: 11)).foregroundStyle(palette.secondaryInk).lineLimit(1).truncationMode(.middle).odoTooltip(fullPathTooltip ?? "", palette: palette)
                }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 4) {
                        if hasUpdates { Text("↻").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.accent) }
                        if !locTime.isEmpty { Text(locTime).font(.system(size: 10).monospacedDigit()).foregroundStyle(palette.tertiaryInk).lineLimit(1).fixedSize(horizontal: true, vertical: false) }
                    }
                    if canRelay {
                        Text(L10n.tr("Relay", "接力", lang: lang)).font(.system(size: 10, weight: .medium))
                            .foregroundStyle(hovered ? palette.accent : palette.secondaryInk)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovered ? palette.accentSoft : palette.neutralPillBg))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .frame(minHeight: 38).padding(.horizontal, 11).padding(.vertical, 9)
            .odoCard(palette: palette, hovered: canRelay && hovered)
            .contentShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
        }
    }
}

// INPUT: MonitorStore relay snapshot, toolbar search/source filter bindings, TokenBarPalette, RelayTimelineHelper, and ClockerSessionHoverRow.
// OUTPUT: Desktop Cross-Agent Session Relay workbench with search/provider filter bar, smart-relay notice, per-project collapsible cards, and timeline view.
// POS: Surface 2 Sessions Relay workbench in Sources/TokenMonitorApp/Views/MainSessionsView.swift.

import SwiftUI
import TokenMonitorCore

enum SessionSourceFilter: String, CaseIterable, Identifiable {
    case all, claude, codex, antigravity
    var id: String { rawValue }
}

struct MainSessionsFilterBar: View {
    @Binding var searchText: String
    @Binding var sourceFilter: SessionSourceFilter
    let palette: TokenBarPalette
    let lang: AppLanguage

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                TokenBarIcon(.search, palette: palette, tone: .muted, size: 12.5)
                TextField(L10n.tr("Search sessions or projects…", "搜索会话或项目…", lang: lang), text: $searchText)
                    .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(palette.primaryInk)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11.5)).foregroundStyle(palette.tertiaryInk) }
                        .buttonStyle(.plain).odoTooltip(L10n.tr("Clear search", "清空搜索", lang: lang), palette: palette, edge: .bottom)
                }
            }
            .padding(.horizontal, 10).frame(minWidth: 160, maxWidth: .infinity).frame(height: 30)
            .odoCard(palette: palette, radius: 8)

            TokenBarSegmentedControl(
                options: SessionSourceFilter.allCases, selection: $sourceFilter,
                titleForOption: { opt in
                    switch opt {
                    case .all: return L10n.tr("All", "全部", lang: lang)
                    case .claude: return "Claude"
                    case .codex: return "Codex"
                    case .antigravity: return "Antigravity"
                    }
                },
                palette: palette, height: 30, horizontalPadding: 10, fontSize: 11.5
            )
        }
        .frame(maxWidth: 820, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MainSessionsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    let palette: TokenBarPalette
    @Binding var searchText: String
    @Binding var sourceFilter: SessionSourceFilter
    @State private var expandedProjects: Set<String> = []
    @State private var showAllProjects = false
    @State private var showAllTimeline = false
    @State private var dismissBtnHovered = false

    private var lang: AppLanguage { store.lang }

    var body: some View {
        let destinations = store.relay.availableApps.isEmpty ? ["claude", "codex", "antigravity"] : store.relay.availableApps
        let hasAnyNonMirrorSession = store.relay.projects.contains { $0.sessions.contains { $0.status != "mirror" } }
        let filteredProjects = filterProjects(store.relay.projects)

        VStack(alignment: .leading, spacing: 12) {
            if let rec = store.activeSmartRecommendation { recommendationCard(rec) }

            if !store.hasLoadedRelay {
                statusCard(isLoading: true, title: L10n.tr("Scanning Local Sessions…", "正在扫描本地会话…", lang: lang), detail: L10n.tr("Checking Claude, Codex, and Antigravity workspaces for relayable conversations.", "正在检索 Claude、Codex 与 Antigravity 的本地工作区与会话记录。", lang: lang))
            } else if !store.relay.isInstalled {
                statusCard(isLoading: false, title: L10n.tr("Session Relay Not Ready", "跨端接力暂未就绪", lang: lang), detail: store.relay.lastError ?? L10n.tr("Could not scan local sessions right now. Try refreshing to reconnect the built-in relay engine.", "暂时无法扫描本地会话，请点击刷新重试内置接力引擎。", lang: lang))
            } else if !hasAnyNonMirrorSession {
                statusCard(isLoading: false, title: L10n.tr("No Relayable Sessions Yet", "暂未发现可接力会话", lang: lang), detail: L10n.tr("Start a conversation in Claude, Codex, or Antigravity and it will appear here automatically.", "在 Claude、Codex 或 Antigravity 中开始对话后，会自动出现在这里。", lang: lang))
            } else if filteredProjects.isEmpty {
                statusCard(isLoading: false, title: L10n.tr("No Matching Sessions", "未找到匹配的会话", lang: lang), detail: L10n.tr("Try clearing your search query or switching the provider filter.", "尝试清空搜索关键词或切换服务商筛选条件。", lang: lang))
            } else if store.preferences.relayViewMode == .byTimeline {
                timelineCard(projects: filteredProjects, destinations: destinations)
            } else {
                let visibleProjects = showAllProjects ? filteredProjects : Array(filteredProjects.prefix(20))
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(visibleProjects, id: \.id) { projectCard(project: $0, destinations: destinations) }
                    if filteredProjects.count > visibleProjects.count {
                        Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { showAllProjects = true } } label: {
                            HStack(spacing: 4) {
                                Spacer()
                                Text(L10n.tr("Show all \(filteredProjects.count) projects", "展开全部 \(filteredProjects.count) 个项目", lang: lang)).font(.system(size: 11.5, weight: .medium))
                                Spacer()
                            }.foregroundStyle(palette.secondaryInk).padding(.vertical, 8).odoCard(palette: palette)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: 820, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timelineCard(projects: [RelayProjectGroup], destinations: [String]) -> some View {
        let allItems = RelayTimelineHelper.sortedTimeline(projects: projects)
        let visible = showAllTimeline ? allItems : Array(allItems.prefix(40))
        let dupTitles = RelayTimelineHelper.duplicateTitleSet(in: visible.map(\.row))
        let countLabel = allItems.count > visible.count ? "\(visible.count) / \(allItems.count)" : "\(allItems.count)"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "clock").font(.system(size: 11.5)).foregroundStyle(palette.tertiaryInk)
                Text(L10n.tr("Recent Timeline", "最近时间线", lang: lang)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(palette.primaryInk)
                Text(countLabel).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                Spacer()
            }.padding(.horizontal, 13).padding(.vertical, 8).background(palette.cardElevated)
            Rectangle().fill(palette.hairline).frame(height: 0.75)
            VStack(spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.row.id) { idx, item in
                    if idx > 0 { Rectangle().fill(palette.hairline).frame(height: 0.5).padding(.horizontal, 13) }
                    ClockerSessionHoverRow(
                        projectName: item.projectName, row: RelayTimelineHelper.localizedRow(item.row, lang: lang),
                        destinations: destinations, palette: palette, lang: lang, isDisabled: store.isPerformingAction,
                        showProjectName: true, shortIDTag: dupTitles.contains(item.row.title) ? String(item.row.sessionId.suffix(5)) : nil,
                        showExtendedMeta: true, bareSourceIcon: true, horizontalPadding: 13, verticalPadding: 8,
                        onRelay: { store.initiateRelay(row: item.row, to: $0) }, onUnlink: { store.unlinkSession(item.row) }
                    )
                }
                if allItems.count > visible.count {
                    Rectangle().fill(palette.hairline).frame(height: 0.5).padding(.horizontal, 13)
                    Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { showAllTimeline = true } } label: {
                        HStack(spacing: 4) {
                            Text(L10n.tr("Show all \(allItems.count) sessions", "展开全部 \(allItems.count) 条会话", lang: lang)).font(.system(size: 11, weight: .medium))
                            Spacer()
                        }.foregroundStyle(palette.secondaryInk).padding(.horizontal, 13).padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .background(palette.cardSurface).clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
    }

    private func recommendationCard(_ rec: SmartRelayRecommendation) -> some View {
        let fromName = ThemeTokens.appDisplayName(rec.fromApp), toName = ThemeTokens.appDisplayName(rec.toApp)
        let statusText: String = {
            if rec.reasonLevel == .exhausted { return L10n.tr("\(fromName) exhausted", "\(fromName) 额度已耗尽", lang: lang) }
            let usedPct = Int(max(0, min(100, rec.fromUsedPercent ?? 95)).rounded())
            if store.preferences.quotaMetricMode == .remaining {
                return L10n.tr("\(fromName) \(max(0, 100 - usedPct))% left", "\(fromName) 额度仅剩 \(max(0, 100 - usedPct))%", lang: lang)
            }
            return L10n.tr("\(fromName) \(usedPct)% used", "\(fromName) 额度已用 \(usedPct)%", lang: lang)
        }()
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(statusText).font(.system(size: 12.5, weight: .semibold).monospacedDigit()).foregroundStyle(palette.critInk)
                    Text("·").font(.system(size: 12)).foregroundStyle(palette.tertiaryInk)
                    Text(L10n.tr("Continue in \(toName)", "可转至 \(toName) 继续", lang: lang)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.primaryInk)
                }
                Text(rec.sessionTitle).font(.system(size: 11)).foregroundStyle(palette.secondaryInk).lineLimit(1)
            }
            Spacer(minLength: 10)
            HStack(spacing: 6) {
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { store.executeSmartRecommendation(rec) } } label: {
                    Text(L10n.tr("Relay to \(toName)", "接力至 \(toName)", lang: lang)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(palette.accentOnFillInk)
                        .padding(.horizontal, 12).padding(.vertical, 6).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.accent))
                }.buttonStyle(.plain).fixedSize(horizontal: true, vertical: false).disabled(store.isPerformingAction).opacity(store.isPerformingAction ? 0.5 : 1.0)
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { store.dismissSmartRecommendation(rec) } } label: {
                    Image(systemName: "xmark").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(palette.tertiaryInk)
                        .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(dismissBtnHovered ? palette.rowHover : Color.clear))
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }.buttonStyle(.plain).onHover { dismissBtnHovered = $0 }.odoTooltip(L10n.tr("Dismiss recommendation", "关闭此建议", lang: lang), palette: palette, edge: .bottom)
            }
        }.padding(.horizontal, 13).padding(.vertical, 10).odoCard(palette: palette)
    }

    private func projectCard(project: RelayProjectGroup, destinations: [String]) -> some View {
        let isExpanded = expandedProjects.contains(project.id)
        let visibleRows = isExpanded ? project.sessions : Array(project.sessions.prefix(3))
        let hiddenCount = max(0, project.sessions.count - visibleRows.count)
        let dupTitles = RelayTimelineHelper.duplicateTitleSet(in: project.sessions)
        let moreLabel = hiddenCount == 1
            ? L10n.tr("Show 1 more session", "展开其余 1 条会话", lang: lang)
            : L10n.tr("Show \(hiddenCount) more sessions", "展开其余 \(hiddenCount) 条会话", lang: lang)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "folder").font(.system(size: 11.5)).foregroundStyle(palette.tertiaryInk)
                Text(project.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(palette.primaryInk).lineLimit(1)
                Text("\(project.sessions.count)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                Spacer()
                if !project.updatedLabel.isEmpty {
                    Text(RelayTimelineHelper.localizedUpdatedLabel(project.updatedLabel, lang: lang)).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                }
            }.padding(.horizontal, 13).padding(.vertical, 8).background(palette.cardElevated)
            Rectangle().fill(palette.hairline).frame(height: 0.75)

            VStack(spacing: 0) {
                ForEach(Array(visibleRows.enumerated()), id: \.element.id) { idx, row in
                    if idx > 0 { Rectangle().fill(palette.hairline).frame(height: 0.5).padding(.horizontal, 13) }
                    ClockerSessionHoverRow(
                        projectName: project.name, row: RelayTimelineHelper.localizedRow(row, lang: lang),
                        destinations: destinations, palette: palette, lang: lang, isDisabled: store.isPerformingAction,
                        showProjectName: false, shortIDTag: dupTitles.contains(row.title) ? String(row.sessionId.suffix(5)) : nil,
                        showExtendedMeta: true, bareSourceIcon: true, horizontalPadding: 13, verticalPadding: 8,
                        onRelay: { store.initiateRelay(row: row, to: $0) }, onUnlink: { store.unlinkSession(row) }
                    )
                }
                if project.sessions.count > 3 {
                    Rectangle().fill(palette.hairline).frame(height: 0.5).padding(.horizontal, 13)
                    Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.90)) {
                            if isExpanded { expandedProjects.remove(project.id) } else { expandedProjects.insert(project.id) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(isExpanded ? L10n.tr("Show fewer sessions", "收起部分会话", lang: lang) : moreLabel).font(.system(size: 11, weight: .medium))
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(isExpanded ? 180 : 0))
                            Spacer()
                        }.foregroundStyle(palette.secondaryInk).padding(.horizontal, 13).padding(.vertical, 7.5).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .background(palette.cardSurface).clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
    }

    private func filterProjects(_ projects: [RelayProjectGroup]) -> [RelayProjectGroup] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let qNoHash = q.hasPrefix("#") ? String(q.dropFirst()) : q
        return projects.compactMap { proj in
            let rows = proj.sessions.filter { row in
                guard row.status != "mirror" else { return false }
                if sourceFilter != .all && row.sourceApp.lowercased() != sourceFilter.rawValue { return false }
                if q.isEmpty { return true }
                let dispApp = ThemeTokens.appDisplayName(row.sourceApp).lowercased()
                return proj.name.lowercased().contains(q) || proj.cwd.lowercased().contains(q)
                    || row.title.lowercased().contains(q) || row.sourceApp.lowercased().contains(q)
                    || dispApp.contains(q) || (!qNoHash.isEmpty && row.sessionId.lowercased().hasSuffix(qNoHash))
            }
            guard !rows.isEmpty else { return nil }
            let updated = rows.first?.updatedLabel.isEmpty == false ? rows.first!.updatedLabel : proj.updatedLabel
            return RelayProjectGroup(cwd: proj.cwd, name: proj.name, updatedLabel: updated, sessions: rows)
        }
    }

    private func statusCard(isLoading: Bool, title: String, detail: String) -> some View {
        VStack(spacing: isLoading ? 10 : 8) {
            if isLoading { ProgressView().controlSize(.small) } else { TokenBarIcon(.relay, palette: palette, tone: .accent, size: 26) }
            Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(palette.primaryInk)
            Text(detail).font(.system(size: 12)).foregroundStyle(palette.secondaryInk).multilineTextAlignment(.center).frame(maxWidth: 420)
        }.frame(maxWidth: .infinity).padding(.vertical, 34).odoCard(palette: palette)
    }
}

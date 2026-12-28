// INPUT: RelayPairStore, Claude/Codex/Antigravity relay adapters, CodexAppServerActor, and ProviderQuotaSnapshots.
// OUTPUT: 100% native Swift cross-agent session relay engine powering Odo UI and odo-cli (hook pull & 5 MCP tools).
// POS: Central cross-agent relay orchestrator in Sources/TokenMonitorCore/Relay/NativeRelayEngine.swift.

import Foundation

public struct RelayHookOutput: Equatable, Sendable {
    public let additionalContext: String; public let systemMessage: String?
    public init(additionalContext: String, systemMessage: String? = nil) { self.additionalContext = additionalContext; self.systemMessage = systemMessage }
}

public struct RelayPluginStatus: Equatable, Sendable {
    public let claudeHookActive, codexHookActive, antigravityHookActive, legacyCcxDetected, legacyAgyxDetected: Bool
    public func hasHook(for tool: String) -> Bool {
        switch tool.lowercased() { case "claude": return claudeHookActive; case "codex": return codexHookActive; case "antigravity": return antigravityHookActive; default: return false }
    }
}

public struct NativeRelayEngine: Sendable {
    public let pairStore: RelayPairStore; public let codexAppServer: CodexAppServerActor
    public init(pairStore: RelayPairStore = .live, codexAppServer: CodexAppServerActor = .shared) { self.pairStore = pairStore; self.codexAppServer = codexAppServer }

    public func availableApps() -> [String] {
        let apps = [("claude", ClaudeRelayAdapter.isInstalled()), ("codex", CodexRelayAdapter.isInstalled()), ("antigravity", AntigravityRelayAdapter.isInstalled())].compactMap { $1 ? $0 : nil }
        return apps.isEmpty ? ["claude", "codex", "antigravity"] : apps
    }

    public func buildMenuSnapshot(quotas: [ProviderID: ProviderQuotaSnapshot], maxProjects: Int = 8, perSide: Int = 6, now: Date = Date()) async -> CcxRelaySnapshot {
        let apps = availableApps(), pairs = pairStore.load()
        async let claudeTask = Task.detached(priority: .utility) { ClaudeRelayAdapter.listSessions(limit: 200) }.value
        async let agyTask = Task.detached(priority: .utility) { AntigravityRelayAdapter.listSessions(limit: 200) }.value
        async let codexTask = CodexRelayAdapter.listThreads(limit: 200, appServer: codexAppServer)
        async let mirrorsTask = CodexRelayAdapter.readImportHistories(appServer: codexAppServer)

        let allDiscovered = await claudeTask + (await codexTask) + (await agyTask), mirrorIDs = Set((await mirrorsTask).values)
        var byToolAndID: [String: RelayDiscoveredSession] = Dictionary(minimumCapacity: allDiscovered.count)
        var projectBuckets: [String: (maxMtime: TimeInterval, byApp: [String: [RelayDiscoveredSession]])] = [:]
        for s in allDiscovered {
            byToolAndID["\(s.tool):\(s.id)"] = s
            guard !s.cwd.isEmpty, !s.cwd.contains("/scratch-workspaces/"), FileManager.default.fileExists(atPath: s.cwd) else { continue }
            let canonical = URL(fileURLWithPath: s.cwd).resolvingSymlinksInPath().standardizedFileURL.path; guard !canonical.isEmpty else { continue }
            var b = projectBuckets[canonical] ?? (0, [:]); if s.mtime > b.maxMtime { b.maxMtime = s.mtime }
            b.byApp[s.tool, default: []].append(s); projectBuckets[canonical] = b
        }

        let sortedCwds = projectBuckets.sorted { $0.value.maxMtime > $1.value.maxMtime }.prefix(maxProjects)
        let displayNames = Self.disambiguatedProjectNames(for: sortedCwds.map(\.key))
        var groups: [RelayProjectGroup] = []
        for (cwd, bucket) in sortedCwds {
            var timedRows: [(TimeInterval, RelaySessionRow)] = []
            for tool in ["claude", "codex", "antigravity"] {
                for s in (bucket.byApp[tool] ?? []).sorted(by: { $0.mtime > $1.mtime }).prefix(perSide) {
                    timedRows.append((s.mtime, await buildSessionRow(session: s, allPairs: pairs, sessionLookup: byToolAndID, mirrorThreadIDs: mirrorIDs, now: now)))
                }
            }
            let rows = timedRows.sorted { $0.0 > $1.0 }.map(\.1)
            if !rows.isEmpty {
                let name = displayNames[cwd] ?? (cwd as NSString).lastPathComponent
                groups.append(RelayProjectGroup(cwd: cwd, name: name.isEmpty ? cwd : name, updatedLabel: formatRelativeAge(mtime: bucket.maxMtime, now: now), sessions: rows))
            }
        }
        return CcxRelaySnapshot(isInstalled: true, binaryPath: "Odo Native", version: "native", availableApps: apps, projects: groups, standaloneAutostartEnabled: false, pendingHistoryRepairs: CodexRelayAdapter.countPendingHistoryRepairs(pairStore: pairStore), smartRecommendation: CcxBridgeActor.computeSmartRecommendation(projects: groups, availableApps: apps, quotas: quotas), lastError: nil, updatedAt: now)
    }

    public static func disambiguatedProjectNames(for cwds: [String]) -> [String: String] {
        let unique = Array(Set(cwds))
        let comps = Dictionary(uniqueKeysWithValues: unique.map { ($0, URL(fileURLWithPath: $0).pathComponents.filter { $0 != "/" && !$0.isEmpty }) })
        var depths = Dictionary(uniqueKeysWithValues: unique.map { ($0, 1) })
        func labelFor(_ cwd: String, depth: Int) -> String { let p = comps[cwd] ?? []; return p.isEmpty ? cwd : p.suffix(min(depth, p.count)).joined(separator: "/") }

        for _ in 0..<8 {
            var buckets: [String: [String]] = [:], bumped = false
            for c in unique { buckets[labelFor(c, depth: depths[c] ?? 1).lowercased(), default: []].append(c) }
            for (_, col) in buckets where col.count > 1 {
                for c in col where (depths[c] ?? 1) < (comps[c]?.count ?? 1) { depths[c] = (depths[c] ?? 1) + 1; bumped = true }
            }
            if !bumped { break }
        }

        var result = Dictionary(uniqueKeysWithValues: unique.map { ($0, labelFor($0, depth: depths[$0] ?? 1)) })
        var byLeaf: [String: [String]] = [:]
        for c in unique { byLeaf[(comps[c]?.last ?? c).lowercased(), default: []].append(c) }
        for (_, group) in byLeaf where group.count > 1 && group.contains(where: { (result[$0]?.count ?? 0) > 22 }) {
            let parents = group.map { c -> (cwd: String, leaf: String, parent: String) in let p = comps[c] ?? []; return (c, p.last ?? c, p.dropLast().last ?? "") }
            guard Set(parents.map { $0.parent.lowercased() }).count == parents.count else { continue }
            var sufLen = 6; while sufLen <= 14 && Set(parents.map { String($0.parent.suffix(sufLen)) }).count < parents.count { sufLen += 2 }
            guard Set(parents.map { String($0.parent.suffix(sufLen)).lowercased() }).count == parents.count else { continue }
            for item in parents where !item.parent.isEmpty { result[item.cwd] = "\(item.leaf) (\(item.parent.count > sufLen ? "…\(item.parent.suffix(sufLen))" : item.parent))" }
        }
        return result
    }

    private func buildSessionRow(session: RelayDiscoveredSession, allPairs: [RelayPairRecord], sessionLookup: [String: RelayDiscoveredSession], mirrorThreadIDs: Set<String>, now: Date) async -> RelaySessionRow {
        var links: [String: RelayLinkInfo] = [:], anyUpdated = false, firstPartnerId: String?, partnerTokens: Int?, partnerIdle: Int?
        for pair in allPairs where !pair.borrowed && pair.sides[session.tool]?.id == session.id {
            guard let mine = pair.sides[session.tool], let (pTool, pSide) = pair.partnerSide(for: session.tool) else { continue }
            firstPartnerId = firstPartnerId ?? pSide.id
            let unsynced = await hasPendingUnitsSinceCursor(session: session, side: mine, now: now); if unsynced { anyUpdated = true }
            links[pTool] = RelayLinkInfo(id: pSide.id, status: unsynced ? "updated" : "linked")
            if partnerTokens == nil, let ps = sessionLookup["\(pTool):\(pSide.id)"] {
                if pTool == "claude" { partnerTokens = ps.ownTokens; partnerIdle = ps.idleMinutes }
                else if pTool == "codex", let path = ps.filePath { let ctx = await CodexRelayAdapter.readRolloutContextState(rolloutPath: path, now: now); partnerTokens = ctx.tokens; partnerIdle = ctx.idleMinutes }
            }
        }
        let status = anyUpdated ? "updated" : (!links.isEmpty ? "linked" : ((session.tool == "codex" && mirrorThreadIDs.contains(session.id)) ? "mirror" : "new"))
        return RelaySessionRow(sourceApp: session.tool, sessionId: session.id, title: session.title, updatedLabel: formatRelativeAge(mtime: session.mtime, now: now), status: status, linkedTo: firstPartnerId, links: links, cwd: session.cwd, partnerTokens: partnerTokens, partnerIdleMinutes: partnerIdle, ownTokens: session.ownTokens, isCloud: false, updatedAtEpoch: session.mtime)
    }

    private func hasPendingUnitsSinceCursor(session: RelayDiscoveredSession, side: RelayPairSide, now: Date) async -> Bool {
        switch session.tool {
        case "antigravity": return session.steps.map { $0 > side.cursor } ?? false
        case "codex":
            if let pm = side.updatedAt, abs(pm - session.mtime) < 1.0, (now.timeIntervalSince1970 - session.mtime) > 5.0 { return false }
            return (await CodexRelayAdapter.readUnits(threadId: session.id, appServer: codexAppServer)).dropFirst(max(0, side.cursor)).contains { $0 != nil }
        case "claude": return session.filePath.map { ClaudeRelayAdapter.readUnits(filePath: $0, includeImported: false).dropFirst(max(0, side.cursor)).contains { $0 != nil } } ?? false
        default: return false
        }
    }

    public func locateSession(tool: String?, idOrPrefix: String) async -> RelayDiscoveredSession? {
        for t in (tool.map { [$0] } ?? ["claude", "codex", "antigravity"]) {
            switch t {
            case "claude": if let s = ClaudeRelayAdapter.locateSession(idOrPrefix: idOrPrefix) { return s }
            case "codex":
                if let m = await CodexRelayAdapter.readThreadMetadata(threadId: idOrPrefix, appServer: codexAppServer) { return m.session }
                if let hit = (await CodexRelayAdapter.listThreads(limit: 200, appServer: codexAppServer)).first(where: { $0.id == idOrPrefix || $0.id.hasPrefix(idOrPrefix) }) { return hit }
            case "antigravity": if let s = AntigravityRelayAdapter.locateSession(idOrPrefix: idOrPrefix) { return s }
            default: continue
            }
        }
        return nil
    }

    public func readUnits(tool: String, session: RelayDiscoveredSession, includeImported: Bool = false) async -> [RelayUnit?] {
        switch tool {
        case "claude": return session.filePath.map { ClaudeRelayAdapter.readUnits(filePath: $0, includeImported: includeImported) } ?? []
        case "codex": return await CodexRelayAdapter.readUnits(threadId: session.id, appServer: codexAppServer)
        case "antigravity": return await AntigravityRelayAdapter.readUnits(conversationId: session.id)
        default: return []
        }
    }

    public func estimateTransfer(from sourceApp: String, sessionId: String, to targetApp: String) async -> RelayTransferEstimate? {
        guard let s = await locateSession(tool: sourceApp, idOrPrefix: sessionId) else { return nil }
        let raw = await readUnits(tool: sourceApp, session: s, includeImported: false), all = raw.compactMap { $0 }
        let pair = pairStore.find(tool: sourceApp, id: s.id, other: targetApp, includeBorrowed: false)
        return RelayTranscriptNormalizer.estimateTransfer(allUnits: all, pendingUnits: pair != nil ? raw.dropFirst(max(0, pair?.sides[sourceApp]?.cursor ?? 0)).compactMap { $0 } : all)
    }

    public func continueSession(sessionId: String, from sourceApp: String, to targetApp: String, useCondensedNewConversation: Bool = false, openApp: Bool = true, lang: AppLanguage = .english) async -> RelayActionOutcome {
        guard let source = await locateSession(tool: sourceApp, idOrPrefix: sessionId) else {
            return RelayActionOutcome(success: false, heading: L10n.tr("Session Not Found", "未找到源会话", lang: lang), message: "\(sourceApp): \(sessionId)")
        }
        let targetName = RelayTranscriptNormalizer.appDisplayName(targetApp)

        if useCondensedNewConversation {
            let prompt = "Continue the “\(source.title)” session from \(RelayTranscriptNormalizer.appDisplayName(sourceApp)) (session id \(source.id))."
            let url: URL? = targetApp == "claude" ? ClaudeRelayAdapter.newConversationURL(cwd: source.cwd, prompt: prompt)
                : targetApp == "codex" ? CodexRelayAdapter.newConversationURL(cwd: source.cwd, prompt: prompt)
                : targetApp == "antigravity" ? AntigravityRelayAdapter.newConversationURL(prompt: prompt, projectId: await AntigravityRelayAdapter.ensureProject(cwd: source.cwd)) : nil
            guard let url else { return RelayActionOutcome(success: false, heading: L10n.tr("Unsupported Target", "不支持该目标应用", lang: lang), message: targetApp) }
            if openApp { await openExternalURL(url) }
            return RelayActionOutcome(success: true, heading: L10n.tr("Opened Condensed Draft", "已打开压缩新对话", lang: lang), message: L10n.tr("Send the prefilled prompt in \(targetName) to continue.", "在 \(targetName) 中发送已填入的提示词即可继续。", lang: lang))
        }

        let sourceRaw = await readUnits(tool: sourceApp, session: source, includeImported: false)
        if let pair = pairStore.find(tool: sourceApp, id: source.id, other: targetApp, includeBorrowed: false), let srcSide = pair.sides[sourceApp], let dstSide = pair.sides[targetApp] {
            let pending = sourceRaw.dropFirst(max(0, srcSide.cursor)).compactMap { $0 }
            if pending.isEmpty {
                if openApp { await openTargetApp(tool: targetApp, sessionId: dstSide.id) }
                return RelayActionOutcome(success: true, heading: L10n.tr("Already in Sync", "已同步，无新内容", lang: lang), message: L10n.tr("Opened linked \(targetName) session.", "已打开关联的 \(targetName) 会话。", lang: lang))
            }
            if targetApp == "antigravity" {
                let wrapped = await RelayTranscriptNormalizer.wrap(fromTool: sourceApp, sessionId: source.id, title: source.title, body: RelayTranscriptNormalizer.render(units: pending, budget: RelayTranscriptNormalizer.hookBudget), sourceCwd: source.cwd, targetCwd: dstSide.cwd, extraNote: RelayTranscriptNormalizer.antigravityPushNote)
                if await AntigravityRelayAdapter.pushProgress(conversationId: dstSide.id, fromTool: sourceApp, wrappedContent: wrapped) {
                    try? pairStore.updateSide(tool: sourceApp, id: source.id, partnerTool: targetApp, partnerId: dstSide.id) { $0.sides[sourceApp]?.cursor = sourceRaw.count; $0.sides[sourceApp]?.updatedAt = source.mtime }
                    if openApp { await openTargetApp(tool: targetApp, sessionId: dstSide.id) }
                    let uWord = pending.count == 1 ? "Update" : "Updates"
                    return RelayActionOutcome(success: true, heading: L10n.tr("Synced \(pending.count) \(uWord)", "已推送 \(pending.count) 条新进展", lang: lang), message: L10n.tr("Pushed directly to Antigravity session “\(source.title)”.", "已直接推送到 Antigravity 会话「\(source.title)」。", lang: lang))
                }
            }
            if !Self.detectPluginStatus().hasHook(for: targetApp) {
                let wrapped = await RelayTranscriptNormalizer.wrap(fromTool: sourceApp, sessionId: source.id, title: source.title, body: RelayTranscriptNormalizer.render(units: pending, budget: RelayTranscriptNormalizer.hookBudget), sourceCwd: source.cwd, targetCwd: dstSide.cwd)
                await copyUTF8ToClipboard(wrapped); if openApp { await openTargetApp(tool: targetApp, sessionId: dstSide.id) }
                return RelayActionOutcome(success: true, heading: L10n.tr("Delta Copied to Clipboard", "增量进展已复制到剪贴板", lang: lang), message: L10n.tr("No sync hook detected in \(targetName); paste into the opened session.", "未检测到 \(targetName) 同步 Hook；已打开会话，直接粘贴即可续接。", lang: lang))
            }
            if openApp { await openTargetApp(tool: targetApp, sessionId: dstSide.id) }
            let uWord = pending.count == 1 ? "update" : "updates"
            return RelayActionOutcome(success: true, heading: L10n.tr("Session Linked", "会话已关联", lang: lang), message: L10n.tr("\(pending.count) \(uWord) will auto-sync on your next prompt in \(targetName).", "在 \(targetName) 发送下一条消息时将自动同步 \(pending.count) 条新进展。", lang: lang))
        }

        let allUnits = sourceRaw.compactMap { $0 }, srcSide = RelayPairSide(id: source.id, cwd: source.cwd, cursor: sourceRaw.count, updatedAt: source.mtime)
        do {
            let created: RelayDiscoveredSession, targetCursor: Int
            switch targetApp {
            case "claude":
                created = try await ClaudeRelayAdapter.writeImportedSession(cwd: source.cwd, title: source.title, fromTool: sourceApp, sourceSessionId: source.id, sourceCwd: source.cwd, units: allUnits)
                targetCursor = ClaudeRelayAdapter.readUnits(filePath: created.filePath ?? "", includeImported: true).count
            case "codex":
                created = try await CodexRelayAdapter.importToCodex(claudeFilePath: sourceApp == "claude" ? source.filePath : nil, units: allUnits, title: source.title, cwd: source.cwd, fromTool: sourceApp, sourceSessionId: source.id, sourceCwd: source.cwd, appServer: codexAppServer)
                targetCursor = (await CodexRelayAdapter.readUnits(threadId: created.id, appServer: codexAppServer)).count
            case "antigravity":
                let wrapped = await RelayTranscriptNormalizer.wrap(fromTool: sourceApp, sessionId: source.id, title: source.title, body: RelayTranscriptNormalizer.render(units: allUnits, budget: RelayTranscriptNormalizer.fullBudget), sourceCwd: source.cwd, targetCwd: source.cwd, extraNote: RelayTranscriptNormalizer.antigravityImportNote)
                created = try await AntigravityRelayAdapter.createImportedConversation(cwd: source.cwd, title: source.title, wrappedContent: wrapped); targetCursor = created.steps ?? 0
            default: return RelayActionOutcome(success: false, heading: L10n.tr("Unsupported Target", "不支持的目标应用", lang: lang), message: targetApp)
            }
            try pairStore.link(toolA: sourceApp, sideA: srcSide, toolB: targetApp, sideB: RelayPairSide(id: created.id, cwd: created.cwd, cursor: targetCursor, updatedAt: created.mtime), via: "transfer")
            if let goal = source.goalCondition, !goal.isEmpty, !source.goalMet { await copyUTF8ToClipboard("/goal \(goal)") }
            if openApp { await openTargetApp(tool: targetApp, sessionId: created.id) }
            return RelayActionOutcome(success: true, heading: L10n.tr("Imported & Linked", "已导入并关联", lang: lang), message: L10n.tr("Continued “\(source.title)” in \(targetName).", "已将「\(source.title)」导入并关联至 \(targetName)。", lang: lang))
        } catch {
            return RelayActionOutcome(success: false, heading: L10n.tr("Handoff Failed", "会话转交失败", lang: lang), message: error.localizedDescription)
        }
    }

    public func unlinkSession(sessionId: String, withPartner targetApp: String? = nil, lang: AppLanguage = .english) async -> RelayActionOutcome {
        let all = pairStore.load()
        guard let tool = all.compactMap({ $0.sides.first(where: { $0.value.id == sessionId || $0.value.id.hasPrefix(sessionId) })?.key }).first,
              let fullID = all.compactMap({ $0.sides[tool]?.id }).first(where: { $0 == sessionId || $0.hasPrefix(sessionId) }) else {
            return RelayActionOutcome(success: true, heading: L10n.tr("Not Linked", "无需取消关联", lang: lang), message: L10n.tr("Session has no active link.", "该会话当前没有活跃关联。", lang: lang))
        }
        do {
            let removed = try pairStore.unlink(tool: tool, id: fullID, other: targetApp)
            let lWord = removed.count == 1 ? "link" : "links"
            return RelayActionOutcome(success: true, heading: L10n.tr("Unlinked", "已取消关联", lang: lang), message: L10n.tr("Removed \(removed.count) \(lWord); all conversations are kept.", "已解除 \(removed.count) 条关联，各方对话均完整保留。", lang: lang))
        } catch { return RelayActionOutcome(success: false, heading: L10n.tr("Unlink Error", "取消关联失败", lang: lang), message: error.localizedDescription) }
    }

    public func pullDeltasForHook(hostTool: String, sessionId: String, inputText: String = "", invocationNum: String? = nil) async -> RelayHookOutput? {
        if hostTool == "antigravity" {
            if let inv = invocationNum, !inv.isEmpty, inv != "0" { return nil }
            if invocationNum == nil && !inputText.isEmpty && !pairStore.recordAntigravityHookTurn(conversationId: sessionId, inputText: inputText) { return nil }
        }
        let pairs = pairStore.findAll(tool: hostTool, id: sessionId, includeBorrowed: true); guard !pairs.isEmpty else { return nil }
        var blocks: [String] = [], names: [String] = []
        for pair in pairs {
            guard let hostSide = pair.sides[hostTool], let (pTool, pSide) = pair.partnerSide(for: hostTool), let ps = await locateSession(tool: pTool, idOrPrefix: pSide.id) else { continue }
            let raw = await readUnits(tool: pTool, session: ps, includeImported: false), pending = raw.dropFirst(max(0, pSide.cursor)).compactMap { $0 }
            guard !pending.isEmpty else { continue }
            blocks.append(await RelayTranscriptNormalizer.wrap(fromTool: pTool, sessionId: ps.id, title: ps.title, body: RelayTranscriptNormalizer.render(units: pending, budget: RelayTranscriptNormalizer.hookBudget), sourceCwd: ps.cwd, targetCwd: hostSide.cwd))
            names.append(RelayTranscriptNormalizer.appDisplayName(pTool))
            try? pairStore.updateSide(tool: hostTool, id: sessionId, partnerTool: pTool, partnerId: pSide.id) { $0.sides[pTool]?.cursor = raw.count; $0.sides[pTool]?.updatedAt = ps.mtime }
        }
        return blocks.isEmpty ? nil : RelayHookOutput(additionalContext: blocks.joined(separator: "\n\n"), systemMessage: hostTool == "claude" ? "⇄ Synced new progress from \(names.joined(separator: ", "))." : nil)
    }

    public func executeMCPTool(host: String, name: String, arguments: [String: Any]) async -> String {
        let cwd = RelayTranscriptNormalizer.realPath((arguments["cwd"] as? String) ?? FileManager.default.currentDirectoryPath)
        switch name {
        case "list_sessions":
            let q = (arguments["query"] as? String)?.lowercased() ?? "", apps = (arguments["app"] as? String).map { [$0] } ?? ["claude", "codex", "antigravity"].filter { $0 != host }
            var lines: [String] = []
            for app in apps {
                let list: [RelayDiscoveredSession] = app == "claude" ? ClaudeRelayAdapter.listSessions(limit: 40) : app == "codex" ? await CodexRelayAdapter.listThreads(limit: 40, appServer: codexAppServer) : app == "antigravity" ? AntigravityRelayAdapter.listSessions(limit: 40) : []
                for s in list.filter({ q.isEmpty || $0.title.lowercased().contains(q) || $0.cwd.lowercased().contains(q) || $0.id.lowercased().hasPrefix(q) }).prefix(10) { lines.append("[\(app)] \(s.id) | \(s.title) | \(s.cwd)") }
            }
            return lines.isEmpty ? "No matching sessions found." : lines.joined(separator: "\n")
        case "read_session":
            guard let sid = arguments["session_id"] as? String, !sid.isEmpty else { return "Missing required parameter: session_id" }
            guard let s = await locateSession(tool: arguments["app"] as? String, idOrPrefix: sid) else { return "Session \(sid) not found." }
            let raw = await readUnits(tool: s.tool, session: s, includeImported: false).compactMap { $0 }
            return RelayTranscriptNormalizer.render(units: Array(raw.dropFirst(max(0, (arguments["offset"] as? NSNumber)?.intValue ?? 0))), budget: RelayTranscriptNormalizer.fullBudget)
        case "continue_here":
            guard let sid = arguments["session_id"] as? String, !sid.isEmpty, let src = await locateSession(tool: arguments["app"] as? String, idOrPrefix: sid) else { return "Could not find source session to continue from." }
            let raw = await readUnits(tool: src.tool, session: src, includeImported: false)
            let wrapped = await RelayTranscriptNormalizer.wrap(fromTool: src.tool, sessionId: src.id, title: src.title, body: RelayTranscriptNormalizer.render(units: raw.compactMap { $0 }, budget: RelayTranscriptNormalizer.fullBudget), sourceCwd: src.cwd, targetCwd: cwd)
            if let curID = (arguments["conversation_id"] as? String) ?? ProcessInfo.processInfo.environment["ANTIGRAVITY_CONVERSATION_ID"], !curID.isEmpty, src.tool != host {
                _ = try? pairStore.link(toolA: src.tool, sideA: RelayPairSide(id: src.id, cwd: src.cwd, cursor: raw.count, updatedAt: src.mtime), toolB: host, sideB: RelayPairSide(id: curID, cwd: cwd, cursor: 0, updatedAt: Date().timeIntervalSince1970), via: "continue")
            }
            return wrapped
        case "send_current_session":
            guard let cid = (arguments["conversation_id"] as? String) ?? (arguments["session_id"] as? String), !cid.isEmpty else { return "Missing current session/conversation ID." }
            let o = await continueSession(sessionId: cid, from: host, to: (arguments["app"] as? String) ?? (host == "claude" ? "codex" : "claude"), openApp: true); return "\(o.heading): \(o.message)"
        case "unlink":
            guard let sid = (arguments["session_id"] as? String) ?? (arguments["conversation_id"] as? String), !sid.isEmpty else { return "Missing session_id." }
            let o = await unlinkSession(sessionId: sid, withPartner: arguments["app"] as? String); return "\(o.heading): \(o.message)"
        default: return "Unknown tool: \(name)"
        }
    }

    public static func detectPluginStatus() -> RelayPluginStatus {
        let fm = FileManager.default, h = fm.homeDirectoryForCurrentUser.path
        let hasAny = { (s: String) in s.contains("odo-relay") || s.contains("tokenbar") || s.contains("ccx@ccx") }
        return RelayPluginStatus(
            claudeHookActive: hasAny((try? String(contentsOfFile: "\(h)/.claude/plugins/installed_plugins.json", encoding: .utf8)) ?? ""),
            codexHookActive: hasAny((try? String(contentsOfFile: "\(h)/.codex/config.toml", encoding: .utf8)) ?? ""),
            antigravityHookActive: ["odo-relay", "tokenbar-relay", "ccx"].contains { fm.fileExists(atPath: "\(h)/.gemini/config/plugins/\($0)/hooks.json") },
            legacyCcxDetected: fm.fileExists(atPath: "\(h)/.local/bin/ccx") || fm.fileExists(atPath: "\(h)/Library/Application Support/ccx"),
            legacyAgyxDetected: fm.fileExists(atPath: "/Applications/Agyx.app") || fm.fileExists(atPath: "\(h)/Applications/Agyx.app")
        )
    }

    private func openTargetApp(tool: String, sessionId: String) async {
        switch tool {
        case "claude": if let u = ClaudeRelayAdapter.resumeURL(sessionId: sessionId) { await openExternalURL(u) }
        case "codex": if let u = CodexRelayAdapter.resumeURL(threadId: sessionId) { await openExternalURL(u) }
        case "antigravity": _ = try? await ProcessRunner.run(executable: "/usr/bin/open", arguments: ["-a", "/Applications/Antigravity.app"], timeout: 8.0)
        default: break
        }
    }
    private func openExternalURL(_ url: URL) async { _ = try? await ProcessRunner.run(executable: "/usr/bin/open", arguments: [url.absoluteString], timeout: 8.0) }
    private func copyUTF8ToClipboard(_ text: String) async { _ = try? await ProcessRunner.run(executable: "/usr/bin/pbcopy", environment: ["__CF_USER_TEXT_ENCODING": "0x\(String(getuid(), radix: 16)):0x8000100:0x8000100"], stdinData: Data(text.utf8), timeout: 5.0) }
    private func formatRelativeAge(mtime: TimeInterval, now: Date) -> String {
        let d = max(0, Int(now.timeIntervalSince1970 - mtime)); if d < 60 { return "now" }
        let m = d / 60; return m < 60 ? "\(m)m" : ((m / 60) < 24 ? "\(m / 60)h" : "\(m / 1440)d")
    }
}

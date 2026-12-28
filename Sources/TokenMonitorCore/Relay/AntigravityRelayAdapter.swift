// INPUT: ~/.gemini/antigravity/conversation_summaries.db (SQLITE_OPEN_READONLY), ~/.gemini/config/projects/*.json, local Antigravity Hub RPC, and agentapi binary.
// OUTPUT: Native Antigravity session discovery, GetCascadeTrajectory unit extraction with anti-echo suppression, SendAgentMessage proactive push, agentapi import, and antigravity:// deep links.
// POS: Antigravity session relay adapter in Sources/TokenMonitorCore/Relay/AntigravityRelayAdapter.swift.

import Foundation
import SQLite3

public enum AntigravityRelayAdapter {
    public static func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: AntigravityQuotaCollector.antigravityHome.appendingPathComponent("conversation_summaries.db").path)
    }

    public static func listSessions(limit: Int = 300) -> [RelayDiscoveredSession] {
        let dbURL = AntigravityQuotaCollector.antigravityHome.appendingPathComponent("conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }; return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let projectRoots = loadProjectRoots()
        let sql = "SELECT conversation_id, title, preview, step_count, last_modified_time, workspace_uris, project_id FROM conversation_summaries WHERE parent_conversation_id = '' AND nesting_depth = 0 AND killed = 0 ORDER BY last_modified_time DESC LIMIT ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(max(1, min(limit, 500))))

        func col(_ i: Int32) -> String? { sqlite3_column_text(stmt, i).map { String(cString: $0) } }
        var out: [RelayDiscoveredSession] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cid = col(0), !cid.isEmpty else { continue }
            let cwd = resolveWorkspacePath(urisJSON: col(5), projectId: col(6), projectRoots: projectRoots)
            guard !cwd.isEmpty, !cwd.contains("/scratch-workspaces/") else { continue }
            let rawTitle = col(1)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallback = RelayTranscriptNormalizer.firstLineClipped(col(2) ?? "", maxChars: 60)
            let title = !rawTitle.isEmpty ? RelayTranscriptNormalizer.firstLineClipped(rawTitle, maxChars: 60) : (fallback.isEmpty ? "Untitled" : fallback)
            let mtime = max(0, DateParsing.parseISO(col(4))?.timeIntervalSince1970 ?? 0)
            out.append(RelayDiscoveredSession(tool: "antigravity", id: cid, cwd: cwd, mtime: mtime, title: title, steps: Int(sqlite3_column_int(stmt, 3))))
        }
        return out
    }

    public static func locateSession(idOrPrefix: String) -> RelayDiscoveredSession? {
        let all = listSessions(limit: 400)
        return all.first(where: { $0.id == idOrPrefix }) ?? all.first(where: { $0.id.hasPrefix(idOrPrefix) })
    }

    private static func resolveWorkspacePath(urisJSON: String?, projectId: String?, projectRoots: [String: String]) -> String {
        if let urisJSON, let arr = (try? JSONSerialization.jsonObject(with: Data(urisJSON.utf8))) as? [String] {
            for uri in arr where uri.hasPrefix("file://") {
                if let u = URL(string: uri), !u.path.isEmpty { return RelayTranscriptNormalizer.realPath(u.path) }
            }
        }
        if let pid = projectId, !pid.isEmpty, pid != "outside-of-project", let r = projectRoots[pid] { return r }
        return ""
    }

    public static func loadProjectRoots() -> [String: String] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config/projects", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [:] }
        var map: [String: String] = [:]
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            let pid = (obj["projectId"] as? String) ?? f.deletingPathExtension().lastPathComponent
            for r in ((obj["projectResources"] as? [String: Any])?["resources"] as? [[String: Any]]) ?? [] {
                if let uri = ((r["gitFolder"] as? [String: Any])?["folderUri"] as? String) ?? (r["folderUri"] as? String),
                   uri.hasPrefix("file://"), let u = URL(string: uri), !u.path.isEmpty {
                    map[pid] = RelayTranscriptNormalizer.realPath(u.path); break
                }
            }
        }
        return map
    }

    private static func fetchTrajectorySteps(conversationId: String, timeout: TimeInterval) async -> [[String: Any]]? {
        guard let data = await AntigravityQuotaCollector.callHubRPC(methodPath: "exa.language_server_pb.LanguageServerService/GetCascadeTrajectory", body: ["cascadeId": conversationId], timeout: timeout),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let traj = root["trajectory"] as? [String: Any] else { return nil }
        return traj["steps"] as? [[String: Any]]
    }

    public static func readUnits(conversationId: String) async -> [RelayUnit?] {
        guard let steps = await fetchTrajectorySteps(conversationId: conversationId, timeout: 12.0) else { return [] }
        var result: [RelayUnit?] = []; result.reserveCapacity(steps.count)
        var suppressUntilUser = false, suppressPushAck = false

        for step in steps {
            let rawType = (step["type"] as? String) ?? ""
            if rawType.contains("CHECKPOINT") { result.append(nil); continue }
            if rawType.contains("USER_INPUT") {
                suppressUntilUser = false; suppressPushAck = false
                let ui = step["userInput"] as? [String: Any]
                let rawText = (ui?["userResponse"] as? String) ?? ((ui?["items"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? "")
                if RelayTranscriptNormalizer.containsSyncMarker(rawText) { suppressUntilUser = true; result.append(nil); continue }
                let clean = RelayTranscriptNormalizer.cleanUserText(rawText)
                result.append(clean.isEmpty ? nil : RelayUnit(role: "user", text: clean))
            } else if rawType.contains("SYSTEM_MESSAGE") {
                if let sender = ((step["systemMessage"] as? [String: Any])?["agentMessage"] as? [String: Any])?["sender"] as? String,
                   sender == "ccx" || sender == "tokenbar" { suppressPushAck = true }
                result.append(nil)
            } else if suppressUntilUser {
                result.append(nil)
            } else if rawType.contains("PLANNER_RESPONSE") {
                let pr = (step["plannerResponse"] as? [String: Any]) ?? [:]
                let resp = ((pr["response"] as? String) ?? (pr["modifiedResponse"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let tcs = (pr["toolCalls"] as? [[String: Any]]) ?? []
                if suppressPushAck && tcs.isEmpty { suppressPushAck = false; result.append(nil); continue }
                suppressPushAck = false
                var parts: [String] = []
                if !resp.isEmpty && !RelayTranscriptNormalizer.containsSyncMarker(resp) { parts.append(resp) }
                for tc in tcs {
                    if let n = tc["name"] as? String, !n.isEmpty, !n.lowercased().contains("ccx"), !n.lowercased().contains("tokenbar") { parts.append("[tool \(n)]") }
                }
                result.append(parts.isEmpty ? nil : RelayUnit(role: "assistant", text: parts.joined(separator: "\n")))
            } else {
                result.append(nil)
            }
        }
        return result
    }

    public static func isConversationBusy(conversationId: String) async -> Bool {
        guard let steps = await fetchTrajectorySteps(conversationId: conversationId, timeout: 8.0) else { return true }
        let done: Set<String> = ["CORTEX_STEP_STATUS_DONE", "CORTEX_STEP_STATUS_ERROR", "CORTEX_STEP_STATUS_CANCELED"]
        return steps.contains { ($0["status"] as? String).map { !$0.isEmpty && !done.contains($0) } ?? false }
    }

    public static func pushProgress(conversationId: String, fromTool: String, wrappedContent: String) async -> Bool {
        guard !(await isConversationBusy(conversationId: conversationId)) else { return false }
        let res = await AntigravityQuotaCollector.callHubRPC(
            methodPath: "exa.language_server_pb.LanguageServerService/SendAgentMessage",
            body: ["recipient": conversationId, "senderId": "ccx", "displayTitle": "⇄ Progress from \(RelayTranscriptNormalizer.appDisplayName(fromTool))", "content": wrappedContent],
            timeout: 12.0
        )
        return res != nil
    }

    public static func resolveAgentAPIBinary() -> (executable: String, prefixArgs: [String])? {
        let fm = FileManager.default; let h = fm.homeDirectoryForCurrentUser.path
        if fm.isExecutableFile(atPath: "\(h)/.gemini/antigravity/bin/agentapi") { return ("\(h)/.gemini/antigravity/bin/agentapi", []) }
        for app in ["/Applications/Antigravity.app", "\(h)/Applications/Antigravity.app"] {
            let ls = "\(app)/Contents/Resources/bin/language_server"
            if fm.isExecutableFile(atPath: ls) { return (ls, ["agentapi"]) }
        }
        return nil
    }

    public static func ensureProject(cwd: String) async -> String? {
        let realCwd = RelayTranscriptNormalizer.realPath(cwd)
        if let existing = loadProjectRoots().first(where: { $0.value == realCwd })?.key { return existing }
        guard let data = await AntigravityQuotaCollector.callHubRPC(methodPath: "exa.language_server_pb.LanguageServerService/CreateProject", body: ["folderUri": URL(fileURLWithPath: realCwd).absoluteString], timeout: 10.0),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (obj["projectId"] as? String) ?? ((obj["project"] as? [String: Any])?["projectId"] as? String)
    }

    public static func createImportedConversation(cwd: String, title: String, wrappedContent: String) async throws -> RelayDiscoveredSession {
        guard let hub = AntigravityQuotaCollector.activeHub() else { throw AgyxNativeError.failed("Antigravity Hub is not running; open Antigravity.app first.") }
        guard let agentapi = resolveAgentAPIBinary() else { throw AgyxNativeError.notFound("Antigravity agentapi binary not found.") }
        let realCwd = RelayTranscriptNormalizer.realPath(cwd)
        let projectId = await ensureProject(cwd: realCwd)
        let cleanTitle = title.hasPrefix("⇄ ") ? title : "⇄ \(title)"
        var args = agentapi.prefixArgs + ["new-conversation", "--title=\(cleanTitle)"]
        if let model = await pickLightAckModel() { args.append("--model=\(model)") }
        args.append(wrappedContent)
        var env = ["ANTIGRAVITY_LS_ADDRESS": "127.0.0.1:\(hub.httpPort)", "ANTIGRAVITY_CSRF_TOKEN": hub.csrfToken, "ANTIGRAVITY_CONVERSATION_ID": ""]
        if let projectId, !projectId.isEmpty { env["ANTIGRAVITY_PROJECT_ID"] = projectId }

        let res = try await ProcessRunner.run(executable: agentapi.executable, arguments: args, currentDirectory: URL(fileURLWithPath: realCwd), environment: env, timeout: 45.0)
        guard res.exitCode == 0, !res.timedOut else {
            let msg = res.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgyxNativeError.failed("agentapi new-conversation failed: \(msg.isEmpty ? "exit \(res.exitCode)" : msg)")
        }
        let out = res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let cid = extractConversationID(from: out) ?? out
        guard !cid.isEmpty else { throw AgyxNativeError.failed("agentapi did not return a conversation ID") }
        _ = await AntigravityQuotaCollector.callHubRPC(methodPath: "exa.language_server_pb.LanguageServerService/WaitForConversationFullyIdle", body: ["cascadeId": cid], timeout: 20.0)
        return RelayDiscoveredSession(tool: "antigravity", id: cid, cwd: realCwd, mtime: Date().timeIntervalSince1970, title: cleanTitle, steps: (await readUnits(conversationId: cid)).count)
    }

    private static func pickLightAckModel() async -> String? {
        guard let data = await AntigravityQuotaCollector.callHubRPC(methodPath: "exa.language_server_pb.LanguageServerService/GetAvailableModels", body: [:], timeout: 5.0),
              let raw = String(data: data, encoding: .utf8) else { return nil }
        return ["gemini-3.1-flash-lite", "gemini-2.5-flash-lite", "flash_lite"].first { raw.contains($0) }
    }

    private static func extractConversationID(from output: String) -> String? {
        if let obj = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any],
           let cid = (obj["conversationId"] as? String) ?? (obj["cascadeId"] as? String) ?? (obj["id"] as? String) { return cid }
        let re = try? NSRegularExpression(pattern: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#)
        return re?.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)).flatMap { Range($0.range, in: output).map { String(output[$0]) } }
    }

    public static func newConversationURL(prompt: String, projectId: String? = nil) -> URL? {
        var c = URLComponents(); c.scheme = "antigravity"; c.host = "open"
        c.queryItems = [.init(name: "prompt", value: prompt)] + (projectId.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "project", value: $0)] } ?? [])
        return c.url
    }
}

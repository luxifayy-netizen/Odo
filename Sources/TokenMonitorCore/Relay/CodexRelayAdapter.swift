// INPUT: Pooled CodexAppServerActor, Codex rollout files (.jsonl / .jsonl.zst), and ~/.ccx/history-repairs/.
// OUTPUT: Native Codex thread discovery, unit extraction, externalAgentConfig/import, deterministic project assignment, non-destructive history migration queue, and codex:// deep links.
// POS: Codex session relay adapter in Sources/TokenMonitorCore/Relay/CodexRelayAdapter.swift.

import CryptoKit
import Foundation

public enum CodexRelayAdapter {
    public static func isInstalled() -> Bool { ProcessRunner.resolveCodexBinary() != nil }

    private static func makeSession(from t: [String: Any], requireCwd: Bool) -> RelayDiscoveredSession? {
        guard let id = t["id"] as? String, !id.isEmpty else { return nil }
        let rawCwd = (t["cwd"] as? String) ?? ""
        if requireCwd && rawCwd.isEmpty { return nil }
        let cwd = RelayTranscriptNormalizer.realPath(rawCwd)
        if requireCwd && cwd.contains("/scratch-workspaces/") { return nil }
        let name = (t["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = RelayTranscriptNormalizer.firstLineClipped((name?.isEmpty == false) ? name! : ((t["preview"] as? String) ?? ""), maxChars: 60)
        return RelayDiscoveredSession(tool: "codex", id: id, cwd: cwd, mtime: (t["updatedAt"] as? NSNumber)?.doubleValue ?? 0, title: title.isEmpty ? id : title, filePath: t["path"] as? String)
    }

    public static func listThreads(limit: Int = 200, appServer: CodexAppServerActor = .shared) async -> [RelayDiscoveredSession] {
        guard isInstalled() else { return [] }
        var sessions: [RelayDiscoveredSession] = []
        var cursor: String?
        let pageSize = min(100, max(1, limit))
        while sessions.count < limit {
            var params: [String: Any] = ["limit": pageSize, "sortKey": "updated_at", "sourceKinds": ["cli", "vscode", "exec", "appServer", "unknown"]]
            if let cursor { params["cursor"] = cursor }
            guard let pData = try? JSONSerialization.data(withJSONObject: params),
                  let raw = try? await appServer.callRaw(method: "thread/list", paramsJSON: pData, timeout: 15.0),
                  let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let arr = obj["data"] as? [[String: Any]] else { break }
            for t in arr where (t["ephemeral"] as? Bool) != true {
                if let s = makeSession(from: t, requireCwd: true) { sessions.append(s) }
                if sessions.count >= limit { break }
            }
            if let next = obj["nextCursor"] as? String, !next.isEmpty, !arr.isEmpty { cursor = next } else { break }
        }
        return sessions
    }

    public static func readThreadMetadata(threadId: String, appServer: CodexAppServerActor = .shared) async -> (session: RelayDiscoveredSession, historyMode: String?)? {
        guard let pData = try? JSONSerialization.data(withJSONObject: ["threadId": threadId, "includeTurns": false]),
              let raw = try? await appServer.callRaw(method: "thread/read", paramsJSON: pData, timeout: 12.0),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return nil }
        let t = (obj["thread"] as? [String: Any]) ?? obj
        guard let s = makeSession(from: t, requireCwd: false) else { return nil }
        return (s, t["historyMode"] as? String)
    }

    public static func readImportHistories(appServer: CodexAppServerActor = .shared) async -> [String: String] {
        guard let raw = try? await appServer.callRaw(method: "externalAgentConfig/import/readHistories", timeout: 10.0),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return [:] }
        var map: [String: String] = [:]
        for item in (obj["histories"] as? [[String: Any]]) ?? (obj["items"] as? [[String: Any]]) ?? [] {
            if let src = (item["sourcePath"] as? String) ?? (item["path"] as? String),
               let tid = (item["threadId"] as? String) ?? (item["codexThreadId"] as? String) { map[src] = tid }
        }
        return map
    }

    public static func readRolloutContextState(rolloutPath: String?, now: Date = Date()) async -> (tokens: Int?, idleMinutes: Int?) {
        guard let rolloutPath, !rolloutPath.isEmpty, FileManager.default.fileExists(atPath: rolloutPath) else { return (nil, nil) }
        let data: Data
        if rolloutPath.hasSuffix(".zst") {
            guard let decompressed = await ZstdDecompressor.readLogData(at: URL(fileURLWithPath: rolloutPath), provider: .codex) else { return (nil, nil) }
            data = decompressed.count > 3_000_000 ? decompressed.suffix(3_000_000) : decompressed
        } else {
            guard let fh = try? FileHandle(forReadingFrom: URL(fileURLWithPath: rolloutPath)) else { return (nil, nil) }
            defer { try? fh.close() }
            let end = (try? fh.seekToEnd()) ?? 0
            try? fh.seek(toOffset: end > 3_000_000 ? (end - 3_000_000) : 0)
            data = (try? fh.readToEnd()) ?? Data()
        }

        var tokens: Int?; var latestTs: Date?
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count > 0 else { return }
            JsonLineCursor.forEachLineReversed(base: base, count: raw.count) { linePtr, lineLen, stop in
                let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: linePtr), count: lineLen, deallocator: .none)
                guard let obj = try? JSONSerialization.jsonObject(with: slice) as? [String: Any] else { return }
                if latestTs == nil, let tsStr = obj["timestamp"] as? String { latestTs = DateParsing.parseISO(tsStr) }
                if tokens == nil {
                    let type = (obj["type"] as? String) ?? ""
                    let payload = obj["payload"] as? [String: Any]
                    let pType = (payload?["type"] as? String) ?? ""
                    if type == "compacted" || pType == "context_compacted" { tokens = 20_000 }
                    else if type == "event_msg", pType == "token_count",
                            let inp = ((payload?["info"] as? [String: Any])?["last_token_usage"] as? [String: Any])?["input_tokens"] as? NSNumber,
                            inp.intValue > 0 { tokens = inp.intValue }
                }
                if tokens != nil && latestTs != nil { stop = true }
            }
        }
        return (tokens, latestTs.map { max(0, Int(now.timeIntervalSince($0) / 60.0)) })
    }

    public static func readUnits(threadId: String, appServer: CodexAppServerActor = .shared) async -> [RelayUnit?] {
        let meta = await readThreadMetadata(threadId: threadId, appServer: appServer)
        var rawItems: [[String: Any]] = []
        if meta?.historyMode == "paginated" {
            var cursor: String?
            for _ in 0..<25 {
                var params: [String: Any] = ["threadId": threadId, "sortDirection": "asc", "limit": 100]
                if let cursor { params["cursor"] = cursor }
                guard let pData = try? JSONSerialization.data(withJSONObject: params),
                      let raw = try? await appServer.callRaw(method: "thread/items/list", paramsJSON: pData, timeout: 15.0),
                      let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                      let batch = (obj["data"] as? [[String: Any]]) ?? (obj["items"] as? [[String: Any]]) else { break }
                rawItems.append(contentsOf: batch)
                if let next = obj["nextCursor"] as? String, !next.isEmpty, !batch.isEmpty { cursor = next } else { break }
            }
        } else {
            guard let pData = try? JSONSerialization.data(withJSONObject: ["threadId": threadId, "includeTurns": true]),
                  let raw = try? await appServer.callRaw(method: "thread/read", paramsJSON: pData, timeout: 15.0),
                  let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return [] }
            for turn in (((obj["thread"] as? [String: Any]) ?? obj)["turns"] as? [[String: Any]]) ?? [] {
                if let items = turn["items"] as? [[String: Any]] { rawItems.append(contentsOf: items) }
            }
        }
        return rawItems.map(parseCodexItem)
    }

    private static func parseCodexItem(_ item: [String: Any]) -> RelayUnit? {
        func extractText(_ raw: Any?) -> String {
            if let s = raw as? String { return s }
            if let arr = raw as? [[String: Any]] { return arr.compactMap { ($0["text"] as? String) ?? ($0["input_text"] as? String) }.joined(separator: "\n") }
            return ""
        }
        switch (item["type"] as? String) ?? "" {
        case "userMessage":
            let cleaned = RelayTranscriptNormalizer.cleanUserText(extractText(item["content"] ?? item["text"]))
            return (cleaned.isEmpty || RelayTranscriptNormalizer.containsSyncMarker(cleaned)) ? nil : RelayUnit(role: "user", text: cleaned)
        case "agentMessage":
            let c = extractText(item["content"] ?? item["text"]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (c.isEmpty || RelayTranscriptNormalizer.containsSyncMarker(c)) ? nil : RelayUnit(role: "assistant", text: c)
        case "plan":
            let t = extractText(item["text"] ?? item["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : RelayUnit(role: "assistant", text: "[task list]\n\(t)", isPlan: true)
        case "commandExecution":
            guard let cmd = item["command"] as? String, !cmd.isEmpty else { return nil }
            return RelayUnit(role: "assistant", text: "[ran `\(String(cmd.prefix(120)))`]")
        case "fileChange":
            let paths = ((item["changes"] as? [[String: Any]]) ?? []).compactMap { $0["path"] as? String }.prefix(5)
            return paths.isEmpty ? nil : RelayUnit(role: "assistant", text: "[edited `\(paths.joined(separator: "`, `"))`]")
        case "mcpToolCall":
            let tn = ((item["server"] as? String) ?? "") + ":" + ((item["tool"] as? String) ?? "")
            return (tn.lowercased().contains("ccx") || tn.lowercased().contains("tokenbar")) ? nil : RelayUnit(role: "assistant", text: "[tool \(tn)]")
        default: return nil
        }
    }

    public static func importToCodex(claudeFilePath: String?, units: [RelayUnit], title: String, cwd: String, fromTool: String, sourceSessionId: String, sourceCwd: String, appServer: CodexAppServerActor = .shared) async throws -> RelayDiscoveredSession {
        let realCwd = RelayTranscriptNormalizer.realPath(cwd)
        if fromTool == "claude", let claudeFilePath, let existingTid = (await readImportHistories(appServer: appServer))[claudeFilePath] {
            if let p = try? JSONSerialization.data(withJSONObject: ["threadId": existingTid]) { _ = try? await appServer.callRaw(method: "thread/unarchive", paramsJSON: p, timeout: 10.0) }
            await ensureThreadProject(threadId: existingTid, cwd: realCwd, appServer: appServer)
            if let meta = await readThreadMetadata(threadId: existingTid, appServer: appServer) { return meta.session }
        }

        var importPath: String; var tempURL: URL?
        if fromTool == "claude", let claudeFilePath, FileManager.default.fileExists(atPath: claudeFilePath) {
            importPath = claudeFilePath
        } else {
            let tmp = try await ClaudeRelayAdapter.writeImportedSession(cwd: realCwd, title: title, fromTool: fromTool, sourceSessionId: sourceSessionId, sourceCwd: sourceCwd, units: units)
            importPath = tmp.filePath!; tempURL = URL(fileURLWithPath: importPath)
        }
        defer { if let tempURL { try? FileManager.default.removeItem(at: tempURL) } }

        var tid = try await runExternalImportRPC(filePath: importPath, appServer: appServer)
        if tid == nil, fromTool == "claude", let claudeFilePath {
            let copy = try ClaudeRelayAdapter.copyWithFreshSessionID(sourcePath: claudeFilePath, cwd: realCwd)
            defer { try? FileManager.default.removeItem(at: copy.url) }
            tid = try await runExternalImportRPC(filePath: copy.url.path, appServer: appServer)
        }
        guard let threadId = tid, !threadId.isEmpty else { throw CodexAppServerError.rpcError("Codex externalAgentConfig/import did not return a threadId") }

        await ensureThreadProject(threadId: threadId, cwd: realCwd, appServer: appServer)
        await preparePaginatedHistory(threadId: threadId, appServer: appServer)
        return (await readThreadMetadata(threadId: threadId, appServer: appServer))?.session
            ?? RelayDiscoveredSession(tool: "codex", id: threadId, cwd: realCwd, mtime: Date().timeIntervalSince1970, title: title)
    }

    private static func runExternalImportRPC(filePath: String, appServer: CodexAppServerActor) async throws -> String? {
        let pData = try JSONSerialization.data(withJSONObject: ["migrationItems": [["itemType": "SESSIONS", "description": "Odo session relay", "cwd": (filePath as NSString).deletingLastPathComponent, "source": "ccx", "paths": [filePath]]]])
        let raw = try await appServer.callAndAwaitNotificationRaw(method: "externalAgentConfig/import", paramsJSON: pData, notificationMethod: "externalAgentConfig/import/completed", timeout: 180.0)
        guard let n = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return nil }
        if let tid = n["threadId"] as? String { return tid }
        for r in (n["results"] as? [[String: Any]]) ?? (n["importedThreads"] as? [[String: Any]]) ?? [] {
            if let tid = (r["threadId"] as? String) ?? (r["id"] as? String), !tid.isEmpty { return tid }
        }
        return (n["threadIds"] as? [String])?.first
    }

    public static func ensureThreadProject(threadId: String, cwd: String, appServer: CodexAppServerActor = .shared) async {
        let realCwd = RelayTranscriptNormalizer.realPath(cwd)
        guard !realCwd.isEmpty else { return }
        var projectId: String?
        if let raw = try? await appServer.callRaw(method: "project/list", timeout: 10.0),
           let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            for p in (obj["data"] as? [[String: Any]]) ?? (obj["projects"] as? [[String: Any]]) ?? [] {
                let roots = (p["roots"] as? [String]) ?? (p["path"] as? String).map { [$0] } ?? []
                if roots.contains(where: { RelayTranscriptNormalizer.realPath($0) == realCwd }), let pid = p["id"] as? String { projectId = pid; break }
            }
        }
        if projectId == nil {
            let detID = deterministicUUIDv5(name: "ccx:local-project:\(realCwd)")
            if let pData = try? JSONSerialization.data(withJSONObject: ["id": detID, "name": (realCwd as NSString).lastPathComponent, "roots": [realCwd]]),
               let raw = try? await appServer.callRaw(method: "project/create", paramsJSON: pData, timeout: 10.0),
               let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
                projectId = (obj["id"] as? String) ?? ((obj["project"] as? [String: Any])?["id"] as? String) ?? detID
            }
        }
        if let projectId, let uData = try? JSONSerialization.data(withJSONObject: ["threadId": threadId, "projectId": projectId]) {
            _ = try? await appServer.callRaw(method: "thread/metadata/update", paramsJSON: uData, timeout: 10.0)
        }
    }

    public static func preparePaginatedHistory(threadId: String, pairStore: RelayPairStore = .live, appServer: CodexAppServerActor = .shared) async {
        if (await readThreadMetadata(threadId: threadId, appServer: appServer))?.historyMode == "paginated" { return }
        guard let bin = ProcessRunner.resolveCodexBinary(),
              let res = try? await ProcessRunner.run(executable: bin, arguments: ["migrate-rollouts", "--thread", threadId, "--apply", "--json"], timeout: 25.0) else { return }
        let file = pairStore.historyRepairsDir.appendingPathComponent("\(threadId).json")
        if res.stdoutString.contains("skipped_busy") {
            try? FileManager.default.createDirectory(at: pairStore.historyRepairsDir, withIntermediateDirectories: true)
            if let d = try? JSONSerialization.data(withJSONObject: ["thread_id": threadId, "status": "busy", "attempted_at": Date().timeIntervalSince1970]) {
                try? d.write(to: file, options: .atomic)
            }
        } else if res.exitCode == 0 { try? FileManager.default.removeItem(at: file) }
    }

    public static func countPendingHistoryRepairs(pairStore: RelayPairStore = .live) -> Int {
        ((try? FileManager.default.contentsOfDirectory(at: pairStore.historyRepairsDir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }.count
    }

    private static func deterministicUUIDv5(name: String) -> String {
        var bytes = Array(Insecure.SHA1.hash(data: Data(("6ba7b810-9dad-11d1-80b4-00c04fd430c8:" + name).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50; bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let i1 = hex.index(hex.startIndex, offsetBy: 8), i2 = hex.index(i1, offsetBy: 4), i3 = hex.index(i2, offsetBy: 4), i4 = hex.index(i3, offsetBy: 4)
        return "\(hex[..<i1])-\(hex[i1..<i2])-\(hex[i2..<i3])-\(hex[i3..<i4])-\(hex[i4...])"
    }

    public static func resumeURL(threadId: String) -> URL? { URL(string: "codex://threads/\(threadId)") }

    public static func newConversationURL(cwd: String, prompt: String) -> URL? {
        var c = URLComponents(); c.scheme = "codex"; c.host = "new"
        c.queryItems = [.init(name: "path", value: RelayTranscriptNormalizer.realPath(cwd)), .init(name: "prompt", value: prompt)]
        return c.url
    }
}

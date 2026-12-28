// INPUT: Local ~/.claude/projects/*/*.jsonl sessions, Claude Desktop archived metadata, and RelayUnit transcripts.
// OUTPUT: High-throughput POSIX + JsonObjectSkimmer Claude session discovery, monotonic unit extractor, ccxImported JSONL writer, and claude:// deep links.
// POS: Claude Code session relay adapter in Sources/TokenMonitorCore/Relay/ClaudeRelayAdapter.swift.

import Foundation

public enum ClaudeRelayAdapter {
    public static func isInstalled() -> Bool { ClaudeQuotaCollector.isInstalled() }

    public static func sanitizeProjectDirName(_ cwd: String) -> String {
        RelayTranscriptNormalizer.realPath(cwd).unicodeScalars.map { s in
            let v = s.value; return ((v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)) ? String(s) : "-"
        }.joined()
    }

    public static func projectDirURL(for cwd: String, claudeHome: URL = ClaudeQuotaCollector.claudeHome) -> URL {
        claudeHome.appendingPathComponent("projects", isDirectory: true).appendingPathComponent(sanitizeProjectDirName(cwd), isDirectory: true)
    }

    private static let nArchived = Array("\"isArchived\"".utf8), nGoalCleared = Array("Goal cleared".utf8)
    private static let nCompact = Array("\"compact_boundary\"".utf8), nUsage = Array("\"usage\"".utf8), nGoalStatus = Array("\"goal_status\"".utf8)

    private static func loadArchivedSessionIDs() -> Set<String> {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions").path
        var archived = Set<String>()
        for org in POSIXFileScan.listDirectory(root) where org.isDirectory {
            for sub in POSIXFileScan.listDirectory(org.path) where sub.isDirectory {
                for f in POSIXFileScan.listDirectory(sub.path, suffixFilter: [".json"]) where f.isRegularFile && f.name.hasPrefix("local_") {
                    guard let d = try? Data(contentsOf: URL(fileURLWithPath: f.path)),
                          d.withUnsafeBytes({ $0.baseAddress.map { JsonLineCursor.containsBytes($0.assumingMemoryBound(to: UInt8.self), d.count, nArchived) } ?? false }),
                          let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any], (obj["isArchived"] as? Bool) == true,
                          let sid = (obj["cliSessionId"] as? String) ?? (obj["sessionId"] as? String) else { continue }
                    archived.insert(sid)
                }
            }
        }
        return archived
    }

    public static func listSessions(cwdFilter: String? = nil, limit: Int = 300, claudeHome: URL = ClaudeQuotaCollector.claudeHome) -> [RelayDiscoveredSession] {
        let projectsRoot = claudeHome.appendingPathComponent("projects").path, archived = loadArchivedSessionIDs()
        let folders: [(String, String)] = {
            if let cwdFilter, !cwdFilter.isEmpty {
                let u = projectDirURL(for: cwdFilter, claudeHome: claudeHome)
                return POSIXFileScan.statFile(u.path)?.isDirectory == true ? [(u.path, u.lastPathComponent)] : []
            }
            return POSIXFileScan.listDirectory(projectsRoot).filter(\.isDirectory).map { ($0.path, $0.name) }
        }()
        var cands: [(path: String, sid: String, mtime: Double, folder: String)] = []
        cands.reserveCapacity(1024)
        for (path, name) in folders {
            for f in POSIXFileScan.listDirectory(path, suffixFilter: [".jsonl"]) where f.isRegularFile && f.fileSize > 0 {
                let sid = String(f.name.dropLast(6))
                if !archived.contains(sid) { cands.append((f.path, sid, f.mtimeSeconds, name)) }
            }
        }
        cands.sort { $0.mtime > $1.mtime }
        var out: [RelayDiscoveredSession] = []; out.reserveCapacity(min(limit, cands.count))
        for item in cands.prefix(max(limit * 2, 120)) where out.count < limit {
            if let parsed = inspectSessionFile(path: item.path, sid: item.sid, folderName: item.folder, mtime: item.mtime),
               !parsed.cwd.contains("/scratch-workspaces/") { out.append(parsed) }
        }
        return out
    }

    public static func locateSession(idOrPrefix: String, claudeHome: URL = ClaudeQuotaCollector.claudeHome) -> RelayDiscoveredSession? {
        let all = listSessions(limit: 500, claudeHome: claudeHome)
        return all.first { $0.id == idOrPrefix } ?? all.first { $0.id.hasPrefix(idOrPrefix) }
    }

    private static func inspectSessionFile(path: String, sid: String, folderName: String, mtime: TimeInterval) -> RelayDiscoveredSession? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe), !data.isEmpty else { return nil }
        var matchedCwd: String?, fallbackCwd: String?, customTitle: String?, firstUserTitle: String?, goalCondition: String?
        var hasRealTurn = false, goalMet = false

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self), rawBuf.count > 0 else { return }
            JsonLineCursor.forEachLine(base: base, count: rawBuf.count) { lp, ll in
                guard ll > 10 else { return }
                var tag: UInt8 = 0, isMeta = false, isSide = false, lineCwd: String?, ctTitle: String?, msg: (UnsafePointer<UInt8>, Int)?
                JsonObjectSkimmer.scanObject(ptr: lp, len: ll) { kp, kl, vp, vl, vk in
                    if vk == .string, JsonObjectSkimmer.keyEquals(kp, kl, "type") {
                        if JsonObjectSkimmer.keyEquals(vp, vl, "user") { tag = 1 }
                        else if JsonObjectSkimmer.keyEquals(vp, vl, "assistant") { tag = 2 }
                        else if JsonObjectSkimmer.keyEquals(vp, vl, "custom-title") { tag = 3 }
                        else if JsonObjectSkimmer.keyEquals(vp, vl, "attachment") { tag = 4 }
                        else if JsonObjectSkimmer.keyEquals(vp, vl, "system") { tag = 5 }
                    } else if matchedCwd == nil, vk == .string, JsonObjectSkimmer.keyEquals(kp, kl, "cwd") {
                        lineCwd = JsonObjectSkimmer.decodeJSONString(vp, vl)
                    } else if vk == .primitive, JsonObjectSkimmer.keyEquals(kp, kl, "isMeta") {
                        isMeta = JsonObjectSkimmer.parseBool(vp, vl)
                    } else if vk == .primitive, JsonObjectSkimmer.keyEquals(kp, kl, "isSidechain") {
                        isSide = JsonObjectSkimmer.parseBool(vp, vl)
                    } else if tag == 3, vk == .string, (JsonObjectSkimmer.keyEquals(kp, kl, "customTitle") || JsonObjectSkimmer.keyEquals(kp, kl, "title")) {
                        ctTitle = ctTitle ?? JsonObjectSkimmer.decodeJSONString(vp, vl)
                    } else if firstUserTitle == nil, vk == .object, JsonObjectSkimmer.keyEquals(kp, kl, "message") {
                        msg = (vp, vl)
                    }
                }
                if let c = lineCwd, !c.isEmpty {
                    let r = RelayTranscriptNormalizer.realPath(c); fallbackCwd = r
                    if sanitizeProjectDirName(r) == folderName { matchedCwd = r }
                }
                switch tag {
                case 3: if let ct = ctTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !ct.isEmpty { customTitle = ct }
                case 1 where !isMeta && !isSide:
                    hasRealTurn = true
                    if firstUserTitle == nil, let m = msg, let obj = try? JSONSerialization.jsonObject(with: Data(bytes: m.0, count: m.1)) {
                        let cand = RelayTranscriptNormalizer.firstLineClipped(extractMessageText(obj), maxChars: 60)
                        if !cand.isEmpty { firstUserTitle = cand }
                    }
                case 2: hasRealTurn = true
                case 4 where JsonLineCursor.containsBytes(lp, ll, nGoalStatus):
                    if let obj = try? JSONSerialization.jsonObject(with: Data(bytes: lp, count: ll)) as? [String: Any],
                       let att = obj["attachment"] as? [String: Any], (att["type"] as? String) == "goal_status" {
                        goalCondition = att["condition"] as? String; goalMet = (att["met"] as? Bool) ?? false
                    }
                case 5 where JsonLineCursor.containsBytes(lp, ll, nGoalCleared): goalCondition = nil; goalMet = false
                default: break
                }
            }
        }
        guard hasRealTurn, let cwd = matchedCwd ?? fallbackCwd, !cwd.isEmpty else { return nil }
        let ctx = readContextState(data: data)
        return RelayDiscoveredSession(tool: "claude", id: sid, cwd: cwd, mtime: mtime, title: customTitle ?? firstUserTitle ?? sid, filePath: path, ownTokens: ctx.tokens, idleMinutes: ctx.idleMinutes, goalCondition: goalCondition, goalMet: goalMet)
    }

    private static func readContextState(data: Data, now: Date = Date()) -> (tokens: Int?, idleMinutes: Int?) {
        let startOff = data.count > 4_000_000 ? (data.count - 4_000_000) : 0
        var tokens: Int?, latestTs: Date?
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self), rawBuf.count > startOff else { return }
            JsonLineCursor.forEachLineReversed(base: base.advanced(by: startOff), count: rawBuf.count - startOff) { lp, ll, stop in
                guard ll > 16 else { return }
                let maybeC = tokens == nil && JsonLineCursor.containsBytes(lp, ll, nCompact)
                let maybeU = tokens == nil && JsonLineCursor.containsBytes(lp, ll, nUsage)
                guard latestTs == nil || maybeC || maybeU else { return }
                var isTurn = false, isAsst = false, ccxImp = false, isComp = false, ts: Date?, msg: (UnsafePointer<UInt8>, Int)?, comp: (UnsafePointer<UInt8>, Int)?
                JsonObjectSkimmer.scanObject(ptr: lp, len: ll) { kp, kl, vp, vl, vk in
                    if vk == .string, JsonObjectSkimmer.keyEquals(kp, kl, "type") {
                        if JsonObjectSkimmer.keyEquals(vp, vl, "assistant") { isTurn = true; isAsst = true } else if JsonObjectSkimmer.keyEquals(vp, vl, "user") { isTurn = true }
                    } else if latestTs == nil, vk == .string, JsonObjectSkimmer.keyEquals(kp, kl, "timestamp") { ts = DateParsing.parseISOBytes(vp, vl) }
                    else if vk == .primitive, JsonObjectSkimmer.keyEquals(kp, kl, "ccxImported") { ccxImp = JsonObjectSkimmer.parseBool(vp, vl) }
                    else if maybeC, vk == .string, JsonObjectSkimmer.keyEquals(kp, kl, "subtype") { isComp = JsonObjectSkimmer.keyEquals(vp, vl, "compact_boundary") }
                    else if maybeC, vk == .object, JsonObjectSkimmer.keyEquals(kp, kl, "compactMetadata") { comp = (vp, vl) }
                    else if maybeU, vk == .object, JsonObjectSkimmer.keyEquals(kp, kl, "message") { msg = (vp, vl) }
                }
                if latestTs == nil, isTurn, let ts { latestTs = ts }
                if tokens == nil {
                    if isComp {
                        var pt = 1
                        if let c = comp { JsonObjectSkimmer.scanObject(ptr: c.0, len: c.1) { kp, kl, vp, vl, vk in if vk == .primitive, JsonObjectSkimmer.keyEquals(kp, kl, "postTokens"), let v = JsonObjectSkimmer.parseInt(vp, vl) { pt = v } } }
                        tokens = pt
                    } else if isAsst, !ccxImp, let m = msg {
                        var uRange: (UnsafePointer<UInt8>, Int)?
                        JsonObjectSkimmer.scanObject(ptr: m.0, len: m.1) { kp, kl, vp, vl, vk in if vk == .object, JsonObjectSkimmer.keyEquals(kp, kl, "usage") { uRange = (vp, vl) } }
                        if let ur = uRange {
                            var inp = 0, cc = 0, cr = 0
                            JsonObjectSkimmer.scanObject(ptr: ur.0, len: ur.1) { kp, kl, vp, vl, vk in
                                guard vk == .primitive else { return }
                                if JsonObjectSkimmer.keyEquals(kp, kl, "input_tokens") { inp = max(0, JsonObjectSkimmer.parseInt(vp, vl) ?? 0) }
                                else if JsonObjectSkimmer.keyEquals(kp, kl, "cache_creation_input_tokens") { cc = max(0, JsonObjectSkimmer.parseInt(vp, vl) ?? 0) }
                                else if JsonObjectSkimmer.keyEquals(kp, kl, "cache_read_input_tokens") { cr = max(0, JsonObjectSkimmer.parseInt(vp, vl) ?? 0) }
                            }
                            if inp + cc + cr > 0 { tokens = inp + cc + cr }
                        }
                    }
                }
                if tokens != nil && latestTs != nil { stop = true }
            }
        }
        return (tokens, latestTs.map { max(0, Int(now.timeIntervalSince($0) / 60.0)) })
    }

    public static func readUnits(filePath: String, includeImported: Bool = false) -> [RelayUnit?] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: filePath), options: .mappedIfSafe) else { return [] }
        return data.split(separator: 0x0A).map { line -> RelayUnit? in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  (includeImported || (obj["ccxImported"] as? Bool) != true),
                  (obj["isMeta"] as? Bool) != true, (obj["isSidechain"] as? Bool) != true, (obj["isCompactSummary"] as? Bool) != true else { return nil }
            let type = (obj["type"] as? String) ?? ""
            if type == "user" {
                let text = RelayTranscriptNormalizer.cleanUserText(extractMessageText(obj["message"]))
                return (text.isEmpty || RelayTranscriptNormalizer.containsSyncMarker(text)) ? nil : RelayUnit(role: "user", text: text)
            } else if type == "assistant" {
                let (text, isPlan) = extractAssistantUnit(obj["message"])
                return (text.isEmpty || RelayTranscriptNormalizer.containsSyncMarker(text)) ? nil : RelayUnit(role: "assistant", text: text, isPlan: isPlan)
            }
            return nil
        }
    }

    private static func extractMessageText(_ raw: Any?) -> String {
        guard let msg = raw as? [String: Any] else { return "" }
        if let str = msg["content"] as? String { return str }
        return (msg["content"] as? [[String: Any]])?.compactMap { ($0["type"] as? String) == "text" ? ($0["text"] as? String) : nil }.joined(separator: "\n") ?? ""
    }

    private static func extractAssistantUnit(_ raw: Any?) -> (String, Bool) {
        guard let msg = raw as? [String: Any] else { return ("", false) }
        if let str = msg["content"] as? String { return (str.trimmingCharacters(in: .whitespacesAndNewlines), false) }
        guard let blocks = msg["content"] as? [[String: Any]] else { return ("", false) }
        var pieces: [String] = [], isPlan = false
        for b in blocks {
            let bt = (b["type"] as? String) ?? ""
            if bt == "text", let t = (b["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { pieces.append(t) }
            else if bt == "tool_use", let name = b["name"] as? String, !name.isEmpty {
                let l = name.lowercased(); if l.contains("ccx") || l.contains("claudecodex") || l.contains("tokenbar") { continue }
                let inp = b["input"] as? [String: Any]
                if name == "TodoWrite", let todos = inp?["todos"] as? [[String: Any]] {
                    let lines = todos.compactMap { t in (t["content"] as? String).map { "- [\((t["status"] as? String) ?? "pending")] \($0)" } }
                    if !lines.isEmpty { isPlan = true; pieces.append("[task list]\n" + lines.joined(separator: "\n")) }
                } else if name == "Bash", let cmd = inp?["command"] as? String { pieces.append("[ran `\(String(cmd.prefix(120)))`]") }
                else if (name == "Edit" || name == "Write"), let fp = inp?["file_path"] as? String { pieces.append("[edited `\(fp)`]") }
                else { pieces.append("[tool \(name)]") }
            }
        }
        return (pieces.joined(separator: "\n"), isPlan)
    }

    public static func writeImportedSession(cwd: String, title: String, fromTool: String, sourceSessionId: String, sourceCwd: String, units: [RelayUnit], claudeHome: URL = ClaudeQuotaCollector.claudeHome, temporaryPrefix: String? = nil) async throws -> RelayDiscoveredSession {
        let realCwd = RelayTranscriptNormalizer.realPath(cwd), dirURL = projectDirURL(for: realCwd, claudeHome: claudeHome)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let newID = (temporaryPrefix ?? "") + UUID().uuidString.lowercased(), fileURL = dirURL.appendingPathComponent("\(newID).jsonl"), isoNow = DateParsing.formatISO(Date())
        var turns: [RelayUnit] = []
        for u in units {
            let t = u.text.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { continue }
            if let last = turns.last, last.role == u.role { turns[turns.count - 1] = RelayUnit(role: last.role, text: last.text + "\n\n" + t, isPlan: last.isPlan || u.isPlan) }
            else { turns.append(RelayUnit(role: u.role, text: t, isPlan: u.isPlan)) }
        }
        let appName = RelayTranscriptNormalizer.appDisplayName(fromTool)
        if turns.first?.role != "user" { turns.insert(RelayUnit(role: "user", text: "[ccx] Imported from \(appName) session \(sourceSessionId) (\(title))"), at: 0) }
        else { turns[0] = RelayUnit(role: "user", text: "[ccx] Imported from \(appName) session \(sourceSessionId)\n\n" + turns[0].text) }
        if let note = await RelayTranscriptNormalizer.folderNote(sourceCwd: sourceCwd, targetCwd: realCwd) { turns[0] = RelayUnit(role: "user", text: note + "\n\n" + turns[0].text) }

        var lines = Data(), parentUUID: String?
        for turn in turns {
            let rowUUID = UUID().uuidString.lowercased()
            var rec: [String: Any] = ["uuid": rowUUID, "parentUuid": parentUUID ?? NSNull(), "isSidechain": false, "userType": "external", "cwd": realCwd, "sessionId": newID, "version": "2.1.0", "timestamp": isoNow, "ccxImported": true]
            if turn.role == "user" { rec["type"] = "user"; rec["message"] = ["role": "user", "content": turn.text] }
            else { rec["type"] = "assistant"; rec["message"] = ["id": "msg_ccx_\(String(rowUUID.replacingOccurrences(of: "-", with: "").prefix(20)))", "type": "message", "role": "assistant", "model": "<synthetic>", "content": [["type": "text", "text": turn.text]], "usage": ["input_tokens": 0, "output_tokens": 0]] }
            lines.append(try JSONSerialization.data(withJSONObject: rec)); lines.append(0x0A); parentUUID = rowUUID
        }
        let cleanTitle = title.hasPrefix("⇄ ") ? title : "⇄ \(title)"
        lines.append(try JSONSerialization.data(withJSONObject: ["type": "custom-title", "customTitle": cleanTitle, "sessionId": newID])); lines.append(0x0A)
        try lines.write(to: fileURL, options: .atomic)
        return RelayDiscoveredSession(tool: "claude", id: newID, cwd: realCwd, mtime: Date().timeIntervalSince1970, title: cleanTitle, filePath: fileURL.path)
    }

    public static func copyWithFreshSessionID(sourcePath: String, cwd: String, claudeHome: URL = ClaudeQuotaCollector.claudeHome) throws -> (id: String, url: URL) {
        let data = try Data(contentsOf: URL(fileURLWithPath: sourcePath)), newID = UUID().uuidString.lowercased()
        let dirURL = projectDirURL(for: cwd, claudeHome: claudeHome); try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let outURL = dirURL.appendingPathComponent("\(newID).jsonl"); var out = Data()
        for line in data.split(separator: 0x0A) {
            if var obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] {
                obj["sessionId"] = newID; if let enc = try? JSONSerialization.data(withJSONObject: obj) { out.append(enc); out.append(0x0A) }
            }
        }
        try out.write(to: outURL, options: .atomic)
        return (newID, outURL)
    }

    public static func resumeURL(sessionId: String) -> URL? {
        var c = URLComponents(); c.scheme = "claude"; c.host = "resume"; c.queryItems = [URLQueryItem(name: "session", value: sessionId)]; return c.url
    }
    public static func newConversationURL(cwd: String, prompt: String) -> URL? {
        var c = URLComponents(); c.scheme = "claude"; c.host = "code"; c.path = "/new"; c.queryItems = [URLQueryItem(name: "folder", value: RelayTranscriptNormalizer.realPath(cwd)), URLQueryItem(name: "q", value: prompt)]; return c.url
    }
}

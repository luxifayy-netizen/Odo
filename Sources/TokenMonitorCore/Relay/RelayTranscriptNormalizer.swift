// INPUT: Raw conversation units across Claude, Codex, Antigravity, and ZCode plus git workspace paths.
// OUTPUT: Idempotent noise-stripped user text, strictly budget-enforced <ccx-sync> transcript rendering, folder/worktree notes, and consistent transfer token estimates.
// POS: Cross-agent transcript normalization & budgeting engine in Sources/TokenMonitorCore/Relay/RelayTranscriptNormalizer.swift.

import Foundation

public struct RelayUnit: Equatable, Sendable {
    public let role, text: String; public let isPlan: Bool
    public init(role: String, text: String, isPlan: Bool = false) { self.role = role; self.text = text; self.isPlan = isPlan }
}

public struct RelayDiscoveredSession: Equatable, Sendable {
    public let tool, id, cwd: String; public let mtime: TimeInterval; public let title: String
    public let filePath: String?; public let steps, ownTokens, idleMinutes: Int?
    public let goalCondition: String?; public let goalMet: Bool

    public init(tool: String, id: String, cwd: String, mtime: TimeInterval, title: String, filePath: String? = nil, steps: Int? = nil, ownTokens: Int? = nil, idleMinutes: Int? = nil, goalCondition: String? = nil, goalMet: Bool = false) {
        self.tool = tool; self.id = id; self.cwd = cwd; self.mtime = mtime; self.title = title; self.filePath = filePath
        self.steps = steps; self.ownTokens = ownTokens; self.idleMinutes = idleMinutes; self.goalCondition = goalCondition; self.goalMet = goalMet
    }
}

public enum RelayTranscriptNormalizer {
    public static let hookBudget = 24_000, fullBudget = 60_000
    public static let antigravityImportNote = "This conversation was imported from another agent for continuation. Acknowledge briefly in one sentence that you have the context and wait for the user's next instruction."
    public static let antigravityPushNote = "The linked partner session made new progress above. Absorb it silently and wait for the user's next instruction; do not execute tools yet."

    private static let dropTagPatterns: [NSRegularExpression] = {
        let tags = ["system-reminder", "environment_context", "user_instructions", "command-message", "app-context", "external_codex_apps_open_page", "turn_aborted", "permissions instructions", "ide_opened_file", "ide_selection", "collaboration_mode", "skills_instructions", "INSTRUCTIONS", "ccx-sync"]
        var rx = tags.compactMap { t -> NSRegularExpression? in
            try? NSRegularExpression(pattern: "<\(t)(?:\\s[^>]*)?>[\\s\\S]*?</\(t.components(separatedBy: " ").first ?? t)>", options: [.caseInsensitive])
        }
        if let localCmd = try? NSRegularExpression(pattern: #"<(local-command-[a-zA-Z0-9_-]+)(?:\s[^>]*)?>[\s\S]*?</\1>"#, options: [.caseInsensitive]) { rx.append(localCmd) }
        return rx
    }()
    private static let unwrapTagPatterns: [NSRegularExpression] = ["pasted_content", "cross-session-message", "command-name", "command-args"].compactMap {
        try? NSRegularExpression(pattern: "</?\($0)(?:\\s[^>]*)?>", options: [.caseInsensitive])
    }
    private static let preambleMarkers = ["# AGENTS.md", "# Context from my IDE"]
    private static let midStepNote = "NOTE: The previous agent stopped mid-step or hit a usage limit. Pick up directly from the last completed step."

    public static func realPath(_ path: String) -> String {
        path.isEmpty ? "" : URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
    }
    public static func appDisplayName(_ tool: String) -> String {
        switch tool.lowercased() { case "claude": return "Claude Code"; case "codex": return "Codex"; case "antigravity": return "Antigravity"; case "zcode": return "ZCode"; default: return tool }
    }
    public static func firstLineClipped(_ text: String, maxChars: Int = 60) -> String {
        let first = cleanUserText(text).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        return first.count <= maxChars ? first : (String(first.prefix(max(1, maxChars - 1))) + "…")
    }

    public static func cleanUserText(_ raw: String) -> String {
        var text = raw
        for _ in 0..<4 {
            let before = text
            for r in dropTagPatterns { text = r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "") }
            for r in unwrapTagPatterns { text = r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ") }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for marker in preambleMarkers {
                if let r = text.range(of: marker), text.distance(from: text.startIndex, to: r.lowerBound) < 32 {
                    let end = text.range(of: "\n\n", range: r.upperBound..<text.endIndex)?.upperBound ?? text.endIndex
                    text.removeSubrange(r.lowerBound..<end); text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if text == before { break }
        }
        return text
    }

    public static func containsSyncMarker(_ text: String) -> Bool { text.contains("ccx-sync") }

    public static func estimateTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var cjk = 0, total = 0
        for s in text.unicodeScalars {
            total += 1; let v = s.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) { cjk += 1 }
        }
        return cjk + Int((Double(total - cjk) / 3.5).rounded(.up))
    }

    public static func render(units: [RelayUnit], budget: Int = hookBudget) -> String {
        guard !units.isEmpty, budget > 0 else { return "" }
        let needsNote: Bool = {
            guard let last = units.last, last.role == "assistant" else { return false }
            let t = last.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return ["[tool", "[ran", "[result", "[edited", "[output"].contains(where: { t.hasPrefix($0) }) || t.contains("rate limit") || t.contains("usage limit")
        }()
        let noteReserve = (needsNote && budget > midStepNote.count + 20) ? (midStepNote.count + 2) : 0
        let contentBudget = max(1, budget - noteReserve)
        var kept = Set<Int>(), usedChars = 0
        if let planIdx = units.lastIndex(where: \.isPlan) { kept.insert(planIdx); usedChars += min(formatUnit(units[planIdx]).count, contentBudget) }
        for idx in stride(from: units.count - 1, through: 0, by: -1) where !kept.contains(idx) {
            let f = formatUnit(units[idx]), sep = kept.isEmpty ? 0 : 2
            if usedChars + sep + f.count <= contentBudget || kept.isEmpty { kept.insert(idx); usedChars += sep + f.count } else { break }
        }

        let keptRendered: [String] = kept.sorted().map { idx in
            var f = formatUnit(units[idx])
            if kept.count == 1 && f.count > contentBudget {
                let p = units[idx].role == "user" ? "User:\n" : "Assistant:\n"
                f = contentBudget > p.count ? p + String(f.suffix(contentBudget - p.count)) : String(f.prefix(contentBudget))
            }
            return f
        }
        let remaining = max(0, contentBudget - keptRendered.joined(separator: "\n\n").count)
        var parts: [String] = []
        let droppedUsers = units.enumerated().compactMap { idx, u -> String? in
            guard !kept.contains(idx), u.role == "user" else { return nil }
            let l = firstLineClipped(u.text, maxChars: 90); return l.isEmpty ? nil : "- \(l)"
        }
        if !droppedUsers.isEmpty {
            let hdr = "Earlier user requests (omitted for brevity):"
            if remaining > hdr.count + 12 {
                var lines: [String] = [], sc = hdr.count + 2
                for l in droppedUsers.suffix(15) where sc + 1 + l.count <= remaining { lines.append(l); sc += 1 + l.count }
                if !lines.isEmpty { parts.append(hdr + "\n" + lines.joined(separator: "\n")) }
            }
        }
        parts.append(contentsOf: keptRendered)
        if noteReserve > 0 { parts.append(midStepNote) }
        let joined = parts.joined(separator: "\n\n")
        return joined.count <= budget ? joined : String(joined.prefix(budget))
    }

    private static func formatUnit(_ u: RelayUnit) -> String { "\(u.role == "user" ? "User" : "Assistant"):\n\(u.text.trimmingCharacters(in: .whitespacesAndNewlines))" }

    public static func estimateTransfer(allUnits: [RelayUnit], pendingUnits: [RelayUnit]) -> RelayTransferEstimate {
        guard !allUnits.isEmpty else { return RelayTransferEstimate(fullImportTokens: 0, condensedTokens: 0, pendingUpdateTokens: 0) }
        let full = Int((Double(estimateTokens(allUnits.map(formatUnit).joined(separator: "\n\n"))) * 1.8).rounded())
        let condensed = full == 0 ? 0 : min(estimateTokens(render(units: allUnits, budget: fullBudget)) + 2_000, full)
        let pending = pendingUnits.isEmpty ? 0 : (estimateTokens(render(units: pendingUnits, budget: hookBudget)) + 500)
        return RelayTransferEstimate(fullImportTokens: full, condensedTokens: condensed, pendingUpdateTokens: pending)
    }

    public static func wrap(fromTool: String, sessionId: String, title: String, body: String, sourceCwd: String, targetCwd: String, extraNote: String? = nil) async -> String {
        var sections: [String] = []
        if let note = await folderNote(sourceCwd: sourceCwd, targetCwd: targetCwd) { sections.append(note) }
        if !body.isEmpty { sections.append(body) }
        if let gitStat = await gitStatusSummary(cwd: sourceCwd) { sections.append("Current git status (`\(sourceCwd)`):\n```\n\(gitStat)\n```") }
        if let extraNote, !extraNote.isEmpty { sections.append(extraNote) }
        return "<ccx-sync from=\"\(fromTool)\" session=\"\(sessionId)\" title=\"\(title.replacingOccurrences(of: "\"", with: "'"))\">\n\(sections.joined(separator: "\n\n"))\n</ccx-sync>"
    }

    public static func folderNote(sourceCwd: String, targetCwd: String) async -> String? {
        let src = realPath(sourceCwd), dst = realPath(targetCwd); guard !src.isEmpty else { return nil }
        if !FileManager.default.fileExists(atPath: src) { return "Workspace note: source folder `\(src)` no longer exists on disk." }
        guard !dst.isEmpty, src != dst else { return nil }
        async let sc = gitCommonDir(cwd: src); async let dc = gitCommonDir(cwd: dst)
        if let s = await sc, let d = await dc, s == d { return "Workspace note: partner session worked in another worktree of the same repository (`\(src)` vs current `\(dst)`)." }
        return "Workspace note: partner session worked in a different folder (`\(src)` vs current `\(dst)`)."
    }

    private static func runGit(_ args: [String], cwd: String, timeout: TimeInterval) async -> String? {
        guard !cwd.isEmpty, FileManager.default.fileExists(atPath: cwd), let git = ProcessRunner.resolveExecutable("git"),
              let res = try? await ProcessRunner.run(executable: git, arguments: args, currentDirectory: URL(fileURLWithPath: cwd), environment: ["GIT_OPTIONAL_LOCKS": "0"], timeout: timeout),
              res.exitCode == 0, !res.timedOut else { return nil }
        let out = res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines); return out.isEmpty ? nil : out
    }
    private static func gitCommonDir(cwd: String) async -> String? {
        (await runGit(["rev-parse", "--git-common-dir"], cwd: cwd, timeout: 3.0)).map { realPath($0.hasPrefix("/") ? $0 : (cwd as NSString).appendingPathComponent($0)) }
    }
    private static func gitStatusSummary(cwd: String) async -> String? {
        (await runGit(["status", "--short", "--branch"], cwd: cwd, timeout: 3.5)).map { $0.count <= 2000 ? $0 : (String($0.prefix(2000)) + "\n…(truncated)") }
    }
}

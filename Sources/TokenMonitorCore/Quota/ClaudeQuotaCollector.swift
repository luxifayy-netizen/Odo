// INPUT: Local ~/.claude.json cachedUsageUtilization, statusline caches, and recent ~/.claude/projects/*.jsonl tails.
// OUTPUT: Normalized Claude 5h & 7d QuotaWindows with O(1)-amortized mtime-sorted early-exit rate_limit scanner and zero-allocation byte scanning.
// POS: Direct zero-CLI Claude subscription quota collector in Sources/TokenMonitorCore/Quota/ClaudeQuotaCollector.swift.

import Darwin
import Foundation

public enum ClaudeQuotaCollector {
    public static var claudeHome: URL {
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }

    public static var claudeConfigFile: URL {
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath).appendingPathComponent(".claude.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
    }

    public static func isInstalled() -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: claudeHome.path)
            || fm.fileExists(atPath: "/Applications/Claude.app")
            || fm.fileExists(atPath: claudeConfigFile.path)
    }

    public struct ParsedClaudeQuota: Equatable, Sendable {
        public let email: String?
        public let fiveHour: QuotaWindow?
        public let weekly: QuotaWindow?
        public let source: String
    }

    public static func parseClaudeConfigJSON(
        _ data: Data, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()
    ) -> ParsedClaudeQuota? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let oauth = root["oauthAccount"] as? [String: Any]
        let email = oauth?["emailAddress"] as? String
        let activeUuid = oauth?["accountUuid"] as? String

        func fallback() -> ParsedClaudeQuota? {
            email != nil ? ParsedClaudeQuota(email: email, fiveHour: nil, weekly: nil, source: "claude-config") : nil
        }

        guard let cached = root["cachedUsageUtilization"] as? [String: Any],
              let fetchedMs = (cached["fetchedAtMs"] as? NSNumber)?.doubleValue else { return fallback() }
        if let activeUuid, let cachedUuid = cached["accountUuid"] as? String, !cachedUuid.isEmpty, activeUuid != cachedUuid {
            return fallback()
        }
        let ageSeconds = now.timeIntervalSince1970 - (fetchedMs / 1000.0)
        guard ageSeconds >= -60, ageSeconds < 24 * 3600,
              let util = cached["utilization"] as? [String: Any] else { return fallback() }

        let isStale = ageSeconds >= 3600
        return ParsedClaudeQuota(
            email: email,
            fiveHour: parseWindow(util["five_hour"] as? [String: Any], label: "5h", duration: 5 * 3600, isStale: isStale, near: nearThreshold, warn: warnThreshold, now: now),
            weekly: parseWindow(util["seven_day"] as? [String: Any], label: "7d", duration: 7 * 86_400, isStale: isStale, near: nearThreshold, warn: warnThreshold, now: now),
            source: "claude-code"
        )
    }

    private static func parseWindow(
        _ dict: [String: Any]?, label: String, duration: TimeInterval,
        isStale: Bool, near: Double, warn: Double, now: Date
    ) -> QuotaWindow? {
        guard let dict else { return nil }
        let pct = ((dict["used_percentage"] ?? dict["utilization"]) as? NSNumber)?.doubleValue
        let reset = DateParsing.parseDateAny(dict["resets_at"])
        guard let pct, (reset == nil || reset! > now) else { return nil }
        return QuotaWindow(label: label, durationSeconds: duration, usedPercent: pct, resetsAt: reset, isStale: isStale, nearThreshold: near, warnThreshold: warn, now: now)
    }

    public static func readDirectQuota(
        nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()
    ) -> ParsedClaudeQuota? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var baseEmail: String?
        var configQuota: ParsedClaudeQuota?

        if let data = try? Data(contentsOf: claudeConfigFile),
           let parsed = parseClaudeConfigJSON(data, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) {
            baseEmail = parsed.email
            if parsed.fiveHour != nil || parsed.weekly != nil { configQuota = parsed }
        }

        if let limitHit = scanRecentLimitHit(claudeHome: claudeHome, email: baseEmail, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) {
            return ParsedClaudeQuota(email: baseEmail, fiveHour: limitHit.fiveHour ?? configQuota?.fiveHour, weekly: limitHit.weekly ?? configQuota?.weekly, source: limitHit.source)
        }
        if let cfg = configQuota, !(cfg.fiveHour?.isStale ?? true) { return cfg }
        if let statusQuota = readLocalStatuslineCaches(home: home, email: baseEmail, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) {
            return statusQuota
        }
        return configQuota ?? (baseEmail != nil ? ParsedClaudeQuota(email: baseEmail, fiveHour: nil, weekly: nil, source: "claude-code") : nil)
    }

    private static func readLocalStatuslineCaches(
        home: URL, email: String?, nearThreshold: Double, warnThreshold: Double, now: Date
    ) -> ParsedClaudeQuota? {
        let candidates: [(URL, String)] = [
            (home.appendingPathComponent(".cache/claude-statusbar/last_stdin.json"), "claude-statusbar"),
            (home.appendingPathComponent(".cache/ccstatusline/usage.json"), "ccstatusline"),
            (claudeHome.appendingPathComponent("ccline/.api_usage_cache.json"), "ccometixline")
        ]
        let nowSec = now.timeIntervalSince1970
        for (fileURL, sourceName) in candidates {
            guard let st = POSIXFileScan.statFile(fileURL.path), nowSec - st.mtimeSeconds < 15 * 60,
                  let data = try? Data(contentsOf: fileURL),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let rl = (root["rate_limits"] as? [String: Any]) ?? (root["utilization"] as? [String: Any]) ?? root
            let five = parseWindow(rl["five_hour"] as? [String: Any], label: "5h", duration: 5 * 3600, isStale: false, near: nearThreshold, warn: warnThreshold, now: now)
            let week = parseWindow(rl["seven_day"] as? [String: Any], label: "7d", duration: 7 * 86_400, isStale: false, near: nearThreshold, warn: warnThreshold, now: now)
            if five != nil || week != nil {
                return ParsedClaudeQuota(email: email, fiveHour: five, weekly: week, source: sourceName)
            }
        }
        return nil
    }

    private static let needleAssistant = Array("\"assistant\"".utf8)
    private static let needleRateLimit = Array("\"rate_limit\"".utf8)
    private static let clockSkewMarginSeconds: Double = 300.0 // 5-minute clock-skew guard for early exit

    /// Scans recent Claude JSONL tails sorted newest-mtime-first with zero-allocation byte scanning and clock-skew-safe early exit.
    public static func scanRecentLimitHit(
        claudeHome: URL, email: String? = nil, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()
    ) -> ParsedClaudeQuota? {
        let projectsPath = claudeHome.appendingPathComponent("projects", isDirectory: true).path
        let cutoffSec = now.timeIntervalSince1970 - 7 * 86_400

        var candidates: [(path: String, mtime: Double, size: UInt64)] = []
        for folder in POSIXFileScan.listDirectory(projectsPath) where folder.isDirectory {
            for f in POSIXFileScan.listDirectory(folder.path, suffixFilter: [".jsonl"]) where f.isRegularFile && f.fileSize > 0 && f.mtimeSeconds >= cutoffSec {
                candidates.append((f.path, f.mtimeSeconds, f.fileSize))
            }
        }
        guard !candidates.isEmpty else { return nil }
        candidates.sort { $0.mtime > $1.mtime }

        var newestSuccessTs: Date = .distantPast
        var newestLimitHit: (ts: Date, text: String)?

        for cand in candidates {
            // Early exit once remaining files are strictly older than newest verified assistant reply minus clock-skew margin.
            let bestKnown = max(newestSuccessTs.timeIntervalSince1970, newestLimitHit?.ts.timeIntervalSince1970 ?? -.infinity)
            if bestKnown > 0 && cand.mtime < bestKnown - clockSkewMarginSeconds {
                break
            }
            let tailData = readTailBytes(path: cand.path, fileSize: cand.size, maxBytes: 200_000)
            guard !tailData.isEmpty else { continue }

            tailData.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self), rawBuf.count > 0 else { return }
                // Quick reject if chunk has no `"assistant"` at all
                guard JsonLineCursor.containsBytes(base, rawBuf.count, needleAssistant) else { return }
                let hasAnyRateLimit = JsonLineCursor.containsBytes(base, rawBuf.count, needleRateLimit)

                JsonLineCursor.forEachLineReversed(base: base, count: rawBuf.count) { linePtr, lineLen, stop in
                    guard lineLen > 20, JsonLineCursor.containsBytes(linePtr, lineLen, needleAssistant) else { return }

                    var isAssistant = false
                    var ccxImported = false
                    var isApiErr = false
                    var isRateLimitErr = false
                    var ts: Date?

                    JsonObjectSkimmer.scanObject(ptr: linePtr, len: lineLen) { kPtr, kLen, vPtr, vLen, vKind in
                        if JsonObjectSkimmer.keyEquals(kPtr, kLen, "type"), vKind == .string {
                            isAssistant = JsonObjectSkimmer.keyEquals(vPtr, vLen, "assistant")
                        } else if JsonObjectSkimmer.keyEquals(kPtr, kLen, "ccxImported"), vKind == .primitive {
                            ccxImported = JsonObjectSkimmer.parseBool(vPtr, vLen)
                        } else if JsonObjectSkimmer.keyEquals(kPtr, kLen, "isApiErrorMessage"), vKind == .primitive {
                            isApiErr = JsonObjectSkimmer.parseBool(vPtr, vLen)
                        } else if JsonObjectSkimmer.keyEquals(kPtr, kLen, "error"), vKind == .string {
                            isRateLimitErr = JsonObjectSkimmer.keyEquals(vPtr, vLen, "rate_limit")
                        } else if JsonObjectSkimmer.keyEquals(kPtr, kLen, "timestamp"), vKind == .string {
                            ts = DateParsing.parseISOBytes(vPtr, vLen)
                        }
                    }

                    guard isAssistant, !ccxImported, let lineTs = ts else { return }
                    if isApiErr && isRateLimitErr {
                        if newestLimitHit == nil || lineTs > newestLimitHit!.ts {
                            let lineData = Data(bytes: linePtr, count: lineLen)
                            let text = (try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]).map(extractAssistantText) ?? ""
                            newestLimitHit = (lineTs, text)
                        }
                        // Within a single append-only file, newest relevant event found
                        stop = true
                    } else if !isApiErr {
                        if lineTs > newestSuccessTs { newestSuccessTs = lineTs }
                        if !hasAnyRateLimit { stop = true }
                    }
                }
            }
        }

        guard let hit = newestLimitHit, hit.ts >= newestSuccessTs else { return nil }
        let resetDate = parseRateLimitResetText(hit.text, reference: hit.ts)
        if let resetDate, resetDate <= now { return nil }
        let isWeekly = hit.text.lowercased().contains("weekly")
        let win = QuotaWindow(
            label: isWeekly ? "7d" : "5h",
            durationSeconds: isWeekly ? 7 * 86_400 : 5 * 3600,
            usedPercent: 100.0, resetsAt: resetDate, limitHit: true,
            nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now
        )
        return ParsedClaudeQuota(email: email, fiveHour: isWeekly ? nil : win, weekly: isWeekly ? win : nil, source: "claude-sessions")
    }

    private static func readTailBytes(path: String, fileSize: UInt64, maxBytes: UInt64) -> Data {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return Data() }
        defer { Darwin.close(fd) }
        let start = fileSize > maxBytes ? Int64(fileSize - maxBytes) : 0
        let toRead = Int(fileSize - UInt64(start))
        guard toRead > 0 else { return Data() }
        var buf = Data(count: toRead)
        let got: Int = buf.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress else { return 0 }
            var total = 0
            while total < toRead {
                let n = Darwin.pread(fd, ptr.advanced(by: total), toRead - total, off_t(start) + off_t(total))
                if n <= 0 { break }
                total += n
            }
            return total
        }
        if got < toRead { buf.count = max(0, got) }
        if start > 0, let firstNL = buf.firstIndex(of: 0x0A) {
            return buf.subdata(in: buf.index(after: firstNL)..<buf.endIndex)
        }
        return buf
    }

    private static func extractAssistantText(_ obj: [String: Any]) -> String {
        guard let msg = obj["message"] as? [String: Any] else { return "" }
        if let s = msg["content"] as? String { return s }
        if let arr = msg["content"] as? [[String: Any]] {
            return arr.compactMap { $0["text"] as? String }.joined(separator: " ")
        }
        return ""
    }

    private static let resetRegex = try? NSRegularExpression(
        pattern: #"resets\s+(?:([A-Za-z]{3,9})\s+(\d{1,2})\s+at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)(?:\s*\(([^)]+)\))?"#,
        options: [.caseInsensitive]
    )

    public static func parseRateLimitResetText(_ text: String, reference: Date = Date()) -> Date? {
        guard let regex = resetRegex,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ idx: Int) -> String? {
            let r = match.range(at: idx)
            guard r.location != NSNotFound, let sr = Range(r, in: text) else { return nil }
            return String(text[sr])
        }
        guard let hourRaw = group(3).flatMap(Int.init), let ampm = group(5)?.lowercased() else { return nil }
        let minute = group(4).flatMap(Int.init) ?? 0
        let hour24 = (hourRaw % 12) + (ampm == "pm" ? 12 : 0)
        let tz = group(6).flatMap { TimeZone(identifier: $0.trimmingCharacters(in: .whitespaces)) } ?? .current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var comps = cal.dateComponents([.year, .month, .day], from: reference)
        comps.hour = hour24; comps.minute = minute; comps.second = 0

        if let monStr = group(1), let dayNum = group(2).flatMap(Int.init) {
            let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
            if let m = months[String(monStr.lowercased().prefix(3))] {
                comps.month = m; comps.day = dayNum
                if let cand = cal.date(from: comps) {
                    return cand < reference.addingTimeInterval(-3600) ? (cal.date(byAdding: .year, value: 1, to: cand) ?? cand) : cand
                }
            }
        }
        guard let sameDay = cal.date(from: comps) else { return nil }
        return sameDay <= reference ? cal.date(byAdding: .day, value: 1, to: sameDay) : sameDay
    }
}

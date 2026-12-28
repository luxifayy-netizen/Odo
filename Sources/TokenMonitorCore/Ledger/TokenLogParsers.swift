// INPUT: Raw UTF-8 Data (or String convenience wrappers) from Claude, Codex, and Antigravity JSONL logs.
// OUTPUT: Deduplicated [TokenEventRecord] arrays immune to escaped strings, nested tool_use IDs, anonymous key collisions, and integer overflows, using zero-allocation byte scanning + O(1) ISO-8601 parsing.
// POS: High-throughput structure-aware byte parser in Sources/TokenMonitorCore/Ledger/TokenLogParsers.swift.

import Darwin
import Foundation

public enum TokenLogParsers {
    @inline(__always)
    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String { DateParsing.dayKey(for: date, calendar: calendar) }

    public static func parseClaudeSessionLines(_ text: String, sessionId: String, fallbackProject: String = "", fallbackDate: Date = Date(), calendar: Calendar = .current) -> [TokenEventRecord] {
        parseClaudeSessionData(Data(text.utf8), sessionId: sessionId, fallbackProject: fallbackProject, fallbackDate: fallbackDate, calendar: calendar)
    }
    public static func parseCodexRolloutLines(_ text: String, sessionId: String, fallbackProject: String = "", fallbackDate: Date = Date(), calendar: Calendar = .current) -> [TokenEventRecord] {
        parseCodexRolloutData(Data(text.utf8), sessionId: sessionId, fallbackProject: fallbackProject, fallbackDate: fallbackDate, calendar: calendar)
    }
    public static func parseAntigravityTranscriptLines(_ text: String, sessionId: String, projectPath: String = "", fallbackDate: Date = Date(), calendar: Calendar = .current) -> [TokenEventRecord] {
        parseAntigravityTranscriptData(Data(text.utf8), sessionId: sessionId, projectPath: projectPath, fallbackDate: fallbackDate, calendar: calendar)
    }

    private static let needleUsage = Array("\"usage\"".utf8), needleCwd = Array("\"cwd\"".utf8)
    private static let needleTokenCount = Array("\"token_count\"".utf8), needleSessionMeta = Array("\"session_meta\"".utf8)
    private static let needleTurnContext = Array("\"turn_context\"".utf8), needlePlannerResp = Array("\"PLANNER_RESPONSE\"".utf8)

    @inline(__always)
    private static func updateCachedUTF8(_ slice: (UnsafePointer<UInt8>, Int)?, value: inout String, utf8: inout [UInt8]) {
        guard let s = slice, s.1 > 0 else { return }
        let same = s.1 == utf8.count && utf8.withUnsafeBufferPointer { $0.baseAddress.map { memcmp(s.0, $0, s.1) == 0 } ?? false }
        if !same, let decoded = JsonObjectSkimmer.decodeJSONString(s.0, s.1), !decoded.isEmpty { value = decoded; utf8 = Array(decoded.utf8) }
    }

    // MARK: - 1. Claude Code JSONL Byte Parser

    private enum ClaudeDedupKey: Hashable { case id(String), anon(Int) }
    private struct ClaudeAccumulator {
        var timestamp: Date; var model, projectPath: String
        var uncachedInput, cacheCreation, cacheRead, output, orderIndex: Int
    }

    public static func parseClaudeSessionData(
        _ data: Data, sessionId: String, fallbackProject: String = "",
        fallbackDate: Date = Date(), calendar: Calendar = .current
    ) -> [TokenEventRecord] {
        var latestCwd = fallbackProject, latestCwdUTF8 = Array(fallbackProject.utf8)
        var latestModel = "claude-sonnet", latestModelUTF8 = Array(latestModel.utf8)
        var byMessageId: [ClaudeDedupKey: ClaudeAccumulator] = [:]; byMessageId.reserveCapacity(64)
        var seq = 0

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self), rawBuf.count > 0 else { return }
            JsonLineCursor.forEachLine(base: base, count: rawBuf.count) { linePtr, lineLen in
                let hasUsage = JsonLineCursor.containsBytes(linePtr, lineLen, needleUsage)
                guard hasUsage || JsonLineCursor.containsBytes(linePtr, lineLen, needleCwd) else { return }

                var topIsAssistant = false, hasTopType = false, ccxImported = false
                var topTimestamp: Date?
                var topCwdSlice, topModelSlice, msgRange: (UnsafePointer<UInt8>, Int)?

                JsonObjectSkimmer.scanObject(ptr: linePtr, len: lineLen) { k, kl, v, vl, vk in
                    if JsonObjectSkimmer.keyEquals(k, kl, "cwd"), vk == .string { topCwdSlice = (v, vl) }
                    else if hasUsage {
                        if JsonObjectSkimmer.keyEquals(k, kl, "type"), vk == .string { hasTopType = true; topIsAssistant = JsonObjectSkimmer.keyEquals(v, vl, "assistant") }
                        else if JsonObjectSkimmer.keyEquals(k, kl, "timestamp"), vk == .string { topTimestamp = DateParsing.parseISOBytes(v, vl) }
                        else if JsonObjectSkimmer.keyEquals(k, kl, "model"), vk == .string { topModelSlice = (v, vl) }
                        else if JsonObjectSkimmer.keyEquals(k, kl, "ccxImported"), vk == .primitive { ccxImported = JsonObjectSkimmer.parseBool(v, vl) }
                        else if JsonObjectSkimmer.keyEquals(k, kl, "message"), vk == .object { msgRange = (v, vl) }
                    }
                }
                updateCachedUTF8(topCwdSlice, value: &latestCwd, utf8: &latestCwdUTF8)
                guard hasUsage, !ccxImported, let mRange = msgRange else { return }

                var msgRoleIsAssistant = false, hasMsgRole = false
                var msgIdSlice, msgModelSlice, usageRange: (UnsafePointer<UInt8>, Int)?
                JsonObjectSkimmer.scanObject(ptr: mRange.0, len: mRange.1) { k, kl, v, vl, vk in
                    if JsonObjectSkimmer.keyEquals(k, kl, "id"), vk == .string { msgIdSlice = (v, vl) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "role"), vk == .string { hasMsgRole = true; msgRoleIsAssistant = JsonObjectSkimmer.keyEquals(v, vl, "assistant") }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "model"), vk == .string { msgModelSlice = (v, vl) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "usage"), vk == .object { usageRange = (v, vl) }
                }
                guard (topIsAssistant || (hasMsgRole ? msgRoleIsAssistant : (hasTopType && topIsAssistant))), let uRange = usageRange else { return }

                var inp = 0, cacheCreate = 0, cacheRead = 0, out = 0
                JsonObjectSkimmer.scanObject(ptr: uRange.0, len: uRange.1) { k, kl, v, vl, vk in
                    guard vk == .primitive else { return }
                    if JsonObjectSkimmer.keyEquals(k, kl, "input_tokens") { inp = max(0, JsonObjectSkimmer.parseInt(v, vl) ?? 0) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "cache_creation_input_tokens") { cacheCreate = max(0, JsonObjectSkimmer.parseInt(v, vl) ?? 0) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "cache_read_input_tokens") { cacheRead = max(0, JsonObjectSkimmer.parseInt(v, vl) ?? 0) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "output_tokens") { out = max(0, JsonObjectSkimmer.parseInt(v, vl) ?? 0) }
                }
                guard inp > 0 || cacheCreate > 0 || cacheRead > 0 || out > 0 else { return }

                let ts = topTimestamp ?? fallbackDate
                updateCachedUTF8(msgModelSlice ?? topModelSlice, value: &latestModel, utf8: &latestModelUTF8)
                let dedupKey: ClaudeDedupKey = {
                    guard let idS = msgIdSlice else { return .anon(seq) }
                    var s = 0, e = idS.1
                    while s < e && idS.0[s] <= 0x20 { s += 1 }
                    while e > s && idS.0[e - 1] <= 0x20 { e -= 1 }
                    if e > s, let clean = JsonObjectSkimmer.decodeJSONString(idS.0.advanced(by: s), e - s), !clean.isEmpty { return .id(clean) }
                    return .anon(seq)
                }()
                seq += 1

                if var ex = byMessageId[dedupKey] {
                    ex.timestamp = max(ex.timestamp, ts)
                    if !latestModel.isEmpty { ex.model = latestModel }
                    if !latestCwd.isEmpty { ex.projectPath = latestCwd }
                    ex.uncachedInput = max(ex.uncachedInput, inp); ex.cacheCreation = max(ex.cacheCreation, cacheCreate)
                    ex.cacheRead = max(ex.cacheRead, cacheRead); ex.output = max(ex.output, out)
                    byMessageId[dedupKey] = ex
                } else {
                    byMessageId[dedupKey] = ClaudeAccumulator(timestamp: ts, model: latestModel, projectPath: latestCwd, uncachedInput: inp, cacheCreation: cacheCreate, cacheRead: cacheRead, output: out, orderIndex: seq)
                }
            }
        }

        return byMessageId.values.sorted { $0.orderIndex < $1.orderIndex }.map { acc in
            TokenEventRecord(
                provider: .claude, sessionId: sessionId, timestamp: acc.timestamp, dayKey: dayKey(for: acc.timestamp, calendar: calendar),
                model: acc.model, projectPath: acc.projectPath, uncachedInputTokens: acc.uncachedInput,
                cacheCreationTokens: acc.cacheCreation, cacheReadTokens: acc.cacheRead, outputTokens: acc.output,
                costUSD: ModelPricingCatalog.estimateCostUSD(model: acc.model, uncachedInputTokens: acc.uncachedInput, cacheCreationTokens: acc.cacheCreation, cacheReadTokens: acc.cacheRead, outputTokens: acc.output, at: acc.timestamp)
            )
        }
    }

    // MARK: - 2. ChatGPT / Codex Rollout Byte Parser

    public static func parseCodexRolloutData(
        _ data: Data, sessionId: String, fallbackProject: String = "",
        fallbackDate: Date = Date(), calendar: Calendar = .current
    ) -> [TokenEventRecord] {
        var currentCwd = fallbackProject, currentModel = "gpt-5.3-codex"
        var prevTotal: (inp: Int, cached: Int, out: Int)?
        var lastFallbackSig: (ts: Double, inp: Int, cached: Int, out: Int)?
        var events: [TokenEventRecord] = []

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self), rawBuf.count > 0 else { return }
            JsonLineCursor.forEachLine(base: base, count: rawBuf.count) { linePtr, lineLen in
                let isToken = JsonLineCursor.containsBytes(linePtr, lineLen, needleTokenCount)
                guard isToken || JsonLineCursor.containsBytes(linePtr, lineLen, needleSessionMeta) || JsonLineCursor.containsBytes(linePtr, lineLen, needleTurnContext) || JsonLineCursor.containsBytes(linePtr, lineLen, needleCwd) else { return }

                var topIsEventMsg = false, topTimestamp: Date?
                var topCwd, topModel: String?
                var payloadRange: (UnsafePointer<UInt8>, Int)?
                JsonObjectSkimmer.scanObject(ptr: linePtr, len: lineLen) { k, kl, v, vl, vk in
                    if JsonObjectSkimmer.keyEquals(k, kl, "type"), vk == .string { topIsEventMsg = JsonObjectSkimmer.keyEquals(v, vl, "event_msg") }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "timestamp"), vk == .string { topTimestamp = DateParsing.parseISOBytes(v, vl) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "cwd"), vk == .string { topCwd = JsonObjectSkimmer.decodeJSONString(v, vl) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "model"), vk == .string { topModel = JsonObjectSkimmer.decodeJSONString(v, vl) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "payload"), vk == .object { payloadRange = (v, vl) }
                }
                if let c = topCwd, !c.isEmpty { currentCwd = c }
                if let m = topModel, !m.isEmpty { currentModel = m }
                guard let pRange = payloadRange else { return }

                var payloadIsTokenCount = false, infoRange: (UnsafePointer<UInt8>, Int)?
                JsonObjectSkimmer.scanObject(ptr: pRange.0, len: pRange.1) { k, kl, v, vl, vk in
                    if JsonObjectSkimmer.keyEquals(k, kl, "type"), vk == .string { payloadIsTokenCount = JsonObjectSkimmer.keyEquals(v, vl, "token_count") }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "cwd"), vk == .string, let c = JsonObjectSkimmer.decodeJSONString(v, vl), !c.isEmpty { currentCwd = c }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "model"), vk == .string, let m = JsonObjectSkimmer.decodeJSONString(v, vl), !m.isEmpty { currentModel = m }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "info"), vk == .object { infoRange = (v, vl) }
                }
                guard topIsEventMsg, payloadIsTokenCount, let iRange = infoRange else { return }

                var totalTuple, lastTuple: (inp: Int, cached: Int, out: Int)?
                JsonObjectSkimmer.scanObject(ptr: iRange.0, len: iRange.1) { k, kl, v, vl, vk in
                    if JsonObjectSkimmer.keyEquals(k, kl, "model"), vk == .string, let m = JsonObjectSkimmer.decodeJSONString(v, vl), !m.isEmpty { currentModel = m }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "total_token_usage"), vk == .object { totalTuple = parseCodexUsageSubObject(v, vl) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "last_token_usage"), vk == .object { lastTuple = parseCodexUsageSubObject(v, vl) }
                }

                var dUncached = 0, dCached = 0, dOut = 0
                if let tot = totalTuple {
                    if let prev = prevTotal {
                        if tot == prev { return }
                        if tot.inp >= prev.inp && tot.out >= prev.out {
                            let dIn = tot.inp - prev.inp; dCached = min(dIn, max(0, tot.cached - prev.cached))
                            dUncached = max(0, dIn - dCached); dOut = tot.out - prev.out
                        } else if let last = lastTuple {
                            dCached = min(last.inp, last.cached); dUncached = max(0, last.inp - dCached); dOut = last.out
                        }
                    } else if let last = lastTuple, last.inp > 0, (last.inp < tot.inp || last.out < tot.out) {
                        dCached = min(last.inp, last.cached); dUncached = max(0, last.inp - dCached); dOut = last.out
                    } else {
                        dCached = min(tot.inp, tot.cached); dUncached = max(0, tot.inp - dCached); dOut = tot.out
                    }
                    prevTotal = tot
                } else if let last = lastTuple {
                    let sig = (topTimestamp?.timeIntervalSince1970 ?? -1, last.inp, last.cached, last.out)
                    if let prevSig = lastFallbackSig, prevSig == sig { return }
                    lastFallbackSig = sig
                    dCached = min(last.inp, last.cached); dUncached = max(0, last.inp - dCached); dOut = last.out
                }
                guard dUncached > 0 || dCached > 0 || dOut > 0 else { return }

                let ts = topTimestamp ?? fallbackDate
                events.append(TokenEventRecord(
                    provider: .codex, sessionId: sessionId, timestamp: ts, dayKey: dayKey(for: ts, calendar: calendar),
                    model: currentModel, projectPath: currentCwd, uncachedInputTokens: dUncached, cacheReadTokens: dCached, outputTokens: dOut,
                    costUSD: ModelPricingCatalog.estimateCostUSD(model: currentModel, uncachedInputTokens: dUncached, cacheReadTokens: dCached, outputTokens: dOut, at: ts)
                ))
            }
        }
        return events
    }

    private static func parseCodexUsageSubObject(_ ptr: UnsafePointer<UInt8>, _ len: Int) -> (inp: Int, cached: Int, out: Int)? {
        var hasIn = false, hasOut = false, inp = 0, cached = 0, out = 0
        JsonObjectSkimmer.scanObject(ptr: ptr, len: len) { k, kl, v, vl, vk in
            guard vk == .primitive else { return }
            if JsonObjectSkimmer.keyEquals(k, kl, "input_tokens"), let x = JsonObjectSkimmer.parseInt(v, vl) { inp = max(0, x); hasIn = true }
            else if JsonObjectSkimmer.keyEquals(k, kl, "cached_input_tokens"), let x = JsonObjectSkimmer.parseInt(v, vl) { cached = max(0, x) }
            else if JsonObjectSkimmer.keyEquals(k, kl, "output_tokens"), let x = JsonObjectSkimmer.parseInt(v, vl) { out = max(0, x); hasOut = true }
        }
        return (hasIn && hasOut) ? (inp, cached, out) : nil
    }

    // MARK: - 3. Antigravity `transcript.jsonl` Byte Parser

    private enum AgyStepKey: Hashable, Comparable {
        case indexed(Int), unindexed(Int)
        static func < (lhs: AgyStepKey, rhs: AgyStepKey) -> Bool {
            switch (lhs, rhs) {
            case (.indexed(let a), .indexed(let b)), (.unindexed(let a), .unindexed(let b)): return a < b
            case (.indexed, .unindexed): return true
            case (.unindexed, .indexed): return false
            }
        }
    }
    private struct AgyStepAccumulator { var key: AgyStepKey; var timestamp: Date; var model: String; var uncachedInput, cacheRead, output: Int }

    public static func parseAntigravityTranscriptData(
        _ data: Data, sessionId: String, projectPath: String = "",
        fallbackDate: Date = Date(), calendar: Calendar = .current
    ) -> [TokenEventRecord] {
        var byStep: [AgyStepKey: AgyStepAccumulator] = [:], unindexedSeq = 0
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self), rawBuf.count > 0 else { return }
            JsonLineCursor.forEachLine(base: base, count: rawBuf.count) { linePtr, lineLen in
                guard JsonLineCursor.containsBytes(linePtr, lineLen, needlePlannerResp) else { return }
                var isPlanner = false, stepIndexOpt: Int?, createdAt: Date?, model: String?, uncachedIn = 0, cacheRead = 0, output = 0
                JsonObjectSkimmer.scanObject(ptr: linePtr, len: lineLen) { k, kl, v, vl, vk in
                    if JsonObjectSkimmer.keyEquals(k, kl, "type"), vk == .string { isPlanner = JsonObjectSkimmer.keyEquals(v, vl, "PLANNER_RESPONSE") }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "step_index"), vk == .primitive { stepIndexOpt = JsonObjectSkimmer.parseInt(v, vl) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "created_at"), vk == .string { createdAt = DateParsing.parseISOBytes(v, vl) }
                    else if (JsonObjectSkimmer.keyEquals(k, kl, "model") || JsonObjectSkimmer.keyEquals(k, kl, "generator_model")), vk == .string, model == nil { model = JsonObjectSkimmer.decodeJSONString(v, vl) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "input_tokens"), vk == .primitive { uncachedIn = max(0, JsonObjectSkimmer.parseInt(v, vl) ?? 0) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "cache_read_tokens"), vk == .primitive { cacheRead = max(0, JsonObjectSkimmer.parseInt(v, vl) ?? 0) }
                    else if JsonObjectSkimmer.keyEquals(k, kl, "output_tokens"), vk == .primitive { output = max(0, JsonObjectSkimmer.parseInt(v, vl) ?? 0) }
                }
                guard isPlanner, (uncachedIn > 0 || cacheRead > 0 || output > 0) else { return }
                let stepKey: AgyStepKey = stepIndexOpt.map { .indexed($0) } ?? { unindexedSeq += 1; return .unindexed(unindexedSeq) }()
                let ts = createdAt ?? fallbackDate, resolvedModel = model ?? "gemini-4-carbon"
                if var prev = byStep[stepKey] {
                    prev.timestamp = max(prev.timestamp, ts); prev.uncachedInput = max(prev.uncachedInput, uncachedIn)
                    prev.cacheRead = max(prev.cacheRead, cacheRead); prev.output = max(prev.output, output)
                    if !resolvedModel.isEmpty { prev.model = resolvedModel }
                    byStep[stepKey] = prev
                } else {
                    byStep[stepKey] = AgyStepAccumulator(key: stepKey, timestamp: ts, model: resolvedModel, uncachedInput: uncachedIn, cacheRead: cacheRead, output: output)
                }
            }
        }
        return byStep.values.sorted { $0.key < $1.key }.map { s in
            TokenEventRecord(
                provider: .antigravity, sessionId: sessionId, timestamp: s.timestamp, dayKey: dayKey(for: s.timestamp, calendar: calendar),
                model: s.model, projectPath: projectPath, uncachedInputTokens: s.uncachedInput, cacheReadTokens: s.cacheRead, outputTokens: s.output,
                costUSD: ModelPricingCatalog.estimateCostUSD(model: s.model, uncachedInputTokens: s.uncachedInput, cacheReadTokens: s.cacheRead, outputTokens: s.output, at: s.timestamp)
            )
        }
    }
}

// MARK: - Zero-Allocation Line & JSON Object Skimmers (Shared across Ledger, Quotas & Relay)

enum JsonLineCursor {
    static func forEachLine(base: UnsafePointer<UInt8>, count: Int, body: (UnsafePointer<UInt8>, Int) -> Void) {
        var offset = 0
        while offset < count {
            let rem = count - offset, startPtr = base.advanced(by: offset)
            if let nlRaw = memchr(startPtr, 0x0A, rem) {
                let rawLen = UnsafePointer(nlRaw.assumingMemoryBound(to: UInt8.self)) - startPtr
                let lineLen = (rawLen > 0 && startPtr[rawLen - 1] == 0x0D) ? rawLen - 1 : rawLen
                if lineLen > 2 { body(startPtr, lineLen) }
                offset += rawLen + 1
            } else {
                let lineLen = (rem > 0 && startPtr[rem - 1] == 0x0D) ? rem - 1 : rem
                if lineLen > 2 { body(startPtr, lineLen) }
                break
            }
        }
    }

    static func forEachLineReversed(base: UnsafePointer<UInt8>, count: Int, body: (UnsafePointer<UInt8>, Int, inout Bool) -> Void) {
        var end = count, stop = false
        while end > 0 && !stop {
            if base[end - 1] == 0x0A { end -= 1; continue }
            var start = end; while start > 0 && base[start - 1] != 0x0A { start -= 1 }
            let raw = end - start, len = (raw > 0 && base[start + raw - 1] == 0x0D) ? raw - 1 : raw
            if len > 2 { body(base.advanced(by: start), len, &stop) }
            end = start > 0 ? start - 1 : 0
        }
    }

    @inline(__always)
    static func containsBytes(_ haystack: UnsafePointer<UInt8>, _ hayLen: Int, _ needle: [UInt8]) -> Bool {
        let nLen = needle.count; guard hayLen >= nLen, nLen > 0 else { return false }
        let first = Int32(needle[0]), limit = hayLen - nLen; var i = 0
        while i <= limit {
            guard let foundRaw = memchr(haystack.advanced(by: i), first, limit - i + 1) else { return false }
            let foundPtr = UnsafePointer(foundRaw.assumingMemoryBound(to: UInt8.self))
            if needle.withUnsafeBufferPointer({ memcmp(foundPtr, $0.baseAddress!, nLen) == 0 }) { return true }
            i = (foundPtr - haystack) + 1
        }
        return false
    }
}

enum JsonValueKind { case string, object, array, primitive }

enum JsonObjectSkimmer {
    static func scanObject(ptr: UnsafePointer<UInt8>, len: Int, onField: (UnsafePointer<UInt8>, Int, UnsafePointer<UInt8>, Int, JsonValueKind) -> Void) {
        var i = skipWS(ptr, len, 0); guard i < len, ptr[i] == 0x7B else { return }; i += 1
        while i < len {
            i = skipWS(ptr, len, i); if i >= len || ptr[i] == 0x7D { break }
            if ptr[i] == 0x2C { i += 1; continue }
            guard ptr[i] == 0x22, let keyEnd = skipStringEnd(ptr, len, fromOpeningQuote: i) else { break }
            let keyStart = i + 1, keyLen = keyEnd - keyStart
            i = skipWS(ptr, len, keyEnd + 1); guard i < len, ptr[i] == 0x3A else { break }
            i = skipWS(ptr, len, i + 1); guard i < len else { break }
            let valStart = i, ch = ptr[i]
            if ch == 0x22 {
                guard let endQ = skipStringEnd(ptr, len, fromOpeningQuote: i) else { break }
                onField(ptr.advanced(by: keyStart), keyLen, ptr.advanced(by: valStart + 1), endQ - (valStart + 1), .string); i = endQ + 1
            } else if ch == 0x7B || ch == 0x5B {
                guard let endB = skipComposite(ptr, len, from: i, open: ch, close: ch == 0x7B ? 0x7D : 0x5D) else { break }
                onField(ptr.advanced(by: keyStart), keyLen, ptr.advanced(by: valStart), endB - valStart + 1, ch == 0x7B ? .object : .array); i = endB + 1
            } else {
                var endP = i
                while endP < len { let b = ptr[endP]; if b == 0x2C || b == 0x7D || b == 0x20 || b == 0x09 || b == 0x0D || b == 0x0A { break }; endP += 1 }
                onField(ptr.advanced(by: keyStart), keyLen, ptr.advanced(by: valStart), endP - valStart, .primitive); i = endP
            }
        }
    }

    @inline(__always) private static func skipWS(_ p: UnsafePointer<UInt8>, _ len: Int, _ idx: Int) -> Int {
        var i = idx; while i < len && (p[i] == 0x20 || p[i] == 0x09 || p[i] == 0x0D || p[i] == 0x0A) { i += 1 }; return i
    }

    @inline(__always) private static func skipStringEnd(_ p: UnsafePointer<UInt8>, _ len: Int, fromOpeningQuote openQuote: Int) -> Int? {
        var i = openQuote + 1
        while i < len {
            guard let foundRaw = memchr(p.advanced(by: i), 0x22, len - i) else { return nil }
            let q = UnsafePointer(foundRaw.assumingMemoryBound(to: UInt8.self)) - p
            if q == openQuote + 1 || p[q - 1] != 0x5C { return q }
            var bs = 0, k = q - 1; while k > openQuote && p[k] == 0x5C { bs += 1; k -= 1 }
            if (bs & 1) == 0 { return q }
            i = q + 1
        }
        return nil
    }

    private static func skipComposite(_ p: UnsafePointer<UInt8>, _ len: Int, from start: Int, open: UInt8, close: UInt8) -> Int? {
        var depth = 0, i = start
        while i < len {
            let b = p[i]
            if b == 0x22 { guard let endQ = skipStringEnd(p, len, fromOpeningQuote: i) else { return nil }; i = endQ + 1 }
            else { if b == open { depth += 1 } else if b == close { depth -= 1; if depth == 0 { return i } }; i += 1 }
        }
        return nil
    }

    @inline(__always) static func keyEquals(_ p: UnsafePointer<UInt8>, _ len: Int, _ target: StaticString) -> Bool {
        len == target.utf8CodeUnitCount && memcmp(p, target.utf8Start, len) == 0
    }

    static func decodeJSONString(_ innerPtr: UnsafePointer<UInt8>, _ innerLen: Int) -> String? {
        guard innerLen >= 0 else { return nil }
        if innerLen == 0 { return "" }
        if memchr(innerPtr, 0x5C, innerLen) == nil { return String(decoding: UnsafeBufferPointer(start: innerPtr, count: innerLen), as: UTF8.self) }
        var quoted = Data(capacity: innerLen + 2); quoted.append(0x22); quoted.append(innerPtr, count: innerLen); quoted.append(0x22)
        return try? JSONDecoder().decode(String.self, from: quoted)
    }

    static func parseInt(_ p: UnsafePointer<UInt8>, _ len: Int) -> Int? {
        guard len > 0 else { return nil }
        var i = 0, negative = false; if p[0] == 0x2D { negative = true; i = 1 }
        guard i < len else { return nil }
        let limit: UInt64 = negative ? UInt64(Int64.max) + 1 : UInt64(Int64.max)
        var mag: UInt64 = 0, sawDigit = false
        while i < len {
            let b = p[i]
            if b >= 0x30 && b <= 0x39 {
                sawDigit = true
                let (mul, o1) = mag.multipliedReportingOverflow(by: 10)
                let (add, o2) = mul.addingReportingOverflow(UInt64(b - 0x30))
                if o1 || o2 || add > limit { return nil }
                mag = add; i += 1
            } else if b == 0x2E { break } else { return nil }
        }
        guard sawDigit else { return nil }
        return negative ? (mag == UInt64(Int64.max) + 1 ? Int.min : -Int(mag)) : Int(mag)
    }

    @inline(__always) static func parseBool(_ p: UnsafePointer<UInt8>, _ len: Int) -> Bool {
        len == 4 && p[0] == 0x74 && p[1] == 0x72 && p[2] == 0x75 && p[3] == 0x65
    }
}

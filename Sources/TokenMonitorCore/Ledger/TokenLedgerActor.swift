// INPUT: Local agent log roots (~/.claude/projects, ~/.codex/sessions, ~/.gemini/antigravity/brain) and persisted binary v3 / legacy JSON v1 file index.
// OUTPUT: TokenLedgerSnapshot via LedgerIndexBinaryCodec v3 (directory-prefix split + FNV-1a checksum) and incremental POSIX scanning in TokenLedgerActor.
// POS: Incremental token & cost aggregation engine in Sources/TokenMonitorCore/Ledger/TokenLedgerActor.swift.

import Foundation

public enum LedgerIndexBinaryCodec {
    private static let magic: UInt32 = 0x4C4F_444F // "ODOL"
    private static let formatVersion: UInt32 = 3   // directory-prefix split + 64-bit word FNV-1a
    private static let headerBytes = 16            // magic(4) + version(4) + checksum64(8)

    private static func checksum64(_ bytes: UnsafeRawBufferPointer, offset: Int) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325, i = offset
        let limit8 = bytes.count - 7
        while i < limit8 {
            h ^= UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self))
            h = h &* 0x0000_0100_0000_01B3; i += 8
        }
        while i < bytes.count { h ^= UInt64(bytes[i]); h = h &* 0x0000_0100_0000_01B3; i += 1 }
        return h
    }

    public static func encode(_ files: [String: IndexedSessionRecord]) -> Data {
        var strings: [String] = [], strIdx: [String: UInt32] = Dictionary(minimumCapacity: 1024)
        @inline(__always) func intern(_ s: String) -> UInt32 {
            if let existing = strIdx[s] { return existing }
            let idx = UInt32(strings.count); strings.append(s); strIdx[s] = idx; return idx
        }

        var recBuf = Data(capacity: files.count * 64)
        @inline(__always) func put<T>(_ v: T) { var x = v; withUnsafeBytes(of: &x) { recBuf.append(contentsOf: $0) } }
        @inline(__always) func rU16(_ v: UInt16) { put(v.littleEndian) }
        @inline(__always) func rU32(_ v: UInt32) { put(v.littleEndian) }
        @inline(__always) func rU64(_ v: UInt64) { put(v.littleEndian) }
        @inline(__always) func rBD(_ b: TokenCountBreakdown) {
            rU64(UInt64(bitPattern: Int64(b.uncachedInputTokens))); rU64(UInt64(bitPattern: Int64(b.cacheCreationTokens)))
            rU64(UInt64(bitPattern: Int64(b.cacheReadTokens))); rU64(UInt64(bitPattern: Int64(b.outputTokens)))
            rU32(UInt32(clamping: b.turnCount)); rU32(UInt32(clamping: b.pricedTurnCount)); rU64(b.estimatedCostUSD.bitPattern)
        }

        rU32(UInt32(files.count))
        for (path, rec) in files {
            if let slash = path.lastIndex(of: "/") {
                let baseUtf8 = path[path.index(after: slash)...].utf8
                if baseUtf8.count <= Int(UInt16.max) {
                    rU32(intern(String(path[...slash]))); rU16(UInt16(baseUtf8.count)); recBuf.append(contentsOf: baseUtf8)
                } else { rU32(intern(path)); rU16(0) }
            } else { rU32(intern(path)); rU16(0) }
            rU64(rec.fileSize); rU64(UInt64(bitPattern: rec.mtimeEpochMs)); rU32(UInt32(rec.buckets.count))
            for b in rec.buckets {
                rU32(intern(b.dayKey)); recBuf.append(b.provider == .claude ? 0 : (b.provider == .codex ? 1 : 2))
                rU32(intern(b.model)); rU32(intern(b.projectPath)); rBD(b.breakdown)
            }
            if let hourly = rec.hourlyBuckets {
                recBuf.append(1); rU32(UInt32(hourly.count))
                for hb in hourly { rU32(intern(hb.dayKey)); recBuf.append(UInt8(max(0, min(23, hb.hour)))); recBuf.append(hb.isPriced ? 1 : 0); rBD(hb.breakdown) }
            } else { recBuf.append(0) }
        }

        var body = Data(capacity: headerBytes + 4 + strings.count * 24 + recBuf.count)
        @inline(__always) func appendU32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { body.append(contentsOf: $0) } }
        body.append(contentsOf: [UInt8](repeating: 0, count: headerBytes))
        appendU32(UInt32(strings.count))
        for s in strings { let u = s.utf8; appendU32(UInt32(u.count)); body.append(contentsOf: u) }
        body.append(recBuf)

        let checksum = body.withUnsafeBytes { checksum64($0, offset: headerBytes) }
        body.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: magic.littleEndian, toByteOffset: 0, as: UInt32.self)
            raw.storeBytes(of: formatVersion.littleEndian, toByteOffset: 4, as: UInt32.self)
            raw.storeBytes(of: checksum.littleEndian, toByteOffset: 8, as: UInt64.self)
        }
        return body
    }

    public static func decode(_ data: Data) -> [String: IndexedSessionRecord]? {
        guard data.count >= headerBytes + 8 else { return nil }
        return data.withUnsafeBytes { raw -> [String: IndexedSessionRecord]? in
            let total = raw.count; var pos = 0
            @inline(__always) func rU8() -> UInt8? { guard pos + 1 <= total else { return nil }; defer { pos += 1 }; return raw[pos] }
            @inline(__always) func rU16() -> UInt16? { guard pos + 2 <= total else { return nil }; defer { pos += 2 }; return UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: pos, as: UInt16.self)) }
            @inline(__always) func rU32() -> UInt32? { guard pos + 4 <= total else { return nil }; defer { pos += 4 }; return UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: pos, as: UInt32.self)) }
            @inline(__always) func rU64() -> UInt64? { guard pos + 8 <= total else { return nil }; defer { pos += 8 }; return UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: pos, as: UInt64.self)) }
            @inline(__always) func rBD() -> TokenCountBreakdown? {
                guard pos + 48 <= total else { return nil }
                let uIn = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: pos, as: UInt64.self))
                let cW = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: pos + 8, as: UInt64.self))
                let cR = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: pos + 16, as: UInt64.self))
                let out = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: pos + 24, as: UInt64.self))
                let t = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: pos + 32, as: UInt32.self))
                let pt = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: pos + 36, as: UInt32.self))
                let cost = Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: pos + 40, as: UInt64.self)))
                pos += 48
                return TokenCountBreakdown(uncachedInputTokens: Int(Int64(bitPattern: uIn)), cacheCreationTokens: Int(Int64(bitPattern: cW)), cacheReadTokens: Int(Int64(bitPattern: cR)), outputTokens: Int(Int64(bitPattern: out)), turnCount: Int(t), estimatedCostUSD: cost.isFinite ? cost : 0.0, pricedTurnCount: Int(pt))
            }

            guard rU32() == magic, rU32() == formatVersion, let expectedHash = rU64(), checksum64(raw, offset: headerBytes) == expectedHash,
                  let strCountU = rU32(), strCountU <= 2_000_000, let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let strCount = Int(strCountU); var strings: [String] = []; strings.reserveCapacity(strCount)
            for _ in 0..<strCount {
                guard let lenU = rU32(), pos + Int(lenU) <= total else { return nil }
                strings.append(String(decoding: UnsafeBufferPointer(start: base.advanced(by: pos), count: Int(lenU)), as: UTF8.self)); pos += Int(lenU)
            }
            @inline(__always) func str(_ idx: UInt32) -> String? { Int(idx) < strCount ? strings[Int(idx)] : nil }

            guard let fileCountU = rU32(), fileCountU <= 1_000_000 else { return nil }
            var files: [String: IndexedSessionRecord] = Dictionary(minimumCapacity: Int(fileCountU))
            for _ in 0..<Int(fileCountU) {
                guard let dirIdx = rU32(), let dirStr = str(dirIdx), let baseLenU = rU16(), pos + Int(baseLenU) <= total else { return nil }
                let baseLen = Int(baseLenU), path: String
                if baseLen == 0 { path = dirStr } else {
                    var full = String(); full.reserveCapacity(dirStr.utf8.count + baseLen); full.append(dirStr)
                    full.append(String(decoding: UnsafeBufferPointer(start: base.advanced(by: pos), count: baseLen), as: UTF8.self)); path = full; pos += baseLen
                }
                guard let fSize = rU64(), let mtimeBits = rU64(), let bCountU = rU32(), bCountU <= 100_000 else { return nil }
                var buckets: [SessionBucketEntry] = []; buckets.reserveCapacity(Int(bCountU))
                for _ in 0..<Int(bCountU) {
                    guard let dIdx = rU32(), let dKey = str(dIdx), let pCode = rU8(), let mIdx = rU32(), let model = str(mIdx), let prIdx = rU32(), let proj = str(prIdx), let bd = rBD() else { return nil }
                    buckets.append(SessionBucketEntry(dayKey: dKey, provider: pCode == 0 ? .claude : (pCode == 1 ? .codex : .antigravity), model: model, projectPath: proj, breakdown: bd))
                }
                guard let hasH = rU8() else { return nil }
                var hourly: [SessionHourlyBucket]? = nil
                if hasH == 1 {
                    guard let hCountU = rU32(), hCountU <= 10_000 else { return nil }
                    var arr: [SessionHourlyBucket] = []; arr.reserveCapacity(Int(hCountU))
                    for _ in 0..<Int(hCountU) {
                        guard let dIdx = rU32(), let dKey = str(dIdx), let hour = rU8(), let isP = rU8(), let bd = rBD() else { return nil }
                        arr.append(SessionHourlyBucket(dayKey: dKey, hour: Int(hour), isPriced: isP != 0, breakdown: bd))
                    }
                    hourly = arr
                } else if hasH != 0 { return nil }
                files[path] = IndexedSessionRecord(fileSize: fSize, mtimeEpochMs: Int64(bitPattern: mtimeBits), buckets: buckets, hourlyBuckets: hourly)
            }
            return pos == total ? files : nil
        }
    }
}

public actor TokenLedgerActor {
    private struct PersistedIndex: Codable, Sendable { var schemaVersion: Int = 1; var files: [String: IndexedSessionRecord] = [:] }
    private struct FrozenDir { let dirMtimeMs: Int64; let cachedAt: Date; let files: [CandidateFile] }
    private struct CandidateFile: Sendable {
        let provider: ProviderID; let path, sessionId, fallbackProject: String; let fileSize: UInt64; let mtimeSeconds: Double
        var mtime: Date { Date(timeIntervalSince1970: mtimeSeconds) }
        var mtimeEpochMs: Int64 { Int64(mtimeSeconds * 1000.0) }
    }

    private var index: PersistedIndex
    private let binaryIndexURL, legacyJSONIndexURL: URL
    private var latestSnapshot: TokenLedgerSnapshot = .empty
    private var inFlightTask: Task<TokenLedgerSnapshot, Never>?
    private var isIndexDirty = false, lastDiskFlushAt: Date = .distantPast
    private var frozenDirMemo: [String: FrozenDir] = [:]

    public init(cacheDirectory: URL? = nil) {
        let baseDir = cacheDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TokenMonitor", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.binaryIndexURL = baseDir.appendingPathComponent("token-ledger-index-v2.bin")
        self.legacyJSONIndexURL = baseDir.appendingPathComponent("token-ledger-index-v1.json")

        var loaded: [String: IndexedSessionRecord]?
        if let bin = try? Data(contentsOf: binaryIndexURL, options: .mappedIfSafe), let dec = LedgerIndexBinaryCodec.decode(bin) {
            loaded = dec
        } else if let json = try? Data(contentsOf: legacyJSONIndexURL), let dec = try? JSONDecoder().decode(PersistedIndex.self, from: json), dec.schemaVersion == 1 {
            loaded = dec.files
            try? LedgerIndexBinaryCodec.encode(dec.files).write(to: binaryIndexURL, options: .atomic)
        }
        self.index = PersistedIndex(schemaVersion: 1, files: loaded ?? [:])
        if !self.index.files.isEmpty {
            self.latestSnapshot = UsageAnalyticsAggregator.buildSnapshot(from: Array(self.index.files.values), scannedSessionCount: self.index.files.count, now: Date(), calendar: .current)
        }
    }

    public func currentSnapshot() -> TokenLedgerSnapshot { latestSnapshot }
    public func flushIndexIfNeeded() { if isIndexDirty { persistIndexAtomically() } }

    public func refresh(now: Date = Date(), lookbackDays: Int = UsageAnalyticsAggregator.skylineDayCount, forceRescanDirs: Bool = false, onProgress: (@Sendable (TokenLedgerSnapshot) -> Void)? = nil) async -> TokenLedgerSnapshot {
        if let existing = inFlightTask, !forceRescanDirs { return await existing.value }
        if let existing = inFlightTask { _ = await existing.value }
        let task = Task<TokenLedgerSnapshot, Never> { await self.performRefresh(now: now, lookbackDays: lookbackDays, forceRescanDirs: forceRescanDirs, onProgress: onProgress) }
        inFlightTask = task
        let result = await task.value; inFlightTask = nil; return result
    }

    private func performRefresh(now: Date, lookbackDays: Int, forceRescanDirs: Bool, onProgress: (@Sendable (TokenLedgerSnapshot) -> Void)?) async -> TokenLedgerSnapshot {
        let cal = Calendar.current, startOfToday = cal.startOfDay(for: now)
        let cutoffSec = (cal.date(byAdding: .day, value: -lookbackDays, to: now) ?? now.addingTimeInterval(-Double(lookbackDays) * 86_400)).timeIntervalSince1970
        let skylineCutoff = cal.date(byAdding: .day, value: -UsageAnalyticsAggregator.skylineDayCount, to: now) ?? now.addingTimeInterval(-Double(UsageAnalyticsAggregator.skylineDayCount) * 86_400)
        let skylineCutoffMs = Int64(skylineCutoff.timeIntervalSince1970 * 1000.0)
        let agyMetaMap = AntigravitySummaryDB.loadMetadataMap()

        let discovered = discoverCandidateFilesPOSIX(cutoffSec: cutoffSec, now: now, forceRescanDirs: forceRescanDirs, agyMetaMap: agyMetaMap)
        var seenPaths = Set<String>(minimumCapacity: discovered.count), seenCodex = Set<String>(), toParse: [CandidateFile] = [], delta = 0
        for c in discovered {
            seenPaths.insert(c.path)
            if c.provider == .codex { seenCodex.insert((c.path as NSString).lastPathComponent) }
            if let hit = index.files[c.path], hit.fileSize == c.fileSize, hit.mtimeEpochMs == c.mtimeEpochMs, (c.mtime < startOfToday || hit.hourlyBuckets != nil) { continue }
            toParse.append(c)
        }
        toParse.sort { $0.mtime > $1.mtime }

        if !toParse.isEmpty {
            var completed = 0, emittedPreview = false
            await withTaskGroup(of: (CandidateFile, (daily: [SessionBucketEntry], hourly: [SessionHourlyBucket])?).self) { group in
                var it = toParse.makeIterator()
                func enqueue() {
                    guard let next = it.next() else { return }
                    group.addTask {
                        guard let evs = await Self.parseCandidate(next, calendar: cal) else { return (next, nil) }
                        return (next, UsageAnalyticsAggregator.collapseEvents(evs, calendar: cal))
                    }
                }
                for _ in 0..<min(8, toParse.count) { enqueue() }
                while let (c, res) = await group.next() {
                    if let col = res {
                        index.files[c.path] = IndexedSessionRecord(fileSize: c.fileSize, mtimeEpochMs: c.mtimeEpochMs, buckets: col.daily, hourlyBuckets: c.mtime >= startOfToday ? col.hourly : nil)
                        isIndexDirty = true; delta += 1; completed += 1
                        if (!emittedPreview && completed >= 200) || (completed % 2500 == 0) {
                            emittedPreview = true; if completed % 2500 == 0 { persistIndexAtomically() }
                            let partial = UsageAnalyticsAggregator.buildSnapshot(from: Array(index.files.values), scannedSessionCount: index.files.count, now: now, calendar: cal)
                            self.latestSnapshot = partial; onProgress?(partial)
                        }
                    }
                    enqueue()
                }
            }
        }

        let statsURL = ClaudeQuotaCollector.claudeHome.appendingPathComponent("stats-cache.json"), statsPath = statsURL.path
        let stale = index.files.compactMap { p, rec -> String? in
            if p == statsPath { return nil }
            if rec.mtimeEpochMs < skylineCutoffMs { return p }
            return (!seenPaths.contains(p) && p.contains("/.codex/") && seenCodex.contains((p as NSString).lastPathComponent)) ? p : nil
        }
        if !stale.isEmpty { for k in stale { index.files.removeValue(forKey: k) }; isIndexDirty = true; delta += stale.count }
        if syncClaudeStatsCacheBackfill(statsCacheURL: statsURL, cutoffDayKey: DateParsing.dayKey(for: skylineCutoff, calendar: cal), now: now) { isIndexDirty = true; delta += 1 }
        if isIndexDirty && (delta >= 25 || now.timeIntervalSince(lastDiskFlushAt) >= 300) { persistIndexAtomically() }

        let snapshot = UsageAnalyticsAggregator.buildSnapshot(from: Array(index.files.values), scannedSessionCount: index.files.count, now: now, calendar: cal)
        self.latestSnapshot = snapshot; return snapshot
    }

    private func discoverCandidateFilesPOSIX(cutoffSec: Double, now: Date, forceRescanDirs: Bool, agyMetaMap: [String: AntigravityConversationMeta]) -> [CandidateFile] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path, nowSec = now.timeIntervalSince1970
        var out: [CandidateFile] = []; out.reserveCapacity(4096)
        if forceRescanDirs { frozenDirMemo.removeAll() }

        for pDir in POSIXFileScan.listDirectory(ClaudeQuotaCollector.claudeHome.appendingPathComponent("projects").path) where pDir.isDirectory {
            if !forceRescanDirs, let cached = frozenDirMemo[pDir.path], cached.dirMtimeMs == pDir.mtimeEpochMs, now.timeIntervalSince(cached.cachedAt) < 300.0 {
                out.append(contentsOf: cached.files.filter { $0.mtimeSeconds >= cutoffSec }); continue
            }
            var dirCands: [CandidateFile] = [], newest = 0.0
            for f in POSIXFileScan.listDirectory(pDir.path, suffixFilter: [".jsonl"]) where f.isRegularFile {
                if f.mtimeSeconds > newest { newest = f.mtimeSeconds }
                guard f.fileSize > 0, f.mtimeSeconds >= cutoffSec else { continue }
                dirCands.append(CandidateFile(provider: .claude, path: f.path, sessionId: String(f.name.dropLast(6)), fallbackProject: "", fileSize: f.fileSize, mtimeSeconds: f.mtimeSeconds))
            }
            if nowSec - max(pDir.mtimeSeconds, newest) > 18 * 3600 { frozenDirMemo[pDir.path] = FrozenDir(dirMtimeMs: pDir.mtimeEpochMs, cachedAt: now, files: dirCands) }
            else { frozenDirMemo.removeValue(forKey: pDir.path) }
            out.append(contentsOf: dirCands)
        }

        var seenCodex = Set<String>()
        for root in ["\(home)/.codex/sessions", "\(home)/.codex/archived_sessions"] {
            for f in POSIXFileScan.walkRegularFiles(under: root, suffixes: [".jsonl", ".jsonl.zst"], minMtimeSeconds: cutoffSec) where seenCodex.insert(f.path).inserted {
                let sid = String(f.name.dropLast(f.name.hasSuffix(".jsonl.zst") ? 10 : 6))
                out.append(CandidateFile(provider: .codex, path: f.path, sessionId: sid, fallbackProject: "", fileSize: f.fileSize, mtimeSeconds: f.mtimeSeconds))
            }
        }

        var seenAgy = Set<String>()
        for bRoot in [AntigravityQuotaCollector.antigravityHome.appendingPathComponent("brain").path, "\(home)/.gemini/antigravity-ide/brain", "\(home)/.gemini/antigravity-cli/brain"] {
            for cDir in POSIXFileScan.listDirectory(bRoot) where cDir.isDirectory {
                let tp = "\(cDir.path)/.system_generated/logs/transcript.jsonl"
                guard seenAgy.insert(tp).inserted, let st = POSIXFileScan.statFile(tp), st.isRegularFile, st.size > 0, st.mtimeSeconds >= cutoffSec else { continue }
                let uuid = cDir.name.lowercased()
                out.append(CandidateFile(provider: .antigravity, path: tp, sessionId: uuid, fallbackProject: agyMetaMap[uuid]?.projectPath ?? "", fileSize: st.size, mtimeSeconds: st.mtimeSeconds))
            }
        }
        return out
    }

    private func persistIndexAtomically() {
        try? LedgerIndexBinaryCodec.encode(index.files).write(to: binaryIndexURL, options: .atomic)
        isIndexDirty = false; lastDiskFlushAt = Date()
    }

    private struct ClaudeStatsCachePayload: Decodable { struct Entry: Decodable { let date: String; let tokensByModel: [String: Int] }; let dailyModelTokens: [Entry]? }

    public static func parseClaudeStatsCacheData(_ data: Data, existingClaudeDays: Set<String>, cutoffDayKey: String) -> [SessionBucketEntry] {
        guard let entries = (try? JSONDecoder().decode(ClaudeStatsCachePayload.self, from: data))?.dailyModelTokens else { return [] }
        return entries.filter { $0.date.count == 10 && $0.date >= cutoffDayKey && !existingClaudeDays.contains($0.date) }.flatMap { e in
            e.tokensByModel.compactMap { m, cnt -> SessionBucketEntry? in
                cnt > 0 ? SessionBucketEntry(dayKey: e.date, provider: .claude, model: ModelPricingCatalog.displayModelName(m), projectPath: "", breakdown: TokenCountBreakdown(uncachedInputTokens: cnt, turnCount: 1, estimatedCostUSD: 0, pricedTurnCount: 0)) : nil
            }
        }
    }

    private func syncClaudeStatsCacheBackfill(statsCacheURL: URL, cutoffDayKey: String, now: Date) -> Bool {
        let path = statsCacheURL.path
        guard let data = try? Data(contentsOf: statsCacheURL), !data.isEmpty else { return index.files.removeValue(forKey: path) != nil }
        var existing = Set<String>()
        for (p, rec) in index.files where p != path { for b in rec.buckets where b.provider == .claude { existing.insert(b.dayKey) } }
        let buckets = Self.parseClaudeStatsCacheData(data, existingClaudeDays: existing, cutoffDayKey: cutoffDayKey)
        if buckets.isEmpty { return index.files.removeValue(forKey: path) != nil }
        let st = POSIXFileScan.statFile(path)
        let newRec = IndexedSessionRecord(fileSize: st?.size ?? UInt64(data.count), mtimeEpochMs: Int64((st?.mtimeSeconds ?? now.timeIntervalSince1970) * 1000.0), buckets: buckets, hourlyBuckets: nil)
        if index.files[path] == newRec { return false }
        index.files[path] = newRec; return true
    }

    private static func parseCandidate(_ c: CandidateFile, calendar: Calendar) async -> [TokenEventRecord]? {
        guard let data = await ZstdDecompressor.readLogData(at: URL(fileURLWithPath: c.path), provider: c.provider) else { return nil }
        switch c.provider {
        case .claude: return TokenLogParsers.parseClaudeSessionData(data, sessionId: c.sessionId, fallbackProject: c.fallbackProject, fallbackDate: c.mtime, calendar: calendar)
        case .codex: return TokenLogParsers.parseCodexRolloutData(data, sessionId: c.sessionId, fallbackProject: c.fallbackProject, fallbackDate: c.mtime, calendar: calendar)
        case .antigravity: return TokenLogParsers.parseAntigravityTranscriptData(data, sessionId: c.sessionId, projectPath: c.fallbackProject, fallbackDate: c.mtime, calendar: calendar)
        }
    }
}

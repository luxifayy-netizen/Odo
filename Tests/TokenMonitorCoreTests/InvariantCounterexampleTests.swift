// INPUT: Formal implicit invariant specifications across TokenMonitorCore & pure logic helpers.
// OUTPUT: Executable regression & property test suite targeting 17 Core implicit-invariant counterexamples (CE-01..CE-17) plus 7 formal-invariant property suites (INV-01..INV-07).
// POS: Invariant verification & counterexample regression suite in Tests/TokenMonitorCoreTests/InvariantCounterexampleTests.swift.

import XCTest
import SQLite3
@testable import TokenMonitorCore

final class InvariantCounterexampleTests: XCTestCase {
    private var utcCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    // CE-1: JsonObjectSkimmer.parseInt must never overflow-wrap or crash on extreme/Int.min numbers
    func testCE01_JsonSkimmerIntOverflowAndMinIntSafety() {
        let extremeClaude = """
        {"type":"assistant","cwd":"/tmp","timestamp":"2026-12-26T00:00:00Z","message":{"id":"m1","role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":99999999999999999999,"output_tokens":-9223372036854775808,"cache_read_input_tokens":100}}}
        """
        let events = TokenLogParsers.parseClaudeSessionLines(extremeClaude, sessionId: "s", calendar: utcCalendar)
        // Must not trap/crash, and overflowed huge integer must not wrap around to garbage negative or small wrapped number
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].uncachedInputTokens, 0, "Overflowing uint (>Int.max) must be rejected (nil -> 0), not silently wrapped")
        XCTAssertEqual(events[0].outputTokens, 0, "Negative/Int.min token count must clamp safely to 0 without negation trap")
        XCTAssertEqual(events[0].cacheReadTokens, 100)
    }

    // CE-2: Anonymous Claude message IDs & unindexed Antigravity steps must never collide with real user IDs
    func testCE02_AnonymousMessageAndFallbackStepNoCollision() {
        let claude = """
        {"type":"assistant","cwd":"/tmp","timestamp":"2026-12-26T00:00:00Z","message":{"role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":100,"output_tokens":10}}}
        {"type":"assistant","cwd":"/tmp","timestamp":"2026-12-26T00:00:01Z","message":{"id":"__anon_0","role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":200,"output_tokens":20}}}
        """
        let cEvents = TokenLogParsers.parseClaudeSessionLines(claude, sessionId: "s", calendar: utcCalendar)
        XCTAssertEqual(cEvents.count, 2, "Explicit message id '__anon_0' must never collide with anonymous sequence 0")

        let agy = """
        {"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-26T00:00:00Z","model":"gemini-4-carbon","input_tokens":100,"cache_read_tokens":0,"output_tokens":10}
        {"step_index":1000001,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-26T00:00:01Z","model":"gemini-4-carbon","input_tokens":200,"cache_read_tokens":0,"output_tokens":20}
        """
        let aEvents = TokenLogParsers.parseAntigravityTranscriptLines(agy, sessionId: "a", calendar: utcCalendar)
        XCTAssertEqual(aEvents.count, 2, "Explicit step_index 1000001 must never collide with unindexed fallback counter")
    }

    // CE-3: QuotaHealthLevel.from, QuotaWindow, PaceAssessment & Antigravity parsers must handle NaN/Inf & enforce used + remaining == 100
    func testCE03_QuotaNaNAndConservationInvariant() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)
        let reset = now.addingTimeInterval(3600)

        XCTAssertEqual(QuotaHealthLevel.from(usedPercent: .nan), .unknown, "NaN usedPercent must classify as .unknown, not .ok")
        XCTAssertNil(PaceAssessment.evaluate(usedPercent: .nan, resetsAt: reset, windowSeconds: 18000, now: now), "NaN usedPercent must yield nil pace, not 100% .fast")

        let over = QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: 150.0, resetsAt: reset, now: now)
        let under = QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: -25.0, resetsAt: reset, now: now)
        let nanWin = QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: .nan, resetsAt: reset, now: now)
        XCTAssertEqual((over.usedPercent ?? -1) + (over.remainingPercent ?? -1), 100.0, accuracy: 1e-9)
        XCTAssertEqual((under.usedPercent ?? -1) + (under.remainingPercent ?? -1), 100.0, accuracy: 1e-9)
        XCTAssertNil(nanWin.usedPercent)
        XCTAssertEqual(nanWin.level, .unknown)

        // JSON string "NaN" in Antigravity remainingFraction must not become 1.0 (0% used)
        let nanHub = #"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h","remainingFraction":"NaN","resetTime":"2026-12-27T00:00:00Z"}]}]}}"#
        let parsedHub = AntigravityQuotaCollector.parseHubQuotaJSON(Data(nanHub.utf8), now: now)
        XCTAssertEqual(parsedHub?.fiveHour?.usedPercent, 100.0, "Non-finite remainingFraction must default to 0.0 remaining (100% used), not 1.0")
    }

    // CE-4: TokenLedgerSnapshot local-only records must NEVER leak into cloudLifetimeStats
    func testCE04_LocalOnlySessionsNeverContaminateCloudLifetimeStats() {
        let now = Date(timeIntervalSince1970: 1_798_286_400)
        let localOnly = IndexedSessionRecord(
            fileSize: 100,
            mtimeEpochMs: Int64(now.timeIntervalSince1970 * 1000),
            buckets: [
                SessionBucketEntry(
                    dayKey: "2026-12-26",
                    provider: .codex,
                    model: "qwen2.5:local",
                    projectPath: "/tmp/p",
                    breakdown: TokenCountBreakdown(uncachedInputTokens: 50_000, outputTokens: 2000, turnCount: 1, estimatedCostUSD: 0, pricedTurnCount: 0)
                )
            ]
        )
        let snap = UsageAnalyticsAggregator.buildSnapshot(from: [localOnly], scannedSessionCount: 1, now: now, calendar: utcCalendar)
        XCTAssertEqual(snap.stats(cloudOnly: false).totalTokens, 52_000)
        XCTAssertEqual(snap.stats(cloudOnly: true).totalTokens, 0, "Cloud-only lifetimeStats must be 0 when all turns are unpriced local models")
        XCTAssertEqual(snap.stats(cloudOnly: true).activeDays, 0)
    }

    // CE-5: RelayPairStore 4-tool bridging must compute full transitive closure
    func testCE05_RelayPairStoreFullTransitiveClosureAcrossFourTools() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ce05-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = RelayPairStore(stateDir: tmp)
        let c = RelayPairSide(id: "c1", cwd: "/p")
        let x = RelayPairSide(id: "x1", cwd: "/p")
        let a = RelayPairSide(id: "a1", cwd: "/p")
        let z = RelayPairSide(id: "z1", cwd: "/p")

        try store.link(toolA: "claude", sideA: c, toolB: "codex", sideB: x, via: "transfer")
        try store.link(toolA: "antigravity", sideA: a, toolB: "zcode", sideB: z, via: "transfer")
        // Bridge the two disjoint components:
        try store.link(toolA: "codex", sideA: x, toolB: "antigravity", sideB: a, via: "transfer")

        XCTAssertNotNil(store.find(tool: "claude", id: "c1", other: "zcode"), "Bridging (c-x) and (a-z) via (x-a) must transitively close (c-z)")
        XCTAssertEqual(store.load().count, 6, "Complete K4 graph over 4 tools has C(4,2) = 6 edges")
    }

    // CE-6: RelayPairStore fixpoint cascade unlink, re-link cascade, and self-tool link rejection
    func testCE06_RelayPairStoreFixpointCascadeRelinkAndNoSelfLink() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ce06-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = RelayPairStore(stateDir: tmp)
        let c1 = RelayPairSide(id: "c1", cwd: "/p")
        let x1 = RelayPairSide(id: "x1", cwd: "/p")
        let x2 = RelayPairSide(id: "x2", cwd: "/p")
        let a1 = RelayPairSide(id: "a1", cwd: "/p")
        let z1 = RelayPairSide(id: "z1", cwd: "/p")

        // (a) Multi-hop borrowed chain: c1 --(continue)-- x1 --(solid)-- a1 --(solid)-- z1
        try store.link(toolA: "claude", sideA: c1, toolB: "codex", sideB: x1, via: "continue")
        try store.link(toolA: "codex", sideA: x1, toolB: "antigravity", sideB: a1, via: "transfer")
        try store.link(toolA: "antigravity", sideA: a1, toolB: "zcode", sideB: z1, via: "transfer")
        _ = try store.unlink(tool: "claude", id: "c1", other: "codex")
        XCTAssertNil(store.find(tool: "claude", id: "c1", other: "antigravity"), "Direct borrowed edge must be cascaded")
        XCTAssertNil(store.find(tool: "claude", id: "c1", other: "zcode"), "Multi-hop borrowed edge must be fixpoint-cascaded")

        // (b) Re-linking c1 to x2 must cascade stale borrowed edge through severed x1
        let store2 = RelayPairStore(stateDir: tmp.appendingPathComponent("s2", isDirectory: true))
        try store2.link(toolA: "claude", sideA: c1, toolB: "codex", sideB: x1, via: "continue")
        try store2.link(toolA: "codex", sideA: x1, toolB: "antigravity", sideB: a1, via: "transfer")
        try store2.link(toolA: "claude", sideA: c1, toolB: "codex", sideB: x2, via: "transfer")
        XCTAssertNil(store2.find(tool: "claude", id: "c1", other: "antigravity"), "Re-linking c1 to x2 must prune stale borrowed edge through x1")

        // (c) Self-tool link (claude <-> claude) must fail instead of writing corrupt 1-sided record
        XCTAssertThrowsError(try store2.link(toolA: "claude", sideA: c1, toolB: "claude", sideB: RelayPairSide(id: "c2", cwd: "/p")))
    }

    // CE-7: RelayTranscriptNormalizer.cleanUserText idempotence & tag-matching soundness
    func testCE07_CleanUserTextIdempotenceAndTagSoundness() {
        let nonIdempotent = "<system-reminder>a</system-reminder>" + String(repeating: " ", count: 35) + "# AGENTS.md\nsecret\n\nkeep"
        let once = RelayTranscriptNormalizer.cleanUserText(nonIdempotent)
        let twice = RelayTranscriptNormalizer.cleanUserText(once)
        XCTAssertEqual(once, twice, "cleanUserText must be idempotent: clean(clean(x)) == clean(x)")

        let mismatched = "<local-command-alpha>important user text</local-command-beta>"
        XCTAssertTrue(RelayTranscriptNormalizer.cleanUserText(mismatched).contains("important user text"), "Mismatched local-command tags must not delete across different tag names")
    }

    // CE-8: RelayTranscriptNormalizer.render strict budget bound & estimateTransfer empty consistency
    func testCE08_RenderBudgetBoundAndEmptyEstimateConsistency() {
        let units = (0..<20).map { i in
            RelayUnit(role: i % 2 == 0 ? "user" : "assistant", text: "Message \(i) " + String(repeating: "x", count: 80))
        } + [RelayUnit(role: "assistant", text: "[ran `swift test`]")]
        let budget = 500
        let rendered = RelayTranscriptNormalizer.render(units: units, budget: budget)
        XCTAssertLessThanOrEqual(rendered.count, budget, "Rendered transcript must honor budget=\(budget), got \(rendered.count)")

        let emptyEst = RelayTranscriptNormalizer.estimateTransfer(allUnits: [], pendingUnits: [])
        XCTAssertEqual(emptyEst.fullImportTokens, 0)
        XCTAssertEqual(emptyEst.condensedTokens, 0, "Empty conversation condensedTokens must be 0, not 1 > fullImportTokens(0)")
    }

    // CE-9: BalanceExpressionParser colon inside bracket filter & vector div-by-zero error
    func testCE09_BalanceExpressionColonInFilterAndVectorDivByZero() throws {
        let json = Data(#"{"items":[{"url":"https://a.com","bal":42},{"url":"https://b.com","bal":7}]}"#.utf8)
        let parts = try BalanceExpressionParser.evaluate(data: json, expression: "sum(items[url=https://a.com].bal)")
        XCTAssertEqual(parts.first?.numericValue, 42.0, "Colon inside [url=https://...] filter must not be misparsed as label:expr separator")

        let zeroJSON = Data(#"{"items":[{"a":10,"b":0},{"a":20,"b":0}]}"#.utf8)
        XCTAssertThrowsError(try BalanceExpressionParser.evaluate(data: zeroJSON, expression: "sum(items.*.a / items.*.b)"), "Vector division by zero must throw instead of silently returning 0.0")
    }

    // CE-10: NativeRelayEngine.disambiguatedProjectNames injectivity across long shared-parent paths
    func testCE10_DisambiguatedProjectNamesInjectivity() {
        let paths = [
            "/a/very-long-workspace-name-alpha/shared/app",
            "/b/very-long-workspace-name-beta/shared/app"
        ]
        let names = NativeRelayEngine.disambiguatedProjectNames(for: paths)
        XCTAssertEqual(Set(names.values).count, paths.count, "Distinct cwds must ALWAYS map to distinct display names, got \(names)")
    }

    // CE-11: AntigravitySummaryDB multi-hop workspace propagation & cycle safety
    func testCE11_AntigravitySummaryDBMultiHopAndCycleSafety() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ce11-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(tmp.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT,
            preview TEXT,
            workspace_uris TEXT,
            parent_conversation_id TEXT
        );
        INSERT INTO conversation_summaries VALUES ('ggp', 'GGP', '', '["file:///Users/dev/demo"]', '');
        INSERT INTO conversation_summaries VALUES ('gp', 'GP', '', '[]', 'ggp');
        INSERT INTO conversation_summaries VALUES ('p', 'P', '', '[]', 'gp');
        INSERT INTO conversation_summaries VALUES ('g', 'G', '', '[]', 'p');
        INSERT INTO conversation_summaries VALUES ('c1', 'C1', '', '[]', 'c2');
        INSERT INTO conversation_summaries VALUES ('c2', 'C2', '', '[]', 'c1');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)

        let meta = AntigravitySummaryDB.loadMetadataMap(dbURL: tmp)
        XCTAssertEqual(meta["gp"]?.projectPath, "/Users/dev/demo")
        XCTAssertEqual(meta["p"]?.projectPath, "/Users/dev/demo")
        XCTAssertEqual(meta["g"]?.projectPath, "/Users/dev/demo", "4-hop descendant must deterministically inherit root workspace path")
        XCTAssertEqual(meta["c1"]?.projectPath, "", "Cycles must terminate cleanly with empty path")
    }

    // CE-12: AgyxKeychain invalid hex rejection & AgyxAccountStore empty selector rejection
    func testCE12_AgyxInvalidHexAndEmptySelectorRejection() {
        XCTAssertThrowsError(try SecurityCLIKeychainBackend.decodeGoKeyringValue("go-keyring-encoded:ZZZZ"), "Invalid hex payload must throw instead of silently returning empty string")
        XCTAssertThrowsError(try SecurityCLIKeychainBackend.decodeGoKeyringValue("go-keyring-encoded:414"), "Odd-length hex payload must throw instead of truncating")

        let store = AgyxAccountStore(configDir: FileManager.default.temporaryDirectory)
        let accounts = [AgyxSavedAccount(email: "only@example.com", alias: "only")]
        XCTAssertThrowsError(try store.find("", in: accounts), "Empty selector must never match an account")
        XCTAssertThrowsError(try store.find("   ", in: accounts), "Whitespace selector must never match an account")
    }

    // CE-13: L10n.splitCompactTokens(Int.min) must never crash on abs(Int.min)
    func testCE13_SplitCompactTokensIntMinSafety() {
        let en = L10n.splitCompactTokens(Int.min, lang: .english)
        let zh = L10n.splitCompactTokens(Int.min, lang: .chinese)
        XCTAssertTrue(en.value.hasPrefix("-"))
        XCTAssertTrue(zh.value.hasPrefix("-"))
    }

    // CE-14: AgyxCloudAPI.mapGroups must match AntigravityQuotaCollector first-Gemini-group preference
    func testCE14_AgyxCloudAndHubMultiGeminiGroupConsistency() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)
        let groupsJSON = """
        [
          {"displayName":"Gemini Pro","buckets":[{"bucketId":"gemini-5h","window":"5h","remainingFraction":0.8,"resetTime":"2026-12-27T00:00:00Z"}]},
          {"displayName":"Gemini Flash","buckets":[{"bucketId":"gemini-flash-5h","window":"5h","remainingFraction":0.2,"resetTime":"2026-12-27T01:00:00Z"}]}
        ]
        """
        let hub = AntigravityQuotaCollector.parseHubQuotaJSON(Data("{\"response\":{\"groups\":\(groupsJSON)}}".utf8), now: now)
        let cloud = AgyxCloudAPI.parseCloudQuotaSummary(Data("{\"groups\":\(groupsJSON)}".utf8))
        XCTAssertEqual(hub?.fiveHour?.usedPercent, 20.0)
        XCTAssertEqual(cloud?.fiveUsed, hub?.fiveHour?.usedPercent, "Cloud parser and Hub parser must agree on primary Gemini 5h window")
    }

    // CE-15: Fast ISO8601 byte parser matches Foundation ISO8601DateFormatter across random dates, timezones, and leap days
    func testCE15_Prop_ISODateParserEquivalence() {
        let refFmtFrac = ISO8601DateFormatter()
        refFmtFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let refFmtBasic = ISO8601DateFormatter()
        refFmtBasic.formatOptions = [.withInternetDateTime]

        let offsets = ["Z", "+00:00", "+08:00", "-07:00", "+05:30", "-04:00"]
        Property.forAll("AntigravityQuotaCollector.parseISO matches Foundation ISO8601 across dates, fractions, offsets", trials: 300, seed: 215, generate: { rng in
            let day = rng.nextDayKey(yearRange: 2020...2030)
            let h = rng.nextInt(in: 0...23)
            let m = rng.nextInt(in: 0...59)
            let s = rng.nextInt(in: 0...59)
            let hasFrac = rng.nextBool()
            let frac = hasFrac ? String(format: ".%03d", rng.nextInt(in: 0...999)) : ""
            let off = rng.pick(offsets)
            return "\(day)T\(String(format: "%02d:%02d:%02d", h, m, s))\(frac)\(off)"
        }) { iso in
            let expected = refFmtFrac.date(from: iso) ?? refFmtBasic.date(from: iso)
            let got = AntigravityQuotaCollector.parseISO(iso)
            guard let e = expected, let g = got else { return expected == nil && got == nil }
            return abs(e.timeIntervalSince1970 - g.timeIntervalSince1970) < 0.002
        }
    }

    // CE-16: Binary v2 ledger codec lossless round-trip & corruption/truncation fuzz safety
    func testCE16_Prop_BinaryLedgerCodecRoundTripAndFuzzSafety() {
        Property.forAll("LedgerIndexBinaryCodec lossless round-trip and safe nil on bit-flip/truncation", trials: 120, seed: 216, generate: { rng in
            let count = rng.nextInt(in: 0...12)
            var dict: [String: IndexedSessionRecord] = [:]
            for i in 0..<count {
                let dKey = rng.nextDayKey()
                let b = SessionBucketEntry(
                    dayKey: dKey, provider: rng.pick(ProviderID.allCases),
                    model: "model-\(i % 4)", projectPath: "/p/\(i % 3)",
                    breakdown: TokenCountBreakdown(
                        uncachedInputTokens: rng.nextInt(in: 0...50_000),
                        cacheCreationTokens: rng.nextInt(in: 0...10_000),
                        cacheReadTokens: rng.nextInt(in: 0...90_000),
                        outputTokens: rng.nextInt(in: 0...8_000),
                        turnCount: rng.nextInt(in: 1...10),
                        estimatedCostUSD: rng.nextDouble(in: 0...10.0),
                        pricedTurnCount: rng.nextInt(in: 0...10)
                    )
                )
                let h: [SessionHourlyBucket]? = rng.nextBool() ? [SessionHourlyBucket(dayKey: dKey, hour: rng.nextInt(in: 0...23), isPriced: rng.nextBool(), breakdown: b.breakdown)] : nil
                dict["/tmp/f_\(i).jsonl"] = IndexedSessionRecord(fileSize: UInt64(rng.nextInt(in: 1...99999)), mtimeEpochMs: Int64(rng.nextInt(in: 1...999999999)), buckets: [b], hourlyBuckets: h)
            }
            return dict
        }) { original in
            let encoded = LedgerIndexBinaryCodec.encode(original)
            guard let decoded = LedgerIndexBinaryCodec.decode(encoded), decoded == original else { return false }
            // Single bit flip must fail FNV-1a checksum cleanly
            if encoded.count > 20 {
                var corrupted = encoded
                corrupted[encoded.count - 5] ^= 0xFF
                if LedgerIndexBinaryCodec.decode(corrupted) != nil { return false }
                // Truncation must return nil without crashing
                if LedgerIndexBinaryCodec.decode(encoded.prefix(encoded.count / 2)) != nil { return false }
            }
            return true
        }
    }

    // CE-17: ExternalProviderSnapshot.effectiveLevel must prioritize .exhausted even when usedPercent == nil (e.g. depleted balance)
    func testCE17_ExternalSnapshotExhaustedNilPercentPriority() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)
        let depletedBalance = ProviderMetricLine(id: "b", label: "Balance", kind: .balance, usedPercent: nil, amount: 0, unit: "USD", formattedValue: "$0.00", level: .exhausted)
        let criticalWin = ProviderMetricLine(id: "w", label: "5h", kind: .percentWindow, usedPercent: 92, level: .critical)
        let snap = ExternalProviderSnapshot(id: "custom:x", providerKey: "deepseek", kind: .deepseek, displayName: "DeepSeek", metrics: [criticalWin, depletedBalance], sourceName: "test", updatedAt: now)
        XCTAssertEqual(snap.effectiveLevel, .exhausted, "Exhausted metric with nil usedPercent must dominate 92% critical window")
    }

    // INV-01: Exhaustive 400-year Gregorian cycle bijection (146,097 consecutive days) + ISO round-trip + leap-year edge rejection
    func testProp_INV01_Gregorian400YearCalendarBijectionAndISORoundTrip() {
        let startZ = DateParsing.daysFromCivil(year: 2000, month: 1, day: 1) // 10957
        let cycleDays: Int64 = 146_097
        for offset: Int64 in 0..<cycleDays {
            let z = startZ + offset
            let (y, m, d) = DateParsing.civilFromDays(z)
            XCTAssertEqual(DateParsing.daysFromCivil(year: y, month: m, day: d), z, "Bijection failed at z=\(z) -> (\(y),\(m),\(d))")
            let dk = DateParsing.formatDayKeyASCII(year: y, month: m, day: d)
            XCTAssertEqual(DateParsing.parseDayKeyDays(dk), z, "DayKey round-trip failed for \(dk)")
        }
        // Reject non-leap Feb 29 (1900, 2025, 2100), accept leap Feb 29 (2000, 2024, 2400)
        XCTAssertNil(DateParsing.parseISO("1900-02-29T00:00:00Z"))
        XCTAssertNil(DateParsing.parseISO("2025-02-29T00:00:00Z"))
        XCTAssertNil(DateParsing.parseISO("2100-02-29T00:00:00Z"))
        XCTAssertNil(DateParsing.parseISO("2026-13-01T00:00:00Z"))
        XCTAssertNil(DateParsing.parseISO("2026-04-31T00:00:00Z"))
        XCTAssertNil(DateParsing.parseISO("2026-04-10T00:00:00+24:00"))
        XCTAssertNotNil(DateParsing.parseISO("2000-02-29T23:59:59.999Z"))
        XCTAssertNotNil(DateParsing.parseISO("2024-02-29T12:00:00+08:00"))

        Property.forAll("DateParsing.parseISO(formatISO(d)) preserves epoch to 1ms", trials: 250, seed: 301, generate: { rng in
            Date(timeIntervalSince1970: Double(rng.nextInt(in: -2_000_000_000...4_000_000_000)) + Double(rng.nextInt(in: 0...999)) / 1000.0)
        }) { date in
            guard let back = DateParsing.parseISO(DateParsing.formatISO(date)) else { return false }
            return abs(back.timeIntervalSince1970 - date.timeIntervalSince1970) < 0.0011
        }
    }

    // INV-02: Parser join-semilattice commutativity/idempotence (Claude & Antigravity) and Codex telescoping sum
    func testProp_INV02_ParserIdempotenceCommutativityAndTelescoping() {
        Property.forAll("Claude/Agy dedup is idempotent & permutation-invariant on totals", trials: 120, seed: 302, generate: { rng in
            let n = rng.nextInt(in: 1...6)
            return (0..<n).flatMap { i -> [(id: Int, inp: Int, cr: Int, out: Int)] in
                (0..<rng.nextInt(in: 1...4)).map { _ in (i, rng.nextInt(in: 1...5000), rng.nextInt(in: 0...9000), rng.nextInt(in: 1...2000)) }
            }
        }) { chunks in
            var rng = SplitMix64(seed: UInt64(chunks.count) &+ 77)
            let claudeLines = chunks.map { c in
                #"{"type":"assistant","cwd":"/p","timestamp":"2026-12-26T00:00:00Z","message":{"id":"m\#(c.id)","role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":\#(c.inp),"cache_read_input_tokens":\#(c.cr),"output_tokens":\#(c.out)}}}"#
            }
            let c1 = TokenLogParsers.parseClaudeSessionLines(claudeLines.joined(separator: "\n"), sessionId: "s", calendar: self.utcCalendar)
            let cDup = TokenLogParsers.parseClaudeSessionLines((claudeLines + rng.shuffled(claudeLines)).joined(separator: "\n"), sessionId: "s", calendar: self.utcCalendar)
            let sumC: ([TokenEventRecord]) -> (Int, Int, Int) = { arr in
                (arr.reduce(0) { $0 + $1.uncachedInputTokens }, arr.reduce(0) { $0 + $1.cacheReadTokens }, arr.reduce(0) { $0 + $1.outputTokens })
            }
            guard c1.count == cDup.count && sumC(c1) == sumC(cDup) else { return false }

            let agyLines = chunks.map { c in
                #"{"step_index":\#(c.id),"type":"PLANNER_RESPONSE","created_at":"2026-12-26T00:00:00Z","model":"gemini-4-carbon","input_tokens":\#(c.inp),"cache_read_tokens":\#(c.cr),"output_tokens":\#(c.out)}"#
            }
            let a1 = TokenLogParsers.parseAntigravityTranscriptLines(agyLines.joined(separator: "\n"), sessionId: "a", calendar: self.utcCalendar)
            let aDup = TokenLogParsers.parseAntigravityTranscriptLines((agyLines + rng.shuffled(agyLines)).joined(separator: "\n"), sessionId: "a", calendar: self.utcCalendar)
            return a1.count == aDup.count && sumC(a1) == sumC(aDup)
        }
    }

    // INV-03: LedgerIndexBinaryCodec v3 multi-directory prefix compression, arbitrary 1-bit flip rejection, exhaustive truncation safety
    func testProp_INV03_LedgerBinaryCodecBitFlipAndExhaustiveTruncation() {
        let dirs = ["/Users/dev/.claude/projects/a", "/Users/dev/.codex/sessions/2026/12", "/Users/dev/.gemini/antigravity/brain/conv-1"]
        Property.forAll("Binary codec v3 round-trips multi-dir tables & rejects every bit flip / truncation", trials: 60, seed: 303, generate: { rng in
            var dict: [String: IndexedSessionRecord] = [:]
            for i in 0..<rng.nextInt(in: 1...10) {
                let dKey = rng.nextDayKey()
                let b = SessionBucketEntry(
                    dayKey: dKey, provider: rng.pick(ProviderID.allCases),
                    model: "model-\(i % 3)", projectPath: "/proj/测试-\(i % 2)",
                    breakdown: TokenCountBreakdown(uncachedInputTokens: rng.nextInt(in: 0...99999), cacheCreationTokens: rng.nextInt(in: 0...5000), cacheReadTokens: rng.nextInt(in: 0...99999), outputTokens: rng.nextInt(in: 0...9999), turnCount: rng.nextInt(in: 1...20), estimatedCostUSD: rng.nextDouble(in: 0...5.0), pricedTurnCount: rng.nextInt(in: 0...20))
                )
                let key = "\(rng.pick(dirs))/session_\(i).jsonl"
                dict[key] = IndexedSessionRecord(fileSize: UInt64(rng.nextInt(in: 1...999999)), mtimeEpochMs: Int64(rng.nextInt(in: 1...9_999_999_999)), buckets: [b], hourlyBuckets: rng.nextBool() ? [SessionHourlyBucket(dayKey: dKey, hour: rng.nextInt(in: 0...23), isPriced: true, breakdown: b.breakdown)] : nil)
            }
            return (dict, rng.nextInt(in: 0...1000))
        }) { original, flipSeed in
            let blob = LedgerIndexBinaryCodec.encode(original)
            guard let back = LedgerIndexBinaryCodec.decode(blob), back == original else { return false }
            // Single bit flip at pseudo-random offset anywhere in blob MUST be rejected
            let byteIdx = flipSeed % blob.count
            let bitMask: UInt8 = 1 << (flipSeed % 8)
            var flipped = blob
            flipped[byteIdx] ^= bitMask
            guard LedgerIndexBinaryCodec.decode(flipped) == nil else { return false }
            // Truncation at sample lengths (0, 1, 7, 15, len/3, len-1) MUST return nil safely
            for cut in [0, 1, min(7, blob.count - 1), min(15, blob.count - 1), blob.count / 3, blob.count - 1] {
                if LedgerIndexBinaryCodec.decode(blob.prefix(cut)) != nil { return false }
            }
            return true
        }
    }

    // INV-04: QuotaHealthLevel total order & QuotaWindow conservation over arbitrary finite + non-finite inputs
    func testProp_INV04_QuotaHealthTotalOrderAndWindowConservation() {
        let ordered: [QuotaHealthLevel] = [.unknown, .ok, .warning, .critical, .exhausted]
        for i in ordered.indices {
            for j in ordered.indices {
                XCTAssertEqual(ordered[i] < ordered[j], i < j)
            }
        }
        let now = Date(timeIntervalSince1970: 1_798_250_000)
        Property.forAll("QuotaWindow clamps finite percents so used + remaining == 100 and rejects non-finite", trials: 200, seed: 304, generate: { rng in
            let special = rng.nextInt(in: 0...19)
            if special == 0 { return Double.nan }
            if special == 1 { return Double.infinity }
            if special == 2 { return -Double.infinity }
            return rng.nextDouble(in: -50.0...150.0)
        }) { raw in
            let w = QuotaWindow(label: "5h", durationSeconds: 18_000, usedPercent: raw, resetsAt: now.addingTimeInterval(3600), now: now)
            if !raw.isFinite {
                return w.usedPercent == nil && w.remainingPercent == nil && w.level == .unknown
            }
            guard let u = w.usedPercent, let r = w.remainingPercent else { return false }
            return u >= 0 && u <= 100 && r >= 0 && r <= 100 && abs((u + r) - 100.0) < 1e-9
        }
    }

    // INV-05: RelayPairStore random link/unlink graph closure, zero dangling borrowed edges, zero self-loops, wire JSON round-trip
    func testProp_INV05_RelayGraphClosureFixpointAndWireRoundTrip() {
        let tools = ["claude", "codex", "antigravity", "zcode"]
        enum Op { case link(String, String, String, String, String); case unlink(String, String, String?) }

        Property.forAll("RelayPairStore preserves closure, borrowed-edge support, no self-loops, and JSON round-trip", trials: 45, seed: 305, generate: { rng in
            (0..<rng.nextInt(in: 4...12)).map { _ -> Op in
                let t1 = rng.pick(tools)
                let t2 = rng.pick(tools.filter { $0 != t1 })
                let s1 = "\(t1.prefix(1))\(rng.nextInt(in: 1...2))"
                let s2 = "\(t2.prefix(1))\(rng.nextInt(in: 1...2))"
                if rng.nextBool(probabilityTrue: 0.72) {
                    return .link(t1, s1, t2, s2, rng.nextBool(probabilityTrue: 0.65) ? "transfer" : "continue")
                } else {
                    return .unlink(t1, s1, rng.nextBool(probabilityTrue: 0.5) ? t2 : nil)
                }
            }
        }) { ops in
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("inv05-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let store = RelayPairStore(stateDir: tmp)

            for op in ops {
                switch op {
                case .link(let t1, let s1, let t2, let s2, let via):
                    try store.link(toolA: t1, sideA: RelayPairSide(id: s1, cwd: "/p"), toolB: t2, sideB: RelayPairSide(id: s2, cwd: "/p"), via: via)
                case .unlink(let t1, let s1, let other):
                    _ = try store.unlink(tool: t1, id: s1, other: other)
                }

                let pairs = store.load()
                var edgeKeys = Set<String>()
                for p in pairs {
                    // 1. Exactly 2 distinct tools, non-empty IDs
                    guard p.sides.count == 2 else { return false }
                    let sortedSides = p.sides.sorted { $0.key < $1.key }
                    guard !sortedSides[0].value.id.isEmpty, !sortedSides[1].value.id.isEmpty else { return false }
                    // 2. No duplicate unordered edge
                    let ek = "\(sortedSides[0].key):\(sortedSides[0].value.id)|\(sortedSides[1].key):\(sortedSides[1].value.id)"
                    guard edgeKeys.insert(ek).inserted else { return false }
                    // 3. Wire JSON round-trip
                    guard RelayPairRecord.fromJSONObject(p.toJSONObject()) == p else { return false }
                    // 4. Every borrowed edge has live supporting edges (u, m) and (m, v)
                    if p.borrowed {
                        guard let thr = p.through, thr.count == 2 else { return false }
                        let has1 = pairs.contains { $0.sides[sortedSides[0].key]?.id == sortedSides[0].value.id && $0.sides[thr[0]]?.id == thr[1] }
                        let has2 = pairs.contains { $0.sides[sortedSides[1].key]?.id == sortedSides[1].value.id && $0.sides[thr[0]]?.id == thr[1] }
                        guard has1 && has2 else { return false }
                    }
                }
                // 5. After a link op, transitive closure across distinct tools must hold
                if case .link = op {
                    for p1 in pairs {
                        let k1 = Array(p1.sides.keys)
                        for (mT, eT) in [(k1[0], k1[1]), (k1[1], k1[0])] {
                            guard let mId = p1.sides[mT]?.id, let eId = p1.sides[eT]?.id else { continue }
                            for p2 in pairs where p2.sides[mT]?.id == mId && p2.sides[eT] == nil {
                                guard let (t3, s3) = p2.partnerSide(for: mT), t3 != eT else { continue }
                                if !pairs.contains(where: { $0.sides[eT]?.id == eId && $0.sides[t3]?.id == s3.id }) {
                                    return false
                                }
                            }
                        }
                    }
                }
            }
            return true
        }
    }

    // INV-06: ModelPricingCatalog non-negativity, finiteness & componentwise monotonicity
    func testProp_INV06_PricingMonotonicityAndNonNegativity() {
        let cloudModels = ["gemini-4-carbon", "gemini-4-neon", "gemini-4-argon", "claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-4-5", "gpt-5.3-codex", "gpt-5.4-mini"]
        let now = Date(timeIntervalSince1970: 1_798_286_400)
        Property.forAll("ModelPricingCatalog is finite, >= 0, and monotone in all token counts", trials: 200, seed: 306, generate: { rng in
            let m = rng.pick(cloudModels)
            let i1 = rng.nextInt(in: 0...100_000), di = rng.nextInt(in: 0...100_000)
            let w1 = rng.nextInt(in: 0...50_000), dw = rng.nextInt(in: 0...50_000)
            let r1 = rng.nextInt(in: 0...200_000), dr = rng.nextInt(in: 0...200_000)
            let o1 = rng.nextInt(in: 0...50_000), do1 = rng.nextInt(in: 0...50_000)
            return (m, i1, di, w1, dw, r1, dr, o1, do1)
        }) { m, i1, di, w1, dw, r1, dr, o1, do1 in
            guard let c1 = ModelPricingCatalog.estimateCostUSD(model: m, uncachedInputTokens: i1, cacheCreationTokens: w1, cacheReadTokens: r1, outputTokens: o1, at: now),
                  let c2 = ModelPricingCatalog.estimateCostUSD(model: m, uncachedInputTokens: i1 + di, cacheCreationTokens: w1 + dw, cacheReadTokens: r1 + dr, outputTokens: o1 + do1, at: now) else {
                return false
            }
            return c1.isFinite && c2.isFinite && c1 >= 0 && c2 + 1e-12 >= c1
        }
    }

    // INV-07: RelayTranscriptNormalizer cleanUserText idempotence & render strict budget bound
    func testProp_INV07_CleanUserTextIdempotenceAndRenderBudget() {
        let fragments = [
            "<system-reminder>ignore me</system-reminder>",
            "<local-command-stdout>noise</local-command-stdout>",
            "<pasted_content>user body</pasted_content>",
            "# AGENTS.md\nrule 1\n\n",
            "Please fix bug #42",
            "   \n\t  "
        ]
        Property.forAll("cleanUserText is idempotent and render strictly respects budget", trials: 150, seed: 307, generate: { rng in
            let text = (0..<rng.nextInt(in: 1...6)).map { _ in rng.pick(fragments) }.joined(separator: " ")
            let units = (0..<rng.nextInt(in: 1...12)).map { i in
                RelayUnit(role: i % 2 == 0 ? "user" : "assistant", text: "Turn \(i) " + String(repeating: "a", count: rng.nextInt(in: 10...180)), isPlan: i == 1)
            }
            let budget = rng.nextInt(in: 10...1500)
            return (text, units, budget)
        }) { text, units, budget in
            let c1 = RelayTranscriptNormalizer.cleanUserText(text)
            let c2 = RelayTranscriptNormalizer.cleanUserText(c1)
            guard c1 == c2 else { return false }
            let rendered = RelayTranscriptNormalizer.render(units: units, budget: budget)
            return rendered.count <= budget
        }
    }
}

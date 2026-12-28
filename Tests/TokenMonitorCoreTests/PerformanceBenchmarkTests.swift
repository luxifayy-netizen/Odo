// INPUT: Synthetic realistic-scale fixtures (26,879 indexed sessions / 27,340 buckets, 1,000 Claude JSONL files, 50k ISO timestamps, 5MB JSONL transcript).
// OUTPUT: Reproducible wall-clock micro-benchmarks gated by ODO_BENCH=1 for apples-to-apples Before vs After speedup measurement.
// POS: Performance benchmark harness in Tests/TokenMonitorCoreTests/PerformanceBenchmarkTests.swift.

import XCTest
@testable import TokenMonitorCore

final class PerformanceBenchmarkTests: XCTestCase {
    private func measureMs(_ label: String, iterations: Int = 1, _ block: () throws -> Void) rethrows -> Double {
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            try block()
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0 / Double(max(1, iterations))
        print(String(format: "BENCH | %-42s | %9.3f ms", (label as NSString).utf8String!, elapsedMs))
        return elapsedMs
    }

    func testCoreHotPathBenchmarks() throws {
        guard ProcessInfo.processInfo.environment["ODO_BENCH"] == "1" else {
            return
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_798_286_400)

        // 1. ISO8601 parsing: 50,000 timestamps
        let timestamps = (0..<50_000).map { i in
            String(format: "2026-12-%02dT%02d:%02d:%02d.%03dZ", (i % 28) + 1, i % 24, (i / 24) % 60, i % 60, i % 1000)
        }
        _ = measureMs("parseISO_50k_timestamps", iterations: 3) {
            var acc = 0.0
            for ts in timestamps {
                acc += AntigravityQuotaCollector.parseISO(ts)?.timeIntervalSince1970 ?? 0
            }
            XCTAssertGreaterThan(acc, 0)
        }

        // 2. ModelPricingCatalog: 50,000 lookups (with date suffixes)
        let models = ["claude-sonnet-4-6-20260514", "gemini-4-carbon-high", "gpt-5.3-codex", "claude-opus-4-6-20260101", "qwen2.5:local", "models/gemini-4-neon"]
        _ = measureMs("pricingCatalog_50k_lookups", iterations: 3) {
            var acc = 0.0
            for i in 0..<50_000 {
                acc += ModelPricingCatalog.estimateCostUSD(model: models[i % models.count], uncachedInputTokens: 1000, cacheReadTokens: 5000, outputTokens: 200, at: now) ?? 0
            }
            XCTAssertGreaterThan(acc, 0)
        }

        // 3. UsageAnalyticsAggregator.buildSnapshot over 26,879 sessions (matching real ~/Library/Application Support/TokenMonitor scale!)
        var rng = SplitMix64(seed: 42)
        let dayKeys = (0..<371).map { off in
            TokenLogParsers.dayKey(for: cal.date(byAdding: .day, value: -off, to: now)!, calendar: cal)
        }
        let projects = (0..<40).map { "/Users/dev/proj_\($0)" }
        let modelNames = ["Claude Sonnet 4.6", "Gemini 4 Carbon", "Codex", "Claude Opus", "Gemini 4 Neon", "qwen2.5:local"]
        let records: [IndexedSessionRecord] = (0..<26_879).map { idx in
            let dKey = dayKeys[idx % dayKeys.count]
            let isLocal = (idx % 6 == 5)
            let b = SessionBucketEntry(
                dayKey: dKey,
                provider: ProviderID.allCases[idx % 3],
                model: modelNames[idx % modelNames.count],
                projectPath: projects[idx % projects.count],
                breakdown: TokenCountBreakdown(
                    uncachedInputTokens: rng.nextInt(in: 500...20_000),
                    cacheCreationTokens: rng.nextInt(in: 0...5_000),
                    cacheReadTokens: rng.nextInt(in: 0...80_000),
                    outputTokens: rng.nextInt(in: 100...4_000),
                    turnCount: rng.nextInt(in: 1...8),
                    estimatedCostUSD: isLocal ? 0.0 : rng.nextDouble(in: 0.01...2.5),
                    pricedTurnCount: isLocal ? 0 : 1
                )
            )
            let hourly: [SessionHourlyBucket]? = (idx % 371 == 0)
                ? [SessionHourlyBucket(dayKey: dKey, hour: idx % 12, isPriced: !isLocal, breakdown: b.breakdown)]
                : nil
            return IndexedSessionRecord(fileSize: 4096, mtimeEpochMs: Int64(now.timeIntervalSince1970 * 1000) - Int64((idx % 371) * 86_400_000), buckets: [b], hourlyBuckets: hourly)
        }
        _ = measureMs("analytics_buildSnapshot_26879_sessions", iterations: 3) {
            let snap = UsageAnalyticsAggregator.buildSnapshot(from: records, scannedSessionCount: records.count, now: now, calendar: cal)
            XCTAssertEqual(snap.skylineDays.count, 371)
        }

        // 4. Ledger Index persistence load (real 14MB index if present, else synthetic 26,879-session index)
        let realIndexURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TokenMonitor/token-ledger-index-v1.json")
        if let realData = try? Data(contentsOf: realIndexURL) {
            struct Wrapper: Decodable { let schemaVersion: Int; let files: [String: IndexedSessionRecord] }
            let decoded = try JSONDecoder().decode(Wrapper.self, from: realData)
            let binV2 = LedgerIndexBinaryCodec.encode(decoded.files)
            print(String(format: "SIZE  | ledger_index v1 JSON = %.2f MB -> v2 Binary = %.2f MB (%.1fx smaller)",
                         Double(realData.count) / 1e6, Double(binV2.count) / 1e6, Double(realData.count) / Double(max(1, binV2.count))))
            _ = try measureMs("ledger_index_v1_json_decode_14MB", iterations: 2) {
                let dec = try JSONDecoder().decode(Wrapper.self, from: realData)
                XCTAssertGreaterThan(dec.files.count, 1000)
            }
            _ = measureMs("ledger_index_v2_binary_decode_same_data", iterations: 5) {
                let dec = LedgerIndexBinaryCodec.decode(binV2)
                XCTAssertEqual(dec?.count, decoded.files.count)
            }
        }

        // 5. ClaudeQuotaCollector.scanRecentLimitHit over 300 realistic Claude JSONL files (~50KB each = 15 MB)
        let tmpClaude = FileManager.default.temporaryDirectory.appendingPathComponent("odo-bench-claude-\(UUID().uuidString)", isDirectory: true)
        let projDir = tmpClaude.appendingPathComponent("projects/-Users-pin-bench", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpClaude) }

        let fillerLine = #"{"type":"assistant","timestamp":"2026-12-26T11:50:00Z","isApiErrorMessage":false,"message":{"role":"assistant","content":[{"type":"text","text":"\#(String(repeating: "hello world ", count: 80))"}]}}"#
        let filePayload = Data((Array(repeating: fillerLine, count: 40).joined(separator: "\n") + "\n").utf8)
        for i in 0..<300 {
            let fURL = projDir.appendingPathComponent("sess-\(i).jsonl")
            try filePayload.write(to: fURL)
            let mtime = now.addingTimeInterval(Double(-i * 600))
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: fURL.path)
        }
        _ = measureMs("claude_scanRecentLimitHit_300_files_15MB", iterations: 3) {
            let res = ClaudeQuotaCollector.scanRecentLimitHit(claudeHome: tmpClaude, now: now)
            XCTAssertNil(res)
        }

        // 6. TokenLogParsers.parseClaudeSessionData on a 10,000-line JSONL (~5 MB)
        var claudeLines: [String] = []
        claudeLines.reserveCapacity(10_000)
        for i in 0..<10_000 {
            claudeLines.append(#"{"type":"assistant","cwd":"/Users/dev/demo","timestamp":"2026-12-26T10:15:30.123Z","message":{"id":"m_\#(i / 2)","role":"assistant","model":"claude-sonnet-4-6-20260514","content":[{"type":"text","text":"\#(String(repeating: "x", count: 250))"}],"usage":{"input_tokens":1200,"cache_creation_input_tokens":500,"cache_read_input_tokens":15000,"output_tokens":\#(100 + (i % 2) * 50)}}}"#)
        }
        let claudeBlob = Data(claudeLines.joined(separator: "\n").utf8)
        _ = measureMs("parseClaudeSessionData_10k_lines_5MB", iterations: 3) {
            let evs = TokenLogParsers.parseClaudeSessionData(claudeBlob, sessionId: "b", calendar: cal)
            XCTAssertEqual(evs.count, 5_000)
        }
    }
}

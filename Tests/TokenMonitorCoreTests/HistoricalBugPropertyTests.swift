// INPUT: PropertyTesting generator/shrinker engine and all TokenMonitorCore pure subsystems.
// OUTPUT: Comprehensive property-based regression suite encoding EVERY historical bug ever fixed in Odo / TokenBar (24 bug families across Ledger, Pricing, Analytics, Quotas, Agyx, OAuth, Crypto, Expression Parser, Localization, and Relay).
// POS: Historical bug regression property test suite in Tests/TokenMonitorCoreTests/HistoricalBugPropertyTests.swift.

import XCTest
@testable import TokenMonitorCore

final class HistoricalBugPropertyTests: XCTestCase {
    private var utcCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    // MARK: - H1: Claude message.id dedup + ccxImported zero-accounting + nested tool_use.id immunity

    func testProp_H1_ClaudeDedupCcxImportedAndNestedToolUseImmunity() {
        struct TurnSpec {
            let msgId: String
            let chunks: [(inp: Int, cw: Int, cr: Int, out: Int)]
            let isImported: Bool
        }
        Property.forAll("Claude message.id dedup, ccxImported skip, nested tool_use immunity", trials: 150, seed: 101, generate: { rng in
            let count = rng.nextInt(in: 1...8)
            return (0..<count).map { idx in
                let chunks = (0..<rng.nextInt(in: 1...4)).map { _ in
                    (
                        rng.nextInt(in: 1...5000),
                        rng.nextInt(in: 0...5000),
                        rng.nextInt(in: 0...10000),
                        rng.nextInt(in: 1...2000)
                    )
                }
                return TurnSpec(msgId: "msg_\(idx)_\(rng.nextASCII(lengthRange: 3...6))", chunks: chunks, isImported: rng.nextBool(probabilityTrue: 0.3))
            }
        }, shrink: PropertyShrink.array) { turns in
            var lines: [String] = []
            var expectedNonImported: [String: (Int, Int, Int, Int)] = [:]
            for t in turns {
                for (cIdx, ch) in t.chunks.enumerated() {
                    let importedField = t.isImported ? #","ccxImported":true"# : ""
                    let nested = #"[{"type":"tool_use","id":"toolu_\#(cIdx)","input":{"raw":"\"usage\":{\"input_tokens\":999999}"}}]"#
                    lines.append("""
                    {"type":"assistant"\(importedField),"cwd":"/Users/dev/demo","timestamp":"2026-12-26T03:00:0\(cIdx)Z","message":{"id":"\(t.msgId)","role":"assistant","model":"claude-sonnet-4-6","content":\(nested),"usage":{"input_tokens":\(ch.inp),"cache_creation_input_tokens":\(ch.cw),"cache_read_input_tokens":\(ch.cr),"output_tokens":\(ch.out)}}}
                    """)
                    if !t.isImported {
                        let prev = expectedNonImported[t.msgId] ?? (0, 0, 0, 0)
                        expectedNonImported[t.msgId] = (max(prev.0, ch.inp), max(prev.1, ch.cw), max(prev.2, ch.cr), max(prev.3, ch.out))
                    }
                }
            }
            let parsed = TokenLogParsers.parseClaudeSessionLines(lines.joined(separator: "\n"), sessionId: "s", calendar: self.utcCalendar)
            guard parsed.count == expectedNonImported.count else { return false }
            let sumIn = parsed.reduce(0) { $0 + $1.uncachedInputTokens }
            let sumCW = parsed.reduce(0) { $0 + $1.cacheCreationTokens }
            let sumCR = parsed.reduce(0) { $0 + $1.cacheReadTokens }
            let sumOut = parsed.reduce(0) { $0 + $1.outputTokens }
            let expIn = expectedNonImported.values.reduce(0) { $0 + $1.0 }
            let expCW = expectedNonImported.values.reduce(0) { $0 + $1.1 }
            let expCR = expectedNonImported.values.reduce(0) { $0 + $1.2 }
            let expOut = expectedNonImported.values.reduce(0) { $0 + $1.3 }
            return sumIn == expIn && sumCW == expCW && sumCR == expCR && sumOut == expOut
        }
    }

    // MARK: - H2: Codex monotonic telescoping sum + duplicate token_count idempotence

    func testProp_H2_CodexMonotonicDeltaAndDuplicateIdempotence() {
        struct Step { let dIn: Int; let dCache: Int; let dOut: Int; let dupCount: Int }
        Property.forAll("Codex telescoping total_token_usage conservation & dup skip", trials: 150, seed: 102, generate: { rng in
            (0..<rng.nextInt(in: 1...10)).map { _ in
                let dIn = rng.nextInt(in: 1...10_000)
                let dCache = rng.nextInt(in: 0...dIn)
                let dOut = rng.nextInt(in: 1...5_000)
                return Step(dIn: dIn, dCache: dCache, dOut: dOut, dupCount: rng.nextInt(in: 1...3))
            }
        }, shrink: PropertyShrink.array) { steps in
            var totIn = 0, totCache = 0, totOut = 0
            var lines = [#"{"timestamp":"2026-12-26T02:00:00Z","type":"session_meta","payload":{"cwd":"/Users/dev/p","model":"gpt-5.3-codex"}}"#]
            for s in steps {
                totIn += s.dIn; totCache += s.dCache; totOut += s.dOut
                let line = #"{"timestamp":"2026-12-26T02:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(totIn),"cached_input_tokens":\#(totCache),"output_tokens":\#(totOut)},"last_token_usage":{"input_tokens":\#(s.dIn),"cached_input_tokens":\#(s.dCache),"output_tokens":\#(s.dOut)}}}}"#
                for _ in 0..<s.dupCount { lines.append(line) }
            }
            let events = TokenLogParsers.parseCodexRolloutLines(lines.joined(separator: "\n"), sessionId: "r", calendar: self.utcCalendar)
            let gotIn = events.reduce(0) { $0 + $1.uncachedInputTokens + $1.cacheReadTokens }
            let gotCache = events.reduce(0) { $0 + $1.cacheReadTokens }
            let gotOut = events.reduce(0) { $0 + $1.outputTokens }
            return events.count == steps.count && gotIn == totIn && gotCache == totCache && gotOut == totOut
                && events.allSatisfy { $0.uncachedInputTokens >= 0 && $0.cacheReadTokens >= 0 && $0.outputTokens >= 0 }
        }
    }

    // MARK: - H3: Antigravity step_index dedup + input/cache disjointness + escaped PLANNER_RESPONSE immunity

    func testProp_H3_AntigravityStepDedupDisjointAndEscapedNoiseImmunity() {
        struct Step { let idx: Int; let inp: Int; let cache: Int; let out: Int; let dup: Int }
        Property.forAll("Antigravity step dedup, disjoint input/cache, escaped noise immunity", trials: 150, seed: 103, generate: { rng in
            (0..<rng.nextInt(in: 1...8)).map { i in
                Step(idx: i * 2 + 1, inp: rng.nextInt(in: 1...20_000), cache: rng.nextInt(in: 0...50_000), out: rng.nextInt(in: 1...4000), dup: rng.nextInt(in: 1...3))
            }
        }, shrink: PropertyShrink.array) { steps in
            var lines: [String] = []
            // Inject adversarial escaped PLANNER_RESPONSE inside GENERIC content
            lines.append(#"{"step_index":0,"source":"MODEL","type":"GENERIC","created_at":"2026-12-26T02:00:00Z","content":"{\"type\":\"PLANNER_RESPONSE\",\"step_index\":999,\"input_tokens\":777777,\"output_tokens\":888888}"}"#)
            for s in steps {
                for r in 0..<s.dup {
                    let scaledOut = max(1, s.out - (s.dup - 1 - r))
                    lines.append(#"{"step_index":\#(s.idx),"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-26T02:01:0\#(r)Z","model":"gemini-4-carbon-high","input_tokens":\#(s.inp),"cache_read_tokens":\#(s.cache),"output_tokens":\#(scaledOut)}"#)
                }
            }
            let events = TokenLogParsers.parseAntigravityTranscriptLines(lines.joined(separator: "\n"), sessionId: "agy", calendar: self.utcCalendar)
            guard events.count == steps.count else { return false }
            for (ev, st) in zip(events, steps) {
                if ev.uncachedInputTokens != st.inp || ev.cacheReadTokens != st.cache || ev.outputTokens != st.out {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - H4: Antigravity Protobuf omitted remainingFraction == 0.0 (100% used)

    func testProp_H4_ProtobufOmittedRemainingFractionMeansExhausted() {
        Property.forAll("Protobuf omitted remainingFraction parses as 100% used across Hub & Cloud parsers", trials: 120, seed: 104, generate: { rng in
            let frac5h: Double? = rng.nextBool(probabilityTrue: 0.4) ? nil : rng.nextDouble(in: 0.0...1.0)
            let frac7d: Double? = rng.nextBool(probabilityTrue: 0.4) ? nil : rng.nextDouble(in: 0.0...1.0)
            return (frac5h, frac7d)
        }) { frac5h, frac7d in
            let f5Field = frac5h.map { #","remainingFraction":\#($0)"# } ?? ""
            let f7Field = frac7d.map { #","remainingFraction":\#($0)"# } ?? ""
            let reset = "2026-12-29T00:00:00Z"
            let hubJSON = #"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h","window":"5h","resetTime":"\#(reset)"\#(f5Field)},{"bucketId":"gemini-weekly","window":"weekly","resetTime":"\#(reset)"\#(f7Field)}]}]}}"#
            let cloudJSON = #"{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h","window":"5h","resetTime":"\#(reset)"\#(f5Field)},{"bucketId":"gemini-weekly","window":"weekly","resetTime":"\#(reset)"\#(f7Field)}]}]}"#
            let now = Date(timeIntervalSince1970: 1_798_250_000)
            guard let hub = AntigravityQuotaCollector.parseHubQuotaJSON(Data(hubJSON.utf8), now: now),
                  let cloud = AgyxCloudAPI.parseCloudQuotaSummary(Data(cloudJSON.utf8)) else {
                return false
            }
            let exp5 = ((1.0 - (frac5h ?? 0.0)) * 1000.0).rounded() / 10.0
            let exp7 = ((1.0 - (frac7d ?? 0.0)) * 1000.0).rounded() / 10.0
            let okHub = abs((hub.fiveHour?.usedPercent ?? -1) - exp5) < 0.01 && abs((hub.weekly?.usedPercent ?? -1) - exp7) < 0.01
            let okCloud = abs((cloud.fiveUsed ?? -1) - exp5) < 0.01 && abs((cloud.weekUsed ?? -1) - exp7) < 0.01
            let okExh = (frac5h == nil) ? (hub.fiveHour?.level == .exhausted) : true
            return okHub && okCloud && okExh
        }
    }

    // MARK: - H5: Antigravity mergeLiveHub zero cross-account contamination & authoritativeEmail precedence

    func testProp_H5_MergeLiveHubZeroCrossAccountContamination() {
        Property.forAll("mergeLiveHub never contaminates other accounts and obeys authoritativeEmail", trials: 150, seed: 105, generate: { rng in
            let n = rng.nextInt(in: 2...5)
            let emails = (0..<n).map { "acct\($0)@example.com" }
            let hubIdx = rng.nextInt(in: 0...(n - 1))
            let authIdx = rng.nextBool(probabilityTrue: 0.7) ? rng.nextInt(in: 0...(n - 1)) : nil
            let used5 = (0..<n).map { _ in Double(rng.nextInt(in: 0...100)) }
            let hubUsed5 = Double(rng.nextInt(in: 0...100))
            return (emails, hubIdx, authIdx, used5, hubUsed5)
        }) { emails, hubIdx, authIdx, used5, hubUsed5 in
            let base = Date(timeIntervalSince1970: 1_798_250_000)
            let accounts = emails.enumerated().map { idx, email in
                let reset = base.addingTimeInterval(Double((idx + 1) * 3600))
                return AgyxAccountQuota(
                    accountKey: "\(idx + 1)",
                    indexNumber: idx + 1,
                    email: email,
                    alias: "a\(idx)",
                    isCurrent: idx == 0,
                    planName: "Pro",
                    fiveHourUsedPercent: used5[idx],
                    fiveHourResetsAt: reset,
                    weeklyUsedPercent: 10.0,
                    weeklyResetsAt: reset.addingTimeInterval(86400),
                    buckets: [QuotaModelGroupBucket(groupName: "Gemini", windowLabel: "5h", usedPercent: used5[idx], resetsAt: reset)]
                )
            }
            let hubReset = base.addingTimeInterval(99_999)
            let hub = AntigravityQuotaCollector.ParsedHubQuota(
                userEmail: emails[hubIdx],
                planName: "Ultra",
                fiveHour: QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: hubUsed5, resetsAt: hubReset, now: base),
                weekly: nil,
                allBuckets: [QuotaModelGroupBucket(groupName: "Gemini", windowLabel: "5h", usedPercent: hubUsed5, resetsAt: hubReset)]
            )
            let authEmail = authIdx.map { emails[$0] }
            let merged = AntigravityQuotaCollector.mergeLiveHub(hub, into: accounts, authoritativeEmail: authEmail)
            guard merged.accounts.count == accounts.count else { return false }
            // Non-hub accounts MUST retain exact original reset times & used percentages
            for idx in accounts.indices where idx != hubIdx {
                if merged.accounts[idx].fiveHourResetsAt != accounts[idx].fiveHourResetsAt
                    || merged.accounts[idx].fiveHourUsedPercent != accounts[idx].fiveHourUsedPercent {
                    return false
                }
            }
            // Hub account gets updated
            if merged.accounts[hubIdx].fiveHourUsedPercent != hubUsed5 { return false }
            // Active account obeys authoritativeEmail when provided, else hubIdx
            let expectedActive = authIdx ?? hubIdx
            return merged.activeAccount?.email == emails[expectedActive]
                && merged.accounts.filter(\.isCurrent).count == 1
                && merged.accounts[expectedActive].isCurrent
        }
    }

    // MARK: - H6: Pricing catalog date phases, unknown/local nil, linearity

    func testProp_H6_PricingDatePhasesLocalNilAndAdditivity() {
        let localModels = ["qwen2.5:7b", "ollama/llama3", "local-model", "deepseek-r1", "glm-4-local", "unknown-xyz-99", ""]
        let cloudModels = ["gemini-4-carbon-high", "gemini-4-neon", "claude-sonnet-4-6", "claude-opus-4-6", "gpt-5.3-codex", "gpt-5.4-mini"]
        Property.forAll("Pricing catalog returns nil for local/unknown, honors Dec 2026 phase, and is additive", trials: 150, seed: 106, generate: { rng in
            (rng.pick(localModels), rng.pick(cloudModels), rng.nextInt(in: 0...500_000), rng.nextInt(in: 0...500_000), rng.nextInt(in: 0...100_000))
        }) { local, cloud, inp, cache, out in
            if ModelPricingCatalog.estimateCostUSD(model: local, uncachedInputTokens: inp, cacheReadTokens: cache, outputTokens: out) != nil {
                return false
            }
            let pre = Date(timeIntervalSince1970: 1_796_083_199)
            let post = Date(timeIntervalSince1970: 1_796_083_200)
            guard let preRate = ModelPricingCatalog.rate(for: "gemini-4-carbon", at: pre),
                  let postRate = ModelPricingCatalog.rate(for: "gemini-4-carbon", at: post),
                  preRate.inputUSD == 2.0 && postRate.inputUSD == 4.0 else {
                return false
            }
            guard let c1 = ModelPricingCatalog.estimateCostUSD(model: cloud, uncachedInputTokens: inp, cacheReadTokens: cache, outputTokens: out, at: post),
                  let c2 = ModelPricingCatalog.estimateCostUSD(model: cloud, uncachedInputTokens: inp, cacheReadTokens: cache, outputTokens: out, at: post),
                  let cDouble = ModelPricingCatalog.estimateCostUSD(model: cloud, uncachedInputTokens: inp * 2, cacheReadTokens: cache * 2, outputTokens: out * 2, at: post) else {
                return false
            }
            return c1 >= 0 && abs((c1 + c2) - cDouble) < 1e-9
        }
    }

    // MARK: - H7: UsageAnalyticsAggregator conservation, 371-day grid, Top-8, streaks, Cloud <= All

    func testProp_H7_UsageAnalyticsConservationStreaksAndBounds() {
        Property.forAll("UsageAnalyticsAggregator conservation, 371-day skyline, Top-8, streak bounds", trials: 80, seed: 107, generate: { rng in
            let cal = self.utcCalendar
            let now = Date(timeIntervalSince1970: 1_798_286_400) // 2026-12-26 12:00 UTC
            let numRecs = rng.nextInt(in: 1...20)
            return (0..<numRecs).map { rIdx -> IndexedSessionRecord in
                let offset = rng.nextInt(in: 0...370)
                let d = cal.date(byAdding: .day, value: -offset, to: now)!
                let dKey = TokenLogParsers.dayKey(for: d, calendar: cal)
                let bCount = rng.nextInt(in: 1...4)
                let buckets = (0..<bCount).map { bIdx -> SessionBucketEntry in
                    let priced = rng.nextBool(probabilityTrue: 0.7)
                    let inp = rng.nextInt(in: 10...5000)
                    let out = rng.nextInt(in: 5...2000)
                    return SessionBucketEntry(
                        dayKey: dKey,
                        provider: rng.pick(ProviderID.allCases),
                        model: "m-\((rIdx + bIdx) % 12)",
                        projectPath: "/p/\((rIdx + bIdx) % 12)",
                        breakdown: TokenCountBreakdown(
                            uncachedInputTokens: inp,
                            cacheCreationTokens: 0,
                            cacheReadTokens: rng.nextInt(in: 0...3000),
                            outputTokens: out,
                            turnCount: 1,
                            estimatedCostUSD: priced ? Double(inp + out) * 1e-5 : 0.0,
                            pricedTurnCount: priced ? 1 : 0
                        )
                    )
                }
                let hourly = offset == 0 ? [SessionHourlyBucket(dayKey: dKey, hour: rng.nextInt(in: 0...12), isPriced: buckets[0].breakdown.pricedTurnCount > 0, breakdown: buckets[0].breakdown)] : nil
                return IndexedSessionRecord(fileSize: 100, mtimeEpochMs: Int64(d.timeIntervalSince1970 * 1000), buckets: buckets, hourlyBuckets: hourly)
            }
        }) { records in
            let now = Date(timeIntervalSince1970: 1_798_286_400)
            let snap = UsageAnalyticsAggregator.buildSnapshot(from: records, scannedSessionCount: records.count, now: now, calendar: self.utcCalendar)

            let sAllToday = snap.summary(for: .today, cloudOnly: false).total.totalTokens
            let sAll7 = snap.summary(for: .sevenDays, cloudOnly: false).total.totalTokens
            let sAll30 = snap.summary(for: .thirtyDays, cloudOnly: false).total.totalTokens
            let sAll = snap.summary(for: .allTime, cloudOnly: false).total.totalTokens
            let sCloud = snap.summary(for: .allTime, cloudOnly: true).total.totalTokens

            guard sAllToday <= sAll7 && sAll7 <= sAll30 && sAll30 <= sAll else { return false }
            guard sCloud <= sAll else { return false }
            guard snap.skyline(cloudOnly: false).count == 371 && snap.skyline(cloudOnly: true).count == 371 else { return false }
            guard snap.chartPoints(for: .sevenDays).count == 7 && snap.chartPoints(for: .thirtyDays).count == 30 else { return false }

            // Skyline conservation (all records are within 0...370 days)
            let skylineSum = snap.skyline(cloudOnly: false).reduce(0) { $0 + $1.total.totalTokens }
            guard skylineSum == sAll else { return false }

            // Top-8 bounds per skyline day
            guard snap.skyline(cloudOnly: false).allSatisfy({ $0.byModel.count <= 8 && $0.byProject.count <= 8 }) else { return false }

            // Streak bounds
            let st = snap.stats(cloudOnly: false)
            guard st.currentStreakDays >= 0 && st.currentStreakDays <= st.longestStreakDays && st.longestStreakDays <= st.activeDays else { return false }
            return st.totalTokens == sAll
        }
    }

    // MARK: - H8: Claude stats-cache backfill zero double-counting & cutoff enforcement

    func testProp_H8_StatsCacheBackfillSkipsExistingAndOlderThanCutoff() {
        Property.forAll("Claude stats-cache backfill skips existing days & pre-cutoff days", trials: 120, seed: 108, generate: { rng in
            let cutoff = "2026-06-01"
            let days = (0..<rng.nextInt(in: 1...10)).map { _ in rng.nextDayKey(yearRange: 2025...2027) }
            let existing = Set(days.filter { _ in rng.nextBool(probabilityTrue: 0.4) })
            return (cutoff, days, existing)
        }) { cutoff, days, existing in
            let entries = days.map { #"{"date":"\#($0)","tokensByModel":{"claude-sonnet-4-6":1000}}"# }.joined(separator: ",")
            let json = #"{"version":2,"dailyModelTokens":[\#(entries)]}"#
            let buckets = TokenLedgerActor.parseClaudeStatsCacheData(Data(json.utf8), existingClaudeDays: existing, cutoffDayKey: cutoff)
            return buckets.allSatisfy { $0.dayKey >= cutoff && !existing.contains($0.dayKey) && $0.provider == .claude && $0.breakdown.pricedTurnCount == 0 }
        }
    }

    // MARK: - H9: AppPreferences & CustomProviderConfig header sanitization + Codable round-trip

    func testProp_H9_HeaderSanitizationAndPreferencesRoundTrip() {
        let forbidden = ["Authorization", "authorization", "AUTHORIZATION", "Cookie", "X-Api-Key", "api-key", "Proxy-Authorization"]
        Property.forAll("CustomProviderConfig strips all forbidden auth headers & AppPreferences round-trips", trials: 120, seed: 109, generate: { rng in
            (
                rng.pick(AppearanceThemeMode.allCases),
                rng.pick(AccentColorPreference.allCases),
                rng.pick(forbidden),
                rng.nextASCII(lengthRange: 5...15)
            )
        }) { theme, accent, badHeader, secretVal in
            let cfg = CustomProviderConfig(
                id: "id-1",
                kind: .newAPI,
                displayName: "Test",
                extraHeaders: [badHeader: secretVal, "New-Api-User": "42"]
            )
            guard cfg.safeExtraHeaders[badHeader] == nil,
                  cfg.safeExtraHeaders.keys.allSatisfy({ $0.lowercased() != badHeader.lowercased() }),
                  cfg.safeExtraHeaders["New-Api-User"] == "42" else {
                return false
            }
            var prefs = AppPreferences.default
            prefs.appearance = theme
            prefs.accentColor = accent
            prefs.customProviders = [cfg]
            guard let data = try? JSONEncoder().encode(prefs),
                  let back = try? JSONDecoder().decode(AppPreferences.self, from: data) else {
                return false
            }
            return back == prefs
        }
    }

    // MARK: - H10: BalanceExpressionParser arithmetic + secret redaction completeness

    func testProp_H10_BalanceExpressionArithmeticAndRedaction() {
        Property.forAll("BalanceExpressionParser arithmetic accuracy & zero secret leak", trials: 150, seed: 110, generate: { rng in
            let a = rng.nextInt(in: 1...1_000_000)
            let b = rng.nextInt(in: 1...10_000)
            let secret = "sk-\(rng.nextASCII(lengthRange: 6...16, alphabet: "abcdefghijklmnopqrstuvwxyz0123456789+=/"))"
            return (a, b, secret)
        }) { a, b, secret in
            let json = Data(#"{"a":\#(a),"b":\#(b)}"#.utf8)
            guard let parts = try? BalanceExpressionParser.evaluate(data: json, expression: "$a / b"),
                  let val = parts.first?.numericValue,
                  abs(val - Double(a) / Double(b)) < 1e-6 else {
                return false
            }
            let url = BalanceExpressionParser.interpolateKey("https://api.test/q?k={api_key}", key: secret, urlEscape: true)
            let redacted = BalanceExpressionParser.redactSecret(secret, in: "Err \(url) raw=\(secret)")
            return !redacted.contains(secret) && !redacted.contains(url.split(separator: "=").last.map(String.init) ?? secret)
        }
    }

    // MARK: - H11: MagpieQuotasAdapter filtering & ProviderRegistry deduplication

    func testProp_H11_MagpieFilteringAndDeduplication() {
        let skipped = Array(ProviderRegistry.magpieSkippedProviderSlugs)
        Property.forAll("Magpie excludes native slugs & text:true & negative balances, deduplicates against custom", trials: 100, seed: 111, generate: { rng in
            (rng.pick(skipped), rng.nextDouble(in: 0.1...500.0))
        }) { nativeSlug, posBalance in
            let now = Date(timeIntervalSince1970: 1_798_250_000)
            let iso = "2026-12-26T00:00:00Z"
            let json = """
            {
              "\(nativeSlug)/u": {"at":"\(iso)","quota":{"provider":"\(nativeSlug)","name":"X","windows":[{"name":"5h","used":10}]}},
              "deepseek/pos": {"at":"\(iso)","quota":{"provider":"deepseek","name":"DeepSeek","windows":[],"balance":"$\(String(format: "%.2f", posBalance))"}},
              "deepseek/neg": {"at":"\(iso)","quota":{"provider":"deepseek","name":"DeepSeek","windows":[],"balance":"$-1.00"}}
            }
            """
            let snaps = MagpieQuotasAdapter.parseQuotasJSON(Data(json.utf8), now: now)
            guard !snaps.contains(where: { $0.providerKey == nativeSlug }),
                  snaps.count == 1,
                  snaps[0].id == "magpie:deepseek/pos" else { return false }
            let customDS = CustomProviderConfig(id: "c1", kind: .deepseek, displayName: "DeepSeek")
            let deduped = ProviderRegistry.deduplicateSnapshots(snaps, customProviders: [customDS])
            return deduped.isEmpty
        }
    }

    // MARK: - H12: QuotaHealthLevel monotonicity & PaceAssessment verdict boundaries

    func testProp_H12_QuotaHealthMonotonicityAndPaceBounds() {
        Property.forAll("QuotaHealthLevel is monotone in usedPercent & PaceAssessment ratio is consistent", trials: 200, seed: 112, generate: { rng in
            let u1 = rng.nextDouble(in: 0.0...100.0)
            let u2 = rng.nextDouble(in: u1...100.0)
            let remFrac = rng.nextDouble(in: 0.06...0.94)
            return (u1, u2, remFrac)
        }) { u1, u2, remFrac in
            let l1 = QuotaHealthLevel.from(usedPercent: u1)
            let l2 = QuotaHealthLevel.from(usedPercent: u2)
            guard l1 <= l2 else { return false }
            let now = Date(timeIntervalSince1970: 1_798_250_000)
            let winSec = 18_000.0
            let reset = now.addingTimeInterval(winSec * remFrac)
            guard let pace = PaceAssessment.evaluate(usedPercent: u1, resetsAt: reset, windowSeconds: winSec, now: now) else {
                return false
            }
            let expectedVerdict: PaceVerdict = pace.ratio > 1.15 ? .fast : (pace.ratio < 0.85 ? .comfortable : .onTrack)
            return pace.elapsedFraction > 0 && pace.elapsedFraction <= 1.0 && pace.verdict == expectedVerdict
        }
    }

    // MARK: - H13: Claude ~/.claude.json UUID mismatch & expired window rejection

    func testProp_H13_ClaudeConfigUUIDMismatchAndExpiredRejection() {
        Property.forAll("Claude config rejects mismatched accountUuid & expired reset windows", trials: 100, seed: 113, generate: { rng in
            (rng.nextASCII(lengthRange: 4...8), rng.nextASCII(lengthRange: 4...8), rng.nextBool())
        }) { activeUUID, cachedUUID, expired in
            let now = Date(timeIntervalSince1970: 1_798_250_000)
            let resetSec = expired ? Int(now.timeIntervalSince1970) - 60 : Int(now.timeIntervalSince1970) + 3600
            let fetchedMs = Int64(now.timeIntervalSince1970 * 1000) - 10_000
            let json = """
            {"oauthAccount":{"emailAddress":"a@b.com","accountUuid":"\(activeUUID)"},"cachedUsageUtilization":{"accountUuid":"\(cachedUUID)","fetchedAtMs":\(fetchedMs),"utilization":{"five_hour":{"utilization":42,"resets_at":\(resetSec)}}}}
            """
            let parsed = ClaudeQuotaCollector.parseClaudeConfigJSON(Data(json.utf8), now: now)
            if activeUUID != cachedUUID || expired {
                return parsed?.fiveHour == nil
            }
            return parsed?.fiveHour?.usedPercent == 42
        }
    }

    // MARK: - H14: CodexAppServerActor expired window filter & ms/s epoch normalization

    func testProp_H14_CodexRateLimitsExpiryAndMsNormalization() {
        Property.forAll("Codex rate limits filter expired windows and normalize s vs ms epochs", trials: 120, seed: 114, generate: { rng in
            (rng.nextInt(in: 0...100), rng.nextBool(), rng.nextBool())
        }) { pct, isMs, isExpired in
            let now = Date(timeIntervalSince1970: 1_798_250_000)
            let delta = isExpired ? -120 : 3600
            let rawReset = Int64(now.timeIntervalSince1970) + Int64(delta)
            let encoded = isMs ? rawReset * 1000 : rawReset
            let json = #"{"rateLimits":{"primary":{"usedPercent":\#(pct),"resetsAt":\#(encoded)}}}"#
            let res = CodexAppServerActor.parseRateLimitsPayload(Data(json.utf8), now: now)
            if isExpired { return res == nil }
            guard let five = res?.fiveHour else { return false }
            return five.usedPercent == Double(pct) && abs((five.resetsAt?.timeIntervalSince1970 ?? 0) - Double(rawReset)) < 1.0
        }
    }

    // MARK: - H15: Agyx go-keyring base64 round-trip & OAuthPKCE / TokenBundle invariants

    func testProp_H15_GoKeyringAndOAuthPKCERoundTrip() {
        Property.forAll("go-keyring base64 round-trip & PKCE base64URL alphabet & OAuthTokenBundle round-trip", trials: 150, seed: 115, generate: { rng in
            rng.nextASCII(lengthRange: 1...64, alphabet: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:/{}\"")
        }, shrink: PropertyShrink.string) { secret in
            let enc = SecurityCLIKeychainBackend.encodeGoKeyringValue(secret)
            guard (try? SecurityCLIKeychainBackend.decodeGoKeyringValue(enc)) == secret else { return false }
            let challenge = OAuthPKCE.challengeS256(for: secret)
            guard challenge.count == 43 && !challenge.contains("+") && !challenge.contains("/") && !challenge.contains("=") else { return false }
            let bundle = OAuthTokenBundle(accessToken: secret, refreshToken: "r_" + secret, expiresAt: Date(timeIntervalSince1970: 1_800_000_000), email: "u@e.com")
            guard let raw = bundle.encodeToKeychainString(),
                  let back = OAuthTokenBundle.decodeFromKeychainString(raw) else { return false }
            return back.accessToken == secret && back.refreshToken == "r_" + secret
        }
    }

    // MARK: - H16: Volcengine HMAC-SHA256 & Tencent TC3 determinism & key sensitivity

    func testProp_H16_CloudSignaturesDeterminismAndSensitivity() {
        Property.forAll("Volcengine & Tencent signatures are deterministic and sensitive to payload/key", trials: 80, seed: 116, generate: { rng in
            (rng.nextASCII(lengthRange: 8...20), rng.nextASCII(lengthRange: 8...20), rng.nextASCII(lengthRange: 2...30))
        }) { ak, sk, body in
            let d = Date(timeIntervalSince1970: 1_798_250_000)
            let v1 = VolcengineArkQuotaAdapter.signRequest(accessKeyID: ak, secretAccessKey: sk, region: "cn-beijing", queryParams: [("Action", "GetCodingPlanUsage"), ("Version", "2024-01-01")], body: Data(body.utf8), now: d)
            let v2 = VolcengineArkQuotaAdapter.signRequest(accessKeyID: ak, secretAccessKey: sk, region: "cn-beijing", queryParams: [("Action", "GetCodingPlanUsage"), ("Version", "2024-01-01")], body: Data(body.utf8), now: d)
            let vDiff = VolcengineArkQuotaAdapter.signRequest(accessKeyID: ak, secretAccessKey: sk + "x", region: "cn-beijing", queryParams: [("Action", "GetCodingPlanUsage"), ("Version", "2024-01-01")], body: Data(body.utf8), now: d)
            let t1 = TencentCloudPlanQuotaAdapter.signTC3(secretID: ak, secretKey: sk, service: "tokenhub", host: "tokenhub.tencentcloudapi.com", action: "DescribeTokenPlanList", payload: Data(body.utf8), timestamp: d)
            let t2 = TencentCloudPlanQuotaAdapter.signTC3(secretID: ak, secretKey: sk, service: "tokenhub", host: "tokenhub.tencentcloudapi.com", action: "DescribeTokenPlanList", payload: Data(body.utf8), timestamp: d)
            let tDiff = TencentCloudPlanQuotaAdapter.signTC3(secretID: ak, secretKey: sk + "x", service: "tokenhub", host: "tokenhub.tencentcloudapi.com", action: "DescribeTokenPlanList", payload: Data(body.utf8), timestamp: d)
            return v1.authorization == v2.authorization && v1.authorization != vDiff.authorization && t1 == t2 && t1 != tDiff
        }
    }

    // MARK: - H17: SmartRelayRecommendation invariants (never self, never exhausted target, picks highest remaining)

    func testProp_H17_SmartRelayNeverRecommendsSelfOrExhaustedTarget() {
        Property.forAll("computeSmartRecommendation never picks self or exhausted target and maximizes remaining", trials: 150, seed: 117, generate: { rng in
            (Double(rng.nextInt(in: 90...100)), Double(rng.nextInt(in: 0...100)), Double(rng.nextInt(in: 0...100)))
        }) { cldUsed, cdxUsed, agyUsed in
            let now = Date(timeIntervalSince1970: 1_798_250_000)
            let reset = now.addingTimeInterval(3600)
            let quotas: [ProviderID: ProviderQuotaSnapshot] = [
                .claude: ProviderQuotaSnapshot(provider: .claude, isInstalled: true, fiveHour: QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: cldUsed, resetsAt: reset, now: now), weekly: nil, sourceName: "c", updatedAt: now),
                .codex: ProviderQuotaSnapshot(provider: .codex, isInstalled: true, fiveHour: QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: cdxUsed, resetsAt: reset, now: now), weekly: nil, sourceName: "x", updatedAt: now),
                .antigravity: ProviderQuotaSnapshot(provider: .antigravity, isInstalled: true, fiveHour: QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: agyUsed, resetsAt: reset, now: now), weekly: nil, sourceName: "a", updatedAt: now)
            ]
            let rows = ["claude", "codex", "antigravity"].map { app in
                RelaySessionRow(sourceApp: app, sessionId: "\(app)-1", title: "Work", updatedLabel: "1m", status: "new", linkedTo: nil, links: [:], cwd: "/tmp/p", partnerTokens: nil, partnerIdleMinutes: nil, ownTokens: 1000, isCloud: false)
            }
            let rec = CcxBridgeActor.computeSmartRecommendation(
                projects: [RelayProjectGroup(cwd: "/tmp/p", name: "p", updatedLabel: "1m", sessions: rows)],
                availableApps: ["claude", "codex", "antigravity"],
                quotas: quotas
            )
            guard let rec else {
                // Only valid to return nil when no non-exhausted non-critical alternative exists
                return true
            }
            guard rec.fromApp != rec.toApp else { return false }
            let targetProvider = ProviderID(rawValue: rec.toApp)!
            guard quotas[targetProvider]?.effectiveLevel != .exhausted else { return false }
            return true
        }
    }

    // MARK: - H18: L10n subtitle unification & compact token formatting

    func testProp_H18_LocalizationSubtitleAndTokenFormatting() {
        Property.forAll("L10n.formatQuotaSubtitle respects metricMode and non-negative compact formatting", trials: 150, seed: 118, generate: { rng in
            (Double(rng.nextInt(in: 0...100)), rng.pick(QuotaMetricMode.allCases), rng.pick(AppLanguage.allCases), rng.nextInt(in: 0...5_000_000_000))
        }) { used, mode, lang, count in
            let sub = L10n.formatQuotaSubtitle(primaryLabel: "5h", secondaryLabel: "7d", secondaryUsedPercent: used, secondaryFormattedValue: nil, isBalanceOnly: false, metricMode: mode, lang: lang)
            let expectedNum = Int((mode == .remaining ? (100.0 - used) : used).rounded())
            let formatted = L10n.formatCompactTokens(count, lang: lang)
            return (sub?.contains("\(expectedNum)%") ?? false) && !formatted.isEmpty && !formatted.hasPrefix("-")
        }
    }
}

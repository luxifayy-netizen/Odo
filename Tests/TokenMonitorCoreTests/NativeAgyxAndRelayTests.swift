// INPUT: Temporary sandbox directories, MockKeychainBackend, and fixture JSON/JSONL payloads.
// OUTPUT: Deterministic offline unit tests covering native AgyxKeychain/Store/CloudAPI/PinGuard, CodexAppServerActor payload parsing, Claude rate_limit hit detection, RelayTranscriptNormalizer, RelayPairStore, and ClaudeRelayAdapter.
// POS: Unit test suite for Milestones 1-3 in Tests/TokenMonitorCoreTests/NativeAgyxAndRelayTests.swift.

import XCTest
@testable import TokenMonitorCore

private actor MockKeychainBackend: AgyxKeychainBackend {
    private var items: [String: String] = [:]
    private var stampMap: [String: KeychainItemStamps] = [:]
    private(set) var stampReads: Int = 0

    func seed(service: String, account: String, value: String, stamps: KeychainItemStamps = .init(created: "c1", modified: "m1")) {
        let key = "\(service)::\(account)"
        items[key] = value
        stampMap[key] = stamps
    }

    func updateStamps(service: String, account: String, stamps: KeychainItemStamps) {
        stampMap["\(service)::\(account)"] = stamps
    }

    func get(service: String, account: String) async throws -> String {
        let key = "\(service)::\(account)"
        guard let v = items[key] else {
            throw AgyxNativeError.notFound("not found: \(key)")
        }
        return v
    }

    func set(service: String, account: String, value: String) async throws {
        let key = "\(service)::\(account)"
        let existing = stampMap[key]
        items[key] = value
        stampMap[key] = KeychainItemStamps(
            created: existing?.created ?? "c_new_\(items.count)",
            modified: "m_\(UUID().uuidString.prefix(8))"
        )
    }

    func delete(service: String, account: String) async throws {
        let key = "\(service)::\(account)"
        items.removeValue(forKey: key)
        stampMap.removeValue(forKey: key)
    }

    func stamps(service: String, account: String) async -> KeychainItemStamps? {
        stampReads += 1
        return stampMap["\(service)::\(account)"]
    }
}

final class NativeAgyxAndRelayTests: XCTestCase {

    // MARK: - Milestone 1: Native Agyx Engine

    func testGoKeyringBase64AndHexDecodingRoundTrip() throws {
        let secret = "{\"access_token\":\"tok_123\",\"refresh_token\":\"rt_456\"}"
        let encodedB64 = SecurityCLIKeychainBackend.encodeGoKeyringValue(secret)
        XCTAssertTrue(encodedB64.hasPrefix("go-keyring-base64:"))
        XCTAssertEqual(try SecurityCLIKeychainBackend.decodeGoKeyringValue(encodedB64), secret)

        let hex = Data("hello-agy".utf8).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try SecurityCLIKeychainBackend.decodeGoKeyringValue("go-keyring-encoded:\(hex)"), "hello-agy")
    }

    func testAgyxAccountStoreCRUDImportAndPinGuardZeroSubprocessIdle() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("odo-agyx-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let mockKC = MockKeychainBackend()
        let store = AgyxAccountStore(configDir: tmp, keychain: mockKC)

        // Seed two accounts with fresh tokens (so switchTo needs zero network calls)
        let freshExpiry = Date().addingTimeInterval(3600)
        let tokA = AgyxOAuthToken(accessToken: "acc_a", tokenType: "Bearer", refreshToken: "rt_a", expiry: freshExpiry)
        let tokB = AgyxOAuthToken(accessToken: "acc_b", tokenType: "Bearer", refreshToken: "rt_b", expiry: freshExpiry)
        try store.upsert(email: "alice@example.com", alias: "alice")
        try store.upsert(email: "bob@example.com", alias: "bob")
        try await store.saveToken(tokA, for: "alice@example.com")
        try await store.saveToken(tokB, for: "bob@example.com")

        // Switch to alice -> writes agy slot + pin file
        try await store.switchTo(email: "alice@example.com")
        let slotEmail1 = await store.slotEmail()
        XCTAssertEqual(slotEmail1, "alice@example.com")
        XCTAssertEqual(store.pinned(), "alice@example.com")

        // Selector resolution: number, alias, next, prefix
        let list = try store.accounts()
        XCTAssertEqual(try store.find("1", in: list), 0)
        XCTAssertEqual(try store.find("bob", in: list), 1)
        XCTAssertEqual(try store.find("next", in: list, currentEmail: "alice@example.com"), 1)
        XCTAssertEqual(try store.find("ali", in: list), 0)

        // Pure stat() Pin Guard test using a temp fake keychain db file
        let fakeKCFile = tmp.appendingPathComponent("login.keychain-db")
        try Data("v1".utf8).write(to: fakeKCFile)

        let guardActor = AgyxPinGuard(store: store, keychainFilePath: fakeKCFile.path)
        await guardActor.syncBaseline()
        let readsAfterBaseline = await mockKC.stampReads

        // Unchanged file -> MUST make ZERO keychain stamp calls
        let idleOutcome = await guardActor.checkOnce(keepPinned: true)
        XCTAssertFalse(idleOutcome.changed)
        let readsAfterIdle = await mockKC.stampReads
        XCTAssertEqual(readsAfterIdle, readsAfterBaseline, "Idle Pin Guard tick must not call security/keychain when stat() is unchanged")

        // Simulate hourly token refresh by an old `bob` agy session (same created stamp, newer modified stamp + file mtime/size change)
        let bobSlot = AgyCredentialSlot(token: tokB, authMethod: "consumer", idTokenEmail: "bob@example.com", writerID: "w_bob")
        let bobSlotJSON = String(decoding: try JSONEncoder().encode(bobSlot), as: UTF8.self)
        let baselineStamps = await store.slotStamps()
        await mockKC.seed(
            service: AgyxAccountStore.agyService,
            account: AgyxAccountStore.agyAccount,
            value: bobSlotJSON,
            stamps: KeychainItemStamps(created: baselineStamps?.created ?? "c1", modified: "m_refreshed_by_bob")
        )
        try Data("v2-longer-content".utf8).write(to: fakeKCFile)

        let restoreOutcome = await guardActor.checkOnce(keepPinned: true)
        XCTAssertTrue(restoreOutcome.changed)
        XCTAssertEqual(restoreOutcome.restoredPinnedEmail, "alice@example.com")
        let restoredSlot = await store.slotEmail()
        XCTAssertEqual(restoredSlot, "alice@example.com")
    }

    func testAgyxCloudQuotaSummaryHandlesOmittedZeroFraction() {
        let json = """
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                {"bucketId": "gemini-5h", "window": "5h", "resetTime": "2026-12-27T08:00:00Z"},
                {"bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.45, "resetTime": "2027-01-01T00:00:00Z"}
              ]
            }
          ]
        }
        """
        let parsed = AgyxCloudAPI.parseCloudQuotaSummary(Data(json.utf8))
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.fiveUsed, 100.0)
        XCTAssertEqual(parsed?.weekUsed, 55.0)
        XCTAssertEqual(parsed?.buckets.count, 2)
    }

    // MARK: - Milestone 2: Native Codex App-Server Parser & Claude Rate-Limit Scanner

    func testCodexWeeklyOnlyPrimary() {
        let payload = #"{"rateLimits":{"primary":{"windowDurationMins":10080,"usedPercent":37,"resetsAt":1800600000},"secondary":null}}"#
        let now = Date(timeIntervalSince1970: 1800000000)
        let result = CodexAppServerActor.parseRateLimitsPayload(Data(payload.utf8), now: now)
        XCTAssertNil(result?.fiveHour)
        XCTAssertEqual(result?.weekly?.usedPercent, 37)
        XCTAssertEqual(result?.weekly?.durationSeconds, 604800)
        XCTAssertEqual(result?.weekly?.resetsAt, Date(timeIntervalSince1970: 1800600000))
    }

    func testCodexDurationBeatsSlotOrder() {
        let payload = #"{"primary":{"windowDurationMins":10080,"usedPercent":25},"secondary":{"windowDurationMins":300,"usedPercent":60}}"#
        let result = CodexAppServerActor.parseRateLimitsPayload(Data(payload.utf8))
        XCTAssertEqual(result?.fiveHour?.usedPercent, 60)
        XCTAssertEqual(result?.weekly?.usedPercent, 25)
    }

    func testCodexExpiresWeeklyPrimaryWithoutDiscardingFiveHourSecondary() {
        let payload = #"{"primary":{"windowDurationMins":10080,"usedPercent":100,"resetsAt":1800000000},"secondary":{"windowDurationMins":300,"usedPercent":42,"resetsAt":1800003600}}"#
        let now = Date(timeIntervalSince1970: 1800000000)
        let result = CodexAppServerActor.parseRateLimitsPayload(Data(payload.utf8), now: now)
        XCTAssertNil(result?.weekly)
        XCTAssertEqual(result?.fiveHour?.usedPercent, 42)
        XCTAssertEqual(result?.fiveHour?.durationSeconds, 18000)
    }

    func testCodexDoesNotMislabelUnknownDuration() {
        let payload = #"{"primary":{"windowDurationMins":1440,"usedPercent":17},"secondary":{"windowDurationMins":null,"usedPercent":18}}"#
        let result = CodexAppServerActor.parseRateLimitsPayload(Data(payload.utf8))
        XCTAssertNil(result?.fiveHour)
        XCTAssertEqual(result?.weekly?.usedPercent, 18)
    }

    func testCodexAppServerRateLimitsParserAndExpiredWindowFiltering() {
        let now = Date(timeIntervalSince1970: 1_798_300_000)
        let future5h = Int(now.addingTimeInterval(7200).timeIntervalSince1970)
        let future7d = Int(now.addingTimeInterval(3 * 86_400).timeIntervalSince1970)
        let payload = """
        {
          "rateLimits": {
            "primary": {"usedPercent": 24, "resetsAt": \(future5h)},
            "secondary": {"usedPercent": 100, "resetsAt": \(future7d)}
          }
        }
        """
        let res = CodexAppServerActor.parseRateLimitsPayload(Data(payload.utf8), now: now)
        XCTAssertNotNil(res)
        XCTAssertEqual(res?.fiveHour?.usedPercent, 24)
        XCTAssertEqual(res?.weekly?.usedPercent, 100)
        XCTAssertEqual(res?.weekly?.level, .exhausted)
        XCTAssertEqual(res?.source, "codex-app-server")
    }

    func testClaudeLimitHitScannerDetectsActiveHitAndClearsOnNewerReply() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("odo-claude-limit-\(UUID().uuidString)", isDirectory: true)
        let proj = tmp.appendingPathComponent("projects/-Users-pin-demo", isDirectory: true)
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let now = AntigravityQuotaCollector.parseISO("2026-12-27T01:00:00Z")!
        let jsonl = """
        {"type":"assistant","timestamp":"2026-12-27T00:50:00Z","isApiErrorMessage":true,"error":"rate_limit","message":{"content":"Claude usage limit reached · resets 11:30am (Asia/Shanghai)"}}
        """
        let fileURL = proj.appendingPathComponent("sess-1.jsonl")
        try Data((jsonl + "\n").utf8).write(to: fileURL)

        let activeHit = ClaudeQuotaCollector.scanRecentLimitHit(claudeHome: tmp, now: now)
        XCTAssertNotNil(activeHit)
        XCTAssertEqual(activeHit?.fiveHour?.level, .exhausted)
        XCTAssertEqual(activeHit?.source, "claude-sessions")

        // Append a newer non-error assistant message -> limit hit must clear
        let cleared = jsonl + "\n" + """
        {"type":"assistant","timestamp":"2026-12-27T00:55:00Z","isApiErrorMessage":false,"message":{"content":"All good now"}}
        """
        try Data((cleared + "\n").utf8).write(to: fileURL)
        let afterRecovery = ClaudeQuotaCollector.scanRecentLimitHit(claudeHome: tmp, now: now)
        XCTAssertNil(afterRecovery)
    }

    // MARK: - Milestone 3: Native Relay Normalizer, PairStore & Claude Importer

    func testRelayNormalizerStripsNoisePreservesPlanAndEstimatesTokens() {
        let messy = "<system-reminder>secret prompt</system-reminder><pasted_content>Fix login bug</pasted_content><environment_context>macOS</environment_context>"
        XCTAssertEqual(RelayTranscriptNormalizer.cleanUserText(messy), "Fix login bug")

        let units: [RelayUnit] = [
            RelayUnit(role: "user", text: "First task ask"),
            RelayUnit(role: "assistant", text: "[task list]\n- [in_progress] Ship Odo", isPlan: true),
            RelayUnit(role: "user", text: String(repeating: "A", count: 400)),
            RelayUnit(role: "assistant", text: "[ran `swift test`]")
        ]
        let rendered = RelayTranscriptNormalizer.render(units: units, budget: 260)
        XCTAssertTrue(rendered.contains("[task list]"))
        XCTAssertTrue(rendered.contains("NOTE: The previous agent stopped mid-step"))

        let est = RelayTranscriptNormalizer.estimateTransfer(allUnits: units, pendingUnits: [units.last!])
        XCTAssertGreaterThan(est.fullImportTokens ?? 0, 0)
        XCTAssertGreaterThan(est.condensedTokens ?? 0, 0)
        XCTAssertGreaterThan(est.pendingUpdateTokens ?? 0, 0)
    }

    func testRelayPairStoreTriangleClosureBorrowedCascadeAndTurnDedup() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("odo-pairs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = RelayPairStore(stateDir: tmp)
        let cSide = RelayPairSide(id: "c1", cwd: "/tmp/proj", cursor: 4)
        let xSide = RelayPairSide(id: "x1", cwd: "/tmp/proj", cursor: 2)
        let aSide = RelayPairSide(id: "a1", cwd: "/tmp/proj", cursor: 3)

        // Solid link: claude <-> codex
        try store.link(toolA: "claude", sideA: cSide, toolB: "codex", sideB: xSide, via: "transfer")
        // Continue link: codex <-> antigravity -> closes triangle claude <-> antigravity as `borrowed: true`
        try store.link(toolA: "codex", sideA: xSide, toolB: "antigravity", sideB: aSide, via: "continue")

        let allPairs = store.load()
        XCTAssertEqual(allPairs.count, 3)
        let borrowedEdge = store.find(tool: "claude", id: "c1", other: "antigravity", includeBorrowed: true)
        XCTAssertNotNil(borrowedEdge)
        XCTAssertTrue(borrowedEdge?.borrowed == true)
        XCTAssertEqual(borrowedEdge?.through, ["codex", "x1"])
        XCTAssertNil(store.find(tool: "claude", id: "c1", other: "antigravity", includeBorrowed: false))

        // Unlinking codex <-> antigravity cascades to delete the borrowed claude <-> antigravity edge
        _ = try store.unlink(tool: "codex", id: "x1", other: "antigravity")
        XCTAssertNil(store.find(tool: "claude", id: "c1", other: "antigravity", includeBorrowed: true))
        XCTAssertNotNil(store.find(tool: "claude", id: "c1", other: "codex", includeBorrowed: false))

        // Antigravity turn dedup
        XCTAssertTrue(store.recordAntigravityHookTurn(conversationId: "a1", inputText: "continue please"))
        XCTAssertFalse(store.recordAntigravityHookTurn(conversationId: "a1", inputText: "continue please"))
        XCTAssertTrue(store.recordAntigravityHookTurn(conversationId: "a1", inputText: "next prompt"))
    }

    func testClaudeRelayImporterStampsCcxImportedZeroUsageAndPreventsEcho() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("odo-claude-imp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let units = [
            RelayUnit(role: "user", text: "Build native relay"),
            RelayUnit(role: "assistant", text: "Done implementing RelayPairStore.")
        ]
        let created = try await ClaudeRelayAdapter.writeImportedSession(
            cwd: tmp.path,
            title: "Native Relay",
            fromTool: "codex",
            sourceSessionId: "thread-99",
            sourceCwd: tmp.path,
            units: units,
            claudeHome: tmp
        )

        XCTAssertEqual(created.title, "⇄ Native Relay")
        let path = try XCTUnwrap(created.filePath)
        // Must skip imported turns when reading deltas (anti-echo)
        let nonImported = ClaudeRelayAdapter.readUnits(filePath: path, includeImported: false).compactMap { $0 }
        XCTAssertTrue(nonImported.isEmpty)

        // Must emit zero token events in TokenLogParsers (anti-recount)
        let rawData = try Data(contentsOf: URL(fileURLWithPath: path))
        let parsedEvents = TokenLogParsers.parseClaudeSessionData(rawData, sessionId: created.id)
        XCTAssertTrue(parsedEvents.isEmpty)
    }

    func testDisambiguatedProjectNamesAddsParentSegmentOnlyOnCollisions() {
        let names = NativeRelayEngine.disambiguatedProjectNames(for: [
            "/Users/dev/token_monitor",
            "/Users/dev/work/first-window",
            "/Users/dev/archive/first-window",
            "/Users/dev/Documents/stocker"
        ])
        XCTAssertEqual(names["/Users/dev/token_monitor"], "token_monitor")
        XCTAssertEqual(names["/Users/dev/Documents/stocker"], "stocker")
        XCTAssertEqual(names["/Users/dev/work/first-window"], "work/first-window")
        XCTAssertEqual(names["/Users/dev/archive/first-window"], "archive/first-window")

        // Long shared-prefix timestamped parents compact to visible distinguishing tail suffixes
        let longNames = NativeRelayEngine.disambiguatedProjectNames(for: [
            "/tmp/coin-goal-1798383123/first-window",
            "/tmp/coin-goal-1798319456/first-window"
        ])
        XCTAssertEqual(longNames["/tmp/coin-goal-1798383123/first-window"], "first-window (…383123)")
        XCTAssertEqual(longNames["/tmp/coin-goal-1798319456/first-window"], "first-window (…319456)")
    }
}

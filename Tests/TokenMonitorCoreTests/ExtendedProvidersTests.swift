// INPUT: Synthetic JSON fixtures and official Volcengine/Tencent cryptographic signing vectors ported from Magpie.
// OUTPUT: XCTest coverage for all 21 extended provider kinds, HMAC-SHA256/TC3 signatures, balancePath expressions, smart paste, header sanitization, and non-persisting testCustomProvider.
// POS: Extended provider test suite in Tests/TokenMonitorCoreTests/ExtendedProvidersTests.swift.

import XCTest
@testable import TokenMonitorCore

final class ExtendedProvidersTests: XCTestCase {

    // MARK: - 1. Cloud Cryptographic Signatures (Pinned to Official SDK / Doc Vectors)

    func testVolcengineHMACSHA256SignatureMatchesOfficialSDKVector() {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 10; comps.day = 9
        comps.hour = 8; comps.minute = 30; comps.second = 15
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        let utcDate = Calendar(identifier: .gregorian).date(from: comps)!

        let cases: [(region: String, action: String, sig: String)] = [
            ("cn-beijing", "GetCodingPlanUsage", "deb80c0cd8bd77768ca40f6d47c7204621c0994428f6ab77e23b76e15dc4c047"),
            ("cn-shanghai", "GetAFPUsage", "8a241be0996c93de4dfcd9e8b1db37494bf63170804fcaebe8380ff7dca2bb23")
        ]

        for c in cases {
            let signed = VolcengineArkQuotaAdapter.signRequest(
                accessKeyID: "AKLTexample",
                secretAccessKey: "c2VjcmV0LWV4YW1wbGU=",
                region: c.region,
                queryParams: [("Action", c.action), ("Version", "2024-01-01")],
                body: Data("{}".utf8),
                now: utcDate
            )
            let want = "HMAC-SHA256 Credential=AKLTexample/20261009/\(c.region)/ark/request, SignedHeaders=content-type;host;x-content-sha256;x-date, Signature=\(c.sig)"
            XCTAssertEqual(signed.authorization, want, "Volcengine signature mismatch for \(c.action)")
            XCTAssertEqual(signed.xDate, "20261009T083015Z")
            XCTAssertEqual(signed.contentSHA256, "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a")
        }
    }

    func testTencentCloudTC3SignatureMatchesOfficialDocVector() {
        let payload = Data(#"{"Limit": 1, "Filters": [{"Values": ["\u672a\u547d\u540d"], "Name": "instance-name"}]}"#.utf8)
        let secretID = "AKID" + String(repeating: "*", count: 32)
        let secretKey = String(repeating: "*", count: 32)
        let ts = Date(timeIntervalSince1970: 1_551_113_065)

        let auth = TencentCloudPlanQuotaAdapter.signTC3(
            secretID: secretID,
            secretKey: secretKey,
            service: "cvm",
            host: "cvm.tencentcloudapi.com",
            action: "DescribeInstances",
            payload: payload,
            timestamp: ts
        )
        let want = "TC3-HMAC-SHA256 Credential=\(secretID)/2019-02-25/cvm/tc3_request, SignedHeaders=content-type;host;x-tc-action, Signature=10b1a37a7301a02ca19a647ad722d5e43b4b3cff309d421d85b46093f6ab6c4f"
        XCTAssertEqual(auth, want)
    }

    func testVolcengineAndTencentPlanResponseParsing() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)

        let codingCfg = CustomProviderConfig(id: "v-1", kind: .volcengine, displayName: "Volcengine Ark", regionID: "coding")
        let codingJSON = """
        {
          "Result": {
            "QuotaUsage": [
              { "Level": "session", "Percent": 24.5, "ResetTimestamp": 1798268000 },
              { "Level": "weekly", "Percent": 61.0, "ResetTimestamp": 1798500000 }
            ]
          }
        }
        """
        let codingSnap = VolcengineArkQuotaAdapter.parseUsageJSON(Data(codingJSON.utf8), action: "GetCodingPlanUsage", defaultPlanName: "Coding Plan", config: codingCfg, now: now)
        XCTAssertEqual(codingSnap?.metrics.count, 2)
        XCTAssertEqual(codingSnap?.metrics[0].label, "5h")
        XCTAssertEqual(codingSnap?.metrics[0].usedPercent, 24.5)
        XCTAssertEqual(codingSnap?.metrics[1].label, "7d")

        let afpCfg = CustomProviderConfig(id: "v-2", kind: .volcengine, displayName: "Ark Agent", regionID: "agent")
        let afpJSON = """
        {
          "Result": {
            "Tier": "Pro",
            "AFPFiveHour": { "Used": 30, "Quota": 100, "ResetTime": 1798268000000 }
          }
        }
        """
        let afpSnap = VolcengineArkQuotaAdapter.parseUsageJSON(Data(afpJSON.utf8), action: "GetAFPUsage", defaultPlanName: "Agent Plan", config: afpCfg, now: now)
        XCTAssertEqual(afpSnap?.planName, "Agent Plan Pro")
        XCTAssertEqual(afpSnap?.metrics.first?.usedPercent ?? -1, 30.0, accuracy: 0.01)

        let tcCfg = CustomProviderConfig(id: "tc-1", kind: .tencentCloud, displayName: "Tencent Cloud", regionID: "ap-guangzhou")
        let tcPlan: [String: Any] = [
            "TeamId": "team-abc",
            "Name": "Core Team",
            "Status": "enable",
            "ProductType": "enterprise",
            "PackageInfo": ["CycleQuota": 1000, "TotalUsed": 250],
            "TokenSummary": ["CycleEndTime": "2027-01-15T00:00:00Z"]
        ]
        let tcSnap = TencentCloudPlanQuotaAdapter.buildSnapshot(from: tcPlan, index: 0, totalPlans: 1, config: tcCfg, now: now)
        XCTAssertEqual(tcSnap?.metrics.first?.usedPercent ?? -1, 25.0, accuracy: 0.01)
        XCTAssertEqual(tcSnap?.metrics.first?.unit, "credits")
        XCTAssertNotNil(tcSnap?.metrics.first?.resetsAt)
    }

    // MARK: - 2. Chinese & Global Plan Quota Adapters

    func testKimiCodeZhipuAndMiniMaxPlanParsing() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)

        // Kimi Code: usages overrides overlapping limits span
        let kimiCfg = CustomProviderConfig(id: "k-1", kind: .kimiCode, displayName: "Kimi Code")
        let kimiJSON = """
        {
          "usage": { "limit": "100", "used": "12", "resetTime": "2027-01-01T00:00:00Z" },
          "limits": [
            { "window": { "duration": 300, "timeUnit": "TIME_UNIT_MINUTE" }, "detail": { "limit": "100", "remaining": "80", "resetTime": "2026-12-27T05:00:00Z" } }
          ],
          "usages": {
            "limit_5h": { "used_ratio": 0.435, "reset_time": "2026-12-27T06:00:00Z" },
            "limit_month_code": { "used_ratio": 0.15, "reset_time": "2027-01-20T00:00:00Z" }
          }
        }
        """
        let kimiSnap = KimiCodeQuotaAdapter.parseUsageJSON(Data(kimiJSON.utf8), config: kimiCfg, now: now)
        XCTAssertEqual(kimiSnap?.metrics.count, 3)
        XCTAssertEqual(kimiSnap?.metrics[0].label, "5h")
        XCTAssertEqual(kimiSnap?.metrics[0].usedPercent ?? -1, 43.5, accuracy: 0.01)
        XCTAssertEqual(kimiSnap?.metrics[1].label, "7d")
        XCTAssertEqual(kimiSnap?.metrics[2].label, "Month")

        // Zhipu GLM personal + refusal envelope
        let zhipuCfg = CustomProviderConfig(id: "z-1", kind: .zhipuGLM, displayName: "Zhipu GLM")
        let zhipuJSON = """
        {
          "success": true,
          "data": {
            "level": "pro",
            "limits": [
              { "type": "TOKENS_LIMIT", "unit": 3, "number": 5, "percentage": 18, "nextResetTime": 1798268000000 },
              { "type": "TOKENS_LIMIT", "unit": 6, "number": 1, "percentage": 42, "nextResetTime": 1798800000000 },
              { "type": "TIME_LIMIT", "unit": 5, "number": 1, "percentage": 5, "nextResetTime": 1799900000000 }
            ]
          }
        }
        """
        if case .success(let zSnap) = ZhipuPlanQuotaAdapter.parsePlanJSON(Data(zhipuJSON.utf8), config: zhipuCfg, now: now) {
            XCTAssertEqual(zSnap.planName, "Coding Pro")
            XCTAssertEqual(zSnap.metrics.count, 3)
            XCTAssertEqual(zSnap.metrics[0].label, "5h")
            XCTAssertEqual(zSnap.metrics[2].isAside, true)
        } else {
            XCTFail("Expected Zhipu plan parse success")
        }

        let refusedJSON = #"{"code": 1000, "msg": "身份验证失败", "success": false}"#
        if case .keyRefused(let msg) = ZhipuPlanQuotaAdapter.parsePlanJSON(Data(refusedJSON.utf8), config: zhipuCfg, now: now) {
            XCTAssertTrue(msg.contains("1000"))
        } else {
            XCTFail("Expected Zhipu keyRefused for code 1000")
        }

        // MiniMax Coding Plan (status 2 exhausted + count disambiguation + status 3 skipped)
        let mmxCfg = CustomProviderConfig(id: "m-1", kind: .minimax, displayName: "MiniMax")
        let mmxJSON = """
        {
          "base_resp": { "status_code": 0, "status_msg": "success" },
          "model_remains": [
            {
              "model_name": "general",
              "start_time": 1798240000, "end_time": 1798258000,
              "current_interval_remaining_percent": 70, "current_interval_status": 1, "current_interval_total_count": 0,
              "weekly_start_time": 1798000000, "weekly_end_time": 1798604800,
              "current_weekly_remaining_percent": 50, "current_weekly_status": 2, "current_weekly_total_count": 0
            },
            {
              "model_name": "video",
              "start_time": 1798200000, "end_time": 1798286400,
              "current_interval_remaining_percent": 20, "current_interval_status": 1,
              "current_interval_usage_count": 4, "current_interval_total_count": 5,
              "current_weekly_status": 3, "current_weekly_total_count": 0
            },
            {
              "model_name": "unused",
              "current_interval_status": 3, "current_interval_total_count": 0,
              "current_weekly_status": 3, "current_weekly_total_count": 0
            }
          ]
        }
        """
        if case .success(let mSnap) = MiniMaxPlanQuotaAdapter.parseRemainsJSON(Data(mmxJSON.utf8), config: mmxCfg, now: now) {
            XCTAssertEqual(mSnap.metrics.count, 3)
            XCTAssertEqual(mSnap.metrics[0].label, "5h")
            XCTAssertEqual(mSnap.metrics[0].usedPercent, 30.0)
            XCTAssertEqual(mSnap.metrics[1].usedPercent, 100.0, "status == 2 must clamp to 100% used")
            XCTAssertEqual(mSnap.metrics[2].formattedValue, "4 / 5")
            XCTAssertTrue(mSnap.metrics[2].isAside)
        } else {
            XCTFail("Expected MiniMax parse success")
        }
    }

    func testGlobalPlanAdaptersOllamaOpenCodeClineCommandCodeAndCopilot() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)

        // Ollama Cloud
        let ollamaCfg = CustomProviderConfig(id: "ol-1", kind: .ollamaCloud, displayName: "Ollama Cloud")
        let ollamaJSON = """
        {
          "included": {
            "balance_usd": 72.5, "allowance_usd": 100,
            "period": { "from": "2026-12-01T00:00:00Z", "until": "2026-12-31T00:00:00Z" }
          },
          "purchased": { "balance_usd": 25.0 }
        }
        """
        let olSnap = OllamaCloudAdapter.parseBalanceJSON(Data(ollamaJSON.utf8), config: ollamaCfg, now: now)
        XCTAssertEqual(olSnap?.metrics.count, 2)
        XCTAssertEqual(olSnap?.metrics[0].label, "Month")
        XCTAssertEqual(olSnap?.metrics[0].usedPercent ?? -1, 27.5, accuracy: 0.01)
        XCTAssertEqual(olSnap?.metrics[1].formattedValue, "$25.00")

        // OpenCode Go (0% suppresses resetsAt)
        let ogCfg = CustomProviderConfig(id: "og-1", kind: .openCodeGo, displayName: "OpenCode Go")
        let ogJSON = """
        {
          "usage": {
            "rolling": { "percent": 0, "resetsAt": "2026-12-27T08:00:00Z" },
            "weekly": { "percent": 37, "resetsAt": "2027-01-01T00:00:00Z" }
          }
        }
        """
        let ogSnap = OpenCodeGoAdapter.parseUsageJSON(Data(ogJSON.utf8), config: ogCfg, now: now)
        XCTAssertEqual(ogSnap?.metrics.count, 2)
        XCTAssertNil(ogSnap?.metrics[0].resetsAt, "0% used OpenCode Go window must suppress placeholder resetsAt")
        XCTAssertEqual(ogSnap?.metrics[1].usedPercent, 37.0)
        XCTAssertNotNil(ogSnap?.metrics[1].resetsAt)

        // ClinePass
        let clineLimitsJSON = """
        {"success": true, "data": {"limits": [
          {"type": "five_hour", "percentUsed": 15.5, "resetsAt": "2026-12-27T06:00:00Z"},
          {"type": "weekly", "percentUsed": 44.0, "resetsAt": "2027-01-02T00:00:00Z"}
        ]}}
        """
        let clineLimits = ClineQuotaAdapter.parseUsageLimitsJSON(Data(clineLimitsJSON.utf8), configID: "cl-1")
        XCTAssertEqual(clineLimits.count, 2)
        XCTAssertEqual(clineLimits[0].label, "5h")
        let clineBal = ClineQuotaAdapter.parseBalanceMetricJSON(Data(#"{"success":true,"data":{"balance":12500000}}"#.utf8), configID: "cl-1", isAside: true)
        XCTAssertEqual(clineBal?.formattedValue, "$12.50")

        // Command Code
        let cmdCfg = CustomProviderConfig(id: "cc-1", kind: .commandCode, displayName: "Command Code")
        let cmdJSON = """
        {
          "credits": { "planId": "individual-goat-monthly", "monthlyCredits": 41.2, "purchasedCredits": 5, "freeCredits": 0 },
          "windowLimits": {
            "fiveHour": { "used": 3.1, "cap": 10, "resetAt": 1798268000000 },
            "weekly": { "used": 12, "cap": 40, "resetAt": 1798500000000 }
          }
        }
        """
        let cmdSnap = CommandCodeAdapter.parseCreditsJSON(Data(cmdJSON.utf8), config: cmdCfg, now: now)
        XCTAssertEqual(cmdSnap?.planName, "GOAT")
        XCTAssertEqual(cmdSnap?.metrics.count, 3)
        XCTAssertEqual(cmdSnap?.metrics[0].usedPercent ?? -1, 31.0, accuracy: 0.01)

        // GitHub Copilot
        let cpCfg = CustomProviderConfig(id: "cp-1", kind: .copilot, displayName: "GitHub Copilot")
        let cpJSON = """
        {
          "copilot_plan": "individual",
          "quota_reset_date_utc": "2027-01-01T00:00:00Z",
          "quota_snapshots": {
            "premium_interactions": { "entitlement": 300, "quota_remaining": 210, "unlimited": false },
            "chat": { "unlimited": true }
          }
        }
        """
        let cpSnap = CopilotQuotaAdapter.parseUserJSON(Data(cpJSON.utf8), config: cpCfg, accountLabel: "octocat", now: now)
        XCTAssertEqual(cpSnap?.planName, "Pro")
        XCTAssertEqual(cpSnap?.accountLabel, "octocat")
        XCTAssertEqual(cpSnap?.metrics.count, 1)
        XCTAssertEqual(cpSnap?.metrics[0].usedPercent ?? -1, 30.0, accuracy: 0.01)
        XCTAssertEqual(cpSnap?.metrics[0].formattedValue, "90 / 300")
    }

    // MARK: - 3. Vendor Balances, Relays & BalanceExpressionParser

    func testVendorBalancesAndRelayPanels() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)

        // DeepSeek granted/topped-up split + deterministic sort (positive currency first)
        let dsCfg = CustomProviderConfig(id: "ds-split", kind: .deepseek, displayName: "DeepSeek")
        let dsJSON = """
        {
          "is_available": true,
          "balance_infos": [
            { "currency": "USD", "total_balance": "0.00", "granted_balance": "0.00", "topped_up_balance": "0.00" },
            { "currency": "CNY", "total_balance": "110.00", "granted_balance": "10.00", "topped_up_balance": "100.00" }
          ]
        }
        """
        let dsSnap = DeepSeekBalanceAdapter.parseBalanceJSON(Data(dsJSON.utf8), config: dsCfg, now: now)
        XCTAssertEqual(dsSnap?.metrics.first?.formattedValue, "¥110.00")
        XCTAssertEqual(dsSnap?.metrics.count, 3, "Should include Granted and Topped up aside lines")

        // Moonshot / StepFun / SiliconFlow
        let msSnap = MoonshotBalanceAdapter.parseBalanceJSON(
            Data(#"{"code":0,"data":{"available_balance":49.58,"voucher_balance":5.0}}"#.utf8),
            currency: "CNY",
            config: CustomProviderConfig(id: "ms-1", kind: .moonshot, displayName: "Kimi"),
            now: now
        )
        XCTAssertEqual(msSnap?.metrics.first?.formattedValue, "¥49.58")

        let sfSnap = StepFunBalanceAdapter.parseAccountJSON(
            Data(#"{"object":"account","type":"prepaid","balance":26.0,"total_voucher_balance":26.0}"#.utf8),
            currency: "CNY",
            config: CustomProviderConfig(id: "st-1", kind: .stepfun, displayName: "StepFun"),
            now: now
        )
        XCTAssertEqual(sfSnap?.metrics.first?.formattedValue, "¥26.00")
        XCTAssertTrue(SiliconFlowBalanceAdapter.isRetiredEndpointResponse(data: Data(#"{"code":20092}"#.utf8), statusCode: 410))

        // AiHubMix key vs account mode
        let ahmCfg = CustomProviderConfig(id: "ah-1", kind: .aiHubMix, displayName: "AiHubMix")
        if case .failure(let msg) = AiHubMixBalanceAdapter.parseJSON(Data(#"{"total_usage":-1}"#.utf8), isAccountMode: false, config: ahmCfg, now: now) {
            XCTAssertTrue(msg.contains("Account Access Token"))
        } else {
            XCTFail("Expected helpful hint on unlimited AiHubMix key")
        }
        if case .success(let accSnap) = AiHubMixBalanceAdapter.parseJSON(Data(#"{"success":true,"data":{"quota":2500000}}"#.utf8), isAccountMode: true, config: ahmCfg, now: now) {
            XCTAssertEqual(accSnap.metrics.first?.formattedValue, "$5.00")
        } else {
            XCTFail("Expected AiHubMix account balance $5.00")
        }

        // New-API account mode & refusal hint
        let newAPICfg = CustomProviderConfig(id: "na-1", kind: .newAPI, displayName: "My Relay", endpointURL: "https://relay.example.com", regionID: "account")
        XCTAssertEqual(RelayPanelAdapter.resolvedEndpointURL(for: newAPICfg), "https://relay.example.com/api/user/self")
        let refusal = RelayPanelAdapter.extractNewAPIRefusal(data: Data(#"{"success":false,"message":"无权进行此操作，未提供 New-Api-User"}"#.utf8), statusCode: 401)
        XCTAssertTrue(refusal?.contains("New-Api-User") == true)
        let newAPISnap = RelayPanelAdapter.parseResponse(Data(#"{"success":true,"data":{"quota":12500000,"used_quota":2500000}}"#.utf8), config: newAPICfg, now: now)
        XCTAssertEqual(newAPISnap?.metrics.first?.formattedValue, "$25.00")

        // Sub2API rate_limits + remaining
        let s2Cfg = CustomProviderConfig(id: "s2-1", kind: .sub2API, displayName: "Sub2API", endpointURL: "https://sub.example.com", regionID: "key")
        let s2JSON = """
        {
          "mode": "quota_limited",
          "remaining": 42.5,
          "rate_limits": [
            { "window": "5h", "limit": 20, "used": 5, "reset_at": "2026-12-27T07:00:00Z" },
            { "window": "7d", "limit": 200, "used": 80, "reset_at": "2027-01-01T00:00:00Z" }
          ]
        }
        """
        let s2Snap = RelayPanelAdapter.parseResponse(Data(s2JSON.utf8), config: s2Cfg, now: now)
        XCTAssertEqual(s2Snap?.metrics.count, 3)
        XCTAssertEqual(s2Snap?.metrics[0].label, "5h")
        XCTAssertEqual(s2Snap?.metrics[0].usedPercent ?? -1, 25.0, accuracy: 0.01)
        XCTAssertEqual(s2Snap?.metrics[2].formattedValue, "$42.50")
    }

    func testBalanceExpressionParserArithmeticFiltersAndSecretRedaction() throws {
        let json = """
        {
          "data": { "quota": 2500000 },
          "windowLimits": { "fiveHour": { "used": 3, "cap": 12 } },
          "subs": [
            { "status": "active", "used": 10, "cap": 50 },
            { "status": "active", "used": 20, "cap": 50 },
            { "status": "expired", "used": 99, "cap": 100 }
          ]
        }
        """
        let data = Data(json.utf8)

        let p1 = try BalanceExpressionParser.evaluate(data: data, expression: "$data.quota / 500000")
        XCTAssertEqual(p1.count, 1)
        XCTAssertEqual(p1[0].formattedText, "$5.00")

        let p2 = try BalanceExpressionParser.evaluate(
            data: data,
            expression: "5h: windowLimits.fiveHour.used / windowLimits.fiveHour.cap %; active: sum(subs[status=active].used) / sum(subs[status=active].cap) %; $data.quota / 500000"
        )
        XCTAssertEqual(p2.count, 3)
        XCTAssertEqual(p2[0].label, "5h")
        XCTAssertEqual(p2[0].formattedText, "25%")
        XCTAssertEqual(p2[0].percent ?? -1, 25.0, accuracy: 0.01)
        XCTAssertEqual(p2[1].formattedText, "30%")
        XCTAssertEqual(p2[2].formattedText, "$5.00")

        let interpolated = BalanceExpressionParser.interpolateKey("https://api.example.com/bal?k={api_key}", key: "sk-secret+123", urlEscape: true)
        XCTAssertTrue(interpolated.contains("sk-secret%2B123"))
        let redacted = BalanceExpressionParser.redactSecret("sk-secret+123", in: "Failed GET \(interpolated)")
        XCTAssertFalse(redacted.contains("sk-secret"))
        XCTAssertTrue(redacted.contains("•••"))
    }

    // MARK: - 4. Security, Smart Paste & Test Connection Isolation

    func testConfigSanitizesSensitiveHeadersAndSmartPasteDetectsVendors() throws {
        let cfg = CustomProviderConfig(
            id: "sec-1",
            kind: .newAPI,
            displayName: "Relay",
            extraHeaders: [
                "Authorization": "Bearer leaked",
                "Cookie": "session=bad",
                "X-Api-Key": "secret",
                "New-Api-User": "1042"
            ]
        )
        XCTAssertEqual(cfg.safeExtraHeaders, ["New-Api-User": "1042"])
        XCTAssertEqual(cfg.secondaryKeychainAccount, "provider.sec-1.secondary")

        // Smart paste checks
        let orPaste = ProviderPresetCatalog.detectFromPastedText("sk-or-v1-abc123456")
        XCTAssertEqual(orPaste?.kind, .openRouter)
        XCTAssertEqual(orPaste?.detectedKey, "sk-or-v1-abc123456")

        let relayPaste = ProviderPresetCatalog.detectFromPastedText("https://relay.demo.ai/api/usage/token sk-abc123")
        XCTAssertEqual(relayPaste?.kind, .newAPI)
        XCTAssertEqual(relayPaste?.regionID, "key")
        XCTAssertEqual(relayPaste?.detectedURL, "https://relay.demo.ai")
        XCTAssertEqual(relayPaste?.detectedKey, "sk-abc123")

        // Every catalog preset must instantiate a valid adapter from ProviderRegistry
        for preset in ProviderPresetCatalog.allPresets {
            let sample = CustomProviderConfig(id: "p-\(preset.id)", kind: preset.kind, displayName: preset.nameEN, endpointURL: "https://example.com")
            XCTAssertNotNil(ProviderRegistry.makeAdapter(for: sample, secretLookup: { _ in "dummy" }), "Missing adapter wiring for \(preset.kind)")
        }
    }

    func testTestCustomProviderDoesNotTouchKeychainOrDiskCache() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("odo-test-conn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let reads = Counter()
        let actor = QuotaMonitorActor(
            cacheDirectory: tempDir,
            secretLookup: { _ in
                reads.inc()
                return nil
            }
        )

        // Missing secondary secret for Volcengine must fail fast without hitting Keychain or network
        let volcCfg = CustomProviderConfig(id: "volc-test", kind: .volcengine, displayName: "Volcengine Ark", regionID: "coding")
        let result = await actor.testCustomProvider(
            config: volcCfg,
            primarySecret: "AKLTonly",
            secondarySecret: "",
            fallbackToExistingKeychain: false
        )
        XCTAssertEqual(reads.count, 0, "Dry-run testCustomProvider must not query Keychain when fallback is false")
        XCTAssertNotNil(result?.errorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("extra-quotas-cache-v1.json").path))
    }
}

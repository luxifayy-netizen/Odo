// INPUT: Synthetic fixtures for Claude JSONL, Codex rollout JSONL, Antigravity transcript JSONL, Protobuf Hub Quota JSON, and ccx menu-data JSON.
// OUTPUT: XCTest assertions verifying idempotency, zero-omission quota parsing, Pace calculation, pricing phases, and Smart Relay selection.
// POS: Unit test suite in Tests/TokenMonitorCoreTests/TokenMonitorCoreTests.swift.

import XCTest
@testable import TokenMonitorCore

final class TokenMonitorCoreTests: XCTestCase {
    func testClaudeParserDeduplicatesSameMessageIdAndSkipsCcxImported() {
        let sample = """
        {"type":"user","cwd":"/Users/dev/projA","timestamp":"2026-12-26T01:00:00Z","message":{"role":"user","content":"hi"}}
        {"type":"assistant","cwd":"/Users/dev/projA","timestamp":"2026-12-26T01:00:02Z","message":{"id":"msg_01","role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":1000,"cache_creation_input_tokens":2000,"cache_read_input_tokens":5000,"output_tokens":40}}}
        {"type":"assistant","cwd":"/Users/dev/projA","timestamp":"2026-12-26T01:00:05Z","message":{"id":"msg_01","role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":1000,"cache_creation_input_tokens":2000,"cache_read_input_tokens":5000,"output_tokens":320}}}
        {"type":"assistant","ccxImported":true,"cwd":"/Users/dev/projA","timestamp":"2026-12-26T01:01:00Z","message":{"id":"msg_imported","role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":9999,"output_tokens":999}}}
        """

        let events = TokenLogParsers.parseClaudeSessionLines(sample, sessionId: "sess-1")
        XCTAssertEqual(events.count, 1, "Multiple rows sharing msg_01 must collapse to 1 turn and skip ccxImported")
        XCTAssertEqual(events[0].uncachedInputTokens, 1000)
        XCTAssertEqual(events[0].cacheCreationTokens, 2000)
        XCTAssertEqual(events[0].cacheReadTokens, 5000)
        XCTAssertEqual(events[0].outputTokens, 320)
        XCTAssertEqual(events[0].projectPath, "/Users/dev/projA")
        XCTAssertNotNil(events[0].costUSD)
    }

    func testZstdTimeoutScalesWithCompressedSizeWithinBounds() {
        let mib = 1024 * 1024
        XCTAssertEqual(ZstdDecompressor.timeoutSeconds(forCompressedBytes: 0), 20)
        XCTAssertEqual(ZstdDecompressor.timeoutSeconds(forCompressedBytes: 320 * mib), 20)
        XCTAssertEqual(ZstdDecompressor.timeoutSeconds(forCompressedBytes: 2432 * mib), 152)
        XCTAssertEqual(ZstdDecompressor.timeoutSeconds(forCompressedBytes: 4096 * mib), 240)
    }

    func testCodexParserComputesMonotonicDeltaAndSkipsDuplicateTokenCounts() {
        let sample = """
        {"timestamp":"2026-12-26T02:00:00Z","type":"session_meta","payload":{"cwd":"/Users/dev/token_monitor","model":"gpt-5.3-codex"}}
        {"timestamp":"2026-12-26T02:00:05Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"output_tokens":500},"last_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"output_tokens":500}}}}
        {"timestamp":"2026-12-26T02:00:05Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"output_tokens":500},"last_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"output_tokens":500}}}}
        {"timestamp":"2026-12-26T02:01:10Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":25000,"cached_input_tokens":20000,"output_tokens":1100},"last_token_usage":{"input_tokens":15000,"cached_input_tokens":12000,"output_tokens":600}}}}
        """

        let events = TokenLogParsers.parseCodexRolloutLines(sample, sessionId: "rollout-1")
        XCTAssertEqual(events.count, 2, "Duplicate token_count emission must be ignored")
        XCTAssertEqual(events[0].uncachedInputTokens, 2000)
        XCTAssertEqual(events[0].cacheReadTokens, 8000)
        XCTAssertEqual(events[0].outputTokens, 500)

        XCTAssertEqual(events[1].uncachedInputTokens, 3000)
        XCTAssertEqual(events[1].cacheReadTokens, 12000)
        XCTAssertEqual(events[1].outputTokens, 600)
        XCTAssertEqual(events[1].projectPath, "/Users/dev/token_monitor")
    }

    func testAntigravityTranscriptDeduplicatesByStepIndexAndKeepsInputDisjointFromCache() {
        let sample = """
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-26T02:54:58Z","model":"gemini-4-carbon-high","input_tokens":30000,"cache_read_tokens":0,"output_tokens":1000}
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-26T02:54:59Z","model":"gemini-4-carbon-high","input_tokens":30000,"cache_read_tokens":0,"output_tokens":1000}
        {"step_index":7,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-26T02:55:11Z","model":"gemini-4-carbon-high","input_tokens":5000,"cache_read_tokens":30000,"output_tokens":800}
        """

        let events = TokenLogParsers.parseAntigravityTranscriptLines(sample, sessionId: "conv-uuid", projectPath: "/Users/dev/token_monitor")
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[1].uncachedInputTokens, 5000)
        XCTAssertEqual(events[1].cacheReadTokens, 30000)
        XCTAssertEqual(events[1].outputTokens, 800)
    }

    func testAntigravityHubQuotaTreatsOmittedRemainingFractionAsExhaustedZero() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)
        let reset = ISO8601DateFormatter().string(from: now.addingTimeInterval(3600))
        let json = """
        {
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  { "bucketId": "gemini-5h", "resetTime": "\(reset)" },
                  { "bucketId": "gemini-weekly", "remainingFraction": 0.65, "resetTime": "\(reset)" }
                ]
              }
            ]
          }
        }
        """

        let parsed = AntigravityQuotaCollector.parseHubQuotaJSON(Data(json.utf8), now: now)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.fiveHour?.usedPercent, 100.0, "Protobuf omits remainingFraction when 0.0; must parse as 100% used")
        XCTAssertEqual(parsed?.fiveHour?.level, .exhausted)
        XCTAssertEqual(parsed?.weekly?.usedPercent, 35.0)
        XCTAssertEqual(parsed?.weekly?.remainingPercent, 65.0)
    }

    func testPaceAssessmentDetectsFastAndComfortableBurnRates() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)
        // 4 hours left in a 5-hour window -> 20% elapsed; 60% used -> 3.0x pace -> fast
        let fastWin = QuotaWindow(
            label: "5h",
            durationSeconds: 5 * 3600,
            usedPercent: 60.0,
            resetsAt: now.addingTimeInterval(4 * 3600),
            now: now
        )
        XCTAssertEqual(fastWin.pace?.verdict, .fast)

        // 1 hour left in a 5-hour window -> 80% elapsed; 30% used -> 0.375x pace -> comfortable
        let calmWin = QuotaWindow(
            label: "5h",
            durationSeconds: 5 * 3600,
            usedPercent: 30.0,
            resetsAt: now.addingTimeInterval(1 * 3600),
            now: now
        )
        XCTAssertEqual(calmWin.pace?.verdict, .comfortable)
    }

    func testPricingCatalogHonorsDatePhasesAndReturnsNilForLocalOllamaModels() {
        let nov2026 = Date(timeIntervalSince1970: 1_795_000_000) // Pre 2026-12-01
        let dec2026 = Date(timeIntervalSince1970: 1_798_000_000) // Post 2026-12-01

        let ratePre = ModelPricingCatalog.rate(for: "gemini-4-carbon-high", at: nov2026)
        let ratePost = ModelPricingCatalog.rate(for: "gemini-4-carbon-high", at: dec2026)
        XCTAssertEqual(ratePre?.inputUSD, 2.00)
        XCTAssertEqual(ratePost?.inputUSD, 4.00)

        let localOllama = ModelPricingCatalog.estimateCostUSD(
            model: "qwen2.5-cap-check:0.5b",
            uncachedInputTokens: 50_000,
            cacheReadTokens: 0,
            outputTokens: 5_000
        )
        XCTAssertNil(localOllama, "Local/unknown models must never fabricate USD cost")
    }

    func testCcxMenuDataAndSmartRelayRecommendation() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)
        let menuJSON = """
        {
          "version": "0.2.16",
          "apps": ["claude", "codex", "antigravity"],
          "pending_history_repairs": 0,
          "projects": [
            {
              "cwd": "/Users/dev/token_monitor",
              "name": "token_monitor",
              "updated": "2m ago",
              "claude": [
                {
                  "id": "cld-123",
                  "title": "Build menu bar monitor",
                  "updated": "2m ago",
                  "status": "linked",
                  "cwd": "/Users/dev/token_monitor",
                  "links": {
                    "antigravity": { "id": "agy-999", "status": "updated" }
                  }
                }
              ],
              "codex": [],
              "antigravity": []
            }
          ]
        }
        """

        let quotas: [ProviderID: ProviderQuotaSnapshot] = [
            .claude: ProviderQuotaSnapshot(
                provider: .claude,
                isInstalled: true,
                fiveHour: QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: 94.0, resetsAt: now.addingTimeInterval(3600), now: now),
                weekly: nil,
                sourceName: "claude-code",
                updatedAt: now
            ),
            .codex: ProviderQuotaSnapshot(
                provider: .codex,
                isInstalled: true,
                fiveHour: QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: 55.0, resetsAt: now.addingTimeInterval(7200), now: now),
                weekly: nil,
                sourceName: "codex",
                updatedAt: now
            ),
            .antigravity: ProviderQuotaSnapshot(
                provider: .antigravity,
                isInstalled: true,
                fiveHour: QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: 15.0, resetsAt: now.addingTimeInterval(9000), now: now),
                weekly: nil,
                sourceName: "antigravity-hub",
                updatedAt: now
            )
        ]

        let snap = CcxBridgeActor.parseMenuDataJSON(Data(menuJSON.utf8), quotas: quotas, binaryPath: "/Users/dev/.local/bin/ccx", now: now)
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.projects.count, 1)
        XCTAssertEqual(snap?.projects[0].sessions[0].destinationBadge(to: "antigravity"), "↻")
        XCTAssertEqual(snap?.projects[0].sessions[0].destinationBadge(to: "codex"), "○")
        XCTAssertEqual(snap?.smartRecommendation?.fromApp, "claude")
        XCTAssertEqual(snap?.smartRecommendation?.toApp, "antigravity", "Should recommend Antigravity (85% left) over Codex (45% left)")
    }

    func testByteSkimmerIgnoresEscapedPlannerResponseAndNestedToolUseIds() {
        // 1. Antigravity GENERIC tool result whose content string contains escaped \"PLANNER_RESPONSE\" and fake token fields
        let agyAdversarial = """
        {"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-12-26T02:55:10Z","content":"read file snippet: {\\"type\\":\\"PLANNER_RESPONSE\\",\\"input_tokens\\":999999,\\"output_tokens\\":888888}"}
        {"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-26T02:55:12Z","model":"gemini-4-carbon-high","input_tokens":1200,"cache_read_tokens":4000,"output_tokens":300}
        """
        let agyEvents = TokenLogParsers.parseAntigravityTranscriptLines(agyAdversarial, sessionId: "adv-agy")
        XCTAssertEqual(agyEvents.count, 1, "Escaped PLANNER_RESPONSE inside content string must never count as a model step")
        XCTAssertEqual(agyEvents[0].uncachedInputTokens, 1200)

        // 2. Claude assistant message containing nested tool_use with its own `"id": "toolu_..."` across two streaming chunks of the same `msg_real`
        let claudeAdversarial = """
        {"type":"assistant","cwd":"/Users/dev/app","timestamp":"2026-12-26T03:00:01Z","message":{"id":"msg_real","role":"assistant","model":"claude-opus-4-6","content":[{"type":"tool_use","id":"toolu_A","name":"Bash","input":{"cmd":"echo \\"usage\\""}}],"usage":{"input_tokens":500,"cache_read_input_tokens":2000,"output_tokens":50}}}
        {"type":"assistant","cwd":"/Users/dev/app","timestamp":"2026-12-26T03:00:03Z","message":{"id":"msg_real","role":"assistant","model":"claude-opus-4-6","content":[{"type":"tool_use","id":"toolu_B","name":"Read","input":{}}],"usage":{"input_tokens":500,"cache_read_input_tokens":2000,"output_tokens":180}}}
        """
        let claudeEvents = TokenLogParsers.parseClaudeSessionLines(claudeAdversarial, sessionId: "adv-cld")
        XCTAssertEqual(claudeEvents.count, 1, "Nested tool_use.id inside content[] must not overwrite message.id deduplication")
        XCTAssertEqual(claudeEvents[0].outputTokens, 180)
    }

    func testMagpieQuotasParsingFiltersNativeStaleTextAndNegativeBalancesWhileKeepingFutureMonthlyWindows() {
        // Anchor: 2026-12-26T18:45:00+08:00
        let now = ProviderRegistry.parseFlexibleISO8601("2026-12-26T18:45:00+08:00")!

        let sample = """
        {
          "claude/user@example.com": {
            "at": "2026-12-26T18:44:00+08:00",
            "quota": {
              "provider": "claude",
              "name": "Claude",
              "windows": [{ "name": "5 hours", "used": 25 }]
            }
          },
          "codex/user@example.com": {
            "at": "2026-12-26T18:44:00+08:00",
            "quota": {
              "provider": "codex",
              "name": "ChatGPT",
              "windows": [{ "name": "5 hours", "used": 10 }]
            }
          },
          "antigravity/user@example.com": {
            "at": "2026-12-26T18:44:00+08:00",
            "quota": {
              "provider": "antigravity",
              "name": "Antigravity",
              "windows": [{ "name": "5 hours", "used": 5 }]
            }
          },
          "agy-cli/user@example.com": {
            "at": "2026-12-26T18:44:00+08:00",
            "quota": {
              "provider": "agy-cli",
              "name": "Antigravity CLI",
              "windows": [{ "name": "Gemini", "used": 12 }]
            }
          },
          "ai-studio/user@example.com": {
            "at": "2026-12-26T18:44:00+08:00",
            "quota": {
              "provider": "ai-studio",
              "name": "Google AI Studio",
              "windows": [{ "name": "Proxy", "used": 0, "display": "Direct", "text": true }]
            }
          },
          "grok/user@example.com": {
            "at": "2026-12-26T18:44:36.294949+08:00",
            "quota": {
              "provider": "grok",
              "name": "Grok",
              "user": "user@example.com",
              "windows": [
                { "name": "7 days", "used": 9, "resetsAt": "2026-12-31T18:56:17.204Z" }
              ],
              "readAt": "2026-12-26T18:44:36.294946+08:00"
            }
          },
          "zcode/dev@example.com": {
            "at": "2026-12-26T18:44:40.551414+08:00",
            "quota": {
              "provider": "zcode",
              "name": "ZCode",
              "plan": "GLM Coding Lite",
              "user": "dev@example.com",
              "windows": [
                { "name": "5 hours", "used": 0 },
                { "name": "MCP · Month", "used": 0, "resetsAt": "2027-01-18T12:12:54.999Z", "display": "0 / 100", "limit": 100, "aside": true }
              ],
              "readAt": "2026-12-26T18:44:40.55141+08:00"
            }
          },
          "mistral/plan-free": {
            "at": "2026-12-08T13:39:34.01412+08:00",
            "quota": {
              "provider": "mistral",
              "name": "Mistral",
              "plan": "Free",
              "user": "mistral-user",
              "windows": [
                { "name": "Month", "used": 10.19, "resetsAt": "2027-01-01T00:00:00Z", "amount": 1.02, "limit": 10, "unit": "USD" },
                { "name": "Requests from magpie", "used": 0, "display": "Count toward API", "text": true, "aside": true }
              ],
              "readAt": "2026-12-08T13:39:34.014118+08:00"
            }
          },
          "deepseek/balance-positive": {
            "at": "2026-12-25T16:44:11.532848+08:00",
            "quota": {
              "provider": "deepseek",
              "name": "DeepSeek",
              "windows": [],
              "balance": "¥3.67 · $0.00",
              "readAt": "2026-12-25T16:44:11.532838+08:00"
            }
          },
          "deepseek/balance-negative": {
            "at": "2026-12-25T16:44:11.532848+08:00",
            "quota": {
              "provider": "deepseek",
              "name": "DeepSeek",
              "windows": [],
              "balance": "¥-0.01",
              "readAt": "2026-12-25T16:44:11.532838+08:00"
            }
          },
          "workbuddy/old-stale": {
            "at": "2026-10-14T02:46:59.738199-07:00",
            "quota": {
              "provider": "workbuddy",
              "name": "WorkBuddy",
              "windows": [
                { "name": "Credits", "used": 17.0, "display": "102 / 600", "amount": 102, "limit": 600, "unit": "credits" }
              ],
              "readAt": "2026-10-14T02:46:59.738196-07:00"
            }
          }
        }
        """

        let snaps = MagpieQuotasAdapter.parseQuotasJSON(Data(sample.utf8), now: now)
        let keys = Set(snaps.map(\.providerKey))

        // Native providers + ai-studio + stale >7d without future reset + negative balance must be excluded
        XCTAssertFalse(keys.contains("claude"))
        XCTAssertFalse(keys.contains("codex"))
        XCTAssertFalse(keys.contains("antigravity"))
        XCTAssertFalse(keys.contains("agy-cli"))
        XCTAssertFalse(keys.contains("ai-studio"))
        XCTAssertFalse(keys.contains("workbuddy"))
        XCTAssertEqual(snaps.count, 4, "Should surface DeepSeek(positive), Grok, Mistral(future reset), and ZCode")

        let grok = snaps.first(where: { $0.providerKey == "grok" })
        XCTAssertEqual(grok?.displayName, "Grok")
        XCTAssertEqual(grok?.accountLabel, "user@example.com")
        XCTAssertEqual(grok?.metrics.count, 1)
        XCTAssertEqual(grok?.metrics[0].kind, .percentWindow)
        XCTAssertEqual(grok?.metrics[0].label, "7d")
        XCTAssertEqual(grok?.metrics[0].usedPercent, 9.0)
        XCTAssertTrue(grok?.hasActiveUsage ?? false)

        let zcode = snaps.first(where: { $0.providerKey == "zcode" })
        XCTAssertEqual(zcode?.planName, "GLM Coding Lite")
        XCTAssertEqual(zcode?.metrics.count, 2)
        XCTAssertEqual(zcode?.metrics[0].label, "5h")
        XCTAssertEqual(zcode?.metrics[1].kind, .countQuota)
        XCTAssertEqual(zcode?.metrics[1].formattedValue, "0 / 100")

        let mistral = snaps.first(where: { $0.providerKey == "mistral" })
        XCTAssertEqual(mistral?.metrics.count, 1, "text: true window must be filtered out while future monthly window is preserved")
        XCTAssertEqual(mistral?.metrics[0].kind, .countQuota)
        XCTAssertEqual(mistral?.metrics[0].formattedValue, "$1.02 / $10")

        let deepseek = snaps.first(where: { $0.providerKey == "deepseek" })
        XCTAssertEqual(deepseek?.id, "magpie:deepseek/balance-positive")
        XCTAssertEqual(deepseek?.metrics.count, 1)
        XCTAssertEqual(deepseek?.metrics[0].kind, .balance)
        XCTAssertEqual(deepseek?.metrics[0].formattedValue, "¥3.67 · $0.00")
        XCTAssertTrue(deepseek?.hasActiveUsage ?? false)

        // Custom provider deduplication must suppress Magpie DeepSeek when manual DeepSeek config is enabled
        let customDS = CustomProviderConfig(id: "ds-1", kind: .deepseek, displayName: "DeepSeek")
        let deduped = ProviderRegistry.deduplicateSnapshots(snaps, customProviders: [customDS])
        XCTAssertFalse(deduped.contains(where: { $0.id == "magpie:deepseek/balance-positive" }))
        XCTAssertEqual(deduped.count, 3)
    }

    func testDeepSeekOpenRouterAndCustomHTTPAdaptersMapJSONCorrectly() {
        let now = Date(timeIntervalSince1970: 1_798_250_000)

        // 1. DeepSeek balance API
        let dsCfg = CustomProviderConfig(id: "ds-main", kind: .deepseek, displayName: "DeepSeek", accountLabel: "work")
        let dsJSON = """
        {
          "is_available": true,
          "balance_infos": [
            { "currency": "CNY", "total_balance": "36.73", "granted_balance": "0.00", "topped_up_balance": "36.73" },
            { "currency": "USD", "total_balance": "0.00", "granted_balance": "0.00", "topped_up_balance": "0.00" }
          ]
        }
        """
        let dsSnap = DeepSeekBalanceAdapter.parseBalanceJSON(Data(dsJSON.utf8), config: dsCfg, now: now)
        XCTAssertNotNil(dsSnap)
        XCTAssertEqual(dsSnap?.providerKey, "deepseek")
        XCTAssertEqual(dsSnap?.accountLabel, "work")
        XCTAssertEqual(dsSnap?.metrics.first?.kind, .balance)
        XCTAssertEqual(dsSnap?.metrics.first?.formattedValue, "¥36.73")
        XCTAssertEqual(dsSnap?.metrics.first?.level, .ok)
        XCTAssertTrue(dsSnap?.hasActiveUsage ?? false)

        let dsZeroJSON = """
        {
          "is_available": false,
          "balance_infos": [{ "currency": "CNY", "total_balance": "0.00" }]
        }
        """
        let dsZeroSnap = DeepSeekBalanceAdapter.parseBalanceJSON(Data(dsZeroJSON.utf8), config: dsCfg, now: now)
        XCTAssertEqual(dsZeroSnap?.metrics.first?.level, .exhausted)
        XCTAssertFalse(dsZeroSnap?.hasActiveUsage ?? true, "Zero balance must not count as active usage")

        // 2. OpenRouter credits API
        let orCfg = CustomProviderConfig(id: "or-main", kind: .openRouter, displayName: "OpenRouter")
        let orJSON = """
        {
          "data": {
            "total_credits": 25.0,
            "total_usage": 6.25
          }
        }
        """
        let orSnap = OpenRouterCreditsAdapter.parseCreditsJSON(Data(orJSON.utf8), config: orCfg, now: now)
        XCTAssertNotNil(orSnap)
        XCTAssertEqual(orSnap?.providerKey, "openrouter")
        XCTAssertEqual(orSnap?.metrics.count, 2)
        XCTAssertEqual(orSnap?.metrics[0].kind, .balance)
        XCTAssertEqual(orSnap?.metrics[0].formattedValue, "$18.75")
        XCTAssertEqual(orSnap?.metrics[0].usedPercent ?? -1, 25.0, accuracy: 0.01)
        XCTAssertEqual(orSnap?.metrics[1].kind, .percentWindow)
        XCTAssertEqual(orSnap?.metrics[1].formattedValue, "$6.25 / $25.00")
        XCTAssertTrue(orSnap?.hasActiveUsage ?? false)

        // 3. Generic Custom HTTP endpoint (OpenAI billing / OneAPI style)
        let customCfg = CustomProviderConfig(id: "proxy-1", kind: .customHTTP, displayName: "My Gateway", endpointURL: "https://gw.example.com/quota")
        let customJSON = """
        {
          "total_granted": 50.0,
          "total_used": 46.0,
          "currency": "USD"
        }
        """
        let customSnap = CustomHTTPProviderAdapter.parseGenericQuotaJSON(Data(customJSON.utf8), config: customCfg, now: now)
        XCTAssertNotNil(customSnap)
        XCTAssertEqual(customSnap?.metrics.first?.kind, .balance)
        XCTAssertEqual(customSnap?.metrics.first?.formattedValue, "$46.00 / $50.00")
        XCTAssertEqual(customSnap?.metrics.first?.level, .critical)
        XCTAssertTrue(customSnap?.hasActiveUsage ?? false)
    }

    func testProviderHasActiveUsageAndBackwardCompatibleAppPreferencesDecoding() throws {
        let now = Date(timeIntervalSince1970: 1_798_250_000)

        let idleNative = ProviderQuotaSnapshot(
            provider: .claude,
            isInstalled: true,
            fiveHour: nil,
            weekly: nil,
            sourceName: "claude",
            updatedAt: now
        )
        XCTAssertFalse(idleNative.hasActiveUsage)

        let activeNativeWindow = ProviderQuotaSnapshot(
            provider: .codex,
            isInstalled: true,
            fiveHour: QuotaWindow(label: "5h", durationSeconds: 18000, usedPercent: 12.0, resetsAt: now.addingTimeInterval(3600), now: now),
            weekly: nil,
            sourceName: "codex",
            updatedAt: now
        )
        XCTAssertTrue(activeNativeWindow.hasActiveUsage)

        let activeAgyx = ProviderQuotaSnapshot(
            provider: .antigravity,
            isInstalled: true,
            fiveHour: nil,
            weekly: nil,
            agyxAccounts: [
                AgyxAccountQuota(
                    accountKey: "acc-1",
                    indexNumber: 1,
                    email: "a@example.com",
                    alias: nil,
                    isCurrent: true,
                    fiveHourUsedPercent: 20.0,
                    fiveHourResetsAt: now.addingTimeInterval(3600),
                    weeklyUsedPercent: nil,
                    weeklyResetsAt: nil
                )
            ],
            sourceName: "agyx",
            updatedAt: now
        )
        XCTAssertTrue(activeAgyx.hasActiveUsage)

        // Legacy AppPreferences JSON lacking the 4 new extensible-provider fields
        let legacyJSON = """
        {
          "language": "zh-Hans",
          "appearance": "dark",
          "menuBarStyle": "twoLinePills",
          "quotaMetricMode": "remaining",
          "pinnedProviders": ["claude", "codex"],
          "useSystemMenuBarTextColor": false,
          "warningThresholdPercent": 75.0,
          "criticalThresholdPercent": 90.0,
          "showFloatingAlertPopup": true,
          "refreshIntervalSeconds": 60
        }
        """
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.language, .chinese)
        XCTAssertEqual(decoded.appearance, .dark)
        XCTAssertEqual(decoded.accentColor, .theme, "Legacy preferences without accentColor must default to .theme")
        XCTAssertEqual(decoded.relayViewMode, .byProject, "Legacy preferences without relayViewMode must default to .byProject")
        XCTAssertTrue(decoded.showOnlyActiveProviders)
        XCTAssertTrue(decoded.syncMagpieQuotas)
        XCTAssertTrue(decoded.customProviders.isEmpty)
        XCTAssertTrue(decoded.disabledExtraProviderIDs.isEmpty)
        XCTAssertTrue(decoded.hiddenNativeProviders.isEmpty)

        // All 10 Clocker-style themes & 4 accent modes round-trip cleanly via Codable
        XCTAssertEqual(AppearanceThemeMode.allCases.count, 10)
        XCTAssertEqual(AccentColorPreference.allCases.count, 4)
        for theme in AppearanceThemeMode.allCases {
            for accent in AccentColorPreference.allCases {
                var prefs = AppPreferences.default
                prefs.appearance = theme
                prefs.accentColor = accent
                let encoded = try JSONEncoder().encode(prefs)
                let roundTripped = try JSONDecoder().decode(AppPreferences.self, from: encoded)
                XCTAssertEqual(roundTripped.appearance, theme)
                XCTAssertEqual(roundTripped.accentColor, accent)
            }
        }
    }

    func testQuotaMonitorActorRefreshExtraProvidersMakesZeroKeychainCallsWhenNoCustomProvidersConfigured() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokenbar-extra-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let magpieURL = tempDir.appendingPathComponent("quotas.json")
        let freshISO = ISO8601DateFormatter().string(from: Date())
        let futureISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(86_400))
        let magpieJSON = """
        {
          "grok/test@example.com": {
            "at": "\(freshISO)",
            "quota": {
              "provider": "grok",
              "name": "Grok",
              "user": "test@example.com",
              "windows": [{ "name": "7 days", "used": 14, "resetsAt": "\(futureISO)" }],
              "readAt": "\(freshISO)"
            }
          },
          "zcode/test@example.com": {
            "at": "\(freshISO)",
            "quota": {
              "provider": "zcode",
              "name": "ZCode",
              "windows": [{ "name": "5 hours", "used": 5 }],
              "readAt": "\(freshISO)"
            }
          }
        }
        """
        try Data(magpieJSON.utf8).write(to: magpieURL)

        final class LookupCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let counter = LookupCounter()
        let actor = QuotaMonitorActor(
            cacheDirectory: tempDir,
            magpieQuotasURL: magpieURL,
            secretLookup: { _ in
                counter.increment()
                return nil
            }
        )

        var prefs = AppPreferences.default
        prefs.disabledExtraProviderIDs = ["zcode"]
        let visible = await actor.refreshExtraProviders(preferences: prefs, forceSlowCLI: false)

        XCTAssertEqual(counter.count, 0, "Empty customProviders must make zero Keychain lookups")
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(visible[0].providerKey, "grok")

        let allDiscovered = await actor.allDiscoveredExtraProviders()
        XCTAssertEqual(allDiscovered.count, 2, "allDiscoveredExtraProviders must retain disabled Magpie providers for Settings toggles")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("extra-quotas-cache-v1.json").path))
    }

    func testAntigravityMultiAccountLiveHubMergePreventsCrossAccountResetTimeContamination() {
        let now = ProviderRegistry.parseFlexibleISO8601("2026-12-26T14:59:00Z")!

        // Simulate stale `agyx ls` + `agyx usage --json` where alice was still marked current `*`,
        // right after the user switched the running Antigravity Hub to bob.
        let lsOutput = """
        * 1  alice@example.com     alice
          2  bob@example.com       bob
        """

        let agyxUsageJSON = """
        [
          {
            "email": "alice@example.com",
            "tier": "Google AI Ultra",
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  { "bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.736, "resetTime": "2027-01-02T03:50:26Z" },
                  { "bucketId": "gemini-5h", "window": "5h", "remainingFraction": 1.0, "resetTime": "2026-12-26T19:47:27Z" }
                ]
              },
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  { "bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 1.0 },
                  { "bucketId": "3p-5h", "window": "5h", "remainingFraction": 1.0 }
                ]
              }
            ]
          },
          {
            "email": "bob@example.com",
            "tier": "Google AI Ultra",
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  { "bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.56, "resetTime": "2026-12-27T02:32:26Z" },
                  { "bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.99, "resetTime": "2026-12-26T19:50:34Z" }
                ]
              },
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  { "bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 0.85, "resetTime": "2027-01-02T03:33:40Z" },
                  { "bucketId": "3p-5h", "window": "5h", "remainingFraction": 1.0 }
                ]
              }
            ]
          }
        ]
        """

        let accounts = AntigravityQuotaCollector.parseAgyxUsageJSON(Data(agyxUsageJSON.utf8), lsOutput: lsOutput)
        XCTAssertEqual(accounts.count, 2)
        XCTAssertTrue(accounts[0].isCurrent)
        XCTAssertFalse(accounts[1].isCurrent)

        let userStatusJSON = """
        {
          "userStatus": {
            "email": "bob@example.com",
            "planStatus": { "planInfo": { "planName": "Pro" } }
          }
        }
        """
        let identity = AntigravityQuotaCollector.parseHubUserStatus(Data(userStatusJSON.utf8))
        XCTAssertEqual(identity.email, "bob@example.com")

        let liveHubJSON = """
        {
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  { "bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.545, "resetTime": "2026-12-27T02:32:26Z" },
                  { "bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.96, "resetTime": "2026-12-26T19:50:34Z" }
                ]
              },
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  { "bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 0.853, "resetTime": "2027-01-02T03:33:40Z" },
                  { "bucketId": "3p-5h", "window": "5h", "remainingFraction": 1.0 }
                ]
              }
            ]
          }
        }
        """

        let hub = AntigravityQuotaCollector.parseHubQuotaJSON(
            Data(liveHubJSON.utf8),
            userEmail: identity.email,
            planName: identity.planName,
            now: now
        )
        XCTAssertNotNil(hub)

        let merged = AntigravityQuotaCollector.mergeLiveHub(hub, into: accounts)
        let alice = merged.accounts.first(where: { $0.email == "alice@example.com" })!
        let bob = merged.accounts.first(where: { $0.email == "bob@example.com" })!

        // Active account flips to bob (matching live Hub) and receives fresh Hub buckets
        XCTAssertTrue(bob.isCurrent)
        XCTAssertEqual(merged.activeAccount?.email, "bob@example.com")
        XCTAssertEqual(bob.fiveHourUsedPercent ?? -1, 4.0, accuracy: 0.1)
        XCTAssertEqual(bob.weeklyUsedPercent ?? -1, 45.5, accuracy: 0.1)
        XCTAssertEqual(bob.weeklyResetsAt, AntigravityQuotaCollector.parseISO("2026-12-27T02:32:26Z"))

        // alice MUST NOT be contaminated by bob's Hub data or reset times!
        XCTAssertFalse(alice.isCurrent)
        XCTAssertEqual(alice.fiveHourUsedPercent ?? -1, 0.0, accuracy: 0.1)
        XCTAssertEqual(alice.fiveHourResetsAt, AntigravityQuotaCollector.parseISO("2026-12-26T19:47:27Z"))
        XCTAssertEqual(alice.weeklyUsedPercent ?? -1, 26.4, accuracy: 0.1)
        XCTAssertEqual(alice.weeklyResetsAt, AntigravityQuotaCollector.parseISO("2027-01-02T03:50:26Z"))
        XCTAssertNil(alice.buckets.first(where: { $0.groupName.contains("Claude") && $0.windowLabel == "7d" })?.resetsAt)

        // Fallback when Hub email is unavailable: matches uniquely by resetTime without contaminating alice
        let hubWithoutEmail = AntigravityQuotaCollector.parseHubQuotaJSON(Data(liveHubJSON.utf8), userEmail: nil, now: now)
        let mergedByReset = AntigravityQuotaCollector.mergeLiveHub(hubWithoutEmail, into: accounts)
        XCTAssertEqual(mergedByReset.activeAccount?.email, "bob@example.com")
        XCTAssertEqual(
            mergedByReset.accounts.first(where: { $0.email == "alice@example.com" })?.weeklyResetsAt,
            AntigravityQuotaCollector.parseISO("2027-01-02T03:50:26Z")
        )

        // Authoritative Keychain slot takes precedence over a lagging local Hub daemon:
        // Hub still reports bob, while Keychain slot already switched to alice.
        // bob gets its own Hub buckets updated, but alice stays `isCurrent` and `activeAccount`.
        let mergedWithAuthSlot = AntigravityQuotaCollector.mergeLiveHub(
            hub,
            into: accounts,
            authoritativeEmail: "alice@example.com"
        )
        let authAlice = mergedWithAuthSlot.accounts.first(where: { $0.email == "alice@example.com" })!
        let authBob = mergedWithAuthSlot.accounts.first(where: { $0.email == "bob@example.com" })!
        XCTAssertTrue(authAlice.isCurrent)
        XCTAssertFalse(authBob.isCurrent)
        XCTAssertEqual(mergedWithAuthSlot.activeAccount?.email, "alice@example.com")
        XCTAssertEqual(authBob.fiveHourUsedPercent ?? -1, 4.0, accuracy: 0.1)
        XCTAssertEqual(authAlice.fiveHourUsedPercent ?? -1, 0.0, accuracy: 0.1)
    }

    func testTooltipResetAndSyncFormatters() {
        var cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        cal.timeZone = tz

        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 2, minute: 30, second: 15))!
        let sameDayReset = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 7, minute: 45, second: 0))!
        let nextDayReset = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 14, minute: 5, second: 0))!

        XCTAssertNil(L10n.formatResetTime(to: nil, now: now, calendar: cal, timeZone: tz, lang: .chinese))
        XCTAssertEqual(
            L10n.formatResetTime(to: sameDayReset, now: now, calendar: cal, timeZone: tz, lang: .chinese),
            "预计 07:45 重置"
        )
        XCTAssertEqual(
            L10n.formatResetTime(to: sameDayReset, now: now, calendar: cal, timeZone: tz, lang: .english),
            "Resets at 07:45"
        )
        XCTAssertEqual(
            L10n.formatResetTime(to: nextDayReset, now: now, calendar: cal, timeZone: tz, lang: .chinese),
            "预计 12月28日 14:05 重置"
        )
        XCTAssertEqual(
            L10n.formatResetTime(to: nextDayReset, now: now, calendar: cal, timeZone: tz, lang: .english),
            "Resets Dec 28, 14:05"
        )

        XCTAssertEqual(L10n.formatRefreshInterval(30, lang: .chinese), "30 秒")
        XCTAssertEqual(L10n.formatRefreshInterval(60, lang: .chinese), "1 分钟")
        XCTAssertEqual(L10n.formatRefreshInterval(120, lang: .english), "2m")

        XCTAssertEqual(
            L10n.formatSyncTooltip(lastUpdatedAt: .distantPast, refreshIntervalSeconds: 60, timeZone: tz, lang: .chinese),
            "正在同步配额与用量数据…"
        )
        XCTAssertEqual(
            L10n.formatSyncTooltip(lastUpdatedAt: now, refreshIntervalSeconds: 60, timeZone: tz, lang: .chinese),
            "上次同步 02:30:15 · 每 1 分钟自动刷新"
        )
        XCTAssertEqual(
            L10n.formatSyncTooltip(lastUpdatedAt: now, refreshIntervalSeconds: 30, timeZone: tz, lang: .english),
            "Last synced 02:30:15 · Every 30s"
        )
    }

    func testUnifiedQuotaSubtitleAndWindowLabelFormatting() {
        // Window label localization
        XCTAssertEqual(L10n.localizedWindowLabel("7d", lang: .chinese), "7d")
        XCTAssertEqual(L10n.localizedWindowLabel("MCP · Month", lang: .chinese), "MCP 月度")
        XCTAssertEqual(L10n.localizedWindowLabel("MCP · Month", lang: .english), "MCP · Monthly")
        XCTAssertEqual(L10n.localizedWindowLabel("Month", lang: .chinese), "月度")
        XCTAssertEqual(L10n.localizedWindowLabel("Balance", lang: .chinese), "余额")

        // Dual window (ChatGPT / Antigravity): remaining & used modes
        XCTAssertEqual(
            L10n.formatQuotaSubtitle(
                primaryLabel: "5h",
                secondaryLabel: "7d",
                secondaryUsedPercent: 15.0,
                secondaryFormattedValue: nil,
                isBalanceOnly: false,
                metricMode: .remaining,
                lang: .chinese
            ),
            "7d 剩余 85%"
        )
        XCTAssertEqual(
            L10n.formatQuotaSubtitle(
                primaryLabel: "5h",
                secondaryLabel: "7d",
                secondaryUsedPercent: 15.0,
                secondaryFormattedValue: nil,
                isBalanceOnly: false,
                metricMode: .used,
                lang: .english
            ),
            "7d 15% used"
        )

        // Single window (Grok): consistent concise period label
        XCTAssertEqual(
            L10n.formatQuotaSubtitle(
                primaryLabel: "7d",
                secondaryLabel: nil,
                secondaryUsedPercent: nil,
                secondaryFormattedValue: nil,
                isBalanceOnly: false,
                metricMode: .remaining,
                lang: .chinese
            ),
            "7d 周期"
        )

        // ZCode secondary MCP Month with countQuota formattedValue: prefers unified percentage metricMode
        XCTAssertEqual(
            L10n.formatQuotaSubtitle(
                primaryLabel: "5h",
                secondaryLabel: "MCP · Month",
                secondaryUsedPercent: 0.0,
                secondaryFormattedValue: "0 / 100",
                isBalanceOnly: false,
                metricMode: .remaining,
                lang: .chinese
            ),
            "MCP 月度 剩余 100%"
        )
        XCTAssertEqual(
            L10n.formatQuotaSubtitle(
                primaryLabel: "5h",
                secondaryLabel: "MCP · Month",
                secondaryUsedPercent: 25.0,
                secondaryFormattedValue: "25 / 100",
                isBalanceOnly: false,
                metricMode: .used,
                lang: .chinese
            ),
            "MCP 月度 已用 25%"
        )

        // Balance-only provider
        XCTAssertEqual(
            L10n.formatQuotaSubtitle(
                primaryLabel: nil,
                secondaryLabel: nil,
                secondaryUsedPercent: nil,
                secondaryFormattedValue: nil,
                isBalanceOnly: true,
                metricMode: .remaining,
                lang: .chinese
            ),
            "API 余额"
        )
    }

    func testQuotaThresholdReevaluationUpdatesLevelsWithoutCorruptingLimitHitOrBalance() {
        let now = Date()
        let w85 = QuotaWindow(label: "5h", durationSeconds: 18_000, usedPercent: 85.0, resetsAt: now.addingTimeInterval(3600), nearThreshold: 90.0, warnThreshold: 75.0, now: now)
        let wHit = QuotaWindow(label: "7d", durationSeconds: 604_800, usedPercent: 40.0, resetsAt: now.addingTimeInterval(7200), limitHit: true, nearThreshold: 90.0, warnThreshold: 75.0, now: now)
        XCTAssertEqual(w85.level, .warning)
        XCTAssertEqual(wHit.level, .exhausted)

        let snap = ProviderQuotaSnapshot(provider: .claude, isInstalled: true, fiveHour: w85, weekly: wHit, sourceName: "test", updatedAt: now)
        let tighter = snap.withThresholds(nearThreshold: 80.0, warnThreshold: 75.0, now: now)
        XCTAssertEqual(tighter.fiveHour?.level, .critical)
        XCTAssertEqual(tighter.weekly?.level, .exhausted, "Explicit limitHit exhaustion must survive threshold changes")

        let looser = tighter.withThresholds(nearThreshold: 95.0, warnThreshold: 75.0, now: now)
        XCTAssertEqual(looser.fiveHour?.level, .warning)
        XCTAssertEqual(looser.weekly?.level, .exhausted)

        let ext = ExternalProviderSnapshot(
            id: "ext:test", providerKey: "deepseek", kind: .deepseek, displayName: "DeepSeek",
            metrics: [
                ProviderMetricLine(label: "5h", kind: .percentWindow, usedPercent: 85.0, level: .warning),
                ProviderMetricLine(label: "Balance", kind: .balance, amount: 0.5, formattedValue: "$0.50", level: .critical)
            ],
            sourceName: "test", updatedAt: now
        )
        let extTighter = ext.withThresholds(nearThreshold: 80.0, warnThreshold: 75.0)
        XCTAssertEqual(extTighter.metrics[0].level, .critical)
        XCTAssertEqual(extTighter.metrics[1].level, .critical, "Balance metric level must not be altered by percent thresholds")
    }

    func testEffectiveWindowPromotesTighterWeeklyWindowOverHealthyFiveHour() {
        let now = Date()
        let ok5h = QuotaWindow(label: "5h", durationSeconds: 18_000, usedPercent: 10.0, resetsAt: now.addingTimeInterval(3600), nearThreshold: 90.0, warnThreshold: 75.0, now: now)
        let crit7d = QuotaWindow(label: "7d", durationSeconds: 604_800, usedPercent: 95.0, resetsAt: now.addingTimeInterval(86_400), nearThreshold: 90.0, warnThreshold: 75.0, now: now)
        let snap = ProviderQuotaSnapshot(provider: .claude, isInstalled: true, fiveHour: ok5h, weekly: crit7d, sourceName: "test", updatedAt: now)
        XCTAssertEqual(snap.effectiveWindow?.label, "7d")
        XCTAssertEqual(snap.effectiveWindow?.level, .critical)

        let ok7d = QuotaWindow(label: "7d", durationSeconds: 604_800, usedPercent: 20.0, resetsAt: now.addingTimeInterval(86_400), nearThreshold: 90.0, warnThreshold: 75.0, now: now)
        let healthy = ProviderQuotaSnapshot(provider: .claude, isInstalled: true, fiveHour: ok5h, weekly: ok7d, sourceName: "test", updatedAt: now)
        XCTAssertEqual(healthy.effectiveWindow?.label, "5h")
    }

    func testCompactTokenBoundaryPromotionAndUnifiedCostFormatting() {
        XCTAssertEqual(L10n.formatCompactTokens(999_999, lang: .english), "1.0M")
        XCTAssertEqual(L10n.formatCompactTokens(999_999_999, lang: .english), "1.00B")
        XCTAssertEqual(L10n.formatCompactTokens(99_999_999, lang: .chinese), "1.00亿")

        XCTAssertEqual(L10n.formatCost(150.42, currency: .usd), "$150.42")
        XCTAssertEqual(L10n.formatGroupedCost(150.42, currency: .usd), "$150.42")
        XCTAssertEqual(L10n.formatGroupedCost(Double.nan, currency: .usd), "$0.00")
        XCTAssertEqual(L10n.formatGroupedCost(Double.infinity, currency: .cny), "¥0.00")
        XCTAssertEqual(L10n.formatGroupedCost(0.002, currency: .usd), "<$0.01")
    }

    func testLocalizedLabelsPlanNamesAndSmartPasteRegressionFixes() async {
        XCTAssertEqual(L10n.localizedWindowLabel("Topped up", lang: .chinese), "充值余额")
        XCTAssertEqual(L10n.localizedWindowLabel("Granted", lang: .chinese), "赠送额度")
        XCTAssertEqual(L10n.localizedWindowLabel("Premium", lang: .chinese), "高级请求")
        XCTAssertEqual(L10n.localizedWindowLabel("Window 2", lang: .chinese), "窗口 2")
        XCTAssertEqual(L10n.localizedPlanName("Unavailable", lang: .chinese), "暂不可用")
        XCTAssertEqual(L10n.localizedSourceName("deepseek-api", lang: .chinese), "DeepSeek API")
        XCTAssertEqual(L10n.formatQuotaSubtitle(primaryLabel: "Month", secondaryLabel: nil, secondaryUsedPercent: nil, secondaryFormattedValue: nil, isBalanceOnly: false, metricMode: .remaining, lang: .chinese), "月度")

        // Smart paste: platform.kimi.com -> Moonshot, github.com -> Copilot
        let kimiPlatform = ProviderPresetCatalog.detectFromPastedText("https://platform.kimi.com/console/api-keys sk-test123")
        XCTAssertEqual(kimiPlatform?.kind, .moonshot)
        let copilotURL = ProviderPresetCatalog.detectFromPastedText("https://api.github.com/copilot_internal/user gho_test123456")
        XCTAssertEqual(copilotURL?.kind, .copilot)

        // Custom HTTP placeholder must be pure English in EN mode
        let customHTTP = ProviderPresetCatalog.descriptor(for: .customHTTP)
        XCTAssertFalse(customHTTP?.primaryKeyPlaceholder(lang: .english).contains("可留空") ?? true)
        XCTAssertTrue(customHTTP?.primaryKeyPlaceholder(lang: .chinese).contains("可留空") ?? false)

        // Copilot local mode precedes stale Keychain secret
        let copilotCfg = CustomProviderConfig(id: "cop-local", kind: .copilot, displayName: "Copilot", regionID: "local")
        let adapter = CopilotQuotaAdapter(
            config: copilotCfg,
            secretLookup: { _ in "stale-keychain-token" },
            localCredentialLookup: { nil }
        )
        XCTAssertFalse(adapter.hasLocalCredentials(), "Copilot local mode must NOT fall back to stale Keychain secret")

        // Claude OAuth exchange rejects mismatched CSRF state
        let session = ClaudeOAuthSession(authURL: URL(string: "https://claude.ai")!, verifier: "verif", state: "expected-state")
        do {
            _ = try await ClaudeOAuthClient.exchangeCode(rawCodeInput: "code123#wrong-state", sessionState: session)
            XCTFail("Expected CSRF state mismatch error")
        } catch let err as ProviderOAuthError {
            XCTAssertTrue(err.localizedMessage(lang: .chinese).contains("OAuth"))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }
}

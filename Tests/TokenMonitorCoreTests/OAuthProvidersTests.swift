// INPUT: RFC 7636 PKCE vector, synthetic JWT & OAuth usage JSON fixtures for Claude and ChatGPT/Codex.
// OUTPUT: Deterministic XCTest coverage for OAuthPKCE, OAuthTokenBundle, GitHubCopilotOAuthClient, CodexOAuthClient, ClaudeOAuthQuotaAdapter, CodexOAuthQuotaAdapter, and OAuth catalog presets.
// POS: OAuth provider test suite in Tests/TokenMonitorCoreTests/OAuthProvidersTests.swift.

import XCTest
@testable import TokenMonitorCore

final class OAuthProvidersTests: XCTestCase {

    func testPKCES256MatchesRFC7636Vector() {
        // RFC 7636 Appendix B test vector
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let expectedChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        XCTAssertEqual(OAuthPKCE.challengeS256(for: verifier), expectedChallenge)
    }

    func testOAuthTokenBundleRoundTripAndExpiry() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let bundle = OAuthTokenBundle(
            accessToken: "acc_123",
            refreshToken: "ref_456",
            expiresAt: now.addingTimeInterval(3600),
            email: "dev@example.com",
            accountID: "acct_789"
        )
        let encoded = bundle.encodeToKeychainString()
        XCTAssertNotNil(encoded)

        let decoded = OAuthTokenBundle.decodeFromKeychainString(encoded)
        XCTAssertEqual(decoded?.accessToken, "acc_123")
        XCTAssertEqual(decoded?.refreshToken, "ref_456")
        XCTAssertEqual(decoded?.email, "dev@example.com")
        XCTAssertEqual(decoded?.accountID, "acct_789")
        XCTAssertFalse(decoded!.isExpired(leeway: 120, now: now))
        XCTAssertTrue(decoded!.isExpired(leeway: 120, now: now.addingTimeInterval(3500)))

        // Raw token string fallback
        let fallback = OAuthTokenBundle.decodeFromKeychainString("raw_bearer_token")
        XCTAssertEqual(fallback?.accessToken, "raw_bearer_token")
        XCTAssertNil(fallback?.refreshToken)
    }

    func testCodexJWTClaimExtraction() {
        let header = OAuthPKCE.base64URL(Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8))
        let payloadJSON = #"{"email":"codex@example.com","https://api.openai.com/auth":{"chatgpt_account_id":"acct_openai_01"}}"#
        let payload = OAuthPKCE.base64URL(Data(payloadJSON.utf8))
        let jwt = "\(header).\(payload).sig"

        let claims = CodexOAuthClient.extractClaims(idToken: jwt, accessToken: nil)
        XCTAssertEqual(claims.email, "codex@example.com")
        XCTAssertEqual(claims.accountID, "acct_openai_01")
    }

    func testCodexOAuthUsageJSONParsing() {
        let now = Date(timeIntervalSince1970: 1_784_500_000)
        let cfg = CustomProviderConfig(id: "codex-1", kind: .codexOAuth, displayName: "ChatGPT (Work)")
        let json = """
        {
          "email": "work@example.com",
          "plan_type": "pro",
          "rate_limit": {
            "allowed": true,
            "primary_window": {
              "used_percent": 18,
              "limit_window_seconds": 18000,
              "reset_at": 1784514000
            },
            "secondary_window": {
              "used_percent": 44,
              "limit_window_seconds": 604800,
              "reset_at": 1784900000
            }
          }
        }
        """
        let snap = CodexOAuthQuotaAdapter.parseUsageJSON(Data(json.utf8), config: cfg, now: now)
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.providerKey, "codex")
        XCTAssertEqual(snap?.planName, "Pro")
        XCTAssertEqual(snap?.accountLabel, "work@example.com")
        XCTAssertEqual(snap?.metrics.count, 2)
        XCTAssertEqual(snap?.metrics[0].label, "5h")
        XCTAssertEqual(snap?.metrics[0].usedPercent, 18)
        XCTAssertEqual(snap?.metrics[1].label, "7d")
        XCTAssertEqual(snap?.metrics[1].usedPercent, 44)
    }

    func testClaudeOAuthUsageJSONParsing() {
        let now = Date(timeIntervalSince1970: 1_784_500_000)
        let cfg = CustomProviderConfig(id: "claude-1", kind: .claudeOAuth, displayName: "Claude Max")
        let json = """
        {
          "five_hour": {
            "utilization": 33.0,
            "resets_at": "2026-04-11T07:00:00.528743+00:00"
          },
          "seven_day": {
            "utilization": 13.0,
            "resets_at": "2026-04-17T00:59:59.951713+00:00"
          },
          "seven_day_sonnet": {
            "utilization": 5.0,
            "resets_at": "2026-04-16T03:00:00.951719+00:00"
          },
          "extra_usage": {
            "is_enabled": true,
            "monthly_limit": 5000,
            "used_credits": 1250
          }
        }
        """
        let snap = ClaudeOAuthQuotaAdapter.parseUsageJSON(
            Data(json.utf8),
            config: cfg,
            accountLabel: "claude@example.com",
            now: now
        )
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.providerKey, "claude")
        XCTAssertEqual(snap?.accountLabel, "claude@example.com")
        XCTAssertEqual(snap?.metrics.count, 4)
        XCTAssertEqual(snap?.metrics[0].label, "5h")
        XCTAssertEqual(snap?.metrics[0].usedPercent, 33.0)
        XCTAssertEqual(snap?.metrics[1].label, "7d")
        XCTAssertEqual(snap?.metrics[1].usedPercent, 13.0)
        XCTAssertEqual(snap?.metrics[2].label, "7d Sonnet")
        XCTAssertEqual(snap?.metrics[3].label, "Extra")
        XCTAssertEqual(snap?.metrics[3].formattedValue, "$12.50 / $50.00")
    }

    func testGitHubHostNormalization() {
        XCTAssertEqual(GitHubCopilotOAuthClient.normalizeHost(nil), "github.com")
        XCTAssertEqual(GitHubCopilotOAuthClient.normalizeHost("  "), "github.com")
        XCTAssertEqual(GitHubCopilotOAuthClient.normalizeHost("https://acme.ghe.com/"), "acme.ghe.com")
    }

    func testOAuthCatalogCategoryPresets() {
        let oauthPresets = ProviderPresetCatalog.presets(in: .oauthSignIn)
        let kinds = Set(oauthPresets.map(\.kind))
        XCTAssertTrue(kinds.contains(.codexOAuth))
        XCTAssertTrue(kinds.contains(.claudeOAuth))
        XCTAssertTrue(kinds.contains(.copilot))
        XCTAssertTrue(kinds.contains(.openRouter))

        XCTAssertEqual(ProviderPresetCatalog.descriptor(for: .copilot)?.defaultRegionID, "oauth")
        XCTAssertEqual(ProviderPresetCatalog.descriptor(for: .openRouter)?.defaultRegionID, "oauth")
        XCTAssertEqual(ProviderPresetCatalog.descriptor(for: .codexOAuth)?.credentialMode, .codexOAuth)
        XCTAssertEqual(ProviderPresetCatalog.descriptor(for: .claudeOAuth)?.credentialMode, .claudeOAuth)
    }
}

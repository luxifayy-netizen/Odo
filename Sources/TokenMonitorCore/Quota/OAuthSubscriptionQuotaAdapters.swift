// INPUT: CustomProviderConfig, Keychain-stored OAuthTokenBundle, ClaudeOAuthClient, CodexOAuthClient, and 10s-bounded HTTPS quota responses.
// OUTPUT: QuotaProviderAdapter implementations for OAuth-signed-in Claude and ChatGPT/Codex multi-account subscriptions with shared auto-refresh & 401 retry.
// POS: OAuth subscription quota adapters in Sources/TokenMonitorCore/Quota/OAuthSubscriptionQuotaAdapters.swift.

import Foundation

public typealias SecretWriter = @Sendable (String, String) -> Void

private enum OAuthQuotaFetch {
    static func fetch(
        config: CustomProviderConfig, kind: ExtraProviderKind, providerKey: String,
        defaultName: String, sourceName: String, notSignedInMessage: String, invalidMessage: String,
        timeout: TimeInterval, secretLookup: SecretLookup, secretWriter: SecretWriter?, now: Date,
        headers: (OAuthTokenBundle) -> [String: String],
        refresh: (OAuthTokenBundle, String) async -> OAuthTokenBundle?,
        parse: (Data, String?) -> ExternalProviderSnapshot?
    ) async -> [ExternalProviderSnapshot] {
        func err(_ msg: String, email: String? = nil) -> [ExternalProviderSnapshot] {
            [HTTPQuotaClient.errorSnapshot(config: config, kind: kind, providerKey: providerKey, defaultName: defaultName, sourceName: sourceName, message: msg, planName: "OAuth", accountLabel: config.accountLabel ?? email, now: now)]
        }
        guard var bundle = OAuthTokenBundle.decodeFromKeychainString(secretLookup(config.keychainAccount)) else {
            return err(notSignedInMessage)
        }
        func tryRefresh() async -> Bool {
            guard let rt = bundle.refreshToken, !rt.isEmpty, let next = await refresh(bundle, rt) else { return false }
            bundle = next
            if let enc = next.encodeToKeychainString() { secretWriter?(config.keychainAccount, enc) }
            return true
        }
        if bundle.isExpired(leeway: 120, now: now) { _ = await tryRefresh() }

        let endpoint = HTTPQuotaClient.resolveEndpoint(config)
        guard URL(string: endpoint) != nil else { return [] }

        var res = await HTTPQuotaClient.get(urlString: endpoint, authHeader: ("Authorization", "Bearer \(bundle.accessToken)"), extraHeaders: headers(bundle), timeout: timeout, secretToRedact: bundle.accessToken)
        if case .success(let (_, status)) = res, status == 401, await tryRefresh() {
            res = await HTTPQuotaClient.get(urlString: endpoint, authHeader: ("Authorization", "Bearer \(bundle.accessToken)"), extraHeaders: headers(bundle), timeout: timeout, secretToRedact: bundle.accessToken)
        }

        switch res {
        case .failure(let msg): return err(msg, email: bundle.email)
        case .success(let (data, status)):
            guard (200...299).contains(status) else {
                return err(BalanceExpressionParser.extractVendorError(data: data, statusCode: status, secretToRedact: bundle.accessToken), email: bundle.email)
            }
            if let snap = parse(data, config.accountLabel ?? bundle.email) { return [snap] }
            return err(invalidMessage, email: bundle.email)
        }
    }
}

public struct ClaudeOAuthQuotaAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig
    public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup
    private let secretWriter: SecretWriter?
    private let timeout: TimeInterval
    public var adapterID: String { "claude-oauth:\(config.id)" }
    public var kind: ExtraProviderKind { .claudeOAuth }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }, secretWriter: SecretWriter? = { _ = KeychainStore.save(account: $0, secret: $1) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold
        self.timeout = timeout; self.secretLookup = secretLookup; self.secretWriter = secretWriter
    }

    public func hasLocalCredentials() -> Bool {
        config.isEnabled && OAuthTokenBundle.decodeFromKeychainString(secretLookup(config.keychainAccount)) != nil
    }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await OAuthQuotaFetch.fetch(
            config: config, kind: .claudeOAuth, providerKey: "claude", defaultName: "Claude", sourceName: "claude-oauth",
            notSignedInMessage: "Not signed in to Claude", invalidMessage: "Invalid Claude usage response",
            timeout: timeout, secretLookup: secretLookup, secretWriter: secretWriter, now: now,
            headers: { _ in ["anthropic-beta": "oauth-2025-04-20", "User-Agent": "claude-code/2.1.0"] },
            refresh: { b, rt in try? await ClaudeOAuthClient.refreshToken(rt, existingEmail: b.email) },
            parse: { Self.parseUsageJSON($0, config: config, accountLabel: $1, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) }
        )
    }

    public static func parseUsageJSON(_ data: Data, config: CustomProviderConfig, accountLabel: String? = nil, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let specs: [(String, String, Bool)] = [("five_hour", "5h", false), ("seven_day", "7d", false), ("seven_day_sonnet", "7d Sonnet", true), ("seven_day_opus", "7d Opus", true)]
        var metrics: [ProviderMetricLine] = specs.compactMap { key, label, aside in
            guard let w = root[key] as? [String: Any], let util = ProviderRegistry.doubleValue(w["utilization"]) else { return nil }
            let pct = max(0, min(100, util))
            return ProviderMetricLine(id: "\(config.id):claude:\(key)", label: label, kind: .percentWindow, usedPercent: pct, resetsAt: ProviderRegistry.parseDateAny(w["resets_at"]), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold), isAside: aside)
        }
        if let ex = root["extra_usage"] as? [String: Any], (ex["is_enabled"] as? Bool) == true,
           let u = ProviderRegistry.doubleValue(ex["used_credits"]), let l = ProviderRegistry.doubleValue(ex["monthly_limit"]), l > 0 {
            let pct = max(0, min(100, (u / l) * 100))
            metrics.append(.init(id: "\(config.id):claude:extra", label: "Extra", kind: .countQuota, usedPercent: pct, amount: u / 100, limit: l / 100, unit: "USD", formattedValue: String(format: "$%.2f / $%.2f", u / 100, l / 100), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold), isAside: true))
        }
        guard !metrics.isEmpty else { return nil }
        return ExternalProviderSnapshot(id: "custom:\(config.id)", providerKey: "claude", kind: .claudeOAuth, displayName: config.displayName.isEmpty ? "Claude" : config.displayName, accountLabel: accountLabel ?? config.accountLabel, planName: "OAuth", metrics: metrics, sourceName: "claude-oauth", updatedAt: now)
    }
}

public struct CodexOAuthQuotaAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig
    public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup
    private let secretWriter: SecretWriter?
    private let timeout: TimeInterval
    public var adapterID: String { "codex-oauth:\(config.id)" }
    public var kind: ExtraProviderKind { .codexOAuth }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }, secretWriter: SecretWriter? = { _ = KeychainStore.save(account: $0, secret: $1) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold
        self.timeout = timeout; self.secretLookup = secretLookup; self.secretWriter = secretWriter
    }

    public func hasLocalCredentials() -> Bool {
        config.isEnabled && OAuthTokenBundle.decodeFromKeychainString(secretLookup(config.keychainAccount)) != nil
    }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await OAuthQuotaFetch.fetch(
            config: config, kind: .codexOAuth, providerKey: "codex", defaultName: "ChatGPT / Codex", sourceName: "codex-oauth",
            notSignedInMessage: "Not signed in to ChatGPT / Codex", invalidMessage: "Invalid ChatGPT / Codex usage response",
            timeout: timeout, secretLookup: secretLookup, secretWriter: secretWriter, now: now,
            headers: { b in
                var h = ["User-Agent": "codex_cli_rs/0.30.0"]
                if let aid = b.accountID, !aid.isEmpty { h["ChatGPT-Account-Id"] = aid }
                return h
            },
            refresh: { b, rt in try? await CodexOAuthClient.refreshToken(rt, existingEmail: b.email, existingAccountID: b.accountID) },
            parse: { Self.parseUsageJSON($0, config: config, accountLabel: $1, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) }
        )
    }

    public static func parseUsageJSON(_ data: Data, config: CustomProviderConfig, accountLabel: String? = nil, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let email = (root["email"] as? String) ?? accountLabel ?? config.accountLabel
        let rawPlan = (root["plan_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let planName = rawPlan.isEmpty ? "OAuth" : (rawPlan.prefix(1).uppercased() + rawPlan.dropFirst())
        var metrics: [ProviderMetricLine] = []
        if let rl = root["rate_limit"] as? [String: Any] {
            for (key, defLabel) in [("primary_window", "5h"), ("secondary_window", "7d")] {
                guard let w = rl[key] as? [String: Any], let usedPct = ProviderRegistry.doubleValue(w["used_percent"]) else { continue }
                let pct = max(0, min(100, usedPct))
                let label: String = {
                    guard let sec = ProviderRegistry.doubleValue(w["limit_window_seconds"]), sec > 0 else { return defLabel }
                    return sec >= 86400 ? "\(Int((sec / 86400).rounded()))d" : "\(max(1, Int((sec / 3600).rounded())))h"
                }()
                let resetsAt = ProviderRegistry.parseDateAny(w["reset_at"])
                    ?? ProviderRegistry.doubleValue(w["reset_after_seconds"]).flatMap { $0 > 0 ? now.addingTimeInterval($0) : nil }
                metrics.append(.init(id: "\(config.id):codex:\(key)", label: label, kind: .percentWindow, usedPercent: pct, resetsAt: resetsAt, level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
            }
        }
        guard !metrics.isEmpty else { return nil }
        return ExternalProviderSnapshot(id: "custom:\(config.id)", providerKey: "codex", kind: .codexOAuth, displayName: config.displayName.isEmpty ? "ChatGPT / Codex" : config.displayName, accountLabel: email, planName: planName, metrics: metrics, sourceName: "codex-oauth", updatedAt: now)
    }
}

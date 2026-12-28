// INPUT: CustomProviderConfig definitions, KeychainStore secrets, HTTPQuotaClient, and BalanceExpressionParser.
// OUTPUT: Built-in direct vendor balance adapters (DeepSeek, OpenRouter, Moonshot, StepFun, SiliconFlow), relay panels (AiHubMix, New-API/One-API, Sub2API, OpenAI Billing), and CustomHTTPProviderAdapter.
// POS: Vendor, relay, and generic HTTP quota adapters in Sources/TokenMonitorCore/Quota/VendorAndRelayQuotaAdapters.swift.

import Foundation

public struct DeepSeekBalanceAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "deepseek:\(config.id)" }; public var kind: ExtraProviderKind { .deepseek }
    public init(config: CustomProviderConfig, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) { self.config = config; self.timeout = timeout; self.secretLookup = secretLookup }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(config: config, kind: .deepseek, providerKey: "deepseek", defaultName: "DeepSeek", sourceName: "deepseek-api", timeout: timeout, secretLookup: secretLookup, now: now) { d, _ in Self.parseBalanceJSON(d, config: config, now: now).map(HTTPOutcome.success) ?? .failure("Invalid DeepSeek response") }
    }

    public static func parseBalanceJSON(_ data: Data, config: CustomProviderConfig, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let infos = root["balance_infos"] as? [[String: Any]], !infos.isEmpty else { return nil }
        let isAvail = (root["is_available"] as? Bool) ?? true
        var parsed: [(c: String, t: Double, g: Double?, top: Double?, f: String)] = infos.map { i in
            let c = ((i["currency"] as? String) ?? "USD").uppercased(), t = ProviderRegistry.doubleValue(i["total_balance"]) ?? 0
            return (c, t, ProviderRegistry.doubleValue(i["granted_balance"]), ProviderRegistry.doubleValue(i["topped_up_balance"]), String(format: "%@%.2f", ProviderRegistry.currencySymbol(for: c), t))
        }
        parsed.sort { ($0.t > 0) != ($1.t > 0) ? $0.t > 0 : $0.c < $1.c }
        guard let pri = parsed.first else { return nil }
        let nonZero = parsed.filter { $0.t != 0 }.map(\.f), maxT = parsed.map(\.t).max() ?? 0
        let lvl: QuotaHealthLevel = (!isAvail || maxT <= 0) ? .exhausted : (maxT < 1 ? .warning : .ok)
        var metrics = [ProviderMetricLine(id: "\(config.id):balance", label: "Balance", kind: .balance, amount: pri.t, unit: pri.c, formattedValue: nonZero.isEmpty ? pri.f : nonZero.joined(separator: " · "), level: lvl)]
        for it in parsed where (it.g ?? 0) > 0 && it.top != nil {
            let sym = ProviderRegistry.currencySymbol(for: it.c)
            metrics.append(.init(id: "\(config.id):granted:\(it.c)", label: "Granted", kind: .balance, amount: it.g!, unit: it.c, formattedValue: String(format: "%@%.2f", sym, it.g!), level: .ok, isAside: true))
            metrics.append(.init(id: "\(config.id):topped:\(it.c)", label: "Topped up", kind: .balance, amount: it.top!, unit: it.c, formattedValue: String(format: "%@%.2f", sym, it.top!), level: .ok, isAside: true))
        }
        return HTTPQuotaClient.snapshot(config: config, kind: .deepseek, providerKey: "deepseek", defaultName: "DeepSeek", sourceName: "deepseek-api", planName: isAvail ? "API" : "Unavailable", metrics: metrics, now: now)
    }
}

public struct OpenRouterCreditsAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "openrouter:\(config.id)" }; public var kind: ExtraProviderKind { .openRouter }
    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) { self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(config: config, kind: .openRouter, providerKey: "openrouter", defaultName: "OpenRouter", sourceName: "openrouter-api", timeout: timeout, secretLookup: secretLookup, now: now) { d, _ in Self.parseCreditsJSON(d, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map(HTTPOutcome.success) ?? .failure("Invalid OpenRouter response") }
    }

    public static func parseCreditsJSON(_ data: Data, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let p = (root["data"] as? [String: Any]) ?? root
        guard let total = ProviderRegistry.doubleValue(p["total_credits"]), let usage = ProviderRegistry.doubleValue(p["total_usage"]) else { return nil }
        let rem = max(0, total - usage), pct = total > 0 ? max(0, min(100, (usage / total) * 100)) : (usage > 0 ? 100 : 0)
        let lvl: QuotaHealthLevel = (total <= 0 || rem <= 0) ? .exhausted : QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)
        return HTTPQuotaClient.snapshot(config: config, kind: .openRouter, providerKey: "openrouter", defaultName: "OpenRouter", sourceName: "openrouter-api", planName: "Credits", metrics: [
            ProviderMetricLine(id: "\(config.id):balance", label: "Credits", kind: .balance, usedPercent: pct, amount: rem, limit: total, unit: "USD", formattedValue: String(format: "$%.2f", rem), level: lvl),
            ProviderMetricLine(id: "\(config.id):usage", label: "Usage", kind: .percentWindow, usedPercent: pct, amount: usage, limit: total, unit: "USD", formattedValue: String(format: "$%.2f / $%.2f", usage, total), level: lvl, isAside: true)
        ], now: now)
    }
}

public struct MoonshotBalanceAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "moonshot:\(config.id)" }; public var kind: ExtraProviderKind { .moonshot }
    public init(config: CustomProviderConfig, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) { self.config = config; self.timeout = timeout; self.secretLookup = secretLookup }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(config: config, kind: .moonshot, providerKey: "moonshot", defaultName: "Kimi", sourceName: "moonshot-api", timeout: timeout, secretLookup: secretLookup, now: now) { d, ep in Self.parseBalanceJSON(d, currency: ep.contains("moonshot.ai") ? "USD" : "CNY", config: config, now: now).map(HTTPOutcome.success) ?? .failure("No balance in Moonshot response") }
    }
    public static func parseBalanceJSON(_ data: Data, currency: String = "CNY", config: CustomProviderConfig, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let d = root["data"] as? [String: Any], let avail = ProviderRegistry.doubleValue(d["available_balance"]) else { return nil }
        let sym = ProviderRegistry.currencySymbol(for: currency)
        var metrics = [ProviderMetricLine(id: "\(config.id):moonshot:balance", label: "Balance", kind: .balance, amount: avail, unit: currency, formattedValue: String(format: "%@%.2f", sym, avail), level: HTTPQuotaClient.balanceLevel(avail))]
        if let v = ProviderRegistry.doubleValue(d["voucher_balance"]), v > 0 { metrics.append(.init(id: "\(config.id):moonshot:voucher", label: "Voucher", kind: .balance, amount: v, unit: currency, formattedValue: String(format: "%@%.2f", sym, v), level: .ok, isAside: true)) }
        return HTTPQuotaClient.snapshot(config: config, kind: .moonshot, providerKey: "moonshot", defaultName: "Kimi", sourceName: "moonshot-api", planName: "API", metrics: metrics, now: now)
    }
}

public struct StepFunBalanceAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "stepfun:\(config.id)" }; public var kind: ExtraProviderKind { .stepfun }
    public init(config: CustomProviderConfig, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) { self.config = config; self.timeout = timeout; self.secretLookup = secretLookup }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(config: config, kind: .stepfun, providerKey: "stepfun", defaultName: "StepFun", sourceName: "stepfun-api", timeout: timeout, secretLookup: secretLookup, now: now) { d, ep in Self.parseAccountJSON(d, currency: ep.contains("stepfun.ai") ? "USD" : "CNY", config: config, now: now).map(HTTPOutcome.success) ?? .failure("No balance in StepFun response") }
    }
    public static func parseAccountJSON(_ data: Data, currency: String = "CNY", config: CustomProviderConfig, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let bal = ProviderRegistry.doubleValue(root["balance"]) else { return nil }
        let sym = ProviderRegistry.currencySymbol(for: currency)
        var metrics = [ProviderMetricLine(id: "\(config.id):stepfun:balance", label: "Balance", kind: .balance, amount: bal, unit: currency, formattedValue: String(format: "%@%.2f", sym, bal), level: HTTPQuotaClient.balanceLevel(bal))]
        if let v = ProviderRegistry.doubleValue(root["total_voucher_balance"]), v > 0 { metrics.append(.init(id: "\(config.id):stepfun:voucher", label: "Voucher", kind: .balance, amount: v, unit: currency, formattedValue: String(format: "%@%.2f", sym, v), level: .ok, isAside: true)) }
        return HTTPQuotaClient.snapshot(config: config, kind: .stepfun, providerKey: "stepfun", defaultName: "StepFun", sourceName: "stepfun-api", planName: (root["type"] as? String)?.capitalized ?? "API", metrics: metrics, now: now)
    }
}

public struct SiliconFlowBalanceAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "siliconflow:\(config.id)" }; public var kind: ExtraProviderKind { .siliconflow }
    public init(config: CustomProviderConfig, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) { self.config = config; self.timeout = timeout; self.secretLookup = secretLookup }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(
            config: config, kind: .siliconflow, providerKey: "siliconflow", defaultName: "SiliconFlow", sourceName: "siliconflow-api", timeout: timeout, secretLookup: secretLookup, now: now,
            onStatus: { d, st, ep in Self.isRetiredEndpointResponse(data: d, statusCode: st) ? [HTTPQuotaClient.errorSnapshot(config: config, kind: .siliconflow, providerKey: "siliconflow", defaultName: "SiliconFlow", sourceName: "siliconflow-api", message: "SiliconFlow retired /v1/user/info; check balance at \(ep.contains("siliconflow.com") ? "cloud.siliconflow.com" : "cloud.siliconflow.cn")", now: now)] : nil },
            parse: { d, ep in Self.parseUserInfoJSON(d, currency: ep.contains("siliconflow.com") ? "USD" : "CNY", config: config, now: now).map(HTTPOutcome.success) ?? .failure("No balance in SiliconFlow response") }
        )
    }
    public static func isRetiredEndpointResponse(data: Data, statusCode: Int) -> Bool {
        statusCode == 410 || ((try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap { Int(ProviderRegistry.doubleValue($0["code"]) ?? 0) } == 20092)
    }
    public static func parseUserInfoJSON(_ data: Data, currency: String = "CNY", config: CustomProviderConfig, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let d = root["data"] as? [String: Any], let total = ProviderRegistry.doubleValue(d["totalBalance"]) else { return nil }
        return HTTPQuotaClient.snapshot(config: config, kind: .siliconflow, providerKey: "siliconflow", defaultName: "SiliconFlow", sourceName: "siliconflow-api", planName: "API", metrics: [ProviderMetricLine(id: "\(config.id):siliconflow:balance", label: "Balance", kind: .balance, amount: total, unit: currency, formattedValue: String(format: "%@%.2f", ProviderRegistry.currencySymbol(for: currency), total), level: HTTPQuotaClient.balanceLevel(total))], now: now)
    }
}

public struct AiHubMixBalanceAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "aihubmix:\(config.id)" }; public var kind: ExtraProviderKind { .aiHubMix }
    public enum ParseResult { case success(ExternalProviderSnapshot), failure(String) }
    public init(config: CustomProviderConfig, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) { self.config = config; self.timeout = timeout; self.secretLookup = secretLookup }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        guard let secret = HTTPQuotaClient.trimmedSecret(config, lookup: secretLookup) else { return [] }
        let isAcct = (config.regionID ?? "key").lowercased() == "account"
        let ep = isAcct ? "https://aihubmix.com/api/user/self" : "https://aihubmix.com/dashboard/billing/remain"
        let err = { (m: String) in [HTTPQuotaClient.errorSnapshot(config: config, kind: .aiHubMix, providerKey: "aihubmix", defaultName: "AiHubMix", sourceName: "aihubmix-api", message: m, now: now)] }
        switch await HTTPQuotaClient.get(urlString: ep, authHeader: ("Authorization", isAcct ? RelayPanelAdapter.formatTokenAuthorization(secret) : "Bearer \(secret)"), timeout: timeout, secretToRedact: secret) {
        case .failure(let m): return err(m)
        case .success(let (d, st)):
            guard (200...299).contains(st) else { return err(BalanceExpressionParser.extractVendorError(data: d, statusCode: st, secretToRedact: secret)) }
            switch Self.parseJSON(d, isAccountMode: isAcct, config: config, now: now) { case .success(let s): return [s]; case .failure(let m): return err(m) }
        }
    }

    public static func parseJSON(_ data: Data, isAccountMode: Bool, config: CustomProviderConfig, now: Date = Date()) -> ParseResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure("Invalid AiHubMix response") }
        let usd: Double
        if isAccountMode {
            if let ok = root["success"] as? Bool, !ok { let m = (root["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines); return .failure((m?.isEmpty == false) ? m! : "AiHubMix rejected the access token") }
            guard let d = root["data"] as? [String: Any], let q = ProviderRegistry.doubleValue(d["quota"]) else { return .failure("No account quota in AiHubMix reply") }
            usd = q / 500_000.0
        } else {
            guard let rem = ProviderRegistry.doubleValue(root["total_usage"]) else { return .failure("No remaining balance in AiHubMix reply") }
            if rem < 0 { return .failure("Unlimited key: switch to Account Access Token mode to read account balance") }
            usd = rem
        }
        return .success(HTTPQuotaClient.snapshot(config: config, kind: .aiHubMix, providerKey: "aihubmix", defaultName: "AiHubMix", sourceName: "aihubmix-api", planName: isAccountMode ? "Account" : "API Key", metrics: [ProviderMetricLine(id: "\(config.id):aihubmix:balance", label: isAccountMode ? "Account" : "Key Remain", kind: .balance, amount: usd, unit: "USD", formattedValue: String(format: "$%.2f", usd), level: HTTPQuotaClient.balanceLevel(usd))], now: now))
    }
}

public struct RelayPanelAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "\(config.kind.canonicalSlug):\(config.id)" }; public var kind: ExtraProviderKind { config.kind }
    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) { self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup }

    public func hasLocalCredentials() -> Bool {
        guard HTTPQuotaClient.hasKey(config, lookup: secretLookup), let base = config.endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let u = URL(string: base), let s = u.scheme?.lowercased(), (s == "http" || s == "https"), let h = u.host, !h.isEmpty else { return false }
        return true
    }

    public static func formatTokenAuthorization(_ token: String) -> String {
        token.contains(" ") ? token : ((token.hasPrefix("eyJ") && token.filter { $0 == "." }.count == 2) ? "Bearer \(token)" : token)
    }

    public static func resolvedEndpointURL(for config: CustomProviderConfig) -> String? {
        guard var raw = config.endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let isAcct = (config.regionID ?? "key").lowercased() == "account"
        func strip(_ s: String) -> String { ["/v1/chat/completions", "/v1/responses", "/v1/messages", "/v1"].first { s.lowercased().hasSuffix($0) }.map { String(s.dropLast($0.count)) } ?? s }
        switch config.kind {
        case .newAPI: return (raw.hasSuffix("/api/usage/token") || raw.hasSuffix("/api/user/self")) ? raw : strip(raw) + (isAcct ? "/api/user/self" : "/api/usage/token")
        case .sub2API: return (raw.hasSuffix("/v1/usage") || raw.hasSuffix("/api/v1/user/profile")) ? raw : strip(raw) + (isAcct ? "/api/v1/user/profile" : "/v1/usage")
        case .openAIBilling: return raw.hasSuffix("/dashboard/billing/credit_grants") ? raw : strip(raw) + "/dashboard/billing/credit_grants"
        default: return raw
        }
    }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        guard let secret = HTTPQuotaClient.trimmedSecret(config, lookup: secretLookup), let ep = Self.resolvedEndpointURL(for: config) else { return [] }
        let isAcct = (config.regionID ?? "key").lowercased() == "account"
        let auth = (isAcct && (config.kind == .newAPI || config.kind == .sub2API)) ? Self.formatTokenAuthorization(secret) : "Bearer \(secret)"
        let err = { (m: String) in [HTTPQuotaClient.errorSnapshot(config: config, kind: config.kind, providerKey: config.kind.canonicalSlug, defaultName: config.kind.displayName, sourceName: config.kind.canonicalSlug, message: m, now: now)] }
        switch await HTTPQuotaClient.get(urlString: ep, authHeader: ("Authorization", auth), extraHeaders: config.safeExtraHeaders, timeout: timeout, secretToRedact: secret) {
        case .failure(let m): return err(m)
        case .success(let (d, st)):
            if let ref = Self.extractNewAPIRefusal(data: d, statusCode: st) { return err(BalanceExpressionParser.redactSecret(secret, in: ref)) }
            guard (200...299).contains(st) else { return err(BalanceExpressionParser.extractVendorError(data: d, statusCode: st, secretToRedact: secret)) }
            return Self.parseResponse(d, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map { [$0] } ?? err("Unrecognized \(config.kind.displayName) response format")
        }
    }

    public static func extractNewAPIRefusal(data: Data, statusCode: Int) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (root["success"] as? Bool) == false,
              let raw = (root["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let msg = raw.lowercased().contains("new-api-user") ? "Missing or invalid New-Api-User ID header (\(raw))" : raw
        return statusCode >= 300 ? "HTTP \(statusCode): \(msg)" : msg
    }

    public static func parseResponse(_ data: Data, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        let isAcct = (config.regionID ?? "key").lowercased() == "account"
        switch config.kind {
        case .newAPI: return parseNewAPI(data, isAccountMode: isAcct, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
        case .sub2API: return parseSub2API(data, isAccountMode: isAcct, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
        case .openAIBilling:
            return CustomHTTPProviderAdapter.parseGenericQuotaJSON(data, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map {
                ExternalProviderSnapshot(id: $0.id, providerKey: "openai-billing", kind: .openAIBilling, displayName: $0.displayName, accountLabel: $0.accountLabel, planName: $0.planName ?? "Billing", metrics: $0.metrics, sourceName: "openai-billing", updatedAt: now)
            }
        default: return nil
        }
    }

    private static func parseNewAPI(_ data: Data, isAccountMode: Bool, config: CustomProviderConfig, nearThreshold: Double, warnThreshold: Double, now: Date) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let d = root["data"] as? [String: Any] else { return nil }
        var metrics: [ProviderMetricLine] = []
        if isAccountMode {
            guard let q = ProviderRegistry.doubleValue(d["quota"]) else { return nil }
            let usd = q / 500_000.0
            metrics.append(.init(id: "\(config.id):newapi:account", label: "Balance", kind: .balance, amount: usd, unit: "USD", formattedValue: String(format: "$%.2f", usd), level: HTTPQuotaClient.balanceLevel(usd)))
            if let u = ProviderRegistry.doubleValue(d["used_quota"]), u > 0 { metrics.append(.init(id: "\(config.id):newapi:used", label: "Used", kind: .balance, amount: u / 500_000.0, unit: "USD", formattedValue: String(format: "$%.2f", u / 500_000.0), level: .ok, isAside: true)) }
        } else {
            guard let avail = ProviderRegistry.doubleValue(d["total_available"]) else { return nil }
            let availUSD = avail / 500_000.0
            if (d["unlimited_quota"] as? Bool) != true, let g = ProviderRegistry.doubleValue(d["total_granted"]), g > 0 {
                let totalUSD = g / 500_000.0, usedUSD = (ProviderRegistry.doubleValue(d["total_used"]) ?? max(0, g - avail)) / 500_000.0, pct = max(0, min(100, (usedUSD / totalUSD) * 100))
                metrics.append(.init(id: "\(config.id):newapi:key", label: "Quota", kind: .balance, usedPercent: pct, amount: availUSD, limit: totalUSD, unit: "USD", formattedValue: String(format: "$%.2f", availUSD), level: availUSD <= 0 ? .exhausted : QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
            } else {
                metrics.append(.init(id: "\(config.id):newapi:key", label: "Balance", kind: .balance, amount: availUSD, unit: "USD", formattedValue: String(format: "$%.2f", availUSD), level: HTTPQuotaClient.balanceLevel(availUSD)))
            }
        }
        return HTTPQuotaClient.snapshot(config: config, kind: .newAPI, providerKey: "new-api", defaultName: "New-API", sourceName: "new-api", planName: isAccountMode ? "Account" : "Relay Key", metrics: metrics, now: now)
    }

    private static func parseSub2API(_ data: Data, isAccountMode: Bool, config: CustomProviderConfig, nearThreshold: Double, warnThreshold: Double, now: Date) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var metrics: [ProviderMetricLine] = []
        if isAccountMode {
            guard let bal = ProviderRegistry.doubleValue(((root["data"] as? [String: Any]) ?? root)["balance"]) else { return nil }
            metrics.append(.init(id: "\(config.id):sub2api:profile", label: "Balance", kind: .balance, amount: bal, unit: "USD", formattedValue: String(format: "$%.2f", bal), level: HTTPQuotaClient.balanceLevel(bal)))
        } else {
            for (k, lbl) in [("5h", "5h"), ("1d", "24h"), ("7d", "7d")] {
                guard let e = (root["rate_limits"] as? [[String: Any]])?.first(where: { ($0["window"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == k }),
                      let lim = ProviderRegistry.doubleValue(e["limit"]), lim > 0 else { continue }
                let used = max(0, ProviderRegistry.doubleValue(e["used"]) ?? 0), pct = max(0, min(100, (used / lim) * 100))
                metrics.append(.init(id: "\(config.id):sub2api:\(k)", label: lbl, kind: .countQuota, usedPercent: pct, amount: used, limit: lim, unit: "USD", formattedValue: String(format: "$%.2f / $%.2f", used, lim), resetsAt: ProviderRegistry.parseDateAny(e["reset_at"]), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
            }
            if let rem = ProviderRegistry.doubleValue(root["remaining"]) { metrics.append(.init(id: "\(config.id):sub2api:remaining", label: "Remaining", kind: .balance, amount: rem, unit: "USD", formattedValue: String(format: "$%.2f", rem), level: HTTPQuotaClient.balanceLevel(rem), isAside: !metrics.isEmpty)) }
        }
        return metrics.isEmpty ? nil : HTTPQuotaClient.snapshot(config: config, kind: .sub2API, providerKey: "sub2api", defaultName: "Sub2API", sourceName: "sub2api", planName: (root["mode"] as? String)?.capitalized ?? "Sub2API", metrics: metrics, now: now)
    }
}

public struct CustomHTTPProviderAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "custom-http:\(config.id)" }; public var kind: ExtraProviderKind { .customHTTP }
    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) { self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup }

    public func hasLocalCredentials() -> Bool {
        guard config.isEnabled, let raw = config.endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: BalanceExpressionParser.interpolateKey(raw, key: "probe", urlEscape: true)),
              let s = url.scheme?.lowercased(), (s == "https" || s == "http"), let h = url.host?.lowercased(), !h.isEmpty else { return false }
        return HTTPQuotaClient.trimmedSecret(config, lookup: secretLookup) != nil || ["localhost", "127.0.0.1", "::1"].contains(h)
    }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        guard let rawTemplate = config.endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines) else { return [] }
        let secret = HTTPQuotaClient.trimmedSecret(config, lookup: secretLookup) ?? ""
        let resolvedURL = BalanceExpressionParser.interpolateKey(rawTemplate, key: secret, urlEscape: true)
        guard URL(string: resolvedURL) != nil else { return [] }
        let method = (config.httpMethod?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "POST") ? "POST" : "GET"
        let hdr = config.authHeaderName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let auth: (String, String)? = secret.isEmpty ? nil : ((hdr?.isEmpty == false) ? hdr! : "Authorization", "\(config.authPrefix ?? "Bearer ")\(secret)")
        let extra = config.safeExtraHeaders.mapValues { BalanceExpressionParser.interpolateKey($0, key: secret, urlEscape: false) }
        let err = { (m: String) in [HTTPQuotaClient.errorSnapshot(config: config, kind: .customHTTP, providerKey: config.normalizedSlug, defaultName: "Custom Provider", sourceName: "custom-http", message: m, now: now)] }
        switch await HTTPQuotaClient.get(urlString: resolvedURL, method: method, authHeader: auth, extraHeaders: extra, timeout: timeout, secretToRedact: secret) {
        case .failure(let m): return err(m)
        case .success(let (d, st)):
            guard (200...299).contains(st) else { return err(BalanceExpressionParser.extractVendorError(data: d, statusCode: st, secretToRedact: secret)) }
            if let expr = config.balancePath?.trimmingCharacters(in: .whitespacesAndNewlines), !expr.isEmpty {
                do { return [try Self.parseExpressionJSON(d, expression: expr, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)] } catch { return err(error.localizedDescription) }
            }
            return Self.parseGenericQuotaJSON(d, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map { [$0] } ?? err("Unrecognized JSON quota format (set a Balance Path expression)")
        }
    }

    public static func parseExpressionJSON(_ data: Data, expression: String, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) throws -> ExternalProviderSnapshot {
        var metrics: [ProviderMetricLine] = []
        for (idx, p) in (try BalanceExpressionParser.evaluate(data: data, expression: expression)).enumerated() {
            if let pct = p.percent { metrics.append(.init(id: "\(config.id):expr:\(idx)", label: p.label ?? "Quota", kind: .percentWindow, usedPercent: pct, formattedValue: p.formattedText, level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold))) }
            else { metrics.append(.init(id: "\(config.id):expr:\(idx)", label: p.label ?? "Balance", kind: .balance, amount: p.numericValue, unit: p.currencyCode, formattedValue: p.formattedText, level: p.numericValue.map(HTTPQuotaClient.balanceLevel) ?? .ok, isAside: idx > 0 && metrics.contains { $0.kind == .percentWindow })) }
        }
        return HTTPQuotaClient.snapshot(config: config, kind: .customHTTP, providerKey: config.normalizedSlug, defaultName: "Custom Provider", sourceName: "custom-http", planName: "HTTP", metrics: metrics, now: now)
    }

    public static func parseGenericQuotaJSON(_ data: Data, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let p = (root["data"] as? [String: Any]) ?? root
        var metrics: [ProviderMetricLine] = ((p["windows"] as? [[String: Any]]) ?? (root["windows"] as? [[String: Any]])).map { ProviderRegistry.parseWindowsArray($0, idPrefix: config.id, includeLabelInID: false, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).metrics } ?? []
        if metrics.isEmpty {
            let total = ProviderRegistry.doubleValue(p["total_credits"]) ?? ProviderRegistry.doubleValue(p["total_granted"]) ?? ProviderRegistry.doubleValue(p["quota"])
            let used = ProviderRegistry.doubleValue(p["total_usage"]) ?? ProviderRegistry.doubleValue(p["total_used"]) ?? ProviderRegistry.doubleValue(p["used_quota"])
            let avail = ProviderRegistry.doubleValue(p["total_available"]) ?? ProviderRegistry.doubleValue(p["remaining"]) ?? ProviderRegistry.doubleValue(p["remaining_balance"])
            if let total, (used != nil || avail != nil) {
                let rUsed = used ?? max(0, total - (avail ?? 0)), rem = avail ?? max(0, total - rUsed), pct = total > 0 ? max(0, min(100, (rUsed / total) * 100)) : 100
                let cur = (p["currency"] as? String)?.uppercased() ?? "USD", sym = ProviderRegistry.currencySymbol(for: cur)
                metrics.append(.init(id: "\(config.id):balance", label: "Balance", kind: .balance, usedPercent: pct, amount: rem, limit: total, unit: cur, formattedValue: String(format: "%@%.2f / %@%.2f", sym, rUsed, sym, total), level: rem <= 0 ? .exhausted : QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
            }
        }
        if metrics.isEmpty, p["balance_infos"] is [[String: Any]], let ds = DeepSeekBalanceAdapter.parseBalanceJSON(data, config: config, now: now) {
            return HTTPQuotaClient.snapshot(config: config, kind: .customHTTP, providerKey: config.normalizedSlug, defaultName: "Custom Provider", sourceName: "custom-http", planName: ds.planName, metrics: ds.metrics, now: now)
        }
        if metrics.isEmpty {
            if let bal = ProviderRegistry.doubleValue(p["balance"]) ?? ProviderRegistry.doubleValue(p["credits"]) ?? ProviderRegistry.doubleValue(p["remaining_balance"]) {
                let cur = (p["currency"] as? String)?.uppercased() ?? "USD"
                metrics.append(.init(id: "\(config.id):balance", label: "Balance", kind: .balance, amount: bal, unit: cur, formattedValue: String(format: "%@%.2f", ProviderRegistry.currencySymbol(for: cur), bal), level: HTTPQuotaClient.balanceLevel(bal)))
            } else if let s = p["balance"] as? String, !s.isEmpty { metrics.append(.init(id: "\(config.id):balance", label: "Balance", kind: .balance, formattedValue: s, level: .ok)) }
            if let pct = ProviderRegistry.doubleValue(p["used_percent"]) ?? ProviderRegistry.doubleValue(p["usedPercent"]) {
                let c = max(0, min(100, pct))
                metrics.append(.init(id: "\(config.id):pct", label: (p["window"] as? String) ?? "Quota", kind: .percentWindow, usedPercent: c, resetsAt: ProviderRegistry.parseDateAny(p["resetsAt"] ?? p["resets_at"]), level: QuotaHealthLevel.from(usedPercent: c, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
            }
        }
        return metrics.isEmpty ? nil : HTTPQuotaClient.snapshot(config: config, kind: .customHTTP, providerKey: config.normalizedSlug, defaultName: "Custom Provider", sourceName: "custom-http", planName: p["plan"] as? String, metrics: metrics, now: now)
    }
}

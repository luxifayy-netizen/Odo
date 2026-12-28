// INPUT: Foundation types and QuotaHealthLevel from DomainModels.swift.
// OUTPUT: Backward-compatible extensible provider models (ExtraProviderKind, CustomProviderConfig with dual Keychain slots & safe header sanitization, ProviderMetricKind, ProviderMetricLine, ExternalProviderSnapshot) and QuotaProviderAdapter protocol.
// POS: External provider domain & plugin contract layer in Sources/TokenMonitorCore/Models/ProviderExtensionModels.swift.

import Foundation

public enum ExtraProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case deepseek, openRouter, customHTTP, magpieSync
    case claudeOAuth, codexOAuth
    case kimiCode, zhipuGLM, zai, minimax, volcengine, tencentCloud, ollamaCloud, openCodeGo, cline, commandCode, copilot
    case moonshot, stepfun, siliconflow
    case aiHubMix, newAPI, sub2API, openAIBilling

    public var id: String { rawValue }

    private var meta: (name: String, slug: String, endpoint: String) {
        switch self {
        case .deepseek:      return ("DeepSeek", "deepseek", "https://api.deepseek.com/user/balance")
        case .openRouter:    return ("OpenRouter", "openrouter", "https://openrouter.ai/api/v1/credits")
        case .customHTTP:    return ("Custom HTTP", "custom", "")
        case .magpieSync:    return ("Magpie Sync", "magpie", "")
        case .claudeOAuth:   return ("Claude", "claude", "https://api.anthropic.com/api/oauth/usage")
        case .codexOAuth:    return ("ChatGPT / Codex", "codex", "https://chatgpt.com/backend-api/wham/usage")
        case .kimiCode:      return ("Kimi Code", "kimi-code", "https://api.kimi.com/coding/v1/usages")
        case .zhipuGLM:      return ("Zhipu GLM", "zhipu", "https://open.bigmodel.cn/api/monitor/usage/quota/limit")
        case .zai:           return ("Z.ai", "zai", "https://api.z.ai/api/monitor/usage/quota/limit")
        case .minimax:       return ("MiniMax", "minimax", "https://api.minimaxi.com/v1/token_plan/remains")
        case .volcengine:    return ("Volcengine Ark", "volcengine", "https://open.volcengineapi.com/")
        case .tencentCloud:  return ("Tencent Cloud", "tencent-cloud", "https://tokenhub.tencentcloudapi.com/")
        case .ollamaCloud:   return ("Ollama Cloud", "ollama-cloud", "https://ollama.com/api/balance")
        case .openCodeGo:    return ("OpenCode Go", "opencode-go", "https://opencode.ai/zen/go/v1/usage")
        case .cline:         return ("ClinePass", "cline", "https://api.cline.bot/api/v1")
        case .commandCode:   return ("Command Code", "commandcode", "https://api.commandcode.ai/alpha/billing/credits")
        case .copilot:       return ("GitHub Copilot", "copilot", "https://api.github.com/copilot_internal/user")
        case .moonshot:      return ("Kimi", "moonshot", "https://api.moonshot.cn/v1/users/me/balance")
        case .stepfun:       return ("StepFun", "stepfun", "https://api.stepfun.com/v1/accounts")
        case .siliconflow:   return ("SiliconFlow", "siliconflow", "https://api.siliconflow.cn/v1/user/info")
        case .aiHubMix:      return ("AiHubMix", "aihubmix", "https://aihubmix.com/dashboard/billing/remain")
        case .newAPI:        return ("New-API / One-API", "new-api", "")
        case .sub2API:       return ("Sub2API", "sub2api", "")
        case .openAIBilling: return ("OpenAI Billing", "openai-billing", "")
        }
    }

    public var displayName: String { meta.name }
    public var defaultEndpointURL: String { meta.endpoint }
    public var canonicalSlug: String { meta.slug }
    public var requiresSecondarySecret: Bool { self == .volcengine || self == .tencentCloud }
}

public struct CustomProviderConfig: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var kind: ExtraProviderKind
    public var displayName: String
    public var endpointURL: String?
    public var accountLabel: String?
    public var isEnabled: Bool
    public var authHeaderName: String?
    public var authPrefix: String?
    public var regionID: String?
    public var httpMethod: String?
    public var balancePath: String?
    public var extraHeaders: [String: String]?

    private static let forbiddenHeaderNames: Set<String> = [
        "authorization", "proxy-authorization", "cookie", "x-api-key", "api-key"
    ]

    public var keychainAccount: String { "provider.\(id)" }
    public var secondaryKeychainAccount: String { "provider.\(id).secondary" }
    public var safeExtraHeaders: [String: String] { Self.sanitizeExtraHeaders(extraHeaders) ?? [:] }

    public static func sanitizeExtraHeaders(_ raw: [String: String]?) -> [String: String]? {
        guard let raw, !raw.isEmpty else { return nil }
        var cleaned: [String: String] = [:]
        for (k, v) in raw {
            let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
            let val = v.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !val.isEmpty, !forbiddenHeaderNames.contains(key.lowercased()) else { continue }
            cleaned[key] = val
        }
        return cleaned.isEmpty ? nil : cleaned
    }

    public var normalizedSlug: String {
        if kind != .customHTTP { return kind.canonicalSlug }
        let cleaned = displayName.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
        let s = String(String.UnicodeScalarView(cleaned))
        return s.isEmpty ? "custom" : s
    }

    public init(
        id: String = UUID().uuidString, kind: ExtraProviderKind, displayName: String,
        endpointURL: String? = nil, accountLabel: String? = nil, isEnabled: Bool = true,
        authHeaderName: String? = nil, authPrefix: String? = nil, regionID: String? = nil,
        httpMethod: String? = nil, balancePath: String? = nil, extraHeaders: [String: String]? = nil
    ) {
        self.id = id; self.kind = kind; self.displayName = displayName
        self.endpointURL = endpointURL; self.accountLabel = accountLabel; self.isEnabled = isEnabled
        self.authHeaderName = authHeaderName; self.authPrefix = authPrefix; self.regionID = regionID
        self.httpMethod = httpMethod; self.balancePath = balancePath
        self.extraHeaders = Self.sanitizeExtraHeaders(extraHeaders)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        kind = try c.decode(ExtraProviderKind.self, forKey: .kind)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? kind.displayName
        endpointURL = try c.decodeIfPresent(String.self, forKey: .endpointURL)
        accountLabel = try c.decodeIfPresent(String.self, forKey: .accountLabel)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        authHeaderName = try c.decodeIfPresent(String.self, forKey: .authHeaderName)
        authPrefix = try c.decodeIfPresent(String.self, forKey: .authPrefix)
        regionID = try c.decodeIfPresent(String.self, forKey: .regionID)
        httpMethod = try c.decodeIfPresent(String.self, forKey: .httpMethod)
        balancePath = try c.decodeIfPresent(String.self, forKey: .balancePath)
        extraHeaders = Self.sanitizeExtraHeaders(try c.decodeIfPresent([String: String].self, forKey: .extraHeaders))
    }
}

public enum ProviderMetricKind: String, Codable, Equatable, Sendable {
    case percentWindow, balance, countQuota
}

public struct ProviderMetricLine: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let kind: ProviderMetricKind
    public let usedPercent: Double?
    public let amount: Double?
    public let limit: Double?
    public let unit: String?
    public let formattedValue: String?
    public let resetsAt: Date?
    public let level: QuotaHealthLevel
    public let isAside: Bool

    public var displayText: String? { formattedValue }
    public var remainingPercent: Double? { usedPercent.map { max(0.0, min(100.0, 100.0 - $0)) } }

    public func isActive(relativeTo referenceDate: Date) -> Bool {
        switch kind {
        case .balance:
            if let amount { return amount > 0.0 }
            if let formattedValue, !formattedValue.isEmpty { return !formattedValue.contains("-") }
            return false
        case .percentWindow:
            guard usedPercent != nil else { return false }
            return resetsAt.map { $0 > referenceDate } ?? true
        case .countQuota:
            if let resetsAt, resetsAt <= referenceDate { return false }
            return (limit ?? 0.0) > 0.0 || (usedPercent ?? 0.0) > 0.0
        }
    }

    public init(
        id: String? = nil, label: String, kind: ProviderMetricKind, usedPercent: Double? = nil,
        amount: Double? = nil, limit: Double? = nil, unit: String? = nil, formattedValue: String? = nil,
        resetsAt: Date? = nil, level: QuotaHealthLevel = .unknown, isAside: Bool = false
    ) {
        self.id = id ?? "\(kind.rawValue):\(label)"; self.label = label; self.kind = kind
        self.usedPercent = usedPercent; self.amount = amount; self.limit = limit; self.unit = unit
        self.formattedValue = formattedValue; self.resetsAt = resetsAt; self.level = level; self.isAside = isAside
    }

    public func withThresholds(nearThreshold: Double, warnThreshold: Double) -> ProviderMetricLine {
        guard kind != .balance, let used = usedPercent else { return self }
        let nextLevel = QuotaHealthLevel.from(usedPercent: used, limitHit: level == .exhausted && used < 100.0, nearThreshold: nearThreshold, warnThreshold: warnThreshold)
        guard nextLevel != level else { return self }
        return ProviderMetricLine(
            id: id, label: label, kind: kind, usedPercent: usedPercent, amount: amount, limit: limit,
            unit: unit, formattedValue: formattedValue, resetsAt: resetsAt, level: nextLevel, isAside: isAside
        )
    }
}

public struct ExternalProviderSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let providerKey: String
    public let kind: ExtraProviderKind
    public let displayName: String
    public let shortBadge: String
    public let accountLabel: String?
    public let planName: String?
    public let metrics: [ProviderMetricLine]
    public let sourceName: String
    public let updatedAt: Date
    public let errorMessage: String?

    public var providerSlug: String { providerKey }
    public var hasActiveUsage: Bool { metrics.contains { $0.isActive(relativeTo: updatedAt) } }
    public var effectiveLevel: QuotaHealthLevel { metrics.map(\.level).max() ?? .unknown }
    public var primaryMetric: ProviderMetricLine? { metrics.first(where: { !$0.isAside }) ?? metrics.first }

    public init(
        id: String, providerKey: String, kind: ExtraProviderKind, displayName: String,
        shortBadge: String? = nil, accountLabel: String? = nil, planName: String? = nil,
        metrics: [ProviderMetricLine], sourceName: String, updatedAt: Date = Date(), errorMessage: String? = nil
    ) {
        self.id = id; self.providerKey = providerKey; self.kind = kind; self.displayName = displayName
        self.shortBadge = shortBadge ?? ProviderRegistry.shortBadge(forSlug: providerKey, displayName: displayName)
        self.accountLabel = accountLabel; self.planName = planName; self.metrics = metrics
        self.sourceName = sourceName; self.updatedAt = updatedAt; self.errorMessage = errorMessage
    }

    public func withThresholds(nearThreshold: Double, warnThreshold: Double) -> ExternalProviderSnapshot {
        ExternalProviderSnapshot(
            id: id, providerKey: providerKey, kind: kind, displayName: displayName, shortBadge: shortBadge,
            accountLabel: accountLabel, planName: planName,
            metrics: metrics.map { $0.withThresholds(nearThreshold: nearThreshold, warnThreshold: warnThreshold) },
            sourceName: sourceName, updatedAt: updatedAt, errorMessage: errorMessage
        )
    }
}

public protocol QuotaProviderAdapter: Sendable {
    var adapterID: String { get }
    var kind: ExtraProviderKind { get }
    func hasLocalCredentials() -> Bool
    func fetchSnapshots(now: Date) async -> [ExternalProviderSnapshot]
}

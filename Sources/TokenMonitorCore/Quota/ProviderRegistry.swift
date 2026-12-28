// INPUT: Local ~/.config/magpie/quotas.json file, AppPreferences custom provider definitions, and shared HTTP/date/window parsing helpers.
// OUTPUT: ProviderRegistry factory, deduplication helpers, 10s-bounded HTTPQuotaClient, shared windows[] parser, and MagpieQuotasAdapter.
// POS: Plugin provider registry and shared external adapter transport in Sources/TokenMonitorCore/Quota/ProviderRegistry.swift.

import Foundation

enum HTTPOutcome<T> { case success(T), failure(String) }

enum HTTPQuotaClient {
    static func trimmedSecret(_ config: CustomProviderConfig, lookup: SecretLookup) -> String? {
        guard let s = lookup(config.keychainAccount)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
    static func hasKey(_ config: CustomProviderConfig, lookup: SecretLookup) -> Bool { config.isEnabled && trimmedSecret(config, lookup: lookup) != nil }

    static func resolveEndpoint(_ config: CustomProviderConfig) -> String {
        if let custom = config.endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { return custom }
        if let reg = ProviderPresetCatalog.descriptor(for: config.kind)?.resolvedEndpointURL(regionID: config.regionID, customURL: config.endpointURL), !reg.isEmpty { return reg }
        return config.kind.defaultEndpointURL
    }

    static func get(urlString: String, method: String = "GET", authHeader: (name: String, value: String)?, extraHeaders: [String: String] = [:], timeout: TimeInterval, secretToRedact: String?) async -> HTTPOutcome<(data: Data, status: Int)> {
        guard let url = URL(string: urlString) else { return .failure("Invalid URL") }
        var req = URLRequest(url: url); req.httpMethod = method; req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        if let auth = authHeader { req.setValue(auth.value, forHTTPHeaderField: auth.name) }
        do {
            let (data, resp) = try await ProviderRegistry.externalHTTPSession.data(for: req)
            return .success((data, (resp as? HTTPURLResponse)?.statusCode ?? 200))
        } catch { return .failure(BalanceExpressionParser.redactSecret(secretToRedact, in: error.localizedDescription)) }
    }

    static func snapshot(config: CustomProviderConfig, kind: ExtraProviderKind, providerKey: String, defaultName: String, sourceName: String, planName: String? = nil, accountLabel: String? = nil, metrics: [ProviderMetricLine], errorMessage: String? = nil, now: Date) -> ExternalProviderSnapshot {
        ExternalProviderSnapshot(id: "custom:\(config.id)", providerKey: providerKey, kind: kind, displayName: config.displayName.isEmpty ? defaultName : config.displayName, accountLabel: accountLabel ?? config.accountLabel, planName: planName, metrics: metrics, sourceName: sourceName, updatedAt: now, errorMessage: errorMessage)
    }

    static func errorSnapshot(config: CustomProviderConfig, kind: ExtraProviderKind, providerKey: String, defaultName: String, sourceName: String, message: String, planName: String? = nil, accountLabel: String? = nil, now: Date) -> ExternalProviderSnapshot {
        snapshot(config: config, kind: kind, providerKey: providerKey, defaultName: defaultName, sourceName: sourceName, planName: planName, accountLabel: accountLabel, metrics: [], errorMessage: message, now: now)
    }

    static func fetchBearer(
        config: CustomProviderConfig, kind: ExtraProviderKind, providerKey: String,
        defaultName: String, sourceName: String, timeout: TimeInterval, secretLookup: SecretLookup,
        extraHeaders: [String: String] = [:], now: Date,
        urlResolver: ((CustomProviderConfig) -> String)? = nil,
        onStatus: ((Data, Int, String) -> [ExternalProviderSnapshot]?)? = nil,
        parse: (Data, String) -> HTTPOutcome<ExternalProviderSnapshot>
    ) async -> [ExternalProviderSnapshot] {
        guard let secret = trimmedSecret(config, lookup: secretLookup) else { return [] }
        let endpoint = urlResolver?(config) ?? resolveEndpoint(config); guard URL(string: endpoint) != nil else { return [] }
        let fail = { (m: String) in [errorSnapshot(config: config, kind: kind, providerKey: providerKey, defaultName: defaultName, sourceName: sourceName, message: m, now: now)] }
        switch await get(urlString: endpoint, authHeader: ("Authorization", "Bearer \(secret)"), extraHeaders: extraHeaders, timeout: timeout, secretToRedact: secret) {
        case .failure(let msg): return fail(msg)
        case .success(let (data, status)):
            if let override = onStatus?(data, status, endpoint) { return override }
            guard (200...299).contains(status) else { return fail(BalanceExpressionParser.extractVendorError(data: data, statusCode: status, secretToRedact: secret)) }
            switch parse(data, endpoint) { case .success(let snap): return [snap]; case .failure(let msg): return fail(msg) }
        }
    }

    static func balanceLevel(_ amount: Double) -> QuotaHealthLevel { amount <= 0 ? .exhausted : (amount < 1.0 ? .warning : .ok) }

    static func spanLabel(_ span: TimeInterval) -> String {
        if span == 30 * 86_400 { return "Month" }
        if span > 86_400, Int(span) % 86_400 == 0 { return "\(Int(span) / 86_400)d" }
        if span >= 3600, Int(span) % 3600 == 0 { return "\(Int(span) / 3600)h" }
        return span > 0 ? "\(max(1, Int(span) / 60))m" : "Allowance"
    }
}

public enum ProviderRegistry {
    public static let magpieSkippedProviderSlugs: Set<String> = ["claude", "codex", "antigravity", "agy-cli", "ai-studio"]
    public static let externalHTTPTimeout: TimeInterval = 10.0
    public static let externalHTTPSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = externalHTTPTimeout
        c.timeoutIntervalForResource = externalHTTPTimeout; c.waitsForConnectivity = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData; return URLSession(configuration: c)
    }()

    private static let badgeMap: [String: String] = [
        "grok": "GRK", "xai": "GRK", "zcode": "ZCD", "zhipu": "GLM", "glm": "GLM", "zai": "ZAI",
        "deepseek": "DSK", "openrouter": "OPR", "mistral": "MST", "copilot": "CPL", "cursor": "CSR",
        "workbuddy": "WBD", "gemini": "GEM", "ai-studio": "GEM", "kimi": "KMI", "kimi-code": "KMI",
        "moonshot": "KMI", "minimax": "MMX", "qwen": "QWN", "volcengine": "ARK", "ark": "ARK",
        "tencent-cloud": "TCT", "tencent": "TCT", "stepfun": "STP", "siliconflow": "SLF",
        "ollama-cloud": "OLM", "ollama": "OLM", "opencode-go": "OPG", "opencode": "OPG",
        "cline": "CLN", "commandcode": "CMD", "aihubmix": "AHM", "new-api": "API",
        "one-api": "API", "sub2api": "S2A", "openai-billing": "OAI"
    ]

    public static func shortBadge(forSlug slug: String, displayName: String) -> String {
        if let hit = badgeMap[slug.lowercased()] { return hit }
        let prefix = String(String.UnicodeScalarView(displayName.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })).uppercased().prefix(3)
        return prefix.isEmpty ? "EXT" : String(prefix)
    }

    public static func makeAdapter(for config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) -> (any QuotaProviderAdapter)? {
        let t = externalHTTPTimeout
        switch config.kind {
        case .claudeOAuth: return ClaudeOAuthQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .codexOAuth: return CodexOAuthQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .deepseek: return DeepSeekBalanceAdapter(config: config, timeout: t, secretLookup: secretLookup)
        case .openRouter: return OpenRouterCreditsAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .moonshot: return MoonshotBalanceAdapter(config: config, timeout: t, secretLookup: secretLookup)
        case .stepfun: return StepFunBalanceAdapter(config: config, timeout: t, secretLookup: secretLookup)
        case .siliconflow: return SiliconFlowBalanceAdapter(config: config, timeout: t, secretLookup: secretLookup)
        case .kimiCode: return KimiCodeQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .zhipuGLM, .zai: return ZhipuPlanQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .minimax: return MiniMaxPlanQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .volcengine: return VolcengineArkQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .tencentCloud: return TencentCloudPlanQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .ollamaCloud: return OllamaCloudAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .openCodeGo: return OpenCodeGoAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .cline: return ClineQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .commandCode: return CommandCodeAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .copilot: return CopilotQuotaAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .aiHubMix: return AiHubMixBalanceAdapter(config: config, timeout: t, secretLookup: secretLookup)
        case .newAPI, .sub2API, .openAIBilling: return RelayPanelAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .customHTTP: return CustomHTTPProviderAdapter(config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, timeout: t, secretLookup: secretLookup)
        case .magpieSync: return nil
        }
    }

    public static func makeAdapters(preferences: AppPreferences, magpieQuotasURL: URL = MagpieQuotasAdapter.defaultFileURL, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) -> [any QuotaProviderAdapter] {
        var adapters: [any QuotaProviderAdapter] = preferences.syncMagpieQuotas
            ? [MagpieQuotasAdapter(fileURL: magpieQuotasURL, nearThreshold: preferences.criticalThresholdPercent, warnThreshold: preferences.warningThresholdPercent)] : []
        adapters.append(contentsOf: preferences.customProviders.filter(\.isEnabled).compactMap { makeAdapter(for: $0, nearThreshold: preferences.criticalThresholdPercent, warnThreshold: preferences.warningThresholdPercent, secretLookup: secretLookup) })
        return adapters
    }

    public static func deduplicateSnapshots(_ snapshots: [ExternalProviderSnapshot], customProviders: [CustomProviderConfig]) -> [ExternalProviderSnapshot] {
        let enabled = customProviders.filter(\.isEnabled); guard !enabled.isEmpty else { return sortSnapshots(snapshots) }
        let slugs = Set(enabled.map(\.normalizedSlug)), names = Set(enabled.map { $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return sortSnapshots(snapshots.filter { $0.kind != .magpieSync || (!slugs.contains($0.providerKey.lowercased()) && !names.contains($0.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())) })
    }

    public static func sortSnapshots(_ snapshots: [ExternalProviderSnapshot]) -> [ExternalProviderSnapshot] {
        snapshots.sorted { $0.displayName != $1.displayName ? $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending : $0.id < $1.id }
    }

    public static func parseFlexibleISO8601(_ raw: String?) -> Date? { DateParsing.parseISO(raw) }
    static func parseDateAny(_ raw: Any?) -> Date? { DateParsing.parseDateAny(raw) }

    static func doubleValue(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? nil : n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func currencySymbol(for code: String) -> String {
        switch code.uppercased() { case "CNY", "RMB", "JPY": return "¥"; case "USD": return "$"; case "EUR": return "€"; case "GBP": return "£"; default: return "\(code.uppercased()) " }
    }

    static func formatCompactAmount(_ value: Double, unit: String?) -> String {
        let u = unit?.uppercased() ?? "", sym = ["USD", "CNY", "EUR", "GBP"].contains(u) ? currencySymbol(for: u) : ""
        return sym + String(format: abs(value.rounded() - value) < 0.005 ? "%.0f" : "%.2f", value)
    }

    static func normalizeWindowLabel(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch t.lowercased() {
        case "5 hours", "5 hour", "5h": return "5h"
        case "7 days", "7 day", "7d", "weekly": return "7d"
        case "24 hours", "1 day", "daily": return "24h"
        case "month", "monthly": return "Month"
        default: return t
        }
    }

    static func parseWindowsArray(_ windows: [[String: Any]], idPrefix: String, includeLabelInID: Bool, nearThreshold: Double, warnThreshold: Double, now: Date) -> (metrics: [ProviderMetricLine], hasFutureActive: Bool) {
        var metrics: [ProviderMetricLine] = [], hasFuture = false
        for (idx, w) in windows.enumerated() where (w["text"] as? Bool) != true {
            let label = normalizeWindowLabel((w["name"] as? String) ?? (w["label"] as? String) ?? "Window \(idx + 1)")
            let used = doubleValue(w["used"]) ?? doubleValue(w["used_percent"]) ?? doubleValue(w["usedPercent"])
            let amount = doubleValue(w["amount"]), limit = doubleValue(w["limit"])
            let unit = (w["unit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = (w["display"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resetsAt = parseDateAny(w["resetsAt"] ?? w["resets_at"])
            guard used != nil || (limit ?? 0) > 0 || amount != nil else { continue }
            if let resetsAt, resetsAt > now { hasFuture = true }
            let pct: Double? = used.map { max(0, min(100, $0)) } ?? ((amount != nil && (limit ?? 0) > 0) ? max(0, min(100, (amount! / limit!) * 100)) : nil)
            let isCount = (limit ?? 0) > 0
            let formatted: String? = (display?.isEmpty == false) ? display : (isCount && amount != nil && limit != nil ? "\(formatCompactAmount(amount!, unit: unit)) / \(formatCompactAmount(limit!, unit: unit))" : nil)
            metrics.append(ProviderMetricLine(
                id: includeLabelInID ? "\(idPrefix):\(idx):\(label)" : "\(idPrefix):w:\(idx)", label: label,
                kind: isCount ? .countQuota : .percentWindow, usedPercent: pct, amount: amount, limit: limit, unit: unit,
                formattedValue: formatted, resetsAt: resetsAt, level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold),
                isAside: (w["aside"] as? Bool) ?? false
            ))
        }
        return (metrics, hasFuture)
    }
}

public struct MagpieQuotasAdapter: QuotaProviderAdapter {
    public static var defaultFileURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/magpie/quotas.json") }
    public static let defaultMaxAgeSeconds: TimeInterval = 7 * 86_400
    public let adapterID = "magpie-quotas", kind: ExtraProviderKind = .magpieSync
    public let fileURL: URL; public let maxAgeSeconds, nearThreshold, warnThreshold: TimeInterval

    public init(fileURL: URL = defaultFileURL, maxAgeSeconds: TimeInterval = defaultMaxAgeSeconds, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0) {
        self.fileURL = fileURL; self.maxAgeSeconds = maxAgeSeconds; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold
    }
    public func hasLocalCredentials() -> Bool { FileManager.default.isReadableFile(atPath: fileURL.path) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return Self.parseQuotasJSON(data, now: now, maxAgeSeconds: maxAgeSeconds, nearThreshold: nearThreshold, warnThreshold: warnThreshold)
    }

    public static func parseQuotasJSON(_ data: Data, now: Date = Date(), maxAgeSeconds: TimeInterval = defaultMaxAgeSeconds, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0) -> [ExternalProviderSnapshot] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var results: [ExternalProviderSnapshot] = []
        for (entryKey, rawValue) in root {
            guard let entry = rawValue as? [String: Any], let quota = entry["quota"] as? [String: Any] else { continue }
            let slug = ((quota["provider"] as? String) ?? entryKey.split(separator: "/").first.map(String.init) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !slug.isEmpty, !ProviderRegistry.magpieSkippedProviderSlugs.contains(slug) else { continue }
            let updatedAt = ProviderRegistry.parseFlexibleISO8601(quota["readAt"] as? String) ?? ProviderRegistry.parseFlexibleISO8601(entry["at"] as? String)
            let parsedWin: (metrics: [ProviderMetricLine], hasFutureActive: Bool) = (quota["windows"] as? [[String: Any]]).map { ProviderRegistry.parseWindowsArray($0, idPrefix: entryKey, includeLabelInID: true, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) } ?? ([], false)
            guard (updatedAt.map { now.timeIntervalSince($0) <= maxAgeSeconds } ?? true) || parsedWin.hasFutureActive else { continue }
            var metrics = parsedWin.metrics
            if let balRaw = (quota["balance"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !balRaw.isEmpty {
                let p = parseBalanceString(balRaw)
                if let amt = p.maxPositiveAmount, amt > 0 { metrics.append(ProviderMetricLine(id: "\(entryKey):balance", label: "Balance", kind: .balance, amount: amt, unit: p.currency, formattedValue: balRaw, level: p.level)) }
            }
            guard !metrics.isEmpty else { continue }
            let rawName = (quota["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let plan = (quota["plan"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), user = (quota["user"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            results.append(ExternalProviderSnapshot(
                id: "magpie:\(entryKey)", providerKey: slug, kind: .magpieSync, displayName: (rawName?.isEmpty == false) ? rawName! : slug.capitalized,
                accountLabel: (user?.isEmpty == false) ? user : nil, planName: (plan?.isEmpty == false) ? plan : nil,
                metrics: metrics, sourceName: "magpie-quotas", updatedAt: updatedAt ?? now
            ))
        }
        return ProviderRegistry.sortSnapshots(results)
    }

    private static func parseBalanceString(_ raw: String) -> (maxPositiveAmount: Double?, currency: String?, level: QuotaHealthLevel) {
        let values: [(Double, String?)] = raw.components(separatedBy: "·").compactMap { part in
            let s = part.trimmingCharacters(in: .whitespacesAndNewlines)
            let cur: String? = (s.contains("¥") || s.uppercased().contains("CNY")) ? "CNY" : ((s.contains("$") || s.uppercased().contains("USD")) ? "USD" : ((s.contains("€") || s.uppercased().contains("EUR")) ? "EUR" : nil))
            return Double(s.filter { $0.isNumber || $0 == "." || $0 == "-" }).map { ($0, cur) }
        }
        guard let best = values.max(by: { $0.0 < $1.0 }) else { return (nil, nil, .unknown) }
        return best.0 > 0 ? (best.0, best.1, best.0 < 1.0 ? .warning : .ok) : (nil, best.1, .exhausted)
    }
}

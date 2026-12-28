// INPUT: CustomProviderConfig, KeychainStore API keys, local Copilot editor credentials, and HTTPQuotaClient.
// OUTPUT: Built-in subscription & coding-plan quota adapters (KimiCode, Zhipu/Z.ai, MiniMax, OllamaCloud, OpenCodeGo, ClinePass, CommandCode, GitHub Copilot).
// POS: Unified rolling-window plan quota adapters in Sources/TokenMonitorCore/Quota/PlanQuotaAdapters.swift.

import Foundation

public struct KimiCodeQuotaAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "kimi-code:\(config.id)" }; public var kind: ExtraProviderKind { .kimiCode }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(config: config, kind: .kimiCode, providerKey: "kimi-code", defaultName: "Kimi Code", sourceName: "kimi-code", timeout: timeout, secretLookup: secretLookup, now: now) { data, _ in
            Self.parseUsageJSON(data, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map(HTTPOutcome.success) ?? .failure("No usage windows in Kimi Code response")
        }
    }

    public static func parseUsageJSON(_ data: Data, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func parseReset(_ d: [String: Any]) -> Date? { ["resetTime", "resetAt", "reset_at", "reset_time"].compactMap { ProviderRegistry.parseDateAny(d[$0]) }.first }
        func buildCount(_ d: [String: Any], label: String, span: TimeInterval) -> (TimeInterval, ProviderMetricLine)? {
            guard let lim = ProviderRegistry.doubleValue(d["limit"]), lim > 0 else { return nil }
            guard let used = ProviderRegistry.doubleValue(d["used"]) ?? ProviderRegistry.doubleValue(d["remaining"]).map({ max(0, lim - $0) }) else { return nil }
            let pct = max(0, min(100, (used / lim) * 100))
            return (span, ProviderMetricLine(id: "\(config.id):kimi:\(label)", label: label, kind: .percentWindow, usedPercent: pct, resetsAt: parseReset(d), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
        }
        var entries: [(span: TimeInterval, line: ProviderMetricLine)] = []
        for item in (root["limits"] as? [[String: Any]]) ?? [] {
            let win = (item["window"] as? [String: Any]) ?? [:], dur = ProviderRegistry.doubleValue(win["duration"]) ?? 0, unit = ((win["timeUnit"] as? String) ?? "").uppercased()
            let span: TimeInterval = unit.contains("MINUTE") ? dur * 60 : unit.contains("HOUR") ? dur * 3600 : unit.contains("DAY") ? dur * 86_400 : unit.contains("WEEK") ? dur * 7 * 86_400 : unit.contains("MONTH") ? dur * 30 * 86_400 : 0
            if let b = buildCount((item["detail"] as? [String: Any]) ?? win, label: HTTPQuotaClient.spanLabel(span), span: span) { entries.append(b) }
        }
        if let usage = root["usage"] as? [String: Any], let b = buildCount(usage, label: "7d", span: 7 * 86_400) { entries.append(b) }
        if let usages = root["usages"] as? [String: Any] {
            var shares: [(span: TimeInterval, line: ProviderMetricLine)] = []
            for (snake, camel, label, span) in [("limit_5h", "limit5h", "5h", 5.0 * 3600), ("limit_7d", "limit7d", "7d", 7.0 * 86_400), ("limit_month_total", "limitMonthTotal", "Month", 30.0 * 86_400), ("limit_month_code", "limitMonthCode", "Month", 30.0 * 86_400)] where !shares.contains(where: { $0.span == span }) {
                guard let d = (usages[snake] as? [String: Any]) ?? (usages[camel] as? [String: Any]), let ratio = ProviderRegistry.doubleValue(d["used_ratio"] ?? d["usedRatio"]), ratio.isFinite else { continue }
                let pct = max(0, min(100, ratio * 100))
                shares.append((span, ProviderMetricLine(id: "\(config.id):kimi-share:\(label)", label: label, kind: .percentWindow, usedPercent: pct, resetsAt: parseReset(d), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold))))
            }
            if !shares.isEmpty {
                let spans = Set(shares.map(\.span)); entries.removeAll { spans.contains($0.span) }; entries.append(contentsOf: shares)
                entries.sort { ($0.span > 0 ? $0.span : .greatestFiniteMagnitude) < ($1.span > 0 ? $1.span : .greatestFiniteMagnitude) }
            }
        }
        guard !entries.isEmpty else { return nil }
        return HTTPQuotaClient.snapshot(config: config, kind: .kimiCode, providerKey: "kimi-code", defaultName: "Kimi Code", sourceName: "kimi-code", planName: "Membership", metrics: entries.map(\.line), now: now)
    }
}

public struct ZhipuPlanQuotaAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "\(config.kind.canonicalSlug):\(config.id)" }; public var kind: ExtraProviderKind { config.kind }
    public enum ParseOutcome { case success(ExternalProviderSnapshot), keyRefused(String), noPlan(String) }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        guard let secret = HTTPQuotaClient.trimmedSecret(config, lookup: secretLookup) else { return [] }
        let base = HTTPQuotaClient.resolveEndpoint(config), org = config.safeExtraHeaders["Bigmodel-Organization"], proj = config.safeExtraHeaders["Bigmodel-Project"]
        let teamURL = base + (base.contains("?") ? "&type=2" : "?type=2")
        let err = { (m: String) in [HTTPQuotaClient.errorSnapshot(config: config, kind: config.kind, providerKey: config.kind.canonicalSlug, defaultName: config.kind == .zai ? "Z.ai" : "Zhipu GLM", sourceName: config.kind == .zai ? "zai-plan" : "zhipu-plan", message: m, now: now)] }
        if org?.isEmpty == false && proj?.isEmpty == false {
            switch await query(urlString: teamURL, secret: secret, org: org, proj: proj, now: now) { case .success(let s): return [s]; case .keyRefused(let m), .noPlan(let m): return err(m) }
        }
        switch await query(urlString: base, secret: secret, org: nil, proj: nil, now: now) {
        case .success(let s): return [s]
        case .keyRefused(let m): return err(m)
        case .noPlan(let firstErr):
            if case .success(let ts) = await query(urlString: teamURL, secret: secret, org: org, proj: proj, now: now) { return [ts] }
            return err(firstErr)
        }
    }

    private func query(urlString: String, secret: String, org: String?, proj: String?, now: Date) async -> ParseOutcome {
        var hdrs = ["Accept-Language": "en-US,en"]
        if let org, !org.isEmpty, let proj, !proj.isEmpty { hdrs["Bigmodel-Organization"] = org; hdrs["Bigmodel-Project"] = proj; hdrs["Set-Language"] = config.kind == .zhipuGLM ? "zh" : "en" }
        switch await HTTPQuotaClient.get(urlString: urlString, authHeader: ("Authorization", secret), extraHeaders: hdrs, timeout: timeout, secretToRedact: secret) {
        case .failure(let msg): return .noPlan(msg)
        case .success(let (data, status)):
            if status == 401 { return .keyRefused(BalanceExpressionParser.extractVendorError(data: data, statusCode: status, secretToRedact: secret)) }
            guard (200...299).contains(status) else { return .noPlan(BalanceExpressionParser.extractVendorError(data: data, statusCode: status, secretToRedact: secret)) }
            return Self.parsePlanJSON(data, config: config, isTeamFallback: urlString.contains("type=2"), nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
        }
    }

    public static func parsePlanJSON(_ data: Data, config: CustomProviderConfig, isTeamFallback: Bool = false, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ParseOutcome {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .noPlan("Invalid Zhipu response") }
        if let ok = root["success"] as? Bool, !ok {
            let code = Int(ProviderRegistry.doubleValue(root["code"]) ?? 0), msg = (root["msg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Request refused"
            return (1000...1005).contains(code) ? .keyRefused("Key refused (\(code)): \(msg)") : .noPlan(msg)
        }
        guard let d = root["data"] as? [String: Any], let limits = d["limits"] as? [[String: Any]], !limits.isEmpty else { return .noPlan("No Coding Plan quota on this key") }
        let metrics: [ProviderMetricLine] = limits.enumerated().map { idx, item in
            let typeStr = ((item["type"] as? String) ?? "").uppercased(), unit = Int(ProviderRegistry.doubleValue(item["unit"]) ?? 0), num = Int(ProviderRegistry.doubleValue(item["number"]) ?? 0)
            let pct = max(0, min(100, ProviderRegistry.doubleValue(item["percentage"]) ?? 0))
            let (label, aside): (String, Bool) = typeStr == "TIME_LIMIT" ? ("MCP · Month", true) : unit == 3 ? ("\(num > 0 ? num : 5)h", false) : unit == 6 ? ("7d", false) : ("Allowance", false)
            return ProviderMetricLine(id: "\(config.id):zhipu:\(idx):\(label)", label: label, kind: .percentWindow, usedPercent: pct, resetsAt: ProviderRegistry.parseDateAny(item["nextResetTime"]), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold), isAside: aside)
        }
        let rawLvl = (d["level"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let planName = isTeamFallback ? "GLM Coding Team" : ((rawLvl?.isEmpty == false) ? "Coding \(rawLvl!.capitalized)" : "Coding Plan")
        return .success(HTTPQuotaClient.snapshot(config: config, kind: config.kind, providerKey: config.kind.canonicalSlug, defaultName: config.kind == .zai ? "Z.ai" : "Zhipu GLM", sourceName: config.kind == .zai ? "zai-plan" : "zhipu-plan", planName: planName, metrics: metrics, now: now))
    }
}

public struct MiniMaxPlanQuotaAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "minimax:\(config.id)" }; public var kind: ExtraProviderKind { .minimax }
    public enum ParseResult { case success(ExternalProviderSnapshot), failure(String) }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(config: config, kind: .minimax, providerKey: "minimax", defaultName: "MiniMax", sourceName: "minimax-plan", timeout: timeout, secretLookup: secretLookup, now: now) { data, _ in
            switch Self.parseRemainsJSON(data, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) { case .success(let s): return .success(s); case .failure(let m): return .failure(m) }
        }
    }

    public static func parseRemainsJSON(_ data: Data, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ParseResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let base = root["base_resp"] as? [String: Any] else { return .failure("No MiniMax plan payload") }
        let code = Int(ProviderRegistry.doubleValue(base["status_code"]) ?? -1)
        if code != 0 { let m = (base["status_msg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines); return .failure((m?.isEmpty == false) ? m! : "MiniMax error \(code)") }
        guard let remains = root["model_remains"] as? [[String: Any]], !remains.isEmpty else { return .failure("No Coding Plan windows on this key") }
        var metrics: [ProviderMetricLine] = []
        for (bIdx, b) in remains.enumerated() {
            let modelName = ((b["model_name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines); guard !modelName.isEmpty else { continue }
            let isGen = modelName.caseInsensitiveCompare("general") == .orderedSame
            let intSt = Int(ProviderRegistry.doubleValue(b["current_interval_status"]) ?? 0), wkSt = Int(ProviderRegistry.doubleValue(b["current_weekly_status"]) ?? 0)
            let intTot = ProviderRegistry.doubleValue(b["current_interval_total_count"]), wkTot = ProviderRegistry.doubleValue(b["current_weekly_total_count"])
            if intSt == 3 && wkSt == 3 && intTot == 0 && wkTot == 0 { continue }
            let wins: [(left: Double?, st: Int, s: Date?, e: Date?, wk: Bool, c: Double?, tot: Double?)] = [
                (ProviderRegistry.doubleValue(b["current_interval_remaining_percent"]), intSt, ProviderRegistry.parseDateAny(b["start_time"]), ProviderRegistry.parseDateAny(b["end_time"]), false, ProviderRegistry.doubleValue(b["current_interval_usage_count"]), intTot),
                (ProviderRegistry.doubleValue(b["current_weekly_remaining_percent"]), wkSt, ProviderRegistry.parseDateAny(b["weekly_start_time"]), ProviderRegistry.parseDateAny(b["weekly_end_time"]), true, ProviderRegistry.doubleValue(b["current_weekly_usage_count"]), wkTot)
            ]
            for (wIdx, w) in wins.enumerated() where !(w.st == 3 || (w.left == nil && w.st != 2)) {
                let pct = w.st == 2 ? 100.0 : max(0, min(100, 100 - (w.left ?? 0)))
                let span: TimeInterval = (w.s != nil && w.e != nil && w.e! > w.s!) ? w.e!.timeIntervalSince(w.s!) : (w.wk ? 7 * 86_400 : 0)
                let baseLbl = w.wk ? "7d" : HTTPQuotaClient.spanLabel(span), label = isGen ? baseLbl : "\(modelName.prefix(1).uppercased() + modelName.dropFirst()) · \(baseLbl)"
                var mKind: ProviderMetricKind = .percentWindow, amount: Double?, limit: Double?, fmt: String?
                if let c = w.c, let tot = w.tot, let left = w.left, tot > 0, c >= 0, c <= tot {
                    let asUsed = abs(((tot - c) / tot) * 100 - left), asLeft = abs((c / tot) * 100 - left)
                    if min(asUsed, asLeft) <= 1.0 {
                        let res = w.st == 2 ? tot : (asUsed < asLeft ? c : tot - c)
                        mKind = .countQuota; amount = res; limit = tot; fmt = "\(ProviderRegistry.formatCompactAmount(res, unit: nil)) / \(ProviderRegistry.formatCompactAmount(tot, unit: nil))"
                    }
                }
                metrics.append(.init(id: "\(config.id):mmx:\(bIdx):\(wIdx):\(label)", label: label, kind: mKind, usedPercent: pct, amount: amount, limit: limit, formattedValue: fmt, resetsAt: w.e, level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold), isAside: !isGen))
            }
        }
        guard !metrics.isEmpty else { return .failure("No active MiniMax Coding Plan limits") }
        return .success(HTTPQuotaClient.snapshot(config: config, kind: .minimax, providerKey: "minimax", defaultName: "MiniMax", sourceName: "minimax-plan", planName: "Coding Plan", metrics: metrics, now: now))
    }
}

public struct OllamaCloudAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "ollama-cloud:\(config.id)" }; public var kind: ExtraProviderKind { .ollamaCloud }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(config: config, kind: .ollamaCloud, providerKey: "ollama-cloud", defaultName: "Ollama Cloud", sourceName: "ollama-cloud", timeout: timeout, secretLookup: secretLookup, now: now) { data, _ in
            Self.parseBalanceJSON(data, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map(HTTPOutcome.success) ?? .failure("No included or purchased balance in Ollama Cloud reply")
        }
    }

    public static func parseBalanceJSON(_ data: Data, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let purchased = (root["purchased"] as? [String: Any]).flatMap { ProviderRegistry.doubleValue($0["balance_usd"]) }, hasPurch = (purchased ?? 0) > 0
        var metrics: [ProviderMetricLine] = []
        if let inc = root["included"] as? [String: Any] {
            for (k, lbl) in [("session", "Session"), ("weekly", "7d")] {
                if let o = inc[k] as? [String: Any], let left = ProviderRegistry.doubleValue(o["remaining_percent"]) {
                    let pct = max(0, min(100, 100 - left))
                    metrics.append(.init(id: "\(config.id):ollama:\(k)", label: lbl, kind: .percentWindow, usedPercent: pct, resetsAt: ProviderRegistry.parseDateAny(o["resets_at"]), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold), isAside: hasPurch))
                }
            }
            if let allow = ProviderRegistry.doubleValue(inc["allowance_usd"]), let left = ProviderRegistry.doubleValue(inc["balance_usd"]), allow > 0 {
                let used = min(allow, max(0, allow - left)), pct = max(0, min(100, (used / allow) * 100)), period = inc["period"] as? [String: Any], resetsAt = ProviderRegistry.parseDateAny(period?["until"])
                let isMonth = ProviderRegistry.parseDateAny(period?["from"]).flatMap { f in resetsAt.map { let d = $0.timeIntervalSince(f) / 86_400; return d >= 27 && d <= 32 } } ?? false
                metrics.append(.init(id: "\(config.id):ollama:allowance", label: isMonth ? "Month" : "Allowance", kind: .countQuota, usedPercent: pct, amount: used, limit: allow, unit: "USD", formattedValue: String(format: "$%.2f / $%.2f", used, allow), resetsAt: resetsAt, level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
            }
        }
        if let purchased { metrics.append(.init(id: "\(config.id):ollama:purchased", label: "Credits", kind: .balance, amount: purchased, unit: "USD", formattedValue: String(format: "$%.2f", purchased), level: HTTPQuotaClient.balanceLevel(purchased), isAside: !metrics.isEmpty)) }
        return metrics.isEmpty ? nil : HTTPQuotaClient.snapshot(config: config, kind: .ollamaCloud, providerKey: "ollama-cloud", defaultName: "Ollama Cloud", sourceName: "ollama-cloud", planName: "Cloud", metrics: metrics, now: now)
    }
}

public struct OpenCodeGoAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "opencode-go:\(config.id)" }; public var kind: ExtraProviderKind { .openCodeGo }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(
            config: config, kind: .openCodeGo, providerKey: "opencode-go", defaultName: "OpenCode Go", sourceName: "opencode-go",
            timeout: timeout, secretLookup: secretLookup, extraHeaders: ["x-opencode-session": "odo-quota-check"], now: now,
            onStatus: { _, st, _ in st == 403 ? [HTTPQuotaClient.errorSnapshot(config: config, kind: .openCodeGo, providerKey: "opencode-go", defaultName: "OpenCode Go", sourceName: "opencode-go", message: "Key has no OpenCode Go subscription in this workspace", now: now)] : nil },
            parse: { data, _ in Self.parseUsageJSON(data, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map(HTTPOutcome.success) ?? .failure("No rolling, weekly, or monthly window in OpenCode Go reply") }
        )
    }

    public static func parseUsageJSON(_ data: Data, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let usage = root["usage"] as? [String: Any] else { return nil }
        let metrics: [ProviderMetricLine] = [("rolling", "5h"), ("weekly", "7d"), ("monthly", "Month")].compactMap { k, lbl in
            guard let w = usage[k] as? [String: Any], let pct = ProviderRegistry.doubleValue(w["percent"]) else { return nil }
            let c = max(0, min(100, pct))
            return ProviderMetricLine(id: "\(config.id):opencode:\(k)", label: lbl, kind: .percentWindow, usedPercent: c, resetsAt: c > 0 ? ProviderRegistry.parseDateAny(w["resetsAt"]) : nil, level: QuotaHealthLevel.from(usedPercent: c, nearThreshold: nearThreshold, warnThreshold: warnThreshold))
        }
        return metrics.isEmpty ? nil : HTTPQuotaClient.snapshot(config: config, kind: .openCodeGo, providerKey: "opencode-go", defaultName: "OpenCode Go", sourceName: "opencode-go", planName: "Go", metrics: metrics, now: now)
    }
}

public struct ClineQuotaAdapter: QuotaProviderAdapter {
    public static let clineVersion = "3.5.54"
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "cline:\(config.id)" }; public var kind: ExtraProviderKind { .cline }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        guard let secret = HTTPQuotaClient.trimmedSecret(config, lookup: secretLookup) else { return [] }
        let base = HTTPQuotaClient.resolveEndpoint(config).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let hdrs = ["HTTP-Referer": "https://cline.bot", "X-Title": "Cline", "X-IS-MULTIROOT": "false", "X-CLIENT-TYPE": "cline-desktop", "X-CLIENT-VERSION": Self.clineVersion, "User-Agent": "Cline/\(Self.clineVersion)"]
        var metrics: [ProviderMetricLine] = [], limitsErr: String?, balErr: String?
        switch await HTTPQuotaClient.get(urlString: "\(base)/users/me/plan/usage-limits", authHeader: ("Authorization", "Bearer \(secret)"), extraHeaders: hdrs, timeout: timeout, secretToRedact: secret) {
        case .failure(let m): limitsErr = m
        case .success(let (d, st)) where st != 404:
            if (200...299).contains(st) { metrics.append(contentsOf: Self.parseUsageLimitsJSON(d, configID: config.id, nearThreshold: nearThreshold, warnThreshold: warnThreshold)) }
            else { limitsErr = BalanceExpressionParser.extractVendorError(data: d, statusCode: st, secretToRedact: secret) }
        case .success: break
        }
        switch await HTTPQuotaClient.get(urlString: "\(base)/users/me", authHeader: ("Authorization", "Bearer \(secret)"), extraHeaders: hdrs, timeout: timeout, secretToRedact: secret) {
        case .failure(let m): balErr = m
        case .success(let (meD, meSt)) where (200...299).contains(meSt):
            if let uid = Self.extractUserID(from: meD) {
                let esc = uid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? uid
                switch await HTTPQuotaClient.get(urlString: "\(base)/users/\(esc)/balance", authHeader: ("Authorization", "Bearer \(secret)"), extraHeaders: hdrs, timeout: timeout, secretToRedact: secret) {
                case .failure(let m): balErr = m
                case .success(let (bD, bSt)):
                    if (200...299).contains(bSt), let bm = Self.parseBalanceMetricJSON(bD, configID: config.id, isAside: !metrics.isEmpty) { metrics.append(bm) }
                    else if !(200...299).contains(bSt) { balErr = BalanceExpressionParser.extractVendorError(data: bD, statusCode: bSt, secretToRedact: secret) }
                }
            }
        case .success(let (meD, meSt)): balErr = BalanceExpressionParser.extractVendorError(data: meD, statusCode: meSt, secretToRedact: secret)
        }
        if metrics.isEmpty { return [HTTPQuotaClient.errorSnapshot(config: config, kind: .cline, providerKey: "cline", defaultName: "ClinePass", sourceName: "cline-api", message: limitsErr ?? balErr ?? "Cline returned neither limits nor balance", now: now)] }
        let hasPlan = metrics.contains { $0.kind != .balance }
        return [HTTPQuotaClient.snapshot(config: config, kind: .cline, providerKey: "cline", defaultName: "ClinePass", sourceName: "cline-api", planName: hasPlan ? "ClinePass" : "Credits", metrics: metrics, errorMessage: hasPlan ? nil : limitsErr, now: now)]
    }

    public static func parseUsageLimitsJSON(_ data: Data, configID: String, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0) -> [ProviderMetricLine] {
        guard let p = unwrap(data), let limits = p["limits"] as? [[String: Any]] else { return [] }
        return [("five_hour", "5h"), ("weekly", "7d"), ("monthly", "Month")].compactMap { type, lbl in
            guard let f = limits.first(where: { ($0["type"] as? String) == type }), let pct = ProviderRegistry.doubleValue(f["percentUsed"]), pct.isFinite else { return nil }
            let c = max(0, min(100, pct))
            return ProviderMetricLine(id: "\(configID):cline:\(type)", label: lbl, kind: .percentWindow, usedPercent: c, resetsAt: ProviderRegistry.parseDateAny(f["resetsAt"]), level: QuotaHealthLevel.from(usedPercent: c, nearThreshold: nearThreshold, warnThreshold: warnThreshold))
        }
    }
    public static func extractUserID(from data: Data) -> String? {
        guard let p = unwrap(data) else { return nil }
        return ["clineUserId", "subject", "id"].compactMap { (p[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
    public static func parseBalanceMetricJSON(_ data: Data, configID: String, isAside: Bool) -> ProviderMetricLine? {
        guard let p = unwrap(data), let micro = ProviderRegistry.doubleValue(p["balance"]), micro >= 0 else { return nil }
        let usd = micro / 1_000_000.0
        return ProviderMetricLine(id: "\(configID):cline:balance", label: "Credits", kind: .balance, amount: usd, unit: "USD", formattedValue: String(format: (usd == 0 || usd >= 0.01) ? "$%.2f" : "$%.4f", usd), level: HTTPQuotaClient.balanceLevel(usd), isAside: isAside)
    }
    private static func unwrap(_ data: Data) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (root["success"] as? Bool) != false else { return nil }
        return (root["data"] as? [String: Any]) ?? root
    }
}

public struct CommandCodeAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let timeout: TimeInterval
    public var adapterID: String { "commandcode:\(config.id)" }; public var kind: ExtraProviderKind { .commandCode }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }
    public func hasLocalCredentials() -> Bool { HTTPQuotaClient.hasKey(config, lookup: secretLookup) }
    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        await HTTPQuotaClient.fetchBearer(config: config, kind: .commandCode, providerKey: "commandcode", defaultName: "Command Code", sourceName: "commandcode-api", timeout: timeout, secretLookup: secretLookup, now: now) { data, _ in
            Self.parseCreditsJSON(data, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map(HTTPOutcome.success) ?? .failure("Invalid Command Code response")
        }
    }

    private static let planTable: [(String, String, Double)] = [("individual-provider", "Provider", 15), ("individual-pro-v1", "Pro", 80), ("individual-goat", "GOAT", 70), ("individual-ultra", "Ultra", 300), ("individual-max", "Max", 150), ("individual-pro", "Pro", 30), ("individual-go", "Go", 10), ("teams-pro", "Teams Pro", 40)]

    public static func parseCreditsJSON(_ data: Data, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var metrics: [ProviderMetricLine] = [], planName: String?
        if let wl = root["windowLimits"] as? [String: Any] {
            for (k, lbl) in [("fiveHour", "5h"), ("weekly", "7d")] {
                if let w = wl[k] as? [String: Any], let u = ProviderRegistry.doubleValue(w["used"]), let cap = ProviderRegistry.doubleValue(w["cap"]), cap > 0 {
                    let pct = max(0, min(100, (max(0, u) / cap) * 100))
                    metrics.append(.init(id: "\(config.id):cmd:\(k)", label: lbl, kind: .percentWindow, usedPercent: pct, resetsAt: ProviderRegistry.parseDateAny(w["resetAt"]), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
                }
            }
        }
        if let cr = root["credits"] as? [String: Any] {
            let pid = ((cr["planId"] as? String) ?? "").lowercased().replacingOccurrences(of: "_", with: "-")
            let matched = planTable.first { pid.hasPrefix($0.0) }; planName = matched?.1
            let m = ProviderRegistry.doubleValue(cr["monthlyCredits"]).map { max(0, $0) }
            let present = [m, ProviderRegistry.doubleValue(cr["purchasedCredits"]).map { max(0, $0) }, ProviderRegistry.doubleValue(cr["freeCredits"]).map { max(0, $0) }].compactMap { $0 }
            if !present.isEmpty {
                let left = present.reduce(0, +)
                if let pm = matched?.2, pm > 0 {
                    let mv = m ?? 0, pool = max(pm, mv) + (left - mv), used = max(0, pool - left), pct = pool > 0 ? max(0, min(100, (used / pool) * 100)) : 0
                    metrics.append(.init(id: "\(config.id):cmd:credits", label: "Credits", kind: .countQuota, usedPercent: pct, amount: used, limit: pool, unit: "USD", formattedValue: String(format: "$%.2f / $%.2f", used, pool), level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold), isAside: !metrics.isEmpty))
                } else {
                    metrics.append(.init(id: "\(config.id):cmd:balance", label: "Credits", kind: .balance, amount: left, unit: "USD", formattedValue: String(format: "$%.2f", left), level: HTTPQuotaClient.balanceLevel(left), isAside: !metrics.isEmpty))
                }
            }
        }
        return metrics.isEmpty ? nil : HTTPQuotaClient.snapshot(config: config, kind: .commandCode, providerKey: "commandcode", defaultName: "Command Code", sourceName: "commandcode-api", planName: planName ?? "API", metrics: metrics, now: now)
    }
}

public struct CopilotQuotaAdapter: QuotaProviderAdapter {
    public let config: CustomProviderConfig; public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup; private let localCredentialLookup: @Sendable () -> LocalCopilotCredential?; private let timeout: TimeInterval
    public var adapterID: String { "copilot:\(config.id)" }; public var kind: ExtraProviderKind { .copilot }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }, localCredentialLookup: @escaping @Sendable () -> LocalCopilotCredential? = { ProviderPresetCatalog.readLocalCopilotCredential() }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup; self.localCredentialLookup = localCredentialLookup
    }

    private func resolvedCred() -> (token: String, user: String?, host: String?)? {
        if (config.regionID ?? "local") == "local" {
            return localCredentialLookup().map { ($0.token, config.accountLabel ?? $0.user, $0.host) }
        }
        return HTTPQuotaClient.trimmedSecret(config, lookup: secretLookup).map { ($0, config.accountLabel, nil) }
    }
    public func hasLocalCredentials() -> Bool { config.isEnabled && resolvedCred() != nil }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        let err = { (m: String) in [HTTPQuotaClient.errorSnapshot(config: config, kind: .copilot, providerKey: "copilot", defaultName: "GitHub Copilot", sourceName: "github-copilot", message: m, now: now)] }
        guard let cred = resolvedCred() else { return err("No local Copilot login or GitHub token found") }
        let custom = config.endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ep = (custom?.isEmpty == false) ? custom! : (cred.host.map { "https://api.\($0)/copilot_internal/user" } ?? ExtraProviderKind.copilot.defaultEndpointURL)
        let hdrs = ["Editor-Version": "vscode/1.140.0", "Editor-Plugin-Version": "copilot-chat/0.68.0", "Copilot-Integration-Id": "vscode-chat", "User-Agent": "GitHubCopilotChat/0.68.0"]
        switch await HTTPQuotaClient.get(urlString: ep, authHeader: ("Authorization", "token \(cred.token)"), extraHeaders: hdrs, timeout: timeout, secretToRedact: cred.token) {
        case .failure(let msg): return err(msg)
        case .success(let (d, st)):
            guard (200...299).contains(st) else { return err(BalanceExpressionParser.extractVendorError(data: d, statusCode: st, secretToRedact: cred.token)) }
            return Self.parseUserJSON(d, config: config, accountLabel: cred.user, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now).map { [$0] } ?? err("No quota snapshots in GitHub Copilot reply")
        }
    }

    public static func parseUserJSON(_ data: Data, config: CustomProviderConfig, accountLabel: String? = nil, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let snaps = root["quota_snapshots"] as? [String: Any] else { return nil }
        let rawPlan = (root["copilot_plan"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", sku = (root["access_type_sku"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let planName: String? = sku == "free_educational_quota" ? "Education" : sku == "free_limited_copilot" ? "Free" : (["individual": "Pro", "individual_pro": "Pro+", "business": "Business", "enterprise": "Enterprise"][rawPlan.lowercased()] ?? (rawPlan.isEmpty ? nil : rawPlan.prefix(1).uppercased() + rawPlan.dropFirst()))
        let globalReset = DateParsing.parseISO(root["quota_reset_date_utc"] as? String) ?? (root["quota_reset_date"] as? String).flatMap { DateParsing.parseDayKeyDays($0.trimmingCharacters(in: .whitespacesAndNewlines)).map { Date(timeIntervalSince1970: Double($0) * 86_400) } }
        let managed = rawPlan.caseInsensitiveCompare("business") == .orderedSame || rawPlan.caseInsensitiveCompare("enterprise") == .orderedSame
        var metrics: [ProviderMetricLine] = []
        for (id, label) in [("premium_interactions", "Premium"), ("chat", "Chat"), ("completions", "Completions")] {
            guard let w = snaps[id] as? [String: Any] else { continue }
            let resetsAt = ProviderRegistry.parseDateAny(w["quota_reset_at"]) ?? globalReset
            let isAside = (id == "completions") || (id == "premium_interactions" && ((w["overage_permitted"] as? Bool) ?? false) && !managed)
            if (w["unlimited"] as? Bool) == true {
                if id == "premium_interactions", (w["has_quota"] as? Bool) == false { metrics.append(.init(id: "\(config.id):copilot:\(id)", label: label, kind: .percentWindow, usedPercent: 100, resetsAt: resetsAt, level: .exhausted, isAside: isAside)) }
                continue
            }
            let ent = ProviderRegistry.doubleValue(w["entitlement"]); if let ent, ent <= 0 { continue }
            let pct: Double; var amount: Double?, limit: Double?, fmt: String?, mKind: ProviderMetricKind = .percentWindow
            if let ent, let rem = ProviderRegistry.doubleValue(w["quota_remaining"]) {
                let used = max(0, ent - rem); pct = max(0, min(100, (used / ent) * 100)); amount = used; limit = ent; mKind = .countQuota
                fmt = "\(ProviderRegistry.formatCompactAmount(used, unit: nil)) / \(ProviderRegistry.formatCompactAmount(ent, unit: nil))"
            } else if let pctRem = ProviderRegistry.doubleValue(w["percent_remaining"]) { pct = max(0, min(100, 100 - pctRem)) } else { continue }
            metrics.append(.init(id: "\(config.id):copilot:\(id)", label: label, kind: mKind, usedPercent: pct, amount: amount, limit: limit, formattedValue: fmt, resetsAt: resetsAt, level: QuotaHealthLevel.from(usedPercent: pct, nearThreshold: nearThreshold, warnThreshold: warnThreshold), isAside: isAside))
        }
        return metrics.isEmpty ? nil : HTTPQuotaClient.snapshot(config: config, kind: .copilot, providerKey: "copilot", defaultName: "GitHub Copilot", sourceName: "github-copilot", planName: planName ?? "Copilot", accountLabel: accountLabel ?? config.accountLabel, metrics: metrics, now: now)
    }
}

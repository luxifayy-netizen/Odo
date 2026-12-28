// INPUT: AppLanguage enum (.english / .chinese) and numeric values for tokens, USD, percentages, and durations.
// OUTPUT: Bilingual UI strings and overflow-safe, allocation-light formatters matching Clocker.app & Stocker.app.
// POS: Localization & formatting helper in Sources/TokenMonitorCore/Models/Localization.swift.

import Foundation

public enum L10n {
    private static let enMonths = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    @inline(__always)
    public static func tr(_ en: String, _ zh: String, lang: AppLanguage) -> String {
        lang == .chinese ? zh : en
    }

    public static func splitCompactTokens(_ count: Int, lang: AppLanguage = .english) -> (value: String, unit: String?) {
        // Use UInt magnitude so Int.min never overflows abs()
        let mag = count.magnitude
        let sign = count < 0 ? "-" : ""
        if lang == .chinese {
            if mag >= 100_000_000 {
                let yi = Double(mag) / 100_000_000.0
                return (String(format: yi >= 10 ? "%@%.1f" : "%@%.2f", sign, yi), "亿")
            } else if mag >= 10_000 {
                let wan = Double(mag) / 10_000.0
                if wan >= 9_999.5 { return ("\(sign)1.00", "亿") }
                return (String(format: wan >= 100 ? "%@%.0f" : "%@%.1f", sign, wan), "万")
            }
            return ("\(count)", nil)
        }
        if mag >= 1_000_000_000 {
            let b = Double(mag) / 1_000_000_000.0
            return (String(format: b >= 10 ? "%@%.1f" : "%@%.2f", sign, b), "B")
        } else if mag >= 1_000_000 {
            let m = Double(mag) / 1_000_000.0
            if m >= 999.95 { return ("\(sign)1.00", "B") }
            return (String(format: "%@%.1f", sign, m), "M")
        } else if mag >= 1_000 {
            let k = Double(mag) / 1_000.0
            if k >= 999.95 { return ("\(sign)1.0", "M") }
            return (String(format: "%@%.1f", sign, k), "K")
        }
        return ("\(count)", nil)
    }

    public static func formatCompactTokens(_ count: Int, lang: AppLanguage = .english) -> String {
        let p = splitCompactTokens(count, lang: lang)
        return p.value + (p.unit ?? "")
    }

    public static func formatCost(_ usd: Double, currency: CurrencyDisplayMode = .usd) -> String {
        formatGroupedCost(usd, currency: currency)
    }

    public static func formatGroupedCost(_ usd: Double, currency: CurrencyDisplayMode = .usd, decimals: Int? = nil) -> String {
        let sym = currency.symbol
        guard usd.isFinite else { return "\(sym)0.00" }
        let amount = currency.convert(fromUSD: max(0, usd))
        if amount > 0 && amount < 0.01 && decimals == nil { return "<\(sym)0.01" }
        let frac = decimals ?? (amount >= 1000 ? 0 : 2)
        let nf = NumberFormatter()
        nf.locale = Locale(identifier: "en_US_POSIX")
        nf.numberStyle = .decimal
        nf.usesGroupingSeparator = true
        nf.minimumFractionDigits = frac
        nf.maximumFractionDigits = frac
        let body = nf.string(from: NSNumber(value: amount)) ?? String(format: "%.\(frac)f", amount)
        return "\(sym)\(body)"
    }

    public static func formatUSD(_ usd: Double) -> String { formatCost(usd, currency: .usd) }

    public static func formatCountdown(to target: Date?, now: Date = Date(), lang: AppLanguage = .english) -> String {
        guard let target else { return "—" }
        let delta = target.timeIntervalSince(now)
        guard delta.isFinite, delta > 0 else { return tr("resetting", "即将重置", lang: lang) }
        let secs = Int(min(delta, 3_153_600_000))
        if secs == 0 { return tr("resetting", "即将重置", lang: lang) }
        let days = secs / 86_400
        let hours = (secs % 86_400) / 3_600
        let mins = (secs % 3_600) / 60
        if lang == .chinese {
            if days > 0 { return hours > 0 ? "\(days)天 \(hours)小时" : "\(days)天" }
            if hours > 0 { return mins > 0 ? "\(hours)小时 \(mins)分" : "\(hours)小时" }
            return "\(max(1, mins))分"
        }
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(max(1, mins))m"
    }

    public static func formatResetTime(
        to target: Date?, now: Date = Date(), calendar: Calendar = .current,
        timeZone: TimeZone = .current, lang: AppLanguage = .english
    ) -> String? {
        guard let target else { return nil }
        var cal = calendar
        cal.timeZone = timeZone
        let c = cal.dateComponents([.month, .day, .hour, .minute], from: target)
        let hhmm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        if cal.isDate(target, inSameDayAs: now) {
            return tr("Resets at \(hhmm)", "预计 \(hhmm) 重置", lang: lang)
        }
        let m = c.month ?? 1, d = c.day ?? 1
        if lang == .chinese {
            return "预计 \(m)月\(d)日 \(hhmm) 重置"
        }
        let mon = (1...12).contains(m) ? enMonths[m] : "\(m)"
        return "Resets \(mon) \(d), \(hhmm)"
    }

    public static func formatRefreshInterval(_ seconds: Int, lang: AppLanguage = .english) -> String {
        let clamped = max(1, seconds)
        return clamped < 60 ? tr("\(clamped)s", "\(clamped) 秒", lang: lang) : tr("\(clamped / 60)m", "\(clamped / 60) 分钟", lang: lang)
    }

    public static func formatSyncTooltip(
        lastUpdatedAt: Date, refreshIntervalSeconds: Int, timeZone: TimeZone = .current, lang: AppLanguage = .english
    ) -> String {
        guard lastUpdatedAt != .distantPast else {
            return tr("Syncing quota & usage data…", "正在同步配额与用量数据…", lang: lang)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute, .second], from: lastUpdatedAt)
        let timeStr = String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        let intervalStr = formatRefreshInterval(refreshIntervalSeconds, lang: lang)
        return tr("Last synced \(timeStr) · Every \(intervalStr)", "上次同步 \(timeStr) · 每 \(intervalStr)自动刷新", lang: lang)
    }

    public static func localizedWindowLabel(_ raw: String, lang: AppLanguage) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if ["mcp · month", "mcp · monthly", "mcp month"].contains(trimmed.lowercased()) {
            return tr("MCP · Monthly", "MCP 月度", lang: lang)
        }
        func mapSeg(_ seg: String) -> String {
            let s = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            let low = s.lowercased()
            if low.hasPrefix("window "), let n = Int(low.dropFirst(7).trimmingCharacters(in: .whitespaces)) {
                return tr("Window \(n)", "窗口 \(n)", lang: lang)
            }
            switch low {
            case "5h", "5 hours", "5 hour": return "5h"
            case "7d", "7 days", "7 day", "weekly": return "7d"
            case "24h", "24 hours", "1 day", "daily": return "24h"
            case "month", "monthly": return tr("Monthly", "月度", lang: lang)
            case "allowance": return tr("Allowance", "额度", lang: lang)
            case "balance": return tr("Balance", "余额", lang: lang)
            case "api balance": return tr("API Balance", "API 余额", lang: lang)
            case "topped up": return tr("Topped up", "充值余额", lang: lang)
            case "granted": return tr("Granted", "赠送额度", lang: lang)
            case "credits": return tr("Credits", "可用额度", lang: lang)
            case "usage": return tr("Usage", "已用额度", lang: lang)
            case "voucher": return tr("Voucher", "代金券", lang: lang)
            case "account": return tr("Account", "账号余额", lang: lang)
            case "key remain": return tr("Key Remain", "密钥余额", lang: lang)
            case "used": return tr("Used", "已用", lang: lang)
            case "quota": return tr("Quota", "配额", lang: lang)
            case "remaining": return tr("Remaining", "剩余", lang: lang)
            case "session": return tr("Session", "会话", lang: lang)
            case "extra": return tr("Extra", "额外额度", lang: lang)
            case "premium": return tr("Premium", "高级请求", lang: lang)
            case "chat": return tr("Chat", "对话", lang: lang)
            case "completions": return tr("Completions", "补全", lang: lang)
            default: return s
            }
        }
        return trimmed.contains("·") ? trimmed.split(separator: "·").map { mapSeg(String($0)) }.joined(separator: " · ") : mapSeg(trimmed)
    }

    public static func localizedPlanName(_ raw: String?, lang: AppLanguage) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "unavailable": return tr("Unavailable", "暂不可用", lang: lang)
        case "credits": return tr("Credits", "按量余额", lang: lang)
        case "account": return tr("Account", "账号模式", lang: lang)
        case "api key": return tr("API Key", "API 密钥", lang: lang)
        case "relay key": return tr("Relay Key", "中转密钥", lang: lang)
        case "billing": return tr("Billing", "账单计费", lang: lang)
        case "membership": return tr("Membership", "会员套餐", lang: lang)
        default: return raw
        }
    }

    public static func localizedSourceName(_ raw: String, lang: AppLanguage) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "antigravity-hub": return tr("Antigravity Hub", "Antigravity 本地服务", lang: lang)
        case "antigravity-cloud": return tr("Antigravity Cloud", "Antigravity 云端", lang: lang)
        case "magpie-quotas": return tr("Magpie Sync", "Magpie 本地同步", lang: lang)
        case "deepseek-api": return "DeepSeek API"
        case "openrouter-api": return "OpenRouter API"
        case "moonshot-api": return "Moonshot API"
        case "stepfun-api": return "StepFun API"
        case "siliconflow-api": return "SiliconFlow API"
        case "aihubmix-api": return "AiHubMix API"
        case "new-api": return "New-API"
        case "sub2api": return "Sub2API"
        case "openai-billing": return tr("OpenAI Billing", "OpenAI 账单接口", lang: lang)
        case "custom-http": return tr("Custom HTTP", "自定义 HTTP", lang: lang)
        case "claude-oauth": return "Claude OAuth"
        case "codex-oauth": return "ChatGPT / Codex OAuth"
        case "github-copilot": return "GitHub Copilot"
        case "volcengine-ark": return tr("Volcengine Ark", "火山方舟 Ark", lang: lang)
        case "tencent-cloud": return tr("Tencent Cloud", "腾讯云", lang: lang)
        case "zhipu-glm": return tr("Zhipu GLM", "智谱 GLM", lang: lang)
        case "zai-api": return "Z.ai API"
        case "kimi-code": return "Kimi Code"
        case "minimax-api": return "MiniMax API"
        case "ollama-cloud": return "Ollama Cloud"
        case "opencode-go": return "OpenCode Go"
        case "cline-api": return "Cline API"
        case "commandcode-api": return "Command Code API"
        default: return raw
        }
    }

    public static func formatQuotaSubtitle(
        primaryLabel: String?, secondaryLabel: String?, secondaryUsedPercent: Double?,
        secondaryFormattedValue: String?, isBalanceOnly: Bool, metricMode: QuotaMetricMode, lang: AppLanguage
    ) -> String? {
        if let secLabel = secondaryLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !secLabel.isEmpty {
            let loc = localizedWindowLabel(secLabel, lang: lang)
            if let used = secondaryUsedPercent, used.isFinite {
                let clamped = max(0.0, min(100.0, used))
                let val = Int((metricMode == .remaining ? (100.0 - clamped) : clamped).rounded())
                return metricMode == .remaining
                    ? tr("\(loc) \(val)% left", "\(loc) 剩余 \(val)%", lang: lang)
                    : tr("\(loc) \(val)% used", "\(loc) 已用 \(val)%", lang: lang)
            }
            if let formatted = secondaryFormattedValue, !formatted.isEmpty { return "\(loc) · \(formatted)" }
            return loc
        }
        if let pLabel = primaryLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !pLabel.isEmpty {
            let loc = localizedWindowLabel(pLabel, lang: lang)
            let isDuration = ["5h", "7d", "24h", "5 hours", "7 days", "24 hours", "1 day", "weekly", "daily"].contains(pLabel.lowercased())
            return isDuration ? tr("\(loc) window", "\(loc) 周期", lang: lang) : loc
        }
        return isBalanceOnly ? tr("API Balance", "API 余额", lang: lang) : nil
    }
}

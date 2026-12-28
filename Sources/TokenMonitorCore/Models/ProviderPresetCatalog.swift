// INPUT: ExtraProviderKind, AppLanguage, and local Copilot editor config (~/.config/github-copilot/apps.json or hosts.json).
// OUTPUT: Unified 21-provider preset catalog (ProviderPresetCategory, ProviderCredentialMode, ProviderRegionOption, ProviderPresetDescriptor), smart URL/key paste detector, and local Copilot credential reader.
// POS: Provider catalog metadata & detectors in Sources/TokenMonitorCore/Models/ProviderPresetCatalog.swift.

import Foundation

public enum ProviderPresetCategory: String, CaseIterable, Identifiable, Sendable {
    case oauthSignIn, plans, vendorAPI, relays
    public var id: String { rawValue }

    public func title(lang: AppLanguage) -> String {
        switch self {
        case .oauthSignIn: return L10n.tr("OAuth Direct Sign-In", "OAuth 直接登录授权", lang: lang)
        case .plans:       return L10n.tr("Plans & Subscriptions", "套餐与订阅额度", lang: lang)
        case .vendorAPI:   return L10n.tr("Vendor API Balances", "模型厂商 API 余额", lang: lang)
        case .relays:      return L10n.tr("Relays, Panels & Custom", "中转站、面板与自定义", lang: lang)
        }
    }

    public func subtitle(lang: AppLanguage) -> String {
        switch self {
        case .oauthSignIn: return L10n.tr("Browser or device-code sign-in — no manual API key needed", "浏览器或设备码一键登录授权，无需手动复制 API Key", lang: lang)
        case .plans:       return L10n.tr("Rolling 5h / 7d / monthly windows & reset countdowns", "实时监控 5h / 7d / 月度窗口与重置倒计时", lang: lang)
        case .vendorAPI:   return L10n.tr("Direct prepaid balance & low-balance alerts", "实时读取官方 API 余额与低额预警", lang: lang)
        case .relays:      return L10n.tr("New-API, Sub2API, AiHubMix & custom JSON rules", "支持 New-API、Sub2API、AiHubMix 与自定义表达式", lang: lang)
        }
    }
}

public enum ProviderCredentialMode: Equatable, Sendable {
    case apiKey, accessKeyPair, copilotAuth, openRouterOAuth, codexOAuth, claudeOAuth, optionalKey
}

public struct ProviderRegionOption: Identifiable, Hashable, Equatable, Sendable {
    public let id, titleEN, titleZH, endpointURL: String
    public let currencyHint, keysURL: String?

    public func title(lang: AppLanguage) -> String { L10n.tr(titleEN, titleZH, lang: lang) }

    public init(id: String, titleEN: String, titleZH: String, endpointURL: String, currencyHint: String? = nil, keysURL: String? = nil) {
        self.id = id; self.titleEN = titleEN; self.titleZH = titleZH
        self.endpointURL = endpointURL; self.currencyHint = currencyHint; self.keysURL = keysURL
    }
}

public struct ProviderPresetDescriptor: Identifiable, Equatable, Sendable {
    public let kind: ExtraProviderKind
    public let category: ProviderPresetCategory
    public let nameEN, nameZH, capabilityEN, capabilityZH, noteEN, noteZH: String
    public let credentialMode: ProviderCredentialMode
    public let regions: [ProviderRegionOption]
    public let regionLabelEN, regionLabelZH: String
    public let requiresBaseURL: Bool
    public let baseURLPlaceholder: String
    public let primaryKeyLabelEN, primaryKeyLabelZH, primaryKeyPlaceholder: String
    public let primaryKeyPlaceholderZH: String?
    public let secondaryKeyLabelEN, secondaryKeyLabelZH, secondaryKeyPlaceholder: String?
    public let secondaryKeyPlaceholderZH: String?
    public let keysURL: String?
    public let searchKeywords: [String]
    public let supportsZhipuTeam, supportsNewAPIUserHeader, supportsBalancePath: Bool

    public var id: String { kind.rawValue }
    public var slug: String { kind.canonicalSlug }
    public var defaultRegionID: String? { regions.first?.id }

    public init(
        kind: ExtraProviderKind, category: ProviderPresetCategory,
        nameEN: String, nameZH: String, capabilityEN: String, capabilityZH: String,
        noteEN: String, noteZH: String, credentialMode: ProviderCredentialMode = .apiKey,
        regions: [ProviderRegionOption] = [], regionLabelEN: String = "Region", regionLabelZH: String = "区域",
        requiresBaseURL: Bool = false, baseURLPlaceholder: String = "",
        primaryKeyLabelEN: String, primaryKeyLabelZH: String, primaryKeyPlaceholder: String, primaryKeyPlaceholderZH: String? = nil,
        secondaryKeyLabelEN: String? = nil, secondaryKeyLabelZH: String? = nil, secondaryKeyPlaceholder: String? = nil, secondaryKeyPlaceholderZH: String? = nil,
        keysURL: String? = nil, searchKeywords: [String],
        supportsZhipuTeam: Bool = false, supportsNewAPIUserHeader: Bool = false, supportsBalancePath: Bool = false
    ) {
        self.kind = kind; self.category = category
        self.nameEN = nameEN; self.nameZH = nameZH; self.capabilityEN = capabilityEN; self.capabilityZH = capabilityZH
        self.noteEN = noteEN; self.noteZH = noteZH; self.credentialMode = credentialMode
        self.regions = regions; self.regionLabelEN = regionLabelEN; self.regionLabelZH = regionLabelZH
        self.requiresBaseURL = requiresBaseURL; self.baseURLPlaceholder = baseURLPlaceholder
        self.primaryKeyLabelEN = primaryKeyLabelEN; self.primaryKeyLabelZH = primaryKeyLabelZH
        self.primaryKeyPlaceholder = primaryKeyPlaceholder; self.primaryKeyPlaceholderZH = primaryKeyPlaceholderZH
        self.secondaryKeyLabelEN = secondaryKeyLabelEN
        self.secondaryKeyLabelZH = secondaryKeyLabelZH; self.secondaryKeyPlaceholder = secondaryKeyPlaceholder
        self.secondaryKeyPlaceholderZH = secondaryKeyPlaceholderZH
        self.keysURL = keysURL; self.searchKeywords = searchKeywords
        self.supportsZhipuTeam = supportsZhipuTeam; self.supportsNewAPIUserHeader = supportsNewAPIUserHeader
        self.supportsBalancePath = supportsBalancePath
    }

    public func name(lang: AppLanguage) -> String { L10n.tr(nameEN, nameZH, lang: lang) }
    public func capability(lang: AppLanguage) -> String { L10n.tr(capabilityEN, capabilityZH, lang: lang) }
    public func note(lang: AppLanguage) -> String { L10n.tr(noteEN, noteZH, lang: lang) }
    public func regionLabel(lang: AppLanguage) -> String { L10n.tr(regionLabelEN, regionLabelZH, lang: lang) }
    public func primaryKeyLabel(lang: AppLanguage) -> String { L10n.tr(primaryKeyLabelEN, primaryKeyLabelZH, lang: lang) }
    public func primaryKeyPlaceholder(lang: AppLanguage) -> String { L10n.tr(primaryKeyPlaceholder, primaryKeyPlaceholderZH ?? primaryKeyPlaceholder, lang: lang) }
    public func secondaryKeyLabel(lang: AppLanguage) -> String? {
        guard let en = secondaryKeyLabelEN, let zh = secondaryKeyLabelZH else { return nil }
        return L10n.tr(en, zh, lang: lang)
    }
    public func secondaryKeyPlaceholder(lang: AppLanguage) -> String {
        let en = secondaryKeyPlaceholder ?? ""
        return L10n.tr(en, secondaryKeyPlaceholderZH ?? en, lang: lang)
    }

    public func region(for id: String?) -> ProviderRegionOption? {
        if let id, let matched = regions.first(where: { $0.id == id }) { return matched }
        return regions.first
    }

    public func resolvedEndpointURL(regionID: String?, customURL: String?) -> String {
        let trimmed = customURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if requiresBaseURL || kind == .customHTTP || !trimmed.isEmpty { return trimmed }
        if let reg = region(for: regionID), !reg.endpointURL.isEmpty { return reg.endpointURL }
        return kind.defaultEndpointURL
    }

    public func resolvedKeysURL(regionID: String?) -> String? { region(for: regionID)?.keysURL ?? keysURL }

    public func matchesSearch(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        return nameEN.lowercased().contains(q) || nameZH.lowercased().contains(q) || slug.contains(q)
            || capabilityEN.lowercased().contains(q) || capabilityZH.lowercased().contains(q)
            || searchKeywords.contains { $0.lowercased().contains(q) }
    }
}

public struct SmartPasteMatch: Equatable, Sendable {
    public let kind: ExtraProviderKind
    public let regionID, detectedURL, detectedKey: String?
}

public struct LocalCopilotCredential: Equatable, Sendable {
    public let user: String?
    public let token: String
    public let host: String?
    public let sourcePath: String
}

public enum ProviderPresetCatalog {
    public static let allPresets: [ProviderPresetDescriptor] = [
        // 1. Plans & Subscriptions
        .init(
            kind: .kimiCode, category: .plans, nameEN: "Kimi Code", nameZH: "Kimi Code",
            capabilityEN: "5h / 7d / Month", capabilityZH: "5h / 7d / 月额度",
            noteEN: "Monitors Kimi Code membership rolling windows and reset timers.",
            noteZH: "监控 Kimi Code 会员 5 小时、周度与月度额度及重置时间。",
            regions: [
                .init(id: "cn", titleEN: "China (kimi.com)", titleZH: "中国区 (kimi.com)", endpointURL: "https://api.kimi.com/coding/v1/usages", keysURL: "https://www.kimi.com/code/console"),
                .init(id: "global", titleEN: "Global (kimi.ai)", titleZH: "国际版 (kimi.ai)", endpointURL: "https://api.kimi.ai/coding/v1/usages", keysURL: "https://www.kimi.ai/code/console")
            ],
            regionLabelEN: "Region", regionLabelZH: "所属区域",
            primaryKeyLabelEN: "Kimi Code API Key", primaryKeyLabelZH: "Kimi Code API Key", primaryKeyPlaceholder: "sk-kimi-...",
            keysURL: "https://www.kimi.com/code/console", searchKeywords: ["kimi", "moonshot", "coding", "membership", "月之暗面"]
        ),
        .init(
            kind: .zhipuGLM, category: .plans, nameEN: "Zhipu GLM", nameZH: "智谱 GLM",
            capabilityEN: "5h / 7d / MCP", capabilityZH: "5h / 7d / MCP",
            noteEN: "GLM Coding Plan (personal & team) quota windows via BigModel API.",
            noteZH: "监控智谱 GLM Coding Plan 个人/团队 5h、7d 与月度 MCP 配额。",
            regionLabelEN: "Plan", regionLabelZH: "套餐",
            primaryKeyLabelEN: "BigModel API Key", primaryKeyLabelZH: "智谱 API Key", primaryKeyPlaceholder: "id.secret",
            keysURL: "https://open.bigmodel.cn/usercenter/proj-mgmt/apikeys", searchKeywords: ["zhipu", "glm", "bigmodel", "coding plan", "智谱", "清言"],
            supportsZhipuTeam: true
        ),
        .init(
            kind: .zai, category: .plans, nameEN: "Z.ai", nameZH: "Z.ai",
            capabilityEN: "5h / 7d / MCP", capabilityZH: "5h / 7d / MCP",
            noteEN: "Z.ai global GLM Coding Plan rolling allowance and reset countdowns.",
            noteZH: "监控 Z.ai 国际版 GLM Coding Plan 周期额度与重置时间。",
            regionLabelEN: "Plan", regionLabelZH: "套餐",
            primaryKeyLabelEN: "Z.ai API Key", primaryKeyLabelZH: "Z.ai API Key", primaryKeyPlaceholder: "id.secret",
            keysURL: "https://z.ai/manage-apikey/apikey-list", searchKeywords: ["zai", "z.ai", "glm", "zhipu", "coding"],
            supportsZhipuTeam: true
        ),
        .init(
            kind: .minimax, category: .plans, nameEN: "MiniMax", nameZH: "MiniMax",
            capabilityEN: "5h / 7d Plan", capabilityZH: "5h / 7d 套餐",
            noteEN: "MiniMax Coding / Token Plan remaining windows and reset timers.",
            noteZH: "监控 MiniMax Coding / Token Plan 周期余量与重置倒计时。",
            regions: [
                .init(id: "cn", titleEN: "China (minimaxi.com)", titleZH: "中国区 (minimaxi.com)", endpointURL: "https://api.minimaxi.com/v1/token_plan/remains", keysURL: "https://platform.minimaxi.com/user-center/basic-information/interface-key"),
                .init(id: "cn-new", titleEN: "China (minimax.cn)", titleZH: "中国区 (minimax.cn)", endpointURL: "https://api.minimax.cn/v1/token_plan/remains", keysURL: "https://platform.minimaxi.com/user-center/basic-information/interface-key"),
                .init(id: "global", titleEN: "Global (minimax.io)", titleZH: "国际版 (minimax.io)", endpointURL: "https://api.minimax.io/v1/token_plan/remains", keysURL: "https://platform.minimax.io/user-center/basic-information/interface-key")
            ],
            regionLabelEN: "Region", regionLabelZH: "所属区域",
            primaryKeyLabelEN: "MiniMax Plan Key", primaryKeyLabelZH: "MiniMax 套餐 Key", primaryKeyPlaceholder: "sk-cp-...",
            keysURL: "https://platform.minimaxi.com/user-center/basic-information/interface-key", searchKeywords: ["minimax", "minimaxi", "token plan", "coding plan", "稀宇", "海螺"]
        ),
        .init(
            kind: .volcengine, category: .plans, nameEN: "Volcengine Ark", nameZH: "火山方舟 Ark",
            capabilityEN: "5h / 7d / Month", capabilityZH: "5h / 7d / 月额度",
            noteEN: "Queries Coding Plan or Agent Plan usage via Volcengine IAM AccessKey.",
            noteZH: "通过火山引擎 IAM AccessKey 签名查询 Coding / Agent Plan 额度与重置时间。",
            credentialMode: .accessKeyPair,
            regions: [
                .init(id: "coding", titleEN: "Coding Plan (cn-beijing)", titleZH: "Coding Plan（北京）", endpointURL: "https://open.volcengineapi.com/"),
                .init(id: "agent", titleEN: "Agent Plan (cn-beijing)", titleZH: "Agent Plan（北京）", endpointURL: "https://open.volcengineapi.com/"),
                .init(id: "coding-sh", titleEN: "Coding Plan (cn-shanghai)", titleZH: "Coding Plan（上海）", endpointURL: "https://open.volcengineapi.com/"),
                .init(id: "agent-sh", titleEN: "Agent Plan (cn-shanghai)", titleZH: "Agent Plan（上海）", endpointURL: "https://open.volcengineapi.com/")
            ],
            regionLabelEN: "Plan & Region", regionLabelZH: "套餐与地域",
            primaryKeyLabelEN: "AccessKey ID", primaryKeyLabelZH: "AccessKey ID", primaryKeyPlaceholder: "AKLT...",
            secondaryKeyLabelEN: "SecretAccessKey", secondaryKeyLabelZH: "SecretAccessKey", secondaryKeyPlaceholder: "Base64 / Secret Key", secondaryKeyPlaceholderZH: "Base64 / 密钥",
            keysURL: "https://console.volcengine.com/iam/keymanage/", searchKeywords: ["volcengine", "ark", "doubao", "bytedance", "火山", "方舟", "豆包"]
        ),
        .init(
            kind: .tencentCloud, category: .plans, nameEN: "Tencent Cloud", nameZH: "腾讯云 Token Plan",
            capabilityEN: "Enterprise Cycle", capabilityZH: "企业版周期额度",
            noteEN: "Queries Token Plan Enterprise cycle usage via TC3-HMAC-SHA256.",
            noteZH: "通过腾讯云 CAM SecretId/SecretKey 签名查询 Token Plan 企业版周期用量。",
            credentialMode: .accessKeyPair,
            regions: [
                .init(id: "ap-guangzhou", titleEN: "China (Guangzhou)", titleZH: "中国区（广州）", endpointURL: "https://tokenhub.tencentcloudapi.com/"),
                .init(id: "ap-singapore", titleEN: "Global (Singapore)", titleZH: "国际版（新加坡）", endpointURL: "https://tokenhub.tencentcloudapi.com/")
            ],
            regionLabelEN: "Region", regionLabelZH: "所属地域",
            primaryKeyLabelEN: "SecretId", primaryKeyLabelZH: "SecretId", primaryKeyPlaceholder: "AKID...",
            secondaryKeyLabelEN: "SecretKey", secondaryKeyLabelZH: "SecretKey", secondaryKeyPlaceholder: "Tencent Cloud SecretKey", secondaryKeyPlaceholderZH: "腾讯云 SecretKey",
            keysURL: "https://console.cloud.tencent.com/cam/capi", searchKeywords: ["tencent", "tokenhub", "hunyuan", "腾讯", "混元"]
        ),
        .init(
            kind: .ollamaCloud, category: .plans, nameEN: "Ollama Cloud", nameZH: "Ollama Cloud",
            capabilityEN: "Plan + Credits", capabilityZH: "套餐 + 余额",
            noteEN: "Tracks included monthly/session allowance and purchased USD credits.",
            noteZH: "同时追踪 Ollama Cloud 周期配额、重置时间与额外充值余额。",
            primaryKeyLabelEN: "Ollama Cloud API Key", primaryKeyLabelZH: "Ollama Cloud API Key", primaryKeyPlaceholder: "API Key from ollama.com/settings/keys", primaryKeyPlaceholderZH: "在 ollama.com/settings/keys 获取的 API Key",
            keysURL: "https://ollama.com/settings/keys", searchKeywords: ["ollama", "cloud"]
        ),
        .init(
            kind: .openCodeGo, category: .plans, nameEN: "OpenCode Go", nameZH: "OpenCode Go",
            capabilityEN: "5h / 7d / Month", capabilityZH: "5h / 7d / 月额度",
            noteEN: "Monitors OpenCode Go rolling 5-hour, weekly, and monthly subscription caps.",
            noteZH: "监控 OpenCode Go 的 5 小时、周度与月度订阅额度及重置倒计时。",
            regionLabelEN: "Plan", regionLabelZH: "套餐",
            primaryKeyLabelEN: "OpenCode Go API Key", primaryKeyLabelZH: "OpenCode Go API Key", primaryKeyPlaceholder: "Subscriber workspace API Key", primaryKeyPlaceholderZH: "订阅工作区 API Key",
            keysURL: "https://opencode.ai/auth", searchKeywords: ["opencode", "zen", "go", "sst"]
        ),
        .init(
            kind: .cline, category: .plans, nameEN: "ClinePass", nameZH: "Cline / ClinePass",
            capabilityEN: "5h / 7d / Credits", capabilityZH: "5h / 7d / 余额",
            noteEN: "Tracks ClinePass 5h/weekly/monthly limits alongside account USD credits.",
            noteZH: "同时监控 ClinePass 周期额度限制与账号美元余额。",
            regionLabelEN: "Plan", regionLabelZH: "套餐",
            primaryKeyLabelEN: "Cline API Key", primaryKeyLabelZH: "Cline API Key", primaryKeyPlaceholder: "Cline API Key",
            keysURL: "https://app.cline.bot", searchKeywords: ["cline", "clinepass", "bot"]
        ),
        .init(
            kind: .commandCode, category: .plans, nameEN: "Command Code", nameZH: "Command Code",
            capabilityEN: "5h / 7d / Credits", capabilityZH: "5h / 7d / 额度",
            noteEN: "Reads 5-hour & weekly plan caps plus monthly and purchased credits.",
            noteZH: "监控 Command Code 5 小时/周度限额与月度及充值美元余额。",
            regionLabelEN: "Plan", regionLabelZH: "套餐",
            primaryKeyLabelEN: "Command Code API Key", primaryKeyLabelZH: "Command Code API Key", primaryKeyPlaceholder: "Studio API Key", primaryKeyPlaceholderZH: "Studio API Key",
            keysURL: "https://commandcode.ai/settings/keys", searchKeywords: ["commandcode", "command code", "studio"]
        ),
        // 2. OAuth Direct Sign-In
        .init(
            kind: .codexOAuth, category: .oauthSignIn, nameEN: "ChatGPT / Codex", nameZH: "ChatGPT / Codex",
            capabilityEN: "OAuth · Extra account", capabilityZH: "OAuth · 额外账号",
            noteEN: "Sign in with your ChatGPT account via browser OAuth PKCE to monitor additional Plus/Pro/Team quotas.",
            noteZH: "通过浏览器 OAuth 登录额外 ChatGPT / Codex 订阅账号，实时监控 5 小时与周度配额并自动刷新令牌。",
            credentialMode: .codexOAuth, regionLabelEN: "Auth", regionLabelZH: "鉴权方式",
            primaryKeyLabelEN: "ChatGPT OAuth Token", primaryKeyLabelZH: "ChatGPT OAuth 令牌", primaryKeyPlaceholder: "",
            searchKeywords: ["chatgpt", "codex", "openai", "oauth", "plus", "pro", "team", "login"]
        ),
        .init(
            kind: .claudeOAuth, category: .oauthSignIn, nameEN: "Claude", nameZH: "Claude",
            capabilityEN: "OAuth · Extra account", capabilityZH: "OAuth · 额外账号",
            noteEN: "Sign in with your Claude Pro/Max account via OAuth PKCE to track 5h, 7d, Sonnet, and Opus quotas.",
            noteZH: "通过 OAuth 登录额外 Claude Pro/Max 订阅账号，实时监控 5h、7d、Sonnet/Opus 额度并自动续期。",
            credentialMode: .claudeOAuth, regionLabelEN: "Auth", regionLabelZH: "鉴权方式",
            primaryKeyLabelEN: "Claude OAuth Token", primaryKeyLabelZH: "Claude OAuth 令牌", primaryKeyPlaceholder: "",
            searchKeywords: ["claude", "anthropic", "oauth", "pro", "max", "subscription", "login"]
        ),
        .init(
            kind: .copilot, category: .oauthSignIn, nameEN: "GitHub Copilot", nameZH: "GitHub Copilot",
            capabilityEN: "OAuth · Monthly", capabilityZH: "OAuth · 月度配额",
            noteEN: "Sign in directly with GitHub Device Flow OAuth (github.com or GHE), auto-detect local login, or paste a token.",
            noteZH: "支持 GitHub 设备码 OAuth 一键登录（含企业版 GHE）、自动读取本机登录或手动填写 Token。",
            credentialMode: .copilotAuth,
            regions: [
                .init(id: "oauth", titleEN: "GitHub OAuth Sign-In", titleZH: "GitHub OAuth 登录", endpointURL: "https://api.github.com/copilot_internal/user"),
                .init(id: "local", titleEN: "Auto-detect local", titleZH: "读取本机登录", endpointURL: "https://api.github.com/copilot_internal/user"),
                .init(id: "token", titleEN: "Manual Token", titleZH: "手动填写 Token", endpointURL: "https://api.github.com/copilot_internal/user")
            ],
            regionLabelEN: "Auth Source", regionLabelZH: "鉴权方式",
            baseURLPlaceholder: "https://api.github.com/copilot_internal/user",
            primaryKeyLabelEN: "GitHub OAuth Token", primaryKeyLabelZH: "GitHub OAuth Token", primaryKeyPlaceholder: "gho_... / ghu_...",
            keysURL: "https://github.com/settings/copilot", searchKeywords: ["copilot", "github", "vscode", "premium", "oauth", "device", "ghe"]
        ),
        // 3. Vendor Pay-As-You-Go API Balances
        .init(
            kind: .deepseek, category: .vendorAPI, nameEN: "DeepSeek", nameZH: "DeepSeek",
            capabilityEN: "CNY / USD Balance", capabilityZH: "人民币 / 美元余额",
            noteEN: "Reads official DeepSeek API balance including granted vs topped-up split.",
            noteZH: "读取 DeepSeek 官方 API 余额，自动拆分赠送额度与充值余额。",
            primaryKeyLabelEN: "DeepSeek API Key", primaryKeyLabelZH: "DeepSeek API Key", primaryKeyPlaceholder: "sk-...",
            keysURL: "https://platform.deepseek.com/api_keys", searchKeywords: ["deepseek", "深度求索", "whale"]
        ),
        .init(
            kind: .moonshot, category: .vendorAPI, nameEN: "Kimi (Moonshot)", nameZH: "Kimi (月之暗面)",
            capabilityEN: "CNY / USD Balance", capabilityZH: "API 余额",
            noteEN: "Checks pay-as-you-go Moonshot / Kimi platform account balance.",
            noteZH: "实时监控 Kimi 开放平台按量付费账号余额（支持中国区 ¥ / 国际版 $）。",
            regions: [
                .init(id: "cn", titleEN: "China (¥ · moonshot.cn)", titleZH: "中国区 (¥ · moonshot.cn)", endpointURL: "https://api.moonshot.cn/v1/users/me/balance", currencyHint: "CNY", keysURL: "https://platform.kimi.com/console/api-keys"),
                .init(id: "global", titleEN: "Global ($ · moonshot.ai)", titleZH: "国际版 ($ · moonshot.ai)", endpointURL: "https://api.moonshot.ai/v1/users/me/balance", currencyHint: "USD", keysURL: "https://platform.kimi.ai/console/api-keys")
            ],
            regionLabelEN: "Region", regionLabelZH: "所属区域",
            primaryKeyLabelEN: "Moonshot API Key", primaryKeyLabelZH: "Moonshot API Key", primaryKeyPlaceholder: "sk-...",
            keysURL: "https://platform.kimi.com/console/api-keys", searchKeywords: ["kimi", "moonshot", "月之暗面"]
        ),
        .init(
            kind: .stepfun, category: .vendorAPI, nameEN: "StepFun", nameZH: "阶跃星辰 StepFun",
            capabilityEN: "Prepaid + Voucher", capabilityZH: "现金 + 代金券余额",
            noteEN: "Reads StepFun prepaid account balance including cash and voucher totals.",
            noteZH: "读取阶跃星辰账户余额，支持查看现金与代金券明细。",
            regions: [
                .init(id: "cn", titleEN: "China (¥ · stepfun.com)", titleZH: "中国区 (¥ · stepfun.com)", endpointURL: "https://api.stepfun.com/v1/accounts", currencyHint: "CNY", keysURL: "https://platform.stepfun.com/interface-key"),
                .init(id: "global", titleEN: "Global ($ · stepfun.ai)", titleZH: "国际版 ($ · stepfun.ai)", endpointURL: "https://api.stepfun.ai/v1/accounts", currencyHint: "USD", keysURL: "https://platform.stepfun.ai/interface-key")
            ],
            regionLabelEN: "Region", regionLabelZH: "所属区域",
            primaryKeyLabelEN: "StepFun API Key", primaryKeyLabelZH: "StepFun API Key", primaryKeyPlaceholder: "API Key",
            keysURL: "https://platform.stepfun.com/interface-key", searchKeywords: ["stepfun", "step", "阶跃星辰", "跃问"]
        ),
        .init(
            kind: .siliconflow, category: .vendorAPI, nameEN: "SiliconFlow", nameZH: "硅基流动 SiliconFlow",
            capabilityEN: "API Balance", capabilityZH: "API 余额",
            noteEN: "Queries /v1/user/info balance (surfaces console link if vendor retired the endpoint).",
            noteZH: "查询 /v1/user/info 余额（若官方停用接口将清晰提示控制台路径）。",
            regions: [
                .init(id: "cn", titleEN: "China (¥ · siliconflow.cn)", titleZH: "中国区 (¥ · siliconflow.cn)", endpointURL: "https://api.siliconflow.cn/v1/user/info", currencyHint: "CNY", keysURL: "https://cloud.siliconflow.cn/account/ak"),
                .init(id: "global", titleEN: "Global ($ · siliconflow.com)", titleZH: "国际版 ($ · siliconflow.com)", endpointURL: "https://api.siliconflow.com/v1/user/info", currencyHint: "USD", keysURL: "https://cloud.siliconflow.com/account/ak")
            ],
            regionLabelEN: "Region", regionLabelZH: "所属区域",
            primaryKeyLabelEN: "SiliconFlow API Key", primaryKeyLabelZH: "SiliconFlow API Key", primaryKeyPlaceholder: "sk-...",
            keysURL: "https://cloud.siliconflow.cn/account/ak", searchKeywords: ["siliconflow", "siliconcloud", "硅基流动"]
        ),
        // 4. Relays, Aggregators & Self-Hosted Panels
        .init(
            kind: .openRouter, category: .oauthSignIn, nameEN: "OpenRouter", nameZH: "OpenRouter",
            capabilityEN: "OAuth · USD Credits", capabilityZH: "OAuth · 美元额度",
            noteEN: "Sign in directly with OpenRouter PKCE OAuth or paste an API key to track USD credits.",
            noteZH: "支持 OpenRouter 浏览器 PKCE 一键授权登录，或手动填写 API Key 监控美元余额。",
            credentialMode: .openRouterOAuth,
            regions: [
                .init(id: "oauth", titleEN: "Browser OAuth Sign-In", titleZH: "浏览器 OAuth 登录", endpointURL: "https://openrouter.ai/api/v1/credits", keysURL: "https://openrouter.ai/keys"),
                .init(id: "apikey", titleEN: "Manual API Key", titleZH: "手动填写 API Key", endpointURL: "https://openrouter.ai/api/v1/credits", keysURL: "https://openrouter.ai/keys")
            ],
            regionLabelEN: "Auth Method", regionLabelZH: "鉴权方式",
            primaryKeyLabelEN: "OpenRouter API Key", primaryKeyLabelZH: "OpenRouter API Key", primaryKeyPlaceholder: "sk-or-v1-...",
            keysURL: "https://openrouter.ai/keys", searchKeywords: ["openrouter", "router", "aggregator", "oauth", "relay"]
        ),
        .init(
            kind: .aiHubMix, category: .relays, nameEN: "AiHubMix", nameZH: "AiHubMix",
            capabilityEN: "Key / Account $", capabilityZH: "密钥 / 账号余额",
            noteEN: "Supports per-key remaining quota or full account balance via System Access Token.",
            noteZH: "支持单 Key 余量查询，或通过系统访问令牌查询整个账号余额。",
            regions: [
                .init(id: "key", titleEN: "API Key Remain", titleZH: "按 API Key 查余量", endpointURL: "https://aihubmix.com/dashboard/billing/remain", currencyHint: "USD"),
                .init(id: "account", titleEN: "Account Access Token", titleZH: "按系统访问令牌查账号余额", endpointURL: "https://aihubmix.com/api/user/self", currencyHint: "USD")
            ],
            regionLabelEN: "Query Mode", regionLabelZH: "查询方式",
            primaryKeyLabelEN: "API Key or System Access Token", primaryKeyLabelZH: "API Key 或系统访问令牌", primaryKeyPlaceholder: "sk-... / Access Token",
            keysURL: "https://console.aihubmix.com/token", searchKeywords: ["aihubmix", "relay", "中转"]
        ),
        .init(
            kind: .newAPI, category: .relays, nameEN: "New-API / One-API", nameZH: "New-API / One-API",
            capabilityEN: "Relay Quota", capabilityZH: "中转站额度",
            noteEN: "Compatible with New-API, One-API, Veloera & VoAPI relays (/api/usage/token or /api/user/self).",
            noteZH: "兼容主流 New-API / One-API / VoAPI 中转站，自动按 500000 换算美元余额。",
            regions: [
                .init(id: "key", titleEN: "API Key (/api/usage/token)", titleZH: "API Key（查密钥额度）", endpointURL: ""),
                .init(id: "account", titleEN: "Access Token (/api/user/self)", titleZH: "系统令牌（查账号总额）", endpointURL: "")
            ],
            regionLabelEN: "Query Mode", regionLabelZH: "查询模式",
            requiresBaseURL: true, baseURLPlaceholder: "https://relay.example.com",
            primaryKeyLabelEN: "API Key / Access Token", primaryKeyLabelZH: "API Key 或系统访问令牌", primaryKeyPlaceholder: "sk-... / Access Token",
            searchKeywords: ["new-api", "newapi", "one-api", "oneapi", "voapi", "veloera", "apikey.fan", "wandapi", "中转", "公益站"],
            supportsNewAPIUserHeader: true
        ),
        .init(
            kind: .sub2API, category: .relays, nameEN: "Sub2API", nameZH: "Sub2API 面板",
            capabilityEN: "5h/1d/7d + $", capabilityZH: "5h/1d/7d + 余额",
            noteEN: "Reads Sub2API 5h/1d/7d rate-limit windows & remaining USD via /v1/usage or login JWT.",
            noteZH: "读取 Sub2API 面板的 5h/1d/7d 限额窗口与美元余额（支持 Key 或登录 JWT）。",
            regions: [
                .init(id: "key", titleEN: "API Key (/v1/usage)", titleZH: "API Key（限额 + 余额）", endpointURL: ""),
                .init(id: "account", titleEN: "Login JWT (/api/v1/user/profile)", titleZH: "登录 JWT（账号余额）", endpointURL: "")
            ],
            regionLabelEN: "Query Mode", regionLabelZH: "查询模式",
            requiresBaseURL: true, baseURLPlaceholder: "https://sub.example.com",
            primaryKeyLabelEN: "API Key / Login JWT", primaryKeyLabelZH: "API Key 或登录 JWT", primaryKeyPlaceholder: "sk-... / eyJ...",
            searchKeywords: ["sub2api", "corecode", "panel", "中转", "面板"]
        ),
        .init(
            kind: .openAIBilling, category: .relays, nameEN: "OpenAI Billing", nameZH: "OpenAI 账单中转",
            capabilityEN: "Credit Grants", capabilityZH: "账单额度",
            noteEN: "Queries /dashboard/billing/credit_grants on compatible relays (302.AI, CherryIN, etc.).",
            noteZH: "查询兼容 /dashboard/billing/credit_grants 的中转站（如 302.AI、CherryIN 等）。",
            regionLabelEN: "Mode", regionLabelZH: "模式",
            requiresBaseURL: true, baseURLPlaceholder: "https://api.302.ai",
            primaryKeyLabelEN: "API Key", primaryKeyLabelZH: "API Key", primaryKeyPlaceholder: "sk-...",
            searchKeywords: ["openai", "billing", "credit_grants", "302", "cherryin", "relay", "中转"]
        ),
        .init(
            kind: .customHTTP, category: .relays, nameEN: "Custom HTTP", nameZH: "自定义 HTTP 服务商",
            capabilityEN: "JSON / Expr", capabilityZH: "自定义规则",
            noteEN: "Any HTTP JSON endpoint with GET/POST, {key} placeholder, and balancePath JSON expressions.",
            noteZH: "支持任意 HTTP JSON 接口、GET/POST、{key} 占位符及 balancePath 字段表达式。",
            credentialMode: .optionalKey, regionLabelEN: "Method", regionLabelZH: "请求方式",
            requiresBaseURL: true, baseURLPlaceholder: "https://api.example.com/v1/usage",
            primaryKeyLabelEN: "API Key / Token", primaryKeyLabelZH: "API 密钥 / Token", primaryKeyPlaceholder: "sk-... (optional for localhost)", primaryKeyPlaceholderZH: "sk-...（localhost 可留空）",
            searchKeywords: ["custom", "http", "json", "webhook", "自定义", "表达式"], supportsBalancePath: true
        )
    ]

    public static func descriptor(for kind: ExtraProviderKind) -> ProviderPresetDescriptor? {
        allPresets.first { $0.kind == kind }
    }

    public static func presets(in category: ProviderPresetCategory, matching query: String = "") -> [ProviderPresetDescriptor] {
        allPresets.filter { $0.category == category && $0.matchesSearch(query) }
    }

    private static let hostRules: [(needle: String, kind: ExtraProviderKind, region: String?)] = [
        ("deepseek.com", .deepseek, nil), ("openrouter.ai", .openRouter, nil),
        ("github.com", .copilot, "token"),
        ("platform.kimi.com", .moonshot, "cn"), ("platform.kimi.ai", .moonshot, "global"),
        ("kimi.com", .kimiCode, "cn"), ("kimi.ai", .kimiCode, "global"),
        ("moonshot.cn", .moonshot, "cn"), ("moonshot.ai", .moonshot, "global"),
        ("bigmodel.cn", .zhipuGLM, nil), ("minimaxi.com", .minimax, "cn"),
        ("minimax.cn", .minimax, "cn-new"), ("minimax.io", .minimax, "global"),
        ("stepfun.com", .stepfun, "cn"), ("stepfun.ai", .stepfun, "global"),
        ("siliconflow.cn", .siliconflow, "cn"), ("siliconflow.com", .siliconflow, "global"),
        ("ollama.com", .ollamaCloud, nil), ("opencode.ai", .openCodeGo, nil),
        ("cline.bot", .cline, nil), ("commandcode.ai", .commandCode, nil)
    ]

    private static let keyPrefixRules: [(prefix: String, kind: ExtraProviderKind, region: String?)] = [
        ("sk-or-", .openRouter, nil), ("sk-kimi-", .kimiCode, "cn"), ("sk-cp-", .minimax, "cn"),
        ("gho_", .copilot, "token"), ("ghu_", .copilot, "token"), ("github_pat_", .copilot, "token"),
        ("aklt", .volcengine, "coding"), ("akid", .tencentCloud, "ap-guangzhou")
    ]

    public static func detectFromPastedText(_ raw: String) -> SmartPasteMatch? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return nil }

        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let urlToken = tokens.first { $0.lowercased().hasPrefix("http://") || $0.lowercased().hasPrefix("https://") }
        let keyToken = tokens.first { t in
            let l = t.lowercased()
            return !l.hasPrefix("http://") && !l.hasPrefix("https://")
                && (l.hasPrefix("sk-") || l.hasPrefix("gho_") || l.hasPrefix("ghu_") || l.hasPrefix("github_pat_") || l.hasPrefix("aklt") || l.hasPrefix("akid"))
        }

        if let urlToken, let u = URL(string: urlToken), let host = u.host?.lowercased() {
            let path = u.path.lowercased()
            if host == "api.z.ai" || host == "z.ai" { return SmartPasteMatch(kind: .zai, regionID: nil, detectedURL: nil, detectedKey: keyToken) }
            if host.contains("volces.com") || host.contains("volcengine") {
                return SmartPasteMatch(kind: .volcengine, regionID: path.contains("/api/plan") ? "agent" : "coding", detectedURL: nil, detectedKey: keyToken)
            }
            if host.contains("tencentmaas.com") || host.contains("tencentcloud") {
                return SmartPasteMatch(kind: .tencentCloud, regionID: host.contains("intl") ? "ap-singapore" : "ap-guangzhou", detectedURL: nil, detectedKey: keyToken)
            }
            if host.contains("aihubmix.com") {
                return SmartPasteMatch(kind: .aiHubMix, regionID: path.contains("/api/user/self") ? "account" : "key", detectedURL: nil, detectedKey: keyToken)
            }
            if let rule = hostRules.first(where: { host.contains($0.needle) }) {
                return SmartPasteMatch(kind: rule.kind, regionID: rule.region, detectedURL: nil, detectedKey: keyToken)
            }
            let base = "\(u.scheme ?? "https")://\(u.host ?? host)" + (u.port.map { ":\($0)" } ?? "")
            if path.contains("/api/usage/token") || path.contains("/api/user/self") {
                return SmartPasteMatch(kind: .newAPI, regionID: path.contains("/api/user/self") ? "account" : "key", detectedURL: base, detectedKey: keyToken)
            }
            if path.contains("/api/v1/user/profile") || path == "/v1/usage" {
                return SmartPasteMatch(kind: .sub2API, regionID: path.contains("/api/v1/user/profile") ? "account" : "key", detectedURL: base, detectedKey: keyToken)
            }
            if path.contains("/dashboard/billing/credit_grants") {
                return SmartPasteMatch(kind: .openAIBilling, regionID: nil, detectedURL: base, detectedKey: keyToken)
            }
            return SmartPasteMatch(kind: .customHTTP, regionID: nil, detectedURL: urlToken, detectedKey: keyToken)
        }

        if let keyToken {
            let lower = keyToken.lowercased()
            if let rule = keyPrefixRules.first(where: { lower.hasPrefix($0.prefix) }) {
                return SmartPasteMatch(kind: rule.kind, regionID: rule.region, detectedURL: nil, detectedKey: keyToken)
            }
        }
        return nil
    }

    public static func readLocalCopilotCredential(configDir: URL? = nil) -> LocalCopilotCredential? {
        let baseDir = configDir ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/github-copilot", isDirectory: true)
        var gheFallback: LocalCopilotCredential?
        for fileName in ["apps.json", "hosts.json"] {
            let url = baseDir.appendingPathComponent(fileName)
            guard let data = try? Data(contentsOf: url),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for key in dict.keys.sorted() {
                guard let entry = dict[key] as? [String: Any],
                      let tok = (entry["oauth_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !tok.isEmpty else { continue }
                let user = (entry["user"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanUser = (user?.isEmpty == false) ? user : nil
                if key.lowercased().hasPrefix("github.com") {
                    return LocalCopilotCredential(user: cleanUser, token: tok, host: nil, sourcePath: url.path)
                }
                if gheFallback == nil, let hostPart = key.split(separator: ":").first.map(String.init), hostPart.lowercased().hasSuffix(".ghe.com") {
                    gheFallback = LocalCopilotCredential(user: cleanUser, token: tok, host: hostPart, sourcePath: url.path)
                }
            }
        }
        return gheFallback
    }
}

// INPUT: ProviderID and CustomProviderConfig domain types for persistent user settings.
// OUTPUT: Menu bar / panel display enums and backward-compatible Codable AppPreferences struct.
// POS: User preference models in Sources/TokenMonitorCore/Models/AppPreferences.swift.

import Foundation

public enum MenuBarDisplayStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case twoLinePills, miniBars, singleBottleneck, todayTokens, iconOnly
    public var id: String { rawValue }
}

public enum QuotaMetricMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case remaining, used
    public var id: String { rawValue }
}

public enum AppearanceThemeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case light, dark, system, solarizedLight, solarizedDark, nordLight, nordDark, catppuccinLatte, catppuccinMocha, trueBlack
    public var id: String { rawValue }
}

public enum AccentColorPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case theme, system, blue, graphite
    public var id: String { rawValue }
}

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case english = "en", chinese = "zh-Hans"
    public var id: String { rawValue }
}

public enum PanelLayoutMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case stacked, tabbed
    public var id: String { rawValue }
}

public enum PanelModule: String, Codable, CaseIterable, Identifiable, Sendable {
    case quotas, tokens, sessions
    public var id: String { rawValue }
}

public enum RelayViewMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case byProject, byTimeline
    public var id: String { rawValue }
}

public enum CurrencyDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case usd, cny
    public var id: String { rawValue }
    public var symbol: String { self == .usd ? "$" : "¥" }
    public var code: String { self == .usd ? "USD" : "CNY" }
    public var rateFromUSD: Double { self == .usd ? 1.0 : 7.25 }
    public func convert(fromUSD usd: Double) -> Double { usd * rateFromUSD }
    public var toggled: CurrencyDisplayMode { self == .usd ? .cny : .usd }
}

public struct AppPreferences: Codable, Equatable, Sendable {
    public var language: AppLanguage
    public var displayCurrency: CurrencyDisplayMode
    public var appearance: AppearanceThemeMode
    public var accentColor: AccentColorPreference
    public var menuBarStyle: MenuBarDisplayStyle
    public var quotaMetricMode: QuotaMetricMode
    public var pinnedProviders: [ProviderID]
    public var pinnedExtraProviderIDs: [String]
    public var useSystemMenuBarTextColor: Bool
    public var warningThresholdPercent: Double
    public var criticalThresholdPercent: Double
    public var showFloatingAlertPopup: Bool
    public var refreshIntervalSeconds: Int
    public var cloudModelsOnly: Bool
    public var panelLayoutMode: PanelLayoutMode
    public var relayViewMode: RelayViewMode
    public var showQuotasSection: Bool
    public var showTokensSection: Bool
    public var showSessionsSection: Bool
    public var showOnlyActiveProviders: Bool
    public var syncMagpieQuotas: Bool
    public var customProviders: [CustomProviderConfig]
    public var disabledExtraProviderIDs: [String]
    public var hiddenNativeProviders: [ProviderID]

    public var enabledPanelModules: [PanelModule] {
        var out: [PanelModule] = []
        if showQuotasSection { out.append(.quotas) }
        if showTokensSection { out.append(.tokens) }
        if showSessionsSection { out.append(.sessions) }
        return out.isEmpty ? [.quotas] : out
    }

    public static let `default` = AppPreferences(
        language: .english, appearance: .system, menuBarStyle: .twoLinePills, quotaMetricMode: .remaining,
        pinnedProviders: [.claude, .codex, .antigravity], useSystemMenuBarTextColor: false,
        warningThresholdPercent: 75.0, criticalThresholdPercent: 90.0,
        showFloatingAlertPopup: true, refreshIntervalSeconds: 60
    )

    public init(
        language: AppLanguage, displayCurrency: CurrencyDisplayMode = .usd,
        appearance: AppearanceThemeMode, accentColor: AccentColorPreference = .theme,
        menuBarStyle: MenuBarDisplayStyle, quotaMetricMode: QuotaMetricMode,
        pinnedProviders: [ProviderID], pinnedExtraProviderIDs: [String] = [],
        useSystemMenuBarTextColor: Bool, warningThresholdPercent: Double, criticalThresholdPercent: Double,
        showFloatingAlertPopup: Bool, refreshIntervalSeconds: Int, cloudModelsOnly: Bool = true,
        panelLayoutMode: PanelLayoutMode = .tabbed, relayViewMode: RelayViewMode = .byProject,
        showQuotasSection: Bool = true, showTokensSection: Bool = true, showSessionsSection: Bool = true,
        showOnlyActiveProviders: Bool = true, syncMagpieQuotas: Bool = true,
        customProviders: [CustomProviderConfig] = [], disabledExtraProviderIDs: [String] = [],
        hiddenNativeProviders: [ProviderID] = []
    ) {
        self.language = language; self.displayCurrency = displayCurrency; self.appearance = appearance
        self.accentColor = accentColor; self.menuBarStyle = menuBarStyle; self.quotaMetricMode = quotaMetricMode
        self.pinnedProviders = pinnedProviders; self.pinnedExtraProviderIDs = pinnedExtraProviderIDs
        self.useSystemMenuBarTextColor = useSystemMenuBarTextColor
        self.warningThresholdPercent = warningThresholdPercent; self.criticalThresholdPercent = criticalThresholdPercent
        self.showFloatingAlertPopup = showFloatingAlertPopup; self.refreshIntervalSeconds = refreshIntervalSeconds
        self.cloudModelsOnly = cloudModelsOnly; self.panelLayoutMode = panelLayoutMode; self.relayViewMode = relayViewMode
        self.showQuotasSection = showQuotasSection; self.showTokensSection = showTokensSection
        self.showSessionsSection = showSessionsSection; self.showOnlyActiveProviders = showOnlyActiveProviders
        self.syncMagpieQuotas = syncMagpieQuotas; self.customProviders = customProviders
        self.disabledExtraProviderIDs = disabledExtraProviderIDs; self.hiddenNativeProviders = hiddenNativeProviders
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPreferences.default
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? d.language
        displayCurrency = try c.decodeIfPresent(CurrencyDisplayMode.self, forKey: .displayCurrency) ?? d.displayCurrency
        appearance = try c.decodeIfPresent(AppearanceThemeMode.self, forKey: .appearance) ?? d.appearance
        accentColor = try c.decodeIfPresent(AccentColorPreference.self, forKey: .accentColor) ?? d.accentColor
        menuBarStyle = try c.decodeIfPresent(MenuBarDisplayStyle.self, forKey: .menuBarStyle) ?? d.menuBarStyle
        quotaMetricMode = try c.decodeIfPresent(QuotaMetricMode.self, forKey: .quotaMetricMode) ?? d.quotaMetricMode
        pinnedProviders = try c.decodeIfPresent([ProviderID].self, forKey: .pinnedProviders) ?? d.pinnedProviders
        pinnedExtraProviderIDs = try c.decodeIfPresent([String].self, forKey: .pinnedExtraProviderIDs) ?? d.pinnedExtraProviderIDs
        useSystemMenuBarTextColor = try c.decodeIfPresent(Bool.self, forKey: .useSystemMenuBarTextColor) ?? d.useSystemMenuBarTextColor
        warningThresholdPercent = try c.decodeIfPresent(Double.self, forKey: .warningThresholdPercent) ?? d.warningThresholdPercent
        criticalThresholdPercent = try c.decodeIfPresent(Double.self, forKey: .criticalThresholdPercent) ?? d.criticalThresholdPercent
        showFloatingAlertPopup = try c.decodeIfPresent(Bool.self, forKey: .showFloatingAlertPopup) ?? d.showFloatingAlertPopup
        refreshIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshIntervalSeconds) ?? d.refreshIntervalSeconds
        cloudModelsOnly = try c.decodeIfPresent(Bool.self, forKey: .cloudModelsOnly) ?? d.cloudModelsOnly
        panelLayoutMode = try c.decodeIfPresent(PanelLayoutMode.self, forKey: .panelLayoutMode) ?? d.panelLayoutMode
        relayViewMode = try c.decodeIfPresent(RelayViewMode.self, forKey: .relayViewMode) ?? d.relayViewMode
        showQuotasSection = try c.decodeIfPresent(Bool.self, forKey: .showQuotasSection) ?? d.showQuotasSection
        showTokensSection = try c.decodeIfPresent(Bool.self, forKey: .showTokensSection) ?? d.showTokensSection
        showSessionsSection = try c.decodeIfPresent(Bool.self, forKey: .showSessionsSection) ?? d.showSessionsSection
        showOnlyActiveProviders = try c.decodeIfPresent(Bool.self, forKey: .showOnlyActiveProviders) ?? d.showOnlyActiveProviders
        syncMagpieQuotas = try c.decodeIfPresent(Bool.self, forKey: .syncMagpieQuotas) ?? d.syncMagpieQuotas
        customProviders = try c.decodeIfPresent([CustomProviderConfig].self, forKey: .customProviders) ?? d.customProviders
        disabledExtraProviderIDs = try c.decodeIfPresent([String].self, forKey: .disabledExtraProviderIDs) ?? d.disabledExtraProviderIDs
        hiddenNativeProviders = try c.decodeIfPresent([ProviderID].self, forKey: .hiddenNativeProviders) ?? d.hiddenNativeProviders
    }
}

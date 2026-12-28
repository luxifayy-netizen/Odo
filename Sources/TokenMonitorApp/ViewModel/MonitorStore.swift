// INPUT: QuotaMonitorActor, TokenLedgerActor, CcxBridgeActor, AgyxPinGuard, KeychainStore, UserDefaults preferences, and UI actions.
// OUTPUT: @MainActor observable state store for native/extensible/hidden providers, Keychain-backed custom providers, ref-counted refresh, Antigravity pool, and session relay.
// POS: Distilled UI state store in Sources/TokenMonitorApp/ViewModel/MonitorStore.swift.

import Foundation
import AppKit
import SwiftUI
import ServiceManagement
import TokenMonitorCore

public struct FloatingQuotaAlert: Identifiable, Equatable {
    public let id: String
    public let provider: ProviderID?
    public let providerSlug: String
    public let level: QuotaHealthLevel
    public let title, detail: String
    public let recommendation: SmartRelayRecommendation?

    public init(id: String, provider: ProviderID? = nil, providerSlug: String? = nil, level: QuotaHealthLevel, title: String, detail: String, recommendation: SmartRelayRecommendation? = nil) {
        self.id = id; self.provider = provider; self.providerSlug = providerSlug ?? provider?.rawValue ?? "custom"
        self.level = level; self.title = title; self.detail = detail; self.recommendation = recommendation
    }
}

@MainActor
public final class MonitorStore: ObservableObject {
    @Published public var preferences: AppPreferences {
        didSet { persistPreferences(); onMenuBarAppearanceChanged?(); onPanelAppearanceChanged?() }
    }

    @Published public var selectedTokenRange: TokenTimeRange = .thirtyDays
    @Published public var selectedDashboardRange: TokenTimeRange = .today
    @Published public var selectedPanelModule: PanelModule = .quotas
    @Published public var requestedSettingsTab: SettingsSidebarTab? = nil
    @Published public var requestedMainTab: MainWindowTab? = nil
    @Published public var requestedAddProviderSheet = false

    @Published public private(set) var quotas: [ProviderID: ProviderQuotaSnapshot] = [:]
    @Published public private(set) var extraProviders: [ExternalProviderSnapshot] = []
    @Published public private(set) var allDiscoveredExtraProviders: [ExternalProviderSnapshot] = []
    @Published public private(set) var ledger: TokenLedgerSnapshot = .empty
    @Published public private(set) var relay: CcxRelaySnapshot = .unavailable

    @Published public private(set) var isRefreshing = false
    @Published public private(set) var isLoadingRelay = false
    @Published public private(set) var isPerformingAction = false
    @Published public private(set) var isAddingAntigravityAccount = false
    @Published public private(set) var lastUpdatedAt: Date = .distantPast
    @Published public private(set) var dismissedRecommendationKeys: Set<String> = []
    @Published public var statusMessage: (isError: Bool, text: String)?
    @Published public var launchAtLoginEnabled = false

    public var hasLoadedRelay: Bool { relay.updatedAt != .distantPast }
    public var lang: AppLanguage { preferences.language }
    public static func recommendationKey(_ rec: SmartRelayRecommendation) -> String { "\(rec.fromApp):\(rec.toApp):\(rec.sessionId)" }
    public var activeSmartRecommendation: SmartRelayRecommendation? {
        guard let rec = relay.smartRecommendation else { return nil }
        return dismissedRecommendationKeys.contains(Self.recommendationKey(rec)) ? nil : rec
    }
    public func dismissSmartRecommendation(_ rec: SmartRelayRecommendation) { dismissedRecommendationKeys.insert(Self.recommendationKey(rec)) }

    public var onMenuBarAppearanceChanged: (() -> Void)?
    public var onPanelAppearanceChanged: (() -> Void)?
    public var onOpenSettingsRequested: (() -> Void)?
    public var onOpenMainWindowRequested: (() -> Void)?
    public var onShowFloatingAlertCard: ((FloatingQuotaAlert) -> Void)?

    private let quotaActor = QuotaMonitorActor(), ledgerActor = TokenLedgerActor(), ccxActor = CcxBridgeActor(), pinGuard = AgyxPinGuard()
    private let defaults = UserDefaults.standard, prefsKey = "TokenMonitor.Preferences.v1", persistsPreferences: Bool
    private var refreshTimer: Timer?, pinGuardTimer: Timer?, systemColorsObserver: NSObjectProtocol?
    private var noticeDismissTask: Task<Void, Never>?
    private var cachedDisabledCustomSnapshots: [String: ExternalProviderSnapshot] = [:]
    private var activeRefreshCount = 0

    public init(ephemeralPreferences: AppPreferences, quotas: [ProviderID: ProviderQuotaSnapshot], extraProviders: [ExternalProviderSnapshot], ledger: TokenLedgerSnapshot, relay: CcxRelaySnapshot, lastUpdatedAt: Date = Date()) {
        self.persistsPreferences = false; self.preferences = ephemeralPreferences; self.quotas = quotas
        self.extraProviders = extraProviders; self.allDiscoveredExtraProviders = extraProviders
        self.ledger = ledger; self.relay = relay; self.lastUpdatedAt = lastUpdatedAt
    }

    public init() {
        self.persistsPreferences = true
        if let data = UserDefaults.standard.data(forKey: "TokenMonitor.Preferences.v1"),
           let decoded = try? JSONDecoder().decode(AppPreferences.self, from: data) {
            self.preferences = decoded
        } else {
            self.preferences = .default
        }
        self.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)

        Task {
            let cq = await quotaActor.cachedSnapshots(); if !cq.isEmpty { self.quotas = cq }
            let ce = await quotaActor.cachedExtraProviders(); if !ce.isEmpty { self.extraProviders = ce }
            let cd = await quotaActor.allDiscoveredExtraProviders(); if !cd.isEmpty { self.allDiscoveredExtraProviders = cd }
            let cl = await ledgerActor.currentSnapshot(); if cl.scannedSessionCount > 0 { self.ledger = cl }
            self.onMenuBarAppearanceChanged?()
            await pinGuard.syncBaseline()
            await refreshAll(forceSlowCLI: false)
        }
        scheduleTimer()
        schedulePinGuardTimer()
        systemColorsObserver = NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in guard let self, self.preferences.accentColor == .system else { return }; self.objectWillChange.send() }
        }
    }

    public func openSettings(tab: SettingsSidebarTab? = nil) { if let tab { requestedSettingsTab = tab }; onOpenSettingsRequested?() }
    public func openMainWindow(tab: MainWindowTab = .usage) { requestedMainTab = tab; onOpenMainWindowRequested?() }
    public func openAddProviderSheet() { requestedMainTab = .quotas; requestedAddProviderSheet = true; onOpenMainWindowRequested?() }

    // MARK: - Visible, Hidden & Extensible Providers

    public enum OrderedQuotaItem: Identifiable {
        case native(ProviderID)
        case external(ExternalProviderSnapshot)
        public var id: String { switch self { case .native(let p): return "native:\(p.rawValue)"; case .external(let e): return "ext:\(e.id)" } }
    }

    public var visibleNativeProviders: [ProviderID] {
        let hidden = Set(preferences.hiddenNativeProviders)
        return ProviderID.allCases.filter { !hidden.contains($0) && (!preferences.showOnlyActiveProviders || quotas[$0]?.hasActiveUsage == true) }
    }

    public var visibleExternalProviders: [ExternalProviderSnapshot] {
        let disabled = Set(preferences.disabledExtraProviderIDs.map { $0.lowercased() })
        return extraProviders.filter { s in
            !disabled.contains(s.id.lowercased()) && !disabled.contains(s.providerKey.lowercased())
                && (!preferences.showOnlyActiveProviders || s.hasActiveUsage || s.kind != .magpieSync || s.errorMessage != nil || s.effectiveLevel == .exhausted)
        }.sorted { l, r in
            let lb = !l.metrics.isEmpty && l.metrics.allSatisfy { $0.kind == .balance }
            let rb = !r.metrics.isEmpty && r.metrics.allSatisfy { $0.kind == .balance }
            return lb != rb ? !lb : l.displayName.localizedCaseInsensitiveCompare(r.displayName) == .orderedAscending
        }
    }

    public var visibleProviderCount: Int { visibleNativeProviders.count + visibleExternalProviders.count }

    public var orderedVisibleQuotaItems: [OrderedQuotaItem] {
        let all = visibleNativeProviders.map(OrderedQuotaItem.native) + visibleExternalProviders.map(OrderedQuotaItem.external)
        return all.filter(isQuotaItemPinned) + all.filter { !isQuotaItemPinned($0) }
    }

    public var orderedHiddenQuotaItems: [OrderedQuotaItem] {
        let hiddenNative = Set(preferences.hiddenNativeProviders)
        var result: [OrderedQuotaItem] = ProviderID.allCases.filter { hiddenNative.contains($0) }.map(OrderedQuotaItem.native)
        var hiddenExt: [ExternalProviderSnapshot] = [], seen: Set<String> = [], covered: Set<String> = []

        for cfg in preferences.customProviders where !cfg.isEnabled {
            let snap = cachedDisabledCustomSnapshots[cfg.id]
                ?? allDiscoveredExtraProviders.first { Self.matchesCustomConfig($0.id, cfg: cfg) }
                ?? ExternalProviderSnapshot(id: "custom:\(cfg.id)", providerKey: cfg.normalizedSlug, kind: cfg.kind, displayName: cfg.displayName.isEmpty ? cfg.kind.displayName : cfg.displayName, accountLabel: cfg.accountLabel, planName: nil, metrics: [], sourceName: cfg.kind.displayName, updatedAt: Date())
            if seen.insert(snap.id.lowercased()).inserted { hiddenExt.append(snap) }
            for k in [cfg.id, "custom:\(cfg.id)", snap.id, cfg.normalizedSlug] { covered.insert(k.lowercased()) }
        }
        let disabledSet = Set(preferences.disabledExtraProviderIDs.map { $0.lowercased() })
        if !disabledSet.isEmpty {
            for snap in allDiscoveredExtraProviders where disabledSet.contains(snap.id.lowercased()) || disabledSet.contains(snap.providerKey.lowercased()) {
                covered.insert(snap.id.lowercased()); covered.insert(snap.providerKey.lowercased())
                if seen.insert(snap.id.lowercased()).inserted { hiddenExt.append(snap) }
            }
            for rawID in preferences.disabledExtraProviderIDs {
                let low = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !low.isEmpty, !covered.contains(low) else { continue }
                covered.insert(low)
                let fb = fallbackHiddenExternalSnapshot(for: rawID)
                if seen.insert(fb.id.lowercased()).inserted { hiddenExt.append(fb) }
            }
        }
        hiddenExt.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        result.append(contentsOf: hiddenExt.map(OrderedQuotaItem.external))
        return result
    }

    private func fallbackHiddenExternalSnapshot(for rawID: String) -> ExternalProviderSnapshot {
        let t = rawID.trimmingCharacters(in: .whitespacesAndNewlines), parts = t.split(separator: "/", maxSplits: 1).map(String.init)
        let rawSlug = parts.first ?? t, slug = rawSlug.hasPrefix("custom:") ? String(rawSlug.dropFirst(7)) : rawSlug
        let kind = ExtraProviderKind.allCases.first { $0.rawValue.caseInsensitiveCompare(slug) == .orderedSame }
        return ExternalProviderSnapshot(id: t, providerKey: slug.lowercased(), kind: kind ?? .magpieSync, displayName: kind?.displayName ?? ThemeTokens.appDisplayName(slug), accountLabel: parts.count > 1 ? parts[1] : nil, planName: nil, metrics: [], sourceName: L10n.tr("Hidden", "已隐藏", lang: lang), updatedAt: Date())
    }

    private static func matchesCustomConfig(_ snapID: String, cfg: CustomProviderConfig) -> Bool {
        snapID == "custom:\(cfg.id)" || snapID.hasPrefix("custom:\(cfg.id):") || snapID == cfg.id
    }

    public var hiddenProviderCount: Int { orderedHiddenQuotaItems.count }
    public func isQuotaItemPinned(_ item: OrderedQuotaItem) -> Bool { switch item { case .native(let p): return isProviderPinned(p); case .external(let e): return isExtraProviderPinned(id: e.id) } }
    public func togglePinQuotaItem(_ item: OrderedQuotaItem) { switch item { case .native(let p): togglePinProvider(p); case .external(let e): togglePinExtraProvider(id: e.id) } }

    public func hideQuotaItem(_ item: OrderedQuotaItem) {
        switch item {
        case .native(let p):
            if !preferences.hiddenNativeProviders.contains(p) { preferences.hiddenNativeProviders.append(p) }
            preferences.pinnedProviders.removeAll { $0 == p }
        case .external(let s):
            preferences.pinnedExtraProviderIDs.removeAll { $0.caseInsensitiveCompare(s.id) == .orderedSame }
            if let idx = preferences.customProviders.firstIndex(where: { Self.matchesCustomConfig(s.id, cfg: $0) }) {
                let cfg = preferences.customProviders[idx]
                cachedDisabledCustomSnapshots[cfg.id] = s
                preferences.customProviders[idx].isEnabled = false
                extraProviders.removeAll { Self.matchesCustomConfig($0.id, cfg: cfg) }
            } else if !preferences.disabledExtraProviderIDs.contains(where: { $0.caseInsensitiveCompare(s.id) == .orderedSame }) {
                preferences.disabledExtraProviderIDs.append(s.id)
                extraProviders.removeAll { $0.id.caseInsensitiveCompare(s.id) == .orderedSame }
            }
            onMenuBarAppearanceChanged?()
            Task { await refreshExtraProvidersOnly(forceSlowCLI: false) }
        }
    }

    public func unhideQuotaItem(_ item: OrderedQuotaItem) {
        switch item {
        case .native(let p):
            preferences.hiddenNativeProviders.removeAll { $0 == p }; onMenuBarAppearanceChanged?()
        case .external(let s):
            var isCustom = false
            if let idx = preferences.customProviders.firstIndex(where: { Self.matchesCustomConfig(s.id, cfg: $0) }) {
                isCustom = true; preferences.customProviders[idx].isEnabled = true
                let cfg = preferences.customProviders[idx]
                let clear = Set([cfg.id, "custom:\(cfg.id)", cfg.normalizedSlug, s.id, s.providerKey].map { $0.lowercased() })
                preferences.disabledExtraProviderIDs.removeAll { clear.contains($0.lowercased()) }
                if let cached = cachedDisabledCustomSnapshots.removeValue(forKey: cfg.id), !extraProviders.contains(where: { $0.id.caseInsensitiveCompare(cached.id) == .orderedSame }) {
                    extraProviders.append(cached)
                }
            } else {
                preferences.disabledExtraProviderIDs.removeAll { $0.caseInsensitiveCompare(s.id) == .orderedSame || $0.caseInsensitiveCompare(s.providerKey) == .orderedSame }
                if !extraProviders.contains(where: { $0.id.caseInsensitiveCompare(s.id) == .orderedSame }),
                   let live = allDiscoveredExtraProviders.first(where: { $0.id.caseInsensitiveCompare(s.id) == .orderedSame }) {
                    extraProviders.append(live)
                }
            }
            onMenuBarAppearanceChanged?()
            Task { await refreshExtraProvidersOnly(forceSlowCLI: isCustom) }
        }
    }

    public func restoreAllHiddenProviders() {
        preferences.hiddenNativeProviders = []; preferences.disabledExtraProviderIDs = []
        var restoredCustom = false
        for idx in preferences.customProviders.indices where !preferences.customProviders[idx].isEnabled {
            preferences.customProviders[idx].isEnabled = true; restoredCustom = true
            if let cached = cachedDisabledCustomSnapshots.removeValue(forKey: preferences.customProviders[idx].id),
               !extraProviders.contains(where: { $0.id.caseInsensitiveCompare(cached.id) == .orderedSame }) { extraProviders.append(cached) }
        }
        for s in allDiscoveredExtraProviders where !extraProviders.contains(where: { $0.id.caseInsensitiveCompare(s.id) == .orderedSame }) { extraProviders.append(s) }
        onMenuBarAppearanceChanged?()
        Task { await refreshAll(forceSlowCLI: restoredCustom) }
    }

    public var isMagpieDetected: Bool { FileManager.default.fileExists(atPath: MagpieQuotasAdapter.defaultFileURL.path) }
    public var magpieSyncedSnapshots: [ExternalProviderSnapshot] { allDiscoveredExtraProviders.filter { $0.kind == .magpieSync } }

    public func isExtraProviderEnabled(id: String) -> Bool {
        if let c = preferences.customProviders.first(where: { $0.id == id }) { return c.isEnabled }
        return !preferences.disabledExtraProviderIDs.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
    }

    public func addCustomProvider(config: CustomProviderConfig, apiKey: String, secondarySecret: String? = nil, preserveExistingSecretsWhenEmpty: Bool = false) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            if !KeychainStore.save(account: config.keychainAccount, secret: key) {
                showNotice(isError: true, text: L10n.tr("Could not save API key to Keychain", "无法将 API Key 保存到钥匙串", lang: lang))
                return
            }
        } else if !preserveExistingSecretsWhenEmpty { _ = KeychainStore.delete(account: config.keychainAccount) }

        let sec = secondarySecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if config.kind.requiresSecondarySecret {
            if !sec.isEmpty {
                if !KeychainStore.save(account: config.secondaryKeychainAccount, secret: sec) {
                    showNotice(isError: true, text: L10n.tr("Could not save Secret Key to Keychain", "无法将 Secret Key 保存到钥匙串", lang: lang))
                    return
                }
            } else if !preserveExistingSecretsWhenEmpty { _ = KeychainStore.delete(account: config.secondaryKeychainAccount) }
        } else { _ = KeychainStore.delete(account: config.secondaryKeychainAccount) }

        cachedDisabledCustomSnapshots.removeValue(forKey: config.id)
        let isUpdate = preferences.customProviders.contains { $0.id == config.id }
        if let idx = preferences.customProviders.firstIndex(where: { $0.id == config.id }) { preferences.customProviders[idx] = config }
        else { preferences.customProviders.append(config) }
        let clear = Set([config.id, "custom:\(config.id)", config.normalizedSlug].map { $0.lowercased() })
        preferences.disabledExtraProviderIDs.removeAll { clear.contains($0.lowercased()) }
        showNotice(isError: false, text: isUpdate ? L10n.tr("Updated \(config.displayName)", "已更新 \(config.displayName)", lang: lang) : L10n.tr("Added \(config.displayName)", "已添加 \(config.displayName)", lang: lang))
        Task { await refreshExtraProvidersOnly(forceSlowCLI: true); evaluateQuotaAlerts() }
    }

    public func testCustomProvider(config: CustomProviderConfig, primarySecret: String?, secondarySecret: String?, fallbackToExistingKeychain: Bool) async -> ExternalProviderSnapshot? {
        await quotaActor.testCustomProvider(config: config, primarySecret: primarySecret, secondarySecret: secondarySecret, fallbackToExistingKeychain: fallbackToExistingKeychain, preferences: preferences)
    }

    public func removeCustomProvider(id: String) {
        let existing = preferences.customProviders.first(where: { $0.id == id })
        if let existing {
            _ = KeychainStore.delete(account: existing.keychainAccount)
            _ = KeychainStore.delete(account: existing.secondaryKeychainAccount)
        }
        cachedDisabledCustomSnapshots.removeValue(forKey: id)
        preferences.customProviders.removeAll { $0.id == id }
        let matchesID: (String) -> Bool = { $0.caseInsensitiveCompare(id) == .orderedSame || $0.caseInsensitiveCompare("custom:\(id)") == .orderedSame || $0.lowercased().hasPrefix("custom:\(id.lowercased()):") }
        preferences.disabledExtraProviderIDs.removeAll(where: matchesID)
        preferences.pinnedExtraProviderIDs.removeAll(where: matchesID)
        extraProviders.removeAll { matchesID($0.id) }
        allDiscoveredExtraProviders.removeAll { matchesID($0.id) }
        onMenuBarAppearanceChanged?()
        if let name = existing?.displayName, !name.isEmpty {
            showNotice(isError: false, text: L10n.tr("Removed \(name)", "已移除 \(name)", lang: lang))
        }
        Task { await refreshExtraProvidersOnly(forceSlowCLI: false) }
    }

    public func toggleExtraProviderEnabled(id: String) {
        if let idx = preferences.customProviders.firstIndex(where: { $0.id == id }) {
            preferences.customProviders[idx].isEnabled.toggle()
            if preferences.customProviders[idx].isEnabled {
                let c = preferences.customProviders[idx]
                let clear = Set([c.id, "custom:\(c.id)", c.normalizedSlug].map { $0.lowercased() })
                preferences.disabledExtraProviderIDs.removeAll { clear.contains($0.lowercased()) }
            }
        } else if let idx = preferences.disabledExtraProviderIDs.firstIndex(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) {
            preferences.disabledExtraProviderIDs.remove(at: idx)
        } else {
            preferences.disabledExtraProviderIDs.append(id)
        }
        Task { await refreshExtraProvidersOnly(forceSlowCLI: false) }
    }

    public func setShowOnlyActiveProviders(_ enabled: Bool) { preferences.showOnlyActiveProviders = enabled }
    public func setSyncMagpieQuotas(_ enabled: Bool) { preferences.syncMagpieQuotas = enabled; Task { await refreshExtraProvidersOnly(forceSlowCLI: false) } }

    public func reapplyQuotaThresholds() {
        let near = preferences.criticalThresholdPercent, warn = preferences.warningThresholdPercent, now = Date()
        quotas = quotas.mapValues { $0.withThresholds(nearThreshold: near, warnThreshold: warn, now: now) }
        extraProviders = extraProviders.map { $0.withThresholds(nearThreshold: near, warnThreshold: warn) }
        allDiscoveredExtraProviders = allDiscoveredExtraProviders.map { $0.withThresholds(nearThreshold: near, warnThreshold: warn) }
        onMenuBarAppearanceChanged?()
        evaluateQuotaAlerts()
    }

    public func refreshExtraProvidersOnly(forceSlowCLI: Bool = false) async {
        extraProviders = await quotaActor.refreshExtraProviders(preferences: preferences, forceSlowCLI: forceSlowCLI)
        allDiscoveredExtraProviders = await quotaActor.allDiscoveredExtraProviders()
        onMenuBarAppearanceChanged?()
    }

    public func setLightMode(_ wantLight: Bool) {
        switch preferences.appearance {
        case .solarizedLight, .solarizedDark: preferences.appearance = wantLight ? .solarizedLight : .solarizedDark
        case .nordLight, .nordDark: preferences.appearance = wantLight ? .nordLight : .nordDark
        case .catppuccinLatte, .catppuccinMocha: preferences.appearance = wantLight ? .catppuccinLatte : .catppuccinMocha
        case .system, .light, .dark, .trueBlack: preferences.appearance = wantLight ? .light : .dark
        }
    }
    public func toggleLightDark() { setLightMode(ThemeTokens.resolveIsDark(mode: preferences.appearance)) }

    public func togglePinProvider(_ provider: ProviderID) {
        let name = provider.quotaDisplayName
        if let idx = preferences.pinnedProviders.firstIndex(of: provider) {
            preferences.pinnedProviders.remove(at: idx); showNotice(isError: false, text: L10n.tr("Unpinned \(name)", "已取消置顶 \(name)", lang: lang))
        } else {
            preferences.pinnedProviders.append(provider); showNotice(isError: false, text: L10n.tr("Pinned \(name) to Menu Bar", "已置顶 \(name) 到菜单栏", lang: lang))
        }
    }
    public func isProviderPinned(_ provider: ProviderID) -> Bool { preferences.pinnedProviders.contains(provider) }

    public func togglePinExtraProvider(id: String) {
        let name = extraProviders.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.displayName
            ?? allDiscoveredExtraProviders.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.displayName ?? id
        if let idx = preferences.pinnedExtraProviderIDs.firstIndex(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) {
            preferences.pinnedExtraProviderIDs.remove(at: idx); showNotice(isError: false, text: L10n.tr("Unpinned \(name)", "已取消置顶 \(name)", lang: lang))
        } else {
            preferences.pinnedExtraProviderIDs.append(id); showNotice(isError: false, text: L10n.tr("Pinned \(name) to Menu Bar", "已置顶 \(name) 到菜单栏", lang: lang))
        }
    }
    public func isExtraProviderPinned(id: String) -> Bool { preferences.pinnedExtraProviderIDs.contains { $0.caseInsensitiveCompare(id) == .orderedSame } }

    public func isModuleEnabled(_ module: PanelModule) -> Bool {
        switch module { case .quotas: return preferences.showQuotasSection; case .tokens: return preferences.showTokensSection; case .sessions: return preferences.showSessionsSection }
    }

    public func setModuleEnabled(_ module: PanelModule, _ enabled: Bool) {
        guard enabled || preferences.enabledPanelModules.count > 1 || !isModuleEnabled(module) else { return }
        switch module { case .quotas: preferences.showQuotasSection = enabled; case .tokens: preferences.showTokensSection = enabled; case .sessions: preferences.showSessionsSection = enabled }
        if !preferences.enabledPanelModules.contains(selectedPanelModule), let first = preferences.enabledPanelModules.first { selectedPanelModule = first }
    }

    // MARK: - Refresh Loops & Pin Guard

    public func scheduleTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(max(30, preferences.refreshIntervalSeconds)), repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshAll(forceSlowCLI: false) }
        }
    }

    private func schedulePinGuardTimer() {
        guard persistsPreferences else { return }
        pinGuardTimer?.invalidate()
        pinGuardTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isPerformingAction && !self.isAddingAntigravityAccount else { return }
                let outcome = await self.pinGuard.checkOnce(keepPinned: true)
                if outcome.changed {
                    if let imported = outcome.importedEmail { self.showNotice(isError: false, text: L10n.tr("Imported \(imported) from Antigravity", "已从 Antigravity 自动导入 \(imported)", lang: self.lang)) }
                    await self.refreshAll(forceSlowCLI: true)
                }
            }
        }
    }

    public func refreshAll(forceSlowCLI: Bool = false) async {
        if activeRefreshCount > 0 && !forceSlowCLI { return }
        activeRefreshCount += 1; isRefreshing = true; isLoadingRelay = true
        defer {
            activeRefreshCount = max(0, activeRefreshCount - 1)
            isRefreshing = activeRefreshCount > 0
            if activeRefreshCount == 0 { isLoadingRelay = false }
            onMenuBarAppearanceChanged?()
        }

        let near = preferences.criticalThresholdPercent, warn = preferences.warningThresholdPercent
        let currentPrefs = preferences, initialQuotas = quotas

        let quotasTask = Task { @MainActor [weak self] () -> [ProviderID: ProviderQuotaSnapshot] in
            guard let self else { return [:] }
            let fetched = await self.quotaActor.refresh(forceSlowCLI: forceSlowCLI, nearThreshold: near, warnThreshold: warn)
            self.quotas = fetched; self.onMenuBarAppearanceChanged?(); return fetched
        }
        let extraTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.extraProviders = await self.quotaActor.refreshExtraProviders(preferences: currentPrefs, forceSlowCLI: forceSlowCLI)
            self.allDiscoveredExtraProviders = await self.quotaActor.allDiscoveredExtraProviders()
        }
        let ledgerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.ledger = await self.ledgerActor.refresh(forceRescanDirs: forceSlowCLI) { [weak self] partial in
                Task { @MainActor in self?.ledger = partial; self?.onMenuBarAppearanceChanged?() }
            }
        }
        let relayTask = Task { @MainActor [weak self] () -> CcxRelaySnapshot? in
            guard let self else { return nil }
            let r = await self.ccxActor.refresh(quotas: initialQuotas, force: forceSlowCLI)
            self.relay = r; self.isLoadingRelay = false; return r
        }

        let fetchedQuotas = await quotasTask.value
        if let r = await relayTask.value {
            let rec = CcxBridgeActor.computeSmartRecommendation(projects: r.projects, availableApps: r.availableApps, quotas: fetchedQuotas)
            if rec != r.smartRecommendation {
                relay = CcxRelaySnapshot(isInstalled: r.isInstalled, binaryPath: r.binaryPath, version: r.version, availableApps: r.availableApps, projects: r.projects, standaloneAutostartEnabled: r.standaloneAutostartEnabled, pendingHistoryRepairs: r.pendingHistoryRepairs, smartRecommendation: rec, lastError: r.lastError, updatedAt: r.updatedAt)
            }
        }
        await extraTask.value; await ledgerTask.value
        lastUpdatedAt = Date()
        evaluateQuotaAlerts()
    }

    // MARK: - Antigravity Pool Actions

    private func runExclusiveAccountAction(_ work: @escaping () async -> (ok: Bool, message: String), onSuccess: (() -> Void)? = nil, alwaysRefresh: Bool = false) {
        guard !isPerformingAction else { return }
        isPerformingAction = true
        Task {
            let res = await work()
            await pinGuard.syncBaseline()
            self.isPerformingAction = false
            if res.ok { onSuccess?() }
            self.showNotice(isError: !res.ok, text: res.message)
            if res.ok || alwaysRefresh { await refreshAll(forceSlowCLI: true) }
        }
    }

    public func switchAgyxAccount(_ accountKey: String) {
        let l = lang
        runExclusiveAccountAction({ await AntigravityQuotaCollector.switchAgyxAccount(accountKey, lang: l) }, onSuccess: { [weak self] in self?.applyOptimisticAntigravitySwitch(selector: accountKey) }, alwaysRefresh: true)
    }
    public func importCurrentAntigravityAccount() { let l = lang; runExclusiveAccountAction({ let r = await AntigravityQuotaCollector.importCurrentAntigravityAccount(lang: l); return (r.ok, r.message) }) }
    public func removeAntigravityAccount(email: String) { let l = lang; runExclusiveAccountAction({ await AntigravityQuotaCollector.removeAntigravityAccount(email: email, lang: l) }) }
    public func setAntigravityAccountAlias(email: String, alias: String?) {
        let res = AntigravityQuotaCollector.setAntigravityAccountAlias(email: email, alias: alias, lang: lang)
        showNotice(isError: !res.ok, text: res.message)
        if res.ok { Task { await refreshAll(forceSlowCLI: true) } }
    }

    public func addAntigravityAccount(alias: String? = nil) {
        guard !isAddingAntigravityAccount else { return }
        Task { _ = await addAntigravityAccountInteractive(alias: alias) }
    }

    public func addAntigravityAccountInteractive(alias: String? = nil) async -> (ok: Bool, message: String) {
        guard !isAddingAntigravityAccount else { return (false, L10n.tr("Google sign-in is already in progress.", "Google 登录已在进行中。", lang: lang)) }
        isAddingAntigravityAccount = true
        showNotice(isError: false, text: L10n.tr("Opening browser for Google sign-in…", "正在打开浏览器进行 Google 登录…", lang: lang))
        let res = await AntigravityQuotaCollector.addAntigravityAccount(alias: alias, lang: lang) { url in DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
        await pinGuard.syncBaseline(); isAddingAntigravityAccount = false
        let wasCancelled = Task.isCancelled || (!res.ok && (res.message == ProviderOAuthError.cancelled.localizedMessage(lang: lang) || res.message == ProviderOAuthError.cancelled.localizedMessage(lang: .english)))
        if !wasCancelled { showNotice(isError: !res.ok, text: res.message) }
        if res.ok { await refreshAll(forceSlowCLI: true) }
        return (res.ok, res.message)
    }

    private func applyOptimisticAntigravitySwitch(selector: String) {
        guard let existing = quotas[.antigravity], !existing.agyxAccounts.isEmpty else { return }
        let low = selector.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = existing.agyxAccounts.firstIndex(where: { $0.accountKey.lowercased() == low || $0.email.lowercased() == low || $0.alias?.lowercased() == low }) else { return }
        let updated = existing.agyxAccounts.enumerated().map { i, a in
            AgyxAccountQuota(accountKey: a.accountKey, indexNumber: a.indexNumber, email: a.email, alias: a.alias, isCurrent: i == idx, planName: a.planName, fiveHourUsedPercent: a.fiveHourUsedPercent, fiveHourResetsAt: a.fiveHourResetsAt, weeklyUsedPercent: a.weeklyUsedPercent, weeklyResetsAt: a.weeklyResetsAt, buckets: a.buckets, errorMessage: a.errorMessage)
        }
        let target = updated[idx], now = Date(), near = preferences.criticalThresholdPercent, warn = preferences.warningThresholdPercent
        quotas[.antigravity] = ProviderQuotaSnapshot(
            provider: .antigravity, isInstalled: existing.isInstalled, accountLabel: target.email, planName: target.planName,
            fiveHour: target.fiveHourUsedPercent.map { QuotaWindow(label: "5h", durationSeconds: 18_000, usedPercent: $0, resetsAt: target.fiveHourResetsAt, nearThreshold: near, warnThreshold: warn, now: now) },
            weekly: target.weeklyUsedPercent.map { QuotaWindow(label: "7d", durationSeconds: 604_800, usedPercent: $0, resetsAt: target.weeklyResetsAt, nearThreshold: near, warnThreshold: warn, now: now) },
            extraBuckets: target.buckets, agyxAccounts: updated, sourceName: existing.sourceName, updatedAt: now
        )
        onMenuBarAppearanceChanged?()
    }

    // MARK: - Session Relay, Login & Clipboard

    public func initiateRelay(row: RelaySessionRow, to targetApp: String) {
        guard !isPerformingAction else { return }
        let condensedOnly = ["antigravity", "zcode"].contains(targetApp) || ["antigravity", "zcode"].contains(row.sourceApp)
        let isLinked = row.links[targetApp] != nil || (row.linkedTo != nil && (targetApp == "claude" || targetApp == "codex"))
        let staleResume = !condensedOnly && isLinked && (row.partnerTokens ?? 0) >= (row.sourceApp == "codex" ? 250_000 : 150_000) && (row.partnerIdleMinutes ?? 0) >= 55
        let longImport = !condensedOnly && !isLinked && row.sourceApp == "claude" && targetApp == "codex" && (row.ownTokens ?? 0) >= 60_000

        if staleResume || longImport {
            isPerformingAction = true
            Task {
                let est = await ccxActor.estimateTransfer(from: row.sourceApp, sessionId: row.sessionId, to: targetApp)
                self.isPerformingAction = false
                if let est, staleResume || (est.fullImportTokens ?? 0) >= 90_000 {
                    self.presentLongContextAlert(row: row, targetApp: targetApp, estimate: est, isStaleResume: staleResume)
                } else {
                    await executeRelay(sessionId: row.sessionId, from: row.sourceApp, to: targetApp, condensedNew: false)
                }
            }
        } else {
            Task { await executeRelay(sessionId: row.sessionId, from: row.sourceApp, to: targetApp, condensedNew: false) }
        }
    }

    private func presentLongContextAlert(row: RelaySessionRow, targetApp: String, estimate: RelayTransferEstimate, isStaleResume: Bool) {
        let fullStr = L10n.formatCompactTokens(max(1000, estimate.fullImportTokens ?? row.partnerTokens ?? 100_000), lang: lang)
        let smallStr = L10n.formatCompactTokens(max(1000, estimate.condensedTokens ?? 20_000), lang: lang)
        let dst = ThemeTokens.appDisplayName(targetApp)
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = isStaleResume
            ? L10n.tr("\(dst) cache expired (~\(fullStr) tokens)", "目标 \(dst) 会话缓存已过期（约 \(fullStr) Token）", lang: lang)
            : L10n.tr("Long conversation (~\(fullStr) tokens)", "会话较长（完整导入约 \(fullStr) Token）", lang: lang)
        alert.informativeText = L10n.tr("A linked condensed \(dst) conversation reads only ~\(smallStr) tokens instead of ~\(fullStr) tokens.", "新开带压缩进展的关联 \(dst) 对话仅需读取约 \(smallStr) Token。", lang: lang)
        alert.addButton(withTitle: L10n.tr("New Condensed (~\(smallStr))", "新开压缩对话（约 \(smallStr)）", lang: lang))
        alert.addButton(withTitle: L10n.tr("Full (~\(fullStr))", "完整打开（约 \(fullStr)）", lang: lang))
        alert.addButton(withTitle: L10n.tr("Cancel", "取消", lang: lang))
        let resp = alert.runModal()
        guard resp != .alertThirdButtonReturn else { return }
        Task { await executeRelay(sessionId: row.sessionId, from: row.sourceApp, to: targetApp, condensedNew: resp == .alertFirstButtonReturn) }
    }

    public func executeSmartRecommendation(_ rec: SmartRelayRecommendation) {
        guard !isPerformingAction else { return }
        dismissSmartRecommendation(rec)
        Task { await executeRelay(sessionId: rec.sessionId, from: rec.fromApp, to: rec.toApp, condensedNew: false) }
    }

    public func executeRelay(sessionId: String, from sourceApp: String, to targetApp: String, condensedNew: Bool) async {
        isPerformingAction = true
        let outcome = await ccxActor.continueSession(sessionId: sessionId, from: sourceApp, to: targetApp, useCondensedNewConversation: condensedNew, lang: lang)
        isPerformingAction = false
        let noticeText: String = outcome.success
            ? (outcome.message.isEmpty ? outcome.heading : outcome.message)
            : (outcome.message.isEmpty ? outcome.heading : L10n.tr("\(outcome.heading): \(outcome.message)", "\(outcome.heading)：\(outcome.message)", lang: lang))
        showNotice(isError: !outcome.success, text: noticeText)
        await refreshAll(forceSlowCLI: true)
    }

    public func unlinkSession(_ row: RelaySessionRow) {
        guard !isPerformingAction else { return }
        isPerformingAction = true
        Task {
            let outcome = await ccxActor.unlinkSession(sessionId: row.sessionId, lang: lang)
            self.isPerformingAction = false
            let msg = (outcome.success || outcome.message.isEmpty) ? outcome.heading : L10n.tr("\(outcome.heading): \(outcome.message)", "\(outcome.heading)：\(outcome.message)", lang: self.lang)
            self.showNotice(isError: !outcome.success, text: msg)
            await refreshAll(forceSlowCLI: true)
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do { if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { showNotice(isError: true, text: error.localizedDescription) }
        launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    public func copyUsageSnapshotToClipboard() {
        let mode = preferences.quotaMetricMode, cur = preferences.displayCurrency
        func fmtPct(_ label: String, used: Double?, rem: Double?) -> String? {
            guard let pct = (mode == .remaining ? rem : used) else { return nil }
            let val = Int(pct.rounded()), loc = L10n.localizedWindowLabel(label, lang: lang)
            return mode == .remaining
                ? L10n.tr("\(loc) \(val)% left", "\(loc) 剩余 \(val)%", lang: lang)
                : L10n.tr("\(loc) \(val)% used", "\(loc) 已用 \(val)%", lang: lang)
        }
        var lines: [String] = visibleNativeProviders.compactMap { p in
            guard let q = quotas[p] else { return nil }
            let parts = [
                q.fiveHour.flatMap { fmtPct("5h", used: $0.usedPercent, rem: $0.remainingPercent) },
                q.weekly.flatMap { fmtPct("7d", used: $0.usedPercent, rem: $0.remainingPercent) }
            ].compactMap { $0 }
            guard !parts.isEmpty else { return nil }
            return "\(p.quotaDisplayName): \(parts.joined(separator: " · "))"
        }
        for ext in visibleExternalProviders {
            let ordered = ext.metrics.filter { !$0.isAside } + ext.metrics.filter(\.isAside)
            let parts = ordered.prefix(2).compactMap { m -> String? in
                let loc = L10n.localizedWindowLabel(m.label, lang: lang)
                if m.kind != .balance, let s = fmtPct(m.label, used: m.usedPercent, rem: m.remainingPercent) { return s }
                return m.formattedValue.map { "\(loc) \($0)" }
            }
            if !parts.isEmpty { lines.append("\(ext.displayName): \(parts.joined(separator: " · "))") }
        }
        let today = ledger.summary(for: .today, cloudOnly: preferences.cloudModelsOnly).total
        let week = ledger.summary(for: .sevenDays, cloudOnly: preferences.cloudModelsOnly).total
        let tTok = L10n.formatCompactTokens(today.totalTokens, lang: lang), tCost = L10n.formatCost(today.estimatedCostUSD, currency: cur)
        let wTok = L10n.formatCompactTokens(week.totalTokens, lang: lang), wCost = L10n.formatCost(week.estimatedCostUSD, currency: cur)
        lines.append(L10n.tr("Today: \(tTok) (\(tCost)) · 7D: \(wTok) (\(wCost))", "今日：\(tTok) (\(tCost)) · 近 7 天：\(wTok) (\(wCost))", lang: lang))
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        showNotice(isError: false, text: L10n.tr("Copied to clipboard", "已复制到剪贴板", lang: lang))
    }

    private func evaluateQuotaAlerts() {
        guard preferences.showFloatingAlertPopup,
              let alert = QuotaAlertEvaluator.evaluateNextAlert(
                  quotas: quotas, visibleNativeProviders: visibleNativeProviders,
                  visibleExternalProviders: visibleExternalProviders, relay: relay,
                  metricMode: preferences.quotaMetricMode, lang: lang, defaults: defaults
              ) else { return }
        onShowFloatingAlertCard?(alert)
    }

    public func showNotice(isError: Bool, text: String) {
        noticeDismissTask?.cancel()
        statusMessage = (isError, text)
        noticeDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, self?.statusMessage?.text == text else { return }
            self?.statusMessage = nil
        }
    }

    public nonisolated func flushCachesOnExit() async {
        await ledgerActor.flushIndexIfNeeded()
        await CodexAppServerActor.shared.shutdown()
    }

    private func persistPreferences() {
        guard persistsPreferences, let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: prefsKey)
    }
}

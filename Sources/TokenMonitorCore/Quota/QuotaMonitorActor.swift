// INPUT: Direct local collectors (Antigravity Hub RPC, native AgyxCloudAPI, Claude direct quota, pooled CodexAppServerActor) and pluggable external providers.
// OUTPUT: Unified [ProviderID: ProviderQuotaSnapshot] and [ExternalProviderSnapshot] with 5h/7d windows, Pace, multi-account pools, and stale-while-revalidate disk caches.
// POS: Central subscription & external quota coordinator actor in Sources/TokenMonitorCore/Quota/QuotaMonitorActor.swift.

import Foundation

public actor QuotaMonitorActor {
    private let codexRateLimitsMemo = SingleFlightMemo<CodexRateLimitResult?>(minInterval: 120.0)
    private let agyxAccountsMemo = SingleFlightMemo<[AgyxAccountQuota]>(minInterval: 120.0)
    private var memoryCache: [ProviderID: ProviderQuotaSnapshot] = [:]
    private var discoveredExtraCache: [ExternalProviderSnapshot] = []
    private var filteredExtraCache: [ExternalProviderSnapshot] = []
    private var remoteExtraCache: [ExternalProviderSnapshot] = []
    private var lastRemoteExtraFetchAt: Date = .distantPast
    private var lastRemoteCustomConfigs: [CustomProviderConfig] = []
    private let cacheFileURL, extraCacheFileURL, magpieQuotasURL: URL
    private let secretLookup: SecretLookup
    private let remoteExtraMinInterval: TimeInterval

    public init(
        cacheDirectory: URL? = nil,
        magpieQuotasURL: URL = MagpieQuotasAdapter.defaultFileURL,
        secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) },
        remoteExtraMinInterval: TimeInterval = 60.0
    ) {
        let baseDir = cacheDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TokenMonitor", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        cacheFileURL = baseDir.appendingPathComponent("quota-cache-v1.json")
        extraCacheFileURL = baseDir.appendingPathComponent("extra-quotas-cache-v1.json")
        self.magpieQuotasURL = magpieQuotasURL; self.secretLookup = secretLookup; self.remoteExtraMinInterval = remoteExtraMinInterval

        if let data = try? Data(contentsOf: cacheFileURL),
           let decoded = try? JSONDecoder().decode([ProviderID: ProviderQuotaSnapshot].self, from: data) {
            memoryCache = decoded
        }
        if let extraData = try? Data(contentsOf: extraCacheFileURL),
           let decodedExtra = try? JSONDecoder().decode([ExternalProviderSnapshot].self, from: extraData) {
            discoveredExtraCache = decodedExtra; filteredExtraCache = decodedExtra
        }
    }

    public func cachedSnapshots() -> [ProviderID: ProviderQuotaSnapshot] { memoryCache }
    public func cachedExtraProviders() -> [ExternalProviderSnapshot] { filteredExtraCache }
    public func allDiscoveredExtraProviders() -> [ExternalProviderSnapshot] { discoveredExtraCache }

    public func testCustomProvider(
        config: CustomProviderConfig, primarySecret: String?, secondarySecret: String?,
        fallbackToExistingKeychain: Bool = false, preferences: AppPreferences = .default
    ) async -> ExternalProviderSnapshot? {
        let pSec = primarySecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sSec = secondarySecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pAcct = config.keychainAccount, sAcct = config.secondaryKeychainAccount
        let existing = secretLookup
        let lookup: SecretLookup = { acct in
            if acct == pAcct { return !pSec.isEmpty ? pSec : (fallbackToExistingKeychain ? existing(acct) : nil) }
            if acct == sAcct { return !sSec.isEmpty ? sSec : (fallbackToExistingKeychain ? existing(acct) : nil) }
            return nil
        }
        var testConfig = config; testConfig.isEnabled = true
        guard let adapter = ProviderRegistry.makeAdapter(for: testConfig, nearThreshold: preferences.criticalThresholdPercent, warnThreshold: preferences.warningThresholdPercent, secretLookup: lookup) else { return nil }
        guard adapter.hasLocalCredentials() else {
            return ExternalProviderSnapshot(
                id: "test:\(config.id)", providerKey: config.normalizedSlug, kind: config.kind,
                displayName: config.displayName.isEmpty ? config.kind.displayName : config.displayName,
                accountLabel: config.accountLabel, metrics: [], sourceName: "connection-test",
                updatedAt: Date(), errorMessage: "Missing required credentials or endpoint URL"
            )
        }
        return await adapter.fetchSnapshots(now: Date()).first
    }

    public func refreshExtraProviders(preferences: AppPreferences, forceSlowCLI: Bool = false) async -> [ExternalProviderSnapshot] {
        let now = Date()
        var localSnaps: [ExternalProviderSnapshot] = []
        if preferences.syncMagpieQuotas {
            let magpie = MagpieQuotasAdapter(fileURL: magpieQuotasURL, nearThreshold: preferences.criticalThresholdPercent, warnThreshold: preferences.warningThresholdPercent)
            if magpie.hasLocalCredentials() { localSnaps = await magpie.fetchSnapshots(now: now) }
        }

        let enabledCustom = preferences.customProviders.filter(\.isEnabled)
        let remoteSnaps: [ExternalProviderSnapshot]
        if enabledCustom.isEmpty {
            remoteExtraCache = []; lastRemoteCustomConfigs = []; lastRemoteExtraFetchAt = .distantPast; remoteSnaps = []
        } else if !forceSlowCLI && enabledCustom == lastRemoteCustomConfigs && now.timeIntervalSince(lastRemoteExtraFetchAt) < remoteExtraMinInterval {
            remoteSnaps = remoteExtraCache
        } else {
            var remotePrefs = preferences; remotePrefs.syncMagpieQuotas = false; remotePrefs.customProviders = enabledCustom
            let adapters = ProviderRegistry.makeAdapters(preferences: remotePrefs, magpieQuotasURL: magpieQuotasURL, secretLookup: secretLookup)
            var fetched: [ExternalProviderSnapshot] = []
            await withTaskGroup(of: [ExternalProviderSnapshot].self) { group in
                for a in adapters where a.hasLocalCredentials() { group.addTask { await a.fetchSnapshots(now: now) } }
                for await batch in group { fetched.append(contentsOf: batch) }
            }
            remoteExtraCache = fetched; lastRemoteCustomConfigs = enabledCustom; lastRemoteExtraFetchAt = now; remoteSnaps = fetched
        }

        let discovered = ProviderRegistry.deduplicateSnapshots(localSnaps + remoteSnaps, customProviders: enabledCustom)
        discoveredExtraCache = discovered
        if let enc = try? JSONEncoder().encode(discovered) { try? enc.write(to: extraCacheFileURL, options: .atomic) }

        let disabled = Set(preferences.disabledExtraProviderIDs.map { $0.lowercased() })
        let visible = discovered.filter { !disabled.contains($0.id.lowercased()) && !disabled.contains($0.providerKey.lowercased()) }
        filteredExtraCache = visible
        return visible
    }

    public func refresh(forceSlowCLI: Bool = false, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0) async -> [ProviderID: ProviderQuotaSnapshot] {
        let now = Date()
        async let liveAgyHub = AntigravityQuotaCollector.fetchLiveHubQuota(nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
        async let liveAgySlotEmail = AgyxAccountStore.live.slotEmail()
        let directClaude = ClaudeQuotaCollector.readDirectQuota(nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
        async let codexLiveTask: CodexRateLimitResult? = (try? await codexRateLimitsMemo.get(force: forceSlowCLI) {
            await CodexAppServerActor.shared.readRateLimits(nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
        }) ?? nil
        async let agyxListTask: [AgyxAccountQuota] = (try? await agyxAccountsMemo.get(force: forceSlowCLI) {
            await AntigravityQuotaCollector.fetchAgyxAccounts()
        }) ?? []

        let agyHub = await liveAgyHub
        let agySlotEmail = await liveAgySlotEmail
        let codexLive = await codexLiveTask
        var agyxAccounts = await agyxListTask

        if let activeEmail = (agySlotEmail ?? agyHub?.userEmail)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !activeEmail.isEmpty {
            let cachedEmail = (agyxAccounts.first(where: \.isCurrent) ?? memoryCache[.antigravity]?.agyxAccounts.first(where: \.isCurrent))?.email.lowercased()
            if !forceSlowCLI && cachedEmail != activeEmail,
               let refreshed = try? await agyxAccountsMemo.get(force: true, operation: { await AntigravityQuotaCollector.fetchAgyxAccounts() }), !refreshed.isEmpty {
                agyxAccounts = refreshed
            }
        }

        func resolveFallback(_ pid: ProviderID, five: QuotaWindow?, week: QuotaWindow?, src: String?) -> (QuotaWindow?, QuotaWindow?, String) {
            if five != nil || week != nil { return (five, week, src ?? pid.rawValue) }
            if let prev = memoryCache[pid] { return (Self.markStaleIfValid(prev.fiveHour, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now), Self.markStaleIfValid(prev.weekly, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now), prev.sourceName) }
            return (nil, nil, pid.rawValue)
        }

        let (c5, c7, cSrc) = resolveFallback(.claude, five: directClaude?.fiveHour, week: directClaude?.weekly, src: directClaude?.source)
        let (x5, x7, xSrc) = resolveFallback(.codex, five: codexLive?.fiveHour, week: codexLive?.weekly, src: codexLive?.source)
        let codexInfo = Self.readCodexAccountInfo()

        let mergedHub = AntigravityQuotaCollector.mergeLiveHub(agyHub, into: agyxAccounts.isEmpty ? (memoryCache[.antigravity]?.agyxAccounts ?? []) : agyxAccounts, authoritativeEmail: agySlotEmail)
        let resolvedAgyx = mergedHub.accounts
        let curAgyx = mergedHub.activeAccount
        let hubMatchesActive: Bool = {
            guard let hub = agyHub else { return false }
            guard let cur = curAgyx else { return true }
            guard let he = hub.userEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !he.isEmpty else { return false }
            return he.caseInsensitiveCompare(cur.email) == .orderedSame
        }()

        let agyFive: QuotaWindow?; let agyWeek: QuotaWindow?; let agyBuckets: [QuotaModelGroupBucket]; let agySrc: String
        if hubMatchesActive, let hub = agyHub, (hub.fiveHour != nil || hub.weekly != nil) {
            (agyFive, agyWeek, agyBuckets, agySrc) = (hub.fiveHour, hub.weekly, hub.allBuckets, "antigravity-hub")
        } else if let cur = curAgyx, (cur.fiveHourUsedPercent != nil || cur.weeklyUsedPercent != nil) {
            agyFive = cur.fiveHourUsedPercent.map { QuotaWindow(label: "5h", durationSeconds: 5 * 3600, usedPercent: $0, resetsAt: cur.fiveHourResetsAt, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) }
            agyWeek = cur.weeklyUsedPercent.map { QuotaWindow(label: "7d", durationSeconds: 7 * 86_400, usedPercent: $0, resetsAt: cur.weeklyResetsAt, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) }
            (agyBuckets, agySrc) = (cur.buckets, "antigravity-cloud")
        } else if let prev = memoryCache[.antigravity] {
            (agyFive, agyWeek, agyBuckets, agySrc) = (Self.markStaleIfValid(prev.fiveHour, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now), Self.markStaleIfValid(prev.weekly, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now), prev.extraBuckets, prev.sourceName)
        } else {
            (agyFive, agyWeek, agyBuckets, agySrc) = (nil, nil, [], "antigravity")
        }

        let next: [ProviderID: ProviderQuotaSnapshot] = [
            .claude: ProviderQuotaSnapshot(provider: .claude, isInstalled: ClaudeQuotaCollector.isInstalled(), accountLabel: directClaude?.email ?? memoryCache[.claude]?.accountLabel, fiveHour: c5, weekly: c7, sourceName: cSrc, updatedAt: now),
            .codex: ProviderQuotaSnapshot(provider: .codex, isInstalled: Self.isCodexInstalled(), accountLabel: codexInfo.email ?? memoryCache[.codex]?.accountLabel, planName: codexInfo.planName ?? memoryCache[.codex]?.planName, fiveHour: x5, weekly: x7, sourceName: xSrc, updatedAt: now),
            .antigravity: ProviderQuotaSnapshot(provider: .antigravity, isInstalled: AntigravityQuotaCollector.isInstalled() || !resolvedAgyx.isEmpty, accountLabel: curAgyx?.email ?? agySlotEmail ?? agyHub?.userEmail ?? memoryCache[.antigravity]?.accountLabel, planName: curAgyx?.planName ?? (hubMatchesActive ? agyHub?.planName : nil) ?? memoryCache[.antigravity]?.planName, fiveHour: agyFive, weekly: agyWeek, extraBuckets: agyBuckets, agyxAccounts: resolvedAgyx, sourceName: agySrc, updatedAt: now)
        ]

        memoryCache = next
        if let enc = try? JSONEncoder().encode(next) { try? enc.write(to: cacheFileURL, options: .atomic) }
        return next
    }

    private static func markStaleIfValid(_ win: QuotaWindow?, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date) -> QuotaWindow? {
        guard let win else { return nil }
        if let reset = win.resetsAt, reset <= now { return nil }
        let preservedHit = win.level == .exhausted && (win.usedPercent ?? 0) < 100.0
        return QuotaWindow(label: win.label, durationSeconds: win.durationSeconds, usedPercent: win.usedPercent, resetsAt: win.resetsAt, isStale: true, limitHit: preservedHit, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
    }

    private static func isCodexInstalled() -> Bool {
        let fm = FileManager.default; let home = fm.homeDirectoryForCurrentUser.path
        return fm.fileExists(atPath: "\(home)/.codex") || fm.fileExists(atPath: "/Applications/ChatGPT.app")
            || fm.fileExists(atPath: "/Applications/Codex.app") || ProcessRunner.resolveCodexBinary() != nil
    }

    private static func readCodexAccountInfo() -> (email: String?, planName: String?) {
        let authURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")
        guard let data = try? Data(contentsOf: authURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, nil) }
        var email = dict["email"] as? String
        var planName: String?
        if let idToken = (dict["tokens"] as? [String: Any])?["id_token"] as? String,
           let claims = OAuthPKCE.decodeJWTPayload(idToken) {
            if (email?.isEmpty ?? true), let e = claims["email"] as? String, !e.isEmpty { email = e }
            if let raw = (claims["https://api.openai.com/auth"] as? [String: Any])?["chatgpt_plan_type"] as? String, !raw.isEmpty {
                planName = raw.prefix(1).uppercased() + raw.dropFirst().lowercased()
            }
        }
        return (email, planName)
    }
}

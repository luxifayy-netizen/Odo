// INPUT: Foundation types for native providers, subscription quotas, token usage ledgers, and relay rows.
// OUTPUT: Canonical value-type domain models with NaN-safe clamped quota percentages and total-conservation invariants.
// POS: Core domain model layer in Sources/TokenMonitorCore/Models/DomainModels.swift.

import Foundation

public enum ProviderID: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, codex, antigravity
    public var id: String { rawValue }
    public var displayName: String { switch self { case .claude: return "Claude"; case .codex: return "ChatGPT / Codex"; case .antigravity: return "Antigravity" } }
    public var shortBadge: String { switch self { case .claude: return "CLD"; case .codex: return "CDX"; case .antigravity: return "AGY" } }
    public var compactName: String { switch self { case .claude: return "Claude"; case .codex: return "Codex"; case .antigravity: return "Antigravity" } }
    public var quotaDisplayName: String { switch self { case .claude: return "Claude"; case .codex: return "ChatGPT"; case .antigravity: return "Antigravity" } }
}

public enum QuotaHealthLevel: String, Codable, Sendable, Comparable {
    case ok, warning, critical, exhausted, unknown
    private var sortRank: Int { switch self { case .unknown: return -1; case .ok: return 0; case .warning: return 1; case .critical: return 2; case .exhausted: return 3 } }
    public static func < (lhs: QuotaHealthLevel, rhs: QuotaHealthLevel) -> Bool { lhs.sortRank < rhs.sortRank }

    public static func from(usedPercent: Double?, limitHit: Bool = false, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0) -> QuotaHealthLevel {
        if limitHit { return .exhausted }
        guard let u = usedPercent, u.isFinite else { return .unknown }
        let clamped = max(0.0, min(100.0, u))
        if clamped >= 100.0 { return .exhausted }
        if clamped >= max(warnThreshold, nearThreshold) { return .critical }
        if clamped >= min(warnThreshold, nearThreshold) { return .warning }
        return .ok
    }
}

public enum PaceVerdict: String, Codable, Sendable { case comfortable, onTrack, fast, unknown }

public struct PaceAssessment: Codable, Equatable, Sendable {
    public let elapsedFraction, usedFraction, ratio: Double
    public let verdict: PaceVerdict
    public init(elapsedFraction: Double, usedFraction: Double, ratio: Double, verdict: PaceVerdict) {
        self.elapsedFraction = elapsedFraction; self.usedFraction = usedFraction; self.ratio = ratio; self.verdict = verdict
    }
    public static func evaluate(usedPercent: Double?, resetsAt: Date?, windowSeconds: TimeInterval, now: Date = Date()) -> PaceAssessment? {
        guard let usedPercent, usedPercent.isFinite, let resetsAt, windowSeconds.isFinite, windowSeconds > 0 else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0, remaining <= windowSeconds else { return nil }
        let elapsed = max(0.01, min(1.0, (windowSeconds - remaining) / windowSeconds))
        let used = max(0.0, min(1.0, usedPercent / 100.0)), ratio = used / elapsed
        let verdict: PaceVerdict = (elapsed < 0.05 && used < 0.15) ? .comfortable : (ratio > 1.15 ? .fast : (ratio < 0.85 ? .comfortable : .onTrack))
        return PaceAssessment(elapsedFraction: elapsed, usedFraction: used, ratio: ratio, verdict: verdict)
    }
}

public struct QuotaWindow: Codable, Equatable, Sendable {
    public let label: String
    public let durationSeconds: TimeInterval
    public let usedPercent: Double?
    public let resetsAt: Date?
    public let isStale: Bool
    public let level: QuotaHealthLevel
    public let pace: PaceAssessment?
    public var remainingPercent: Double? { usedPercent.flatMap { $0.isFinite ? max(0.0, min(100.0, 100.0 - $0)) : nil } }

    public init(label: String, durationSeconds: TimeInterval, usedPercent: Double?, resetsAt: Date?, isStale: Bool = false, limitHit: Bool = false, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) {
        let san = usedPercent.flatMap { $0.isFinite ? max(0.0, min(100.0, $0)) : nil }
        self.label = label; self.durationSeconds = durationSeconds; self.usedPercent = san; self.resetsAt = resetsAt; self.isStale = isStale
        self.level = QuotaHealthLevel.from(usedPercent: san, limitHit: limitHit, nearThreshold: nearThreshold, warnThreshold: warnThreshold)
        self.pace = PaceAssessment.evaluate(usedPercent: san, resetsAt: resetsAt, windowSeconds: durationSeconds, now: now)
    }

    public func withThresholds(nearThreshold: Double, warnThreshold: Double, now: Date = Date()) -> QuotaWindow {
        QuotaWindow(
            label: label, durationSeconds: durationSeconds, usedPercent: usedPercent, resetsAt: resetsAt,
            isStale: isStale, limitHit: level == .exhausted && (usedPercent ?? 0) < 100.0,
            nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now
        )
    }
}

public struct QuotaModelGroupBucket: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(groupName)-\(windowLabel)" }
    public let groupName, windowLabel: String
    public let usedPercent: Double
    public let resetsAt: Date?
    public var remainingPercent: Double { max(0.0, min(100.0, 100.0 - usedPercent)) }
    public init(groupName: String, windowLabel: String, usedPercent: Double, resetsAt: Date?) {
        self.groupName = groupName; self.windowLabel = windowLabel
        self.usedPercent = usedPercent.isFinite ? max(0.0, min(100.0, usedPercent)) : 100.0; self.resetsAt = resetsAt
    }
}

public struct AgyxAccountQuota: Codable, Equatable, Identifiable, Sendable {
    public var id: String { accountKey }
    public let accountKey, email: String
    public let indexNumber: Int?
    public let alias, planName, errorMessage: String?
    public let isCurrent: Bool
    public let fiveHourUsedPercent, weeklyUsedPercent: Double?
    public let fiveHourResetsAt, weeklyResetsAt: Date?
    public let buckets: [QuotaModelGroupBucket]
    public var remainingFiveHourPercent: Double? { fiveHourUsedPercent.map { max(0.0, min(100.0, 100.0 - $0)) } }

    public init(accountKey: String, indexNumber: Int?, email: String, alias: String?, isCurrent: Bool, planName: String? = nil, fiveHourUsedPercent: Double?, fiveHourResetsAt: Date?, weeklyUsedPercent: Double?, weeklyResetsAt: Date?, buckets: [QuotaModelGroupBucket] = [], errorMessage: String? = nil) {
        self.accountKey = accountKey; self.indexNumber = indexNumber; self.email = email; self.alias = alias; self.isCurrent = isCurrent; self.planName = planName
        self.fiveHourUsedPercent = fiveHourUsedPercent.flatMap { $0.isFinite ? max(0.0, min(100.0, $0)) : nil }
        self.fiveHourResetsAt = fiveHourResetsAt
        self.weeklyUsedPercent = weeklyUsedPercent.flatMap { $0.isFinite ? max(0.0, min(100.0, $0)) : nil }
        self.weeklyResetsAt = weeklyResetsAt; self.buckets = buckets; self.errorMessage = errorMessage
    }
}

public struct ProviderQuotaSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public let isInstalled: Bool
    public let accountLabel, planName: String?
    public let fiveHour, weekly: QuotaWindow?
    public let extraBuckets: [QuotaModelGroupBucket]
    public let agyxAccounts: [AgyxAccountQuota]
    public let sourceName: String
    public let updatedAt: Date

    public var effectiveWindow: QuotaWindow? {
        switch (fiveHour, weekly) {
        case let (f?, w?): return (w.level == .exhausted || w.level > f.level) ? w : f
        case let (f?, nil): return f
        case let (nil, w?): return w
        case (nil, nil): return nil
        }
    }
    public var effectiveLevel: QuotaHealthLevel { max(fiveHour?.level ?? .unknown, weekly?.level ?? .unknown) }
    public var hasActiveUsage: Bool { fiveHour != nil || weekly != nil || !extraBuckets.isEmpty || agyxAccounts.contains { $0.fiveHourUsedPercent != nil || $0.weeklyUsedPercent != nil } }

    public init(provider: ProviderID, isInstalled: Bool, accountLabel: String? = nil, planName: String? = nil, fiveHour: QuotaWindow?, weekly: QuotaWindow?, extraBuckets: [QuotaModelGroupBucket] = [], agyxAccounts: [AgyxAccountQuota] = [], sourceName: String, updatedAt: Date = Date()) {
        self.provider = provider; self.isInstalled = isInstalled; self.accountLabel = accountLabel; self.planName = planName
        self.fiveHour = fiveHour; self.weekly = weekly; self.extraBuckets = extraBuckets; self.agyxAccounts = agyxAccounts
        self.sourceName = sourceName; self.updatedAt = updatedAt
    }

    public func withThresholds(nearThreshold: Double, warnThreshold: Double, now: Date = Date()) -> ProviderQuotaSnapshot {
        ProviderQuotaSnapshot(
            provider: provider, isInstalled: isInstalled, accountLabel: accountLabel, planName: planName,
            fiveHour: fiveHour?.withThresholds(nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now),
            weekly: weekly?.withThresholds(nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now),
            extraBuckets: extraBuckets, agyxAccounts: agyxAccounts, sourceName: sourceName, updatedAt: updatedAt
        )
    }
}

// MARK: - Token Ledger Models

public struct TokenCountBreakdown: Codable, Equatable, Sendable {
    public var uncachedInputTokens, cacheCreationTokens, cacheReadTokens, outputTokens, turnCount, pricedTurnCount: Int
    public var estimatedCostUSD: Double
    public var totalTokens: Int { uncachedInputTokens + cacheCreationTokens + cacheReadTokens + outputTokens }
    public var totalInputWithCache: Int { uncachedInputTokens + cacheCreationTokens + cacheReadTokens }
    public var cacheHitRatio: Double { totalInputWithCache > 0 ? Double(cacheReadTokens) / Double(totalInputWithCache) : 0 }

    public init(uncachedInputTokens: Int = 0, cacheCreationTokens: Int = 0, cacheReadTokens: Int = 0, outputTokens: Int = 0, turnCount: Int = 0, estimatedCostUSD: Double = 0.0, pricedTurnCount: Int = 0) {
        self.uncachedInputTokens = uncachedInputTokens; self.cacheCreationTokens = cacheCreationTokens; self.cacheReadTokens = cacheReadTokens
        self.outputTokens = outputTokens; self.turnCount = turnCount; self.estimatedCostUSD = estimatedCostUSD; self.pricedTurnCount = pricedTurnCount
    }

    @inline(__always)
    public mutating func formUnion(_ o: TokenCountBreakdown) {
        uncachedInputTokens += o.uncachedInputTokens; cacheCreationTokens += o.cacheCreationTokens; cacheReadTokens += o.cacheReadTokens
        outputTokens += o.outputTokens; turnCount += o.turnCount; estimatedCostUSD += o.estimatedCostUSD; pricedTurnCount += o.pricedTurnCount
    }
}

public struct TokenEventRecord: Codable, Equatable, Sendable {
    public let provider: ProviderID
    public let sessionId, dayKey, model, projectPath: String
    public let timestamp: Date
    public let uncachedInputTokens, cacheCreationTokens, cacheReadTokens, outputTokens: Int
    public let costUSD: Double?

    public init(provider: ProviderID, sessionId: String, timestamp: Date, dayKey: String, model: String, projectPath: String, uncachedInputTokens: Int, cacheCreationTokens: Int = 0, cacheReadTokens: Int, outputTokens: Int, costUSD: Double?) {
        self.provider = provider; self.sessionId = sessionId; self.timestamp = timestamp; self.dayKey = dayKey; self.model = model; self.projectPath = projectPath
        self.uncachedInputTokens = uncachedInputTokens; self.cacheCreationTokens = cacheCreationTokens; self.cacheReadTokens = cacheReadTokens; self.outputTokens = outputTokens; self.costUSD = costUSD
    }
}

public struct DailyTokenPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(dayKey)-\(provider.rawValue)" }
    public let dayKey: String; public let provider: ProviderID; public let breakdown: TokenCountBreakdown
    public init(dayKey: String, provider: ProviderID, breakdown: TokenCountBreakdown) { self.dayKey = dayKey; self.provider = provider; self.breakdown = breakdown }
}

public struct RankedTokenEntry: Codable, Equatable, Identifiable, Sendable {
    public let id, title: String; public let subtitle: String?; public let provider: ProviderID?; public let breakdown: TokenCountBreakdown
    public init(id: String, title: String, subtitle: String? = nil, provider: ProviderID? = nil, breakdown: TokenCountBreakdown) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.provider = provider; self.breakdown = breakdown
    }
}

// MARK: - Session Relay Models

public struct RelayLinkInfo: Codable, Equatable, Sendable {
    public let id, status: String
    public init(id: String, status: String) { self.id = id; self.status = status }
}

public struct RelaySessionRow: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(sourceApp):\(sessionId)" }
    public let sourceApp, sessionId, title, updatedLabel, status, cwd: String
    public let linkedTo: String?
    public let links: [String: RelayLinkInfo]
    public let partnerTokens, partnerIdleMinutes, ownTokens: Int?
    public let isCloud: Bool
    public let updatedAtEpoch: Double?

    public init(sourceApp: String, sessionId: String, title: String, updatedLabel: String, status: String, linkedTo: String?, links: [String: RelayLinkInfo], cwd: String, partnerTokens: Int?, partnerIdleMinutes: Int?, ownTokens: Int?, isCloud: Bool, updatedAtEpoch: Double? = nil) {
        self.sourceApp = sourceApp; self.sessionId = sessionId; self.title = title; self.updatedLabel = updatedLabel; self.status = status
        self.linkedTo = linkedTo; self.links = links; self.cwd = cwd; self.partnerTokens = partnerTokens; self.partnerIdleMinutes = partnerIdleMinutes
        self.ownTokens = ownTokens; self.isCloud = isCloud; self.updatedAtEpoch = updatedAtEpoch
    }

    public func destinationBadge(to targetApp: String) -> String {
        if let link = links[targetApp] { return link.status == "updated" ? "↻" : "✓" }
        if linkedTo != nil && (targetApp == "claude" || targetApp == "codex") && (sourceApp == "claude" || sourceApp == "codex") && links.isEmpty {
            return status == "updated" ? "↻" : "✓"
        }
        return "○"
    }
}

public struct RelayProjectGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: String { cwd }
    public let cwd, name, updatedLabel: String; public let sessions: [RelaySessionRow]
    public init(cwd: String, name: String, updatedLabel: String, sessions: [RelaySessionRow]) {
        self.cwd = cwd; self.name = name; self.updatedLabel = updatedLabel; self.sessions = sessions
    }
}

public struct SmartRelayRecommendation: Codable, Equatable, Sendable {
    public let fromApp, toApp, sessionId, sessionTitle, cwd: String
    public let reasonLevel: QuotaHealthLevel
    public let fromUsedPercent, toRemainingPercent: Double?
    public init(fromApp: String, toApp: String, sessionId: String, sessionTitle: String, cwd: String, reasonLevel: QuotaHealthLevel, fromUsedPercent: Double?, toRemainingPercent: Double?) {
        self.fromApp = fromApp; self.toApp = toApp; self.sessionId = sessionId; self.sessionTitle = sessionTitle; self.cwd = cwd
        self.reasonLevel = reasonLevel; self.fromUsedPercent = fromUsedPercent; self.toRemainingPercent = toRemainingPercent
    }
}

public struct RelayTransferEstimate: Codable, Equatable, Sendable {
    public let fullImportTokens, condensedTokens, pendingUpdateTokens: Int?
    public init(fullImportTokens: Int?, condensedTokens: Int?, pendingUpdateTokens: Int?) {
        self.fullImportTokens = fullImportTokens; self.condensedTokens = condensedTokens; self.pendingUpdateTokens = pendingUpdateTokens
    }
}

public struct CcxRelaySnapshot: Codable, Equatable, Sendable {
    public let isInstalled, standaloneAutostartEnabled: Bool
    public let binaryPath, version, lastError: String?
    public let availableApps: [String]
    public let projects: [RelayProjectGroup]
    public let pendingHistoryRepairs: Int
    public let smartRecommendation: SmartRelayRecommendation?
    public let updatedAt: Date

    public static let unavailable = CcxRelaySnapshot(isInstalled: false, binaryPath: nil, version: nil, availableApps: ["claude", "codex", "antigravity"], projects: [], standaloneAutostartEnabled: false, pendingHistoryRepairs: 0, smartRecommendation: nil, lastError: nil, updatedAt: .distantPast)

    public init(isInstalled: Bool, binaryPath: String?, version: String?, availableApps: [String], projects: [RelayProjectGroup], standaloneAutostartEnabled: Bool, pendingHistoryRepairs: Int, smartRecommendation: SmartRelayRecommendation?, lastError: String?, updatedAt: Date = Date()) {
        self.isInstalled = isInstalled; self.binaryPath = binaryPath; self.version = version; self.availableApps = availableApps; self.projects = projects
        self.standaloneAutostartEnabled = standaloneAutostartEnabled; self.pendingHistoryRepairs = pendingHistoryRepairs
        self.smartRecommendation = smartRecommendation; self.lastError = lastError; self.updatedAt = updatedAt
    }
}

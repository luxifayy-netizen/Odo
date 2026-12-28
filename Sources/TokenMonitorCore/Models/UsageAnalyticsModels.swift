// INPUT: ProviderID and TokenCountBreakdown from DomainModels.swift.
// OUTPUT: Time-series chart points (UsageChartPoint), 53-week heatmap cells (DailySkylinePoint), LifetimeUsageStats, and backward-compatible TokenLedgerSnapshot (zero local-to-cloud leakage).
// POS: Analytics domain models in Sources/TokenMonitorCore/Models/UsageAnalyticsModels.swift.

import Foundation

public enum TokenTimeRange: String, Codable, CaseIterable, Identifiable, Sendable {
    case today, sevenDays, thirtyDays, allTime
    public var id: String { rawValue }
}

public struct RangeTokenSummary: Codable, Equatable, Sendable {
    public let range: TokenTimeRange
    public let total: TokenCountBreakdown
    public let byProvider: [ProviderID: TokenCountBreakdown]
    public let topModels, topProjects: [RankedTokenEntry]
    public let sessionCount: Int

    public init(range: TokenTimeRange, total: TokenCountBreakdown, byProvider: [ProviderID: TokenCountBreakdown], topModels: [RankedTokenEntry], topProjects: [RankedTokenEntry], sessionCount: Int = 0) {
        self.range = range; self.total = total; self.byProvider = byProvider; self.topModels = topModels; self.topProjects = topProjects; self.sessionCount = sessionCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        range = try c.decode(TokenTimeRange.self, forKey: .range); total = try c.decode(TokenCountBreakdown.self, forKey: .total)
        byProvider = try c.decodeIfPresent([ProviderID: TokenCountBreakdown].self, forKey: .byProvider) ?? [:]
        topModels = try c.decodeIfPresent([RankedTokenEntry].self, forKey: .topModels) ?? []
        topProjects = try c.decodeIfPresent([RankedTokenEntry].self, forKey: .topProjects) ?? []
        sessionCount = try c.decodeIfPresent(Int.self, forKey: .sessionCount) ?? 0
    }
}

public struct TokenLedgerSnapshot: Codable, Equatable, Sendable {
    public let summaries, cloudSummaries: [TokenTimeRange: RangeTokenSummary]
    public let dailySeries, cloudDailySeries: [DailyTokenPoint]
    public let hourlyTodayPoints, cloudHourlyTodayPoints, daily30Points, cloudDaily30Points: [UsageChartPoint]
    public let skylineDays, cloudSkylineDays: [DailySkylinePoint]
    public let lifetimeStats, cloudLifetimeStats: LifetimeUsageStats
    public let scannedSessionCount: Int
    public let updatedAt: Date

    public static let empty = TokenLedgerSnapshot(summaries: [:], cloudSummaries: [:], dailySeries: [], cloudDailySeries: [], hourlyTodayPoints: [], cloudHourlyTodayPoints: [], daily30Points: [], cloudDaily30Points: [], skylineDays: [], cloudSkylineDays: [], lifetimeStats: .empty, cloudLifetimeStats: .empty, scannedSessionCount: 0, updatedAt: .distantPast)

    public init(summaries: [TokenTimeRange: RangeTokenSummary], cloudSummaries: [TokenTimeRange: RangeTokenSummary]? = nil, dailySeries: [DailyTokenPoint], cloudDailySeries: [DailyTokenPoint]? = nil, hourlyTodayPoints: [UsageChartPoint] = [], cloudHourlyTodayPoints: [UsageChartPoint]? = nil, daily30Points: [UsageChartPoint] = [], cloudDaily30Points: [UsageChartPoint]? = nil, skylineDays: [DailySkylinePoint] = [], cloudSkylineDays: [DailySkylinePoint]? = nil, lifetimeStats: LifetimeUsageStats = .empty, cloudLifetimeStats: LifetimeUsageStats? = nil, scannedSessionCount: Int, updatedAt: Date = Date()) {
        self.summaries = summaries; self.cloudSummaries = cloudSummaries ?? summaries
        self.dailySeries = dailySeries; self.cloudDailySeries = cloudDailySeries ?? dailySeries
        self.hourlyTodayPoints = hourlyTodayPoints; self.cloudHourlyTodayPoints = cloudHourlyTodayPoints ?? hourlyTodayPoints
        self.daily30Points = daily30Points; self.cloudDaily30Points = cloudDaily30Points ?? daily30Points
        self.skylineDays = skylineDays; self.cloudSkylineDays = cloudSkylineDays ?? skylineDays
        self.lifetimeStats = lifetimeStats; self.cloudLifetimeStats = cloudLifetimeStats ?? lifetimeStats
        self.scannedSessionCount = scannedSessionCount; self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let s = try c.decodeIfPresent([TokenTimeRange: RangeTokenSummary].self, forKey: .summaries) ?? [:]
        let d = try c.decodeIfPresent([DailyTokenPoint].self, forKey: .dailySeries) ?? []
        let h = try c.decodeIfPresent([UsageChartPoint].self, forKey: .hourlyTodayPoints) ?? []
        let d30 = try c.decodeIfPresent([UsageChartPoint].self, forKey: .daily30Points) ?? []
        let sky = try c.decodeIfPresent([DailySkylinePoint].self, forKey: .skylineDays) ?? []
        let st = try c.decodeIfPresent(LifetimeUsageStats.self, forKey: .lifetimeStats) ?? .empty
        summaries = s; cloudSummaries = try c.decodeIfPresent([TokenTimeRange: RangeTokenSummary].self, forKey: .cloudSummaries) ?? s
        dailySeries = d; cloudDailySeries = try c.decodeIfPresent([DailyTokenPoint].self, forKey: .cloudDailySeries) ?? d
        hourlyTodayPoints = h; cloudHourlyTodayPoints = try c.decodeIfPresent([UsageChartPoint].self, forKey: .cloudHourlyTodayPoints) ?? h
        daily30Points = d30; cloudDaily30Points = try c.decodeIfPresent([UsageChartPoint].self, forKey: .cloudDaily30Points) ?? d30
        skylineDays = sky; cloudSkylineDays = try c.decodeIfPresent([DailySkylinePoint].self, forKey: .cloudSkylineDays) ?? sky
        lifetimeStats = st; cloudLifetimeStats = try c.decodeIfPresent(LifetimeUsageStats.self, forKey: .cloudLifetimeStats) ?? st
        scannedSessionCount = try c.decodeIfPresent(Int.self, forKey: .scannedSessionCount) ?? 0
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }

    public func summary(for range: TokenTimeRange, cloudOnly: Bool = false) -> RangeTokenSummary {
        (cloudOnly ? cloudSummaries : summaries)[range] ?? RangeTokenSummary(range: range, total: TokenCountBreakdown(), byProvider: [:], topModels: [], topProjects: [], sessionCount: 0)
    }

    public func chartPoints(for range: TokenTimeRange, cloudOnly: Bool = false) -> [UsageChartPoint] {
        switch range {
        case .today: return cloudOnly ? cloudHourlyTodayPoints : hourlyTodayPoints
        case .sevenDays: return Array((cloudOnly ? cloudDaily30Points : daily30Points).suffix(7))
        case .thirtyDays: return cloudOnly ? cloudDaily30Points : daily30Points
        case .allTime: return skyline(cloudOnly: cloudOnly).map { UsageChartPoint(id: $0.dateKey, label: UsageAnalyticsAggregator.shortMonthDayLabel(from: $0.dateKey), dayKey: $0.dateKey, hour: nil, costUSD: $0.total.estimatedCostUSD, totalTokens: $0.total.totalTokens, cacheReadTokens: $0.total.cacheReadTokens, sessionCount: $0.sessionCount, turnCount: $0.total.turnCount) }
        }
    }
    public func skyline(cloudOnly: Bool = false) -> [DailySkylinePoint] { cloudOnly ? cloudSkylineDays : skylineDays }
    public func stats(cloudOnly: Bool = false) -> LifetimeUsageStats { cloudOnly ? cloudLifetimeStats : lifetimeStats }
}

public struct UsageChartPoint: Codable, Equatable, Identifiable, Sendable {
    public let id, label, dayKey: String; public let hour: Int?; public let costUSD: Double
    public let totalTokens, cacheReadTokens, sessionCount, turnCount: Int
    public init(id: String, label: String, dayKey: String, hour: Int? = nil, costUSD: Double = 0.0, totalTokens: Int = 0, cacheReadTokens: Int = 0, sessionCount: Int = 0, turnCount: Int = 0) {
        self.id = id; self.label = label; self.dayKey = dayKey; self.hour = hour; self.costUSD = costUSD
        self.totalTokens = totalTokens; self.cacheReadTokens = cacheReadTokens; self.sessionCount = sessionCount; self.turnCount = turnCount
    }
}

public struct DailySkylinePoint: Codable, Equatable, Identifiable, Sendable {
    public var id: String { dateKey }
    public let dateKey: String; public let total: TokenCountBreakdown; public let sessionCount: Int
    public let byModel, byProject: [String: TokenCountBreakdown]; public let modelProviders: [String: ProviderID]
    public var isActive: Bool { total.totalTokens > 0 || total.turnCount > 0 }
    public init(dateKey: String, total: TokenCountBreakdown = TokenCountBreakdown(), sessionCount: Int = 0, byModel: [String: TokenCountBreakdown] = [:], modelProviders: [String: ProviderID] = [:], byProject: [String: TokenCountBreakdown] = [:]) {
        self.dateKey = dateKey; self.total = total; self.sessionCount = sessionCount; self.byModel = byModel; self.modelProviders = modelProviders; self.byProject = byProject
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dateKey = try c.decode(String.self, forKey: .dateKey); total = try c.decodeIfPresent(TokenCountBreakdown.self, forKey: .total) ?? TokenCountBreakdown()
        sessionCount = try c.decodeIfPresent(Int.self, forKey: .sessionCount) ?? 0
        byModel = try c.decodeIfPresent([String: TokenCountBreakdown].self, forKey: .byModel) ?? [:]
        modelProviders = try c.decodeIfPresent([String: ProviderID].self, forKey: .modelProviders) ?? [:]
        byProject = try c.decodeIfPresent([String: TokenCountBreakdown].self, forKey: .byProject) ?? [:]
    }
}

public struct LifetimeUsageStats: Codable, Equatable, Sendable {
    public let totalTokens, dailyAverageTokens, peakDayTokens, activeDays, longestStreakDays, currentStreakDays: Int
    public let totalCostUSD, dailyAverageCostUSD, peakDayCostUSD: Double
    public let peakDayDateKey: String?
    public static let empty = LifetimeUsageStats(totalTokens: 0, totalCostUSD: 0, dailyAverageTokens: 0, dailyAverageCostUSD: 0, peakDayDateKey: nil, peakDayTokens: 0, peakDayCostUSD: 0, activeDays: 0, longestStreakDays: 0, currentStreakDays: 0)
    public init(totalTokens: Int, totalCostUSD: Double, dailyAverageTokens: Int, dailyAverageCostUSD: Double, peakDayDateKey: String?, peakDayTokens: Int, peakDayCostUSD: Double, activeDays: Int, longestStreakDays: Int, currentStreakDays: Int) {
        self.totalTokens = totalTokens; self.totalCostUSD = totalCostUSD; self.dailyAverageTokens = dailyAverageTokens; self.dailyAverageCostUSD = dailyAverageCostUSD
        self.peakDayDateKey = peakDayDateKey; self.peakDayTokens = peakDayTokens; self.peakDayCostUSD = peakDayCostUSD
        self.activeDays = activeDays; self.longestStreakDays = longestStreakDays; self.currentStreakDays = currentStreakDays
    }
}

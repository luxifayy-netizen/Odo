// INPUT: Indexed per-session SessionBucketEntry / SessionHourlyBucket records from TokenLedgerActor.
// OUTPUT: TokenLedgerSnapshot with Today/7D/30D/All summaries, hourly/30D spline series, 53-week Skyline heatmap, and LifetimeUsageStats via a single-pass, zero-CoW dual-mode engine.
// POS: Pure offline-testable analytics aggregation engine in Sources/TokenMonitorCore/Ledger/UsageAnalyticsAggregator.swift.

import Foundation

public struct SessionBucketEntry: Codable, Equatable, Sendable {
    public let dayKey, model, projectPath: String
    public let provider: ProviderID
    public var breakdown: TokenCountBreakdown
    public init(dayKey: String, provider: ProviderID, model: String, projectPath: String, breakdown: TokenCountBreakdown) {
        self.dayKey = dayKey; self.provider = provider; self.model = model; self.projectPath = projectPath; self.breakdown = breakdown
    }
}

public struct SessionHourlyBucket: Codable, Equatable, Sendable {
    public let dayKey: String; public let hour: Int; public let isPriced: Bool; public var breakdown: TokenCountBreakdown
    public init(dayKey: String, hour: Int, isPriced: Bool, breakdown: TokenCountBreakdown) {
        self.dayKey = dayKey; self.hour = hour; self.isPriced = isPriced; self.breakdown = breakdown
    }
}

public struct IndexedSessionRecord: Codable, Equatable, Sendable {
    public let fileSize: UInt64; public let mtimeEpochMs: Int64
    public let buckets: [SessionBucketEntry]; public let hourlyBuckets: [SessionHourlyBucket]?
    public init(fileSize: UInt64, mtimeEpochMs: Int64, buckets: [SessionBucketEntry], hourlyBuckets: [SessionHourlyBucket]? = nil) {
        self.fileSize = fileSize; self.mtimeEpochMs = mtimeEpochMs; self.buckets = buckets; self.hourlyBuckets = hourlyBuckets
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fileSize = try c.decode(UInt64.self, forKey: .fileSize); mtimeEpochMs = try c.decode(Int64.self, forKey: .mtimeEpochMs)
        buckets = try c.decodeIfPresent([SessionBucketEntry].self, forKey: .buckets) ?? []
        hourlyBuckets = try c.decodeIfPresent([SessionHourlyBucket].self, forKey: .hourlyBuckets)
    }
}

public enum UsageAnalyticsAggregator {
    public static let skylineDayCount: Int = 371

    public static func shortMonthDayLabel(from dayKey: String) -> String {
        let p = dayKey.split(separator: "-")
        guard p.count == 3, let m = Int(p[1]), let d = Int(p[2]) else { return dayKey }
        return "\(m)/\(d)"
    }

    private struct DailyKey: Hashable { let dayKey: String; let provider: ProviderID; let model, projectPath: String }
    private struct HourlyKey: Hashable { let dayKey: String; let hour: Int; let isPriced: Bool }
    private struct ProviderModelKey: Hashable { let provider: ProviderID; let model: String }

    public static func collapseEvents(_ events: [TokenEventRecord], calendar: Calendar = .current) -> (daily: [SessionBucketEntry], hourly: [SessionHourlyBucket]) {
        var dailyMap: [DailyKey: TokenCountBreakdown] = Dictionary(minimumCapacity: min(events.count, 32))
        var hourlyMap: [HourlyKey: TokenCountBreakdown] = Dictionary(minimumCapacity: min(events.count, 16))
        for ev in events {
            let isPriced = ev.costUSD != nil
            let bd = TokenCountBreakdown(uncachedInputTokens: ev.uncachedInputTokens, cacheCreationTokens: ev.cacheCreationTokens, cacheReadTokens: ev.cacheReadTokens, outputTokens: ev.outputTokens, turnCount: 1, estimatedCostUSD: ev.costUSD ?? 0.0, pricedTurnCount: isPriced ? 1 : 0)
            dailyMap[DailyKey(dayKey: ev.dayKey, provider: ev.provider, model: ModelPricingCatalog.displayModelName(ev.model), projectPath: ev.projectPath), default: TokenCountBreakdown()].formUnion(bd)
            hourlyMap[HourlyKey(dayKey: ev.dayKey, hour: max(0, min(23, calendar.component(.hour, from: ev.timestamp))), isPriced: isPriced), default: TokenCountBreakdown()].formUnion(bd)
        }
        return (
            dailyMap.map { SessionBucketEntry(dayKey: $0.key.dayKey, provider: $0.key.provider, model: $0.key.model, projectPath: $0.key.projectPath, breakdown: $0.value) },
            hourlyMap.map { SessionHourlyBucket(dayKey: $0.key.dayKey, hour: $0.key.hour, isPriced: $0.key.isPriced, breakdown: $0.value) }
        )
    }

    // MARK: - Single-Pass Disjoint Zero-CoW Engine

    private final class DayAcc {
        var total = TokenCountBreakdown(), sessionCount = 0
        var pClaude = TokenCountBreakdown(), pCodex = TokenCountBreakdown(), pAgy = TokenCountBreakdown()
        var byProviderModel: [ProviderModelKey: TokenCountBreakdown] = [:], byProject: [String: TokenCountBreakdown] = [:]

        @inline(__always) func addBucket(_ b: SessionBucketEntry, cleanProj: String) {
            total.formUnion(b.breakdown)
            switch b.provider { case .claude: pClaude.formUnion(b.breakdown); case .codex: pCodex.formUnion(b.breakdown); case .antigravity: pAgy.formUnion(b.breakdown) }
            byProviderModel[ProviderModelKey(provider: b.provider, model: b.model), default: TokenCountBreakdown()].formUnion(b.breakdown)
            if !cleanProj.isEmpty { byProject[cleanProj, default: TokenCountBreakdown()].formUnion(b.breakdown) }
        }

        func mergeFrom(_ o: DayAcc) {
            total.formUnion(o.total); pClaude.formUnion(o.pClaude); pCodex.formUnion(o.pCodex); pAgy.formUnion(o.pAgy)
            for (k, v) in o.byProviderModel { byProviderModel[k, default: TokenCountBreakdown()].formUnion(v) }
            for (k, v) in o.byProject { byProject[k, default: TokenCountBreakdown()].formUnion(v) }
        }

        @inline(__always) func providerBreakdown(_ p: ProviderID) -> TokenCountBreakdown {
            switch p { case .claude: return pClaude; case .codex: return pCodex; case .antigravity: return pAgy }
        }
    }

    private final class ModeAccumulator {
        var skylineDays: [DayAcc?], extraDays: [String: DayAcc] = [:]
        var seenSkylineStamp: [UInt32], seenExtraKeys: [String] = [], stamp: UInt32 = 0
        var sessionCountToday = 0, sessionCount7 = 0, sessionCount30 = 0, sessionCountAll = 0
        var hourlyBd = [TokenCountBreakdown](repeating: TokenCountBreakdown(), count: 24), hourlySessions = [Int](repeating: 0, count: 24)

        init(dayCount: Int) { skylineDays = [DayAcc?](repeating: nil, count: dayCount); seenSkylineStamp = [UInt32](repeating: 0, count: dayCount) }
        @inline(__always) func beginRecord() {
            stamp &+= 1; if stamp == 0 { for i in seenSkylineStamp.indices { seenSkylineStamp[i] = 0 }; stamp = 1 }
            seenExtraKeys.removeAll(keepingCapacity: true)
        }
        @inline(__always) func dayAcc(forSkylineIdx idx: Int) -> DayAcc { if let e = skylineDays[idx] { return e }; let c = DayAcc(); skylineDays[idx] = c; return c }
        @inline(__always) func dayAcc(forExtraKey key: String) -> DayAcc { if let e = extraDays[key] { return e }; let c = DayAcc(); extraDays[key] = c; return c }
    }

    public static func buildSnapshot(from records: [IndexedSessionRecord], scannedSessionCount: Int, now: Date = Date(), calendar: Calendar = .current) -> TokenLedgerSnapshot {
        let tz = calendar.timeZone
        let todayDays: Int64
        var ordered371: [String] = []; ordered371.reserveCapacity(skylineDayCount)
        var dayKeyToIdx: [String: Int] = Dictionary(minimumCapacity: skylineDayCount * 2)
        if calendar.identifier == .gregorian && tz.nextDaylightSavingTimeTransition == nil {
            let sec = Int64(floor(now.timeIntervalSince1970)) + Int64(tz.secondsFromGMT(for: now))
            todayDays = sec / 86_400 - (sec % 86_400 < 0 ? 1 : 0)
            for i in 0..<skylineDayCount {
                let c = DateParsing.civilFromDays(todayDays - Int64(skylineDayCount - 1 - i))
                let k = DateParsing.formatDayKeyASCII(year: c.year, month: c.month, day: c.day)
                ordered371.append(k); dayKeyToIdx[k] = i
            }
        } else {
            for i in 0..<skylineDayCount {
                let k = DateParsing.dayKey(for: calendar.date(byAdding: .day, value: -(skylineDayCount - 1 - i), to: now) ?? now, calendar: calendar)
                ordered371.append(k); dayKeyToIdx[k] = i
            }
            todayDays = DateParsing.parseDayKeyDays(ordered371[skylineDayCount - 1]) ?? 0
        }

        let todayKey = ordered371[skylineDayCount - 1], todayIdx = skylineDayCount - 1
        let start7Idx = skylineDayCount - 7, start14Idx = skylineDayCount - 14, start30Idx = skylineDayCount - 30
        let currentHour = max(0, min(23, calendar.component(.hour, from: now)))

        let cloudAcc = ModeAccumulator(dayCount: skylineDayCount), localOnlyAcc = ModeAccumulator(dayCount: skylineDayCount)
        var hasAnyUnpriced = false, allSkylineSessions = [Int](repeating: 0, count: skylineDayCount), allSeenStamp = [UInt32](repeating: 0, count: skylineDayCount)
        var allExtraSessions: [String: Int] = [:], allSeenExtra: [String] = [], allStamp: UInt32 = 0
        var aTodayCnt = 0, a7Cnt = 0, a30Cnt = 0, aAllCnt = 0
        var allHourlyBd = [TokenCountBreakdown](repeating: TokenCountBreakdown(), count: 24), allHourlySessions = [Int](repeating: 0, count: 24)

        for rec in records {
            cloudAcc.beginRecord()
            allStamp &+= 1; if allStamp == 0 { for i in allSeenStamp.indices { allSeenStamp[i] = 0 }; allStamp = 1 }
            allSeenExtra.removeAll(keepingCapacity: true)
            var aT = false, a7 = false, a30 = false, aAny = false, cT = false, c7 = false, c30 = false, cAny = false

            for b in rec.buckets {
                let cleanProj = fastTrim(b.projectPath), isCloud = b.breakdown.pricedTurnCount > 0
                aAny = true
                if let idx = dayKeyToIdx[b.dayKey] {
                    if idx == todayIdx { aT = true }; if idx >= start7Idx { a7 = true }; if idx >= start30Idx { a30 = true }
                    if allSeenStamp[idx] != allStamp { allSeenStamp[idx] = allStamp; allSkylineSessions[idx] += 1 }
                    if isCloud {
                        cAny = true; if idx == todayIdx { cT = true }; if idx >= start7Idx { c7 = true }; if idx >= start30Idx { c30 = true }
                        let acc = cloudAcc.dayAcc(forSkylineIdx: idx); acc.addBucket(b, cleanProj: cleanProj)
                        if cloudAcc.seenSkylineStamp[idx] != cloudAcc.stamp { cloudAcc.seenSkylineStamp[idx] = cloudAcc.stamp; acc.sessionCount += 1 }
                    } else { hasAnyUnpriced = true; localOnlyAcc.dayAcc(forSkylineIdx: idx).addBucket(b, cleanProj: cleanProj) }
                } else {
                    if !allSeenExtra.contains(b.dayKey) { allSeenExtra.append(b.dayKey); allExtraSessions[b.dayKey, default: 0] += 1 }
                    if isCloud {
                        cAny = true; let acc = cloudAcc.dayAcc(forExtraKey: b.dayKey); acc.addBucket(b, cleanProj: cleanProj)
                        if !cloudAcc.seenExtraKeys.contains(b.dayKey) { cloudAcc.seenExtraKeys.append(b.dayKey); acc.sessionCount += 1 }
                    } else { hasAnyUnpriced = true; localOnlyAcc.dayAcc(forExtraKey: b.dayKey).addBucket(b, cleanProj: cleanProj) }
                }
            }
            if aAny { aAllCnt += 1; if a30 { a30Cnt += 1 }; if a7 { a7Cnt += 1 }; if aT { aTodayCnt += 1 } }
            if cAny { cloudAcc.sessionCountAll += 1; if c30 { cloudAcc.sessionCount30 += 1 }; if c7 { cloudAcc.sessionCount7 += 1 }; if cT { cloudAcc.sessionCountToday += 1 } }

            if let hBuckets = rec.hourlyBuckets {
                var aMask: UInt32 = 0, cMask: UInt32 = 0
                for hb in hBuckets where hb.dayKey == todayKey {
                    let h = max(0, min(23, hb.hour))
                    allHourlyBd[h].formUnion(hb.breakdown); aMask |= (1 << h)
                    if hb.isPriced { cloudAcc.hourlyBd[h].formUnion(hb.breakdown); cMask |= (1 << h) } else { hasAnyUnpriced = true }
                }
                if aMask != 0 { for h in 0..<24 where (aMask & (1 << h)) != 0 { allHourlySessions[h] += 1 } }
                if cMask != 0 { for h in 0..<24 where (cMask & (1 << h)) != 0 { cloudAcc.hourlySessions[h] += 1 } }
            }
        }

        let cloudBuilt = finalizeMode(acc: cloudAcc, ordered371: ordered371, todayKey: todayKey, todayDays: todayDays, currentHour: currentHour, start7Idx: start7Idx, start14Idx: start14Idx, start30Idx: start30Idx)
        let allBuilt: FinalizedMode
        if !hasAnyUnpriced {
            allBuilt = cloudBuilt
        } else {
            for i in 0..<skylineDayCount {
                if let loc = localOnlyAcc.skylineDays[i] { cloudAcc.dayAcc(forSkylineIdx: i).mergeFrom(loc) }
                if let d = cloudAcc.skylineDays[i] { d.sessionCount = allSkylineSessions[i] }
            }
            for (k, loc) in localOnlyAcc.extraDays { cloudAcc.dayAcc(forExtraKey: k).mergeFrom(loc) }
            for (k, d) in cloudAcc.extraDays { d.sessionCount = allExtraSessions[k] ?? d.sessionCount }
            cloudAcc.sessionCountToday = aTodayCnt; cloudAcc.sessionCount7 = a7Cnt; cloudAcc.sessionCount30 = a30Cnt; cloudAcc.sessionCountAll = aAllCnt
            cloudAcc.hourlyBd = allHourlyBd; cloudAcc.hourlySessions = allHourlySessions
            allBuilt = finalizeMode(acc: cloudAcc, ordered371: ordered371, todayKey: todayKey, todayDays: todayDays, currentHour: currentHour, start7Idx: start7Idx, start14Idx: start14Idx, start30Idx: start30Idx)
        }

        return TokenLedgerSnapshot(
            summaries: allBuilt.summaries, cloudSummaries: cloudBuilt.summaries, dailySeries: allBuilt.daily14, cloudDailySeries: cloudBuilt.daily14,
            hourlyTodayPoints: allBuilt.hourlyToday, cloudHourlyTodayPoints: cloudBuilt.hourlyToday, daily30Points: allBuilt.daily30, cloudDaily30Points: cloudBuilt.daily30,
            skylineDays: allBuilt.skyline, cloudSkylineDays: cloudBuilt.skyline, lifetimeStats: allBuilt.stats, cloudLifetimeStats: cloudBuilt.stats,
            scannedSessionCount: scannedSessionCount, updatedAt: now
        )
    }

    @inline(__always) private static func fastTrim(_ s: String) -> String {
        guard let f = s.utf8.first, let l = s.utf8.last else { return "" }
        return (f > 0x20 && l > 0x20) ? s : s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct FinalizedMode {
        let summaries: [TokenTimeRange: RangeTokenSummary]; let daily14: [DailyTokenPoint]
        let hourlyToday, daily30: [UsageChartPoint]; let skyline: [DailySkylinePoint]; let stats: LifetimeUsageStats
    }

    private static func finalizeMode(acc: ModeAccumulator, ordered371: [String], todayKey: String, todayDays: Int64, currentHour: Int, start7Idx: Int, start14Idx: Int, start30Idx: Int) -> FinalizedMode {
        func buildSummary(_ range: TokenTimeRange, _ days: [DayAcc], _ sess: Int) -> RangeTokenSummary {
            var total = TokenCountBreakdown(), pC = TokenCountBreakdown(), pX = TokenCountBreakdown(), pA = TokenCountBreakdown()
            var models: [ProviderModelKey: TokenCountBreakdown] = [:], projects: [String: TokenCountBreakdown] = [:]
            for d in days {
                total.formUnion(d.total); pC.formUnion(d.pClaude); pX.formUnion(d.pCodex); pA.formUnion(d.pAgy)
                for (mk, bd) in d.byProviderModel { models[mk, default: TokenCountBreakdown()].formUnion(bd) }
                for (pk, bd) in d.byProject { projects[pk, default: TokenCountBreakdown()].formUnion(bd) }
            }
            var byProv: [ProviderID: TokenCountBreakdown] = [:]
            if pC.turnCount > 0 || pC.totalTokens > 0 { byProv[.claude] = pC }
            if pX.turnCount > 0 || pX.totalTokens > 0 { byProv[.codex] = pX }
            if pA.turnCount > 0 || pA.totalTokens > 0 { byProv[.antigravity] = pA }
            let topModels = models.map { RankedTokenEntry(id: "\($0.key.provider.rawValue):\($0.key.model)", title: $0.key.model, subtitle: $0.key.provider.compactName, provider: $0.key.provider, breakdown: $0.value) }
                .sorted { $0.breakdown.estimatedCostUSD != $1.breakdown.estimatedCostUSD ? $0.breakdown.estimatedCostUSD > $1.breakdown.estimatedCostUSD : $0.breakdown.totalTokens > $1.breakdown.totalTokens }.prefix(12).map { $0 }
            let topProjects = projects.map { path, bd -> RankedTokenEntry in
                let name = (path as NSString).lastPathComponent
                return RankedTokenEntry(id: path, title: name.isEmpty ? path : name, subtitle: (path as NSString).abbreviatingWithTildeInPath, provider: nil, breakdown: bd)
            }.sorted { $0.breakdown.totalTokens > $1.breakdown.totalTokens }.prefix(12).map { $0 }
            return RangeTokenSummary(range: range, total: total, byProvider: byProv, topModels: topModels, topProjects: topProjects, sessionCount: sess)
        }

        let daysAll = acc.skylineDays.compactMap { $0 } + acc.extraDays.values
        let summaries: [TokenTimeRange: RangeTokenSummary] = [
            .today: buildSummary(.today, acc.skylineDays[skylineDayCount - 1].map { [$0] } ?? [], acc.sessionCountToday),
            .sevenDays: buildSummary(.sevenDays, acc.skylineDays[start7Idx..<skylineDayCount].compactMap { $0 }, acc.sessionCount7),
            .thirtyDays: buildSummary(.thirtyDays, acc.skylineDays[start30Idx..<skylineDayCount].compactMap { $0 }, acc.sessionCount30),
            .allTime: buildSummary(.allTime, daysAll, acc.sessionCountAll)
        ]

        let daily14 = (start14Idx..<skylineDayCount).flatMap { i in
            ProviderID.allCases.map { DailyTokenPoint(dayKey: ordered371[i], provider: $0, breakdown: acc.skylineDays[i]?.providerBreakdown($0) ?? TokenCountBreakdown()) }
        }
        let hourlyToday = (0...max(1, min(23, currentHour))).map { h -> UsageChartPoint in
            let bd = acc.hourlyBd[h], hh = h < 10 ? "0\(h)" : "\(h)"
            return UsageChartPoint(id: "\(todayKey)T\(hh)", label: "\(hh):00", dayKey: todayKey, hour: h, costUSD: bd.estimatedCostUSD, totalTokens: bd.totalTokens, cacheReadTokens: bd.cacheReadTokens, sessionCount: acc.hourlySessions[h], turnCount: bd.turnCount)
        }
        let daily30 = (start30Idx..<skylineDayCount).map { i -> UsageChartPoint in
            let dk = ordered371[i], d = acc.skylineDays[i], bd = d?.total ?? TokenCountBreakdown()
            return UsageChartPoint(id: dk, label: shortMonthDayLabel(from: dk), dayKey: dk, hour: nil, costUSD: bd.estimatedCostUSD, totalTokens: bd.totalTokens, cacheReadTokens: bd.cacheReadTokens, sessionCount: d?.sessionCount ?? 0, turnCount: bd.turnCount)
        }

        let skyline = (0..<skylineDayCount).map { i -> DailySkylinePoint in
            let dk = ordered371[i]
            guard let d = acc.skylineDays[i] else { return DailySkylinePoint(dateKey: dk) }
            var byM: [String: TokenCountBreakdown] = [:], mProvs: [String: ProviderID] = [:]
            for (mk, bd) in d.byProviderModel { byM[mk.model, default: TokenCountBreakdown()].formUnion(bd); if mProvs[mk.model] == nil { mProvs[mk.model] = mk.provider } }
            var bM: [String: TokenCountBreakdown] = [:], bP: [String: ProviderID] = [:]
            for (m, bd) in byM.sorted(by: { $0.value.totalTokens != $1.value.totalTokens ? $0.value.totalTokens > $1.value.totalTokens : $0.value.estimatedCostUSD > $1.value.estimatedCostUSD }).prefix(8) {
                bM[m] = bd; if let p = mProvs[m] { bP[m] = p }
            }
            let bProj = Dictionary(uniqueKeysWithValues: d.byProject.sorted { $0.value.totalTokens > $1.value.totalTokens }.prefix(8).map { ($0.key, $0.value) })
            return DailySkylinePoint(dateKey: dk, total: d.total, sessionCount: d.sessionCount, byModel: bM, modelProviders: bP, byProject: bProj)
        }
        return FinalizedMode(summaries: summaries, daily14: daily14, hourlyToday: hourlyToday, daily30: daily30, skyline: skyline, stats: computeLifetimeStats(acc: acc, ordered371: ordered371, todayDays: todayDays))
    }

    private static func computeLifetimeStats(acc: ModeAccumulator, ordered371: [String], todayDays: Int64) -> LifetimeUsageStats {
        var active: [(dayNum: Int64, key: String, total: TokenCountBreakdown)] = []; active.reserveCapacity(128)
        let firstDay = todayDays - Int64(skylineDayCount - 1)
        for i in 0..<skylineDayCount { if let d = acc.skylineDays[i], d.total.totalTokens > 0 || d.total.turnCount > 0 { active.append((firstDay + Int64(i), ordered371[i], d.total)) } }
        if !acc.extraDays.isEmpty {
            for (k, d) in acc.extraDays where d.total.totalTokens > 0 || d.total.turnCount > 0 { if let dn = DateParsing.parseDayKeyDays(k) { active.append((dn, k, d.total)) } }
            active.sort { $0.dayNum < $1.dayNum }
        }
        guard !active.isEmpty else { return .empty }
        var totalTok = 0, peakTok = -1, totalCost = 0.0, peakCost = 0.0, peakKey: String?, longest = 0, running = 0, prevDay: Int64 = .min
        var daySet = Set<Int64>(minimumCapacity: active.count)
        for item in active {
            totalTok += item.total.totalTokens; totalCost += item.total.estimatedCostUSD
            if item.total.totalTokens >= peakTok { peakTok = item.total.totalTokens; peakKey = item.key; peakCost = item.total.estimatedCostUSD }
            if prevDay != .min && item.dayNum == prevDay + 1 { running += 1 } else if item.dayNum != prevDay { running = 1 }
            if running > longest { longest = running }; prevDay = item.dayNum; daySet.insert(item.dayNum)
        }
        var cur = 0, cursor: Int64? = daySet.contains(todayDays) ? todayDays : (daySet.contains(todayDays - 1) ? todayDays - 1 : nil)
        while let c = cursor, daySet.contains(c) { cur += 1; cursor = c - 1 }
        return LifetimeUsageStats(totalTokens: totalTok, totalCostUSD: totalCost, dailyAverageTokens: totalTok / active.count, dailyAverageCostUSD: totalCost / Double(active.count), peakDayDateKey: peakKey, peakDayTokens: max(0, peakTok), peakDayCostUSD: peakCost, activeDays: active.count, longestStreakDays: longest, currentStreakDays: cur)
    }
}

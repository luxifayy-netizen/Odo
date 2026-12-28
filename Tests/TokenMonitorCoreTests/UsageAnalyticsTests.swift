// INPUT: Synthetic multi-session TokenEventRecord and IndexedSessionRecord fixtures spanning today's hours, 30 days, and 53 weeks.
// OUTPUT: Deterministic XCTest assertions verifying hourly today curves, contiguous 7D/30D series, 53-week DailySkylinePoint breakdown, LifetimeUsageStats streaks/peaks, and backward-compatible Codable decoding.
// POS: Analytics aggregation test suite in Tests/TokenMonitorCoreTests/UsageAnalyticsTests.swift.

import XCTest
@testable import TokenMonitorCore

final class UsageAnalyticsTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func makeUTCDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = TimeZone(secondsFromGMT: 0)!
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return utcCalendar.date(from: comps)!
    }

    func testHourlyTodayAndContiguousDaily30SplineSeriesAndSessionCounts() {
        let cal = utcCalendar
        let now = makeUTCDate(2026, 12, 26, 15, 30)

        // Session 1: active today at 09:15 (cloud Claude) and 14:20 (cloud Claude)
        let s1Events = [
            TokenEventRecord(
                provider: .claude,
                sessionId: "s1",
                timestamp: makeUTCDate(2026, 12, 26, 9, 15),
                dayKey: "2026-12-26",
                model: "claude-sonnet-4-6",
                projectPath: "/Users/dev/token_monitor",
                uncachedInputTokens: 1000,
                cacheReadTokens: 5000,
                outputTokens: 500,
                costUSD: 0.42
            ),
            TokenEventRecord(
                provider: .claude,
                sessionId: "s1",
                timestamp: makeUTCDate(2026, 12, 26, 14, 20),
                dayKey: "2026-12-26",
                model: "claude-sonnet-4-6",
                projectPath: "/Users/dev/token_monitor",
                uncachedInputTokens: 2000,
                cacheReadTokens: 10_000,
                outputTokens: 1000,
                costUSD: 0.88
            )
        ]

        // Session 2: active today at 09:45 (cloud Codex) + unpriced local Ollama turn at 11:00
        let s2Events = [
            TokenEventRecord(
                provider: .codex,
                sessionId: "s2",
                timestamp: makeUTCDate(2026, 12, 26, 9, 45),
                dayKey: "2026-12-26",
                model: "gpt-5.3-codex",
                projectPath: "/Users/dev/other",
                uncachedInputTokens: 3000,
                cacheReadTokens: 4000,
                outputTokens: 600,
                costUSD: 0.30
            ),
            TokenEventRecord(
                provider: .codex,
                sessionId: "s2",
                timestamp: makeUTCDate(2026, 12, 26, 11, 0),
                dayKey: "2026-12-26",
                model: "qwen2.5:local",
                projectPath: "/Users/dev/other",
                uncachedInputTokens: 50_000,
                cacheReadTokens: 0,
                outputTokens: 2000,
                costUSD: nil
            )
        ]

        // Session 3: 3 days ago (in 7D & 30D)
        let s3Events = [
            TokenEventRecord(
                provider: .antigravity,
                sessionId: "s3",
                timestamp: makeUTCDate(2026, 12, 23, 18, 0),
                dayKey: "2026-12-23",
                model: "gemini-4-carbon-high",
                projectPath: "/Users/dev/token_monitor",
                uncachedInputTokens: 4000,
                cacheReadTokens: 20_000,
                outputTokens: 1500,
                costUSD: 1.50
            )
        ]

        // Session 4: 45 days ago (only in allTime)
        let s4Events = [
            TokenEventRecord(
                provider: .claude,
                sessionId: "s4",
                timestamp: makeUTCDate(2026, 11, 11, 10, 0),
                dayKey: "2026-11-11",
                model: "claude-opus-4-6",
                projectPath: "/Users/dev/archive",
                uncachedInputTokens: 10_000,
                cacheReadTokens: 80_000,
                outputTokens: 4000,
                costUSD: 5.00
            )
        ]

        let records: [IndexedSessionRecord] = [s1Events, s2Events, s3Events, s4Events].map { evs in
            let c = UsageAnalyticsAggregator.collapseEvents(evs, calendar: cal)
            return IndexedSessionRecord(fileSize: 1024, mtimeEpochMs: 1, buckets: c.daily, hourlyBuckets: c.hourly)
        }

        let snap = UsageAnalyticsAggregator.buildSnapshot(from: records, scannedSessionCount: records.count, now: now, calendar: cal)

        // Contiguous hourly Today points: 00:00 ... 15:00 -> 16 points
        let todayAll = snap.chartPoints(for: .today, cloudOnly: false)
        let todayCloud = snap.chartPoints(for: .today, cloudOnly: true)
        XCTAssertEqual(todayAll.count, 16)
        XCTAssertEqual(todayAll.first?.label, "00:00")
        XCTAssertEqual(todayAll.last?.label, "15:00")
        XCTAssertEqual(todayAll[9].sessionCount, 2, "Both s1 and s2 were active during hour 09")
        XCTAssertEqual(todayAll[9].cacheReadTokens, 9000)
        XCTAssertEqual(todayAll[9].costUSD, 0.72, accuracy: 0.001)
        XCTAssertEqual(todayAll[11].totalTokens, 52_000)
        XCTAssertEqual(todayCloud[11].totalTokens, 0, "Unpriced local Ollama turn must be excluded in cloudOnly mode")
        XCTAssertEqual(todayAll[14].sessionCount, 1)

        // Contiguous 7D & 30D daily points with zero-filled inactive days
        let sevenDayPts = snap.chartPoints(for: .sevenDays, cloudOnly: true)
        let thirtyDayPts = snap.chartPoints(for: .thirtyDays, cloudOnly: true)
        XCTAssertEqual(sevenDayPts.count, 7)
        XCTAssertEqual(thirtyDayPts.count, 30)
        XCTAssertEqual(sevenDayPts.last?.dayKey, "2026-12-26")
        XCTAssertEqual(sevenDayPts.last?.sessionCount, 2)
        XCTAssertEqual(thirtyDayPts.first(where: { $0.dayKey == "2026-12-23" })?.costUSD ?? -1, 1.50, accuracy: 0.001)
        XCTAssertEqual(thirtyDayPts.first(where: { $0.dayKey == "2026-12-24" })?.totalTokens, 0)

        // Exact session counts across all 4 ranges including .allTime
        XCTAssertEqual(snap.summary(for: .today, cloudOnly: true).sessionCount, 2)
        XCTAssertEqual(snap.summary(for: .sevenDays, cloudOnly: true).sessionCount, 3)
        XCTAssertEqual(snap.summary(for: .thirtyDays, cloudOnly: true).sessionCount, 3)
        XCTAssertEqual(snap.summary(for: .allTime, cloudOnly: true).sessionCount, 4)
        XCTAssertEqual(snap.summary(for: .allTime, cloudOnly: true).total.estimatedCostUSD, 8.10, accuracy: 0.001)
    }

    func testSkyline53WeeksPeakDayStreaksAndTop8ModelProjectBounds() {
        let cal = utcCalendar
        let now = makeUTCDate(2026, 12, 26, 10, 0)

        func makeDayRecord(dayKey: String, tokens: Int, cost: Double, modelCount: Int = 1, projectCount: Int = 1) -> IndexedSessionRecord {
            var buckets: [SessionBucketEntry] = []
            for i in 0..<max(modelCount, projectCount) {
                let m = "model-\(i % modelCount)"
                let p = "/Users/dev/proj-\(i % projectCount)"
                let provider: ProviderID = (i % 2 == 0) ? .claude : .antigravity
                let chunkTokens = (i == 0) ? tokens : (100 - i)
                buckets.append(SessionBucketEntry(
                    dayKey: dayKey,
                    provider: provider,
                    model: m,
                    projectPath: p,
                    breakdown: TokenCountBreakdown(
                        uncachedInputTokens: chunkTokens,
                        cacheReadTokens: 0,
                        outputTokens: 0,
                        turnCount: 1,
                        estimatedCostUSD: i == 0 ? cost : 0.01,
                        pricedTurnCount: 1
                    )
                ))
            }
            return IndexedSessionRecord(fileSize: 512, mtimeEpochMs: 1, buckets: buckets)
        }

        // Historical 4-day streak (Nov 1..4) with peak day on Nov 3 having 10 models & 10 projects
        // Plus current 3-day streak ending yesterday (Dec 23..25); today Dec 26 has 0 usage so far
        let baseRecords: [IndexedSessionRecord] = [
            makeDayRecord(dayKey: "2026-11-01", tokens: 1000, cost: 1.0),
            makeDayRecord(dayKey: "2026-11-02", tokens: 2000, cost: 2.0),
            makeDayRecord(dayKey: "2026-11-03", tokens: 50_000, cost: 25.0, modelCount: 10, projectCount: 10),
            makeDayRecord(dayKey: "2026-11-04", tokens: 3000, cost: 3.0),
            makeDayRecord(dayKey: "2026-12-23", tokens: 4000, cost: 4.0),
            makeDayRecord(dayKey: "2026-12-24", tokens: 5000, cost: 5.0),
            makeDayRecord(dayKey: "2026-12-25", tokens: 6000, cost: 6.0)
        ]

        let snap = UsageAnalyticsAggregator.buildSnapshot(from: baseRecords, scannedSessionCount: baseRecords.count, now: now, calendar: cal)
        let skyline = snap.skyline(cloudOnly: true)
        let stats = snap.stats(cloudOnly: true)

        XCTAssertEqual(skyline.count, 371, "53-week skyline must contain exactly 371 contiguous days")
        XCTAssertEqual(skyline.last?.dateKey, "2026-12-26")

        XCTAssertEqual(stats.activeDays, 7)
        XCTAssertEqual(stats.longestStreakDays, 4)
        XCTAssertEqual(stats.currentStreakDays, 3, "Current streak ending yesterday must remain alive before today's first prompt")
        XCTAssertEqual(stats.peakDayDateKey, "2026-11-03")
        XCTAssertEqual(stats.dailyAverageTokens, stats.totalTokens / 7)

        let peakDay = skyline.first(where: { $0.dateKey == "2026-11-03" })
        XCTAssertNotNil(peakDay)
        XCTAssertEqual(peakDay?.byModel.count, 8, "Per-day byModel must cap at top 8 entries")
        XCTAssertEqual(peakDay?.byProject.count, 8, "Per-day byProject must cap at top 8 entries")
        XCTAssertEqual(peakDay?.modelProviders["model-0"], .claude)
        XCTAssertEqual(peakDay?.sessionCount, 1)

        // Adding today's activity extends current streak to 4
        let withToday = UsageAnalyticsAggregator.buildSnapshot(
            from: baseRecords + [makeDayRecord(dayKey: "2026-12-26", tokens: 1500, cost: 1.5)],
            scannedSessionCount: baseRecords.count + 1,
            now: now,
            calendar: cal
        )
        XCTAssertEqual(withToday.stats(cloudOnly: true).currentStreakDays, 4)
        XCTAssertEqual(withToday.stats(cloudOnly: true).longestStreakDays, 4)

        // Broken streak (no activity today or yesterday) -> currentStreakDays == 0
        let brokenSnap = UsageAnalyticsAggregator.buildSnapshot(
            from: Array(baseRecords.prefix(4)),
            scannedSessionCount: 4,
            now: now,
            calendar: cal
        )
        XCTAssertEqual(brokenSnap.stats(cloudOnly: true).longestStreakDays, 4)
        XCTAssertEqual(brokenSnap.stats(cloudOnly: true).currentStreakDays, 0)
    }

    func testLegacyTokenLedgerSnapshotAndIndexedSessionRecordDecodeBackwardCompatibly() throws {
        let legacyRecordJSON = """
        {
          "fileSize": 2048,
          "mtimeEpochMs": 1798250000000,
          "buckets": []
        }
        """
        let decodedRec = try JSONDecoder().decode(IndexedSessionRecord.self, from: Data(legacyRecordJSON.utf8))
        XCTAssertEqual(decodedRec.fileSize, 2048)
        XCTAssertNil(decodedRec.hourlyBuckets)

        let legacySnapJSON = """
        {
          "summaries": [],
          "cloudSummaries": [],
          "dailySeries": [],
          "cloudDailySeries": [],
          "scannedSessionCount": 12,
          "updatedAt": 0
        }
        """
        let decodedSnap = try JSONDecoder().decode(TokenLedgerSnapshot.self, from: Data(legacySnapJSON.utf8))
        XCTAssertEqual(decodedSnap.scannedSessionCount, 12)
        XCTAssertTrue(decodedSnap.hourlyTodayPoints.isEmpty)
        XCTAssertTrue(decodedSnap.daily30Points.isEmpty)
        XCTAssertTrue(decodedSnap.skylineDays.isEmpty)
        XCTAssertEqual(decodedSnap.lifetimeStats, .empty)
    }

    func testClaudeStatsCacheBackfillSkipsExistingDaysAndRespectsCutoff() {
        let json = """
        {
          "version": 2,
          "dailyModelTokens": [
            { "date": "2025-11-01", "tokensByModel": { "claude-sonnet-4-5-20250929": 12000 } },
            { "date": "2026-03-10", "tokensByModel": { "claude-sonnet-4-5-20250929": 204054, "claude-haiku-4-5-20251001": 5000 } },
            { "date": "2026-12-20", "tokensByModel": { "claude-sonnet-4-6": 999999 } }
          ]
        }
        """
        let buckets = TokenLedgerActor.parseClaudeStatsCacheData(
            Data(json.utf8),
            existingClaudeDays: ["2026-12-20"],
            cutoffDayKey: "2025-12-22"
        )
        XCTAssertEqual(buckets.count, 2, "Should skip older-than-cutoff and already-indexed Claude days")
        XCTAssertTrue(buckets.allSatisfy { $0.dayKey == "2026-03-10" && $0.provider == .claude })
        let total = buckets.reduce(0) { $0 + $1.breakdown.totalTokens }
        XCTAssertEqual(total, 209_054)
        XCTAssertTrue(buckets.allSatisfy { $0.breakdown.estimatedCostUSD == 0.0 && $0.breakdown.pricedTurnCount == 0 })
    }
}

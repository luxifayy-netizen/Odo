// INPUT: MonitorStore ledger snapshot (summaries, chartPoints, 53-week skylineDays, lifetimeStats), UsageSplineChart, FeatheredRankedRow, and TokenBarPalette.
// OUTPUT: Main Window "Usage" Dashboard combining Recent Usage card (4 KPIs + monotone spline), 53-week Skyline heatmap + day breakdown, and 2-column Top Models/Projects cards.
// POS: Surface 2 Usage Dashboard in Sources/TokenMonitorApp/Views/MainUsageDashboardView.swift.

import SwiftUI
import TokenMonitorCore

struct MainUsageDashboardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    let palette: TokenBarPalette

    @State private var selectedKPI: UsageKPIMetric = .tokens
    @State private var hoveredKPI: UsageKPIMetric? = nil
    @State private var scrubbedPoint: UsageChartPoint? = nil
    @State private var selectedDateKey: String? = nil
    @State private var breakdownDismissed = false

    private var lang: AppLanguage { store.lang }
    private var currency: CurrencyDisplayMode { store.preferences.displayCurrency }

    var body: some View {
        let cloudOnly = store.preferences.cloudModelsOnly
        let range = store.selectedDashboardRange
        let summary = store.ledger.summary(for: range, cloudOnly: cloudOnly)
        let rawChartPoints = store.ledger.chartPoints(for: range, cloudOnly: cloudOnly)
        let (splinePoints, isBucketed) = normalizeSplinePoints(rawChartPoints, range: range)
        let skyline = store.ledger.skyline(cloudOnly: cloudOnly)
        let stats = store.ledger.stats(cloudOnly: cloudOnly)

        let activeDateKey = resolveSelectedDateKey(skyline: skyline, stats: stats)
        let selectedDay = activeDateKey.flatMap { k in skyline.first { $0.dateKey == k } }
        let isPeakSelection = selectedDay?.dateKey != nil && selectedDay?.dateKey == stats.peakDayDateKey

        VStack(alignment: .leading, spacing: 12) {
            recentUsageCard(summary: summary, points: splinePoints, range: range, isBucketed: isBucketed)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.tr("Usage Skyline", "用量热力图", lang: lang)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(palette.primaryInk)
                        Spacer()
                    }
                    SkylineHeatmapGrid(days: skyline, selectedDateKey: breakdownDismissed ? nil : activeDateKey, palette: palette, lang: lang, currency: currency) { key in
                        withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.90)) {
                            selectedDateKey = key; breakdownDismissed = false
                        }
                    }
                    HStack(spacing: 5) {
                        Spacer()
                        Text(L10n.tr("Less", "少", lang: lang)).font(.system(size: 10)).foregroundStyle(palette.tertiaryInk)
                        HStack(spacing: 3) {
                            ForEach(0..<palette.skylineLevels.count, id: \.self) { idx in
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill((idx == 0 && palette.isDark) ? Color.white.opacity(0.07) : palette.skylineLevels[idx])
                                    .frame(width: 9, height: 9)
                            }
                        }
                        Text(L10n.tr("More", "多", lang: lang)).font(.system(size: 10)).foregroundStyle(palette.tertiaryInk)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)

                if !breakdownDismissed, let day = selectedDay {
                    VStack(spacing: 0) {
                        Rectangle().fill(palette.hairline).frame(height: 0.75)
                        SkylineDayBreakdownPanel(day: day, isPeakDay: isPeakSelection, palette: palette, lang: lang, currency: currency) {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.92)) { breakdownDismissed = true }
                        }
                    }.transition(.opacity.combined(with: .move(edge: .top)))
                }

                Rectangle().fill(palette.hairline).frame(height: 0.75)
                lifetimeSummaryFooter(stats)
            }
            .background(palette.cardSurface)
            .clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))

            if !summary.topModels.isEmpty || !summary.topProjects.isEmpty {
                rangeBreakdownCardRow(summary: summary)
            }
        }
    }

    // MARK: - 2-Column Range Top Models & Projects Breakdown

    private func rangeBreakdownCardRow(summary: RangeTokenSummary) -> some View {
        let total = max(1, summary.total.totalTokens)
        let sortedModels = summary.topModels.sorted { $0.breakdown.totalTokens > $1.breakdown.totalTokens }
        let sortedProjects = summary.topProjects.sorted { $0.breakdown.totalTokens > $1.breakdown.totalTokens }
        return HStack(alignment: .top, spacing: 12) {
            rankedBreakdownCard(title: L10n.tr("Top Models", "主要用量模型", lang: lang), emptyText: L10n.tr("No model activity in this range", "当前区间暂无模型用量", lang: lang), items: Array(sortedModels.prefix(5))) { item in
                let slug = ProviderBrandIcon.inferredSlug(forModelName: item.title, fallbackProvider: item.provider)
                FeatheredRankedRow(
                    title: item.title, tokens: item.breakdown.totalTokens, costUSD: item.breakdown.estimatedCostUSD,
                    shareFraction: Double(item.breakdown.totalTokens) / Double(total),
                    fillTint: ThemeTokens.cardProgressFill(slug: slug, level: .ok, palette: palette),
                    palette: palette, lang: lang, currency: currency, horizontalPadding: 14, titleFontSize: 12
                ) { ProviderIconTile(slug: slug, level: .ok, palette: palette, tileSize: 22, iconSize: 12.5, showStatusBadge: false) }
            }
            rankedBreakdownCard(title: L10n.tr("Top Projects", "主要用量项目", lang: lang), emptyText: L10n.tr("No project activity in this range", "当前区间暂无项目用量", lang: lang), items: Array(sortedProjects.prefix(5))) { item in
                let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let projName = (trimmed == "/" || trimmed.isEmpty)
                    ? L10n.tr("Root (/)", "未归类目录 (/)", lang: lang)
                    : ((trimmed as NSString).lastPathComponent.isEmpty ? trimmed : (trimmed as NSString).lastPathComponent)
                FeatheredRankedRow(
                    title: projName, tooltipTitle: item.title, tokens: item.breakdown.totalTokens, costUSD: item.breakdown.estimatedCostUSD,
                    shareFraction: Double(item.breakdown.totalTokens) / Double(total),
                    fillTint: palette.skylineBarTint.opacity(palette.isDark ? 0.16 : 0.10),
                    palette: palette, lang: lang, currency: currency, horizontalPadding: 14, titleFontSize: 12
                ) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.skylineBarTint.opacity(palette.isDark ? 0.16 : 0.10))
                        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.skylineBarTint.opacity(palette.isDark ? 0.25 : 0.18), lineWidth: 0.75)
                        Image(systemName: "folder").font(.system(size: 11, weight: .medium)).foregroundStyle(palette.skylineBarTint)
                    }.frame(width: 22, height: 22)
                }
            }
        }
    }

    private func rankedBreakdownCard<Row: View>(title: String, emptyText: String, items: [RankedTokenEntry], @ViewBuilder row: @escaping (RankedTokenEntry) -> Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(palette.primaryInk)
                Spacer()
                Text(L10n.tr("Share", "占比", lang: lang)).font(.system(size: 10.5)).foregroundStyle(palette.tertiaryInk)
            }.padding(.horizontal, 14).padding(.vertical, 9)

            if items.isEmpty {
                Rectangle().fill(palette.hairline).frame(height: 0.75)
                Text(emptyText).font(.system(size: 11.5)).foregroundStyle(palette.tertiaryInk).padding(.horizontal, 14).padding(.vertical, 14)
            } else {
                ForEach(items) { item in
                    Rectangle().fill(palette.hairline).frame(height: 0.75)
                    row(item)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(palette.cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
    }

    // MARK: - Recent Usage Card

    private func recentUsageCard(summary: RangeTokenSummary, points: [UsageChartPoint], range: TokenTimeRange, isBucketed: Bool) -> some View {
        let hitPct = Int((summary.total.cacheHitRatio * 100.0).rounded())
        let meta = L10n.tr(
            "In \(L10n.formatCompactTokens(summary.total.uncachedInputTokens, lang: lang)) · Out \(L10n.formatCompactTokens(summary.total.outputTokens, lang: lang)) · Cache \(hitPct)%",
            "输入 \(L10n.formatCompactTokens(summary.total.uncachedInputTokens, lang: lang)) · 输出 \(L10n.formatCompactTokens(summary.total.outputTokens, lang: lang)) · 缓存命中 \(hitPct)%",
            lang: lang
        )
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.tr("Recent Usage", "近期用量", lang: lang)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(palette.primaryInk)
                if let pt = scrubbedPoint {
                    Text(UsageKPIMetric.scrubBadgeLabel(pt, range: range))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(palette.accent)
                        .padding(.horizontal, 6).padding(.vertical, 1.5).background(Capsule().fill(palette.accentSoft)).lineLimit(1).transition(.opacity)
                }
                Spacer()
                Text(meta).font(.system(size: 11).monospacedDigit()).foregroundStyle(palette.tertiaryInk).lineLimit(1)
            }

            HStack(spacing: 8) {
                ForEach(UsageKPIMetric.allCases) { interactiveKPITab($0, summary: summary) }
            }

            UsageSplineChart(points: points, metric: selectedKPI, range: range, chartHeight: 66, palette: palette, lang: lang, currency: currency, xAxisTickCount: 5, syncsExternalHero: true, usePointLastLabel: isBucketed) {
                scrubbedPoint = $0
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10).odoCard(palette: palette)
    }

    private func interactiveKPITab(_ metric: UsageKPIMetric, summary: RangeTokenSummary) -> some View {
        let isSelected = selectedKPI == metric, isHovered = hoveredKPI == metric
        let metricColor = metric.chartColor(isDark: palette.isDark)
        let displayValue = scrubbedPoint.map { metric.formatValue(costUSD: $0.costUSD, tokens: $0.totalTokens, cache: $0.cacheReadTokens, sessions: $0.sessionCount, currency: currency, lang: lang) }
            ?? metric.formatValue(costUSD: summary.total.estimatedCostUSD, tokens: summary.total.totalTokens, cache: summary.total.cacheReadTokens, sessions: summary.sessionCount, currency: currency, lang: lang)
        let zhLabel = metric == .tokens ? " Token" : metric.title(lang: lang)

        return Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { selectedKPI = metric } } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle().fill(metricColor.opacity(isSelected ? 1.0 : 0.65)).frame(width: 6, height: 6)
                    Text(metric.title(lang: lang)).font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? metricColor : (isHovered ? palette.primaryInk : palette.secondaryInk)).lineLimit(1)
                }
                Text(displayValue).font(.system(size: 19.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(scrubbedPoint != nil && isSelected ? metricColor : palette.primaryInk)
                    .contentTransition(.numericText()).animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: displayValue)
                    .lineLimit(1).minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isSelected ? metricColor.opacity(palette.isDark ? 0.16 : 0.09) : (isHovered ? palette.rowHover : Color.clear)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(isSelected ? metricColor.opacity(palette.isDark ? 0.36 : 0.26) : Color.clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
        .onHover { over in hoveredKPI = over ? metric : (hoveredKPI == metric ? nil : hoveredKPI) }
        .odoTooltip(L10n.tr("Chart \(metric.title(lang: lang)) trend", "切换趋势图为\(zhLabel)", lang: lang), palette: palette)
    }

    private func normalizeSplinePoints(_ raw: [UsageChartPoint], range: TokenTimeRange) -> ([UsageChartPoint], Bool) {
        guard range == .allTime, raw.count > 60 else { return (raw, false) }
        guard let firstActive = raw.firstIndex(where: { $0.totalTokens > 0 || $0.costUSD > 0 || $0.sessionCount > 0 }) else { return (Array(raw.suffix(30)), false) }
        let trimmed = Array(raw[max(0, firstActive - 1)...])
        guard trimmed.count > 60 else { return (trimmed, false) }
        // Anchor 7-day buckets from the latest day so the trailing bucket is always a full 7-day window.
        var chunks: [ArraySlice<UsageChartPoint>] = []
        var end = trimmed.count
        while end > 0 {
            let start = max(0, end - 7)
            chunks.append(trimmed[start..<end])
            end = start
        }
        chunks.reverse()
        let bucketed = chunks.map { s -> UsageChartPoint in
            let a = s.first!, z = s.last!
            let lbl = a.label == z.label ? a.label : "\(a.label)–\(z.label)"
            return UsageChartPoint(id: a.id, label: lbl, dayKey: z.dayKey, hour: nil, costUSD: s.reduce(0) { $0 + $1.costUSD }, totalTokens: s.reduce(0) { $0 + $1.totalTokens }, cacheReadTokens: s.reduce(0) { $0 + $1.cacheReadTokens }, sessionCount: s.reduce(0) { $0 + $1.sessionCount }, turnCount: s.reduce(0) { $0 + $1.turnCount })
        }
        return (bucketed, true)
    }

    private func lifetimeSummaryFooter(_ stats: LifetimeUsageStats) -> some View {
        let streak = stats.longestStreakDays > stats.currentStreakDays
            ? L10n.tr("\(stats.currentStreakDays)d (best \(stats.longestStreakDays)d)", "\(stats.currentStreakDays) 天（最长 \(stats.longestStreakDays) 天）", lang: lang)
            : L10n.tr("\(stats.currentStreakDays)d", "\(stats.currentStreakDays) 天", lang: lang)
        let cols: [(String, String)] = [
            (L10n.tr("All-Time", "累计", lang: lang), "\(L10n.formatCompactTokens(stats.totalTokens, lang: lang)) · \(formatGroupedCost(stats.totalCostUSD, currency: currency))"),
            (L10n.tr("Daily Avg", "日均", lang: lang), L10n.formatCompactTokens(stats.dailyAverageTokens, lang: lang)),
            (L10n.tr("Active", "活跃", lang: lang), L10n.tr("\(stats.activeDays)d", "\(stats.activeDays) 天", lang: lang)),
            (L10n.tr("Streak", "连续", lang: lang), streak)
        ]
        return HStack(spacing: 12) {
            ForEach(Array(cols.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 4) {
                    Text(item.0).font(.system(size: 11)).foregroundStyle(palette.tertiaryInk).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    Text(item.1).font(.system(size: 11.5, weight: .semibold).monospacedDigit()).foregroundStyle(palette.secondaryInk).lineLimit(1).minimumScaleFactor(0.82)
                }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 9.5)
    }

    private func resolveSelectedDateKey(skyline: [DailySkylinePoint], stats: LifetimeUsageStats) -> String? {
        if let k = selectedDateKey, skyline.contains(where: { $0.dateKey == k }) { return k }
        if let peak = stats.peakDayDateKey, skyline.contains(where: { $0.dateKey == peak }) { return peak }
        return skyline.last(where: \.isActive)?.dateKey ?? skyline.last?.dateKey
    }

    private static let dayParser: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    private static let longEN: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "EEE, MMM d, yyyy"; return f
    }()
    private static let longZH: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_Hans_CN"); f.dateFormat = "yyyy年M月d日 EEE"; return f
    }()

    static func formatLongDate(_ dateKey: String, lang: AppLanguage) -> String {
        guard let date = dayParser.date(from: dateKey) else { return dateKey }
        return (lang == .chinese ? longZH : longEN).string(from: date)
    }
}

// MARK: - 53-Week Heatmap Grid

private struct SkylineHeatmapGrid: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let days: [DailySkylinePoint]
    let selectedDateKey: String?
    let palette: TokenBarPalette
    let lang: AppLanguage
    var currency: CurrencyDisplayMode = .usd
    let onSelectDay: (String) -> Void
    @State private var hoveredDateKey: String? = nil
    @State private var gridHeight: CGFloat = 102

    private static let enMonths = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let dayParser: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    var body: some View {
        let grid = buildWeekGrid()
        let colCount = max(1, grid.columns.count)
        GeometryReader { geo in
            let yAxisW: CGFloat = lang == .chinese ? 20 : 28, gap: CGFloat = 2.4
            let availableW = max(120, geo.size.width - yAxisW)
            let cell = max(6.5, min(12.0, (availableW - CGFloat(max(0, colCount - 1)) * gap) / CGFloat(colCount)))
            let step = cell + gap
            let neededH: CGFloat = ceil(21.0 + 7.0 * cell + 6.0 * gap)

            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .topLeading) {
                    Color.clear.frame(height: 15)
                    ForEach(grid.monthLabels, id: \.col) { item in
                        Text(item.title).font(.system(size: 10)).foregroundStyle(palette.secondaryInk).offset(x: yAxisW + CGFloat(item.col) * step)
                    }
                }.frame(height: 15)

                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: gap) {
                        ForEach(0..<7, id: \.self) { row in
                            let lbl = row == 1 ? (lang == .chinese ? "一" : "Mon") : (row == 3 ? (lang == .chinese ? "三" : "Wed") : (row == 5 ? (lang == .chinese ? "五" : "Fri") : ""))
                            Text(lbl).font(.system(size: 9.5)).foregroundStyle(palette.secondaryInk).frame(width: yAxisW, height: cell, alignment: .leading)
                        }
                    }
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(0..<colCount, id: \.self) { col in
                            VStack(spacing: gap) {
                                ForEach(0..<7, id: \.self) { row in
                                    if let day = grid.columns[col][row] {
                                        dayCell(day, cell: cell, maxValue: grid.maxValue)
                                    } else {
                                        Color.clear.frame(width: cell, height: cell)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .onAppear { if abs(gridHeight - neededH) > 1 { gridHeight = neededH } }
            .onChange(of: neededH) { _, h in if abs(gridHeight - h) > 1 { gridHeight = h } }
        }.frame(height: gridHeight)
    }

    private func dayCell(_ day: DailySkylinePoint, cell: CGFloat, maxValue: Double) -> some View {
        let v = Double(day.total.totalTokens)
        let lvl = (v > 0 && maxValue > 0) ? max(1, min(4, Int(ceil(pow(min(1.0, v / maxValue), 0.55) * 4.0)))) : 0
        let fill = (lvl == 0 && palette.isDark) ? Color.white.opacity(0.07) : palette.skylineLevels[lvl]
        let isSel = day.dateKey == selectedDateKey, isHov = day.dateKey == hoveredDateKey
        let tip = "\(MainUsageDashboardView.formatLongDate(day.dateKey, lang: lang)) · \(L10n.formatCompactTokens(day.total.totalTokens, lang: lang)) · \(formatGroupedCost(day.total.estimatedCostUSD, currency: currency))"
        return Button { onSelectDay(day.dateKey) } label: {
            RoundedRectangle(cornerRadius: 2.2, style: .continuous).fill(fill)
                .overlay {
                    if isSel {
                        ZStack {
                            RoundedRectangle(cornerRadius: 2.6, style: .continuous).stroke(palette.cardSurface, lineWidth: 1.5).padding(-0.4)
                            RoundedRectangle(cornerRadius: 3.1, style: .continuous).stroke(palette.primaryInk, lineWidth: 1.4).padding(-1.3)
                        }
                    } else if isHov {
                        RoundedRectangle(cornerRadius: 2.6, style: .continuous).stroke(palette.primaryInk.opacity(0.45), lineWidth: 1).padding(-0.6)
                    }
                }
                .frame(width: cell, height: cell)
                .scaleEffect(isHov && !reduceMotion ? 1.24 : 1.0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHov)
        }
        .buttonStyle(.plain).zIndex(isHov ? 3 : (isSel ? 2 : 0))
        .onHover { over in hoveredDateKey = over ? day.dateKey : (hoveredDateKey == day.dateKey ? nil : hoveredDateKey) }
        .odoTooltip(tip, palette: palette, edge: .top)
    }

    private func buildWeekGrid() -> (columns: [[DailySkylinePoint?]], monthLabels: [(col: Int, title: String)], maxValue: Double) {
        guard !days.isEmpty else { return ([], [], 0) }
        let firstDate = Self.dayParser.date(from: days[0].dateKey) ?? Date()
        let firstWeekday = Calendar.current.component(.weekday, from: firstDate) - 1
        var padded: [DailySkylinePoint?] = Array(repeating: nil, count: firstWeekday) + days.map { Optional($0) }
        while padded.count % 7 != 0 { padded.append(nil) }
        let numCols = padded.count / 7
        var cols: [[DailySkylinePoint?]] = [], rawTransitions: [(col: Int, title: String)] = []
        var lastMonth = -1, maxV = 0.0
        for c in 0..<numCols {
            let column = (0..<7).map { r -> DailySkylinePoint? in
                let item = padded[c * 7 + r]
                if let item { maxV = max(maxV, Double(item.total.totalTokens)) }
                return item
            }
            cols.append(column)
            if let rep = column.compactMap({ $0 }).first, rep.dateKey.count >= 7,
               let m = Int(rep.dateKey.dropFirst(5).prefix(2)), m >= 1, m <= 12, m != lastMonth {
                if c <= numCols - 2 { rawTransitions.append((c, lang == .chinese ? "\(m)月" : Self.enMonths[m])) }
                lastMonth = m
            }
        }
        if rawTransitions.count >= 2, (rawTransitions[1].col - rawTransitions[0].col) < 3 { rawTransitions.removeFirst() }
        var months: [(col: Int, title: String)] = [], lastCol = -4
        for item in rawTransitions where item.col - lastCol >= 3 { months.append(item); lastCol = item.col }
        return (cols, months, maxV)
    }
}

// MARK: - 3-Column Day Breakdown Panel

private struct SkylineDayBreakdownPanel: View {
    let day: DailySkylinePoint
    let isPeakDay: Bool
    let palette: TokenBarPalette
    let lang: AppLanguage
    var currency: CurrencyDisplayMode = .usd
    let onClose: () -> Void
    @State private var closeHovered = false

    private var inputColor: Color { palette.isDark ? Color(red: 0.34, green: 0.72, blue: 0.70) : Color(red: 0.14, green: 0.54, blue: 0.56) }
    private var outputColor: Color { palette.isDark ? Color(red: 0.85, green: 0.64, blue: 0.34) : Color(red: 0.76, green: 0.49, blue: 0.16) }
    private var cacheWriteColor: Color { palette.isDark ? Color(red: 0.60, green: 0.56, blue: 0.78) : Color(red: 0.46, green: 0.42, blue: 0.65) }

    var body: some View {
        let models = day.byModel.map { (name: $0.key, tokens: $0.value.totalTokens, provider: day.modelProviders[$0.key]) }.sorted { $0.tokens > $1.tokens }
        let projects = day.byProject.map { (name: $0.key, tokens: $0.value.totalTokens) }.sorted { $0.tokens > $1.tokens }
        let maxM = max(1, models.first?.tokens ?? 1), maxP = max(1, projects.first?.tokens ?? 1)
        let total = max(1, day.total.totalTokens)
        let segs: [(String, Int, Color)] = [
            (L10n.tr("Cache Read", "缓存读取", lang: lang), day.total.cacheReadTokens, palette.accent),
            (L10n.tr("Input", "输入", lang: lang), day.total.uncachedInputTokens, inputColor),
            (L10n.tr("Output", "输出", lang: lang), day.total.outputTokens, outputColor),
            (L10n.tr("Cache Write", "缓存写入", lang: lang), day.total.cacheCreationTokens, cacheWriteColor)
        ]

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(MainUsageDashboardView.formatLongDate(day.dateKey, lang: lang)).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primaryInk).lineLimit(1)
                if isPeakDay {
                    Text(L10n.tr("Peak", "峰值日", lang: lang)).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.accent)
                        .padding(.horizontal, 5.5).padding(.vertical, 1.5).background(Capsule().fill(palette.accentSoft))
                }
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(closeHovered ? palette.primaryInk : palette.secondaryInk)
                        .frame(width: 22, height: 22).background(Circle().fill(closeHovered ? palette.rowHover : Color.clear)).contentShape(Circle())
                }
                .buttonStyle(.plain).onHover { closeHovered = $0 }
                .odoTooltip(L10n.tr("Hide Day Breakdown", "收起当日明细", lang: lang), palette: palette)
            }

            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(L10n.formatCompactTokens(day.total.totalTokens, lang: lang)).font(.system(size: 21, weight: .semibold).monospacedDigit()).foregroundStyle(palette.primaryInk).lineLimit(1).minimumScaleFactor(0.82)
                        Text(L10n.tr("Tokens", "Token", lang: lang)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.secondaryInk)
                    }
                    Text(formatGroupedCost(day.total.estimatedCostUSD, currency: currency)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(palette.accent)
                    GeometryReader { geo in
                        HStack(spacing: 1) {
                            ForEach(Array(segs.enumerated()), id: \.offset) { _, s in
                                if s.1 > 0 { Rectangle().fill(s.2).frame(width: max(2, geo.size.width * CGFloat(s.1) / CGFloat(total))) }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.isDark ? Color.white.opacity(0.07) : palette.skylineLevels[0]).clipShape(Capsule())
                    }.frame(height: 5.5)
                    VStack(spacing: 4.5) {
                        ForEach(Array(segs.enumerated()), id: \.offset) { idx, s in
                            if idx < 3 || s.1 > 0 {
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(s.2).frame(width: 6, height: 6)
                                    Text(s.0).font(.system(size: 11)).foregroundStyle(palette.secondaryInk).lineLimit(1)
                                    Spacer()
                                    Text(L10n.formatCompactTokens(s.1, lang: lang)).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(palette.primaryInk)
                                }
                            }
                        }
                    }.padding(.top, 2)
                }.frame(width: 184, alignment: .leading)

                breakdownColumn(title: L10n.tr("By Model", "按模型", lang: lang), emptyText: L10n.tr("No model activity", "当日无模型记录", lang: lang), count: models.count, overflowTokens: models.dropFirst(5).reduce(0) { $0 + $1.tokens }) {
                    ForEach(Array(models.prefix(5)), id: \.name) { item in
                        railRow(title: item.name, value: L10n.formatCompactTokens(item.tokens, lang: lang), fraction: Double(item.tokens) / Double(maxM)) {
                            ProviderBrandIcon(slug: ProviderBrandIcon.inferredSlug(forModelName: item.name, fallbackProvider: item.provider), palette: palette, size: 12.5)
                        }
                    }
                }

                breakdownColumn(title: L10n.tr("By Project", "按项目", lang: lang), emptyText: L10n.tr("No project activity", "当日无项目记录", lang: lang), count: projects.count, overflowTokens: projects.dropFirst(5).reduce(0) { $0 + $1.tokens }) {
                    ForEach(Array(projects.prefix(5)), id: \.name) { item in
                        let t = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let short = (t == "/" || t.isEmpty) ? L10n.tr("Root (/)", "未归类目录 (/)", lang: lang) : ((t as NSString).lastPathComponent.isEmpty ? t : (t as NSString).lastPathComponent)
                        railRow(title: short, value: L10n.formatCompactTokens(item.tokens, lang: lang), fraction: Double(item.tokens) / Double(maxP)) {
                            Image(systemName: "folder").font(.system(size: 10.5)).foregroundStyle(palette.tertiaryInk).frame(width: 12.5, height: 12.5)
                        }.odoTooltip(item.name, palette: palette)
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10).background(palette.cardElevated)
    }

    private func breakdownColumn<Content: View>(title: String, emptyText: String, count: Int, overflowTokens: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(palette.secondaryInk).frame(height: 18, alignment: .leading)
            if count == 0 {
                Text(emptyText).font(.system(size: 11)).foregroundStyle(palette.tertiaryInk)
            } else {
                content()
                if count > 5 {
                    Text("+\(count - 5) " + L10n.tr("more", "项", lang: lang) + " · \(L10n.formatCompactTokens(overflowTokens, lang: lang))")
                        .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func railRow<Icon: View>(title: String, value: String, fraction: Double, @ViewBuilder icon: () -> Icon) -> some View {
        let clamped = CGFloat(max(0.03, min(1.0, fraction)))
        return VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 6) {
                icon()
                Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.primaryInk).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(value).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(palette.secondaryInk).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.meterTrack)
                    Capsule().fill(palette.skylineBarTint.opacity(0.82)).frame(width: max(4, geo.size.width * clamped))
                }
            }.frame(height: 3.5)
        }
    }
}

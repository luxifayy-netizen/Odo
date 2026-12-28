// INPUT: MonitorStore ledger snapshot (summaries, chartPoints), selectedTokenRange, TokenBarPalette, density mode (compact vs expanded), and drilldown action.
// OUTPUT: Shared UsageKPIMetric, FeatheredRankedRow, Fritsch-Carlson UsageSplineChart, and Surface 1 UsageCompactCardView.
// POS: Surface 1 Usage analytics card & shared chart primitives in Sources/TokenMonitorApp/Views/UsageCompactCardView.swift.

import SwiftUI
import TokenMonitorCore

enum UsageKPIMetric: String, CaseIterable, Identifiable {
    case cost, tokens, cache, sessions
    var id: String { rawValue }

    func title(lang: AppLanguage) -> String {
        switch self {
        case .cost: return L10n.tr("Cost", "费用", lang: lang)
        case .tokens: return L10n.tr("Tokens", "Token", lang: lang)
        case .cache: return L10n.tr("Cache", "缓存", lang: lang)
        case .sessions: return L10n.tr("Sessions", "会话", lang: lang)
        }
    }

    func heroTitle(lang: AppLanguage) -> String {
        switch self {
        case .cost: return L10n.tr("Est. Cost", "等效费用", lang: lang)
        case .tokens: return L10n.tr("Total Tokens", "总 Token", lang: lang)
        case .cache: return L10n.tr("Cache Read", "缓存读取", lang: lang)
        case .sessions: return L10n.tr("Sessions", "会话数", lang: lang)
        }
    }

    func chartColor(isDark: Bool) -> Color {
        switch self {
        case .cost: return isDark ? Color(red: 0.204, green: 0.827, blue: 0.600) : Color(red: 0.086, green: 0.639, blue: 0.290)
        case .tokens: return isDark ? Color(red: 0.231, green: 0.510, blue: 0.965) : Color(red: 0.000, green: 0.443, blue: 0.890)
        case .cache: return isDark ? Color(red: 0.133, green: 0.827, blue: 0.933) : Color(red: 0.031, green: 0.569, blue: 0.698)
        case .sessions: return isDark ? Color(red: 0.506, green: 0.549, blue: 0.973) : Color(red: 0.310, green: 0.275, blue: 0.898)
        }
    }

    func formatValue(costUSD: Double, tokens: Int, cache: Int, sessions: Int, currency: CurrencyDisplayMode, lang: AppLanguage) -> String {
        switch self {
        case .cost: return formatGroupedCost(costUSD, currency: currency)
        case .tokens: return L10n.formatCompactTokens(tokens, lang: lang)
        case .cache: return L10n.formatCompactTokens(cache, lang: lang)
        case .sessions: return "\(sessions)"
        }
    }

    func formatParts(costUSD: Double, tokens: Int, cache: Int, sessions: Int, currency: CurrencyDisplayMode, lang: AppLanguage) -> (prefix: String?, value: String, suffix: String?) {
        switch self {
        case .cost:
            let full = formatGroupedCost(costUSD, currency: currency), sym = currency.symbol
            return (sym, full.hasPrefix(sym) ? String(full.dropFirst(sym.count)) : full, nil)
        case .tokens:
            let p = L10n.splitCompactTokens(tokens, lang: lang); return (nil, p.value, p.unit)
        case .cache:
            let p = L10n.splitCompactTokens(cache, lang: lang); return (nil, p.value, p.unit)
        case .sessions:
            return (nil, "\(sessions)", nil)
        }
    }

    static func scrubBadgeLabel(_ point: UsageChartPoint, range: TokenTimeRange) -> String {
        (range == .today ? point.hour.map { String(format: "%02d:00", $0) } : nil) ?? point.label
    }
}

struct FeatheredRankedRow<Icon: View>: View {
    let title: String
    var tooltipTitle: String? = nil
    let tokens: Int
    let costUSD: Double
    let shareFraction: Double
    let fillTint: Color
    let palette: TokenBarPalette
    let lang: AppLanguage
    let currency: CurrencyDisplayMode
    var horizontalPadding: CGFloat = 12
    var titleFontSize: CGFloat = 12.5
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        let clamped = max(0.0, min(1.0, shareFraction))
        let sharePct = Int((clamped * 100.0).rounded())
        HStack(spacing: 8.5) {
            icon()
            Text(title).font(.system(size: titleFontSize, weight: .medium)).foregroundStyle(palette.primaryInk)
                .lineLimit(1).truncationMode(.middle).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(L10n.formatCompactTokens(tokens, lang: lang)).font(.system(size: titleFontSize, weight: .semibold).monospacedDigit()).foregroundStyle(palette.primaryInk).lineLimit(1)
                Text("\(sharePct)%").font(.system(size: 10.5, weight: .medium).monospacedDigit()).foregroundStyle(palette.tertiaryInk).frame(width: 32, alignment: .trailing).lineLimit(1)
            }.fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, horizontalPadding).padding(.vertical, 7.5)
        .background(
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    palette.cardSurface
                    if clamped > 0.005 {
                        let fillW = geo.size.width * CGFloat(clamped)
                        let feather = min(14, fillW * 0.35)
                        let solidStop = max(0.0, (fillW - feather) / max(1, fillW))
                        Rectangle()
                            .fill(LinearGradient(stops: [.init(color: fillTint, location: 0), .init(color: fillTint, location: solidStop), .init(color: fillTint.opacity(0), location: 1)], startPoint: .leading, endPoint: .trailing))
                            .frame(width: min(geo.size.width, fillW + feather * 0.5))
                    }
                }
            }
        )
        .odoTooltip("\(tooltipTitle ?? title) · \(L10n.formatCompactTokens(tokens, lang: lang)) (\(sharePct)%) · \(formatGroupedCost(costUSD, currency: currency))", palette: palette)
    }
}

struct UsageCompactCardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: MonitorStore
    let palette: TokenBarPalette
    var isExpandedTab: Bool = false

    @State private var selectedKPI: UsageKPIMetric = .tokens
    @State private var scrubbedPoint: UsageChartPoint? = nil
    @State private var hoveredSecondaryKPI: UsageKPIMetric? = nil
    @State private var hoveredRange: TokenTimeRange? = nil
    @State private var currencyPillHovered = false
    @State private var detailsHovered = false
    @Namespace private var rangeNamespace

    private var lang: AppLanguage { store.lang }
    private var currency: CurrencyDisplayMode { store.preferences.displayCurrency }
    private static let popoverRanges: [TokenTimeRange] = [.today, .sevenDays, .thirtyDays]

    var body: some View {
        let range = Self.popoverRanges.contains(store.selectedTokenRange) ? store.selectedTokenRange : .thirtyDays
        let cloudOnly = store.preferences.cloudModelsOnly
        let summary = store.ledger.summary(for: range, cloudOnly: cloudOnly)
        let points = store.ledger.chartPoints(for: range, cloudOnly: cloudOnly)
        if isExpandedTab { expandedTabBody(range: range, summary: summary, points: points) }
        else { compactStackedBody(range: range, summary: summary, points: points) }
    }

    private func parts(_ metric: UsageKPIMetric, summary: RangeTokenSummary, point: UsageChartPoint? = nil) -> (prefix: String?, value: String, suffix: String?) {
        if let p = point {
            return metric.formatParts(costUSD: p.costUSD, tokens: p.totalTokens, cache: p.cacheReadTokens, sessions: p.sessionCount, currency: currency, lang: lang)
        }
        return metric.formatParts(costUSD: summary.total.estimatedCostUSD, tokens: summary.total.totalTokens, cache: summary.total.cacheReadTokens, sessions: summary.sessionCount, currency: currency, lang: lang)
    }

    // MARK: - Tabbed Mode

    private func expandedTabBody(range: TokenTimeRange, summary: RangeTokenSummary, points: [UsageChartPoint]) -> some View {
        let secondaryMetrics = UsageKPIMetric.allCases.filter { $0 != selectedKPI }
        let heroParts = parts(selectedKPI, summary: summary, point: scrubbedPoint)

        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .center, spacing: 5) {
                                Text(selectedKPI.heroTitle(lang: lang)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.secondaryInk).lineLimit(1)
                                if let pt = scrubbedPoint {
                                    Text(UsageKPIMetric.scrubBadgeLabel(pt, range: range))
                                        .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(palette.accent)
                                        .padding(.horizontal, 5.5).padding(.vertical, 1).background(Capsule().fill(palette.accentSoft)).lineLimit(1).transition(.opacity)
                                } else if selectedKPI == .cost {
                                    currencySwitchPill
                                }
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                if let pre = heroParts.prefix { Text(pre).font(.system(size: 15, weight: .medium)).foregroundStyle(palette.secondaryInk) }
                                Text(heroParts.value).font(.system(size: 24, weight: .bold).monospacedDigit())
                                    .foregroundStyle(scrubbedPoint != nil ? palette.accent : palette.primaryInk)
                                    .contentTransition(.numericText()).animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: heroParts.value)
                                    .lineLimit(1).minimumScaleFactor(0.80)
                                if let suf = heroParts.suffix { Text(suf).font(.system(size: 13.5, weight: .medium)).foregroundStyle(palette.secondaryInk).lineLimit(1) }
                            }
                        }
                        Spacer(minLength: 4)
                        rangeSegmentedPill(activeRange: range)
                    }

                    UsageSplineChart(points: points, metric: selectedKPI, range: range, chartHeight: 76, palette: palette, lang: lang, currency: currency, syncsExternalHero: true) {
                        scrubbedPoint = $0
                    }
                }
                .padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 9)

                Rectangle().fill(palette.hairline).frame(height: 0.75)

                HStack(spacing: 0) {
                    ForEach(Array(secondaryMetrics.enumerated()), id: \.element.id) { idx, metric in
                        if idx > 0 { Rectangle().fill(palette.hairline).frame(width: 0.75, height: 24) }
                        secondaryMetricCell(metric, summary: summary)
                    }
                }
                .padding(.horizontal, 5).padding(.vertical, 5)
            }
            .background(palette.cardSurface)
            .clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))

            VStack(alignment: .leading, spacing: 0) {
                if !summary.topModels.isEmpty {
                    HStack {
                        Text(L10n.tr("Top Models", "主要用量模型", lang: lang)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(palette.secondaryInk)
                        Spacer()
                        Text(L10n.tr("Share", "占比", lang: lang)).font(.system(size: 10.5)).foregroundStyle(palette.tertiaryInk)
                    }.padding(.horizontal, 12).padding(.vertical, 8)

                    let totalTokens = max(1, summary.total.totalTokens)
                    let sortedModels = summary.topModels.sorted { $0.breakdown.totalTokens > $1.breakdown.totalTokens }
                    ForEach(Array(sortedModels.prefix(3))) { item in
                        Rectangle().fill(palette.hairline).frame(height: 0.75)
                        let slug = ProviderBrandIcon.inferredSlug(forModelName: item.title, fallbackProvider: item.provider)
                        FeatheredRankedRow(
                            title: item.title, tokens: item.breakdown.totalTokens, costUSD: item.breakdown.estimatedCostUSD,
                            shareFraction: Double(item.breakdown.totalTokens) / Double(totalTokens),
                            fillTint: ThemeTokens.cardProgressFill(slug: slug, level: .ok, palette: palette),
                            palette: palette, lang: lang, currency: currency, horizontalPadding: 12, titleFontSize: 12.5
                        ) { ProviderIconTile(slug: slug, level: .ok, palette: palette, tileSize: 24, iconSize: 13.5, showStatusBadge: false) }
                    }
                    Rectangle().fill(palette.hairline).frame(height: 0.75)
                }

                Button { store.openMainWindow(tab: .usage) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.grid.3x3").font(.system(size: 11, weight: .medium)).foregroundStyle(detailsHovered ? palette.accent : palette.tertiaryInk)
                        Text(L10n.tr("53-Week Usage Skyline", "53 周用量热力图", lang: lang)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(detailsHovered ? palette.accent : palette.secondaryInk)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(detailsHovered ? palette.accent : palette.tertiaryInk)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8.5)
                    .background(detailsHovered ? palette.rowHover : palette.footerSurface).contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { detailsHovered = $0 }
                .odoTooltip(L10n.tr("Open 53-Week Skyline in Main Window", "在主窗口查看 53 周热力图与明细", lang: lang), palette: palette)
            }
            .background(palette.cardSurface)
            .clipShape(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: UILayoutMetrics.cardRadius, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
        }
    }

    private func secondaryMetricCell(_ metric: UsageKPIMetric, summary: RangeTokenSummary) -> some View {
        let formatted = parts(metric, summary: summary, point: scrubbedPoint)
        let isHovered = hoveredSecondaryKPI == metric
        return Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { selectedKPI = metric } } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(metric.title(lang: lang)).font(.system(size: 10.5)).foregroundStyle(isHovered ? palette.accent : palette.secondaryInk).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                    if let pre = formatted.prefix { Text(pre).font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.secondaryInk) }
                    Text(formatted.value).font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isHovered ? palette.primaryInk : palette.primaryInk.opacity(0.88))
                        .contentTransition(.numericText()).animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: formatted.value)
                        .lineLimit(1).minimumScaleFactor(0.80)
                    if let suf = formatted.suffix { Text(suf).font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.secondaryInk).lineLimit(1) }
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 4.5).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isHovered ? palette.rowHover : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { over in hoveredSecondaryKPI = over ? metric : (hoveredSecondaryKPI == metric ? nil : hoveredSecondaryKPI) }
        .contextMenu {
            if metric == .cost {
                Button { withAnimation(.easeOut(duration: 0.16)) { store.preferences.displayCurrency = currency.toggled } } label: {
                    Label(L10n.tr("Switch to \(currency.toggled.code) (\(currency.toggled.symbol))", "切换为 \(currency.toggled.code) (\(currency.toggled.symbol))", lang: lang), systemImage: "arrow.left.arrow.right")
                }
            }
        }
        .odoTooltip(L10n.tr("Focus \(metric.title(lang: lang)) trend", "切换主指标为\(metric.title(lang: lang))", lang: lang), palette: palette)
    }

    private var currencySwitchPill: some View {
        Button { withAnimation(.easeOut(duration: 0.16)) { store.preferences.displayCurrency = currency.toggled } } label: {
            HStack(spacing: 2.5) {
                Text(currency.code).font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(currencyPillHovered ? palette.accent : palette.secondaryInk)
            .padding(.horizontal, 5.5).padding(.vertical, 1.5)
            .background(Capsule().fill(currencyPillHovered ? palette.accentSoft : palette.insetSurface))
            .overlay(Capsule().strokeBorder(currencyPillHovered ? palette.accent.opacity(0.35) : palette.cardBorder, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).onHover { currencyPillHovered = $0 }
        .odoTooltip(L10n.tr("Switch currency to \(currency.toggled.code) (\(currency.toggled.symbol))", "点击切换为 \(currency.toggled.code) (\(currency.toggled.symbol))", lang: lang), palette: palette)
    }

    // MARK: - Stacked Mode

    private func compactStackedBody(range: TokenTimeRange, summary: RangeTokenSummary, points: [UsageChartPoint]) -> some View {
        let effectiveKPI: UsageKPIMetric = (selectedKPI == .sessions) ? .tokens : selectedKPI
        let sessStr = summary.sessionCount == 1
            ? L10n.tr("1 session", "1 次会话", lang: lang)
            : L10n.tr("\(summary.sessionCount) sessions", "\(summary.sessionCount) 次会话", lang: lang)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L10n.tr("Recent Usage", "近期用量", lang: lang)).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primaryInk)
                Spacer()
                rangeSegmentedPill(activeRange: range)
            }
            HStack(spacing: 5) {
                ForEach([UsageKPIMetric.cost, .tokens, .cache]) { kpiColumn($0, effectiveKPI: effectiveKPI, summary: summary) }
            }
            UsageSplineChart(points: points, metric: effectiveKPI, range: range, chartHeight: 44, palette: palette, lang: lang, currency: currency)
            HStack {
                Text(sessStr).font(.system(size: 10).monospacedDigit()).foregroundStyle(palette.tertiaryInk)
                Spacer()
                Button { store.openMainWindow(tab: .usage) } label: {
                    HStack(spacing: 3) {
                        Text(L10n.tr("53-Week Skyline", "53 周热力图", lang: lang)).font(.system(size: 10.5, weight: .medium))
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    }.foregroundStyle(detailsHovered ? palette.accent : palette.secondaryInk).contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { detailsHovered = $0 }
                .odoTooltip(L10n.tr("Open 53-Week Skyline in Main Window", "在主窗口查看 53 周热力图", lang: lang), palette: palette)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 9).odoCard(palette: palette)
    }

    private func rangeSegmentedPill(activeRange: TokenTimeRange) -> some View {
        HStack(spacing: 2) {
            ForEach(Self.popoverRanges) { r in
                let active = activeRange == r, isHovered = hoveredRange == r
                Button { withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88)) { store.selectedTokenRange = r } } label: {
                    Text(r.localizedShortLabel(lang: lang))
                        .font(.system(size: 10.5, weight: active ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(active ? palette.primaryInk : (isHovered ? palette.primaryInk.opacity(0.84) : palette.secondaryInk))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(palette.isDark ? Color.white.opacity(0.12) : palette.cardSurface)
                                    .overlay(RoundedRectangle(cornerRadius: 5.5, style: .continuous).strokeBorder(palette.isDark ? Color.white.opacity(0.10) : Color.clear, lineWidth: 0.5))
                                    .shadow(color: !palette.isDark ? Color.black.opacity(0.05) : .clear, radius: 1, y: 0.5)
                                    .matchedGeometryEffect(id: "popoverUsageRangePill", in: rangeNamespace)
                            } else if isHovered {
                                RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(palette.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.035))
                            }
                        }.contentShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                }
                .buttonStyle(TactilePressButtonStyle(pressedScale: 0.97))
                .onHover { over in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { hoveredRange = over ? r : (hoveredRange == r ? nil : hoveredRange) } }
            }
        }
        .padding(2).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.insetSurface))
    }

    private func kpiColumn(_ metric: UsageKPIMetric, effectiveKPI: UsageKPIMetric, summary: RangeTokenSummary) -> some View {
        let isSelected = effectiveKPI == metric, formatted = parts(metric, summary: summary)
        let zhLabel = metric == .tokens ? " Token" : metric.title(lang: lang)
        return Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { selectedKPI = metric } } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(metric.title(lang: lang)).font(.system(size: 10, weight: isSelected ? .semibold : .regular)).foregroundStyle(isSelected ? palette.accent : palette.secondaryInk).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    if let pre = formatted.prefix { Text(pre).font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.secondaryInk) }
                    Text(formatted.value).font(.system(size: 14.5, weight: .semibold).monospacedDigit()).foregroundStyle(palette.primaryInk).lineLimit(1).minimumScaleFactor(0.70)
                    if let suf = formatted.suffix { Text(suf).font(.system(size: 10, weight: .medium)).foregroundStyle(palette.secondaryInk).lineLimit(1) }
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(isSelected ? palette.accentSoft.opacity(0.75) : Color.clear))
            .overlay(alignment: .bottom) { if isSelected { Capsule().fill(palette.accent).frame(height: 1.75).padding(.horizontal, 8) } }
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if metric == .cost {
                Button { withAnimation(.easeOut(duration: 0.16)) { store.preferences.displayCurrency = currency.toggled } } label: {
                    Label(L10n.tr("Switch to \(currency.toggled.code) (\(currency.toggled.symbol))", "切换为 \(currency.toggled.code) (\(currency.toggled.symbol))", lang: lang), systemImage: "arrow.left.arrow.right")
                }
            }
        }
        .odoTooltip(L10n.tr("Chart \(metric.title(lang: lang)) trend", "切换趋势图为\(zhLabel)", lang: lang), palette: palette)
    }

    static func splitCompactCount(_ count: Int, lang: AppLanguage = .english) -> (value: String, unit: String?) { L10n.splitCompactTokens(count, lang: lang) }
}

extension TokenTimeRange {
    func localizedShortLabel(lang: AppLanguage) -> String {
        switch self {
        case .today: return L10n.tr("Today", "今天", lang: lang)
        case .sevenDays: return L10n.tr("7D", "7 天", lang: lang)
        case .thirtyDays: return L10n.tr("30D", "30 天", lang: lang)
        case .allTime: return L10n.tr("All", "全部", lang: lang)
        }
    }
}

// MARK: - Fritsch-Carlson Monotone Spline Area Chart

struct UsageSplineChart: View {
    let points: [UsageChartPoint]
    let metric: UsageKPIMetric
    let range: TokenTimeRange
    let chartHeight: CGFloat
    let palette: TokenBarPalette
    let lang: AppLanguage
    var currency: CurrencyDisplayMode = .usd
    var xAxisTickCount: Int = 4
    var syncsExternalHero: Bool = false
    var usePointLastLabel: Bool = false
    var onHoverPoint: ((UsageChartPoint?) -> Void)? = nil
    @State private var hoveredIndex: Int? = nil

    var body: some View {
        let rawValues = points.map(value(for:))
        let values = rawValues.count >= 2 ? rawValues : [rawValues.first ?? 0, rawValues.first ?? 0]
        let peakVal = values.max() ?? 0
        let peakIdx = values.firstIndex(of: peakVal) ?? 0
        let axisLabels = buildXAxisLabels()
        let activeIdx = hoveredIndex.flatMap { ($0 >= 0 && $0 < points.count && $0 < values.count) ? $0 : nil }
        let lineColor = metric.chartColor(isDark: palette.isDark)

        VStack(spacing: 5) {
            GeometryReader { geo in
                let leftPad: CGFloat = 2, rightPad: CGFloat = 5
                let plotW = max(10, geo.size.width - leftPad - rightPad)

                Canvas { ctx, size in
                    let w = size.width, h = size.height, topPad: CGFloat = 15, botPad: CGFloat = 4
                    let plotH = max(10, h - topPad - botPad), baseY = h - botPad, cPlotW = max(10, w - leftPad - rightPad)

                    if peakVal > 0 {
                        var mid = Path(); mid.move(to: CGPoint(x: leftPad, y: baseY - plotH * 0.5)); mid.addLine(to: CGPoint(x: w - rightPad, y: baseY - plotH * 0.5))
                        ctx.stroke(mid, with: .color(palette.hairline.opacity(0.60)), style: StrokeStyle(lineWidth: 0.75, dash: [2.5, 3]))
                    }
                    var base = Path(); base.move(to: CGPoint(x: leftPad, y: baseY)); base.addLine(to: CGPoint(x: w - rightPad, y: baseY))
                    ctx.stroke(base, with: .color(palette.hairline), lineWidth: 0.75)

                    let n = values.count
                    let coords = (0..<n).map { i -> CGPoint in
                        let fx = n > 1 ? CGFloat(i) / CGFloat(n - 1) : 1.0
                        let fy = peakVal > 0 ? CGFloat(values[i] / peakVal) : 0.0
                        return CGPoint(x: leftPad + fx * cPlotW, y: baseY - fy * plotH)
                    }
                    let strokePath = buildMonotoneSplinePath(points: coords, minY: topPad, maxY: baseY)
                    var fillPath = strokePath
                    if peakVal > 0, let last = coords.last, let first = coords.first {
                        fillPath.addLine(to: CGPoint(x: last.x, y: baseY)); fillPath.addLine(to: CGPoint(x: first.x, y: baseY)); fillPath.closeSubpath()
                    }

                    func drawAreaAndLine(in c: inout GraphicsContext, topA: Double, botA: Double, strokeCol: Color, lw: CGFloat) {
                        if peakVal > 0 {
                            c.fill(fillPath, with: .linearGradient(Gradient(colors: [lineColor.opacity(topA), lineColor.opacity(botA)]), startPoint: CGPoint(x: 0, y: topPad), endPoint: CGPoint(x: 0, y: baseY)))
                        }
                        c.stroke(strokePath, with: .color(strokeCol), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
                    }

                    if let activeIdx, activeIdx < coords.count {
                        let pt = coords[activeIdx]
                        ctx.drawLayer { l in
                            l.clip(to: Path(CGRect(x: 0, y: 0, width: pt.x, height: h)))
                            drawAreaAndLine(in: &l, topA: palette.isDark ? 0.30 : 0.22, botA: 0.01, strokeCol: peakVal > 0 ? lineColor : palette.tertiaryInk.opacity(0.35), lw: 1.85)
                        }
                        ctx.drawLayer { l in
                            l.clip(to: Path(CGRect(x: pt.x, y: 0, width: max(0, w - pt.x), height: h)))
                            drawAreaAndLine(in: &l, topA: palette.isDark ? 0.10 : 0.07, botA: 0.0, strokeCol: peakVal > 0 ? lineColor.opacity(0.34) : palette.tertiaryInk.opacity(0.25), lw: 1.5)
                        }
                        var xh = Path(); xh.move(to: CGPoint(x: pt.x, y: topPad - 2)); xh.addLine(to: CGPoint(x: pt.x, y: baseY))
                        ctx.stroke(xh, with: .color(lineColor.opacity(0.45)), style: StrokeStyle(lineWidth: 1))
                        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 6.5, y: pt.y - 6.5, width: 13, height: 13)), with: .color(lineColor.opacity(0.22)))
                        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 4.0, y: pt.y - 4.0, width: 8, height: 8)), with: .color(palette.cardSurface))
                        ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 2.75, y: pt.y - 2.75, width: 5.5, height: 5.5)), with: .color(lineColor))

                        if activeIdx < points.count {
                            let dateText = UsageKPIMetric.scrubBadgeLabel(points[activeIdx], range: range)
                            let text = syncsExternalHero ? dateText : "\(dateText) · \(formatPeakLabel(values[activeIdx]))"
                            let resolved = ctx.resolve(Text(text).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(palette.primaryInk))
                            let pillW = resolved.measure(in: CGSize(width: w, height: 20)).width + 11, pillH: CGFloat = 16
                            let pillX = max(pillW / 2 + 2, min(w - pillW / 2 - 2, pt.x))
                            let pillPath = Path(roundedRect: CGRect(x: pillX - pillW / 2, y: 0, width: pillW, height: pillH), cornerRadius: pillH / 2)
                            ctx.fill(pillPath, with: .color(palette.cardElevated)); ctx.stroke(pillPath, with: .color(palette.cardBorder), lineWidth: 0.75)
                            ctx.draw(resolved, at: CGPoint(x: pillX, y: pillH / 2), anchor: .center)
                        }
                    } else {
                        drawAreaAndLine(in: &ctx, topA: palette.isDark ? 0.28 : 0.20, botA: 0.01, strokeCol: peakVal > 0 ? lineColor : palette.tertiaryInk.opacity(0.35), lw: 1.75)
                        if peakVal > 0, peakIdx < coords.count {
                            let peakPt = coords[peakIdx]
                            let resolved = ctx.resolve(Text(formatPeakLabel(peakVal)).font(.system(size: 10.5, weight: .medium).monospacedDigit()).foregroundStyle(palette.secondaryInk))
                            ctx.draw(resolved, at: CGPoint(x: max(24, min(w - 24, peakPt.x)), y: max(7, peakPt.y - 9)), anchor: .center)
                        }
                        if let last = coords.last {
                            ctx.fill(Path(ellipseIn: CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)), with: .color(lineColor.opacity(0.24)))
                            ctx.fill(Path(ellipseIn: CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)), with: .color(lineColor))
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let loc):
                        guard !points.isEmpty else { return }
                        let count = points.count
                        let frac = max(0, min(1, (loc.x - leftPad) / plotW))
                        let clamped = max(0, min(count - 1, count > 1 ? Int((frac * Double(count - 1)).rounded()) : 0))
                        if hoveredIndex != clamped { hoveredIndex = clamped; onHoverPoint?(points[clamped]) }
                    case .ended:
                        if hoveredIndex != nil { hoveredIndex = nil; onHoverPoint?(nil) }
                    }
                }
            }
            .frame(height: chartHeight)
            .onChange(of: range) { _, _ in hoveredIndex = nil; onHoverPoint?(nil) }
            .onChange(of: points.count) { _, _ in hoveredIndex = nil; onHoverPoint?(nil) }

            HStack {
                ForEach(Array(axisLabels.enumerated()), id: \.offset) { idx, label in
                    if idx > 0 { Spacer() }
                    let isLast = idx == axisLabels.count - 1
                    Text(label).font(.system(size: 10.5, weight: isLast ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(isLast ? palette.secondaryInk : palette.tertiaryInk)
                }
            }.frame(height: 14)
        }
    }

    private func value(for pt: UsageChartPoint) -> Double {
        switch metric {
        case .cost: return pt.costUSD
        case .tokens: return Double(pt.totalTokens)
        case .cache: return Double(pt.cacheReadTokens)
        case .sessions: return Double(pt.sessionCount)
        }
    }

    private func formatPeakLabel(_ val: Double) -> String {
        switch metric {
        case .cost: return L10n.formatCost(val, currency: currency)
        case .tokens, .cache: return L10n.formatCompactTokens(Int(val.rounded()), lang: lang)
        case .sessions: return "\(Int(val.rounded()))"
        }
    }

    private func buildXAxisLabels() -> [String] {
        let last = usePointLastLabel ? (points.last?.label ?? "") : (range == .today ? L10n.tr("Now", "现在", lang: lang) : L10n.tr("Today", "今天", lang: lang))
        let ticks = max(2, xAxisTickCount)
        guard points.count >= ticks else { return [points.first?.label ?? "", last] }
        return (0..<(ticks - 1)).map { points[min(points.count - 1, (points.count * $0) / (ticks - 1))].label } + [last]
    }

    private func buildMonotoneSplinePath(points pts: [CGPoint], minY: CGFloat, maxY: CGFloat) -> Path {
        var path = Path()
        guard let first = pts.first else { return path }
        path.move(to: first)
        let n = pts.count
        if n == 2 { path.addLine(to: pts[1]); return path }
        var dx = [CGFloat](repeating: 0, count: n - 1), slope = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) { dx[i] = max(0.001, pts[i + 1].x - pts[i].x); slope[i] = (pts[i + 1].y - pts[i].y) / dx[i] }
        var m = [CGFloat](repeating: 0, count: n); m[0] = slope[0]; m[n - 1] = slope[n - 2]
        for i in 1..<(n - 1) { m[i] = (slope[i - 1] * slope[i] <= 0) ? 0 : 0.5 * (slope[i - 1] + slope[i]) }
        for i in 0..<(n - 1) {
            if abs(slope[i]) < 1e-6 { m[i] = 0; m[i + 1] = 0 }
            else {
                let a = m[i] / slope[i], b = m[i + 1] / slope[i], h = a * a + b * b
                if h > 9.0 { let t = 3.0 / sqrt(h); m[i] = t * a * slope[i]; m[i + 1] = t * b * slope[i] }
            }
        }
        for i in 0..<(n - 1) {
            let p0 = pts[i], p1 = pts[i + 1], step = dx[i]
            path.addCurve(
                to: p1,
                control1: CGPoint(x: p0.x + step / 3, y: max(minY, min(maxY, p0.y + m[i] * step / 3))),
                control2: CGPoint(x: p1.x - step / 3, y: max(minY, min(maxY, p1.y - m[i + 1] * step / 3)))
            )
        }
        return path
    }
}

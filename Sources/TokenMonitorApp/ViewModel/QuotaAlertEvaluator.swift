// INPUT: Native quotas, visible external providers, CcxRelaySnapshot, AppLanguage, and UserDefaults deduplication keys.
// OUTPUT: QuotaAlertEvaluator prioritizing highest QuotaHealthLevel (exhausted > critical) with reset-epoch & balance state-transition deduplication.
// POS: Alert evaluation helper in Sources/TokenMonitorApp/ViewModel/QuotaAlertEvaluator.swift.

import Foundation
import TokenMonitorCore

enum QuotaAlertEvaluator {
    private static func shouldEmit(key: String, epoch: Int, rank: Int, defaults: UserDefaults) -> Bool {
        let prev = (defaults.string(forKey: key) ?? "").split(separator: ":")
        if prev.count == 2, Int(prev[0]) == epoch, (Int(prev[1]) ?? 0) >= rank { return false }
        defaults.set("\(epoch):\(rank)", forKey: key)
        return true
    }

    private static func safeEpoch(_ date: Date?, fallback: Double) -> Int {
        let raw = date?.timeIntervalSince1970 ?? fallback
        guard raw.isFinite else { return 0 }
        // Quantize to 5-minute buckets so ±1s API reset_after_seconds jitter doesn't re-emit alerts.
        let clamped = max(-1e12, min(1e12, raw))
        return Int((clamped / 300.0).rounded())
    }

    private static func formatQuotaTitle(name: String, winLabel: String, level: QuotaHealthLevel, usedPercent: Double?, metricMode: QuotaMetricMode, lang: AppLanguage) -> String {
        if level == .exhausted {
            return L10n.tr("\(name) \(winLabel) Exhausted", "\(name) \(winLabel) 已耗尽", lang: lang)
        }
        let usedInt = Int(max(0.0, min(100.0, usedPercent ?? 100.0)).rounded())
        let leftInt = max(0, 100 - usedInt)
        if metricMode == .remaining {
            return L10n.tr("\(name) \(winLabel) — \(leftInt)% left", "\(name) \(winLabel) 仅剩 \(leftInt)%", lang: lang)
        }
        return L10n.tr("\(name) \(winLabel) — \(usedInt)% used", "\(name) \(winLabel) 已用 \(usedInt)%", lang: lang)
    }

    private static func formatResetDetail(resetsAt: Date?, fallback: String?, now: Date, lang: AppLanguage) -> String {
        if let resetsAt {
            if resetsAt.timeIntervalSince(now) >= 1.0 {
                let cd = L10n.formatCountdown(to: resetsAt, now: now, lang: lang)
                return L10n.tr("Resets in \(cd)", "\(cd) 后重置", lang: lang)
            }
            return L10n.tr("Resetting soon", "即将重置", lang: lang)
        }
        return fallback ?? L10n.tr("Approaching limit", "即将达到限额", lang: lang)
    }

    static func evaluateNextAlert(
        quotas: [ProviderID: ProviderQuotaSnapshot],
        visibleNativeProviders: [ProviderID] = ProviderID.allCases,
        visibleExternalProviders: [ExternalProviderSnapshot],
        relay: CcxRelaySnapshot,
        metricMode: QuotaMetricMode = .remaining,
        lang: AppLanguage,
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> FloatingQuotaAlert? {
        for provider in visibleNativeProviders {
            guard let snap = quotas[provider] else { continue }
            let windows = [snap.fiveHour, snap.weekly].compactMap { $0 }.filter { $0.level >= .critical }
            guard let win = windows.max(by: { $0.level != $1.level ? $0.level < $1.level : ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) }) else { continue }
            let rank = (win.level == .exhausted) ? 2 : 1
            let epoch = safeEpoch(win.resetsAt, fallback: now.timeIntervalSince1970 / 18000 * 18000)
            guard shouldEmit(key: "TokenMonitor.Alert.\(provider.rawValue).\(win.label)", epoch: epoch, rank: rank, defaults: defaults) else { continue }
            let winLabel = L10n.localizedWindowLabel(win.label, lang: lang)
            let title = formatQuotaTitle(name: provider.quotaDisplayName, winLabel: winLabel, level: win.level, usedPercent: win.usedPercent, metricMode: metricMode, lang: lang)
            let detail = formatResetDetail(resetsAt: win.resetsAt, fallback: nil, now: now, lang: lang)
            return FloatingQuotaAlert(
                id: "\(provider.rawValue)-\(win.label)-\(epoch)-\(rank)", provider: provider, providerSlug: provider.rawValue,
                level: win.level, title: title, detail: detail,
                recommendation: relay.smartRecommendation?.fromApp == provider.rawValue ? relay.smartRecommendation : nil
            )
        }

        let utcDay = Int(now.timeIntervalSince1970 / 86_400)
        for snap in visibleExternalProviders where snap.errorMessage == nil {
            let primary = snap.metrics.filter { !$0.isAside }
            let candidates = primary.isEmpty ? snap.metrics : primary

            if let worst = candidates.filter({ $0.kind != .balance && $0.level >= .critical }).max(by: {
                $0.level != $1.level ? $0.level < $1.level : ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0)
            }) {
                let rank = (worst.level == .exhausted) ? 2 : 1
                let epoch = safeEpoch(worst.resetsAt, fallback: Double(utcDay * 86_400))
                guard shouldEmit(key: "TokenMonitor.Alert.ext.\(snap.id).\(worst.label)", epoch: epoch, rank: rank, defaults: defaults) else { continue }
                let detail = formatResetDetail(resetsAt: worst.resetsAt, fallback: worst.formattedValue, now: now, lang: lang)
                let winLabel = L10n.localizedWindowLabel(worst.label, lang: lang)
                let title = formatQuotaTitle(name: snap.displayName, winLabel: winLabel, level: worst.level, usedPercent: worst.usedPercent, metricMode: metricMode, lang: lang)
                return FloatingQuotaAlert(id: "ext-\(snap.id)-\(epoch)-\(rank)", providerSlug: snap.providerKey, level: worst.level, title: title, detail: detail)
            }

            if let bal = candidates.first(where: { $0.kind == .balance }) {
                let key = "TokenMonitor.Alert.bal.\(snap.id)"
                if bal.level == .ok { defaults.removeObject(forKey: key); continue }
                guard bal.level >= .warning else { continue }
                let rank = (bal.level == .exhausted) ? 3 : ((bal.level == .critical) ? 2 : 1)
                guard shouldEmit(key: key, epoch: utcDay, rank: rank, defaults: defaults) else { continue }
                let rawAmt = bal.formattedValue ?? "0"
                let amt = rawAmt.hasSuffix(" left") ? String(rawAmt.dropLast(5)) : rawAmt
                let title = bal.level == .exhausted
                    ? L10n.tr("\(snap.displayName) Balance Exhausted", "\(snap.displayName) 余额已耗尽", lang: lang)
                    : L10n.tr("\(snap.displayName) Low Balance", "\(snap.displayName) 余额偏低", lang: lang)
                return FloatingQuotaAlert(id: "bal-\(snap.id)-\(utcDay)-\(rank)", providerSlug: snap.providerKey, level: bal.level, title: title, detail: L10n.tr("Remaining: \(amt)", "当前余额：\(amt)", lang: lang))
            }
        }
        return nil
    }
}

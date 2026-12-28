// INPUT: NativeRelayEngine (100% pure Swift session discovery, pair store, and adapters) and current ProviderQuotaSnapshots.
// OUTPUT: CcxRelaySnapshot with project/session link states (○/✓/↻), long-context cost estimates, and smart quota-exhaustion relay banner.
// POS: Native cross-agent session handoff actor in Sources/TokenMonitorCore/Relay/CcxBridgeActor.swift.

import Foundation

public struct RelayActionOutcome: Equatable, Sendable {
    public let success: Bool
    public let heading, message: String
    public init(success: Bool, heading: String, message: String) {
        self.success = success; self.heading = heading; self.message = message
    }
}

public actor CcxBridgeActor {
    private let menuMemo = SingleFlightMemo<CcxRelaySnapshot>(minInterval: 20.0)
    private let engine: NativeRelayEngine
    private var latestSnapshot: CcxRelaySnapshot = .unavailable

    public init(engine: NativeRelayEngine = NativeRelayEngine()) { self.engine = engine }
    public func currentSnapshot() -> CcxRelaySnapshot { latestSnapshot }

    public func refresh(quotas: [ProviderID: ProviderQuotaSnapshot], force: Bool = false) async -> CcxRelaySnapshot {
        let eng = engine
        if let snap = try? await menuMemo.get(force: force, operation: { await eng.buildMenuSnapshot(quotas: quotas) }) {
            latestSnapshot = snap; return snap
        }
        return latestSnapshot
    }

    public static func parseMenuDataJSON(_ data: Data, quotas: [ProviderID: ProviderQuotaSnapshot], binaryPath: String? = nil, autostartOn: Bool = false, now: Date = Date()) -> CcxRelaySnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let apps = (root["apps"] as? [String]) ?? ["claude", "codex", "antigravity"]
        var groups: [RelayProjectGroup] = []
        for proj in (root["projects"] as? [[String: Any]]) ?? [] {
            let cwd = (proj["cwd"] as? String) ?? ""
            var rows: [RelaySessionRow] = []
            for appKey in ["claude", "codex", "antigravity", "zcode"] {
                for r in (proj[appKey] as? [[String: Any]]) ?? [] {
                    if let row = parseRow(r, sourceApp: appKey, fallbackCwd: cwd) { rows.append(row) }
                }
            }
            if !rows.isEmpty {
                groups.append(RelayProjectGroup(cwd: cwd, name: (proj["name"] as? String) ?? (cwd as NSString).lastPathComponent, updatedLabel: (proj["updated"] as? String) ?? "", sessions: rows))
            }
        }
        return CcxRelaySnapshot(
            isInstalled: true, binaryPath: binaryPath, version: root["version"] as? String, availableApps: apps,
            projects: groups, standaloneAutostartEnabled: autostartOn,
            pendingHistoryRepairs: (root["pending_history_repairs"] as? NSNumber)?.intValue ?? 0,
            smartRecommendation: computeSmartRecommendation(projects: groups, availableApps: apps, quotas: quotas),
            lastError: nil, updatedAt: now
        )
    }

    private static func parseRow(_ d: [String: Any], sourceApp: String, fallbackCwd: String) -> RelaySessionRow? {
        guard let id = d["id"] as? String, !id.isEmpty else { return nil }
        let rawTitle = (d["title"] as? String) ?? id
        let stripped = rawTitle.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        var links: [String: RelayLinkInfo] = [:]
        for (app, obj) in (d["links"] as? [String: [String: Any]]) ?? [:] {
            if let lid = obj["id"] as? String { links[app] = RelayLinkInfo(id: lid, status: (obj["status"] as? String) ?? "linked") }
        }
        return RelaySessionRow(
            sourceApp: sourceApp, sessionId: id,
            title: stripped.isEmpty ? rawTitle.trimmingCharacters(in: .whitespacesAndNewlines) : stripped,
            updatedLabel: (d["updated"] as? String) ?? "", status: (d["status"] as? String) ?? "new",
            linkedTo: d["linked_to"] as? String, links: links, cwd: (d["cwd"] as? String) ?? fallbackCwd,
            partnerTokens: (d["partner_tokens"] as? NSNumber)?.intValue,
            partnerIdleMinutes: (d["partner_idle_min"] as? NSNumber)?.intValue,
            ownTokens: (d["own_tokens"] as? NSNumber)?.intValue, isCloud: (d["cloud"] as? Bool) ?? false
        )
    }

    public static func computeSmartRecommendation(projects: [RelayProjectGroup], availableApps: [String], quotas: [ProviderID: ProviderQuotaSnapshot]) -> SmartRelayRecommendation? {
        let pressured = ProviderID.allCases.compactMap { p -> (ProviderID, ProviderQuotaSnapshot)? in
            guard let s = quotas[p], s.effectiveLevel >= .critical else { return nil }; return (p, s)
        }.sorted { $0.1.effectiveLevel != $1.1.effectiveLevel ? $0.1.effectiveLevel > $1.1.effectiveLevel : ($0.1.effectiveWindow?.usedPercent ?? 0) > ($1.1.effectiveWindow?.usedPercent ?? 0) }
        guard let (src, srcSnap) = pressured.first else { return nil }

        let targets = ProviderID.allCases.filter { $0 != src && availableApps.contains($0.rawValue) && quotas[$0]?.effectiveLevel != .exhausted }
            .sorted { (quotas[$0]?.effectiveWindow?.remainingPercent ?? 50) > (quotas[$1]?.effectiveWindow?.remainingPercent ?? 50) }
        guard let best = targets.first, !(srcSnap.effectiveLevel == .critical && quotas[best]?.effectiveLevel == .critical),
              let session = projects.flatMap(\.sessions).first(where: { $0.sourceApp == src.rawValue && $0.status != "mirror" }) else { return nil }

        return SmartRelayRecommendation(
            fromApp: src.rawValue, toApp: best.rawValue, sessionId: session.sessionId, sessionTitle: session.title, cwd: session.cwd,
            reasonLevel: srcSnap.effectiveLevel, fromUsedPercent: srcSnap.effectiveWindow?.usedPercent, toRemainingPercent: quotas[best]?.effectiveWindow?.remainingPercent
        )
    }

    public func estimateTransfer(from sourceApp: String, sessionId: String, to targetApp: String) async -> RelayTransferEstimate? {
        await engine.estimateTransfer(from: sourceApp, sessionId: sessionId, to: targetApp)
    }

    public func continueSession(sessionId: String, from sourceApp: String, to targetApp: String, useCondensedNewConversation: Bool = false, lang: AppLanguage = .english) async -> RelayActionOutcome {
        await engine.continueSession(sessionId: sessionId, from: sourceApp, to: targetApp, useCondensedNewConversation: useCondensedNewConversation, openApp: true, lang: lang)
    }

    public func unlinkSession(sessionId: String, withPartner targetApp: String? = nil, lang: AppLanguage = .english) async -> RelayActionOutcome {
        await engine.unlinkSession(sessionId: sessionId, withPartner: targetApp, lang: lang)
    }

    public func setStandaloneMenuBarAutostart(_ enabled: Bool) async -> Bool { false }
}

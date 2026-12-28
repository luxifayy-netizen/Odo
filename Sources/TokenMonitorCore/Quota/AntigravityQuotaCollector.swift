// INPUT: Local Antigravity daemon hub_*.json RPC endpoint and native AgyxAccountStore / AgyxCloudAPI multi-account pool.
// OUTPUT: Normalized Antigravity 5h/weekly QuotaWindows (shared Protobuf zero-omission & NaN-safe bucket mapper), cross-account-isolated live Hub merge, and native multi-account CRUD.
// POS: Antigravity subscription & multi-account collector in Sources/TokenMonitorCore/Quota/AntigravityQuotaCollector.swift.

import Darwin
import Foundation

public enum AntigravityQuotaCollector {
    @inline(__always) public static func parseISO(_ raw: String?) -> Date? { DateParsing.parseISO(raw) }

    public static var antigravityHome: URL {
        if let custom = ProcessInfo.processInfo.environment["ANTIGRAVITY_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity", isDirectory: true)
    }

    public static func isInstalled() -> Bool {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser.path
        return fm.fileExists(atPath: "/Applications/Antigravity.app")
            || fm.fileExists(atPath: "\(home)/Applications/Antigravity.app")
            || fm.fileExists(atPath: antigravityHome.appendingPathComponent("conversation_summaries.db").path)
    }

    // MARK: - Shared Protobuf Bucket Mapper (Hub + CloudCode + Agyx JSON)

    struct RawBucketInput { let groupName, bucketId, windowRaw: String; let remainingFraction: Double?; let resetTime: String? }
    struct MappedQuotaGroups { let fiveUsed: Double?; let fiveReset: Date?; let weekUsed: Double?; let weekReset: Date?; let buckets: [QuotaModelGroupBucket] }

    static func mapQuotaGroups(_ inputs: [RawBucketInput]) -> MappedQuotaGroups {
        var fUsed: Double?, fReset: Date?, fRank = 0, wUsed: Double?, wReset: Date?, wRank = 0
        var buckets: [QuotaModelGroupBucket] = []
        for item in inputs {
            let rem = item.remainingFraction.flatMap { $0.isFinite ? max(0, min(1, $0)) : nil } ?? 0.0
            let used = ((1.0 - rem) * 1000.0).rounded() / 10.0, reset = DateParsing.parseISO(item.resetTime)
            let wl = (item.bucketId.contains("5h") || item.windowRaw.contains("5h")) ? "5h"
                : ((item.bucketId.contains("week") || item.windowRaw.contains("week")) ? "7d" : (item.windowRaw.isEmpty ? item.bucketId : item.windowRaw))
            if !wl.isEmpty { buckets.append(QuotaModelGroupBucket(groupName: item.groupName, windowLabel: wl, usedPercent: used, resetsAt: reset)) }
            let isGem = item.groupName.lowercased().contains("gemini")
            if wl == "5h" {
                let rank = item.bucketId == "gemini-5h" ? 3 : (isGem ? 2 : 1)
                if rank > fRank { fRank = rank; fUsed = used; fReset = reset }
            } else if wl == "7d" {
                let rank = item.bucketId == "gemini-weekly" ? 3 : (isGem ? 2 : 1)
                if rank > wRank { wRank = rank; wUsed = used; wReset = reset }
            }
        }
        return MappedQuotaGroups(fiveUsed: fUsed, fiveReset: fReset, weekUsed: wUsed, weekReset: wReset, buckets: buckets)
    }

    static func parseRawFraction(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? nil : (n.doubleValue.isFinite ? n.doubleValue : nil) }
        if let s = raw as? String, let d = Double(s), d.isFinite { return d }
        return nil
    }

    static func extractBucketInputs(from groups: [[String: Any]]) -> [RawBucketInput] {
        groups.flatMap { g in
            let name = (g["displayName"] as? String) ?? (g["groupId"] as? String) ?? "Models"
            return ((g["buckets"] as? [[String: Any]]) ?? []).map { b in
                RawBucketInput(groupName: name, bucketId: (b["bucketId"] as? String) ?? "", windowRaw: (b["window"] as? String) ?? "", remainingFraction: parseRawFraction(b["remainingFraction"]), resetTime: b["resetTime"] as? String)
            }
        }
    }

    // MARK: - Live Hub Discovery & RPC

    public struct HubDescriptor: Sendable {
        public let httpPort: Int; public let csrfToken: String; public let pid: Int32
        public init(httpPort: Int, csrfToken: String, pid: Int32) { self.httpPort = httpPort; self.csrfToken = csrfToken; self.pid = pid }
    }

    public static func activeHub() -> HubDescriptor? {
        let daemon = antigravityHome.appendingPathComponent("daemon", isDirectory: true).path
        let files = POSIXFileScan.listDirectory(daemon, suffixFilter: [".json"]).filter { $0.isRegularFile && $0.name.hasPrefix("hub_") }.sorted { $0.mtimeSeconds > $1.mtimeSeconds }
        for f in files {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: f.path)), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let port = obj["httpPort"] as? Int, let csrf = obj["csrfToken"] as? String, !csrf.isEmpty,
                  let pid = (obj["pid"] as? NSNumber)?.int32Value, pid > 0, kill(pid, 0) == 0 else { continue }
            return HubDescriptor(httpPort: port, csrfToken: csrf, pid: pid)
        }
        return nil
    }

    public struct ParsedHubQuota: Equatable, Sendable {
        public let userEmail, planName: String?; public let fiveHour, weekly: QuotaWindow?; public let allBuckets: [QuotaModelGroupBucket]
        public init(userEmail: String? = nil, planName: String? = nil, fiveHour: QuotaWindow?, weekly: QuotaWindow?, allBuckets: [QuotaModelGroupBucket]) {
            self.userEmail = userEmail; self.planName = planName; self.fiveHour = fiveHour; self.weekly = weekly; self.allBuckets = allBuckets
        }
    }

    public static func parseHubUserStatus(_ data: Data) -> (email: String?, planName: String?) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, nil) }
        let us = (root["userStatus"] as? [String: Any]) ?? root
        let email = (us["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan = (((us["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any])?["planName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (email?.isEmpty == false ? email : nil, plan?.isEmpty == false ? plan : nil)
    }

    public static func parseHubQuotaJSON(_ data: Data, userEmail: String? = nil, planName: String? = nil, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ParsedHubQuota? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = ((root["response"] as? [String: Any]) ?? root)["groups"] as? [[String: Any]] else { return nil }
        let m = mapQuotaGroups(extractBucketInputs(from: groups))
        guard m.fiveUsed != nil || m.weekUsed != nil || !m.buckets.isEmpty else { return nil }
        return ParsedHubQuota(
            userEmail: userEmail, planName: planName,
            fiveHour: m.fiveUsed.map { QuotaWindow(label: "5h", durationSeconds: 18_000, usedPercent: $0, resetsAt: m.fiveReset, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) },
            weekly: m.weekUsed.map { QuotaWindow(label: "7d", durationSeconds: 604_800, usedPercent: $0, resetsAt: m.weekReset, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) },
            allBuckets: m.buckets
        )
    }

    private static func postHub(_ hub: HubDescriptor, methodPath: String, body: Data = Data("{}".utf8), timeout: TimeInterval = 4.0) async -> Data? {
        guard let url = URL(string: "http://127.0.0.1:\(hub.httpPort)/\(methodPath)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = timeout; req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(hub.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        guard let (d, r) = try? await URLSession.shared.data(for: req), let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { return nil }
        return d
    }

    public static func callHubRPC(methodPath: String, body: [String: Any] = [:], timeout: TimeInterval = 10.0) async -> Data? {
        guard let hub = activeHub(), let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return await postHub(hub, methodPath: methodPath, body: data, timeout: timeout)
    }

    public static func fetchLiveHubQuota(nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) async -> ParsedHubQuota? {
        guard let hub = activeHub() else { return nil }
        async let qData = postHub(hub, methodPath: "exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")
        async let sData = postHub(hub, methodPath: "exa.language_server_pb.LanguageServerService/GetUserStatus")
        guard let qd = await qData else { return nil }
        let id: (email: String?, planName: String?) = (await sData).map(parseHubUserStatus) ?? (nil, nil)
        return parseHubQuotaJSON(qd, userEmail: id.email, planName: id.planName, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
    }

    public static func mergeLiveHub(_ hub: ParsedHubQuota?, into accounts: [AgyxAccountQuota], authoritativeEmail: String? = nil) -> (accounts: [AgyxAccountQuota], activeAccount: AgyxAccountQuota?) {
        guard !accounts.isEmpty else { return ([], nil) }
        let authLower = authoritativeEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let validAuth = (authLower?.isEmpty == false) ? authLower : nil

        var hubIdx: Int?, hubEmailKnown = false
        if let hub {
            if let e = hub.userEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty {
                hubEmailKnown = true; hubIdx = accounts.firstIndex { $0.email.lowercased() == e.lowercased() }
            } else {
                let resets = hub.allBuckets.compactMap { b in b.resetsAt.map { (b.groupName.lowercased(), b.windowLabel.lowercased(), $0) } }
                if !resets.isEmpty {
                    let hits = accounts.indices.filter { i in resets.contains { g, w, r in accounts[i].buckets.contains { $0.resetsAt.map { abs($0.timeIntervalSince(r)) <= 5.0 } == true && $0.groupName.lowercased() == g && $0.windowLabel.lowercased() == w } } }
                    if hits.count == 1 { hubIdx = hits[0] }
                }
            }
        }
        let activeIdx: Int? = validAuth != nil ? accounts.firstIndex { $0.email.lowercased() == validAuth } : (hubIdx ?? (hubEmailKnown ? nil : (accounts.firstIndex(where: \.isCurrent) ?? 0)))
        let demoteAll = (validAuth != nil && activeIdx == nil) || (validAuth == nil && hubIdx == nil && hubEmailKnown)

        let merged = accounts.enumerated().map { idx, a in
            let hit = (idx == hubIdx) ? hub : nil
            return AgyxAccountQuota(
                accountKey: a.accountKey, indexNumber: a.indexNumber, email: a.email, alias: a.alias,
                isCurrent: !demoteAll && idx == activeIdx, planName: a.planName ?? hit?.planName,
                fiveHourUsedPercent: hit?.fiveHour?.usedPercent ?? a.fiveHourUsedPercent, fiveHourResetsAt: hit?.fiveHour?.resetsAt ?? a.fiveHourResetsAt,
                weeklyUsedPercent: hit?.weekly?.usedPercent ?? a.weeklyUsedPercent, weeklyResetsAt: hit?.weekly?.resetsAt ?? a.weeklyResetsAt,
                buckets: (hit?.allBuckets.isEmpty == false) ? hit!.allBuckets : a.buckets, errorMessage: hit != nil ? nil : a.errorMessage
            )
        }
        return (merged, activeIdx.map { merged[$0] })
    }

    // MARK: - Agyx Multi-Account Parsers & Native CRUD

    public static func parseAgyxUsageJSON(_ data: Data, lsOutput: String = "") -> [AgyxAccountQuota] {
        var currentEmails = Set<String>(), indexByEmail: [String: Int] = [:], aliasByEmail: [String: String] = [:]
        for line in lsOutput.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces); guard !t.isEmpty else { continue }
            let isCur = t.hasPrefix("*"), toks = (isCur ? String(t.dropFirst()) : t).split(whereSeparator: \.isWhitespace).map(String.init)
            guard let email = toks.first(where: { $0.contains("@") }) else { continue }
            let low = email.lowercased()
            if isCur { currentEmails.insert(low) }
            if let n = toks.first.flatMap({ Int($0.trimmingCharacters(in: CharacterSet(charactersIn: ".:)"))) }) { indexByEmail[low] = n }
            if let last = toks.last, last != email, !last.allSatisfy(\.isNumber) { aliasByEmail[low] = last.trimmingCharacters(in: CharacterSet(charactersIn: "()[]")) }
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let items = (json as? [[String: Any]]) ?? ((json as? [String: Any])?["accounts"] as? [[String: Any]]) ?? []
        return items.enumerated().map { idx, item in
            let email = (item["email"] as? String) ?? (item["account"] as? String) ?? "Account \(idx + 1)", low = email.lowercased()
            let alias = (item["alias"] as? String) ?? aliasByEmail[low]
            let num = (item["index"] as? Int) ?? (item["number"] as? Int) ?? indexByEmail[low] ?? (idx + 1)
            let m = mapQuotaGroups(extractBucketInputs(from: (item["groups"] as? [[String: Any]]) ?? []))
            return AgyxAccountQuota(
                accountKey: alias ?? String(num), indexNumber: num, email: email, alias: alias,
                isCurrent: (item["current"] as? Bool) ?? (item["active"] as? Bool) ?? currentEmails.contains(low),
                planName: (item["plan"] as? String) ?? (item["tier"] as? String),
                fiveHourUsedPercent: m.fiveUsed, fiveHourResetsAt: m.fiveReset, weeklyUsedPercent: m.weekUsed, weeklyResetsAt: m.weekReset,
                buckets: m.buckets, errorMessage: item["error"] as? String
            )
        }
    }

    public static func fetchAgyxAccounts() async -> [AgyxAccountQuota] { await AgyxCloudAPI.fetchAllAccounts(store: .live, oauthClient: .live) }

    public static func switchAgyxAccount(_ id: String, lang: AppLanguage = .english) async -> (ok: Bool, message: String) {
        do { let t = try await AgyxAccountStore.live.resolveAccount(id); try await AgyxAccountStore.live.switchTo(email: t.email, oauthClient: .live); return (true, L10n.tr("Switched Antigravity account to \(t.email)", "已切换 Antigravity 账号至 \(t.email)", lang: lang)) }
        catch { return (false, (error as? ProviderOAuthError)?.localizedMessage(lang: lang) ?? error.localizedDescription) }
    }
    public static func addAntigravityAccount(alias: String? = nil, hint: String? = nil, lang: AppLanguage = .english, openURL: @Sendable (URL) -> Void) async -> (ok: Bool, email: String?, message: String) {
        do { let (e, tok) = try await AgyxOAuthClient.live.signIn(hint: hint, store: .live, openURL: openURL); try await AgyxAccountStore.live.saveToken(tok, for: e); try AgyxAccountStore.live.upsert(email: e, alias: alias); return (true, e, L10n.tr("Added \(e)", "已添加账号 \(e)", lang: lang)) }
        catch { return (false, nil, (error as? ProviderOAuthError)?.localizedMessage(lang: lang) ?? error.localizedDescription) }
    }
    public static func importCurrentAntigravityAccount(alias: String? = nil, lang: AppLanguage = .english) async -> (ok: Bool, email: String?, message: String) {
        do { let e = try await AgyxAccountStore.live.importFromSlot(alias: alias); return (true, e, L10n.tr("Imported \(e)", "已导入账号 \(e)", lang: lang)) }
        catch { return (false, nil, (error as? ProviderOAuthError)?.localizedMessage(lang: lang) ?? error.localizedDescription) }
    }
    public static func removeAntigravityAccount(email: String, lang: AppLanguage = .english) async -> (ok: Bool, message: String) {
        do { try await AgyxAccountStore.live.remove(email: email); return (true, L10n.tr("Removed \(email)", "已移除账号 \(email)", lang: lang)) }
        catch { return (false, error.localizedDescription) }
    }
    public static func setAntigravityAccountAlias(email: String, alias: String?, lang: AppLanguage = .english) -> (ok: Bool, message: String) {
        do { try AgyxAccountStore.live.setAlias(alias, for: email); return (true, L10n.tr("Updated alias for \(email)", "已更新 \(email) 的别名", lang: lang)) }
        catch { return (false, error.localizedDescription) }
    }
}

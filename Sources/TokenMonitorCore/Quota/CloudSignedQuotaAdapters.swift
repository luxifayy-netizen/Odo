// INPUT: CustomProviderConfig for Volcengine Ark or Tencent Cloud Token Plan Enterprise, dual Keychain secrets, and CryptoKit SHA256/HMAC-SHA256 primitives.
// OUTPUT: VolcengineArkQuotaAdapter (HMAC-SHA256 GetCodingPlanUsage / GetAFPUsage) and TencentCloudPlanQuotaAdapter (TC3-HMAC-SHA256 DescribeTokenPlanList / DescribeTokenPlan).
// POS: Cloud-signed control-plane quota adapters in Sources/TokenMonitorCore/Quota/CloudSignedQuotaAdapters.swift.

import CryptoKit
import Foundation

private enum CloudCrypto {
    static func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func hmacSHA256(key: Data, message: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))) }
    static func hmacSHA256Hex(key: Data, message: Data) -> String { hmacSHA256(key: key, message: message).map { String(format: "%02x", $0) }.joined() }

    static func utcParts(_ date: Date) -> (y: Int, m: Int, d: Int, hh: Int, mm: Int, ss: Int) {
        let sec = Int64(floor(date.timeIntervalSince1970))
        var days = sec / 86_400; var rem = Int(sec % 86_400)
        if rem < 0 { rem += 86_400; days -= 1 }
        let c = DateParsing.civilFromDays(days)
        return (c.year, c.month, c.day, rem / 3600, (rem % 3600) / 60, rem % 60)
    }

    static func dualSecrets(_ config: CustomProviderConfig, lookup: SecretLookup) -> (String, String)? {
        guard let a = lookup(config.keychainAccount)?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty,
              let b = lookup(config.secondaryKeychainAccount)?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty else { return nil }
        return (a, b)
    }
}

// MARK: - 1. Volcengine Ark Coding Plan & Agent Plan Adapter

public struct VolcengineArkQuotaAdapter: QuotaProviderAdapter {
    public static let openAPIHost = "open.volcengineapi.com"
    public static let apiVersion = "2024-01-01"
    public static let serviceName = "ark"
    public static let contentType = "application/json"

    public let config: CustomProviderConfig
    public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup
    private let timeout: TimeInterval
    public var adapterID: String { "volcengine:\(config.id)" }
    public var kind: ExtraProviderKind { .volcengine }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }

    public func hasLocalCredentials() -> Bool { config.isEnabled && CloudCrypto.dualSecrets(config, lookup: secretLookup) != nil }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        guard let (ak, sk) = CloudCrypto.dualSecrets(config, lookup: secretLookup) else { return [] }
        let (action, planLabel, region) = Self.resolvePlanTarget(regionID: config.regionID)
        let body = Data("{}".utf8)
        let queryParams = [("Action", action), ("Version", Self.apiVersion)]
        let signed = Self.signRequest(accessKeyID: ak, secretAccessKey: sk, region: region, queryParams: queryParams, body: body, now: now)
        guard let url = URL(string: "https://\(Self.openAPIHost)/?\(Self.canonicalQuery(queryParams))") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = timeout; req.httpBody = body
        req.setValue(Self.contentType, forHTTPHeaderField: "Content-Type")
        req.setValue(signed.xDate, forHTTPHeaderField: "X-Date")
        req.setValue(signed.contentSHA256, forHTTPHeaderField: "X-Content-Sha256")
        req.setValue(signed.authorization, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let errSnap = { (m: String) in [HTTPQuotaClient.errorSnapshot(config: config, kind: .volcengine, providerKey: "volcengine", defaultName: "Volcengine Ark", sourceName: "volcengine-ark", message: m, planName: planLabel, now: now)] }
        do {
            let (data, resp) = try await ProviderRegistry.externalHTTPSession.data(for: req)
            if let apiErr = Self.extractOpenAPIError(data: data, statusCode: (resp as? HTTPURLResponse)?.statusCode ?? 200, action: action) { return errSnap(apiErr) }
            if let snap = Self.parseUsageJSON(data, action: action, defaultPlanName: planLabel, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) { return [snap] }
            return errSnap("No \(planLabel) quota in Volcengine reply")
        } catch { return errSnap(error.localizedDescription) }
    }

    public static func resolvePlanTarget(regionID: String?) -> (action: String, planName: String, region: String) {
        switch (regionID ?? "coding").lowercased() {
        case "agent":     return ("GetAFPUsage", "Agent Plan", "cn-beijing")
        case "coding-sh": return ("GetCodingPlanUsage", "Coding Plan", "cn-shanghai")
        case "agent-sh":  return ("GetAFPUsage", "Agent Plan", "cn-shanghai")
        default:          return ("GetCodingPlanUsage", "Coding Plan", "cn-beijing")
        }
    }

    public static func signRequest(accessKeyID: String, secretAccessKey: String, region: String, queryParams: [(String, String)], body: Data, now: Date) -> (authorization: String, xDate: String, contentSHA256: String) {
        let p = CloudCrypto.utcParts(now)
        let dateStamp = String(format: "%04d%02d%02d", p.y, p.m, p.d)
        let xDate = String(format: "%@T%02d%02d%02dZ", dateStamp, p.hh, p.mm, p.ss)
        let contentSHA = CloudCrypto.sha256Hex(body)
        let signedHeaders = "content-type;host;x-content-sha256;x-date"
        let canonicalHeaders = "content-type:\(contentType)\nhost:\(openAPIHost)\nx-content-sha256:\(contentSHA)\nx-date:\(xDate)\n"
        let canonicalReq = ["POST", "/", canonicalQuery(queryParams), canonicalHeaders, signedHeaders, contentSHA].joined(separator: "\n")
        let scope = "\(dateStamp)/\(region)/\(serviceName)/request"
        let toSign = ["HMAC-SHA256", xDate, scope, CloudCrypto.sha256Hex(Data(canonicalReq.utf8))].joined(separator: "\n")
        var kSign = CloudCrypto.hmacSHA256(key: Data(secretAccessKey.utf8), message: Data(dateStamp.utf8))
        for step in [region, serviceName, "request"] { kSign = CloudCrypto.hmacSHA256(key: kSign, message: Data(step.utf8)) }
        let sig = CloudCrypto.hmacSHA256Hex(key: kSign, message: Data(toSign.utf8))
        return ("HMAC-SHA256 Credential=\(accessKeyID)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(sig)", xDate, contentSHA)
    }

    public static func canonicalQuery(_ params: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        return params.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&")
    }

    public static func parseUsageJSON(_ data: Data, action: String, defaultPlanName: String, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["Result"] as? [String: Any] else { return nil }
        var metrics: [ProviderMetricLine] = []
        var planName = defaultPlanName
        if action == "GetAFPUsage" {
            if let tier = (result["Tier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !tier.isEmpty { planName = "\(defaultPlanName) \(tier)" }
            for (label, key) in [("5h", "AFPFiveHour"), ("7d", "AFPWeekly"), ("Month", "AFPMonthly")] {
                guard let b = result[key] as? [String: Any] else { continue }
                let usedPct: Double; var amount, limit: Double?
                if let p = ProviderRegistry.doubleValue(b["Percent"]) { usedPct = max(0, min(100, p)) }
                else if let n = ProviderRegistry.doubleValue(b["Used"]), let of = ProviderRegistry.doubleValue(b["Quota"]) ?? ProviderRegistry.doubleValue(b["Total"]), of > 0 {
                    usedPct = max(0, min(100, (n / of) * 100)); amount = n; limit = of
                } else { continue }
                let fmt = (amount != nil && limit != nil) ? "\(ProviderRegistry.formatCompactAmount(amount!, unit: nil)) / \(ProviderRegistry.formatCompactAmount(limit!, unit: nil))" : nil
                metrics.append(.init(id: "\(config.id):\(key)", label: label, kind: (limit ?? 0) > 0 ? .countQuota : .percentWindow, usedPercent: usedPct, amount: amount, limit: limit, formattedValue: fmt, resetsAt: ProviderRegistry.parseDateAny(b["ResetTime"] ?? b["ResetTimestamp"]), level: QuotaHealthLevel.from(usedPercent: usedPct, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
            }
        } else {
            for (idx, item) in ((result["QuotaUsage"] as? [[String: Any]]) ?? []).enumerated() {
                guard let rawLvl = (item["Level"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                      let pct = ProviderRegistry.doubleValue(item["Percent"]) else { continue }
                let label: String
                switch rawLvl {
                case "session": label = "5h"
                case "weekly": label = "7d"
                case "monthly": label = "Month"
                default: continue
                }
                let c = max(0, min(100, pct))
                metrics.append(.init(id: "\(config.id):\(idx):\(label)", label: label, kind: .percentWindow, usedPercent: c, resetsAt: ProviderRegistry.parseDateAny(item["ResetTimestamp"]), level: QuotaHealthLevel.from(usedPercent: c, nearThreshold: nearThreshold, warnThreshold: warnThreshold)))
            }
        }
        guard !metrics.isEmpty else { return nil }
        return ExternalProviderSnapshot(id: "custom:\(config.id)", providerKey: "volcengine", kind: .volcengine, displayName: config.displayName.isEmpty ? "Volcengine Ark" : config.displayName, accountLabel: config.accountLabel, planName: planName, metrics: metrics, sourceName: "volcengine-ark", updatedAt: now)
    }

    private static func extractOpenAPIError(data: Data, statusCode: Int, action: String) -> String? {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let meta = root["ResponseMetadata"] as? [String: Any], let err = meta["Error"] as? [String: Any] {
            let code = (err["Code"] as? String) ?? "", msg = (err["Message"] as? String) ?? ""
            if !code.isEmpty || !msg.isEmpty { return "Volcengine \(action): \(code) \(msg)".trimmingCharacters(in: .whitespaces) }
        }
        return (200...299).contains(statusCode) ? nil : "Volcengine \(action): HTTP \(statusCode)"
    }
}

// MARK: - 2. Tencent Cloud Token Plan Enterprise Adapter (TC3-HMAC-SHA256)

public struct TencentCloudPlanQuotaAdapter: QuotaProviderAdapter {
    public static let apiHost = "tokenhub.tencentcloudapi.com"
    public static let apiVersion = "2026-03-22"
    public static let apiService = "tokenhub"
    public static let contentType = "application/json; charset=utf-8"

    public let config: CustomProviderConfig
    public let nearThreshold, warnThreshold: Double
    private let secretLookup: SecretLookup
    private let timeout: TimeInterval
    public var adapterID: String { "tencent-cloud:\(config.id)" }
    public var kind: ExtraProviderKind { .tencentCloud }

    public init(config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, timeout: TimeInterval = ProviderRegistry.externalHTTPTimeout, secretLookup: @escaping SecretLookup = { KeychainStore.read(account: $0) }) {
        self.config = config; self.nearThreshold = nearThreshold; self.warnThreshold = warnThreshold; self.timeout = timeout; self.secretLookup = secretLookup
    }

    public func hasLocalCredentials() -> Bool { config.isEnabled && CloudCrypto.dualSecrets(config, lookup: secretLookup) != nil }

    public func fetchSnapshots(now: Date = Date()) async -> [ExternalProviderSnapshot] {
        guard let (sid, skey) = CloudCrypto.dualSecrets(config, lookup: secretLookup) else { return [] }
        let region = (config.regionID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? config.regionID!.trimmingCharacters(in: .whitespacesAndNewlines) : "ap-guangzhou"
        let errSnap = { (m: String) in [HTTPQuotaClient.errorSnapshot(config: config, kind: .tencentCloud, providerKey: "tencent-cloud", defaultName: "Tencent Cloud", sourceName: "tencent-tokenhub", message: m, planName: "Token Plan Enterprise", now: now)] }
        do {
            let listData = try await callAPI(secretID: sid, secretKey: skey, region: region, action: "DescribeTokenPlanList", params: ["Offset": 0, "Limit": 100], now: now)
            let plans = Self.extractPlanItems(from: listData)
            guard !plans.isEmpty else { return errSnap("No Token Plan Enterprise found in \(region)") }
            var snaps: [ExternalProviderSnapshot] = []
            for (idx, basePlan) in plans.enumerated() {
                var merged = basePlan
                if let tid = basePlan["TeamId"] as? String, !tid.isEmpty,
                   let detail = try? await callAPI(secretID: sid, secretKey: skey, region: region, action: "DescribeTokenPlan", params: ["TeamId": tid], now: now),
                   let dp = Self.extractSinglePlan(from: detail) {
                    for (k, v) in dp { merged[k] = v }
                }
                if let s = Self.buildSnapshot(from: merged, index: idx, totalPlans: plans.count, config: config, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) { snaps.append(s) }
            }
            return snaps.isEmpty ? errSnap("Tencent Cloud returned no quota fields") : snaps
        } catch { return errSnap(error.localizedDescription) }
    }

    public static func signTC3(secretID: String, secretKey: String, service: String = apiService, host: String = apiHost, action: String, payload: Data, timestamp: Date) -> String {
        let p = CloudCrypto.utcParts(timestamp)
        let dateStamp = DateParsing.formatDayKeyASCII(year: p.y, month: p.m, day: p.d)
        let unixSec = Int64(timestamp.timeIntervalSince1970)
        let signedHeaders = "content-type;host;x-tc-action"
        let canonicalHeaders = "content-type:\(contentType)\nhost:\(host)\nx-tc-action:\(action.lowercased())\n"
        let canonicalReq = ["POST", "/", "", canonicalHeaders, signedHeaders, CloudCrypto.sha256Hex(payload)].joined(separator: "\n")
        let scope = "\(dateStamp)/\(service)/tc3_request"
        let toSign = ["TC3-HMAC-SHA256", "\(unixSec)", scope, CloudCrypto.sha256Hex(Data(canonicalReq.utf8))].joined(separator: "\n")
        let kDate = CloudCrypto.hmacSHA256(key: Data("TC3\(secretKey)".utf8), message: Data(dateStamp.utf8))
        let kSvc = CloudCrypto.hmacSHA256(key: kDate, message: Data(service.utf8))
        let kSign = CloudCrypto.hmacSHA256(key: kSvc, message: Data("tc3_request".utf8))
        return "TC3-HMAC-SHA256 Credential=\(secretID)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(CloudCrypto.hmacSHA256Hex(key: kSign, message: Data(toSign.utf8)))"
    }

    public static func extractPlanItems(from data: Data) -> [[String: Any]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resp = root["Response"] as? [String: Any],
              let set = resp["TokenPlanSet"] as? [[String: Any]] else { return [] }
        return set.filter { ($0["TeamId"] as? String)?.isEmpty == false }
    }

    public static func extractSinglePlan(from data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["Response"] as? [String: Any]
    }

    public static func buildSnapshot(from plan: [String: Any], index: Int, totalPlans: Int, config: CustomProviderConfig, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> ExternalProviderSnapshot? {
        guard let pkg = plan["PackageInfo"] as? [String: Any] else { return nil }
        let cyc = ProviderRegistry.doubleValue(pkg["CycleQuota"]) ?? 0
        let limit = cyc > 0 ? cyc : (ProviderRegistry.doubleValue(pkg["TotalQuota"]) ?? 0)
        guard limit > 0, let used = ProviderRegistry.doubleValue(pkg["TotalUsed"]) else { return nil }
        let usedPct = max(0, min(100, (used / limit) * 100))
        let unit = ((plan["ProductType"] as? String) ?? "").caseInsensitiveCompare("enterprise-auto") == .orderedSame ? "tokens" : "credits"
        var resetsAt = ProviderRegistry.parseFlexibleISO8601((plan["TokenSummary"] as? [String: Any])?["CycleEndTime"] as? String)
        if resetsAt == nil, let start = ProviderRegistry.parseFlexibleISO8601(pkg["StartTime"] as? String) {
            var step = max(1, Int(ProviderRegistry.doubleValue(pkg["CurrentCycle"]) ?? 1))
            let cal = Calendar(identifier: .gregorian)
            var end = cal.date(byAdding: .month, value: step, to: start)
            while let e = end, e <= now, step < 1200 { step += 1; end = cal.date(byAdding: .month, value: step, to: start) }
            if let exp = ProviderRegistry.parseFlexibleISO8601(pkg["ExpireTime"] as? String), let e = end, exp < e { end = exp }
            resetsAt = end
        }
        let metric = ProviderMetricLine(id: "\(config.id):tc:\(index)", label: "Month", kind: .countQuota, usedPercent: usedPct, amount: used, limit: limit, unit: unit, formattedValue: "\(ProviderRegistry.formatCompactAmount(used, unit: nil)) / \(ProviderRegistry.formatCompactAmount(limit, unit: nil)) \(unit)", resetsAt: resetsAt, level: QuotaHealthLevel.from(usedPercent: usedPct, nearThreshold: nearThreshold, warnThreshold: warnThreshold))
        var planLabel = "Token Plan Enterprise"
        if let st = (plan["Status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !st.isEmpty, st.caseInsensitiveCompare("enable") != .orderedSame { planLabel += " · \(st)" }
        let teamName = (plan["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let teamID = (plan["TeamId"] as? String) ?? "\(index)"
        return ExternalProviderSnapshot(id: totalPlans > 1 ? "custom:\(config.id):\(teamID)" : "custom:\(config.id)", providerKey: "tencent-cloud", kind: .tencentCloud, displayName: config.displayName.isEmpty ? "Tencent Cloud" : config.displayName, accountLabel: totalPlans > 1 ? ((teamName?.isEmpty == false) ? teamName : teamID) : config.accountLabel, planName: planLabel, metrics: [metric], sourceName: "tencent-tokenhub", updatedAt: now)
    }

    private func callAPI(secretID: String, secretKey: String, region: String, action: String, params: [String: Any], now: Date) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys])
        guard let url = URL(string: "https://\(Self.apiHost)/") else { throw BalanceExpressionError.evaluationError("Invalid Tencent API host") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = timeout; req.httpBody = body
        req.setValue(Self.contentType, forHTTPHeaderField: "Content-Type")
        req.setValue(action, forHTTPHeaderField: "X-TC-Action")
        req.setValue(Self.apiVersion, forHTTPHeaderField: "X-TC-Version")
        req.setValue(region, forHTTPHeaderField: "X-TC-Region")
        req.setValue("\(Int64(now.timeIntervalSince1970))", forHTTPHeaderField: "X-TC-Timestamp")
        req.setValue(Self.signTC3(secretID: secretID, secretKey: secretKey, action: action, payload: body, timestamp: now), forHTTPHeaderField: "Authorization")
        let (data, resp) = try await ProviderRegistry.externalHTTPSession.data(for: req)
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let r = root["Response"] as? [String: Any], let err = r["Error"] as? [String: Any] {
            let code = (err["Code"] as? String) ?? "", msg = (err["Message"] as? String) ?? ""
            if !code.isEmpty || !msg.isEmpty { throw BalanceExpressionError.evaluationError("Tencent Cloud \(action): \(code) \(msg)") }
        }
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw BalanceExpressionError.evaluationError("Tencent Cloud \(action): HTTP \(http.statusCode)")
        }
        return data
    }
}

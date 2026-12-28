// INPUT: AgyxAccountStore saved accounts, fresh Google OAuth tokens, and Google CloudCode internal quota endpoints.
// OUTPUT: Concurrent native multi-account Antigravity quota snapshots ([AgyxAccountQuota]) sharing canonical AntigravityQuotaCollector bucket mapping, plus zero-subprocess stat()-gated Pin Guard actor.
// POS: Direct CloudCode quota API & Pin Guard in Sources/TokenMonitorCore/Antigravity/AgyxCloudAPI.swift.

import Foundation

public enum AgyxCloudAPI {
    private static let endpointBase = "https://daily-cloudcode-pa.googleapis.com/v1internal:"

    private static let cachedAgyVersion: String = {
        guard let bin = ProcessRunner.resolveAgyBinary() else { return "1.5.27" }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["--version"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return "1.5.27" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let v = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (v.isEmpty || v.contains(" ")) ? "1.5.27" : v
    }()

    public static var userAgent: String {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "amd64"
        #endif
        return "antigravity/cli/\(cachedAgyVersion) (aidev_client; os_type=darwin; arch=\(arch); auth_method=consumer)"
    }

    private struct TierPayload: Decodable { var id: String?; var name: String? }
    private struct LoadCodeAssistPayload: Decodable { var currentTier: TierPayload?; var paidTier: TierPayload? }

    private static func callRaw(_ method: String, token: String, body: [String: Any], session: URLSession = .shared) async throws -> Data {
        guard let url = URL(string: endpointBase + method) else { throw AgyxNativeError.failed("Invalid endpoint URL for \(method)") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20.0
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            var message = String(decoding: data, as: UTF8.self)
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let msg = (obj["error"] as? [String: Any])?["message"] as? String { message = msg }
            if let r = message.range(of: ". ") { message = String(message[..<r.lowerBound]) }
            throw AgyxNativeError.failed("\(method): HTTP \(code): \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return data
    }

    /// Parses raw CloudCode `retrieveUserQuotaSummary` JSON via canonical shared Antigravity bucket mapper (Protobuf zero omission + NaN safety + first-Gemini priority).
    public static func parseCloudQuotaSummary(
        _ data: Data
    ) -> (fiveUsed: Double?, fiveReset: Date?, weekUsed: Double?, weekReset: Date?, buckets: [QuotaModelGroupBucket])? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = root["groups"] as? [[String: Any]] else { return nil }
        let m = AntigravityQuotaCollector.mapQuotaGroups(AntigravityQuotaCollector.extractBucketInputs(from: groups))
        return (m.fiveUsed, m.fiveReset, m.weekUsed, m.weekReset, m.buckets)
    }

    public static func fetchAccountQuota(
        account: AgyxSavedAccount, indexNumber: Int, isCurrent: Bool,
        store: AgyxAccountStore = .live, oauthClient: AgyxOAuthClient = .live, session: URLSession = .shared
    ) async -> AgyxAccountQuota {
        let key = account.alias ?? String(indexNumber)
        let token: AgyxOAuthToken
        do { token = try await oauthClient.freshToken(for: account.email, store: store) }
        catch {
            return AgyxAccountQuota(
                accountKey: key, indexNumber: indexNumber, email: account.email, alias: account.alias,
                isCurrent: isCurrent, fiveHourUsedPercent: nil, fiveHourResetsAt: nil,
                weeklyUsedPercent: nil, weeklyResetsAt: nil, errorMessage: error.localizedDescription
            )
        }

        async let tierTask: LoadCodeAssistPayload? = {
            guard let d = try? await callRaw("loadCodeAssist", token: token.accessToken, body: ["metadata": ["ideType": "ANTIGRAVITY"]], session: session) else { return nil }
            return try? JSONDecoder().decode(LoadCodeAssistPayload.self, from: d)
        }()

        var mapped: (fiveUsed: Double?, fiveReset: Date?, weekUsed: Double?, weekReset: Date?, buckets: [QuotaModelGroupBucket]) = (nil, nil, nil, nil, [])
        var errMsg: String?
        do {
            let summaryData = try await callRaw("retrieveUserQuotaSummary", token: token.accessToken, body: ["project": "aicode-consumers"], session: session)
            mapped = parseCloudQuotaSummary(summaryData) ?? (nil, nil, nil, nil, [])
        } catch {
            errMsg = error.localizedDescription
        }

        let tierResp = await tierTask
        return AgyxAccountQuota(
            accountKey: key, indexNumber: indexNumber, email: account.email, alias: account.alias,
            isCurrent: isCurrent, planName: tierResp?.paidTier?.name ?? tierResp?.currentTier?.name,
            fiveHourUsedPercent: mapped.fiveUsed, fiveHourResetsAt: mapped.fiveReset,
            weeklyUsedPercent: mapped.weekUsed, weeklyResetsAt: mapped.weekReset,
            buckets: mapped.buckets, errorMessage: errMsg
        )
    }

    public static func fetchAllAccounts(
        store: AgyxAccountStore = .live, oauthClient: AgyxOAuthClient = .live, session: URLSession = .shared
    ) async -> [AgyxAccountQuota] {
        guard let accounts = try? store.accounts(), !accounts.isEmpty else { return [] }
        let activeEmail = (await store.slotEmail())?.lowercased()
        return await withTaskGroup(of: (Int, AgyxAccountQuota).self) { group in
            for (idx, account) in accounts.enumerated() {
                let isCurrent = activeEmail.map { account.email.lowercased() == $0 } ?? false
                group.addTask {
                    (idx, await fetchAccountQuota(account: account, indexNumber: idx + 1, isCurrent: isCurrent, store: store, oauthClient: oauthClient, session: session))
                }
            }
            var ordered = [AgyxAccountQuota?](repeating: nil, count: accounts.count)
            for await (idx, q) in group { ordered[idx] = q }
            return ordered.compactMap { $0 }
        }
    }
}

public actor AgyxPinGuard {
    public struct TickOutcome: Equatable, Sendable {
        public let changed: Bool
        public let importedEmail: String?
        public let restoredPinnedEmail: String?
        public let followedNewSignInEmail: String?
    }

    private let store: AgyxAccountStore
    private let oauthClient: AgyxOAuthClient
    private let keychainFilePath: String?
    private var lastFileFingerprint: KeychainFileFingerprint?
    private var lastSlotStamp: KeychainItemStamps?
    private var initialized = false

    public init(store: AgyxAccountStore = .live, oauthClient: AgyxOAuthClient = .live, keychainFilePath: String? = nil) {
        self.store = store; self.oauthClient = oauthClient; self.keychainFilePath = keychainFilePath
    }

    public func syncBaseline() async {
        lastFileFingerprint = SecurityCLIKeychainBackend.loginKeychainFingerprint(path: keychainFilePath)
        lastSlotStamp = await store.slotStamps()
        initialized = true
    }

    public func checkOnce(keepPinned: Bool = true, forceInspect: Bool = false) async -> TickOutcome {
        let unchanged = TickOutcome(changed: false, importedEmail: nil, restoredPinnedEmail: nil, followedNewSignInEmail: nil)
        if !initialized {
            await syncBaseline()
            if !forceInspect { return unchanged }
        }
        let currentFP = SecurityCLIKeychainBackend.loginKeychainFingerprint(path: keychainFilePath)
        if !forceInspect, currentFP != nil, currentFP == lastFileFingerprint { return unchanged }
        lastFileFingerprint = currentFP

        let stamp = await store.slotStamps()
        if !forceInspect, stamp == lastSlotStamp { return unchanged }
        let isNewSignIn = stamp?.created != nil && lastSlotStamp?.created != nil && stamp?.created != lastSlotStamp?.created
        lastSlotStamp = stamp

        guard let slotEmail = await store.slotEmail(), !slotEmail.isEmpty else { return unchanged }
        var accounts = (try? store.accounts()) ?? []
        var importedEmail: String?
        if !accounts.contains(where: { $0.email.caseInsensitiveCompare(slotEmail) == .orderedSame }) {
            if (try? await store.importFromSlot(alias: nil)) != nil {
                importedEmail = slotEmail
                accounts = (try? store.accounts()) ?? accounts
            }
            if isNewSignIn {
                try? store.setPinned(slotEmail)
                return TickOutcome(changed: true, importedEmail: importedEmail, restoredPinnedEmail: nil, followedNewSignInEmail: slotEmail)
            }
        }
        if keepPinned, let pinned = store.pinned(), pinned.caseInsensitiveCompare(slotEmail) != .orderedSame {
            if isNewSignIn {
                try? store.setPinned(slotEmail)
                return TickOutcome(changed: true, importedEmail: importedEmail, restoredPinnedEmail: nil, followedNewSignInEmail: slotEmail)
            }
            if accounts.contains(where: { $0.email.caseInsensitiveCompare(pinned) == .orderedSame }) {
                try? await store.switchTo(email: pinned, oauthClient: oauthClient)
                await syncBaseline()
                return TickOutcome(changed: true, importedEmail: importedEmail, restoredPinnedEmail: pinned, followedNewSignInEmail: nil)
            }
        }
        return TickOutcome(changed: importedEmail != nil, importedEmail: importedEmail, restoredPinnedEmail: nil, followedNewSignInEmail: nil)
    }
}

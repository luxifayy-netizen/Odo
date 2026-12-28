// INPUT: ~/.config/agyx/accounts.json, ~/.config/agyx/pin, Keychain service "agyx" & agy slot "gemini"/"antigravity".
// OUTPUT: Wire-compatible native Swift Antigravity multi-account store supporting list, find (empty-selector safe), upsert, alias, remove, import, and switch.
// POS: Account persistence & credential slot coordinator in Sources/TokenMonitorCore/Antigravity/AgyxAccountStore.swift.

import Foundation
import Security

public enum AgyxRFC3339 {
    public static func parse(_ raw: String) -> Date? { DateParsing.parseISO(raw) }
    public static func format(_ date: Date) -> String { DateParsing.formatISO(date) }
}

public struct AgyxOAuthToken: Codable, Equatable, Sendable {
    public var accessToken: String
    public var tokenType: String?
    public var refreshToken: String?
    public var expiry: Date?
    public var expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", tokenType = "token_type", refreshToken = "refresh_token", expiry, expiresIn = "expires_in"
    }

    public init(accessToken: String, tokenType: String?, refreshToken: String?, expiry: Date?) {
        self.accessToken = accessToken; self.tokenType = tokenType; self.refreshToken = refreshToken
        self.expiry = expiry; self.expiresIn = expiry.map { max(0, Int($0.timeIntervalSinceNow)) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try c.decodeIfPresent(String.self, forKey: .accessToken) ?? ""
        tokenType = try c.decodeIfPresent(String.self, forKey: .tokenType)
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken)
        expiresIn = try c.decodeIfPresent(Int.self, forKey: .expiresIn)
        expiry = try c.decodeIfPresent(String.self, forKey: .expiry).flatMap(DateParsing.parseISO)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(accessToken, forKey: .accessToken)
        try c.encodeIfPresent(tokenType, forKey: .tokenType)
        try c.encodeIfPresent(refreshToken, forKey: .refreshToken)
        try c.encodeIfPresent(expiry.map(DateParsing.formatISO), forKey: .expiry)
        try c.encodeIfPresent(expiresIn, forKey: .expiresIn)
    }

    public var isFresh: Bool {
        guard !accessToken.isEmpty, let expiry else { return false }
        return expiry.timeIntervalSinceNow > 600
    }
}

public struct AgyCredentialSlot: Codable, Equatable, Sendable {
    public var token: AgyxOAuthToken
    public var authMethod: String?
    public var idTokenEmail: String?
    public var writerID: String?

    enum CodingKeys: String, CodingKey {
        case token, authMethod = "auth_method", idTokenEmail = "id_token_email", writerID = "writer_id"
    }

    public init(token: AgyxOAuthToken, authMethod: String?, idTokenEmail: String?, writerID: String?) {
        self.token = token; self.authMethod = authMethod; self.idTokenEmail = idTokenEmail; self.writerID = writerID
    }
}

public struct AgyxSavedAccount: Codable, Equatable, Hashable, Sendable {
    public var email: String
    public var alias: String?
    public var added: String?

    public init(email: String, alias: String? = nil, added: String? = nil) {
        self.email = email; self.alias = alias; self.added = added
    }

    public var label: String {
        if let alias, !alias.isEmpty { return alias }
        return email.split(separator: "@").first.map(String.init) ?? email
    }
}

public struct AgyxAccountStore: Sendable {
    public static let agyService = "gemini"
    public static let agyAccount = "antigravity"
    public static let storeService = "agyx"

    public let configDir: URL
    public let keychain: any AgyxKeychainBackend

    public static var defaultConfigDir: URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg).appendingPathComponent("agyx", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/agyx", isDirectory: true)
    }

    public static let live = AgyxAccountStore(configDir: defaultConfigDir, keychain: SecurityCLIKeychainBackend.shared)

    public init(configDir: URL = defaultConfigDir, keychain: any AgyxKeychainBackend = SecurityCLIKeychainBackend.shared) {
        self.configDir = configDir; self.keychain = keychain
    }

    public var indexURL: URL { configDir.appendingPathComponent("accounts.json") }
    public var pinURL: URL { configDir.appendingPathComponent("pin") }

    public func accounts() throws -> [AgyxSavedAccount] {
        do {
            return try JSONDecoder().decode([AgyxSavedAccount].self, from: try Data(contentsOf: indexURL))
        } catch let err as CocoaError where err.code == .fileReadNoSuchFile {
            return []
        } catch {
            throw AgyxNativeError.failed("Cannot read \(indexURL.path): \(error.localizedDescription)")
        }
    }

    public func save(_ accounts: [AgyxSavedAccount]) throws {
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        var data = try enc.encode(accounts)
        data.append(0x0A)
        try data.write(to: indexURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: indexURL.path)
    }

    public func find(_ selector: String, in accounts: [AgyxSavedAccount], currentEmail: String? = nil) throws -> Int {
        guard !accounts.isEmpty else { throw AgyxNativeError.notFound("No saved Antigravity accounts yet") }
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgyxNativeError.notFound("Empty account selector") }

        if let n = Int(trimmed) {
            guard n >= 1 && n <= accounts.count else { throw AgyxNativeError.notFound("No account #\(n) (have \(accounts.count))") }
            return n - 1
        }
        let lowered = trimmed.lowercased()
        if let idx = accounts.firstIndex(where: { $0.email.lowercased() == lowered || $0.alias?.lowercased() == lowered }) { return idx }
        if lowered == "next" || lowered == "other" {
            let cur = currentEmail?.lowercased()
            let idx = accounts.firstIndex { $0.email.lowercased() == cur } ?? -1
            return (idx + 1) % accounts.count
        }
        let hits = accounts.indices.filter {
            accounts[$0].email.lowercased().hasPrefix(lowered) || (accounts[$0].alias?.lowercased().hasPrefix(lowered) ?? false)
        }
        if hits.count > 1 { throw AgyxNativeError.failed("\"\(selector)\" matches more than one account") }
        guard let only = hits.first else { throw AgyxNativeError.notFound("No account matches \"\(selector)\"") }
        return only
    }

    public func resolveAccount(_ selector: String) async throws -> AgyxSavedAccount {
        let accs = try accounts()
        return accs[try find(selector, in: accs, currentEmail: await slotEmail())]
    }

    public func upsert(email: String, alias: String? = nil) throws {
        var accs = try accounts()
        let clean = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalAlias = (clean?.isEmpty == true) ? nil : clean
        if let idx = accs.firstIndex(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame }) {
            if let finalAlias { accs[idx].alias = finalAlias }
        } else {
            accs.append(AgyxSavedAccount(email: email, alias: finalAlias, added: DateParsing.formatISO(Date())))
        }
        try save(accs)
    }

    public func setAlias(_ alias: String?, for email: String) throws {
        var accs = try accounts()
        let trimmed = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty,
           let conflict = accs.first(where: { $0.alias?.lowercased() == trimmed.lowercased() && $0.email.caseInsensitiveCompare(email) != .orderedSame }) {
            throw AgyxNativeError.failed("Alias \"\(trimmed)\" is already used by \(conflict.email)")
        }
        guard let idx = accs.firstIndex(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame }) else {
            throw AgyxNativeError.notFound("Account \(email) not found")
        }
        accs[idx].alias = (trimmed?.isEmpty ?? true) ? nil : trimmed
        try save(accs)
    }

    public func remove(email: String) async throws {
        try await keychain.delete(service: Self.storeService, account: email)
        try save(try accounts().filter { $0.email.caseInsensitiveCompare(email) != .orderedSame })
        if pinned()?.caseInsensitiveCompare(email) == .orderedSame { try? FileManager.default.removeItem(at: pinURL) }
    }

    public func pinned() -> String? {
        let t = (try? String(contentsOf: pinURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty == false) ? t : nil
    }

    public func setPinned(_ email: String) throws {
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data((email + "\n").utf8).write(to: pinURL, options: .atomic)
    }

    public func token(for email: String) async throws -> AgyxOAuthToken {
        do {
            return try JSONDecoder().decode(AgyxOAuthToken.self, from: Data(try await keychain.get(service: Self.storeService, account: email).utf8))
        } catch AgyxNativeError.notFound {
            throw AgyxNativeError.notFound("No saved sign-in for \(email). Add the account again.")
        }
    }

    public func saveToken(_ token: AgyxOAuthToken, for email: String) async throws {
        try await keychain.set(service: Self.storeService, account: email, value: String(decoding: try JSONEncoder().encode(token), as: UTF8.self))
    }

    public func readSlot() async throws -> AgyCredentialSlot {
        let raw = try await keychain.get(service: Self.agyService, account: Self.agyAccount)
        do { return try JSONDecoder().decode(AgyCredentialSlot.self, from: Data(raw.utf8)) }
        catch { throw AgyxNativeError.failed("Unexpected format in agy keychain slot: \(error.localizedDescription)") }
    }

    public func slotEmail() async -> String? { (try? await readSlot())?.idTokenEmail }
    public func slotStamps() async -> KeychainItemStamps? { await keychain.stamps(service: Self.agyService, account: Self.agyAccount) }

    public func writeSlot(email: String, token: AgyxOAuthToken) async throws {
        let slot = AgyCredentialSlot(token: token, authMethod: "consumer", idTokenEmail: email, writerID: OAuthPKCE.randomURLSafeString(byteCount: 32))
        try await keychain.set(service: Self.agyService, account: Self.agyAccount, value: String(decoding: try JSONEncoder().encode(slot), as: UTF8.self))
    }

    @discardableResult
    public func importFromSlot(alias: String? = nil) async throws -> String {
        let slot = try await readSlot()
        guard let email = slot.idTokenEmail, !email.isEmpty, slot.token.refreshToken?.isEmpty == false else {
            throw AgyxNativeError.failed("agy's keychain slot has no refresh token or email")
        }
        if let method = slot.authMethod, !method.isEmpty, method != "consumer" {
            throw AgyxNativeError.failed("agy uses auth method \"\(method)\"; only personal Google accounts are supported")
        }
        try await saveToken(slot.token, for: email)
        try upsert(email: email, alias: alias)
        return email
    }

    public func switchTo(email: String, oauthClient: AgyxOAuthClient = .live) async throws {
        let fresh = try await oauthClient.freshToken(for: email, store: self)
        try await writeSlot(email: email, token: fresh)
        try setPinned(email)
    }

    public static func base64URL(_ data: Data) -> String { OAuthPKCE.base64URL(data) }
}

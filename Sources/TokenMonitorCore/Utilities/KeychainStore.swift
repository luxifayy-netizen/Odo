// INPUT: Keychain account identifier, optional custom service name, and secret string values for external provider API keys.
// OUTPUT: Secure macOS Security.framework Keychain storage (com.odo.app.providerKey) with in-memory NSLock read cache so periodic refreshes never re-prompt ad-hoc builds.
// POS: Secret storage utility in Sources/TokenMonitorCore/Utilities/KeychainStore.swift.

import Foundation
import Security

public typealias SecretLookup = @Sendable (String) -> String?

public enum KeychainStoreError: Error, Equatable, Sendable {
    case invalidUTF8, osStatus(OSStatus)
}

public enum KeychainStore {
    public static let defaultService = "com.odo.app.providerKey"

    private struct CacheKey: Hashable { let service, account: String }
    private enum CachedSecret { case value(String), missing }

    private static let cacheLock = NSLock()
    private static var memoryCache: [CacheKey: CachedSecret] = [:]

    public static func clearCache() { cacheLock.lock(); memoryCache.removeAll(); cacheLock.unlock() }

    private static func baseQuery(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public static func saveThrowing(account: String, secret: String, service: String = defaultService) throws {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { _ = delete(account: account, service: service); return }
        guard let data = trimmed.data(using: .utf8) else { throw KeychainStoreError.invalidUTF8 }

        let base = baseQuery(service, account)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let st = SecItemAdd(add as CFDictionary, nil)
        if st == errSecSuccess { setCached(.value(trimmed), service, account); return }
        if st == errSecDuplicateItem {
            let upd = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock] as CFDictionary)
            guard upd == errSecSuccess else { throw KeychainStoreError.osStatus(upd) }
            setCached(.value(trimmed), service, account); return
        }
        throw KeychainStoreError.osStatus(st)
    }

    @discardableResult
    public static func save(account: String, secret: String, service: String = defaultService) -> Bool {
        (try? saveThrowing(account: account, secret: secret, service: service)) != nil
    }

    public static func read(account: String, service: String = defaultService) -> String? {
        if let c = getCached(service, account) { if case .value(let s) = c { return s }; return nil }
        var q = baseQuery(service, account)
        q[kSecReturnData as String] = kCFBooleanTrue as Any
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let st = SecItemCopyMatching(q as CFDictionary, &result)
        guard st == errSecSuccess, let data = result as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else {
            if st == errSecItemNotFound { setCached(.missing, service, account) }
            return nil
        }
        setCached(.value(s), service, account)
        return s
    }

    public static func hasSecret(account: String, service: String = defaultService) -> Bool {
        if let c = getCached(service, account) { if case .value = c { return true }; return false }
        var q = baseQuery(service, account); q[kSecMatchLimit as String] = kSecMatchLimitOne
        let st = SecItemCopyMatching(q as CFDictionary, nil)
        if st == errSecItemNotFound { setCached(.missing, service, account) }
        return st == errSecSuccess
    }

    @discardableResult
    public static func delete(account: String, service: String = defaultService) -> Bool {
        let st = SecItemDelete(baseQuery(service, account) as CFDictionary)
        let ok = st == errSecSuccess || st == errSecItemNotFound
        if ok { setCached(.missing, service, account) }
        return ok
    }

    private static func getCached(_ s: String, _ a: String) -> CachedSecret? {
        cacheLock.lock(); defer { cacheLock.unlock() }; return memoryCache[CacheKey(service: s, account: a)]
    }

    private static func setCached(_ v: CachedSecret, _ s: String, _ a: String) {
        cacheLock.lock(); memoryCache[CacheKey(service: s, account: a)] = v; cacheLock.unlock()
    }
}

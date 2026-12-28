// INPUT: Local `agy` binary path, cached OAuth client metadata in Keychain, refresh tokens, and loopback PKCE callback.
// OUTPUT: Fresh Google OAuth access tokens (auto-refreshed and persisted) plus native browser PKCE sign-in for adding Antigravity accounts without `agyx`.
// POS: Google OAuth & PKCE browser sign-in service in Sources/TokenMonitorCore/Antigravity/AgyxOAuthClient.swift.

import Foundation

public struct AgyxOAuthClient: Sendable {
    public static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    public static let authURL = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let clientCacheAccount = "__client__"
    public static let scopes = [
        "openid", "email", "profile",
        "https://www.googleapis.com/auth/cloud-platform",
        "https://www.googleapis.com/auth/aicode",
        "https://www.googleapis.com/auth/cclog",
        "https://www.googleapis.com/auth/experimentsandconfigs",
    ]

    public struct DiscoveredClient: Codable, Equatable, Sendable {
        public var clientID, clientSecret: String
        public var binSize, binMtime: Int64
        enum CodingKeys: String, CodingKey {
            case clientID = "client_id", clientSecret = "client_secret", binSize = "bin_size", binMtime = "bin_mtime"
        }
        public init(clientID: String, clientSecret: String, binSize: Int64, binMtime: Int64) {
            self.clientID = clientID; self.clientSecret = clientSecret; self.binSize = binSize; self.binMtime = binMtime
        }
    }

    public static let live = AgyxOAuthClient()
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func discoverClient(store: AgyxAccountStore = .live) async throws -> DiscoveredClient {
        let cached: DiscoveredClient? = (try? await store.keychain.get(service: AgyxAccountStore.storeService, account: Self.clientCacheAccount))
            .flatMap { try? JSONDecoder().decode(DiscoveredClient.self, from: Data($0.utf8)) }
        guard let agyPath = ProcessRunner.resolveAgyBinary() else {
            if let cached, !cached.clientID.isEmpty { return cached }
            throw AgyxNativeError.notFound("agy binary not found in PATH or ~/.local/bin")
        }
        let binURL = URL(fileURLWithPath: agyPath).resolvingSymlinksInPath()
        let attrs = try FileManager.default.attributesOfItem(atPath: binURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = Int64((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        if let cached, cached.binSize == size, cached.binMtime == mtime, !cached.clientID.isEmpty { return cached }

        let (clientID, candidates) = try Self.scanBinaryForOAuthClient(binURL)
        for secret in candidates where try await verifyClientPair(id: clientID, secret: secret) {
            let discovered = DiscoveredClient(clientID: clientID, clientSecret: secret, binSize: size, binMtime: mtime)
            if let encoded = try? JSONEncoder().encode(discovered) {
                try? await store.keychain.set(service: AgyxAccountStore.storeService, account: Self.clientCacheAccount, value: String(decoding: encoded, as: UTF8.self))
            }
            return discovered
        }
        throw AgyxNativeError.failed("Could not pair OAuth client secret from local agy binary")
    }

    public static func scanBinaryForOAuthClient(_ url: URL) throws -> (String, [String]) {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let idSuffix = Array(".apps.googleusercontent.com".utf8)
        var clientID: String?
        var secrets: [String] = []
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self); let count = bytes.count
            func isLowerAlnum(_ c: UInt8) -> Bool { (c >= 97 && c <= 122) || (c >= 48 && c <= 57) }
            func isSecretChar(_ c: UInt8) -> Bool { isLowerAlnum(c) || (c >= 65 && c <= 90) || c == 45 || c == 95 }
            func find(_ needle: [UInt8], from: Int) -> Int? {
                guard from < count, let base = raw.baseAddress else { return nil }
                return needle.withUnsafeBytes { nb in memmem(base + from, count - from, nb.baseAddress, needle.count).map { base.distance(to: UnsafeRawPointer($0)) } }
            }
            var at = 0; let projNeedle = Array("1071006060".utf8)
            while clientID == nil, let i = find(projNeedle, from: at) {
                at = i + 1; var j = i + projNeedle.count
                while j < count, bytes[j] >= 48, bytes[j] <= 57 { j += 1 }
                guard j < count, bytes[j] == 45 else { continue }
                let k = j + 1
                guard k + 32 + idSuffix.count <= count, (k..<(k + 32)).allSatisfy({ isLowerAlnum(bytes[$0]) }),
                      Array(bytes[(k + 32)..<(k + 32 + idSuffix.count)]) == idSuffix else { continue }
                clientID = String(decoding: bytes[i..<(k + 32 + idSuffix.count)], as: UTF8.self)
            }
            at = 0; let secNeedle = Array("GOCSPX-".utf8)
            while let i = find(secNeedle, from: at) {
                at = i + 1; let s = i + secNeedle.count
                guard s + 28 <= count, (s..<(s + 28)).allSatisfy({ isSecretChar(bytes[$0]) }) else { continue }
                let v = String(decoding: bytes[i..<(s + 28)], as: UTF8.self)
                if !secrets.contains(v) { secrets.append(v) }
            }
        }
        guard let clientID else { throw AgyxNativeError.failed("Could not find agy's OAuth client ID in binary") }
        return (clientID, secrets.sorted())
    }

    private func verifyClientPair(id: String, secret: String) async throws -> Bool {
        let (data, _) = try await postForm(Self.tokenURL, form: ["grant_type": "refresh_token", "refresh_token": "1//tokenbar-probe", "client_id": id, "client_secret": secret])
        return ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String) == "invalid_grant"
    }

    private func postForm(_ url: URL, form: [String: String]) async throws -> (Data, Int) {
        var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 20
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        req.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }.joined(separator: "&").utf8)
        let (data, resp) = try await session.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private struct TokenExchangeResponse: Decodable {
        var access_token: String
        var token_type, refresh_token, id_token: String?
        var expires_in: Int?
    }

    public func freshToken(for email: String, store: AgyxAccountStore = .live) async throws -> AgyxOAuthToken {
        let existing = try await store.token(for: email)
        if existing.isFresh { return existing }
        guard let rt = existing.refreshToken, !rt.isEmpty else { throw AgyxNativeError.failed("\(email): no refresh token saved") }
        let client = try await discoverClient(store: store)
        let (data, status) = try await postForm(Self.tokenURL, form: ["grant_type": "refresh_token", "refresh_token": rt, "client_id": client.clientID, "client_secret": client.clientSecret])
        guard status == 200, let decoded = try? JSONDecoder().decode(TokenExchangeResponse.self, from: data) else {
            if ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String) == "invalid_grant" {
                throw AgyxNativeError.failed("\(email): sign-in expired or revoked; add the account again")
            }
            throw AgyxNativeError.failed("\(email): token refresh failed (HTTP \(status))")
        }
        let updated = AgyxOAuthToken(accessToken: decoded.access_token, tokenType: decoded.token_type ?? "Bearer", refreshToken: decoded.refresh_token ?? rt, expiry: Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 3600)))
        try? await store.saveToken(updated, for: email)
        return updated
    }

    public func signIn(hint: String? = nil, store: AgyxAccountStore = .live, openURL: @Sendable (URL) -> Void) async throws -> (email: String, token: AgyxOAuthToken) {
        let client = try await discoverClient(store: store)
        let server = try await OAuthLoopbackServer.start()
        defer { server.stop() }
        let redirectURI = "http://127.0.0.1:\(server.port)/callback"
        let verifier = OAuthPKCE.randomURLSafeString(byteCount: 32)
        let state = OAuthPKCE.randomURLSafeString(byteCount: 16)
        var comps = URLComponents(string: Self.authURL)!
        comps.queryItems = [
            .init(name: "client_id", value: client.clientID), .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scopes.joined(separator: " ")),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent select_account"),
            .init(name: "state", value: state), .init(name: "code_challenge", value: OAuthPKCE.challengeS256(for: verifier)),
            .init(name: "code_challenge_method", value: "S256")
        ] + (hint.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "login_hint", value: $0)] } ?? [])
        openURL(comps.url!)

        let params = try await server.waitForCallback(timeout: 300)
        guard params["state"] == state else { throw AgyxNativeError.failed("Sign-in state mismatch") }
        if let err = params["error"], !err.isEmpty { throw AgyxNativeError.failed("Authorization failed: \(err)") }
        guard let code = params["code"], !code.isEmpty else { throw AgyxNativeError.failed("Missing authorization code in callback") }

        let (data, status) = try await postForm(Self.tokenURL, form: ["grant_type": "authorization_code", "code": code, "redirect_uri": redirectURI, "client_id": client.clientID, "client_secret": client.clientSecret, "code_verifier": verifier])
        guard status == 200, let decoded = try? JSONDecoder().decode(TokenExchangeResponse.self, from: data) else {
            throw AgyxNativeError.failed("Code exchange failed (HTTP \(status)): \(String(decoding: data.prefix(240), as: UTF8.self))")
        }
        guard let rt = decoded.refresh_token, !rt.isEmpty else { throw AgyxNativeError.failed("Google did not return a refresh token") }
        guard let email = decoded.id_token.flatMap(Self.emailFromIDToken), !email.isEmpty else { throw AgyxNativeError.failed("Could not extract email from Google ID token") }
        return (email, AgyxOAuthToken(accessToken: decoded.access_token, tokenType: decoded.token_type ?? "Bearer", refreshToken: rt, expiry: Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 3600))))
    }

    public static func emailFromIDToken(_ jwt: String) -> String? { OAuthPKCE.decodeJWTPayload(jwt)?["email"] as? String }
}

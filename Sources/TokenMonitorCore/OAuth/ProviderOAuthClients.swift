// INPUT: OAuthLoopbackServer, OAuthPKCE, OAuthTokenBundle, and ProviderRegistry.externalHTTPSession.
// OUTPUT: Native Swift OAuth clients for GitHub Copilot (Device Flow), OpenRouter (PKCE), ChatGPT/Codex (PKCE + refresh), and Claude (PKCE + code#state + refresh).
// POS: Provider direct OAuth sign-in clients in Sources/TokenMonitorCore/OAuth/ProviderOAuthClients.swift.

import Foundation

private enum OAuthHTTP {
    static func postJSON(_ url: URL, body: [String: String], headers: [String: String] = [:], session: URLSession) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static let formAllowed: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()

    static func encodeForm(_ form: [String: String]) -> String {
        form.keys.sorted().map { k in
            let v = form[k] ?? ""
            let ek = k.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    static func postForm(_ url: URL, form: [String: String], session: URLSession) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 15
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = Data(encodeForm(form).utf8)
        let (data, resp) = try await session.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

// MARK: - 1. GitHub Copilot Device Flow OAuth Client

public struct GitHubDeviceCodePrompt: Equatable, Sendable {
    public let host, deviceCode, userCode, verificationURI: String
    public let expiresIn, interval: Int
}

public struct GitHubCopilotOAuthResult: Equatable, Sendable {
    public let accessToken: String
    public let username: String?
    public let host: String
}

public enum GitHubCopilotOAuthClient {
    public static let clientID = "Iv1.b507a08c87ecfe98"

    public static func normalizeHost(_ raw: String?) -> String {
        let t = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return t.isEmpty ? "github.com" : t
    }

    public static func requestDeviceCode(host rawHost: String = "github.com", session: URLSession = ProviderRegistry.externalHTTPSession) async throws -> GitHubDeviceCodePrompt {
        let host = normalizeHost(rawHost)
        guard let url = URL(string: "https://\(host)/login/device/code") else { throw ProviderOAuthError.failed("Invalid GitHub host: \(host)") }
        let (data, status) = try await OAuthHTTP.postJSON(url, body: ["client_id": clientID, "scope": "read:user"], headers: ["User-Agent": "Odo/1.0"], session: session)
        guard (200...299).contains(status) else {
            throw ProviderOAuthError.failed("GitHub device code request failed (HTTP \(status)): \(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dc = json["device_code"] as? String, !dc.isEmpty,
              let uc = json["user_code"] as? String, !uc.isEmpty,
              let uri = json["verification_uri"] as? String, !uri.isEmpty else {
            throw ProviderOAuthError.invalidResponse("Missing device_code or user_code from GitHub")
        }
        return GitHubDeviceCodePrompt(host: host, deviceCode: dc, userCode: uc, verificationURI: uri, expiresIn: (json["expires_in"] as? Int) ?? 900, interval: max(5, (json["interval"] as? Int) ?? 5))
    }

    public static func pollForAccessToken(prompt: GitHubDeviceCodePrompt, session: URLSession = ProviderRegistry.externalHTTPSession) async throws -> GitHubCopilotOAuthResult {
        guard let url = URL(string: "https://\(prompt.host)/login/oauth/access_token") else { throw ProviderOAuthError.failed("Invalid GitHub host: \(prompt.host)") }
        let deadline = Date().addingTimeInterval(TimeInterval(max(60, prompt.expiresIn)))
        var interval = TimeInterval(max(5, prompt.interval))
        while Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            try Task.checkCancellation()
            let (data, _) = try await OAuthHTTP.postJSON(url, body: ["client_id": clientID, "device_code": prompt.deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"], headers: ["User-Agent": "Odo/1.0"], session: session)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let token = json["access_token"] as? String, !token.isEmpty {
                return GitHubCopilotOAuthResult(accessToken: token, username: await fetchUsername(token: token, host: prompt.host, session: session), host: prompt.host)
            }
            if let err = json["error"] as? String {
                switch err {
                case "authorization_pending": continue
                case "slow_down": interval += 5; continue
                case "expired_token": throw ProviderOAuthError.expired
                case "access_denied": throw ProviderOAuthError.accessDenied("GitHub sign-in was cancelled by the user.")
                default: throw ProviderOAuthError.failed((json["error_description"] as? String) ?? err)
                }
            }
        }
        throw ProviderOAuthError.expired
    }

    private static func fetchUsername(token: String, host: String, session: URLSession) async -> String? {
        let base = host == "github.com" ? "https://api.github.com" : "https://api.\(host)"
        guard let url = URL(string: "\(base)/user") else { return nil }
        var req = URLRequest(url: url); req.timeoutInterval = 8
        req.setValue("token \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept"); req.setValue("Odo/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let login = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["login"] as? String, !login.isEmpty else { return nil }
        return login
    }
}

// MARK: - 2. OpenRouter Official PKCE Browser OAuth Client

public enum OpenRouterOAuthClient {
    public static func signIn(session: URLSession = ProviderRegistry.externalHTTPSession, openURL: @Sendable (URL) -> Void) async throws -> String {
        let verifier = OAuthPKCE.randomURLSafeString(byteCount: 32)
        let server = try await OAuthLoopbackServer.start(host: "127.0.0.1", preferredPort: nil, callbackPath: "/callback")
        defer { server.stop() }
        var comps = URLComponents(string: "https://openrouter.ai/auth")!
        comps.queryItems = [
            .init(name: "callback_url", value: "http://127.0.0.1:\(server.port)/callback"),
            .init(name: "code_challenge", value: OAuthPKCE.challengeS256(for: verifier)),
            .init(name: "code_challenge_method", value: "S256")
        ]
        guard let authURL = comps.url else { throw ProviderOAuthError.failed("Failed to build OpenRouter authorization URL") }
        openURL(authURL)

        let params = try await server.waitForCallback(timeout: 300)
        if let err = params["error"], !err.isEmpty { throw ProviderOAuthError.accessDenied(err) }
        guard let code = params["code"], !code.isEmpty else { throw ProviderOAuthError.invalidResponse("Missing authorization code in OpenRouter callback") }

        let (data, status) = try await OAuthHTTP.postJSON(URL(string: "https://openrouter.ai/api/v1/auth/keys")!, body: ["code": code, "code_verifier": verifier, "code_challenge_method": "S256"], session: session)
        guard (200...299).contains(status) else { throw ProviderOAuthError.failed("OpenRouter key exchange failed (HTTP \(status)): \(String(decoding: data.prefix(200), as: UTF8.self))") }
        guard let apiKey = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["key"] as? String, !apiKey.isEmpty else {
            throw ProviderOAuthError.invalidResponse("OpenRouter did not return an API key")
        }
        return apiKey
    }
}

// MARK: - 3. ChatGPT / Codex PKCE Browser OAuth Client

public enum CodexOAuthClient {
    public static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    public static let authorizeURL = "https://auth.openai.com/oauth/authorize"
    public static let tokenURL = URL(string: "https://auth.openai.com/oauth/token")!
    public static let loopbackPort: UInt16 = 1455
    public static let callbackPath = "/auth/callback"
    public static let redirectURI = "http://localhost:1455/auth/callback"

    public static func signIn(session: URLSession = ProviderRegistry.externalHTTPSession, openURL: @Sendable (URL) -> Void) async throws -> OAuthTokenBundle {
        let verifier = OAuthPKCE.randomURLSafeString(byteCount: 32)
        let state = OAuthPKCE.randomURLSafeString(byteCount: 16)
        let server = try await OAuthLoopbackServer.start(host: "127.0.0.1", preferredPort: loopbackPort, callbackPath: callbackPath)
        defer { server.stop() }
        var comps = URLComponents(string: authorizeURL)!
        comps.queryItems = [
            .init(name: "response_type", value: "code"), .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI), .init(name: "scope", value: "openid profile email offline_access"),
            .init(name: "code_challenge", value: OAuthPKCE.challengeS256(for: verifier)), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "id_token_add_organizations", value: "true"), .init(name: "codex_cli_simplified_flow", value: "true"),
            .init(name: "state", value: state)
        ]
        guard let authURL = comps.url else { throw ProviderOAuthError.failed("Failed to build OpenAI authorization URL") }
        openURL(authURL)

        let params = try await server.waitForCallback(timeout: 300)
        if let err = params["error"], !err.isEmpty { throw ProviderOAuthError.accessDenied(params["error_description"] ?? err) }
        guard params["state"] == state else { throw ProviderOAuthError.failed("OAuth state mismatch") }
        guard let code = params["code"], !code.isEmpty else { throw ProviderOAuthError.invalidResponse("Missing authorization code from OpenAI") }
        return try await exchangeCode(code: code, verifier: verifier, session: session)
    }

    public static func exchangeCode(code: String, verifier: String, session: URLSession = ProviderRegistry.externalHTTPSession) async throws -> OAuthTokenBundle {
        let (data, st) = try await OAuthHTTP.postForm(tokenURL, form: ["grant_type": "authorization_code", "client_id": clientID, "code": code, "code_verifier": verifier, "redirect_uri": redirectURI], session: session)
        guard (200...299).contains(st) else { throw ProviderOAuthError.failed("OpenAI token exchange failed (HTTP \(st)): \(String(decoding: data.prefix(240), as: UTF8.self))") }
        return try parseTokenResponse(data)
    }

    public static func refreshToken(_ refreshToken: String, existingEmail: String? = nil, existingAccountID: String? = nil, session: URLSession = ProviderRegistry.externalHTTPSession) async throws -> OAuthTokenBundle {
        let (data, st) = try await OAuthHTTP.postForm(tokenURL, form: ["grant_type": "refresh_token", "client_id": clientID, "refresh_token": refreshToken], session: session)
        guard (200...299).contains(st) else { throw ProviderOAuthError.failed("OpenAI token refresh failed (HTTP \(st)): \(String(decoding: data.prefix(240), as: UTF8.self))") }
        var b = try parseTokenResponse(data)
        b.refreshToken = b.refreshToken ?? refreshToken; b.email = b.email ?? existingEmail; b.accountID = b.accountID ?? existingAccountID
        return b
    }

    public static func parseTokenResponse(_ data: Data) throws -> OAuthTokenBundle {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let at = json["access_token"] as? String, !at.isEmpty else {
            throw ProviderOAuthError.invalidResponse("Missing access_token in OpenAI response")
        }
        let (email, aid) = extractClaims(idToken: json["id_token"] as? String, accessToken: at)
        return OAuthTokenBundle(accessToken: at, refreshToken: json["refresh_token"] as? String, expiresAt: Date().addingTimeInterval((json["expires_in"] as? NSNumber)?.doubleValue ?? 3600), email: email, accountID: aid, tokenType: (json["token_type"] as? String) ?? "Bearer")
    }

    public static func extractClaims(idToken: String?, accessToken: String?) -> (email: String?, accountID: String?) {
        var email, aid: String?
        for tok in [idToken, accessToken].compactMap({ $0 }) {
            guard let p = OAuthPKCE.decodeJWTPayload(tok) else { continue }
            if email == nil, let e = p["email"] as? String, !e.isEmpty { email = e }
            if aid == nil, let a = (p["https://api.openai.com/auth"] as? [String: Any])?["chatgpt_account_id"] as? String, !a.isEmpty { aid = a }
        }
        return (email, aid)
    }
}

// MARK: - 4. Claude PKCE OAuth Client

public struct ClaudeOAuthSession: Sendable {
    public let authURL: URL
    public let verifier, state: String
}

public enum ClaudeOAuthClient {
    public static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    public static let authorizeURL = "https://claude.ai/oauth/authorize"
    public static let redirectURI = "https://console.anthropic.com/oauth/code/callback"
    public static let tokenURL = URL(string: "https://console.anthropic.com/v1/oauth/token")!
    public static let scopes = "org:create_api_key user:profile user:inference"

    public static func beginSignIn() throws -> ClaudeOAuthSession {
        let verifier = OAuthPKCE.randomURLSafeString(byteCount: 32)
        let state = OAuthPKCE.randomURLSafeString(byteCount: 24)
        var comps = URLComponents(string: authorizeURL)!
        comps.queryItems = [
            .init(name: "code", value: "true"), .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"), .init(name: "redirect_uri", value: redirectURI),
            .init(name: "scope", value: scopes), .init(name: "code_challenge", value: OAuthPKCE.challengeS256(for: verifier)),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "state", value: state)
        ]
        guard let url = comps.url else { throw ProviderOAuthError.failed("Failed to build Claude authorization URL") }
        return ClaudeOAuthSession(authURL: url, verifier: verifier, state: state)
    }

    public static func exchangeCode(rawCodeInput: String, sessionState: ClaudeOAuthSession, session: URLSession = ProviderRegistry.externalHTTPSession) async throws -> OAuthTokenBundle {
        let trimmed = rawCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProviderOAuthError.failed("Please paste the authorization code shown in your browser.") }
        let parts = trimmed.split(separator: "#", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if parts.count > 1 && parts[1] != sessionState.state {
            throw ProviderOAuthError.invalidResponse("OAuth state mismatch. Please paste the code from the latest browser window.")
        }
        let (data, st) = try await OAuthHTTP.postJSON(tokenURL, body: [
            "grant_type": "authorization_code", "code": parts[0],
            "state": sessionState.state,
            "client_id": clientID, "redirect_uri": redirectURI, "code_verifier": sessionState.verifier
        ], session: session)
        guard (200...299).contains(st) else { throw ProviderOAuthError.failed("Claude token exchange failed (HTTP \(st)): \(String(decoding: data.prefix(240), as: UTF8.self))") }
        return try parseTokenResponse(data)
    }

    public static func refreshToken(_ refreshToken: String, existingEmail: String? = nil, session: URLSession = ProviderRegistry.externalHTTPSession) async throws -> OAuthTokenBundle {
        let (data, st) = try await OAuthHTTP.postJSON(tokenURL, body: ["grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": clientID], session: session)
        guard (200...299).contains(st) else { throw ProviderOAuthError.failed("Claude token refresh failed (HTTP \(st)): \(String(decoding: data.prefix(240), as: UTF8.self))") }
        var b = try parseTokenResponse(data)
        b.refreshToken = b.refreshToken ?? refreshToken; b.email = b.email ?? existingEmail
        return b
    }

    public static func parseTokenResponse(_ data: Data) throws -> OAuthTokenBundle {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let at = json["access_token"] as? String, !at.isEmpty else {
            throw ProviderOAuthError.invalidResponse("Missing access_token in Claude response")
        }
        let acct = json["account"] as? [String: Any]
        return OAuthTokenBundle(
            accessToken: at, refreshToken: json["refresh_token"] as? String,
            expiresAt: Date().addingTimeInterval((json["expires_in"] as? NSNumber)?.doubleValue ?? 28800),
            email: (acct?["email_address"] as? String) ?? (json["email"] as? String),
            accountID: acct?["uuid"] as? String, tokenType: (json["token_type"] as? String) ?? "Bearer"
        )
    }
}

// INPUT: Network NWListener, CryptoKit SHA256, and Security SecRandomCopyBytes.
// OUTPUT: Shared OAuthPKCE utilities, OAuthTokenBundle Codable payload, JWT payload decoder, and XSS-safe one-shot localhost OAuthLoopbackServer.
// POS: Core OAuth primitives in Sources/TokenMonitorCore/OAuth/OAuthLoopbackServer.swift.

import CryptoKit
import Foundation
import Network
import Security

public enum ProviderOAuthError: LocalizedError, Sendable {
    case portUnavailable(UInt16), timedOut, cancelled, accessDenied(String), expired, invalidResponse(String), failed(String)

    public var errorDescription: String? { localizedMessage(lang: .english) }

    public func localizedMessage(lang: AppLanguage) -> String {
        switch self {
        case .portUnavailable(let port):
            return L10n.tr("Local callback port \(port) is already in use. Close any other OAuth login window and try again.", "本地回调端口 \(port) 已被占用，请关闭其他 OAuth 登录窗口后重试。", lang: lang)
        case .timedOut:
            return L10n.tr("Timed out waiting for browser authorization.", "等待浏览器授权超时，请重试。", lang: lang)
        case .cancelled:
            return L10n.tr("Sign-in was cancelled.", "已取消登录授权。", lang: lang)
        case .accessDenied(let msg):
            return msg.isEmpty ? L10n.tr("Authorization was denied.", "授权被拒绝。", lang: lang) : msg
        case .expired:
            return L10n.tr("Authorization code expired. Please start sign-in again.", "授权码已过期，请重新发起登录。", lang: lang)
        case .invalidResponse(let msg):
            return L10n.tr("Unexpected OAuth response: \(msg)", "OAuth 响应异常：\(msg)", lang: lang)
        case .failed(let msg):
            return msg
        }
    }
}

public struct OAuthTokenBundle: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var email: String?
    public var accountID: String?
    public var tokenType: String?

    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil, email: String? = nil, accountID: String? = nil, tokenType: String? = "Bearer") {
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.expiresAt = expiresAt
        self.email = email; self.accountID = accountID; self.tokenType = tokenType
    }

    public func isExpired(leeway: TimeInterval = 120, now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(leeway) >= expiresAt
    }

    public func encodeToKeychainString() -> String? {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        return (try? enc.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }

    public static func decodeFromKeychainString(_ raw: String?) -> OAuthTokenBundle? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("{"), let data = raw.data(using: .utf8) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            if let decoded = try? dec.decode(OAuthTokenBundle.self, from: data), !decoded.accessToken.isEmpty { return decoded }
        }
        return OAuthTokenBundle(accessToken: raw)
    }
}

public enum OAuthPKCE {
    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public static func randomURLSafeString(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    public static func challengeS256(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func decodeJWTPayload(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = payload.count % 4
        if rem > 0 { payload += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: payload) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

public final class OAuthLoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let expectedPath: String
    private let queue = DispatchQueue(label: "com.odo.app.oauth-loopback")
    private var result: Result<[String: String], Error>?
    private var waiter: CheckedContinuation<[String: String], Error>?
    private var ready: CheckedContinuation<Void, Error>?
    public private(set) var port: UInt16 = 0

    private init(listener: NWListener, expectedPath: String) {
        self.listener = listener; self.expectedPath = expectedPath
    }

    public static func start(host: String = "127.0.0.1", preferredPort: UInt16? = nil, callbackPath: String = "/callback") async throws -> OAuthLoopbackServer {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = preferredPort.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: nwPort)

        let listener: NWListener
        do { listener = try NWListener(using: params) }
        catch { throw preferredPort.map(ProviderOAuthError.portUnavailable) ?? error }

        let server = OAuthLoopbackServer(listener: listener, expectedPath: callbackPath)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            server.ready = cont
            server.listener.stateUpdateHandler = { state in
                guard let c = server.ready else { return }
                switch state {
                case .ready:
                    server.ready = nil
                    server.port = server.listener.port?.rawValue ?? preferredPort ?? 0
                    c.resume()
                case .failed(let err):
                    server.ready = nil
                    c.resume(throwing: preferredPort.map(ProviderOAuthError.portUnavailable) ?? err)
                case .cancelled:
                    server.ready = nil
                    c.resume(throwing: ProviderOAuthError.cancelled)
                default: break
                }
            }
            server.listener.newConnectionHandler = { server.handle($0) }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    public func stop() {
        listener.cancel()
        queue.async { [self] in finish(.failure(ProviderOAuthError.cancelled)) }
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            let req = String(decoding: data ?? Data(), as: UTF8.self)
            let target = req.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let comps = URLComponents(string: "http://127.0.0.1" + target)
            guard comps?.path == expectedPath else { respond(conn, status: "404 Not Found", body: "Not found"); return }
            var params: [String: String] = [:]
            for item in comps?.queryItems ?? [] { params[item.name] = item.value ?? "" }
            let ok = params["code"] != nil && params["error"] == nil
            let errSafe = Self.escapeHTML(params["error_description"] ?? params["error"] ?? "unknown error")
            let body = ok
                ? "<strong>Signed in to Odo / 已完成 Odo 登录授权</strong><p style=\"color:#666;margin-top:8px\">You can close this tab and return to Odo. 你可以关闭此标签页并返回 Odo。</p>"
                : "<strong>Sign-in failed / 登录失败</strong><p style=\"color:#c0392b;margin-top:8px\">\(errSafe)</p>"
            let html = "<!doctype html><meta charset=utf-8><title>Odo</title><body style=\"font:15px -apple-system,BlinkMacSystemFont,sans-serif;padding:44px;color:#111;background:#fafafa\">\(body)</body>"
            respond(conn, status: "200 OK", body: html)
            finish(.success(params))
        }
    }

    private func respond(_ conn: NWConnection, status: String, body: String) {
        let resp = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
    }

    private func finish(_ res: Result<[String: String], Error>) {
        guard result == nil else { return }
        result = res
        if let w = waiter { waiter = nil; w.resume(with: res) }
    }

    public func waitForCallback(timeout: TimeInterval = 300) async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + timeout) { [self] in finish(.failure(ProviderOAuthError.timedOut)) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                queue.async { [self] in
                    if let res = result { cont.resume(with: res) } else { waiter = cont }
                }
            }
        } onCancel: {
            queue.async { [self] in finish(.failure(ProviderOAuthError.cancelled)) }
        }
    }
}

// INPUT: Keychain service/account identifiers, go-keyring encoded payloads, and ~/Library/Keychains/login.keychain-db stat metadata.
// OUTPUT: Zero-prompt macOS Keychain access via /usr/bin/security (stdin -i writes, strict base64/hex decoding, cdat/mdat stamps, and pure stat() fingerprinting).
// POS: Native agy/agyx-compatible Keychain layer in Sources/TokenMonitorCore/Antigravity/AgyxKeychain.swift.

import Darwin
import Foundation

public enum AgyxNativeError: Error, CustomStringConvertible, LocalizedError, Sendable {
    case notFound(String)
    case failed(String)

    public var description: String {
        switch self { case .notFound(let msg), .failed(let msg): return msg }
    }
    public var errorDescription: String? { description }
}

public struct KeychainItemStamps: Equatable, Sendable {
    public var created: String?
    public var modified: String?
    public init(created: String? = nil, modified: String? = nil) { self.created = created; self.modified = modified }
}

public struct KeychainFileFingerprint: Equatable, Sendable {
    public let mtimeSeconds: Int64
    public let mtimeNanos: Int64
    public let size: Int64
    public init(mtimeSeconds: Int64, mtimeNanos: Int64, size: Int64) {
        self.mtimeSeconds = mtimeSeconds; self.mtimeNanos = mtimeNanos; self.size = size
    }
}

public protocol AgyxKeychainBackend: Sendable {
    func get(service: String, account: String) async throws -> String
    func set(service: String, account: String, value: String) async throws
    func delete(service: String, account: String) async throws
    func stamps(service: String, account: String) async -> KeychainItemStamps?
}

public struct SecurityCLIKeychainBackend: AgyxKeychainBackend, Sendable {
    public static let shared = SecurityCLIKeychainBackend()
    private static let tool = "/usr/bin/security"
    static let base64Prefix = "go-keyring-base64:"
    static let hexPrefix = "go-keyring-encoded:"

    public init() {}

    public static func decodeGoKeyringValue(_ raw: String, context: String = "") throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(base64Prefix) {
            let b64 = String(trimmed.dropFirst(base64Prefix.count))
            guard let data = Data(base64Encoded: b64) else {
                throw AgyxNativeError.failed("Invalid base64 keychain value \(context)")
            }
            return String(decoding: data, as: UTF8.self)
        }
        if trimmed.hasPrefix(hexPrefix) {
            let hex = Array(trimmed.dropFirst(hexPrefix.count).utf8)
            guard hex.count % 2 == 0 else {
                throw AgyxNativeError.failed("Odd-length hex keychain value \(context)")
            }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(hex.count / 2)
            var i = 0
            while i < hex.count {
                guard let hi = hexNibble(hex[i]), let lo = hexNibble(hex[i + 1]) else {
                    throw AgyxNativeError.failed("Invalid hex keychain value \(context)")
                }
                bytes.append((hi << 4) | lo)
                i += 2
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        return trimmed
    }

    @inline(__always)
    private static func hexNibble(_ b: UInt8) -> UInt8? {
        if b >= 0x30 && b <= 0x39 { return b - 0x30 }
        if b >= 0x41 && b <= 0x46 { return b - 0x41 + 10 }
        if b >= 0x61 && b <= 0x66 { return b - 0x61 + 10 }
        return nil
    }

    public static func encodeGoKeyringValue(_ value: String) -> String {
        base64Prefix + Data(value.utf8).base64EncodedString()
    }

    public func get(service: String, account: String) async throws -> String {
        let res = try await ProcessRunner.run(executable: Self.tool, arguments: ["find-generic-password", "-s", service, "-a", account, "-w"], timeout: 10.0)
        guard res.exitCode == 0, !res.timedOut else {
            if res.exitCode == 44 { throw AgyxNativeError.notFound("Keychain item \(service)/\(account) not found") }
            let err = res.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgyxNativeError.failed("security find failed: \(err.isEmpty ? "exit \(res.exitCode)" : err)")
        }
        return try Self.decodeGoKeyringValue(res.stdoutString, context: "\(service)/\(account)")
    }

    public func set(service: String, account: String, value: String) async throws {
        for field in [service, account] where field.contains("'") || field.contains("\n") || field.contains("\r") {
            throw AgyxNativeError.failed("Unsupported character in keychain identifier: \(field)")
        }
        let script = "add-generic-password -U -s '\(service)' -a '\(account)' -w '\(Self.encodeGoKeyringValue(value))'\n"
        let res = try await ProcessRunner.run(executable: Self.tool, arguments: ["-i"], stdinData: Data(script.utf8), timeout: 10.0)
        let errText = res.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
        if res.exitCode != 0 || res.timedOut || !errText.isEmpty {
            throw AgyxNativeError.failed("security write failed: \(errText.isEmpty ? "exit \(res.exitCode)" : errText)")
        }
    }

    public func delete(service: String, account: String) async throws {
        let res = try await ProcessRunner.run(executable: Self.tool, arguments: ["delete-generic-password", "-s", service, "-a", account], timeout: 10.0)
        if res.exitCode != 0 && res.exitCode != 44 {
            let err = res.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgyxNativeError.failed("security delete failed: \(err.isEmpty ? "exit \(res.exitCode)" : err)")
        }
    }

    public func stamps(service: String, account: String) async -> KeychainItemStamps? {
        guard let res = try? await ProcessRunner.run(executable: Self.tool, arguments: ["find-generic-password", "-s", service, "-a", account], timeout: 8.0),
              res.exitCode == 0, !res.timedOut else { return nil }
        var result = KeychainItemStamps()
        for line in res.stdoutString.split(separator: "\n") {
            if line.contains("\"cdat\"") { result.created = String(line) }
            else if line.contains("\"mdat\"") { result.modified = String(line) }
        }
        return result
    }

    public static func loginKeychainFingerprint(path: String? = nil) -> KeychainFileFingerprint? {
        let target = path ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keychains/login.keychain-db").path
        var st = stat()
        guard stat(target, &st) == 0 else { return nil }
        return KeychainFileFingerprint(mtimeSeconds: Int64(st.st_mtimespec.tv_sec), mtimeNanos: Int64(st.st_mtimespec.tv_nsec), size: Int64(st.st_size))
    }
}

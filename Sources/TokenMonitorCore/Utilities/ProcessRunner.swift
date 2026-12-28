// INPUT: Executable name or explicit path, CLI arguments, working directory, and timeout interval.
// OUTPUT: Non-deadlocking ProcessResult with concurrent pipe draining, GUI PATH enrichment, process-group timeout cleanup, and SingleFlightMemo.
// POS: Child-process & concurrency safety layer in Sources/TokenMonitorCore/Utilities/ProcessRunner.swift.

import Darwin
import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout, stderr: Data
    public let timedOut: Bool
    public var stdoutString: String { String(data: stdout, encoding: .utf8) ?? "" }
    public var stderrString: String { String(data: stderr, encoding: .utf8) ?? "" }

    public init(exitCode: Int32, stdout: Data, stderr: Data, timedOut: Bool = false) {
        self.exitCode = exitCode; self.stdout = stdout; self.stderr = stderr; self.timedOut = timedOut
    }
}

public enum ProcessRunner {
    public static var guiSearchPaths: [String] {
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(h)/.local/bin", "\(h)/.hermes/node/bin", "/opt/homebrew/bin", "/opt/homebrew/sbin",
            "/usr/local/bin", "\(h)/.cargo/bin",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin", "\(h)/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin",
            "/Applications/Codex.app/Contents/Resources/codex-cli/bin", "\(h)/Applications/Codex.app/Contents/Resources/codex-cli/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin"
        ]
    }

    public static func resolveCodexBinary() -> String? {
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        return resolveExecutable("codex", extraCandidates: [
            "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex", "\(h)/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex", "\(h)/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "\(h)/.hermes/node/bin/codex", "\(h)/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ])
    }

    public static func resolveAgyBinary() -> String? {
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        return resolveExecutable("agy", extraCandidates: ["\(h)/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"])
    }

    public static func enrichedEnvironment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        for p in guiSearchPaths + existing where !p.isEmpty && !merged.contains(p) { merged.append(p) }
        env["PATH"] = merged.joined(separator: ":")
        for (k, v) in extra { env[k] = v }
        return env
    }

    public static func resolveExecutable(_ nameOrPath: String, extraCandidates: [String] = []) -> String? {
        let fm = FileManager.default
        if nameOrPath.contains("/") {
            let exp = (nameOrPath as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: exp) ? exp : nil
        }
        for c in extraCandidates {
            let exp = (c as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: exp) { return exp }
        }
        for dir in guiSearchPaths {
            let full = (dir as NSString).appendingPathComponent(nameOrPath)
            if fm.isExecutableFile(atPath: full) { return full }
        }
        return nil
    }

    public static func run(
        executable: String, arguments: [String] = [], currentDirectory: URL? = nil,
        environment: [String: String] = [:], stdinData: Data? = nil, timeout: TimeInterval = 25.0
    ) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.currentDirectoryURL = currentDirectory ?? FileManager.default.homeDirectoryForCurrentUser
                proc.environment = enrichedEnvironment(extra: environment)

                let outPipe = Pipe(), errPipe = Pipe()
                let inPipe: Pipe? = stdinData != nil ? Pipe() : nil
                proc.standardOutput = outPipe; proc.standardError = errPipe; proc.standardInput = inPipe ?? FileHandle.nullDevice
                do { try proc.run() } catch { cont.resume(throwing: error); return }

                let pid = proc.processIdentifier
                _ = setpgid(pid, pid)
                if let inPipe, let stdinData {
                    DispatchQueue.global(qos: .utility).async {
                        if !stdinData.isEmpty { inPipe.fileHandleForWriting.write(stdinData) }
                        try? inPipe.fileHandleForWriting.close()
                    }
                }

                let lock = NSLock()
                var didTimeout = false, outData = Data(), errData = Data()
                let ioGroup = DispatchGroup()
                for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
                    ioGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let d = pipe.fileHandleForReading.readDataToEndOfFile()
                        lock.lock(); if isOut { outData = d } else { errData = d }; lock.unlock()
                        ioGroup.leave()
                    }
                }
                let watchdog = DispatchWorkItem {
                    lock.lock(); didTimeout = true; lock.unlock()
                    if proc.isRunning {
                        _ = killpg(pid, SIGTERM); proc.terminate()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
                            _ = killpg(pid, SIGKILL); _ = kill(pid, SIGKILL)
                        }
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)

                proc.waitUntilExit(); watchdog.cancel(); ioGroup.wait()
                lock.lock()
                let result = ProcessResult(exitCode: proc.terminationStatus, stdout: outData, stderr: errData, timedOut: didTimeout)
                lock.unlock()
                cont.resume(returning: result)
            }
        }
    }
}

public actor SingleFlightMemo<Value: Sendable> {
    private var cachedValue: Value?
    private var cachedAt: Date = .distantPast
    private var inFlight: Task<Value, Error>?
    private let minInterval: TimeInterval

    public init(minInterval: TimeInterval) { self.minInterval = minInterval }

    public func get(force: Bool = false, operation: @Sendable @escaping () async throws -> Value) async throws -> Value {
        if !force, let v = cachedValue, Date().timeIntervalSince(cachedAt) < minInterval { return v }
        if let existing = inFlight { return try await existing.value }
        let task = Task { try await operation() }
        inFlight = task
        do {
            let res = try await task.value
            cachedValue = res; cachedAt = Date(); inFlight = nil
            return res
        } catch {
            inFlight = nil; throw error
        }
    }

    public func peek() -> Value? { cachedValue }
}

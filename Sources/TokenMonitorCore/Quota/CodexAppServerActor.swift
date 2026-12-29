// INPUT: Local `codex` binary path and JSON-RPC method/params payloads.
// OUTPUT: Single-flight serialized `codex app-server` NDJSON stdio actor running all blocking POSIX poll/read I/O on a dedicated DispatchQueue, with idle auto-close and killpg teardown.
// POS: Pooled Codex app-server RPC transport in Sources/TokenMonitorCore/Quota/CodexAppServerActor.swift.

import Darwin
import Foundation

public enum CodexAppServerError: Error, LocalizedError, Sendable {
    case binaryNotFound, launchFailed(String), timedOut(String), closed, rpcError(String), invalidPayload(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:         return "codex CLI binary not found"
        case .launchFailed(let s):    return "Failed to launch codex app-server: \(s)"
        case .timedOut(let m):        return "codex app-server timed out on \(m)"
        case .closed:                 return "codex app-server closed unexpectedly"
        case .rpcError(let s):        return "codex app-server RPC error: \(s)"
        case .invalidPayload(let s):  return "Invalid codex app-server response: \(s)"
        }
    }
}

public struct CodexRateLimitResult: Equatable, Sendable {
    public let fiveHour, weekly: QuotaWindow?
    public let source: String
    public init(fiveHour: QuotaWindow?, weekly: QuotaWindow?, source: String = "codex-app-server") {
        self.fiveHour = fiveHour; self.weekly = weekly; self.source = source
    }
}

private final class CodexAppServerTransport: @unchecked Sendable {
    private let ioQueue = DispatchQueue(label: "com.odo.app.codex-rpc", qos: .utility)
    private let idleTimeout: TimeInterval
    private let clientName, clientVersion: String
    private var childPid: pid_t = 0
    private var inPipe, outPipe, errPipe: Pipe?
    private var readBuffer = Data()
    private var nextID = 1, activeCalls = 0
    private var idleWorkItem: DispatchWorkItem?

    init(idleTimeout: TimeInterval, clientName: String = "odo", clientVersion: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0") {
        self.idleTimeout = idleTimeout; self.clientName = clientName; self.clientVersion = clientVersion
    }

    deinit { ioQueue.sync { shutdownLocked() } }

    func executeRequest(method: String, paramsJSON: Data, awaitNotification: String?, timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            ioQueue.async { [self] in
                idleWorkItem?.cancel(); idleWorkItem = nil; activeCalls += 1
                defer {
                    activeCalls -= 1
                    if activeCalls == 0 {
                        if idleTimeout <= 0 { shutdownLocked() } else { scheduleIdleShutdownLocked() }
                    }
                }
                do {
                    try ensureStartedLocked()
                    let reqID = nextID; nextID += 1
                    try writeRPCRequestLocked(id: reqID, method: method, paramsJSON: paramsJSON)
                    let deadline = Date().addingTimeInterval(timeout)
                    while true {
                        let lineData = try readLineLocked(deadline: deadline, context: method)
                        guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { continue }
                        if let respID = (obj["id"] as? NSNumber)?.intValue, respID == reqID {
                            if let err = obj["error"] { throw CodexAppServerError.rpcError("\(err)") }
                            if awaitNotification == nil {
                                cont.resume(returning: try JSONSerialization.data(withJSONObject: obj["result"] ?? [String: Any]()))
                                return
                            }
                            continue
                        }
                        if let awaitNotification, (obj["method"] as? String) == awaitNotification {
                            cont.resume(returning: try JSONSerialization.data(withJSONObject: obj["params"] ?? [String: Any]()))
                            return
                        }
                    }
                } catch {
                    if case CodexAppServerError.rpcError = error { if !isChildAliveLocked() { shutdownLocked() } }
                    else { shutdownLocked() }
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func shutdown() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            ioQueue.async { [self] in shutdownLocked(); c.resume() }
        }
    }

    private func scheduleIdleShutdownLocked() {
        idleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in guard let self, self.activeCalls == 0 else { return }; self.shutdownLocked() }
        idleWorkItem = item
        ioQueue.asyncAfter(deadline: .now() + idleTimeout, execute: item)
    }

    private func isChildAliveLocked() -> Bool {
        guard childPid > 0 else { return false }
        var st: Int32 = 0
        let r = waitpid(childPid, &st, WNOHANG)
        if r == 0 { return true }
        if r == childPid { childPid = 0; return false }
        return kill(childPid, 0) == 0
    }

    private func ensureStartedLocked() throws {
        if isChildAliveLocked(), inPipe != nil, outPipe != nil { return }
        shutdownLocked()
        guard let codexBin = ProcessRunner.resolveCodexBinary() else { throw CodexAppServerError.binaryNotFound }
        let inP = Pipe(), outP = Pipe(), errP = Pipe()

        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa); defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_adddup2(&fa, inP.fileHandleForReading.fileDescriptor, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fa, outP.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fa, errP.fileHandleForWriting.fileDescriptor, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fa, inP.fileHandleForWriting.fileDescriptor)
        posix_spawn_file_actions_addclose(&fa, outP.fileHandleForReading.fileDescriptor)
        posix_spawn_file_actions_addclose(&fa, errP.fileHandleForReading.fileDescriptor)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr); defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(codexBin), strdup("app-server"), nil]
        let envp: [UnsafeMutablePointer<CChar>?] = ProcessRunner.enrichedEnvironment().map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { if let p = $0 { free(p) } }; envp.forEach { if let p = $0 { free(p) } } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, codexBin, &fa, &attr, argv, envp)
        guard rc == 0, pid > 0 else { throw CodexAppServerError.launchFailed("posix_spawn failed: \(String(cString: strerror(rc)))") }

        try? inP.fileHandleForReading.close(); try? outP.fileHandleForWriting.close(); try? errP.fileHandleForWriting.close()
        _ = fcntl(inP.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .background).async { _ = errP.fileHandleForReading.readDataToEndOfFile() }

        childPid = pid; inPipe = inP; outPipe = outP; errPipe = errP; readBuffer.removeAll(keepingCapacity: true); nextID = 1

        let initID = nextID; nextID += 1
        let initData = try JSONSerialization.data(withJSONObject: ["clientInfo": ["name": clientName, "version": clientVersion], "capabilities": ["experimentalApi": true]])
        try writeRPCRequestLocked(id: initID, method: "initialize", paramsJSON: initData)
        let deadline = Date().addingTimeInterval(15.0)
        while true {
            let line = try readLineLocked(deadline: deadline, context: "initialize")
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any], (obj["id"] as? NSNumber)?.intValue == initID else { continue }
            if let err = obj["error"] { throw CodexAppServerError.launchFailed("initialize error: \(err)") }
            break
        }
        try writeAllLocked(Data("{\"method\":\"initialized\"}\n".utf8))
    }

    private func writeRPCRequestLocked(id: Int, method: String, paramsJSON: Data) throws {
        let paramsObj = (try? JSONSerialization.jsonObject(with: paramsJSON)) ?? [String: Any]()
        var line = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": paramsObj])
        line.append(0x0A)
        try writeAllLocked(line)
    }

    private func writeAllLocked(_ data: Data) throws {
        guard let fd = inPipe?.fileHandleForWriting.fileDescriptor, fd >= 0 else { throw CodexAppServerError.closed }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n > 0 { written += n } else if n < 0 && errno == EINTR { continue } else { throw CodexAppServerError.closed }
            }
        }
    }

    private func readLineLocked(deadline: Date, context: String) throws -> Data {
        guard let fd = outPipe?.fileHandleForReading.fileDescriptor, fd >= 0 else { throw CodexAppServerError.closed }
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            if let nl = readBuffer.firstIndex(of: 0x0A) {
                let line = readBuffer.subdata(in: readBuffer.startIndex..<nl)
                readBuffer.removeSubrange(readBuffer.startIndex...nl)
                if !line.isEmpty { return line }
                continue
            }
            let rem = deadline.timeIntervalSinceNow
            if rem <= 0 { throw CodexAppServerError.timedOut(context) }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = Darwin.poll(&pfd, 1, Int32(max(10, min(500, Int(rem * 1000)))))
            if pr == 0 { continue }
            if pr < 0 { if errno == EINTR { continue }; throw CodexAppServerError.closed }
            if (pfd.revents & Int16(POLLIN | POLLHUP)) != 0 {
                let n = Darwin.read(fd, &chunk, chunk.count)
                if n > 0 { readBuffer.append(contentsOf: chunk[0..<n]) }
                else if n == 0 || errno != EINTR { throw CodexAppServerError.closed }
            } else if (pfd.revents & Int16(POLLERR | POLLNVAL)) != 0 {
                throw CodexAppServerError.closed
            }
        }
    }

    private func shutdownLocked() {
        idleWorkItem?.cancel(); idleWorkItem = nil
        try? inPipe?.fileHandleForWriting.close(); try? outPipe?.fileHandleForReading.close()
        inPipe = nil; outPipe = nil; errPipe = nil; readBuffer.removeAll(keepingCapacity: false)
        let pid = childPid; childPid = 0
        guard pid > 0 else { return }
        _ = killpg(pid, SIGTERM); _ = kill(pid, SIGTERM)
        var st: Int32 = 0; let deadline = Date().addingTimeInterval(0.2); var reaped = false
        while Date() < deadline {
            let r = waitpid(pid, &st, WNOHANG)
            if r == pid || (r < 0 && errno == ECHILD) { reaped = true; break }
            usleep(20_000)
        }
        if !reaped { _ = killpg(pid, SIGKILL); _ = kill(pid, SIGKILL); _ = waitpid(pid, &st, 0) }
    }
}

public actor CodexAppServerActor {
    public static let shared = CodexAppServerActor(idleTimeout: 30.0)
    private let transport: CodexAppServerTransport

    public init(idleTimeout: TimeInterval = 30.0) { transport = CodexAppServerTransport(idleTimeout: idleTimeout) }

    public func callRaw(method: String, paramsJSON: Data = Data("{}".utf8), timeout: TimeInterval = 20.0) async throws -> Data {
        try await transport.executeRequest(method: method, paramsJSON: paramsJSON, awaitNotification: nil, timeout: timeout)
    }

    public func callAndAwaitNotificationRaw(method: String, paramsJSON: Data, notificationMethod: String, timeout: TimeInterval = 180.0) async throws -> Data {
        try await transport.executeRequest(method: method, paramsJSON: paramsJSON, awaitNotification: notificationMethod, timeout: timeout)
    }

    public func shutdown() async { await transport.shutdown() }

    public func readRateLimits(nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) async -> CodexRateLimitResult? {
        guard let data = try? await callRaw(method: "account/rateLimits/read", timeout: 20.0) else { return nil }
        return Self.parseRateLimitsPayload(data, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now)
    }

    public static func parseRateLimitsPayload(_ data: Data, nearThreshold: Double = 90.0, warnThreshold: Double = 75.0, now: Date = Date()) -> CodexRateLimitResult? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let rl = (root["rateLimits"] as? [String: Any]) ?? root
        // Some subscriptions return a single weekly window in the primary slot.
        // Use slot order only for legacy payloads missing the duration.
        let primary = rl["primary"] as? [String: Any]
        let secondary = rl["secondary"] as? [String: Any]
        let windows = [primary, secondary].compactMap { $0 }
        func matching(_ minutes: Int, legacy: [String: Any]?) -> [String: Any]? {
            if let explicit = windows.first(where: {
                ($0["windowDurationMins"] as? Int) == minutes
            }) { return explicit }
            guard legacy?["windowDurationMins"] == nil || legacy?["windowDurationMins"] is NSNull else { return nil }
            return legacy
        }
        let five = matching(5 * 60, legacy: primary)
        let week = matching(7 * 24 * 60, legacy: secondary)
        let fiveReset = DateParsing.parseDateAny(five?["resetsAt"]), weekReset = DateParsing.parseDateAny(week?["resetsAt"])
        let fivePct = (fiveReset != nil && fiveReset! <= now) ? nil : (five?["usedPercent"] as? NSNumber)?.doubleValue
        let weekPct = (weekReset != nil && weekReset! <= now) ? nil : (week?["usedPercent"] as? NSNumber)?.doubleValue
        guard fivePct != nil || weekPct != nil else { return nil }
        let fiveWin = fivePct.map { QuotaWindow(label: "5h", durationSeconds: 5 * 3600, usedPercent: $0, resetsAt: fiveReset, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) }
        let weekWin = weekPct.map { QuotaWindow(label: "7d", durationSeconds: 7 * 86_400, usedPercent: $0, resetsAt: weekReset, limitHit: $0 >= 100.0, nearThreshold: nearThreshold, warnThreshold: warnThreshold, now: now) }
        return CodexRateLimitResult(fiveHour: fiveWin, weekly: weekWin, source: "codex-app-server")
    }
}

// INPUT: ~/.ccx/pairs.json, ~/.ccx/sync.lock (POSIX flock), and ~/.ccx/antigravity-hook.json.
// OUTPUT: Wire-compatible atomic pair graph store with complete fixpoint transitive closure, fixpoint borrowed-edge cascade on unlink/re-link, self-link validation, and Antigravity turn dedup.
// POS: Persistent cross-agent session link store in Sources/TokenMonitorCore/Relay/RelayPairStore.swift.

import CryptoKit
import Darwin
import Foundation

@_silgen_name("flock") private func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

public enum RelayPairStoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidPair(String)
    public var errorDescription: String? { switch self { case .invalidPair(let msg): return msg } }
}

public struct RelayPairSide: Codable, Equatable, Sendable {
    public var id, cwd: String; public var cursor: Int; public var size: Int?; public var updatedAt: Double?; public var goalSent: String?
    enum CodingKeys: String, CodingKey { case id, cwd, cursor, size, updatedAt = "updated_at", goalSent = "goal_sent" }
    public init(id: String, cwd: String, cursor: Int = 0, size: Int? = nil, updatedAt: Double? = nil, goalSent: String? = nil) {
        self.id = id; self.cwd = cwd; self.cursor = cursor; self.size = size; self.updatedAt = updatedAt; self.goalSent = goalSent
    }
}

public struct RelayPairRecord: Equatable, Sendable {
    public var sides: [String: RelayPairSide]; public var linkedAt, syncedAt: Double
    public var via: String; public var borrowed: Bool; public var through: [String]?
    public static let knownTools: Set<String> = ["claude", "codex", "antigravity", "zcode"]

    public init(sides: [String: RelayPairSide], linkedAt: Double = Date().timeIntervalSince1970, syncedAt: Double = Date().timeIntervalSince1970, via: String = "transfer", borrowed: Bool = false, through: [String]? = nil) {
        self.sides = sides; self.linkedAt = linkedAt; self.syncedAt = syncedAt; self.via = via; self.borrowed = borrowed; self.through = through
    }
    public var isSolid: Bool { via != "continue" && !borrowed }
    public func partnerTool(for tool: String) -> String? { sides.keys.first { $0 != tool } }
    public func partnerSide(for tool: String) -> (tool: String, side: RelayPairSide)? { partnerTool(for: tool).flatMap { o in sides[o].map { (o, $0) } } }

    public func toJSONObject() -> [String: Any] {
        var dict: [String: Any] = ["linked_at": linkedAt, "synced_at": syncedAt, "via": via, "borrowed": borrowed]
        if let through { dict["through"] = through }
        for (tool, s) in sides {
            var o: [String: Any] = ["id": s.id, "cwd": s.cwd, "cursor": s.cursor]
            if let v = s.size { o["size"] = v }; if let v = s.updatedAt { o["updated_at"] = v }; if let v = s.goalSent { o["goal_sent"] = v }
            dict[tool] = o
        }
        return dict
    }

    public static func fromJSONObject(_ dict: [String: Any]) -> RelayPairRecord? {
        var sides: [String: RelayPairSide] = [:]
        for tool in knownTools {
            if let o = dict[tool] as? [String: Any], let id = o["id"] as? String, !id.isEmpty {
                sides[tool] = RelayPairSide(id: id, cwd: (o["cwd"] as? String) ?? "", cursor: (o["cursor"] as? NSNumber)?.intValue ?? 0, size: (o["size"] as? NSNumber)?.intValue, updatedAt: (o["updated_at"] as? NSNumber)?.doubleValue, goalSent: o["goal_sent"] as? String)
            }
        }
        guard sides.count == 2 else { return nil }
        let linked = (dict["linked_at"] as? NSNumber)?.doubleValue ?? 0
        return RelayPairRecord(sides: sides, linkedAt: linked, syncedAt: (dict["synced_at"] as? NSNumber)?.doubleValue ?? linked, via: (dict["via"] as? String) ?? "transfer", borrowed: (dict["borrowed"] as? Bool) ?? false, through: dict["through"] as? [String])
    }
}

public struct RelayPairStore: Sendable {
    public let stateDir: URL
    public static var defaultStateDir: URL {
        if let c = ProcessInfo.processInfo.environment["CCX_HOME"], !c.isEmpty { return URL(fileURLWithPath: (c as NSString).expandingTildeInPath, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ccx", isDirectory: true)
    }
    public static let live = RelayPairStore(stateDir: defaultStateDir)
    public init(stateDir: URL = defaultStateDir) { self.stateDir = stateDir }

    public var pairsURL: URL { stateDir.appendingPathComponent("pairs.json") }
    public var lockURL: URL { stateDir.appendingPathComponent("sync.lock") }
    public var agyHookDedupURL: URL { stateDir.appendingPathComponent("antigravity-hook.json") }
    public var historyRepairsDir: URL { stateDir.appendingPathComponent("history-repairs", isDirectory: true) }

    public func ensureStateDir() { try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true) }

    public func withFileLock<T>(_ body: () throws -> T) throws -> T {
        ensureStateDir()
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR, 0o600); guard fd >= 0 else { return try body() }
        defer { _ = posixFlock(fd, LOCK_UN); _ = Darwin.close(fd) }
        _ = posixFlock(fd, LOCK_EX); return try body()
    }

    public func load() -> [RelayPairRecord] {
        guard let data = try? Data(contentsOf: pairsURL), let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap(RelayPairRecord.fromJSONObject)
    }

    public func save(_ pairs: [RelayPairRecord]) throws {
        ensureStateDir()
        var data = try JSONSerialization.data(withJSONObject: pairs.map { $0.toJSONObject() }, options: [.prettyPrinted, .sortedKeys])
        data.append(0x0A); try data.write(to: pairsURL, options: .atomic)
    }

    public func findAll(tool: String, id: String, includeBorrowed: Bool = true) -> [RelayPairRecord] {
        load().filter { $0.sides[tool]?.id == id && (includeBorrowed || !$0.borrowed) }
    }
    public func find(tool: String, id: String, other: String? = nil, includeBorrowed: Bool = true) -> RelayPairRecord? {
        findAll(tool: tool, id: id, includeBorrowed: includeBorrowed).first { other == nil || $0.sides[other!] != nil }
    }

    @discardableResult
    public func link(toolA: String, sideA: RelayPairSide, toolB: String, sideB: RelayPairSide, via: String = "transfer", borrowed: Bool = false, through: [String]? = nil, now: TimeInterval = Date().timeIntervalSince1970) throws -> RelayPairRecord {
        guard !toolA.isEmpty, !toolB.isEmpty, toolA != toolB, !sideA.id.isEmpty, !sideB.id.isEmpty else {
            throw RelayPairStoreError.invalidPair("Cannot link invalid or identical tools (\(toolA), \(toolB))")
        }
        return try withFileLock {
            var pairs = load()
            pairs.removeAll { $0.sides[toolA] != nil && $0.sides[toolB] != nil && ($0.sides[toolA]?.id == sideA.id || $0.sides[toolB]?.id == sideB.id) }
            Self.pruneUnsupportedBorrowedLocked(pairs: &pairs)
            let created = RelayPairRecord(sides: [toolA: sideA, toolB: sideB], linkedAt: now, syncedAt: now, via: via, borrowed: borrowed, through: through)
            pairs.append(created)
            Self.closeTransitiveLocked(pairs: &pairs, now: now)
            try save(pairs); return created
        }
    }

    private static func closeTransitiveLocked(pairs: inout [RelayPairRecord], now: TimeInterval) {
        var added = true
        while added {
            added = false; let snap = pairs
            for p1 in snap {
                let k1 = Array(p1.sides.keys); guard k1.count == 2, let sA = p1.sides[k1[0]], let sB = p1.sides[k1[1]] else { continue }
                for (midT, midS, endT, endS) in [(k1[0], sA, k1[1], sB), (k1[1], sB, k1[0], sA)] {
                    for p2 in snap where p2.sides[midT]?.id == midS.id && p2.sides[endT] == nil {
                        guard let (t3, s3) = p2.partnerSide(for: midT), t3 != endT else { continue }
                        guard !pairs.contains(where: { $0.sides[endT]?.id == endS.id && $0.sides[t3]?.id == s3.id }) else { continue }
                        let isB = !p1.isSolid || !p2.isSolid
                        pairs.append(RelayPairRecord(sides: [endT: endS, t3: s3], linkedAt: now, syncedAt: now, via: "closed", borrowed: isB, through: isB ? [midT, midS.id] : nil))
                        added = true
                    }
                }
            }
        }
    }

    private static func pruneUnsupportedBorrowedLocked(pairs: inout [RelayPairRecord]) {
        var changed = true
        while changed {
            changed = false; let snap = pairs
            pairs.removeAll { pair in
                guard pair.borrowed else { return false }
                guard let thr = pair.through, thr.count == 2 else { return true }
                let ep = Array(pair.sides); guard ep.count == 2 else { return true }
                let has1 = snap.contains { $0.sides[ep[0].key]?.id == ep[0].value.id && $0.sides[thr[0]]?.id == thr[1] }
                let has2 = snap.contains { $0.sides[ep[1].key]?.id == ep[1].value.id && $0.sides[thr[0]]?.id == thr[1] }
                return !(has1 && has2)
            }
            if pairs.count != snap.count { changed = true }
        }
    }

    @discardableResult
    public func unlink(tool: String, id: String, other: String? = nil) throws -> [RelayPairRecord] {
        try withFileLock {
            var pairs = load(), removed: [RelayPairRecord] = []
            pairs.removeAll { pair in
                guard pair.sides[tool]?.id == id && (other == nil || pair.sides[other!] != nil) else { return false }
                removed.append(pair); return true
            }
            Self.pruneUnsupportedBorrowedLocked(pairs: &pairs)
            try save(pairs); return removed
        }
    }

    public func updateSide(tool: String, id: String, partnerTool: String, partnerId: String, mutator: (inout RelayPairRecord) -> Void) throws {
        try withFileLock {
            var pairs = load()
            guard let idx = pairs.firstIndex(where: { $0.sides[tool]?.id == id && $0.sides[partnerTool]?.id == partnerId }) else { return }
            mutator(&pairs[idx]); pairs[idx].syncedAt = Date().timeIntervalSince1970; try save(pairs)
        }
    }

    public func recordAntigravityHookTurn(conversationId: String, inputText: String, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        let shortHash = String(SHA256.hash(data: Data(inputText.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
        return (try? withFileLock { () -> Bool in
            var map: [String: [Any]] = [:]
            if let data = try? Data(contentsOf: agyHookDedupURL), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [Any]] {
                map = obj.filter { _, v in v.count >= 2 && (now - ((v[1] as? NSNumber)?.doubleValue ?? 0)) < 86_400 }
            }
            if let ex = map[conversationId], ex.count >= 2, (ex[0] as? String) == shortHash { return false }
            map[conversationId] = [shortHash, now]
            if let enc = try? JSONSerialization.data(withJSONObject: map) { try? enc.write(to: agyHookDedupURL, options: .atomic) }
            return true
        }) ?? true
    }
}

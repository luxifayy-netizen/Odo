// INPUT: Path to ~/.gemini/antigravity/conversation_summaries.db.
// OUTPUT: Read-only dictionary mapping lowercase conversation UUIDs to workspace paths & titles with deterministic cycle-safe multi-hop parent inheritance.
// POS: Non-blocking SQLITE_OPEN_READONLY metadata lookup in Sources/TokenMonitorCore/Ledger/AntigravitySummaryDB.swift.

import Foundation
import SQLite3

public struct AntigravityConversationMeta: Equatable, Sendable {
    public let conversationId: String
    public let title: String
    public let projectPath: String
    public let parentId: String

    public init(conversationId: String, title: String, projectPath: String, parentId: String) {
        self.conversationId = conversationId; self.title = title; self.projectPath = projectPath; self.parentId = parentId
    }
}

public enum AntigravitySummaryDB {
    /// Opens `conversation_summaries.db` strictly read-only (`SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX`) with 200ms busy timeout.
    public static func loadMetadataMap(dbURL: URL? = nil) -> [String: AntigravityConversationMeta] {
        let targetURL = dbURL ?? AntigravityQuotaCollector.antigravityHome.appendingPathComponent("conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: targetURL.path) else { return [:] }

        var db: OpaquePointer?
        guard sqlite3_open_v2(targetURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            return [:]
        }
        defer { sqlite3_close_v2(db) }
        sqlite3_busy_timeout(db, 200)

        let sql = "SELECT conversation_id, title, preview, workspace_uris, parent_conversation_id FROM conversation_summaries;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }

        var rawMap: [String: AntigravityConversationMeta] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let cid = columnString(stmt, 0).lowercased()
            guard !cid.isEmpty else { continue }
            let rawTitle = columnString(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = columnString(stmt, 2).trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawTitle.isEmpty ? (preview.components(separatedBy: .newlines).first ?? "") : rawTitle
            rawMap[cid] = AntigravityConversationMeta(
                conversationId: cid, title: title,
                projectPath: firstFilePath(fromWorkspaceURIsJSON: columnString(stmt, 3)),
                parentId: columnString(stmt, 4).lowercased()
            )
        }

        // Deterministic multi-hop ancestor resolution with cycle detection
        var resolved = rawMap
        for (cid, meta) in rawMap where meta.projectPath.isEmpty && !meta.parentId.isEmpty {
            var visited: Set<String> = [cid]
            var curParent = meta.parentId
            while !curParent.isEmpty && visited.insert(curParent).inserted {
                guard let ancestor = rawMap[curParent] else { break }
                if !ancestor.projectPath.isEmpty {
                    resolved[cid] = AntigravityConversationMeta(
                        conversationId: meta.conversationId, title: meta.title,
                        projectPath: ancestor.projectPath, parentId: meta.parentId
                    )
                    break
                }
                curParent = ancestor.parentId
            }
        }
        return resolved
    }

    static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(stmt, index).map { String(cString: $0) } ?? ""
    }

    static func firstFilePath(fromWorkspaceURIsJSON jsonText: String) -> String {
        guard !jsonText.isEmpty,
              let data = jsonText.data(using: .utf8),
              let uris = try? JSONSerialization.jsonObject(with: data) as? [String] else { return "" }
        for raw in uris {
            if raw.hasPrefix("file://"), let url = URL(string: raw) { return url.path }
            if raw.hasPrefix("/") { return raw }
        }
        return ""
    }
}

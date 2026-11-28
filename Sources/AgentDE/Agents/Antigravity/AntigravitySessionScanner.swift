import Foundation
import SQLite3

/// Antigravity CLI's titled conversations, for the Recent and Older lists: from its conversation index
/// (`~/.gemini/antigravity-cli/conversation_summaries.db`, opened read-only). Untitled ones (a quick `agy -p`) and
/// a conversation's sub-conversations are left out.
final class AntigravitySessionScanner: SessionScanner {
    private let database: URL

    init(appDataDir: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity-cli")) {
        database = appDataDir.appendingPathComponent("conversation_summaries.db")
    }

    func scan(days: Double) -> [RecentSession] {
        guard FileManager.default.fileExists(atPath: database.path) else { return [] }
        // Read-only; if its write-ahead log can't be shared read-only, read the main file as it stands.
        for options in ["mode=ro", "immutable=1"] {
            if let sessions = query(options: options, days: days) { return sessions }
        }
        return []
    }

    private func query(options: String, days: Double) -> [RecentSession]? {
        var db: OpaquePointer?
        let uri = "file:\(database.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? database.path)?\(options)"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        let sql = """
            SELECT conversation_id, title, workspace_uris, last_modified_time FROM conversation_summaries
            WHERE trim(title) != '' AND parent_conversation_id = '' AND killed = 0
            ORDER BY last_modified_time DESC LIMIT 200
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        let cutoff = Date().addingTimeInterval(-days * 86_400)
        var results: [RecentSession] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = text(statement, 0), SafeID.session(id) != nil, let title = text(statement, 1),
                  let cwd = Self.folder(text(statement, 2) ?? ""), let modified = text(statement, 3).flatMap(Self.date),
                  modified > cutoff else { continue }
            results.append(RecentSession(sessionId: id, name: title.trimmingCharacters(in: .whitespaces), cwd: cwd,
                                         lastActive: modified, agent: AntigravityAgent.id))
        }
        return results
    }

    /// The first workspace folder of a `["file:///…"]` list.
    static func folder(_ uris: String) -> String? {
        guard let data = uris.data(using: .utf8), let list = try? JSONSerialization.jsonObject(with: data) as? [String],
              let first = list.first, let url = URL(string: first), url.isFileURL else { return nil }
        return url.path
    }

    /// Its times: "2026-11-28 07:43:51.299933+00:00".
    static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SSSSSSZZZZZ", "yyyy-MM-dd HH:mm:ssZZZZZ"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    private func text(_ statement: OpaquePointer?, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }
}

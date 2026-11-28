import Foundation
import Testing
@testable import AgentDE

/// Antigravity CLI 1.5.18's conversation logs, shaped like a real one (text replaced).
@Suite("Antigravity")
struct AntigravityTests {
    static let id = "ec3ea926-7491-47a4-9e21-20e7513c516a"

    func appData() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-\(UUID().uuidString)")
        let logs = dir.appendingPathComponent("brain/\(Self.id)/.system_generated/logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let lines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-28T05:44:22Z","content":"<USER_REQUEST>\nFind the flaky login test\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-11-27T21:44:22-08:00.\n</ADDITIONAL_METADATA>"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-28T05:44:22Z","model":"gemini-4-neon-high","input_tokens":10669,"cache_read_tokens":0,"output_tokens":22,"content":""}"#,
            #"{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-28T05:44:30Z","model":"gemini-4-neon-high","output_tokens":40,"content":"It's the timezone in the mock clock."}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: logs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        return dir
    }

    @Test func readsYourRequestsAndItsRepliesWithoutMetadata() throws {
        let dir = try appData()
        defer { try? FileManager.default.removeItem(at: dir) }
        let format = AntigravityTranscript(appDataDir: dir)
        let url = try #require(format.url(session: Self.id, cwd: "/"))
        let entries = try Data(contentsOf: url).split(separator: 0x0A).enumerated().compactMap { format.entry(Data($1), order: $0) }
        #expect(entries.map(\.text) == ["Find the flaky login test", "It's the timezone in the mock clock."])
        #expect(entries.map(\.role) == [.you, .agent])
        #expect(entries.first?.timestamp != nil)
        #expect(format.url(session: "0000-unknown", cwd: "/") == nil)
        #expect(AntigravityAgent(transcripts: format).lastReply(session: Self.id, cwd: "/") == "It's the timezone in the mock clock.")
    }

    @Test func resumesItsConversation() {
        let agent = AntigravityAgent()
        #expect(agent.command(for: TabModel.agent(AntigravityAgent.id, cwd: "/tmp")) == "agy")
        #expect(agent.command(for: TabModel.agent(AntigravityAgent.id, cwd: "/tmp", session: Self.id)) == "agy --conversation \(Self.id)")
        #expect(agent.command(for: TabModel.agent(AntigravityAgent.id, cwd: "/tmp", session: "x; rm -rf ~")) == "agy")
    }
}

@Suite("Antigravity Recent")
struct AntigravityRecentTests {
    /// Its conversation index (Antigravity CLI 1.5.18's columns): titled top-level conversations are listed, with
    /// their folder; untitled ones (a quick `agy -p`) and sub-conversations aren't.
    @Test func titledConversationsAreListed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-recent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let stamp = { (d: Date) -> String in
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSS"; return f.string(from: d) + "+00:00"
        }
        let sql = """
            CREATE TABLE conversation_summaries (conversation_id text, title text NOT NULL DEFAULT '', workspace_uris text NOT NULL,
              parent_conversation_id text NOT NULL DEFAULT '', killed numeric NOT NULL DEFAULT false, last_modified_time datetime NOT NULL);
            INSERT INTO conversation_summaries VALUES ('a629019a-d037-4471-9c46-670f587e1b5c', 'Join AgentDE Devenv Workstream', '["file:///Users/u/scratch"]', '', 0, '\(stamp(now))');
            INSERT INTO conversation_summaries VALUES ('ec3ea926-7491-47a4-9e21-20e7513c516a', '', '["file:///Users/u/probe"]', '', 0, '\(stamp(now))');
            INSERT INTO conversation_summaries VALUES ('11111111-2222-3333-4444-555555555555', 'A sub-task', '["file:///Users/u/scratch"]', 'a629019a-d037-4471-9c46-670f587e1b5c', 0, '\(stamp(now))');
            INSERT INTO conversation_summaries VALUES ('66666666-7777-8888-9999-000000000000', 'Long ago', '["file:///Users/u/scratch"]', '', 0, '\(stamp(now.addingTimeInterval(-40 * 86_400)))');
            """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        task.arguments = [dir.appendingPathComponent("conversation_summaries.db").path, sql]
        try task.run()
        task.waitUntilExit()
        let sessions = AntigravitySessionScanner(appDataDir: dir).scan(days: 14)
        #expect(sessions.map(\.name) == ["Join AgentDE Devenv Workstream"])
        #expect(sessions.first?.cwd == "/Users/u/scratch" && sessions.first?.agent == AntigravityAgent.id)
    }
}

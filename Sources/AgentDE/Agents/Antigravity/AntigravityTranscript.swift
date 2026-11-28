import Foundation

/// Antigravity CLI's conversations: `~/.gemini/antigravity-cli/brain/<conversation id>/.system_generated/logs/
/// transcript.jsonl`, one step per line. Your turns are `USER_INPUT` steps (your text inside `<USER_REQUEST>`,
/// with metadata after it); its replies are `PLANNER_RESPONSE` steps.
struct AntigravityTranscript: TranscriptFormat {
    var appDataDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity-cli")

    func url(session: String, cwd: String) -> URL? {
        guard let id = SafeID.session(session) else { return nil }
        let file = appDataDir.appendingPathComponent("brain/\(id)/.system_generated/logs/transcript.jsonl")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    private static let userMarker = Data("\"type\":\"USER_INPUT\"".utf8)
    private static let agentMarker = Data("\"type\":\"PLANNER_RESPONSE\"".utf8)

    func entry(_ line: Data, order: Int) -> SearchEntry? {
        let user = line.range(of: Self.userMarker) != nil
        guard user || line.range(of: Self.agentMarker) != nil,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              var text = object["content"] as? String else { return nil }
        if user {
            // Only what you typed: the request, not the metadata Antigravity adds around it.
            guard let open = text.range(of: "<USER_REQUEST>"), let close = text.range(of: "</USER_REQUEST>", range: open.upperBound..<text.endIndex)
            else { return nil }
            text = String(text[open.upperBound..<close.lowerBound])
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let date = (object["created_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        return SearchEntry(role: user ? .you : .agent, text: trimmed, lower: trimmed.lowercased(), timestamp: date, order: order)
    }
}

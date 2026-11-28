import AgentDEKit
import Foundation

/// Google's Antigravity CLI (`agy`). A tab resumes its conversation (`agy --conversation <id>`); a new tab learns the
/// id from Antigravity's hooks (`conversationId`), which also give it a status dot (`make register-agent-status`).
struct AntigravityAgent: Agent {
    static let shared = AntigravityAgent()
    static let id = "antigravity"
    /// Where its conversations are read from (tests point it elsewhere).
    var transcripts = AntigravityTranscript()

    let definition = AgentDefinition(id: AntigravityAgent.id, name: "Antigravity", command: "agy", tools: [
        .init(id: "rewind", label: "Rewind", symbol: "arrow.uturn.backward", command: "/rewind", help: "Roll back to an earlier message (/rewind)"),
        .init(id: "compact", label: "Compact", symbol: "rectangle.compress.vertical", command: "/compact", help: "Compact the conversation (/compact)"),
    ], prompt: ">", symbol: "sparkle")

    func command(for tab: TabModel) -> String? {
        "agy" + (SafeID.session(tab.agentSession).map { " --conversation \($0)" } ?? "")
    }

    var actions: [AgentAction] { (definition.tools ?? []).compactMap(AgentAction.init) }
    var transcript: TranscriptFormat? { transcripts }
    func sessionScanner() -> SessionScanner? { AntigravitySessionScanner() }

    func lastReply(session: String, cwd: String) -> String? {
        guard let url = transcripts.url(session: session, cwd: cwd), let data = try? Data(contentsOf: url) else { return nil }
        for (order, line) in data.split(separator: 0x0A).enumerated().reversed() {
            if let entry = transcripts.entry(Data(line), order: order), entry.role == .agent { return String(entry.text.prefix(300)) }
        }
        return nil
    }
}

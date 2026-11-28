import AgentDEKit
import Foundation

/// OpenAI's Codex CLI. Tabs resume their thread (`codex resume <id>`); the id comes from its status hook.
///
/// Tabs run it with `--no-daemon`. Otherwise Codex hands the session to its shared background server, which starts
/// MCP servers and hooks outside the tab, with the environment of whichever tab first started it: the workstream
/// server, agentde-msg and the status hook then can't tell which tab they're in. Codex versions from before the
/// shared server don't have the flag; the app checks once per launch which one is installed.
struct CodexAgent: Agent {
    static let shared = CodexAgent()
    static let id = "codex"

    let definition = AgentDefinition(id: CodexAgent.id, name: "Codex", command: "codex", tools: [
        .init(id: "rewind", label: "Rewind", symbol: "arrow.uturn.backward", keys: "\u{1B}\u{1B}", help: "Edit an earlier message (⌥⌘Z)"),
        .init(id: "compact", label: "Compact", symbol: "rectangle.compress.vertical", command: "/compact", help: "Compact the conversation (/compact)"),
    ], prompt: "›", symbol: AgentIcons.codex)

    func command(for tab: TabModel) -> String? {
        Self.command(session: SafeID.session(tab.agentSession), noDaemon: Self.noDaemon)
    }

    static func command(session: String?, noDaemon: Bool) -> String {
        "codex" + (session.map { " resume \($0)" } ?? "") + (noDaemon ? " --no-daemon" : "")
    }

    private static let noDaemonKey = "codexHasNoDaemon"

    /// Whether Codex's config sends permission requests to its automatic reviewer first (`approvals_reviewer =
    /// "auto_review"`, at the top level): its permission hook then fires for requests you never see.
    static func autoReview(config: String) -> Bool {
        for line in config.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("[") { return false }   // past the top level
            let parts = text.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "approvals_reviewer" {
                // The value up to an inline comment: approvals_reviewer = "auto_review"  # why
                let value = parts[1].split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                return value.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) == "auto_review"
            }
        }
        return false
    }

    static func autoReview(home: String = NSHomeDirectory(), environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        let folder = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.codex"
        return (try? String(contentsOfFile: folder + "/config.toml", encoding: .utf8)).map { autoReview(config: $0) } ?? false
    }

    /// Whether the installed Codex takes `--no-daemon`, as last checked (yes until a check says otherwise).
    static var noDaemon: Bool { UserDefaults.standard.object(forKey: noDaemonKey) as? Bool ?? true }

    /// `codex --help` from a login shell; slow, so off the main thread. Leaves the answer alone when Codex isn't
    /// installed.
    static func checkNoDaemon() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: LoginShell.path)
        task.arguments = LoginShell.arguments("codex --help", interactive: false)
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return }
        // Read while it runs (a full pipe would stall it), and give up after 10 s.
        var data = Data()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async { data = output.fileHandleForReading.readDataToEndOfFile(); read.signal() }
        guard read.wait(timeout: .now() + 10) == .success else { task.terminate(); return }
        task.waitUntilExit()
        let help = String(decoding: data, as: UTF8.self)
        guard help.contains("Usage: codex") else { return }
        UserDefaults.standard.set(help.contains("--no-daemon"), forKey: noDaemonKey)
    }

    var actions: [AgentAction] { (definition.tools ?? []).compactMap(AgentAction.init) }
    func sessionScanner() -> SessionScanner? { CodexSessionScanner() }
    var transcript: TranscriptFormat? { CodexTranscript() }
}

/// What Codex's screen says while its hooks say it needs you. With automatic review, the permission hook fires
/// for every tool call before the reviewer approves it, and the next hook only after the tool finishes, so a long
/// approved command reads as needs-you. Codex's own screen tells: an approval prompt ("Would you like to run the
/// following command?") is a real ask; "Working (2m 10s • esc to interrupt)" without one means it's still at work.
enum CodexScreen {
    static func working(_ lines: [String]) -> Bool {
        let approval = ["Would you like to", "Yes, proceed", "Yes, just this once"]
        if lines.contains(where: { line in approval.contains { line.contains($0) } }) { return false }
        return lines.contains { $0.contains("esc to interrupt") }
    }
}

import Foundation

/// Whether an agent that reports its state through its own hooks (Codex, Antigravity, plugin agents) is reaching
/// AgentDE. Such a tab only counts as running its agent once a hook reports from a process inside the tab; when the
/// agent runs there but nothing arrives, its status, session, workstream and messages all go quietly wrong, so the
/// tab says why instead.
enum AgentHealth {
    enum Problem: Equatable {
        /// Codex started without `--no-daemon`: its shared background server runs the hooks and MCP servers,
        /// outside the tab and with another tab's environment.
        case sharedServer
        /// AgentDE's status hooks aren't in the agent's hook settings.
        case hooksMissing(file: String)
        /// Hooks are set up, yet nothing arrives (Codex runs them only once they're trusted).
        case notReporting(agent: String)

        var title: String {
            switch self {
            case .sharedServer: "Codex isn't running in this tab"
            case .hooksMissing: "Status hooks aren't set up"
            case .notReporting: "No status from the agent"
            }
        }

        var detail: String {
            switch self {
            case .sharedServer:
                "It was started without --no-daemon, so Codex's shared background server runs it: its status, "
                    + "workstream and messages can't tell which tab it's in. Quit it and reopen the session from "
                    + "Recent (AgentDE adds the flag)."
            case .hooksMissing(let file):
                "AgentDE's hooks aren't in \((file as NSString).abbreviatingWithTildeInPath). Run "
                    + "\(AgentHealth.statusScript) --yes in a terminal, then restart the agent."
            case .notReporting(let agent):
                agent == CodexAgent.id
                    ? "Its hooks haven't reported since your last prompt. In Codex, /hooks shows whether AgentDE's are trusted."
                    : "Its hooks haven't reported since your last prompt. Check its hook settings, then restart it."
            }
        }
    }

    /// The script that registers the status hooks, inside this app.
    static var statusScript: String {
        ((Bundle.main.resourcePath ?? "/Applications/AgentDE.app/Contents/Resources") as NSString)
            .appendingPathComponent("register-agent-status.sh").replacingOccurrences(of: " ", with: "\\ ")
    }

    /// Silence counts only after a prompt: Codex runs its hooks (session start included) once a turn begins, so an
    /// agent nobody has written to yet says nothing. Its hooks report within a second or two of a prompt.
    static let grace: TimeInterval = 20

    /// The problem with a tab's agent, given its process's arguments and age, how long ago you sent a prompt there
    /// since it started (nil if you haven't), whether a hook reports from the tab, and whether AgentDE's hooks are
    /// in its settings (nil when unknown).
    static func problem(agent: String, arguments: [String]?, age: TimeInterval, sincePrompt: TimeInterval?, reporting: Bool,
                        hooksFile: String?, hooksRegistered: Bool?, noDaemonSupported: Bool) -> Problem? {
        guard !reporting else { return nil }
        // Known from how it was started, without waiting for a prompt.
        // (Only from arguments actually read: unreadable ones say nothing.)
        if agent == CodexAgent.id, noDaemonSupported, age >= 10, let arguments, !arguments.contains("--no-daemon") { return .sharedServer }
        guard let sincePrompt, sincePrompt >= grace else { return nil }
        if hooksRegistered == false, let hooksFile { return .hooksMissing(file: hooksFile) }
        return .notReporting(agent: agent)
    }

    /// Where an agent keeps the hooks AgentDE registers (`register-agent-status.sh`), for the built-in ones.
    static func hooksFile(agent: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                          home: String = NSHomeDirectory()) -> String? {
        switch agent {
        case CodexAgent.id: (environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.codex") + "/hooks.json"
        case AntigravityAgent.id: home + "/.gemini/config/hooks.json"
        default: nil
        }
    }

    /// Whether `file` has AgentDE's status hooks; nil when it can't be read.
    static func registered(_ file: String) -> Bool? {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
            return FileManager.default.fileExists(atPath: file) ? nil : false
        }
        return text.contains("AGENTDE_STATUS_FILE")
    }
}

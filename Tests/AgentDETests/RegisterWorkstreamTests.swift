import Foundation
import Testing

/// scripts/register-workstream.sh, run against a throwaway home and app.
@Suite("Register workstream")
struct RegisterWorkstreamTests {
    /// Codex starts MCP servers with a trimmed environment, so the server's table passes the tab's variables through;
    /// without them the server can't tell it's in a tab.
    @Test func codexPassesTheTabsVariablesThrough() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/register-workstream.sh")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("register-ws-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), bin = root.appendingPathComponent("bin")
        let app = root.appendingPathComponent("Fake.app/Contents/MacOS")
        for dir in [home.appendingPathComponent(".codex"), bin, app] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        // Stand-ins: the app's server, and a `claude` that accepts `mcp add`.
        for file in [app.appendingPathComponent("workstream-mcp"), bin.appendingPathComponent("claude")] {
            try "#!/bin/sh\nexit 0\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let config = home.appendingPathComponent(".codex/config.toml")
        try "model = \"x\"\n".write(to: config, atomically: true, encoding: .utf8)
        func run() throws {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/zsh")
            task.arguments = [script.path, "--yes"]
            task.environment = ["HOME": home.path, "PATH": "\(bin.path):/usr/bin:/bin",
                                "WORKSTREAM_APP": root.appendingPathComponent("Fake.app").path]
            task.standardOutput = Pipe()
            task.standardError = Pipe()
            try task.run()
            task.waitUntilExit()
            #expect(task.terminationStatus == 0)
        }
        try run()
        try run()   // again: nothing doubled
        let text = try String(contentsOf: config, encoding: .utf8)
        #expect(text.hasPrefix("model = \"x\"\n"))
        #expect(text.components(separatedBy: "[mcp_servers.workstream]").count == 2)
        #expect(text.contains(#"env_vars = ["WORKSTREAM_TAB_ID", "WORKSTREAM_ID", "WORKSTREAM_EVERYWHERE"]"#))
    }

    /// With agentde-msg in the app, its server goes to Claude Code, Codex (passing the socket's variable) and
    /// Antigravity, with Claude's PostToolUse hook; uninstalling takes all of it back.
    @Test func agentdeMsgIsRegisteredWhereItsServerIsBundled() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/register-workstream.sh")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("register-msg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), bin = root.appendingPathComponent("bin")
        let app = root.appendingPathComponent("Fake.app/Contents/MacOS"), gemini = home.appendingPathComponent(".gemini")
        for dir in [home.appendingPathComponent(".codex"), bin, app, gemini.appendingPathComponent("antigravity-cli"), gemini.appendingPathComponent("config")] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for file in [app.appendingPathComponent("workstream-mcp"), app.appendingPathComponent("agentde-msg"), bin.appendingPathComponent("claude")] {
            try "#!/bin/sh\nexit 0\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try "model = \"x\"\n".write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        try "".write(to: gemini.appendingPathComponent("config/mcp_config.json"), atomically: true, encoding: .utf8)
        func run(_ args: [String]) throws {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/zsh")
            task.arguments = [script.path] + args
            task.environment = ["HOME": home.path, "PATH": "\(bin.path):/usr/bin:/bin", "AGY_DIR": gemini.path,
                                "WORKSTREAM_APP": root.appendingPathComponent("Fake.app").path]
            task.standardOutput = Pipe()
            task.standardError = Pipe()
            try task.run()
            task.waitUntilExit()
            #expect(task.terminationStatus == 0)
        }
        func read(_ path: String) throws -> String { try String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) }
        try run(["--yes"])
        try run(["--yes"])
        #expect(try read(".codex/config.toml").contains("[mcp_servers.agentde-msg]\ncommand = \"\(app.path)/agentde-msg\"\nenv_vars = [\"AGENTDE_MSG_SOCKET\"]"))
        #expect(try read(".codex/config.toml").components(separatedBy: "[mcp_servers.agentde-msg]").count == 2)
        #expect(try read(".gemini/config/mcp_config.json").contains("agentde-msg"))
        let settings = try read(".claude/settings.json")
        #expect(settings.contains("mcp__agentde-msg__*") && settings.contains("agentde-msg\\\" hook"))
        try run(["--uninstall", "--yes"])
        for path in [".codex/config.toml", ".gemini/config/mcp_config.json", ".claude/settings.json"] {
            #expect(!(try read(path)).contains("agentde-msg"))
        }
    }

    /// Without Claude Code installed, its steps are skipped and Codex still gets registered.
    @Test func withoutClaudeTheOtherAgentsStillGetIt() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/register-workstream.sh")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("register-noclaude-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), app = root.appendingPathComponent("Fake.app/Contents/MacOS")
        for dir in [home.appendingPathComponent(".codex"), app] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let server = app.appendingPathComponent("workstream-mcp")
        try "#!/bin/sh\nexit 0\n".write(to: server, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = [script.path, "--yes"]
        task.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "WORKSTREAM_APP": root.appendingPathComponent("Fake.app").path,
                            "AGY_DIR": root.appendingPathComponent("no-agy").path]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        try task.run()
        task.waitUntilExit()
        #expect(task.terminationStatus == 0)
        #expect(try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8).contains("[mcp_servers.workstream]"))
        // Claude Code's settings aren't created for it, and its skipped steps are notes, not changes left to make.
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude").path))
        let again = Process(), out = Pipe()
        again.executableURL = URL(fileURLWithPath: "/bin/zsh")
        again.arguments = [script.path]
        again.environment = task.environment
        again.standardOutput = out
        again.standardError = out
        try again.run()
        let dryRun = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        again.waitUntilExit()
        let left = dryRun.split(separator: "\n").filter { !$0.hasPrefix("Dry run:") && !$0.hasPrefix("Note:") }
        #expect(left.isEmpty, "\(dryRun)")
    }
}

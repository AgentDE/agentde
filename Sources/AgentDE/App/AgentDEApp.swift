import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    private var monitor: AgentMonitor?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppIcons.apply(store.settings.appIcon)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        DebugLog.log("launch \(version), pid \(getpid()), \(store.groups.count) groups, \(store.groups.reduce(0) { $0 + $1.tabs.count }) tabs")
        DebugLog.startWatchdog()
        ShellIntegration.install()
        OpenInViewer.install()
        store.notifier = Notifier(store: store)
        NSApp.activate(ignoringOtherApps: true)
        monitor = AgentMonitor(store: store)
        monitor?.start()
        store.reattachRunningTabs()
        AppRestart.watchForUpdates(store: store)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.store.markSeenVisibleTabs()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting only disconnects: every tab's shell and agent keep running in their holders, and the next
    /// launch reconnects to them.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { .terminateNow }

    func applicationWillTerminate(_ notification: Notification) {
        DebugLog.log("quit")
        store.save()
        store.stopExtensions()
    }
}

/// Starts the app with these native extensions, in order. A build's `main.swift` calls it (the generated one
/// from `extensions.json`, or a workspace's own).
public enum AgentDEMain {
    static var extensions: [AgentDEExtension] = []

    /// Held for the life of the process (see `InstanceLock`).
    private static var lockFD: Int32 = -1

    public static func run(extensions: [AgentDEExtension]) -> Never {
        // A write to a socket or pipe whose other end has gone fails (EPIPE) instead of ending the app: twice a
        // client that gave up during a freeze took the app down with it ("exited due to SIGPIPE"). Tabs' shells
        // get the usual SIGPIPE back from their holder (agentde-pty) before they start.
        signal(SIGPIPE, SIG_IGN)
        switch InstanceLock.acquire(statePath: PtyHost.stateFilePath) {
        case .acquired(let fd):
            lockFD = fd
        case .held:
            _ = NSApplication.shared
            let alert = NSAlert()
            alert.messageText = "\(AppBrand.name) is already running with this state"
            alert.informativeText = "Quit the other copy first. Both would fight over the same tabs. (\(PtyHost.stateFilePath.abbreviatingHome))"
            alert.runModal()
            exit(1)
        case .unavailable:
            DebugLog.log("couldn't open the instance lock beside \(PtyHost.stateFilePath); continuing without it")
        }
        self.extensions = extensions
        AgentDEApp.main()
        exit(0)
    }
}

struct AgentDEApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window(AppBrand.name, id: "main") {
            RootView()
                .environment(delegate.store)
                .frame(minWidth: 760, minHeight: 420)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands { AgentDECommands(store: delegate.store) }

        Settings {
            SettingsView().environment(delegate.store)
        }
    }
}

struct AgentDECommands: Commands {
    let store: Store

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Claude Tab") { store.startTab(agent: ClaudeAgent.id) }.keyboardShortcut("t")
            Button("New Shell Tab") { store.newTab(kind: .shell) }.keyboardShortcut("t", modifiers: [.command, .shift])
            Button("New Codex Tab") { store.startTab(agent: CodexAgent.id) }.keyboardShortcut("t", modifiers: [.command, .option])
            Button("New Antigravity Tab") { store.startTab(agent: AntigravityAgent.id) }
            Button("New File Explorer Tab") { store.newTab(kind: .files) }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("New Group…") { store.newGroup() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Close Tab") { store.closeActiveTab() }.keyboardShortcut("w")
            Button("Reopen Closed Tab") { store.reopenClosedTab() }.keyboardShortcut("t", modifiers: [.command, .option, .shift])
                .disabled(store.closedTabs.isEmpty)
            Button("Rename Tab") { if let id = store.activeTab?.id { store.beginRenamingTab(id) } }.keyboardShortcut("r")
        }
        // The agent in the active tab: its conversation, and the tab's life.
        CommandMenu("Agent") {
            Button("Fork Session into New Tab") { store.runTool("fork") }.keyboardShortcut("f", modifiers: [.command, .option])
            Button("Rewind to an Earlier Message") { store.runTool("rewind") }.keyboardShortcut("z", modifiers: [.command, .option])
            Button("Compact Conversation") { store.runTool("compact") }
            Divider()
            Button("Send Tab to Background") { if let id = store.activeTab?.id { store.sendToBackground(id) } }
                .disabled(store.activeTab == nil)
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find in Tab…") { store.findInTab() }
                .keyboardShortcut("f")
            Button("Find Next") { store.findAgain(backwards: false) }
                .keyboardShortcut("g")
            Button("Find Previous") { store.findAgain(backwards: true) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("Search All Sessions…") { store.paletteOpen = false; store.searchOpen.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
        }
        CommandMenu("Go") {
            Button("Jump To…") { store.searchOpen = false; store.paletteOpen = false; store.focusSidebarSearch() }.keyboardShortcut("k")
            Button("Command Palette…") { store.searchOpen = false; store.paletteOpen.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Next Waiting Tab") { store.jumpToAttention() }.keyboardShortcut("j")
            Divider()
            Button("Next Tab") { store.cycleTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { store.cycleTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Next Group") { store.cycleGroup(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button("Previous Group") { store.cycleGroup(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Divider()
            ForEach(1...9, id: \.self) { n in
                Button("Tab \(n)") { store.selectTab(number: n) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")))
            }
        }
        CommandGroup(after: .appTermination) {
            Button("Restart \(AppBrand.name)") { AppRestart.restart() }
            let outdated = store.outdatedClaudeTabs.count
            Button("Restart Idle Claude Tabs" + (outdated > 0 ? " (\(outdated))" : "")) { store.restartIdleClaudeTabs() }
                .disabled(outdated == 0)
        }
        CommandGroup(replacing: .help) {
            Button("Show Debug Logs") { DebugLog.revealFolder() }
        }
        CommandMenu("Layout") {
            Button("Toggle Sidebar") { store.sidebarVisible.toggle() }.keyboardShortcut("0")
            Button("Viewer Back") { store.stepViewer(1) }.keyboardShortcut("[")
            Button("Viewer Forward") { store.stepViewer(-1) }.keyboardShortcut("]")
            Button("Side Panel") { store.togglePanel() }.keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
            Button("Split Right") { store.split(vertical: false) }.keyboardShortcut("d")
            Button("Split Down") { store.split(vertical: true) }.keyboardShortcut("d", modifiers: [.command, .option])
            Button("Next Pane") { store.cyclePane(1) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Previous Pane") { store.cyclePane(-1) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Close Pane") { if let id = store.activeTab?.id { store.removePane(id) } }
                .keyboardShortcut("w", modifiers: [.command, .option])
            Button("Unsplit") { store.unsplit() }
            ForEach(1...5, id: \.self) { n in
                Button("Side Panel Tab \(n)") { store.showPanelTab(n - 1) }.keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: [.command, .control])
            }
            Button("Show Changes") { store.showChanges() }.keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Open Folder in Finder") { store.openInFinder() }.keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Bigger Text") { store.settings.fontSize = min(store.settings.fontSize + 1, 24) }.keyboardShortcut("=")
            Button("Smaller Text") { store.settings.fontSize = max(store.settings.fontSize - 1, 9) }.keyboardShortcut("-")
        }
    }
}

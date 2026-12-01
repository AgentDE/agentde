import SwiftUI
import AgentDEKit
import Foundation
import Testing
@testable import AgentDE
import SwiftTerm

@Suite("Termi")
struct TermiTests {
    @Test func moodFollowsTheAgents() {
        #expect(TermiMood.of([.working, .needsYou, .none], quietFor: 0) == .needsYou)
        #expect(TermiMood.of([.working, .doneUnseen], quietFor: 0) == .working)
        #expect(TermiMood.of([.doneUnseen, .none], quietFor: 30) == .wandering)
        #expect(TermiMood.of([], quietFor: 120) == .asleep)
    }
}

@Suite("Notifications feed and Termi's popup")
struct NoticeTests {
    @Test func theFeedKeepsTheNewestFirstUpToItsLimit() {
        var feed: [AgentNotice] = []
        for i in 0..<(Store.noticeLimit + 5) {
            feed = Store.adding(AgentNotice(tab: UUID(), kind: i.isMultiple(of: 2) ? .done : .needsYou,
                                            title: "n\(i)", group: "g", body: ""), to: feed)
        }
        #expect(feed.count == Store.noticeLimit)
        #expect(feed.first?.title == "n\(Store.noticeLimit + 4)")
        #expect(feed.last?.title == "n5")
    }

    @Test func termiStandsOverTheSidePanel() {
        #expect(TermiPopup.stay(.needsYou) > TermiPopup.stay(.done))
        #expect(TermiPopup.caption(.needsYou, title: "game_skill") == "game_skill needs you")
        // In the window: centered on the side panel, just above the status bar, inside the right edge.
        let window = CGRect(x: 100, y: 50, width: 1400, height: 900)
        let spot = TermiPopup.frame(window: window, panel: 320, extra: 100)
        #expect(spot.midX == window.maxX - 160 && spot.minY == window.minY + TermiPopup.statusBarHeight + 6)
        #expect(TermiPopup.frame(window: window, panel: 240, extra: 300).maxX <= window.maxX - 6)
        #expect(TermiPopup.caption(.done, title: "game_skill") == "game_skill is done")
    }
}

@Suite("Alert style")
struct AlertStyleTests {
    @Test func eachChoiceRoundTripsThroughItsTwoFlags() {
        for style in AlertStyle.allCases {
            #expect(AlertStyle(banner: style.banner, termi: style.termi) == style)
        }
        #expect(AlertStyle(banner: true, termi: false) == .banner)
        #expect(AlertStyle(banner: false, termi: true) == .termi)
    }
}

@Suite("Process owner")
struct ProcessOwnerTests {
    /// A helper process (an MCP server under an agent under a tab's shell) belongs to that shell's tab; anything
    /// whose ancestry never reaches a tab's shell belongs to none.
    @Test func aProcessBelongsToTheTabWhoseShellItRunsUnder() {
        let tab = UUID()
        let parents: [pid_t: pid_t] = [400: 300, 300: 200, 200: 100, 100: 1, 900: 1]
        #expect(ProcessTree.owner(of: 400, shells: [200: tab], parent: { parents[$0] }) == tab)
        #expect(ProcessTree.owner(of: 200, shells: [200: tab], parent: { parents[$0] }) == tab)
        #expect(ProcessTree.owner(of: 900, shells: [200: tab], parent: { parents[$0] }) == nil)
    }
}

@Suite("Side panel and notifications")
@MainActor
struct SidePanelTabsTests {
    static func tab(_ id: String, trailing: Bool = false) -> SidePanelTab {
        SidePanelTab(id: id, title: id, symbol: "circle", view: AnyView(EmptyView()), trailing: trailing)
    }

    /// Extensions' tabs come first unless trailing; the core has Files and Changes (Notifications moved to the status bar).
    @Test func tabsKeepAFixedOrder() {
        let tabs = Store.panelTabs(extensions: [Self.tab("workstream"), Self.tab("activity"), Self.tab("messages", trailing: true)],
                                   core: [Self.tab("files"), Self.tab("changes")])
        #expect(tabs.map(\.id) == ["workstream", "activity", "files", "changes", "messages"])
    }

    /// Titles when they fit the panel's width, icons when they don't.
    @Test func theTabBarShowsIconsWhenTitlesDontFit() {
        let five = ["Workstream", "Activity", "Files", "Changes", "Messages"]
        #expect(SidePanel.compact(titles: five, width: 240))
        #expect(SidePanel.compact(titles: five, width: 320))
        #expect(!SidePanel.compact(titles: five, width: 420))
        #expect(!SidePanel.compact(titles: ["Files", "Changes"], width: 240))
    }

    /// The bell counts notices that came after the feed was last opened.
    @Test func unreadCountsNoticesSinceTheFeedWasOpened() {
        let t = Date(timeIntervalSince1970: 1_000)
        let notices = [AgentNotice(tab: UUID(), kind: .done, title: "a", group: "g", body: "", date: t.addingTimeInterval(20)),
                       AgentNotice(tab: UUID(), kind: .needsYou, title: "b", group: "g", body: "", date: t)]
        #expect(Store.unread(notices, seenAt: nil) == 2)
        #expect(Store.unread(notices, seenAt: t.addingTimeInterval(10)) == 1)
        #expect(Store.unread(notices, seenAt: t.addingTimeInterval(30)) == 0)
    }

}

@Suite("Agent health")
struct AgentHealthTests {
    /// Silence counts only once a prompt was sent a while ago (Codex's hooks run when a turn starts), and never for
    /// an agent that reports.
    @Test func silenceCountsAfterAPrompt() {
        func check(_ agent: String, _ args: [String]?, age: TimeInterval = 60, prompt: TimeInterval? = 30, reporting: Bool = false,
                   registered: Bool? = true) -> AgentHealth.Problem? {
            AgentHealth.problem(agent: agent, arguments: args, age: age, sincePrompt: prompt, reporting: reporting,
                                hooksFile: "/h/hooks.json", hooksRegistered: registered, noDaemonSupported: true)
        }
        #expect(check("codex", ["codex"], age: 5, prompt: nil) == nil)
        #expect(check("codex", ["codex"], reporting: true) == nil)
        // A fresh Codex nobody has written to yet is quiet by design (seen live: no hook runs before the first turn).
        #expect(check("codex", ["codex", "--no-daemon"], age: 300, prompt: nil) == nil)
        #expect(check("codex", ["codex", "--no-daemon"], prompt: 5) == nil)
        // Arguments it couldn't read aren't taken as a missing --no-daemon.
        #expect(AgentHealth.problem(agent: "codex", arguments: nil, age: 60, sincePrompt: nil, reporting: false, hooksFile: nil,
                                    hooksRegistered: true, noDaemonSupported: true) == nil)
        // Codex on its shared server (the case that broke game_skill_codex): named, with the fix.
        #expect(check("codex", ["codex"]) == .sharedServer)
        #expect(check("codex", ["codex", "resume", "019a", "--no-daemon"]) == .notReporting(agent: "codex"))
        #expect(check("antigravity", ["agy"], registered: false) == .hooksMissing(file: "/h/hooks.json"))
        #expect(check("antigravity", ["agy"], registered: nil) == .notReporting(agent: "antigravity"))
        // Old Codex without the flag: not a shared-server problem.
        #expect(AgentHealth.problem(agent: "codex", arguments: ["codex"], age: 60, sincePrompt: 30, reporting: false, hooksFile: nil,
                                    hooksRegistered: nil, noDaemonSupported: false) == .notReporting(agent: "codex"))
    }

    @Test func hookFilesAndProcessArguments() {
        #expect(AgentHealth.hooksFile(agent: "codex", environment: [:], home: "/u") == "/u/.codex/hooks.json")
        #expect(AgentHealth.hooksFile(agent: "codex", environment: ["CODEX_HOME": "/c"], home: "/u") == "/c/hooks.json")
        #expect(AgentHealth.hooksFile(agent: "antigravity", environment: [:], home: "/u") == "/u/.gemini/config/hooks.json")
        #expect(AgentHealth.hooksFile(agent: "claude", environment: [:], home: "/u") == nil)
        // KERN_PROCARGS2: argc, the executable's path, padding, then the arguments (and the environment after).
        var bytes: [UInt8] = withUnsafeBytes(of: Int32(3)) { Array($0) }
        bytes += Array("/usr/local/bin/codex".utf8) + [0, 0, 0]
        for a in ["codex", "resume", "--no-daemon", "HOME=/u"] { bytes += Array(a.utf8) + [0] }
        #expect(ProcessTree.parseProcArgs(bytes) == ["codex", "resume", "--no-daemon"])
        // This test's own process, read live.
        #expect(ProcessTree.arguments(of: getpid())?.isEmpty == false)
        #expect(ProcessTree.snapshot()[getpid()]?.name.isEmpty == false)
    }

    /// Codex with automatic review: its permission hook fires for every tool call the reviewer then approves, which
    /// kept the tab amber while it worked. A needs-you counts only once it has stood 20 s.
    @Test func codexAutoReviewNeedsYouSettles() {
        #expect(CodexAgent.autoReview(config: "model = \"x\"\napprovals_reviewer = \"auto_review\"\n[projects.\"/a\"]\n"))
        #expect(!CodexAgent.autoReview(config: "[profiles.x]\napprovals_reviewer = \"auto_review\"\n"))
        #expect(!CodexAgent.autoReview(config: "approvals_reviewer = \"user\"\n"))
        #expect(CodexAgent.autoReview(config: "approvals_reviewer = \"auto_review\"   # reviews first\n"))
        let now = Date()
        var report = HookStatus.Report(state: "needs-you", pid: 42, written: now.addingTimeInterval(-5))
        #expect(HookStatus.status(of: report, now: now, settle: 20) == "busy")
        #expect(HookStatus.status(of: report, now: now, settle: 0) == "waiting")
        report.written = now.addingTimeInterval(-25)
        #expect(HookStatus.status(of: report, now: now, settle: 20) == "waiting")
        #expect(HookStatus.status(of: HookStatus.Report(state: "idle", pid: 42, written: now), now: now, settle: 20) == "idle")
    }

    /// Lines from a real Codex screen (Nov 28): a long approved command shows "Working … esc to interrupt", which
    /// is work, not an ask; an approval prompt is a real ask even with the spinner text around.
    @Test func codexScreenTellsWorkFromAnAsk() {
        let working = ["• Called agentde-msg.read", "• Working (9m 42s • esc to interrupt)",
                       "  └ Tip: Use /statusline to configure which items appear in the status line.",
                       "› Ask Codex to do anything", "  GPT-6.1-Sol high fast · Working · Approve for me · weekly 96% left"]
        #expect(CodexScreen.working(working))
        let asking = ["  Would you like to run the following command?", "  $ rm -rf build", "› 1. Yes, proceed (y)",
                      "  2. Yes, and don't ask again for this command", "  3. No, and tell Codex what to do differently (esc)"]
        #expect(!CodexScreen.working(asking))
        #expect(!CodexScreen.working(asking + working))
        #expect(!CodexScreen.working(["› Ask Codex to do anything"]))
    }

    /// A `codex exec` the tab's Codex started runs under it and inherits its status file: its reports aren't the
    /// tab's agent's (seen live: its session replaced the tab's, and a message to the tab was stranded).
    @Test func aNestedAgentIsntTheTabsAgent() {
        let processes: [pid_t: ProcessTree.Info] = [
            100: .init(parent: 1, terminal: 0, name: "zsh"), 200: .init(parent: 100, terminal: 0, name: "codex"),
            300: .init(parent: 200, terminal: 0, name: "zsh"), 400: .init(parent: 300, terminal: 0, name: "codex")]
        #expect(!AgentMonitor.isNested(200, named: "codex", in: processes))
        #expect(AgentMonitor.isNested(400, named: "codex", in: processes))
        #expect(!AgentMonitor.isNested(400, named: "agy", in: processes))
    }
}


/// Codex turns mouse reporting on, and took ⌘-clicks on links for itself (opening its own preview pane). A press on a
/// link now stays out of the app, and the view opens the link; other clicks still reach the app.
@Suite("Link clicks") @MainActor
struct LinkClickTests {
    final class Probe: NSObject, TerminalViewDelegate {
        var sent: [UInt8] = []
        var opened: [String] = []
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func send(source: TerminalView, data: ArraySlice<UInt8>) { sent += data }
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) { opened.append(link) }
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    @Test func aClickOnALinkStaysOutOfTheApp() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 240))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        let probe = Probe()
        view.terminalDelegate = probe
        // The app asks for the mouse (as Codex does), then prints a link (OSC 8) and plain text on the first row.
        view.feed(text: "\u{1b}[?1000h\u{1b}[?1006h\u{1b}]8;;file:///tmp/A-gummy.webp\u{1b}\\A Gummy\u{1b}]8;;\u{1b}\\ and plain text")
        let cell = CGSize(width: view.bounds.width / CGFloat(view.getTerminal().cols), height: view.bounds.height / CGFloat(view.getTerminal().rows))
        func click(col: Int, _ modifiers: NSEvent.ModifierFlags = .command) {
            let point = CGPoint(x: (CGFloat(col) + 0.5) * cell.width, y: view.bounds.height - 0.5 * cell.height)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers, timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                type == .leftMouseDown ? view.mouseDown(with: event) : view.mouseUp(with: event)
            }
        }
        click(col: 2)
        #expect(probe.opened == ["file:///tmp/A-gummy.webp"])
        #expect(probe.sent.isEmpty)
        click(col: 20)                 // ⌘-click off a link: still not the app's (⌘ is AgentDE's)
        #expect(probe.opened.count == 1 && probe.sent.isEmpty)
        click(col: 20, [])
        #expect(!probe.sent.isEmpty)   // an ordinary click still reaches the app
    }
}

/// A full-screen program hides the cursor around every redraw: the caret is hidden in place, never removed from the
/// view (removing it stalled the main thread with many terminals open).
@Suite("Cursor") @MainActor
struct CursorTests {
    @Test func theCaretIsHiddenInPlace() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.feed(text: "hi")
        let caret = view.subviews.count
        view.feed(text: "\u{1b}[?25l")
        #expect(view.subviews.count == caret)
        view.feed(text: "\u{1b}[?25h\u{1b}[?25l\u{1b}[?25h")
        #expect(view.subviews.count == caret)
    }
}


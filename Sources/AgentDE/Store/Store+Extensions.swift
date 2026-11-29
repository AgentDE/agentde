import AppKit
import SwiftUI

/// The app as native extensions see it (`AgentDEHost`), and the helpers that call their hooks.
extension Store: AgentDEHost {
    var allTabs: [TabInfo] { groups.flatMap { group in group.tabs.map { info($0, in: group) } } }

    var allGroups: [GroupInfo] { groups.map { GroupInfo(id: $0.id, name: $0.name, folder: $0.dir) } }

    func tabInfo(_ id: UUID) -> TabInfo? {
        guard let (g, t) = locate(id) else { return nil }
        return info(groups[g].tabs[t], in: groups[g])
    }

    func info(_ tab: TabModel, in group: GroupModel) -> TabInfo {
        let rt = runtime[tab.id]
        return TabInfo(id: tab.id, groupID: group.id, kind: tab.kind, agentID: tab.agentID, folder: tab.cwd, groupFolder: group.dir, title: title(for: tab),
                       agentSession: agentSession(of: tab), agentPresent: rt?.agentPresent ?? false, state: rt?.state ?? .none,
                       viewerItem: tab.viewerItem, lastActive: tab.lastActiveAt, turnStartedAt: turnStartedAt[tab.id])
    }

    /// The agent session a tab runs. None yet for a fork that hasn't started: it holds its parent's id until
    /// Claude gives it its own.
    func agentSession(of tab: TabModel) -> String? {
        if tab.forkOnStart == true { return nil }
        return tab.agentSession.flatMap(SafeID.session)
    }

    var activeTabID: UUID? { activeTab?.id }
    var liveSessions: Set<String> { liveSessionIds }
    func viewerOpens(_ item: String) -> Int { viewerOpenCounts[item] ?? 0 }
    func viewerLastOpened(_ item: String) -> Date? { viewerOpenedAt[item] }
    var animations: Bool { settings.animations && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }


    /// Types for an extension (an answer, say). A message (ending in Return) into an agent never lands on a
    /// prompt the agent is waiting on, like a permission dialog, where its keys would pick an option; and a
    /// draft you're writing is stashed first (Claude's Ctrl+S), or the message isn't sent.
    /// How long after your last keystroke in a tab AgentDE waits before typing a message into it.
    static let typingQuietPeriod: TimeInterval = 10

    @discardableResult
    func type(_ text: String, into tab: UUID, byYou: Bool) -> Bool {
        guard let model = self.tab(tab) else { return false }
        guard text.hasSuffix("\r"), agent(of: model) != nil else { return terminals.typeIntoTerminal(tab, text) }
        if runtime[tab]?.state == .needsYou { return false }
        // You typed here moments ago: you may be mid-sentence, and keys would interleave with the message.
        if !byYou, let last = terminals.session(tab)?.lastUserInputAt, Date().timeIntervalSince(last) < Self.typingQuietPeriod { return false }
        if hasDraft(model) {
            guard let stash = agent(of: model)?.definition.stash, !stash.isEmpty,
                  terminals.session(tab)?.acceptsInput == true else { return false }
            terminals.sendKey(tab, Array(stash.utf8))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in _ = self?.terminals.typeIntoTerminal(tab, text) }
            return true
        }
        return terminals.typeIntoTerminal(tab, text)
    }

    @discardableResult
    func openTab(agent agentID: String?, in group: UUID, folder: String?, title: String?) -> UUID? {
        guard let id = agentID.map({ newAgentTab($0, in: group, cwd: folder) }) ?? newTab(kind: .shell, in: group, cwd: folder)
        else { return nil }
        if let title, let (g, t) = locate(id) {
            groups[g].tabs[t].customTitle = title
            if agentID.flatMap(Agents.byID)?.namesSessions == true { groups[g].tabs[t].sessionName = title }
            scheduleSave()
        }
        return id
    }

    func value(_ key: String, tab: UUID, for ext: AgentDEExtension) -> String? {
        guard let (g, t) = locate(tab) else { return nil }
        return groups[g].tabs[t].extensionData?[ext.id + "." + key]
    }

    func setValue(_ value: String?, _ key: String, tab: UUID, for ext: AgentDEExtension) {
        guard let (g, t) = locate(tab), groups[g].tabs[t].extensionData?[ext.id + "." + key] != value else { return }
        var data = groups[g].tabs[t].extensionData ?? [:]
        data[ext.id + "." + key] = value
        groups[g].tabs[t].extensionData = data.isEmpty ? nil : data
        scheduleSave()
    }

    func settingsData(for ext: AgentDEExtension) -> Data? {
        settings.extensionSettings?[ext.id].map { Data($0.utf8) }
    }

    func setSettingsData(_ data: Data?, for ext: AgentDEExtension) {
        var all = settings.extensionSettings ?? [:]
        all[ext.id] = data.map { String(decoding: $0, as: UTF8.self) }
        settings.extensionSettings = all.isEmpty ? nil : all
    }

    func showProblem(_ message: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }

    var configDirectory: URL { URL(fileURLWithPath: AppBrand.configDirectory) }

    func tab(owningProcess pid: pid_t) -> UUID? { ProcessTree.owner(of: pid, shells: terminals.shellPids) }

    // MARK: Calling hooks

    func startExtensions() {
        ViewerLinks.rules = [ViewerLinks.claude] + linkRules
        Theme.all = Theme.builtIn + themeDefinitions
        GroupPalette.all = GroupPalette.builtIn + paletteDefinitions
        for ext in extensions { ext.start(host: self) }
    }

    func stopExtensions() {
        for ext in extensions { ext.stop() }
    }

    /// Sessions running anywhere on this Mac, after each registry poll.
    func updateLiveSessions(_ live: Set<String>) {
        if live != liveSessionIds { liveSessionIds = live }
        for ext in extensions { ext.liveSessionsChanged(live) }
    }

    func agentSessionsChanged() {
        for ext in extensions { ext.agentSessionsChanged() }
    }

    /// Whether any extension wants this tab's attention ring.
    /// What the tab's agent said its work is doing, while it's idle (`DeclaredStatus`).
    func declaredStatus(_ id: UUID) -> DeclaredStatus? {
        guard !extensions.isEmpty, let state = runtime[id]?.state, state == .none || state == .doneUnseen,
              let info = tabInfo(id) else { return nil }
        return extensions.lazy.compactMap { $0.declaredStatus(info) }.first
    }

    /// The state a tab shows: its own, except that an idle agent whose work is blocked shows as needing you, and
    /// one that's waiting on a run doesn't show as done.
    func shownState(_ id: UUID) -> AgentState {
        let state = self.state(id)
        switch declaredStatus(id)?.state {
        case .blocked: return .needsYou
        case .waiting: return state == .doneUnseen ? .none : state
        default: return state
        }
    }

    func wantsAttention(_ tab: TabModel) -> Bool {
        guard !extensions.isEmpty, let info = tabInfo(tab.id) else { return false }
        return extensions.contains { $0.wantsAttention(info) }
    }

    func launchEnvironment(for tabID: UUID) -> [String: String] {
        guard let info = tabInfo(tabID) else { return [:] }
        return extensions.reduce(into: [:]) { env, ext in env.merge(ext.launchEnvironment(for: info)) { $1 } }
    }

    /// The side panel's tabs for a terminal tab: the extensions' (Workstream, say), then Files and Changes.
    func sidePanelTabs(for tab: TabModel) -> [SidePanelTab] {
        guard tab.kind != .files, tab.kind != .command, let info = tabInfo(tab.id) else { return [] }
        return Self.panelTabs(extensions: extensions.flatMap { $0.sidePanelTabs(for: info) }, core: [
            SidePanelTab(id: "files", title: "Files", symbol: "folder", view: AnyView(FilesPanel(tab: tab))),
            SidePanelTab(id: "changes", title: "Changes", symbol: "plusminus", view: AnyView(ChangesPanel(tab: tab))),
        ])
    }

    /// Extensions' tabs before the core's, except those marked `trailing`, which go after: in extension order.
    static func panelTabs(extensions: [SidePanelTab], core: [SidePanelTab]) -> [SidePanelTab] {
        extensions.filter { !$0.trailing } + core + extensions.filter(\.trailing)
    }

    /// Whether a tab shows its side panel: what the user chose (⌥⌘I), else shown when an extension adds a tab
    /// to it (the workstream), else hidden.
    func panelVisible(_ tab: TabModel) -> Bool {
        guard tab.kind != .files, tab.kind != .command else { return false }
        if let hidden = tab.panelHidden { return !hidden }
        guard let info = tabInfo(tab.id) else { return false }
        return extensions.contains { !$0.sidePanelTabs(for: info).isEmpty }
    }

    var linkRules: [LinkRule] { extensions.flatMap(\.linkRules) }
    var themeDefinitions: [ThemeDefinition] { extensions.flatMap(\.themes) }
    var paletteDefinitions: [PaletteDefinition] { extensions.flatMap(\.palettes) }
}

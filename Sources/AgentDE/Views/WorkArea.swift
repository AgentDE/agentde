import SwiftUI

/// The selected group's content: its active tab.
struct WorkArea: View {
    @Environment(Store.self) private var store

    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if let group = store.selectedGroup, let layout = store.layout(of: group),
               let active = group.tabs.first(where: { $0.id == group.selectedTabID }) ?? group.shownTabs.first {
                SplitArea(group: group, layout: layout, active: active).id(group.id)
            } else if let group = store.selectedGroup, let active = group.tabs.first(where: { $0.id == group.selectedTabID }) ?? group.shownTabs.first {
                TabPane(tab: active).id(group.id)
            } else {
                WithTabStrip { EmptyGroupView() }
            }
        }
        // The group's color line, above the tab strip, across the whole width (over the side panel too).
        .overlay(alignment: .top) {
            Rectangle().fill(store.selectedGroup.map { Color(nsColor: store.groupColor($0)) } ?? theme.border).frame(height: 2)
        }
    }
}

/// A column with the tab strip above its content.
struct WithTabStrip<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(Store.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            TabStrip()
            content
        }
    }
}

struct TabPane: View {
    let tab: TabModel
    /// In a split: only the viewer and terminal; the split shows the tab strip and side panel once.
    var embedded = false
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    @State private var dragViewerHeight: Double?
    @State private var viewerDragStart: Double?
    @State private var dragPanelWidth: Double?
    @State private var panelDragStart: Double?
    @State private var panelOverlay = false

    var body: some View {
        if embedded {
            if tab.kind == .files || tab.kind == .command {
                terminalStack
            } else {
                GeometryReader { geo in mainColumn(height: geo.size.height) }
            }
        } else if tab.kind == .files || tab.kind == .command {
            WithTabStrip { terminalStack.tabDropZones(tab.id) }
        } else {
            GeometryReader { geo in
                let showPanel = store.panelVisible(tab)
                let narrow = geo.size.width < 760
                HStack(spacing: 0) {
                    WithTabStrip { mainColumn(height: geo.size.height).tabDropZones(tab.id) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showPanel {
                        if narrow {
                            PanelStrip(tab: tab) { panelOverlay.toggle() }
                        } else {
                            let width = panelWidth(available: geo.size.width)
                            ResizeHandle(axis: .horizontal) { delta in
                                if panelDragStart == nil { panelDragStart = width }
                                dragPanelWidth = clampPanel(panelDragStart! - delta, available: geo.size.width)
                            } onEnd: {
                                if let dragPanelWidth { store.setPanelWidth(tab.id, dragPanelWidth) }
                                dragPanelWidth = nil
                                panelDragStart = nil
                            }
                            panel.frame(width: width)
                        }
                    }
                }
                .overlay(alignment: .trailing) {
                    if showPanel, narrow, panelOverlay {
                        panel
                            .frame(width: min(300, geo.size.width - 48))
                            .background(theme.window)
                            .shadow(color: .black.opacity(0.3), radius: 12, x: -2)
                            .padding(.trailing, 28)
                    }
                }
            }
        }
    }

    private var panel: some View { SidePanel(tab: tab) }

    private func clampPanel(_ width: Double, available: CGFloat) -> Double {
        min(max(width, 240), max(240, min(560, Double(available) * 0.5)))
    }

    private func panelWidth(available: CGFloat) -> Double {
        clampPanel(dragPanelWidth ?? tab.panelWidth ?? 320, available: available)
    }

    /// The viewer (when it shows something) above the chat, with a divider between them.
    @ViewBuilder private func mainColumn(height: CGFloat) -> some View {
        if let item = tab.viewerItem {
            if tab.viewerExpanded == true {
                ViewerArea(tab: tab, item: item)
            } else {
                let limit = max(120, Double(height) - 160)
                let viewerHeight = min(max(dragViewerHeight ?? tab.viewerHeight ?? Double(height) * 0.45, 120), limit)
                VStack(spacing: 0) {
                    ViewerArea(tab: tab, item: item).frame(height: viewerHeight)
                    ResizeHandle(axis: .vertical) { delta in
                        if viewerDragStart == nil { viewerDragStart = viewerHeight }
                        dragViewerHeight = min(max(viewerDragStart! + delta, 120), limit)
                    } onEnd: {
                        if let dragViewerHeight { store.setViewerHeight(tab.id, dragViewerHeight) }
                        dragViewerHeight = nil
                        viewerDragStart = nil
                    }
                    terminalStack
                }
            }
        } else {
            terminalStack
        }
    }

    /// The tab's terminal, or File Explorer.
    @ViewBuilder private var terminalStack: some View {
        if tab.kind == .files {
            FileExplorerView(tab: tab).id(tab.id)
        } else {
            terminalPane
        }
    }

    private var terminalPane: some View {
        TerminalPane(tab: tab, store: store)
            .id(tab.id)
            .padding(.leading, 10)
            .padding(.top, 6)
            .background(Color(nsColor: Theme.resolve(store.settings.theme, dark: TerminalSession.isDark(store.settings)).terminalBackground))
            .overlay(alignment: .topTrailing) {
                HStack(alignment: .top, spacing: 0) {
                    if let problem = store.agentProblems[tab.id] { AgentProblemChip(problem: problem).padding(.top, 6).padding(.trailing, 6) }
                    if store.settings.chatTools, let actions = store.agent(of: tab)?.actions, !actions.isEmpty { ChatTools(tab: tab, actions: actions) }
                    else if store.agentProblems[tab.id] != nil { Spacer().frame(width: 6) }
                }
            }
            .overlay {
                if store.restartingClaude.contains(tab.id) || store.claudeComingBack[tab.id] != nil {
                    LoadingCover(symbol: "arrow.clockwise", title: "Restarting Claude", detail: "Same session, newest version")
                        .transition(.opacity)
                } else if store.reconnectingTabs.contains(tab.id) {
                    LoadingCover(symbol: "arrow.triangle.2.circlepath", title: "Reconnecting", detail: "Picking up where it left off")
                        .transition(.opacity)
                } else if let name = store.resumingTabs[tab.id] {
                    LoadingCover(symbol: "clock.arrow.circlepath", title: "Resuming \(name)", detail: "Loading the conversation") {
                        store.resumingTabs[tab.id] = nil
                        store.terminals.focus(tab.id)
                    }
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: store.restartingClaude.contains(tab.id) || store.claudeComingBack[tab.id] != nil
                       || store.reconnectingTabs.contains(tab.id) || store.resumingTabs[tab.id] != nil)
    }
}

/// A thin divider that resizes what's beside it; reports the drag distance (down or right is positive).
struct ResizeHandle: View {
    let axis: Axis
    let onDrag: (Double) -> Void
    let onEnd: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(hovering ? theme.border : Color.clear)
            .frame(width: axis == .horizontal ? 5 : nil, height: axis == .vertical ? 5 : nil)
            // A full point, so it shows even where both sides are the same black.
            .overlay { Rectangle().fill(theme.border).frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil) }
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside { (axis == .vertical ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in onDrag(Double(axis == .vertical ? value.translation.height : value.translation.width)) }
                .onEnded { _ in onEnd() })
    }
}

/// The side panel folded to a strip on a narrow window: the tab's status, and a ring when an extension wants
/// attention.
private struct PanelStrip: View {
    let tab: TabModel
    let action: () -> Void
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                StatusDot(state: store.shownState(tab.id), animated: store.animations, size: 6)
                if store.wantsAttention(tab) { AskRing(size: 10) }
                Spacer()
            }
            .padding(.top, 10)
            .frame(width: 28)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(theme.sidebar.opacity(0.55))
        .overlay(alignment: .leading) { Rectangle().fill(theme.border).frame(width: 0.5) }
        .hint("Show the side panel")
    }
}

private struct EmptyGroupView: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 14) {
            AppLogo(size: 96, wiggleOnHover: true)
            if store.selectedGroup == nil {
                Text("Make a group for a folder you work in").font(.system(size: 15, weight: .medium)).foregroundStyle(theme.text)
                Button("New Group…  ⌘⇧N") { store.newGroup() }.controlSize(.large)
            } else {
                Text("Start a tab in this group").font(.system(size: 15, weight: .medium)).foregroundStyle(theme.text)
                HStack(spacing: 10) {
                    Button("Claude  ⌘T") { store.startTab(agent: ClaudeAgent.id) }
                    Button("Shell  ⌘⇧T") { store.newTab(kind: .shell) }
                    Button("Codex  ⌥⌘T") { store.startTab(agent: CodexAgent.id) }
                    Button("Antigravity") { store.startTab(agent: AntigravityAgent.id) }
                    Button("Files  ⌘⇧E") { store.newTab(kind: .files) }
                }
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

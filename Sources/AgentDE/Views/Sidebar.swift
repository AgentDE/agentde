import SwiftUI

struct Sidebar: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                // Room for the window's traffic lights.
                Spacer().frame(width: 66)
                Text(AppBrand.name)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                IconButton(symbol: "sidebar.left", help: "Hide sidebar (⌘0)") { store.sidebarVisible = false }
            }
            .frame(height: 46)
            .padding(.horizontal, 10)

            SidebarSearchField()
                .padding(.horizontal, 10)
                .padding(.bottom, 14)

            HStack {
                Text("Groups").font(.system(size: 11.5, weight: .medium)).foregroundStyle(theme.muted)
                Spacer()
                let activeOnly = store.settings.sidebarActiveOnly
                Button { withAnimation(.snappy(duration: 0.2)) { store.settings.sidebarActiveOnly.toggle() } } label: {
                    Image(systemName: activeOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 12)).foregroundStyle(activeOnly ? theme.text : theme.muted)
                }
                .buttonStyle(.plain)
                .hint(activeOnly ? "Show every tab and Recent" : "Show only tabs active today")
                Button { store.newGroup() } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.muted)
                }
                .buttonStyle(.plain)
                .hint("New group (⌘⇧N)")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 4)

            if !store.sidebarQuery.isEmpty {
                ScrollView { SidebarSearchResults().padding(.horizontal, 8) }
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    let activeOnly = store.settings.sidebarActiveOnly
                    let activeToday = activeOnly ? store.tabsActiveToday() : []
                    ForEach(store.groups) { group in
                        let tabs = activeOnly ? group.tabs.filter { activeToday.contains($0.id) } : group.tabs
                        if !activeOnly || !tabs.isEmpty {
                            GroupRow(group: group)
                            if !(group.collapsed ?? false) {
                                ForEach(tabs.filter { $0.background != true }) { tab in SidebarTabRow(group: group, tab: tab) }
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                BackgroundTabsList(group: group, tabs: tabs.filter { $0.background == true })
                                if store.settings.showRecentSessions, !activeOnly {
                                    RecentSessionsList(group: group)
                                }
                                Spacer().frame(height: 4)
                            }
                        }
                    }
                    if activeOnly, activeToday.isEmpty {
                        Text("No tabs active today")
                            .font(.system(size: 11.5)).foregroundStyle(theme.muted)
                            .padding(.horizontal, 8).padding(.top, 6)
                    }
                }
                .padding(.horizontal, 8)
            }
            }

            Spacer(minLength: 0)
            if let footer = store.extensions.lazy.compactMap({ $0.sidebarFooter() }).first {
                footer
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
            SidebarFooter()
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct GroupRow: View {
    let group: GroupModel
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var dropTarget = false

    var body: some View {
        let selected = group.id == store.selectedGroupID
        let collapsed = group.collapsed ?? false
        // Only a collapsed group shows its tabs' states (as dots), so only it depends on them.
        let states = collapsed ? group.tabs.map { store.shownState($0.id) } : []
        HStack(spacing: 7) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if NSEvent.modifierFlags.contains(.option) { store.toggleAllCollapsed() } else { store.toggleCollapsed(group.id) }
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.muted)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: 14, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hint(collapsed ? "Expand (⌥-click: all groups)" : "Collapse (⌥-click: all groups)")
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(nsColor: store.groupColor(group)))
                .frame(width: 10, height: 10)
            if store.renamingGroupID == group.id {
                RenameField(initial: group.name) { store.renameGroup(group.id, to: $0) }
                    .font(.system(size: 13, weight: .medium))
            } else {
                Text(group.name)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? theme.text : theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if collapsed {
                GroupSummary(states: states, count: group.tabs.count, asking: group.tabs.contains { store.wantsAttention($0) })
            }
            if hovering, store.renamingGroupID != group.id {
                // The group's New tab: a choice of kind, like the tab strip's + (⌘T still starts the default).
                Menu {
                    NewTabItems(groupID: group.id) {
                        if collapsed { withAnimation(.snappy(duration: 0.2)) { store.toggleCollapsed(group.id) } }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(theme.hover))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundStyle(theme.secondary)
                .hint("New tab in \(group.name)")
            }
        }
        .padding(.leading, 2).padding(.trailing, 8)
        .frame(height: 30)
        // Open, its selected tab's row carries the highlight, so the two don't stack.
        .background(RoundedRectangle(cornerRadius: 7).fill(selected && (collapsed || group.tabs.isEmpty) ? theme.selected : hovering ? theme.hover : .clear))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(nsColor: store.groupColor(group)), lineWidth: dropTarget ? 1.5 : 0))
        .activeOutline(selected && (collapsed || group.tabs.isEmpty) && !dropTarget, radius: 7, dashed: true)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { store.renamingGroupID = group.id }
        .onTapGesture { store.selectGroup(group.id) }
        .draggable("group:\(group.id.uuidString)")
        .dropDestination(for: String.self) { items, _ in
            for item in items {
                if item.hasPrefix("tab:"), let id = UUID(uuidString: String(item.dropFirst(4))) {
                    store.moveTab(id, toGroup: group.id)
                } else if item.hasPrefix("group:"), let id = UUID(uuidString: String(item.dropFirst(6))) {
                    store.moveGroup(id, onto: group.id)
                }
            }
            return true
        } isTargeted: { dropTarget = $0 }
        .contextMenu {
            GroupMenu(id: group.id, name: group.name, dir: group.dir, colorIndex: group.colorIndex, collapsed: collapsed,
                      hideRecent: group.hideRecent ?? false)
        }
    }
}

/// A group's right-click menu. Its own view, given only plain values, so it's rebuilt only when one of them changes:
/// rebuilt with the row (on hover, or any state change), the open menu would lose its submenu under the pointer.
private struct GroupMenu: View {
    let id: UUID
    let name: String
    let dir: String
    let colorIndex: Int
    let collapsed: Bool
    let hideRecent: Bool
    @Environment(Store.self) private var store

    var body: some View {
            // The same choices as the tab strip's +.
            Menu("New") {
                NewTabItems(groupID: id)
                Button { store.newWorktreeTab(in: id) } label: { Label("Tab in Worktree…", systemImage: "arrow.triangle.branch") }
                let items = store.extensions.flatMap { $0.newMenuItems(for: GroupInfo(id: id, name: name, folder: dir)) }
                if !items.isEmpty { Divider() }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Button { item.action() } label: { Label(item.title, systemImage: item.symbol ?? "puzzlepiece") }
                }
            }
            Divider()
            Button("Rename") { store.renamingGroupID = id }
            Button("Default Folder…") { store.setGroupFolder(id) }
            Menu("Color") {
                ForEach(0..<8, id: \.self) { i in
                    Button { store.setGroupColor(id, i) } label: {
                        Text((colorIndex == i ? "✓ " : "    ") + GroupPalette.names[i])
                    }
                }
            }
            Button("Startup command…") { store.editStartupCommand(group: id) }
            Divider()
            Button(collapsed ? "Expand" : "Collapse") { withAnimation(.snappy(duration: 0.2)) { store.toggleCollapsed(id) } }
            Button("Collapse or expand all") { withAnimation(.snappy(duration: 0.2)) { store.toggleAllCollapsed() } }
            Button(hideRecent ? "Show recent sessions" : "Hide recent sessions") {
                withAnimation(.snappy(duration: 0.2)) { store.toggleRecentHidden(id) }
            }
            Button(store.olderShown.contains(id) ? "Hide older sessions" : "Show older sessions") {
                withAnimation(.snappy(duration: 0.2)) { store.toggleOlderShown(id) }
            }
            Divider()
            Button("Reveal in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: dir)) }
            Button("Delete group…", role: .destructive) { store.deleteGroup(id) }
    }
}

/// The dots on a collapsed group: what its agents are doing, at a glance.
private struct GroupSummary: View {
    let states: [AgentState]
    let count: Int
    /// A tab in the group has an open question in its workstream.
    var asking = false
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        let working = states.filter { $0 == .working }.count
        let waiting = states.filter { $0 == .needsYou }.count
        let done = states.filter { $0 == .doneUnseen }.count
        HStack(spacing: 2) {
            if asking, waiting == 0 { AskRing(size: 10) }
            if waiting > 0 { StatusDot(state: .needsYou, animated: store.animations, size: 6) }
            if working > 0 { StatusDot(state: .working, animated: store.animations, size: 6) }
            if done > 0 { StatusDot(state: .doneUnseen, size: 6) }
            if working + waiting + done == 0, !asking {
                Text("\(count)").font(.system(size: 11)).foregroundStyle(theme.muted)
            }
        }
    }
}

private struct SidebarTabRow: View {
    let group: GroupModel
    let tab: TabModel
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var dropTarget = false

    var body: some View {
        // Only the tab on screen is highlighted; other groups' remembered tabs look like any other row.
        let active = group.selectedTabID == tab.id && group.id == store.selectedGroupID
        let state = store.shownState(tab.id)
        HStack(spacing: 7) {
            ZStack {
                StatusIcon(name: store.icon(for: tab), state: state, idle: NSColor(theme.muted), animated: store.animations, size: 12)
                if state != .needsYou, store.wantsAttention(tab) { AskRing(size: 13) }
            }
            .frame(width: 14)
            if store.renamingTabID == tab.id {
                RenameField(initial: store.title(for: tab)) { store.renameTab(tab.id, to: $0) }
                    .font(.system(size: 12.5))
            } else {
                Text(store.title(for: tab))
                    .font(.system(size: 12.5, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? theme.text : theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if store.declaredStatus(tab.id) != nil {
                // What its work is doing while the agent's idle: waiting on a run (time left), or blocked; the time
                // left counts down, and it goes when the time's up.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    if let declared = store.declaredStatus(tab.id), declared.state != .done {
                        Text(declared.label(now: context.date))
                            .font(.system(size: 10.5)).monospacedDigit()
                            .foregroundStyle(declared.state == .blocked ? Theme.needsYou : theme.muted)
                            .lineLimit(1).fixedSize()
                            .help(declared.note ?? declared.label(now: context.date))
                    }
                }
            }
            if store.isPinned(tab: tab, in: group.id) {
                Image(systemName: "pin.fill").font(.system(size: 8.5)).foregroundStyle(theme.muted)
            }
            if hovering {
                // The same close as the tab strip's ✕ and ⌘W: an agent tab's agent stops, its conversation is kept.
                Button { store.closeTab(tab.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(theme.hover))
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.secondary)
                .hint(tab.kind == .agent ? "Close & stop agent (⌘W)" : "Close tab (⌘W)")
            }
        }
        .padding(.leading, 30)
        .padding(.trailing, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).fill(active ? theme.selected : hovering ? theme.hover.opacity(0.6) : .clear))
        .activeOutline(active, radius: 6, dashed: true)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { store.beginRenamingTab(tab.id) }
        .onTapGesture { store.selectTab(tab.id) }
        .draggable("tab:\(tab.id.uuidString)")
        // Drop a tab here and it takes this one's place (in this group, or moved from another).
        .dropDestination(for: String.self) { items, _ in
            let tabs = items.filter { $0.hasPrefix("tab:") }
            for item in tabs {
                if let id = UUID(uuidString: String(item.dropFirst(4))), id != tab.id {
                    withAnimation(.snappy(duration: 0.18)) { store.moveTab(id, before: tab.id) }
                }
            }
            return !tabs.isEmpty
        } isTargeted: { dropTarget = $0 }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: store.groupColor(group)), lineWidth: dropTarget ? 1.5 : 0))
        .contextMenu { TabMenu(tab: tab) }
    }
}

private struct SidebarFooter: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Button { store.newGroup() } label: {
                Label("New group", systemImage: "plus").font(.system(size: 12.5))
            }
            .buttonStyle(.plain)
            Spacer()
            SettingsLink {
                Image(systemName: "slider.horizontal.3").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .hint("Settings (⌘,)")
        }
        .foregroundStyle(theme.muted)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// Shared context menu for a tab, used by the sidebar and the tab strip.
struct TabMenu: View {
    let tab: TabModel
    @Environment(Store.self) private var store

    /// Three groups: the tab, its agent, closing. The agent group always has Show Browser Above, so no group is
    /// ever empty and dividers never double up.
    var body: some View {
        Button("Rename") { store.beginRenamingTab(tab.id) }
        if store.pinnableSession(tab) != nil, let group = store.groups.first(where: { $0.tabs.contains { $0.id == tab.id } }) {
            Button(store.isPinned(tab: tab, in: group.id) ? "Unpin" : "Pin to Top") {
                withAnimation(.snappy(duration: 0.2)) { store.togglePinnedTab(tab.id) }
            }
        }
        Button("Show on the Right") { store.showBeside(tab.id, vertical: false) }
        Button("Show Below") { store.showBeside(tab.id, vertical: true) }
        Menu("Move to Group") {
            ForEach(store.groups) { group in
                Button(group.name) { store.moveTab(tab.id, toGroup: group.id) }
            }
        }
        Divider()
        if let actions = store.agent(of: tab)?.actions {
            ForEach(actions) { action in
                Button(action.label) { store.runTool(action, in: tab.id) }.disabled(!store.toolEnabled(action, in: tab))
            }
        }
        Divider()
        if tab.background == true {
            Button("Bring Back") { store.selectTab(tab.id) }
        } else {
            Button("Send to Background") { store.sendToBackground(tab.id) }
        }
        // Named by what happens to the agent: closing an agent tab stops it (the conversation is kept).
        Button(tab.kind == .agent ? "Close & Stop Agent" : "Close Tab") { store.closeTab(tab.id) }
        if tab.agentSession != nil {
            Button("Close & Forget") { store.closeAndForget(tab.id) }
                .help("Close the tab and leave its conversation out of Recent and search (Reopen Closed Tab undoes it)")
        }
    }
}

/// Faded one-click buttons for Claude sessions recently active in this group's folder, then an Older fold for
/// the ones before that. Clicking one resumes it in a new tab. Recent folds away from its header and stays folded.
private struct RecentSessionsList: View {
    let group: GroupModel
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var showAll = false
    @State private var showAllOlder = false

    var body: some View {
        let sessions = store.recentSessions(for: group)
        let pinned = store.pinnedSessions(for: group)
        let showOlder = store.olderShown.contains(group.id)
        let olderCount = store.olderSessions(for: group)?.count ?? 0
        if !sessions.isEmpty || showOlder || !pinned.isEmpty || olderCount > 0 {
            let hidden = group.hideRecent ?? false
            let limit = 6
            VStack(alignment: .leading, spacing: 3) {
                // Pinned sessions sit at the top, always shown, whatever their age.
                ForEach(pinned) { session in
                    RecentSessionPill(session: session, groupID: group.id, pinned: true)
                }
                .padding(.top, pinned.first.map { _ in 4 } ?? 0)
                if !sessions.isEmpty { recent(sessions, hidden: hidden, limit: limit) }
                // Older shows when it's open, under a visible Recent list, or whenever the group has older sessions.
                if showOlder || (!sessions.isEmpty && !hidden) || olderCount > 0 { older(open: showOlder, limit: limit) }
            }
            .padding(.leading, 30)
            .padding(.trailing, 8)
            .transition(.opacity)
        }
    }

    @ViewBuilder private func older(open: Bool, limit: Int) -> some View {
        let older = store.olderSessions(for: group)
        fold(title: "Older", count: older?.count, open: open,
             hint: open ? "Hide older sessions" : "Show sessions from before the last \(Int(store.settings.recentSessionDays)) days") {
            store.toggleOlderShown(group.id)
        }
        if open {
            if let older, !older.isEmpty {
                ForEach(showAllOlder ? older : Array(older.prefix(limit))) { session in
                    RecentSessionPill(session: session, groupID: group.id)
                }
                if older.count > limit { moreButton(showAll: $showAllOlder, extra: older.count - limit) }
            } else {
                Text(older == nil ? "Looking…" : "None").font(.system(size: 10.5))
                    .foregroundStyle(theme.muted.opacity(0.8)).padding(.leading, 11)
            }
        }
    }

    private func fold(title: String, count: Int?, open: Bool, hint: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 7, weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                Text(title).font(.system(size: 10.5, weight: .medium))
                if let count { Text("\(count)").font(.system(size: 10.5)) }
                Spacer()
            }
            .foregroundStyle(theme.muted.opacity(0.8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hint(hint)
    }

    private func moreButton(showAll: Binding<Bool>, extra: Int) -> some View {
        Button(showAll.wrappedValue ? "Show fewer" : "\(extra) more") {
            withAnimation(.snappy(duration: 0.2)) { showAll.wrappedValue.toggle() }
        }
        .buttonStyle(.plain)
        .font(.system(size: 10.5))
        .foregroundStyle(theme.muted.opacity(0.8))
        .padding(.leading, 11)
    }

    @ViewBuilder private func recent(_ sessions: [RecentSession], hidden: Bool, limit: Int) -> some View {
        fold(title: "Recent", count: sessions.count, open: !hidden,
             hint: hidden ? "Show sessions from the last \(Int(store.settings.recentSessionDays)) days" : "Hide recent sessions") {
            store.toggleRecentHidden(group.id)
        }
        .padding(.top, 4)
        if !hidden {
            ForEach(showAll ? sessions : Array(sessions.prefix(limit))) { session in
                RecentSessionPill(session: session, groupID: group.id)
            }
            if sessions.count > limit { moreButton(showAll: $showAll, extra: sessions.count - limit) }
        }
    }
}

private struct RecentSessionPill: View {
    let session: RecentSession
    let groupID: UUID
    var pinned = false
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let live = store.liveSessionIds.contains(session.sessionId)
        Button { store.resumeRecentSession(session, in: groupID) } label: {
            HStack(spacing: 5) {
                Image.icon(live ? "dot.radiowaves.left.and.right"
                      : pinned ? "pin.fill"
                      : session.agent == ClaudeAgent.id ? "arrow.counterclockwise" : Agents.byID(session.agent)?.symbol ?? "arrow.counterclockwise")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(session.name)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(session.lastActive, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    .font(.system(size: 9.5))
                    .opacity(hovering ? 1 : 0)
            }
            .foregroundStyle(theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 21)
            .background(Capsule().fill(theme.hover))
            .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
            .opacity(hovering ? 0.95 : theme.outline != nil ? 1 : 0.5)   // never faded in High contrast
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button(pinned ? "Unpin" : "Pin to Top") {
                withAnimation(.snappy(duration: 0.2)) { store.togglePinned(session, in: groupID) }
            }
            Button("Forget") { withAnimation(.snappy(duration: 0.2)) { store.forget(session.sessionId) } }
            // A session running as a background agent with no tab: stop it here (the conversation is kept).
            if let job = store.liveBackgroundJobs[session.sessionId] {
                Divider()
                Button("Stop Agent") { store.stopLiveBackgroundSession(session, job: job) }
            }
        }
        .help("Resume \(Agents.byID(session.agent)?.name ?? "the") session \(session.name) in a new tab"
              + (live ? " (it's running somewhere else right now)" : ""))
    }
}


/// The sidebar's search box (⌘K): as you type, the list below shows only matching groups, tabs and sessions, then
/// conversations that mention it. Return opens the first match; Esc clears it.
private struct SidebarSearchField: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var bindable = store
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12))
            TextField("Jump to…", text: $bindable.sidebarQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.text)
                .focused($focused)
                .onSubmit { SidebarSearchResults.openFirst(store) }
                .onKeyPress(.escape) {
                    store.sidebarQuery = ""
                    focused = false
                    store.focusActiveTerminal()
                    return .handled
                }
            if store.sidebarQuery.isEmpty {
                Text("⌘K").font(.system(size: 11, design: .monospaced))
            } else {
                Button { store.sidebarQuery = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                    .buttonStyle(.plain)
                    .hint("Clear")
            }
        }
        .foregroundStyle(theme.muted)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.hover))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? theme.secondary.opacity(0.6) : theme.border, lineWidth: focused ? 1 : 0.5))
        .onChange(of: store.sidebarSearchFocus) { _, _ in focused = true }
    }
}

/// What the sidebar shows while searching: groups whose name, tabs or sessions match by name, then the
/// conversations (open tabs and Recent) that mention the words.
private struct SidebarSearchResults: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    struct Match {
        let group: GroupModel
        let tabs: [TabModel]
        let sessions: [RecentSession]
    }

    static func matches(_ store: Store) -> [Match] {
        let q = store.sidebarQuery
        return store.groups.compactMap { group in
            let groupHit = Store.matches(q, [group.name])
            let tabs = group.tabs.filter { groupHit || Store.matches(q, [store.title(for: $0), ($0.cwd as NSString).lastPathComponent]) }
            let pool = store.pinnedSessions(for: group) + store.searchableSessions(for: group)
            let sessions = pool.filter { Store.matches(q, [$0.name]) }
            return tabs.isEmpty && sessions.isEmpty ? nil : Match(group: group, tabs: tabs, sessions: Array(sessions.prefix(8)))
        }
    }

    /// Return in the box: the first tab, else the first session, else the first conversation that mentions it.
    static func openFirst(_ store: Store) {
        let found = matches(store)
        if let tab = found.lazy.flatMap(\.tabs).first {
            store.selectTab(tab.id)
        } else if let match = found.first(where: { !$0.sessions.isEmpty }), let session = match.sessions.first {
            store.resumeRecentSession(session, in: match.group.id)
        } else if let section = store.sidebarSearch.sections.first {
            store.sidebarSearch.open(section)
        } else {
            NSSound.beep()
            return
        }
        store.sidebarQuery = ""
    }

    var body: some View {
        let found = Self.matches(store)
        let named = Set(found.flatMap { $0.tabs.map(\.id.uuidString) + $0.sessions.map(\.sessionId) })
        let mentions = store.sidebarSearch.sections.filter { section in
            switch section.source {
            case .tab(let id): !named.contains(id.uuidString)
            case .recent(let recent): !named.contains(recent.sessionId)
            }
        }
        VStack(alignment: .leading, spacing: 1) {
            ForEach(found, id: \.group.id) { match in
                GroupRow(group: match.group)
                ForEach(match.tabs) { tab in SidebarTabRow(group: match.group, tab: tab) }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(match.sessions) { session in RecentSessionPill(session: session, groupID: match.group.id) }
                }
                .padding(.leading, 30).padding(.trailing, 8)
                Spacer().frame(height: 4)
            }
            if store.sidebarQuery.count >= 3 {
                HStack(spacing: 6) {
                    Text("In conversations").font(.system(size: 11.5, weight: .medium))
                    if let progress = store.sidebarSearch.progress {
                        Text("\(progress.done)/\(progress.total)").font(.system(size: 10.5)).monospacedDigit()
                    }
                }
                .foregroundStyle(theme.muted)
                .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
                ForEach(mentions) { section in MentionRow(section: section) }
                if mentions.isEmpty, store.sidebarSearch.progress == nil {
                    Text(found.isEmpty ? "Nothing matches" : "No other conversations mention it")
                        .font(.system(size: 11.5)).foregroundStyle(theme.muted).padding(.horizontal, 8)
                }
            } else if found.isEmpty {
                Text("Nothing matches by name. Type 3 letters to search conversations too.")
                    .font(.system(size: 11.5)).foregroundStyle(theme.muted).padding(.horizontal, 8)
            }
        }
    }
}

/// A conversation that mentions the search: its tab or session, and the newest matching line.
private struct MentionRow: View {
    let section: SessionSearch.Section
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button {
            store.sidebarSearch.open(section)
            store.sidebarQuery = ""
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(section.color ?? theme.muted).frame(width: 6, height: 6)
                    Text(section.title).font(.system(size: 12.5)).foregroundStyle(theme.text).lineLimit(1)
                    Spacer(minLength: 4)
                    if section.total > 1 { Text("\(section.total)").font(.system(size: 10.5)).foregroundStyle(theme.muted) }
                }
                if let hit = section.hits.first {
                    Text(hit.snippet).font(.system(size: 11)).foregroundStyle(theme.secondary).lineLimit(2)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(section.subtitle)
    }
}

/// A group's tabs sent to the background: still running, listed under a small "Background" header with their
/// status, a click away from coming back.
private struct BackgroundTabsList: View {
    let group: GroupModel
    let tabs: [TabModel]
    @Environment(\.theme) private var theme

    var body: some View {
        if !tabs.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "moon.zzz").font(.system(size: 8.5, weight: .semibold))
                Text("Background").font(.system(size: 10.5, weight: .medium))
                Text("\(tabs.count)").font(.system(size: 10.5))
                Spacer()
            }
            .foregroundStyle(theme.muted.opacity(0.8))
            .padding(.leading, 10)
            .padding(.top, 4)
            .hint("Still running, out of the tab strip. Click one to bring it back")
            ForEach(tabs) { tab in SidebarTabRow(group: group, tab: tab).opacity(0.8) }
        }
    }
}

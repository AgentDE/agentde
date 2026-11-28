import SwiftUI

/// The thin bar at the bottom: the active tab's kind and state, its session, waiting count, and usage limits.
struct StatusBar: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 14) {
            if let tab = store.activeTab {
                let state = store.state(tab.id)
                Label { Text(store.agent(of: tab)?.name ?? tab.kind.label) } icon: { Image.icon(store.icon(for: tab), size: 12) }
                // While idle, what the agent said its work is doing; looked up again as time passes, so the time left
                // counts down and it goes when the time's up.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                if let declared = store.declaredStatus(tab.id) {
                    Text(declared.label(now: context.date) + (declared.note.map { " · " + $0 } ?? ""))
                        .foregroundStyle(declared.state == .blocked ? Theme.needsYou : declared.state == .done ? Theme.doneUnseen : theme.secondary)
                        .lineLimit(1)
                } else {
                switch state {
                case .working: Text("working").foregroundStyle(Theme.working)
                case .needsYou:
                    Text(store.runtime[tab.id]?.waitingFor.map { "needs you · " + Notifier.describeWaiting($0) } ?? "needs you")
                        .foregroundStyle(Theme.needsYou)
                case .doneUnseen: Text("done").foregroundStyle(Theme.doneUnseen)
                case .none: EmptyView()
                }
                }
                }
                if let id = tab.agentSession {
                    Text(String(id.prefix(8)))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .help("\(store.agent(of: tab)?.name ?? "Agent") session \(id)")
                }
            }
            Spacer()
            if let error = store.saveError {
                Button { store.save() } label: {
                    Label("Not saved · Retry", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color(hex: 0xE24B4A))
                }
                .buttonStyle(.plain)
                .hint("\(AppBrand.name) couldn't save its tabs: \(error). Click to try again.")
            }
            let outdated = store.outdatedClaudeTabs.count
            if let note = store.activityNote {
                Text(note).foregroundStyle(theme.muted)
            }
            if let note = store.claudeRestartNote {
                Text(note).foregroundStyle(Theme.doneUnseen)
            } else if outdated > 0 {
                Button { store.restartIdleClaudeTabs() } label: {
                    Label("Claude update · \(outdated) tab\(outdated == 1 ? "" : "s")", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(Theme.doneUnseen)
                }
                .buttonStyle(.plain)
                .hint("Claude Code \(store.installedClaudeVersion ?? "") is installed, but \(outdated) tab\(outdated == 1 ? " runs" : "s run") an older version. "
                      + "Click to restart the idle ones; each keeps its session.")
            }
            if let version = store.updateInstalled {
                Button { AppRestart.restart() } label: {
                    Label("Update installed · Restart", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(Theme.doneUnseen)
                }
                .buttonStyle(.plain)
                .hint("\(AppBrand.name) \(version) is installed. Restarting keeps every tab running.")
            }
            let attention = store.runtime.values.filter { $0.state == .needsYou }.count
            if attention > 0 {
                Button { store.jumpToAttention() } label: {
                    Label("\(attention) waiting · ⌘J", systemImage: "bell")
                        .foregroundStyle(Theme.needsYou)
                }
                .buttonStyle(.plain)
            }
            NotificationsBell()
            ForEach(Array(store.extensions.compactMap { $0.statusBarItem() }.enumerated()), id: \.offset) { $0.element }
        }
        .font(.system(size: 11))
        .foregroundStyle(theme.muted)
        .padding(.horizontal, 14)
        .frame(height: 24)
        .overlay(alignment: .top) { Rectangle().fill(theme.border).frame(height: 0.5) }
    }
}

/// The status bar's bell: how many notices came since you last looked, and the feed in a popover.
private struct NotificationsBell: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var open = false

    var body: some View {
        let unread = Store.unread(store.notices, seenAt: store.noticesSeenAt)
        Button { open.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: unread > 0 ? "bell.badge" : "bell")
                if unread > 0 { Text("\(unread)").monospacedDigit() }
            }
        }
        .buttonStyle(.plain)
        .hint(unread > 0 ? "\(unread) new notification\(unread == 1 ? "" : "s")" : "Notifications")
        .accessibilityLabel(unread > 0 ? "Notifications, \(unread) new" : "Notifications")
        .popover(isPresented: $open, arrowEdge: .top) {
            NotificationsPanel { open = false }
                .environment(store)
                .environment(\.theme, theme)
                .frame(width: 320, height: 380)
                .background(theme.sidebar)
        }
        // Seen when opened, and again when closed, so what arrived while it was open doesn't count as unread.
        .onChange(of: open) { store.noticesSeenAt = Date() }
    }
}

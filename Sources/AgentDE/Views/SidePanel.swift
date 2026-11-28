import AppKit
import SwiftUI

/// The panel beside a terminal tab: the extensions' tabs (Workstream, say), then Files and Changes, with a
/// small switcher on top.
struct SidePanel: View {
    let tab: TabModel
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var width: CGFloat = 320

    static let titleSpacing: CGFloat = 14, iconSpacing: CGFloat = 16, barPadding: CGFloat = 12

    /// Whether the titles don't fit side by side in `width`, so the tabs show their icons instead.
    static func compact(titles: [String], width: CGFloat) -> Bool {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let text = titles.reduce(CGFloat(0)) { $0 + ($1 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }
        return text + titleSpacing * CGFloat(max(titles.count - 1, 0)) + 2 * barPadding > width
    }

    var body: some View {
        let tabs = store.sidePanelTabs(for: tab)
        let current = tabs.first { $0.id == tab.panelTab } ?? tabs.first
        VStack(spacing: 0) {
            // Plain text tabs with an underline, level with the tab strip beside it; their icons when the titles
            // don't fit the panel's width (the title then shows on hover).
            let compact = Self.compact(titles: tabs.map(\.title), width: width)
            HStack(spacing: compact ? Self.iconSpacing : Self.titleSpacing) {
                ForEach(tabs) { item in
                    let selected = item.id == current?.id
                    Group {
                        if compact {
                            Image.icon(item.symbol, size: 13).frame(minWidth: 18)
                        } else {
                            Text(item.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        }
                    }
                        .foregroundStyle(selected ? theme.text : theme.muted)
                        .frame(maxHeight: .infinity)
                        .help(compact ? item.title : "")
                        .overlay(alignment: .bottom) {
                            if selected { Rectangle().fill(theme.text).frame(height: 1.5) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { store.setPanelTab(tab.id, item.id) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { store.setPanelTab(tab.id, item.id) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Self.barPadding)
            .frame(height: store.settings.density == .compact ? 34 : 40)
            .frame(maxWidth: .infinity)
            .background(GeometryReader { geo in Color.clear.onAppear { width = geo.size.width }.onChange(of: geo.size.width) { width = $1 } })
            // A visible rule the underline sits on, so it doesn't just end in black.
            .overlay(alignment: .bottom) { Rectangle().fill(theme.muted.opacity(0.35)).frame(height: 0.5) }
            if let current {
                // Per tab and folder: one tab's Files or Changes state never carries over to another's.
                current.view.id("\(tab.id.uuidString)|\(tab.cwd)|\(current.id)").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // No edge of its own: the resize handle beside it draws the divider.
        .background(theme.sidebar.opacity(0.55))
    }
}

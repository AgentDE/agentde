import AppKit

/// Termi as a notification (Settings → Agents): a small borderless panel at the bottom of AgentDE's window,
/// centered on the side panel just above the status bar, only while some of the window can be seen (he lives
/// there; a banner covers the rest). Amber with a "?" when an agent needs you, blue with a
/// thumbs up when one is done, with which tab it is beside him ("game_skill needs you"). He leaves after a few
/// seconds, or as soon as that tab is seen; a click on him goes to the tab. Nothing is drawn while he's away: the
/// panel is ordered out and its animations removed.
final class TermiPopup {
    /// Termi's own part of the panel; the name label to his left adds its width.
    static let size = CGSize(width: 104, height: 84)
    /// The longest a name label gets before it's cut short.
    static let labelMaxWidth: CGFloat = 240
    /// How long he stays: a question waits longer than a finish.
    static func stay(_ kind: Notifier.Kind) -> TimeInterval { kind == .needsYou ? 12 : 6 }

    private let onClick: (UUID?) -> Void
    private var panel: NSPanel?
    private var view: TermiPopupView?
    private(set) var tab: UUID?
    private var hideWork: DispatchWorkItem?

    init(onClick: @escaping (UUID?) -> Void) { self.onClick = onClick }

    /// Where he stands in AgentDE's window: centered on the side panel's `panel` points at the window's right, his
    /// bottom just above the status bar, and never past the window's right edge.
    static func frame(window: CGRect, panel: CGFloat, extra: CGFloat = 0) -> CGRect {
        let width = size.width + extra
        let x = min(window.maxX - panel / 2 - width / 2, window.maxX - width - 6)
        return CGRect(x: max(window.minX + 6, x), y: window.minY + statusBarHeight + 6, width: width, height: size.height)
    }

    /// The status bar along the window's bottom (`StatusBar`).
    static let statusBarHeight: CGFloat = 24

    /// What the label says: the tab's name, then what happened.
    static func caption(_ kind: Notifier.Kind, title: String) -> String {
        title + (kind == .needsYou ? " needs you" : " is done")
    }

    /// `window`: AgentDE's window (it must be in sight) and its side panel's width.
    func show(_ kind: Notifier.Kind, tab: UUID, title: String, window: (frame: CGRect, panel: CGFloat), animated: Bool) {
        let (panel, view) = self.panel.flatMap { p in self.view.map { (p, $0) } } ?? make()
        self.tab = tab
        let extra = view.show(kind, caption: Self.caption(kind, title: title), animated: animated)
        panel.setFrame(Self.frame(window: window.frame, panel: window.panel, extra: extra), display: true)
        if !panel.isVisible || panel.alphaValue < 1 {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = animated ? 0.2 : 0; panel.animator().alphaValue = 1 }
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stay(kind), execute: work)
    }

    /// Hides him; with a tab, only if he's there for that tab.
    func hide(tab: UUID? = nil) {
        guard let panel, panel.isVisible, tab == nil || tab == self.tab else { return }
        hideWork?.cancel()
        self.tab = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) { [weak self] in
            guard self?.tab == nil else { return }   // shown again meanwhile
            panel.orderOut(nil)
            self?.view?.stop()
        }
    }

    private func make() -> (NSPanel, TermiPopupView) {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        let view = TermiPopupView(frame: CGRect(origin: .zero, size: Self.size))
        view.onClick = { [weak self] in
            let tab = self?.tab
            self?.hide()
            self?.onClick(tab)
        }
        panel.contentView = view
        self.panel = panel
        self.view = view
        return (panel, view)
    }
}

/// Termi at the right (next to the banner), with a "?" bubble over his shoulder when an agent needs you, and a dark
/// pill to his left saying which tab it is.
final class TermiPopupView: NSView {
    var onClick: () -> Void = {}
    let termi = TermiView(unit: 0.36)
    private let bubble = CALayer()
    private let mark = CATextLayer()
    private let pill = NSView()
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(termi)
        bubble.backgroundColor = NSColor.white.cgColor
        bubble.borderColor = NSColor(hex: 0x1B1F27).cgColor
        bubble.borderWidth = 1.5
        bubble.cornerRadius = 7
        mark.string = "?"
        mark.font = NSFont.systemFont(ofSize: 15, weight: .heavy)
        mark.fontSize = 15
        mark.alignmentMode = .center
        mark.foregroundColor = NSColor(hex: 0x1B1F27).cgColor
        mark.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        mark.frame = CGRect(x: 0, y: 1, width: 24, height: 19)
        bubble.addSublayer(mark)
        layer?.addSublayer(bubble)
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor(hex: 0x1B1F27).withAlphaComponent(0.94).cgColor
        pill.layer?.cornerRadius = 12
        pill.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        pill.layer?.borderWidth = 0.5
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        pill.addSubview(label)
        addSubview(pill)
        arrange(extra: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows `kind` with its caption; returns how much wider than Termi's own part the panel must be.
    @discardableResult
    func show(_ kind: Notifier.Kind, caption: String, animated: Bool) -> CGFloat {
        label.stringValue = caption
        // The pill ends just under Termi's left hand; the "?" bubble sits above it.
        let width = max(TermiPopup.size.width, pillWidth + termiWidth - 4)
        let extra = width - TermiPopup.size.width
        setFrameSize(CGSize(width: width, height: TermiPopup.size.height))
        arrange(extra: extra)
        termi.animated = animated
        termi.update(kind == .needsYou ? .needsYou : .done)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubble.isHidden = kind != .needsYou
        CATransaction.commit()
        return extra
    }

    private var termiWidth: CGFloat { termi.size.width + 12 }
    /// The label's width, with room so it isn't cut short, up to the limit.
    private var textWidth: CGFloat { min(ceil(label.intrinsicContentSize.width) + 4, TermiPopup.labelMaxWidth) }
    private var pillWidth: CGFloat { textWidth + 20 }

    /// For a panel `extra` points wider than Termi's own part: the pill on the left, Termi on the right.
    private func arrange(extra: CGFloat) {
        let w = termiWidth, h = termi.size.height + 16
        termi.frame = CGRect(x: extra + TermiPopup.size.width - w, y: 4, width: w, height: h)
        termi.needsLayout = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubble.frame = CGRect(x: termi.frame.minX - 6, y: TermiPopup.size.height - 30, width: 24, height: 22)
        CATransaction.commit()
        let height = label.intrinsicContentSize.height
        pill.isHidden = label.stringValue.isEmpty
        pill.frame = CGRect(x: 0, y: 4 + h / 2 - 12, width: pillWidth, height: 24)
        label.frame = CGRect(x: 10, y: (24 - height) / 2, width: textWidth, height: height)
    }

    /// No animation keeps running while he's away.
    func stop() { termi.animated = false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

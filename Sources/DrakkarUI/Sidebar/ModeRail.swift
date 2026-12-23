import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the mode rail that do not follow Interface font size.
private enum RailMetrics {
    /// Icons are drawn shapes: they keep their size at every Interface font size.
    static let icon: CGFloat = 16
    /// The Workspaces dot sits this far from the button's top and right edges.
    static let dotInset: CGFloat = 4
    /// The dot is cut out of the icon by a ring of the button's own colour.
    static let dotCutout: CGFloat = 2
}

/// The rail of mode buttons at the window's left edge: Workspaces, Sessions and Backlog at the top, the Scratch, Inbox
/// and Git log buttons at the bottom.
///
/// It stays on screen in every mode, also while the side panel is hidden. The Scratch, Inbox and Git log
/// buttons are no modes: the first shows and hides the Scratch window, the others open and close the Inbox and the log
/// over the current mode. A folder without repositories has no Git log, but keeps Scratch and the Inbox.
package final class ModeRail: Surface {
    private weak var project: ProjectStore?
    private let top: [RailButton]
    private let scratch = RailButton(nil, name: ScratchStore.name, icon: .scratch, command: "scratch")
    private let inbox = RailButton(nil, name: "Inbox", icon: .inbox, command: "inbox")
    private let gitLog = RailButton(nil, name: "Git log", icon: .commit, command: "gitlog")
    private var loop: ObservationLoop?

    /// Creates the rail of `project`.
    package init(project: ProjectStore) {
        self.project = project
        top = [
            RailButton(.workspaces, name: "Workspaces", icon: .workspaces, command: "workspaces"),
            RailButton(.sessions, name: "Sessions", icon: .sessions, command: "sessions"),
            RailButton(.backlog, name: "Backlog", icon: .backlog, command: "backlog"),
        ]
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        for button in top {
            guard let mode = button.mode else { continue }
            button.onPick = { [weak project] in project?.viewState.pick(mode) }
            addSubview(button)
        }
        scratch.onPick = { [weak self] in self?.pickScratch() }
        inbox.onPick = { [weak project] in project?.viewState.toggleInbox() }
        gitLog.onPick = { [weak project] in project?.viewState.toggleGitLog() }
        scratch.acceptsClickThrough = true
        addSubview(scratch)
        addSubview(inbox)
        addSubview(gitLog)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let keymap = project.windowApp?.settings.keymap ?? [:]
        let panelShown = !project.viewState.isSidebarHidden
        for button in top {
            guard let mode = button.mode else { continue }
            // The Inbox stands in for the mode while it is open: only its own button is lit.
            let current = project.viewState.mode == mode && !project.viewState.isInboxOpen
            let isFull = panelShown || !mode.hasPanel
            button.selection = current ? (isFull ? .on : .panelHidden) : .off
            button.toolTip = Keymap.tip(button.name, command: button.command, in: keymap)
        }
        renderScratch(of: project, keymap: keymap)
        renderInbox(of: project, keymap: keymap)
        gitLog.selection = project.viewState.isGitLogOpen ? .on : .off
        gitLog.toolTip = Keymap.tip(gitLog.name, command: gitLog.command, in: keymap)
        // The worst status of every place of the project and the ring of an event not seen, as on the project tab,
        // while the list of workspaces is not on screen: shown, its rows tell the same.
        let listShown = project.viewState.mode == .workspaces && panelShown && !project.viewState.isInboxOpen
        let status = listShown ? nil : project.stripStatus
        let unseen = status == nil ? nil : project.stripUnseenEvent
        top.first?.show(dot: status?.dotStyle ?? .hidden, unseen: unseen?.dotStyle, tip: status?.dotTip(unseen: unseen))
        gitLog.isHidden = !project.repository.hasRepositories
        needsLayout = true
    }

    /// Hides the Scratch window in front of this one, else brings it over this one, which stays where it is.
    private func pickScratch() {
        guard let store = project?.windowApp?.scratch else { return }
        let isInFront = Self.isScratch(inFrontOf: window)
        if !isInFront { NSApp.preventWindowOrdering() }
        store.switchShown(isInFront: isInFront)
    }

    private static func isScratch(inFrontOf window: NSWindow?) -> Bool {
        let ordered = NSApp.orderedWindows
        guard let scratch = ordered.firstIndex(where: { $0 is ScratchWindow && $0.isVisible }) else { return false }
        guard let window, let own = ordered.firstIndex(of: window) else { return true }
        return scratch < own
    }

    private func renderScratch(of project: ProjectStore, keymap: [String: String]) {
        let store = project.windowApp?.scratch
        let isShown = store?.isShown == true
        scratch.selection = isShown ? .on : .off
        scratch.toolTip = Keymap.tip(scratch.name, command: scratch.command, in: keymap)
        if let store, !isShown {
            let dot = Self.scratchDot(store.status, unseen: store.unseenEvent)
            scratch.show(
                dot: dot,
                unseen: store.unseenEvent?.dotStyle,
                tip: dot == .hidden ? nil : store.status.dotTip(unseen: store.unseenEvent)
            )
        } else {
            scratch.show(dot: .hidden, unseen: nil)
        }
    }

    private func renderInbox(of project: ProjectStore, keymap: [String: String]) {
        inbox.selection = project.viewState.isInboxOpen ? .on : .off
        inbox.toolTip = Keymap.tip(inbox.name, command: inbox.command, in: keymap)
        // Open, its rows tell the same.
        guard !project.viewState.isInboxOpen, let dot = project.windowApp?.inbox.railDot else {
            inbox.show(dot: .hidden, unseen: nil)
            return
        }
        let style = Self.dotStyle(of: dot.status)
        inbox.show(dot: style, unseen: dot.isUnseen ? style : nil)
    }

    private static func dotStyle(of status: InboxRailDot.Status) -> DotStyle {
        switch status {
        case .error: .error
        case .needsYou: .waiting
        case .working: .working
        case .done: .done
        }
    }

    /// The dot of the Scratch icon while the window is hidden: an agent at rest with nothing unseen wears none.
    static func scratchDot(_ status: AgentStatus, unseen: AgentStatus?) -> DotStyle {
        let isAtRest = status == .idle || status == .stopped || status == .done
        return isAtRest && unseen == nil ? .hidden : status.dotStyle
    }

    override package func layout() {
        super.layout()
        let side = DesignTokens.Size.railButton
        let padding = Metrics.sidebarPadding
        let gap = DesignTokens.Space.s4
        let x = RailButton.leadingInset(railWidth: bounds.width)
        var y = Metrics.tabStripLineTop(height: side)
        for button in top {
            button.frame = NSRect(x: x, y: y, width: side, height: side)
            y += side + gap
        }
        y = bounds.height - padding - side
        if !gitLog.isHidden {
            gitLog.frame = NSRect(x: x, y: y, width: side, height: side)
            y -= side + gap
        }
        inbox.frame = NSRect(x: x, y: y, width: side, height: side)
        y -= side + gap
        scratch.frame = NSRect(x: x, y: y, width: side, height: side)
    }
}

/// The rail at the window's right edge, a mirror of the mode rail: Files, Changes and Ask, which show and hide their
/// panels in one column: Files alone, Changes and Ask each by itself.
///
/// It is on screen in the Workspaces mode. A folder without repositories has no Changes.
package final class PanelRail: Surface {
    private weak var project: ProjectStore?
    private let files = RailButton(nil, name: "Files", icon: .folder, command: "files")
    private let changes = RailButton(nil, name: "Changes", icon: .review, command: "reviewMode")
    private let ask = RailButton(nil, name: "Ask", icon: .ask, command: "ask")
    private var loop: ObservationLoop?

    /// Creates the rail of `project`.
    package init(project: ProjectStore) {
        self.project = project
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.left]
        files.onPick = { [weak project] in project?.viewState.toggleFilesPanel() }
        changes.onPick = { [weak project] in project?.viewState.toggleChangesPanel() }
        ask.onPick = { [weak project] in project?.viewState.toggleAskPanel() }
        addSubview(files)
        addSubview(changes)
        addSubview(ask)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let keymap = project.windowApp?.settings.keymap ?? [:]
        let isCovered = project.viewState.isInboxOpen
        files.selection =
            project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown && !isCovered ? .on : .off
        files.toolTip = Keymap.tip(files.name, command: files.command, in: keymap)
        let showsChanges = project.viewState.isChangesPanelShown && !isCovered
        changes.selection = !showsChanges ? .off : project.viewState.isChangesPanelCovered ? .panelHidden : .on
        changes.toolTip = Keymap.tip(changes.name, command: changes.command, in: keymap)
        changes.isHidden = !project.repository.hasRepositories
        renderAsk(of: project, keymap: keymap, isCovered: isCovered)
        needsLayout = true
    }

    private func renderAsk(of project: ProjectStore, keymap: [String: String], isCovered: Bool) {
        let isShown = project.viewState.isAskPanelShown && !isCovered
        ask.selection = isShown ? .on : .off
        ask.toolTip = Keymap.tip(ask.name, command: ask.command, in: keymap)
        let hasUnseen = !isShown && project.placeGroup.contains { $0.ask.hasUnseenAnswer }
        ask.show(dot: hasUnseen ? .done : .hidden, unseen: nil)
    }

    override package func layout() {
        super.layout()
        let side = DesignTokens.Size.railButton
        // The mirror of the mode rail: as far from the divider, now on the left, as there from its right one.
        let x = bounds.width - side - RailButton.leadingInset(railWidth: bounds.width)
        var y = Metrics.tabStripLineTop(height: side)
        for button in [files, changes, ask] where !button.isHidden {
            button.frame = NSRect(x: x, y: y, width: side, height: side)
            y += side + DesignTokens.Space.s4
        }
    }
}

/// One button of the rail: the mode's icon on a soft square while it is the current mode; the icon of Scratch while
/// its window is shown, of the Inbox and the Git log while they are open.
private final class RailButton: Surface {
    enum Selection {
        case off
        /// The current mode, its panel on screen or a mode without one; Scratch, the Inbox or the Git log while on
        /// screen.
        case on
        /// The current mode with its panel hidden, or Changes while Ask has its column in a low window: a quieter
        /// square.
        case panelHidden
    }

    /// The mode the button picks; `nil` for Scratch, the Inbox, the Git log and the right rail's buttons.
    let mode: WorkMode?
    let name: String
    /// The Keymap command of the button, whose shortcut the tooltip names.
    let command: String
    var onPick: (() -> Void)?
    /// True when a click acts at once while another window has the keyboard; this window comes forward on mouse up,
    /// unless the pick keeps it where it is (`NSApp.preventWindowOrdering()`).
    var acceptsClickThrough = false
    var selection = Selection.off {
        didSet { if selection != oldValue { restyle() } }
    }
    private var hovering = false
    private var hoverArea: NSTrackingArea?
    private let icon: IconView
    private let cutout = Surface()
    private let dot = StatusDotView(diameter: Metrics.dotMedium)

    /// Where a button starts from the rail's outer edge: centred in the rail without its divider.
    static func leadingInset(railWidth: CGFloat) -> CGFloat {
        ((railWidth - 1 - DesignTokens.Size.railButton) / 2).rounded()
    }

    init(_ mode: WorkMode?, name: String, icon: Icon, command: String) {
        self.mode = mode
        self.name = name
        self.command = command
        self.icon = IconView(icon, size: RailMetrics.icon, color: Theme.Color.textBody)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        let cutoutSide = Metrics.dotMedium + RailMetrics.dotCutout * 2
        cutout.cornerRadius = cutoutSide / 2
        cutout.isHidden = true
        [self.icon, cutout, dot].forEach(addSubview)
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the dot of `style`, ringed by `unseen` for an event not seen yet; `tip` is the dot's tooltip.
    func show(dot style: DotStyle, unseen: DotStyle?, tip: String? = nil) {
        dot.style = style
        dot.unseenRing = unseen
        dot.toolTip = tip
        cutout.isHidden = style == .hidden
    }

    private func restyle() {
        let fill: RGBA? =
            switch selection {
            case .on: Theme.Color.surfaceSelected
            case .panelHidden: hovering ? Theme.Color.surfaceSelected : Theme.Color.surfaceSelectedInactive
            case .off: hovering ? Theme.Color.surfaceSelected : nil
            }
        background = fill
        cutout.background = fill ?? Theme.Color.surfaceSidebar
        icon.color = selection == .off && !hovering ? Theme.Color.textBody : Theme.Color.textPrimary
        setAccessibilitySelected(selection != .off)
    }

    override func layout() {
        super.layout()
        let side = RailMetrics.icon
        icon.frame = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let dotSide = Metrics.dotMedium
        dot.frame = NSRect(
            x: bounds.width - RailMetrics.dotInset - dotSide,
            y: RailMetrics.dotInset,
            width: dotSide,
            height: dotSide
        )
        cutout.frame = dot.frame.insetBy(dx: -RailMetrics.dotCutout, dy: -RailMetrics.dotCutout)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        restyle()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        restyle()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { acceptsClickThrough }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { acceptsClickThrough }

    override func mouseDown(with event: NSEvent) {
        onPick?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { name }
    override func accessibilityPerformPress() -> Bool {
        onPick?()
        return true
    }
}

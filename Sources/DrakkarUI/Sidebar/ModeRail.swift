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

/// The rail of mode buttons at the window's left edge: Workspaces, Sessions and Backlog at the top,
/// Review and Files at the bottom, and under them, set apart, the Scratch, Inbox and Git log buttons.
///
/// It stays on screen in every mode, also while the side panel is hidden. The Scratch, Inbox and Git log buttons are
/// no modes: the first shows and hides the Scratch window, the others open and close the Inbox and the log over the
/// current mode. A folder without repositories has neither Review nor Git log, but keeps Scratch and the Inbox.
package final class ModeRail: Surface {
    private weak var project: ProjectStore?
    private let top: [RailButton]
    private let bottom: [RailButton]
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
        bottom = [
            RailButton(.review, name: "Review", icon: .review, command: "reviewMode"),
            RailButton(.files, name: "Files", icon: .folder, command: "files"),
        ]
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        for button in top + bottom {
            guard let mode = button.mode else { continue }
            button.onPick = { [weak project] in project?.pick(mode) }
            addSubview(button)
        }
        scratch.onPick = { [weak project] in project?.app?.scratch.switchShown() }
        inbox.onPick = { [weak project] in project?.toggleInbox() }
        gitLog.onPick = { [weak project] in project?.toggleGitLog() }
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
        let keymap = project.app?.settings.keymap ?? [:]
        let panelShown = !project.isSidebarHidden
        for button in top + bottom {
            guard let mode = button.mode else { continue }
            // The Inbox stands in for the mode while it is open: only its own button is lit.
            let current = project.mode == mode && !project.isInboxOpen
            let isFull = panelShown || !mode.hasPanel
            button.selection = current ? (isFull ? .on : .panelHidden) : .off
            button.toolTip = Keymap.tip(button.name, command: button.command, in: keymap)
        }
        renderScratch(of: project, keymap: keymap)
        renderInbox(of: project, keymap: keymap)
        gitLog.selection = project.isGitLogOpen ? .on : .off
        gitLog.toolTip = Keymap.tip(gitLog.name, command: gitLog.command, in: keymap)
        // The worst status of every place of the project and the ring of an event not seen, as on the project tab,
        // while the list of workspaces is not on screen: shown, its rows tell the same.
        let listShown = project.mode == .workspaces && panelShown && !project.isInboxOpen
        let status = listShown ? nil : project.stripStatus
        top.first?.show(
            dot: status?.dotStyle ?? .hidden,
            unseen: status == nil ? nil : project.stripUnseenEvent?.dotStyle
        )
        bottom.first?.isHidden = !project.repository.hasRepositories
        gitLog.isHidden = !project.repository.hasRepositories
        needsLayout = true
    }

    private func renderScratch(of project: ProjectStore, keymap: [String: String]) {
        let store = project.app?.scratch
        let isShown = store?.isShown == true
        scratch.selection = isShown ? .on : .off
        scratch.toolTip = Keymap.tip(scratch.name, command: scratch.command, in: keymap)
        if let store, !isShown {
            scratch.show(
                dot: Self.scratchDot(store.status, unseen: store.unseenEvent),
                unseen: store.unseenEvent?.dotStyle
            )
        } else {
            scratch.show(dot: .hidden, unseen: nil)
        }
    }

    private func renderInbox(of project: ProjectStore, keymap: [String: String]) {
        inbox.selection = project.isInboxOpen ? .on : .off
        inbox.toolTip = Keymap.tip(inbox.name, command: inbox.command, in: keymap)
        // Open, its rows tell the same.
        guard !project.isInboxOpen, let dot = project.app?.inbox.railDot else {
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
        let x = ((bounds.width - 1 - side) / 2).rounded()
        var y = padding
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
        // A wider gap sets Scratch, the Inbox and the Git log, which are no modes, apart from the mode buttons.
        y -= side + DesignTokens.Space.s12
        for button in bottom.reversed() where !button.isHidden {
            button.frame = NSRect(x: x, y: y, width: side, height: side)
            y -= side + gap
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
        /// The current mode with its panel hidden: a quieter square.
        case panelHidden
    }

    /// The mode the button shows; `nil` for Scratch, the Inbox and the Git log, which open over every mode.
    let mode: WorkMode?
    let name: String
    /// The Keymap command of the button, whose shortcut the tooltip names.
    let command: String
    var onPick: (() -> Void)?
    /// True when a click acts at once while another window has the keyboard, not only bringing this one forward.
    var acceptsClickThrough = false
    var selection = Selection.off {
        didSet { if selection != oldValue { restyle() } }
    }
    private var hovering = false
    private var hoverArea: NSTrackingArea?
    private let icon: IconView
    private let cutout = Surface()
    private let dot = StatusDotView(diameter: Metrics.dotMedium)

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

    /// Shows the dot of `style`, ringed by `unseen` for an event not seen yet.
    func show(dot style: DotStyle, unseen: DotStyle?) {
        dot.style = style
        dot.unseenRing = unseen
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

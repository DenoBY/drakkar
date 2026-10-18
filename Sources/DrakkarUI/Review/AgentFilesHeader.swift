import AppKit
import DrakkarCore
import DrakkarState

/// The row of AGENT FILES in Review's sidebar: chevron, `AGENT FILES 5`, a red dot with the number of files
/// not carried while the section is closed, and Carry agent files on the right, `Carry` when the row is
/// narrow (`Git.dc.html`, "Агентские файлы идут с merge").
///
/// A click on the row opens or closes the section and puts the keyboard here, between CHANGED FILES above
/// and the agent files below.
package final class AgentFilesHeader: Surface {
    /// The row was clicked, or → or Return asked to open it: the owner opens or closes the section.
    var onFold: ((Bool) -> Void)?
    /// Carry agent files.
    var onCarry: (() -> Void)?
    /// ↑ or ↓ leaves the row: the owner moves the keyboard into the section past that edge.
    var onLeave: ((TreeEdge) -> Void)?
    /// Tab asks to go into the diff.
    var onEnterDiff: (() -> Void)?
    /// Keys the row does not use, such as the diff's own keys; true when handled.
    var onOtherKey: ((NSEvent) -> Bool)?
    private(set) var isOpen = false
    /// False while the section is all the list shows (only agent files changed): it stays open, with no
    /// chevron and nothing to click; the texts keep their places.
    var canFold = true {
        didSet {
            chevron.isHidden = !canFold
            showsPointingHand = canFold
        }
    }
    private var fileCount = 0
    private var notCarried = 0
    private let chevron = IconView(.chevronRight, size: ReviewMetrics.chevron, color: Theme.Color.textMuted)
    private let title = TextLabel("AGENT FILES", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let conflictDot = Surface(background: Theme.Color.statusError, cornerRadius: ReviewMetrics.conflictDot / 2)
    private let conflictCount = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.statusError)
    private let carry = ChromeButton(AgentFilesHeader.carryTitle, style: .link)
    /// The width of the link with its whole title, measured once.
    private let carryWidth: CGFloat
    private static let carryTitle = "Carry agent files"
    private static let shortCarryTitle = "Carry"

    init() {
        carry.textFont = DesignTokens.Text.caption.nsFont
        carryWidth = carry.intrinsicContentSize.width
        super.init(cornerRadius: DesignTokens.Radius.sm)
        carry.setAccessibilityLabel(Self.carryTitle)
        carry.onPress = { [weak self] in self?.onCarry?() }
        [chevron, title, count, conflictDot, conflictCount, carry].forEach(addSubview)
        showsPointingHand = true
        setAccessibilityRole(.button)
        setAccessibilityLabel("Agent files")
        show(count: 0, conflicts: 0, isOpen: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows how many agent files changed and how many of them are not carried, open or closed.
    func show(count files: Int, conflicts: Int, isOpen: Bool) {
        let total = "\(files)"
        let marked = isOpen || conflicts == 0 ? "" : "\(conflicts)"
        notCarried = conflicts
        guard total != count.stringValue || marked != conflictCount.stringValue || isOpen != self.isOpen else {
            return
        }
        self.isOpen = isOpen
        fileCount = files
        count.stringValue = total
        conflictCount.stringValue = marked
        conflictDot.isHidden = marked.isEmpty
        conflictCount.isHidden = marked.isEmpty
        chevron.icon = isOpen ? .chevronDown : .chevronRight
        setAccessibilityValue(isOpen ? "open" : "closed")
        needsLayout = true
    }

    /// Shows the row open or closed with the counts it has.
    func fold(_ isOpen: Bool) {
        show(count: fileCount, conflicts: notCarried, isOpen: isOpen)
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s6
        var x = ReviewMetrics.fileRowPadding
        place(chevron, x: x, height: height)
        x += ReviewMetrics.chevron + gap
        place(title, x: x, height: height, width: title.fittingWidth)
        x += title.fittingWidth + ReviewMetrics.filesCountGap
        place(count, x: x, height: height, width: count.fittingWidth)
        x += count.fittingWidth
        if !conflictDot.isHidden {
            x += ReviewMetrics.filesCountGap
            let side = ReviewMetrics.conflictDot
            conflictDot.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
            x += side + DesignTokens.Space.s4
            place(conflictCount, x: x, height: height, width: conflictCount.fittingWidth)
            x += conflictCount.fittingWidth
        }
        let right = bounds.width - ReviewMetrics.fileRowPadding
        let fits = x + ReviewMetrics.filesCountGap + carryWidth <= right
        let wanted = fits ? Self.carryTitle : Self.shortCarryTitle
        if carry.title != wanted { carry.title = wanted }
        let width = carry.intrinsicContentSize.width
        place(carry, x: right - width, height: height, width: width)
    }

    // MARK: - Keyboard

    override package var acceptsFirstResponder: Bool { true }

    private var hasKeyboard: Bool {
        window?.firstResponder === self
    }

    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { background = Theme.Color.surfaceSelected }
        return accepted
    }

    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { background = nil }
        return accepted
    }

    /// Gives the row the keyboard; false when the window keeps it elsewhere.
    @discardableResult
    func takeFocus() -> Bool {
        if hasKeyboard { return true }
        return window?.makeFirstResponder(self) ?? false
    }

    override package func mouseDown(with event: NSEvent) {
        // ⌃-click is a right click, and the row has no menu.
        guard !event.modifierFlags.contains(.control) else { return }
        if canFold { onFold?(!isOpen) }
        takeFocus()
    }

    override package func rightMouseDown(with event: NSEvent) {}

    override package func accessibilityPerformPress() -> Bool {
        guard canFold else { return false }
        onFold?(!isOpen)
        return true
    }

    override package func keyDown(with event: NSEvent) {
        if handleReturnOrTab(event) { return }
        guard let key = event.treeKey else {
            // The diff's own keys work from the row too, as from the trees.
            if onOtherKey?(event) != true { super.keyDown(with: event) }
            return
        }
        move(key)
    }

    /// An arrow on the row, as on a folder: ↑ to CHANGED FILES, ↓ into the open section, → opens, ← closes.
    private func move(_ key: TreeKey) {
        switch key {
        case .up: onLeave?(.top)
        case .down: if isOpen { onLeave?(.bottom) }
        case .right: if isOpen { onLeave?(.bottom) } else if canFold { onFold?(true) }
        case .left: if isOpen, canFold { onFold?(false) }
        case .first, .last: break
        }
    }

    /// Tab and ⇧Tab go into the diff; Return opens or closes the section.
    private func handleReturnOrTab(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return false }
        switch event.specialKey {
        case .tab?, .backTab?: onEnterDiff?()
        case .carriageReturn?, .enter?: if canFold { onFold?(!isOpen) }
        default: return false
        }
        return true
    }
}

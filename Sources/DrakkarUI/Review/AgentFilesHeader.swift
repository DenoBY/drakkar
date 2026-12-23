import AppKit
import DrakkarCore
import DrakkarState

/// The row of SYNCED FILES in the Changes panel: `SYNCED FILES 5`, a red dot with the number of files not
/// carried or not read while the section is closed, then Carry synced files, `Carry` when the row is narrow,
/// and the chevron at the right, as UNVERSIONED has it.
///
/// When the agent files could not be compared at all, the row is `SYNCED FILES` and a red dot with
/// `could not be read` where Carry goes: no chevron, no count, nothing to open.
///
/// A click on the row opens or closes the section. The row takes no keyboard, as UNVERSIONED does not: arrows
/// go from CHANGED FILES straight to the open section's files.
package final class AgentFilesHeader: Surface {
    /// The row was clicked: the owner opens or closes the section.
    var onFold: ((Bool) -> Void)?
    /// Carry synced files.
    var onCarry: (() -> Void)?
    private(set) var isOpen = false
    /// False while the section is all the list shows (only agent files changed): it stays open, with no
    /// chevron and nothing to click; the texts keep their places.
    var canFold = true {
        didSet { updateFold() }
    }
    /// True while the comparison itself failed: the row says `could not be read` and does not open.
    private var isFailed = false
    /// Whether a click opens or closes the section.
    private var folds: Bool { canFold && !isFailed }
    private var fileCount = 0
    private var notCarried = 0
    private let chevron = IconView(.chevronRight, size: ReviewMetrics.chevron, color: Theme.Color.textMuted)
    private let title = TextLabel("SYNCED FILES", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let conflictDot = Surface(background: Theme.Color.statusError, cornerRadius: ReviewMetrics.conflictDot / 2)
    private let conflictCount = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.statusError)
    private let carry = ChromeButton(AgentFilesHeader.carryTitle, style: .link)
    private let failure = TextLabel(
        "could not be read",
        style: DesignTokens.Text.monoSmall,
        color: Theme.Color.textMuted
    )
    /// The width of the link with its whole title, measured once.
    private let carryWidth: CGFloat
    private static let carryTitle = "Carry synced files"
    private static let shortCarryTitle = "Carry"

    init() {
        carry.textFont = DesignTokens.Text.caption.nsFont
        carryWidth = carry.intrinsicContentSize.width
        super.init(cornerRadius: DesignTokens.Radius.sm)
        carry.setAccessibilityLabel(Self.carryTitle)
        carry.onPress = { [weak self] in self?.onCarry?() }
        [chevron, title, count, conflictDot, conflictCount, carry, failure].forEach(addSubview)
        failure.isHidden = true
        showsPointingHand = true
        setAccessibilityRole(.button)
        setAccessibilityLabel("Synced files")
        show(count: 0, conflicts: 0, isOpen: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows how many agent files changed and how many of them are not carried or not read, open or
    /// closed.
    func show(count files: Int, conflicts: Int, isOpen: Bool) {
        let total = "\(files)"
        let marked = isOpen || conflicts == 0 ? "" : "\(conflicts)"
        notCarried = conflicts
        guard
            total != count.stringValue || marked != conflictCount.stringValue || isOpen != self.isOpen || isFailed
        else {
            return
        }
        isFailed = false
        self.isOpen = isOpen
        fileCount = files
        count.stringValue = total
        conflictCount.stringValue = marked
        [count, carry].forEach { $0.isHidden = false }
        failure.isHidden = true
        conflictDot.isHidden = marked.isEmpty
        conflictCount.isHidden = marked.isEmpty
        chevron.icon = isOpen ? .chevronDown : .chevronRight
        setAccessibilityLabel("Synced files")
        setAccessibilityValue(isOpen ? "open" : "closed")
        updateFold()
        needsLayout = true
    }

    /// Shows that the agent files could not be compared: the row stays closed and does not open.
    func showFailed() {
        guard !isFailed else { return }
        isFailed = true
        isOpen = false
        fileCount = 0
        notCarried = 0
        [count, conflictCount, carry].forEach { $0.isHidden = true }
        conflictDot.isHidden = false
        failure.isHidden = false
        setAccessibilityLabel("Synced files could not be read")
        setAccessibilityValue(nil)
        updateFold()
        needsLayout = true
    }

    /// Shows the row open or closed with the counts it has.
    func fold(_ isOpen: Bool) {
        guard !isFailed else { return }
        show(count: fileCount, conflicts: notCarried, isOpen: isOpen)
    }

    private func updateFold() {
        chevron.isHidden = !folds
        showsPointingHand = folds
        // Carry ends before the chevron only while there is one.
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        if isFailed {
            layoutFailed()
            return
        }
        let height = bounds.height
        let gap = DesignTokens.Space.s6
        var x = ReviewMetrics.fileRowPadding
        let chevronX = bounds.width - ReviewMetrics.fileRowTrailing - ReviewMetrics.chevron
        place(chevron, x: chevronX, height: height)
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
        let right = folds ? chevronX - gap : bounds.width - ReviewMetrics.fileRowPadding
        let fits = x + ReviewMetrics.filesCountGap + carryWidth <= right
        let wanted = fits ? Self.carryTitle : Self.shortCarryTitle
        if carry.title != wanted { carry.title = wanted }
        let width = carry.intrinsicContentSize.width
        place(carry, x: right - width, height: height, width: width)
    }

    /// `SYNCED FILES` right under CHANGED FILES with no chevron's room, the red dot and `could not be read`
    /// at the right edge.
    private func layoutFailed() {
        let height = bounds.height
        let padding = ReviewMetrics.fileRowPadding
        place(title, x: padding, height: height, width: title.fittingWidth)
        let width = min(failure.fittingWidth, max(0, bounds.width - padding * 2 - title.fittingWidth))
        let failureX = bounds.width - padding - width
        place(failure, x: failureX, height: height, width: width)
        let side = ReviewMetrics.conflictDot
        let dotX = failureX - DesignTokens.Space.s6 - side
        conflictDot.frame = NSRect(x: dotX, y: (height - side) / 2, width: side, height: side)
    }

    // MARK: - Mouse

    override package func mouseDown(with event: NSEvent) {
        // ⌃-click is a right click, and the row has no menu.
        guard !event.modifierFlags.contains(.control) else { return }
        if folds { onFold?(!isOpen) }
    }

    override package func rightMouseDown(with event: NSEvent) {}

    override package func accessibilityPerformPress() -> Bool {
        guard folds else { return false }
        onFold?(!isOpen)
        return true
    }
}

import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The last line of the Changes panel, one row high: what waits on the left, one button with its menu on the right.
///
/// ``ReviewFinishLine`` says which; an action whose words do not fit is in the menu.
final class ReviewFooter: Surface {
    /// The main action was pressed.
    var onPress: ((ReviewFinishLine.Action) -> Void)?
    /// The main action was pressed while it is off: `Can't merge: dev-1 is offline`.
    var onPressWhileOff: (() -> Void)?
    /// The entries of the menu for the groups given.
    var menuEntries: (([[ReviewFinishLine.Action]]) -> [MenuEntry])?
    /// The one action, its menu's `⌄` joined to it while it has one.
    let button = FooterSplitButton()
    /// Delete of an agent's copy, beside the main action.
    let beside = ChromeButton("", style: .plain)
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let notesDot = TextLabel("●", style: DesignTokens.Text.small, color: Theme.Color.accent)
    private let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private(set) var line: ReviewFinishLine?
    /// How long the button says Copied.
    private static let copiedFor: Duration = .milliseconds(1500)
    private var copied: Task<Void, Never>?

    /// How the main action looks: its words, why it is off, and its tooltip.
    struct Look {
        var title: String
        var isPrimary = false
        var isEnabled = true
        var toolTip: String?
    }

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        beside.textColor = Theme.Color.textMuted
        beside.onPress = { [weak self] in
            guard let action = self?.line?.beside else { return }
            self?.onPress?(action)
        }
        button.main.onPress = { [weak self] in
            guard let action = self?.line?.main else { return }
            self?.onPress?(action)
        }
        button.main.onPressWhileOff = { [weak self] in self?.onPressWhileOff?() }
        button.more.onPress = { [weak self] in self?.showMenu() }
        button.more.toolTip = "More actions"
        button.more.setAccessibilityLabel("More actions")
        [dot, notesDot, label, beside, button].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `line`, its button as `look` says; `besideLook` is the look of ``ReviewFinishLine/beside``.
    func show(_ line: ReviewFinishLine, look: Look, besideLook: Look?) {
        self.line = line
        dot.style =
            switch line.mark {
            case .conflict: .error
            case .stopped: .waiting
            case .merged, .notes: .done
            }
        button.isPrimary = look.isPrimary
        if copied == nil { button.main.title = look.title }
        button.main.isEnabled = look.isEnabled
        button.main.toolTip = look.toolTip
        beside.title = besideLook?.title ?? ""
        beside.isEnabled = besideLook?.isEnabled ?? false
        label.toolTip = line.hint
        dot.toolTip = line.hint
        setAccessibilityLabel(line.hint ?? line.text)
        needsLayout = true
    }

    /// Opens the menu of the button above it.
    func showMenu() {
        guard let window, let entries = menuEntries?(menuGroups), !entries.isEmpty else { return }
        let items = entries.compactMap { entry in
            if case .item(let item) = entry { item } else { nil }
        }
        let width = PopupMenu.width(
            fitting: items,
            in: ReviewMetrics.finishMenuWidth...ReviewMetrics.finishMenuMaxWidth
        )
        button.more.isOn = true
        let anchor = button.convert(button.bounds, to: nil)
        PopupMenu(entries, width: width)
            .show(in: window, anchor: anchor, placement: .aboveTrailing) { [weak self] in
                self?.button.more.isOn = false
            }
    }

    /// The groups of the menu: ``ReviewFinishLine/beside`` too while there is no room for it.
    private var menuGroups: [[ReviewFinishLine.Action]] {
        guard let line else { return [] }
        return line.menu + (line.beside.map { beside.isHidden ? [[$0]] : [] } ?? [])
    }

    override func layout() {
        super.layout()
        guard let line else { return }
        typealias Dims = ReviewMetrics
        let height = Dims.footerButtonHeight
        let top = (bounds.height - height) / 2
        let gap = Dims.footerGap
        let left = DesignTokens.Space.s12
        let room = bounds.width - left * 2
        let besideWidth = line.beside == nil ? 0 : beside.intrinsicContentSize.width
        beside.isHidden = line.beside == nil || button.width(hasMenu: false) + gap + besideWidth > room
        button.hasMenu = !menuGroups.isEmpty
        var right = bounds.width - left
        if !beside.isHidden {
            right -= besideWidth
            beside.frame = NSRect(x: right, y: top, width: besideWidth, height: height)
            right -= gap
        }
        let markWidth = Dims.footerMark
        let width = min(button.width(hasMenu: button.hasMenu), right - left)
        button.frame = NSRect(x: right - width, y: top, width: width, height: height)
        let textX = left + markWidth
        let textRoom = button.frame.minX - gap - textX
        placeText(line, x: textX, room: textRoom)
        for mark in [dot, notesDot] {
            let side = mark === dot ? Metrics.dotMedium : notesDot.fittingWidth
            place(mark, x: left, height: bounds.height, width: side)
        }
        dot.isHidden = label.isHidden || line.mark == .notes
        notesDot.isHidden = label.isHidden || line.mark != .notes
    }

    /// The words left of the button: the count of notes goes first, then a text that only says there is nothing yet;
    /// any other shortens.
    private func placeText(_ line: ReviewFinishLine, x: CGFloat, room: CGFloat) {
        label.stringValue = line.text + (line.notes > 0 ? " · " + plural(line.notes, "note") : "")
        if label.fittingWidth > room { label.stringValue = line.text }
        label.isHidden = room <= 0 || line.goesWhenTight && label.fittingWidth > room
        place(label, x: x, height: bounds.height, width: max(0, min(label.fittingWidth, room)))
    }

    /// Says Copied on the button for a moment when it is the one that copied, at its usual width.
    func flashCopied() {
        guard line?.main == .copyNotes else { return }
        copied?.cancel()
        let title = button.main.title
        button.main.title = "Copied"
        copied = Task { [weak self] in
            try? await Task.sleep(for: Self.copiedFor)
            guard !Task.isCancelled, let self else { return }
            copied = nil
            button.main.title = title
            needsLayout = true
        }
    }
}

/// `Merge into develop… | ⌄`: one control, the main action on the left, its menu on the right; the `⌄` stays lit while
/// the menu is open, so the menu shows where it came from.
package final class FooterSplitButton: Surface {
    package let main = ChromeButton("", style: .plain)
    package let more = ChromeButton(icon: .chevronDown, style: .toolbar)
    private let divider = Surface(background: Theme.Color.borderControl)

    /// Filled with the accent: the action the line waits for.
    package var isPrimary = false {
        didSet { if isPrimary != oldValue { restyle() } }
    }
    /// Shows the `⌄`.
    package var hasMenu = true {
        didSet { if hasMenu != oldValue { restyle() } }
    }

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        more.iconSize = ReviewMetrics.splitChevronIcon
        more.joinedSide = .leading
        restyle()
        [main, more, divider].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func restyle() {
        border = isPrimary ? nil : Theme.Color.borderControl
        main.style = isPrimary ? .primary : .plain
        main.textColor = isPrimary ? nil : Theme.Color.textPrimary
        main.joinedSide = hasMenu ? .trailing : nil
        more.style = isPrimary ? .primary : .toolbar
        more.isHidden = !hasMenu
        divider.isHidden = isPrimary || !hasMenu
        needsLayout = true
    }

    /// Its width with the main action whole.
    func width(hasMenu: Bool) -> CGFloat {
        main.intrinsicContentSize.width + (hasMenu ? ReviewMetrics.splitChevronWidth + seam : 0)
    }

    /// Two filled halves stand a point apart; two outlined ones have a line between them.
    private var seam: CGFloat { isPrimary ? ReviewMetrics.primarySplitGap : 0 }

    override package func layout() {
        super.layout()
        let chevron = hasMenu ? ReviewMetrics.splitChevronWidth : 0
        main.frame = NSRect(
            x: 0,
            y: 0,
            width: bounds.width - chevron - (hasMenu ? seam : 0),
            height: bounds.height
        )
        divider.frame = NSRect(x: bounds.width - chevron, y: 0, width: Metrics.borderWidth, height: bounds.height)
        let part = NSRect(x: bounds.width - chevron, y: 0, width: chevron, height: bounds.height)
        // Inside the border, so the lit fill keeps the control's outline.
        more.frame = isPrimary ? part : part.insetBy(dx: Metrics.borderWidth, dy: Metrics.borderWidth)
    }
}

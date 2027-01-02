import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The last line of the Changes panel, one row high: what waits on the left, one button with its menu on the right, or
/// none.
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
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let lock = IconView(.lock, size: ReviewMetrics.footerLock, color: Theme.Color.textMuted)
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
        button.main.onPress = { [weak self] in
            guard let action = self?.line?.main else { return }
            self?.onPress?(action)
        }
        button.main.onPressWhileOff = { [weak self] in self?.onPressWhileOff?() }
        button.more.onPress = { [weak self] in self?.showMenu() }
        button.more.toolTip = "More actions"
        button.more.setAccessibilityLabel("More actions")
        [dot, notesDot, lock, label, button].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `line`, its button as `look` says.
    func show(_ line: ReviewFinishLine, look: Look) {
        self.line = line
        dot.style =
            switch line.mark {
            case .conflict: .error
            case .stopped: .waiting
            case .merged, .notes, .readOnly: .done
            }
        label.color = line.mark == .readOnly ? Theme.Color.textMuted : Theme.Color.textBody
        button.isHidden = line.main == nil
        button.isPrimary = look.isPrimary
        if copied == nil { button.main.title = look.title }
        button.main.isEnabled = look.isEnabled
        button.main.toolTip = look.toolTip
        label.toolTip = line.hint
        dot.toolTip = line.hint
        setAccessibilityLabel(line.hint ?? line.text ?? "")
        needsLayout = true
    }

    /// Opens the menu of the button above it.
    func showMenu() {
        guard let window, let entries = menuEntries?(line?.menu ?? []), !entries.isEmpty else { return }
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

    override func layout() {
        super.layout()
        guard let line else { return }
        typealias Dims = ReviewMetrics
        let height = Dims.footerButtonHeight
        let top = (bounds.height - height) / 2
        let gap = Dims.footerGap
        let left = DesignTokens.Space.s12
        button.hasMenu = !line.menu.isEmpty
        let right = bounds.width - left
        let markWidth = Dims.footerMark
        let width = min(button.width(hasMenu: button.hasMenu), right - left)
        button.frame = NSRect(x: right - width, y: top, width: width, height: height)
        let isReadOnly = line.mark == .readOnly
        let textX = left + (isReadOnly ? Dims.footerLock + gap : markWidth)
        let textRoom = (button.isHidden ? right : button.frame.minX - gap) - textX
        placeText(line, x: textX, room: textRoom)
        for mark in [dot, notesDot] {
            let side = mark === dot ? Metrics.dotMedium : notesDot.fittingWidth
            place(mark, x: left, height: bounds.height, width: side)
        }
        place(lock, x: left, height: bounds.height)
        lock.isHidden = !isReadOnly
        dot.isHidden = label.isHidden || line.mark == .notes || isReadOnly
        notesDot.isHidden = label.isHidden || line.mark != .notes
    }

    /// The words left of the button: the count of notes goes first, then the text shortens.
    private func placeText(_ line: ReviewFinishLine, x: CGFloat, room: CGFloat) {
        let text = line.text ?? ""
        label.stringValue = text + (line.notes > 0 ? " · " + plural(line.notes, "note") : "")
        if label.fittingWidth > room { label.stringValue = text }
        label.isHidden = room <= 0 || text.isEmpty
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

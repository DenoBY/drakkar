import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of Update project.
private enum UpdateMetrics {
    static let width = Scale.length(460)
    /// Body `padding: 14px 16px 4px`, 10 between parts, 6 between the mode cards.
    static let top = Scale.length(14)
    static let bottom = Scale.length(4)
    static let gap = Scale.length(10)
    static let cardGap = Scale.length(6)
    static let headRow = Scale.length(22)
    /// A mode card: `padding: 8px 10px`, ring 14 two points down, two 18-point lines.
    static let cardPadding = Scale.size(width: 10, height: 8)
    static let ring: CGFloat = 14
    static let ringTop = Scale.length(2)
    static let ringDot: CGFloat = 6
    static let line = Scale.length(18)
}

/// Update project ⌥⌘T: merge or rebase the upstream into the branch.
@MainActor
enum UpdateDialog {
    static func make(store: UpdateStore, onUpdate: @escaping () -> Void, onCancel: @escaping () -> Void) -> DialogView {
        let body = UpdateBody(store: store)
        let cancel = ChromeButton("Cancel", style: .plain, onPress: onCancel)
        let update = ChromeButton("Update", style: .primary)
        update.onPress = onUpdate
        let dialog = DialogView(
            title: store.project.repositoryName.map { "Update \($0)" } ?? "Update project",
            width: UpdateMetrics.width,
            body: body,
            hint: [.confirm("update"), .cancel],
            buttons: [cancel, update]
        )
        dialog.onCancel = onCancel
        dialog.onDefault = onUpdate
        body.onRender = { [weak dialog] in
            update.isEnabled = store.canUpdate
            update.title = store.phase == .updating ? "Updating…" : "Update"
            update.toolTip = store.operation == nil ? nil : OperationText.updateHint
            dialog?.bodyDidResize()
        }
        // The body rendered before it had this: a store read already shows on Update at once.
        body.onRender?()
        return dialog
    }
}

private final class UpdateBody: FlippedView, DialogBody {
    var onRender: (() -> Void)?
    private let store: UpdateStore
    private let title = BranchTitle()
    private let cards: [ModeCard]
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private var loop: ObservationLoop?

    init(store: UpdateStore) {
        self.store = store
        cards = UpdateMode.allCases.map(ModeCard.init(mode:))
        super.init(frame: .zero)
        for card in cards {
            card.onClick = { [weak store] in store?.mode = card.mode }
        }
        addSubview(title)
        cards.forEach(addSubview)
        addSubview(note)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        let branch = store.branch ?? "HEAD"
        let upstream = store.upstream ?? "upstream"
        let counts =
            store.phase == .loading
            ? "" : "↓\(store.behind) incoming · ↑\(store.ahead) yours" + (store.isFetching ? " · fetching…" : "")
        title.show(
            branch: branch,
            arrow: " ← ",
            target: upstream,
            summary: GitFormat.text(counts, DesignTokens.Text.monoSmall.nsFont, Theme.Color.textMuted)
        )
        let mine = GitText.count(store.ahead, "commit")
        for card in cards {
            let note =
                card.mode == .merge
                ? (store.ahead > 0
                    ? "Adds a merge commit; your \(mine) keep their hashes."
                    : "Moves \(branch) forward to \(upstream).")
                : (store.ahead > 0
                    ? "Your \(mine) go on top of \(upstream); no merge commit."
                    : "Moves \(branch) forward to \(upstream); no merge commit.")
            card.show(isOn: store.mode == card.mode, note: note)
        }
        if let operation = store.operation {
            note.stringValue = OperationText.updateNote(operation)
            note.color = Theme.Color.statusWaiting
        } else if let error = store.error {
            note.stringValue = error
            note.color = Theme.Color.statusError
        } else if store.uncommitted > 0 {
            let files = GitText.count(store.uncommitted, "file")
            note.stringValue =
                "Uncommitted changes in \(branch) (\(files)) are stashed first and put back after if the update touches them."
            note.color = Theme.Color.textMuted
        } else {
            note.stringValue = ""
        }
        onRender?()
        needsLayout = true
    }

    private var hasNote: Bool { !note.stringValue.isEmpty }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - DesignTokens.Space.s16 * 2
        var height = UpdateMetrics.top + UpdateMetrics.headRow + UpdateMetrics.gap
        height += cards.reduce(0) { $0 + $1.height(forWidth: inner) } + UpdateMetrics.cardGap
        if hasNote { height += UpdateMetrics.gap + note.fittingHeight(width: inner) }
        return height + UpdateMetrics.bottom
    }

    override func layout() {
        super.layout()
        let x = DesignTokens.Space.s16
        let inner = bounds.width - x * 2
        var y = UpdateMetrics.top
        title.frame = NSRect(x: x, y: y, width: inner + DesignTokens.Space.s6, height: UpdateMetrics.headRow)
        y += UpdateMetrics.headRow + UpdateMetrics.gap
        for (index, card) in cards.enumerated() {
            if index > 0 { y += UpdateMetrics.cardGap }
            let height = card.height(forWidth: inner)
            card.frame = NSRect(x: x, y: y, width: inner, height: height)
            y += height
        }
        if hasNote {
            y += UpdateMetrics.gap
            note.frame = NSRect(x: x, y: y, width: inner, height: note.fittingHeight(width: inner))
        }
    }
}

/// A radio card: `◉ Merge` over a sentence on what it does.
private final class ModeCard: ClickableSurface {
    let mode: UpdateMode
    private let ring = RadioRing()
    private let name: TextLabel
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()

    init(mode: UpdateMode) {
        self.mode = mode
        name = TextLabel(
            mode == .merge ? "Merge" : "Rebase",
            style: DesignTokens.Text.bodyStrong,
            color: Theme.Color.textBody
        )
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.sm)
        [ring, name, note].forEach(addSubview)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(name.stringValue)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(isOn: Bool, note: String) {
        ring.isOn = isOn
        background = isOn ? Theme.Color.surfaceSelected : nil
        border = isOn ? Theme.Color.accent : Theme.Color.borderControl
        name.color = isOn ? Theme.Color.textPrimary : Theme.Color.textBody
        self.note.color = isOn ? Theme.Color.textBody : Theme.Color.textMuted
        self.note.stringValue = note
        needsLayout = true
    }

    private var textX: CGFloat { UpdateMetrics.cardPadding.width + UpdateMetrics.ring + DesignTokens.Space.s10 }

    func height(forWidth width: CGFloat) -> CGFloat {
        let textWidth = width - textX - UpdateMetrics.cardPadding.width
        return UpdateMetrics.cardPadding.height * 2 + UpdateMetrics.line + note.fittingHeight(width: textWidth)
    }

    override func layout() {
        super.layout()
        let padding = UpdateMetrics.cardPadding
        ring.frame = NSRect(
            x: padding.width,
            y: padding.height + UpdateMetrics.ringTop,
            width: UpdateMetrics.ring,
            height: UpdateMetrics.ring
        )
        let width = bounds.width - textX - padding.width
        place(name, x: textX, top: padding.height, height: UpdateMetrics.line, width: width)
        note.frame = NSRect(
            x: textX,
            y: padding.height + UpdateMetrics.line,
            width: width,
            height: note.fittingHeight(width: width)
        )
    }
}

/// The ring of a radio choice with an accent dot when chosen.
private final class RadioRing: NSView {
    var isOn = false {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        (isOn ? Theme.Color.accent : Theme.Color.borderControl).nsColor.setStroke()
        ring.lineWidth = 1
        ring.stroke()
        guard isOn else { return }
        let inset = (bounds.width - UpdateMetrics.ringDot) / 2
        Theme.Color.accent.nsColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset)).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

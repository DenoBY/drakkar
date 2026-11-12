import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What the context line of an item calls its kind, with the icon and colour of it.
struct InboxKindHead: Equatable {
    var word: String
    var icon: Icon
    var color: RGBA

    /// The head of `item`; a question once answered reads as done.
    static func of(_ item: InboxItem, isAnswered: Bool) -> Self {
        switch item.kind {
        case .report: Self(word: "Report", icon: .file, color: Theme.Color.statusDone)
        case .digest: Self(word: "Digest", icon: .list, color: Theme.Color.statusDone)
        case .question:
            Self(
                word: "Question",
                icon: .question,
                color: isAnswered ? Theme.Color.statusDone : Theme.Color.statusWaiting
            )
        case .failure: Self(word: "Failed", icon: .info, color: Theme.Color.statusError)
        case .started: Self(word: "Task", icon: .ring, color: Theme.Color.statusIdle)
        }
    }
}

/// The line over an item's title: its kind, automation, project, when, how long it ran and the tokens it took.
final class InboxContextLine: FlippedView {
    private let icon: IconView
    private let label: TextLabel

    init(_ content: InboxCardContent) {
        let item = content.item
        var isAnswered = content.pendingAnswer != nil
        if case .question(_, let answer) = item.kind, answer != nil { isAnswered = true }
        let head = InboxKindHead.of(item, isAnswered: isAnswered)
        let parts = [
            head.word,
            item.automationName,
            content.project ?? "no project",
            content.machine,
            InboxFormat.cardTime(item.createdAt, now: Date()),
            item.durationSeconds.map(InboxFormat.duration),
            // A run that never reached the model took none: nothing to tell.
            item.tokens.flatMap { $0.total > 0 ? InboxFormat.tokens($0.total) : nil },
        ]
        icon = IconView(head.icon, size: InboxMetrics.contextIcon, color: head.color)
        label = TextLabel(
            parts.compactMap(\.self).joined(separator: " · "),
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        super.init(frame: .zero)
        [icon, label].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// What the line says.
    var text: String { label.stringValue }

    override func layout() {
        super.layout()
        let side = InboxMetrics.contextIcon
        let height = bounds.height
        icon.frame = NSRect(x: 0, y: (height - side) / 2, width: side, height: side)
        let x = side + DesignTokens.Space.s6 - InboxPartMetrics.labelInset
        place(label, x: x, height: height, width: max(0, bounds.width - x))
    }
}

/// An item's title in `md-h2`, with the item's icon buttons at its right, 4 apart, on its middle.
final class InboxTitleLine: FlippedView {
    private let title: TextLabel
    /// The buttons, left to right.
    let buttons: [ChromeButton]

    init(title: String, buttons: [ChromeButton]) {
        self.title = TextLabel(title, style: DesignTokens.Text.mdH2, color: Theme.Color.textPrimary).wraps()
        self.buttons = buttons
        super.init(frame: .zero)
        addSubview(self.title)
        buttons.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var buttonsWidth: CGFloat {
        guard !buttons.isEmpty else { return 0 }
        let widths = buttons.reduce(0) { $0 + $1.intrinsicContentSize.width }
        return widths + DesignTokens.Space.s4 * CGFloat(buttons.count - 1) + DesignTokens.Space.s16
    }

    private func titleWidth(in width: CGFloat) -> CGFloat {
        max(0, width - buttonsWidth + InboxPartMetrics.labelInset * 2)
    }

    /// The height of the line at `width`: a title of one line keeps the line height of `md-h2`.
    func height(width: CGFloat) -> CGFloat {
        max(InboxMetrics.titleLine, title.fittingHeight(width: titleWidth(in: width)))
    }

    override func layout() {
        super.layout()
        let width = titleWidth(in: bounds.width)
        let titleHeight = title.fittingHeight(width: width)
        title.frame = NSRect(
            x: -InboxPartMetrics.labelInset,
            y: ((bounds.height - titleHeight) / 2).rounded(),
            width: width,
            height: titleHeight
        )
        var right = bounds.width
        for button in buttons.reversed() {
            let size = button.intrinsicContentSize
            right -= size.width
            button.frame = NSRect(
                x: right,
                y: ((bounds.height - size.height) / 2).rounded(),
                width: size.width,
                height: size.height
            )
            right -= DesignTokens.Space.s4
        }
    }
}

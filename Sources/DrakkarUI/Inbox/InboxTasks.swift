import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The rows of a report's Tasks: no frame, a line between them, no numbers, as their order means nothing.
final class InboxTaskList: FlippedView {
    let rows: [InboxTaskRow]
    private var lines: [Surface] = []

    init(rows: [InboxTaskRow]) {
        self.rows = rows
        super.init(frame: .zero)
        rows.forEach(addSubview)
        lines = rows.dropFirst().map { _ in Surface(background: Theme.Color.borderDivider) }
        lines.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(width: CGFloat) -> CGFloat {
        arrange(width: width, places: false)
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, places: true)
    }

    private func arrange(width: CGFloat, places: Bool) -> CGFloat {
        let pad = InboxMetrics.taskPadding
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if index > 0 {
                y += pad
                if places { lines[index - 1].frame = NSRect(x: 0, y: y, width: width, height: 1) }
                y += 1 + pad
            }
            let height = row.height(width: width)
            if places { row.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height
        }
        return y
    }
}

/// A task of a report: its title, what it is, the repositories it touches and the project the agent suggests, with
/// the quiet `Start agent ▾ · Add to Backlog` at the right, or what became of it.
final class InboxTaskRow: FlippedView {
    var onAdd: (() -> Void)?
    var onStart: (() -> Void)?
    var onUndo: (() -> Void)?
    var onGo: (() -> Void)?
    /// `Start agent ▾ · Add to Backlog`, `nil` once the task is taken.
    let actions: InboxQuietActions?
    private let name: TextLabel
    private let detail: TextLabel?
    private let chips: [InboxChip]
    private let taken: InboxTakenLine?
    private let refusal: InboxRefusalLine?

    init(
        point: InboxPlanPoint,
        needsProject: Bool,
        isBeingTaken: Bool = false,
        refusal: String? = nil,
        link: InboxPlanPoint.Taken.Link? = nil
    ) {
        name = TextLabel(point.title, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary).wraps()
        InboxLines.set(name, style: DesignTokens.Text.bodyStrong)
        detail = point.detail.flatMap { text in
            guard !text.isEmpty else { return nil }
            let label = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted).wraps()
            let style = DesignTokens.Text.body
            label.attributedStringValue = InboxLines.set(
                InboxInlineText.attributed(MarkdownInline.runs(text), font: style.nsFont, color: Theme.Color.textMuted),
                height: style.lineHeight,
                font: style.nsFont
            )
            return label
        }
        chips =
            point.repositories.map { InboxChip(.repository($0)) }
            + (point.suggestedProject.map { [InboxChip(.suggested($0))] } ?? [])
        taken = point.taken.map { InboxTakenLine(taken: $0, link: link) }
        actions = point.taken == nil ? InboxQuietActions(addOpensMenu: needsProject, isEnabled: !isBeingTaken) : nil
        self.refusal = refusal.map(InboxRefusalLine.init(reason:))
        super.init(frame: .zero)
        addSubview(name)
        if let detail { addSubview(detail) }
        chips.forEach(addSubview)
        if let line = self.refusal { addSubview(line) }
        if let taken {
            addSubview(taken)
            taken.onUndo = { [weak self] in self?.onUndo?() }
            taken.onGo = { [weak self] in self?.onGo?() }
        }
        if let actions {
            actions.startButton.onPress = { [weak self] in self?.onStart?() }
            actions.addButton.onPress = { [weak self] in self?.onAdd?() }
            addSubview(actions)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `Start agent`, `nil` once the task is taken.
    var startButton: ChromeButton? { actions?.startButton }
    /// `Add to Backlog`, `nil` once the task is taken.
    var addButton: ChromeButton? { actions?.addButton }

    /// The width of what stands at the right: the actions, or the line of what became of the task, which gives
    /// way to the text down to half the row.
    private func rightWidth(in width: CGFloat) -> CGFloat {
        if let actions { return min(actions.fittingWidth, width) }
        return min(taken?.fittingWidth ?? 0, (width / 2).rounded())
    }

    /// The width of the title and what stands under it.
    private func textWidth(in width: CGFloat) -> CGFloat {
        max(0, width - rightWidth(in: width) - DesignTokens.Space.s12)
    }

    func height(width: CGFloat) -> CGFloat {
        arrange(width: width, places: false)
    }

    override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, places: true)
    }

    private func arrange(width: CGFloat, places: Bool) -> CGFloat {
        let inset = InboxPartMetrics.labelInset
        let text = textWidth(in: width)
        let labelWidth = text + inset * 2
        var y: CGFloat = 0
        let titleHeight = name.fittingHeight(width: labelWidth)
        if places { name.frame = NSRect(x: -inset, y: y, width: labelWidth, height: titleHeight) }
        y += titleHeight
        if let detail {
            y += DesignTokens.Space.s2
            let height = detail.fittingHeight(width: labelWidth)
            if places { detail.frame = NSRect(x: -inset, y: y, width: labelWidth, height: height) }
            y += height
        }
        if !chips.isEmpty {
            y += DesignTokens.Space.s6
            let gap = DesignTokens.Space.s6
            y += InboxChip.flow(chips, from: NSPoint(x: 0, y: y), width: text, gap: gap, places: places)
        }
        if let refusal {
            y += DesignTokens.Space.s6
            let height = refusal.height(width: text)
            if places { refusal.frame = NSRect(x: 0, y: y, width: text, height: height) }
            y += height
        }
        let rightHeight = InboxPartMetrics.actionsHeight
        if places, let right: NSView = actions ?? taken {
            let rightWidth = rightWidth(in: width)
            right.frame = NSRect(x: width - rightWidth, y: 0, width: rightWidth, height: rightHeight)
        }
        return max(y, rightHeight)
    }

    // MARK: - Pointer

    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        actions?.isLit = true
    }

    override func mouseExited(with event: NSEvent) {
        actions?.isLit = false
    }
}

/// What became of a point: `✓ In billing backlog  Undo`, `● Working in fix-login  Go to workspace`, `● Needs you`,
/// `✓ Agent finished`, `✓ Done`.
final class InboxTakenLine: FlippedView {
    var onUndo: (() -> Void)?
    var onGo: (() -> Void)?
    private let mark: NSView
    private let markSide: CGFloat
    private let text: TextLabel
    private let link: ChromeButton?

    private static let checkSide: CGFloat = DesignTokens.Space.s12

    /// Creates the line of `taken`.
    ///
    /// - Parameters:
    ///   - taken: What became of the point.
    ///   - link: Where its agent's link leads now, `nil` for none; a point in the backlog has `Undo` in any case.
    init(taken: InboxPlanPoint.Taken, link: InboxPlanPoint.Taken.Link?) {
        let (words, dot): (String, DotStyle?) =
            switch taken.place {
            case .backlog: ("In \(taken.project) backlog", nil)
            case .workspace(let name): Self.agentLine(of: taken, in: name)
            case .mainCheckout(let branch): Self.agentLine(of: taken, in: branch ?? "main checkout")
            }
        text = TextLabel(words, style: DesignTokens.Text.small, color: Theme.Color.textBody)
        if let dot {
            let view = StatusDotView(dot, diameter: Metrics.dotLarge)
            view.showsHalo = dot == .working
            mark = view
            markSide = Metrics.dotLarge
        } else {
            mark = IconView(.check, size: Self.checkSide, color: Theme.Color.statusDone)
            markSide = Self.checkSide
        }
        let isBacklog = taken.place == .backlog
        self.link = (isBacklog ? "Undo" : link.map(Self.title(of:))).map { ChromeButton($0, style: .quiet) }
        super.init(frame: .zero)
        [mark, text].forEach(addSubview)
        if let button = self.link {
            button.textColor = Theme.Color.textBody
            button.onPress = { [weak self] in
                if isBacklog { self?.onUndo?() } else { self?.onGo?() }
            }
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The words and dot of a point an agent took in `place`; no dot means the check mark.
    private static func agentLine(of taken: InboxPlanPoint.Taken, in place: String) -> (String, DotStyle?) {
        if taken.isMerged { return ("Done", nil) }
        switch taken.status {
        case .working: return ("Working in \(place)", .working)
        case .needsYou: return ("Needs you", .waiting)
        case .finished: return ("Agent finished", nil)
        }
    }

    private static func title(of link: InboxPlanPoint.Taken.Link) -> String {
        switch link {
        case .workspace: "Go to workspace"
        case .session: "Go to session"
        }
    }

    private var linkRoom: CGFloat {
        link.map { DesignTokens.Space.s8 + $0.intrinsicContentSize.width } ?? 0
    }

    /// The width its mark, text and link take in a line.
    var fittingWidth: CGFloat {
        markSide + DesignTokens.Space.s6 + text.fittingWidth + linkRoom
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        mark.frame = NSRect(x: 0, y: (height - markSide) / 2, width: markSide, height: markSide)
        let x = markSide + DesignTokens.Space.s6 - InboxPartMetrics.labelInset
        // A long name gives way: the link stays whole.
        let width = min(text.fittingWidth, max(0, bounds.width - x - linkRoom))
        place(text, x: x, height: height, width: width)
        if let link {
            let linkWidth = link.intrinsicContentSize.width
            link.frame = NSRect(x: x + width + DesignTokens.Space.s8, y: 0, width: linkWidth, height: height)
        }
    }
}

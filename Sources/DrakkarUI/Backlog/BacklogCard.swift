import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The card of the selected task beside the list: `#31`, Status, Label and ✎; the projects; the title
/// and the description; where the task is worked on.
///
/// While the task is edited, Status and Label stay in the header without ✎, and Cancel and Save stand under the
/// description's field. While several tasks are selected it shows `3 tasks selected`, their lines as ⌘C copies
/// them and which of them their workspaces hold.
final class BacklogCard: BacklogTaskView {
    private let editButton = ChromeButton(icon: .pencil, style: .toolbar)
    private let projectsCaption = TextLabel("Projects", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let placeBlock: BacklogPlaceBlock
    private let severalTitle = SelectableText(font: BacklogType.cardTitle, color: Theme.Color.textPrimary)
    private let severalLines = SelectableText(font: BacklogType.rowTitle, color: Theme.Color.textBody)
    private let severalScroll = ChromeScrollView()
    private let severalDocument = FlippedView()
    private let heldNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private var showsSeveral = false

    init(controller: BacklogController) {
        placeBlock = BacklogPlaceBlock(controller: controller)
        super.init(
            controller: controller,
            background: Theme.Color.surfaceSidebar,
            titleFont: BacklogType.cardTitle,
            selectTitles: true
        )
        edges = [.left]
        editButton.iconSize = 14
        editButton.toolTip = "Edit"
        editButton.setAccessibilityLabel("Edit")
        editButton.onPress = { [weak self] in self?.beginEdit() }
        for text in [severalTitle, severalLines] {
            text.onEscape = { [weak self] in self?.escape() }
            text.onFocus = { [weak self] in self?.clearTextSelection() }
        }
        severalScroll.drawsBackground = false
        severalScroll.hasVerticalScroller = true
        let side = BacklogMetrics.cardSide
        severalScroll.clipInsets = NSEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        severalScroll.documentView = severalDocument
        severalDocument.addSubview(severalLines)
        [editButton, projectsCaption, placeBlock, severalTitle, severalScroll, heldNote].forEach(addSubview)
        setAccessibilityLabel("Task")
        preview.onDrawn = { [weak self] in self?.showWhenDrawn() }
        startRendering()
    }

    override var shownNumber: Int? { controller.screen.selected }

    override func render() {
        super.render()
        defer { showWhenDrawn() }
        guard let task else { return }
        let editing = isEditing
        let selected = controller.selectedTasks
        showsSeveral = selected.count > 1 && !editing
        editButton.isHidden = editing || showsSeveral
        projectsCaption.isHidden = !projects.isShown || showsSeveral
        placeBlock.show(task, compact: false)
        placeBlock.isHidden = editing || task.status == .todo || showsSeveral
        [numberLabel, statusSelect, labelSelect].forEach { $0.isHidden = showsSeveral }
        if showsSeveral { [projects, titleText, preview, emptyDescription].forEach { $0.isHidden = true } }
        severalTitle.isHidden = !showsSeveral
        severalScroll.isHidden = !showsSeveral
        heldNote.isHidden = true
        guard showsSeveral else { return }
        severalTitle.text = "\(selected.count) tasks selected"
        severalLines.show(Self.lines(of: selected))
        let held = selected.filter { controller.isHeld($0) }
        heldNote.isHidden = held.isEmpty
        heldNote.stringValue = Self.heldSentence(of: held)
    }

    /// Shows the card whole only once its description's first page is drawn: until then its place is its fill alone,
    /// and the number, the selects and the title never stand over an empty description.
    private func showWhenDrawn() {
        let alpha: CGFloat = preview.isHidden || preview.isDrawn ? 1 : 0
        for view in subviews where view.alphaValue != alpha { view.alphaValue = alpha }
    }

    /// `#31 title` per task, in the words ⌘C copies them, the titles in one column and wrapped within it.
    private static func lines(of tasks: [BacklogTask]) -> NSAttributedString {
        let numberFont = BacklogType.number
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: numberFont]).width }
        let space = width(" ")
        let widest = tasks.map { width("#\($0.number)") }.max() ?? 0
        let indent = max(BacklogMetrics.lineTitleIndent, ceil(widest + space))
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = BacklogMetrics.descriptionLine
        paragraph.maximumLineHeight = BacklogMetrics.descriptionLine
        paragraph.headIndent = indent
        paragraph.paragraphSpacing = BacklogMetrics.lineGap
        let number: [NSAttributedString.Key: Any] = [
            .font: numberFont, .foregroundColor: Theme.Color.textMuted.nsColor, .paragraphStyle: paragraph,
        ]
        let title: [NSAttributedString.Key: Any] = [
            .font: BacklogType.rowTitle, .foregroundColor: Theme.Color.textBody.nsColor, .paragraphStyle: paragraph,
        ]
        let text = NSMutableAttributedString()
        for (index, task) in tasks.enumerated() {
            let label = "#\(task.number)"
            text.append(NSAttributedString(string: label, attributes: number))
            // A space stretched to the column, where a tab would reach the pasteboard with a copied line.
            var gap = number
            gap[.kern] = indent - width(label) - space
            text.append(NSAttributedString(string: " ", attributes: gap))
            let end = index + 1 < tasks.count ? "\n" : ""
            text.append(NSAttributedString(string: task.title + end, attributes: title))
        }
        return text
    }

    /// `#18 is held by its workspace: Move to and Delete skip it.`; empty for no tasks.
    private static func heldSentence(of tasks: [BacklogTask]) -> String {
        let numbers = tasks.map { "#\($0.number)" }.joined(separator: ", ")
        switch tasks.count {
        case 0: return ""
        case 1: return "\(numbers) is held by its workspace: Move to and Delete skip it."
        default: return "\(numbers) are held by their workspaces: Move to and Delete skip them."
        }
    }

    override var labelPlacement: PopupMenu.Placement { .belowTrailing }

    override func escape() {
        focusList()
    }

    override func afterEdit() {
        focusList()
    }

    private func focusList() {
        // The list keeps the keys while the card is read.
        guard let list = superview as? BacklogListScreen else { return }
        list.focusList()
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let left = Dims.cardSide
        let width = max(0, bounds.width - Dims.cardSide * 2)
        var y = Dims.cardTop
        if showsSeveral {
            layoutSeveral(x: left, top: y, width: width)
            return
        }
        let header = Dims.headerControl
        place(numberLabel, x: left, top: y, height: header, width: numberLabel.fittingWidth)
        let icon = Dims.headerIcon
        editButton.frame = NSRect(x: left + width - icon, y: y + (header - icon) / 2, width: icon, height: icon)
        // The selects take what ✎ leaves, the whole row while editing; a narrow card shortens the label's value.
        var x = numberLabel.frame.maxX + Dims.headerGap
        let end = isEditing ? left + width : editButton.frame.minX - Dims.headerGap
        let selects = [statusSelect, labelSelect]
        selects.forEach { $0.showsCaption = true }
        let wanted = selects.map(\.fittingSize.width).reduce(0, +) + Dims.headerGap
        if x + wanted > end { selects.forEach { $0.showsCaption = false } }
        for select in selects {
            let selectWidth = max(0, min(select.fittingSize.width, end - x))
            select.frame = NSRect(x: x, y: y, width: selectWidth, height: header)
            x += selectWidth + Dims.headerGap
        }
        y += header + Dims.cardGap
        if projects.isShown {
            let captionWidth = projectsCaption.fittingWidth
            place(projectsCaption, x: left, top: y, height: Dims.chipLine, width: captionWidth)
            let x = left + captionWidth + DesignTokens.Space.s10
            let projectsWidth = max(0, left + width - x)
            let height = projects.height(forWidth: projectsWidth)
            projects.frame = NSRect(x: x, y: y, width: projectsWidth, height: height)
            y += height + Dims.cardGap
        }
        var bottom = bounds.height - Dims.cardBottom
        if !placeBlock.isHidden {
            let height = placeBlock.height(forWidth: width)
            placeBlock.frame = NSRect(x: left, y: bottom - height, width: width, height: height)
            bottom -= height + Dims.cardGap
        }
        if isEditing {
            var buttonX = left
            for button in [cancelButton, saveButton] {
                let buttonWidth = button.intrinsicContentSize.width
                button.frame = NSRect(
                    x: buttonX,
                    y: bottom - Dims.editButtonHeight,
                    width: buttonWidth,
                    height: Dims.editButtonHeight
                )
                buttonX += buttonWidth + Dims.headerGap
            }
            bottom -= Dims.editButtonHeight + Dims.cardGap
        }
        layoutText(x: left, top: y, width: width, bottom: bottom)
    }

    /// Lays out `3 tasks selected`, the lines under it down to the note on the held tasks.
    private func layoutSeveral(x: CGFloat, top: CGFloat, width: CGFloat) {
        typealias Dims = BacklogMetrics
        let titleHeight = severalTitle.height(forWidth: width)
        severalTitle.frame = NSRect(x: x, y: top, width: width, height: titleHeight)
        let linesTop = top + titleHeight + Dims.cardGap
        var bottom = bounds.height - Dims.cardBottom
        if !heldNote.isHidden {
            let height = heldNote.fittingHeight(width: width)
            heldNote.frame = NSRect(x: x, y: bottom - height, width: width, height: height)
            bottom -= height + Dims.cardGap
        }
        severalScroll.frame = NSRect(x: 0, y: linesTop, width: bounds.width, height: max(0, bottom - linesTop))
        let documentWidth = severalScroll.contentSize.width
        let height = max(severalLines.height(forWidth: documentWidth), severalScroll.contentSize.height)
        severalDocument.setFrameSize(NSSize(width: documentWidth, height: height))
        severalLines.frame = severalDocument.bounds
    }
}

/// The task over the whole work area, with everything about it in one bar.
///
/// The title and the description stand below in a column at most 860 wide; Esc or ‹ Backlog goes back to
/// the list, on the same row.
final class BacklogFullView: BacklogTaskView {
    private let bar = Panel(fill: Theme.Color.surfaceChrome, edges: [.bottom])
    private let back = ChromeButton("Backlog", icon: .chevronLeft, style: .plain)
    private let separator = Panel(fill: Theme.Color.borderDivider)
    private let placeBlock: BacklogPlaceBlock
    private let meta: BacklogMetaLine
    private let editButton = ChromeButton("Edit", style: .secondary)
    private let goButton = ChromeButton("", style: .secondary)

    init(controller: BacklogController) {
        placeBlock = BacklogPlaceBlock(controller: controller)
        meta = BacklogMetaLine(controller: controller)
        super.init(
            controller: controller,
            background: Theme.Color.surfaceTerminal,
            titleFont: BacklogType.fullTitle,
            selectTitles: false
        )
        projects.staysOnOneLine = true
        back.iconSize = 12
        back.textFont = DesignTokens.Text.body.resized(to: Scale.font(12.5))
        back.onPress = { [weak self] in self?.escape() }
        editButton.toolTip = "Edit"
        editButton.textColor = Theme.Color.textPrimary
        editButton.textFont = DesignTokens.Text.small.nsFont
        editButton.onPress = { [weak self] in self?.beginEdit() }
        goButton.textColor = Theme.Color.textPrimary
        goButton.textFont = DesignTokens.Text.small.nsFont
        goButton.onPress = { [weak self] in
            guard let self, let task else { return }
            controller.goTo(task)
        }
        addSubview(bar, positioned: .below, relativeTo: nil)
        [back, separator, placeBlock, meta, editButton, goButton].forEach(addSubview)
        setAccessibilityLabel("Task")
        startRendering()
    }

    override var acceptsFirstResponder: Bool { true }

    override var shownNumber: Int? { controller.screen.opened }

    /// Gives the view the keyboard, for Esc.
    func focus() {
        guard !isEditing else { return }
        window?.makeFirstResponder(self)
    }

    override func render() {
        super.render()
        guard let task else { return }
        let editing = isEditing
        back.toolTip = "Back to list (Esc)"
        placeBlock.show(task, compact: true)
        placeBlock.isHidden = task.status != .inProgress
        meta.show(task)
        editButton.isHidden = editing
        let canGo = controller.canGo(to: task)
        goButton.isHidden = editing || task.status != .inProgress || !canGo
        if case .mainSession? = task.link {
            goButton.title = "Go to session"
        } else {
            goButton.title = "Go to workspace"
        }
    }

    override func escape() {
        controller.closeOpened()
    }

    override func afterEdit() {
        focus()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == BacklogKey.escape {
            escape()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        escape()
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let barHeight = Dims.barHeight
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        // The band above the bottom divider: its middle is the tab strip's line.
        let line = barHeight - SessionLine.width
        let control = Dims.barButton
        // The right end first: what is left goes to the facts, which shorten.
        var right = bounds.width - Dims.barRight
        let buttons: [ChromeButton] = isEditing ? [saveButton, cancelButton] : [goButton, editButton]
        for button in buttons where !button.isHidden {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: right - width, y: (line - control) / 2, width: width, height: control)
            right -= width + Dims.barGap
        }
        var x = Dims.barLeft
        let backWidth = back.intrinsicContentSize.width
        back.frame = NSRect(x: x, y: (line - control) / 2, width: backWidth, height: control)
        x += backWidth + Dims.barGap
        let separatorHeight = Dims.barSeparator
        separator.frame = NSRect(x: x, y: (line - separatorHeight) / 2, width: 1, height: separatorHeight)
        x += 1 + Dims.barGap
        place(numberLabel, x: x, height: line, width: numberLabel.fittingWidth)
        x += numberLabel.fittingWidth + Dims.barGap
        for select in [labelSelect, statusSelect] {
            let size = select.fittingSize
            select.frame = NSRect(x: x, y: (line - size.height) / 2, width: size.width, height: size.height)
            x += size.width + Dims.barGap
        }
        if projects.isShown {
            let width = projects.fittingWidth
            projects.frame = NSRect(x: x, y: 0, width: width, height: line)
            x += width + Dims.barGap
        }
        if !placeBlock.isHidden {
            let width = placeBlock.lineWidth
            placeBlock.frame = NSRect(x: x, y: 0, width: width, height: line)
            x += width + Dims.barGap
        }
        meta.frame = NSRect(x: x, y: 0, width: max(0, right - x), height: line)
        let insets = Dims.fullInsets
        let width = min(Dims.fullColumn, max(0, bounds.width - insets.width * 2))
        layoutText(
            x: ((bounds.width - width) / 2).rounded(),
            top: barHeight + insets.height,
            width: width,
            bottom: bounds.height - insets.height
        )
    }
}

/// Where a task in progress is worked on, or where a done one was finished.
///
/// In the card: a box with the workspace and the agent's dot, its branch and Go to workspace, or `main` with
/// Go to session; a line for a done task. In the bar: one line, the workspace and the dot.
private final class BacklogPlaceBlock: NSView {
    private let controller: BacklogController
    private let box = Panel(
        fill: Theme.Color.surfaceChrome,
        border: Theme.Color.borderDivider,
        radius: DesignTokens.Radius.md
    )
    private let icon = IconView(.workspaces, size: 14, color: Theme.Color.textMuted)
    private let mark = TextLabel("⎇", font: BacklogType.workspace, color: Theme.Color.statusRemote)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let session = TextLabel("agent session", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let word = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let branch = TextLabel("", font: BacklogType.workspace, color: Theme.Color.textMuted)
    private let go = ChromeButton("", style: .link)
    private let closed = TextLabel("Session closed", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let done: BacklogMetaLine
    private var task: BacklogTask?
    private var compact = false

    init(controller: BacklogController) {
        self.controller = controller
        done = BacklogMetaLine(controller: controller, sentence: true)
        super.init(frame: .zero)
        go.textFont = DesignTokens.Text.small.nsFont
        go.onPress = { [weak self] in
            guard let self, let task else { return }
            controller.goTo(task)
        }
        branch.lineBreakMode = .byTruncatingTail
        name.lineBreakMode = .byTruncatingTail
        addSubview(box)
        [icon, mark, name, session, dot, word, branch, go, closed].forEach(box.addSubview)
        [note, done].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    private var isMain: Bool {
        if case .mainSession? = task?.link { return true }
        return false
    }

    func show(_ task: BacklogTask, compact: Bool) {
        self.task = task
        self.compact = compact
        let inProgress = task.status == .inProgress
        let status = controller.agentStatus(of: task)
        name.stringValue = controller.placeName(of: task) ?? ""
        name.font = compact ? DesignTokens.Text.monoSmall.resized(to: Scale.font(12)) : Typography.monoRow
        name.color = compact ? Theme.Color.textBody : Theme.Color.textPrimary
        dot.style = status.dotStyle
        dot.showsHalo = status == .working
        dot.unseenRing = controller.unseenEvent(of: task)?.dotStyle
        word.stringValue = status.shownWord(status.word)
        word.color = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textBody
        dot.toolTip = word.stringValue.isEmpty ? status.word : nil
        box.isHidden = !inProgress
        box.fill = compact ? nil : Theme.Color.surfaceChrome
        box.border = compact ? nil : Theme.Color.borderDivider
        icon.isHidden = compact || isMain
        mark.isHidden = !(compact || isMain)
        session.isHidden = compact || !isMain
        branch.stringValue = "⎇ " + (controller.branch(of: task) ?? "")
        branch.isHidden = compact || isMain
        let closedSession = controller.isSessionClosed(task)
        go.title = isMain ? "Go to session" : "Go to workspace"
        go.isHidden = compact || closedSession || !controller.canGo(to: task)
        closed.isHidden = compact || !isMain || !closedSession
        let multi = !(controller.project?.backlogProjectNames.isEmpty ?? true)
        note.stringValue =
            "Leaves In progress only with its workspace: merged\(multi ? " (all its projects)" : "") — Done; "
            + "deleted — back to Todo."
        note.isHidden = compact || !inProgress || isMain
        done.isHidden = compact || task.status != .done
        if task.status == .done { done.show(task) }
        needsLayout = true
    }

    /// The width of the one line in the bar.
    var lineWidth: CGFloat {
        mark.fittingWidth + DesignTokens.Space.s6 + name.fittingWidth + DesignTokens.Space.s10 + Metrics.dotLarge
            + DesignTokens.Space.s6 + word.fittingWidth
    }

    /// The height the block takes in the card at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        guard let task else { return 0 }
        typealias Dims = BacklogMetrics
        if task.status == .done { return Dims.boxLine }
        var height = boxHeight
        if !note.isHidden { height += Dims.boxGap + note.fittingHeight(width: width) }
        return height
    }

    private var boxHeight: CGFloat {
        typealias Dims = BacklogMetrics
        // A workspace's link shares the branch's line; `main` has no branch, so its link gets its own.
        let secondLine = !branch.isHidden || !go.isHidden || !closed.isHidden
        let lines = secondLine ? 2 : 1
        return Dims.boxPadding.height * 2 + Dims.boxLine * CGFloat(lines) + Dims.boxGap * CGFloat(lines - 1)
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        if compact {
            box.frame = bounds
            var x: CGFloat = 0
            let height = bounds.height
            box.place(mark, x: x, height: height, width: mark.fittingWidth)
            x += mark.fittingWidth + DesignTokens.Space.s6 - 4
            box.place(name, x: x, height: height, width: name.fittingWidth)
            x += name.fittingWidth + DesignTokens.Space.s10 - 4
            dot.frame = NSRect(
                x: x,
                y: (height - Metrics.dotLarge) / 2,
                width: Metrics.dotLarge,
                height: Metrics.dotLarge
            )
            x += Metrics.dotLarge + DesignTokens.Space.s6
            box.place(word, x: x, height: height, width: word.fittingWidth)
            return
        }
        if !done.isHidden {
            done.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Dims.boxLine)
            return
        }
        box.frame = NSRect(x: 0, y: 0, width: bounds.width, height: boxHeight)
        let padding = Dims.boxPadding
        let inner = bounds.width - padding.width * 2
        var y = padding.height
        let line = Dims.boxLine
        var x = padding.width
        if !icon.isHidden {
            icon.frame = NSRect(x: x, y: y + (line - 14) / 2, width: 14, height: 14)
            x += 14 + DesignTokens.Space.s8
        } else {
            box.place(mark, x: x, top: y, height: line, width: mark.fittingWidth)
            x += mark.fittingWidth + DesignTokens.Space.s8 - 4
        }
        // A calm status shows its dot alone, at the right end.
        let wordRoom = word.stringValue.isEmpty ? 0 : word.fittingWidth + DesignTokens.Space.s6
        let wordWidth = max(0, wordRoom - DesignTokens.Space.s6)
        let statusX = padding.width + inner - wordRoom - Metrics.dotLarge
        box.place(
            name,
            x: x,
            top: y,
            height: line,
            width: max(0, min(name.fittingWidth, statusX - x - DesignTokens.Space.s8))
        )
        if !session.isHidden {
            let sessionX = name.frame.maxX + DesignTokens.Space.s8 - 4
            box.place(
                session,
                x: sessionX,
                top: y,
                height: line,
                width: max(0, min(session.fittingWidth, statusX - sessionX))
            )
        }
        dot.frame = NSRect(
            x: statusX,
            y: y + (line - Metrics.dotLarge) / 2,
            width: Metrics.dotLarge,
            height: Metrics.dotLarge
        )
        box.place(word, x: statusX + Metrics.dotLarge + DesignTokens.Space.s6, top: y, height: line, width: wordWidth)
        y += line + Dims.boxGap
        if !branch.isHidden {
            let branchX = padding.width + Dims.boxIndent
            let linkWidth = go.isHidden ? 0 : go.intrinsicContentSize.width
            let linkX = padding.width + inner - linkWidth
            let branchEnd = go.isHidden ? linkX : linkX - DesignTokens.Space.s8
            box.place(branch, x: branchX, top: y, height: line, width: max(0, branchEnd - branchX))
            if !go.isHidden { go.frame = NSRect(x: linkX, y: y, width: linkWidth, height: line) }
        } else if !go.isHidden {
            go.frame = NSRect(x: padding.width, y: y, width: go.intrinsicContentSize.width, height: line)
        }
        if !closed.isHidden { box.place(closed, x: padding.width, top: y, height: line, width: closed.fittingWidth) }
        if !note.isHidden {
            let top = boxHeight + Dims.boxGap
            note.frame = NSRect(x: 0, y: top, width: bounds.width, height: note.fittingHeight(width: bounds.width))
        }
    }
}

/// The muted facts of a task: `Added 12 min ago`, `Merged 29 Oct`, `Done in main · a1b2c3d · 26 Oct`; the
/// commit opens the Git log on it.
///
/// As a sentence in the card: `Merged ⎇ git-log-keeps into main · 29 Oct`, `Done in ⎇ main · a1b2c3d · 26 Oct`.
private final class BacklogMetaLine: NSView {
    private let controller: BacklogController
    private let sentence: Bool

    /// Font of the line's words: a sentence in the card, mono in a row.
    private var textFont: NSFont {
        sentence ? DesignTokens.Text.small.nsFont : DesignTokens.Text.monoSmall.nsFont
    }
    private let lead = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let hashLink = BacklogHashLink()
    private let tail = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(controller: BacklogController, sentence: Bool = false) {
        self.controller = controller
        self.sentence = sentence
        super.init(frame: .zero)
        lead.lineBreakMode = .byTruncatingTail
        hashLink.onPress = { [weak self] in
            guard let self else { return }
            controller.showCommit(hashLink.text)
        }
        [lead, hashLink, tail].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func show(_ task: BacklogTask) {
        let now = Date()
        let calendar = Calendar.current
        let font = textFont
        let mono =
            sentence ? DesignTokens.Text.monoSmall.resized(to: Scale.font(11.5)) : DesignTokens.Text.monoSmall.nsFont
        hashLink.font = mono
        hashLink.toolTip = Keymap.tip("Show the commit in the Git log", command: "gitlog", in: controller.keymap)
        let isMain: Bool
        if case .mainSession? = task.link { isMain = true } else { isMain = false }
        var leadText = NSMutableAttributedString()
        var commit: String?
        var tailText = ""
        func add(_ text: String, color: RGBA = Theme.Color.textMuted, font use: NSFont? = nil) {
            leadText.append(
                NSAttributedString(string: text, attributes: [.font: use ?? textFont, .foregroundColor: color.nsColor])
            )
        }
        switch task.status {
        case .done:
            let when = BacklogDates.when(task.doneAt ?? task.createdAt, now: now, calendar: calendar)
            if isMain {
                add("Done in ")
                if sentence {
                    add("⎇", color: Theme.Color.statusRemote, font: mono)
                    add(" main", color: Theme.Color.textBody, font: mono)
                } else {
                    add("main")
                }
                commit = task.commit
                tailText = " · \(when)"
                if commit != nil { add(" · ") }
            } else if sentence {
                add("Merged ")
                add("⎇", color: Theme.Color.statusRemote, font: mono)
                add(" \(controller.placeName(of: task) ?? "")", color: Theme.Color.textBody, font: mono)
                add(" into main · \(when)")
            } else {
                add("Merged \(when)")
            }
        case .inProgress where controller.isSessionClosed(task):
            add("Session closed")
        case .todo, .inProgress:
            add("Added \(BacklogDates.ago(task.createdAt, now: now, calendar: calendar))")
        }
        if leadText.length == 0 { leadText = NSMutableAttributedString(string: "") }
        lead.attributedStringValue = leadText
        hashLink.isHidden = commit == nil
        hashLink.text = commit ?? ""
        tail.isHidden = tailText.isEmpty
        tail.attributedStringValue = NSAttributedString(
            string: tailText,
            attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let leadWidth = min(lead.fittingWidth, bounds.width)
        place(lead, x: 0, height: height, width: leadWidth)
        var x = leadWidth - 4
        if !hashLink.isHidden {
            let size = hashLink.fittingSize
            hashLink.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width
        }
        if !tail.isHidden {
            place(tail, x: x - 2, height: height, width: max(0, min(tail.fittingWidth, bounds.width - x)))
        }
    }
}

/// A commit hash that opens the Git log: muted mono, the body colour and underlined under the pointer.
private final class BacklogHashLink: NSView {
    var onPress: (() -> Void)?
    var font: NSFont = DesignTokens.Text.monoSmall.nsFont {
        didSet { needsDisplay = true }
    }
    var text = "" {
        didSet { needsDisplay = true }
    }
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        let size = (text as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: (isHovered ? Theme.Color.textBody : Theme.Color.textMuted).nsColor,
        ]
        if isHovered { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        (text as NSString).draw(at: .zero, withAttributes: attributes)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        resetTrackingArea()
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .link }
    override func accessibilityLabel() -> String? { text }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

import AppKit
import DrakkarCore
import DrakkarState

/// One session read in place of the list.
///
/// From the top: the path bar with the way back to the list, the session bar with Find, Unfold
/// all, Fork and Continue, then the conversation and the PROMPTS column.
final class SessionScreen: Panel, TranscriptViewDelegate, NSTextFieldDelegate {
    private let store: SessionsStore
    /// The session shown; a new viewer gets a new screen.
    let viewer: SessionViewer
    private let pathBar = Panel(fill: Theme.Color.surfaceSidebar, edges: [.bottom])
    private let back = BackLink()
    private let slash = TextLabel("/", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private let glyph: TextLabel
    private let titleLabel = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let favourite = FavouriteButton()
    private let sessionBar = Panel(fill: Theme.Color.surfaceChrome, edges: [.bottom])
    private let info = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let status = StatusWordView(
        .idle,
        diameter: Metrics.dotLarge,
        style: DesignTokens.Text.small,
        wordColor: Theme.Color.textMuted
    )
    private let findButton = SessionButton("Find", glyph: SessionGlyph.search)
    private let expandButton = SessionButton("Unfold all")
    private let forkButton = SessionButton("Fork", padding: SessionScreenMetrics.forkPadding)
    private let continueButton = SessionButton("Continue", look: .accent, padding: SessionScreenMetrics.continuePadding)
    private let findBar = Panel(fill: Theme.Color.surfaceSidebar, edges: [.bottom])
    private let findBox = Panel(
        fill: Theme.Color.surfaceTerminal,
        border: Theme.Color.accent,
        radius: DesignTokens.Radius.sm
    )
    private let findIcon = GlyphView(SessionGlyph.search, color: Theme.Color.textMuted)
    private let findField = BareField(font: Typography.monoRow, placeholder: "Find")
    private let matchLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private let previousMatch = SessionButton(
        look: .icon,
        glyph: SessionGlyph.chevronUp,
        glyphSize: SessionScreenMetrics.arrowIcon
    )
    private let nextMatch = SessionButton(
        look: .icon,
        glyph: SessionGlyph.chevronDown,
        glyphSize: SessionScreenMetrics.arrowIcon
    )
    private let findHint = TextLabel(
        "in prompts, answers and tool output",
        style: DesignTokens.Text.caption,
        color: Theme.Color.textMuted
    )
    private let closeFind = SessionButton(
        look: .icon,
        glyph: SessionGlyph.close,
        glyphSize: SessionScreenMetrics.closeIcon
    )
    private let transcript: TranscriptView
    private let prompts = PromptsColumn()
    private let promptsEdge = DividerHandle(.horizontal)
    /// Width of the PROMPTS column when the current drag of its edge began.
    private var dragStartWidth: CGFloat = 0
    /// Width the user dragged the PROMPTS column to, `nil` for the default; the layout keeps it in limits.
    ///
    /// Comes from the app state, and from the edge itself while it is dragged.
    private var wantedPromptsWidth: Double?
    private var sizeLoop: ObservationLoop?
    private var message: EmptyStateView?
    private var isFindOpen = false
    private var shownItems: [TranscriptItem]?
    private var opensAtLastPrompt = false
    private var rendering: VisibleRendering?
    /// Shows `ended … ago` again when its words change.
    private var agoRefresh: Task<Void, Never>?

    init(store: SessionsStore, viewer: SessionViewer) {
        self.store = store
        self.viewer = viewer
        let agent = viewer.summary.agent
        glyph = TextLabel(agent.mark, style: DesignTokens.Text.body, color: agent.markColor)
        transcript = TranscriptView(projectRoot: store.project.project.root)
        super.init(fill: Theme.Color.surfaceTerminal)
        matchLabel.font = SessionFonts.matchCount
        findHint.font = SessionFonts.findHint
        titleLabel.font = DesignTokens.Text.bodyStrong.nsFont
        glyph.font = DesignTokens.Text.body.nsFont
        back.onPress = { [weak store] in store?.closeViewer() }
        favourite.onPress = { [weak store, weak viewer] in
            guard let viewer else { return }
            store?.toggleFavourite(viewer.summary.id)
        }
        [back, slash, glyph, titleLabel, favourite].forEach(pathBar.addSubview)
        findButton.toolTip = "Find (⌘F)"
        findButton.onPress = { [weak self] in self?.toggleFind() }
        expandButton.onPress = { [weak self] in self?.transcript.toggleAllExpanded() }
        forkButton.onPress = { [weak self] in self?.fork() }
        continueButton.onPress = { [weak self] in self?.continueOrGo() }
        [info, status, findButton, expandButton, forkButton, continueButton].forEach(sessionBar.addSubview)
        findField.delegate = self
        findField.textColor = Theme.Color.textPrimary.nsColor
        [findIcon, findField].forEach(findBox.addSubview)
        previousMatch.toolTip = "Previous match (⇧↵)"
        nextMatch.toolTip = "Next match (↵)"
        closeFind.toolTip = "Close find (Esc)"
        closeFind.iconColor = Theme.Color.textMuted
        previousMatch.onPress = { [weak self] in self?.step(forward: false) }
        nextMatch.onPress = { [weak self] in self?.step(forward: true) }
        closeFind.onPress = { [weak self] in self?.setFind(open: false) }
        [findBox, matchLabel, previousMatch, nextMatch, findHint, closeFind].forEach(findBar.addSubview)
        findBar.isHidden = true
        transcript.delegate = self
        prompts.onPick = { [weak self] index in self?.transcript.scrollToPrompt(index) }
        prompts.onOpen = { [weak self] index in self?.goToPrompt(index) }
        prompts.onPrevious = { [weak self] in self?.stepPrompt(by: -1) }
        prompts.onNext = { [weak self] in self?.stepPrompt(by: 1) }
        [transcript, prompts, promptsEdge, pathBar, sessionBar, findBar].forEach(addSubview)
        setUpPromptsEdge()
        rendering = VisibleRendering(self) { [weak self] in self?.render() }
        // Apart from `render`: the width changes alone, when a drag in any window ends.
        sizeLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            wantedPromptsWidth = store.project.app?.sessionPromptsWidth
            needsLayout = true
        }
    }

    private func setUpPromptsEdge() {
        promptsEdge.onBegin = { [weak self] in
            guard let self else { return }
            dragStartWidth = prompts.frame.width
        }
        promptsEdge.onDrag = { [weak self] offset in
            guard let self else { return }
            let width = PanelLimits.sessionPromptsWidth(Double(dragStartWidth - offset), totalWidth: bounds.width)
            wantedPromptsWidth = Double(width)
            needsLayout = true
        }
        // Other windows and the saved state follow once, when the drag ends.
        promptsEdge.onEnd = { [weak self] in
            guard let self else { return }
            store.project.app?.resizeSessionPrompts(to: wantedPromptsWidth)
        }
        promptsEdge.onReset = { [weak self] in self?.store.project.app?.resizeSessionPrompts(to: nil) }
    }

    /// Gives the conversation the keyboard.
    func focusTranscript() {
        window?.makeFirstResponder(transcript)
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        rendering?.viewDidUnhide()
    }

    // MARK: - Render

    private func render() {
        let summary = viewer.summary
        let row = store.row(of: summary)
        if titleLabel.stringValue != summary.title {
            titleLabel.stringValue = summary.title
            // The star follows the end of the title.
            needsLayout = true
        }
        favourite.show(isFavourite: row.isFavourite)
        let promptCount = viewer.outline.count
        let branch = row.branch
        info.attributedStringValue = StatusText.make(
            "\(branch) · \(TranscriptCount.plural(promptCount, "prompt")) · \(TranscriptCount.plural(summary.messageCount, "message"))",
            mark: "⎇"
        )
        if let live = row.liveness.status {
            agoRefresh?.cancel()
            agoRefresh = nil
            status.show(
                live,
                word: live.word,
                color: live == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textBody
            )
        } else {
            showEnded()
        }
        if case .inTab = row.liveness {
            continueButton.title = "Go to tab"
            continueButton.toolTip = nil
            continueButton.isEnabled = true
        } else {
            continueButton.title = "Continue"
            continueButton.toolTip = row.continueProblem ?? continueHint(row)
            continueButton.isEnabled = row.continueProblem == nil
        }
        if case .removedWorkspace(let name) = row.place {
            forkButton.isEnabled = false
            forkButton.toolTip = "Workspace \(name) was removed"
        } else {
            forkButton.isEnabled = true
            forkButton.toolTip = nil
        }
        showItems()
        showMessage()
        updatePrompts()
        needsLayout = true
    }

    /// `ended 5m ago`, kept current: nothing else renders the screen while a session that ended stays put.
    private func showEnded() {
        let now = Date()
        let ended = viewer.summary.updatedAt
        status.show(
            .idle,
            word: "ended \(SessionDates.ago(ended, now: now, calendar: .current))",
            color: Theme.Color.textMuted
        )
        agoRefresh?.cancel()
        agoRefresh = nil
        guard let change = SessionDates.agoChanges(ended, after: now) else { return }
        agoRefresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(change.timeIntervalSince(now)))
            // Re-check after await: the session may run again by now, or another render took over.
            guard !Task.isCancelled, let self, self.store.row(of: self.viewer.summary).liveness.status == nil
            else { return }
            self.showEnded()
            self.needsLayout = true
        }
    }

    private func showItems() {
        let items = viewer.items
        guard items != shownItems else { return }
        let first = shownItems?.isEmpty ?? true
        shownItems = items
        transcript.setItems(items)
        if first, !items.isEmpty {
            // A session opens at its last prompt, as the agent shows it on resume; the view
            // can scroll only once it has a width.
            opensAtLastPrompt = true
            needsLayout = true
        }
        updateFindState()
    }

    private func showMessage() {
        let text: (String, String?)? =
            if let failure = viewer.failure {
                ("Transcript not readable", failure)
            } else if !viewer.isLoaded {
                ("Reading the transcript…", nil)
            } else if viewer.items.isEmpty {
                ("Nothing to show yet", "The session has no prompts in its transcript.")
            } else {
                nil
            }
        message?.removeFromSuperview()
        message = nil
        guard let text else { return }
        let view = EmptyStateView(title: text.0, message: text.1)
        addSubview(view, positioned: .below, relativeTo: pathBar)
        message = view
    }

    private func updatePrompts() {
        prompts.show(
            viewer.outline,
            current: viewer.currentPrompt,
            matches: isFindOpen ? transcript.matchesPerPrompt : []
        )
    }

    private func updateFindState() {
        updateMatchCount()
        expandButton.title = transcript.isAllExpanded ? "Fold all" : "Unfold all"
        findButton.isOn = isFindOpen
        updatePrompts()
        needsLayout = true
    }

    private func updateMatchCount() {
        let query = findField.stringValue
        // The last matches stay until the new search ends: no red flash while typing or as the session grows.
        guard query.isEmpty || !transcript.isSearching else { return }
        let count = transcript.matchCount
        let failed = !query.isEmpty && count == 0
        matchLabel.stringValue =
            if query.isEmpty {
                ""
            } else if failed {
                SearchCounter.none
            } else {
                SearchCounter.position(transcript.currentMatch ?? 0, of: count)
            }
        matchLabel.color = failed ? Theme.Color.statusError : Theme.Color.textBody
        findBox.border = failed ? Theme.Color.statusError : Theme.Color.accent
        previousMatch.isEnabled = !failed
        nextMatch.isEnabled = !failed
    }

    // MARK: - Actions

    private func fork() {
        store.fork(store.row(of: viewer.summary))
    }

    /// Where Continue resumes when not in the session's own folder: the main checkout for a removed workspace.
    private func continueHint(_ row: SessionRow) -> String? {
        guard case .removedWorkspace(let name) = row.place else { return nil }
        return "Continues in \(store.project.mainName): workspace \(name) was removed"
    }

    private func continueOrGo() {
        let row = store.row(of: viewer.summary)
        if case .inTab = row.liveness {
            store.project.goToTab(of: row.liveness)
        } else {
            store.continueSession(row)
        }
    }

    private func goToPrompt(_ index: Int) {
        transcript.scrollToPrompt(index)
        focusTranscript()
    }

    private func stepPrompt(by offset: Int) {
        let count = transcript.promptCount
        guard count > 0 else { return }
        let current = transcript.currentPrompt ?? (offset > 0 ? -1 : count)
        transcript.scrollToPrompt(min(max(current + offset, 0), count - 1))
    }

    private func toggleFind() {
        setFind(open: !isFindOpen)
    }

    /// Opens the find bar with the cursor in it, or closes it and clears the highlights.
    func setFind(open: Bool) {
        isFindOpen = open
        findBar.isHidden = !open
        if open {
            transcript.search(findField.stringValue)
            window?.makeFirstResponder(findField)
            findField.currentEditor()?.selectAll(nil)
        } else {
            transcript.search("")
            focusTranscript()
        }
        updateFindState()
    }

    private func step(forward: Bool) {
        if forward { transcript.showNextMatch() } else { transcript.showPreviousMatch() }
        updateFindState()
    }

    // MARK: - Find field

    func controlTextDidChange(_ notification: Notification) {
        transcript.search(findField.stringValue)
        updateFindState()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            step(forward: !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
        case #selector(NSResponder.cancelOperation(_:)):
            setFind(open: false)
        default:
            return false
        }
        return true
    }

    // MARK: - Transcript

    func transcriptView(_ view: TranscriptView, didChangeCurrentPrompt index: Int?) {
        viewer.currentPrompt = index
    }

    func transcriptViewDidUpdateMatches(_ view: TranscriptView) {
        updateFindState()
    }

    func transcriptViewDidChangeFolding(_ view: TranscriptView) {
        updateFindState()
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        if !handle(event) { super.keyDown(with: event) }
    }

    /// `⌘F` find, Esc closes find or the session, ← goes back to the list.
    ///
    /// Only keys the conversation or the PROMPTS column pass on reach here: the find field keeps
    /// its own ← for the caret.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.shortcutCharacters == "f" {
            setFind(open: true)
        } else if event.keyCode == SessionKey.escape {
            if isFindOpen { setFind(open: false) } else { store.closeViewer() }
        } else if event.keyCode == SessionKey.leftArrow, !SessionKey.hasModifiers(event) {
            store.closeViewer()
        } else {
            return false
        }
        return true
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        typealias Dims = SessionScreenMetrics
        let width = bounds.width
        pathBar.frame = NSRect(x: 0, y: 0, width: width, height: Dims.pathHeight)
        layoutPathBar()
        sessionBar.frame = NSRect(x: 0, y: pathBar.frame.maxY, width: width, height: Dims.barHeight)
        layoutSessionBar()
        var top = sessionBar.frame.maxY
        if isFindOpen {
            findBar.frame = NSRect(x: 0, y: top, width: width, height: Dims.barHeight)
            layoutFindBar()
            top = findBar.frame.maxY
        }
        let height = max(0, bounds.height - top)
        let promptsWidth = PanelLimits.sessionPromptsWidth(wantedPromptsWidth, totalWidth: width)
        prompts.frame = NSRect(x: width - promptsWidth, y: top, width: promptsWidth, height: height)
        let thickness = Metrics.resizeHandleThickness
        // Centred on the column's left divider, its first point.
        promptsEdge.frame = NSRect(
            x: prompts.frame.minX - (thickness - 1) / 2,
            y: top,
            width: thickness,
            height: height
        )
        transcript.frame = NSRect(x: 0, y: top, width: max(0, prompts.frame.minX), height: height)
        message?.frame = transcript.frame
        if opensAtLastPrompt, transcript.frame.width > 0, height > 0 {
            opensAtLastPrompt = false
            // After this layout pass: the transcript lays out its rows for the new width first.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.transcript.scrollToPrompt(max(0, self.transcript.promptCount - 1))
            }
        }
    }

    private func layoutPathBar() {
        typealias Dims = SessionScreenMetrics
        let height = pathBar.bounds.height - SessionLine.width
        var x = Dims.pathLeft
        let backWidth = back.fittingWidth
        back.frame = NSRect(x: x, y: (height - Dims.backHeight) / 2, width: backWidth, height: Dims.backHeight)
        x += backWidth + Dims.pathGap
        for label in [slash, glyph] {
            let width = label.fittingWidth
            if label === glyph { x += Dims.glyphMargin }
            pathBar.place(label, x: x, height: height, width: width)
            x += width + Dims.pathGap - SessionStatusMetrics.labelSlack
        }
        let button = Dims.favouriteButton
        let starSpace = Dims.pathGap + Dims.favouriteMargin + button
        let available = max(0, pathBar.bounds.width - Dims.barPadding - x - starSpace)
        let titleWidth = min(titleLabel.fittingWidth, available)
        pathBar.place(titleLabel, x: x, height: height, width: titleWidth)
        favourite.frame = NSRect(
            x: x + titleWidth - SessionStatusMetrics.labelSlack + starSpace - button,
            y: (height - button) / 2,
            width: button,
            height: button
        )
    }

    private func layoutSessionBar() {
        typealias Dims = SessionScreenMetrics
        let height = sessionBar.bounds.height - SessionLine.width
        var x = Dims.barPadding
        let infoWidth = info.fittingWidth
        sessionBar.place(info, x: x, height: height, width: infoWidth)
        x += infoWidth + Dims.barGap - SessionStatusMetrics.labelSlack
        sessionBar.place(status, x: x, height: height, width: status.fittingSize.width)
        var end = sessionBar.bounds.width - Dims.barPadding
        for button in [continueButton, forkButton, expandButton, findButton] {
            let buttonWidth = button.fittingWidth
            button.frame = NSRect(
                x: end - buttonWidth,
                y: (height - Dims.buttonHeight) / 2,
                width: buttonWidth,
                height: Dims.buttonHeight
            )
            end -= buttonWidth + Dims.barGap
        }
    }

    private func layoutFindBar() {
        typealias Dims = SessionScreenMetrics
        let height = findBar.bounds.height - SessionLine.width
        var x = Dims.barPadding
        findBox.frame = NSRect(
            x: x,
            y: (height - SessionListMetrics.queryHeight) / 2,
            width: min(Dims.findWidth, findBar.bounds.width - x * 2),
            height: SessionListMetrics.queryHeight
        )
        let box = findBox.bounds
        let icon = SessionListMetrics.queryIcon
        findIcon.frame = NSRect(
            x: SessionListMetrics.queryPadding,
            y: (box.height - icon) / 2,
            width: icon,
            height: icon
        )
        let fieldX = findIcon.frame.maxX + Dims.findGap
        let fieldHeight = findField.fittingSize.height
        findField.frame = NSRect(
            x: fieldX,
            y: (box.height - fieldHeight) / 2,
            width: max(0, box.width - fieldX - SessionListMetrics.queryPadding),
            height: fieldHeight
        )
        x = findBox.frame.maxX + Dims.findGap
        let matchWidth = max(Dims.matchWidth, matchLabel.fittingWidth)
        findBar.place(matchLabel, x: x, height: height, width: matchWidth)
        x += matchWidth + Dims.findGap
        let side = Dims.iconButton
        for button in [previousMatch, nextMatch] {
            button.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
            x += side + Dims.findGap
        }
        findBar.place(findHint, x: x, height: height, width: findHint.fittingWidth)
        closeFind.frame = NSRect(
            x: findBar.bounds.width - Dims.barPadding - side,
            y: (height - side) / 2,
            width: side,
            height: side
        )
    }
}

/// Counts in words, as the session bar writes them: `6 prompts`, `1 message`.
enum TranscriptCount {
    static func plural(_ count: Int, _ word: String) -> String {
        "\(count) \(word)\(count == 1 ? "" : "s")"
    }
}

/// `‹ Sessions`: the way back to the list, in link colour.
private final class BackLink: NSControl {
    var onPress: (() -> Void)?
    private var hovering = false
    private let title = "Sessions"

    override var isFlipped: Bool { true }

    private var attributes: [NSAttributedString.Key: Any] {
        [
            .font: Typography.row,
            .foregroundColor: (hovering ? Theme.Color.accentTextHover : Theme.Color.accentText).nsColor,
        ]
    }

    var fittingWidth: CGFloat {
        typealias Dims = SessionScreenMetrics
        let text = ceil((title as NSString).size(withAttributes: attributes).width)
        return Dims.backLeft + Dims.backChevron + Dims.backGap + text + Dims.backRight
    }

    override func draw(_ dirtyRect: NSRect) {
        typealias Dims = SessionScreenMetrics
        let color = (hovering ? Theme.Color.accentTextHover : Theme.Color.accentText).nsColor
        let chevron = NSRect(
            x: Dims.backLeft,
            y: (bounds.height - Dims.backChevron) / 2,
            width: Dims.backChevron,
            height: Dims.backChevron
        )
        SessionGlyph.draw(SessionGlyph.chevronLeft, in: chevron, color: color)
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(
            at: NSPoint(x: chevron.maxX + Dims.backGap, y: (bounds.height - size.height) / 2),
            withAttributes: attributes
        )
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func mouseDown(with event: NSEvent) {}

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { "Back to sessions (Esc)" }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

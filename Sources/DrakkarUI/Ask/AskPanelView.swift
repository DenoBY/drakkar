import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Ask panel in the slot right of the work area, left of the right rail: a header on the tab strip's line and
/// Review header's, the conversation under it, the field at the bottom, its divider on the left.
///
/// It shows the open conversation of the copy the shown place's ``AskStore`` is about; the header's `⌄` lists the
/// copy's others and what to do with this one, `+` starts a new one.
package final class AskPanelView: Surface {
    /// A place in code of the conversation was clicked: the reference and the copy it is in.
    var onOpen: ((FileReference, URL) -> Void)?
    /// The files of a place, for the answers to link only files the copy has.
    var files: ((ProjectStore) -> FilesStore?)?
    /// Esc in the field: the keyboard goes back to the code.
    package var onEscape: (() -> Void)?

    private let project: ProjectStore
    /// The row on top, as tall as the tab strip and Review's header: its bottom divider runs on with theirs.
    let header = Surface(background: Theme.Color.surfaceSidebar)
    private let title = AskTitleButton()
    private let newButton = ChromeButton(icon: .plus, style: .statusIcon)
    private let empty = EmptyStateView(
        title: AskPanelText.emptyTitle,
        message: AskPanelText.emptyMessage,
        messageColor: Theme.Color.textMuted,
        messageFont: Typography.row,
        messageWidth: AskMetrics.emptyTextWidth
    )
    private let conversation = AskConversationView()
    private let input = AskInputView()
    private var loop: ObservationLoop?
    /// The copies whose files were asked to be listed, so a bare `path:line` of an answer can be told a file.
    private var listedCopies: Set<URL> = []

    /// Creates the panel of `project`, about the copy its shown place's conversations name.
    package init(project: ProjectStore) {
        self.project = project
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.left]
        header.dividers = [.bottom]
        newButton.iconSize = AskMetrics.plusIcon
        newButton.toolTip = "New conversation"
        newButton.setAccessibilityLabel("New conversation")
        newButton.onPress = { [weak self] in self?.startNew() }
        title.onPress = { [weak self] in self?.showMenu() }
        header.addSubview(title)
        header.addSubview(newButton)
        conversation.onOpen = { [weak self] reference in self?.open(reference) }
        conversation.onStop = { [weak self] in self?.stop() }
        conversation.onAskAgain = { [weak self] in self?.askAgain() }
        conversation.onChoose = { [weak self] in self?.chooseProgram() }
        input.onSend = { [weak self] text in self?.send(text) }
        input.onEscape = { [weak self] in self?.onEscape?() }
        input.onDismissCode = { [weak self] in self?.ask.dismissLiveCode() }
        [header, empty, conversation, input].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Keyboard

    /// Puts the keyboard in the field, at the end of what is typed.
    package func focusInput() {
        input.field.focus()
    }

    /// Whether the field has the keyboard.
    package var inputHasKeyboard: Bool {
        input.hasKeyboard
    }

    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isReturn = event.keyCode == AskKey.enter || event.keyCode == AskKey.keypadEnter
        if flags == .command, isReturn, input.hasKeyboard {
            input.send()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - Render

    private var place: ProjectStore { project.shownStore }
    private var ask: AskStore { place.ask }

    private func render() {
        guard let copy = ask.copy else {
            title.show(title: nil, opens: false)
            input.show(liveCode: nil, hasConversation: false)
            showEmpty()
            return
        }
        let open = ask.openConversation(of: copy)
        let others = ask.conversations(of: copy)
        title.show(title: open?.title, opens: open != nil || !others.isEmpty)
        input.show(liveCode: ask.liveCode(in: copy), hasConversation: open != nil)
        guard let open else {
            showEmpty()
            return
        }
        empty.isHidden = true
        conversation.isHidden = false
        conversation.show(
            AskConversationContent(
                sessionID: open.sessionID,
                agent: open.agent,
                messages: open.messages,
                answer: ask.answerState(of: open.sessionID),
                reading: ask.reading(of: open.sessionID),
                location: location(of: copy)
            )
        )
        conversation.allowsChoosing(!place.isServerPlace)
        needsLayout = true
    }

    private func showEmpty() {
        empty.isHidden = false
        conversation.isHidden = true
        needsLayout = true
    }

    /// The copy's root and its files, once listed: the answers link the files it has.
    private func location(of copy: URL) -> MarkdownLocation {
        let root = copy.path(percentEncoded: false)
        let trimmed = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
        guard let files = files?(place) else { return MarkdownLocation(path: "", root: trimmed) }
        let listing = files.listings[copy]
        if listing?.isListed != true, !listedCopies.contains(copy) {
            listedCopies.insert(copy)
            Task { await files.refresh(copy) }
        }
        return MarkdownLocation(path: "", files: listing?.isListed == true ? listing?.files : nil, root: trimmed)
    }

    // MARK: - Actions

    private func send(_ text: String) {
        guard let copy = ask.copy, ask.send(text, in: copy) else { return }
        input.field.text = ""
    }

    private func startNew() {
        guard let copy = ask.copy else { return }
        ask.startNew(in: copy)
        focusInput()
    }

    private func stop() {
        guard let copy = ask.copy, let open = ask.openConversation(of: copy) else { return }
        let ask = ask
        Task { await ask.stop(open.sessionID) }
    }

    private func askAgain() {
        guard let copy = ask.copy, let open = ask.openConversation(of: copy) else { return }
        ask.askAgain(open.sessionID)
    }

    private func chooseProgram() {
        guard let window, let app = project.app, let copy = ask.copy else { return }
        let agent = ask.openConversation(of: copy)?.agent ?? .defaultAgent
        AgentProgramPanel.ask(for: agent, over: window, app: app)
    }

    private func open(_ reference: FileReference) {
        guard let copy = ask.copy else { return }
        onOpen?(reference, copy)
    }

    /// The `⌄` menu: the copy's conversations, a new one, the finished ones in Sessions, and Open in terminal and
    /// Finish of the open one.
    private func showMenu() {
        guard let window, let copy = ask.copy else { return }
        let ask = ask
        let open = ask.openConversation(of: copy)
        var entries: [MenuEntry] = [.header("CONVERSATIONS")]
        for conversation in ask.conversations(of: copy) {
            var item = MenuItem(conversation.title) { ask.open(conversation.sessionID) }
            item.tick = conversation.sessionID == open?.sessionID
            item.isCurrent = item.tick == true
            entries.append(.item(item))
        }
        entries.append(.divider)
        var new = MenuItem("New conversation") { [weak self] in self?.startNew() }
        new.tick = false
        var finished = MenuItem(
            "Finished — in Sessions",
            key: Keymap.keys(ofCommand: "sessions", in: project.app?.settings.keymap ?? [:])
        ) { [weak project] in project?.pick(.sessions) }
        finished.tick = false
        entries += [.item(new), .item(finished)]
        if let open {
            let id = open.sessionID
            var terminal = MenuItem("Open in terminal") { Task { await ask.openInTerminal(id) } }
            terminal.tick = false
            var finish = MenuItem("Finish conversation") { ask.finish(id) }
            finish.tick = false
            entries += [.divider, .item(terminal), .item(finish)]
        }
        let menu = PopupMenu(entries, width: max(0, bounds.width - AskMetrics.menuInset))
        title.isOn = true
        let anchor = title.convert(title.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in self?.title.isOn = false }
    }

    // MARK: - Layout

    override package func layout() {
        super.layout()
        let headerHeight = Metrics.tabStripHeight
        let width = max(0, bounds.width - 1)
        header.frame = NSRect(x: 1, y: 0, width: width, height: headerHeight)
        let plus = AskMetrics.plusButton
        let plusX = width - AskMetrics.headerRight - plus
        newButton.frame = NSRect(x: plusX, y: (headerHeight - plus) / 2, width: plus, height: plus)
        let titleRoom = max(0, plusX - AskMetrics.headerGap - AskMetrics.headerLeft)
        title.frame = NSRect(
            x: AskMetrics.headerLeft,
            y: (headerHeight - AskMetrics.titleHeight) / 2,
            width: min(title.fittingWidth, titleRoom),
            height: AskMetrics.titleHeight
        )
        let inputHeight = input.fittingHeight
        input.frame = NSRect(x: 1, y: bounds.height - inputHeight, width: width, height: inputHeight)
        let body = NSRect(x: 1, y: headerHeight, width: width, height: max(0, input.frame.minY - headerHeight))
        empty.frame = body
        conversation.frame = body
    }
}

/// Key codes the panel reads.
private enum AskKey {
    static let enter: UInt16 = 36
    static let keypadEnter: UInt16 = 76
}

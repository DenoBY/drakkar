import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The Workspace settings of a project, as a card over its window.
///
/// Drakkar's own settings are saved when the card closes, by Done or Ask the agent to set up. Cancel, Esc and
/// closing the window drop the edits, asking "Discard changes?" first while any form shown has some. Done (Close in Project) also marks the project set up and runs `onDone`, such
/// as the New workspace that "Set up workspaces for …?" held back. This Mac → Project asks "Move settings
/// to the project?" first when `.drakkar/workspace/` has scripts git does not track. Project → This Mac asks "Move
/// settings back to this Mac?" over the card first. Edits `.drakkar/workspace/workspace.json` took over from keep
/// the card open with Reload. While the card is open, ``WorkspaceSettingsState/openCount`` counts
/// it: an agent's save shows no notice then, and the card reads it again, with the box with Allow.
///
/// In the window of a folder of several repositories the title lists the folder and its projects; each one
/// picked shows its own settings, and Done keeps the edits of all (``WorkspaceSettingsSelection``). A project on
/// two machines or more splits the card: the copy list of all machines, each line saying which machines lack it, with
/// Send, beside the part of the machine picked in its head, or over it while the window is too narrow for the wide
/// card; Done keeps the edits of every machine (``WorkspaceSettingsMachines``).
@MainActor
final class WorkspaceSettingsSheet {
    private let machines: WorkspaceSettingsMachines
    private let card: WorkspaceSettingsCard
    private var hosting: NSHostingView<AnyView>?
    /// Whether the card shows a project on several machines in two columns, as the hosting view was last given.
    private var isWide = false
    /// The height the content wanted when last measured, in the layout of ``isWide``.
    private var idealHeight: CGFloat?
    private weak var host: OverlayHost?
    private var loop: ObservationLoop?
    private var reloadLoop: ObservationLoop?
    /// Shows the question of Send under a line, Replace N files on <machine>?, over the card.
    private var sendLoop: ObservationLoop?
    private var sendDialog: DialogView?
    private var shownSendRequest: FileSendRequest?
    /// Shows the question of which version stays, of Share with all machines and of Choose, over the card.
    private var questionLoop: ObservationLoop?
    private var questionDialog: DialogView?
    private var shownQuestion: ShareQuestion?
    /// Shows Share parts of `.claude/` over the card.
    private var partsLoop: ObservationLoop?
    private var partsDialog: DialogView?
    private var shownParts: SharePartsQuestion.ID?
    /// The shared line whose Choose opens once the card is on screen, as Choose… of its notice asks.
    private var choosing: String?
    /// One per entry of the list of each machine shown: what its project waits for and its form follow its
    /// settings.
    private var waitLoops: [ObjectIdentifier: [ObservationLoop]] = [:]
    /// "Discard changes?" over the card, while it waits for the answer.
    private(set) var discardQuestion: DialogView?
    /// Gets the answer to ``discardQuestion``: true for Discard.
    private var discardAnswer: ((Bool) -> Void)?
    /// The project, or the folder of several repositories, whose window the card is over.
    private let projectName: String
    /// The caller does not hold the sheet, yet its buttons run through it until it closes.
    private var openSelf: WorkspaceSettingsSheet?
    private let askAgent: (ProjectStore) -> Void
    private let onDone: (() -> Void)?

    /// Creates the card for `project`.
    ///
    /// - Parameters:
    ///   - project: The project whose settings it edits; a repository of a folder of several is shown in
    ///     the folder's list.
    ///   - machines: The machines the project lives on, the store of `project`'s among them.
    ///   - isReachable: Whether the machine named so answers now.
    ///   - askAgent: Types the setup request about the project shown into an agent; the card has closed
    ///     by then.
    ///   - onDone: Runs after Done (Close in Project) saved and closed the card, such as making the
    ///     workspace the user asked for before setting up; Cancel, Esc and Ask the agent do not run it.
    init(
        project: ProjectStore,
        machines: [WorkspaceSettingsMachine] = [],
        isReachable: @escaping (String) -> Bool = { _ in true },
        askAgent: @escaping (ProjectStore) -> Void,
        onDone: (() -> Void)? = nil
    ) {
        self.machines = WorkspaceSettingsMachines(project: project, machines: machines, isReachable: isReachable)
        card = WorkspaceSettingsCard()
        self.askAgent = askAgent
        self.onDone = onDone
        projectName = (project.owner ?? project).project.name
        card.onCancel = { [weak self] in self?.cancel() }
        // The window asked before it closed (``mayCloseWindow()``), or it closes without a question, as at a quit.
        card.onWindowClose = { [weak self] in self?.close(saving: false) }
        // A window narrowed or widened past the wide card's room changes its layout.
        card.onResize = { [weak self] in self?.render(measuring: false) }
        self.machines.delegate = self
    }

    /// The projects of the machine shown.
    private var selection: WorkspaceSettingsSelection { machines.selection }

    /// The form shown.
    var form: WorkspaceSettingsForm { machines.form }

    /// True from ``show(in:)`` until the card appears.
    var isAboutToAppear: Bool { host != nil && loop == nil }

    /// Shows the card over `window`, once it has read what it shows: its height is right from the start.
    func show(in window: NSWindow) {
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        openSelf = self
        machines.startCounting()
        let machines = machines
        Task { [weak self] in
            await machines.firstRead()
            self?.present()
        }
        Task { [weak self] in
            try? await Task.sleep(for: WorkspaceSettingsSelection.readLimit)
            self?.present()
        }
    }

    private func present() {
        guard loop == nil else { return }
        guard let host else {
            // The window closed while the card waited for its read.
            machines.stopCounting()
            openSelf = nil
            return
        }
        host.present(card, scrim: true, dismissOnOutsideClick: nil, focus: card)
        // The card grows with the copy list and shrinks to fit a short window.
        loop = ObservationLoop { [weak self] in self?.render() }
        // Follows the project picked: its file is read again when it is shown.
        reloadLoop = ObservationLoop { [weak self] in
            guard let self, let project = form.project else { return }
            _ = project.settings.revision
            form.diskChanged()
        }
        followWaits(of: selection)
        sendLoop = ObservationLoop { [weak self] in self?.presentSendDialog() }
        questionLoop = ObservationLoop { [weak self] in self?.presentQuestion() }
        partsLoop = ObservationLoop { [weak self] in self?.presentParts() }
        if let line = choosing {
            choosing = nil
            machines.askToChoose(line: line)
        }
    }

    /// True when the card shows the shared lines of the tab of `project`.
    func shows(_ project: ProjectStore) -> Bool {
        machines.syncTab === project.tabStore
    }

    /// Asks which version of the shared line `line` (`docs/`) every machine keeps, now or once the card is on screen.
    func choose(_ line: String) {
        if loop == nil { choosing = line } else { machines.askToChoose(line: line) }
    }

    /// Shows the question of which version stays: of Share with all machines of a line whose versions differ, Share
    /// moving the line, and of Choose of a shared line changed on several machines, Keep sending the version picked to
    /// the others; Cancel leaves the line as it was.
    private func presentQuestion() {
        let question = machines.pendingQuestion
        guard question?.id != shownQuestion?.id else { return }
        questionDialog?.close()
        questionDialog = nil
        shownQuestion = nil
        guard let question, let window = card.window else { return }
        shownQuestion = question
        let machines = machines
        let dialog = ShareDialog.make(question) { [weak self] version in
            self?.questionDialog?.close()
            self?.questionDialog = nil
            machines.answer(question, with: version)
        }
        questionDialog = dialog
        dialog.show(in: window)
    }

    /// Shows Share parts of `.claude/`; Share shares the folders ticked, asking which version stays of each one that
    /// differs on the machines, and Cancel leaves the folder as it was.
    private func presentParts() {
        let question = machines.pendingParts
        guard question?.id != shownParts else { return }
        partsDialog?.close()
        partsDialog = nil
        shownParts = nil
        guard let question, let window = card.window else { return }
        shownParts = question.id
        let machines = machines
        let dialog = SharePartsDialog.make(question) { [weak self] paths in
            self?.partsDialog?.close()
            self?.partsDialog = nil
            machines.answer(question, with: paths)
        }
        partsDialog = dialog
        dialog.show(in: window)
    }

    /// Shows the question of Send, the answer going to that very question; none closes it.
    private func presentSendDialog() {
        let request = machines.sender.request
        guard request != shownSendRequest else { return }
        sendDialog?.close()
        sendDialog = nil
        shownSendRequest = nil
        guard let request, let window = card.window else { return }
        shownSendRequest = request
        let machines = machines
        let dialog = SendDialog.make(request) { [weak self] confirmed in
            self?.sendDialog?.close()
            self?.sendDialog = nil
            Task { await machines.answerSend(request, confirmed) }
        }
        sendDialog = dialog
        dialog.show(in: window)
    }

    /// Follows every project of the folder on the machine of `selection`, once: Allow on the folder's item, an
    /// edit in a project's item and an agent's save change what the folder's boxes show and the forms shown
    /// before; the one on screen is read again by `reloadLoop`.
    private func followWaits(of selection: WorkspaceSettingsSelection) {
        let key = ObjectIdentifier(selection)
        guard loop != nil, waitLoops[key] == nil else { return }
        waitLoops[key] = selection.choices.indices.map { index in
            ObservationLoop {
                _ = selection.choices[index].store.settings.revision
                Task {
                    selection.diskChanged(of: index)
                    await selection.readWaits(of: index)
                }
            }
        }
    }

    /// Opens the project list in the title, when the card has one.
    func openProjectList() {
        selection.isMenuOpen = !selection.choices.isEmpty
    }

    /// Opens the machine list in the title, when the card has one.
    func openMachineList() {
        machines.isMenuOpen = machines.showsMachines
    }

    /// Sizes the card to its content, at most the window less a margin; the body scrolls beyond that.
    ///
    /// The card is wide, in two columns, while the window holds it with its margin.
    ///
    /// - Parameter measuring: Measures the content again; without it, as when the window resizes, the last height
    ///   serves unless the layout changes.
    private func render(measuring: Bool = true) {
        guard let host else { return }
        // A copy of the content that does not scroll tells the height it wants; reading the form here
        // makes the loop run again when a line or a pattern is added.
        let form = form
        _ = (
            form.setup, form.fullSetup, form.teardown, form.copyRows, form.suggestions, form.snapshot,
            form.languageServersAllowed, form.drakkarFolder, form.sharing, form.failedTeardowns,
            selection.waitingProjects, machines.syncTab?.windowApp?.sharedFiles.statuses
        )
        let room = host.bounds.width - WorkspaceSettingsMetrics.windowMargin
        let wide = room >= WorkspaceSettingsMetrics.wideWidth
        let ideal =
            !measuring && wide == isWide && idealHeight != nil
            ? idealHeight ?? 0
            : NSHostingView(rootView: view(scrolls: false, wide: wide)).fittingSize.height.rounded(.up)
        idealHeight = ideal
        let height = min(ideal, host.bounds.height - WorkspaceSettingsMetrics.windowMargin)
        let width = min(wide ? WorkspaceSettingsMetrics.wideWidth : WorkspaceSettingsMetrics.width, room)
        if let hosting {
            if wide != isWide { hosting.rootView = view(scrolls: true, wide: wide) }
        } else {
            let hosting = NSHostingView(rootView: view(scrolls: true, wide: wide))
            hosting.sizingOptions = []
            card.addSubview(hosting)
            self.hosting = hosting
        }
        isWide = wide
        card.frame = NSRect(
            x: ((host.bounds.width - width) / 2).rounded(),
            y: ((host.bounds.height - height) / 2).rounded(),
            width: width,
            height: height
        )
        hosting?.frame = card.bounds
    }

    private func view(scrolls: Bool, wide: Bool) -> AnyView {
        AnyView(
            WorkspaceSettingsContent(
                machines: machines,
                scrolls: scrolls,
                isWide: wide,
                done: { [weak self] in self?.done() },
                cancel: { [weak self] in self?.cancel() },
                askAgent: { [weak self] in self?.ask() },
                addFiles: { [weak self] shared in self?.addFiles(shared: shared) },
                moveToProject: { [weak self] in self?.moveToProject() },
                moveToThisMac: { [weak self] in self?.confirmMove() },
                reload: { [weak self] in self?.form.reloadFromFile() }
            )
        )
    }

    /// Done, or Close in Project: the settings are kept and every project shown counts as set up, edited
    /// or not.
    private func done() {
        let projects = machines.shownForms.compactMap(\.project)
        guard close(saving: true) else { return }
        for project in projects { project.settings.markWorkspaceSetupAnswered() }
        onDone?()
    }

    /// Closes the card, saving the edits first when `saving`.
    ///
    /// - Returns: False when the card stays open: the repository's file took over, and the card says so.
    @discardableResult
    private func close(saving: Bool) -> Bool {
        if saving, !machines.save() { return false }
        answerDiscard(false)
        loop = nil
        reloadLoop = nil
        sendLoop = nil
        questionLoop = nil
        questionDialog?.close()
        questionDialog = nil
        partsLoop = nil
        partsDialog?.close()
        partsDialog = nil
        sendDialog?.close()
        sendDialog = nil
        waitLoops = [:]
        host?.dismiss(card)
        host = nil
        machines.stopCounting()
        openSelf = nil
        return true
    }

    /// Cancel and Esc: closes the card at once without edits; with edits in any form shown, on any machine, asks
    /// "Discard changes?" first, and Keep editing leaves the card as it is.
    func cancel() {
        guard machines.hasEdits else {
            close(saving: false)
            return
        }
        askToDiscard { [weak self] discard in
            if discard { self?.close(saving: false) }
        }
    }

    /// Whether a form shown, on any machine, has edits not saved.
    var hasEdits: Bool { machines.hasEdits }

    /// Asks "Discard changes?" before the window closes while the card has edits; true when it may close, the card
    /// going with it unsaved.
    func mayCloseWindow() async -> Bool {
        guard machines.hasEdits else { return true }
        return await withCheckedContinuation { continuation in
            // The question already on screen gets the answer; the window waits for another close.
            if !askToDiscard({ continuation.resume(returning: $0) }) { continuation.resume(returning: false) }
        }
    }

    /// Shows "Discard changes?" over the card: Discard (⌘↵) answers true, Keep editing (Esc) false.
    ///
    /// - Returns: False when it could not ask: the question is on screen already, or the card is not.
    @discardableResult
    private func askToDiscard(_ answer: @escaping (Bool) -> Void) -> Bool {
        guard discardQuestion == nil, let window = card.window else { return false }
        let line = TextLabel(
            WorkspaceSettingsForm.discardLine(project: projectName),
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        ).wraps()
        let keep = ChromeButton("Keep editing", style: .plain)
        let discard = ChromeButton("Discard", style: .destructive)
        let dialog = DialogView(
            title: WorkspaceSettingsForm.discardTitle,
            width: WorkspaceSettingsMetrics.moveWidth,
            body: TextDialogBody([line]),
            hint: [.confirm("discard"), .keys("Esc", "keep editing")],
            buttons: [keep, discard]
        )
        // Dropping the edits cannot be undone: ⌘↵, not ↵.
        dialog.requiresCommandForDefault = true
        keep.onPress = { [weak self] in self?.answerDiscard(false) }
        dialog.onCancel = { [weak self] in self?.answerDiscard(false) }
        discard.onPress = { [weak self] in self?.answerDiscard(true) }
        dialog.onDefault = { [weak self] in self?.answerDiscard(true) }
        discardQuestion = dialog
        discardAnswer = answer
        dialog.show(in: window)
        return true
    }

    /// Closes "Discard changes?" and hands its answer on, once.
    func answerDiscard(_ discard: Bool) {
        let answer = discardAnswer
        discardAnswer = nil
        discardQuestion?.close()
        discardQuestion = nil
        answer?(discard)
    }

    /// This Mac → Project: with scripts in `.drakkar/workspace/` git does not track, "Move settings to the project?"
    /// over the card names them and asks Committed or Kept local; otherwise the file is written at once.
    private func moveToProject() {
        Task {
            guard let project = form.project else { return }
            let folder = await project.settings.drakkarFolder()
            let cardStillOpen = card.window != nil
            guard cardStillOpen else { return }
            guard folder.isUntracked, !folder.scripts.isEmpty else {
                form.saveToRepository()
                return
            }
            confirmMoveToProject(scripts: folder.scripts, sharing: await project.settings.movingFolderSharing())
        }
    }

    private func confirmMoveToProject(scripts: [String], sharing: WorkspaceFileSharing) {
        guard let window = card.window else { return }
        let body = MoveToProjectBody(scripts: scripts, sharing: sharing)
        let cancel = ChromeButton("Cancel", style: .plain)
        let move = ChromeButton("Move", style: .primary)
        let dialog = DialogView(
            title: "Move settings to the project?",
            width: WorkspaceSettingsMetrics.moveWidth,
            body: body,
            hint: [.confirm("move"), .cancel],
            buttons: [cancel, move]
        )
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        let confirm: () -> Void = { [weak self, weak dialog, weak body] in
            guard let body else { return }
            dialog?.close()
            self?.form.saveToRepository(sharing: body.sharing)
        }
        cancel.onPress = close
        dialog.onCancel = close
        move.onPress = confirm
        dialog.onDefault = confirm
        dialog.show(in: window)
    }

    /// Project → This Mac: "Move settings back to this Mac?" over the card, with what becomes of the
    /// scripts in `.drakkar/workspace/`; Move deletes the file.
    private func confirmMove() {
        Task {
            guard let project = form.project else { return }
            confirmMove(folder: await project.settings.drakkarFolder())
        }
    }

    private func confirmMove(folder: DrakkarFolderFiles) {
        guard let window = card.window else { return }
        let deleted = TextLabel().wraps()
        deleted.attributedStringValue = Self.deletedText
        let notes =
            ["Setup, teardown and the copy list stay as they are."] + WorkspaceSettingsForm.moveBackLines(folder)
        let lines = notes.map { text in
            TextLabel(text, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
        }
        let cancel = ChromeButton("Cancel", style: .plain)
        let move = ChromeButton("Move", style: .primary)
        let dialog = DialogView(
            title: "Move settings back to this Mac?",
            width: WorkspaceSettingsMetrics.moveWidth,
            body: TextDialogBody([deleted] + lines, spacing: DesignTokens.Space.s6),
            hint: [.confirm("move"), .cancel],
            buttons: [cancel, move]
        )
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        let confirm: () -> Void = { [weak self, weak dialog] in
            dialog?.close()
            self?.form.moveToThisMac()
        }
        cancel.onPress = close
        dialog.onCancel = close
        move.onPress = confirm
        dialog.onDefault = confirm
        dialog.show(in: window)
    }

    /// `.drakkar/workspace/workspace.json is deleted from the project.`, the path in mono.
    private static var deletedText: NSAttributedString {
        let text = NSMutableAttributedString(
            string: WorkspaceConfig.relativePath,
            attributes: [.font: Typography.monoRow, .foregroundColor: Theme.Color.textPrimary.nsColor]
        )
        text.append(
            NSAttributedString(
                string: " is deleted from the project.",
                attributes: [.font: DesignTokens.Text.body.nsFont, .foregroundColor: Theme.Color.textBody.nsColor]
            )
        )
        return text
    }

    private func ask() {
        let project = form.project
        guard machines.save() else { return }
        close(saving: false)
        if let project { askAgent(project) }
    }

    private func addFiles(shared: Bool) {
        guard let window = card.window, let root = form.project?.project.root else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FinderPaths.panelStart(root)
        panel.message = "Choose untracked files or folders to copy into new workspaces"
        panel.prompt = "Add"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in self?.add(urls, shared: shared) }
        }
    }
}

extension WorkspaceSettingsSheet {
    /// Adds what the open panel picked to the shared lines or the machine's own; an agent's settings folder, such as
    /// `.claude/`, picked for the shared lines asks which of its folders go instead (``SharePartsDialog``).
    fileprivate func add(_ urls: [URL], shared: Bool) {
        var urls = urls
        if shared, machines.showsMachines, let index = urls.firstIndex(where: { form.settingsFolder(at: $0) != nil }),
            let folder = form.settingsFolder(at: urls[index])
        {
            urls.remove(at: index)
            machines.askToShareParts(of: folder)
        }
        if !urls.isEmpty { form.addCopy(urls, shared: shared) }
    }
}

extension WorkspaceSettingsSheet: WorkspaceSettingsMachinesDelegate {
    func machines(_ machines: WorkspaceSettingsMachines, shows selection: WorkspaceSettingsSelection) {
        followWaits(of: selection)
    }
}

/// The card's frame: chrome surface, control border, large corners; Esc cancels it.
private final class WorkspaceSettingsCard: Surface {
    var onCancel: (() -> Void)?
    /// Told when the window under the card closes.
    var onWindowClose: (() -> Void)?
    /// Told when the window under the card changes size.
    var onResize: (() -> Void)?

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        clipsToBounds = true
        // Without a flexible margin AppKit does not tell the card when the window resizes.
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        onResize?()
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    // Closing the window drops the edits, asked about before it closed; the sheet holds itself until it closes.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard let window else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    @objc private func windowWillClose() {
        onWindowClose?()
    }
}

import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the project dialogs.
///
/// The project close dialog is 640 wide, Close the pane and Close the tab 480, the first-commit
/// dialog 520 and "Set up workspaces for …?" 480 with its lines 6 apart.
private enum ProjectDialogMetrics {
    static let closeWidth = Scale.length(640)
    static let closePaneWidth = Scale.length(480)
    static let firstCommitWidth = Scale.length(520)
    static let setUpWidth = Scale.length(480)
    static let setUpSpacing: CGFloat = DesignTokens.Space.s6
    /// One line of the close dialog: 18 points, 400 wide before the dialog sizes it.
    static let lineHeight: CGFloat = DesignTokens.Size.s18
    static let lineWidth = Scale.length(400)
    /// The status line: dot 8 points at 5 down, text after a 16-point column, detail 6 points after.
    static let dotTop: CGFloat = DesignTokens.Space.s5
    static let dotColumn: CGFloat = DesignTokens.Size.s16
    static let detailGap: CGFloat = DesignTokens.Space.s6
    /// The note under "Don't ask again" lines up with its text: checkbox 14 + gap 8.
    static let noteIndent = Metrics.checkboxSize + DesignTokens.Space.s8
    /// `✻ fix-reattach?` after the title: name in mono 13, 4 points after the glyph, 20 tall.
    static let nameGap: CGFloat = DesignTokens.Space.s4
    static let nameHeight: CGFloat = DesignTokens.Size.s20
    /// A tab of Close other tabs: glyph centred in 16 points, name and programs 8 apart, rows 4
    /// apart; the programs in mono 12.
    static let tabGlyphColumn: CGFloat = DesignTokens.Size.s16
    static let tabRowGap: CGFloat = DesignTokens.Space.s4
    /// Tabs listed by name in Close other tabs; more are counted.
    static let listedTabs = 6
}

/// Builds the dialogs a project asks for in ``ProjectStore/dialog``.
@MainActor
enum ProjectDialogs {
    /// "Close ✻ fix-reattach?": keep the agent running in the background, stop it, or cancel.
    static func close(_ request: CloseRequest, project: ProjectStore, hooks: WindowHooks) -> DialogView? {
        // Close other tabs asks about the tabs of every place of the strip.
        guard let entry = request.tabIDs.first.flatMap(project.stripTab(id:)) else { return nil }
        let tab = entry.tab
        let pane = request.paneID.flatMap { tab.panes[$0] } ?? tab.statusPane
        // swiftlint:disable:next default_agent_fallback - the tab's agent pane went meanwhile
        let agent = pane?.kind ?? .defaultAgent
        let name = entry.store.tabState.title(of: tab)
        let isWorkspace = !entry.store.workspace(of: tab).isMain
        let status = pane?.displayStatus ?? .working
        let others = request.tabIDs.count - 1
        let waitsForWorkspaces = status.waitsOnlyForWorkspaces
        let line =
            if waitsForWorkspaces {
                StatusLine(
                    dot: status.dotStyle,
                    text: WorkspaceWaitWording.line(agent, count: pane?.holdingWorkspaces ?? 0),
                    detail: WorkspaceWaitWording.detail(names: pane?.holdingNames ?? [])
                )
            } else if status == .needsYou {
                StatusLine(
                    dot: status.dotStyle,
                    text: "\(agent.name) is waiting for you",
                    detail: pane?.activity ?? "",
                    detailStyle: DesignTokens.Text.small
                )
            } else {
                StatusLine(
                    dot: status.dotStyle,
                    text: "\(agent.name) is working",
                    detail: pane?.statusDetail.map { "(\($0))" } ?? ""
                )
            }
        let keepHint =
            "Keep running closes the tab only: the session goes on and "
            + (isWorkspace
                ? "\(name) stays in the sidebar with its status; click it to open the tab again."
                : "stays under \(entry.store.mainName) in the sidebar.")
            + (others > 0 ? " The same goes for \(plural(others, "more busy tab"))." : "")
            + (waitsForWorkspaces ? WorkspaceWaitWording.keepNote : "")
        let hint = TextLabel(keepHint, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
        let dontAsk = Checkbox("Don’t ask again", isOn: false)
        let settingsNote = SettingsNote(
            lead: "Keeps running in the background from then on. Change it in",
            link: "Settings › General › Close tab.",
            hooks: hooks
        )

        // Forget removes the row, so an agent kept running would have nowhere to show.
        let canKeep = request.paneID == nil && request.forgetting == nil
        var parts: [NSView] = [line]
        if canKeep { parts += [hint, dontAsk, settingsNote] }
        let body = TextDialogBody(parts, spacing: DesignTokens.Space.s12)

        let cancel = ChromeButton("Cancel", style: .plain)
        let stop = ChromeButton("Stop \(agent.name)", style: .destructive)
        let keep = ChromeButton("Keep running in the background", style: .primary)
        let accessory = TitleName(glyph: agent.mark, color: agent.markColor, name: name + "?")
        let dialog = DialogView(
            title: request.forgetting == nil ? "Close" : "Forget",
            accessory: accessory,
            width: ProjectDialogMetrics.closeWidth,
            body: body,
            hint: [.confirm(canKeep ? "keep running" : "stop"), .cancel],
            buttons: canKeep ? [cancel, stop, keep] : [cancel, stop]
        )
        cancel.onPress = { [weak project] in project?.tabState.answerClose(.cancel) }
        stop.onPress = { [weak project, weak dontAsk] in
            project?.tabState.answerClose(.stop, dontAskAgain: dontAsk?.isOn ?? false)
        }
        keep.onPress = { [weak project, weak dontAsk] in
            project?.tabState.answerClose(.keepRunning, dontAskAgain: dontAsk?.isOn ?? false)
        }
        dialog.onCancel = { [weak project] in project?.tabState.answerClose(.cancel) }
        dialog.onDefault = { [weak project, weak dontAsk] in
            project?.tabState.answerClose(canKeep ? .keepRunning : .stop, dontAskAgain: dontAsk?.isOn ?? false)
        }
        return dialog
    }

    /// "Close the pane?": a program runs in a shell pane, and closing stops it.
    static func closePane(_ request: PaneCloseRequest, project: ProjectStore, hooks: WindowHooks) -> DialogView {
        let running = TextLabel().wraps()
        let program = RunningPrograms.parts(
            names: request.program.map { [$0] } ?? [],
            unnamed: request.program == nil ? 1 : 0
        )
        running.attributedStringValue = runningText(program, count: 1)
        let dontAsk = Checkbox("Don’t ask again", isOn: false)
        let settingsNote = SettingsNote(
            lead: "Turns off",
            link: "Settings › General › Close pane.",
            tail: "Panes at the shell prompt never ask.",
            hooks: hooks
        )
        let body = TextDialogBody([running, dontAsk, settingsNote], spacing: DesignTokens.Space.s12)

        let cancel = ChromeButton("Cancel", style: .plain)
        let close = ChromeButton("Close", style: .destructive)
        let dialog = DialogView(
            title: "Close the pane?",
            width: ProjectDialogMetrics.closePaneWidth,
            body: body,
            hint: [.confirm("close"), .cancel],
            buttons: [cancel, close]
        )
        let confirm: () -> Void = { [weak project, weak dontAsk] in
            project?.tabState.answerClosePane(close: true, dontAskAgain: dontAsk?.isOn ?? false)
        }
        cancel.onPress = { [weak project] in project?.tabState.answerClosePane(close: false) }
        close.onPress = confirm
        dialog.onCancel = { [weak project] in project?.tabState.answerClosePane(close: false) }
        dialog.onDefault = confirm
        return dialog
    }

    /// "Close the tab?" for × on a tab and Close tab, or "Close 2 tabs with running programs?" for
    /// Close other tabs: programs run in their shells, and closing stops them.
    ///
    /// - Returns: The dialog, or `nil` when none of its tabs is open any more.
    static func closeTabs(_ request: TabCloseRequest, project: ProjectStore, hooks: WindowHooks) -> DialogView? {
        // Close other tabs asks about the tabs of every place of the strip.
        let closing = request.tabs.compactMap { programs in
            project.stripTab(id: programs.tabID).map { entry in
                ClosingTab(
                    glyph: entry.tab.primaryKind,
                    name: entry.store.tabState.title(of: entry.tab),
                    programs: programs
                )
            }
        }
        return closeTabs(closing, origin: request.origin, hooks: hooks) { [weak project] closes, dontAskAgain in
            project?.tabState.answerCloseTabs(close: closes, dontAskAgain: dontAskAgain)
        }
    }

    struct ClosingTab {
        var glyph: AgentKind
        var name: String
        var programs: TabPrograms
    }

    /// The question about the programs that run in the shells of `closing`, of a project's window or of Scratch's.
    ///
    /// - Parameters:
    ///   - closing: The tabs.
    ///   - origin: What the user pressed.
    ///   - hooks: Opens the settings the note names.
    ///   - answer: Takes the answer: whether the tabs close, and whether such tabs close without asking from now on.
    /// - Returns: The dialog, or `nil` without tabs.
    static func closeTabs(
        _ closing: [ClosingTab],
        origin: TabCloseRequest.Origin,
        hooks: WindowHooks,
        answer: @escaping (_ closes: Bool, _ dontAskAgain: Bool) -> Void
    ) -> DialogView? {
        guard let first = closing.first else { return nil }
        let count = closing.map(\.programs.count).reduce(0, +)
        let title: String
        var parts: [NSView]
        switch origin {
        case .tab:
            title = "Close the tab?"
            let running = TextLabel().wraps()
            running.attributedStringValue = runningText(
                RunningPrograms.parts(first.programs),
                count: first.programs.count
            )
            parts = [running]
        case .otherTabs:
            let tabs = closing.count
            title =
                tabs == 1 && count == 1
                ? "Close 1 tab with a running program?"
                : "Close \(plural(tabs, "tab")) with running programs?"
            let lead = TextLabel(
                count == 1 ? "Closing stops it:" : "Closing stops them:",
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            )
            let shown = closing.prefix(ProjectDialogMetrics.listedTabs).map { tab in
                TabProgramsLine(glyph: tab.glyph, name: tab.name, programs: tab.programs)
            }
            parts = [lead, TabProgramsList(shown)]
            if closing.count > ProjectDialogMetrics.listedTabs {
                let more = closing.count - ProjectDialogMetrics.listedTabs
                parts.append(
                    TextLabel("and \(more) more", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
                )
            }
        }
        let dontAsk = Checkbox("Don’t ask again", isOn: false)
        let settingsNote = SettingsNote(
            lead: "Turns off",
            link: "Settings › General › Close pane.",
            tail: "Tabs and panes at the shell prompt never ask.",
            hooks: hooks
        )
        let body = TextDialogBody(parts + [dontAsk, settingsNote], spacing: DesignTokens.Space.s12)

        let cancel = ChromeButton("Cancel", style: .plain)
        let close = ChromeButton("Close", style: .destructive)
        let dialog = DialogView(
            title: title,
            width: ProjectDialogMetrics.closePaneWidth,
            body: body,
            hint: [.confirm("close"), .cancel],
            buttons: [cancel, close]
        )
        let confirm: () -> Void = { [weak dontAsk] in answer(true, dontAsk?.isOn ?? false) }
        cancel.onPress = { answer(false, false) }
        close.onPress = confirm
        dialog.onCancel = { answer(false, false) }
        dialog.onDefault = confirm
        return dialog
    }

    /// `nvim src/main.py is running in it; closing stops it.`, the commands in mono.
    ///
    /// - Parameters:
    ///   - programs: The phrase naming the programs.
    ///   - count: How many programs there are, named or not.
    /// - Returns: The sentence in the dialog's body style.
    private static func runningText(_ programs: [RunningPrograms.Part], count: Int) -> NSAttributedString {
        let body: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.Text.body.nsFont,
            .foregroundColor: Theme.Color.textBody.nsColor,
        ]
        let command: [NSAttributedString.Key: Any] = [
            .font: Typography.monoRow,
            .foregroundColor: Theme.Color.textPrimary.nsColor,
        ]
        let text = NSMutableAttributedString()
        for (index, part) in programs.enumerated() {
            // "a program" opens the sentence.
            let words =
                index == 0 && !part.isCommand ? part.text.prefix(1).uppercased() + part.text.dropFirst() : part.text
            text.append(NSAttributedString(string: words, attributes: part.isCommand ? command : body))
        }
        text.append(NSAttributedString(string: RunningPrograms.consequence(count: count), attributes: body))
        return text
    }

    /// "New workspace needs a first commit": commit all files, then the workspace is created.
    static func firstCommit(project: ProjectStore, hooks: WindowHooks) -> DialogView {
        let text = TextLabel(
            "Workspaces start from the last commit, and \(project.project.name) has none yet. "
                + "Commit your files first; the workspace is created right after.",
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        )
        .wraps()
        let body = TextDialogBody([text])
        let cancel = ChromeButton("Cancel", style: .plain)
        let commit = ChromeButton("Commit all files…", style: .primary)
        let dialog = DialogView(
            title: "New workspace needs a first commit",
            width: ProjectDialogMetrics.firstCommitWidth,
            body: body,
            hint: [.confirm("commit all files"), .cancel],
            buttons: [cancel, commit]
        )
        // The Commit window comes from another part of the app; without it nothing is committed.
        commit.isEnabled = hooks.git != nil
        let runCommit = { [weak project] in
            guard let project else { return }
            hooks.perform(
                .commit(
                    project,
                    CommitRequest(copy: project.main, allFiles: true, message: "Initial commit") { committed in
                        Task { @MainActor in
                            if committed {
                                await project.creations.firstCommitDone()
                            } else {
                                project.creations.cancelFirstCommit()
                            }
                        }
                    }
                )
            )
        }
        cancel.onPress = { [weak project] in project?.creations.cancelFirstCommit() }
        commit.onPress = runCommit
        dialog.onCancel = { [weak project] in project?.creations.cancelFirstCommit() }
        dialog.onDefault = runCommit
        return dialog
    }

    /// "Set up workspaces for drakkar?" before the first workspace of a project never set up: Nothing
    /// to set up makes it now, Ask the agent starts the setup assistant and makes none, Set up… opens
    /// Workspace settings and makes it after their Done; Esc makes none.
    ///
    /// - Parameters:
    ///   - question: The question, with the New workspace that asked.
    ///   - project: The project it asks about.
    ///   - openSettings: Opens Workspace settings of the project; the closure runs after their Done.
    /// - Returns: The question's dialog.
    static func setUpWorkspaces(
        _ question: WorkspaceSetupQuestion,
        project: ProjectStore,
        openSettings: @escaping (_ onDone: @escaping () -> Void) -> Void
    ) -> DialogView {
        let lead = TextLabel(
            "New workspaces get only your branch and synced files.",
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        )
        .wraps()
        var parts: [NSView] = [lead]
        if !question.notCopied.isEmpty {
            let missing = RichText()
                .add("Not copied yet: ", DesignTokens.Text.small.nsFont, Theme.Color.textMuted)
                .add(question.notCopied.listed, CodeFont.field, Theme.Color.textPrimary)
                .label()
                .wraps()
            parts.append(missing)
        }
        let body = TextDialogBody(parts, spacing: ProjectDialogMetrics.setUpSpacing)

        let nothing = ChromeButton("Nothing to set up", style: .plain)
        nothing.toolTip = "Creates the workspace now; Drakkar will not ask again for this project"
        let agent = AgentKind.defaultAgent
        let ask = ChromeButton("Ask \(agent.mark) \(agent.name)", style: .secondary)
        ask.accentsAgentMark = true
        ask.toolTip = "Starts \(agent.name) in a setup tab; no workspace is created"
        let setUp = ChromeButton("Set up…", style: .primary)
        setUp.toolTip = "Opens Workspace settings; the workspace is created after Done"
        let dialog = DialogView(
            title: "Set up workspaces for \(project.project.name)?",
            width: ProjectDialogMetrics.setUpWidth,
            body: body,
            hint: [.confirm("set up"), .cancel],
            buttons: [ask, setUp],
            leadingButtons: [nothing]
        )
        // Answered once: a second click before the dialog closes must not open a second tab or sheet.
        var answered = false
        let answer: (WorkspaceSetupAnswer, @escaping (ProjectStore) -> Void) -> Void = { [weak project] answer, then in
            guard !answered, let project, case .setUpWorkspaces = project.dialog else { return }
            answered = true
            Task {
                await project.creations.answerWorkspaceSetup(answer)
                then(project)
            }
        }
        let request = question.request
        let runSetUp = {
            answer(.setUp) { project in
                openSettings { [weak project] in
                    guard let project else { return }
                    Task { await project.creations.newWorkspace(request) }
                }
            }
        }
        nothing.onPress = { answer(.nothing) { _ in } }
        ask.onPress = { answer(.askAgent) { project in SetupAssistant.ask(in: project) } }
        setUp.onPress = runSetUp
        dialog.onDefault = runSetUp
        dialog.onCancel = { [weak project] in project?.creations.cancelWorkspaceSetupQuestion() }
        return dialog
    }
}

/// What the close dialog says of an agent that waits only for the workspaces it created.
private enum WorkspaceWaitWording {
    /// `claude is waiting for 2 workspaces`.
    static func line(_ agent: AgentKind, count: Int) -> String {
        "\(agent.name) is waiting for \(plural(count, "workspace"))"
    }

    /// `(cart, login-form)`: the workspaces that hold it.
    static func detail(names: [String]) -> String {
        names.isEmpty ? "" : "(\(names.joined(separator: ", ")))"
    }

    /// Added to the hint of Keep running.
    static let keepNote = " Reports of its workspaces still reach it."
}

/// `● claude is waiting for you (Bash)` in the close dialog.
private final class StatusLine: FlippedView {
    private let dot: StatusDotView
    private let text: TextLabel
    private let detail: TextLabel

    init(dot: DotStyle, text: String, detail: String, detailStyle: TextStyle = DesignTokens.Text.monoSmall) {
        self.dot = StatusDotView(dot, diameter: Metrics.dotLarge)
        self.text = TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textBody)
        self.detail = TextLabel(detail, style: detailStyle, color: Theme.Color.textMuted)
        super.init(frame: .zero)
        [self.dot, self.text, self.detail].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: ProjectDialogMetrics.lineWidth, height: ProjectDialogMetrics.lineHeight)
    }

    override func layout() {
        super.layout()
        typealias Dims = ProjectDialogMetrics
        let dotSize = Metrics.dotLarge
        dot.frame = NSRect(x: 0, y: Dims.dotTop, width: dotSize, height: dotSize)
        let width = text.fittingWidth
        place(text, x: Dims.dotColumn, height: Dims.lineHeight, width: width)
        let detailX = Dims.dotColumn + width + Dims.detailGap
        place(detail, x: detailX, height: Dims.lineHeight, width: max(0, bounds.width - detailX))
    }
}

/// `❯ main  npm run dev` in Close other tabs: the tab and the programs that closing stops.
private final class TabProgramsLine: FlippedView {
    private let glyph: TextLabel
    private let name: TextLabel
    private let programs = TextLabel()

    init(glyph kind: AgentKind, name: String, programs tabPrograms: TabPrograms) {
        glyph = TextLabel(mark: kind, font: Typography.row)
        glyph.alignment = .center
        self.name = TextLabel(name, font: Typography.row, color: Theme.Color.textPrimary)
        super.init(frame: .zero)
        let mono = DesignTokens.Text.monoLabel.nsFont
        let text = NSMutableAttributedString()
        for part in RunningPrograms.parts(tabPrograms) {
            let font = part.isCommand ? mono : Typography.row
            text.append(
                NSAttributedString(
                    string: part.text,
                    attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
                )
            )
        }
        programs.attributedStringValue = text
        [glyph, self.name, programs].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: ProjectDialogMetrics.lineWidth, height: ProjectDialogMetrics.lineHeight)
    }

    override func layout() {
        super.layout()
        typealias Dims = ProjectDialogMetrics
        let height = bounds.height
        place(glyph, x: 0, height: height, width: Dims.tabGlyphColumn)
        let nameX = Dims.tabGlyphColumn + DesignTokens.Space.s8
        let nameWidth = min(name.fittingWidth, max(0, bounds.width - nameX))
        place(name, x: nameX, height: height, width: nameWidth)
        let programsX = nameX + nameWidth + DesignTokens.Space.s8
        place(programs, x: programsX, height: height, width: max(0, bounds.width - programsX))
    }
}

/// The tabs of Close other tabs, one line each.
private final class TabProgramsList: FlippedView, DialogBody {
    private let lines: [TabProgramsLine]

    init(_ lines: [TabProgramsLine]) {
        self.lines = lines
        super.init(frame: .zero)
        lines.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let count = CGFloat(lines.count)
        return ProjectDialogMetrics.lineHeight * count + ProjectDialogMetrics.tabRowGap * max(0, count - 1)
    }

    override func layout() {
        super.layout()
        for (index, line) in lines.enumerated() {
            let top = CGFloat(index) * (ProjectDialogMetrics.lineHeight + ProjectDialogMetrics.tabRowGap)
            line.frame = NSRect(x: 0, y: top, width: bounds.width, height: ProjectDialogMetrics.lineHeight)
        }
    }
}

/// The note under "Don't ask again": a lead, a link to Settings › General, and optional text after it.
///
/// The text after the link goes to a second line when the line is too narrow for it.
private final class SettingsNote: FlippedView, DialogBody {
    private let lead: TextLabel
    private let link: ChromeButton
    private let tail: TextLabel?

    init(lead: String, link: String, tail: String? = nil, hooks: WindowHooks) {
        self.lead = TextLabel(lead, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        self.link = ChromeButton(link, style: .link)
        self.tail = tail.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted) }
        super.init(frame: .zero)
        self.link.textFont = DesignTokens.Text.small.nsFont
        self.link.onPress = { hooks.perform(.openSettings(page: "general")) }
        addSubview(self.lead)
        addSubview(self.link)
        if let tail = self.tail { addSubview(tail) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: ProjectDialogMetrics.lineWidth, height: ProjectDialogMetrics.lineHeight)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let lines: CGFloat = tailFits(width: width) ? 1 : 2
        return ProjectDialogMetrics.lineHeight * lines
    }

    override func layout() {
        super.layout()
        typealias Dims = ProjectDialogMetrics
        let width = lead.fittingWidth
        place(lead, x: Dims.noteIndent, height: Dims.lineHeight, width: width)
        let linkWidth = link.intrinsicContentSize.width
        link.frame = NSRect(x: Dims.noteIndent + width + gap, y: 0, width: linkWidth, height: Dims.lineHeight)
        guard let tail else { return }
        if tailFits(width: bounds.width) {
            let x = link.frame.maxX + gap
            place(tail, x: x, height: Dims.lineHeight, width: max(0, bounds.width - x))
        } else {
            let lineWidth = max(0, bounds.width - Dims.noteIndent)
            place(tail, x: Dims.noteIndent, top: Dims.lineHeight, height: Dims.lineHeight, width: lineWidth)
        }
    }

    private func tailFits(width: CGFloat) -> Bool {
        guard let tail else { return true }
        let line = ProjectDialogMetrics.noteIndent + lead.fittingWidth + gap + link.intrinsicContentSize.width
        return line + gap + tail.fittingWidth <= width
    }

    /// Room to add between a label and the link for one space between their words: a label pads its text on both
    /// sides, the link does not.
    private var gap: CGFloat {
        let font: [NSAttributedString.Key: Any] = [.font: DesignTokens.Text.small.nsFont]
        let space = (" " as NSString).size(withAttributes: font).width
        let padding = (lead.fittingWidth - (lead.stringValue as NSString).size(withAttributes: font).width) / 2
        return max(0, space - padding)
    }
}

/// `✻ fix-reattach?` after a dialog title.
final class TitleName: FlippedView {
    private let glyph: TextLabel
    private let name: TextLabel

    init(glyph: String, color: RGBA = Theme.Color.accent, name: String) {
        self.glyph = TextLabel(marked: glyph, style: DesignTokens.Text.title, color: color)
        self.name = TextLabel(name, font: DesignTokens.Text.monoBody.nsFont, color: Theme.Color.textPrimary)
        super.init(frame: .zero)
        addSubview(self.glyph)
        addSubview(self.name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(
            width: glyph.fittingWidth + ProjectDialogMetrics.nameGap + name.fittingWidth,
            height: ProjectDialogMetrics.nameHeight
        )
    }

    override func layout() {
        super.layout()
        let width = glyph.fittingWidth
        place(glyph, x: 0, height: bounds.height, width: width)
        let nameX = width + ProjectDialogMetrics.nameGap
        place(name, x: nameX, height: bounds.height, width: bounds.width - nameX)
    }
}

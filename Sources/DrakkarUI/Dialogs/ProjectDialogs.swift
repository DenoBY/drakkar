import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the project dialogs from their boards.
///
/// The close dialog of `Main.dc.html` is 640 wide, Close the pane of `AppDialogs.dc.html` 480 and the
/// first-commit dialog of `NoGit.dc.html` 520.
private enum ProjectDialogMetrics {
    static let closeWidth: CGFloat = 640
    static let closePaneWidth: CGFloat = 480
    static let firstCommitWidth: CGFloat = 520
    /// One line of the close dialog: 18 points, 400 wide before the dialog sizes it.
    static let lineHeight: CGFloat = 18
    static let lineWidth: CGFloat = 400
    /// The status line: dot 8 points at 5 down, text after a 16-point column, detail 6 points after.
    static let dotTop: CGFloat = 5
    static let dotColumn: CGFloat = 16
    static let detailGap: CGFloat = 6
    /// The note under "Don't ask again" lines up with its text: checkbox 14 + gap 8.
    static let noteIndent: CGFloat = 22
    /// `✻ fix-reattach?` after the title: name in mono 13, 4 points after the glyph, 20 tall.
    static let nameFont: CGFloat = 13
    static let nameGap: CGFloat = 4
    static let nameHeight: CGFloat = 20
}

/// Builds the dialogs a project asks for in ``ProjectStore/dialog``.
@MainActor
enum ProjectDialogs {
    /// "Close ✻ fix-reattach?": keep the agent running in the background, stop it, or cancel.
    static func close(_ request: CloseRequest, project: ProjectStore, hooks: WindowHooks) -> DialogView? {
        guard let tab = request.tabIDs.first.flatMap(project.tab(id:)) else { return nil }
        let pane = request.paneID.flatMap { tab.panes[$0] } ?? tab.statusPane
        let name = project.title(of: tab)
        let isWorkspace = !project.workspace(of: tab).isMain
        let status = pane?.displayStatus ?? .working
        let what = status == .needsYou ? "claude is waiting for you" : "claude is working"
        let detail = pane?.statusDetail.map { "(\($0))" } ?? ""
        let others = request.tabIDs.count - 1

        let line = StatusLine(dot: status.dotStyle, text: what, detail: detail)
        let keepHint =
            "Keep running closes the tab only: the session goes on and "
            + (isWorkspace
                ? "\(name) stays in the sidebar with its status; click it to open the tab again."
                : "stays under \(project.mainName) in the sidebar.")
            + (others > 0 ? " The same goes for \(others) more busy tab\(others == 1 ? "" : "s")." : "")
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
        let stop = ChromeButton("Stop claude", style: .destructive)
        stop.toolTip = "Stops claude and closes the tab; the session can be resumed from Sessions"
        let keep = ChromeButton("Keep running in the background", style: .primary)
        keep.toolTip = "The tab closes; the session keeps running. Click the row in the sidebar to open it again"
        let accessory = TitleName(glyph: "✻", name: name + "?")
        let dialog = DialogView(
            title: request.forgetting == nil ? "Close" : "Forget",
            accessory: accessory,
            width: ProjectDialogMetrics.closeWidth,
            body: body,
            hint: canKeep ? "↵ keep running · Esc cancel" : "↵ stop · Esc cancel",
            buttons: canKeep ? [cancel, stop, keep] : [cancel, stop]
        )
        cancel.onPress = { [weak project] in project?.answerClose(.cancel) }
        stop.onPress = { [weak project, weak dontAsk] in
            project?.answerClose(.stop, dontAskAgain: dontAsk?.isOn ?? false)
        }
        keep.onPress = { [weak project, weak dontAsk] in
            project?.answerClose(.keepRunning, dontAskAgain: dontAsk?.isOn ?? false)
        }
        dialog.onCancel = { [weak project] in project?.answerClose(.cancel) }
        dialog.onDefault = { [weak project, weak dontAsk] in
            project?.answerClose(canKeep ? .keepRunning : .stop, dontAskAgain: dontAsk?.isOn ?? false)
        }
        return dialog
    }

    /// "Close the pane?": a program runs in a shell pane, and closing stops it.
    static func closePane(_ request: PaneCloseRequest, project: ProjectStore, hooks: WindowHooks) -> DialogView {
        let running = TextLabel().wraps()
        running.attributedStringValue = runningText(request.program)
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
        close.toolTip = "Closes the pane and stops what runs in it"
        let dialog = DialogView(
            title: "Close the pane?",
            width: ProjectDialogMetrics.closePaneWidth,
            body: body,
            hint: "↵ close · Esc cancel",
            buttons: [cancel, close]
        )
        let confirm: () -> Void = { [weak project, weak dontAsk] in
            project?.answerClosePane(close: true, dontAskAgain: dontAsk?.isOn ?? false)
        }
        cancel.onPress = { [weak project] in project?.answerClosePane(close: false) }
        close.onPress = confirm
        dialog.onCancel = { [weak project] in project?.answerClosePane(close: false) }
        dialog.onDefault = confirm
        return dialog
    }

    /// `nvim src/main.py is running in it; closing stops it.`, the command in mono.
    private static func runningText(_ program: String?) -> NSAttributedString {
        let body: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.Text.body.nsFont,
            .foregroundColor: Theme.Color.textBody.nsColor,
        ]
        guard let program else {
            return NSAttributedString(string: "A program is running in it; closing stops it.", attributes: body)
        }
        let text = NSMutableAttributedString(
            string: program,
            attributes: [.font: DesignTokens.Text.code.nsFont, .foregroundColor: Theme.Color.textPrimary.nsColor]
        )
        text.append(NSAttributedString(string: " is running in it; closing stops it.", attributes: body))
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
        commit.toolTip = "Opens Commit with every file checked"
        let dialog = DialogView(
            title: "New workspace needs a first commit",
            width: ProjectDialogMetrics.firstCommitWidth,
            body: body,
            hint: "↵ commit all files · Esc cancel",
            buttons: [cancel, commit]
        )
        // The Commit window comes from another part of the app; without it nothing is committed.
        commit.isEnabled = hooks.commit != nil
        let runCommit = { [weak project] in
            guard let project, let commitHook = hooks.commit else { return }
            commitHook(
                project,
                CommitRequest(copy: project.main, allFiles: true, message: "Initial commit") { committed in
                    Task { @MainActor in
                        if committed { await project.firstCommitDone() } else { project.cancelFirstCommit() }
                    }
                }
            )
        }
        cancel.onPress = { [weak project] in project?.cancelFirstCommit() }
        commit.onPress = runCommit
        dialog.onCancel = { [weak project] in project?.cancelFirstCommit() }
        dialog.onDefault = runCommit
        return dialog
    }
}

/// `● claude is waiting for you (Bash)` in the close dialog.
private final class StatusLine: FlippedView {
    private let dot: StatusDotView
    private let text: TextLabel
    private let detail: TextLabel

    init(dot: DotStyle, text: String, detail: String) {
        self.dot = StatusDotView(dot, diameter: Metrics.dotLarge)
        self.text = TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textBody)
        self.detail = TextLabel(detail, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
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

/// The note under "Don't ask again": `Turns off Settings › General › Close pane. Panes at the shell
/// prompt never ask.`, the Settings place a link to the General page.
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
        self.link.onPress = { hooks.openSettings?("general") }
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
        link.frame = NSRect(x: Dims.noteIndent + width, y: 0, width: linkWidth, height: Dims.lineHeight)
        guard let tail else { return }
        if tailFits(width: bounds.width) {
            let x = link.frame.maxX
            place(tail, x: x, height: Dims.lineHeight, width: max(0, bounds.width - x))
        } else {
            let lineWidth = max(0, bounds.width - Dims.noteIndent)
            place(tail, x: Dims.noteIndent, top: Dims.lineHeight, height: Dims.lineHeight, width: lineWidth)
        }
    }

    private func tailFits(width: CGFloat) -> Bool {
        guard let tail else { return true }
        let line = ProjectDialogMetrics.noteIndent + lead.fittingWidth + link.intrinsicContentSize.width
        return line + tail.fittingWidth <= width
    }
}

/// `✻ fix-reattach?` after a dialog title.
final class TitleName: FlippedView {
    private let glyph: TextLabel
    private let name: TextLabel

    init(glyph: String, name: String) {
        self.glyph = TextLabel(glyph, style: DesignTokens.Text.title, color: Theme.Color.accent)
        let font = NSFont(descriptor: Typography.monoRow.fontDescriptor, size: ProjectDialogMetrics.nameFont)
        self.name = TextLabel(name, font: font ?? Typography.monoRow, color: Theme.Color.textPrimary)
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

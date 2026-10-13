import AppKit
import DrakkarCore
import DrakkarState

/// Builds the dialogs a project asks for in ``ProjectStore/dialog``.
@MainActor
enum ProjectDialogs {
    /// "Close ✻ fix-reattach?": keep the agent running in the background, stop it, or cancel.
    static func close(_ request: CloseRequest, project: ProjectStore, hooks: WindowHooks) -> DialogView? {
        guard let tab = request.tabIDs.first.flatMap(project.tab(id:)) else { return nil }
        let pane = request.paneID.flatMap { tab.panes[$0] } ?? tab.agentPane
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
        let settingsNote = SettingsNote(hooks: hooks)

        let canKeep = request.paneID == nil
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
            title: "Close",
            accessory: accessory,
            width: 640,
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
            width: 520,
            body: body,
            hint: "↵ commit all files · Esc cancel",
            buttons: [cancel, commit]
        )
        let runCommit = { [weak project] in
            guard let project else { return }
            let finish: @MainActor (Bool) -> Void = { committed in
                Task { @MainActor in
                    if committed { await project.firstCommitDone() } else { project.cancelFirstCommit() }
                }
            }
            if let commitHook = hooks.commit {
                commitHook(project, CommitRequest(allFiles: true, message: "Initial commit") { finish($0) })
            } else {
                Task { @MainActor in finish(await project.commitAllFiles(message: "Initial commit")) }
            }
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

    override var fittingSize: NSSize { NSSize(width: 400, height: 18) }

    override func layout() {
        super.layout()
        dot.frame = NSRect(x: 0, y: 5, width: 8, height: 8)
        let width = text.fittingWidth
        place(text, x: 16, height: 18, width: width)
        place(detail, x: 16 + width + 6, height: 18, width: max(0, bounds.width - width - 22))
    }
}

/// "Keeps running in the background from then on. Change it in Settings › General › Close pane."
private final class SettingsNote: FlippedView {
    private let text = TextLabel(
        "Keeps running in the background from then on. Change it in",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let link = ChromeButton("Settings › General › Close pane.", style: .link)

    init(hooks: WindowHooks) {
        super.init(frame: .zero)
        link.textFont = DesignTokens.Text.small.nsFont
        link.onPress = { hooks.openSettings?("general") }
        addSubview(text)
        addSubview(link)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize { NSSize(width: 400, height: 18) }

    override func layout() {
        super.layout()
        let width = text.fittingWidth
        place(text, x: 22, height: 18, width: width)
        link.frame = NSRect(x: 22 + width, y: 0, width: link.intrinsicContentSize.width, height: 18)
    }
}

/// `✻ fix-reattach?` after a dialog title.
final class TitleName: FlippedView {
    private let glyph: TextLabel
    private let name: TextLabel

    init(glyph: String, name: String) {
        self.glyph = TextLabel(glyph, style: DesignTokens.Text.title, color: Theme.Color.accent)
        self.name = TextLabel(name, font: DesignTokens.Text.title.resized(to: 13), color: Theme.Color.textPrimary)
        self.name.font = NSFont(descriptor: Typography.monoRow.fontDescriptor, size: 13)
        super.init(frame: .zero)
        addSubview(self.glyph)
        addSubview(self.name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: glyph.fittingWidth + 4 + name.fittingWidth, height: 20)
    }

    override func layout() {
        super.layout()
        let width = glyph.fittingWidth
        place(glyph, x: 0, height: bounds.height, width: width)
        place(name, x: width + 4, height: bounds.height, width: bounds.width - width - 4)
    }
}

import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of "Run this setup?" (560 wide, body `gap: 12px`, label to field 6) and Show output.
enum RunSetupMetrics {
    static let width = Scale.length(560)
    static let outputWidth = Scale.length(640)
    static let bodyInsets = NSEdgeInsets(
        top: DesignTokens.Space.s14,
        left: DesignTokens.Space.s16,
        bottom: Scale.length(0),
        right: DesignTokens.Space.s16
    )
    static let gap: CGFloat = DesignTokens.Space.s12
    static let labelGap: CGFloat = DesignTokens.Space.s6
    static let labelHeight: CGFloat = DesignTokens.Size.s18
    static let fieldInsets = NSEdgeInsets(
        top: DesignTokens.Space.s7,
        left: DesignTokens.Space.s10,
        bottom: DesignTokens.Space.s7,
        right: DesignTokens.Space.s10
    )
    /// Show output keeps its text this tall at most and scrolls the rest.
    static let outputMaxHeight = Scale.length(360)
    /// The box naming a batch: `padding: 8px 10px`, one line at 12.5 points.
    static let batchInsets = NSEdgeInsets(
        top: DesignTokens.Space.s8,
        left: DesignTokens.Space.s10,
        bottom: DesignTokens.Space.s8,
        right: DesignTokens.Space.s10
    )
    static let batchRow: CGFloat = DesignTokens.Size.s22
}

/// The parts of "Run this setup?" that name the workspaces.
private struct RunSetupParts {
    let intro: TextLabel
    let batch: DialogBox
    let accessory: TextLabel
}

/// "Run this setup?" on screen, with what changes while it is open.
@MainActor
final class RunSetupSheet {
    // swiftlint:disable:previous ui_logic_whole_store - fills the labels of its dialog
    let dialog: DialogView
    /// The question it answers; another workspace may join it while it is open.
    private(set) var approval: SetupApproval
    private let intro: TextLabel
    private let batch: DialogBox
    private let accessory: TextLabel
    private weak var project: ProjectStore?

    fileprivate init(dialog: DialogView, approval: SetupApproval, parts: RunSetupParts, project: ProjectStore) {
        self.dialog = dialog
        self.approval = approval
        intro = parts.intro
        batch = parts.batch
        accessory = parts.accessory
        self.project = project
    }

    /// Takes the question again after a workspace joined it: the batch line grows, the sheet stays.
    func update(_ approval: SetupApproval) {
        guard approval != self.approval, let project else { return }
        self.approval = approval
        RunSetupDialog.fill(intro: intro, batch: batch, accessory: accessory, approval: approval, project: project)
        dialog.bodyDidResize()
    }
}

/// Builds "Run this setup?" for ``WorkspaceSetups/approval`` and the Show output window.
@MainActor
enum RunSetupDialog {
    /// "Run this setup?": setup, full setup and teardown the user did not type (the repository's, an
    /// agent's, moved from the repository's file, or allowed with scripts since changed), Run or Skip;
    /// one question for every workspace of a batch.
    static func make(_ approval: SetupApproval, project: ProjectStore) -> RunSetupSheet {
        let intro = introLabel()
        let batch = DialogBox(padding: RunSetupMetrics.batchInsets)
        let accessory = accessoryLabel("")
        fill(intro: intro, batch: batch, accessory: accessory, approval: approval, project: project)
        let codes = codes(approval.shownCommands, labelColor: Theme.Color.textMuted)
        let parts: [NSView] =
            [batch, intro] + codes + changedNotes(approval.changedFiles)
            + [rememberedNote(for: project.project.name)]
        let hash = approval.hash
        let dialog = question(
            accessory: accessory,
            body: SetupDialogBody(parts, stretching: codes.first),
            onRun: { [weak project] in
                guard let project else { return }
                Task { await project.setups.approveSetup(hash: hash) }
            },
            onSkip: { [weak project] in project?.setups.skipSetup(hash: hash) }
        )
        return RunSetupSheet(
            dialog: dialog,
            approval: approval,
            parts: RunSetupParts(intro: intro, batch: batch, accessory: accessory),
            project: project
        )
    }

    /// Fills what names the workspaces: the title's accessory, the batch box and the intro.
    fileprivate static func fill(
        intro: TextLabel,
        batch: DialogBox,
        accessory: TextLabel,
        approval: SetupApproval,
        project: ProjectStore
    ) {
        let names = approval.waiting.map {
            project.workspace(at: $0.workspace)?.name ?? $0.workspace.lastPathComponent
        }
        let count = approval.workspaceCount
        let isBatch = count > 1
        let name = names.first ?? ""
        intro.attributedStringValue = introText(for: approval, runs: runsText(for: approval, in: isBatch ? nil : name))
        accessory.stringValue = "\(project.project.name) · " + (isBatch ? "\(count) new workspaces" : name)
        batch.isHidden = !isBatch
        guard isBatch else { return }
        let under = creator(of: approval, project: project).map { " under \($0)" } ?? ""
        let line = TextLabel(
            "For \(count) new workspaces\(under): " + names.joined(separator: ", "),
            font: DesignTokens.Text.row.nsFont,
            color: Theme.Color.textPrimary
        )
        batch.set([(line, RunSetupMetrics.batchRow)])
    }

    /// The intro's sentence on when each command runs, after a space: in `workspace`, or in each new
    /// workspace of a batch when `nil`; the full setup only when there is one.
    static func runsText(for approval: SetupApproval, in workspace: String?) -> String {
        let teardown = RunSetupWords.teardown
        let agent = approval.agent.displayName
        let full = RunSetupWords.fullSetupOnRequest(approval.hasFullSetup, agent: approval.agent)
        guard let workspace else {
            return " Drakkar runs them in each new workspace before its \(agent) starts,\(full) and \(teardown)"
        }
        if approval.runs == .fullSetup {
            let setup = approval.hasSetup ? " the setup in each new workspace before its \(agent) starts," : ""
            return " Drakkar runs the full setup in \(workspace) now, while \(agent) runs,\(setup) and \(teardown)"
        }
        let when = approval.startsAgent ? "before \(agent) starts" : "now, while \(agent) runs"
        return " Drakkar runs them in \(workspace) \(when),\(full) and \(teardown)"
    }

    /// The workspace the batch was made from, `ws-3`; `nil` when a person or an agent of the main
    /// checkout made it.
    private static func creator(of approval: SetupApproval, project: ProjectStore) -> String? {
        guard let workspace = project.workspace(at: approval.workspace),
            let creator = project.creatorName(of: workspace), creator != project.mainName
        else { return nil }
        return creator
    }

    /// Show output on the Setup failed and Full setup failed strips: the end of what `command` printed.
    static func output(
        _ failure: SetupFailure,
        of command: PendingWorkspaceCommands.Command,
        workspace: String
    ) -> DialogView {
        if command == .fullSetup {
            return output(
                failure.output,
                title: "Full setup output",
                emptyText: "The full setup printed nothing.",
                workspace: workspace
            )
        }
        return output(
            failure.output,
            title: "Setup output",
            emptyText: "The setup printed nothing.",
            workspace: workspace
        )
    }

    /// The end of what a setup or teardown printed, titled `title`, with the workspace on the right;
    /// `emptyText` stands in when it printed nothing.
    static func output(_ output: String, title: String, emptyText: String, workspace: String) -> DialogView {
        let text = output.isEmpty ? emptyText : output
        let close = ChromeButton("Close", style: .primary)
        let accessory = accessoryLabel(workspace)
        let lineCount = output.split(separator: "\n").count
        let outputView = OutputView(text)
        let dialog = DialogView(
            title: title,
            accessory: accessory,
            width: RunSetupMetrics.outputWidth,
            body: SetupDialogBody([outputView], stretching: outputView),
            hint: [.confirm("close"), .close, .note(lineCount == 1 ? "last line" : "last \(lineCount) lines")],
            buttons: [close],
            sizeKey: .setupOutput
        )
        let dismiss: () -> Void = { [weak dialog] in dialog?.close() }
        close.onPress = dismiss
        dialog.onDefault = dismiss
        dialog.onCancel = dismiss
        return dialog
    }

    /// The intro's first sentence, naming the file only when the commands are read from it, then `runs`.
    static func introText(for approval: SetupApproval, runs: String) -> NSAttributedString {
        switch approval.origin {
        case .repository: introText(fromFileOf: "the repository", runs: runs)
        case .agent, .projectFile, .thisMac: introText(RunSetupWords.check + runs)
        }
    }

    static func introText(fromFileOf place: String, runs: String) -> NSAttributedString {
        introText("These commands come from ", WorkspaceConfig.relativePath, " in \(place), not from you." + runs)
    }

    /// `before`, then `path` in mono, then `after`, in the intro's style.
    static func introText(_ before: String, _ path: String = "", _ after: String = "") -> NSAttributedString {
        let body: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.Text.small.nsFont, .foregroundColor: Theme.Color.textBody.nsColor,
        ]
        let mono: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textBody.nsColor,
        ]
        let text = NSMutableAttributedString(string: before, attributes: body)
        text.append(NSAttributedString(string: path, attributes: mono))
        text.append(NSAttributedString(string: after, attributes: body))
        return text
    }

    // MARK: - Parts of both questions

    static func introLabel() -> TextLabel {
        TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
    }

    static func accessoryLabel(_ text: String) -> TextLabel {
        TextLabel(text, font: CodeFont.field, color: Theme.Color.textBody)
    }

    static func codes(_ commands: [SetupQuestionCommand], labelColor: RGBA) -> [LabeledCode] {
        commands.map { LabeledCode(label: $0.label, code: $0.text, labelColor: labelColor) }
    }

    static func changedNotes(_ files: [String]) -> [NSView] {
        guard !files.isEmpty else { return [] }
        return [
            TextLabel(
                WorkspaceSettingsForm.changedScriptsNote(files),
                style: DesignTokens.Text.monoSmall,
                color: Theme.Color.statusWaiting
            )
            .wraps()
        ]
    }

    static func rememberedNote(for owner: String) -> TextLabel {
        TextLabel(RunSetupWords.remembered(for: owner), style: DesignTokens.Text.small, color: Theme.Color.textMuted)
            .wraps()
    }

    static func question(
        accessory: NSView,
        body: SetupDialogBody,
        onRun: @escaping () -> Void,
        onSkip: @escaping () -> Void
    ) -> DialogView {
        let skip = ChromeButton(RunSetupWords.skip, style: .plain)
        let run = ChromeButton(RunSetupWords.run, style: .primary)
        run.toolTip = RunSetupWords.runTooltip
        let dialog = DialogView(
            title: RunSetupWords.title,
            accessory: accessory,
            width: RunSetupMetrics.width,
            body: body,
            hint: [.confirm("run"), .keys("Esc", "skip")],
            buttons: [skip, run],
            sizeKey: .runSetup
        )
        run.onPress = onRun
        dialog.onDefault = onRun
        skip.onPress = onSkip
        dialog.onCancel = onSkip
        return dialog
    }
}

enum RunSetupWords {
    static let title = "Run this setup?"
    static let run = "Run"
    static let skip = "Skip"
    static let runTooltip = "Runs them now and next time without asking"
    static let check = "Check these commands before they run."
    static let teardown = "the teardown before Delete."

    static func fullSetupOnRequest(_ hasFullSetup: Bool, agent: AgentKind) -> String {
        guard hasFullSetup else { return "" }
        let who = agent.isAgent ? "you or \(agent.displayName)" : "you"
        return " the full setup only when \(who) ask,"
    }

    static func remembered(for owner: String) -> String {
        "Remembered for \(owner). Ask again when the commands or the files in .drakkar/workspace/ change."
    }
}

/// Parts stacked with the dialog's insets, `gap: 12px`.
final class SetupDialogBody: FlippedView, DialogBody {
    private let parts: [NSView]
    /// The part that takes the extra height of a dialog made taller: the output or the setup command.
    private let stretching: NSView?

    init(_ parts: [NSView], stretching: NSView? = nil) {
        self.parts = parts
        self.stretching = stretching
        super.init(frame: .zero)
        parts.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The parts shown; the batch box hides for a single workspace.
    private var shown: [NSView] { parts.filter { !$0.isHidden } }

    func height(forWidth width: CGFloat) -> CGFloat {
        let insets = RunSetupMetrics.bodyInsets
        let inner = width - insets.left - insets.right
        let heights = shown.map { Self.height(of: $0, width: inner) }
        return insets.top + heights.reduce(0, +) + RunSetupMetrics.gap * CGFloat(max(0, shown.count - 1))
            + insets.bottom
    }

    override func layout() {
        super.layout()
        let insets = RunSetupMetrics.bodyInsets
        let inner = bounds.width - insets.left - insets.right
        var y = insets.top
        let spare = spareHeight
        for part in shown {
            let height = Self.height(of: part, width: inner) + (part === stretching ? spare : 0)
            part.frame = NSRect(x: insets.left, y: y, width: inner, height: height)
            y += height + RunSetupMetrics.gap
        }
    }

    static func height(of part: NSView, width: CGFloat) -> CGFloat {
        if let label = part as? TextLabel { return label.fittingHeight(width: width) }
        if let body = part as? any DialogBody { return body.height(forWidth: width) }
        return part.fittingSize.height
    }
}

/// `Setup`, `Full setup` or `Teardown` over its command in a read-only field.
final class LabeledCode: FlippedView, DialogBody {
    private let label: TextLabel
    private let field = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private let code: TextLabel

    /// `labelColor` is muted on the dialog's body, body text in a project's box.
    init(label: String, code: String, labelColor: RGBA) {
        self.label = TextLabel(label, style: DesignTokens.Text.small, color: labelColor)
        self.code = TextLabel(code, font: CodeFont.field, color: Theme.Color.textPrimary).wraps()
        super.init(frame: .zero)
        addSubview(self.label)
        field.addSubview(self.code)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var fieldInsets: NSEdgeInsets { RunSetupMetrics.fieldInsets }

    func height(forWidth width: CGFloat) -> CGFloat {
        let codeHeight = code.fittingHeight(width: width - fieldInsets.left - fieldInsets.right)
        return RunSetupMetrics.labelHeight + RunSetupMetrics.labelGap + codeHeight + fieldInsets.top
            + fieldInsets.bottom
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 0, width: bounds.width, height: RunSetupMetrics.labelHeight)
        let top = RunSetupMetrics.labelHeight + RunSetupMetrics.labelGap
        field.frame = NSRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
        code.frame = NSRect(
            x: fieldInsets.left,
            y: fieldInsets.top,
            width: field.bounds.width - fieldInsets.left - fieldInsets.right,
            height: field.bounds.height - fieldInsets.top - fieldInsets.bottom
        )
    }
}

/// The setup's output in a scrolling, selectable mono field.
private final class OutputView: FlippedView, DialogBody {
    private let scroll = ChromeScrollView()
    private let text = NSTextView()

    init(_ output: String) {
        super.init(frame: .zero)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = true
        text.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        text.textColor = Theme.Color.textTerminal.nsColor
        text.font = CodeFont.field
        text.string = output
        text.textContainerInset = NSSize(
            width: RunSetupMetrics.fieldInsets.left,
            height: RunSetupMetrics.fieldInsets.top
        )
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = DesignTokens.Radius.sm
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = Theme.Color.borderControl.nsColor.cgColor
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        RunSetupMetrics.outputMaxHeight
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        text.frame.size.width = scroll.contentSize.width
        text.scrollToEndOfDocument(nil)
    }
}

/// The 12-point mono of commands and output in fields.
enum CodeFont {
    static var field: NSFont { DesignTokens.Text.monoLabel.nsFont }
}

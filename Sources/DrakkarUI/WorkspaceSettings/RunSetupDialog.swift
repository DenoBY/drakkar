import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of "Run this setup?" and Show output, from `Settings.dc.html` (picture 3, 560 wide, body
/// `gap: 12px`, label to field 6) and `Errors.dc.html`.
private enum RunSetupMetrics {
    static let width: CGFloat = 560
    static let outputWidth: CGFloat = 640
    static let bodyInsets = NSEdgeInsets(top: 14, left: 16, bottom: 0, right: 16)
    static let gap: CGFloat = 12
    static let labelGap: CGFloat = 6
    static let labelHeight: CGFloat = 18
    static let fieldInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
    /// Show output keeps its text this tall at most and scrolls the rest.
    static let outputMaxHeight: CGFloat = 360
}

/// Builds "Run this setup?" for ``ProjectStore/setupApproval`` and the Show output window.
@MainActor
enum RunSetupDialog {
    /// "Run this setup?": the repository's setup and teardown, Run or Skip.
    static func make(_ approval: SetupApproval, project: ProjectStore) -> DialogView {
        let name = project.workspace(at: approval.workspace)?.name ?? approval.workspace.lastPathComponent
        let when = approval.startsAgent ? "before claude starts" : "now, while claude runs"
        let intro = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
        intro.attributedStringValue = introText(
            "These commands come from ",
            WorkspaceConfig.relativePath,
            " in the repository, not from you. Drakkar runs them in \(name) \(when), and the teardown before Delete."
        )
        var parts: [NSView] = [intro, LabeledCode(label: "Setup", code: approval.command)]
        // The teardown Run approves, not one read later: the file may have changed since.
        if let teardown = approval.commands.teardown, !teardown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            parts.append(LabeledCode(label: "Teardown", code: teardown))
        }
        if !approval.changedFiles.isEmpty {
            parts.append(
                TextLabel(
                    "Changed since you approved: " + approval.changedFiles.joined(separator: ", "),
                    style: DesignTokens.Text.monoSmall,
                    color: Theme.Color.statusWaiting
                )
                .wraps()
            )
        }
        parts.append(
            TextLabel(
                "Remembered for \(project.project.name). Ask again when the commands or the files in .drakkar/ change.",
                style: DesignTokens.Text.small,
                color: Theme.Color.textMuted
            )
            .wraps()
        )
        let skip = ChromeButton("Skip", style: .plain)
        skip.toolTip = "The workspace keeps going without them; the tab says so"
        let run = ChromeButton("Run", style: .primary)
        run.toolTip = "Runs them now and next time without asking"
        let accessory = TextLabel(
            "\(project.project.name) · \(name)",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textBody
        )
        accessory.font = DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size)
        let dialog = DialogView(
            title: "Run this setup?",
            accessory: accessory,
            width: RunSetupMetrics.width,
            body: SetupDialogBody(parts),
            hint: "↵ run · Esc skip",
            buttons: [skip, run]
        )
        let hash = approval.hash
        let approve = { [weak project] in
            guard let project else { return }
            Task { await project.approveSetup(hash: hash) }
        }
        run.onPress = approve
        dialog.onDefault = approve
        skip.onPress = { [weak project] in project?.skipSetup() }
        dialog.onCancel = { [weak project] in project?.skipSetup() }
        return dialog
    }

    /// Show output on the Setup failed strip: the end of what the setup printed.
    static func output(_ failure: SetupFailure, workspace: String) -> DialogView {
        let text = failure.output.isEmpty ? "The setup printed nothing." : failure.output
        let close = ChromeButton("Close", style: .primary)
        let accessory = TextLabel(workspace, style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
        accessory.font = DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size)
        let dialog = DialogView(
            title: "Setup output",
            accessory: accessory,
            width: RunSetupMetrics.outputWidth,
            body: SetupDialogBody([OutputView(text)]),
            hint: "↵ close · last \(failure.output.split(separator: "\n").count) lines",
            buttons: [close]
        )
        let dismiss: () -> Void = { [weak dialog] in dialog?.close() }
        close.onPress = dismiss
        dialog.onDefault = dismiss
        dialog.onCancel = dismiss
        return dialog
    }

    private static func introText(_ before: String, _ path: String, _ after: String) -> NSAttributedString {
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
}

/// Parts stacked with the dialog's insets, `gap: 12px`.
private final class SetupDialogBody: FlippedView, DialogBody {
    private let parts: [NSView]

    init(_ parts: [NSView]) {
        self.parts = parts
        super.init(frame: .zero)
        parts.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let insets = RunSetupMetrics.bodyInsets
        let inner = width - insets.left - insets.right
        let heights = parts.map { Self.height(of: $0, width: inner) }
        return insets.top + heights.reduce(0, +) + RunSetupMetrics.gap * CGFloat(max(0, parts.count - 1))
            + insets.bottom
    }

    override func layout() {
        super.layout()
        let insets = RunSetupMetrics.bodyInsets
        let inner = bounds.width - insets.left - insets.right
        var y = insets.top
        for part in parts {
            let height = Self.height(of: part, width: inner)
            part.frame = NSRect(x: insets.left, y: y, width: inner, height: height)
            y += height + RunSetupMetrics.gap
        }
    }

    private static func height(of part: NSView, width: CGFloat) -> CGFloat {
        if let label = part as? TextLabel { return label.fittingHeight(width: width) }
        if let body = part as? any DialogBody { return body.height(forWidth: width) }
        return part.fittingSize.height
    }
}

/// `Setup` over its command in a read-only field.
private final class LabeledCode: FlippedView, DialogBody {
    private let label: TextLabel
    private let field = Surface(
        background: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.sm
    )
    private let code: TextLabel

    init(label: String, code: String) {
        self.label = TextLabel(label, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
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
    private let scroll = NSScrollView()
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

/// The 12-point mono of commands and output, as the boards' fields have it.
enum CodeFont {
    static var field: NSFont { DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size) }
}

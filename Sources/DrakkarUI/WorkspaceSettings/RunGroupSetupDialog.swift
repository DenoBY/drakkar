import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of a project's box in "Run this setup?" of a workspace of several repositories: `padding: 10px`,
/// `gap: 6px`, the name and its file `gap: 10px` on an 18-point row.
private enum GroupSetupMetrics {
    static let padding: CGFloat = DesignTokens.Space.s10
    static let gap: CGFloat = DesignTokens.Space.s6
    static let headerGap: CGFloat = DesignTokens.Space.s10
    static let headerHeight: CGFloat = DesignTokens.Size.s18
    /// The project's name: mono 13, bold.
    static var nameFont: NSFont {
        let font = DesignTokens.Text.terminal.resized(to: DesignTokens.Text.body.size)
        return NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
    }
}

extension RunSetupDialog {
    /// "Run this setup?" of a new workspace of several repositories: the commands of each project asked
    /// about in a box of its own, named with the file they come from; Run approves them all, Skip skips them
    /// all.
    static func make(group approval: GroupSetupApproval, project: ProjectStore) -> DialogView {
        let workspace = project.workspace(at: approval.workspace)?.name ?? approval.workspace.lastPathComponent
        let accessory = TextLabel(
            "\(project.project.name) · \(workspace)",
            font: CodeFont.field,
            color: Theme.Color.textBody
        )
        let intro = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
        intro.attributedStringValue = groupIntroText(for: approval, workspace: workspace)
        let boxes: [NSView] = approval.projects.map(GroupSetupBox.init)
        let remembered = TextLabel(
            "Remembered for each project. Ask again when the commands or the files in .drakkar/workspace/ change.",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        .wraps()
        let skip = ChromeButton("Skip", style: .plain)
        let run = ChromeButton("Run", style: .primary)
        run.toolTip = "Runs them now and next time without asking"
        let dialog = DialogView(
            title: "Run this setup?",
            accessory: accessory,
            width: RunSetupMetrics.width,
            body: SetupDialogBody([intro] + boxes + [remembered]),
            hint: [.confirm("run"), .keys("Esc", "skip")],
            buttons: [skip, run],
            sizeKey: .runSetup
        )
        let approve = { [weak project] in
            guard let project else { return }
            Task { await project.approveGroupSetup(approval) }
        }
        let skipAll = { [weak project] in
            guard let project else { return }
            Task { await project.skipGroupSetup(approval) }
        }
        run.onPress = approve
        dialog.onDefault = approve
        skip.onPress = skipAll
        dialog.onCancel = skipAll
        return dialog
    }

    /// The intro: where the commands come from, naming the file only when every project's are read from
    /// it, then when each runs in `workspace`.
    static func groupIntroText(for approval: GroupSetupApproval, workspace: String) -> NSAttributedString {
        let hasFull = approval.projects.contains { nonEmpty($0.commands.fullSetup) != nil }
        let agent = AgentKind.defaultAgent.name
        let full = hasFull ? " the full setup only when you or \(agent) ask," : ""
        let runs =
            " Drakkar runs each in its project's folder of \(workspace) before \(agent) starts,\(full) and the "
            + "teardown before Delete."
        let fromFiles = approval.projects.allSatisfy { $0.origin == .repository }
        guard fromFiles else { return introText("Check these commands before they run." + runs) }
        return introText(
            "These commands come from ",
            WorkspaceConfig.relativePath,
            " in these projects, not from you." + runs
        )
    }

    /// The file a project's commands come from, `xyz-backend/.drakkar/workspace/workspace.json`; `nil` when Drakkar
    /// keeps them.
    static func file(of project: GroupSetupQuestionProject) -> String? {
        project.origin == .repository ? "\(project.name)/\(WorkspaceConfig.relativePath)" : nil
    }
}

/// A project's box: its name and file over its setup, full setup and teardown.
private final class GroupSetupBox: Surface, DialogBody {
    private let name: TextLabel
    private let file: TextLabel?
    private let parts: [NSView]

    init(_ project: GroupSetupQuestionProject) {
        name = TextLabel(project.name, font: GroupSetupMetrics.nameFont, color: Theme.Color.textPrimary)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        file = RunSetupDialog.file(of: project).map {
            TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        }
        var parts: [NSView] = [
            ("Setup", project.commands.setup), ("Full setup", project.commands.fullSetup),
            ("Teardown", project.commands.teardown),
        ]
        .compactMap { label, code in
            RunSetupDialog.nonEmpty(code).map { LabeledCode(label: label, code: $0, labelColor: Theme.Color.textBody) }
        }
        if !project.changedFiles.isEmpty {
            parts.append(
                TextLabel(
                    WorkspaceSettingsForm.changedScriptsNote(project.changedFiles),
                    style: DesignTokens.Text.monoSmall,
                    color: Theme.Color.statusWaiting
                )
                .wraps()
            )
        }
        self.parts = parts
        super.init(
            background: Theme.Color.surfaceSidebar,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.md
        )
        addSubview(name)
        file.map(addSubview)
        parts.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - GroupSetupMetrics.padding * 2
        let heights = parts.map { SetupDialogBody.height(of: $0, width: inner) }
        return GroupSetupMetrics.padding * 2 + GroupSetupMetrics.headerHeight
            + heights.reduce(0) { $0 + GroupSetupMetrics.gap + $1 }
    }

    override func layout() {
        super.layout()
        let padding = GroupSetupMetrics.padding
        let inner = bounds.width - padding * 2
        let nameWidth = min(name.fittingWidth, inner)
        name.frame = NSRect(x: padding, y: padding, width: nameWidth, height: GroupSetupMetrics.headerHeight)
        if let file, let nameFont = name.font, let fileFont = file.font {
            let x = padding + nameWidth + GroupSetupMetrics.headerGap
            // On the name's baseline: both rows start at the top, the file's mono 11 rises less than the name's 13.
            file.frame = NSRect(
                x: x,
                y: padding + nameFont.ascender - fileFont.ascender,
                width: max(0, padding + inner - x),
                height: GroupSetupMetrics.headerHeight
            )
        }
        var y = padding + GroupSetupMetrics.headerHeight
        for part in parts {
            y += GroupSetupMetrics.gap
            let height = SetupDialogBody.height(of: part, width: inner)
            part.frame = NSRect(x: padding, y: y, width: inner, height: height)
            y += height
        }
    }
}

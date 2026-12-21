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
        let font = DesignTokens.Text.monoBody.nsFont
        return NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
    }
}

extension RunSetupDialog {
    /// "Run this setup?" of a new workspace of several repositories: the commands of each project asked
    /// about in a box of its own, named with the file they come from; Run approves them all, Skip skips them
    /// all.
    static func make(group approval: GroupSetupApproval, project: ProjectStore) -> DialogView {
        let workspace = project.workspace(at: approval.workspace)?.name ?? approval.workspace.lastPathComponent
        let intro = introLabel()
        intro.attributedStringValue = groupIntroText(for: approval, workspace: workspace)
        let boxes: [NSView] = approval.projects.map(GroupSetupBox.init)
        return question(
            accessory: accessoryLabel("\(project.project.name) · \(workspace)"),
            body: SetupDialogBody([intro] + boxes + [rememberedNote(for: "each project")]),
            onRun: { [weak project] in
                guard let project else { return }
                Task { await project.setups.approveGroupSetup(approval) }
            },
            onSkip: { [weak project] in
                guard let project else { return }
                Task { await project.setups.skipGroupSetup(approval) }
            }
        )
    }

    /// The intro: where the commands come from, naming the file only when every project's are read from
    /// it, then when each runs in `workspace`.
    static func groupIntroText(for approval: GroupSetupApproval, workspace: String) -> NSAttributedString {
        let agent = AgentKind.defaultAgent.name
        let full = RunSetupWords.fullSetupOnRequest(approval.hasFullSetup)
        let runs =
            " Drakkar runs each in its project's folder of \(workspace) before \(agent) starts,\(full) and "
            + RunSetupWords.teardown
        guard approval.comesFromRepositoryFiles else { return introText(RunSetupWords.check + runs) }
        return introText(fromFileOf: "these projects", runs: runs)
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
        parts =
            RunSetupDialog.codes(project.shownCommands, labelColor: Theme.Color.textBody)
            + RunSetupDialog.changedNotes(project.changedFiles)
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

import AppKit
import DrakkarCore
import DrakkarState

/// The rows of a workspace of several repositories in its Merge and Create pull requests dialogs: the
/// project, then what goes where.
@MainActor
enum GroupRows {
    /// `▢ api   2 commits      feature/login → main`, a row per project, a divider between rows.
    static func box(_ projects: [GroupFinishProject], detail: (GroupFinishProject) -> [BoxRow.Part]) -> DialogBox {
        box(projects.map { (name: $0.name, detail: detail($0)) })
    }

    /// The box of `rows`, each a project's name and what follows it.
    static func box(_ rows: [(name: String, detail: [BoxRow.Part])]) -> DialogBox {
        let box = DialogBox(padding: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0))
        box.border = Theme.Color.borderControl
        box.cornerRadius = DesignTokens.Radius.sm
        let views = rows.enumerated().map { index, row -> (NSView, CGFloat) in
            let folder = IconView(.folder, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted)
            let name = TextLabel(row.name, font: Typography.row, color: Theme.Color.textPrimary)
            let head: [BoxRow.Part] = [
                .init(view: folder, width: ReviewMetrics.dialogIcon),
                .init(view: name, gapBefore: DesignTokens.Space.s10),
            ]
            let view = GroupProjectBoxRow(BoxRow(head + row.detail))
            if index > 0 { view.dividers = [.top] }
            return (view, ReviewMetrics.groupProjectRow)
        }
        box.set(views)
        return box
    }

    /// A muted mono part of a row, `2 commits`.
    static func mono(_ text: String, stretches: Bool = false) -> BoxRow.Part {
        .init(
            view: TextLabel(text, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted),
            stretches: stretches,
            gapBefore: DesignTokens.Space.s10
        )
    }

    /// Where the project goes, at the row's right end: `feature/login → main`.
    static func route(_ text: String) -> BoxRow.Part {
        let label = TextLabel(text, style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
        label.alignment = .right
        return .init(view: label, stretches: true, gapBefore: DesignTokens.Space.s10)
    }

    /// `docs has no commits and is left out.`, empty without such projects.
    static func leftOut(_ names: [String]) -> String {
        guard !names.isEmpty else { return "" }
        let list = names.joined(separator: ", ")
        return names.count == 1
            ? " \(list) has no commits and is left out." : " \(list) have no commits and are left out."
    }
}

/// One project's row of ``GroupRows``: its parts inset from the box's sides, the divider across the box.
@MainActor
final class GroupProjectBoxRow: Surface {
    private let content: BoxRow

    init(_ content: BoxRow) {
        self.content = content
        super.init()
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let inset = ReviewMetrics.boxPadding
        content.frame = NSRect(x: inset, y: 0, width: max(0, bounds.width - inset * 2), height: bounds.height)
    }
}

/// The titles of Merge and Push and create PRs of a workspace of several repositories, for the count
/// ``GroupFinishCount`` gives: `Merge 2 projects…`, `Push and create 2 PRs…`.
enum GroupFinishTitle {
    static func merge(_ count: Int) -> String {
        "Merge " + ReviewNaming.plural(count, "project", "projects") + "…"
    }

    static func pullRequests(_ count: Int) -> String {
        count > 1 ? "Push and create \(count) PRs…" : "Push and create PR…"
    }
}

// MARK: - Merge

/// Merge of a workspace of several repositories: each project with commits into its own target, all or
/// nothing, by a merge commit or a squash; a rebase is not offered, as it cannot be put back.
@MainActor
final class GroupMergeDialog {
    let view: DialogView
    private weak var store: ReviewStore?
    private let facts: GroupMergeFacts
    private var way = MergeWay.mergeCommit
    private var ways: [ChromeButton] = []
    private let wayHint = DialogParts.note("")
    private let checkbox = Checkbox("Delete the workspace after merging", isOn: false)
    private let run: ChromeButton

    init(_ facts: GroupMergeFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        let count = facts.projects.count
        run = ChromeButton("Merge", style: .primary)
        let wayRow = FlippedView()
        let box = GroupRows.box(facts.projects) { project in
            [
                GroupRows.mono(ReviewNaming.plural(project.commits.count, "commit", "commits")),
                GroupRows.route("\(project.branch) → \(project.into.branch)"),
            ]
        }
        let note =
            facts.refusal.map { DialogParts.note($0 + ".", color: Theme.Color.statusError) }
            ?? DialogParts.note(Self.explanation(of: facts))
        let body = StackBody([
            .init(view: box, gapBefore: 0, stretches: true),
            .init(view: wayRow, gapBefore: DesignTokens.Space.s12, height: ReviewMetrics.wayHeight),
            .init(view: wayHint, gapBefore: DesignTokens.Space.s8),
            .init(view: note, gapBefore: DesignTokens.Space.s12),
            .init(view: checkbox, gapBefore: DesignTokens.Space.s12, height: ReviewMetrics.checkboxRow),
        ])
        let accessory = TextLabel(
            ReviewNaming.plural(count, "project", "projects"),
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        view = DialogView(
            title: "Merge \(facts.workspace.name)",
            accessory: accessory,
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: [.confirm("merge"), .cancel],
            buttons: [DialogParts.cancel { store.closeDialog() }, run]
        )
        run.isEnabled = facts.refusal == nil
        run.toolTip = facts.refusal
        let titles: [(MergeWay, String)] = [(.mergeCommit, "Merge commit"), (.squash, "Squash"), (.rebase, "Rebase")]
        for (choice, title) in titles {
            let button = ChromeButton(title, style: .plain) { [weak self] in self?.pick(choice) }
            if choice == .rebase {
                button.isEnabled = false
                button.toolTip = "A rebase rewrites every project's branch and can't be put back if one project fails."
            }
            ways.append(button)
        }
        WayLayout.attach(ways, to: wayRow)
        run.onPress = { [weak self] in self?.merge() }
        view.onDefault = { [weak self] in self?.merge() }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        update()
    }

    private func pick(_ choice: MergeWay) {
        way = choice
        update()
    }

    /// The chosen way, what it does in each project and the button's title.
    private func update() {
        for (index, button) in ways.enumerated() {
            let on = MergeWay.allCases[index] == way
            button.isOn = on
            button.textColor = on ? Theme.Color.textPrimary : Theme.Color.textBody
            (button.superview as? WayLayout)?.selected = ways.firstIndex { $0.isOn }
        }
        let count = facts.projects.count
        let each = count > 1 ? "each project's commits" : "the commits"
        let target = count > 1 ? "its target" : facts.projects.first?.into.branch ?? "its target"
        wayHint.stringValue =
            switch way {
            case .squash: "Turns \(each) into one new commit on \(target), titled after the session."
            default: "Keeps \(each) as they are and adds a merge commit on \(target)."
            }
        let verb = way == .squash ? "Squash and merge" : "Merge"
        run.title = count > 1 ? "\(verb) \(count) projects" : verb
        view.bodyDidResize()
    }

    /// All or nothing, what happens to the targets' own changes, and the projects left out.
    private static func explanation(of facts: GroupMergeFacts) -> String {
        var text =
            facts.projects.count > 1
            ? "All or nothing: a conflict in one project stops the merge and puts every project back as it was."
            : "Checked for conflicts first, the target is not touched until it is clean."
        let aside = facts.projects.filter { !$0.into.isParent && $0.uncommittedInTarget > 0 }.map(\.name)
        if !aside.isEmpty {
            text +=
                " Uncommitted changes in " + aside.joined(separator: ", ")
                + " are put aside and come back once every project is in."
        }
        return text + GroupRows.leftOut(facts.leftOut)
    }

    private func merge() {
        guard let store, !store.isRunning, facts.refusal == nil else { return }
        run.isEnabled = false
        let deleteAfter = checkbox.isOn
        let way = way
        Task { [weak self] in
            await store.runGroupMerge(way, deleteAfter: deleteAfter)
            self?.run.isEnabled = true
        }
    }
}

// MARK: - Pull requests

/// Create pull requests of a workspace of several repositories: one title for all, a pull request per
/// project with commits into the branch its Merge goes to.
@MainActor
final class GroupPullRequestDialog {
    let view: DialogView
    private weak var store: ReviewStore?
    private let facts: GroupPullRequestFacts
    private let titleField: FieldBox
    /// The name of a `ws-N` branch no project pushed yet, for every project; `nil` for a branch that has a name.
    private let nameField: BranchNameField?
    private let create: FilledButton
    private let error = DialogParts.note("", color: Theme.Color.statusError)
    private var loop: ObservationLoop?

    init(_ facts: GroupPullRequestFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        let count = facts.projects.count
        create = FilledButton(count > 1 ? "Create \(count) PRs" : "Create PR", fill: Theme.Color.accent)
        titleField = FieldBox(text: facts.title, font: DesignTokens.Text.body.nsFont)
        nameField = facts.proposal.map { proposal in
            BranchNameField(
                type: proposal.type,
                name: proposal.name,
                current: proposal.current,
                types: store.project?.app?.settings.branchTypes ?? BranchName.defaultTypes,
                note: .pullRequest(sessionTitle: proposal.sessionTitle),
                noteGap: DesignTokens.Space.s4,
                workspace: facts.workspace,
                store: store
            )
        }
        let label = TextLabel("Title", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        let box = GroupRows.box(facts.projects) { project in
            [
                GroupRows.mono(facts.repositories[project.name] ?? project.name),
                GroupRows.route("→ \(project.into.branch)"),
            ]
        }
        let note = DialogParts.note(
            (count > 1
                ? "One title and description for all; each pull request gets a line linking the others. "
                : "") + "Pushes the branch first." + GroupRows.leftOut(facts.leftOut)
        )
        var rows: [StackBody.Item] = []
        if let nameField {
            let nameLabel = TextLabel("Name", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
            rows += [
                .init(view: nameLabel, gapBefore: 0),
                .init(view: nameField, gapBefore: DesignTokens.Space.s4),
            ]
        }
        rows += [
            .init(view: label, gapBefore: rows.isEmpty ? 0 : DesignTokens.Space.s12),
            .init(view: titleField, gapBefore: DesignTokens.Space.s4, height: ReviewMetrics.formFieldHeight),
            .init(view: box, gapBefore: DesignTokens.Space.s12, stretches: true),
            .init(view: note, gapBefore: DesignTokens.Space.s12),
            .init(view: error, gapBefore: DesignTokens.Space.s6),
        ]
        let body = StackBody(rows)
        view = DialogView(
            title: count > 1 ? "Create \(count) pull requests" : "Create pull request",
            accessory: DialogParts.branch(facts.branch),
            width: ReviewMetrics.pullRequestWidth,
            body: body,
            hint: [.confirm("create"), .cancel, .note("uses gh")],
            buttons: [DialogParts.cancel { store.closeDialog() }, create]
        )
        create.onPress = { [weak self] in self?.submit() }
        view.onDefault = { [weak self] in self?.submit() }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        nameField?.onChange = { [weak self] in
            self?.render()
            self?.view.bodyDidResize()
        }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    /// Focus for the name of a `ws-N` branch, else the title, once the dialog is shown.
    var firstField: NSView { nameField?.field ?? titleField.field }

    private func render() {
        guard let store else { return }
        create.isEnabled = store.github == .ready && !store.isRunning && nameField?.problem == nil
        let text: String =
            switch store.github {
            case .notInstalled: "GitHub CLI is not installed: brew install gh, then gh auth login, then try again."
            case .signedOut: "GitHub CLI is not signed in: gh auth login in a shell tab, then try again."
            case .failed(let reason): "GitHub CLI did not answer: \(reason). Close this and try again."
            case .checking, .ready: ""
            }
        guard error.stringValue != text else { return }
        error.stringValue = text
        view.bodyDidResize()
    }

    private func submit() {
        guard let store, store.github == .ready, !store.isRunning, nameField?.problem == nil else { return }
        let title = titleField.field.stringValue
        let body = facts.body
        let branch = nameField?.branch
        create.isEnabled = false
        Task { await store.createGroupPullRequests(title: title, body: body, isDraft: false, branch: branch) }
    }
}

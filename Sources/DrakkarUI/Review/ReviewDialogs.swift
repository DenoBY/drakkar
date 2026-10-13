import AppKit
import DrakkarCore
import DrakkarState

/// The confirmations of Review, centred over the window: Merge, Can't merge cleanly, Delete, Discard.
@MainActor
enum ReviewDialogs {
    /// What the conflict dialog may open.
    struct Links {
        /// Opens a file of the workspace in an editor tab.
        var openFile: (URL) -> Void
        /// Opens Commit for the main checkout.
        var commit: () -> Void
    }

    /// Builds the dialog for `dialog`; keep `owner` while it is shown, it holds the dialog's state.
    static func make(_ dialog: ReviewDialog, store: ReviewStore, links: Links) -> (view: DialogView, owner: AnyObject?)
    {
        switch dialog {
        case .merge(let facts):
            let owner = MergeDialog(facts, store: store)
            return (owner.view, owner)
        case .conflict(let facts):
            return (conflict(facts, store: store, links: links), nil)
        case .delete(let facts):
            let owner = DeleteDialog(facts, store: store)
            return (owner.view, owner)
        case .discard(let facts):
            let owner = DiscardDialog(facts, store: store)
            return (owner.view, owner)
        case .pullRequest(let facts):
            let owner = PullRequestDialog(facts, store: store)
            return (owner.view, owner)
        }
    }

    // MARK: - Conflict

    private static func conflict(_ facts: ConflictFacts, store: ReviewStore, links: Links) -> DialogView {
        let name = facts.workspace.name
        let files = facts.files.count
        let lead =
            facts.withUncommittedChanges
            ? "Your uncommitted changes in \(facts.target) touch the same lines as \(name) in "
                + ReviewNaming.plural(files, "file", "files") + ". Nothing was merged: \(facts.target) is untouched."
            : "\(facts.target) and \(name) changed the same lines in "
                + ReviewNaming.plural(files, "file", "files") + ". Nothing was merged: \(facts.target) is untouched."
        let box = DialogBox(padding: NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 6))
        box.set(
            facts.files.map { file in
                let url = facts.workspace.path.appending(path: file.path)
                let open = ChromeButton("Open in editor", style: .secondary) { links.openFile(url) }
                open.textFont = DesignTokens.Text.small.nsFont
                open.textColor = Theme.Color.textPrimary
                open.toolTip = "Open \(file.path) of \(name) in an editor tab"
                open.frame.size.height = ReviewMetrics.openEditorHeight
                let folder =
                    file.path.contains("/")
                    ? String(file.path[..<(file.path.lastIndex(of: "/") ?? file.path.endIndex)]) : ""
                let fileName = file.path.split(separator: "/").last.map(String.init) ?? file.path
                let count = file.conflicts.map { ReviewNaming.plural($0, "conflict", "conflicts") } ?? "conflict"
                let row = BoxRow([
                    .init(view: TextLabel(fileName, font: Typography.row, color: Theme.Color.textPrimary)),
                    .init(view: TextLabel(folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)),
                    .init(view: NSView(), stretches: true),
                    .init(view: TextLabel(count, style: DesignTokens.Text.monoSmall, color: Theme.Color.statusError)),
                    .init(view: open, gapBefore: DesignTokens.Space.s12),
                ])
                return (row, ReviewMetrics.conflictRow)
            }
        )
        let followUp =
            facts.withUncommittedChanges
            ? "Commit or discard them in \(facts.target) first, then Merge into \(facts.target) goes through."
            : "✻ claude brings \(facts.target) into \(name) inside its workspace and resolves the conflicts there. "
                + "You check them in Review, then Merge into \(facts.target) goes through cleanly."
        let body = StackBody([
            .init(
                view: TextLabel(lead, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps(),
                gapBefore: 0
            ),
            .init(view: box, gapBefore: DesignTokens.Space.s12),
            .init(view: DialogParts.note(followUp), gapBefore: DesignTokens.Space.s12),
        ])
        let accessory = TextLabel(
            "\(facts.branch) → \(facts.target)",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        let primary: ChromeButton =
            facts.withUncommittedChanges
            ? ChromeButton("Commit…", style: .primary)
            : ChromeButton("Ask ✻ claude to resolve", style: .primary)
        primary.toolTip =
            facts.withUncommittedChanges
            ? "Commit (⌘K)"
            : "✻ claude merges \(facts.target) into \(name) and resolves the conflicts; switches to its tab"
        let dialog = DialogView(
            title: "Can’t merge cleanly",
            accessory: accessory,
            width: ReviewMetrics.conflictWidth,
            body: body,
            hint: facts.withUncommittedChanges ? "⌘↵ commit · Esc close" : "⌘↵ ask claude · Esc close",
            buttons: [DialogParts.cancel { store.closeDialog() }, primary]
        )
        let run = {
            if facts.withUncommittedChanges {
                store.closeDialog()
                links.commit()
            } else {
                store.askAgentToResolve()
            }
        }
        primary.onPress = run
        dialog.onDefault = run
        dialog.onCancel = { store.closeDialog() }
        dialog.requiresCommandForDefault = true
        return dialog
    }
}

// MARK: - Merge

/// Merge into main: what goes in, how, and whether the workspace stays.
@MainActor
private final class MergeDialog {
    let view: DialogView
    private let facts: MergeFacts
    private weak var store: ReviewStore?
    private var way = MergeWay.mergeCommit
    private var deleteAfter = false
    private var ways: [ChromeButton] = []
    private let wayHint = DialogParts.note("")
    private let afterHint = DialogParts.note("")
    private let checkbox = Checkbox("Delete workspace after merge", isOn: false)
    private let run = ChromeButton("Merge", style: .primary)

    init(_ facts: MergeFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        let summary = DialogBox(
            padding: NSEdgeInsets(
                top: ReviewMetrics.boxPaddingTop,
                left: ReviewMetrics.boxPadding,
                bottom: ReviewMetrics.boxPaddingTop,
                right: ReviewMetrics.boxPadding
            )
        )
        let mono = DesignTokens.Text.monoSmall.resized(to: 12)
        let small = DesignTokens.Text.monoSmall.nsFont
        let line = RichText()
            .add("\(facts.branch) ", mono, Theme.Color.textPrimary)
            .add("→ ", mono, Theme.Color.textMuted)
            .add("\(facts.target)  ", mono, Theme.Color.textPrimary)
            .add(
                ReviewNaming.plural(facts.commits.count, "commit", "commits") + " · "
                    + ReviewNaming.plural(facts.fileCount, "file", "files") + " · ",
                small,
                Theme.Color.textMuted
            )
        let counts = RichText.counts(facts.additions, facts.deletions, font: small)
        line.value.append(counts.value)
        var rows: [(NSView, CGFloat)] = [(line.label(), ReviewMetrics.summaryRow)]
        for commit in facts.commits {
            let row = BoxRow([
                .init(
                    view: TextLabel(
                        String(commit.hash.prefix(7)),
                        style: DesignTokens.Text.monoSmall,
                        color: Theme.Color.textMuted
                    )
                ),
                .init(
                    view: TextLabel(commit.subject, font: Typography.row, color: Theme.Color.textBody),
                    stretches: true,
                    gapBefore: DesignTokens.Space.s10
                ),
            ])
            rows.append((row, ReviewMetrics.commitRow))
        }
        summary.set(rows)
        let wayRow = FlippedView()
        let titles: [(MergeWay, String)] = [(.mergeCommit, "Merge commit"), (.squash, "Squash"), (.rebase, "Rebase")]
        let explanation =
            facts.uncommittedInTarget > 0
            ? "Checked for conflicts first, \(facts.target) is not touched until it is clean. Your "
                + ReviewNaming.plural(facts.uncommittedInTarget, "uncommitted change", "uncommitted changes")
                + " in \(facts.target) are put aside and come back after the merge."
            : "Checked for conflicts first, \(facts.target) is not touched until it is clean."
        let body = StackBody([
            .init(view: summary, gapBefore: 0),
            .init(view: wayRow, gapBefore: DesignTokens.Space.s12, height: ReviewMetrics.wayHeight),
            .init(view: wayHint, gapBefore: DesignTokens.Space.s8),
            .init(view: DialogParts.note(explanation), gapBefore: DesignTokens.Space.s12),
            .init(view: checkbox, gapBefore: DesignTokens.Space.s12, height: Metrics.dialogButtonHeight - 4),
            .init(view: afterHint, gapBefore: DesignTokens.Space.s2, indent: ReviewMetrics.checkboxHint),
        ])
        view = DialogView(
            title: "Merge into",
            accessory: DialogParts.branch(facts.target),
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: "⌘↵ merge · Esc cancel",
            buttons: [DialogParts.cancel { store.closeDialog() }, run]
        )
        for (choice, title) in titles {
            let button = ChromeButton(title, style: .plain) { [weak self] in self?.pick(choice) }
            ways.append(button)
            wayRow.addSubview(button)
        }
        checkbox.onChange = { [weak self] on in
            self?.deleteAfter = on
            self?.update()
        }
        run.onPress = { [weak self] in self?.merge() }
        view.onDefault = { [weak self] in self?.merge() }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        WayLayout.attach(ways, to: wayRow)
        update()
    }

    private func pick(_ choice: MergeWay) {
        way = choice
        update()
    }

    private func update() {
        let commits = ReviewNaming.plural(facts.commits.count, "commit", "commits")
        for (index, button) in ways.enumerated() {
            let on = MergeWay.allCases[index] == way
            button.isOn = on
            button.textColor = on ? Theme.Color.textPrimary : Theme.Color.textBody
            (button.superview as? WayLayout)?.selected = ways.firstIndex { $0.isOn }
        }
        wayHint.stringValue =
            switch way {
            case .mergeCommit: "Keeps the \(commits) as they are and adds a merge commit on \(facts.target)."
            case .squash: "Turns the \(commits) into one new commit on \(facts.target), titled after the session."
            case .rebase: "Replays the \(commits) on top of \(facts.target): straight history, no merge commit."
            }
        var losses: [String] = []
        if facts.unsentNotes > 0 {
            losses.append(ReviewNaming.plural(facts.unsentNotes, "unsent note", "unsent notes"))
        }
        if !facts.uncommittedInWorkspace.isEmpty {
            losses.append(facts.uncommittedInWorkspace.joined(separator: ", ") + " (uncommitted)")
        }
        let name = facts.workspace.name
        if deleteAfter {
            afterHint.stringValue =
                losses.isEmpty
                ? "Removes the folder, the branch and the ✻ \(name) tab."
                : "Lost after the merge: " + losses.joined(separator: " and ") + "."
            afterHint.color = losses.isEmpty ? Theme.Color.textMuted : Theme.Color.statusWaiting
        } else {
            afterHint.stringValue = "Off: the workspace and ✻ \(name) stay; the branch is merged."
            afterHint.color = Theme.Color.textMuted
        }
        run.title =
            switch way {
            case .mergeCommit: "Merge"
            case .squash: "Squash and merge"
            case .rebase: "Rebase and merge"
            }
        run.toolTip = deleteAfter ? "Merge, then delete the workspace" : "Merge into \(facts.target)"
        view.bodyDidResize()
    }

    private func merge() {
        guard let store, !store.isRunning else { return }
        run.isEnabled = false
        let way = way
        let deleteAfter = deleteAfter
        Task { await store.runMerge(way, deleteAfter: deleteAfter) }
    }
}

/// Lays the three way buttons out in equal thirds, the chosen one with an accent border.
private final class WayLayout: FlippedView {
    var selected: Int? {
        didSet { needsDisplay = true }
    }
    private var buttons: [ChromeButton] = []

    static func attach(_ buttons: [ChromeButton], to row: FlippedView) {
        let layout = WayLayout()
        layout.buttons = buttons
        buttons.forEach(layout.addSubview)
        layout.autoresizingMask = [.width, .height]
        layout.frame = row.bounds
        row.addSubview(layout)
    }

    override func layout() {
        super.layout()
        let gap = ReviewMetrics.wayGap
        let width = (bounds.width - gap * CGFloat(max(0, buttons.count - 1))) / CGFloat(max(1, buttons.count))
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = CGFloat(DesignTokens.Radius.sm)
        for (index, button) in buttons.enumerated() {
            let shape = NSBezierPath(
                roundedRect: button.frame.insetBy(dx: 0.5, dy: 0.5),
                xRadius: radius,
                yRadius: radius
            )
            if index == selected {
                Theme.Color.surfaceSelected.nsColor.setFill()
                shape.fill()
            }
            (index == selected ? Theme.Color.accent : Theme.Color.borderControl).nsColor.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
    }
}

// MARK: - Delete

/// Delete workspace: what goes away, what is lost with it, Keep the branch.
@MainActor
private final class DeleteDialog {
    let view: DialogView
    private let facts: DeleteFacts
    private weak var store: ReviewStore?
    private var keepBranch = false
    private let removed = DialogBox(padding: NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10))
    private let lostTitle = DialogParts.caps("LOST WITH IT")
    private let lost = FlippedView()
    private let keepHint = DialogParts.note("")
    private let body = StackBody()
    private let run = FilledButton("Delete workspace", fill: Theme.Color.statusError)

    init(_ facts: DeleteFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        let accessory = InlineRow([
            (TextLabel("✻", font: Typography.glyph, color: Theme.Color.accent), 0),
            (
                TextLabel(facts.workspace.name, font: Typography.monoRow, color: Theme.Color.textPrimary),
                DesignTokens.Space.s6
            ),
        ])
        view = DialogView(
            title: "Delete workspace",
            accessory: accessory,
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: "⌘↵ delete · Esc cancel",
            buttons: [DialogParts.cancel { store.closeDialog() }, run]
        )
        run.onPress = { [weak self] in self?.delete() }
        view.onDefault = { [weak self] in self?.delete() }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        update()
    }

    private func update() {
        removed.set(removedRows())
        let losses = lostRows()
        let checkbox = Checkbox(
            "Keep the branch",
            note: facts.branch,
            isOn: keepBranch,
            font: Typography.row
        )
        checkbox.onChange = { [weak self] on in
            self?.keepBranch = on
            self?.update()
        }
        let commits = ReviewNaming.plural(facts.unmergedCommits, "commit stays", "commits stay")
        keepHint.stringValue =
            keepBranch
            ? (facts.unmergedCommits > 0
                ? "Its \(commits); check it out or delete it later from the branch menu."
                : "Delete it later from the branch menu.")
            : "Off: the branch is deleted with its commits, even unmerged ones."
        var items: [StackBody.Item] = [
            .init(view: DialogParts.caps("REMOVED"), gapBefore: 0),
            .init(view: removed, gapBefore: DesignTokens.Space.s6),
        ]
        if !losses.isEmpty {
            let box = DialogBox(padding: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0))
            box.background = nil
            box.border = nil
            box.set(losses.map { ($0, ReviewMetrics.lostRow) })
            items.append(.init(view: lostTitle, gapBefore: DesignTokens.Space.s12))
            items.append(.init(view: box, gapBefore: DesignTokens.Space.s6))
        }
        if facts.branch != nil {
            items.append(
                .init(view: checkbox, gapBefore: DesignTokens.Space.s12, height: Metrics.dialogButtonHeight - 4)
            )
            items.append(.init(view: keepHint, gapBefore: DesignTokens.Space.s2, indent: ReviewMetrics.checkboxHint))
        }
        body.set(items)
        view.bodyDidResize()
    }

    private func removedRows() -> [(NSView, CGFloat)] {
        let note = DesignTokens.Text.small
        func row(_ icon: NSView, _ name: String, _ detail: String, detailColor: RGBA, struck: Bool = false) -> (
            NSView, CGFloat
        ) {
            let label = TextLabel(
                name,
                style: DesignTokens.Text.monoSmall,
                color: struck ? Theme.Color.textMuted : Theme.Color.textPrimary
            )
            label.font = DesignTokens.Text.monoSmall.resized(to: 12)
            if struck {
                label.attributedStringValue = NSAttributedString(
                    string: name,
                    attributes: [
                        .font: DesignTokens.Text.monoSmall.resized(to: 12),
                        .foregroundColor: Theme.Color.textMuted.nsColor,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    ]
                )
            }
            let parts: [BoxRow.Part] = [
                .init(view: icon, width: ReviewMetrics.iconColumn),
                .init(view: label, stretches: true),
                .init(view: TextLabel(detail, style: note, color: detailColor)),
            ]
            return (BoxRow(parts), ReviewMetrics.boxRow)
        }
        var rows = [
            row(
                IconView(.folder, size: ReviewMetrics.dialogIcon, color: Theme.Color.textMuted),
                facts.folder,
                "folder, all files in it",
                detailColor: Theme.Color.textMuted
            )
        ]
        if let branch = facts.branch {
            rows.append(
                row(
                    IconView(.branch, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusRemote),
                    branch,
                    keepBranch ? "kept" : (facts.isMerged ? "branch, merged" : "branch"),
                    detailColor: keepBranch ? Theme.Color.statusDone : Theme.Color.textMuted,
                    struck: keepBranch
                )
            )
        }
        if let agent = facts.agent {
            let word = agent == .claude ? "claude" : "shell"
            rows.append(
                row(
                    TextLabel(
                        agent == .claude ? "✻" : "❯",
                        font: Typography.glyph,
                        color: agent == .claude ? Theme.Color.accent : Theme.Color.textMuted
                    ),
                    facts.workspace.name,
                    facts.agentBusy ? "tab closes, \(word) is stopped mid-work" : "tab closes, \(word) exits",
                    detailColor: facts.agentBusy ? Theme.Color.statusWaiting : Theme.Color.textMuted
                )
            )
        }
        return rows
    }

    private func lostRows() -> [NSView] {
        var rows: [NSView] = []
        func row(_ text: RichText, action: ChromeButton? = nil) -> NSView {
            var parts: [BoxRow.Part] = [
                .init(
                    view: PathIcon(PathIcon.warning, size: ReviewMetrics.dialogIcon, color: Theme.Color.statusWaiting),
                    width: ReviewMetrics.iconColumn
                ),
                .init(view: text.label(), stretches: true),
            ]
            if let action { parts.append(.init(view: action)) }
            return BoxRow(parts)
        }
        let body = DesignTokens.Text.body.nsFont
        if facts.unsentNotes > 0 {
            rows.append(
                row(
                    RichText()
                        .add(
                            ReviewNaming.plural(facts.unsentNotes, "note", "notes") + " not sent to ",
                            body,
                            Theme.Color.textBody
                        )
                        .add("✻ ", body, Theme.Color.accent)
                        .add("claude", body, Theme.Color.textBody)
                )
            )
        }
        if !facts.uncommitted.isEmpty {
            rows.append(
                row(
                    RichText()
                        .add(
                            ReviewNaming.plural(facts.uncommitted.count, "uncommitted file", "uncommitted files")
                                + ": ",
                            body,
                            Theme.Color.textBody
                        )
                        .add(
                            facts.uncommitted.joined(separator: ", "),
                            DesignTokens.Text.monoSmall.nsFont,
                            Theme.Color.textMuted
                        )
                )
            )
        }
        if facts.unmergedCommits > 0, !keepBranch, !facts.isMerged {
            let merge = ChromeButton("Merge instead…", style: .link) { [weak self] in self?.mergeInstead() }
            merge.textFont = DesignTokens.Text.small.nsFont
            rows.append(
                row(
                    RichText().add(
                        ReviewNaming.plural(facts.unmergedCommits, "commit", "commits")
                            + " not merged into \(facts.target)",
                        body,
                        Theme.Color.textBody
                    ),
                    action: merge
                )
            )
        }
        return rows
    }

    private func mergeInstead() {
        guard let store else { return }
        let workspace = facts.workspace
        Task { await store.beginMerge(workspace) }
    }

    private func delete() {
        guard let store, !store.isRunning else { return }
        run.isEnabled = false
        let keep = keepBranch
        Task { await store.runDelete(keepBranch: keep) }
    }
}

// MARK: - Discard

/// Discard: the uncommitted changes of your own branch, file by file.
///
/// Cannot be undone.
@MainActor
private final class DiscardDialog {
    let view: DialogView
    private let facts: DiscardFacts
    private weak var store: ReviewStore?
    private var picked: Set<String>
    private let box = DialogBox(padding: NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6))
    private let run = FilledButton("", fill: Theme.Color.statusError)

    init(_ facts: DiscardFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        picked = Set(facts.files.map(\.path))
        let head = facts.head.map { " " + $0 } ?? ""
        let warning = RichText()
            .add("Cannot be undone.", ReviewType.strong.withSize(12), Theme.Color.textPrimary)
            .add(" Edited files go back to the last commit", DesignTokens.Text.small.nsFont, Theme.Color.textMuted)
            .add(head, DesignTokens.Text.monoSmall.nsFont, Theme.Color.textMuted)
            .add("; new, untracked files are deleted from disk.", DesignTokens.Text.small.nsFont, Theme.Color.textMuted)
            .label()
            .wraps()
        let body = StackBody([
            .init(view: box, gapBefore: 0),
            .init(view: warning, gapBefore: DesignTokens.Space.s12),
        ])
        let accessory = InlineRow([
            (DialogParts.branch(facts.branch), 0),
            (
                TextLabel("uncommitted · your tab", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted),
                DesignTokens.Space.s10
            ),
        ])
        view = DialogView(
            title: "Discard changes in",
            accessory: accessory,
            width: ReviewMetrics.dialogWidth,
            body: body,
            hint: "⌘↵ discard · Esc cancel",
            buttons: [DialogParts.cancel { store.closeDialog() }, run]
        )
        run.onPress = { [weak self] in self?.discard() }
        view.onDefault = { [weak self] in self?.discard() }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        update()
    }

    private func update() {
        let all = TickBox()
        all.state = picked.count == facts.files.count ? .on : (picked.isEmpty ? .off : .mixed)
        let header = ClickRow(
            BoxRow([
                .init(view: all, width: Metrics.checkboxSize),
                .init(view: DialogParts.caps("CHANGES")),
                .init(
                    view: TextLabel(
                        "\(facts.files.count)",
                        style: DesignTokens.Text.monoSmall,
                        color: Theme.Color.textMuted
                    )
                ),
                .init(view: NSView(), stretches: true),
            ])
        ) { [weak self] in self?.toggleAll() }
        var rows: [(NSView, CGFloat)] = [(header, ReviewMetrics.boxRow)]
        for file in facts.files {
            rows.append((fileRow(file), ReviewMetrics.boxRow))
        }
        box.set(rows)
        run.title = picked.isEmpty ? "Discard" : "Discard " + ReviewNaming.plural(picked.count, "file", "files")
        run.isEnabled = !picked.isEmpty
        view.bodyDidResize()
    }

    private func fileRow(_ file: ReviewFile) -> NSView {
        let on = picked.contains(file.path)
        let tick = TickBox()
        tick.state = on ? .on : .off
        let name = RichText()
            .add(file.name, Typography.row, on ? Theme.Color.textPrimary : Theme.Color.textMuted)
            .add(
                file.folder.isEmpty ? "" : "  " + file.folder,
                DesignTokens.Text.monoSmall.nsFont,
                Theme.Color.textMuted
            )
        let small = DesignTokens.Text.monoSmall.nsFont
        let counts = RichText()
        if file.additions > 0 {
            counts.add("+\(file.additions)", small, on ? Theme.Color.statusDone : Theme.Color.textMuted)
        }
        if file.deletions > 0 {
            counts.add(
                (file.additions > 0 ? " " : "") + "−\(file.deletions)",
                small,
                on ? Theme.Color.statusError : Theme.Color.textMuted
            )
        }
        let isNew = file.kind == .added || file.kind == .untracked
        let fate = TextLabel(
            on ? (isNew ? "deleted" : "reverted") : "kept",
            style: DesignTokens.Text.small,
            color: on && isNew ? Theme.Color.statusError : Theme.Color.textMuted
        )
        fate.alignment = .right
        let row = BoxRow([
            .init(view: tick, width: Metrics.checkboxSize),
            .init(view: name.label(), stretches: true),
            .init(view: counts.label()),
            .init(view: fate, width: ReviewMetrics.fateWidth),
        ])
        let click = ClickRow(row) { [weak self] in self?.toggle(file.path) }
        click.setAccessibilityLabel("Discard \(file.path)")
        return click
    }

    private func toggle(_ path: String) {
        if picked.contains(path) { picked.remove(path) } else { picked.insert(path) }
        update()
    }

    private func toggleAll() {
        picked = picked.count == facts.files.count ? [] : Set(facts.files.map(\.path))
        update()
    }

    private func discard() {
        guard let store, !picked.isEmpty, !store.isRunning else { return }
        run.isEnabled = false
        let paths = facts.files.map(\.path).filter(picked.contains)
        Task { await store.runDiscard(paths) }
    }
}

/// A row that toggles on click: the rows of the Discard list.
private final class ClickRow: FlippedView {
    private let content: NSView
    private let action: () -> Void

    init(_ content: NSView, action: @escaping () -> Void) {
        self.content = content
        self.action = action
        super.init(frame: .zero)
        addSubview(content)
        setAccessibilityRole(.checkBox)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        content.frame = bounds.insetBy(dx: DesignTokens.Space.s8, dy: 0)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        action()
    }
}

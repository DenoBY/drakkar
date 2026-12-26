import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// "Can't merge cleanly": the files that conflict, Ask the agent to resolve and Resolve myself; with the target's own
/// uncommitted changes in the way, Commit… for them instead.
///
/// The question Resolve myself asks before it starts (uncommitted changes in the workspace, a working agent)
/// shows over it while the store holds it.
@MainActor
final class ConflictDialog {
    let view: DialogView
    private weak var store: ReviewStore?
    private let links: ReviewDialogs.Links
    private let generation: Int
    /// The question shown over the dialog and what it asks.
    private var question: (asked: ResolveFirst, view: DialogView)?
    private var loop: ObservationLoop?

    init(_ facts: ConflictFacts, store: ReviewStore, links: ReviewDialogs.Links) {
        self.store = store
        self.links = links
        generation = store.dialogGeneration
        view = Self.make(facts, store: store, links: links)
        loop = ObservationLoop { [weak self] in self?.follow() }
    }

    /// Shows the question the store holds, and takes it away once it holds none or the dialog went.
    private func follow() {
        guard let store else { return }
        guard store.dialogGeneration == generation, case .conflict(let facts) = store.dialog else {
            closeQuestion()
            loop?.cancel()
            return
        }
        guard facts.resolveFirst != question?.asked else { return }
        closeQuestion()
        guard let first = facts.resolveFirst, let window = view.window else { return }
        question = (first, ask(first, facts, in: window))
    }

    private func closeQuestion() {
        question?.view.close()
        question = nil
    }

    // MARK: - The dialog

    /// The agent that resolves: a project of a workspace of several repositories has none of its own.
    private static func agent(for facts: ConflictFacts, in store: ReviewStore?) -> AgentKind {
        ReviewDialogs.agent(of: facts.group ?? facts.workspace, in: store)
    }

    private static func make(_ facts: ConflictFacts, store: ReviewStore, links: ReviewDialogs.Links) -> DialogView {
        let name = facts.group?.name ?? facts.workspace.name
        let agent = Self.agent(for: facts, in: store)
        let files = plural(facts.files.count, "file", "files")
        // A project of several: it is named, and every project is as it was.
        let place = facts.project.map { " in \($0)" } ?? ""
        let untouched =
            facts.project == nil
            ? "Nothing was merged: \(facts.target) is untouched."
            : "Nothing was merged: every project is as it was"
                + (facts.putBack.isEmpty ? "." : ", " + facts.putBack.joined(separator: ", ") + " put back.")
        let lead =
            facts.withUncommittedChanges
            ? "Your uncommitted changes in \(facts.target)\(place) touch the same lines as \(name) in \(files). "
                + untouched
            : "\(facts.target) and \(name) changed the same lines\(place) in \(files). " + untouched
        let box = DialogBox(padding: ReviewMetrics.conflictBoxInsets)
        box.set(facts.files.map { (row(for: $0), ReviewMetrics.conflictRow) })
        let followUp =
            facts.withUncommittedChanges
            ? "Commit or discard them in \(facts.target) first, then Merge into \(facts.target) goes through."
            : resolveNote(facts, agent: agent)
        let body = StackBody([
            .init(
                view: TextLabel(lead, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps(),
                gapBefore: 0
            ),
            .init(view: box, gapBefore: DesignTokens.Space.s12, stretches: true),
            .init(view: DialogParts.note(followUp), gapBefore: DesignTokens.Space.s12),
        ])
        let accessory = TextLabel(
            (facts.project.map { "\($0) · " } ?? "") + "\(facts.branch) → \(facts.target)",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        let primary: ChromeButton =
            facts.withUncommittedChanges
            ? ChromeButton("Commit…", style: .primary)
            : ChromeButton("Ask \(agent.mark) \(agent.displayName) to resolve", style: .primary)
        // Resolving yourself starts in the workspace; the target's own changes would still be in the way.
        let resolve = ChromeButton("Resolve myself", style: .secondary) {
            Task { await store.conflicts.resolveMyself() }
        }
        resolve.textColor = Theme.Color.textPrimary
        let buttons = [DialogParts.cancel { store.closeDialog() }] + (facts.withUncommittedChanges ? [] : [resolve])
        let dialog = DialogView(
            title: "Can’t merge cleanly",
            accessory: accessory,
            width: ReviewMetrics.conflictWidth,
            body: body,
            hint: [.confirm(facts.withUncommittedChanges ? "commit" : "ask \(agent.displayName)"), .cancel],
            buttons: buttons + [primary],
            sizeKey: .mergeConflicts
        )
        let run = {
            if facts.withUncommittedChanges {
                store.closeDialog()
                links.commit(facts.folder) { _ in }
            } else {
                Task { await store.askAgentToResolve() }
            }
        }
        primary.onPress = run
        dialog.onDefault = run
        dialog.onCancel = { store.closeDialog() }
        dialog.requiresCommandForDefault = true
        return dialog
    }

    /// `ReviewStore.swift  Sources/DrakkarState/Review    2 conflicts`.
    private static func row(for file: ConflictFile) -> BoxRow {
        let folder =
            file.path.contains("/") ? String(file.path[..<(file.path.lastIndex(of: "/") ?? file.path.endIndex)]) : ""
        let fileName = file.path.split(separator: "/").last.map(String.init) ?? file.path
        let count = file.conflicts.map { plural($0, "conflict", "conflicts") } ?? "conflict"
        // A synced file is not git's: the tag says Drakkar carries it.
        let tag: [BoxRow.Part] = file.isAgentFile ? [.init(view: AgentFileTag())] : []
        let name: [BoxRow.Part] = [
            .init(view: TextLabel(fileName, font: Typography.row, color: Theme.Color.textPrimary)),
            .init(view: TextLabel(folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)),
        ]
        return BoxRow(
            name + tag + [
                .init(view: NSView(), stretches: true),
                .init(view: TextLabel(count, style: DesignTokens.Text.monoSmall, color: Theme.Color.statusError)),
            ]
        )
    }

    // MARK: - Before Resolve myself

    /// Asks what Resolve myself needs before it starts: Commit… for the workspace, or going on under a working
    /// agent.
    private func ask(_ first: ResolveFirst, _ facts: ConflictFacts, in window: NSWindow) -> DialogView {
        let name = facts.workspace.name
        let operation = facts.way == .rebase ? "rebase" : "merge"
        let lead = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        let note: String
        let title: String
        let hint: [DialogHint]
        let action: ChromeButton
        switch first {
        case .uncommitted(let paths):
            title = "Uncommitted changes in \(name)"
            let text = NSMutableAttributedString(
                attributedString: GitFormat.text(
                    "Resolving starts a \(operation) inside \(name), and Abort \(operation) has to put the folder "
                        + "back as it was. Commit its changes first: ",
                    DesignTokens.Text.body.nsFont,
                    Theme.Color.textBody
                )
            )
            text.append(GitFormat.text(Self.listed(paths), Typography.monoRow, Theme.Color.textPrimary))
            text.append(GitFormat.text(".", DesignTokens.Text.body.nsFont, Theme.Color.textBody))
            lead.attributedStringValue = text
            note = "Conflicts opens after the commit."
            hint = [.confirm("commit"), .cancel]
            action = ChromeButton("Commit…", style: .primary) { [weak self] in self?.commitFirst(facts) }
        case .agentBusy:
            let agent = Self.agent(for: facts, in: store)
            title = "\(agent.mark) \(agent.displayName) is working in \(name)"
            lead.stringValue =
                "The \(operation) changes files it may be editing right now. Resolve the conflicts "
                + "yourself anyway?"
            note = "\(agent.displayName) keeps working; its next edits land on the \(operation)."
            hint = [.confirm("resolve"), .cancel]
            action = ChromeButton("Resolve myself", style: .primary) { [weak self] in self?.resolveAnyway() }
        }
        let cancel = DialogParts.cancel { [weak self] in self?.store?.conflicts.cancelResolveFirst() }
        let dialog = DialogView(
            title: title,
            width: ReviewMetrics.conflictsQuestionWidth,
            body: TextDialogBody([lead, DialogParts.note(note)], spacing: DesignTokens.Space.s10),
            hint: hint,
            buttons: [cancel, action]
        )
        dialog.requiresCommandForDefault = true
        dialog.onCancel = { [weak self] in self?.store?.conflicts.cancelResolveFirst() }
        dialog.onDefault = { action.onPress?() }
        dialog.show(in: window)
        return dialog
    }

    /// `scratch.py`, `a.py, b.py and c.py`, `a.py, b.py and 4 more`.
    private static func listed(_ paths: [String]) -> String {
        let shown = 3
        guard paths.count > 1 else { return paths.first ?? "" }
        guard paths.count > shown else {
            return paths.dropLast().joined(separator: ", ") + " and " + (paths.last ?? "")
        }
        return paths.prefix(shown - 1).joined(separator: ", ") + " and \(paths.count - shown + 1) more"
    }

    /// Commit… for the workspace's own changes; once they are committed, Resolve myself goes on by itself.
    private func commitFirst(_ facts: ConflictFacts) {
        guard let store else { return }
        store.conflicts.cancelResolveFirst()
        links.commit(facts.workspace.path) { [weak store] committed in
            guard committed, let store else { return }
            Task { await store.conflicts.resolveMyself() }
        }
    }

    private func resolveAnyway() {
        guard let store else { return }
        store.conflicts.cancelResolveFirst()
        Task { await store.conflicts.resolveMyself(anyway: true) }
    }
}

/// The note under the files: what each way does.
///
/// Ask the agent has it merge the target in for code, with the
/// target's lines written between conflict markers into synced files first, which no merge reaches; Resolve
/// myself starts that merge or rebase in the workspace and opens Conflicts.
private func resolveNote(_ facts: ConflictFacts, agent: AgentKind) -> String {
    let (target, name) = (facts.target, facts.workspace.name)
    let code = facts.files.contains { !$0.isAgentFile }
    let synced = facts.files.contains(where: \.isAgentFile)
    let markers = "Drakkar writes \(target)’s lines into the synced files between conflict markers"
    let agent = "\(agent.mark) \(agent.displayName)"
    let ask =
        switch (code, synced) {
        case (true, false):
            "Ask \(agent): it brings \(target) into \(name) inside its workspace and resolves the conflicts there."
        case (true, true):
            "Ask \(agent): it brings \(target) into \(name) inside its workspace and resolves the conflicts there; "
                + "before that, \(markers)."
        default:
            "Ask \(agent): \(markers) for it to settle."
        }
    let resolve =
        if !code {
            "Resolve myself: Drakkar opens Conflicts, file by file."
        } else if facts.way == .rebase {
            "Resolve myself: Drakkar rebases \(name) onto \(target) in the workspace and opens Conflicts, commit by "
                + "commit."
        } else {
            "Resolve myself: Drakkar starts that merge in the workspace and opens Conflicts, file by file."
        }
    return "\(ask) \(resolve) Either way \(target) stays untouched until Merge into \(target)."
}

/// `synced file` beside a synced file in the conflict dialogs: it is not git's, Drakkar carries it.
final class AgentFileTag: Surface {
    private let label = TextLabel("synced file", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)

    init() {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `height: 18px; padding: 0 6px`.
    override var fittingSize: NSSize {
        NSSize(width: label.fittingWidth + DesignTokens.Space.s6 * 2, height: ReviewMetrics.agentFileTagHeight)
    }

    override func layout() {
        super.layout()
        place(label, x: DesignTokens.Space.s6, height: bounds.height, width: label.fittingWidth)
    }
}

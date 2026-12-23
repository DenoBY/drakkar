import DrakkarModel

/// The one line under the changes in the Changes panel: what waits, the one action that fits it and the others in its
/// menu.
package struct ReviewFinishLine: Equatable {
    package enum Mark: Equatable {
        case notes
        /// The merge of a workspace of several repositories stopped on a conflict and was put back.
        case conflict
        /// A merge or rebase waits halfway in the workspace.
        case stopped
        case merged
    }

    package enum Action: Equatable {
        case sendNotes, copyNotes, clearNotes
        case merge, push, delete
        case openTerminal
        case askToResolve, resolveMyself
        /// Resolve… of a merge or rebase stopped halfway, and its Abort.
        case resolveStop, abortStop
    }

    package var mark: Mark
    /// `1 note`, `Conflict`, `Merging · 2 conflicts`.
    package var text: String
    /// The notes counted after ``text`` when they fit; 0 when it counts them itself or there are none.
    package var notes = 0
    /// The whole of what the line says, for its tooltip.
    package var hint: String?
    /// ``text`` goes when it does not fit whole, rather than shorten: it only says there is nothing yet.
    package var goesWhenTight = false
    package var main: Action
    /// Beside ``main`` while both fit, else in the menu: Delete of an agent's copy.
    package var beside: Action?
    /// The menu of ``main``, a divider between its groups; empty for none.
    package var menu: [[Action]] = []
}

extension ReviewStore {
    /// The last line of the panel; `nil` when there is nothing to do there: your branch and a commit without notes, a
    /// workspace without changes, commits or notes.
    package var finishLine: ReviewFinishLine? {
        guard let target, showsFooter else { return nil }
        if target.isMain || shownCommit != nil { return notesLine(also: []) }
        if let stopped = stoppedOperation(of: target) {
            return stoppedLine(stopped.operation, project: stopped.project)
        }
        guard canMerge(target) else { return copyLine }
        if let summary = mergedSummary(of: target) {
            return ReviewFinishLine(mark: .merged, text: summary, hint: summary, main: .delete)
        }
        if isGroup(target), let conflict = shownGroupConflict(of: target) { return conflictLine(conflict) }
        let line = notesLine(also: [[.merge, .push], [.delete]])
        guard notebook.notes.isEmpty else { return line }
        return ReviewFinishLine(
            mark: .notes,
            text: "No notes yet",
            hint: notesHint,
            goesWhenTight: true,
            main: .merge,
            menu: [[.push], [.delete]]
        )
    }

    /// The merge or rebase stopped halfway in the workspace, or in a project of one of several repositories; `nil`
    /// while a commit is shown.
    package func stoppedOperation(of workspace: WorkspaceModel) -> (operation: GitOperation, project: String?)? {
        guard shownCommit == nil else { return nil }
        if let stopped = stoppedInTargetProject { return (stopped.operation, stopped.name) }
        guard canMerge(workspace), let operation = workspace.stoppedOperation else { return nil }
        return (operation, nil)
    }

    private func mergedSummary(of target: WorkspaceModel) -> String? {
        if isGroup(target) { return groupMergedSummary(of: target).map { "merged · \($0)" } }
        guard isTargetMerged else { return nil }
        return "merged into \(mergeTarget(of: target).name) · nothing left to merge"
    }

    /// The notes and their actions, then the groups `others`; Send only while a running agent can take the notes.
    private func notesLine(also others: [[ReviewFinishLine.Action]]) -> ReviewFinishLine {
        let sends = targetAgent != nil
        return ReviewFinishLine(
            mark: .notes,
            text: plural(notebook.notes.count, "note"),
            hint: notesHint,
            main: sends ? .sendNotes : .copyNotes,
            menu: [sends ? [.copyNotes, .clearNotes] : [.clearNotes]] + others
        )
    }

    /// An agent's copy or an external worktree, which only Delete ends.
    private var copyLine: ReviewFinishLine {
        if !notebook.notes.isEmpty { return notesLine(also: [[.openTerminal], [.delete]]) }
        return ReviewFinishLine(
            mark: .notes,
            text: "No notes yet",
            hint: notesHint,
            goesWhenTight: true,
            main: .openTerminal,
            beside: .delete
        )
    }

    private func conflictLine(_ conflict: ConflictFacts) -> ReviewFinishLine {
        ReviewFinishLine(
            mark: .conflict,
            text: "Conflict",
            notes: notebook.notes.count,
            hint: hint(conflict.stoppedNote),
            main: .askToResolve,
            menu: [[.resolveMyself]] + noteGroups
        )
    }

    private func stoppedLine(_ operation: GitOperation, project: String?) -> ReviewFinishLine {
        ReviewFinishLine(
            mark: .stopped,
            text: OperationText.shortSentence(operation),
            notes: notebook.notes.count,
            hint: hint((project.map { "\($0) · " } ?? "") + OperationText.sentence(operation)),
            main: .resolveStop,
            menu: [[.abortStop]] + noteGroups + [[.delete]]
        )
    }

    /// The actions of the notes as a group of a menu whose button does something else.
    private var noteGroups: [[ReviewFinishLine.Action]] {
        guard !notebook.notes.isEmpty else { return [] }
        return [(targetAgent == nil ? [] : [.sendNotes]) + [.copyNotes, .clearNotes]]
    }

    private func hint(_ sentence: String) -> String {
        let notes = notebook.notes.count
        return notes == 0 ? sentence : "\(sentence) · \(plural(notes, "note"))"
    }

    /// `4 notes in 2 files · 2 on changed lines · 1 draft`; how to write one while there are none.
    ///
    /// The notes on changed lines go out with the code they were written on, and drafts do not go: seen before Send.
    private var notesHint: String {
        let notes = notebook.notes
        let drafts = notebook.drafts.count
        let draftCount = drafts > 0 ? " · " + plural(drafts, "draft") : ""
        guard !notes.isEmpty else { return "No notes yet · click a line number or press ↵" + draftCount }
        let files = Set(notes.map(\.note.path)).count
        let changed = notes.count(where: \.isOutdated)
        return plural(notes.count, "note") + " in " + plural(files, "file")
            + (changed > 0 ? " · " + plural(changed, "on changed line") : "") + draftCount
    }

    /// The tooltip of the "vs" side: `4 commits ahead of develop`, `2 commits not pushed`; each project's in a copy of
    /// several; `nil` when the target is ahead of nothing.
    package var aheadHint: String? {
        guard comparison == .sinceBase, commitsAhead > 0, let target else { return nil }
        if showsProjects, shownProject == nil { return projectsAheadHint }
        let ahead = plural(commitsAhead, "commit")
        if comparesWithOwnRemote { return "\(ahead) not pushed" }
        let base = compareBase ?? ""
        // Against the parent's branch the parent goes by its name, as in Merge into login-redirect.
        let into = mergeTarget(of: target)
        return "\(ahead) ahead of \(into.isParent && base == into.branch ? into.name : base)"
    }
}

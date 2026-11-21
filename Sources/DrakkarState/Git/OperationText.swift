import DrakkarModel

/// What the window says about a merge or rebase stopped halfway.
package enum OperationText {
    /// The sentence of the bar in three parts, so the incoming ref can be set in mono.
    package struct Summary: Sendable, Hashable {
        /// `Merge of `, `Rebase onto `.
        package var lead: String
        /// `origin/main`.
        package var incoming: String
        /// ` in progress · 2 files with conflicts`.
        package var tail: String
    }

    /// The sentence of the bar: `Merge of` · `origin/main` · `in progress · 2 files with conflicts`.
    package static func summary(_ operation: GitOperation) -> Summary {
        switch operation.kind {
        case .merge:
            return Summary(lead: "Merge of ", incoming: operation.incoming, tail: " in progress" + state(operation))
        case .rebase(let step, let total):
            let stop = total > 0 ? " stopped at commit \(step) of \(total)" : " stopped"
            return Summary(lead: "Rebase onto ", incoming: operation.incoming, tail: stop + state(operation))
        }
    }

    /// The title of the notice of a stop the user's Merge, Rebase or Cherry-pick ran into: `Merge stopped on
    /// conflicts`, `Rebase stopped at commit 2 of 3`.
    package static func stopTitle(_ operation: GitOperation) -> String {
        let name =
            switch operation.kind {
            case .merge: "Merge"
            case .rebase: "Rebase"
            }
        if operation.hasConflicts { return "\(name) stopped on conflicts" }
        if case .rebase(let step, let total) = operation.kind, total > 0 {
            return "Rebase stopped at commit \(step) of \(total)"
        }
        return "\(name) stopped"
    }

    /// The sentence of the bar as plain text.
    package static func sentence(_ operation: GitOperation) -> String {
        let parts = summary(operation)
        return parts.lead + parts.incoming + parts.tail
    }

    /// ` · 2 files with conflicts`, ` · conflicts resolved` once their markers are gone, or nothing when
    /// git had no file to stop on.
    private static func state(_ operation: GitOperation) -> String {
        if operation.hasConflicts {
            return " · \(GitText.count(operation.conflictedPaths.count, "file")) with conflicts"
        }
        return operation.unmergedPaths.isEmpty ? "" : " · conflicts resolved"
    }

    /// What follows the branch in the title bar: `· merging`, `· rebasing 2/5`.
    package static func branchState(_ operation: GitOperation) -> String {
        switch operation.kind {
        case .merge: "· merging"
        case .rebase(let step, let total): total > 0 ? "· rebasing \(step)/\(total)" : "· rebasing"
        }
    }

    /// The note of a row a stop turns off: `merging`, `rebasing 2/5`.
    package static func shortState(_ operation: GitOperation) -> String {
        String(branchState(operation).dropFirst(2))
    }

    /// The tooltip of a row a stop turns off: `A merge is stopped in your main checkout. Continue or abort it
    /// first`.
    package static func stoppedHint(_ operation: GitOperation) -> String {
        let name = operation.isMerge ? "A merge" : "A rebase"
        return "\(name) is stopped in your main checkout. Continue or abort it first"
    }

    /// The tooltip of the title bar's branch: what goes on and where it is finished.
    package static func branchHint(_ operation: GitOperation) -> String {
        sentence(operation) + ". Continue or abort it in Commit (⌘K) or the Git log (⌘9)"
    }

    /// The bar's Abort button: `Abort merge`, `Abort`.
    package static func abortTitle(_ operation: GitOperation) -> String {
        operation.isMerge ? "Abort merge" : "Abort"
    }

    /// The tooltip of the bar's Abort: where the branch goes back to.
    package static func abortHint(_ operation: GitOperation) -> String {
        "Puts \(branch(operation)) back as before the \(operation.isMerge ? "merge" : "rebase")"
    }

    /// The tooltip of Resolve… on the bar over Review: where the files are resolved.
    package static func resolveBarHint(_ operation: GitOperation) -> String {
        operation.isMerge
            ? "Opens Conflicts: accept a side or merge each file, then commit and merge"
            : "Opens Conflicts: accept a side or merge each file of this commit, then continue"
    }

    /// The tooltip of Continue: what is left to resolve; `nil` when nothing is.
    package static func continueHint(_ operation: GitOperation) -> String? {
        let conflicts = operation.conflictedPaths.count
        if conflicts == 1 { return "Resolve the file with conflicts first" }
        if conflicts > 1 { return "Resolve the \(conflicts) files with conflicts first" }
        return nil
    }

    /// The title of the question Abort asks.
    package static func confirmTitle(_ operation: GitOperation) -> String {
        operation.isMerge ? "Abort the merge?" : "Abort the rebase?"
    }

    /// Where the branch goes back to, and the replayed commits a rebase drops.
    package static func confirmEffect(_ operation: GitOperation) -> String {
        let branch = branch(operation)
        switch operation.kind {
        case .merge:
            return "\(branch) goes back to where it was before the merge."
        case .rebase:
            let dropped =
                switch replayedSoFar(operation) {
                case nil: ""
                case 0: "; nothing has been replayed yet"
                case 1: "; commit 1 replayed so far is dropped"
                case let count?: "; commits 1–\(count) replayed so far are dropped"
                }
            return "\(branch) goes back to where it was before the rebase\(dropped)."
        }
    }

    /// The number of commits a rebase made before this stop: those before the one it stopped at, and that
    /// one too once made (an `edit` stop); `nil` for a merge and when git did not say where it stopped.
    ///
    /// A stop on conflicts has not made its commit: at commit 2, only commit 1 is replayed.
    private static func replayedSoFar(_ operation: GitOperation) -> Int? {
        guard case .rebase(let step, _) = operation.kind, step > 0 else { return nil }
        return operation.isCommitted ? step : step - 1
    }

    /// The resolutions Abort loses, `nil` when git stopped on no file.
    package static func confirmLoss(_ operation: GitOperation) -> String? {
        let files = operation.unmergedPaths.count
        return files == 0 ? nil : "Resolutions in \(GitText.count(files, "file")) are lost."
    }

    /// The other changes made since the stop that Abort loses too, `nil` when there are none.
    package static func confirmChanged(_ files: Int) -> String? {
        files == 0 ? nil : "Changes to \(GitText.count(files, "file")) since the stop are lost too."
    }

    // MARK: - Skip

    /// The tooltip of the bar's Skip: why there is nothing to leave out; `nil` when Skip can go on.
    package static func skipHint(_ operation: GitOperation) -> String? {
        guard !operation.canSkip else { return nil }
        if operation.replayed != nil {
            return "Nothing to skip: the commit is already made at this stop; Continue goes on"
        }
        return "Nothing to skip: git stopped at an exec or break line, not on a commit"
    }

    /// The title of the question Skip asks: `Skip commit 2 of 5?`.
    package static func skipTitle(_ operation: GitOperation) -> String {
        "Skip \(commit(operation))?"
    }

    /// Returns what Skip does, the short hash of its commit apart so it can be set in mono.
    ///
    /// `a1b2c3d` and ` Retry attach after a lost link is left out of main; the rebase goes on with commit 3.`
    package static func skipEffect(_ operation: GitOperation) -> (hash: String, sentence: String) {
        let hash = operation.replayed.map { GitText.short($0.hash) } ?? ""
        let subject = operation.replayed.map { " " + $0.subject } ?? ""
        let next =
            switch operation.kind {
            case .rebase(let step, let total) where step < total: "the rebase goes on with commit \(step + 1)"
            default: "the rebase finishes"
            }
        return (hash, "\(subject) is left out of \(branch(operation)); \(next).")
    }

    /// What Skip loses: the commit's changes, the resolutions, the edits since the stop (counted as for
    /// Abort); and, while commits are left to replay, that Abort still brings everything back.
    package static func skipLoss(_ operation: GitOperation, changes: Int) -> String {
        let files = operation.unmergedPaths.count
        let resolutions = files == 0 ? "" : " and the resolutions in \(GitText.count(files, "file"))"
        var parts = ["Its changes\(resolutions) are lost."]
        if let changed = confirmChanged(changes) { parts.append(changed) }
        if case .rebase(let step, let total) = operation.kind, step < total {
            parts.append("Abort still puts \(branch(operation)) back as before the rebase.")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - A file in conflict

    /// The bar over a file with conflict markers: `Rebase stopped at commit 2 of 5 · 2 conflicts in this file`.
    package static func fileBar(_ operation: GitOperation, conflicts: Int) -> String {
        let lead =
            switch operation.kind {
            case .merge: "Merge in progress"
            case .rebase(_, let total) where total > 0: "Rebase stopped at \(commit(operation))"
            case .rebase: "Rebase stopped"
            }
        return lead + " · " + conflictCount(conflicts)
    }

    /// How Merge… names one side of a file a merge or rebase stopped on: the branch or ref, and what that
    /// version is to the user.
    package struct MergeSide: Sendable, Hashable {
        package var name: String
        package var role: String
    }

    /// The left side of Merge…: the branch the merge runs on, or the branch's commit a rebase replays.
    ///
    /// `main` `current`; `fix-reattach` `commit 2 of 5`.
    package static func mergeLeft(_ operation: GitOperation) -> MergeSide {
        MergeSide(name: branch(operation), role: operation.isMerge ? "current" : commit(operation))
    }

    /// The right side of Merge…: what comes in, or what the rebase replays onto.
    ///
    /// `origin/main` `incoming`; `main` `onto`.
    package static func mergeRight(_ operation: GitOperation) -> MergeSide {
        MergeSide(name: operation.incoming, role: operation.isMerge ? "incoming" : "onto")
    }

    /// What Merge…'s result is: `main after the merge`, `fix-reattach after the rebase`.
    package static func mergeResult(_ operation: GitOperation) -> String {
        "\(branch(operation)) after the \(operation.isMerge ? "merge" : "rebase")"
    }

    /// `1 conflict in this file`, `2 conflicts in this file`.
    private static func conflictCount(_ count: Int) -> String {
        "\(GitText.count(count, "conflict")) in this file"
    }

    /// `commit 2 of 5`, or `this commit` when git did not say how many there are.
    private static func commit(_ operation: GitOperation) -> String {
        if case .rebase(let step, let total) = operation.kind, total > 0 { return "commit \(step) of \(total)" }
        return "this commit"
    }

    /// The note of Update project while one waits.
    package static func updateNote(_ operation: GitOperation) -> String {
        operation.isMerge ? "Finish or abort the merge first." : "Finish or abort the rebase first."
    }

    /// The tooltip of Update project's grey Update.
    package static let updateHint = "Finish or abort it first: git cannot update a branch in the middle of one"

    /// The tooltip of the Commit window's grey Commit.
    package static func commitHint(_ operation: GitOperation) -> String {
        operation.isMerge
            ? "Continue in the bar above finishes it: a merge commits all its files together"
            : "Continue in the bar above goes on: the rebase commits each replayed commit itself"
    }

    /// The tooltip of Resolve… on `path`, a conflicted file of `operation`: what Merge… or Resolve conflict
    /// offers for its kind.
    package static func resolveHint(_ path: String, of operation: GitOperation) -> String {
        switch operation.conflictKinds[path] {
        case nil:
            operation.terminalPaths.contains(path)
                ? "Resolve it in a terminal: git add or git rm" : "Opens Merge…: both versions beside the result"
        case .unmarkedText: "Open in Merge…"
        case .deletedOnOneSide: "Keep or delete it"
        case .deletedOnBoth: "Delete it"
        case .whole, .link, .submodule: "Choose a side"
        case .fileAgainstFolder: "Keep the file or the folder"
        case .fileAgainstLink: "Keep the file or the link"
        }
    }

    private static func branch(_ operation: GitOperation) -> String {
        operation.branch ?? "HEAD"
    }
}

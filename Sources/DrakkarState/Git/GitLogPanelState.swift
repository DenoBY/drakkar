import DrakkarModel

/// What the Git log panel decides besides its store's log: the branches column, the filter popovers, the stop bar's
/// questions, when the log is read again, and what a commit's menu and files go by.
package final class GitLogPanelState {
    package let store: GitLogStore
    package let branches: GitLogBranchTree
    package let filterMenu: GitLogFilterMenu
    /// Asks before Abort and Skip of the stop bar; the panel shows the questions as its delegate.
    package let askFirst = AskFirst()
    /// The git state the log was last read at; `nil` before the first look.
    private var gitSignature: String?

    package init(store: GitLogStore) {
        self.store = store
        branches = GitLogBranchTree(store: store)
        filterMenu = GitLogFilterMenu(store: store)
    }

    /// Reads the log again when the branch, its counts or the changes of any repository moved since the last look,
    /// as after a commit or a fetch.
    ///
    /// The panel calls it on every render, which then observes them.
    package func followGit() {
        guard store.project != nil else { return }
        let signature = store.gitSignature
        if let gitSignature, gitSignature != signature {
            Task { await store.reload() }
        }
        gitSignature = signature
    }

    /// True while the stop bar's buttons wait: what Abort or Skip loses is counted, or the bar's work runs.
    package var isEndingStop: Bool {
        askFirst.isReading || store.isFinishingOperation
    }

    /// Abort or Skip of the stop the bar shows: counts what it loses, asks through ``askFirst``, then ends the stop
    /// the question named.
    ///
    /// - Returns: The count and, once confirmed, the end; `nil` when there is no stop, or the bar's buttons wait.
    @discardableResult
    package func end(_ exit: OperationExit) -> Task<Void, Never>? {
        guard !isEndingStop, let operation = store.project?.mainStop?.operation else { return nil }
        let store = store
        return askFirst.perform(
            read: { await store.stopQuestion(exit, of: operation) },
            run: { stop in await store.finishOperation(exit == .abort ? .abort : .skip, of: stop)?.value }
        )
    }

    /// Continue of the stop the bar shows.
    ///
    /// - Returns: The work; `nil` when there is no stop, or the bar's buttons wait.
    @discardableResult
    package func continueStop() -> Task<Void, Never>? {
        guard !isEndingStop, let operation = store.project?.mainStop?.operation else { return nil }
        return store.finishOperation(.continue, of: operation)
    }

    /// The parent a file of the selected merge commit's group `index` is compared against: the group's parent,
    /// `nil` for the first parent's group, whose files show what the top's do, the merge against that parent.
    package func parentToCompare(group index: Int) -> String? {
        let parents = store.selectedParents
        return index > 0 && index < parents.count ? parents[index].hash : nil
    }

    /// True when HEAD holds `commit`, as far as the log knows: the branches read are the selected commit's, and of
    /// another one they tell nothing.
    package func holdsHead(_ commit: Commit) -> Bool {
        store.selectedHash == commit.hash && store.selectedBranches.contains("HEAD")
    }
}

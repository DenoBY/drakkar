#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a worktree is in use.
package enum BusyReason: Sendable, Hashable, Codable {
    /// A process whose working directory is inside the worktree, by the command it was started as
    /// (`claude`, `node`), not by its executable's file name.
    case process(pid: Int32, name: String)
    /// A Drakkar tab open in the worktree.
    case drakkarTab
    /// A lock an agent Drakkar runs took (``AgentLock``); `alive` tells whether the process that took it
    /// still runs.
    case agentLock(agent: AgentKind, alive: Bool)
    /// A lock somebody else took, with its reason.
    case foreignLock(reason: String)
    /// A workspace setup or full setup (`isFull`) Drakkar runs there, by its first line; Delete stops it first.
    case setup(command: String, isFull: Bool = false)
    /// A process an agent of this Drakkar left running there once the shell that started it ended, by
    /// the command it was started as; Delete stops it first.
    case leftBehind(pid: Int32, name: String)
    /// What runs in it is not known: its machine could not be asked. Nothing that removes it goes on.
    case unchecked

    /// True when removing the worktree needs the user's say-so; a dead agent lock and what an agent
    /// left behind do not.
    package var needsConfirmation: Bool {
        switch self {
        case .agentLock(_, alive: false), .leftBehind: false
        case .process, .drakkarTab, .agentLock(_, alive: true), .foreignLock, .setup, .unchecked: true
        }
    }

    /// True for an agent's lock whose process is gone.
    package var isDeadAgentLock: Bool {
        if case .agentLock(_, alive: false) = self { true } else { false }
    }
}

/// What the caller found out about one worktree before removing it.
package struct RemovalFacts: Sendable, Hashable {
    /// Changed and untracked files.
    package var uncommittedFiles: Int
    /// Their paths, as git prints them; the removal stops on any other found later.
    package var uncommittedPaths: Set<String>
    /// Commits of the worktree's branch (of its HEAD when detached) that no other branch has.
    package var uniqueCommits: Int
    package var busy: [BusyReason]
    /// True when the worktree's branch is merged into its base.
    package var mergedIntoBase: Bool

    package init(
        uncommittedFiles: Int = 0,
        uncommittedPaths: Set<String> = [],
        uniqueCommits: Int = 0,
        busy: [BusyReason] = [],
        mergedIntoBase: Bool = false
    ) {
        self.uncommittedFiles = uncommittedFiles
        self.uncommittedPaths = uncommittedPaths
        self.uniqueCommits = uniqueCommits
        self.busy = busy
        self.mergedIntoBase = mergedIntoBase
    }
}

/// What to do with the branch of the worktree being removed.
package enum BranchChoice: Sendable, Hashable, Codable {
    case keep
    /// Delete with `git branch -d` when merged, keep otherwise.
    case ifMerged
    /// Delete with `git branch -D`; its unique commits need `confirmedLosingWork`.
    case force
}

/// What the user agreed to in the Delete dialog.
package struct RemovalChoice: Sendable, Hashable, Codable {
    package var confirmedLosingWork: Bool
    package var confirmedBusy: Bool
    package var deleteBranch: BranchChoice
    /// What to do with the branches of the agents' copies removed with it; other worktrees inside follow
    /// `ifMerged`.
    package var copyBranches: BranchChoice

    package init(
        confirmedLosingWork: Bool = false,
        confirmedBusy: Bool = false,
        deleteBranch: BranchChoice = .ifMerged,
        copyBranches: BranchChoice = .ifMerged
    ) {
        self.confirmedLosingWork = confirmedLosingWork
        self.confirmedBusy = confirmedBusy
        self.deleteBranch = deleteBranch
        self.copyBranches = copyBranches
    }
}

/// What removing a worktree and its nested copies would cost, for the confirmation dialog.
package struct RemovalSummary: Sendable, Hashable, Codable {
    /// One worktree of the removal.
    package struct Entry: Sendable, Hashable, Codable {
        package var worktree: URL
        package var kind: WorktreeKind
        package var isTarget: Bool
        package var branch: String?
        package var uncommittedFiles: Int
        package var uniqueCommits: Int
        /// Commits gone after the removal: the unique commits of a detached HEAD or of a force-deleted branch.
        package var lostCommits: Int
        /// Everything that holds the worktree, foreign locks included.
        package var busy: [BusyReason]
        /// The branch `git branch -D` would delete.
        package var forceDeletedBranch: String?
    }

    /// The worktrees in removal order, the target last.
    package var entries: [Entry]
    /// True when uncommitted files or commits would be lost.
    package var losesWork: Bool
    /// True when something holds a worktree.
    package var isBusy: Bool
}

/// One thing the executor does to remove a worktree.
package enum RemovalStep: Sendable, Hashable, Codable {
    /// Readies the project's teardown command for the target, after the worktrees nested in it are gone.
    ///
    /// It runs when the trashed folder is purged, so Undo finds everything it would clean up; a folder
    /// erased instead of trashed has it run right before.
    case teardown(URL)
    /// Clears the worktree's lock (`git worktree unlock`).
    case unlock(URL)
    /// Removes the worktree; `confirmed` are the uncommitted files the user agreed to lose with `force`.
    ///
    /// Any other uncommitted file found right before the removal stops it.
    case remove(URL, force: WorktreeRemovalForce, confirmed: Set<String> = [])
    /// Drops the entry of a worktree whose folder is already gone.
    case dropStaleEntry(URL)
    /// Deletes a branch: `-D` when `force`, `-d` otherwise.
    case deleteBranch(String, force: Bool)
    /// Keeps a branch that is not merged; the executor tells the user it stays.
    case keepBranch(String, uniqueCommits: Int)

    /// True when the executor reports a failure of this step and goes on.
    ///
    /// A failed unlock or removal stops the plan: removing a parent over a child that is
    /// still there would delete the child's folder unchecked.
    package var continuesOnFailure: Bool {
        switch self {
        case .teardown, .dropStaleEntry, .deleteBranch, .keepBranch:
            true
        case .unlock, .remove:
            false
        }
    }
}

/// Why a removal cannot be planned.
package enum WorktreeRemovalPlanError: Error, Hashable, Codable {
    /// The target is not among the worktrees.
    case unknownTarget(URL)
    /// The main checkout cannot be removed.
    case mainCheckout
    /// A worktree of the removal has no facts.
    case missingFacts(URL)
}

/// The removal of a worktree with every worktree nested in it.
package enum WorktreeRemovalPlan: Sendable, Hashable {
    /// Work would be lost or something is busy, and the choice does not confirm it.
    case needsConfirmation(RemovalSummary)
    /// Steps to run in order.
    case steps([RemovalStep])

    /// Plans the removal of a worktree.
    ///
    /// The removal takes the target, every worktree whose parent chain leads to it and every
    /// worktree inside a removed folder, deepest first. Nothing that loses work or goes
    /// through a busy worktree is planned without the matching confirmation, and a lock is
    /// cleared with `unlock`, never forced.
    ///
    /// - Parameters:
    ///   - target: The worktree the user deletes.
    ///   - worktrees: All classified worktrees of the repository.
    ///   - facts: Facts for every worktree of the removal, keyed by path.
    ///   - hasTeardown: True when the project has a teardown command.
    ///   - choice: What the user agreed to.
    /// - Returns: The steps, or what the user has to confirm first.
    /// - Throws: `WorktreeRemovalPlanError` when the target is unknown or the main checkout,
    ///   or facts are missing.
    package static func make(
        target: URL,
        worktrees: [ClassifiedWorktree],
        facts: [URL: RemovalFacts],
        hasTeardown: Bool,
        choice: RemovalChoice
    ) throws(WorktreeRemovalPlanError) -> WorktreeRemovalPlan {
        let targetPath = WorktreeClassifier.directoryPath(target)
        guard let targetWorktree = worktrees.first(where: { path($0) == targetPath }) else {
            throw .unknownTarget(target)
        }
        if case .main = targetWorktree.kind {
            throw .mainCheckout
        }
        var factsByPath: [String: RemovalFacts] = [:]
        for (url, fact) in facts {
            factsByPath[WorktreeClassifier.directoryPath(url)] = fact
        }
        var entries: [Planned] = []
        for worktree in removalOrder(targetPath: targetPath, worktrees: worktrees) {
            guard let fact = factsByPath[path(worktree)] else {
                throw .missingFacts(worktree.worktree.path)
            }
            entries.append(
                Planned(worktree: worktree, facts: fact, isTarget: path(worktree) == targetPath, choice: choice)
            )
        }
        let summary = RemovalSummary(
            entries: entries.map(\.summaryEntry),
            losesWork: entries.contains(where: \.losesWork),
            isBusy: entries.contains { $0.busy.contains(where: \.needsConfirmation) }
        )
        if (summary.losesWork && !choice.confirmedLosingWork) || (summary.isBusy && !choice.confirmedBusy) {
            return .needsConfirmation(summary)
        }
        var steps: [RemovalStep] = []
        for entry in entries {
            let url = entry.worktree.worktree.path
            // Teardown goes right before the target: a nested copy that fails to go stops the plan
            // and leaves the workspace whole, its database and services still there.
            if entry.isTarget, hasTeardown {
                steps.append(.teardown(targetWorktree.worktree.path))
            }
            if entry.worktree.lock != nil {
                steps.append(.unlock(url))
            }
            if entry.worktree.worktree.isPrunable {
                steps.append(.dropStaleEntry(url))
            } else {
                let dirty = entry.facts.uncommittedFiles > 0
                steps.append(.remove(url, force: dirty ? .dirty : .none, confirmed: entry.facts.uncommittedPaths))
            }
        }
        steps += entries.compactMap(\.branchStep)
        return .steps(steps)
    }

    /// Returns the workspaces made from `target` that stay when it goes, in the order given.
    ///
    /// A child workspace lives in its own folder and is not removed with its parent; it becomes a
    /// top-level workspace. One inside the target's folder goes with the folder and is not listed.
    ///
    /// - Parameters:
    ///   - target: The worktree the user deletes.
    ///   - worktrees: All classified worktrees of the repository.
    /// - Returns: The children whose marker names `target` as their parent.
    package static func keptChildren(of target: URL, in worktrees: [ClassifiedWorktree]) -> [ClassifiedWorktree] {
        let targetPath = WorktreeClassifier.directoryPath(target)
        return worktrees.filter { worktree in
            guard isWorkspace(worktree), let parent = worktree.marker?.parent else { return false }
            let own = path(worktree)
            return own != targetPath && !own.hasPrefix(targetPath)
                && WorktreeClassifier.directoryPath(URL(filePath: parent, directoryHint: .isDirectory)) == targetPath
        }
    }

    private static func isWorkspace(_ worktree: ClassifiedWorktree) -> Bool {
        worktree.kind == .workspace || worktree.kind == .inRepositoryWorkspace
    }

    /// Returns the worktrees of the removal, children before their parents, the target last.
    private static func removalOrder(targetPath: String, worktrees: [ClassifiedWorktree]) -> [ClassifiedWorktree] {
        let candidates = worktrees.filter { worktree in
            if case .main = worktree.kind {
                return false
            }
            return !worktree.worktree.isBare
        }
        var members = Set([targetPath])
        // The parent chain can run through a member found later, so grow the set until it stops.
        var grew = true
        while grew {
            grew = false
            for worktree in candidates where !members.contains(path(worktree)) {
                // A child workspace outlives its parent: it has its own branch, task and agent.
                let parentInSet =
                    !isWorkspace(worktree)
                    && (worktree.parent.map { members.contains(WorktreeClassifier.directoryPath($0)) } ?? false)
                // An external worktree inside a removed folder has no parent but goes with the folder.
                let insideMember = members.contains { path(worktree).hasPrefix($0) }
                if parentInSet || insideMember {
                    members.insert(path(worktree))
                    grew = true
                }
            }
        }
        let chosen = candidates.filter { members.contains(path($0)) }
        var depths: [String: Int] = [:]
        for worktree in chosen {
            depths[path(worktree)] = depth(of: worktree, targetPath: targetPath, members: chosen)
        }
        return chosen.sorted { lhs, rhs in
            let left = depths[path(lhs)] ?? 0
            let right = depths[path(rhs)] ?? 0
            return left != right ? left > right : path(lhs) < path(rhs)
        }
    }

    /// Returns how many steps a member is below the target, along the parent or the containing folder.
    private static func depth(of worktree: ClassifiedWorktree, targetPath: String, members: [ClassifiedWorktree]) -> Int
    {
        var current = worktree
        var visited: Set<String> = []
        var depth = 0
        while path(current) != targetPath, visited.insert(path(current)).inserted {
            let currentPath = path(current)
            let byParent = current.parent.flatMap { parent in
                members.first { path($0) == WorktreeClassifier.directoryPath(parent) }
            }
            let byFolder =
                members
                .filter { path($0) != currentPath && currentPath.hasPrefix(path($0)) }
                .max { path($0).count < path($1).count }
            guard let next = byParent ?? byFolder else {
                break
            }
            current = next
            depth += 1
        }
        return depth
    }

    private static func path(_ worktree: ClassifiedWorktree) -> String {
        WorktreeClassifier.directoryPath(worktree.worktree.path)
    }
}

/// One worktree of the removal with what it costs.
private struct Planned {
    let worktree: ClassifiedWorktree
    let facts: RemovalFacts
    let isTarget: Bool
    let choice: RemovalChoice

    /// The facts' busy reasons plus the ones the lock implies when the caller left them out.
    var busy: [BusyReason] {
        var reasons = facts.busy
        switch worktree.lock {
        case .agentLock(let lock):
            if !reasons.contains(where: { if case .agentLock = $0 { true } else { false } }) {
                // Without word on the process, the lock may still be held.
                reasons.append(.agentLock(agent: lock.agent, alive: true))
            }
        case .other(let reason):
            if !reasons.contains(where: { if case .foreignLock = $0 { true } else { false } }) {
                reasons.append(.foreignLock(reason: reason))
            }
        case .drakkar, nil:
            break
        }
        return reasons
    }

    var branch: String? {
        worktree.worktree.isDetached ? nil : worktree.worktree.branch
    }

    /// What happens to the branch: the choice for the target, for an agent's copy or `ifMerged`.
    var branchChoice: BranchChoice {
        if isTarget { return choice.deleteBranch }
        if case .agent = worktree.kind { return choice.copyBranches }
        return .ifMerged
    }

    var forceDeletedBranch: String? {
        branchChoice == .force ? branch : nil
    }

    var lostCommits: Int {
        branch == nil || forceDeletedBranch != nil ? facts.uniqueCommits : 0
    }

    var losesWork: Bool {
        facts.uncommittedFiles > 0 || lostCommits > 0
    }

    var summaryEntry: RemovalSummary.Entry {
        RemovalSummary.Entry(
            worktree: worktree.worktree.path,
            kind: worktree.kind,
            isTarget: isTarget,
            branch: branch,
            uncommittedFiles: facts.uncommittedFiles,
            uniqueCommits: facts.uniqueCommits,
            lostCommits: lostCommits,
            busy: busy,
            forceDeletedBranch: forceDeletedBranch
        )
    }

    /// What happens to the branch once the worktree is gone.
    var branchStep: RemovalStep? {
        guard let branch else {
            return nil
        }
        switch branchChoice {
        case .keep:
            return nil
        case .force:
            return .deleteBranch(branch, force: true)
        case .ifMerged:
            return facts.mergedIntoBase
                ? .deleteBranch(branch, force: false)
                : .keepBranch(branch, uniqueCommits: facts.uniqueCommits)
        }
    }
}

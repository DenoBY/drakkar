#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Delete read about the worktrees it removes; it is read again before anything goes.
package struct RemovalSnapshot: Sendable, Hashable, Codable {
    /// Every worktree of the repository as git listed it.
    package var worktrees: [ClassifiedWorktree]
    /// The worktree the user deletes, as git spells its path.
    package var target: URL
    /// The target and every worktree removed with it, deepest first, the target last.
    package var members: [RemovedWorktree]
    /// The project's teardown command when the target is a workspace.
    package var teardown: String?
    /// True when the target sits at the tip a squash merge, or a merge into its parent workspace or a base
    /// the main checkout is not on, took, with nothing outside it, while the main checkout's branch lacks its
    /// commits (`branch -d` would refuse it).
    ///
    /// Its branch may then go with `branch -D` where Settings say "when merged". Only the target is
    /// verified so.
    package var squashedAtTip = false
    /// Commits the target's `-D` loses.
    ///
    /// Those of its branch and of the branches of the agents' copies inside, which go with it, on no other
    /// branch and not on origin; counted at once, as a copy's branch holds the target's commits it was made
    /// from.
    package var lostWithBranch = 0

    package init(
        worktrees: [ClassifiedWorktree],
        target: URL,
        members: [RemovedWorktree],
        teardown: String?,
        squashedAtTip: Bool = false,
        lostWithBranch: Int = 0
    ) {
        self.worktrees = worktrees
        self.target = target
        self.members = members
        self.teardown = teardown
        self.squashedAtTip = squashedAtTip
        self.lostWithBranch = lostWithBranch
    }

    package var hasTeardown: Bool { teardown != nil }

    /// The processes agents of this Drakkar left running in the worktrees, which the removal stops first.
    package var leftBehind: [(pid: Int32, name: String)] {
        members.flatMap(\.busy).compactMap { reason in
            guard case .leftBehind(let pid, let name) = reason else { return nil }
            return (pid, name)
        }
    }

    /// The tip of each branch of the worktrees removed, as read.
    package var branchTips: [String: String] {
        Dictionary(
            members.compactMap { member in member.branch.flatMap { branch in member.head.map { (branch, $0) } } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// The target as the removal reads it.
    package var targetMember: RemovedWorktree? {
        members.first { isTarget($0) }
    }

    /// True when `member` is the worktree the user or the agent deletes.
    package func isTarget(_ member: RemovedWorktree) -> Bool {
        PathKey.normalized(member.path) == PathKey.normalized(target)
    }

    /// `choice` as this removal applies it: "when merged" becomes `-D` at a verified squashed tip,
    /// since `git branch -d` refuses a squashed branch; the user's `-D` of the target takes the branches
    /// of the agents' copies inside with it, which nothing shows once their folders are gone.
    package func effective(_ choice: RemovalChoice) -> RemovalChoice {
        var applied = choice
        if choice.deleteBranch == .force { applied.copyBranches = .force }
        if forcesVerifiedTip(choice) { applied.deleteBranch = .force }
        return applied
    }

    /// True when `choice` deletes the target's branch with `-D` only because its tip was verified merged,
    /// not because the user agreed to lose its commits.
    package func forcesVerifiedTip(_ choice: RemovalChoice) -> Bool {
        squashedAtTip && choice.deleteBranch == .ifMerged
    }

    /// Plans the removal with `choice`.
    package func plan(_ choice: RemovalChoice) -> Result<WorktreeRemovalPlan, WorktreeRemovalPlanError> {
        let choice = effective(choice)
        var facts: [URL: RemovalFacts] = [:]
        for member in members {
            facts[member.path] = RemovalFacts(
                uncommittedFiles: member.uncommitted.count,
                uncommittedPaths: Set(member.uncommitted),
                uniqueCommits: member.uniqueCommits,
                busy: member.busy,
                mergedIntoBase: member.mergedIntoBase
            )
        }
        do {
            return .success(
                try WorktreeRemovalPlan.make(
                    target: target,
                    worktrees: worktrees,
                    facts: facts,
                    hasTeardown: hasTeardown,
                    choice: choice
                )
            )
        } catch {
            return .failure(error)
        }
    }

    /// Returns `choice` agreeing to lose the target's own uncommitted files when nothing else is lost: the Merge dialog
    /// and the first Delete dialog list those files and nothing else.
    ///
    /// The target's commits count as lost only when the user's `-D` takes them; a `-D` of a tip verified merged does
    /// not lose them.
    package func confirmingOwnWork(_ choice: RemovalChoice) -> RemovalChoice {
        guard case .needsConfirmation(let summary) = outcome(choice) else { return choice }
        let verifiedMerged = forcesVerifiedTip(choice)
        var confirmed = choice
        confirmed.confirmedLosingWork = summary.entries.allSatisfy { entry in
            entry.lostCommits == 0 && (entry.isTarget || entry.uncommittedFiles == 0)
                || entry.isTarget && verifiedMerged
        }
        return confirmed
    }

    /// Why a Delete the user confirmed stops: `files` turned up uncommitted since the dialog read the workspace.
    package static func newUncommitted(_ files: [String]) -> String {
        "New uncommitted files: " + files.joined(separator: ", ")
    }

    /// What changed in a workspace since a dialog or an agent's Delete read it, `nil` when nothing did.
    ///
    /// - Parameters:
    ///   - tip: The branch tip read then, `nil` to skip the check.
    ///   - uncommitted: Uncommitted paths read then.
    ///   - nowUncommitted: Uncommitted paths now, untracked ones included.
    ///   - nowHead: The branch tip now.
    ///   - nowCommits: Commits of the branch not in `target` now.
    ///   - unmerged: Commits allowed to be missing from the target.
    ///   - target: The branch the workspace goes into.
    /// - Returns: One sentence on what changed.
    package static func change(  // swiftlint:disable:this function_parameter_count
        tip: String?,
        uncommitted: [String],
        nowUncommitted: [String],
        nowHead: String?,
        nowCommits: Int,
        unmerged: Int,
        target: String
    ) -> String? {
        let added = Set(nowUncommitted).subtracting(uncommitted)
        if !added.isEmpty {
            return newUncommitted(added.sorted())
        }
        if let tip, nowHead != tip {
            return "The branch got new commits."
        }
        if nowCommits > unmerged {
            return plural(nowCommits, "commit is", "commits are") + " not in \(target)."
        }
        return nil
    }

    /// The title of the notice when a Delete an agent asked for keeps the workspace `name`: after its merge, or a
    /// Delete by itself.
    package static func keptTitle(_ name: String, merged: Bool) -> String {
        merged ? "Merged; \(name) kept" : "\(name) not deleted"
    }

    /// Why a Delete stopped when the workspace changed under it without a reason of its own, such as going from the
    /// list.
    package static let changedMeanwhile = "It changed while the Delete started. Try again."

    /// Why a Delete deferred to the end of its agent's turn does not run: the turn ended otherwise.
    package static func turnEndedUnfinished(agent: AgentKind) -> String {
        "Its \(agent.displayName)'s turn ended without finishing. Delete it from Review."
    }

    /// Returns what the removal needs before it can run with `choice`.
    package func outcome(_ choice: RemovalChoice) -> DeleteOutcome {
        switch plan(choice) {
        case .success(.steps): .ready
        case .success(.needsConfirmation(let summary)): .needsConfirmation(summary)
        case .failure(let error): .blocked(Self.reason(error))
        }
    }

    /// Returns the paths of the worktrees a removal of `target` takes, deepest first, the target last.
    ///
    /// The plan decides which worktrees go with the target; it is asked with stand-in facts until it
    /// stops naming worktrees it has none for.
    package static func members(of target: URL, in worktrees: [ClassifiedWorktree]) throws(WorktreeRemovalPlanError)
        -> [URL]
    {
        let everything = RemovalChoice(confirmedLosingWork: true, confirmedBusy: true, deleteBranch: .keep)
        var facts: [URL: RemovalFacts] = [:]
        for _ in 0...worktrees.count {
            do throws(WorktreeRemovalPlanError) {
                let plan = try WorktreeRemovalPlan.make(
                    target: target,
                    worktrees: worktrees,
                    facts: facts,
                    hasTeardown: false,
                    choice: everything
                )
                guard case .steps(let steps) = plan else { return [] }
                return steps.compactMap { step in
                    switch step {
                    case .remove(let url, _, _), .dropStaleEntry(let url): url
                    case .teardown, .unlock, .deleteBranch, .keepBranch: nil
                    }
                }
            } catch .missingFacts(let url) {
                facts[url] = RemovalFacts()
            }
        }
        throw .missingFacts(target)
    }

    /// Returns what got riskier since `old` was shown with `choice`, `nil` when nothing did.
    ///
    /// New uncommitted files, new commits that would go, a worktree that is busy now: each is work the
    /// user has not agreed to lose.
    package func change(since old: RemovalSnapshot, choice: RemovalChoice) -> String? {
        let before = Dictionary(
            old.members.map { (PathKey.normalized($0.path), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for member in members {
            let previous = before[PathKey.normalized(member.path)]
            let added = Set(member.uncommitted).subtracting(previous?.uncommitted ?? [])
            if !added.isEmpty {
                return "New uncommitted files in \(member.name): " + added.sorted().joined(separator: ", ")
            }
            let losesCommits = member.branch == nil || forcesBranch(of: member, effective(choice))
            if losesCommits, member.uniqueCommits > 0,
                member.head != previous?.head || member.uniqueCommits > previous?.uniqueCommits ?? 0
            {
                return "\(member.name) got new commits."
            }
            let busyBefore = previous?.busy ?? []
            if member.busy.contains(where: { reason in
                reason.needsConfirmation && !busyBefore.contains { Self.sameHolder($0, reason) }
            }) {
                return "\(member.name) is in use now."
            }
        }
        return nil
    }

    /// True when `choice`, as applied, deletes the branch of `member` with `-D`.
    private func forcesBranch(of member: RemovedWorktree, _ choice: RemovalChoice) -> Bool {
        if isTarget(member) { return choice.deleteBranch == .force }
        if case .agent = member.kind { return choice.copyBranches == .force }
        return false
    }

    /// True when both reasons are the same holder: a process by its pid, since the name read from its
    /// arguments may change between two reads.
    private static func sameHolder(_ one: BusyReason, _ other: BusyReason) -> Bool {
        if case .process(let pid, _) = one, case .process(let otherPID, _) = other { return pid == otherPID }
        return one == other
    }

    /// Why a removal that cannot be planned does not run, for a notice.
    package static func reason(_ error: WorktreeRemovalPlanError) -> String {
        switch error {
        case .unknownTarget: "git no longer lists the worktree."
        case .mainCheckout: "The main checkout cannot be deleted."
        case .missingFacts: "A worktree inside it could not be read."
        }
    }

    /// Returns why a removal planned with `choice` cannot run where no dialog asks the user: for each
    /// worktree in the way what holds it or the work it would lose, or why it cannot be planned.
    package static func refusal(
        of plan: Result<WorktreeRemovalPlan, WorktreeRemovalPlanError>,
        choice: RemovalChoice
    ) -> String {
        switch plan {
        case .success(.steps): somethingToConfirm
        case .success(.needsConfirmation(let summary)):
            refusal(summary, choice: choice) + " Delete it from Review to confirm."
        case .failure(let error): reason(error)
        }
    }

    private static let somethingToConfirm = "Something in it needs confirming."

    /// The worktrees in the way, the target's own work left out: the caller agreed to lose it
    /// (``DeleteFacts/confirmingOwnWork(_:)``).
    private static func refusal(_ summary: RemovalSummary, choice: RemovalChoice) -> String {
        var sentences: [String] = []
        for entry in summary.entries {
            let name = entry.worktree.lastPathComponent
            if !choice.confirmedBusy, let busy = entry.busy.first(where: \.needsConfirmation) {
                sentences.append(inUse(name, by: busy))
                continue
            }
            guard !choice.confirmedLosingWork, !entry.isTarget else { continue }
            var work: [String] = []
            if entry.uncommittedFiles > 0 {
                work.append(plural(entry.uncommittedFiles, "uncommitted file", "uncommitted files"))
            }
            if entry.lostCommits > 0 {
                work.append(plural(entry.lostCommits, "commit", "commits") + " on no other branch")
            }
            if !work.isEmpty { sentences.append("\(name) has " + work.joined(separator: " and ") + ".") }
        }
        return sentences.isEmpty ? somethingToConfirm : sentences.joined(separator: " ")
    }

    private static func inUse(_ name: String, by reason: BusyReason) -> String {
        switch reason {
        case .process(let pid, let program):
            "\(program.isEmpty ? "A program" : program) (pid \(pid)) runs in \(name)."
        case .drakkarTab: "\(name) is open in a tab."
        case .agentLock: "An agent is working in \(name)."
        case .foreignLock(let why): "\(name) is locked: \(why.hasSuffix(".") ? String(why.dropLast()) : why)."
        case .setup(_, isFull: true): "Full setup runs in \(name)."
        case .setup(let command, isFull: false):
            command.isEmpty ? "Setup runs in \(name)." : "Setup \(command) runs in \(name)."
        case .leftBehind(let pid, let program): "\(program) (pid \(pid)) runs in \(name)."
        case .unchecked: "Not connected — couldn't check what runs in \(name)."
        }
    }
}

/// Why Delete could not read what it removes.
package enum RemovalReadError: Error, Sendable, Hashable, Codable {
    case notListed
    /// Its machine could not be asked what runs in a worktree the removal takes.
    case unchecked
    case plan(WorktreeRemovalPlanError)
}

extension RemovalReadError: UserFacingError {
    package var sentence: String {
        switch self {
        case .notListed: "git no longer lists it. Forget it from the sidebar instead."
        case .unchecked: "Not connected — couldn't check what runs in it."
        case .plan(let reason): RemovalSnapshot.reason(reason)
        }
    }
}

/// One worktree a Delete removes, with what removing it costs.
package struct RemovedWorktree: Sendable, Hashable, Codable {
    package var path: URL
    package var kind: WorktreeKind
    package var branch: String?
    /// The lock git keeps on it; Delete clears it with `git worktree unlock`.
    package var lock: WorktreeLock?
    /// True when its folder is already gone: only git's entry is dropped.
    package var isMissing: Bool
    /// What keeps it busy; the workspace's own tabs are left out, they close with it.
    package var busy: [BusyReason]
    /// Uncommitted files, untracked ones included, nested worktrees left out.
    package var uncommitted: [String]
    /// Commits on no other branch and not on origin; for a detached HEAD, the commits not in the main branch.
    package var uniqueCommits: Int
    /// True when its branch is in the main branch, so `git branch -d` deletes it.
    package var mergedIntoBase: Bool
    /// Tip of its branch, or its HEAD when detached.
    package var head: String?

    /// Folder name, such as `agent-7c02`.
    package var name: String { path.lastPathComponent }
    /// True when something other than an agent's dead lock holds it.
    package var isBusy: Bool { busy.contains(where: \.needsConfirmation) }

    package init(
        path: URL,
        kind: WorktreeKind,
        branch: String?,
        lock: WorktreeLock?,
        isMissing: Bool,
        busy: [BusyReason],
        uncommitted: [String],
        uniqueCommits: Int,
        mergedIntoBase: Bool,
        head: String?
    ) {
        self.path = path
        self.kind = kind
        self.branch = branch
        self.lock = lock
        self.isMissing = isMissing
        self.busy = busy
        self.uncommitted = uncommitted
        self.uniqueCommits = uniqueCommits
        self.mergedIntoBase = mergedIntoBase
        self.head = head
    }
}

/// What a Delete needs before it runs.
package enum DeleteOutcome: Sendable, Hashable, Codable {
    /// Nothing is lost and nothing is busy: Delete runs as is.
    case ready
    /// Work would be lost or a worktree is busy; the summary lists each and the user confirms.
    case needsConfirmation(RemovalSummary)
    /// The removal cannot be planned; the text says why.
    case blocked(String)
}

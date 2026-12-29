/// The ticks of every Delete dialog and what Delete does with them: nothing that loses work goes without a tick,
/// and a branch `git branch -d` would keep goes only with its own.
package struct DeleteConsent {
    package enum Tick: Sendable, Hashable {
        case work
        case branch
    }

    package struct BranchTick: Sendable, Hashable {
        package enum Scope: Sendable, Hashable {
            case worktree(copyBranches: Int)
            case everyProject
        }

        package var scope: Scope
        /// The worktree's, or the first unmerged project's.
        package var branch: String
        /// Those on no other branch and not on origin.
        package var commits: Int

        package init(scope: Scope, branch: String, commits: Int) {
            self.scope = scope
            self.branch = branch
            self.commits = commits
        }
    }

    package private(set) var losesWork = false
    package private(set) var losesBranch = false
    package let summary: RemovalSummary?
    package let blocked: String?
    package let branchTick: BranchTick?
    /// Agent-file edits, which git does not see, and edits in the editor not on disk: the summary lists neither.
    private let losesUnlistedWork: Bool
    private let defaultChoice: RemovalChoice
    private let outcome: (RemovalChoice) -> DeleteOutcome

    package init(
        defaultChoice: RemovalChoice,
        losesUnlistedWork: Bool,
        branchTick: BranchTick?,
        outcome: @escaping (RemovalChoice) -> DeleteOutcome
    ) {
        self.defaultChoice = defaultChoice
        self.losesUnlistedWork = losesUnlistedWork
        self.branchTick = branchTick
        self.outcome = outcome
        switch outcome(defaultChoice) {
        case .ready:
            summary = nil
            blocked = nil
        case .needsConfirmation(let found):
            summary = found
            blocked = nil
        case .blocked(let reason):
            summary = nil
            blocked = reason
        }
    }

    package init(of snapshot: RemovalSnapshot, defaultChoice: RemovalChoice, losesUnlistedWork: Bool) {
        let copyBranches = snapshot.members.filter { member in
            guard !snapshot.isTarget(member), case .agent = member.kind else { return false }
            return member.branch != nil
        }.count
        let removed = snapshot.targetMember
        let isMerged = removed?.mergedIntoBase == true || snapshot.squashedAtTip
        self.init(
            defaultChoice: defaultChoice,
            losesUnlistedWork: losesUnlistedWork,
            branchTick: isMerged
                ? nil
                : removed?.branch.map {
                    BranchTick(
                        scope: .worktree(copyBranches: copyBranches),
                        branch: $0,
                        commits: snapshot.lostWithBranch
                    )
                },
            outcome: snapshot.outcome
        )
    }

    package init(of read: GroupRemovalRead, defaultChoice: RemovalChoice) {
        let unmerged = read.removals.lazy.compactMap(\.snapshot.targetMember).first {
            $0.branch != nil && !$0.mergedIntoBase
        }
        self.init(
            defaultChoice: defaultChoice,
            losesUnlistedWork: false,
            branchTick: unmerged?.branch.map {
                BranchTick(
                    scope: .everyProject,
                    branch: $0,
                    commits: read.removals.reduce(0) { $0 + $1.snapshot.lostWithBranch }
                )
            },
            outcome: read.outcome
        )
    }

    /// The uncommitted files and commits on no branch the user must agree to lose, in removal order.
    package var lostEntries: [RemovalSummary.Entry] {
        summary?.entries.filter { $0.uncommittedFiles > 0 || $0.lostCommits > 0 } ?? []
    }

    package var needsWorkTick: Bool {
        !lostEntries.isEmpty || losesUnlistedWork
    }

    package var choice: RemovalChoice {
        var choice = defaultChoice
        if losesBranch { choice.deleteBranch = .force }
        // The dialog's busy line asks, and its button says Delete anyway.
        choice.confirmedBusy = true
        // The commits of the branch are agreed to with its own tick, the rest with the work tick.
        choice.confirmedLosingWork = !needsWorkTick || losesWork
        return choice
    }

    package var canDelete: Bool {
        guard blocked == nil, !needsWorkTick || losesWork else { return false }
        return outcome(choice) == .ready
    }

    package mutating func set(_ tick: Tick, to isOn: Bool) {
        switch tick {
        case .work: losesWork = isOn
        case .branch: losesBranch = isOn && branchTick != nil
        }
    }
}

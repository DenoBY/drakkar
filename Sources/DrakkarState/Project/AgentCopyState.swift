import DrakkarCore
import Foundation

/// The agent-file edits a copy has not carried to its base, as the last read found them: git holds none
/// of them, so only the copy does.
nonisolated package enum AgentFileEdits: Sendable, Hashable {
    /// The edited files by path, the shallow first; empty when there are none or the copy's agent files
    /// are not synced.
    case files([String])
    /// The files or their snapshot could not be read: edits may be there.
    case unreadable

    package static let none = Self.files([])

    /// True when they keep the copy: edits, or files that could not be read and may hold some.
    package var keepsCopy: Bool { self != .none }

    /// How many files were edited; `nil` when they could not be read.
    package var count: Int? {
        if case .files(let paths) = self { paths.count } else { nil }
    }
}

/// What an agent's copy holds that its parent does not.
nonisolated package struct CopyWork: Sendable, Hashable {
    /// Files with uncommitted changes; `nil` until read.
    package var uncommitted: Int?
    /// Commits no other branch has; `nil` until read or for a detached copy.
    package var uniqueCommits: Int?
    /// Commits the parent's branch lacks, even when another branch holds them; `nil` until read.
    package var commitsAhead: Int?
    /// True when the parent's branch has the changes of those commits anyway: they were squashed or
    /// cherry-picked into it, and merging the copy would change no file.
    package var changesInParent: Bool
    /// Agent files changed since they last agreed with the parent's and not carried there.
    package var agentFileEdits: AgentFileEdits
    /// Lines added and removed against the parent's branch, uncommitted ones included.
    package var additions: Int
    package var deletions: Int

    package init(
        uncommitted: Int? = nil,
        uniqueCommits: Int? = nil,
        commitsAhead: Int? = nil,
        changesInParent: Bool = false,
        agentFileEdits: AgentFileEdits = .none,
        additions: Int = 0,
        deletions: Int = 0
    ) {
        self.uncommitted = uncommitted
        self.uniqueCommits = uniqueCommits
        self.commitsAhead = commitsAhead
        self.changesInParent = changesInParent
        self.agentFileEdits = agentFileEdits
        self.additions = additions
        self.deletions = deletions
    }

    /// True when the copy holds something its parent lacks: Clean up keeps it.
    ///
    /// With its changes in the parent, only uncommitted files and agent-file edits count: its commits and
    /// lines are there.
    package var exists: Bool {
        if changesInParent { return (uncommitted ?? 0) > 0 || agentFileEdits.keepsCopy }
        return (uncommitted ?? 0) > 0 || agentFileEdits.keepsCopy || (uniqueCommits ?? 0) > 0
            || (commitsAhead ?? 0) > 0 || additions > 0 || deletions > 0
    }

    /// True when agent-file edits not carried are all the copy holds: no code keeps it, so its row names
    /// them in place of `unmerged` (`Main.dc.html`, "Worktrees").
    ///
    /// Files that could not be read name nothing: the row keeps `unmerged`.
    package var holdsOnlyAgentFiles: Bool {
        var code = self
        code.agentFileEdits = .none
        return (agentFileEdits.count ?? 0) > 0 && !code.exists
    }
}

/// The state of an agent's copy in the sidebar row `⑂ N agent worktrees` (board Main, block
/// "Worktree: копии агентов, пропавшие папки, External, связанные воркспейсы").
nonisolated package enum AgentCopyState: Sendable, Hashable {
    /// A process works inside, a Drakkar tab is open there, or Claude holds a live lock on it.
    case working
    /// Claude's lock names a process that is gone and work is left: the agent stopped half-way.
    case abandoned
    /// Work the parent does not have, left by an agent that finished, or not checked for activity yet.
    case unmerged(additions: Int, deletions: Int)
    /// Work is left and nobody is inside; the owner keeps no lock that would tell whether it comes back.
    case noAgentRunning
    /// Nothing to lose, though commits are missing from the parent's history: their changes are in
    /// it, after a squash or a cherry-pick.
    case merged
    /// Nothing to lose.
    case clean

    /// Derives the state from what keeps the copy busy and the work it holds.
    ///
    /// Abandoned only where it is known for sure: a Claude lock whose process is gone. A Claude copy
    /// without a lock was released by its agent, so its work waits to be merged. Other agents keep no
    /// lock, so an idle copy of theirs says only that no agent runs there.
    ///
    /// - Parameters:
    ///   - owner: The agent that made the copy.
    ///   - busy: What keeps it busy, Drakkar's tabs included; `nil` while not checked.
    ///   - work: What it holds that its parent does not.
    package init(owner: AgentWorktreeOwner, busy: [BusyReason]?, work: CopyWork) {
        let reasons = busy ?? []
        let isWorking = reasons.contains { reason in
            switch reason {
            case .process, .drakkarTab, .claudeLock(alive: true): true
            case .claudeLock(alive: false), .foreignLock: false
            }
        }
        if isWorking {
            self = .working
        } else if !work.exists {
            self = work.changesInParent ? .merged : .clean
        } else if reasons.contains(.claudeLock(alive: false)) {
            self = .abandoned
        } else if busy == nil || owner.agent == AgentWorktreeConventions.claude.id {
            self = .unmerged(additions: work.additions, deletions: work.deletions)
        } else {
            self = .noAgentRunning
        }
    }

    /// The state a closed `⑂ N agent worktrees` row shows: working first, then abandoned, then unmerged.
    ///
    /// - Parameter states: The states of the copies under one row.
    /// - Returns: The most important state, `nil` without copies.
    package static func rollup(_ states: [AgentCopyState]) -> AgentCopyState? {
        states.max { $0.rank < $1.rank }
    }

    private var rank: Int {
        switch self {
        case .working: 4
        case .abandoned: 3
        case .unmerged: 2
        case .noAgentRunning: 1
        case .merged, .clean: 0
        }
    }
}

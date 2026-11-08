import DrakkarModel
import Foundation

/// One project of a workspace of several repositories as its Merge, Push or pull request sees it.
package struct GroupFinishProject {
    package var place: CopyProject
    /// The project's worktree in the workspace, as the store that reads its repository lists it.
    package var worktree: WorkspaceModel
    /// The store that reads the project's repository: the folder's own for the root, else its member.
    package var store: ProjectStore
    /// The branch checked out in the worktree.
    package var branch: String
    /// Where the project's Merge goes: its main checkout's branch, or the parent workspace's worktree of the
    /// project for a child.
    package var into: MergeTarget
    /// Commits of the branch not in ``into``, newest first.
    package var commits: [Commit]
    /// Tip of the branch when it was read; Merge takes this commit, not one made since.
    package var tip: String?
    /// Uncommitted files of the target's folder: set aside during the merge into a main checkout, a refusal
    /// for a parent workspace.
    package var uncommittedInTarget: Int

    /// The project's name: `web`.
    package var name: String { place.name }
}

/// What the Merge dialog of a workspace of several repositories shows: each project with commits and where
/// it goes; projects without commits stay out.
package struct GroupMergeFacts {
    /// The workspace's row in the folder's project.
    package var workspace: WorkspaceModel
    /// The branch every project of the workspace is on.
    package var branch: String
    /// The projects that merge, in the workspace's order.
    package var projects: [GroupFinishProject]
    /// The projects without commits of their own, which the merge leaves out: `docs`.
    package var leftOut: [String]
    /// Why Merge does not run, naming the project; `nil` when it can.
    package var refusal: String?
    /// Unsent review notes of the workspace.
    package var unsentNotes: Int
    /// What the branch did, the subject of every merge commit an agent asked for; `nil` keeps each
    /// project's default.
    package var title: String?
    /// A merge commit or a squash in every project; a rebase is never offered, as a rebased branch cannot be
    /// put back should a later project fail.
    package var way = MergeWay.mergeCommit
}

/// What Create pull requests of a workspace of several repositories shows: each project with commits, its
/// repository and the branch its pull request goes into.
package struct GroupPullRequestFacts {
    package var workspace: WorkspaceModel
    /// The branch every project is on, which is also its name on origin.
    package var branch: String
    package var projects: [GroupFinishProject]
    /// `github.com/owner/repo` of each project's origin, by project name; missing when unknown.
    package var repositories: [String: String]
    package var leftOut: [String]
    package var title: String
    package var body: String
    /// The name offered for a `ws-N` branch no project pushed yet, which every project's branch takes before
    /// the push; `nil` once it has a name.
    package var proposal: BranchProposal?
}

/// How one project of a workspace of several repositories came out of a Merge, Push or pull request.
package nonisolated struct GroupProjectEnd: Sendable, Hashable {
    package enum State: Sendable, Hashable {
        /// Merged into its target with this many commits.
        case merged(commits: Int)
        /// Merged, then moved back to where its target was, as a later project failed.
        case putBack
        /// Merged and left so although a later project failed: why it was not put back.
        case kept(String)
        /// Its merge would conflict on these files; nothing of it went in.
        case conflicted([ConflictFile], withUncommittedChanges: Bool)
        /// Its merge, push or pull request failed: git's or gh's reason.
        case failed(String)
        /// Nothing was tried: an earlier project stopped the merge.
        case notReached
        /// Pushed to origin as this branch.
        case pushed(remoteBranch: String)
        /// Its pull request is open.
        case pullRequest(number: Int, url: URL)
    }

    /// The project's name: `web`.
    package var project: String
    /// The branch it merges or its pull request goes into: `main`.
    package var target: String
    package var state: State
    /// The stash commit the target's uncommitted changes stay in when they could not come back.
    package var stash: String?
    /// The commit a merge made the target, once the project went in.
    package var commit: String?

    package init(project: String, target: String, state: State, stash: String? = nil) {
        self.project = project
        self.target = target
        self.state = state
        self.stash = stash
    }

    /// True when the project is as the action wanted: merged, pushed or with its pull request.
    package var succeeded: Bool {
        switch state {
        case .merged, .pushed, .pullRequest: true
        default: false
        }
    }
}

/// What Retry of a notice about a workspace of several repositories does again.
package nonisolated enum GroupRetry: Sendable, Hashable {
    /// Opens the Merge dialog again.
    case merge
    /// Pushes the projects with these prefixes again.
    case push(prefixes: [String])
    /// Opens the pull requests of the projects with these prefixes again, as the dialog asked.
    case pullRequests(prefixes: [String], title: String, body: String)
}

/// The notice after a Merge, Push or pull requests of a workspace of several repositories: a line per
/// project, and Retry for the ones that failed.
package nonisolated struct GroupFinishReport: Sendable, Hashable {
    package var title: String
    /// The workspace's folder.
    package var workspace: URL
    package var projects: [GroupProjectEnd]
    /// `nil` when nothing is left to do again.
    package var retry: GroupRetry?
    /// Why nothing was tried, naming the project; `nil` once git ran.
    package var reason: String?
    /// The workspace went after its merge.
    package var deleted = false
    /// Why the workspace stayed although Delete was asked for.
    package var kept: String?
    /// Brings back the workspace the merge deleted into the trash.
    package var undo: DeleteUndo?

    /// True when every project went as asked.
    package var succeeded: Bool { projects.allSatisfy(\.succeeded) }
}

/// What a Merge of a workspace of several repositories did, for the notices and an agent's answer.
package nonisolated struct GroupMergeResult: Sendable, Hashable {
    /// The workspace's name.
    package var workspace: String
    /// The projects that had commits, each with how it ended.
    package var projects: [GroupProjectEnd] = []
    /// Projects without commits, left out.
    package var leftOut: [String] = []
    /// Why nothing was tried, `nil` once git ran.
    package var refusal: String?
    /// The workspace went after the merge.
    package var deleted = false
    /// Why the workspace stayed although Delete was asked for.
    package var kept: String?
    /// True when the workspace is the caller's own and goes once the caller's turn ends.
    package var deletesAfterTurn = false
    /// True when Drakkar removes the merged workspace by itself: an agent asked for it and no Delete was.
    package var deletesByItself = false

    /// True when every project went in.
    package var isMerged: Bool {
        refusal == nil && !projects.isEmpty && projects.allSatisfy(\.succeeded)
    }

    /// The project whose conflict stopped the merge, its state ``GroupProjectEnd/State/conflicted(_:withUncommittedChanges:)``.
    package var conflicted: GroupProjectEnd? {
        projects.first { end in
            if case .conflicted = end.state { return true }
            return false
        }
    }
}

extension GroupMergeResult {
    /// The answer to the agent that asked for the merge: what happened, a line per project.
    package var answer: String {
        var lines: [String]
        if let refusal, projects.isEmpty {
            lines = ["Not merged: \(refusal)" + (refusal.hasSuffix(".") ? "" : ".")]
        } else if isMerged {
            lines = ["Merged \(workspace), every project:"]
        } else if conflicted != nil {
            lines = ["Not merged: a project of \(workspace) can't merge cleanly; every project is as it was:"]
        } else {
            lines = ["Not merged: \(workspace) stopped; projects merged before were put back where they could be:"]
        }
        lines += projects.map { "- " + $0.line }
        if !leftOut.isEmpty {
            lines.append("No commits, left out: " + leftOut.joined(separator: ", ") + ".")
        }
        if deleted {
            lines.append("Deleted \(workspace) with its branches.")
        } else if deletesAfterTurn {
            lines.append("\(workspace) is deleted with its branches when this turn ends.")
        } else if deletesByItself {
            let minutes = Int(TrashKeeper.undoWindow.components.seconds / 60)
            lines.append(
                "Drakkar deletes \(workspace) on its own once its agents stop working; Undo for "
                    + ReviewNaming.plural(minutes, "minute", "minutes") + "."
            )
        } else if let kept {
            lines.append("\(workspace) was kept, not deleted: \(kept)")
        }
        return lines.joined(separator: "\n")
    }
}

extension GroupProjectEnd {
    /// The project's line in a notice or an agent's answer: `api → main · 2 commits`,
    /// `web: rejected — origin has newer commits`.
    package var line: String {
        let stashNote = stash.map { " · your changes stay in stash \($0.prefix(7))" } ?? ""
        switch state {
        case .merged(let commits):
            return "\(project) → \(target) · " + ReviewNaming.plural(commits, "commit", "commits") + stashNote
        case .putBack:
            return "\(project): put back, \(target) is as it was" + stashNote
        case .kept(let reason):
            return "\(project): stays merged into \(target) — \(reason)" + stashNote
        case .conflicted(let files, let uncommitted):
            let what = uncommitted ? "uncommitted changes in \(target) clash in" : "conflict in"
            return "\(project): \(what) " + files.map(\.path).joined(separator: ", ")
        case .failed(let reason):
            return "\(project): \(reason)"
        case .notReached:
            return "\(project): not merged"
        case .pushed(let remote):
            return "\(project): pushed \(remote)"
        case .pullRequest(let number, _):
            return "\(project) #\(number) → \(target)"
        }
    }
}

extension ConflictFacts {
    /// The footer's line after the merge of a workspace of several repositories stopped here: `Merge stopped:
    /// conflict in web/README.md · api not merged`, naming what became of the other projects.
    package var stoppedNote: String {
        let prefix = project.map { $0 + "/" } ?? ""
        var parts = ["Merge stopped: conflict in " + files.map { prefix + $0.path }.joined(separator: ", ")]
        if !putBack.isEmpty { parts.append(putBack.joined(separator: ", ") + " put back") }
        if !notMerged.isEmpty { parts.append(notMerged.joined(separator: ", ") + " not merged") }
        return parts.joined(separator: " · ")
    }
}

/// How many projects Merge and Push and create PRs of a workspace of several repositories name: those with
/// commits, as they are the ones that go; before any, those with changes, which a Commit gives commits;
/// before those, every project.
package enum GroupFinishCount {
    /// The count for a workspace of `all` projects.
    package static func of(withCommits: Int, changed: Int, all: Int) -> Int {
        withCommits > 0 ? withCommits : changed > 0 ? changed : all
    }
}

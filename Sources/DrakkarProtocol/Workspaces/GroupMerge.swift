import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The params of `workspace.groupMerge.facts`, and what `workspace.groupMerge` merges: a workspace of several
/// repositories with what only the client knows of it.
///
/// Where each project goes (``MergeTarget/of(_:holder:)``), its commits, the agents at work and the files on disk the
/// host reads itself.
package struct GroupMergeRequest: Codable, Hashable, Sendable {
    /// The Delete of the same workspace by the same asker, which a merge with Delete after it runs: the record, the
    /// asker and what only the client knows of each project.
    package var delete: GroupDeleteRequest
    /// The names the client gives the projects' folders, by normalized path: a refusal names the folder a target is
    /// checked out in so; one it does not name goes by its folder's name.
    package var names: [String: String]
    /// The title of the session of the workspace's tab, which a squash commit is titled after; `nil` without one.
    package var sessionTitle: String?
    /// The projects of the folder of several repositories in the order the client shows them, with their names.
    ///
    /// The merge goes in this order; one left out comes after them, named by its folder.
    package var projects: [NamedProject]

    /// A project of the folder of several repositories as the client names it.
    package struct NamedProject: Codable, Hashable, Sendable {
        /// Root of the project's main checkout.
        package var project: URL
        /// Its name: `web`.
        package var name: String

        package init(project: URL, name: String) {
            self.project = project
            self.name = name
        }
    }

    package init(
        delete: GroupDeleteRequest,
        names: [String: String] = [:],
        sessionTitle: String? = nil,
        projects: [NamedProject] = []
    ) {
        self.delete = delete
        self.names = names
        self.sessionTitle = sessionTitle
        self.projects = projects
    }

    /// The pane of the agent that asks (`merge_workspace`); empty for the user's Merge dialog.
    package var caller: String { delete.caller }

    /// True for the user's Merge dialog, false for an agent's `merge_workspace`.
    package var byUser: Bool { delete.caller.isEmpty }
}

/// One project of a workspace of several repositories its Merge takes, as the host read it.
package struct GroupMergeProject: Codable, Hashable, Sendable {
    /// The project's name: `web`.
    package var name: String
    /// Root of the project's main checkout.
    package var project: URL
    /// The project's worktree in the workspace.
    package var folder: URL
    /// The branch checked out in the worktree.
    package var branch: String
    /// Where the project's Merge goes: its main checkout's branch, or the parent workspace's worktree of the project
    /// for a child.
    package var into: MergeTarget
    /// Commits of the branch not in ``into``, newest first.
    package var commits: [Commit]
    /// Tip of the branch when it was read; Merge takes this commit, not one made since.
    package var tip: String?
    /// Uncommitted files of the target's folder: set aside during the merge into a main checkout, a refusal for a
    /// parent workspace.
    package var uncommittedInTarget: Int

    package init(
        name: String,
        project: URL,
        folder: URL,
        branch: String,
        into: MergeTarget,
        commits: [Commit],
        tip: String?,
        uncommittedInTarget: Int
    ) {
        self.name = name
        self.project = project
        self.folder = folder
        self.branch = branch
        self.into = into
        self.commits = commits
        self.tip = tip
        self.uncommittedInTarget = uncommittedInTarget
    }
}

/// What the Merge dialog of a workspace of several repositories shows, as the host read it: an agent's merge goes by
/// the same.
package struct GroupMergeDialogFacts: Codable, Hashable, Sendable {
    /// The branch every project of the workspace is on.
    package var branch: String
    /// The projects that merge, in the workspace's order.
    package var projects: [GroupMergeProject]
    /// The projects without commits of their own, which the merge leaves out: `docs`.
    package var leftOut: [String]
    /// Why Merge does not run, naming the project; `nil` when it can.
    package var refusal: String?
    /// Names what a merge goes by (``key(of:)``): a confirmed merge carries it, and runs only while the host reads the
    /// same.
    package var key: String

    package init(branch: String, projects: [GroupMergeProject], leftOut: [String], refusal: String?) {
        self.branch = branch
        self.projects = projects
        self.leftOut = leftOut
        self.refusal = refusal
        key = Self.key(of: projects) ?? ""
    }

    /// The key of what a merge goes by: each project's branch, tip and where it goes, which git merges as they are;
    /// `nil` when they do not encode.
    package static func key(of projects: [GroupMergeProject]) -> String? {
        struct Shown: Encodable {
            var name: String
            var branch: String
            var into: MergeTarget
            var tip: String?
        }
        let shown = projects.map { Shown(name: $0.name, branch: $0.branch, into: $0.into, tip: $0.tip) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(shown) else { return nil }
        return SHA256Digest.hex(of: data)
    }
}

/// The answer to `workspace.groupMerge.facts`.
package enum GroupMergeFactsAnswer: Codable, Hashable, Sendable {
    case facts(GroupMergeDialogFacts)
    /// The host keeps no such workspace, for this reason.
    case refused(String)
    /// The host could not read it.
    case failed(MergeFailure)
}

/// The params of `workspace.groupMerge`: the user's Merge from the Merge dialog (``confirmed``), or an agent's
/// `merge_workspace`, which goes by the safe side where the dialog would ask.
package struct GroupMergeParams: Codable, Hashable, Sendable {
    package var request: GroupMergeRequest
    /// A merge commit or a squash in every project: a rebased branch cannot be put back should a later project fail.
    package var way: MergeWay
    /// What the branch did, the subject of every merge commit an agent asks for; `nil` keeps each project's default.
    package var title: String?
    /// Deletes the workspace after a merge that went in whole, nothing lost and nothing to ask.
    package var deleteAfter: Bool
    /// Names the Delete after the merge in the ask before its folders go (``DeleteRetiring/delete``).
    package var delete: UUID
    /// How long the client offers Undo for that Delete, in seconds; `nil` for the host's.
    package var undoSeconds: Double?
    /// What the Merge dialog showed, under the key the host gave it: the merge checks each project against it right
    /// before git; `nil` for an agent's merge, which goes by what the host reads then.
    package var confirmed: GroupMergeDialogFacts?
    /// Names the merge for its asker's stop (`workspace.merge.stop`); `nil` for one nobody stops, as an agent's.
    package var id: UUID?

    package init(
        request: GroupMergeRequest,
        way: MergeWay,
        title: String? = nil,
        deleteAfter: Bool,
        delete: UUID,
        undoSeconds: Double? = nil,
        confirmed: GroupMergeDialogFacts? = nil,
        id: UUID? = nil
    ) {
        self.request = request
        self.way = way
        self.title = title
        self.deleteAfter = deleteAfter
        self.delete = delete
        self.undoSeconds = undoSeconds
        self.confirmed = confirmed
        self.id = id
    }
}

/// The answer to `workspace.groupMerge`: how each project ended, and what followed a merge that went in whole.
package struct GroupMergeDone: Codable, Hashable, Sendable {
    /// The projects that had commits, each with how it ended.
    package var projects: [GroupProjectEnd]
    /// Projects without commits, left out.
    package var leftOut: [String]
    /// Why nothing was tried, `nil` once git ran.
    package var refusal: String?
    /// What kept the workspace from the merge, when a hold did.
    package var hold: WorkspaceHold?
    /// True when its asker stopped it before git (`workspace.merge.stop`).
    package var byAsker: Bool
    /// The facts the merge went by, as the host read them; `nil` when it stopped before it read them.
    package var facts: GroupMergeDialogFacts?
    /// What the carry of the root's synced files after the merge did, for a root without git; `nil` for none.
    package var carried: CarriedAgentFiles?
    /// Why that carry failed (``AgentFilesError/explanation``); `nil` when it ran or there was none.
    package var notCarried: String?
    /// The Delete after the merge; `nil` when none was asked for or the merge did not go in whole.
    package var deleted: GroupDeleteDone?

    package init(
        projects: [GroupProjectEnd] = [],
        leftOut: [String] = [],
        refusal: String? = nil,
        hold: WorkspaceHold? = nil,
        byAsker: Bool = false,
        facts: GroupMergeDialogFacts? = nil,
        carried: CarriedAgentFiles? = nil,
        notCarried: String? = nil,
        deleted: GroupDeleteDone? = nil
    ) {
        self.projects = projects
        self.leftOut = leftOut
        self.refusal = refusal
        self.hold = hold
        self.byAsker = byAsker
        self.facts = facts
        self.carried = carried
        self.notCarried = notCarried
        self.deleted = deleted
    }

    /// True when every project went in.
    package var isMerged: Bool {
        refusal == nil && !projects.isEmpty && projects.allSatisfy(\.succeeded)
    }
}

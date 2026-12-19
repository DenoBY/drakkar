import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The params of `workspace.merge.facts`, and what `workspace.merge` merges: a workspace of one repository with what
/// only the client knows of it.
///
/// Where it goes (``MergeTarget/of(_:holder:)``), its commits, the agents at work and the files on disk the host reads
/// itself.
package struct MergeRequest: Codable, Hashable, Sendable {
    /// Root of the main checkout.
    package var project: URL
    package var layout: WorktreeLayout
    package var workspace: URL
    /// The pane of the agent that asks (`merge_workspace`); empty for the user's Merge dialog.
    package var caller: String
    /// What only the client knows of the workspace, as for its Delete: its names, the merged tip it saw, its
    /// settings, the work its windows run, its unsent notes.
    package var told: DeleteTold
    /// The title of the session of the workspace's tab, which a squash commit is titled after; `nil` without one.
    package var sessionTitle: String?
    /// The names the client gives the project's folders, by normalized path: a refusal names the folder the target is
    /// checked out in so; one it does not name goes by its folder's name.
    package var names: [String: String]
    /// The name the client gives the parent workspace, which a refusal of a merge into it names; `nil` for its
    /// folder's name.
    package var parentName: String?

    package init(
        project: URL,
        layout: WorktreeLayout,
        workspace: URL,
        caller: String,
        told: DeleteTold,
        sessionTitle: String? = nil,
        names: [String: String] = [:],
        parentName: String? = nil
    ) {
        self.project = project
        self.layout = layout
        self.workspace = workspace
        self.caller = caller
        self.told = told
        self.sessionTitle = sessionTitle
        self.names = names
        self.parentName = parentName
    }

    /// True for the user's Merge dialog, false for an agent's `merge_workspace`.
    package var byUser: Bool { caller.isEmpty }

    /// The Delete of the same workspace by the same asker, which a merge with Delete after it runs.
    package var delete: WorkspaceDeleteRequest {
        WorkspaceDeleteRequest(project: project, layout: layout, workspace: workspace, caller: caller, told: told)
    }
}

/// What the Merge dialog of a workspace shows, as the host read it: an agent's merge goes by the same.
package struct MergeDialogFacts: Codable, Hashable, Sendable {
    package var branch: String
    /// Where it goes, with the folder git merges in.
    package var into: MergeTarget
    /// Commits of the branch not in the target, newest first.
    package var commits: [Commit]
    package var fileCount: Int
    package var additions: Int
    package var deletions: Int
    /// Uncommitted changes of the target's folder.
    package var uncommittedInTarget: Int
    /// Why Merge does not run, `nil` when it can.
    package var refusal: MergeRefusal?
    /// The message of a merge commit, prefilled with ``ChildMergeMessage``.
    package var message: String
    /// The message of the one commit a squash makes, titled after the session and ending with the task.
    package var squashMessage: String
    /// What the workspace was made to do, as its marker records it.
    package var task: String?
    /// Uncommitted files of the workspace, lost when it is deleted after the merge.
    package var uncommittedInWorkspace: [String]
    /// Tip of the workspace branch.
    package var tip: String?
    /// Names what a merge goes by (``key(branch:into:tip:)``): a confirmed merge carries it, and runs only while the
    /// host reads the same.
    package var key: String

    package init(
        branch: String,
        into: MergeTarget,
        commits: [Commit],
        fileCount: Int,
        additions: Int,
        deletions: Int,
        uncommittedInTarget: Int,
        refusal: MergeRefusal?,
        message: String,
        squashMessage: String,
        task: String?,
        uncommittedInWorkspace: [String],
        tip: String?
    ) {
        self.branch = branch
        self.into = into
        self.commits = commits
        self.fileCount = fileCount
        self.additions = additions
        self.deletions = deletions
        self.uncommittedInTarget = uncommittedInTarget
        self.refusal = refusal
        self.message = message
        self.squashMessage = squashMessage
        self.task = task
        self.uncommittedInWorkspace = uncommittedInWorkspace
        self.tip = tip
        key = Self.key(branch: branch, into: into, tip: tip) ?? ""
    }

    /// The key of what a merge goes by: the branch, its tip and where it goes, which git merges as they are; `nil` when
    /// they do not encode.
    package static func key(branch: String, into: MergeTarget, tip: String?) -> String? {
        struct Shown: Encodable {
            var branch: String
            var into: MergeTarget
            var tip: String?
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(Shown(branch: branch, into: into, tip: tip)) else { return nil }
        return SHA256Digest.hex(of: data)
    }
}

/// The answer to `workspace.merge.facts`.
package enum MergeFactsAnswer: Codable, Hashable, Sendable {
    case facts(MergeDialogFacts)
    /// The workspace has no branch checked out: nothing to merge.
    case noBranch
    /// The host could not read it.
    case failed(MergeFailure)
}

/// Why git or the disk failed a merge's read or its run: git's own error, which the client words, or the host's
/// sentence.
package struct MergeFailure: Error, Codable, Hashable, Sendable, UserFacingError {
    package var reason: String
    package var git: GitError?

    package init(reason: String, git: GitError? = nil) {
        self.reason = reason
        self.git = git
    }

    /// The failure in the client's words: git's error as ``ErrorText`` words it, else the host's sentence.
    package var sentence: String {
        git.map(ErrorText.of) ?? reason
    }
}

/// The params of `workspace.merge`: the user's Merge from the Merge dialog (``confirmed``), or an agent's
/// `merge_workspace`, which goes by the safe side where the dialog would ask.
package struct MergeParams: Codable, Hashable, Sendable {
    package var request: MergeRequest
    package var way: MergeWay
    /// The merge commit's message as the dialog left it, a blank one leaving git's own; `nil` for the prefilled one.
    package var message: String?
    /// The squash commit's message as the dialog left it, a blank one getting the default back; `nil` for the default.
    package var squashMessage: String?
    /// What the branch did, in place of the merge commit's default subject: an agent's title; `nil` keeps it.
    package var title: String?
    /// Deletes the workspace after a clean merge, by the checks of a Delete after a merge.
    package var deleteAfter: Bool
    /// Names the Delete after the merge in the ask before its folders go (``DeleteRetiring/delete``).
    package var delete: UUID
    /// How long the client offers Undo for that Delete, in seconds; `nil` for the host's.
    package var undoSeconds: Double?
    /// What the user saw in the Merge dialog; `nil` for an agent's merge.
    package var confirmed: MergeConfirmation?
    /// The synced files' choices made in Conflicts, written once every check before git passed.
    package var synced: [AgentFileResolution]
    /// Names the merge for its asker's stop (`workspace.merge.stop`); `nil` for one nobody stops, as an agent's.
    package var id: UUID?

    package init(
        request: MergeRequest,
        way: MergeWay,
        message: String? = nil,
        squashMessage: String? = nil,
        title: String? = nil,
        deleteAfter: Bool,
        delete: UUID,
        undoSeconds: Double? = nil,
        confirmed: MergeConfirmation? = nil,
        synced: [AgentFileResolution] = [],
        id: UUID? = nil
    ) {
        self.request = request
        self.way = way
        self.message = message
        self.squashMessage = squashMessage
        self.title = title
        self.deleteAfter = deleteAfter
        self.delete = delete
        self.undoSeconds = undoSeconds
        self.confirmed = confirmed
        self.synced = synced
        self.id = id
    }
}

/// What the user saw in the Merge dialog: the merge runs only while the host reads the same branch, tip and target.
package struct MergeConfirmation: Codable, Hashable, Sendable {
    /// The key of the facts the dialog showed (``MergeDialogFacts/key``).
    package var key: String
    /// The branch the dialog showed the merge going into, which a stop names.
    package var target: String
    /// The workspace's uncommitted files the dialog listed: a Delete after the merge may lose these, no others.
    package var agreed: [String]

    package init(key: String, target: String, agreed: [String]) {
        self.key = key
        self.target = target
        self.agreed = agreed
    }
}

/// The answer to `workspace.merge`.
package struct MergeDone: Codable, Hashable, Sendable {
    package var outcome: MergeEnded
    /// The facts the merge went by, as the host read them; `nil` when it stopped before it read them.
    package var facts: MergeDialogFacts?

    package init(outcome: MergeEnded, facts: MergeDialogFacts? = nil) {
        self.outcome = outcome
        self.facts = facts
    }
}

/// How a merge the host ran ended.
package enum MergeEnded: Codable, Hashable, Sendable {
    /// Nothing merged, for this reason.
    case stopped(MergeStop)
    /// git failed the merge itself.
    case failed(MergeFailure)
    /// Nothing merged: git's trial merge or the synced files' check found these conflicts; for an agent, the synced
    /// files that got the target's lines between conflict markers to settle. `syncedWritten` is true when git found
    /// them after the synced choices were written.
    case conflicted(files: [ConflictFile], withUncommittedChanges: Bool, markers: MarkedAgentFiles, syncedWritten: Bool)
    /// Nothing merged: these synced files changed since their choices were made, which were not written.
    case syncedChanged([String])
    /// The branch went in.
    case merged(MergeWent)
    /// An agent's merge of a workspace merged already: nothing to merge, its synced files carried.
    case alreadyMerged(MergeWent)
    /// An agent's merge of a workspace merged already whose synced files were not carried, for this reason
    /// (``AgentFilesError/explanation``).
    case notCarried(String)
}

/// Why a merge did not run.
package struct MergeStop: Codable, Hashable, Sendable {
    package var reason: String
    /// git's error the reason words, which the client words its own way; `nil` for another reason.
    package var git: GitError?
    /// The refusal the Merge dialog shows from now on, with the target's uncommitted changes counted now; `nil` when
    /// it shows the same.
    package var refusal: MergeRefusal?
    package var uncommittedInTarget: Int?
    /// True when what the dialog showed changed: it closes.
    package var closesDialog: Bool
    /// True for a stop by the checks right before git, which the asker's own checks passed: the notice says nothing
    /// was merged rather than that the workspace was not.
    package var rightBeforeGit: Bool
    /// True for a stop its asker asked for (`workspace.merge.stop`), which no longer waits for it: nothing tells of it.
    package var byAsker: Bool
    /// What keeps the workspace, when a hold does.
    package var hold: WorkspaceHold?

    package init(
        reason: String,
        git: GitError? = nil,
        refusal: MergeRefusal? = nil,
        uncommittedInTarget: Int? = nil,
        closesDialog: Bool = false,
        rightBeforeGit: Bool = false,
        byAsker: Bool = false,
        hold: WorkspaceHold? = nil
    ) {
        self.reason = reason
        self.git = git
        self.refusal = refusal
        self.uncommittedInTarget = uncommittedInTarget
        self.closesDialog = closesDialog
        self.rightBeforeGit = rightBeforeGit
        self.byAsker = byAsker
        self.hold = hold
    }

    /// The stop for the refusal of a Delete about the workspace, with its hold.
    package init(_ refusal: DeleteRefusal) {
        self.init(reason: refusal.reason, hold: refusal.hold)
    }

    /// Why it did not run in the client's words: git's error as ``ErrorText`` words it, else the host's sentence.
    package var sentence: String {
        git.map(ErrorText.of) ?? reason
    }

    /// ``sentence`` under a notice whose title names the workspace: a hold's without the name.
    package var notice: String {
        git.map(ErrorText.of) ?? hold?.notice ?? reason
    }
}

/// What followed a merge that went in.
package struct MergeWent: Codable, Hashable, Sendable {
    /// The branch's tip that went in; `nil` when it could not be read.
    package var tip: String?
    /// The target's commit that holds it.
    package var commit: String?
    /// What the carry after the merge did of the workspace's synced files; `nil` when it carried nothing.
    package var carried: CarriedAgentFiles?
    /// The stash commit the target's uncommitted changes stay in when they could not come back.
    package var stash: String?
    /// The synced files a carry left open that got the target's lines between conflict markers, for an agent.
    package var markers: MarkedAgentFiles
    /// The Delete after the merge; `nil` when none was asked for, or it is the asking agent's own workspace.
    package var deleted: DeleteDone?
    /// The Delete after the merge of the asking agent's own workspace, which waits for the end of its turn, checked
    /// now; `nil` when none was asked for, or it is another workspace.
    package var deferred: DeleteAnswer?

    package init(
        tip: String?,
        commit: String?,
        carried: CarriedAgentFiles? = nil,
        stash: String? = nil,
        markers: MarkedAgentFiles = MarkedAgentFiles(),
        deleted: DeleteDone? = nil,
        deferred: DeleteAnswer? = nil
    ) {
        self.tip = tip
        self.commit = commit
        self.carried = carried
        self.stash = stash
        self.markers = markers
        self.deleted = deleted
        self.deferred = deferred
    }
}

/// The synced files an agent's merge wrote the target's lines into between conflict markers, for the agent to settle.
package struct MarkedAgentFiles: Codable, Hashable, Sendable {
    /// The files that got them, relative to the workspace.
    package var paths: [String]
    /// Why the write did not run, `nil` when it did or had nothing to write.
    package var failure: String?

    package init(paths: [String] = [], failure: String? = nil) {
        self.paths = paths
        self.failure = failure
    }
}

import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The params of `workspace.deleteAfterTurn`: an agent's Delete of its own workspace, which the host runs once the agent's turn
/// is over, as the window did.
///
/// Deleting the workspace mid-turn would end the call: the host checks now what the Delete would lose or stop, keeps
/// the Delete while the turn goes on and runs it after the same checks once the turn is over
/// (``DeferredDeleteStep``).
package struct WorkspaceDeleteRequest: Codable, Hashable, Sendable {
    /// Root of the main checkout.
    package var project: URL
    package var layout: WorktreeLayout
    package var workspace: URL
    /// The pane of the agent that asks, which works in the workspace.
    package var caller: String
    /// What only the client knows of the workspace.
    package var told: DeleteTold

    package init(project: URL, layout: WorktreeLayout, workspace: URL, caller: String, told: DeleteTold) {
        self.project = project
        self.layout = layout
        self.workspace = workspace
        self.caller = caller
        self.told = told
    }
}

/// What the client that asks for a Delete knows and the host does not: its names, its settings, its merges and the
/// work its windows run.
///
/// Where the workspace's work goes — the branch its Merge goes into and the base of its synced agent files — the host
/// reads from its own disk (``MergeTarget/of(_:holder:)``).
package struct DeleteTold: Codable, Hashable, Sendable {
    /// The workspace's name in notices: `login-form`.
    package var name: String
    /// Its name in Drakkar's tools, kept with its teardown in the run log.
    package var toolName: String
    /// A tip of its branch known to be in its target, such as the one a squash took; `nil` for none.
    package var mergedTip: String?
    /// The name in notices of the folder its synced agent files go back to; `nil` when they go nowhere.
    package var agentFilesBaseName: String?
    /// The project's teardown command and approvals.
    package var preferences: ProjectPreferences
    /// What Settings say of the branch of a deleted workspace.
    package var branchChoice: BranchChoice
    /// The tokens of the client's agents: a process outside its tabs that carries one was left behind by one of them.
    package var agentTokens: [String]
    /// The first line of each setup or full setup the client runs in the project's workspaces, by normalized path.
    package var runningSetups: [String: String]
    /// Normalized paths of the workspaces whose full setup the client runs.
    package var runningFullSetups: [String]
    /// The review notes on the workspace that were not sent yet.
    package var unsentNotes: Int
    /// Normalized paths of the folders the client's tabs are open in: a tab in a copy inside the workspace is another
    /// agent's work, and the host's places may not have it yet. `nil` from a client that does not tell them.
    package var tabFolders: [String]?

    package init(
        name: String,
        toolName: String,
        mergedTip: String?,
        agentFilesBaseName: String?,
        preferences: ProjectPreferences,
        branchChoice: BranchChoice,
        agentTokens: [String] = [],
        runningSetups: [String: String] = [:],
        runningFullSetups: [String] = [],
        unsentNotes: Int = 0,
        tabFolders: [String]? = nil
    ) {
        self.name = name
        self.toolName = toolName
        self.mergedTip = mergedTip
        self.agentFilesBaseName = agentFilesBaseName
        self.preferences = preferences
        self.branchChoice = branchChoice
        self.agentTokens = agentTokens
        self.runningSetups = runningSetups
        self.runningFullSetups = runningFullSetups
        self.unsentNotes = unsentNotes
        self.tabFolders = tabFolders
    }
}

/// The params of `workspace.delete`: a Delete that runs now, as an agent asks for one of a workspace other than its
/// own, by the same checks as one at the end of a turn.
package struct WorkspaceDeleteParams: Codable, Hashable, Sendable {
    package var request: WorkspaceDeleteRequest
    /// Names this Delete in the ask before its folders go (``DeleteRetiring/delete``): the client that asked for it
    /// retires its tabs there as its own Delete's.
    package var id: UUID
    /// How long the client offers Undo, in seconds, no longer than the host's own; `nil` for the host's.
    package var undoSeconds: Double?

    package init(request: WorkspaceDeleteRequest, id: UUID, undoSeconds: Double? = nil) {
        self.request = request
        self.id = id
        self.undoSeconds = undoSeconds
    }
}

/// The answer to `workspace.delete`.
package struct DeleteDone: Codable, Hashable, Sendable {
    /// What the removal did with the folders it trashed under its batch, or why the workspace stays.
    package var outcome: DeleteEnded.Outcome
    /// The branch that stays, as Settings say; `nil` when it goes, or the Delete ended before it read it.
    package var keptBranch: String?
    /// What the Delete carried of the workspace's synced agent files to their base, whether it ran or not.
    package var carried: CarriedAgentFiles?
    /// The branch the work was measured against; `nil` when the Delete ended before it read it.
    package var target: String?
    /// Every folder the Delete was to remove, the workspace last: those that stay get their retired agents back.
    package var folders: [URL]
    /// What agents left running there that the Delete stopped before its last checks.
    package var stopped: [StoppedProcess]

    package init(
        outcome: DeleteEnded.Outcome,
        keptBranch: String? = nil,
        carried: CarriedAgentFiles? = nil,
        target: String? = nil,
        folders: [URL] = [],
        stopped: [StoppedProcess] = []
    ) {
        self.outcome = outcome
        self.keptBranch = keptBranch
        self.carried = carried
        self.target = target
        self.folders = folders
        self.stopped = stopped
    }
}

/// A process an agent left running in a folder a Delete removes, which the Delete stopped.
package struct StoppedProcess: Codable, Hashable, Sendable {
    package var pid: Int32
    package var name: String
    /// True when it still ran once the Delete was done waiting for it.
    package var stillRunning: Bool

    package init(pid: Int32, name: String, stillRunning: Bool) {
        self.pid = pid
        self.name = name
        self.stillRunning = stillRunning
    }
}

/// The answer to `workspace.deleteAfterTurn`.
package enum DeleteAnswer: Codable, Hashable, Sendable {
    /// The Delete waits for the end of the caller's turn; `keptBranch` is the branch that stays, as Settings say,
    /// `nil` when it goes with the workspace.
    case deferred(keptBranch: String?)
    /// Nothing is deleted, for this reason.
    case refused(DeleteRefusal)
}

/// Why a Delete did not run, or kept the workspace.
package struct DeleteRefusal: Error, Codable, Hashable, Sendable {
    /// One sentence for the agent and the notice.
    package var reason: String
    /// The synced agent files that keep it, when they do: the notice opens the first in Review.
    package var agentFiles: KeptAgentFiles?

    package init(reason: String, agentFiles: KeptAgentFiles? = nil) {
        self.reason = reason
        self.agentFiles = agentFiles
    }
}

/// The synced agent files not carried that keep a workspace from a Delete.
package struct KeptAgentFiles: Codable, Hashable, Sendable {
    /// The worktree whose files the notice opens: the workspace's own, else the first copy inside with some.
    package var worktree: URL
    /// The first file the notice opens, `nil` when they could not be read.
    package var file: String?

    package init(worktree: URL, file: String?) {
        self.worktree = worktree
        self.file = file
    }
}

/// What the host tells of a Delete it runs, at the end of an agent's turn or now, on the topic `workspaces`.
///
/// The host asks before the workspace's folder goes (`retiring`): the client retires the tabs there, or tells what of
/// its own keeps the workspace, with `workspace.deleteAfterTurn.retired`. Then it tells every client how the Delete
/// ended (`ended`), the one that asked for it with `workspace.delete` too.
package enum DeleteNews: Codable, Hashable, Sendable {
    /// The folders are about to go: their tabs retire now, unless what only the client knows keeps the workspace.
    case retiring(DeleteRetiring)
    /// How the Delete ended.
    case ended(DeleteEnded)

    /// The kind of the event that tells it.
    package var kind: String {
        switch self {
        case .retiring: Self.retiringKind
        case .ended: Self.endedKind
        }
    }

    package static let retiringKind = "workspace.delete.retiring"
    package static let endedKind = "workspace.delete.ended"
}

/// The folders a Delete is about to remove.
package struct DeleteRetiring: Codable, Hashable, Sendable {
    /// Names this ask: the answer `workspace.deleteAfterTurn.retired` carries it.
    package var id: UUID
    package var project: URL
    package var workspace: URL
    /// The pane of the agent whose turn ended.
    package var caller: String
    /// Every folder the Delete removes, the workspace last.
    package var folders: [URL]
    /// The trash batch the folders go to.
    package var batch: UUID
    /// The Delete a client asked for with `workspace.delete` (``WorkspaceDeleteParams/id``); `nil` for one at the end
    /// of an agent's turn.
    package var delete: UUID?

    package init(
        id: UUID,
        project: URL,
        workspace: URL,
        caller: String,
        folders: [URL],
        batch: UUID,
        delete: UUID? = nil
    ) {
        self.id = id
        self.project = project
        self.workspace = workspace
        self.caller = caller
        self.folders = folders
        self.batch = batch
        self.delete = delete
    }
}

/// How a Delete the host ran ended: at the end of an agent's turn, or now as a client asked.
package struct DeleteEnded: Codable, Hashable, Sendable {
    /// Whether the removal ran.
    package enum Outcome: Codable, Hashable, Sendable {
        /// The removal ran: what it did, the folders it trashed under `batch`; a step that failed may have kept the
        /// workspace.
        case removed(result: RemovalResult, batch: UUID)
        /// The workspace stays, for this reason: the turn ended without finishing, a check refused it, or something
        /// changed.
        case kept(DeleteRefusal)
    }

    package var project: URL
    package var workspace: URL
    /// The workspace's name in notices.
    package var name: String
    /// The pane of the agent that asked.
    package var caller: String
    /// Every folder the removal took or skipped, none when the workspace stayed: those that stay get their retired
    /// agents back.
    package var folders: [URL]
    package var outcome: Outcome
    /// What the Delete carried of the workspace's synced agent files to their base, which the client announces as a
    /// carry of its own; `nil` when it carried none.
    package var carried: CarriedAgentFiles?
    /// The branch the host measured the workspace's work against, at the turn's end or now, which a notice of a branch
    /// that stays names; `nil` when the Delete ended before the host read it.
    package var target: String?
    /// The Delete a client asked for with `workspace.delete` (``WorkspaceDeleteParams/id``), which that client learns
    /// from its answer; `nil` for one at the end of an agent's turn.
    package var delete: UUID?

    package init(
        project: URL,
        workspace: URL,
        name: String,
        caller: String,
        folders: [URL],
        outcome: Outcome,
        carried: CarriedAgentFiles? = nil,
        target: String? = nil,
        delete: UUID? = nil
    ) {
        self.project = project
        self.workspace = workspace
        self.name = name
        self.caller = caller
        self.folders = folders
        self.outcome = outcome
        self.carried = carried
        self.target = target
        self.delete = delete
    }
}

/// What a host's Delete carried of a workspace's synced agent files to their base.
package struct CarriedAgentFiles: Codable, Hashable, Sendable {
    package var carry: AgentFilesCarry
    /// The folder the files went to, as the host read it at the turn's end: the client names it.
    package var base: URL

    package init(carry: AgentFilesCarry, base: URL) {
        self.carry = carry
        self.base = base
    }
}

/// The params of `workspace.deleteAfterTurn.retired`: what the client did when the host asked before a Delete
/// (``DeleteRetiring``).
package struct DeleteRetiredParams: Codable, Hashable, Sendable {
    package var id: UUID
    /// Why the workspace stays, by what only the client knows; `nil` once its tabs retired.
    package var kept: String?

    package init(id: UUID, kept: String?) {
        self.id = id
        self.kept = kept
    }
}

/// What a purge of the trash the host keeps for its own Deletes did, told on the topic `workspaces` (kind ``kind``).
package struct TrashPurge: Codable, Hashable, Sendable {
    /// The Deletes whose Undo is over.
    package var batches: [UUID]
    package var result: PurgeResult

    package init(batches: [UUID], result: PurgeResult) {
        self.batches = batches
        self.result = result
    }

    package static let kind = "workspace.trash.purged"
}

/// The params of `workspace.trash.keep`: what one Delete a client ran put in the trash, which the host keeps while its
/// Undo is offered and purges after.
package struct TrashKeepParams: Codable, Hashable, Sendable {
    /// The Delete: several removals of one Delete share it.
    package var batch: UUID
    package var records: [TrashedWorktree]
    /// How long the client offers Undo, in seconds, no longer than the host's own; `nil` for the host's.
    package var undoSeconds: Double?

    package init(batch: UUID, records: [TrashedWorktree], undoSeconds: Double? = nil) {
        self.batch = batch
        self.records = records
        self.undoSeconds = undoSeconds
    }
}

/// The params of `workspace.dialogs`: the workspaces a client's Review dialog is open about, by normalized path, with
/// the dialog's name (`Merge`, `Delete`): a Delete the host runs at the end of an agent's turn keeps such a workspace.
package struct WorkspaceDialogsParams: Codable, Hashable, Sendable {
    package var dialogs: [String: String]

    package init(dialogs: [String: String]) {
        self.dialogs = dialogs
    }
}

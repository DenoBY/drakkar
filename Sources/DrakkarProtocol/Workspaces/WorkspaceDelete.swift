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
package struct DeleteTold: Codable, Hashable, Sendable {
    /// The workspace's name in notices: `login-form`.
    package var name: String
    /// Its name in Drakkar's tools, kept with its teardown in the run log.
    package var toolName: String
    /// The branch its Merge goes into, which work is measured against.
    package var target: String
    /// True when that branch is the main checkout's, where `git branch -d` checks it.
    package var targetIsMainCheckout: Bool
    /// A tip of its branch known to be in its target, such as the one a squash took; `nil` for none.
    package var mergedTip: String?
    /// Where its synced agent files go back, with its name in notices; `nil` when they go nowhere.
    package var agentFilesBase: AgentFilesBase?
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

    package init(
        name: String,
        toolName: String,
        target: String,
        targetIsMainCheckout: Bool,
        mergedTip: String?,
        agentFilesBase: AgentFilesBase?,
        agentFilesBaseName: String?,
        preferences: ProjectPreferences,
        branchChoice: BranchChoice,
        agentTokens: [String] = [],
        runningSetups: [String: String] = [:],
        runningFullSetups: [String] = [],
        unsentNotes: Int = 0
    ) {
        self.name = name
        self.toolName = toolName
        self.target = target
        self.targetIsMainCheckout = targetIsMainCheckout
        self.mergedTip = mergedTip
        self.agentFilesBase = agentFilesBase
        self.agentFilesBaseName = agentFilesBaseName
        self.preferences = preferences
        self.branchChoice = branchChoice
        self.agentTokens = agentTokens
        self.runningSetups = runningSetups
        self.runningFullSetups = runningFullSetups
        self.unsentNotes = unsentNotes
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

/// What a client tells of a Delete the host runs at the end of an agent's turn, on the topic `workspaces`.
///
/// The host asks before the workspace's folder goes (`retiring`): the client retires the tabs there, or tells what of
/// its own keeps the workspace, with `workspace.deleteAfterTurn.retired`. Then it tells how the Delete ended (`ended`).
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

    package init(id: UUID, project: URL, workspace: URL, caller: String, folders: [URL], batch: UUID) {
        self.id = id
        self.project = project
        self.workspace = workspace
        self.caller = caller
        self.folders = folders
        self.batch = batch
    }
}

/// How a Delete the host ran at the end of an agent's turn ended.
package struct DeleteEnded: Codable, Hashable, Sendable {
    /// Whether the removal ran.
    package enum Outcome: Codable, Hashable, Sendable {
        /// The removal ran: what it did, the folders it trashed under `batch`; a step that failed may have kept the
        /// workspace.
        case removed(result: RemovalResult, batch: UUID)
        /// The workspace stays, for this reason; the turn ended without finishing, or something changed.
        case kept(DeleteRefusal)
    }

    package var project: URL
    package var workspace: URL
    /// The workspace's name in notices.
    package var name: String
    /// The pane of the agent that asked.
    package var caller: String
    /// Every folder the Delete was to remove: those that stay get their retired agents back.
    package var folders: [URL]
    package var outcome: Outcome
    /// What the Delete carried of the workspace's synced agent files to their base, which the client announces as a
    /// carry of its own; `nil` when it carried none.
    package var carried: CarriedAgentFiles?

    package init(
        project: URL,
        workspace: URL,
        name: String,
        caller: String,
        folders: [URL],
        outcome: Outcome,
        carried: CarriedAgentFiles? = nil
    ) {
        self.project = project
        self.workspace = workspace
        self.name = name
        self.caller = caller
        self.folders = folders
        self.outcome = outcome
        self.carried = carried
    }
}

/// What a host's Delete carried of a workspace's synced agent files to their base.
package struct CarriedAgentFiles: Codable, Hashable, Sendable {
    package var carry: AgentFilesCarry
    /// The base's name in notices, as the client told it (``DeleteTold/agentFilesBaseName``).
    package var baseName: String

    package init(carry: AgentFilesCarry, baseName: String) {
        self.carry = carry
        self.baseName = baseName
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

/// The params of `workspace.dialogs`: the workspaces a client's Review dialog is open about, by normalized path, with
/// the dialog's name (`Merge`, `Delete`): a Delete the host runs at the end of an agent's turn keeps such a workspace.
package struct WorkspaceDialogsParams: Codable, Hashable, Sendable {
    package var dialogs: [String: String]

    package init(dialogs: [String: String]) {
        self.dialogs = dialogs
    }
}

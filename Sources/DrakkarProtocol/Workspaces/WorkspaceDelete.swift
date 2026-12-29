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
/// own, by the same checks as one at the end of a turn; as the user confirmed it in the Delete dialog; or after a merge
/// the client ran with Delete after it (``merged``).
package struct WorkspaceDeleteParams: Codable, Hashable, Sendable {
    package var request: WorkspaceDeleteRequest
    /// Names this Delete in the ask before its folders go (``DeleteRetiring/delete``): the client that asked for it
    /// retires its tabs there as its own Delete's.
    package var id: UUID
    /// How long the client offers Undo, in seconds, no longer than the host's own; `nil` for the host's.
    package var undoSeconds: Double?
    /// What the user agreed to in the Delete dialog; `nil` for an agent's Delete, which asks no one.
    package var confirmed: DeleteConfirmation?

    package init(
        request: WorkspaceDeleteRequest,
        id: UUID,
        undoSeconds: Double? = nil,
        confirmed: DeleteConfirmation? = nil
    ) {
        self.request = request
        self.id = id
        self.undoSeconds = undoSeconds
        self.confirmed = confirmed
    }
}

/// What the user's Delete dialog of a workspace shows, as the host read it from its disk for `workspace.delete.facts`:
/// the window adds what only it knows (the tab's agent, unsent notes, the folder's name).
package struct DeleteDialogFacts: Codable, Hashable, Sendable {
    /// The worktrees the removal takes, what keeps each busy and the work each holds.
    package var snapshot: RemovalSnapshot
    /// The workspace's branch, `nil` on a detached HEAD.
    package var branch: String?
    /// Its branch's tip.
    package var tip: String?
    /// Commits of its branch not in ``target``.
    package var unmergedCommits: Int
    /// The branch its work is measured against: where its Merge goes.
    package var target: String
    /// The synced agent-file edits the removal loses, the worktrees inside first, once the merged ones were carried.
    package var lostAgentFiles: [LostAgentFiles]
    /// What Delete does unless the user picks otherwise: the branch as Settings say, nothing confirmed.
    package var defaultChoice: RemovalChoice
    /// What the read carried of the workspace's synced agent files to their base; `nil` when it carried none.
    package var carried: CarriedAgentFiles?
    /// Names what was read (``key(snapshot:lostAgentFiles:)``): the confirmed Delete carries it with what the dialog
    /// showed.
    package var key: String

    package init(
        snapshot: RemovalSnapshot,
        branch: String?,
        tip: String?,
        unmergedCommits: Int,
        target: String,
        lostAgentFiles: [LostAgentFiles],
        defaultChoice: RemovalChoice,
        carried: CarriedAgentFiles? = nil
    ) {
        self.snapshot = snapshot
        self.branch = branch
        self.tip = tip
        self.unmergedCommits = unmergedCommits
        self.target = target
        self.lostAgentFiles = lostAgentFiles
        self.defaultChoice = defaultChoice
        self.carried = carried
        // One that does not encode matches none: ``key(snapshot:lostAgentFiles:)`` gives none for it.
        key = Self.key(snapshot: snapshot, lostAgentFiles: lostAgentFiles) ?? ""
    }

    /// The key of what a dialog shows: the digest of the removal's read and the agent-file edits it loses; `nil` when
    /// they do not encode.
    package static func key(snapshot: RemovalSnapshot, lostAgentFiles: [LostAgentFiles]) -> String? {
        struct Shown: Encodable {
            var snapshot: RemovalSnapshot
            var lostAgentFiles: [LostAgentFiles]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(Shown(snapshot: snapshot, lostAgentFiles: lostAgentFiles)) else {
            return nil
        }
        return SHA256Digest.hex(of: data)
    }
}

/// The answer to `workspace.delete.facts`.
package enum DeleteFactsAnswer: Codable, Hashable, Sendable {
    case facts(DeleteDialogFacts)
    /// The host could not read what the Delete takes, for this reason.
    case refused(DeleteRefusal)
}

/// What the user agreed to in the Delete dialog: a Delete with it runs only while what it removes is no riskier than
/// what the dialog showed.
package struct DeleteConfirmation: Codable, Hashable, Sendable {
    /// The key of the facts the dialog showed (``DeleteDialogFacts/key``).
    package var key: String
    /// What the dialog showed.
    package var snapshot: RemovalSnapshot
    package var lostAgentFiles: [LostAgentFiles]
    /// What the user confirmed and what happens to the branch.
    package var choice: RemovalChoice

    package init(key: String, snapshot: RemovalSnapshot, lostAgentFiles: [LostAgentFiles], choice: RemovalChoice) {
        self.key = key
        self.snapshot = snapshot
        self.lostAgentFiles = lostAgentFiles
        self.choice = choice
    }
}

/// What the user must agree to before a confirmed Delete runs: the dialog shows ``facts`` again.
package struct DeleteApproval: Codable, Hashable, Sendable {
    /// What the host reads now.
    package var facts: DeleteDialogFacts
    /// What got riskier since the dialog showed it; `nil` when the choice does not agree to what it shows.
    package var change: String?

    package init(facts: DeleteDialogFacts, change: String?) {
        self.facts = facts
        self.change = change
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
    /// What a Delete the user confirmed waits for the user to agree to, as it got riskier or the choice does not agree
    /// to it: nothing ran (`outcome` keeps the workspace). `nil` once it ran, or kept the workspace for another reason.
    package var approval: DeleteApproval?

    package init(
        outcome: DeleteEnded.Outcome,
        keptBranch: String? = nil,
        carried: CarriedAgentFiles? = nil,
        target: String? = nil,
        folders: [URL] = [],
        stopped: [StoppedProcess] = [],
        approval: DeleteApproval? = nil
    ) {
        self.outcome = outcome
        self.keptBranch = keptBranch
        self.carried = carried
        self.target = target
        self.folders = folders
        self.stopped = stopped
        self.approval = approval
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
}

/// The folders a Delete is about to remove.
package struct DeleteRetiring: Codable, Hashable, Sendable {
    /// Names this ask: the answer `workspace.deleteAfterTurn.retired` carries it.
    package var id: UUID
    package var project: URL
    package var workspace: URL
    /// The workspace's name, as Drakkar's tools name it.
    package var name: String
    /// The pane of the agent whose turn ended.
    package var caller: String
    /// Every folder the Delete removes, the workspace last.
    package var folders: [URL]
    /// The trash batch the folders go to.
    package var batch: UUID
    /// The Delete a client asked for with `workspace.delete` (``WorkspaceDeleteParams/id``); `nil` for one at the end
    /// of an agent's turn.
    package var delete: UUID?
    /// The record of the workspace of several repositories the Delete takes, whose folder is `workspace` and whose
    /// root is `project`; `nil` for any other workspace.
    package var group: UUID?
    /// Where the merge went that the host removes the agent's child workspace for, as merged: the client keeps it
    /// unless its tabs there hold only agents that neither work nor wait, and the strips name the target; `nil` for
    /// any other Delete.
    package var mergedInto: MergeTarget?
    /// Whether the user agreed on a device to stop the agents there and to close their tabs; `nil` from a host that
    /// takes no Delete from devices.
    package var isAgreedOnDevice: Bool?

    package init(
        id: UUID,
        project: URL,
        workspace: URL,
        name: String,
        caller: String,
        folders: [URL],
        batch: UUID,
        delete: UUID? = nil,
        group: UUID? = nil,
        mergedInto: MergeTarget? = nil,
        isAgreedOnDevice: Bool? = nil
    ) {
        self.isAgreedOnDevice = isAgreedOnDevice
        self.id = id
        self.project = project
        self.workspace = workspace
        self.name = name
        self.caller = caller
        self.folders = folders
        self.batch = batch
        self.delete = delete
        self.group = group
        self.mergedInto = mergedInto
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
    /// What the Delete of a workspace of several repositories did, project by project, whose steps `outcome` holds
    /// as one; `nil` for any other workspace, and for one that stayed.
    package var group: GroupRemoval?
    /// Where the merge went that the host removed the agent's child workspace for (``DeleteRetiring/mergedInto``);
    /// `nil` for any other Delete.
    package var mergedInto: MergeTarget?
    /// What the host could not bring back of a removal of a merged child that stopped part way; `nil` when it brought
    /// everything back, or for any other Delete.
    package var notRestored: [RestoreFailure]?

    package init(
        project: URL,
        workspace: URL,
        name: String,
        caller: String,
        folders: [URL],
        outcome: Outcome,
        carried: CarriedAgentFiles? = nil,
        target: String? = nil,
        delete: UUID? = nil,
        group: GroupRemoval? = nil,
        mergedInto: MergeTarget? = nil,
        notRestored: [RestoreFailure]? = nil
    ) {
        self.mergedInto = mergedInto
        self.notRestored = notRestored
        self.project = project
        self.workspace = workspace
        self.name = name
        self.caller = caller
        self.folders = folders
        self.outcome = outcome
        self.carried = carried
        self.target = target
        self.delete = delete
        self.group = group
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
    /// What keeps it, when a hold does.
    package var hold: WorkspaceHold?

    package init(id: UUID, kept: String?, hold: WorkspaceHold? = nil) {
        self.id = id
        self.kept = kept
        self.hold = hold
    }

    package init(id: UUID, refusal: DeleteRefusal?) {
        self.init(id: id, kept: refusal?.reason, hold: refusal?.hold)
    }

    /// Why the workspace stays; `nil` once its tabs retired.
    package var refusal: DeleteRefusal? {
        kept.map { DeleteRefusal(reason: $0, hold: hold) }
    }
}

/// What a purge of the trash the host keeps for its own Deletes did, told on the topic `workspaces` (``HostEventBody/trashPurged(_:)``).
package struct TrashPurge: Codable, Hashable, Sendable {
    /// The Deletes whose Undo is over.
    package var batches: [UUID]
    package var result: PurgeResult

    package init(batches: [UUID], result: PurgeResult) {
        self.batches = batches
        self.result = result
    }
}

/// A Delete a device undid, told on the topic `workspaces` (``HostEventBody/trashRestored(_:)``).
package struct TrashRestored: Codable, Hashable, Sendable {
    package var batch: UUID
    /// The main checkouts of the worktrees it had taken, and of a workspace of several repositories their folder's.
    package var projects: [URL]
    /// The folders it had taken, a workspace of several repositories' own too.
    package var folders: [URL]
    package var isWhole: Bool

    package init(batch: UUID, projects: [URL], folders: [URL], isWhole: Bool) {
        self.batch = batch
        self.projects = projects
        self.folders = folders
        self.isWhole = isWhole
    }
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

/// The params of `workspace.dialogs`: what a client's window holds of its workspaces now, by normalized path.
package struct WorkspaceDialogsParams: Codable, Hashable, Sendable {
    /// The workspaces its Review dialog is open about, with the dialog's name (`Merge`, `Delete`): a Delete the host
    /// runs at the end of an agent's turn keeps such a workspace.
    package var dialogs: [String: String]
    /// What it runs in its workspaces, and in the worktrees of its workspaces of several repositories, before the
    /// host hears of it and until it saw it end: the host's tools tell it as running; `nil` for nothing.
    package var running: [String: WorkspaceRunning]?

    package init(dialogs: [String: String], running: [String: WorkspaceRunning] = [:]) {
        self.dialogs = dialogs
        self.running = running.isEmpty ? nil : running
    }
}

/// What runs in a workspace now.
package enum WorkspaceRunning: String, Codable, Hashable, Sendable {
    case fullSetup
    /// A setup or teardown, a removal, or its creation.
    case command
}

extension AgentDelete {
    /// Takes the programs agents left running that the Delete stopped first, those still running apart.
    package mutating func note(_ processes: [StoppedProcess]) {
        let label = { (process: StoppedProcess) in Self.label(of: process.name, pid: process.pid) }
        stopped = processes.filter { !$0.stillRunning }.map(label)
        stillRunning = processes.filter(\.stillRunning).map(label)
    }
}

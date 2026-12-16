import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `workspace.*` group: the projects' workspaces on the host's machine and their settings.
///
/// The method is `workspace.<case>`; its params are the call itself. Paths are the host's.
package enum WorkspaceCall: Codable, Hashable, Sendable {
    /// The files of a project's workspace settings (``WorkspaceSettingsFiles``).
    case settingsGet(project: URL, copyListFiles: [String])
    /// Writes a project's `.drakkar/workspace/workspace.json` while it holds what the write expects; the answer is
    /// the bytes written.
    case settingsSave(project: URL, write: WorkspaceConfigWrite)
    /// What a repository's `info/exclude` says of `.drakkar/workspace/` (``ExcludedDrakkarFolder``).
    case excludeGet(excludeFile: URL)
    /// Edits a repository's `info/exclude`.
    case excludeEdit(excludeFile: URL, edit: ExcludeEdit)
    /// What each copy pattern finds in a project's main checkout, by pattern.
    case copyMatches(project: URL, patterns: [String])
    /// The files under a project's `.drakkar/workspace/`; the answer is on a stream.
    case drakkarFolderFiles(project: URL)
    /// The usual heavy folders and files of a main checkout new workspaces miss; the answer is the
    /// ``NotCopiedEntry`` list.
    case notCopied(project: URL, copy: [String])
    /// Which of the paths a main checkout has that git neither tracks nor ignores; the answer is a `[String]`.
    case visibleToGit(project: URL, paths: [String])
    /// Where a project's workspaces live (``WorktreeLayout``); the host counts the project's blocks of ports from
    /// then on.
    case layout(project: URL, root: URL?, inRepositoryFolder: String, isRepository: Bool)
    /// The next free `ws-N` of a project.
    case nextFreeName(project: URL, layout: WorktreeLayout, excluding: [String])
    /// The next `ws-N` free in every project of a folder of several repositories.
    case nextFreeGroupName(options: GroupWorkspaceOptions, excluding: [String])
    /// Makes a workspace's worktree and copies its files, then runs its setup when `setup` asks for it; the answer is
    /// a stream of ``WorkspaceCreationLine``.
    case create(
        project: URL,
        layout: WorktreeLayout,
        options: WorkspaceOptions,
        preferences: ProjectPreferences,
        setup: CreationSetup? = nil
    )
    /// Makes the worktrees of a workspace of several repositories and copies their files; the answer is a stream of
    /// ``GroupCreationLine``.
    case createGroup(options: GroupWorkspaceOptions)
    /// Adds a project to a workspace of several repositories, then runs its setup when `setup` asks for it; the answer
    /// is a ``MadeWorkspace`` on a stream.
    case addGroupProject(project: GroupProjectOptions, group: WorkspaceGroup, place: Int, setup: CreationSetup? = nil)
    /// Gives blocks of ports to the worktrees whose markers have none; the answer is ``AssignedPorts``.
    case assignPorts(worktrees: [URL], project: URL, layout: WorktreeLayout)
    /// Changes a worktree's marker.
    case changeMarker(worktree: URL, change: MarkerChange)
    /// Gives the folder of a workspace of several repositories the root's own files; the answer is the
    /// ``FailedCopy`` list on a stream.
    case provideRootFiles(root: URL, folder: URL, leaving: [URL], preferences: ProjectPreferences)
    /// Links the root's files into the folder of a workspace of several repositories; the answer is the
    /// ``FailedCopy`` list on a stream.
    case linkRootFiles(root: URL, folder: URL, leaving: [URL], preferences: ProjectPreferences)
    /// The lines of a copy list a folder of several repositories without git refuses; the answer is a `[String]`.
    case refusedRootCopies(root: URL, projects: [URL], copy: [String], sync: [String], removedPresets: [String])
    /// Runs a setup, full setup or teardown; the answer is a stream of ``ScriptLine``.
    case runScript(request: ScriptRequest)
    /// Readies a teardown for the purge of a trashed worktree; the answer is ``ReadiedTeardown``.
    case readyTeardown(request: ScriptRequest, workspaceName: String)
    /// Runs a teardown Delete readied; the answer is a stream of ``ScriptLine``. `id` names the run, as a request's
    /// does.
    case runReadiedTeardown(id: UUID, teardown: TrashedWorktree.Teardown, folder: URL, limit: Duration?)
    /// Stops the run of a setup or teardown `id` names, with its process group; one that has not come yet is
    /// stopped as it comes.
    case stopScript(id: UUID)
    /// Whether a workspace's `.drakkar/workspace/` is what Drakkar last copied there; the answer is a `Bool`.
    case holdsCopiedDrakkarFolder(workspace: URL)
    /// Removes the `.drakkar/workspace/` Drakkar copied into the folder of a workspace without git.
    case removeCopiedDrakkarFolder(folder: URL)
    /// Runs the steps of a removal; the answer is a stream of ``RemovalLine``. `id` names the job, whose teardowns
    /// `workspace.script.stop` stops.
    case remove(
        id: UUID,
        steps: [RemovalStep],
        project: URL,
        preferences: ProjectPreferences,
        trash: TrashRequest?,
        projects: [String]?
    )
    /// An agent's Delete of its own workspace, which runs once the agent's turn is over; the answer is a
    /// ``DeleteAnswer``.
    case deleteAfterTurn(request: WorkspaceDeleteRequest)
    /// A Delete that runs now, as an agent asks for one of a workspace other than its own, or as the user confirmed it in
    /// the Delete dialog (``WorkspaceDeleteParams/confirmed``); the answer is a ``DeleteDone``.
    case delete(params: WorkspaceDeleteParams)
    /// What the user's Delete dialog of a workspace shows, read by the host; the answer is a ``DeleteFactsAnswer``. A
    /// change: the read carries the merged synced agent files to their base, as the removal would.
    case deleteFacts(request: WorkspaceDeleteRequest)
    /// What the Delete dialog of a workspace of several repositories shows, read by the host; the answer is a
    /// ``GroupDeleteFactsAnswer``.
    case groupDeleteFacts(request: GroupDeleteRequest)
    /// A Delete of a workspace of several repositories, as the user confirmed it or as an agent asks for it (its own
    /// goes once its turn is over); the answer is a ``GroupDeleteDone``.
    case groupDelete(params: GroupDeleteParams)
    /// What the client did when the host asked before a Delete it runs (``DeleteRetiring``); the answer is `Empty`.
    case deleteRetired(params: DeleteRetiredParams)
    /// What the Merge dialog of a workspace of one repository shows, read by the host; the answer is a
    /// ``MergeFactsAnswer``.
    case mergeFacts(request: MergeRequest)
    /// A Merge of a workspace of one repository, as the user confirmed it in the Merge dialog or as an agent asks for
    /// it, with the Delete after it; the answer is a ``MergeDone``.
    case merge(params: MergeParams)
    /// Stops the merge `id` names (``MergeParams/id``) up to right before git, or the one that comes with it: its
    /// asker no longer waits for it. A merge past that point goes on. The answer is `Empty`.
    case mergeStop(id: UUID)
    /// What the Merge dialog of a workspace of several repositories shows, read by the host; the answer is a
    /// ``GroupMergeFactsAnswer``.
    case groupMergeFacts(request: GroupMergeRequest)
    /// A Merge of a workspace of several repositories, every project or none, as the user confirmed it in the Merge
    /// dialog or as an agent asks for it, with the Delete after it; the answer is a ``GroupMergeDone``.
    case groupMerge(params: GroupMergeParams)
    /// Checks whether the agents' child workspaces the client names are merged into their parents and removes each
    /// that nothing there can be lost with, as Delete would, with Undo; the answer is a ``MergedChildrenAnswer``.
    case mergedChildren(request: MergedChildrenRequest)
    /// The workspaces the client's Review dialogs are open about and what it runs in them, in place of those it told
    /// before; the answer is `Empty`.
    case dialogs(params: WorkspaceDialogsParams)
    /// Moves trashed worktrees back; the answer is the ``RestoreFailure`` list on a stream.
    case restore(trashed: [TrashedWorktree])
    /// Erases trashed worktrees for good; the answer is a stream of ``PurgeLine``. `id` names the job, as for a
    /// removal.
    case purge(id: UUID, trashed: [TrashedWorktree], teardown: TeardownAtPurge)
    /// The trashed worktrees under a workspace root and in the repositories' own trash; the answer is the
    /// ``TrashedWorktree`` list on a stream.
    case trashed(root: URL?, projects: [URL])
    /// Keeps what a removal of the client trashed while its Undo is offered, then purges it; the answer is `Empty`.
    case keepTrashed(params: TrashKeepParams)
    /// Purges what the trash under a workspace root and of the repositories holds past its Undo; the answer is
    /// `Empty`, once it is done. It carries no `requestKey`: a repeat sweeps again by the same rules, which is harmless.
    case sweepTrash(root: URL?, projects: [URL])
    /// Removes the links to the root's files in the folder of a workspace of several repositories.
    case unlinkRootFiles(root: URL, folder: URL)
    /// Which of the paths are links to the root's files; the answer is a `[String]` on a stream.
    case rootLinks(paths: [String], folder: URL, root: URL)
    /// The names in the folder of a workspace of several repositories, links to the root left out; the answer is a
    /// `[String]`.
    case groupFolderEntries(folder: URL, root: URL)
    /// The root's entries a folder without git copied and holds unchanged; the answer is a `[String]`.
    case unchangedRootCopies(folder: URL)
    /// Removes the folder of a workspace whose root is no repository once empty; the answer is a `Bool`.
    case removeGroupFolderIfEmpty(folder: URL)
    /// The projects' copies in the folder of a subagent's copy of a workspace of several repositories; the answer
    /// is a `[URL]`.
    case groupCopyProjects(folder: URL)
    /// Removes the folder of a subagent's copy of a workspace of several repositories once only links are left;
    /// the answer is a `Bool`.
    case removeGroupCopyFolderIfOnlyLinks(folder: URL)
    /// The record of a copy's synced files; the answer is an ``AgentFilesRecord`` or `null` on a stream.
    case agentFilesRecord(copy: URL)
    /// Checks for a merge either way and carries the synced files when one happened; the answer is an
    /// ``AgentFilesCheck`` on a stream.
    case agentFilesCheck(copy: URL, base: AgentFilesBase, mergedTip: String?)
    /// Carries the synced files now; the answer is an ``AgentFilesCarry`` on a stream.
    case agentFilesCarry(direction: AgentFilesDirection, copy: URL, base: AgentFilesBase)
    /// Settles one open conflict in the copy; the answer is an ``AgentFilesCarry`` on a stream.
    case agentFilesResolve(conflict: AgentFileConflict, copy: URL, base: AgentFilesBase)
    /// Brings the base's edits of the paths into the copy; the answer is an ``AgentFilesCarry`` on a stream.
    case agentFilesJoin(paths: [String], copy: URL, base: AgentFilesBase)
    /// The changes on both sides since the snapshot; the answer is an ``AgentFilesReading`` on a stream.
    case agentFilesSummary(copy: URL)
    /// The copy's changes since the snapshot; the answer is the ``AgentFileChange`` list or `null` on a stream.
    case agentFilesCopyChanges(copy: URL)
    /// The three versions of one synced file; the answer is an ``AgentFileVersions`` or `null` on a stream.
    case agentFilesVersions(path: String, copy: URL)
    /// Writes the user's choices for synced files a merge stops on; the answer is the paths changed since, on a
    /// stream.
    case agentFilesResolveForMerge(resolutions: [AgentFileResolution], copy: URL, base: AgentFilesBase)
    /// The classified worktrees of a repository; the answer is an ``Inventory`` on a stream.
    case inventory(repository: URL, inRepositoryFolder: String, drakkarRoot: URL?)
    /// The workspaces of a project laid out before (`workspace.layout`), read from the disk; the answer is a
    /// ``WorkspaceList`` on a stream. The host follows the project from then on and tells each workspace that comes,
    /// changes or goes on the topic `workspaces` (``WorkspaceListEvent``).
    case list(project: URL)
    /// Lets go of a project the client listed, as when it closed it: the host stops following it once no client
    /// that listed it follows it; the answer is `Empty`.
    case unfollow(project: URL)
    /// Drops git's entry of a worktree whose folder is gone; the answer is ``ForgottenEntry``.
    case forgetEntry(gitdir: URL)
    /// What keeps each worktree busy; the answer is the ``BusyWorktree`` list.
    case busy(worktrees: [ClassifiedWorktree], own: DrakkarProcesses)
    /// Which of the processes still run; the answer is an `[Int32]`.
    case runningProcesses(pids: [Int32])
    /// Which of the processes carry the variable with one of the values; the answer is an `[Int32]`.
    case markedProcesses(pids: [Int32], variable: String, values: [String])
    /// Stops the processes that still carry the variable with one of the values; the answer is those still running,
    /// an `[Int32]`.
    case stopProcesses(pids: [Int32], variable: String, values: [String])
    /// The workspace run log of the host's projects; the answer is ``WorkspaceRuns`` on a stream.
    case runsLoad
    /// Changes the workspace run log.
    case runsChange(change: WorkspaceRunChange)
    /// The workspaces of several repositories the host keeps, in creation order; the answer is the
    /// ``WorkspaceGroup`` list on a stream.
    case groupsLoad
    /// Keeps and drops workspaces of several repositories, record by record; the topic `workspaces` tells the other
    /// clients, an event per record keyed by its id.
    case groupsChange(change: WorkspaceGroupsChange)

    // The wire keeps the in-repository folder under its former name.
    private enum LayoutCodingKeys: String, CodingKey {
        case project, root, isRepository
        case inRepositoryFolder = "legacyFolder"
    }

    private enum InventoryCodingKeys: String, CodingKey {
        case repository, drakkarRoot
        case inRepositoryFolder = "legacyFolder"
    }

    /// The method's name.
    package var method: String {
        switch self {
        case .settingsGet: "workspace.settings.get"
        case .settingsSave: "workspace.settings.save"
        case .excludeGet: "workspace.exclude.get"
        case .excludeEdit: "workspace.exclude.edit"
        case .copyMatches: "workspace.copyMatches"
        case .drakkarFolderFiles: "workspace.drakkarFolder.files"
        case .notCopied: "workspace.notCopied"
        case .visibleToGit: "workspace.visibleToGit"
        case .layout: "workspace.layout"
        case .nextFreeName: "workspace.nextFreeName"
        case .nextFreeGroupName: "workspace.nextFreeGroupName"
        case .create: "workspace.create"
        case .createGroup: "workspace.createGroup"
        case .addGroupProject: "workspace.addGroupProject"
        case .assignPorts: "workspace.assignPorts"
        case .changeMarker: "workspace.marker.change"
        case .provideRootFiles: "workspace.rootFiles.provide"
        case .linkRootFiles: "workspace.rootFiles.link"
        case .refusedRootCopies: "workspace.rootCopies.refused"
        case .runScript: "workspace.script.run"
        case .readyTeardown: "workspace.teardown.ready"
        case .runReadiedTeardown: "workspace.teardown.runReadied"
        case .stopScript: "workspace.script.stop"
        case .holdsCopiedDrakkarFolder: "workspace.drakkarFolder.isCopied"
        case .removeCopiedDrakkarFolder: "workspace.drakkarFolder.removeCopied"
        case .remove: "workspace.remove"
        case .deleteAfterTurn: "workspace.deleteAfterTurn"
        case .delete: "workspace.delete"
        case .deleteFacts: "workspace.delete.facts"
        case .groupDeleteFacts: "workspace.groupDelete.facts"
        case .groupDelete: "workspace.groupDelete"
        case .deleteRetired: "workspace.deleteAfterTurn.retired"
        case .mergeFacts: "workspace.merge.facts"
        case .merge: "workspace.merge"
        case .mergeStop: "workspace.merge.stop"
        case .groupMergeFacts: "workspace.groupMerge.facts"
        case .groupMerge: "workspace.groupMerge"
        case .dialogs: "workspace.dialogs"
        case .mergedChildren: "workspace.mergedChildren"
        case .restore: "workspace.trash.restore"
        case .purge: "workspace.trash.purge"
        case .trashed: "workspace.trash.list"
        case .keepTrashed: "workspace.trash.keep"
        case .sweepTrash: "workspace.trash.sweep"
        case .unlinkRootFiles: "workspace.rootFiles.unlink"
        case .rootLinks: "workspace.rootFiles.links"
        case .groupFolderEntries: "workspace.groupFolder.entries"
        case .unchangedRootCopies: "workspace.rootCopies.unchanged"
        case .removeGroupFolderIfEmpty: "workspace.groupFolder.removeIfEmpty"
        case .groupCopyProjects: "workspace.groupCopy.projects"
        case .removeGroupCopyFolderIfOnlyLinks: "workspace.groupCopy.removeIfOnlyLinks"
        case .agentFilesRecord: "workspace.agentFiles.record"
        case .agentFilesCheck: "workspace.agentFiles.check"
        case .agentFilesCarry: "workspace.agentFiles.carry"
        case .agentFilesResolve: "workspace.agentFiles.resolve"
        case .agentFilesJoin: "workspace.agentFiles.join"
        case .agentFilesSummary: "workspace.agentFiles.summary"
        case .agentFilesCopyChanges: "workspace.agentFiles.copyChanges"
        case .agentFilesVersions: "workspace.agentFiles.versions"
        case .agentFilesResolveForMerge: "workspace.agentFiles.resolveForMerge"
        case .inventory: "workspace.inventory"
        case .list: "workspace.list"
        case .unfollow: "workspace.unfollow"
        case .forgetEntry: "workspace.forgetEntry"
        case .busy: "workspace.busy"
        case .runningProcesses: "workspace.processes.running"
        case .markedProcesses: "workspace.processes.marked"
        case .stopProcesses: "workspace.processes.stop"
        case .runsLoad: "workspace.runs.load"
        case .runsChange: "workspace.runs.change"
        case .groupsLoad: "workspace.groups.load"
        case .groupsChange: "workspace.groups.change"
        }
    }

    /// Whether the call changes the disk: it carries a `requestKey`, and the host runs it once.
    package var changesState: Bool {
        switch self {
        case .settingsSave, .excludeEdit, .create, .createGroup, .addGroupProject, .assignPorts, .changeMarker,
            .provideRootFiles,
            .linkRootFiles, .runScript, .readyTeardown, .runReadiedTeardown, .stopScript, .removeCopiedDrakkarFolder,
            .runsChange, .groupsChange,
            .remove, .deleteAfterTurn, .delete, .deleteFacts, .groupDelete, .merge, .groupMerge, .mergedChildren,
            .restore, .purge,
            .keepTrashed,
            .unlinkRootFiles,
            .removeGroupFolderIfEmpty,
            .removeGroupCopyFolderIfOnlyLinks, .agentFilesCheck, .agentFilesCarry, .agentFilesResolve, .agentFilesJoin,
            .agentFilesResolveForMerge, .forgetEntry, .stopProcesses:
            true
        case .settingsGet, .excludeGet, .copyMatches, .drakkarFolderFiles, .notCopied, .visibleToGit, .layout,
            .nextFreeName, .nextFreeGroupName,
            .holdsCopiedDrakkarFolder, .runsLoad, .groupsLoad, .trashed, .rootLinks, .groupFolderEntries,
            .unchangedRootCopies,
            .groupCopyProjects, .agentFilesRecord, .agentFilesSummary, .agentFilesCopyChanges, .agentFilesVersions,
            .refusedRootCopies, .inventory, .list, .unfollow, .busy, .runningProcesses, .markedProcesses,
            .deleteRetired, .dialogs, .sweepTrash, .groupDeleteFacts, .mergeFacts, .mergeStop, .groupMergeFacts:
            false
        }
    }
}

/// A line of the stream that answers a creation: what it tells while it runs, then how it ended, the stream's last.
package enum CreationLine<Event: Codable & Sendable, Outcome: Codable & Sendable, Failure: Codable & Sendable>:
    Codable, Sendable
{
    case event(Event)
    case done(Outcome)
    case failed(Failure)
}

/// A line of the answer to `workspace.create`.
package typealias WorkspaceCreationLine = CreationLine<WorkspaceCreationEvent, MadeWorkspace, WorktreeError>
/// A line of the answer to `workspace.createGroup`.
package typealias GroupCreationLine = CreationLine<GroupCreationEvent, PreparedGroup, GroupCreationError>

/// A line of the answer to `workspace.script.run` and `workspace.teardown.runReadied`.
package typealias ScriptLine = CreationLine<ScriptEvent, ScriptAnswer, Never>

/// A line of the answer to `workspace.remove`: the removal tells nothing while it runs.
package typealias RemovalLine = CreationLine<Never, RemovalResult, Never>
/// A line of the answer to `workspace.trash.purge`.
package typealias PurgeLine = CreationLine<Never, PurgeResult, Never>

/// The setup `workspace.create` or `workspace.addGroupProject` runs once the worktree is made, with the variables of a
/// workspace just made and the call's project and preferences.
package struct CreationSetup: Codable, Hashable, Sendable {
    /// Names the run, which `workspace.script.stop` stops, as ``ScriptRequest/id`` does.
    package var id: UUID
    /// The projects of the workspace of several repositories a project is added to, for `$DRAKKAR_PROJECTS`; `nil` for
    /// a workspace of one.
    package var projects: [String]?

    package init(id: UUID, projects: [String]? = nil) {
        self.id = id
        self.projects = projects
    }
}

/// What a run of a setup or teardown tells while it runs.
package enum ScriptEvent: Codable, Hashable, Sendable {
    /// The command is about to start: nothing keeps it from running.
    case started(command: String)
}

/// How a run of a setup or teardown ended.
package struct ScriptAnswer: Codable, Hashable, Sendable {
    /// The run, `nil` when the project has no such command.
    package var ran: RanScript?

    package init(ran: RanScript?) {
        self.ran = ran
    }
}

/// The answer to `workspace.assignPorts`: the blocks given, by worktree.
package struct AssignedPorts: Codable, Hashable, Sendable {
    package var worktree: URL
    package var ports: PortBlock

    package init(worktree: URL, ports: PortBlock) {
        self.worktree = worktree
        self.ports = ports
    }
}

/// The answer to `workspace.forgetEntry`.
package struct ForgottenEntry: Codable, Hashable, Sendable {
    /// Why the entry stays, `nil` once it is dropped.
    package var refusal: WorktreeEntryError?

    package init(refusal: WorktreeEntryError?) {
        self.refusal = refusal
    }
}

/// A worktree of the answer to `workspace.busy`, with what keeps it busy.
package struct BusyWorktree: Codable, Hashable, Sendable {
    /// The worktree's path as asked.
    package var worktree: URL
    package var reasons: [BusyReason]

    package init(worktree: URL, reasons: [BusyReason]) {
        self.worktree = worktree
        self.reasons = reasons
    }
}

/// The answer to `workspace.settings.save`.
package struct WorkspaceSettingsSaved: Codable, Hashable, Sendable {
    /// The bytes of `workspace.json` after the write, `nil` when it deleted the file.
    package var written: Data?

    package init(written: Data?) {
        self.written = written
    }
}

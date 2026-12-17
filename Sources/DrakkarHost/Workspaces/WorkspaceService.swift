import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `workspace.*` group: the projects' workspaces on the host's disk and the files of their settings.
struct WorkspaceService: CallService {
    let settings: WorkspaceSettingsDisk
    /// The workspaces of several repositories the host keeps.
    let groups: WorkspaceGroupStore
    let maker: DiskWorkspaceMaker
    /// Carries the synced files of the host's copies.
    let agentFiles: AgentFilesSync
    /// The last runs of the projects' setup and teardown.
    let runLog: WorkspaceRunFile
    /// Lists and forgets the repositories' worktrees.
    let inventory: DiskWorktreeInventory
    /// The projects' lists of workspaces, which the host follows once listed.
    let lists: WorkspaceLists
    /// The agents' edit scopes, which know the folders without git laid out and the workspaces being created.
    let scopes: EditScopes
    /// What keeps worktrees busy and what agents left running there.
    let processes: MachineProcesses
    /// How far the work of the workspaces agents created is, for their projects' lists.
    let work: WorkspaceWorkSource
    /// The engine, which keeps the Deletes agents defer to the end of their turns.
    let deletes: WorkspaceDeleteSource
    /// The engine's background work: a job runs there to its end apart from its call.
    let background: TaskBag
    /// The setup and teardown going on, for a stop.
    let runs = ScriptRuns()

    var group: String { "workspace" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(WorkspaceCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .settingsGet, .settingsSave, .excludeGet, .excludeEdit, .copyMatches, .drakkarFolderFiles, .notCopied,
            .visibleToGit:
            return try await files(request, call: call)
        case .create(let project, let layout, let options, let preferences, let setup):
            return create(options, in: project, layout: layout, preferences: preferences, setup: setup)
        case .runScript, .readyTeardown, .runReadiedTeardown, .stopScript, .holdsCopiedDrakkarFolder,
            .removeCopiedDrakkarFolder:
            return try await script(request)
        case .remove, .restore, .purge, .trashed, .keepTrashed, .sweepTrash, .deleteAfterTurn, .delete, .deleteFacts,
            .groupDeleteFacts, .groupDelete, .deleteRetired, .dialogs, .mergeFacts, .merge, .mergeStop,
            .groupMergeFacts, .groupMerge, .mergedChildren:
            return try await delete(request, call: call)
        case .provideRootFiles, .linkRootFiles, .refusedRootCopies, .unlinkRootFiles, .rootLinks, .groupFolderEntries,
            .unchangedRootCopies, .removeGroupFolderIfEmpty, .groupCopyProjects,
            .removeGroupCopyFolderIfOnlyLinks:
            return try await rootFiles(request)
        case .agentFilesRecord, .agentFilesCheck, .agentFilesSummary, .agentFilesCopyChanges, .agentFilesVersions,
            .agentFilesCarry, .agentFilesResolve, .agentFilesJoin, .agentFilesResolveForMerge:
            return try await request.changesState ? syncedChange(request) : syncedRead(request)
        case .runsLoad, .runsChange, .groupsLoad, .groupsChange:
            return try await kept(request, call: call)
        case .inventory, .list, .unfollow, .forgetEntry, .busy, .runningProcesses, .markedProcesses, .stopProcesses:
            return try await worktrees(request, call: call)
        default:
            return try await make(request)
        }
    }

    /// Answers a call of a removal or its trash, or of the Deletes the engine runs at its agents' ends of turns.
    private func delete(_ request: WorkspaceCall, call: HostCall) async throws -> CallReply {
        switch request {
        case .deleteAfterTurn(let asked):
            return .value(try await deletes.engine().delete(asked))
        case .delete(let params):
            return .value(try await deletes.engine().deleteNow(params, origin: call.origin))
        case .deleteFacts(let asked):
            return .value(try await deletes.engine().deleteFacts(asked))
        case .groupDeleteFacts(let asked):
            return .value(try await deletes.engine().groupDeleteFacts(asked))
        case .groupDelete(let params):
            return .value(try await deletes.engine().groupDelete(params, origin: call.origin))
        case .mergeFacts, .merge, .mergeStop, .groupMergeFacts, .groupMerge, .mergedChildren:
            return try await merge(request, call: call)
        case .deleteRetired, .dialogs:
            // The engine answers them itself as their frames come (``HostEngine/answersDeleteWord(_:_:_:of:on:)``).
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "answered by the engine")
        case .keepTrashed(let params):
            let undo = params.undoSeconds.map(EngineTrash.clientUndo(seconds:))
            try await deletes.engine().deleter.trash.keep(params.records, batch: params.batch, undo: undo)
            return .value(Empty())
        case .sweepTrash(let root, let projects):
            try await deletes.engine().deleter.trash.sweep(root: root, projects: projects)
            return .value(Empty())
        default:
            return try await removal(request)
        }
    }

    /// Answers a call of the Merge the engine runs.
    private func merge(_ request: WorkspaceCall, call: HostCall) async throws -> CallReply {
        switch request {
        case .mergeFacts(let asked):
            return .value(try await deletes.engine().mergeFacts(asked))
        case .merge(let params):
            return .value(try await deletes.engine().merge(params, origin: call.origin))
        case .mergeStop(let id):
            try deletes.engine().mergeStops.stop(id)
            return .value(Empty())
        case .groupMergeFacts(let asked):
            return .value(try await deletes.engine().groupMergeFacts(asked))
        case .groupMerge(let params):
            return .value(try await deletes.engine().groupMerge(params, origin: call.origin))
        case .mergedChildren(let asked):
            return .value(try await deletes.engine().mergedChildren(asked))
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of the Merge")
        }
    }

    /// Answers a call that reads the synced files of a copy; every answer comes on a stream, as files of any size may
    /// be in it.
    private func syncedRead(_ request: WorkspaceCall) async throws -> CallReply {
        let sync = agentFiles
        switch request {
        case .agentFilesRecord(let copy):
            return .streamed(await sync.record(of: copy))
        case .agentFilesSummary(let copy):
            return .streamed(await sync.summary(of: copy))
        case .agentFilesCopyChanges(let copy):
            do throws(AgentFilesError) {
                return .streamed(try await sync.copyChanges(of: copy))
            } catch {
                throw HostError.agentFiles(error)
            }
        case .agentFilesVersions(let path, let copy):
            return .streamed(await sync.versions(of: path, copy: copy))
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a read of the synced files")
        }
    }

    /// Answers a check or a carry of the synced files of a copy, its answer on a stream.
    private func syncedChange(_ request: WorkspaceCall) async throws -> CallReply {
        let sync = agentFiles
        do throws(AgentFilesError) {
            switch request {
            case .agentFilesCheck(let copy, let base, let mergedTip):
                return .streamed(await sync.check(copy, base: base, mergedTip: mergedTip))
            case .agentFilesCarry(let direction, let copy, let base):
                return .streamed(try await sync.carry(direction, copy: copy, base: base))
            case .agentFilesResolve(let conflict, let copy, let base):
                return .streamed(try await sync.resolve(conflict, copy: copy, base: base))
            case .agentFilesJoin(let paths, let copy, let base):
                return .streamed(try await sync.joinIntoCopy(paths, copy: copy, base: base))
            case .agentFilesResolveForMerge(let resolutions, let copy, let base):
                return .streamed(try await sync.resolveForMerge(resolutions, copy: copy, base: base))
            default:
                break
            }
        } catch {
            throw HostError.agentFiles(error)
        }
        throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a carry of the synced files")
    }

    /// Answers a call that lists a project's workspaces and follows them for the caller, or lets them go.
    private func following(_ request: WorkspaceCall, call: HostCall) async throws -> CallReply {
        switch request {
        case .list(let project):
            let inventory = try await listed(project, origin: call.origin)
            return .streamed(WorkspaceList(inventory: inventory, work: await work.status(of: project)))
        case .unfollow(let project):
            await lists.unfollow(project, origin: call.origin)
            return .value(Empty())
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of the lists")
        }
    }

    /// Answers a call that lists or forgets worktrees, or asks what keeps them busy.
    private func worktrees(_ request: WorkspaceCall, call: HostCall) async throws -> CallReply {
        switch request {
        case .list, .unfollow:
            return try await following(request, call: call)
        case .inventory(let repository, let inRepositoryFolder, let drakkarRoot):
            do {
                return .streamed(
                    try await inventory.inventory(
                        of: repository,
                        inRepositoryFolder: inRepositoryFolder,
                        drakkarRoot: drakkarRoot
                    )
                )
            } catch let error as GitError {
                throw HostError.git(error)
            }
        case .forgetEntry(let gitdir):
            do {
                try await inventory.forgetEntry(gitdir: gitdir)
                return .value(ForgottenEntry(refusal: nil))
            } catch let error as WorktreeEntryError {
                return .value(ForgottenEntry(refusal: error))
            }
        case .busy(let worktrees, let own):
            let busy = await processes.busyReasons(of: worktrees, own: own)
            return .value(
                worktrees.map { BusyWorktree(worktree: $0.worktree.path, reasons: busy[$0.worktree.path] ?? []) }
            )
        case .runningProcesses(let pids):
            return .value(await processes.runningProcesses(among: Set(pids)).sorted())
        case .markedProcesses(let pids, let variable, let values):
            return .value(await processes.marked(among: Set(pids), carrying: variable, oneOf: Set(values)).sorted())
        case .stopProcesses(let pids, let variable, let values):
            return .value(await processes.stop(Set(pids), carrying: variable, oneOf: Set(values)).sorted())
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of the worktrees")
        }
    }

    /// Answers a call of what the host keeps of its projects' workspaces: the run log, and the workspaces of several
    /// repositories, whose change tells the other clients each record it touched, on the topic `workspaces` under the
    /// record's id.
    private func kept(_ request: WorkspaceCall, call: HostCall) async throws -> CallReply {
        switch request {
        case .runsLoad:
            return .streamed(await runLog.load())
        case .runsChange(let change):
            await runLog.change(change)
            return .value(Empty())
        case .groupsLoad:
            return .streamed(await groups.load())
        case .groupsChange(let change):
            await groups.apply(change)
            for id in change.put.map(\.id) + change.removed {
                call.changed(.workspaces, key: id.uuidString, naming: true)
            }
            return .value(Empty())
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of what the host keeps")
        }
    }

    /// Answers a call of a removal or the trash.
    private func removal(_ request: WorkspaceCall) async throws -> CallReply {
        let maker = maker
        switch request {
        case .remove(let id, let steps, let project, let preferences, let trash, let projects):
            return job(id, RemovalLine.self) { teardowns in
                let context = RemovalContext(
                    project: project,
                    preferences: preferences,
                    projects: projects,
                    teardowns: teardowns
                )
                return await maker.remove(plan: steps, in: context, trash: trash)
            }
        // The keeper of the trash runs a client's purge and Undo: its timers and sweeps leave those entries alone.
        case .purge(let id, let trashed, let teardown):
            let trash = try deletes.engine().deleter.trash
            return job(id, PurgeLine.self) { await trash.purge(trashed, teardown: teardown, runs: $0) }
        case .restore(let trashed):
            let trash = try deletes.engine().deleter.trash
            return .streamed(await trash.restore(trashed))
        case .trashed(let root, let projects):
            return .streamed(await maker.trashedWorktrees(root: root, projects: projects))
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of the removal")
        }
    }

    /// Answers a call of the root's files in the folder of a workspace of several repositories, its links and copies, or
    /// hands one of the folder itself to ``groupFolder(_:)``.
    private func rootFiles(_ request: WorkspaceCall) async throws -> CallReply {
        let maker = maker
        switch request {
        case .provideRootFiles(let root, let folder, let leaving, let preferences):
            return .streamed(
                await maker.provideRootFiles(root, into: folder, leaving: leaving, preferences: preferences)
            )
        case .refusedRootCopies(let root, let projects, let copy, let sync, let removedPresets):
            return .value(
                await maker.refusedRootCopies(
                    of: root,
                    projects: projects,
                    copy: copy,
                    sync: sync,
                    removedPresets: removedPresets
                )
            )
        case .linkRootFiles(let root, let folder, let leaving, let preferences):
            return .streamed(
                try await made {
                    try await maker.linkRootFiles(root, into: folder, leaving: leaving, preferences: preferences)
                }
            )
        case .unlinkRootFiles(let root, let folder):
            try await made { try await maker.unlinkRootFiles(root, in: folder) }
            return .value(Empty())
        case .rootLinks(let paths, let folder, let root):
            return .streamed(await maker.rootLinks(among: paths, in: folder, root: root).sorted())
        default:
            return try await groupFolder(request)
        }
    }

    /// Answers a call that reads or takes apart the folder of a workspace of several repositories.
    private func groupFolder(_ request: WorkspaceCall) async throws -> CallReply {
        let maker = maker
        switch request {
        case .groupFolderEntries(let folder, let root):
            return .value(try await made { try await maker.groupFolderEntries(folder, root: root) })
        case .unchangedRootCopies(let folder):
            return .value(await maker.unchangedRootCopies(in: folder))
        case .removeGroupFolderIfEmpty(let folder):
            return .value(try await made { try await maker.removeGroupFolderIfEmpty(folder) })
        case .groupCopyProjects(let folder):
            return .value(await maker.groupCopyProjects(in: folder))
        case .removeGroupCopyFolderIfOnlyLinks(let folder):
            return .value(try await made { try await maker.removeGroupCopyFolderIfOnlyLinks(folder) })
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of a workspace's folder")
        }
    }

    /// Starts a removal or a purge as the job `id` names and answers with the stream that follows it.
    ///
    /// The job runs to its end apart from the call; `workspace.script.stop` stops only its teardowns. The reply a
    /// repeat of the call gets follows the same job.
    private func job<Outcome: Codable & Sendable>(
        _ id: UUID,
        _ line: CreationLine<Never, Outcome, Never>.Type,
        _ body: @escaping @Sendable (TeardownRuns) async -> Outcome
    ) -> CallReply {
        let job = CreationJob<CreationLine<Never, Outcome, Never>>()
        let runs = runs
        background.run {
            let outcome = await body(.parts(of: id, in: runs))
            runs.end(id)
            job.end(with: .done(outcome))
        }
        return .live { await job.follow(into: $0) }
    }

    /// Answers a call of the setup and teardown of a workspace.
    private func script(_ request: WorkspaceCall) async throws -> CallReply {
        let maker = maker
        switch request {
        case .runScript(let script):
            let engine = try? deletes.engine()
            return run(script.id) { job in
                // The engine counted the run as its call came (``HostEngine/noteScriptRun(_:_:)``).
                await Self.runClientScript(script, maker: maker, engine: engine) {
                    job.keep(.event(.started(command: $0)))
                }
            }
        case .runReadiedTeardown(let id, let teardown, let folder, let limit):
            return run(id) { _ in await maker.runReadied(teardown, in: folder, limit: limit) }
        case .readyTeardown(let script, let workspaceName):
            return .value(await maker.readyTeardown(script, workspaceName: workspaceName))
        case .stopScript(let id):
            runs.stop(id)
            return .value(Empty())
        case .holdsCopiedDrakkarFolder(let workspace):
            return .value(try await made { try await maker.holdsCopiedDrakkarFolder(workspace) })
        case .removeCopiedDrakkarFolder(let folder):
            try await made { try await maker.removeCopiedDrakkarFolder(in: folder) }
            return .value(Empty())
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of the scripts")
        }
    }

    /// Runs a setup, full setup or teardown a client asked for, which the engine counts as running till it ends: its
    /// tools and Delete know it, as the window knows its own.
    private static func runClientScript(
        _ request: ScriptRequest,
        maker: DiskWorkspaceMaker,
        engine: HostEngine?,
        started: @escaping @Sendable (String) -> Void
    ) async -> RanScript? {
        await engine?.clientScript(request, running: true)
        let ran = await maker.run(request, started: started)
        await engine?.clientScript(request, running: false)
        return ran
    }

    /// Starts the run `id` names and answers with the stream that follows it.
    ///
    /// The run goes on to its end apart from the call, unless `workspace.script.stop` stops it: the reply a repeat of
    /// the call gets follows the same run.
    private func run(
        _ id: UUID,
        _ body: @escaping @Sendable (CreationJob<ScriptLine>) async -> RanScript?
    ) -> CallReply {
        let job = CreationJob<ScriptLine>()
        runs.start(id, in: background) {
            job.end(with: .done(ScriptAnswer(ran: await body(job))))
        }
        return .live { await job.follow(into: $0) }
    }

    /// Answers a call that reads or changes the files of a project's settings: `workspace.json`, `info/exclude`,
    /// `.drakkar/workspace/` and what the copy list finds.
    private func files(_ request: WorkspaceCall, call: HostCall) async throws -> CallReply {
        switch request {
        case .settingsGet(let project, let copyListFiles):
            return .streamed(await settings.files(of: project, copyListFiles: copyListFiles))
        case .settingsSave(let project, let write):
            let written: Data?
            do {
                written = try await settings.write(write, in: project)
            } catch {
                throw HostError.workspaceFiles(error)
            }
            call.changed(.workspaces, key: project.path(percentEncoded: false), naming: true)
            return .value(WorkspaceSettingsSaved(written: written))
        case .excludeGet(let file):
            return .value(await settings.excludedDrakkarFolder(excludeFile: file))
        case .excludeEdit(let file, let edit):
            do {
                try await settings.edit(edit, excludeFile: file)
            } catch {
                throw HostError.workspaceFiles(error)
            }
            return .value(Empty())
        default:
            return try await checkout(request)
        }
    }

    /// Answers a call that reads what a project's main checkout holds for its workspace settings.
    private func checkout(_ request: WorkspaceCall) async throws -> CallReply {
        switch request {
        case .copyMatches(let project, let patterns):
            return .value(await settings.copyMatches(patterns, in: project))
        case .drakkarFolderFiles(let project):
            return .streamed(await settings.drakkarFolderFiles(in: project))
        case .notCopied(let project, let copy):
            return .value(await settings.notCopied(in: project, copy: copy))
        case .visibleToGit(let project, let paths):
            return .value(await settings.visibleToGit(paths, in: project).sorted())
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of the files")
        }
    }

    /// Answers a call that reads or changes what the maker owns, but the creation of one workspace.
    private func make(_ request: WorkspaceCall) async throws -> CallReply {
        switch request {
        case .settingsGet, .settingsSave, .excludeGet, .excludeEdit, .copyMatches, .drakkarFolderFiles, .notCopied,
            .visibleToGit, .create, .runScript, .readyTeardown, .runReadiedTeardown, .stopScript,
            .holdsCopiedDrakkarFolder, .removeCopiedDrakkarFolder, .runsLoad, .runsChange, .groupsLoad, .groupsChange,
            .remove, .deleteAfterTurn, .delete, .deleteFacts, .groupDeleteFacts, .groupDelete, .deleteRetired, .dialogs,
            .mergeFacts, .merge, .mergeStop, .groupMergeFacts, .groupMerge, .mergedChildren,
            .restore, .purge,
            .trashed, .keepTrashed, .sweepTrash, .unlinkRootFiles,
            .rootLinks, .provideRootFiles, .linkRootFiles, .refusedRootCopies, .groupFolderEntries,
            .unchangedRootCopies, .removeGroupFolderIfEmpty,
            .groupCopyProjects, .removeGroupCopyFolderIfOnlyLinks, .agentFilesRecord, .agentFilesCheck,
            .agentFilesCarry,
            .agentFilesResolve, .agentFilesJoin, .agentFilesSummary, .agentFilesCopyChanges, .agentFilesVersions,
            .agentFilesResolveForMerge, .inventory, .list, .unfollow, .forgetEntry, .busy, .runningProcesses,
            .markedProcesses,
            .stopProcesses:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of the maker")
        case .createGroup(let options):
            return createGroup(options)
        case .layout(let project, let root, let inRepositoryFolder, let isRepository):
            let layout = try await made {
                try await maker.layout(
                    for: project,
                    root: root,
                    inRepositoryFolder: inRepositoryFolder,
                    isRepository: isRepository
                )
            }
            if isRepository {
                await lists.laidOut(project, as: layout)
                let engine = try? deletes.engine()
                engine?.sweepTrash(of: project, layout: layout)
                await engine?.scheduleMergedChildren(laidOut: project)
            } else {
                scopes.laidOut(folder: project, as: layout)
            }
            // Its agents load the plugins of its flow with or without a client.
            await (try? deletes.engine())?.linkFlowPlugins(ofProject: project)
            return .value(layout)
        case .nextFreeName(let project, let layout, let excluding):
            return .value(
                try await made { try await maker.nextFreeName(in: project, layout: layout, excluding: Set(excluding)) }
            )
        case .nextFreeGroupName(let options, let excluding):
            return .value(try await made { try await maker.nextFreeGroupName(in: options, excluding: Set(excluding)) })
        case .addGroupProject(let project, let group, let place, let setup):
            return .streamed(try await addGroupProject(project, to: group, place: place, setup: setup))
        case .assignPorts(let worktrees, let project, let layout):
            let given = await maker.assignPorts(to: worktrees, in: project, layout: layout)
            return .value(
                worktrees.compactMap { worktree in given[worktree].map { AssignedPorts(worktree: worktree, ports: $0) }
                }
            )
        case .changeMarker(let worktree, let change):
            try await made { try await maker.changeMarker(of: worktree, change) }
            return .value(Empty())
        }
    }

    /// Starts a creation of one workspace, with its setup when `setup` asks for it, and answers with the stream that
    /// follows it.
    ///
    /// The creation and its setup run to their end apart from the call: the reply a repeat of the call gets follows
    /// the same run. `workspace.script.stop` with the setup's id stops only the setup.
    private func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        setup: CreationSetup?
    ) -> CallReply {
        let job = CreationJob<WorkspaceCreationLine>()
        let maker = maker
        let made = MadeFolders(scopes: scopes)
        let engine = try? deletes.engine()
        let runs = runs
        background.run {
            let prepared: PreparedWorkspace
            do {
                let tell: @Sendable (WorkspaceCreationEvent) -> Void = { event in
                    switch event {
                    case .added(let workspace):
                        // Known as a child of the agent that asked before the answer reaches it, and so before its
                        // end of turn.
                        let creation = EditScopes.Creation(
                            project: project,
                            folder: workspace.path,
                            branch: workspace.branch,
                            createdBy: options.createdBy,
                            pane: options.paneID,
                            session: options.sessionID
                        )
                        made.add(workspace.path, as: creation)
                        job.keep(.event(event))
                    case .copied: job.progress(.event(event))
                    case .setupStarted: job.keep(.event(event))
                    }
                }
                prepared = try await maker.create(
                    options,
                    in: project,
                    layout: layout,
                    preferences: preferences,
                    events: tell
                )
            } catch {
                made.end()
                job.end(with: .failed(DiskWorkspaceMaker.worktreeError(error)))
                return
            }
            guard let setup else {
                made.end()
                job.end(with: .done(MadeWorkspace(prepared: prepared)))
                return
            }
            let request = ScriptRequest(
                id: setup.id,
                script: .setup,
                workspace: prepared.workspace.path,
                project: project,
                preferences: preferences,
                variables: .given(name: prepared.workspace.name, ports: prepared.ports, groupPorts: nil, projects: nil)
            )
            // Counted as running before it stops being created: no call in between finds the workspace idle.
            await engine?.clientScriptCame(request)
            made.end()
            let ran = await runs.part(of: setup.id) {
                await Self.runClientScript(request, maker: maker, engine: engine) {
                    job.keep(.event(.setupStarted(command: $0)))
                }
            }
            runs.end(setup.id)
            job.end(with: .done(MadeWorkspace(prepared: prepared, setup: MadeSetup(ran: ran))))
        }
        return .live { await job.follow(into: $0) }
    }

    /// Adds a project to a workspace of several repositories, then runs its setup when `setup` asks for it.
    ///
    /// `workspace.script.stop` with the setup's id stops only the setup.
    private func addGroupProject(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        setup: CreationSetup?
    ) async throws -> MadeWorkspace {
        let maker = maker
        let prepared = try await made { try await maker.addGroupProject(project, to: group, place: place) }
        guard let setup else { return MadeWorkspace(prepared: prepared) }
        let request = ScriptRequest(
            id: setup.id,
            script: .setup,
            workspace: prepared.workspace.path,
            project: project.project,
            preferences: project.preferences,
            variables: .given(
                name: group.name,
                ports: prepared.ports,
                groupPorts: prepared.groupPorts,
                projects: setup.projects
            )
        )
        let engine = try? deletes.engine()
        let ran = await runs.part(of: setup.id) {
            await Self.runClientScript(request, maker: maker, engine: engine) { _ in }
        }
        runs.end(setup.id)
        return MadeWorkspace(prepared: prepared, setup: MadeSetup(ran: ran))
    }

    /// Starts a creation of a workspace of several repositories and answers with the stream that follows it.
    private func createGroup(_ options: GroupWorkspaceOptions) -> CallReply {
        let job = CreationJob<GroupCreationLine>()
        let maker = maker
        let made = MadeFolders(scopes: scopes)
        background.run {
            do throws(GroupCreationError) {
                let prepared = try await maker.createGroup(options) { event in
                    switch event {
                    case .added(let folder):
                        // A child of the agent that asked from the answer that tells it so, as a workspace of one
                        // repository: the host's groups have it only once a client puts it there.
                        let creation = EditScopes.Creation(
                            project: options.root,
                            folder: folder,
                            createdBy: options.createdBy,
                            pane: options.paneID,
                            session: options.sessionID,
                            isGroup: true
                        )
                        made.add(folder, as: creation)
                        job.keep(.event(event))
                    case .copied: job.progress(.event(event))
                    }
                }
                made.end()
                job.end(with: .done(prepared))
            } catch {
                // No client puts a group that was not made: nothing would let go of its creation.
                made.end(forgetting: true)
                job.end(with: .failed(error))
            }
        }
        return .live { await job.follow(into: $0) }
    }

    /// Reads a project's list of workspaces, a failure of git as the `HostError` a client reads back.
    private func listed(_ project: URL, origin: String) async throws -> Inventory {
        do {
            return try await lists.list(project, origin: origin)
        } catch let error as GitError {
            throw HostError.git(error)
        }
    }

    /// Runs a call of the maker, its failure as the `HostError` a client reads back as it was thrown.
    private func made<Value>(_ body: () async throws -> Value) async throws -> Value {
        do {
            return try await body()
        } catch let error as GitError {
            throw HostError.git(error)
        } catch {
            throw HostError.worktree(DiskWorkspaceMaker.worktreeError(error))
        }
    }
}

/// Where a project's list reads how far the work of the workspaces agents created is: the engine's last count, once
/// the engine follows it.
final class WorkspaceWorkSource: Sendable {
    private struct Read {
        let call: @Sendable (URL) async -> [WorkspaceWorkStatus]
    }

    private let read = Mutex<Read?>(nil)

    /// Reads the work of a project's workspaces with `read` from now on.
    func follow(_ read: @escaping @Sendable (_ project: URL) async -> [WorkspaceWorkStatus]) {
        self.read.withLock { $0 = Read(call: read) }
    }

    /// How far the work of each workspace an agent created in `project` is; `nil` before the engine follows.
    func status(of project: URL) async -> [WorkspaceWorkStatus]? {
        guard let read = read.withLock({ $0 }) else { return nil }
        return await read.call(project)
    }
}

/// The engine as `workspace.deleteAfterTurn` and the calls that follow it reach it: it keeps the Deletes, what clients told of
/// their dialogs and their answers.
final class WorkspaceDeleteSource: Sendable {
    private struct Reach {
        let call: @Sendable () -> HostEngine?
    }

    private let reach = Mutex<Reach?>(nil)

    /// Reaches the engine through `reach` from now on.
    func follow(_ reach: @escaping @Sendable () -> HostEngine?) {
        self.reach.withLock { $0 = Reach(call: reach) }
    }

    /// The engine.
    ///
    /// - Throws: `HostError.offline` before the engine follows or once it is gone.
    func engine() throws(HostError) -> HostEngine {
        guard let engine = reach.withLock({ $0 })?.call() else { throw HostError.offline }
        return engine
    }
}

/// The folders one creation made, which the edit scopes count as being created until the creation ends.
final class MadeFolders: Sendable {
    private let scopes: EditScopes
    private let folders = Mutex<[URL]>([])

    init(scopes: EditScopes) {
        self.scopes = scopes
    }

    func add(_ folder: URL, as creation: EditScopes.Creation? = nil) {
        folders.withLock { $0.append(folder) }
        scopes.creating(folder, as: creation)
    }

    /// Ends the creation: none of its folders is being created any more; `forgetting` forgets what they are too.
    func end(forgetting: Bool = false) {
        let made = folders.withLock { folders in
            defer { folders = [] }
            return folders
        }
        for folder in made {
            scopes.created(folder)
            if forgetting { scopes.forgetCreation(PathKey.normalized(folder)) }
        }
    }
}

import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One task of a `create_workspaces` call in a folder of several repositories, its name checked.
private struct GroupChildPlan: Sendable {
    var name: String
    var branch: String
    var task: String
    var backlogTask: Int?
    var agent: AgentKind?
    var model: String?
    /// The projects it takes, `nil` with ``refusal``.
    var options: GroupWorkspaceOptions?
    /// Why it gets no workspace, `nil` when it goes on.
    var refusal: String?

    mutating func rename(_ name: String, type: Substring) {
        self.name = name
        branch = type + name
        options?.name = name
        options?.branch = branch
    }
}

/// A project added to a workspace of several repositories.
struct AddedGroupProject: Sendable {
    let member: WorkspaceGroup.Member
    /// The record with the project in it.
    let group: WorkspaceGroup
    /// Its setup's run, `nil` for a project without a setup.
    let setup: WorkspaceCommandRun?
}

// `create_workspaces` and `add_workspace_project` of a server's agent in a folder of several repositories, as the
// Mac's window makes them for its own (`WorkspaceCreation+GroupChildren`, `WorkspaceGroups+Records`,
// `WorkspaceSetups+GroupApproval`): each workspace is a folder with a worktree of every project its task names on one
// branch, and a record the engine keeps and tells its clients of. Each project's setup runs in its worktree, in the
// folder's order, by the Mac's settings of that project; one waiting for "Run this setup?" holds the agent until the
// user answers on the Mac. The agent starts in the workspace's folder.
extension WorkspaceCreations {
    /// Makes the children `tasks` ask for in the folder of several repositories `project`.
    func createGroups(  // swiftlint:disable:this function_parameter_count
        _ tasks: [WorkspaceTaskArguments],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace?,
        layout: WorktreeLayout,
        askedBy agentID: String?,
        begunBy device: HostEngine.DeviceID?,
        on engine: isolated some CreationsEngine
    ) async -> CreationMade {
        let refuse = { (text: String) in CreationMade(answer: AgentToolAnswer(text: text, isError: true)) }
        guard let settings = engine.macSettings, let rootProjects = project.rootProjects else {
            return refuse(WorkspaceCreationWords.settingsNotTold)
        }
        let leftBehind = await uncommittedNote(of: caller, in: project, tasks: tasks, on: engine)
        let joinFailures = await joinParent(caller, projectsOf: tasks, in: project, layout: layout, on: engine)
        // Re-check after await: the parent may have gone, and its record changed with the projects joined.
        var parent: WorkspaceGroup?
        if let group = caller.group {
            parent = await engine.groups.load().first { $0.id == group.id }
            guard parent != nil else { return refuse("\(caller.name) went away meanwhile; nothing was created.") }
        }
        if let agentID, engine.toolPlace(of: agentID) != place { return refuse(DrakkarMCPTools.noPane(agentID)) }
        var taken: [String: Set<String>] = [:]
        for root in rootProjects {
            let refs = (try? await engine.deleter.git.refs(in: root.path)) ?? []
            taken[PathKey.normalized(root.path)] = Set(refs.filter { $0.kind == .local }.map(\.name))
        }
        let trashed = await trashedHolders(of: rootProjects.map(\.path), in: project.root, on: engine)
        var plans: [GroupChildPlan] = []
        for task in tasks {
            plans.append(
                await plan(
                    task,
                    parent: parent,
                    in: project,
                    PlanFacts(settings: settings, layout: layout, taken: taken, joinFailures: joinFailures),
                    on: engine
                )
            )
        }
        // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
        if let agentID, engine.toolPlace(of: agentID) != place { return refuse(DrakkarMCPTools.noPane(agentID)) }
        name(&plans, in: project, taken: taken, trashed: trashed, numbersTakenNames: agentID == nil)
        let rootKey = PathKey.normalized(project.root)
        for plan in plans where plan.refusal == nil {
            starts.reserved.insert(rootKey + "\n" + plan.name.lowercased())
            starts.reserved.insert(rootKey + "\n" + plan.branch)
        }
        let creation = GroupChildCreation(
            project: project,
            layout: layout,
            requester: agentID,
            session: agentID.flatMap { engine.sessionID(ofPane: $0) },
            device: device,
            parent: caller.isMain ? nil : caller.path
        )
        var entries: [JSONValue] = []
        for plan in plans {
            if let refusal = plan.refusal {
                entries.append(ChildEntry.failed(refusal))
            } else {
                entries.append(await makeGroupChild(plan, creation, on: engine))
            }
        }
        return CreationMade(
            answer: await creationAnswer(entries, leftBehind: leftBehind, tasks: tasks, in: project, on: engine),
            entries: entries,
            leftBehind: leftBehind
        )
    }

    /// Adds to the caller's workspace each project a task starts from its branch that it lacks, once for the call.
    ///
    /// - Returns: Why a project could not be added, by its name.
    private func joinParent(
        _ caller: ToolWorkspace,
        projectsOf tasks: [WorkspaceTaskArguments],
        in project: ToolProject,
        layout: WorktreeLayout,
        on engine: isolated some CreationsEngine
    ) async -> [String: String] {
        guard let group = caller.group, let rootProjects = project.rootProjects else { return [:] }
        var failures: [String: String] = [:]
        var joined: Set<String> = []
        for task in tasks {
            for asked in task.projects where asked.base == .parent && joined.insert(asked.name).inserted {
                guard let root = rootProjects.first(where: { $0.name == asked.name }),
                    PathKey.normalized(root.path) != project.key, group.member(of: root.path) == nil
                else { continue }
                let fresh = await engine.groups.load().first { $0.id == group.id } ?? group
                let added = await addProject(root, to: fresh, named: caller.name, in: project, on: engine)
                if case .failure(let refusal) = added {
                    failures[asked.name] = refusal.message
                }
            }
        }
        return failures
    }

    /// What every task of a call is planned by.
    private struct PlanFacts {
        let settings: MacAgentSettings
        /// The folder's layout.
        let layout: WorktreeLayout
        /// The local branches of each project of the folder, by its normalized root.
        let taken: [String: Set<String>]
        /// Why a project could not join the parent, by its name.
        let joinFailures: [String: String]
    }

    /// The creation of one task: its projects with their bases, or why it gets none.
    private func plan(
        _ task: WorkspaceTaskArguments,
        parent: WorkspaceGroup?,
        in project: ToolProject,
        _ facts: PlanFacts,
        on engine: isolated some CreationsEngine
    ) async -> GroupChildPlan {
        let (settings, layout, taken, failures) = (facts.settings, facts.layout, facts.taken, facts.joinFailures)
        let name = ChildWorkspaceNaming.name(task.name, task: task.task, slug: BranchName.asciiSlug(of:maxLength:))
        let type = ChildWorkspaceNaming.branchType(task.type, offered: settings.branchTypes)
        let branch = type.map { "\($0)/\(name)" } ?? name
        var plan = GroupChildPlan(
            name: name,
            branch: branch,
            task: task.task,
            backlogTask: task.backlogTask,
            agent: task.agent,
            model: task.model
        )
        let rootProjects = project.rootProjects ?? []
        let named = Dictionary(task.projects.map { ($0.name, $0.base) }) { first, _ in first }
        var projects: [GroupProjectOptions] = []
        for root in rootProjects {
            let isRoot = PathKey.normalized(root.path) == project.key
            // The root's own repository is in every workspace, from the task's base unless the task names it.
            guard let asked = named[root.name] ?? (isRoot ? task.base : nil) else { continue }
            if asked == .parent, let reason = failures[root.name] {
                plan.refusal = "\(root.name) not added to the parent workspace: \(reason)"
                return plan
            }
            let member = parent?.member(of: root.path)
            var memberBranch: String?
            if let member { memberBranch = await checkedOutBranch(of: member, on: engine) ?? parent?.branch }
            let main = await engine.mainBranch(of: root.path)
            let branches = taken[PathKey.normalized(root.path)] ?? []
            let base: String =
                switch asked {
                case .parent: memberBranch ?? main
                case .main: main
                case .ref(let ref):
                    ChildWorkspaceNaming.readsMainCheckout(ref, mainBranch: main, branches: branches) ? main : ref
                }
            do {
                projects.append(
                    GroupProjectOptions(
                        project: root.path,
                        layout: isRoot ? layout : try await engine.memberLayout(of: root.path, folder: layout),
                        base: base,
                        preferences: settings.preferences(of: root.path) ?? ProjectPreferences(root: root.path),
                        parent: member?.worktree,
                        parentBranch: memberBranch
                    )
                )
            } catch {
                plan.refusal = "\(root.name): " + Self.creationFailure(DiskWorkspaceMaker.worktreeError(error))
                return plan
            }
        }
        guard projects.contains(where: { PathKey.normalized($0.project) != project.key }) else {
            let names = rootProjects.filter { PathKey.normalized($0.path) != project.key }.map(\.name)
            plan.refusal = "Name the projects the task changes, of \(WorkspaceTaskArguments.list(names))."
            return plan
        }
        plan.options = GroupWorkspaceOptions(
            name: name,
            branch: branch,
            root: project.root,
            layout: layout,
            rootPreferences: settings.preferences(of: project.root) ?? ProjectPreferences(root: project.root),
            projects: projects,
            allProjects: rootProjects.map(\.path),
            task: task.task,
            createdBy: .agent
        )
        return plan
    }

    /// Refuses each plan whose name a workspace of the folder or a creation under way holds, whose branch a chosen
    /// project has, or which Drakkar gives itself.
    private func name(
        _ plans: inout [GroupChildPlan],
        in project: ToolProject,
        taken: [String: Set<String>],
        trashed: [String: TrashedBranchHolder],
        numbersTakenNames: Bool
    ) {
        let rootKey = project.key
        let names = Set(([project.main] + project.workspaces).map { $0.name.lowercased() })
        starts.made = starts.made.filter { FileManager.default.fileExists(atPath: $0.value) }
        let creating = starts.holding(in: rootKey)
        // The folder's creations hold their branches after its projects' own, which a refusal names first.
        let folder = ChildNameHolders(project: project.name, names: names.union(creating), branches: creating)
        var chosen: Set<String> = []
        for index in plans.indices where plans[index].refusal == nil {
            let plan = plans[index]
            let holders = (plan.options?.projects ?? []).map { option in
                let key = PathKey.normalized(option.project)
                return ChildNameHolders(
                    project: option.project.standardizedFileURL.lastPathComponent,
                    names: [],
                    branches: taken[key] ?? []
                ) { trashed[key + "\n" + $0] }
            }
            let type = plan.branch.dropLast(plan.name.count)
            let conflictOf = { (name: String) in
                ChildWorkspaceNaming.conflict(name, branch: type + name, chosen: chosen, in: holders + [folder])
            }
            if numbersTakenNames {
                plans[index].rename(ChildWorkspaceNaming.numbered(plan.name) { conflictOf($0) == nil }, type: type)
            }
            let name = plans[index].name
            if let conflict = conflictOf(name) {
                plans[index].refusal = conflict.message(for: name)
            } else {
                chosen.insert(name.lowercased())
            }
        }
    }

    /// The branch checked out in a project's worktree of a workspace, as its project's list has it.
    private func checkedOutBranch(of member: WorkspaceGroup.Member, on engine: isolated some CreationsEngine) async
        -> String?
    {
        let key = PathKey.normalized(member.worktree)
        return await engine.lists.current(of: member.project)?.entries.first {
            PathKey.normalized($0.worktree.path) == key
        }?
        .worktree.branch
    }

    // MARK: - Making a child

    /// What every child of one call shares.
    private struct GroupChildCreation: Sendable {
        let project: ToolProject
        let layout: WorktreeLayout
        let requester: String?
        let session: String?
        let device: HostEngine.DeviceID?
        /// The caller's workspace, `nil` for the main checkout.
        let parent: URL?
    }

    /// Makes one child and answers once its worktrees are added or its creation failed; its copies, setups and agent
    /// go on after that.
    private func makeGroupChild(
        _ plan: GroupChildPlan,
        _ creation: GroupChildCreation,
        on engine: isolated some CreationsEngine
    ) async -> JSONValue {
        await withCheckedContinuation { (answered: CheckedContinuation<JSONValue, Never>) in
            // Answered once: on the add, or with the failure that came before it.
            let waiting = Mutex<CheckedContinuation<JSONValue, Never>?>(answered)
            engine.background.run {
                await engine.isolated {
                    await $0.creations.runGroupChild(
                        plan,
                        creation,
                        added: { entry in waiting.withLock { $0.take() }?.resume(returning: entry) },
                        on: $0
                    )
                }
                waiting.withLock { $0.take() }?.resume(returning: ChildEntry.failed("The workspace was not created."))
            }
        }
    }

    /// Makes one child: its worktrees, its files, its record and backlog task, then its setups and its agent.
    private func runGroupChild(
        _ plan: GroupChildPlan,
        _ creation: GroupChildCreation,
        added: @escaping @Sendable (JSONValue) -> Void,
        on engine: isolated some CreationsEngine
    ) async {
        let project = creation.project
        let rootKey = project.key
        defer {
            starts.reserved.remove(rootKey + "\n" + plan.name.lowercased())
            starts.reserved.remove(rootKey + "\n" + plan.branch)
        }
        guard var options = plan.options else { return added(ChildEntry.failed(plan.refusal ?? "")) }
        options.paneID = creation.requester
        options.sessionID = creation.session
        let waits = await groupSetupWaits(
            options.projects.filter { PathKey.normalized($0.project) != rootKey },
            on: engine
        )
        let made = MadeFolders(scopes: engine.editScopes)
        let listed = ListedAnswer()
        let groupRecord: @Sendable (URL) -> WorkspaceGroup = { [options] folder in
            Self.groupRecord(of: plan, options, folder: folder, creation)
        }
        let rootProjects = project.rootProjects?.map(\.path) ?? []
        let agent = agent(of: plan.agent, askedBy: creation.requester, on: engine)
        let startOf: @Sendable (WorkspaceGroup, String, PortBlock?, UUID?) -> ChildStart = { group, name, ports, id in
            ChildStart(
                project: project.root,
                projectName: project.name,
                layout: creation.layout,
                workspace: Workspace(name: name, path: group.folder, branch: group.branch, isMain: false),
                name: plan.name,
                ports: ports,
                markerID: id,
                task: plan.task,
                agent: agent,
                requester: creation.requester,
                model: plan.model,
                group: Self.childGroup(of: group, rootKey: rootKey, rootProjects: rootProjects),
                device: creation.device
            )
        }
        let tell: @Sendable (GroupCreationEvent) -> Void = { [weak engine] event in
            guard case .added(let folder) = event else { return }
            // Known as a child of the agent that asked before the answer reaches it, and so before its end of turn.
            made.add(
                folder,
                as: EditScopes.Creation(
                    project: project.root,
                    folder: folder,
                    createdBy: .agent,
                    requester: AgentRequester(pane: creation.requester, session: creation.session),
                    isGroup: true
                )
            )
            // It holds its creator until its agent starts, or a setup fails.
            engine?.queueWork(ToldWork(change: .setup(workspace: folder.path(percentEncoded: false), .preparing)) {})
            let entry = ChildEntry.added(name: plan.name, branch: plan.branch, path: folder, waits: waits)
            // The record is the workspace in the engine's list: kept before the answer, while its copies go on.
            let group = groupRecord(WorktreePaths.canonical(folder))
            let engine = engine
            engine?.background.run { [weak engine] in
                await engine?.isolated {
                    $0.creations.noteAdded(
                        startOf(group, folder.lastPathComponent, nil, nil),
                        reserved: rootKey + "\n" + plan.branch,
                        on: $0
                    )
                }
            }
            listed.tell(after: { await engine?.keepGroup(group) }, then: { added(entry) })
        }
        let prepared: PreparedGroup
        do throws(GroupCreationError) {
            prepared = try await engine.maker.createGroup(options, events: tell)
        } catch {
            made.end()
            await listed.wait()
            for (key, child) in starts.setups where child.start.workspaceID == options.id {
                forgetSetup(at: key, on: engine)
            }
            let words = CreationFailureWords(error, root: project.root, message: ErrorText.of(error.error))
            added(ChildEntry.failed(words.sentence))
            return
        }
        // The maker resolved the folder as git prints worktrees, so the projects' lists find them.
        let folder = prepared.folder
        let group = groupRecord(folder)
        if listed.isTold {
            await listed.wait()
        } else {
            await engine.keepGroup(group)
        }
        starts.made[rootKey + "\n" + plan.name.lowercased()] = folder.path(percentEncoded: false)
        made.end()
        let key = PathKey.normalized(folder)
        if let number = plan.backlogTask {
            let link = BacklogLink.workspace(BacklogWorkspace(path: key, branch: prepared.branch))
            let listed = Set(project.workspaces.map(\.key)).union([key])
            await engine.record(.taken(task: number, link: link), inBacklogOf: rootKey) { listed.contains($0) }
        }
        let start = startOf(group, prepared.name, prepared.ports, await engine.maker.markerID(of: folder))
        note(WorkspaceSetup(.preparing, agent: .comes), of: start, on: engine)
        await setUp(start, on: engine)
    }

    private static func childGroup(of group: WorkspaceGroup, rootKey: String, rootProjects: [URL]) -> ChildGroup {
        ChildGroup(
            id: group.id,
            members: group.members.filter { PathKey.normalized($0.project) != rootKey }.map { member in
                ChildGroup.Member(
                    name: member.project.standardizedFileURL.lastPathComponent,
                    project: member.project,
                    worktree: member.worktree
                )
            },
            projects: group.projectNames(in: rootProjects),
            leftOut: group.leftOut(of: rootProjects.filter { PathKey.normalized($0) != rootKey })
        )
    }

    /// The record of the workspace `plan` makes with `options` at `folder`, spelled as git prints worktrees.
    private static func groupRecord(
        of plan: GroupChildPlan,
        _ options: GroupWorkspaceOptions,
        folder: URL,
        _ creation: GroupChildCreation
    ) -> WorkspaceGroup {
        let root = creation.project.root
        return WorkspaceGroup(
            id: options.id,
            name: options.name ?? plan.name,
            branch: options.branch ?? plan.branch,
            root: root,
            folder: folder,
            members: options.orderedProjects.map { option in
                WorkspaceGroup.Member(
                    project: option.project,
                    worktree: WorkspaceGroup.memberFolder(of: option.project, root: root, in: folder),
                    base: option.base
                )
            },
            parent: creation.parent,
            task: plan.task,
            createdBy: .agent
        )
    }

    /// True when a new workspace's setup of one of `projects` will wait for "Run this setup?".
    private func groupSetupWaits(_ projects: [GroupProjectOptions], on engine: isolated some CreationsEngine) async
        -> Bool
    {
        for project in projects {
            let settings = await engine.maker.settings(of: project.project, preferences: project.preferences)
            guard let setup = settings.start(.setup) else { continue }
            if setupGate(of: setup, for: project.project, preferences: project.preferences) == .waits { return true }
        }
        return false
    }

    // MARK: - Setup

    /// Runs the setups of the projects of a new workspace of several repositories one after another, in the folder's
    /// order, as the Mac allowed them, then starts its agent.
    ///
    /// When a project's commands wait for "Run this setup?", none runs: the window asks once for all of them, and the
    /// answer goes on with all. A project whose setup passed before runs it no more. A failed setup holds the agent and
    /// is the child's report to its creator (``WorkspaceToolFacts/setupFailures(_:each:)``).
    func setUpGroup(_ start: ChildStart, on engine: isolated some CreationsEngine) async {
        guard let group = start.group else { return }
        let folder = start.workspace.path
        let told = engine.macSettings
        let planned = await groupSetupPlan(of: group, in: folder, on: engine)
        guard planned.waits.isEmpty else {
            // Re-check after await: Mac settings told meanwhile may answer the question; a wait would miss them.
            guard engine.macSettings == told else { return await setUpGroup(start, on: engine) }
            return waitGroup(start, for: planned.waits, on: engine)
        }
        note(planned.setup, of: start, on: engine)
        guard let ran = await runGroupSetups(planned.runs, of: start, on: engine) else {
            return forgetSetup(at: PathKey.normalized(folder), on: engine)
        }
        guard ran.failures.isEmpty else {
            let failures = ran.failures.map { ($0.name, $0.run.result) }
            note(WorkspaceSetup(failures: failures, holdsAgent: true), of: start, on: engine)
            // Its agent does not start: the failed setups are the child's report to its creator.
            let output = WorkspaceToolFacts.setupFailures(ran.failures.map { ($0.name, $0.run) })
            engine.queueWork(
                ToldWork(change: .setup(workspace: folder.path(percentEncoded: false), .failed(output: output))) {}
            )
            return
        }
        guard ran.waits.isEmpty else {
            guard engine.macSettings == told else { return await setUpGroup(start, on: engine) }
            return waitGroup(start, for: ran.waits, on: engine)
        }
        if !planned.runs.isEmpty { note(WorkspaceSetup(.succeeded, agent: .comes), of: start, on: engine) }
        await startAgent(start, on: engine)
    }

    /// A project's setup a workspace of several repositories runs.
    private struct MemberSetup {
        let member: ChildGroup.Member
        let preferences: ProjectPreferences
        let command: String
    }

    /// The setups of a workspace of several repositories: those to run, and those waiting for "Run this setup?".
    private struct GroupSetupPlan {
        var runs: [MemberSetup] = []
        var waits: [HostSetupWait] = []
        var hasSkipped = false

        var setup: WorkspaceSetup {
            guard runs.isEmpty else { return WorkspaceSetup(.running, agent: .comes, actions: [.stop]) }
            return WorkspaceSetup(hasSkipped ? .skipped : .preparing, agent: .comes)
        }
    }

    /// How the setups of a workspace of several repositories went.
    private struct GroupSetupsRan {
        var failures: [(name: String, run: WorkspaceCommandRun)] = []
        /// The projects whose commands turned out to wait for "Run this setup?".
        var waits: [HostSetupWait] = []
    }

    /// Which setups of `group`, at `folder`, run as the Mac allowed them, and which wait for the user; a project whose
    /// setup passed there before or that has none is left out, and one whose commands the user skipped is recorded as
    /// not run.
    private func groupSetupPlan(of group: ChildGroup, in folder: URL, on engine: isolated some CreationsEngine) async
        -> GroupSetupPlan
    {
        let told = engine.macSettings
        let runs = await engine.runLog.load()
        var plan = GroupSetupPlan()
        for member in group.members {
            let key = PathKey.normalized(member.worktree)
            guard runs.workspaces[key]?.setup?.result != .succeeded else { continue }
            let preferences = told?.preferences(of: member.project) ?? ProjectPreferences(root: member.project)
            let settings = await engine.maker.settings(of: member.project, preferences: preferences)
            guard let setup = settings.start(.setup) else { continue }
            let gate = setupGate(of: setup, for: member.project, preferences: preferences)
            guard let commands = setup.approvable, gate != .runs else {
                plan.runs.append(MemberSetup(member: member, preferences: preferences, command: setup.text))
                continue
            }
            guard gate == .skips else {
                plan.waits.append(Self.wait(of: member, in: folder, commands, setup.origin, preferences))
                continue
            }
            let skipped = WorkspaceCommandRun(
                .needsApproval(command: setup.text, commands: commands, origin: setup.origin),
                command: setup.text,
                started: Date(),
                duration: .zero
            )
            await engine.runLog.change(.record(skipped, as: .setup, workspace: key))
            plan.hasSkipped = true
        }
        return plan
    }

    /// Runs `setups` one after another in the workspace of `start`, each counted as running, and the workspace too,
    /// until it ends, and records each run.
    ///
    /// - Returns: How they went; `nil` once the workspace went away.
    private func runGroupSetups(_ setups: [MemberSetup], of start: ChildStart, on engine: isolated some CreationsEngine)
        async
        -> GroupSetupsRan?
    {
        let folder = start.workspace.path
        let folderKey = PathKey.normalized(folder)
        let projects = start.group?.projects
        var ran = GroupSetupsRan()
        defer { engine.markRunning(folderKey, nil) }
        for setup in setups {
            // Stop setup of the folder: the projects after the one it stopped do not run.
            if engine.isSetupStopped(folderKey) { break }
            let key = PathKey.normalized(setup.member.worktree)
            // Running from now on for the settings tools and Delete.
            let running = RunningSetup(isFull: false, command: setup.command)
            engine.markRunning(folderKey, running)
            engine.markRunning(key, running)
            let request = ScriptRequest(
                script: .setup,
                workspace: setup.member.worktree,
                project: setup.member.project,
                preferences: setup.preferences,
                variables: .marker(projects: projects)
            )
            let maker = engine.maker
            let result = await engine.runStoppable(as: [folderKey, key]) {
                await maker.run(request, started: { _ in })
            }
            engine.markRunning(key, nil)
            // Re-check after await: the workspace may have been deleted while the setup ran.
            guard Self.isThere(start) else { return nil }
            guard let result else { continue }
            await engine.runLog.change(.record(result.run, as: .setup, workspace: key))
            switch result.outcome {
            case .needsApproval(_, let commands, let origin):
                // The commands or their approval changed since they were read.
                ran.waits.append(Self.wait(of: setup.member, in: folder, commands, origin, setup.preferences))
            case let outcome where outcome.succeeded:
                break
            default:
                ran.failures.append((setup.member.name, result.run))
            }
        }
        return ran
    }

    /// What waits for "Run this setup?" of the project `member` of the workspace at `folder`.
    private static func wait(
        of member: ChildGroup.Member,
        in folder: URL,
        _ commands: WorkspaceCommands,
        _ origin: SetupOrigin,
        _ preferences: ProjectPreferences
    ) -> HostSetupWait {
        HostSetupWait(
            workspace: member.worktree.path(percentEncoded: false),
            project: member.project.path(percentEncoded: false),
            commands: commands,
            origin: origin,
            group: folder.path(percentEncoded: false),
            request: request(adding: commands, origin, preferences)
        )
    }

    /// Keeps the workspace waiting for "Run this setup?" of each of `waits`, by the project's worktree, and tells the
    /// clients.
    private func waitGroup(_ start: ChildStart, for waits: [HostSetupWait], on engine: isolated some CreationsEngine) {
        note(WorkspaceSetup(.waitsForApproval, agent: .comes), of: start, on: engine)
        for wait in waits {
            starts.waiting[PathKey.normalized(wait.workspace)] = WaitingChild(
                wait: wait,
                start: start
            )
            engine.publish(.setupWaiting(wait), key: wait.workspace)
        }
    }

    /// The status `create_workspaces` tells again of a workspace of several repositories whose agent no client shows:
    /// by its projects' last setups.
    static func groupStatus(of group: WorkspaceGroup, in runs: WorkspaceRuns) -> String {
        let results = group.members.compactMap { runs.workspaces[PathKey.normalized($0.worktree)]?.setup?.result }
        if results.contains(where: { result in
            switch result {
            case .failed, .couldNotStart, .keptChanges: true
            case .succeeded, .notApproved, .cancelled: false
            }
        }) {
            return "setup_failed"
        }
        if results.contains(.cancelled) { return "setup_stopped" }
        return results.isEmpty ? "setting_up" : "created"
    }

    // MARK: - Adding a project

    /// `add_workspace_project`: one more project of the folder in a workspace of the caller's project.
    ///
    /// As Add project in the workspace row's menu does: an agent in a workspace adds to its own and its children, the
    /// main checkout's agent to any workspace of the project. For this Mac's `window` the engine only decides: the window adds it as
    /// its row's Add project does, with its notice, and reports how it went (``WorkspaceToolApply/addProject(_:)``).
    func addWorkspaceProject(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        window: WindowCall?,
        on engine: isolated some CreationsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        guard let rootProjects = project.rootProjects else {
            return refuse(AddedProjectWords.oneRepository(project.name))
        }
        let asked: AddWorkspaceProjectArguments
        switch AddWorkspaceProjectArguments.parse(arguments, rootProjects: rootProjects.map(\.name)) {
        case .success(let parsed): asked = parsed
        case .failure(let error): return refuse(error.message)
        }
        let named: [String: JSONValue] = asked.workspace.map { ["workspace": .string($0)] } ?? [:]
        let workspace: ToolWorkspace
        switch WorkspaceToolAction.addProject.target(of: named, from: caller, in: project.places) {
        case .success(let found): workspace = found
        case .failure(let refusal): return refuse(refusal.message)
        }
        guard let group = workspace.group, let root = rootProjects.first(where: { $0.name == asked.project }) else {
            return refuse(AddedProjectWords.notOfProjects(workspace.name, of: project.name))
        }
        if let member = group.member(of: root.path) {
            return refuse(AddedProjectWords.alreadyIn(root.name, workspace.name, at: member.worktree))
        }
        let words = AddProjectWords(
            root: root,
            workspace: workspace.name,
            group: group,
            rootProjects: rootProjects,
            folderKey: project.key,
            isCaller: workspace.key == caller.key,
            byWindow: window != nil
        )
        if let window {
            let apply = WorkspaceToolApply.AddProject(workspace: workspace.key, project: root.path)
            return engine.applying(.addProject(apply), words: .addProject(words), for: window)
        }
        let outcome: WorkspaceToolApplied.Outcome =
            switch await addProject(root, to: group, named: workspace.name, in: project, on: engine) {
            case .failure(let refusal): .addFailed(refusal.message)
            case .success(let added):
                .projectAdded(
                    WorkspaceToolApplied.AddedProject(
                        worktree: added.member.worktree,
                        base: added.member.base,
                        setup: added.setup
                    )
                )
            }
        return await addProjectAnswer(words, outcome, on: engine)
    }

    /// The answer of `add_workspace_project` once the project was added, or not, as `words` tell of the call.
    func addProjectAnswer(
        _ words: AddProjectWords,
        _ outcome: WorkspaceToolApplied.Outcome,
        on engine: isolated some CreationsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let name = words.root.name
        let added: WorkspaceToolApplied.AddedProject
        switch outcome {
        case .projectAdded(let project?): added = project
        case .projectAdded(nil):
            return refuse(
                AddedProjectWords.notAdded(name, to: words.workspace, AddedProjectWords.wentAway(words.workspace))
            )
        case .addFailed(let reason): return refuse(AddedProjectWords.notAdded(name, to: words.workspace, reason))
        case .setupRan, .groupRan, .alreadyRunning, .stillRuns, .trialMade, .trialFailed, .children, .childFailed,
            .agentBegun, .agentNotBegun, .chatClosed, .deleteTold, .deleteNotTold, .setupActedOn:
            return refuse(WorkspaceToolAction.callForgotten)
        }
        let group = await engine.groups.load().first { $0.id == words.group.id } ?? words.group
        var lines = [
            AddedProjectWords.added(
                name,
                to: words.workspace,
                at: added.worktree,
                branch: group.branch,
                base: added.base,
                isCaller: words.isCaller
            ),
            AddedProjectWords.setup(added.setup, project: name),
        ]
        let neighbours = await projectsWithSetup(in: group, besides: words, on: engine)
        if let line = AddedProjectWords.neighbours(neighbours, of: name, in: words.workspace) {
            lines.append(line)
        }
        return AgentToolAnswer(text: lines.joined(separator: "\n"))
    }

    /// The projects of `group` with a setup, besides the one `words` adds and the folder's own root, in the folder's
    /// order: by the preferences this Mac's host keeps when its window added it, else by those the Mac told.
    private func projectsWithSetup(
        in group: WorkspaceGroup,
        besides words: AddProjectWords,
        on engine: isolated some CreationsEngine
    ) async -> [String] {
        let settings = engine.macSettings
        var names: [String] = []
        for other in words.rootProjects where other.path != words.root.path && group.member(of: other.path) != nil {
            guard PathKey.normalized(other.path) != words.folderKey else { continue }
            let preferences =
                if words.byWindow {
                    await engine.preferences.entry(for: other.path)
                } else {
                    settings?.preferences(of: other.path) ?? ProjectPreferences(root: other.path)
                }
            let setup = await engine.maker.settings(of: other.path, preferences: preferences).setup
            if setup != nil { names.append(other.name) }
        }
        return names
    }

    /// Adds the project `root` of the folder to the workspace `group`, called `name` in the tools: a worktree in its
    /// folder on its branch from the project's main checkout, its ten ports of the workspace's block, its files and its
    /// setup as the Mac allowed it; then the record names it.
    func addProject(
        _ root: WorkspaceToolInstructions.Project,
        to group: WorkspaceGroup,
        named name: String,
        in project: ToolProject,
        on engine: isolated some CreationsEngine
    ) async -> Result<AddedGroupProject, WorkspaceToolRefusal> {
        let refuse = { (text: String) in
            Result<AddedGroupProject, WorkspaceToolRefusal>.failure(WorkspaceToolRefusal(message: text))
        }
        guard let settings = engine.macSettings else { return refuse(WorkspaceCreationWords.settingsNotTold) }
        guard let folderLayout = project.layout else { return refuse(Self.notLaidOutForCreation(project)) }
        let folderKey = PathKey.normalized(group.folder)
        // Before the first await: a second Add of the same project, or one into a workspace being merged or deleted,
        // is refused here.
        if engine.foldersBeingRemoved.contains(folderKey) {
            return refuse("\(name) is being merged or deleted. Try again when that is done.")
        }
        let adding = folderKey + "\n" + PathKey.normalized(root.path)
        guard starts.adding.insert(adding).inserted else {
            return refuse("\(root.name) is being added to \(name).")
        }
        defer { starts.adding.remove(adding) }
        let preferences = settings.preferences(of: root.path) ?? ProjectPreferences(root: root.path)
        let folderProjects = project.rootProjects?.map(\.path) ?? []
        let prepared: PreparedWorkspace
        let base = await engine.mainBranch(of: root.path)
        do {
            let options = GroupProjectOptions(
                project: root.path,
                layout: try await engine.memberLayout(of: root.path, folder: folderLayout),
                base: base,
                preferences: preferences
            )
            prepared = try await engine.maker.addGroupProject(
                options,
                to: group,
                place: folderProjects.firstIndex { PathKey.normalized($0) == PathKey.normalized(root.path) }
                    ?? folderProjects.count
            )
        } catch {
            return refuse(Self.creationFailure(DiskWorkspaceMaker.worktreeError(error)))
        }
        let worktree = WorktreePaths.canonical(prepared.workspace.path)
        // Re-check after await: the workspace may have gone meanwhile; a record kept now would bring it back.
        guard var fresh = await engine.groups.load().first(where: { $0.id == group.id }),
            FileManager.default.fileExists(atPath: group.folder.path(percentEncoded: false))
        else {
            try? await engine.maker.changeMarker(of: worktree, .group(nil))
            return refuse(
                "\(name) went while \(root.name) was being added. Its worktree \(worktree.lastPathComponent) stays as "
                    + "an ordinary workspace of \(root.name)."
            )
        }
        let member = WorkspaceGroup.Member(project: root.path, worktree: worktree, base: base)
        if fresh.member(of: root.path) == nil { fresh.members.append(member) }
        await engine.groups.apply(WorkspaceGroupsChange(put: [fresh]))
        engine.publish(
            .changed(.workspaces, kind: WorkspaceGroupStore.changeKind, origin: nil),
            key: fresh.id.uuidString
        )
        let setup = await runAddedSetup(
            of: root,
            at: worktree,
            preferences: preferences,
            projects: fresh.projectNames(in: folderProjects),
            on: engine
        )
        return .success(AddedGroupProject(member: member, group: fresh, setup: setup))
    }

    /// Runs the setup of the project just added at `worktree` when the user allowed it, and records it; a setup the
    /// user did not allow does not run, and its record says so.
    private func runAddedSetup(
        of root: WorkspaceToolInstructions.Project,
        at worktree: URL,
        preferences: ProjectPreferences,
        projects: [String],
        on engine: isolated some CreationsEngine
    ) async -> WorkspaceCommandRun? {
        let settings = await engine.maker.settings(of: root.path, preferences: preferences)
        guard let setup = settings.start(.setup) else { return nil }
        let key = PathKey.normalized(worktree)
        if let commands = setup.approvable, !setup.isAllowed(by: preferences) || setup.isSkipped(by: preferences) {
            let notRun = WorkspaceCommandRun(
                .needsApproval(command: setup.text, commands: commands, origin: setup.origin),
                command: setup.text,
                started: Date(),
                duration: .zero
            )
            await engine.runLog.change(.record(notRun, as: .setup, workspace: key))
            return notRun
        }
        engine.markRunning(key, RunningSetup(isFull: false, command: setup.text))
        let request = ScriptRequest(
            script: .setup,
            workspace: worktree,
            project: root.path,
            preferences: preferences,
            variables: .marker(projects: projects)
        )
        let ran = await engine.runStoppable(as: [key]) { [maker = engine.maker] in
            await maker.run(request, started: { _ in })
        }
        engine.markRunning(key, nil)
        guard let ran else { return nil }
        await engine.runLog.change(.record(ran.run, as: .setup, workspace: key))
        return ran.run
    }
}

/// What `add_workspace_project` tells of a call's project once it was added, or not.
struct AddProjectWords: Sendable {
    /// The project to add.
    let root: WorkspaceToolInstructions.Project
    /// The workspace's name.
    let workspace: String
    /// The workspace's record when the call was decided.
    let group: WorkspaceGroup
    /// The projects of the folder, the root first when it is one.
    let rootProjects: [WorkspaceToolInstructions.Project]
    /// The folder's root, normalized.
    let folderKey: String
    /// True when the caller works in the workspace.
    let isCaller: Bool
    /// True when this Mac's window adds it.
    let byWindow: Bool
}

import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One task of a `create_workspaces` call, its name checked: what its creation needs, or why it gets no workspace.
struct ChildPlan: Sendable {
    var task: String
    /// Its name in the tools, the folder-safe slug the agent asked for.
    var name: String
    var branch: String
    var base = ""
    var backlogTask: Int?
    var agent: AgentKind?
    var model: String?
    /// Why its name is refused, `nil` when it goes on.
    var refusal: String?
}

/// How one task of a `create_workspaces` call got on when the call answers, as its answer's object.
enum ChildEntry {
    /// Its worktree is there; `waits` when its setup waits for the user.
    static func added(name: String, branch: String, path: URL, waits: Bool) -> JSONValue {
        [
            "workspace": .string(name),
            "branch": .string(branch),
            "path": .string(WorkspaceEnvironment.path(of: path)),
            "status": .string(waits ? "waiting_for_setup_approval" : "setting_up"),
        ]
    }

    /// A child of this Mac's window, with its status as the window shows it; `project` names the project whose window
    /// lists it when that is not the caller's.
    static func made(name: String, branch: String, path: URL, status: String, project: String?) -> JSONValue {
        var object: [String: JSONValue] = [
            "workspace": .string(name),
            "branch": .string(branch),
            "path": .string(WorkspaceEnvironment.path(of: path)),
            "status": .string(status),
        ]
        if let project { object["project"] = .string(project) }
        return .object(object)
    }

    static func failed(_ message: String) -> JSONValue {
        ["status": "failed", "error": .string(message)]
    }

    /// The child `made` names, whose creation failed after its worktree was added, for `message`.
    static func failed(_ made: [String: JSONValue], _ message: String) -> JSONValue {
        var object = made.filter { $0.key == "workspace" || $0.key == "project" }
        object["status"] = "failed"
        object["error"] = .string(message)
        return .object(object)
    }
}

/// The workspaces the agents create and the agents the engine starts in them.
///
/// `create_workspaces` of a server's agent: the engine makes each child workspace of the caller's, runs its setup as
/// the Mac allowed it, and starts the child's agent on its task itself, with no Mac; a client of the Mac shows that
/// agent as a tab of the workspace (`agentStarts`). Whether agents may create workspaces, the branch types and the
/// project's setup and its approvals are the Mac's, as it last told them (`agent.settings`). A setup the user has not
/// approved waits for "Run this setup?" on the Mac: the agent starts once the Mac tells the answer.
///
/// It lives on its engine's actor: what reads or changes it takes that engine.
final class WorkspaceCreations {
    var starts: EngineChildStarts

    init(kept: EngineChildStarts) {
        starts = kept
    }

    /// `create_workspaces`: one child workspace of the caller's per task, all at once, each with an agent that starts
    /// on its task; answers once every worktree is added or its creation failed, with one object per task.
    ///
    /// The same call from the same agent in the same workspace while it runs, or within
    /// ``EngineChildStarts/retryWindow`` after it made a workspace, gets the same workspaces with their status now
    /// instead of new ones: a retry after a dropped connection makes no duplicates. This Mac's window makes its agents'
    /// children itself (``createForWindow(_:from:in:at:window:on:)``).
    func createWorkspaces(  // swiftlint:disable:this function_parameter_count
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        agentID: String,
        on engine: isolated some CreationsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        guard let settings = engine.macSettings else { return refuse(WorkspaceCreationWords.settingsNotTold) }
        if let refusal = Self.creationRefusal(by: settings, from: caller, in: project) { return refuse(refusal) }
        let tasks: [WorkspaceTaskArguments]
        switch WorkspaceTaskArguments.parse(arguments, rootProjects: project.rootProjects?.map(\.name)) {
        case .success(let parsed): tasks = parsed
        case .failure(let error): return refuse(error.message)
        }
        starts.forgetOldCalls()
        let key = CreationCallKey(agentID: agentID, parent: caller.key, tasks: tasks)
        if let earlier = starts.calls[key] {
            let made = await earlier.made.value
            guard let entries = made.entries else { return made.answer }
            return await creationAnswer(
                await entriesNow(entries, on: engine),
                leftBehind: made.leftBehind,
                tasks: tasks,
                in: project,
                on: engine
            )
        }
        // Kept before the first await: the same call arriving meanwhile joins this one.
        let call = CreationCall(
            made: Task {
                await engine.creations.create(
                    tasks,
                    from: caller,
                    in: project,
                    at: place,
                    askedBy: agentID,
                    on: engine
                )
            }
        )
        starts.calls[key] = call
        let made = await call.made.value
        call.answered()
        // A call that made nothing is tried again when repeated, as after a passing failure.
        if made.entries?.contains(where: { $0["status"] != "failed" }) != true { starts.calls[key] = nil }
        return made.answer
    }

    private func taskRefusal(
        of tasks: [WorkspaceTaskArguments],
        in project: ToolProject,
        askedBy agentID: String?,
        on engine: isolated some CreationsEngine
    ) async -> String? {
        if let refusal = await backlogRefusal(of: tasks, in: project, on: engine) { return refusal }
        return await agentRefusal(of: tasks, askedBy: agentID, on: engine)
    }

    /// Why an agent `tasks` name cannot start on this server, `nil` when each can; the caller's own runs here.
    func agentRefusal(
        of tasks: [WorkspaceTaskArguments],
        askedBy agentID: String?,
        on engine: isolated some CreationsEngine
    ) async -> String? {
        let named = Set(tasks.compactMap(\.agent)).subtracting(agentID.map { [engine.followedAgent(of: $0)] } ?? [])
        for adapter in engine.adapters.all where named.contains(adapter.kind) {
            guard let setup = adapter.setup, setup.program() != nil else {
                return WorkspaceCreationWords.unavailable(adapter.agent, .notInstalled)
            }
            if await setup.isSignedIn() == false {
                return WorkspaceCreationWords.unavailable(adapter.agent, .notSignedIn)
            }
        }
        return nil
    }

    /// Makes the children `tasks` ask for, once the call's checks pass.
    func create(  // swiftlint:disable:this function_parameter_count
        _ tasks: [WorkspaceTaskArguments],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace?,
        askedBy agentID: String?,
        on engine: isolated some CreationsEngine
    ) async -> CreationMade {
        let refuse = { (text: String) in CreationMade(answer: AgentToolAnswer(text: text, isError: true)) }
        guard let settings = engine.macSettings else { return refuse(WorkspaceCreationWords.settingsNotTold) }
        // Re-check after the call joined: the Mac may have told settings that forbid it or leave the project out.
        if agentID != nil, let refusal = Self.creationRefusal(by: settings, from: caller, in: project) {
            return refuse(refusal)
        }
        guard let preferences = settings.preferences(of: project.root) else {
            return refuse(WorkspaceCreationWords.projectSettingsNotTold(project.name))
        }
        guard let layout = project.layout else { return refuse(Self.notLaidOutForCreation(project)) }
        if let refusal = await taskRefusal(of: tasks, in: project, askedBy: agentID, on: engine) {
            return refuse(refusal)
        }
        if project.rootProjects != nil {
            return await createGroups(
                tasks,
                from: caller,
                in: project,
                at: place,
                layout: layout,
                askedBy: agentID,
                on: engine
            )
        }
        let local = Set(
            ((try? await engine.deleter.git.refs(in: project.root)) ?? []).filter { $0.kind == .local }.map(\.name)
        )
        let leftBehind = await uncommittedNote(of: caller, in: project, tasks: tasks, on: engine)
        let waits = await setupWaits(in: project.root, preferences: preferences, on: engine)
        let taken = TakenBranches(
            local: local,
            trashed: await trashedHolders(of: [project.root], in: project.root, on: engine)
        )
        // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
        if let agentID, engine.toolPlace(of: agentID) != place { return refuse(DrakkarMCPTools.noPane(agentID)) }
        let plans = plan(
            tasks,
            from: caller,
            in: project,
            branchTypes: settings.branchTypes,
            taken: taken,
            numbersTakenNames: agentID == nil
        )
        let rootKey = PathKey.normalized(project.root)
        let reserved = plans.filter { $0.refusal == nil }
        for plan in reserved {
            starts.reserved.insert(rootKey + "\n" + plan.name.lowercased())
            starts.reserved.insert(rootKey + "\n" + plan.branch)
        }
        let creation = ChildCreation(
            project: project.root,
            projectName: project.name,
            listed: Set(project.workspaces.map(\.key)),
            layout: layout,
            parent: caller.isMain ? nil : caller.path,
            parentBranch: caller.isMain ? project.main.branch : caller.branch,
            requester: agentID,
            session: agentID.flatMap { engine.sessionID(ofPane: $0) },
            preferences: preferences,
            waits: waits
        )
        // One after another up to its worktree, as the maker adds worktrees one at a time; the copies, setups and
        // agents go on side by side.
        var entries: [JSONValue] = []
        for plan in plans {
            if let refusal = plan.refusal {
                entries.append(ChildEntry.failed(refusal))
            } else {
                entries.append(await makeChild(plan, creation, on: engine))
            }
        }
        return CreationMade(
            answer: await creationAnswer(entries, leftBehind: leftBehind, tasks: tasks, in: project, on: engine),
            entries: entries,
            leftBehind: leftBehind
        )
    }

    /// The objects of an earlier call's tasks with the status of each workspace now: `created` once its agent started,
    /// `waiting_for_setup_approval`, `setup_failed`, `setup_stopped`, `setting_up`, or `removed` once it went.
    private func entriesNow(_ entries: [JSONValue], on engine: isolated some CreationsEngine) async -> [JSONValue] {
        let runs = await engine.runLog.load()
        let groups = await engine.groups.load()
        return entries.map { entry in
            guard case .object(var object) = entry, let path = object["path"]?.stringValue else { return entry }
            let folder = URL(filePath: path, directoryHint: .isDirectory)
            let key = PathKey.normalized(folder)
            let status: String
            if !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
                status = "removed"
            } else if starts.waiting.contains(where: { waiting, child in
                waiting == key || PathKey.normalized(child.start.workspace.path) == key
            }) {
                status = "waiting_for_setup_approval"
            } else if starts.started.values.contains(where: {
                PathKey.normalized($0.workspace.folder) == key
            }) {
                status = "created"
            } else if engine.runningSetups()[key] != nil {
                status = "setting_up"
            } else if let group = groups.first(where: { PathKey.normalized($0.folder) == key }) {
                status = Self.groupStatus(of: group, in: runs)
            } else {
                // Its agent may have been closed since it started.
                switch runs.workspaces[key]?.setup?.result {
                case .failed?, .couldNotStart?, .keptChanges?: status = "setup_failed"
                case .cancelled?: status = "setup_stopped"
                case .succeeded?, .notApproved?: status = "created"
                case nil: status = "setting_up"
                }
            }
            object["status"] = .string(status)
            return .object(object)
        }
    }

    /// The answer to `create_workspaces`: one object per task in the order given, then the lines on what goes on, and
    /// one per project never set up whose workspaces the call made, which this Mac's window also offers to set up.
    ///
    /// - Parameters:
    ///   - entries: One object per task.
    ///   - leftBehind: The line on the caller's uncommitted changes.
    ///   - tasks: The call's tasks, which name the projects of a folder of several repositories.
    ///   - project: The caller's project.
    ///   - byWindow: True when this Mac's window made them, by the preferences this Mac's host keeps; else by those
    ///     the Mac told.
    ///   - engine: The engine that answers.
    /// - Returns: The answer the agent reads; an error when no workspace was made.
    func creationAnswer(
        _ entries: [JSONValue],
        leftBehind: String?,
        tasks: [WorkspaceTaskArguments],
        in project: ToolProject,
        byWindow: Bool = false,
        on engine: isolated some CreationsEngine
    ) async -> AgentToolAnswer {
        var text = BacklogToolAnswers.text(of: .array(entries))
        let made = entries.contains { $0["status"] != "failed" }
        let inProgress: Set<JSONValue> = ["setting_up", "waiting_for_setup_approval"]
        if entries.contains(where: { $0["status"].map(inProgress.contains) == true }) {
            text += "\n" + WorkspaceCreationWords.inProgressNote
        }
        guard made else { return AgentToolAnswer(text: text, isError: true) }
        text += "\n" + WorkspaceCreationWords.reportsNote
        if let leftBehind { text += "\n" + leftBehind }
        let notSetUp = await notSetUp(made: entries, tasks: tasks, in: project, byWindow: byWindow, on: engine)
        for item in notSetUp {
            let name = item.project.standardizedFileURL.lastPathComponent
            let inFolder = project.rootProjects != nil
            text +=
                "\n"
                + WorkspaceCreationWords.notSetUp(
                    PathKey.normalized(item.project) == project.key ? project.name : name,
                    notCopied: item.notCopied,
                    inFolder: inFolder
                )
        }
        return AgentToolAnswer(text: text, change: notSetUp.isEmpty ? nil : .notSetUp(notSetUp))
    }

    /// The projects never set up whose workspaces the tasks made: the caller's own, or in a folder of several
    /// repositories each project the made tasks take, the folder's own repository left out, in the folder's order.
    private func notSetUp(
        made entries: [JSONValue],
        tasks: [WorkspaceTaskArguments],
        in project: ToolProject,
        byWindow: Bool,
        on engine: isolated some CreationsEngine
    ) async -> [WorkspaceToolChange.NotSetUp] {
        let names = entries.compactMap { $0["workspace"]?.stringValue }
        var roots = [project.root]
        if let rootProjects = project.rootProjects {
            let chosen = Set(
                zip(tasks, entries).filter { $0.1["status"] != "failed" }.flatMap { $0.0.projects }
                    .map { $0.name.lowercased() }
            )
            roots = rootProjects.filter {
                PathKey.normalized($0.path) != project.key && chosen.contains($0.name.lowercased())
            }
            .map(\.path)
        }
        var notSetUp: [WorkspaceToolChange.NotSetUp] = []
        for root in roots {
            let preferences =
                if byWindow {
                    await engine.preferences.entry(for: root)
                } else {
                    engine.macSettings?.preferences(of: root) ?? ProjectPreferences(root: root)
                }
            let deleter = engine.deleter
            let files = await deleter.settings.files(of: root, copyListFiles: deleter.agents.copyListFiles)
            guard !ProjectWorkspaceSettings.isSetUp(files, preferences: preferences) else { continue }
            let copy = ProjectWorkspaceSettings.read(files, preferences: preferences, agents: deleter.agents).copy
            let notCopied = await deleter.settings.notCopied(in: root, copy: copy)
            notSetUp.append(WorkspaceToolChange.NotSetUp(project: root, made: names, notCopied: notCopied))
        }
        return notSetUp
    }

    /// Why the caller gets no workspace whatever it asks: Settings forbid it, the Mac told nothing of the project's
    /// settings, the caller works in no workspace, or the project's workspaces were not read; `nil` when it may.
    private static func creationRefusal(
        by settings: MacAgentSettings,
        from caller: ToolWorkspace,
        in project: ToolProject
    ) -> String? {
        guard settings.canCreateWorkspaces else { return WorkspaceCreationWords.creationOff }
        // The setup, copy list and approvals the user keeps on the Mac; the machine's own are not the user's.
        guard settings.preferences(of: project.root) != nil else {
            return WorkspaceCreationWords.projectSettingsNotTold(project.name)
        }
        if project.rootProjects != nil {
            // A folder's workspaces are its records: the main checkout's agent and a workspace's of the folder create.
            guard caller.isMain || caller.group != nil else {
                return AddedProjectWords.notOfProjects(caller.name, of: project.name)
            }
            return project.layout == nil ? notLaidOutForCreation(project) : nil
        }
        guard caller.isMain || caller.entry?.kind.isWorkspace == true else {
            return WorkspaceCreationWords.notWorkspace(caller.name)
        }
        guard project.layout != nil, project.listed != nil else { return notLaidOutForCreation(project) }
        return nil
    }

    static func notLaidOutForCreation(_ project: ToolProject) -> String {
        "Drakkar has not read the workspaces of \(project.name) since its host started. Try again in a moment."
    }

    // MARK: - Checks

    /// Why the backlog tasks the tasks name cannot go in progress: a number with no task, a task in progress in
    /// another workspace, or one named twice; `nil` when every one can.
    func backlogRefusal(
        of tasks: [WorkspaceTaskArguments],
        in project: ToolProject,
        on engine: isolated some CreationsEngine
    ) async -> String? {
        let numbers = tasks.compactMap(\.backlogTask)
        guard !numbers.isEmpty else { return nil }
        let files = engine.backlogFiles
        let backlog = await files.content(of: PathKey.normalized(project.root)).replica.backlog
        let listed = Set(project.workspaces.map(\.key))
        var seen: Set<Int> = []
        for number in numbers {
            guard seen.insert(number).inserted else { return WorkspaceCreationWords.namedTwice(number) }
            guard let task = backlog.task(number) else { return BacklogToolAnswers.message(.noTask(number)) }
            if task.isHeld(listed: listed.contains), let workspace = task.link?.workspace {
                return BacklogToolAnswers.message(.heldByWorkspace(workspace))
            }
        }
        return nil
    }

    /// Each task's creation, or why its name is refused: taken in the project, by a creation under way, by the call
    /// itself, or a name Drakkar gives itself.
    private func plan(  // swiftlint:disable:this function_parameter_count
        _ tasks: [WorkspaceTaskArguments],
        from caller: ToolWorkspace,
        in project: ToolProject,
        branchTypes: [String],
        taken: TakenBranches,
        numbersTakenNames: Bool
    ) -> [ChildPlan] {
        let rootKey = PathKey.normalized(project.root)
        let names = Set(([project.main] + project.workspaces + project.others).map { $0.name.lowercased() })
        // The children made before the project's list shows them hold their names too.
        starts.made = starts.made.filter { FileManager.default.fileExists(atPath: $0.value) }
        let creating = starts.holding(in: rootKey)
        let holders = ChildNameHolders(
            project: project.name,
            names: names.union(creating),
            branches: taken.local.union(creating)
        ) { taken.trashed[rootKey + "\n" + $0] }
        let mainBase = project.main.branch ?? "HEAD"
        let parentBase = caller.isMain ? mainBase : caller.branch ?? caller.entry?.worktree.head ?? "HEAD"
        var chosen: Set<String> = []
        return tasks.map { task in
            var name = ChildWorkspaceNaming.name(task.name, task: task.task, slug: BranchName.asciiSlug(of:maxLength:))
            let type = ChildWorkspaceNaming.branchType(task.type, offered: branchTypes)
            let branchOf = { (name: String) in type.map { "\($0)/\(name)" } ?? name }
            let conflictOf = { (name: String) in
                ChildWorkspaceNaming.conflict(name, branch: branchOf(name), chosen: chosen, in: [holders])
            }
            if numbersTakenNames { name = ChildWorkspaceNaming.numbered(name) { conflictOf($0) == nil } }
            let branch = branchOf(name)
            if let conflict = conflictOf(name) {
                return ChildPlan(task: task.task, name: name, branch: branch, refusal: conflict.message(for: name))
            }
            chosen.insert(name.lowercased())
            let base: String =
                switch task.base {
                case .parent: parentBase
                case .main: mainBase
                case .ref(let ref):
                    ChildWorkspaceNaming.readsMainCheckout(ref, mainBranch: project.main.branch, branches: taken.local)
                        ? mainBase : ref
                }
            return ChildPlan(
                task: task.task,
                name: name,
                branch: branch,
                base: base,
                backlogTask: task.backlogTask,
                agent: task.agent,
                model: task.model
            )
        }
    }

    /// The branches a child's name may not take in a project.
    struct TakenBranches {
        /// The project's local branches.
        var local: Set<String>
        /// The deleted workspaces whose worktrees, waiting in the trash, hold some of them, by normalized project root
        /// and branch on two lines (``trashedHolders(of:in:on:)``).
        var trashed: [String: TrashedBranchHolder]
    }

    /// The deleted workspaces whose worktrees, waiting in the trash, hold branches of the projects at `roots`, by
    /// normalized project root and branch on two lines; their names as the project at `root` keeps them.
    func trashedHolders(of roots: [URL], in root: URL, on engine: isolated some CreationsEngine) async
        -> [String: TrashedBranchHolder]
    {
        let held = await engine.deleter.trash.heldBranches(in: Set(roots.map { PathKey.normalized($0) }))
        guard !held.isEmpty else { return [:] }
        let names = await engine.preferences.entry(for: root).workspaceNames
        var holders: [String: TrashedBranchHolder] = [:]
        for entry in held {
            guard let branch = entry.record.branch else { continue }
            let folder = entry.record.original
            // A project's worktree of a workspace of several repositories sits in the workspace's folder.
            let renamed =
                names[PathKey.normalized(folder)] ?? names[PathKey.normalized(folder.deletingLastPathComponent())]
            let name = WorkspaceTitle.shown(renamed: renamed, branch: branch, folderName: entry.record.name)
            let project = PathKey.normalized(entry.record.projectRoot)
            holders[project + "\n" + branch] = TrashedBranchHolder(workspace: name, undoLeft: entry.undoLeft)
        }
        return holders
    }

    /// The line that says the new workspaces leave the caller's uncommitted changes behind; `nil` when none starts
    /// from it, it has none or git cannot tell.
    func uncommittedNote(
        of caller: ToolWorkspace,
        in project: ToolProject,
        tasks: [WorkspaceTaskArguments],
        on engine: isolated some CreationsEngine
    ) async -> String? {
        guard tasks.contains(where: { $0.base == .parent }) else { return nil }
        let nested = project.listed?.nestedByCopy.first { PathKey.normalized($0.key) == caller.key }?.value ?? []
        guard let status = try? await engine.deleter.git.status(in: caller.path).excluding(nested: nested),
            !status.changes.isEmpty, let head = status.head
        else { return nil }
        return WorkspaceCreationWords.leftBehind(caller.name, paths: status.changes.map(\.path), head: head)
    }

    /// True when a new workspace's setup will wait for "Run this setup?" (``setupGate(of:for:preferences:)``).
    private func setupWaits(in project: URL, preferences: ProjectPreferences, on engine: isolated some CreationsEngine)
        async
        -> Bool
    {
        let settings = await engine.maker.settings(of: project, preferences: preferences)
        guard let setup = settings.start(.setup) else { return false }
        return setupGate(of: setup, for: project, preferences: preferences) == .waits
    }

    /// What the setup `setup` of a new workspace of `project` does: the open questions are the children of the
    /// project that wait for an answer about them.
    func setupGate(of setup: WorkspaceCommandStart, for project: URL, preferences: ProjectPreferences) -> SetupGate {
        let key = PathKey.normalized(project)
        let asked = starts.waiting.values.filter {
            PathKey.normalized($0.wait.project) == key
        }
        return preferences.setupGate(for: setup, asked: asked.map(\.wait.commands))
    }

    // MARK: - Making a child

    /// What every child of one call shares.
    private final class ChildCreation: Sendable {
        /// The root of the project's main checkout.
        let project: URL
        let projectName: String
        /// The normalized paths of the workspaces the project lists.
        let listed: Set<String>
        let layout: WorktreeLayout
        /// The caller's workspace, `nil` for the main checkout.
        let parent: URL?
        let parentBranch: String?
        /// The caller's pane and session.
        let requester: String?
        let session: String?
        let preferences: ProjectPreferences
        /// True when the children's setup waits for "Run this setup?".
        let waits: Bool
        /// Names the call.
        let batch = UUID()

        init(
            project: URL,
            projectName: String,
            listed: Set<String>,
            layout: WorktreeLayout,
            parent: URL?,
            parentBranch: String?,
            requester: String?,
            session: String?,
            preferences: ProjectPreferences,
            waits: Bool
        ) {
            self.project = project
            self.projectName = projectName
            self.listed = listed
            self.layout = layout
            self.parent = parent
            self.parentBranch = parentBranch
            self.requester = requester
            self.session = session
            self.preferences = preferences
            self.waits = waits
        }
    }

    /// Makes one child and answers once its worktree is added or its creation failed; its copy, setup and agent go
    /// on after that.
    private func makeChild(_ plan: ChildPlan, _ creation: ChildCreation, on engine: isolated some CreationsEngine) async
        -> JSONValue
    {
        await withCheckedContinuation { (answered: CheckedContinuation<JSONValue, Never>) in
            // Answered once: on the add, or with the failure that came before it.
            let waiting = Mutex<CheckedContinuation<JSONValue, Never>?>(answered)
            engine.background.run {
                await engine.isolated {
                    await $0.creations.runChild(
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

    /// Makes one child: its worktree, its files, its backlog task, then its setup and its agent.
    private func runChild(
        _ plan: ChildPlan,
        _ creation: ChildCreation,
        added: @escaping @Sendable (JSONValue) -> Void,
        on engine: isolated some CreationsEngine
    ) async {
        let rootKey = PathKey.normalized(creation.project)
        defer {
            starts.reserved.remove(rootKey + "\n" + plan.name.lowercased())
            starts.reserved.remove(rootKey + "\n" + plan.branch)
        }
        let agent = agent(of: plan.agent, askedBy: creation.requester, on: engine)
        let startOf: @Sendable (Workspace, PortBlock?, UUID?) -> ChildStart = { workspace, ports, markerID in
            ChildStart(
                project: creation.project,
                projectName: creation.projectName,
                layout: creation.layout,
                workspace: workspace,
                name: plan.name,
                ports: ports,
                markerID: markerID,
                task: plan.task,
                agent: agent,
                requester: creation.requester,
                model: plan.model
            )
        }
        let options = WorkspaceOptions(
            base: plan.base,
            branch: plan.branch,
            parent: creation.parent,
            parentBranch: creation.parentBranch,
            task: plan.task,
            createdBy: .agent,
            paneID: creation.requester,
            sessionID: creation.session
        )
        let made = MadeFolders(scopes: engine.editScopes)
        let tell: @Sendable (WorkspaceCreationEvent) -> Void = { [weak engine] event in
            guard case .added(let workspace) = event else { return }
            // Known as a child of the agent that asked before the answer reaches it, and so before its end of turn.
            made.add(
                workspace.path,
                as: EditScopes.Creation(
                    project: creation.project,
                    folder: workspace.path,
                    branch: workspace.branch,
                    createdBy: .agent,
                    requester: AgentRequester(pane: creation.requester, session: creation.session)
                )
            )
            // It holds its creator until its agent starts, or its setup fails.
            engine?.queueWork(
                ToldWork(change: .setup(workspace: workspace.path.path(percentEncoded: false), .preparing)) {}
            )
            let entry = ChildEntry.added(
                name: plan.name,
                branch: plan.branch,
                path: workspace.path,
                waits: creation.waits
            )
            added(entry)
            engine?.background.run { [weak engine] in
                let markerID = await engine?.maker.markerID(of: workspace.path)
                await engine?.isolated {
                    $0.creations.noteAdded(
                        startOf(workspace, nil, markerID),
                        reserved: rootKey + "\n" + plan.branch,
                        on: $0
                    )
                }
            }
        }
        let prepared: PreparedWorkspace
        do {
            prepared = try await engine.maker.create(
                options,
                in: creation.project,
                layout: creation.layout,
                preferences: creation.preferences,
                events: tell
            )
        } catch {
            made.end()
            added(ChildEntry.failed(Self.creationFailure(DiskWorkspaceMaker.worktreeError(error))))
            return
        }
        starts.made[rootKey + "\n" + plan.name.lowercased()] = prepared.workspace.path.path(percentEncoded: false)
        made.end()
        let key = PathKey.normalized(prepared.workspace.path)
        if let number = plan.backlogTask {
            let link = BacklogLink.workspace(BacklogWorkspace(path: key, branch: prepared.workspace.branch))
            let listed = creation.listed.union([key])
            await engine.record(.taken(task: number, link: link), inBacklogOf: rootKey) { listed.contains($0) }
        }
        let markerID = await engine.maker.markerID(of: prepared.workspace.path)
        let start = startOf(prepared.workspace, prepared.ports, markerID)
        note(WorkspaceSetup(.preparing, agent: .comes), of: start, on: engine)
        await setUp(start, on: engine)
    }

    func agent(of plan: AgentKind?, askedBy requester: String?, on engine: isolated some CreationsEngine) -> AgentKind {
        plan ?? engine.followedAgent(of: requester ?? "")
    }

    /// The agent's words for a creation that failed, as the Mac's window words its own.
    static func creationFailure(_ error: WorktreeError) -> String {
        if case .needsFirstCommit = error { return ErrorText.of(error) }
        return CreationFailureWords(error, message: ErrorText.of(error)).sentence
    }

    // MARK: - Setup

    /// Runs the child's setup as the Mac allowed it, then starts its agent; a setup the user has not approved waits
    /// for the answer, one the user skipped does not run unless a question about it is open, which it joins.
    func setUp(_ start: ChildStart, on engine: isolated some CreationsEngine) async {
        if start.group != nil { return await setUpGroup(start, on: engine) }
        let key = PathKey.normalized(start.workspace.path)
        let told = engine.macSettings
        let preferences = told?.preferences(of: start.project) ?? ProjectPreferences(root: start.project)
        let settings = await engine.maker.settings(of: start.project, preferences: preferences)
        // Re-check after await: Mac settings told meanwhile may answer the question; a wait would miss them.
        guard engine.macSettings == told else { return await setUp(start, on: engine) }
        let setup = settings.start(.setup)
        if let setup, let commands = setup.approvable,
            case let gate = setupGate(of: setup, for: start.project, preferences: preferences), gate != .runs
        {
            guard gate == .skips else {
                wait(start, commands: commands, origin: setup.origin, preferences, on: engine)
                return
            }
            let skipped = WorkspaceCommandRun(
                .needsApproval(command: setup.text, commands: commands, origin: setup.origin),
                command: setup.text,
                started: Date(),
                duration: .zero
            )
            await engine.runLog.change(.record(skipped, as: .setup, workspace: key))
            note(WorkspaceSetup(.skipped, agent: .comes), of: start, on: engine)
            await startAgent(start, on: engine)
            return
        }
        let request = ScriptRequest(
            script: .setup,
            workspace: start.workspace.path,
            project: start.project,
            preferences: preferences,
            variables: .marker(projects: nil)
        )
        // Running from now on for the settings tools: no second setup starts there meanwhile.
        engine.markRunning(key, RunningSetup(isFull: false, command: setup?.text ?? ""))
        if setup != nil { note(WorkspaceSetup(.running, agent: .comes, actions: [.stop]), of: start, on: engine) }
        let ran = await engine.runStoppable(as: [key]) { [maker = engine.maker] in
            await maker.run(request, started: { _ in })
        }
        engine.markRunning(key, nil)
        // Re-check after await: the workspace may have been deleted while its setup ran.
        guard Self.isThere(start) else { return forgetSetup(at: key, on: engine) }
        guard let ran else {
            note(WorkspaceSetup(.preparing, agent: .comes), of: start, on: engine)
            await startAgent(start, on: engine)
            return
        }
        await engine.runLog.change(.record(ran.run, as: .setup, workspace: key))
        switch ran.outcome {
        case .needsApproval(_, let commands, let origin):
            // The commands or their approval changed since they were read.
            guard engine.macSettings == told else { return await setUp(start, on: engine) }
            wait(start, commands: commands, origin: origin, preferences, on: engine)
        case let outcome where outcome.succeeded:
            note(WorkspaceSetup(.succeeded, agent: .comes), of: start, on: engine)
            await startAgent(start, on: engine)
        default:
            note(WorkspaceSetup(endedWith: ran.run.result, holdsAgent: true), of: start, on: engine)
            // Its agent does not start: the failed setup is the child's report to its creator.
            let output = WorkspaceToolFacts.lastLines(of: ran.run.failureText)
            engine.queueWork(
                ToldWork(
                    change: .setup(workspace: start.workspace.path.path(percentEncoded: false), .failed(output: output))
                ) {}
            )
        }
    }

    /// Keeps the child waiting for "Run this setup?" and tells the clients.
    private func wait(
        _ start: ChildStart,
        commands: WorkspaceCommands,
        origin: SetupOrigin,
        _ preferences: ProjectPreferences,
        on engine: isolated some CreationsEngine
    ) {
        let key = PathKey.normalized(start.workspace.path)
        let wait = HostSetupWait(
            workspace: start.workspace.path.path(percentEncoded: false),
            project: start.project.path(percentEncoded: false),
            commands: commands,
            origin: origin,
            request: Self.request(adding: commands, origin, preferences)
        )
        starts.waiting[key] = WaitingChild(wait: wait, start: start)
        note(WorkspaceSetup(.waitsForApproval, agent: .comes), of: start, on: engine)
        engine.publish(.setupWaiting(wait), key: wait.workspace)
    }

    /// The agent's request whose Allow the commands of a waiting setup need; `nil` for commands that need only their
    /// approval.
    static func request(adding commands: WorkspaceCommands, _ origin: SetupOrigin, _ preferences: ProjectPreferences)
        -> UUID?
    {
        guard case .agent = origin, let request = preferences.commandsRequest,
            request.change.edits.contains(where: { $0.value.applied(to: nil) == commands.text(of: $0.key) })
        else { return nil }
        return request.id
    }

    /// Keeps the Mac's settings a client told in place of the last ones (`agent.settings`), and goes on with the
    /// children whose setup the user answered since.
    func keepMacSettings(_ settings: MacAgentSettings, on engine: isolated some CreationsEngine) {
        guard engine.keepSettings(settings) else { return }
        settleWaitingSetups(on: engine)
    }

    /// Goes on with the children whose setup waits, after the Mac told its settings again: each whose commands the
    /// user approved or skipped since, or whose agent's request was answered or replaced, runs its setup or goes
    /// without, and its agent starts.
    private func settleWaitingSetups(on engine: isolated some CreationsEngine) {
        guard let settings = engine.macSettings else { return }
        for (key, child) in starts.waiting {
            // The project whose commands wait: a project of the folder for a workspace of several repositories.
            let project = URL(filePath: child.wait.project, directoryHint: .isDirectory)
            let preferences = settings.preferences(of: project) ?? ProjectPreferences(root: project)
            let commands = child.wait.commands
            // A setup the user typed meanwhile is the project's: the one an agent asked to add no longer holds.
            let isAnswered =
                child.wait.request.map { $0 != preferences.commandsRequest?.id || preferences.setupCommand != nil }
                ?? preferences.approvedCommands.contains(commands)
            guard isAnswered || preferences.skippedCommands.contains(commands) else { continue }
            // Out of the wait at once: settings told again while its setup runs start nothing more.
            starts.waiting[key] = nil
            engine.publish(.setupSettled, key: child.wait.workspace)
            // A workspace of several repositories goes on once none of its projects waits.
            let folder = child.start.workspace.path
            if child.start.group != nil,
                starts.waiting.values.contains(where: { $0.start.workspace.path == folder })
            {
                continue
            }
            engine.background.run { await engine.isolated { await $0.creations.setUp(child.start, on: $0) } }
        }
    }

    /// True while the child's workspace is on disk: a Delete moves it away at once, while the project's list may not
    /// have the workspace yet.
    static func isThere(_ start: ChildStart) -> Bool {
        FileManager.default.fileExists(atPath: start.workspace.path.path(percentEncoded: false))
    }

    /// Forgets the child at `folder` whose setup waits, and the agent the engine started there no client showed yet, as
    /// when its workspace went.
    func forgetWaitingSetup(at folder: URL, on engine: isolated some CreationsEngine) {
        let key = PathKey.normalized(folder)
        let started = starts.started.values.filter {
            PathKey.normalized($0.workspace.folder) == key
        }
        for agent in started { forgetStartedAgent(agent.agentID, on: engine) }
        forgetSetup(at: key, on: engine)
        // The projects of a workspace of several repositories wait by their worktrees.
        let gone = starts.waiting.filter { waiting, child in
            waiting == key || PathKey.normalized(child.start.workspace.path) == key
        }
        for (waiting, child) in gone {
            starts.waiting[waiting] = nil
            engine.publish(.setupSettled, key: child.wait.workspace)
        }
    }

    // MARK: - The agent

    /// Starts the child's agent on its task in a session of the machine, placed in its workspace.
    func startAgent(_ start: ChildStart, on engine: isolated some CreationsEngine) async {
        let folder = start.workspace.path.path(percentEncoded: false)
        let agentID = UUID().uuidString.lowercased()
        let sessionID = start.agent.newSessionID()
        let placement = AgentPlacement(
            agentID: agentID,
            workspace: AgentWorkspace(
                project: start.project.path(percentEncoded: false),
                folder: folder,
                id: start.markerID?.uuidString,
                addedFolders: Self.added(start.group?.leftOut),
                projectName: start.projectName
            )
        )
        let params = AgentRunParams(
            agent: start.agent,
            session: .request(sessionID: sessionID, prompt: start.task),
            cwd: folder,
            environment: WorkspaceEnvironment.variables(
                ofAgentIn: WorkspaceEnvironment.Place(
                    folder: start.workspace.path,
                    ports: start.ports,
                    group: start.group.map { .init(root: start.project, projects: $0.projects) }
                ),
                layout: start.layout
            ),
            size: Self.backgroundSize,
            placement: placement,
            model: start.model
        )
        let session: TerminalSessionID
        do {
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard let opened = try await launch(params, while: { Self.isThere(start) }, on: engine) else {
                return forgetSetup(at: PathKey.normalized(start.workspace.path), on: engine)
            }
            session = opened
        } catch {
            engine.log.error("The agent of a new workspace did not start", error: error)
            noteAgentNotStarted(start, on: engine)
            engine.queueWork(
                ToldWork(change: .setup(workspace: folder, .failed(output: WorkspaceCommandRun.agentDidNotStart))) {}
            )
            return
        }
        // Ready: its agent runs, and holds its creator from now on as any agent does.
        engine.queueWork(ToldWork(change: .setup(workspace: folder, nil)) {})
        show(
            HostStartedAgent(
                agentID: agentID,
                agent: start.agent,
                workspace: placement.workspace ?? AgentWorkspace(project: "", folder: folder),
                session: session,
                sessionID: sessionID,
                requester: start.requester
            ),
            on: engine
        )
        noteAgentStarted(start, on: engine)
    }

    static func added(_ folders: [URL]?) -> [String]? {
        guard let folders, !folders.isEmpty else { return nil }
        return folders.map { $0.path(percentEncoded: false) }
    }

    func show(_ started: HostStartedAgent, on engine: isolated some CreationsEngine) {
        starts.started[started.agentID] = started
        engine.publish(.agentStarted(started), key: started.agentID)
    }

    func launch(
        _ params: AgentRunParams,
        while isThere: () -> Bool = { true },
        on engine: isolated some CreationsEngine
    ) async throws -> TerminalSessionID? {
        guard params.session.namesOnlyUUIDs else { throw HostError.notFound }
        let agentID = params.placement.agentID
        let launch = try await engine.agentTerminal(for: params)
        guard isThere() else { return nil }
        engine.places.place(params.placement)
        engine.followLiveSource(at: launch.liveSourceAddress, ofPane: agentID, kind: params.agent)
        await queueLaunch(of: params, endsWhenIdle: launch.endsWhenIdle, on: engine)
        do {
            let opened = try await engine.terminals.open(launch.terminal)
            guard case .session(let id) = opened else { throw HostError.refused(.notOnThisMachine) }
            engine.queueTerminal(opened, ofAgent: agentID)
            return id
        } catch {
            engine.places.forget(agentID)
            throw error
        }
    }

    /// Hands the launch of the agent of `agentID` to its turn, and waits until it is queued after the hooks read so
    /// far: its first hook comes after it.
    private func queueLaunch(
        of params: AgentRunParams,
        endsWhenIdle: Bool,
        on engine: isolated some CreationsEngine
    ) async {
        let launched = AgentTurnFact.launched(
            withPrompt: params.session.prompt != nil,
            session: params.session.runningSession
        )
        let told = AgentTurnParams(agentID: params.placement.agentID, fact: launched)
        await withCheckedContinuation { (queued: CheckedContinuation<Void, Never>) in
            engine.queueTold(
                ToldTurnFact(told: told, agent: params.agent, endsWhenIdle: endsWhenIdle, origin: "") {
                    queued.resume()
                }
            )
        }
    }

    /// Forgets the agent the engine started in the pane `agentID`, whose pane a client closed.
    func forgetStartedAgent(_ agentID: String, on engine: isolated some CreationsEngine) {
        guard starts.started.removeValue(forKey: agentID) != nil else { return }
        engine.publish(.agentForgotten, key: agentID)
    }

    /// The topic's state.
    func agentStartsSnapshot(on engine: isolated some CreationsEngine) -> JSONValue {
        [
            "started": Self.json(Array(starts.started.values)),
            "waiting": Self.json(starts.waiting.values.map(\.wait)),
            "running": Self.json(
                engine.runningSetupRuns.map {
                    HostRunningSetup(workspace: $0.key, isFull: $0.value.isFull, command: $0.value.command)
                }
            ),
        ]
    }

    /// The size the session of an agent no surface shows yet starts at; a client that shows it sets its own.
    static let backgroundSize = TerminalSize(cols: 120, rows: 40)

    private static func json(_ value: some Encodable) -> JSONValue {
        (try? JSONValue(encoding: value)) ?? .null
    }
}

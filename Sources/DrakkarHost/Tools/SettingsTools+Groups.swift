import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A project's setup a workspace of several repositories runs, by the Mac's settings of that project.
struct GroupRunTarget: Sendable {
    let name: String
    /// The project's main checkout.
    let project: URL
    /// The project's worktree in the workspace.
    var worktree: URL
    let preferences: ProjectPreferences
    let settings: ProjectWorkspaceSettings
}

// The workspace settings tools of an agent in a folder of several repositories: the folder's summary of each project's
// setup, ports and runs, and the setups of a workspace's projects, each in its worktree in the folder's order, for this
// Mac's agents too, whose window runs the setups the engine decides; a trial workspace of the projects with a setup,
// which this Mac's window makes for its agents (`SettingsTools+Trials`). Each project runs by the Mac's settings of
// it, and only what the user allowed.
extension SettingsTools {
    // MARK: - Reading

    /// `workspace_settings` in a folder of several repositories without `project`: the folder's own settings when it
    /// has no git, and each project's place in the folder, ports, setup, commands and the last setup of its worktree
    /// in each workspace.
    func folderSummary(
        of project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings,
        on engine: isolated some SettingsToolsEngine
    ) async -> JSONValue {
        var json: [String: JSONValue] = [:]
        if !project.rootIsRepository {
            var own = await settingsObject(
                of: SettingsProject(root: project.root, name: project.name, preferences: preferences, isPlain: true),
                on: engine
            )
            own["name"] = .string(project.name)
            json["folder"] = .object(own)
        }
        let runs = await engine.runLog.load()
        let now = await runningNow(on: engine)
        var projects: [JSONValue] = []
        for (place, root) in (project.rootProjects ?? []).enumerated() {
            var object: [String: JSONValue] = [
                "project": .string(root.name),
                "place": .number(Double(place)),
                "ports": .string(WorkspaceSettingsWords.portsLine(place: place)),
            ]
            let isRoot = PathKey.normalized(root.path) == project.key
            guard let held = isRoot ? preferences : told.preferences(of: root.path) else {
                object["note"] = .string(told.notKnownNote(root.name))
                projects.append(.object(object))
                continue
            }
            let target = SettingsProject(root: root.path, name: root.name, preferences: held, isPlain: false)
            let settings = await engine.maker.settings(of: root.path, preferences: held)
            let inFile = if case .repository = settings.commandSource { true } else { false }
            let marked = settings.copyList.rows(marked: held.pendingLines)
            let pendingCopy = marked.filter { $0.mode == .copy }.map(\.path)
            let lines = await copyListFacts(
                of: target,
                sync: marked.filter { $0.mode == .sync }.map(\.path),
                copied: pendingCopy.isEmpty ? [] : settings.copy,
                marked: marked,
                on: engine
            )
            object["setup"] = settings.setup.map(JSONValue.string) ?? .null
            object["commands"] = .string(WorkspaceSettingsWords.Commands(settings: settings, preferences: held).text)
            let waiting = WorkspaceSettingsWords.waitingForAllow(
                sync: settings.sync.filter { lines.awaitsAllow($0) },
                copy: settings.copy.filter { lines.awaitsAllow(copyLine: $0) },
                shared: settings.pendingShared,
                commands: settings.awaiting,
                inFile: inFile
            )
            if let waiting { object["waiting_for_allow"] = .object(waiting) }
            if isRoot { object["note"] = .string(WorkspaceSettingsWords.folderItselfNote) }
            if let window = told.window {
                let worktrees = window.project(at: root.path)?.worktrees ?? []
                object["workspaces"] = .array(
                    worktrees.map { Self.memberRun(of: $0.name, runs.workspaces[$0.path]?.setup, now.at($0.path)) }
                )
            } else {
                object["workspaces"] = .array(Self.memberRuns(of: root.path, in: project, runs: runs, now: now))
            }
            projects.append(.object(object))
        }
        json["projects"] = .array(projects)
        return .object(json)
    }

    /// The last setup of the worktree of the project at `root` in each workspace of the folder that holds it, by the
    /// workspace's name.
    private static func memberRuns(of root: URL, in project: ToolProject, runs: WorkspaceRuns, now: RunningNow)
        -> [JSONValue]
    {
        project.workspaces.compactMap { workspace -> JSONValue? in
            guard let member = workspace.group?.member(of: root) else { return nil }
            let key = PathKey.normalized(member.worktree)
            return Self.memberRun(of: workspace.name, runs.workspaces[key]?.setup, now.at(key))
        }
    }

    /// The last setup of a project's worktree in the workspace `name`, and whether a setup or teardown runs there now.
    private static func memberRun(of name: String, _ setup: WorkspaceCommandRun?, _ now: WorkspaceRunning?)
        -> JSONValue
    {
        var object: [String: JSONValue] = [
            "workspace": .string(name),
            "setup": setup.map { .object(WorkspaceSettingsWords.setupRun($0)) } ?? "no run recorded",
        ]
        if now != nil { object["now"] = "a setup or teardown is running" }
        return .object(object)
    }

    // MARK: - Running

    /// `run_workspace_setup` in the workspace of several repositories `workspace`.
    ///
    /// The setup, or the full setup, of each of its projects that has one, or only of the project `name`, each in its
    /// own worktree, in the folder's order. The folder's own settings never run there. For this Mac's `window` the
    /// engine only decides, and the window runs them.
    func runGroupSetup(  // swiftlint:disable:this function_parameter_count
        _ group: WorkspaceGroup,
        in workspace: ToolWorkspace,
        only name: String?,
        full: Bool,
        of project: ToolProject,
        told: ToldSettings,
        window: WindowCall?,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let id = workspace.name
        let targets: [GroupRunTarget]
        switch await groupTargets(
            of: group,
            named: id,
            only: name,
            full: full,
            in: project,
            told: told,
            window: window,
            on: engine
        ) {
        case .success(let found): targets = found
        case .failure(let refusal): return refuse(refusal.message)
        }
        let refusal = await groupRefusal(
            toRun: targets,
            in: workspace,
            of: group,
            full: full,
            rows: window?.rows,
            on: engine
        )
        if let refusal { return refuse(refusal) }
        let limit = runs.answerLimit
        let names = targets.map(\.name)
        let words = RunSetupWords(
            name: id,
            full: full,
            projects: names,
            project: project.root,
            preferences: nil,
            wait: limit,
            onRow: window != nil
        )
        if let window {
            let apply = WorkspaceToolApply.RunSetup(workspace: workspace.key, full: full, projects: names, wait: limit)
            return engine.applying(.runSetup(apply), words: .runSetup(words), for: window)
        }
        let running = startGroupSetups(
            targets,
            full: full,
            folder: workspace.key,
            projects: group.projectNames(in: (project.rootProjects ?? []).map(\.path)),
            on: engine
        )
        let outcome: WorkspaceToolApplied.Outcome =
            switch await wait(for: running, on: engine) {
            case .ended(let ran): .groupRan(ran.map { WorkspaceToolApplied.ProjectRun(project: $0.name, run: $0.run) })
            case .stillRunning: .stillRuns
            }
        return await runSetupAnswer(words, outcome, on: engine)
    }

    /// One project's run of a workspace of several repositories, for the agent: a setup or full setup not allowed as
    /// it is when it ran did not run, on this Mac's row and on a server alike.
    static func facts(of run: WorkspaceCommandRun?, project: String) -> JSONValue {
        guard let run else { return WorkspaceSettingsWords.groupRunNotRun(project, notAllowed: false) }
        if run.result == .notApproved { return WorkspaceSettingsWords.groupRunNotRun(project, notAllowed: true) }
        var object = WorkspaceSettingsWords.setupRun(run)
        object["project"] = .string(project)
        return .object(object)
    }

    /// The projects of `group` whose setup, or full setup with `full`, runs, in the folder's order: only the project
    /// `name` with one, else each that has the command.
    ///
    /// A project whose settings are not known, or whose worktree this Mac's `window` does not show yet, refuses the
    /// call.
    private func groupTargets(  // swiftlint:disable:this function_parameter_count
        of group: WorkspaceGroup,
        named id: String,
        only name: String?,
        full: Bool,
        in project: ToolProject,
        told: ToldSettings,
        window: WindowCall?,
        on engine: isolated some SettingsToolsEngine
    ) async -> Result<[GroupRunTarget], WorkspaceToolRefusal> {
        let command = full ? "full setup" : "setup"
        let roots = project.rootProjects ?? []
        let members = roots.filter { PathKey.normalized($0.path) != project.key && group.member(of: $0.path) != nil }
        var chosen = members
        if let name {
            guard let root = roots.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                return .failure(
                    WorkspaceToolRefusal(
                        message: WorkspaceSettingsWords.unknownProject(
                            name,
                            in: project.name,
                            projects: roots.map(\.name)
                        )
                    )
                )
            }
            let names = members.map(\.name)
            if PathKey.normalized(root.path) == project.key {
                return .failure(
                    WorkspaceToolRefusal(
                        message: WorkspaceSettingsWords.folderItselfRuns(
                            root.name,
                            in: id,
                            command: command,
                            projects: names
                        )
                    )
                )
            }
            guard group.member(of: root.path) != nil else {
                let message = WorkspaceSettingsWords.notInWorkspace(root.name, of: id, projects: names)
                return .failure(WorkspaceToolRefusal(message: message))
            }
            chosen = [root]
        }
        var targets: [GroupRunTarget] = []
        for root in chosen {
            guard let member = group.member(of: root.path) else { continue }
            let shown = window.map { $0.rows.row(at: PathKey.normalized(member.worktree)) != nil } ?? true
            guard let preferences = told.preferences(of: root.path), shown else {
                let refusal =
                    window == nil
                    ? WorkspaceCreationWords.projectSettingsNotTold(root.name)
                    : WorkspaceSettingsWords.stillReading(root.name, in: id)
                return .failure(WorkspaceToolRefusal(message: refusal))
            }
            let settings = await engine.maker.settings(of: root.path, preferences: preferences)
            // Without a name, a project with nothing to run is left out; named, its refusal says so.
            if name == nil, (full ? settings.fullSetup : settings.setup) == nil { continue }
            targets.append(
                GroupRunTarget(
                    name: root.name,
                    project: root.path,
                    worktree: member.worktree,
                    preferences: preferences,
                    settings: settings
                )
            )
        }
        guard !targets.isEmpty else {
            let message = WorkspaceSettingsWords.nothingToRunInGroup(id, command: command)
            return .failure(WorkspaceToolRefusal(message: message))
        }
        return .success(targets)
    }

    /// Why the setups of `targets` in the workspace of several repositories `workspace` must not run now, `nil` when
    /// they may: the workspace's as this Mac's window shows it in `rows`, or as the engine knows it, then each project's.
    ///
    /// Every check comes after the one await: the caller starts the setups right after, so a call or a Delete alongside
    /// finds the workspace running.
    private func groupRefusal(  // swiftlint:disable:this function_parameter_count
        toRun targets: [GroupRunTarget],
        in workspace: ToolWorkspace,
        of group: WorkspaceGroup,
        full: Bool,
        rows: WorkspaceRowsFacts?,
        on engine: isolated some SettingsToolsEngine
    ) async -> String? {
        let logged = await engine.runLog.load()
        let id = workspace.name
        let key = workspace.key
        let byWindow = rows != nil
        let row = rows?.row(at: key)
        if row?.busy == .creating || (!byWindow && engine.editScopes.creatingKeys().contains(key)) {
            return WorkspaceSettingsWords.stillCreating(id)
        }
        if row?.busy == .deleting || engine.foldersBeingRemoved.contains(key) {
            return WorkspaceSettingsWords.beingDeleted(id)
        }
        if row?.setup == .running { return WorkspaceSettingsWords.groupAlreadyRunning(id, full: false) }
        if row?.fullSetup == .running { return WorkspaceSettingsWords.groupAlreadyRunning(id, full: true) }
        if let running = byWindow ? runs.running[key] : runningSetups()[key] {
            return WorkspaceSettingsWords.groupAlreadyRunning(id, full: running.isFull)
        }
        let waiting = engine.waitingStarts
        if row?.setup == .waitingForApproval
            || group.members.contains(where: { waiting[PathKey.normalized($0.worktree)] != nil })
        {
            return WorkspaceSettingsWords.waitsForAnswer(id)
        }
        for target in targets {
            let member = ToolWorkspace(name: "\(target.name) in \(id)", path: target.worktree, isMain: false)
            let facts = SetupFacts(
                settings: target.settings,
                preferences: target.preferences,
                lastSetup: logged.workspaces[member.key]?.setup,
                rows: rows
            )
            if let refusal = setupRefusal(member, of: target.name, facts, full: full, on: engine) { return refusal }
        }
        return nil
    }

    /// Starts the setups, or full setups with `full`, of `targets` one after another, each counted as running, and the
    /// workspace's folder too, from now until it ends, and records each run.
    ///
    /// - Returns: Each project's run, `nil` for one whose worktree went away.
    func startGroupSetups(
        _ targets: [GroupRunTarget],
        full: Bool,
        folder: String,
        projects: [String],
        on engine: isolated some SettingsToolsEngine
    ) -> Task<[(name: String, run: WorkspaceCommandRun?)], Never> {
        let command = Self.command(full: full)
        // Running from the check on, with no await between: a call or a Delete alongside is refused.
        markRunning(folder, RunningSetup(isFull: full, command: targets.first.map(command) ?? ""), on: engine)
        return engine.background.run {
            await engine.isolated {
                await $0.settingsTools.runGroupSetups(targets, full: full, folder: folder, projects: projects, on: $0)
            }
        }
    }

    private static func command(full: Bool) -> @Sendable (GroupRunTarget) -> String {
        { target in (full ? target.settings.fullSetup : target.settings.setup) ?? "" }
    }

    private func runGroupSetups(
        _ targets: [GroupRunTarget],
        full: Bool,
        folder: String,
        projects: [String],
        on engine: isolated some SettingsToolsEngine
    ) async -> [(name: String, run: WorkspaceCommandRun?)] {
        defer { markRunning(folder, nil, on: engine) }
        let command = Self.command(full: full)
        let maker = engine.maker
        var ran: [(name: String, run: WorkspaceCommandRun?)] = []
        for target in targets {
            // Stop setup of the folder: the projects after the one it stopped do not run.
            if isStopped(folder) { break }
            let key = PathKey.normalized(target.worktree)
            let running = RunningSetup(isFull: full, command: command(target))
            markRunning(folder, running, on: engine)
            markRunning(key, running, on: engine)
            let request = ScriptRequest(
                script: full ? .fullSetup : .setup,
                workspace: target.worktree,
                project: target.project,
                preferences: target.preferences,
                variables: .marker(projects: projects)
            )
            let result = await runStoppable(as: [folder, key], on: engine) {
                await SettingsTools.runScript(request, with: maker)
            }
            markRunning(key, nil, on: engine)
            if let result {
                await engine.runLog.change(.record(result.run, as: full ? .fullSetup : .setup, workspace: key))
            }
            ran.append((target.name, result?.run))
        }
        return ran
    }

    // MARK: - Trial

    /// `try_workspace_setup` in a folder of several repositories: a trial workspace of every project with a setup, or
    /// of the one `named` names, its setups run in the folder's order, then deleted as an agent's Delete does; this
    /// Mac's `window` makes it.
    func tryGroupSetup(  // swiftlint:disable:this function_parameter_count
        named: String?,
        in project: ToolProject,
        _ preferences: ProjectPreferences,
        told: ToldSettings,
        window: WindowCall?,
        agentID: String,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        let key = project.key
        if let running = runs.trials[key] { return await answer(running, asked: named, key: key, on: engine) }
        let chosen: [GroupRunTarget]
        switch await trialTargets(named: named, in: project, told: told, on: engine) {
        case .success(let found): chosen = found
        case .failure(let refusal): return refuse(refusal.message)
        }
        if let window {
            let targets = chosen.map { TrialPlan.Target(name: $0.name, root: $0.project) }
            let plan = TrialPlan(project: project, projects: targets, named: named)
            return await trialApply(plan, for: window, on: engine)
        }
        guard let layout = project.layout else { return refuse(Self.notReadYet(project)) }
        // Re-check after await: a trial may have started meanwhile.
        if let running = runs.trials[key] { return await answer(running, asked: named, key: key, on: engine) }
        let task = engine.background.run {
            await engine.isolated {
                await $0.settingsTools.runGroupTrial(
                    chosen,
                    in: project,
                    layout: layout,
                    preferences,
                    agentID: agentID,
                    on: $0
                )
            }
        }
        runs.trials[key] = EngineTrial(task: task, projects: chosen.map(\.name), named: named)
        return await answer(task, key: key, on: engine)
    }

    /// The answer of the trial `running` started by an earlier call, with what it did not try of `asked`.
    func answer(_ running: EngineTrial, asked: String?, key: String, on engine: isolated some SettingsToolsEngine) async
        -> AgentToolAnswer
    {
        var answer = await answer(running.task, key: key, on: engine)
        // What the window shows of the trial's Delete it shows once, for the call that started it.
        answer.change = nil
        if let note = WorkspaceSettingsWords.untried(asked, tried: running.projects, named: running.named) {
            answer.text += "\n" + note
        }
        return answer
    }

    /// The projects a trial in the folder `project` tries, or why none may: no setup, or commands the user has not
    /// allowed.
    private func trialTargets(
        named name: String?,
        in project: ToolProject,
        told: ToldSettings,
        on engine: isolated some SettingsToolsEngine
    ) async -> Result<[GroupRunTarget], WorkspaceToolRefusal> {
        let roots = project.rootProjects ?? []
        var chosen: [GroupRunTarget] = []
        for root in roots where PathKey.normalized(root.path) != project.key {
            if let name, root.name.lowercased() != name.lowercased() { continue }
            guard let preferences = told.preferences(of: root.path) else {
                return .failure(WorkspaceToolRefusal(message: told.notKnown(root.name)))
            }
            let settings = await engine.maker.settings(of: root.path, preferences: preferences)
            // Without a name a project with no setup stays out; named, its refusal says so.
            if name == nil, settings.setup == nil { continue }
            chosen.append(
                GroupRunTarget(
                    name: root.name,
                    project: root.path,
                    worktree: root.path,
                    preferences: preferences,
                    settings: settings
                )
            )
        }
        if let name, chosen.isEmpty {
            let isRoot = roots.contains {
                PathKey.normalized($0.path) == project.key && $0.name.lowercased() == name.lowercased()
            }
            return .failure(
                WorkspaceToolRefusal(
                    message: isRoot
                        ? WorkspaceSettingsWords.trialOfFolderItself(name)
                        : WorkspaceSettingsWords.unknownProject(name, in: project.name, projects: roots.map(\.name))
                )
            )
        }
        guard !chosen.isEmpty else {
            return .failure(WorkspaceToolRefusal(message: WorkspaceSettingsWords.nothingToTryInFolder(project.name)))
        }
        let refusals = chosen.compactMap { target -> String? in
            guard target.settings.setup != nil else { return WorkspaceSettingsWords.nothingToTry(target.name) }
            let commands = WorkspaceSettingsWords.Commands(settings: target.settings, preferences: target.preferences)
            return commands.runsWithoutAsking ? nil : WorkspaceSettingsWords.notTried(target.name, commands)
        }
        guard refusals.isEmpty else { return .failure(WorkspaceToolRefusal(message: refusals.joined(separator: " "))) }
        return .success(chosen)
    }

    /// Makes the trial workspace of `targets`, the folder's own repository with them, runs their setups and deletes
    /// it; the answer for the agent.
    private func runGroupTrial(  // swiftlint:disable:this function_parameter_count
        _ targets: [GroupRunTarget],
        in project: ToolProject,
        layout: WorktreeLayout,
        _ preferences: ProjectPreferences,
        agentID: String,
        on engine: isolated some SettingsToolsEngine
    ) async -> AgentToolAnswer {
        let own = project.rootIsRepository ? [project.root] : []
        let name = await trialName(in: project, roots: own + targets.map(\.project), on: engine)
        var options: [GroupProjectOptions] = []
        for root in own {
            options.append(
                GroupProjectOptions(
                    project: root,
                    layout: layout,
                    base: await engine.mainBranch(of: root),
                    preferences: preferences
                )
            )
        }
        for target in targets {
            do {
                options.append(
                    GroupProjectOptions(
                        project: target.project,
                        layout: try await engine.memberLayout(of: target.project, folder: layout),
                        base: await engine.mainBranch(of: target.project),
                        preferences: target.preferences
                    )
                )
            } catch {
                let words = WorkspaceCreations.creationFailure(DiskWorkspaceMaker.worktreeError(error))
                return AgentToolAnswer(
                    text: WorkspaceSettingsWords.trialNotMade(name, "\(target.name): \(words)"),
                    isError: true
                )
            }
        }
        let group: GroupWorkspaceOptions = GroupWorkspaceOptions(
            name: name,
            branch: Self.trialBranchType + "/" + name,
            root: project.root,
            layout: layout,
            rootPreferences: preferences,
            projects: options,
            allProjects: (project.rootProjects ?? []).map(\.path)
        )
        let prepared: PreparedGroup
        do throws(GroupCreationError) {
            prepared = try await engine.maker.createGroup(group, events: { _ in })
        } catch {
            let failure = CreationFailureWords(error, root: project.root, message: ErrorText.of(error.error)).sentence
            return AgentToolAnswer(text: WorkspaceSettingsWords.trialNotMade(name, failure), isError: true)
        }
        let record = WorkspaceGroup(
            id: group.id,
            name: prepared.name,
            branch: prepared.branch,
            root: project.root,
            folder: prepared.folder,
            members: group.orderedProjects.map { option in
                WorkspaceGroup.Member(
                    project: option.project,
                    worktree: WorkspaceGroup.memberFolder(of: option.project, root: project.root, in: prepared.folder),
                    base: option.base
                )
            },
            parent: nil,
            task: nil,
            createdBy: .user
        )
        await engine.keepGroup(record)
        let members = targets.compactMap { target -> GroupRunTarget? in
            var member = target
            guard let worktree = record.member(of: target.project)?.worktree else { return nil }
            member.worktree = worktree
            return member
        }
        let ran = await startGroupSetups(
            members,
            full: false,
            folder: PathKey.normalized(prepared.folder),
            projects: record.projectNames(in: group.allProjects),
            on: engine
        ).value
        let object: [String: JSONValue] = [
            "workspace": .string(name),
            "projects": .array(
                ran.map { entry in
                    ["project": .string(entry.name), "setup": WorkspaceSettingsWords.trialRun(entry.run)]
                }
            ),
            "deleted": .string(
                await engine.deleteTrialGroup(record, named: name, agentID: agentID)
            ),
        ]
        return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(object)))
    }
}

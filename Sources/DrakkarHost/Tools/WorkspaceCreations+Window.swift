import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// This Mac's window that asks for `create_workspaces`, and what it tells of the call.
struct CreationWindow: Sendable {
    let call: WindowCall
    let facts: CreationToolFacts
}

/// What the engine words a window's report of the children of `create_workspaces` by.
struct CreateWords: Sendable {
    /// The call, as ``EngineChildStarts/calls`` keeps it.
    let key: CreationCallKey
    let apply: UUID
    /// Takes the window's report, once.
    let report: AsyncStream<ChildrenReport>.Continuation
}

/// What the window reported of the children it made, with what it shows of the caller's project by then.
struct ChildrenReport: Sendable {
    let children: [WorkspaceToolApplied.MadeChild]
    let rows: WorkspaceRowsFacts?
}

/// What the engine decided of a window's call before any child is made.
private enum WindowPlan: Sendable {
    /// The call's answer: it was refused, or the name of every task was.
    case answered(CreationMade)
    /// Each task as the window makes it, or why it gets no workspace; the line on the caller's uncommitted changes.
    case orders([Result<WorkspaceTaskArguments, WorkspaceToolRefusal>], leftBehind: String?)
}

/// The branches each project of a window's call holds, and where its main checkout is.
private struct WindowTaken {
    /// The local branches by the project's normalized root.
    var branches: [String: Set<String>] = [:]
    /// The branch of the main checkout by the project's normalized root; none while detached.
    var mains: [String: String] = [:]
    /// The deleted workspaces whose worktrees, in the trash, hold branches (`trashedHolders`).
    var trashed: [String: TrashedBranchHolder] = [:]
}

// `create_workspaces` of this Mac's agents: the engine decides the call as for a server's agent (refusals, names,
// branches, bases) and words the answer, past the workspaces the window is making (`WorkspaceRowsFacts`), with the
// user's Settings the window tells (`CreationToolFacts`). The window makes the children as it makes its agents' (its
// "creating…" rows with Stop, "Run this setup?", the agents in background tabs, notices) on the answer's apply
// (`WorkspaceToolApply.createChildren`), and reports once each child's worktree is added or its creation failed, and
// again for a child whose creation fails after its add (`childFailed`). The engine keeps the call: the same call again
// gets the same children with their status now, by the window's rows, while they are made and for ten minutes after
// their setups ended.
extension WorkspaceCreations {
    /// `create_workspaces` for the agent of `window`: refused, answered from an earlier same call, or the children for
    /// the window to make.
    func createForWindow(  // swiftlint:disable:this function_parameter_count
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        window: CreationWindow,
        on engine: isolated some CreationsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (text: String) in AgentToolAnswer(text: text, isError: true) }
        if let refusal = Self.windowCreationRefusal(window.facts, from: caller, in: project) { return refuse(refusal) }
        let tasks: [WorkspaceTaskArguments]
        switch WorkspaceTaskArguments.parse(arguments, rootProjects: project.rootProjects?.map(\.name)) {
        case .success(let parsed): tasks = parsed
        case .failure(let error): return refuse(error.message)
        }
        if let unavailable = window.facts.unavailable, let agent = engine.adapters[unavailable.agent]?.agent {
            return refuse(WorkspaceCreationWords.unavailable(agent, unavailable.reason))
        }
        starts.forgetOldCalls()
        await forgetOldWindowCalls(rows: window.call.rows, on: engine)
        let key = CreationCallKey(agentID: window.call.agentID, parent: caller.key, tasks: tasks)
        if let earlier = starts.calls[key], earlier.origin == window.call.origin,
            let answer = await repeated(earlier, key: key, in: project, rows: window.call.rows, on: engine)
        {
            return answer
        }
        let (reports, report) = AsyncStream.makeStream(of: ChildrenReport.self)
        let words = CreateWords(key: key, apply: UUID(), report: report)
        let planned = Task {
            await engine.creations.windowPlan(tasks, from: caller, in: project, at: place, window: window, on: engine)
        }
        let call = CreationCall(
            made: Task {
                await engine.creations.madeByWindow(
                    await planned.value,
                    reports,
                    tasks: tasks,
                    in: project,
                    on: engine
                )
            },
            origin: window.call.origin,
            apply: words.apply
        )
        // Kept before the first await: the same call arriving meanwhile joins this one.
        starts.calls[key] = call
        guard case .orders(let orders, _) = await planned.value else {
            report.finish()
            let made = await call.made.value
            call.answered()
            if starts.calls[key] === call { starts.calls[key] = nil }
            return made.answer
        }
        let apply = WorkspaceToolApply.CreateChildren(
            id: words.apply,
            parent: caller.key,
            children: orders.compactMap { try? $0.get() }
        )
        return engine.applying(.createChildren(apply), words: .create(words), for: window.call)
    }

    /// The answer to the window's report of the children it made for the call `words` tells of.
    func createReported(
        _ words: CreateWords,
        _ outcome: WorkspaceToolApplied.Outcome,
        rows: WorkspaceRowsFacts?,
        on engine: isolated some CreationsEngine
    ) async -> AgentToolAnswer {
        guard case .children(let children) = outcome, let call = starts.calls[words.key],
            call.apply == words.apply
        else {
            return AgentToolAnswer(text: WorkspaceToolAction.callForgotten, isError: true)
        }
        words.report.yield(ChildrenReport(children: children, rows: rows))
        words.report.finish()
        let made = await call.made.value
        call.answered()
        // A call that made nothing is tried again when repeated, as after a passing failure.
        if made.entries?.contains(where: { $0["status"] != "failed" }) != true, starts.calls[words.key] === call {
            starts.calls[words.key] = nil
        }
        return made.answer
    }

    /// Keeps why the creation of the child at `path` failed after the window `origin` reported it added under
    /// `apply`: the same call again answers it.
    func createFailedLate(_ apply: UUID, path: URL, reason: String, origin: String?) -> AgentToolAnswer {
        let call = starts.calls.values.first { $0.apply == apply && $0.origin == origin }
        call?.failures.note(reason, at: PathKey.normalized(path))
        return AgentToolAnswer(text: "")
    }

    /// Ends the calls whose children the client `origin`, gone, was making: nothing reports them any more, and a call
    /// waiting for them gets that its workspaces were not created.
    func createsClientGone(_ origin: String, on engine: isolated some CreationsEngine) {
        for pending in engine.pendingApplies.values where pending.origin == origin {
            if case .create(let words) = pending.words { words.report.finish() }
        }
        starts.calls = starts.calls.filter { $0.value.origin != origin }
    }

    /// Why the window's agent gets no workspace whatever it asks: Settings forbid it, or it works in no workspace;
    /// `nil` when it may.
    private static func windowCreationRefusal(
        _ facts: CreationToolFacts,
        from caller: ToolWorkspace,
        in project: ToolProject
    ) -> String? {
        guard facts.canCreate else { return WorkspaceCreationWords.creationOff }
        if project.rootProjects != nil {
            guard caller.isMain || caller.group != nil else {
                return AddedProjectWords.notOfProjects(caller.name, of: project.name)
            }
            return nil
        }
        guard caller.isMain || caller.entry?.kind.isWorkspace == true else {
            return WorkspaceCreationWords.notWorkspace(caller.name)
        }
        return nil
    }

    // MARK: - The plan

    /// The window's call checked: its backlog tasks, then each task's name and branch past what the project, its
    /// trash and the window hold.
    private func windowPlan(  // swiftlint:disable:this function_parameter_count
        _ tasks: [WorkspaceTaskArguments],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        window: CreationWindow,
        on engine: isolated some CreationsEngine
    ) async -> WindowPlan {
        let refused = { (text: String) in
            WindowPlan.answered(CreationMade(answer: AgentToolAnswer(text: text, isError: true)))
        }
        if let refusal = await backlogRefusal(of: tasks, in: project, on: engine) { return refused(refusal) }
        let leftBehind = await uncommittedNote(of: caller, in: project, tasks: tasks, on: engine)
        let roots = project.rootProjects?.map(\.path) ?? [project.root]
        var taken = WindowTaken()
        for root in roots {
            let key = PathKey.normalized(root)
            let refs = (try? await engine.deleter.git.refs(in: root)) ?? []
            taken.branches[key] = Set(refs.filter { $0.kind == .local }.map(\.name))
            taken.mains[key] = await engine.lists.current(of: root)?.entries.first { $0.kind == .main }?.worktree
                .branch
        }
        taken.trashed = await trashedHolders(of: roots, in: project.root, on: engine)
        // Re-check after await: the pane may have been forgotten, retired or moved meanwhile.
        guard engine.toolPlace(of: window.call.agentID) == place else {
            return refused(DrakkarMCPTools.noPane(window.call.agentID))
        }
        let orders = Self.windowOrders(tasks, in: project, window: window, taken: taken)
        guard orders.contains(where: { (try? $0.get()) != nil }) else {
            let entries = orders.map { order in
                if case .failure(let refusal) = order { ChildEntry.failed(refusal.message) } else { JSONValue.null }
            }
            let answer = await creationAnswer(
                entries,
                leftBehind: nil,
                tasks: tasks,
                in: project,
                byWindow: true,
                on: engine
            )
            return .answered(CreationMade(answer: answer, entries: entries))
        }
        return .orders(orders, leftBehind: leftBehind)
    }

    /// Each task as the window makes it, or why its name is refused: its name as the window spells it, its branch
    /// type of those Settings offer, and its bases with the main checkout's branch, and `main` while no branch has
    /// that name, read as the main checkout.
    private static func windowOrders(
        _ tasks: [WorkspaceTaskArguments],
        in project: ToolProject,
        window: CreationWindow,
        taken: WindowTaken
    ) -> [Result<WorkspaceTaskArguments, WorkspaceToolRefusal>] {
        let (rows, facts) = (window.call.rows, window.facts)
        let names = Set(([project.main] + project.workspaces + project.others).map { $0.name.lowercased() })
            .union(rows.creating.map { $0.name.lowercased() }).union(rows.reservedNames)
        let reserved = Set(rows.reservedBranches)
        // The folder's own repository starts from the task's base; a folder that is no repository has no main branch.
        let ownRoot = project.rootProjects == nil || project.rootIsRepository ? project.key : nil
        var chosen: Set<String> = []
        return tasks.enumerated().map { index, task in
            let name =
                facts.names.count == tasks.count
                ? facts.names[index]
                : ChildWorkspaceNaming.name(task.name, task: task.task, slug: BranchName.asciiSlug(of:maxLength:))
            let type = ChildWorkspaceNaming.branchType(task.type, offered: facts.branchTypes)
            let branch = type.map { "\($0)/\(name)" } ?? name
            let named = Set(task.projects.map(\.name))
            let roots =
                [project.root]
                + (project.rootProjects ?? []).filter {
                    named.contains($0.name) || PathKey.normalized($0.path) == ownRoot
                }.map(\.path)
            let holders = roots.map { root in
                let key = PathKey.normalized(root)
                return ChildNameHolders(
                    project: key == project.key ? project.name : root.lastPathComponent,
                    names: key == project.key ? names : [],
                    branches: reserved.union(taken.branches[key] ?? [])
                ) { taken.trashed[key + "\n" + $0] }
            }
            if let conflict = ChildWorkspaceNaming.conflict(name, branch: branch, chosen: chosen, in: holders) {
                return .failure(WorkspaceToolRefusal(message: conflict.message(for: name)))
            }
            chosen.insert(name.lowercased())
            var order = task
            order.name = name
            order.type = type
            order.base = ownRoot.map { resolvingMain(task.base, in: $0, taken: taken) } ?? task.base
            order.projects = task.projects.map { asked in
                guard let root = project.rootProjects?.first(where: { $0.name == asked.name }) else { return asked }
                let base = resolvingMain(asked.base, in: PathKey.normalized(root.path), taken: taken)
                return WorkspaceTaskArguments.Project(name: asked.name, base: base)
            }
            return .success(order)
        }
    }

    /// `base` as `.main` when it names the main checkout's branch of the project at the normalized `root`, or `main`
    /// while the project has no such branch.
    private static func resolvingMain(
        _ base: WorkspaceTaskArguments.Base,
        in root: String,
        taken: WindowTaken
    ) -> WorkspaceTaskArguments.Base {
        guard case .ref(let ref) = base, let branches = taken.branches[root] else { return base }
        return ChildWorkspaceNaming.readsMainCheckout(ref, mainBranch: taken.mains[root], branches: branches)
            ? .main : base
    }

    // MARK: - The answer

    /// What the call came to once the window reported its children, or went without reporting them.
    private func madeByWindow(
        _ plan: WindowPlan,
        _ reports: AsyncStream<ChildrenReport>,
        tasks: [WorkspaceTaskArguments],
        in project: ToolProject,
        on engine: isolated some CreationsEngine
    ) async -> CreationMade {
        let orders: [Result<WorkspaceTaskArguments, WorkspaceToolRefusal>]
        let leftBehind: String?
        switch plan {
        case .answered(let made): return made
        case .orders(let planned, let line): (orders, leftBehind) = (planned, line)
        }
        var reported: ChildrenReport?
        for await report in reports {
            reported = report
            break
        }
        var children = (reported?.children ?? []).makeIterator()
        var entries: [JSONValue] = []
        var waits: Set<String> = []
        for order in orders {
            if case .failure(let refusal) = order {
                entries.append(ChildEntry.failed(refusal.message))
                continue
            }
            switch children.next() {
            case .added(let child)?:
                let key = PathKey.normalized(child.path)
                if child.waits { waits.insert(key) }
                let status = Self.windowStatus(of: key, name: child.name, waits: child.waits, in: reported?.rows)
                entries.append(
                    ChildEntry.made(
                        name: child.name,
                        branch: child.branch,
                        path: child.path,
                        status: status,
                        project: child.project
                    )
                )
            case .failed(let message)?:
                entries.append(ChildEntry.failed(message))
            case nil:
                entries.append(ChildEntry.failed("The workspace was not created."))
            }
        }
        let answer = await creationAnswer(
            entries,
            leftBehind: leftBehind,
            tasks: tasks,
            in: project,
            byWindow: true,
            on: engine
        )
        return CreationMade(answer: answer, entries: entries, leftBehind: leftBehind, waits: waits)
    }

    /// The answer to the same call again: the first one's while the window still makes its children, else each child
    /// with its status now; `nil` once the call is over, its children made and their setups ended ten minutes ago.
    private func repeated(
        _ call: CreationCall,
        key: CreationCallKey,
        in project: ToolProject,
        rows: WorkspaceRowsFacts,
        on engine: isolated some CreationsEngine
    ) async -> AgentToolAnswer? {
        guard let answeredAt = call.answeredAt else { return await call.made.value.answer }
        let made = await call.made.value
        guard made.entries != nil else { return made.answer }
        let now = Self.shown(made, failures: call.failures, in: rows).map { entry in
            guard case .object(var object) = entry, let path = object["path"]?.stringValue,
                let name = object["workspace"]?.stringValue
            else { return entry }
            let folder = PathKey.normalized(path)
            // Made and renamed since, it goes by its new name; one still made goes by the name asked for.
            let isMade = !rows.creating.contains { $0.name.lowercased() == name.lowercased() }
            if isMade, let listed = project.workspaces.first(where: { $0.key == folder }) {
                object["workspace"] = .string(listed.name)
            }
            return .object(object)
        }
        guard await isGoing(now, answeredAt: answeredAt, on: engine) else {
            if starts.calls[key] === call { starts.calls[key] = nil }
            return nil
        }
        return await creationAnswer(
            now,
            leftBehind: made.leftBehind,
            tasks: key.tasks,
            in: project,
            byWindow: true,
            on: engine
        )
    }

    /// Forgets the window's calls that are over: answered longer than ``EngineChildStarts/retryWindow`` ago, with no
    /// child the window's `rows` show still made or waiting, and no setup of theirs running or ended within it.
    func forgetOldWindowCalls(rows: WorkspaceRowsFacts, on engine: isolated some CreationsEngine) async {
        for (key, call) in starts.calls where call.origin != nil {
            guard let answeredAt = call.answeredAt, ContinuousClock.now - answeredAt >= EngineChildStarts.retryWindow
            else { continue }
            let made = await call.made.value
            let shown = Self.shown(made, failures: call.failures, in: rows)
            guard await !isGoing(shown, answeredAt: answeredAt, on: engine) else { continue }
            // Re-check after await: the same call may have started again meanwhile.
            if starts.calls[key] === call { starts.calls[key] = nil }
        }
    }

    /// The objects of the tasks `made` made, each child with its status as the window shows it in `rows`; one whose
    /// row went after its creation failed, with why, as `failures` keep it.
    private static func shown(_ made: CreationMade, failures: ChildFailures, in rows: WorkspaceRowsFacts)
        -> [JSONValue]
    {
        (made.entries ?? []).map { entry in
            guard case .object(var object) = entry, let path = object["path"]?.stringValue,
                let name = object["workspace"]?.stringValue
            else { return entry }
            let folder = PathKey.normalized(path)
            let status = windowStatus(of: folder, name: name, waits: made.waits.contains(folder), in: rows)
            if status == "removed", let reason = failures.reason(at: folder) {
                return ChildEntry.failed(object, reason)
            }
            object["status"] = .string(status)
            return .object(object)
        }
    }

    /// True while a child of the call is still made, or its setup runs, or its call was answered, or its last setup
    /// ended, within ``EngineChildStarts/retryWindow``.
    private func isGoing(
        _ entries: [JSONValue],
        answeredAt: ContinuousClock.Instant,
        on engine: isolated some CreationsEngine
    ) async -> Bool {
        let going: Set<JSONValue> = ["setting_up", "waiting_for_setup_approval"]
        if entries.contains(where: { $0["status"].map(going.contains) == true }) { return true }
        let window = EngineChildStarts.retryWindow
        if ContinuousClock.now - answeredAt < window { return true }
        let runs = await engine.runLog.load()
        let groups = await engine.groups.load()
        let running = engine.runningSetups()
        let now = Date()
        for path in entries.compactMap({ $0["path"]?.stringValue }) {
            let folder = PathKey.normalized(path)
            let members = groups.first { PathKey.normalized($0.folder) == folder }?.members ?? []
            for worktree in [folder] + members.map({ PathKey.normalized($0.worktree) }) {
                if running[worktree] != nil { return true }
                guard let run = runs.workspaces[worktree]?.setup else { continue }
                let ended = run.started.addingTimeInterval(run.duration ?? 0)
                if now.timeIntervalSince(ended) < Double(window.components.seconds) { return true }
            }
        }
        return false
    }

    /// The status of the child at the normalized `folder` as the window shows it in `rows`.
    ///
    /// Being made, waiting for "Run this setup?", its setup's strip, made, or `removed` once its row went; `waits`
    /// tells what a child still being made waits for. With no rows, what it waits for.
    static func windowStatus(of folder: String, name: String, waits: Bool, in rows: WorkspaceRowsFacts?) -> String {
        let foreseen = waits ? "waiting_for_setup_approval" : "setting_up"
        guard let rows else { return foreseen }
        let creating = rows.creating.contains { $0.name.lowercased() == name.lowercased() }
        guard let row = rows.row(at: folder) else { return creating ? foreseen : "removed" }
        switch row.setup {
        case .waitingForApproval: return "waiting_for_setup_approval"
        // A workspace of several repositories is listed before "Run this setup?" is asked of its projects.
        case .running: return creating || row.busy == .creating ? foreseen : "setting_up"
        case .failed: return "setup_failed"
        case .stopped: return "setup_stopped"
        case .skipped, .notRun, .ok: return "created"
        }
    }
}

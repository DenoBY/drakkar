import DrakkarCore
import DrakkarServices
import Foundation

extension InboxStore {
    /// Takes a request to start a task: a card in the queue, or the reason it may not start.
    ///
    /// Only the check says who may ask: the file could come from anything with a shell.
    func accept(_ task: AutomationTaskRequest) async {
        guard let services, let app else { return }
        let checker = AutomationTaskChecker(folder: services.folder, catalog: services.store)
        let canCreate = app.settings.agentsCanCreateWorkspaces
        let projects = app.knownProjects.map {
            AutomationTaskProject(name: $0.name, path: $0.root.path(percentEncoded: false))
        }
        let result = await checker.check(task, projects: projects, canCreateWorkspaces: canCreate, now: services.now())
        let request = InboxTaskRequest(title: task.title, prompt: task.prompt, runID: task.runID)
        switch result {
        case .refused(let reason):
            await refuse(request, reason: reason, services)
        case .accepted(let automation, let projectPath):
            let item = InboxItem(
                id: UUID(),
                automationID: automation.id,
                automationName: automation.name,
                projectPath: projectPath,
                createdAt: services.now(),
                title: task.title,
                kind: .started(InboxStartedTask(title: task.title, status: .queued)),
                taskRequest: request
            )
            add(item)
            queue.append(item.id)
            pumpQueue()
        }
    }

    /// Tells of a refused request only when a run of a real automation made it: nothing else has a card to show it on.
    private func refuse(_ request: InboxTaskRequest, reason: String, _ services: AutomationServices) async {
        let folder = services.folder
        let runID = request.runID
        let run = await readingFiles { AutomationRunStore(folder: folder).find(runID) }
        let entries = await services.store.list()
        guard let run, let entry = entries.first(where: { $0.automation?.id == run.automationID }),
            let automation = entry.automation
        else {
            Self.log.notice("A request to start a task from no run of an automation was refused")
            return
        }
        add(
            InboxItem(
                id: UUID(),
                automationID: automation.id,
                automationName: automation.name,
                projectPath: automation.projectPath,
                runID: nil,
                createdAt: services.now(),
                title: Self.cantStart(request.title),
                kind: .failure(reason: reason, lastOutput: nil),
                taskRequest: request
            )
        )
    }

    private static func cantStart(_ what: String) -> String {
        "Can't start: \(what)"
    }

    /// The tasks whose place a workspace holds: working, or waiting for the user.
    var runningTaskCount: Int {
        items.lazy.filter { item in
            guard case .started(let task) = item.kind else { return false }
            return task.status == .working || task.status == .needsYou
        }.count
    }

    /// Starts what waits, up to ``taskLimit`` at once.
    func pumpQueue() {
        while runningTaskCount < Self.taskLimit, !queue.isEmpty {
            let id = queue.removeFirst()
            guard let item = item(id), case .started(var task) = item.kind, task.status == .queued else { continue }
            task.status = .working
            // Before any await: the next turn of this loop counts it.
            let working = task
            change(id) { $0.kind = .started(working) }
            Task { [weak self] in await self?.startWorkspace(of: id) }
        }
    }

    /// `Run again` of a task: back in the queue, checked once more when its turn comes.
    func retryTask(_ item: InboxItem) -> InboxActionOutcome {
        guard let request = item.taskRequest else {
            return .blocked(InboxResumeBlock(reason: "This item has no task to start."))
        }
        let moment = services?.now() ?? Date()
        change(item.id) { stored in
            stored.title = request.title
            stored.createdAt = moment
            stored.kind = .started(InboxStartedTask(title: request.title, status: .queued))
            stored.taskRequest?.setupNotAllowedIn = nil
        }
        queue.append(item.id)
        pumpQueue()
        return .sent
    }

    /// Ends a task that can't start: a failure on its own card, with `Run again`.
    private func fail(_ id: UUID, title: String, reason: String, setupNotAllowedIn: String? = nil) {
        change(id) { stored in
            stored.title = title
            stored.isSeen = false
            stored.kind = .failure(reason: reason, lastOutput: nil)
            stored.taskRequest?.setupNotAllowedIn = setupNotAllowedIn
        }
        if let item = item(id), let app {
            app.noticeCenter.post(
                .automation(.inboxItem(item: id, automation: item.automationName, title: title, tone: .error)),
                category: .finished,
                in: app.appNoticeWindow,
                seen: isScreenOpen
            )
        }
        pumpQueue()
    }

    /// Fails the cards of tasks a Drakkar that quit left without a workspace.
    ///
    /// The queue lives in memory on purpose: such a card names a prompt from a file anything can write, and only the
    /// user's `Run again` starts it.
    func failTasksLeftBehind() {
        for item in items {
            guard case .started(let task) = item.kind, task.path == nil, !queue.contains(item.id) else { continue }
            fail(
                item.id,
                title: Self.cantStart(task.title),
                reason: "Drakkar quit before this task started. No workspace was created."
            )
        }
    }

    /// Makes the workspace of a task whose turn came.
    ///
    /// The request was checked when it came; what may have changed since is checked again.
    /// Why a task may not start now.
    private struct StartRefusal: Error {
        var reason: String
    }

    /// The project a task starts in, checked against the automation as it is now.
    private func startingRoot(
        of item: InboxItem,
        entry: AutomationEntry,
        _ services: AutomationServices
    ) async -> Result<String, StartRefusal> {
        switch await services.store.check(item.automationID, inFolder: entry.slug) {
        case .waitsForAllow:
            return .failure(StartRefusal(reason: "\(entry.displayName) changed and waits for Allow."))
        case .refused(let reason):
            return .failure(StartRefusal(reason: reason))
        case .ready(let automation, _, _):
            // A card's path comes from a file: without a project of its own, only Drakkar's list counts.
            let listed = item.projectPath.flatMap { path in
                app?.knownProjects.first {
                    PathKey.normalized($0.root) == PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory))
                }?.root.path(percentEncoded: false)
            }
            guard automation.tools.contains(AutomationInboxTools.startTaskName),
                let path = automation.projectPath ?? listed
            else {
                return .failure(StartRefusal(reason: "\(automation.name) can't start tasks any more."))
            }
            return .success(path)
        }
    }

    private func startWorkspace(of id: UUID) async {
        guard let services, let app, let item = item(id), let request = item.taskRequest else { return }
        let title = Self.cantStart(request.title)
        guard app.settings.agentsCanCreateWorkspaces else {
            fail(id, title: title, reason: AgentWorkspaceBroker.creationOff)
            return
        }
        let entry = await services.store.list().first { $0.automation?.id == item.automationID }
        guard let entry else {
            fail(id, title: title, reason: "\(item.automationName) is gone.")
            return
        }
        let root: String
        switch await startingRoot(of: item, entry: entry, services) {
        case .success(let path):
            root = path
        case .failure(let refusal):
            fail(id, title: title, reason: refusal.reason)
            return
        }
        let project = await app.open(URL(filePath: root, directoryHint: .isDirectory), focus: false)
        if let blocked = project.storeWithSetupNotAllowed() {
            let name = blocked.project.name
            fail(
                id,
                title: "Can't start: the setup of \(name) is not allowed",
                reason: "No workspace was created. Allow the setup in \(name), then run it again.",
                setupNotAllowedIn: blocked.project.root.path(percentEncoded: false)
            )
            return
        }
        let result = await project.startTaskWorkspace(title: request.title, prompt: request.prompt)
        // Re-check after await: the card may have been removed with its automation's records.
        guard self.item(id) != nil else { return }
        switch result {
        case .success(let child):
            let started = InboxStartedTask(
                title: request.title,
                workspace: child.name,
                path: child.workspace.path.path(percentEncoded: false),
                status: Self.status(of: child.workspace, in: project, was: .working)
            )
            change(id) { stored in
                stored.kind = .started(started)
                stored.projectPath = root
            }
            app.noticeCenter.post(
                .automation(
                    .inboxItem(item: id, automation: item.automationName, title: request.title, tone: .working)
                ),
                category: .projectChanged,
                in: app.appNoticeWindow,
                seen: isScreenOpen
            )
        case .failure(let failure):
            fail(id, title: title, reason: failure.message)
        }
    }

    // MARK: - Following

    /// Brings the cards of started tasks to what their agents do, and gives a freed place to the queue.
    package func followStartedTasks() {
        for item in items {
            guard case .started(var task) = item.kind, let path = task.path else { continue }
            let status = currentStatus(atPath: path, item: item, was: task.status)
            guard status != task.status else { continue }
            task.status = status
            let updated = task
            change(item.id) { $0.kind = .started(updated) }
        }
        pumpQueue()
    }

    private func currentStatus(
        atPath path: String,
        item: InboxItem,
        was: InboxStartedTask.Status
    ) -> InboxStartedTask.Status {
        guard let root = item.projectPath,
            let project = app?.projectOrMember(at: URL(filePath: root, directoryHint: .isDirectory)),
            let workspace = project.workspace(at: URL(filePath: path, directoryHint: .isDirectory))
        else {
            // The project closed with its agents, or the workspace went away: nothing works there any more.
            return .done
        }
        return Self.status(of: workspace, in: project, was: was)
    }

    /// What the card of a task says of its workspace as it is now.
    static func status(
        of workspace: WorkspaceModel,
        in project: ProjectStore,
        was: InboxStartedTask.Status
    ) -> InboxStartedTask.Status {
        if project.agentStage(of: workspace) != .agentStarted { return .needsYou }
        guard let pane = project.tab(for: workspace)?.agentPane else { return was }
        // A gone agent waits for the user whatever its code: the `login` wrapper often reports 0 for a crash too.
        if pane.exit != nil { return .needsYou }
        switch pane.displayStatus {
        case .working, .waiting: return .working
        case .needsYou, .error, .exited, .notFound: return .needsYou
        case .done, .stopped: return .done
        // The task is not over, and the next one would run into the same limit.
        case .limit: return was
        // Esc leaves an agent idle: nothing works, and the place goes to the next task. The idle the end of a usage
        // limit leaves is no Esc: the task waits to be continued.
        case .idle: return was == .working && pane.sessionID != nil && !pane.limitEnded ? .done : was
        }
    }
}

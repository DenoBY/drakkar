import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension InboxStore {
    /// Takes a request to start a task: a card in the queue, or the reason it may not start.
    ///
    /// Only the check says who may ask: the file could come from anything with a shell.
    ///
    /// - Parameters:
    ///   - task: The request.
    ///   - server: The server whose run asked, `nil` for this Mac's: its card is that server's, and the task's project
    ///     is a place there.
    func accept(_ task: AutomationTaskRequest, on server: HostID? = nil) async {
        guard let services, let app, let machine = automationsOf(server, services) else { return }
        let checker = AutomationTaskChecker(catalog: machine.store) { [host = machine.host] in await host.find($0) }
        let canCreate = app.settings.agentsCanCreateWorkspaces
        let projects = taskProjects(on: server)
        // A server's run is timed by its clock, as far ahead of this Mac's as its handshake told.
        let now = services.now().addingTimeInterval(server.flatMap { serverInboxes[$0]?.offset } ?? 0)
        let result = await checker.check(task, projects: projects, canCreateWorkspaces: canCreate, now: now)
        let request = InboxTaskRequest(title: task.title, prompt: task.prompt, runID: task.runID)
        switch result {
        case .refused(let reason):
            await refuse(request, reason: reason, on: machine, services)
        case .accepted(let automation, let projectPath):
            // The version the check allowed: one saved after it may wait for Allow when the task's turn comes.
            allowedTaskLimits[automation.id] = automation.tasksAtOnce
            let item = InboxItem(
                id: UUID(),
                automationID: automation.id,
                automationName: automation.name,
                agent: automation.agent,
                projectPath: projectPath,
                createdAt: services.now(),
                title: task.title,
                kind: .started(InboxStartedTask(title: task.title, status: .queued)),
                taskRequest: request
            )
            add(item, on: server)
            queue.append(item.id)
            pumpQueue()
        }
    }

    /// The automations of `server` while it answers, this Mac's for `nil`; `nil` for a server that does not answer.
    func automationsOf(_ server: HostID?, _ services: AutomationServices) -> AutomationHome? {
        guard let server else {
            return AutomationHome(store: services.store, host: services.host, slug: "", server: nil)
        }
        guard let client = client(ofServer: server) else { return nil }
        let automations = HostAutomations(client: client)
        return AutomationHome(store: automations, host: automations, slug: "", server: server)
    }

    /// The projects a task may name, with their roots on the machine of the run that asked: this Mac's list, or the
    /// places of its projects on `server`.
    private func taskProjects(on server: HostID?) -> [AutomationTaskProject] {
        guard let app else { return [] }
        guard let server else {
            return app.knownProjectsList.all.map {
                AutomationTaskProject(name: $0.name, path: $0.root.path(percentEncoded: false))
            }
        }
        return app.knownProjectsList.all.flatMap { project in
            project.places.filter { $0.hostId == server }.map {
                AutomationTaskProject(name: project.name, path: $0.path.path(percentEncoded: false))
            }
        }
    }

    /// Tells of a refused request only when a run of a real automation made it: nothing else has a card to show it on.
    private func refuse(
        _ request: InboxTaskRequest,
        reason: String,
        on machine: AutomationHome,
        _ services: AutomationServices
    ) async {
        let run = await machine.host.find(request.runID)
        let entries = await machine.store.list()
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
                agent: automation.agent,
                projectPath: automation.projectPath,
                runID: nil,
                createdAt: services.now(),
                title: Self.cantStart(request.title),
                kind: .failure(reason: reason, lastOutput: nil),
                taskRequest: request
            ),
            on: machine.server
        )
    }

    private static func cantStart(_ what: String) -> String {
        "Can't start: \(what)"
    }

    /// The tasks of automation `id` whose place a workspace holds: working or waiting for the user, newest first.
    ///
    /// - Parameter id: The automation.
    /// - Returns: The tasks with their items.
    package func runningTasks(of id: UUID) -> [InboxRunningTask] {
        items.compactMap { item in
            guard item.automationID == id, case .started(let task) = item.kind, task.holdsPlace else { return nil }
            return InboxRunningTask(item: item.id, task: task)
        }
    }

    /// The places taken now, by automation: tasks that run, and deleted ones whose agent is not ended yet.
    private var takenPlaces: [UUID: Int] {
        var taken: [UUID: Int] = [:]
        for item in items {
            guard case .started(let task) = item.kind, task.holdsPlace else { continue }
            taken[item.automationID, default: 0] += 1
        }
        for ending in endingTasks.values { taken[ending.automation, default: 0] += 1 }
        return taken
    }

    /// Returns how many tasks of automation `id` go at once: what the version the user allowed says.
    ///
    /// A version that waits for Allow does not count: an agent may have saved it.
    ///
    /// - Parameter id: The automation.
    /// - Returns: Its Tasks at once; without an allowed version known, no more than the default.
    package func taskLimit(of id: UUID) -> Int {
        let entry = app?.automationsOfInbox.entry(id: id)
        if let entry, entry.status == .runnable, let automation = entry.automation { return automation.tasksAtOnce }
        if let allowed = allowedTaskLimits[id] { return allowed }
        return min(Automation.defaultTasksAtOnce, entry?.automation?.tasksAtOnce ?? Automation.defaultTasksAtOnce)
    }

    /// Remembers the Tasks at once of the versions allowed now, for when a later version waits for Allow.
    func rememberTaskLimits() {
        for entry in app?.automationsOfInbox.entries ?? [] {
            guard entry.status == .runnable, let automation = entry.automation else { continue }
            allowedTaskLimits[automation.id] = automation.tasksAtOnce
        }
    }

    /// What the card of a task in the queue tells: its automation's limit and the tasks of it that hold a place.
    ///
    /// - Parameter item: The item.
    /// - Returns: `nil` for anything but a task waiting in the queue.
    package func queueWait(of item: InboxItem) -> InboxQueueWait? {
        guard case .started(let task) = item.kind, task.status == .queued, queue.contains(item.id) else { return nil }
        return InboxQueueWait(limit: taskLimit(of: item.automationID), running: runningTasks(of: item.automationID))
    }

    /// `Change limit` on the card of a task in the queue: the General of its automation, where Tasks at once is.
    package func showTaskLimit(of item: InboxItem) {
        app?.automationsOfInbox.show(item.automationID, page: .general)
    }

    /// Starts each task that waits whose automation has a free place; the others keep their order.
    func pumpQueue() {
        var taken = takenPlaces
        var waiting: [UUID] = []
        for id in queue {
            guard let item = item(id), case .started(var task) = item.kind, task.status == .queued else { continue }
            let automation = item.automationID
            guard taken[automation, default: 0] < taskLimit(of: automation) else {
                waiting.append(id)
                continue
            }
            taken[automation, default: 0] += 1
            task.status = .working
            let working = task
            change(id) { $0.kind = .started(working) }
            Task { [weak self] in await self?.startWorkspace(of: id) }
        }
        queue = waiting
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
        // Deleted on its way: no agent came, and its place is free.
        endingTasks[id] = nil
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

    /// Fails the cards of tasks a Drakkar that quit left without a workspace, of this Mac or of `server`, at the first
    /// read of either: no task of it started yet in this launch.
    ///
    /// The queue lives in memory on purpose: such a card names a prompt from a file anything can write, and only the
    /// user's `Run again` starts it.
    func failTasksLeftBehind(on server: HostID? = nil) {
        for item in items where itemMachines[item.id] == server {
            guard case .started(let task) = item.kind, task.path == nil, !queue.contains(item.id) else { continue }
            fail(
                item.id,
                title: Self.cantStart(task.title),
                reason: "Drakkar quit before this task started. No workspace was created."
            )
        }
    }

    /// Why a task may not start now.
    private struct StartRefusal: Error {
        var reason: String
    }

    /// The project a task starts in, checked against the automation as it is now.
    private func startingRoot(
        of item: InboxItem,
        entry: AutomationEntry,
        on machine: AutomationHome
    ) async -> Result<String, StartRefusal> {
        switch await machine.store.check(item.automationID, inFolder: entry.slug) {
        case .waitsForAllow:
            return .failure(StartRefusal(reason: "\(entry.displayName) changed and waits for Allow."))
        case .refused(let reason):
            return .failure(StartRefusal(reason: reason))
        case .ready(let automation, _, _):
            // A card's path comes from a file: without a project of its own, only Drakkar's list counts.
            let projects = taskProjects(on: machine.server)
            let listed = { (path: String) in
                projects.first {
                    PathKey.normalized($0.path)
                        == PathKey.normalized(path)
                }?.path
            }
            // On a server only a place of a project this Mac knows can hold the task's workspace.
            let own = machine.server == nil ? automation.projectPath : automation.projectPath.flatMap(listed)
            guard automation.tools.contains(AutomationInboxTools.startTaskName),
                let path = own ?? item.projectPath.flatMap(listed)
            else {
                return .failure(StartRefusal(reason: "\(automation.name) can't start tasks any more."))
            }
            return .success(path)
        }
    }

    /// Makes the workspace of a task whose turn came.
    ///
    /// The request was checked when it came; what may have changed since is checked again.
    private func startWorkspace(of id: UUID) async {
        guard let services, let app, let item = item(id), let request = item.taskRequest else {
            // Deleted before its turn: no agent comes to end.
            endDeleted(id, startedIn: nil, root: nil)
            return
        }
        let title = Self.cantStart(request.title)
        guard app.settings.agentsCanCreateWorkspaces else {
            fail(id, title: title, reason: WorkspaceCreationWords.creationOff)
            return
        }
        guard let machine = automationsOf(self.machine(of: id), services) else {
            fail(id, title: title, reason: Self.offlineBlock.reason)
            return
        }
        let entry = await machine.store.list().first { $0.automation?.id == item.automationID }
        guard let entry else {
            fail(id, title: title, reason: "\(item.automationName) is gone.")
            return
        }
        let root: String
        switch await startingRoot(of: item, entry: entry, on: machine) {
        case .success(let path):
            root = path
        case .failure(let refusal):
            fail(id, title: title, reason: refusal.reason)
            return
        }
        // Re-check after await: deleted while its automation was read, the card opens no project.
        guard !isDeletedOnItsWay(id) else {
            endDeleted(id, startedIn: nil, root: nil)
            return
        }
        await openProject(of: item, request: request, root: root, on: machine.server, in: app)
    }

    /// The store of the place at `root` on `server` of a project this Mac knows, its tab opened behind the user's
    /// work; `nil` when the place does not come up in time, as its server does not answer, or the project does not
    /// open, as it is being moved to the Trash.
    private func openPlace(at root: String, on server: HostID, in app: any InboxApp) async -> (any InboxProject)? {
        guard let projectRoot = app.knownProjectsList.projectRoot(ofPlaceAt: root, on: server),
            let project = await app.openForInbox(projectRoot)
        else { return nil }
        return await livePlace(of: project, on: server)
    }

    /// Why the project of a task at `root` on `server` did not open: it is being moved to the Trash, else the place on
    /// its server did not come up.
    private func whyNotOpened(_ root: String, on server: HostID?, in app: any InboxApp) -> String {
        let local =
            server.map { app.knownProjectsList.projectRoot(ofPlaceAt: root, on: $0) }
            ?? URL(filePath: root, directoryHint: .isDirectory)
        guard let local, let refusal = app.purgeRefusals.purgeRefusal(at: local, on: nil) else {
            return Self.offlineBlock.reason
        }
        return WelcomeStore.words(of: refusal, local) + "."
    }

    /// The store whose list holds the workspace of a task of the machine of `item`.
    ///
    /// The project's at `root` for this Mac's item, the place of that project on the item's server for a server's;
    /// `nil` while neither is open.
    func taskProject(of item: InboxItem, root: String) -> (any InboxProject)? {
        guard let app else { return nil }
        guard let server = machine(of: item.id) else {
            return app.windowsOfInbox.projectOrMemberOfInbox(at: URL(filePath: root, directoryHint: .isDirectory))
        }
        return app.placeOfInbox(at: root, on: server)
    }

    /// True when the task `id` was deleted, or removed with its automation's records, while it started.
    private func isDeletedOnItsWay(_ id: UUID) -> Bool {
        endingTasks[id] != nil || item(id) == nil
    }

    /// Opens the project a task starts in, then makes its workspace unless the project's setup is not allowed.
    ///
    /// - Parameters:
    ///   - item: The task's card.
    ///   - request: What the task is.
    ///   - root: The project's root on the machine of the run that asked.
    ///   - server: That machine, `nil` for this Mac: the workspace is made in the project's place there.
    ///   - app: The app.
    private func openProject(
        of item: InboxItem,
        request: InboxTaskRequest,
        root: String,
        on server: HostID?,
        in app: any InboxApp
    ) async {
        let id = item.id
        let opened =
            if let server {
                await openPlace(at: root, on: server, in: app)
            } else {
                await app.openForInbox(URL(filePath: root, directoryHint: .isDirectory))
            }
        // Re-check after await: deleted while the project opened, the card gets no workspace and frees its place.
        guard !isDeletedOnItsWay(id) else {
            endDeleted(id, startedIn: nil, root: nil)
            return
        }
        guard let project = opened else {
            fail(id, title: Self.cantStart(request.title), reason: whyNotOpened(root, on: server, in: app))
            return
        }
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
        await makeWorkspace(of: item, request: request, in: project, root: root)
    }

    /// Makes the workspace of a task whose start was checked, and puts it on the card.
    private func makeWorkspace(
        of item: InboxItem,
        request: InboxTaskRequest,
        in project: any InboxProject,
        root: String
    ) async {
        let id = item.id
        let result = await project.startTaskWorkspace(TaskWorkspace(title: request.title, prompt: request.prompt))
        // Re-check after await: the card may have been deleted, or removed with its automation's records.
        if endingTasks[id] != nil {
            endDeleted(id, startedIn: try? result.get().workspace, root: root)
            return
        }
        guard let app, self.item(id) != nil else { return }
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
            fail(id, title: Self.cantStart(request.title), reason: failure.message)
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
        endDeletedTasks()
        pumpQueue()
    }

    private func currentStatus(
        atPath path: String,
        item: InboxItem,
        was: InboxStartedTask.Status
    ) -> InboxStartedTask.Status {
        guard let root = item.projectPath, let project = taskProject(of: item, root: root),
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
        in project: any InboxProject,
        was: InboxStartedTask.Status
    ) -> InboxStartedTask.Status {
        if project.creationsOfInbox.agentStage(of: workspace) != .agentStarted { return .needsYou }
        guard let pane = project.agentTab(of: workspace)?.agentPane else { return was }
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

extension InboxProject {
    /// The tab of a workspace that has its agent; the tab shown last may be a shell the user opened there.
    func agentTab(of workspace: WorkspaceModel) -> TabModel? {
        tabs(for: workspace).first { $0.agentPane != nil }
    }
}

extension InboxStartedTask {
    /// True while the task holds a place of its automation's Tasks at once: working, or waiting for the user.
    var holdsPlace: Bool {
        status == .working || status == .needsYou
    }
}

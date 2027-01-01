import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

extension InboxStore {
    /// The root on this Mac of the project the agent of a point of `item` works in: the one chosen, or the item's own,
    /// which a server's item names by its place there.
    private func root(for item: InboxItem, chosen: URL?) throws(InboxActionError) -> URL {
        if let chosen { return chosen }
        guard let path = item.projectPath else { throw .needsProject }
        guard let host = itemMachines[item.id] else { return URL(filePath: path, directoryHint: .isDirectory) }
        guard let root = app?.knownProjectsList.projectRoot(ofPlaceAt: path, on: host) else {
            throw .refused(reason: "\((path as NSString).lastPathComponent) isn't a project Drakkar knows here.")
        }
        return root
    }

    /// How long a point's agent waits for the project's place on the item's server to open in the window.
    private static let placeWait: Duration = .seconds(15)

    /// The store the agent of a point of item `id` starts in: the project's own for this Mac's item, its place on the
    /// item's server for a server's, once the window opened it.
    private func store(
        for id: UUID,
        in project: any InboxProject
    ) async throws(InboxActionError) -> any InboxProject {
        guard let host = itemMachines[id] else { return project }
        let machine = app?.machines.serverName(of: host) ?? "the server"
        guard app?.knownProjectsList.placePath(ofProjectAt: project.project.root, on: host) != nil else {
            throw .refused(reason: "\(project.project.name) isn't on \(machine).")
        }
        guard let place = await livePlace(of: project, on: host) else {
            throw .refused(reason: Self.offlineBlock.reason)
        }
        return place
    }

    /// The place of `project` on the server `host` once the window opened it and its server answered with its layout;
    /// `nil` when that takes longer than ``placeWait``.
    func livePlace(of project: any InboxProject, on host: HostID) async -> (any InboxProject)? {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.placeWait
        while clock.now < deadline {
            if let place = project.placeOfInbox(on: host), place.isPlaceLive, place.workspaceLayout != nil {
                return place
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    private func point(_ index: Int, of item: InboxItem) throws(InboxActionError) -> InboxPlanPoint {
        guard case .report(let plan, _) = item.kind, plan.indices.contains(index) else { throw .noSuchPoint }
        return plan[index]
    }

    func setTaken(_ taken: InboxPlanPoint.Taken?, point index: Int, of id: UUID) {
        change(id) { stored in
            guard case .report(var plan, let started) = stored.kind, plan.indices.contains(index) else { return }
            plan[index].taken = taken
            // Taken again: the Undo of the Delete that freed the point no longer has anything to bring back.
            plan[index].released = nil
            stored.kind = .report(plan: plan, startedTasks: started)
        }
    }

    /// Runs `work` on the point unless that is under way already, as a second click during the first would do it twice.
    private func takingPoint(
        _ index: Int,
        of id: UUID,
        _ work: () async throws(InboxActionError) -> Void
    ) async throws(InboxActionError) {
        let ref = InboxPointRef(item: id, point: index)
        guard pointsBeingTaken.insert(ref).inserted else { return }
        defer { pointsBeingTaken.remove(ref) }
        try await work()
    }

    /// `Add to Backlog`: a task in the project's backlog; no agent starts.
    ///
    /// - Parameters:
    ///   - id: The report.
    ///   - index: The point of its plan.
    ///   - project: The project chosen in the menu; `nil` for the item's own.
    /// - Throws: `InboxActionError`; `.needsProject` for an item without one, when none was chosen.
    package func addToBacklog(_ id: UUID, point index: Int, project: URL? = nil) async throws(InboxActionError) {
        guard let item = item(id), let app else { throw .noSuchPoint }
        let point = try point(index, of: item)
        guard point.taken == nil else { return }
        let root = try root(for: item, chosen: project)
        try await takingPoint(index, of: id) { () async throws(InboxActionError) in
            let backlog = app.backlogsOfInbox.backlog(atRoot: root)
            await backlog.load()
            do throws(BacklogError) {
                let task = try backlog.add(title: point.title, body: point.detail ?? "")
                let taken = InboxPlanPoint.Taken(
                    project: projectName(atPath: root.path(percentEncoded: false)),
                    backlogTask: task.number,
                    projectPath: root.path(percentEncoded: false)
                )
                setTaken(taken, point: index, of: id)
            } catch {
                throw .refused(reason: "Couldn't add it to the backlog: \(ErrorText.of(error))")
            }
        }
    }

    /// `Undo` of ``addToBacklog(_:point:project:)``: the task goes away and the point can be taken again.
    ///
    /// - Throws: `InboxActionError.refused` when a workspace holds the task by now.
    package func undoAddToBacklog(_ id: UUID, point index: Int) async throws(InboxActionError) {
        guard let item = item(id), let app else { throw .noSuchPoint }
        guard let taken = try point(index, of: item).taken, let number = taken.backlogTask,
            let path = taken.projectPath
        else { throw .noSuchPoint }
        try await takingPoint(index, of: id) { () async throws(InboxActionError) in
            let backlog = app.backlogsOfInbox.backlog(atRoot: backlogRoot(at: path, of: item, in: app))
            await backlog.load()
            do throws(BacklogError) {
                _ = try backlog.delete(number)
                setTaken(nil, point: index, of: id)
            } catch {
                throw .refused(reason: "Couldn't take it out of the backlog: \(ErrorText.of(error))")
            }
        }
    }

    /// A point taken on the item's server names the project by its place there.
    private func backlogRoot(at path: String, of item: InboxItem, in app: any InboxApp) -> URL {
        itemMachines[item.id].flatMap { app.knownProjectsList.projectRoot(ofPlaceAt: path, on: $0) }
            ?? URL(filePath: path, directoryHint: .isDirectory)
    }

    /// `Start agent`: an agent on the point at once, in `place`.
    ///
    /// The user asked, so neither the limit of tasks nor the setting for agents applies, and a setup not allowed yet
    /// asks as for any New workspace. In the main checkout the agent starts in a background tab: the user stays where
    /// he is.
    ///
    /// - Parameters:
    ///   - id: The report.
    ///   - index: The point of its plan.
    ///   - project: The project chosen in the menu; `nil` for the item's own.
    ///   - place: Where the agent runs.
    /// - Throws: `InboxActionError`; `.needsProject` for an item without one, when none was chosen.
    package func startAgent(
        _ id: UUID,
        point index: Int,
        project: URL? = nil,
        in place: InboxStartPlace
    ) async throws(InboxActionError) {
        guard let item = item(id), let app else { throw .noSuchPoint }
        if isOffline(id) { throw .refused(reason: Self.offlineBlock.reason) }
        let point = try point(index, of: item)
        guard point.taken == nil else { return }
        let root = try root(for: item, chosen: project)
        try await takingPoint(index, of: id) { () async throws(InboxActionError) in
            guard let opened = await app.openForInbox(root) else {
                throw Self.beingErased(root, in: app)
            }
            // Re-check after await: the project may have closed while it loaded.
            guard !opened.isClosed else { return }
            // A server's item has its agent on that server.
            let store = try await store(for: id, in: opened)
            guard !store.isClosed else { return }
            let prompt = [point.title, point.detail].compactMap(\.self).joined(separator: "\n\n")
            let started: StartedAgent =
                switch place {
                case .newWorkspace: try await startInNewWorkspace(of: store, title: point.title, prompt: prompt)
                case .mainCheckout: store.startInMainCheckout(title: point.title, prompt: prompt)
                }
            setTaken(started.taken, point: index, of: id)
            // A workspace's setup may have stopped the agent already, and its pane is there to note.
            await followTakenPoints()
            app.noticeCenter.post(
                .message(
                    NoticeMessage(
                        .working,
                        title: "Agent started",
                        detail: "\(store.project.name) · \(started.placeName)"
                    )
                ),
                category: nil,
                in: app.appNoticeWindow
            )
        }
    }

    private func startInNewWorkspace(
        of store: any InboxProject,
        title: String,
        prompt: String
    ) async throws(InboxActionError) -> StartedAgent {
        switch await store.startTaskWorkspace(TaskWorkspace(title: title, prompt: prompt), isUsersOwn: true) {
        case .success(let child):
            let taken = InboxPlanPoint.Taken(
                project: store.project.name,
                workspace: child.name,
                workspacePath: child.workspace.path.path(percentEncoded: false),
                projectPath: store.project.root.path(percentEncoded: false)
            )
            return StartedAgent(taken: taken, placeName: child.name)
        case .failure(let failure):
            throw .refused(reason: failure.message)
        }
    }

    // MARK: - Workspaces that go away

    /// Moves the points an event of a workspace or of a Delete concerns; before the items are read, it waits for them.
    func record(_ event: BacklogEvent) {
        guard services != nil else { return }
        guard isLoaded else {
            waitingEvents.append(event)
            return
        }
        for item in items {
            var moved = item
            guard moved.apply(event, pathKey: PathKey.normalized) else { continue }
            change(item.id) { $0.apply(event, pathKey: PathKey.normalized) }
        }
    }

    /// The workspace at `old` moved to another machine of the project, where it is at `new` in the project's place at
    /// `root`: the points its agent took follow it there.
    func workspaceMoved(from old: URL, to new: URL, projectRoot root: URL) {
        let key = PathKey.normalized(old)
        for item in items {
            for (index, point) in item.planPoints.enumerated() {
                guard let taken = point.taken, let path = taken.workspacePath, PathKey.normalized(path) == key else {
                    continue
                }
                let moved = taken.moved(
                    to: new.path(percentEncoded: false),
                    projectPath: root.path(percentEncoded: false)
                )
                setTaken(moved, point: index, of: item.id)
            }
        }
    }

    /// Applies the events that came before the items were read.
    func applyWaitingEvents() {
        let events = waitingEvents
        waitingEvents = []
        events.forEach(record)
    }

    /// True when a point of a plan is taken by the workspace whose path's key is `key`.
    func takesPoint(workspace key: String) -> Bool {
        items.lazy.flatMap(\.planPoints).contains { point in
            point.taken?.workspacePath.map(PathKey.normalized) == key
        }
    }

    /// Frees what no event tells: a point whose workspace went while no Delete was there to say so, and the release
    /// of a Delete whose Undo ended.
    func reconcileTakenPoints() async {
        guard let app else { return }
        for point in items.flatMap(\.planPoints) {
            if let batch = point.released?.batch, !app.trash.keeps(batch) { record(.batchPurged(batch)) }
            if let taken = point.taken, let path = taken.workspacePath, await isWorkspaceGone(of: taken, app: app) {
                record(.deleted(workspace: PathKey.normalized(path), batch: nil))
            }
        }
    }

    /// True when the folder of a point's workspace is gone for good from a project still there.
    ///
    /// Asks the disk, not the project's rows: a project needn't be open, nor have read its worktrees yet.
    private func isWorkspaceGone(of taken: InboxPlanPoint.Taken, app: any InboxApp) async -> Bool {
        guard !taken.isMerged, let path = taken.workspacePath, let root = taken.projectPath else { return false }
        let rootURL = URL(filePath: root, directoryHint: .isDirectory)
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        let files = app.services.files
        guard await files.isFolder(rootURL) == true, await files.isFolder(folder) == false else { return false }
        // `<location>/<project>/<workspace>`: a location that is away, as on a drive not mounted, says nothing.
        let location = folder.deletingLastPathComponent().deletingLastPathComponent()
        guard await files.isFolder(location) == true else { return false }
        // Re-check after await: what follows is read as it is now.
        let key = PathKey.normalized(folder)
        // Its Delete tells of itself when it ends; Undo can still bring the folder back; a row with a missing
        // folder stays until the user forgets it.
        if app.trash.keepsWorkspace(at: key) { return false }
        if app.isFinishingByUser(key, inProjectAt: rootURL) { return false }
        return !app.windowsOfInbox.storesOfInbox(at: rootURL).contains { store in
            store.copies.contains { PathKey.normalized($0.path) == key }
        }
    }

    // MARK: - Opening

    /// `Open workspace` of a started task.
    package func openWorkspace(ofItem id: UUID) {
        guard let item = item(id), case .started(let task) = item.kind, let path = task.path,
            let root = item.projectPath
        else { return }
        openWorkspace(atPath: path, projectPath: root)
    }

    private func openWorkspace(atPath path: String, projectPath root: String) {
        let rootURL = URL(filePath: root, directoryHint: .isDirectory)
        guard let app, let store = app.windowsOfInbox.projectOfInbox(at: rootURL) else { return }
        bringForward(store)
        store.screenOfInbox.mode = .workspaces
        let tabs = store.tabsOfInbox
        if let workspace = store.workspace(at: URL(filePath: path, directoryHint: .isDirectory)),
            let tab = tabs.tab(for: workspace)
        {
            tabs.activate(tab)
        }
    }

    /// The link `taken` shows now, `nil` for none.
    package func link(of taken: InboxPlanPoint.Taken) -> InboxPlanPoint.Taken.Link? {
        taken.link(hasLivePane: livePane(of: taken) != nil)
    }

    /// `Go to workspace` and `Go to session` of a point an agent took: the pane that has its agent, else where
    /// ``link(of:)`` leads with no pane.
    ///
    /// A closed project opens first, and may bring the pane back. Nothing is shown until it is sure what: a refusal
    /// stands at the point, in the Inbox.
    ///
    /// - Parameters:
    ///   - id: The report.
    ///   - index: The point of its plan.
    /// - Throws: `InboxActionError`; `.refused` when the folder or the session is not there.
    package func goToAgent(ofItem id: UUID, point index: Int) async throws(InboxActionError) {
        guard let item = item(id), let app else { throw .noSuchPoint }
        guard let taken = try point(index, of: item).taken, link(of: taken) != nil else { return }
        guard let path = taken.projectPath else { throw .refused(reason: "This point doesn't say where it went.") }
        let root = URL(filePath: path, directoryHint: .isDirectory)
        // `open` would make a project of a folder that isn't there.
        guard await app.folderExists(root) else { throw folderAway(of: taken.project, at: path) }
        try await takingPoint(index, of: id) { () async throws(InboxActionError) in
            guard let store = await app.openForInbox(root) else {
                throw Self.beingErased(root, in: app)
            }
            // Another click may be opening it: with its tabs not placed yet, a live pane would look closed.
            await store.tabsOfInbox.untilOpened()
            // Re-check after await: the project may have closed, and the point moved to another session.
            guard !store.isClosed else { return }
            let now = self.item(id).flatMap { try? point(index, of: $0).taken } ?? taken
            if let pane = livePane(of: now), let tab = store.tab(of: pane) {
                bringForward(store)
                tab.focusedPaneID = pane.id
                store.tabsOfInbox.activate(tab)
            } else if now.link(hasLivePane: false) == .session {
                try await showSession(of: now, in: store, app: app)
            } else {
                try await showWorkspace(of: now, in: store, app: app)
            }
        }
    }

    private func showSession(
        of taken: InboxPlanPoint.Taken,
        in store: any InboxProject,
        app: any InboxApp
    ) async throws(InboxActionError) {
        guard let session = taken.sessionID else { throw .refused(reason: "This agent's session isn't known.") }
        // The list holds what this lists; a session it won't hold would leave another row looking selected.
        let sessions = await store.services.sessions.sessions(in: store.sessionScope)
        guard sessions.contains(where: { $0.id == session }) else {
            throw .refused(reason: "The transcript of this agent's session is gone.")
        }
        // Re-check after await: the project may have closed.
        guard !store.isClosed else { return }
        bringForward(store)
        store.screenOfInbox.showSession(session)
    }

    private func showWorkspace(
        of taken: InboxPlanPoint.Taken,
        in store: any InboxProject,
        app: any InboxApp
    ) async throws(InboxActionError) {
        var workspace: WorkspaceModel?
        if let path = taken.workspacePath {
            let folder = URL(filePath: path, directoryHint: .isDirectory)
            guard await app.folderExists(folder) == true else {
                throw folderAway(of: taken.workspace ?? folder.lastPathComponent, at: path)
            }
            // Re-check after await: the project may have closed.
            guard !store.isClosed else { return }
            workspace = store.workspace(at: folder)
        }
        bringForward(store)
        let tabs = store.tabsOfInbox
        if let tab = workspace.flatMap(tabs.tab(for:)) {
            tabs.activate(tab)
        } else {
            store.screenOfInbox.show(.workspaces)
        }
    }

    private func bringForward(_ store: any InboxProject) {
        guard let app else { return }
        app.closeInboxScreens()
        store.selectInWindow()
    }

    private func folderAway(of name: String, at path: String) -> InboxActionError {
        .refused(reason: "The folder of \(name) isn't there: \(path). If it's on a disk, connect it and try again.")
    }

    /// Why the project at `root` did not open: it is being moved to the Trash.
    private static func beingErased(_ root: URL, in app: any InboxApp) -> InboxActionError {
        let refusal =
            app.purgeRefusals.purgeRefusal(at: root, on: nil)
            ?? .beingErased(project: root.lastPathComponent, server: nil)
        return .refused(reason: WelcomeStore.words(of: refusal, root) + ".")
    }
}

/// An agent `Start agent` just started on a point.
struct StartedAgent {
    /// What the point keeps of it.
    var taken: InboxPlanPoint.Taken
    /// Where it runs, for the notice.
    var placeName: String
}

struct TaskWorkspace {
    var title: String
    var prompt: String
    var backlogTask: Int?
    var agent: AgentKind?
    var model: String?
    var device: String?
}

extension InboxProject {
    /// Opens a tab with an agent on `prompt` in the main checkout, behind what the user is looking at.
    ///
    /// - Parameters:
    ///   - title: What the tab is called.
    ///   - prompt: What the agent is told.
    /// - Returns: The agent, with the branch it starts on when there is one to name.
    func startInMainCheckout(title: String, prompt: String) -> StartedAgent {
        let tab = tabsOfInbox.addTab(
            in: main.path,
            kind: inboxAgent,
            start: .request(prompt: prompt),
            activating: false,
            model: nil
        )
        tab.rename(title)
        let branch = repository.isMultiRepo ? nil : main.branch
        // `addTab` always puts one pane in the new tab.
        let pane = tab.orderedPanes[0]
        let taken = InboxPlanPoint.Taken(
            project: project.name,
            projectPath: project.root.path(percentEncoded: false),
            mainCheckout: InboxPlanPoint.Taken.MainCheckout(branch: branch),
            paneID: pane.id,
            sessionID: pane.sessionID
        )
        return StartedAgent(taken: taken, placeName: branch ?? "main checkout")
    }

    /// The store whose setup a task may not run: its own, or in a folder of several repositories any repository's.
    func storeWithSetupNotAllowed() -> (any InboxProject)? {
        guard case .multiRepo = repository else { return setupsOfInbox.setupNeedsApproval() ? self : nil }
        let stores = repository.projects.filter { !$0.isRoot }.compactMap { ownOrMemberOfInbox(at: $0.path) }
        return stores.first { $0.setupsOfInbox.setupNeedsApproval() }
    }

    /// Makes a workspace from the main branch with an agent on `prompt`, with no agent's pane behind it.
    ///
    /// Its name comes from the task's title; a taken one gets a number, as nobody is there to pick another. In a folder of
    /// several repositories it takes them all.
    ///
    /// - Returns: The workspace, or why none was made.
    func startTaskWorkspace(
        _ task: TaskWorkspace,
        isUsersOwn: Bool = false,
        added: (@MainActor @Sendable (AddedChild) -> Void)? = nil
    ) async -> ChildWorkspaceResult {
        let named = ChildWorkspaceNaming.name(task.title, task: task.prompt)
        let base = String(named.prefix(ChildWorkspaceNaming.maxNameLength - 4))
        let observer = added.map { added in
            ChildCreationObserver(added: { _, child in added(child) }, finished: { _, _ in })
        }
        let projects = repository.projects.filter { !$0.isRoot }
            .map { ChildWorkspaceProject(name: $0.name, base: .main) }
        for attempt in 1...InboxStore.taskNameAttempts {
            let request = ChildWorkspaceRequest(
                task: task.prompt,
                name: attempt == 1 ? base : "\(base)-\(attempt)",
                base: .main,
                projects: projects,
                backlogTask: task.backlogTask,
                agent: task.agent ?? inboxAgent,
                model: task.model,
                device: task.device
            )
            let results = await creationsOfInbox.newChildWorkspacesOfInbox(
                parent: main,
                requests: [request],
                checksAgentSetting: !isUsersOwn,
                observer: observer
            )
            guard let result = results.first else { break }
            if case .failure(.nameTaken) = result { continue }
            return result
        }
        return .failure(.creation(.unavailable("No free name for a workspace of “\(task.title)”.")))
    }
}

extension InboxStore {
    fileprivate static let taskNameAttempts = 20
}

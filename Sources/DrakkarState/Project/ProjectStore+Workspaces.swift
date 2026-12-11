import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// How one request to ``ProjectStore/createWorkspace(_:)`` ended.
package typealias WorkspaceCreationResult = Result<WorkspaceModel, WorkspaceCreationFailure>

extension ProjectStore {
    /// Creates a workspace from the main branch and opens its tab (⌘N, "+ New workspace").
    ///
    /// Works as ``createWorkspace(_:)`` and shows what went wrong: without commits the "needs a first
    /// commit" dialog opens, in a project never set up "Set up workspaces for …?" asks first
    /// (``StoreServices/asksFirstWorkspaceSetup``), a refused creation replaces its "creating…" row
    /// with an error card, a branch or name problem shows as a notice. In a folder of several repositories
    /// it takes the projects of `request.projects` (``newGroupWorkspace(_:)``).
    ///
    /// - Parameter request: Branch, base and what starts in the new tab.
    package func newWorkspace(_ request: NewWorkspaceRequest = NewWorkspaceRequest()) async {
        await makeWorkspace(request)
    }

    /// Creates a workspace as ``newWorkspace(_:)`` does and returns how it went.
    ///
    /// - Parameter request: Branch, base and what starts in the new tab.
    /// - Returns: How the creation ended; `nil` when nothing was tried, or a dialog asks first.
    @discardableResult
    func makeWorkspace(_ request: NewWorkspaceRequest) async -> WorkspaceCreationResult? {
        guard case .git(let hasCommits) = repository else {
            return await newWorkspaceOfSeveral(request)
        }
        guard hasCommits else {
            dialog = .firstCommit(agent: request.agent, request: request)
            return nil
        }
        if await asksWorkspaceSetup(before: request) { return nil }
        workspaceError = nil
        let result = await createWorkspace(request)
        guard case .failure(let failure) = result else { return result }
        switch failure {
        case .notARepository:
            break
        case .needsFirstCommit:
            dialog = .firstCommit(agent: request.agent, request: request)
        case .branchName(let problem):
            notice = .failure(title: "Workspace not created", detail: problem.message)
        case .unavailable(let message):
            notice = .failure(title: "Workspace not created", detail: message)
        case .refused(let error):
            workspaceError = error
        }
        return result
    }

    /// Creates a workspace of a folder of several repositories; nothing in a folder without any.
    private func newWorkspaceOfSeveral(_ request: NewWorkspaceRequest) async -> WorkspaceCreationResult? {
        guard case .multiRepo = repository else { return nil }
        workspaceError = nil
        return await newGroupWorkspace(request)
    }

    /// Creates a workspace with the defaults for `agent`.
    package func newWorkspace(agent: AgentKind) async {
        await newWorkspace(NewWorkspaceRequest(agent: agent))
    }

    /// Creates several workspaces at once and returns how each request ended, in the order given.
    ///
    /// Each runs as ``createWorkspace(_:)`` does: names and branches are reserved up front, git adds
    /// the worktrees one after another, copies and setups run side by side.
    ///
    /// - Parameter requests: One per workspace.
    /// - Returns: The new workspace or why it was not made, one per request.
    package func createWorkspaces(
        _ requests: [NewWorkspaceRequest]
    ) async -> [WorkspaceCreationResult] {
        await withTaskGroup(of: (Int, WorkspaceCreationResult).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask { [self] in (index, await createWorkspace(request)) }
            }
            var results: [WorkspaceCreationResult?] = Array(repeating: nil, count: requests.count)
            for await (index, result) in group {
                results[index] = result
            }
            return results.compactMap(\.self)
        }
    }

    /// Creates a workspace, adds its row and starts what the request asks for in a new tab.
    ///
    /// The folder is the next free `ws-N`; the branch is `request.branchName` made by
    /// `BranchName.compose` with the type, or `ws-N` itself. Several creations may run at once: the
    /// branch is reserved before the first await and the folder name as soon as it is chosen, so two
    /// never take the same one. Setup, teardown and the copied files are the project's
    /// ``workspaceSettings()``. A setup from the repository that is not approved yet waits in
    /// ``setupApprovals``: the agent starts once ``approveSetup(hash:)`` or ``skipSetup()`` answers. A
    /// failed setup keeps the agent from starting: a shell tab opens with the Setup failed strip
    /// (``setupStatus(at:)``). Nothing is shown for a failure; the caller decides.
    ///
    /// - Parameters:
    ///   - request: Branch, base, task and what starts in the new tab.
    ///   - onAdded: Called with the workspace once its worktree is added, while files are still
    ///     copied and the setup runs; it may come after the creation has returned.
    /// - Returns: The new workspace, or why none was made; a refused one leaves nothing behind.
    package func createWorkspace(
        _ request: NewWorkspaceRequest,
        onAdded: (@MainActor @Sendable (Workspace) -> Void)? = nil
    ) async -> WorkspaceCreationResult {
        if let refusal = creationRefusal(of: request) { return .failure(refusal) }
        let branch = Self.branch(for: request)
        // Before the first await: a creation alongside that names the same branch is refused here.
        if let branch, !reservedBranches.insert(branch).inserted { return .failure(.branchName(.taken(branch))) }
        let pending = Self.pending(for: request)
        creatingWorkspaces.append(pending)
        var reservedName: String?
        defer {
            creatingWorkspaces.removeAll { $0.id == pending.id }
            if let branch { reservedBranches.remove(branch) }
            if let reservedName { releaseWorkspaceName(reservedName) }
        }
        if let problem = await branchNameProblem(type: request.branchType, name: request.branchName) {
            return .failure(.branchName(problem))
        }
        updatePreferences { $0.lastBranchType = request.branchType }
        let layout: WorktreeLayout
        do {
            layout = try await services.worktrees.layout(for: project.root, settings: app?.settings ?? Settings())
            reservedName = try await reserveWorkspaceName(layout: layout)
        } catch {
            return .failure(.unavailable(Self.message(of: error)))
        }
        guard let name = reservedName else { return .failure(.unavailable("No free workspace name.")) }
        nameCreating(pending.id, name)
        let options = WorkspaceOptions(
            name: name,
            base: request.base ?? main.branch ?? "HEAD",
            branch: branch,
            parent: request.parent,
            parentBranch: request.parentBranch,
            task: request.task,
            createdBy: request.createdBy,
            paneID: request.requester.pane,
            sessionID: request.requester.session
        )
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let reports = CreationReports(
            progress: { [weak self] copied in
                Task { @MainActor in self?.noteCopyProgress(copied, of: pending.id) }
            },
            added: Self.hop(onAdded),
            setupStarted: { [weak self] command in
                Task { @MainActor in self?.noteSetupStarted(command, of: pending.id) }
            }
        )
        let worktrees = services.worktrees
        let root = project.root
        let creation = Task {
            try await worktrees.create(options, in: root, layout: layout, preferences: preferences, reports: reports)
        }
        creationTasks[pending.id] = creation
        defer { creationTasks[pending.id] = nil }
        let created: CreatedWorkspace
        do {
            created = try await withTaskCancellationHandler {
                try await creation.value
            } onCancel: {
                creation.cancel()
            }
        } catch {
            return .failure(.refused(Self.creationError(error, name: name, agent: request.agent, request: request)))
        }
        return .success(adoptNew(created, request: request, pending: pending.id))
    }

    /// Why `request` cannot start at all, `nil` when it can.
    private func creationRefusal(of request: NewWorkspaceRequest) -> WorkspaceCreationFailure? {
        guard case .git(let hasCommits) = repository else { return .notARepository }
        return hasCommits ? nil : .needsFirstCommit
    }

    /// A callback the worktree service may call off the main actor that hands its value to `report`
    /// on the main actor; `nil` for none.
    nonisolated static func hop<Value: Sendable>(
        _ report: (@MainActor @Sendable (Value) -> Void)?
    ) -> (@Sendable (Value) -> Void)? {
        guard let report else { return nil }
        return { value in Task { @MainActor in report(value) } }
    }

    /// Gives the "creating…" row of `id` its folder name once it is known.
    func nameCreating(_ id: PendingWorkspace.ID, _ name: String) {
        if let index = creatingWorkspaces.firstIndex(where: { $0.id == id }) {
            creatingWorkspaces[index].name = name
        }
    }

    /// Puts a workspace just made in place of its "creating…" row and acts on how its setup ended.
    private func adoptNew(
        _ created: CreatedWorkspace,
        request: NewWorkspaceRequest,
        pending: PendingWorkspace.ID
    ) -> WorkspaceModel {
        let agent = request.agent
        workspaceGeneration += 1
        // Nothing kept for an earlier workspace at this path belongs to this one.
        forgetEarlierWorkspace(at: created.workspace.path)
        let model = adoptCreated(created.workspace, origin: Self.origin(of: request), ports: created.ports)
        followRequesterSession(of: model)
        linkBacklogTask(of: request, to: model)
        creatingWorkspaces.removeAll { $0.id == pending }
        reportProblems(of: created)
        if request.setupTrial {
            // A trial starts no agent and asks nothing: its run answers `try_workspace_setup`.
            if let run = created.setupRun {
                services.workspaceRuns.record(run, as: .setup, in: PathKey.normalized(created.workspace.path))
            }
            scheduleRefresh()
            return model
        }
        holdTask(of: request, for: model)
        finishSetup(created.setup, run: created.setupRun, in: created.workspace.path, agent: agent, agentRuns: false)
        noteSharedDatabase(in: created.workspace.path, agent: agent)
        scheduleRefresh()
        return model
    }

    /// `ws-N` names promised to workspaces being created in any open project, before their folders exist.
    var reservedWorkspaceNames: Set<String> {
        get { app?.reservedWorkspaceNames ?? ownReservedNames }
        set {
            if let app { app.reservedWorkspaceNames = newValue } else { ownReservedNames = newValue }
        }
    }

    /// How many reserved names were given back, in any open project.
    var releasedWorkspaceNames: Int {
        app?.releasedWorkspaceNames ?? ownReleasedNames
    }

    /// Gives back a name a creation held, once its worktree is made or it failed.
    func releaseWorkspaceName(_ name: String) {
        reservedWorkspaceNames.remove(name)
        if let app { app.releasedWorkspaceNames += 1 } else { ownReleasedNames += 1 }
    }

    /// Holds `name`, read as free when ``releasedWorkspaceNames`` was `releases`; false when it is held, or
    /// when a creation gave a name back since: that one may have made this very worktree after the read.
    func reserveWorkspaceName(_ name: String, readAt releases: Int) -> Bool {
        guard releasedWorkspaceNames == releases else { return false }
        return reservedWorkspaceNames.insert(name).inserted
    }

    /// Picks the next free `ws-N` that no creation running alongside, in any project, holds, and holds it.
    private func reserveWorkspaceName(layout: WorktreeLayout) async throws -> String? {
        // A miss means another creation reserved a name or finished meanwhile; the bound guards a broken
        // service.
        for _ in 0..<Self.nameReservationAttempts {
            let releases = releasedWorkspaceNames
            let name = try await services.worktrees.nextFreeName(
                in: project.root,
                layout: layout,
                excluding: reservedWorkspaceNames
            )
            if reserveWorkspaceName(name, readAt: releases) { return name }
        }
        return nil
    }

    private static let nameReservationAttempts = 100

    /// The branch a request names, `nil` for the folder's own name.
    static func branch(for request: NewWorkspaceRequest) -> String? {
        guard let name = request.branchName, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return BranchName.compose(type: request.branchType, name: name)
    }

    /// Opens the agent's tab in a workspace that was just made.
    ///
    /// A child workspace's agent starts with its task sent, in a tab named after the workspace that
    /// opens in the background.
    func startAgent(in workspace: URL, agent: AgentKind) {
        let key = PathKey.normalized(workspace)
        guard let created = workspaces.first(where: { PathKey.normalized($0.path) == key }) else { return }
        // A task kept for an earlier workspace at this path is not this one's.
        if agent.isAgent, let task = agentTasks.removeValue(forKey: key), task.workspace === created {
            let tab = addTab(in: created.path, kind: agent, start: task.start, activating: false)
            tab.rename(task.title)
            return
        }
        addTab(in: created.path, kind: agent, start: agent.isAgent ? .new(sessionID: UUID()) : nil)
    }

    /// Shows the "creating…" row of `id` running its setup: from now on Stop setup stops only that.
    func noteSetupStarted(_ command: String, of id: PendingWorkspace.ID) {
        guard let index = creatingWorkspaces.firstIndex(where: { $0.id == id }) else { return }
        creatingWorkspaces[index].setupCommand = Self.firstCommand(of: command)
    }

    /// Shows how far copying into the workspace being created as `id` has got.
    func noteCopyProgress(_ copied: CopyProgress, of id: UUID) {
        // Updates hop to the main actor one by one and may arrive late or out of order.
        guard let index = creatingWorkspaces.firstIndex(where: { $0.id == id }),
            copied.files >= (creatingWorkspaces[index].progress?.files ?? 0)
        else { return }
        creatingWorkspaces[index].progress = copied
    }

    /// Tries again after a failed creation: a typed branch gets the suggested name, `ws-N` the next free one.
    package func retryWorkspaceWithSuggestedName() async {
        guard let error = workspaceError else { return }
        var request = error.request
        if request.branchName != nil { request.branchName = error.suggestedName }
        workspaceError = nil
        await newWorkspace(request)
    }

    /// Tries the failed creation again as it was asked, for a refusal the name did not cause.
    package func retryWorkspace() async {
        guard let error = workspaceError else { return }
        workspaceError = nil
        await newWorkspace(error.request)
    }

    /// Removes the error card of a workspace that was not created.
    package func dismissWorkspaceError() {
        workspaceError = nil
    }

    /// Closes the "needs a first commit" dialog without committing.
    package func cancelFirstCommit() {
        if case .firstCommit = dialog { dialog = nil }
    }

    /// Continues the pending New workspace after the first commit was made.
    package func firstCommitDone() async {
        guard case .firstCommit(_, let request) = dialog else { return }
        dialog = nil
        await refreshRepository()
        guard case .git(hasCommits: true) = repository else { return }
        await newWorkspace(request)
    }

    /// The name the next workspace gets when none is typed: the next free `ws-N`.
    package func suggestedWorkspaceName() async -> String {
        do {
            let layout = try await services.worktrees.layout(
                for: project.root,
                settings: app?.settings ?? Settings()
            )
            return try await services.worktrees.nextFreeName(
                in: project.root,
                layout: layout,
                excluding: reservedWorkspaceNames
            )
        } catch {
            Self.log.error("Next workspace name failed", error: error)
            return nameAboveListed
        }
    }

    /// A `ws-N` above every listed and promised one: the placeholder when the machine gave none.
    var nameAboveListed: String {
        let names = workspaces.map(\.folderName) + reservedWorkspaceNames
        let highest = names.compactMap(WorkspaceEnvironment.number(of:)).max() ?? 0
        return "\(WorkspaceEnvironment.namePrefix)\(max(highest, 0) + 1)"
    }

    /// The folder new workspaces go to inside the project, which may not be made yet.
    package var workspacesFolder: URL {
        project.root.appending(
            path: app?.settings.inRepositoryWorktreesFolder ?? Settings.oldDefaultWorktreesFolder,
            directoryHint: .isDirectory
        )
    }

    /// The branch type of the project's last new workspace, `nil` before the first or when it had none.
    package var lastBranchType: String? {
        app?.preferences(for: project.root).lastBranchType
    }

    /// Changes what is kept about the project, starting from the saved entry.
    ///
    /// The live workspace list may be incomplete (a failed refresh, another workspaces folder), so
    /// the entry is never rebuilt from it.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferences(for: project.root)
        change(&entry)
        app.remember(entry)
    }

    /// Why `name` cannot be used for a new workspace, `nil` when it can.
    package func nameProblem(_ name: String) -> WorkspaceNameProblem? {
        let prefix = app?.settings.branchPrefix ?? Settings.legacyBranchPrefix
        if let problem = WorkspaceName.problem(with: name, branchPrefix: prefix) { return problem }
        return isWorkspaceNameTaken(name.trimmingCharacters(in: .whitespaces)) ? .taken : nil
    }

    /// True when a workspace already uses `name` as its folder or its display name.
    package func isWorkspaceNameTaken(_ name: String) -> Bool {
        workspaces.contains { $0.folderName == name || $0.name == name }
    }

    /// A free name made from `name`, such as `ring-buffer-2`.
    package func freeName(basedOn name: String) -> String {
        var number = 2
        while isWorkspaceNameTaken("\(name)-\(number)") { number += 1 }
        return "\(name)-\(number)"
    }

    /// Reports files that were not copied; a failed setup shows as the strip under the workspace's tab.
    func reportProblems(of created: CreatedWorkspace) {
        guard !created.failedCopies.isEmpty else { return }
        notice = .failure(
            title: "\(created.workspace.name) created with problems",
            detail: "Not copied: " + created.failedCopies.map(\.path).joined(separator: ", ")
        )
    }

    /// Turns a creation failure into the card's text.
    static func creationError(
        _ error: any Error,
        name: String,
        agent: AgentKind,
        request: NewWorkspaceRequest
    ) -> WorkspaceCreationError {
        let words = CreationFailureWords(error as? WorktreeError, message: message(of: error))
        var card = WorkspaceCreationError(
            name: name,
            explanation: words.explanation,
            gitMessage: words.gitMessage,
            suggestedName: nextName(after: request.branchName ?? name),
            agent: agent,
            request: request
        )
        card.cause = words.refusesName ? .name : .other
        return card
    }

    /// `ws-4` → `ws-5`; any other name gets `-2`.
    static func nextName(after name: String) -> String {
        if let dash = name.lastIndex(of: "-"), let number = Int(name[name.index(after: dash)...]) {
            return "\(name[..<dash])-\(number + 1)"
        }
        return "\(name)-2"
    }
}

extension ProjectStore {
    /// The tabs and panes to restore on the next launch.
    func layout() -> ProjectLayout {
        if let layoutToRestore { return layoutToRestore }
        // Agents' copies and external worktrees too: a tab the user opened there comes back as well.
        var workspaceLayouts: [WorkspaceLayout] = ([main] + copies).compactMap { workspace in
            let workspaceTabs = orderedTabs.filter { $0.workspacePath == workspace.path && $0.content == .panes }
            let tabLayouts: [(UUID, TabLayout)] = workspaceTabs.compactMap { tab in
                tab.savedLayout.map { (tab.id, $0) }
            }
            guard !tabLayouts.isEmpty else { return nil }
            return WorkspaceLayout(
                path: workspace.path,
                tabs: tabLayouts.map(\.1),
                selectedTab: tabLayouts.firstIndex { $0.0 == activeTabID }
            )
        }
        let placed = Set(workspaceLayouts.map { PathKey.normalized($0.path) })
        workspaceLayouts += unplacedLayouts.filter { !placed.contains(PathKey.normalized($0.path)) }
        let commitFiles = commitFileLayouts
        return ProjectLayout(
            root: project.root,
            workspaces: workspaceLayouts,
            selectedWorkspace: activeTab.map(\.workspacePath),
            mode: mode.rawValue,
            review: reviewPosition,
            backlogCardWidth: backlogCardWidth,
            places: placeLayouts(),
            // A server's place on show, or the one still waiting to be shown again.
            shownPlace: home == nil ? (shownPlace?.place.hostId ?? placeToShow)?.rawValue : nil,
            commitDiffs: commitFiles.tabs.isEmpty ? nil : commitFiles.tabs,
            selectedCommitDiff: commitFiles.selected
        )
    }

    /// The tabs of the project's places on servers: those of their stores, and those still waiting for theirs.
    private func placeLayouts() -> [PlaceLayout]? {
        guard home == nil else { return nil }
        let open = placeStores.map { store in
            let layout = store.layout()
            return PlaceLayout(
                hostId: store.place.hostId.rawValue,
                root: store.project.root,
                workspaces: layout.workspaces,
                commitDiffs: layout.commitDiffs,
                selectedCommitDiff: layout.selectedCommitDiff
            )
        }
        let made = Set(open.map { PathKey.normalized($0.root) + "@" + $0.hostId })
        let waiting = pendingPlaceLayouts.filter { !made.contains(PathKey.normalized($0.root) + "@" + $0.hostId) }
        let layouts = (open + waiting).filter { !$0.workspaces.isEmpty || $0.commitDiffs?.isEmpty == false }
        return layouts.isEmpty ? nil : layouts
    }

    /// Takes the saved tabs of the place on `host` at `root`, for its store to open once it reads the place.
    func takePlaceLayout(on host: HostID, at root: URL) -> ProjectLayout? {
        let key = PathKey.normalized(root)
        guard
            let index = pendingPlaceLayouts.firstIndex(where: {
                $0.hostId == host.rawValue && PathKey.normalized($0.root) == key
            })
        else { return nil }
        let saved = pendingPlaceLayouts.remove(at: index)
        return ProjectLayout(
            root: root,
            workspaces: saved.workspaces,
            commitDiffs: saved.commitDiffs,
            selectedCommitDiff: saved.selectedCommitDiff
        )
    }

    /// Opens the saved tabs again, agents resuming their sessions, and the saved mode; a project
    /// left without tabs shows the empty state, where the user picks a shell or an agent himself.
    ///
    /// Only terminal tabs were ever saved, so a Review tab of an older Drakkar never comes back:
    /// Review is a mode now, restored from `mode` and `review`.
    ///
    /// - Parameters:
    ///   - layout: The saved tabs and mode.
    ///   - startingPanes: Whether the panes start now; a place whose server does not answer shows its tabs, and its
    ///     panes start once the server answers (``startWaitingPanes()``).
    func restore(_ layout: ProjectLayout, startingPanes: Bool = true) {
        layoutToRestore = nil
        // Unless a server answered while the project loaded, and its place took its tabs already.
        if home == nil, placeStores.isEmpty { pendingPlaceLayouts = layout.places ?? [] }
        if home == nil, shownPlace == nil, let shown = layout.shownPlace { placeToShow = HostID(rawValue: shown) }
        restoreTabs(layout, startingPanes: startingPanes)
        reviewPosition = layout.review
        backlogCardWidth = layout.backlogCardWidth
        // After the tabs: activating one switches to Workspaces.
        show(layout.mode.flatMap(WorkMode.init(rawValue:)) ?? .workspaces)
        // In that mode: the place takes the mode of the one on show.
        app?.showWaitingPlace(of: self)
    }

    private func restoreTabs(_ layout: ProjectLayout, startingPanes: Bool) {
        var activeCandidate: TabModel?
        for workspaceLayout in layout.workspaces {
            guard let path = workspace(at: workspaceLayout.path)?.path else {
                unplacedLayouts.append(workspaceLayout)
                continue
            }
            let restored = reopenTabs(of: workspaceLayout, in: path, startingPanes: startingPanes)
            if workspaceLayout.path == layout.selectedWorkspace, let selected = workspaceLayout.selectedTab,
                restored.indices.contains(selected)
            {
                activeCandidate = restored[selected]
            }
        }
        let commitFile = reopenCommitFiles(layout.commitDiffs ?? [], selected: layout.selectedCommitDiff)
        if let tab = commitFile ?? activeCandidate ?? openTabs.first { activate(tab) }
    }

    /// Opens the saved tabs of copies that git lists again; drops those of copies it no longer
    /// lists at all, as their tabs would be for a copy removed while Drakkar was running.
    func placeUnplacedLayouts(listed: Set<String>) {
        let waiting = unplacedLayouts
        guard !waiting.isEmpty else { return }
        unplacedLayouts = []
        for workspaceLayout in waiting {
            if let path = workspace(at: workspaceLayout.path)?.path {
                _ = reopenTabs(of: workspaceLayout, in: path)
            } else if listed.contains(PathKey.normalized(workspaceLayout.path)) {
                unplacedLayouts.append(workspaceLayout)
            }
        }
        if unplacedLayouts.count != waiting.count { app?.scheduleSave() }
    }

    /// Opens the tabs of one saved workspace, agents resuming their sessions, or waiting for their server to answer
    /// unless `startingPanes`.
    ///
    /// - Returns: The tabs, in the saved order.
    private func reopenTabs(
        of workspaceLayout: WorkspaceLayout,
        in path: URL,
        startingPanes: Bool = true
    ) -> [TabModel] {
        var restored: [TabModel] = []
        for tabLayout in workspaceLayout.tabs {
            let tab = TabModel(workspacePath: path)
            var panes: [(PaneModel, PaneState)] = []
            tab.tree = PaneTree.restore(tabLayout.content) { state in
                // The agent of a server's session reports with the id of the pane that started it.
                let id = isServerPlace ? state.agentID.flatMap(UUID.init(uuidString:)) : nil
                let pane = PaneModel(id: id ?? UUID(), kind: state.kind, directory: state.directory)
                pane.lastActivity = state.lastActivity
                pane.savedName = state.sessionName
                tab.panes[pane.id] = pane
                panes.append((pane, state))
                return pane.id
            }
            tab.focusedPaneID = tab.tree?.firstLeaf
            tab.rename(tabLayout.title)
            if tabLayout.inBackground == true { tab.setOpen(false) }
            tabs.append(tab)
            for (pane, state) in panes {
                pane.isQuietAfterRestore = pane.kind.isAgent
                if startingPanes {
                    startRestored(pane, as: state)
                } else {
                    pane.waitingStart = state
                }
            }
            restored.append(tab)
        }
        return restored
    }

    /// Starts the panes brought back while the place's server did not answer, as they were saved.
    func startWaitingPanes() {
        for pane in tabs.flatMap(\.orderedPanes) {
            guard let state = pane.waitingStart else { continue }
            pane.waitingStart = nil
            startRestored(pane, as: state)
        }
    }

    /// Starts `pane` as it was saved: an agent of a server's session attaches to it again, any other resumes its
    /// session or starts anew.
    private func startRestored(_ pane: PaneModel, as state: PaneState) {
        let resume = pane.kind.isAgent ? state.sessionID.map { AgentStart.resume(sessionID: $0) } : nil
        if isServerPlace, pane.kind.isAgent, let session = state.serverSession, let app {
            app.reattachServerAgent(in: pane, to: TerminalSessionID(rawValue: session), or: resume, of: self)
        } else {
            launch(pane, start: resume)
        }
    }
}

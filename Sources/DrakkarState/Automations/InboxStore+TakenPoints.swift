import DrakkarModel
import Foundation

extension InboxStore {
    /// Brings the points agents took to what those agents do now; a point that stays as it is isn't written.
    func followTakenPoints() async {
        guard let app else { return }
        // Only a live point asks the disk: every status change of every agent comes here.
        let roots = Set(
            items.flatMap(\.planPoints).compactMap { point in
                point.taken.flatMap { $0.hasAgent && !$0.isMerged && $0.status != .finished ? $0.projectPath : nil }
            }
        )
        var present: [String: Bool] = [:]
        for root in roots {
            let url = URL(filePath: root, directoryHint: .isDirectory)
            // A point whose workspace moved to a server is in the project's place there: that machine tells.
            let files = takenStore(at: url, app: app)?.services.files ?? app.services.files
            present[root] = await files.isFolder(url)
        }
        // Re-check after await: the items may have changed meanwhile; each point is followed as it is now.
        for item in items {
            for (index, point) in item.planPoints.enumerated() {
                guard let taken = point.taken, taken.hasAgent else { continue }
                let now = followed(taken, app: app, present: present)
                if now != taken { setTaken(now, point: index, of: item.id) }
            }
        }
    }

    /// What `taken` becomes as things are now; `nil` frees the point.
    ///
    /// - Parameters:
    ///   - taken: The point.
    ///   - app: The app.
    ///   - present: Whether the folder of each project, by its path, is there; one not in it, or that its machine
    ///     could not tell, counts as there.
    /// - Returns: The point as it follows its workspace now; `nil` frees it.
    private func followed(
        _ taken: InboxPlanPoint.Taken,
        app: any InboxApp,
        present: [String: Bool]
    ) -> InboxPlanPoint.Taken? {
        if taken.isMerged { return taken }
        let root = taken.projectPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let folder = taken.workspacePath.map { URL(filePath: $0, directoryHint: .isDirectory) }
        // Its end tells of itself, and Undo may bring it all back.
        if let folder, isBeingDeleted(folder, root: root, app: app) { return taken }
        var followed = taken
        guard let root, let project = takenStore(at: root, app: app), !project.isClosed,
            taken.status == .finished || taken.projectPath.flatMap({ present[$0] }) != false
        else {
            followed.status = taken.status.stopped
            return followed
        }
        var workspace: WorkspaceModel?
        if let folder {
            // Not listed: the project is still reading them, or the disk says it went (``reconcileTakenPoints()``).
            workspace = project.workspaceOrCopy(at: folder)
            guard let workspace else { return taken }
            if workspace.isMerged {
                followed.isMerged = true
                return followed
            }
        }
        guard let pane = agentPane(of: taken, in: workspace, of: project) else {
            // Its tab closed with its folder, and the removal's Undo or stop may open it again.
            if let id = taken.paneID, project.tabState.keepsRetiredPane(id) { return taken }
            return withoutPane(taken, in: workspace, of: project)
        }
        followed.paneID = pane.id
        if let session = pane.sessionID { followed.sessionID = session }
        followed.status = pane.pointStatus(after: taken.status)
        return followed
    }

    /// True while a Delete of the workspace at `folder` runs or can be undone.
    private func isBeingDeleted(_ folder: URL, root: URL?, app: any InboxApp) -> Bool {
        let key = PathKey.normalized(folder)
        if app.trash.keepsWorkspace(at: key) { return true }
        return root.map { app.windowsOfInbox.stores(at: $0).contains { $0.removals.finishingByUser.contains(key) } }
            ?? false
    }

    /// The pane that has the agent of `taken` now, `nil` when none does or its project is not open.
    func livePane(of taken: InboxPlanPoint.Taken) -> PaneModel? {
        guard let path = taken.projectPath, let app,
            let project = takenStore(at: URL(filePath: path, directoryHint: .isDirectory), app: app), !project.isClosed
        else { return nil }
        let workspace = taken.workspacePath.flatMap {
            project.workspaceOrCopy(at: URL(filePath: $0, directoryHint: .isDirectory))
        }
        return agentPane(of: taken, in: workspace, of: project)
    }

    /// The agent's pane: the one the point names, or the first agent of its workspace for a point that names none yet.
    private func agentPane(
        of taken: InboxPlanPoint.Taken,
        in workspace: WorkspaceModel?,
        of project: ProjectStore
    ) -> PaneModel? {
        let pane =
            taken.paneID == nil && taken.sessionID == nil
            ? workspace.flatMap { project.tabs(for: $0).lazy.compactMap(\.agentPane).first }
            : project.pane(id: taken.paneID, session: taken.sessionID)
        // Open shell here took its place.
        return pane?.kind.isAgent == true ? pane : nil
    }

    /// The open store of the project at `root`: its tab's, or that of its place on a server, where a point's workspace
    /// goes when it moves there.
    private func takenStore(at root: URL, app: any InboxApp) -> ProjectStore? {
        if let project = app.windowsOfInbox.project(at: root) { return project }
        let key = PathKey.normalized(root)
        return app.placeStores.first { PathKey.normalized($0.project.root) == key }
    }

    /// What `taken` becomes while no pane has its agent.
    private func withoutPane(
        _ taken: InboxPlanPoint.Taken,
        in workspace: WorkspaceModel?,
        of project: ProjectStore
    ) -> InboxPlanPoint.Taken? {
        // Its tab may still come back.
        guard !project.tabState.waitsForSavedTabs else { return taken }
        // Merged is known only to a check after a restart, and a point freed before it ends can't be Done.
        if workspace != nil, project.removals.mergeCheckTask != nil { return taken }
        var followed = taken
        // Its folder may be on a drive not mounted: the point stays with the row, until the user forgets it.
        if workspace?.availability == .missing {
            followed.status = taken.status.stopped
            return followed
        }
        if let workspace, taken.paneID == nil, taken.sessionID == nil {
            if project.creations.agentStage(of: workspace) != .agentStarted {
                followed.status = .needsYou
                return followed
            }
            // No pane yet, which is no closed tab: the agent starts after the setup.
            let waitsToStart = project.creations.agentTasks[PathKey.normalized(workspace.path)] != nil
            if waitsToStart || project.setups.runningSetup(at: workspace.path) != nil { return taken }
        }
        return taken.status == .finished ? taken : nil
    }
}

extension ProjectStore {
    /// The workspace at `folder`, or a copy listed under another workspace.
    fileprivate func workspaceOrCopy(at folder: URL) -> WorkspaceModel? {
        let key = PathKey.normalized(folder)
        return workspace(at: folder) ?? copies.first { PathKey.normalized($0.path) == key }
    }
}

extension PaneModel {
    /// The status of the point this agent is on, whose last known status is `last`.
    fileprivate func pointStatus(after last: InboxPlanPoint.Taken.Status) -> InboxPlanPoint.Taken.Status {
        // A resumed session starts as working, then idles, and reports old news: none of it says what the agent did.
        if isQuietAfterRestore || (isStarting && !startsWithPrompt) { return last.stopped }
        // Its process ended: a crash and `/exit` look the same, and neither finishes what was under way.
        if exit != nil { return last.stopped }
        switch displayStatus {
        case .working, .waiting: return .working
        case .needsYou, .error, .notFound: return .needsYou
        case .done: return .finished
        // The point is not over, and nothing waits for the user before the limit starts over.
        case .limit: return last
        case .exited, .stopped: return last.stopped
        // Esc ends no turn, so idle is all it says. The end of a turn may still be on its way (``idleSettle``). The
        // idle the end of a usage limit leaves is no Esc.
        case .idle: return last == .working && sessionID != nil && idleSettle == nil && !limitEnded ? .needsYou : last
        }
    }
}

import DrakkarModel
import DrakkarServices
import Foundation

/// A place of a project, your branch or a workspace, where agents would be interrupted by quitting:
/// they work or wait for an answer.
package struct BusyPlace: Sendable, Hashable {
    /// What a place is, as the sidebar sorts it.
    package enum Kind: Sendable, Hashable {
        case yourBranch
        /// The main checkout of a folder without git.
        case yourFolder
        case workspace
        case agentWorktree
        case external
        /// The agent of the Scratch window.
        case scratch
        /// The agent of a `Continue in terminal` of the Inbox.
        case inbox
    }

    /// Project name as the project tab shows it.
    package var project: String
    /// The branch or workspace name, as its sidebar row reads.
    package var name: String
    package var kind: Kind
    /// The agent there, for its mark: of a project's place, the first busy one.
    package var agent: AgentKind
    /// Busy agents there, in any of its tabs and splits.
    package var agents: Int
    /// The most important status among them.
    package var status: AgentStatus
}

/// An agent's copy where quitting stops Drakkar's own work, for the quit confirmation.
package struct WorkingCopy: Sendable, Hashable {
    package var project: String
    package var name: String
}

/// Whether an agent's program can be started, for Welcome and Settings › Agents.
package enum AgentCheck: Sendable, Hashable {
    case found(path: String)
    /// Not found by the lookup; `configuredPath` is the path from Settings when that one is wrong.
    case missing(configuredPath: String?)
}

// MARK: - Welcome list

extension AppStore {
    /// The project that opens for a click on a banner while no project window is open: the last one opened whose
    /// folder is still there, `nil` when there is none.
    package func projectToOpenForInbox() async -> URL? {
        for project in knownProjects.all.lastOpenedFirst where await folderExists(project.root) {
            return project.root
        }
        return nil
    }

    /// True when a request to show an Inbox item is sure to open: the first window shows a project, or a project
    /// can open for it.
    ///
    /// Without either the request would wait for a project with nothing on the screen.
    package func canShowInbox() async -> Bool {
        if appWindows.windows.first?.selectedProject != nil { return true }
        return await projectToOpenForInbox() != nil
    }
}

// MARK: - Quit

extension AppStore {
    /// Places with agents that work or wait for an answer, project by project, for the quit confirmation.
    package var busyPlaces: [BusyPlace] {
        appWindows.projects.flatMap(busyPlaces(in:)) + (scratch.busyPlace.map { [$0] } ?? []) + inboxPanes.busyPlaces
    }

    /// Places of one project with agents that work or wait for an answer, in the order of their first tab:
    /// closing its tab asks first when there are any, since it stops them.
    ///
    /// An agent that waits only for the workspaces it created loses nothing: their agents count themselves.
    package func busyPlaces(in project: ProjectStore) -> [BusyPlace] {
        var places: [BusyPlace] = []
        var indexes: [URL: Int] = [:]
        for tab in project.tabs {
            let busy = tab.orderedPanes.filter { $0.kind.isAgent && $0.displayStatus.closingInterrupts }
            guard !busy.isEmpty else { continue }
            let workspace = project.workspace(of: tab)
            let status = AgentStatus.rollup(busy.map(\.displayStatus))
            if let index = indexes[workspace.path] {
                places[index].agents += busy.count
                places[index].status = AgentStatus.rollup([places[index].status, status])
                continue
            }
            indexes[workspace.path] = places.count
            places.append(
                BusyPlace(
                    project: project.project.name,
                    name: workspace.isMain ? project.mainName : workspace.name,
                    kind: Self.placeKind(of: workspace, in: project),
                    agent: busy[0].kind,
                    agents: busy.count,
                    status: status
                )
            )
        }
        return places
    }

    private static func placeKind(of workspace: WorkspaceModel, in project: ProjectStore) -> BusyPlace.Kind {
        switch workspace.kind {
        case .main: project.repository.isGit ? .yourBranch : .yourFolder
        case .workspace, .inRepositoryWorkspace: .workspace
        case .agent: .agentWorktree
        case .external: .external
        }
    }

    /// Agents' copies of the open projects where quitting stops Drakkar's own work: a subagent of its
    /// panes, a process its tabs run or a live lock of an agent they run.
    ///
    /// By the last check, ``refreshWorkingCopies(timeout:)``. Someone else's agent or process in a
    /// copy is not here: it goes on after Drakkar quits. Nor are copies with a Drakkar tab: their agents
    /// are in ``busyPlaces``.
    package var workingCopies: [WorkingCopy] {
        appWindows.projects.flatMap { project in
            project.agentWorktrees.values.flatMap(\.self).filter(project.agentCopies.isStoppedByQuit).map {
                WorkingCopy(project: project.project.name, name: $0.name)
            }
        }
    }

    /// The line the quit confirmation adds for working copies, `nil` when there are none.
    package var workingCopiesNote: String? {
        let count = workingCopies.count
        guard count > 0 else { return nil }
        return plural(count, "agent worktree") + " still working"
    }

    /// True when quitting should ask first: the setting is on and an agent is busy, in a tab or in a copy, or a
    /// background activity runs.
    package var shouldConfirmQuit: Bool {
        settings.askBeforeQuitWhileWorking
            && (!busyPlaces.isEmpty || !workingCopies.isEmpty || !activities.running.isEmpty)
    }

    /// True when an open project lists agents' copies, so a quit request has something to check.
    package var hasAgentCopies: Bool {
        appWindows.projects.contains { !$0.agentWorktrees.values.allSatisfy(\.isEmpty) }
    }

    /// Checks which agents' copies hold Drakkar's own work, on a quit request.
    ///
    /// Only a look at the processes tells whose work runs there. Gives up after `timeout` and goes on
    /// with the subagents the hooks follow: no process counts then, since an earlier quit's result may
    /// be old.
    package func refreshWorkingCopies(timeout: Duration) async {
        let checked = appWindows.projects.filter { !$0.agentWorktrees.values.allSatisfy(\.isEmpty) }
        guard !checked.isEmpty else { return }
        for project in checked { project.agentCopies.stoppedByQuit = [] }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var answered = false
            let answer = {
                guard !answered else { return }
                answered = true
                continuation.resume()
            }
            Task { @MainActor in
                for project in checked { await project.agentCopies.checkCopiesStoppedByQuit() }
                answer()
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                answer()
            }
        }
    }

    /// Where an agent's program is, with the path from Settings when one is set.
    package func locateAgent(_ kind: AgentKind) async -> AgentCheck {
        let configured = settings.agentPaths[kind]
        guard let adapter = services.adapters[kind] else { return .missing(configuredPath: configured) }
        switch await adapter.locator.locate(configuredPath: configured) {
        case .found(let executable): return .found(path: executable.path(percentEncoded: false))
        case .notFound(let configuredPath): return .missing(configuredPath: configuredPath)
        }
    }

    /// What the agents' adapters tell about their files, copies and programs.
    package var agents: AgentRegistry {
        services.agents
    }

    /// True when a folder exists at `url`; false too when its machine cannot tell.
    package func folderExists(_ url: URL) async -> Bool {
        await services.files.isFolder(url) == true
    }
}

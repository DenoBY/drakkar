import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// How a session is taken up again in a new tab.
package enum SessionReopen: Sendable, Hashable {
    /// The same conversation goes on.
    case continuing
    /// A new conversation starts from it; the original stays.
    case fork
}

struct SessionOpening {
    var inFront = true
    var model: String?
}

extension ProjectStore {
    /// The folders whose sessions the Sessions mode lists: the project root, every workspace, and
    /// copies removed from the folders that hold them.
    var sessionScope: SessionScope {
        SessionScope(directories: [main.path] + workspaces.map(\.path), workspacesFolders: copyFolders)
    }

    /// The folders that hold the project's copies: its folder under the workspace root and the root's
    /// `links` folder, the in-repository workspaces folder, and the folders where the agents make their
    /// own copies in the main checkout, which belong to the project.
    var copyFolders: [URL] {
        SessionScope.copyFolders(
            of: project.root,
            layout: watch.worktreeLayout,
            workspaces: workspacesFolders,
            agents: services.agents
        )
    }

    /// The folders that hold the project's workspaces: its folder under the workspace root, and the in-repository
    /// workspaces folder, where they live without a root and where older versions made them.
    var workspacesFolders: [URL] {
        let folder =
            watch.worktreeLayout?.inRepositoryFolder
            ?? app?.settings.inRepositoryWorktreesFolder ?? Settings.inRepositoryDefaultWorktreesFolder
        let inRepository = project.root.appending(path: folder, directoryHint: .isDirectory)
        return watch.worktreeLayout?.workspacesFolders(ofProject: project.root) ?? [inRepository]
    }

    /// Where a session ran, from its working directory.
    package func place(of session: SessionSummary) -> SessionPlace {
        var places = SessionPlaces(project: self)
        return places.place(of: session.cwd)
    }

    package func checkout(of session: SessionSummary) -> URL {
        switch place(of: session) {
        case .main: project.root
        case .workspace(_, let path): path
        case .removedWorkspace, .elsewhere: session.cwd
        }
    }

    /// Tells whether a session runs now: in one of the project's panes, or in an agent elsewhere.
    ///
    /// - Parameters:
    ///   - sessionID: The session.
    ///   - live: Running agent processes.
    /// - Returns: The pane that runs it first, then the processes; `.ended` when neither does.
    package func liveness(of sessionID: String, live: [AgentPresence]) -> SessionLiveness {
        for tab in tabs {
            for pane in tab.orderedPanes where pane.kind.isAgent && pane.sessionID == sessionID {
                guard pane.hasProgram else { continue }
                return .inTab(tabID: tab.id, paneID: pane.id, status: pane.displayStatus)
            }
        }
        guard let process = live.first(where: { $0.sessionID == sessionID }) else { return .ended }
        let status: AgentStatus =
            switch process.status {
            case .busy: .working
            case .waiting: .needsYou
            case .idle, .unknown: .idle
            }
        return .elsewhere(status: status)
    }

    /// Shows the tab and pane that run a session (Go to tab).
    package func goToTab(of liveness: SessionLiveness) {
        guard case .inTab(let tabID, let paneID, _) = liveness, let tab = tab(id: tabID) else { return }
        if tab.panes[paneID] != nil { tab.focusedPaneID = paneID }
        tabState.activate(tab)
    }

    /// Continues or forks a session in a new agent tab, in the folder it ran in.
    ///
    /// A session of a workspace with a tab open joins the one shown last as a split; any other gets a tab of its own.
    package func reopen(_ session: SessionSummary, as reopen: SessionReopen) async {
        await self.reopen(session, as: reopen, SessionOpening())
    }

    @discardableResult
    func reopen(
        _ session: SessionSummary,
        as reopen: SessionReopen,
        _ opening: SessionOpening
    ) async -> PaneModel? {
        let start: AgentStart =
            switch reopen {
            case .continuing: .resume(sessionID: session.id)
            case .fork: .fork(sessionID: session.id)
            }
        guard start.namesOnlyUUIDs else {
            notice = .failure(title: "Session not opened", detail: InboxResumeRefusal.unusableID.sentence)
            return nil
        }
        // The agent finds a session by the folder it was started in, so the pane starts there;
        // the copy's own folder only when that one is gone, or its machine cannot tell.
        let isThere = await services.files.isFolder(session.cwd) == true
        // Re-check after await: the project may have closed; what follows is read as it is now.
        guard !isClosed else { return nil }
        if !opening.inFront, let pane = goOnInOpenTab(with: session, model: opening.model) { return pane }
        func folder(or fallback: URL) -> URL {
            isThere ? session.cwd : fallback
        }
        switch place(of: session) {
        case .workspace(_, let path):
            guard let workspace = workspace(at: path) else { return nil }
            return openSession(
                start,
                of: session.agent,
                in: workspace,
                directory: folder(or: workspace.path),
                opening
            )
        case .main, .elsewhere:
            return openAgentTab(
                session.agent,
                in: main.path,
                directory: folder(or: main.path),
                start: start,
                opening
            )
        case .removedWorkspace:
            // Its folder is gone: the main checkout takes the conversation on, the agent resumes it from there.
            guard reopen == .continuing else { return nil }
            return openAgentTab(
                session.agent,
                in: main.path,
                directory: main.path,
                start: start,
                opening
            )
        }
    }

    private func goOnInOpenTab(with session: SessionSummary, model name: String?) -> PaneModel? {
        guard let pane = model.openPane(in: AgentSession(agent: session.agent, id: session.id))?.pane else {
            return nil
        }
        if !pane.isUp {
            pane.launch.unlaunched = nil
            pane.launch.model = name
            panePrograms.launch(pane, start: .resume(sessionID: session.id))
        }
        return pane
    }

    /// Starts a session of `agent` in `directory` of `copy`: a split of the workspace's tab shown last, else a tab
    /// of its own.
    func openSession(_ start: AgentStart, of agent: AgentKind, in copy: WorkspaceModel, directory: URL) {
        openSession(start, of: agent, in: copy, directory: directory, SessionOpening())
    }

    @discardableResult
    private func openSession(
        _ start: AgentStart,
        of agent: AgentKind,
        in copy: WorkspaceModel,
        directory: URL,
        _ opening: SessionOpening
    ) -> PaneModel {
        // A split of a tab the user may be looking at would change it under them.
        if !copy.isMain, opening.inFront, let tab = tabState.tab(for: copy) {
            let pane = PaneModel(kind: agent, directory: directory)
            tab.add(pane, beside: tab.focusedPane?.id, axis: .sideBySide)
            panePrograms.launch(pane, start: start)
            tabState.activate(tab)
            return pane
        }
        if !copy.isMain {
            copy.lastRan = agent
            copy.markStopped(nil)
        }
        return openAgentTab(
            agent,
            in: copy.path,
            directory: directory,
            start: start,
            opening
        )
    }

    /// A new tab of the copy at `copy` with one pane of `agent` started in `directory`.
    private func openAgentTab(
        _ agent: AgentKind,
        in copy: URL,
        directory: URL,
        start: AgentStart,
        _ opening: SessionOpening
    ) -> PaneModel {
        let tab = TabModel(workspacePath: copy)
        let pane = PaneModel(kind: agent, directory: directory)
        pane.launch.model = opening.model
        tab.add(pane, beside: nil, axis: .sideBySide)
        tabs.append(tab)
        panePrograms.launch(pane, start: start)
        if opening.inFront { tabState.activate(tab) }
        return pane
    }
}

/// Where sessions ran, for many sessions at once.
///
/// Resolving a path reads the disk for its symlinks. The project's folders are resolved once and
/// each working directory once, however many sessions ran in it: the Sessions list did it for
/// every session and every workspace on each key typed in its filter.
struct SessionPlaces {
    private let workspaces: [(path: String, workspace: WorkspaceModel)]
    private let root: String
    private let workspacesFolders: [String]
    private var known: [URL: SessionPlace] = [:]

    init(project: any SessionsPlace) {
        workspaces = project.model.workspaces.map { (PathKey.normalized($0.path), $0) }
        root = PathKey.normalized(project.model.project.root)
        workspacesFolders = project.workspacesFolders.map(PathKey.normalized)
    }

    /// The place of a session that ran in `folder`.
    mutating func place(of folder: URL) -> SessionPlace {
        if let place = known[folder] { return place }
        let place = resolve(PathKey.normalized(folder))
        known[folder] = place
        return place
    }

    private func resolve(_ cwd: String) -> SessionPlace {
        for (path, workspace) in workspaces where PathKey.isWithin(cwd, path) {
            return .workspace(name: workspace.name, path: workspace.path)
        }
        for folder in workspacesFolders {
            guard let inner = PathKey.relative(cwd, to: folder), let name = inner.split(separator: "/").first else {
                continue
            }
            return .removedWorkspace(name: String(name))
        }
        if PathKey.isWithin(cwd, root) { return .main }
        return .elsewhere
    }
}

import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// A tab of a workspace that a move closed, to open again where the workspace went.
package struct MovedTab: Hashable, Sendable {
    /// The title the user gave the tab, `nil` for the automatic one.
    package var title: String?
    /// Its panes as they were split: each pane's program, folder and the session its agent goes on with (`nil` for a
    /// shell and for an agent without a transcript); no session of a server's, which stays where it ran.
    package var content: PaneLayout
    /// The workspace's folder the panes' folders were in.
    package var workspace: URL

    package init(title: String? = nil, content: PaneLayout, workspace: URL) {
        self.title = title
        self.workspace = workspace
        self.content = content.mapPanes { state in
            var kept = PaneState(kind: state.kind, directory: state.directory, sessionID: state.sessionID)
            kept.sessionName = state.sessionName
            return kept
        }
    }

    /// A tab of one pane in the workspace's folder: an agent going on with `sessionID`, or a shell.
    package init(kind: AgentKind, sessionID: String? = nil, workspace: URL) {
        self.init(
            content: .pane(PaneState(kind: kind, directory: workspace, sessionID: sessionID)),
            workspace: workspace
        )
    }

    /// The program of its first agent's pane, else of its first pane.
    package var kind: AgentKind {
        let panes = content.panes
        return (panes.first { $0.kind.isAgent } ?? panes.first)?.kind ?? .shell
    }

    /// The folder a pane opens in once the workspace is at `path`: the same folder inside it.
    func directory(of pane: PaneState, at path: URL) -> URL {
        let old = PathKey.normalized(workspace)
        let folder = PathKey.normalized(pane.directory)
        guard let inner = PathKey.relative(folder, to: old), !inner.isEmpty else { return path }
        return path.appending(path: inner, directoryHint: .isDirectory)
    }
}

extension PaneLayout {
    /// The same split with each pane changed by `change`.
    func mapPanes(_ change: (PaneState) -> PaneState) -> PaneLayout {
        switch self {
        case .pane(let state):
            return .pane(change(state))
        case .split(var split):
            split.first = split.first.mapPanes(change)
            split.second = split.second.mapPanes(change)
            return .split(split)
        }
    }
}

/// How the setup a move asked for ended on the machine the workspace went to.
package enum MovedSetup: Hashable, Sendable {
    case passed
    case failed
    /// It did not run: the setup is no longer what the sheet showed, or the user skipped it.
    case notRun
    /// The window asks "Run this setup?" first: ``ProjectStore/answeredSetup(at:)`` tells how the answer went.
    case waits
}

/// The sessions a move takes along with a workspace.
package struct MovingSessions: Hashable, Sendable {
    package let inTabs: Int
    /// Those without a tab, which go to the history of the machine it moves to.
    package let inHistory: Int
    package let agents: [AgentKind]
    package let tabsOfAgent: [AgentKind: Int]
}

/// What git says of a workspace a move takes along, on its machine.
package struct MoveCounts: Hashable, Sendable {
    /// Uncommitted changes to tracked files.
    package var changed: Int
    package var untracked: Int
    /// The commits of its branch that origin does not have; those its base lacks while it has no upstream.
    package var notInOrigin: Int
    /// Its branch has an upstream on origin that is still there.
    package var hasUpstream: Bool
}

/// What a move of a workspace reads and changes in the window: the stores of its two machines, its tabs closed on
/// the one it leaves and opened on the one it goes to, and the setup there.
extension ProjectStore {
    /// The store of the project's tab whose list holds `path`: this Mac's or one of its places'.
    package func storeListing(_ path: URL) -> ProjectStore? {
        placeGroup.first { store in store.workspaces.contains { $0.path == path } }
    }

    /// The store of the project's place on `hostId`: this Mac's, or a server's whose host answered this run.
    package func placeStore(on hostId: HostID) -> ProjectStore? {
        placeGroup.first { $0.place.hostId == hostId }
    }

    /// Where the place keeps its workspaces, once it read its repository.
    package var workspaceLayout: WorktreeLayout? {
        watch.worktreeLayout
    }

    /// The client of the host the store's checkout is on.
    package var placeClient: HostClient? {
        services.server?.client ?? app?.machinesApp.machines.thisMac.client
    }

    /// True while an agent of `workspace` works: a move stops it first.
    package func agentWorks(in workspace: WorkspaceModel) -> Bool {
        tabs(for: workspace).contains(where: \.isBusy)
    }

    /// The agent tabs of `workspace` whose session goes along, and its other sessions, which go to the history of
    /// the machine it moves to.
    package func movingSessions(of workspace: WorkspaceModel) async -> MovingSessions {
        let panes = tabs(for: workspace).flatMap(\.orderedPanes)
        let sessions = Dictionary(grouping: panes, by: \.kind).mapValues { Set($0.compactMap(Self.movedSession(of:))) }
        let open = sessions.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        let all = await services.sessions.sessions(in: [workspace.path])
        let agents = Set(panes.map(\.kind).filter(\.isAgent) + all.map(\.agent))
        return MovingSessions(
            inTabs: open.count,
            inHistory: all.filter { !open.contains($0.id) }.count,
            agents: AgentKind.agents.filter(agents.contains),
            tabsOfAgent: sessions.mapValues(\.count)
        )
    }

    /// What git says of `workspace` on its machine; `nil` when it did not answer.
    package func moveCounts(of workspace: WorkspaceModel) async -> MoveCounts? {
        guard let status = try? await services.git.status(in: workspace.path) else { return nil }
        let untracked = status.changes.filter { $0.kind == .untracked }.count
        let tracked = status.upstream != nil && !status.isUpstreamGone
        return MoveCounts(
            changed: status.changes.count - untracked,
            untracked: untracked,
            notInOrigin: tracked ? status.ahead : workspace.commitsAhead ?? 0,
            hasUpstream: tracked
        )
    }

    /// The files git ignores in `workspace` that its Copy list names: they go along with a move, secrets and all.
    ///
    /// - Throws: Why git did not list them.
    package func copiedFiles(of workspace: WorkspaceModel) async throws -> [String] {
        let patterns = settings.snapshot().copy
        guard !patterns.isEmpty else { return [] }
        let found = try await services.git.untrackedPaths(matching: patterns, in: workspace.path)
        guard !found.isEmpty else { return [] }
        return try await services.git.ignoredPaths(found, in: workspace.path)
    }

    /// Closes the tabs of `workspace` for its move, its agents stopped with them.
    ///
    /// - Returns: The tabs in strip order, split as they were, to open again where the workspace goes.
    package func closeTabsForMove(of workspace: WorkspaceModel) -> [MovedTab] {
        var moved: [MovedTab] = []
        for tab in tabs(for: workspace) {
            if let saved = tab.savedLayout {
                moved.append(MovedTab(title: saved.title, content: saved.content, workspace: workspace.path))
            }
            tabState.close(tab, answer: .stop, canReopen: false)
        }
        return moved
    }

    /// Opens the tabs a move closed in the workspace at `path`, in their order and split as they were, the first in
    /// front: an agent goes on with its session, a shell starts anew in its folder.
    package func reopenMovedTabs(
        _ moved: [MovedTab],
        at path: URL,
        withoutSessionsOf agentsLeft: Set<AgentKind> = []
    ) {
        for (index, closed) in moved.enumerated() {
            let tab = TabModel(workspacePath: path)
            var panes: [(PaneModel, String?)] = []
            tab.tree = PaneTree.restore(closed.content) { state in
                let pane = PaneModel(kind: state.kind, directory: closed.directory(of: state, at: path))
                let hasSession = !agentsLeft.contains(state.kind)
                pane.names.saved = hasSession ? state.sessionName : nil
                tab.panes[pane.id] = pane
                panes.append((pane, hasSession ? state.sessionID : nil))
                return pane.id
            }
            tab.focusedPaneID = tab.tree?.firstLeaf
            tab.rename(closed.title)
            tabs.append(tab)
            for (pane, session) in panes {
                guard pane.kind.isAgent else {
                    panePrograms.launch(pane, start: nil)
                    continue
                }
                pane.isStarting = true
                panePrograms.launch(pane, start: session.map { .resume(sessionID: $0) } ?? .new())
            }
            if index == 0 { tabState.activate(tab) }
        }
        if let last = moved.last, let workspace = workspace(at: path), !workspace.isMain {
            workspace.lastRan = last.kind
            workspace.markStopped(nil)
        }
        app?.scheduleSave()
    }

    /// The workspace at `path` once this store lists it: the move made it on this machine, and the store's watch
    /// tells of it after a while.
    ///
    /// - Returns: The workspace; `nil` when it was not listed within `wait`, a read of git included.
    package func waitForWorkspace(at path: URL, within wait: Duration = .seconds(20)) async -> WorkspaceModel? {
        if let listed = await TimeLimit.run(within: wait / 2, { await self.listedWorkspace(at: path) }) {
            return listed
        }
        await refreshGit()
        return await TimeLimit.run(within: wait / 2) { await self.listedWorkspace(at: path) } ?? nil
    }

    /// Returns once the store lists the workspace at `path`; `nil` when the store goes first.
    private func listedWorkspace(at path: URL) async -> WorkspaceModel? {
        let listings = Observations { [weak self] in
            self.map { $0.workspace(at: path).flatMap { $0.isMain ? nil : $0 } }
        }
        for await listed in listings {
            guard let listed else { return nil }
            if let listed { return listed }
        }
        return nil
    }

    /// The setup this place runs in a workspace a move brings here, as the Move sheet shows it; `nil` for none, and
    /// for one the user chose to skip here.
    package var movedSetup: String? {
        guard let setup = settings.snapshot().start(.setup), !setup.isSkipped(by: settings.preferences) else {
            return nil
        }
        return setup.text.isEmpty ? nil : setup.text
    }

    /// Runs the setup of this place in the workspace a move brought here, the agent already there.
    ///
    /// Move on the sheet that showed `shown` is the Allow of exactly that: only while the setup is all the commands
    /// there are, read again now, with no new text waiting and no script of `.drakkar/workspace/` changed. Anything
    /// more asks "Run this setup?" in the window, as a new workspace does.
    ///
    /// - Returns: How it ended: it did not run when it waits for the question or is no longer what the sheet showed.
    package func runMovedSetup(at path: URL, shown: String, agent: AgentKind) async -> MovedSetup {
        _ = await settings.reload()
        let settings = settings.snapshot()
        guard let setup = settings.start(.setup), setup.text == shown, !setup.isSkipped(by: self.settings.preferences)
        else { return .notRun }
        if let commands = setup.approvable, setup.request == nil, !settings.isApproved, Self.showsAll(settings) {
            updatePreferences { entry in
                if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
            }
        }
        guard setups.markRunning(at: path) else { return .notRun }
        guard let run = await setups.runSetup(in: path, agent: agent, agentRuns: true) else { return .notRun }
        switch run.result {
        case .succeeded: return .passed
        case .notApproved: return setups.approvals.contains { $0.asks(about: path) } ? .waits : .notRun
        default: return .failed
        }
    }

    /// How the setup of the workspace at `path` went once its "Run this setup?" was answered: `nil` while the question
    /// is open or the setup runs; ``MovedSetup/notRun`` after Skip.
    package func answeredSetup(at path: URL) -> MovedSetup? {
        guard !setups.approvals.contains(where: { $0.asks(about: path) }), setups.runningSetup(at: path) == nil else {
            return nil
        }
        switch setups.status(at: path) {
        case nil, .sharedDatabase, .setupReady, .fullSetupFailed, .fullSetupStopped: return .passed
        case .failed, .stopped: return .failed
        case .skipped: return .notRun
        }
    }

    /// True when the Move sheet's setup line is all `settings` would allow: no teardown, no full setup, no new text
    /// waiting, no changed script.
    private static func showsAll(_ settings: WorkspaceSettingsSnapshot) -> Bool {
        (settings.teardown ?? "").isEmpty && (settings.fullSetup ?? "").isEmpty && !settings.waitsForNewText
            && settings.changedScripts.isEmpty
    }

    /// The session an agent pane's conversation goes on with: only one with a transcript.
    private static func movedSession(of pane: PaneModel) -> String? {
        pane.resumableSession?.id
    }
}

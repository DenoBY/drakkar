import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// A tab of a workspace that a move closed, to open again where the workspace went.
package struct MovedTab: Hashable, Sendable {
    package var kind: AgentKind
    /// The session its agent goes on with; `nil` for a shell, and for an agent without a transcript.
    package var sessionID: String?

    package init(kind: AgentKind, sessionID: String? = nil) {
        self.kind = kind
        self.sessionID = sessionID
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
        worktreeLayout
    }

    /// The client of the host the store's checkout is on.
    package var placeClient: HostClient? {
        services.server?.client ?? app?.machines.thisMac.client
    }

    /// True while an agent of `workspace` works: a move stops it first.
    package func agentWorks(in workspace: WorkspaceModel) -> Bool {
        tabs(for: workspace).contains(where: \.isBusy)
    }

    /// The Claude tabs of `workspace` whose session goes along, and its other sessions, which go to the history of
    /// the machine it moves to.
    package func movingSessions(of workspace: WorkspaceModel) async -> (inTabs: Int, inHistory: Int) {
        let open = Set(tabs(for: workspace).compactMap { tab in tab.agentPane.flatMap(Self.movedSession(of:)) })
        let all = await services.sessions.sessions(in: [workspace.path])
        return (open.count, all.filter { !open.contains($0.id) }.count)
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
        let patterns = workspaceSettings().copy
        guard !patterns.isEmpty else { return [] }
        let found = try await services.git.untrackedPaths(matching: patterns, in: workspace.path)
        guard !found.isEmpty else { return [] }
        return try await services.git.ignoredPaths(found, in: workspace.path)
    }

    /// Closes the tabs of `workspace` for its move, its agents stopped with them.
    ///
    /// - Returns: The tabs in strip order, to open again where the workspace goes.
    package func closeTabsForMove(of workspace: WorkspaceModel) -> [MovedTab] {
        var moved: [MovedTab] = []
        for tab in tabs(for: workspace) {
            let pane = tab.agentPane ?? tab.orderedPanes.first
            guard let pane else { continue }
            moved.append(MovedTab(kind: pane.kind, sessionID: Self.movedSession(of: pane)))
            close(tab, answer: .stop)
        }
        return moved
    }

    /// Opens the tabs a move closed in the workspace at `path`, in their order, the first in front: an agent goes on
    /// with its session, a shell starts anew in the folder.
    package func reopenMovedTabs(_ moved: [MovedTab], at path: URL) {
        for (index, tab) in moved.enumerated() {
            let start: AgentStart? =
                switch (tab.kind.isAgent, tab.sessionID) {
                case (true, let session?): .resume(sessionID: session)
                case (true, nil): .new(sessionID: UUID())
                case (false, _): nil
                }
            addTab(in: path, kind: tab.kind, start: start, activating: index == 0)
        }
    }

    /// The workspace at `path` once this store lists it: the move made it on this machine, and the store's watch
    /// tells of it after a while.
    ///
    /// - Returns: The workspace; `nil` when it was not listed within `wait`, a read of git included.
    package func waitForWorkspace(at path: URL, within wait: Duration = .seconds(20)) async -> WorkspaceModel? {
        let clock = ContinuousClock()
        let deadline = clock.now + wait
        var asked = false
        while clock.now < deadline {
            if let workspace = workspace(at: path), !workspace.isMain { return workspace }
            if !asked, clock.now > deadline - wait / 2 {
                asked = true
                await refreshGit()
                continue
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return workspace(at: path).flatMap { $0.isMain ? nil : $0 }
    }

    /// The setup this place runs in a workspace a move brings here, as the Move sheet shows it; `nil` for none, and
    /// for one the user chose to skip here.
    package var movedSetup: String? {
        let settings = workspaceSettings()
        guard !settings.isSkipped else { return nil }
        return settings.setup.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Runs the setup of this place in the workspace a move brought here, the agent already there.
    ///
    /// Move on the sheet that showed `shown` is the Allow of exactly that: only while the setup is all the commands
    /// there are, read again now, with no new text waiting and no script of `.drakkar/workspace/` changed. Anything
    /// more asks "Run this setup?" in the window, as a new workspace does.
    ///
    /// - Returns: How it ended: it did not run when it waits for the question or is no longer what the sheet showed.
    package func runMovedSetup(at path: URL, shown: String, agent: AgentKind) async -> MovedSetup {
        _ = await reloadWorkspaceSettings()
        // Re-check after await: the settings were read again.
        let settings = workspaceSettings()
        guard settings.setup == shown, !settings.isSkipped else { return .notRun }
        if let commands = settings.approvable, !settings.isApproved, Self.showsAll(settings) {
            updatePreferences { entry in
                if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
            }
        }
        guard markSetupRunning(at: path) else { return .notRun }
        guard let run = await runSetup(in: path, agent: agent, agentRuns: true) else { return .notRun }
        switch run.result {
        case .succeeded: return .passed
        case .notApproved: return setupApprovals.contains { $0.asks(about: path) } ? .waits : .notRun
        default: return .failed
        }
    }

    /// How the setup of the workspace at `path` went once its "Run this setup?" was answered: `nil` while the question
    /// is open or the setup runs; ``MovedSetup/notRun`` after Skip.
    package func answeredSetup(at path: URL) -> MovedSetup? {
        guard !setupApprovals.contains(where: { $0.asks(about: path) }), runningSetup(at: path) == nil else {
            return nil
        }
        switch setupStatus(at: path) {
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
        pane.kind.isAgent && pane.hasTranscript ? pane.sessionID : nil
    }
}

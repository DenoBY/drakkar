import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// What the saved state needs from the app: the stores a restore opens.
@MainActor
protocol AppStateKeeperDelegate: AnyObject {
    func makeStore(of project: Project, services: StoreServices, home: ProjectStore?) -> ProjectStore
}

/// The app's saved state: the Welcome projects, windows, tabs and panes, saved a moment after a change and opened
/// again at the launch once the host's lists of workspaces are followed.
@Observable
package final class AppStateKeeper {
    /// True once settings and the saved state are loaded.
    package internal(set) var isReady = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var projectsTelling: ProjectsTelling?
    /// The last write of the state; the next one waits for it, so the newest state lands last.
    @ObservationIgnored private(set) var stateWrite: Task<Void, Never>?
    @ObservationIgnored var restoring = false
    /// The windows opened before the host's lists of workspaces were followed: the start of the following reads
    /// every list again.
    @ObservationIgnored private var listsMissedFollowing = false
    let services: StoreServices
    let machines: MachineStore
    let appSettings: AppSettings
    let preferences: Preferences
    let knownProjects: KnownProjects
    let projectTrash: ProjectTrash
    let panels: AppPanels
    let workspaceGroups: AppWorkspaceGroups
    let scratch: ScratchStore
    /// The tabs of projects that live only on servers, which open once their servers are known.
    let serverPlaces: ServerPlaces
    /// The windows saved and opened again, and the stores open in them.
    let appWindows: AppWindows
    /// The app, which makes the stores.
    @ObservationIgnored weak var delegate: (any AppStateKeeperDelegate)?

    private static let log = DrakkarLog(.app)
    private static let saveDelay = Duration.seconds(1)

    init(
        services: StoreServices,
        machines: MachineStore,
        appSettings: AppSettings,
        preferences: Preferences,
        knownProjects: KnownProjects,
        projectTrash: ProjectTrash,
        panels: AppPanels,
        workspaceGroups: AppWorkspaceGroups,
        scratch: ScratchStore,
        serverPlaces: ServerPlaces,
        appWindows: AppWindows
    ) {
        self.services = services
        self.machines = machines
        self.appSettings = appSettings
        self.preferences = preferences
        self.knownProjects = knownProjects
        self.projectTrash = projectTrash
        self.panels = panels
        self.workspaceGroups = workspaceGroups
        self.scratch = scratch
        self.serverPlaces = serverPlaces
        self.appWindows = appWindows
    }

    var settings: Settings { appSettings.settings }

    /// Saves the windows and tabs a moment after the last change.
    func scheduleSave() {
        guard !restoring else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    func stopSaving() {
        saveTask?.cancel()
    }
}

extension AppStateKeeper {
    /// The state to save: Welcome projects, windows, tabs and panes, what is kept per project.
    package func snapshot() -> AppState {
        AppState(
            projects: knownProjects.all,
            groups: knownProjects.groups,
            windows: appWindows.windows.map { window in
                WindowLayout(
                    frame: window.frame?.saved,
                    projects: window.projects.map { $0.layout() },
                    selectedProject: window.selectedProject?.project.root
                )
            },
            closedProjects: knownProjects.savedLayouts.values.sorted {
                $0.root.path(percentEncoded: false) < $1.root.path(percentEncoded: false)
            },
            panels: panels.saved,
            scratch: scratch.saved,
            trashedProjects: projectTrash.trashedProjects
        )
    }

    func tellProjects(agents agentPrograms: AgentPrograms) -> Task<Void, Never> {
        let telling = ProjectsTelling(
            client: machines.thisMac.client,
            knownProjects: knownProjects,
            appWindows: appWindows,
            agentPrograms: agentPrograms,
            scratch: scratch
        )
        projectsTelling = telling
        return telling.start()
    }

    /// Follows the host's lists of workspaces: a workspace made or deleted past the app, as with `git worktree` in a
    /// terminal, shows as the host sees it.
    ///
    /// - Returns: A stream that ends once the following has started, or could not: a project that reads its list
    ///   before then misses what the host tells between the read and the start. It ends too once this Mac's host did
    ///   not connect at the first attempt: the windows open without the following, and its start, once it comes,
    ///   reads every list again.
    func listenForWorkspaceLists() -> (started: AsyncStream<Never>, following: [Task<Void, Never>]) {
        let listChanges = HostWorkspaceLists(client: machines.thisMac.client).changes()
        let (started, start) = AsyncStream.makeStream(of: Never.self)
        var following: [Task<Void, Never>] = []
        following.append(
            Task { [weak self] in
                guard let self, await !self.machines.firstAttempt() else { return }
                self.listsMissedFollowing = true
                start.finish()
            }
        )
        following.append(
            Task { [weak self] in
                defer { start.finish() }
                var following = false
                for await project in listChanges {
                    start.finish()
                    guard let self else { return }
                    // The start of following tells nothing new: each project reads its list after it, as it opens.
                    // A gap after it, as when the host was out of reach, may hide any change.
                    defer { following = true }
                    if project == nil, !following, !self.listsMissedFollowing { continue }
                    let key = project.map(PathKey.normalized)
                    for store in self.appWindows.allStores
                    where key == nil || PathKey.normalized(store.project.root) == key {
                        store.watch.scheduleRefresh()
                    }
                }
            }
        )
        return (started, following)
    }

    func save() async {
        // Until the restore ends the windows hold only part of the saved state; the file still
        // has all of it.
        guard isReady else { return }
        let state = snapshot()
        let previous = stateWrite
        let write = Task { [services] in
            // The store may take writes out of order: an older state landing after this one would
            // undo what changed since, such as a tab opened just before quitting.
            await previous?.value
            do {
                try await services.appState.save(state)
            } catch {
                Self.log.error("Saving the app state failed", error: error)
            }
        }
        stateWrite = write
        await write.value
    }

    func restore() async {
        let state: AppState?
        do {
            state = try await services.appState.load()
        } catch {
            Self.log.error("Reading the app state failed", error: error)
            state = nil
        }
        await preferences.load()
        guard let state else {
            scratch.restore(nil)
            return
        }
        knownProjects.restore(state.projects, groups: state.groups)
        projectTrash.trashedProjects = state.trashedProjects
        panels.restore(state.panels)
        await workspaceGroups.load()
        scratch.restore(state.scratch)
        // Tabs of a project removed from Welcome wait for Open folder only while its folder is
        // there; a listed project keeps them even then, its disk may just not be mounted yet.
        knownProjects.keepLayouts(await knownProjects.layoutsThatWait(state.closedProjects))
        guard settings.onStart == .reopen else {
            knownProjects.keepLayouts(of: state.windows)
            return
        }
        guard let delegate else { return }
        restoring = true
        defer { restoring = false }
        for (windowIndex, windowLayout) in state.windows.enumerated() {
            let window = appWindows.makeWindow(frame: windowLayout.frame.map(WindowGeometry.init))
            for projectLayout in windowLayout.projects {
                // A project that lives only on a server opens once its server is known (``ServerPlaces/restoreServerTabs()``).
                if knownProjects.serverOnlyHost(ofProjectAt: projectLayout.root) != nil {
                    // Its tabs wait on Welcome until then: a save meanwhile keeps them.
                    knownProjects.keepLayouts([projectLayout])
                    serverPlaces.serverTabsToRestore.append(
                        ServerTabToRestore(
                            window: window,
                            windowIndex: windowIndex,
                            frame: windowLayout.frame.map(WindowGeometry.init),
                            index: window.projects.count,
                            layout: projectLayout,
                            wasSelected: windowLayout.selectedProject.map(PathKey.normalized)
                                == PathKey.normalized(projectLayout.root)
                        )
                    )
                    continue
                }
                // A folder on a disk that is not mounted yet: its tabs wait on Welcome.
                guard await services.files.isFolder(projectLayout.root) == true else {
                    knownProjects.keepLayouts([projectLayout])
                    continue
                }
                let store = delegate.makeStore(of: Project(root: projectLayout.root), services: services, home: nil)
                store.tabState.layoutToRestore = projectLayout
                store.places.pendingLayouts = projectLayout.places ?? []
                window.projects.append(store)
                await store.load()
                if store.tabState.layoutToRestore != nil { store.restore(projectLayout) }
            }
            window.selectedProjectID = windowLayout.selectedProject ?? window.projects.first?.id
            if window.projects.isEmpty { appWindows.windows.removeAll { $0 === window } }
        }
        // The servers' caches may be read already: the tabs waiting for them open now.
        restoring = false
        serverPlaces.restoreServerTabs()
    }
}

import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The stores of a project's places on servers: one per place whose server answered, shown in the project's tab,
/// listed from what this Mac last knew while the server does not answer, with shells in the server's sessions.
@MainActor
@Suite(.hangGuard)
struct PlaceStoresTests {
    /// A server's host in this process, with what a store of its place reads there.
    final class Server {
        let name = "dev-1"
        let host: LocalHost
        let client: HostClient = {
            var configuration = HostClient.Configuration()
            // No heartbeat: a test that holds the client's sends holds its PINGs too, and a loaded run that took long
            // enough would lose the connection to them, with the calls waiting on it never answered.
            configuration.connection = .inMemory
            return HostClient(
                identity: HostClient.Identity(
                    build: "test",
                    client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                    requiresExactBuild: true
                ),
                configuration: configuration
            )
        }()
        let root: URL
        let git: FakeGit
        let worktrees: FakeWorktrees
        let files = FakeFiles()
        /// The sessions its places list.
        let sessions = FakeSessions()
        /// Keeps the calls its client sends, when a test sets it before ``add(to:project:)``.
        var log: HostCallLog?
        /// Holds or cuts the calls its client sends, when a test sets it before ``add(to:project:)``.
        var cut: CallCut?
        let terminals = SessionTerminals()
        let attached = AttachedPanes()
        let cache = MemoryCache()
        /// Review's notes as its host keeps them.
        let notes = ServerNotes()
        /// The projects its places' watches were for.
        let watches = WatchedProjects()
        /// Whether its places keep their preferences on its host, as the app's do; else they keep none.
        var keepsPreferences = false
        /// How long a change of its places' preferences waits before it goes to its host.
        var preferencesDelay = Duration.zero
        /// Whether its places keep Review's notes on its host, as the app's do, a change going there only when
        /// flushed; else in ``notes``.
        var keepsNotes = false

        /// A server whose place lists `workspaces`, at `root` when the test needs a real folder, and answers questions
        /// about its code with `ask`.
        init(
            workspaces: [String],
            root: URL = URL(filePath: "/home/dev/projects/sundial/", directoryHint: .isDirectory),
            ask: AskParts = .unanswered,
            hooks: EngineHookRelay? = nil,
            turns: AgentTurnTimings = AgentTurnTimings(),
            connections: ConnectionStore? = nil
        ) {
            self.root = root
            host = LocalHost.inProcess(
                hooks: hooks,
                terminals: terminals,
                turnTimings: turns,
                ask: ask,
                connections: connections
            )
            git = FakeGit(root: root, repository: FakeRepository(branch: "main", workspaces: workspaces))
            worktrees = FakeWorktrees(git: git)
            files.add(root, .folder)
        }

        /// What the harness builds the stores of this server's places over.
        var parts: ServerParts {
            let (git, worktrees, files, notes, sessions, watches) = (git, worktrees, files, notes, sessions, watches)
            let delay = preferencesDelay
            let keepsPreferences = keepsPreferences
            let preferences: @Sendable (HostClient) -> HostProjectPreferences? = { client in
                keepsPreferences ? HostProjectPreferences(client: client, delay: delay) : nil
            }
            let reviewNotes: any ReviewNotesStore =
                keepsNotes ? HostReviewNotesStore(client: client, delay: .seconds(3600)) : notes
            return ServerParts(
                parts: { place in
                    MachineParts(
                        git: MachineGit(git: git, workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent)),
                        worktrees: worktrees,
                        sessions: sessions,
                        folderWatcher: ProjectWatcher(watches: watches),
                        files: files,
                        agentFiles: AgentFilesSync.onThisMac,
                        inventory: FakeInventory(worktrees: worktrees),
                        occupancy: FakeOccupancy(),
                        leftBehind: MachineProcesses.onThisMac(),
                        backlog: nil,
                        preferences: preferences(place.client),
                        workspaceRuns: WorkspaceRunCache(send: nil),
                        screens: PlaceScreens(
                            git: GitScreenServices(
                                details: CLIGitClient(runner: SystemProcessRunner()),
                                files: DiskFiles(runner: SystemProcessRunner())
                            ),
                            review: ReviewServices(
                                trash: { _, _ in },
                                readFile: { _, _ in nil },
                                fileSize: { _, _ in nil },
                                rollBackBlocks: { _ in .changedOnDisk },
                                details: FakeDetails(),
                                notes: reviewNotes
                            ),
                            files: FilesServices(
                                files: FakeProjectFiles(),
                                languageServers: { _ in NoLanguageServers() }
                            )
                        )
                    )
                },
                terminals: attached,
                cache: cache
            )
        }

        /// Adds the server to the machines of `harness` with its client connected, and the place of its project there.
        ///
        /// - Returns: What its host told when it answered.
        func add(to harness: Harness, project: ProjectStore) async throws -> InitializeResult {
            let connection = await host.connect()
            let logged = log?.wrap(connection) ?? connection
            let result = try await client.connect(over: cut?.wrap(logged) ?? logged)
            var saved = SavedServer(name: name, address: "dev@dev-1")
            saved.hostId = result.hostId.rawValue
            harness.store.machines.add(saved, link: Link(client: client))
            harness.store.knownProjects.addPlace(
                ProjectPlace(hostId: result.hostId, path: root),
                toProjectAt: project.project.root
            )
            return result
        }

        /// Tells the store that the server answers.
        func answers(_ harness: Harness, _ result: InitializeResult) {
            let home = URL(filePath: result.home ?? "/home/dev", directoryHint: .isDirectory)
            harness.store.machines.noteReached(
                name,
                ServerReach(hostId: result.hostId, home: home, build: result.build)
            )
        }
    }

    struct Link: ServerLink {
        let client: HostClient
        func start() async {}
        func reconnectNow() async {}
        func stop() async {}
    }

    @Test func aServersPlaceOpensInTheProjectsTabOnceTheServerAnswers() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        // Until the server answers there is nothing to list of it.
        #expect(project.places.stores.isEmpty)

        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(place.places.home === project)
        #expect(place.isServerPlace)
        #expect(place.place == ProjectPlace(hostId: result.hostId, path: server.root))
        #expect(project.placeGroup.map(\.place.hostId) == [harness.store.services.thisMacId, result.hostId])
        #expect(await eventually { place.workspaces.map(\.folderName) == ["ring-buffer"] })
        #expect(place.main.branch == "main")
        #expect(harness.store.appWindows.window(of: place) === harness.store.appWindows.window(of: project))

        // A row of the server's place shows it in the tab; one of this Mac's shows this Mac's again.
        project.showPlace(place)
        #expect(project.shownStore === place)
        #expect(harness.store.appWindows.windows.first?.selectedProject === project)
        place.showPlace(project)
        #expect(project.places.shown == nil)

        project.showPlace(place)
        harness.store.knownProjects.removePlace(on: result.hostId, fromProjectAt: project.project.root)
        #expect(project.places.stores.isEmpty)
        #expect(project.shownStore === project)
        await server.client.disconnect()
    }

    @Test func aServersPathIsShownUnderTheServersHomeNotThisMacs() async throws {
        let server = Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        let home = URL(filePath: "/home/dev", directoryHint: .isDirectory)
        harness.store.machines.noteReached(server.name, ServerReach(hostId: result.hostId, home: home))
        let place = try #require(project.places.stores.first)
        let inMacHome = URL.homeDirectory.appending(path: "projects/sundial", directoryHint: .isDirectory)

        #expect(harness.store.machines.shownPath(server.root, on: result.hostId) == "~/projects/sundial")
        #expect(harness.store.machines.shownPath(inMacHome, on: result.hostId) == PathKey.plain(inMacHome))
        #expect(harness.store.machines.shownPath(inMacHome, on: nil) == "~/projects/sundial")
        #expect(
            harness.store.machines.shownPath(server.root, on: HostID(rawValue: "gone")) == "/home/dev/projects/sundial"
        )
        #expect(place.shownPath(server.root) == "~/projects/sundial")
        #expect(project.shownPath(inMacHome) == "~/projects/sundial")
        await server.client.disconnect()
    }

    @Test func anAgentInAServersPlaceAsksAboutAPathUnderTheServersHomeNotThisMacs() async throws {
        let server = Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        let home = URL(filePath: "/home/dev", directoryHint: .isDirectory)
        harness.store.machines.noteReached(server.name, ServerReach(hostId: result.hostId, home: home))
        let place = try #require(project.places.stores.first)
        let pane = PaneModel(kind: .claude, directory: place.project.root)
        let tab = TabModel(workspacePath: place.project.root)
        tab.add(pane, beside: nil, axis: .sideBySide)
        place.tabs.append(tab)
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s1", agentID: pane.agentID))
        let inMacHome = URL.homeDirectory.appending(path: ".zshrc").path(percentEncoded: false)

        for (path, shown) in [("/home/dev/.zshrc", "~/.zshrc"), (inMacHome, inMacHome)] {
            harness.store.handle(
                ClaudeHookEvent(
                    name: .permissionRequest,
                    sessionID: "s1",
                    agentID: pane.agentID,
                    toolName: "Read",
                    toolInput: ClaudeHookEvent.ToolInput(filePath: path)
                )
            )
            #expect(pane.ask?.subject == shown)
            harness.store.handle(ClaudeHookEvent(name: .postToolUse, sessionID: "s1", agentID: pane.agentID))
        }
        await server.client.disconnect()
    }

    @Test func aServerThatStopsAnsweringKeepsItsListAndItsCacheListsItAfterARelaunch() async throws {
        let server = Server(workspaces: ["ring-buffer", "api-auth"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.workspaces.count == 2 })

        harness.store.machines.noteUnreached(server.name)
        // The place stays, as it last read it, and this Mac keeps that.
        #expect(project.places.stores.first === place)
        #expect(place.workspaces.map(\.folderName) == ["ring-buffer", "api-auth"])
        // A write from before the place was listed may come first.
        #expect(
            await eventually { await server.cache.saved[result.hostId]?.places.first?.workspaces.count == 2 }
        )
        let kept = try #require(await server.cache.saved[result.hostId])
        #expect(kept.places.map(\.root) == [server.root.path(percentEncoded: false)])
        #expect(kept.places.first?.workspaces.map(\.folderName) == ["ring-buffer", "api-auth"])
        #expect(kept.places.first?.branch == "main")

        // Another launch lists the place from the cache before the server answers.
        let relaunch = Harness(servers: server.parts)
        let reopened = await relaunch.open()
        _ = try await server.add(to: relaunch, project: reopened)
        relaunch.store.machines.caches[result.hostId] = kept
        relaunch.store.serverPlaces.syncPlaces(of: reopened)
        let cached = try #require(reopened.places.stores.first)
        #expect(cached.workspaces.map(\.folderName) == ["ring-buffer", "api-auth"])
        #expect(!cached.places.isLive)
        await server.client.disconnect()
    }

    @Test func aShellOfAServersPlaceRunsInASessionThereThatItsPaneShows() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })

        let tab = place.tabState.addTab(in: place.workspaces[0].path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        #expect(await eventually { pane.command != nil })
        #expect(pane.command?.command == "attach s-1")
        #expect(pane.serverSession?.id == TerminalSessionID(rawValue: "s-1"))
        #expect(server.terminals.opened.withLock { $0 } == [place.workspaces[0].path.path(percentEncoded: false)])

        // Closing the tab ends the session there and lets go of its attach.
        place.tabState.close(tab, answer: .stop)
        #expect(await eventually { server.terminals.closed.withLock { $0 } == [TerminalSessionID(rawValue: "s-1")] })
        #expect(await eventually { await server.attached.released == [pane.id] })

        // An agent there starts only as its server's host launches it (`agent.run`), never on this Mac in the server's
        // folder: this host launches none, so its start fails and nothing opens there.
        let agentTab = place.tabState.addTab(
            in: place.workspaces[0].path,
            kind: .defaultAgent,
            start: .new()
        )
        let agent = try #require(agentTab.orderedPanes.first)
        #expect(await eventually { agent.status == .error })
        #expect(agent.command == nil)
        #expect(server.terminals.opened.withLock { $0.count } == 1)
        await server.client.disconnect()
    }

    @Test func aPlaceOfAServerRemovedAndAddedAgainGoesOnThroughItsNewClient() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        server.keepsPreferences = true
        // Long enough that the change still waits when the server is removed.
        server.preferencesDelay = .seconds(3600)
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let tab = place.tabState.addTab(in: place.workspaces[0].path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        #expect(await eventually { pane.serverSession != nil })
        #expect(await eventually { place.places.listFollowing?.client === server.client })
        await harness.store.preferences.readPlacePreferences(of: place)
        var entry = harness.store.preferences.preferences(for: server.root)
        entry.favouriteBranches = ["release"]
        harness.store.preferences.remember(entry)

        // The server is removed, its link stopped for good, and added again with a link of its own.
        await harness.store.machines.remove(server.name)
        await server.client.disconnect()
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        let log = HostCallLog()
        try await client.connect(over: log.wrap(await server.host.connect()))
        var saved = SavedServer(name: server.name, address: "dev@dev-1")
        saved.hostId = result.hostId.rawValue
        harness.store.machines.add(saved, link: Link(client: client))
        server.answers(harness, result)

        // The server learns through the new client where the agents of the place's panes work, as the place moves.
        #expect(harness.store.serverAgents.serverPlacements[result.hostId]?.client === client)
        #expect(
            await eventually {
                log.sent.contains { call in
                    call.method == RPCMethod.agentPlace.name
                        && (try? call.params.decode(AgentPlacement.self))?.agentID == pane.agentID
                }
            }
        )
        // The same store of the place, with its tab, goes on through the new client: its pane's session shows
        // through it, a new shell opens there through it, and the change that waited reaches the server.
        #expect(project.places.stores.first === place)
        #expect(place.tabs.contains { $0 === tab })
        #expect(place.services.server?.client === client)
        #expect(pane.serverSession?.client === client)
        // Its list follows the server's word through the new client too.
        #expect(await eventually { place.places.listFollowing?.client === client })
        #expect(
            await eventually { await server.attached.moved.contains { $0.pane == pane.id && $0.client === client } }
        )
        let next = try #require(
            place.tabState.addTab(in: place.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        )
        #expect(await eventually { next.serverSession != nil })
        #expect(next.serverSession?.client === client)
        let onServer = HostProjectPreferences(client: client, delay: .zero)
        #expect(await eventually { await onServer.load()?.first?.favouriteBranches == ["release"] })
        await client.disconnect()
    }

    @Test func aPlaceOfAServerRemovedAndAddedAgainWatchesItsFoldersForItsProject() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty && !server.watches.projects.isEmpty })
        let before = server.watches.projects.count

        await harness.store.machines.remove(server.name)
        await server.client.disconnect()
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await server.host.connect())
        var saved = SavedServer(name: server.name, address: "dev@dev-1")
        saved.hostId = result.hostId.rawValue
        harness.store.machines.add(saved, link: Link(client: client))
        server.answers(harness, result)

        #expect(place.services.server?.client === client)
        #expect(await eventually { server.watches.projects.count > before })
        #expect(server.watches.projects.allSatisfy { $0.map(PathKey.normalized) == PathKey.normalized(server.root) })
        await client.disconnect()
    }

    @Test func aProgramTabOfAServersPlaceRunsItInASessionInItsMainCheckout() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.places.isLive })
        // This Mac's own place has none.
        #expect(project.tabState.openServerProgram(["tail", "-F", "log"]) == nil)

        // Logs of Settings › Machines: the host's log in a tab of its own, the active one.
        let tab = try #require(place.tabState.openServerProgram(["tail", "-F", "log"]))
        let pane = try #require(tab.orderedPanes.first)
        #expect(await eventually { pane.command != nil })
        #expect(place.activeTabID == tab.id)
        #expect(server.terminals.programs.withLock { $0 } == [["tail", "-F", "log"]])
        #expect(server.terminals.opened.withLock { $0 } == [place.main.path.path(percentEncoded: false)])
        await server.client.disconnect()
    }

    @Test func aServersAgentGoesOnAcrossARelaunchWhileItsShellsEndAtQuit() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let path = place.workspaces[0].path
        let shell = try #require(place.tabState.addTab(in: path, kind: .shell, start: nil).orderedPanes.first)
        #expect(await eventually { shell.serverSession != nil })
        // An agent the server launched in its session `s-2`, as its start would have left the pane.
        let agent = try #require(place.tabState.addTab(in: path, kind: .defaultAgent, start: nil).orderedPanes.first)
        _ = try await server.client.call(
            .terminalOpen,
            TerminalOpenParams(cwd: nil, command: ["claude"], environment: [:], size: TerminalSize(cols: 80, rows: 24))
        )
        agent.sessionID = "a1b2"
        agent.hasTranscript = true
        agent.serverSession = ServerSession(id: TerminalSessionID(rawValue: "s-2"), client: server.client)

        let saved = try #require(project.layout().places?.first)
        #expect(saved.hostId == result.hostId.rawValue)
        let states = saved.workspaces.flatMap(\.tabs).flatMap(\.content.panes)
        #expect(states.map(\.serverSession) == [nil, "s-2"])
        #expect(states.last?.agentID == agent.agentID)

        // Quitting ends the shell there; the agent goes on.
        await harness.store.serverAgents.endServerShells()
        #expect(server.terminals.closed.withLock { $0 } == [TerminalSessionID(rawValue: "s-1")])

        // The next launch opens the place's tabs once the server answers: the agent's pane shows its session again,
        // under the id its hooks report with, and the shell starts anew.
        let relaunch = Harness(servers: server.parts)
        let reopened = await relaunch.open()
        reopened.places.pendingLayouts = [saved]
        let again = try await server.add(to: relaunch, project: reopened)
        server.answers(relaunch, again)
        let restored = try #require(reopened.places.stores.first)
        #expect(await eventually { restored.tabs.count == 2 })
        let panes = restored.tabs.flatMap(\.orderedPanes)
        let resumed = try #require(panes.first { $0.kind.isAgent })
        #expect(resumed.agentID == agent.agentID)
        #expect(await eventually { resumed.command?.command == "attach s-2" })
        #expect(resumed.sessionID == "a1b2")
        let newShell = try #require(panes.first { !$0.kind.isAgent })
        #expect(await eventually { newShell.command?.command == "attach s-3" })
        await server.client.disconnect()
    }

    @Test func aPlacesTabsOfCommitsFilesComeBackOnTheNextLaunchAGoneCommitsSayingSo() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let first = CommitFileTab(hash: "a41c9e2f00", path: "daemon/session.py", subject: "Ring buffer")
        let merge = CommitFileTab(hash: "9b4f310e00", path: "README.md", parent: "77aa", subject: "Merge")
        place.tabState.openCommitFile(first, keeps: true)
        place.tabState.openCommitFile(merge, keeps: true)

        // The place has no terminal tabs: its diff tabs alone keep its layout.
        let saved = try #require(project.layout().places?.first)
        #expect(saved.workspaces.isEmpty)
        #expect(saved.diffs?.map(\.content) == [.commit(first.layout), .commit(merge.layout)])
        #expect(saved.selectedDiff == 1)

        let relaunch = Harness(servers: server.parts)
        let reopened = await relaunch.open()
        reopened.places.pendingLayouts = [saved]
        let again = try await server.add(to: relaunch, project: reopened)
        server.answers(relaunch, again)
        let restored = try #require(reopened.places.stores.first)
        #expect(await eventually { restored.openTabs.count == 2 })
        #expect(restored.openTabs.compactMap(\.commitFile) == [first, merge])
        #expect(restored.activeTab?.commitFile == merge)
        // The server's repository has no such commit.
        let diff = CommitFileDiff(merge, project: restored)
        diff.load()
        #expect(await eventually { diff.phase == .missing })
        await server.client.disconnect()
    }

    @Test func theHostsLogInAWindowOfItsOwnRunsInASessionThereUntilClosed() async throws {
        let server = Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        let logs = harness.store.serverPlaces.hostLogs
        // Not answering: no log to follow.
        #expect(logs.open(on: server.name) == nil)
        server.answers(harness, result)

        let pane = try #require(logs.open(on: server.name))
        #expect(logs.open(on: server.name) === pane)
        #expect(await eventually { pane.command != nil })
        let home = try #require(harness.store.machines.reached[server.name]?.home.path(percentEncoded: false))
        let zone = TimeZone.current
        let program = [
            "\(home).drakkar-host/bin/test/drakkar-host", "log", "--follow",
            "--time-zone", zone.identifier, "--utc-offset", String(zone.secondsFromGMT()),
        ]
        #expect(server.terminals.programs.withLock { $0 } == [program])
        #expect(pane.directory.path(percentEncoded: false) == home)
        #expect(HostLogPanes.title(of: server.name) == "Drakkar log · dev-1")

        logs.close(server.name)
        #expect(logs.pane(of: server.name) == nil)
        #expect(await eventually { server.terminals.closed.withLock { $0 } == [TerminalSessionID(rawValue: "s-1")] })
        await server.client.disconnect()
    }

    @Test func aShellOfOpenTerminalOnAServerRunsTheLoginShellInItsHome() async throws {
        let server = Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        let shells = harness.store.serverPlaces.hostShells
        #expect(shells.open(on: server.name) == nil)
        server.answers(harness, result)

        let pane = try #require(shells.open(on: server.name))
        #expect(await eventually { pane.command != nil })
        #expect(server.terminals.programs.withLock { $0 } == [nil])
        #expect(!pane.directory.path(percentEncoded: false).contains(".drakkar-host"))
        #expect(shells.title(on: server.name) == "shell · dev-1")
        #expect(shells.shownFolder == "~")
        // The log's panes are apart: Logs of the same server opens its own.
        #expect(harness.store.serverPlaces.hostLogs.pane(of: server.name) == nil)

        shells.close(server.name)
        #expect(await eventually { server.terminals.closed.withLock { $0 } == [TerminalSessionID(rawValue: "s-1")] })
        await server.client.disconnect()
    }

    @Test func anAgentWhoseSessionEndedWithItsServerIsLostNotExited() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let path = place.workspaces[0].path
        let restart = Date(timeIntervalSince1970: 1_800_000_000)
        let lost = try #require(place.tabState.addTab(in: path, kind: .defaultAgent, start: nil).orderedPanes.first)
        let ended = try #require(place.tabState.addTab(in: path, kind: .defaultAgent, start: nil).orderedPanes.first)
        for pane in [lost, ended] {
            pane.command = PaneCommand(command: "attach s-9", directory: URL(filePath: "/"))
        }
        await server.attached.endWithMachine(lost.id, at: restart)

        place.panePrograms.paneExited(lost, code: 1)
        place.panePrograms.paneExited(ended, code: 0)
        #expect(await eventually { lost.exit != nil && ended.exit != nil })
        #expect(lost.launch.endedWithMachine == restart)
        #expect(ended.launch.endedWithMachine == nil)
        // A new start forgets it.
        lost.prepareForStart()
        #expect(lost.launch.endedWithMachine == nil)
        await server.client.disconnect()
    }

    @Test func theSavedTabsOfAServerThatDoesNotAnswerShowAndStartOnceItDoes() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let shell = try #require(
            place.tabState.addTab(in: place.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        )
        #expect(await eventually { shell.serverSession != nil })
        var saved = try #require(project.layout().places?.first)
        let late = server.root.appending(path: ".worktrees/late", directoryHint: .isDirectory)
        let folders = [late, place.workspaces[0].path]
        saved.awaitedAgents = folders.map {
            AwaitedAgentRecord(workspace: $0, agent: .claude, model: nil, prompt: "Fix it", title: "fix")
        }
        harness.store.machines.noteUnreached(server.name)
        // A write from before the place was listed may come first.
        #expect(
            await eventually { await server.cache.saved[result.hostId]?.places.first?.workspaces.count == 1 }
        )
        let kept = try #require(await server.cache.saved[result.hostId])

        // The next launch: the server does not answer, its place lists from the cache with its saved tab, not started.
        let relaunch = Harness(servers: server.parts)
        let reopened = await relaunch.open()
        reopened.places.pendingLayouts = [saved]
        _ = try await server.add(to: relaunch, project: reopened)
        relaunch.store.machines.caches[result.hostId] = kept
        relaunch.store.serverPlaces.syncPlaces(of: reopened)
        let cached = try #require(reopened.places.stores.first)
        #expect(!cached.places.isLive)
        let waiting = try #require(cached.tabs.first?.orderedPanes.first)
        #expect(reopened.strip.tabs.map(\.tab).count == 1)
        #expect(waiting.launch.waiting != nil)
        #expect(waiting.command == nil)
        await cached.creations.holdingRestored?.value
        #expect(cached.setups.status(at: folders[1]) == nil)
        // Quit now: the tab is saved as it was.
        #expect(reopened.layout().places?.first?.workspaces == saved.workspaces)
        #expect(reopened.layout().places?.first?.awaitedAgents == saved.awaitedAgents)
        let opened = server.terminals.opened.withLock { $0.count }

        // It answers: the pane starts in a session there.
        server.git.repository.withLock { $0.workspaces.append("late") }
        server.answers(relaunch, result)
        #expect(await eventually { waiting.command != nil })
        #expect(waiting.launch.waiting == nil)
        #expect(await eventually { folders.allSatisfy { cached.setups.status(at: $0) != nil } })
        #expect(cached.creations.agentTasks.count == folders.count)
        let (savedShell, shellInPlaceOfTheHeldAgent) = (1, 1)
        #expect(
            await eventually {
                server.terminals.opened.withLock { $0.count } == opened + savedShell + shellInPlaceOfTheHeldAgent
            }
        )
        await server.client.disconnect()
    }
}

/// Terminals of a server: the opens are the sessions `s-1`, `s-2`… in turn.
final class SessionTerminals: HostTerminals, Sendable {
    /// The folders the opens asked for.
    let opened = Mutex<[String]>([])
    /// The programs the opens asked for, `nil` for the login shell.
    let programs = Mutex<[[String]?]>([])
    let closed = Mutex<[TerminalSessionID]>([])
    /// Why the next opens fail.
    let refusal = Mutex<HostError?>(nil)

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        if let refusal = refusal.withLock({ $0 }) { throw refusal }
        programs.withLock { $0.append(params.command) }
        let count = opened.withLock { opened in
            opened.append(params.cwd ?? "")
            return opened.count
        }
        return .session(TerminalSessionID(rawValue: "s-\(count)"))
    }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        throw .notFound
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {}

    func close(_ session: TerminalSessionID) async throws(HostError) {
        let wasOpen = closed.withLock { closed in
            guard !closed.contains(session) else { return false }
            closed.append(session)
            return true
        }
        guard wasOpen else { throw .notFound }
    }

    func list() async -> [TerminalSessionInfo] {
        let count = opened.withLock { $0.count }
        let gone = closed.withLock { Set($0) }
        return (0..<count).map { TerminalSessionID(rawValue: "s-\($0 + 1)") }.filter { !gone.contains($0) }
            .map { TerminalSessionInfo(sessionId: $0, startedAt: Timestamp(rawValue: 0)) }
    }

    func signal(_ params: TerminalSignalParams) async throws(HostError) {}

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        throw .notFound
    }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        throw .notFound
    }
}

/// Attaches panes to sessions by naming the session, and remembers the panes let go.
actor AttachedPanes: ServerTerminals {
    private(set) var released: [UUID] = []
    /// The panes given another client of their server, with it.
    private(set) var moved: [(pane: UUID, client: HostClient)] = []
    /// The panes whose sessions ended with their server, and when it restarted.
    private var lostPanes: [UUID: Date] = [:]

    func endWithMachine(_ pane: UUID, at date: Date) {
        lostPanes[pane] = date
    }

    func endedWithMachine(pane: UUID) -> Date? {
        lostPanes[pane]
    }

    func attach(pane: UUID, to session: TerminalSessionID, on client: HostClient, size: TerminalSize) -> PaneCommand? {
        PaneCommand(command: "attach \(session.rawValue)", directory: URL(filePath: "/"))
    }

    func release(pane: UUID) {
        released.append(pane)
    }

    func move(pane: UUID, to client: HostClient) {
        moved.append((pane, client))
    }
}

/// What this Mac keeps of its servers, in memory.
actor MemoryCache: MachineCacheStoring {
    private(set) var saved: [HostID: MachineCache] = [:]

    func load(_ host: HostID) -> MachineCache? { saved[host] }

    func save(_ cache: MachineCache, for host: HostID) {
        saved[host] = cache
    }

    func forget(_ host: HostID) {
        saved[host] = nil
    }
}

/// The projects the watches of a server's places were for, `nil` for a watch made for none, as its host refuses.
nonisolated final class WatchedProjects: Sendable {
    private let list = Mutex<[URL?]>([])

    var projects: [URL?] { list.withLock { $0 } }

    func add(_ project: URL?) {
        list.withLock { $0.append(project) }
    }
}

/// Watches that tell nothing, each kept with the project it was for.
nonisolated struct ProjectWatcher: FolderWatcher {
    let watches: WatchedProjects
    var project: URL?

    func serving(project root: URL) -> ProjectWatcher {
        ProjectWatcher(watches: watches, project: root)
    }

    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        watches.add(project)
        return AsyncStream { _ in }
    }
}

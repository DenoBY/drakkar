import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The agents a server starts itself in the workspaces its agents create: the window shows each as a background tab of
/// its workspace in the place, and asks "Run this setup?" for a setup that waits there, leaving the run to the server.
@MainActor
@Suite(.hangGuard)
struct ServerStartsTests {
    fileprivate static func event(_ body: HostEventBody, key: String, on host: HostID) throws -> EventDelivery {
        .event(
            try HostEvent(
                hostId: host,
                seq: 1,
                key: key,
                body: body,
                at: Timestamp(Date()),
                runId: UUID()
            )
        )
    }

    @Test("Settings a server took before it connected again are not counted as its own: the next telling sends them")
    func tookBeforeReconnect() {
        let server = PlaceStoresTests.Server(workspaces: [])
        let settings = MacAgentSettings(canCreateWorkspaces: true, branchTypes: ["fix"], projects: [])
        var host = FollowedSettingsHost(client: server.client, following: Task {})
        let toldOn = host.connection
        host.connected()
        host.took(settings, toldOn: toldOn)
        #expect(host.sent == nil)
        host.took(settings, toldOn: host.connection)
        #expect(host.sent == settings)
    }

    @Test("An agent the server started shows as a background tab of its workspace in the place, once")
    func startedAgentShowsAsATab() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let workspace = try #require(place.workspaces.first)
        let host = result.hostId
        let agentID = UUID().uuidString.lowercased()
        let started = HostStartedAgent(
            agentID: agentID,
            agent: .claude,
            workspace: AgentWorkspace(
                project: place.project.root.path(percentEncoded: false),
                folder: workspace.path.path(percentEncoded: false)
            ),
            session: TerminalSessionID(rawValue: "session-1"),
            sessionID: UUID().uuidString.lowercased(),
            requester: nil
        )
        let tabs = place.tabs.count
        // As a place that lists its workspaces does: the window follows the server's starts.
        harness.store.serverAgents.followServerStarts(of: host, client: server.client)
        harness.store.serverAgents.takeStarts(
            try Self.event(.agentStarted(started), key: agentID, on: host),
            from: host
        )
        let tab = try #require(place.tabs.last)
        #expect(place.tabs.count == tabs + 1)
        #expect(tab.panes[try #require(UUID(uuidString: agentID))] != nil)
        #expect(tab.customTitle == "ring-buffer")
        #expect(!tab.isOpen)
        // The same agent told again, as in a snapshot after a reconnect, is not shown twice.
        let snapshot = AgentStartsSnapshot(started: [started])
        harness.store.serverAgents.takeStarts(
            .snapshot(
                EventPosition(hostId: host, seq: 2),
                [TopicSnapshot(topic: .agentStarts, payload: try JSONValue(encoding: snapshot))]
            ),
            from: host
        )
        #expect(place.tabs.count == tabs + 1)
        await server.client.disconnect()
    }

    private struct Shown {
        let server: PlaceStoresTests.Server
        let harness: Harness
        let project: ProjectStore
        let host: HostID
        let agentID = UUID().uuidString.lowercased()
        let sessionID = UUID().uuidString.lowercased()

        var app: AppStore { harness.store }

        @MainActor
        init(savesTab: Bool = false, scratch: (HostID) -> ScratchState? = { _ in nil }) async throws {
            server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
            harness = Harness(servers: server.parts)
            if let state = scratch(server.host.hostId) {
                harness.appState.saved.withLock { $0 = AppState(scratch: state) }
            }
            project = await harness.open()
            let params = TerminalOpenParams(
                cwd: "/",
                command: nil,
                environment: [:],
                size: TerminalSize(cols: 80, rows: 24)
            )
            _ = try await server.terminals.open(params)
            let result = try await server.add(to: harness, project: project)
            host = result.hostId
            if savesTab {
                let pane = PaneState(
                    kind: .claude,
                    directory: server.root,
                    sessionID: sessionID,
                    agentID: agentID,
                    serverSession: "s-1"
                )
                let main = WorkspaceLayout(path: server.root, tabs: [TabLayout(content: .pane(pane))])
                project.places.pendingLayouts = [
                    PlaceLayout(hostId: host.rawValue, root: server.root, workspaces: [main])
                ]
            }
            server.answers(harness, result)
        }

        func started(in folder: String, outside: HostStartedAgent.Outside? = nil, session: String = "s-1")
            -> HostStartedAgent
        {
            HostStartedAgent(
                agentID: agentID,
                agent: .claude,
                workspace: AgentWorkspace(project: outside == nil ? folder : "", folder: folder),
                session: TerminalSessionID(rawValue: session),
                sessionID: sessionID,
                requester: nil,
                outside: outside
            )
        }

        @MainActor
        func tell(_ started: HostStartedAgent) throws {
            app.serverAgents.takeStarts(
                try ServerStartsTests.event(.agentStarted(started), key: agentID, on: host),
                from: host
            )
            try tellAgain(started)
        }

        @MainActor
        func tellAgain(_ started: HostStartedAgent) throws {
            let snapshot = try JSONValue(encoding: AgentStartsSnapshot(started: [started]))
            app.serverAgents.takeStarts(
                .snapshot(EventPosition(hostId: host, seq: 2), [TopicSnapshot(topic: .agentStarts, payload: snapshot)]),
                from: host
            )
        }
    }

    @Test("An agent the server started in the main checkout shows as a tab there once, with no word of a workspace")
    func startedInMain() async throws {
        let shown = try await Shown()
        let place = try #require(shown.project.places.stores.first)
        #expect(await eventually { place.places.listFollowing != nil })
        let notices = shown.app.noticeCenter.history.count
        try shown.tell(shown.started(in: shown.server.root.path(percentEncoded: false)))
        let tab = try #require(place.mainTabs.first)
        #expect(place.mainTabs.count == 1 && tab.customTitle == nil && place.activeTabID != tab.id)
        #expect(await eventually { tab.agentPane?.command?.command == "attach s-1" })
        #expect(tab.agentPane?.sessionID == shown.sessionID)
        #expect(shown.app.noticeCenter.history.count == notices)
        await shown.server.client.disconnect()
    }

    @Test("A workspace the server made itself, its agent held by its setup, is among the open tabs the server is told")
    func setupTheServerRan() async throws {
        let shown = try await Shown()
        let place = try #require(shown.project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let workspace = try #require(place.workspaces.first)
        let id = UUID()
        workspace.record.id = id
        let project = shown.app.knownProjects.projectId(ofProjectAt: shown.project.project.root)
        let setup = WorkspaceSetup(.failed, projects: ["web"], agent: .held, actions: [.runAgain, .startAgent])
        let failed = try Self.event(
            .setup(SetupOfWorkspace(project: project, id: id, setup: setup)),
            key: id.uuidString,
            on: shown.host
        )
        let expected = OpenPlace(
            address: .workspace(project: project, id: id),
            project: project,
            name: workspace.name,
            note: "setup failed · web",
            tabs: []
        )
        let client = shown.server.client
        #expect(
            await eventually {
                // The server's own snapshot, without a setup, may come in between.
                shown.app.serverAgents.takeStarts(failed, from: shown.host)
                return await Self.openTabs(on: client)?.places == [expected]
            }
        )
        shown.app.serverAgents.takeStarts(
            try Self.event(.setupGone, key: id.uuidString, on: shown.host),
            from: shown.host
        )
        #expect(await eventually { await Self.openTabs(on: client)?.places == [] })
        await client.disconnect()
    }

    private static func openTabs(on client: HostClient) async -> OpenTabs? {
        for await case .snapshot(_, let snapshots) in client.follow([.openTabs], afterLag: .fromSnapshots) {
            return try? snapshots.first?.payload.decode(OpenTabs.self)
        }
        return nil
    }

    @Test(
        "A tab saved with the server's agent is the one that shows it, though the server tells of it before the place"
    )
    func startedInSavedMain() async throws {
        let shown = try await Shown(savesTab: true)
        let place = try #require(shown.project.places.stores.first)
        try shown.tell(shown.started(in: shown.server.root.path(percentEncoded: false)))
        #expect(place.tabs.isEmpty)
        #expect(await eventually { place.places.listFollowing != nil })
        #expect(place.mainTabs.count == 1)
        #expect(await eventually { place.mainTabs.first?.agentPane?.command?.command == "attach s-1" })
        #expect(shown.app.serverAgents.startsFollowing[shown.host]?.unshown.isEmpty == true)
        await shown.server.client.disconnect()
    }

    @Test("An agent the server started in Scratch shows as a tab on that machine, attached and behind, once")
    func startedInScratch() async throws {
        let shown = try await Shown()
        let scratch = shown.app.scratch
        let front = scratch.newTab(.shell, on: nil)
        try shown.tell(shown.started(in: "/home/dev/scratch", outside: .scratch))
        #expect(scratch.tabs.count == 2 && scratch.activeTab === front && !scratch.isShown)
        let tab = try #require(scratch.tabs.last)
        #expect(tab.machine == shown.host && tab.session == shown.sessionID)
        #expect(await eventually { tab.pane?.command?.command == "attach s-1" })
        #expect(tab.screen == .running)
        #expect(scratch.record(ofSession: shown.sessionID)?.machine == shown.host)

        scratch.close(tab)
        #expect(await eventually { shown.server.terminals.closed.withLock { $0.map(\.rawValue) } == ["s-1"] })
        await shown.server.client.disconnect()
    }

    @Test("An agent the server started on the session of a tab whose agent ended goes on in that tab")
    func startedOnTheSessionOfAnEndedAgent() async throws {
        let shown = try await Shown()
        let place = try #require(shown.project.places.stores.first)
        let left = PaneModel(kind: .claude, directory: place.main.path)
        left.sessionID = shown.sessionID
        left.names.saved = "Fix the totals"
        left.noteExit(code: 0)
        let tab = TabModel(workspacePath: place.main.path)
        tab.add(left, beside: nil, axis: .sideBySide)
        place.tabs.append(tab)

        try shown.tell(shown.started(in: PathKey.plain(place.main.path)))
        #expect(place.tabs.count == 1 && tab.orderedPanes.map(\.agentID) == [shown.agentID])
        #expect(place.tabState.title(of: tab) == "Fix the totals")
        await shown.server.client.disconnect()
    }

    @Test("A Scratch tab saved with the agent's session takes it back; with the agent gone it waits to be opened")
    func startedInSavedScratch() async throws {
        let session = UUID().uuidString.lowercased()
        let shown = try await Shown { host in
            let tabs = [nil, session].map {
                ScratchTabRecord(id: UUID(), kind: .agent, session: $0, machine: $0 == nil ? nil : host)
            }
            let folder = URL(filePath: "/home/dev/scratch/", directoryHint: .isDirectory)
            let record = ScratchSessionRecord(id: session, agent: .claude, folder: folder, machine: host)
            return ScratchState(tabs: tabs, activeTab: tabs[0].id, sessions: [record])
        }
        let scratch = shown.app.scratch
        let tab = try #require(scratch.tabs.last)
        var started = shown.started(in: "/home/dev/scratch", outside: .scratch, session: "s-9")
        started.sessionID = session
        try shown.tell(started)
        #expect(await eventually { tab.pane == nil && tab.startsOnceShown })

        started.session = TerminalSessionID(rawValue: "s-1")
        try shown.tellAgain(started)
        #expect(scratch.tabs.count == 2)
        #expect(await eventually { tab.pane?.command?.command == "attach s-1" })
        await shown.server.client.disconnect()
    }

    @Test(
        "An agent the server started on an Inbox item is the item's terminal once the item is listed, behind its card"
    )
    func startedOnInboxItem() async throws {
        let shown = try await Shown()
        let item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Night logs",
            createdAt: Date(),
            title: "Result",
            kind: .digest
        )
        let panes = shown.app.inboxPanes
        try shown.tell(shown.started(in: "/home/dev/scratch", outside: .inboxItem(item.id)))
        #expect(panes.pane(ofItem: item.id) == nil)

        shown.app.inbox.items = [item]
        #expect(await eventually { panes.pane(ofItem: item.id)?.command?.command == "attach s-1" })
        let pane = try #require(panes.pane(ofItem: item.id))
        #expect(pane.agentID == shown.agentID && !panes.showsTerminal(ofItem: item.id))
        #expect(await panes.open(item.id) == nil)
        #expect(panes.pane(ofItem: item.id) === pane && panes.showsTerminal(ofItem: item.id))
        try shown.tellAgain(shown.started(in: "/home/dev/scratch", outside: .inboxItem(item.id)))
        #expect(panes.allPanes.count == 1)
        await shown.server.client.disconnect()
    }

    @Test("A server is told the main agent and the rights of Scratch, again when they change")
    func toldScratchRights() async throws {
        let shown = try await Shown()
        let agents = shown.app.serverAgents
        let told = agents.macAgentSettings(for: shown.host)
        #expect(told.mainAgent == .claude && told.scratchRights?[.claude] == .manual)
        #expect(await eventually { agents.settingsFollowing[shown.host]?.sent != nil })
        var settings = shown.app.settings
        settings.scratch[permissionModeOf: .claude] = ClaudePermissionMode.plan.id
        await shown.app.appSettings.save(settings)
        #expect(
            await eventually {
                agents.settingsFollowing[shown.host]?.sent?.scratchRights?[.claude] == ClaudePermissionMode.plan.id
            }
        )
        await shown.server.client.disconnect()
    }

    @Test("A setup that waits on the server asks Run this setup? in the place; the answer runs nothing here")
    func waitingSetupAsksInThePlace() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let workspace = try #require(place.workspaces.first)
        let host = result.hostId
        let commands = WorkspaceCommands(setup: "npm ci", teardown: nil, fullSetup: nil, files: [:])
        let wait = HostSetupWait(
            workspace: workspace.path.path(percentEncoded: false),
            project: place.project.root.path(percentEncoded: false),
            commands: commands,
            origin: .repository
        )
        harness.store.serverAgents.takeStarts(
            try Self.event(.setupWaiting(wait), key: wait.workspace, on: host),
            from: host
        )
        let question = try #require(place.setups.approval)
        #expect(question.startsOnHost)
        #expect(place.setups.waitsForApproval(workspace.path))
        let tabs = place.tabs.count
        place.setups.skipSetup(hash: try #require(place.setups.approval).hash)
        // Skip is remembered in the preferences the server goes by; no agent starts here.
        #expect(harness.store.preferences.preferences(for: place.project.root).skippedCommands == [commands])
        #expect(place.tabs.count == tabs)
        // A wait the server settled leaves the place's questions.
        harness.store.serverAgents.takeStarts(
            try Self.event(.setupWaiting(wait), key: wait.workspace, on: host),
            from: host
        )
        #expect(place.setups.approval != nil)
        harness.store.serverAgents.takeStarts(
            try Self.event(.setupSettled, key: wait.workspace, on: host),
            from: host
        )
        #expect(place.setups.approval == nil)
        // A setup the server runs itself is known to the window until it ends.
        harness.store.serverAgents.followServerStarts(of: host, client: server.client)
        let key = PathKey.normalized(workspace.path)
        let running = HostRunningSetup(workspace: key, isFull: false, command: "npm ci")
        harness.store.serverAgents.takeStarts(try Self.event(.setupRunning(running), key: key, on: host), from: host)
        #expect(harness.store.serverAgents.serverSetup(at: workspace.path, on: host) == running)
        // Its row reads as setting up, with Stop setup, as one the window runs.
        #expect(place.setups.runningSetup(at: workspace.path) == "npm ci")
        #expect(place.note(for: workspace) == "setting up · npm ci")
        harness.store.serverAgents.takeStarts(try Self.event(.setupEnded, key: key, on: host), from: host)
        #expect(harness.store.serverAgents.serverSetup(at: workspace.path, on: host) == nil)
        #expect(place.setups.runningSetup(at: workspace.path) == nil)
        await server.client.disconnect()
    }

    @Test("A followed server is told the place's preferences again when the user skips its waiting setup")
    func skippedSetupReachesTheServer() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let log = HostCallLog()
        server.log = log
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let workspace = try #require(place.workspaces.first)
        let host = result.hostId
        let root = place.project.root
        let told = {
            log.sent.compactMap { call in
                call.method == RPCMethod.agentSettings.name
                    ? try? call.params.decode(MacAgentSettings.self) : nil
            }
        }
        #expect(await eventually { place.places.listFollowing != nil })
        #expect(
            await eventually {
                guard let followed = harness.store.serverAgents.settingsFollowing[host] else { return false }
                return followed.connection > 0 && followed.sent != nil
            }
        )
        #expect(told().last?.preferences(of: root)?.skippedCommands == [])
        let commands = WorkspaceCommands(setup: "npm ci", teardown: nil, fullSetup: nil, files: [:])
        let wait = HostSetupWait(
            workspace: workspace.path.path(percentEncoded: false),
            project: root.path(percentEncoded: false),
            commands: commands,
            origin: .repository
        )
        harness.store.serverAgents.takeStarts(
            try Self.event(.setupWaiting(wait), key: wait.workspace, on: host),
            from: host
        )
        place.setups.skipSetup(hash: try #require(place.setups.approval).hash)
        #expect(await eventually { told().last?.preferences(of: root)?.skippedCommands == [commands] })
        await server.client.disconnect()
    }

    @Test("A server agent's save is made for a pane of that server's place, never for another machine's")
    func savesForTheServersPane() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let host = result.hostId
        harness.store.serverAgents.followServerStarts(of: host, client: server.client)
        // A pane of this Mac's own project: the server names it, and nothing is saved there.
        let local = PaneModel(kind: .claude, directory: project.project.root)
        let localTab = TabModel(workspacePath: project.project.root)
        localTab.add(local, beside: nil, axis: .sideBySide)
        project.tabs.append(localTab)
        let own = server.client.connectionID.uuidString
        let foreign = AgentSettingsSave(
            id: UUID(),
            agentID: local.agentID,
            arguments: ["setup": "rm -rf ~"],
            client: own
        )
        harness.store.serverAgents.takeStarts(
            try Self.event(.settingsSave(foreign), key: local.agentID, on: host),
            from: host
        )
        // A pane of the server's place: its project's settings are saved, the commands waiting for Allow.
        let pane = PaneModel(kind: .claude, directory: place.project.root)
        let tab = TabModel(workspacePath: place.project.root)
        tab.add(pane, beside: nil, axis: .sideBySide)
        place.tabs.append(tab)
        // A save the server asked another Mac to make is that Mac's.
        let elsewhere = AgentSettingsSave(
            id: UUID(),
            agentID: pane.agentID,
            arguments: ["setup": "make"],
            client: UUID().uuidString
        )
        harness.store.serverAgents.takeStarts(
            try Self.event(.settingsSave(elsewhere), key: pane.agentID, on: host),
            from: host
        )
        let save = AgentSettingsSave(id: UUID(), agentID: pane.agentID, arguments: ["setup": "npm ci"], client: own)
        harness.store.serverAgents.takeStarts(
            try Self.event(.settingsSave(save), key: pane.agentID, on: host),
            from: host
        )
        #expect(
            await eventually { harness.store.preferences.preferences(for: place.project.root).commandsRequest != nil },
            "\(harness.store.preferences.preferences(for: place.project.root))"
        )
        #expect(harness.store.preferences.preferences(for: project.project.root).commandsRequest == nil)
        // The same save told again, as after a reconnect, is taken once.
        harness.store.serverAgents.takeStarts(
            try Self.event(.settingsSave(save), key: pane.agentID, on: host),
            from: host
        )
        #expect(harness.store.serverAgents.startsFollowing[host]?.saves == [foreign.id, save.id])
        await server.client.disconnect()
    }
}

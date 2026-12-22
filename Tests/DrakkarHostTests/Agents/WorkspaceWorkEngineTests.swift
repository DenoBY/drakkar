import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// What holds an agent of this Mac's engine, as the engine counts it from its own creations, its panes and the hooks.
extension HostSuites.HostConformanceTests {
    /// A project laid out on an in-process host, with the agent `creator` launched on its main checkout and at work.
    private struct Family {
        let host: InProcessHost
        let client: HostClient
        let fixture: GitFixture
        let maker: HostWorkspaceMaker
        let layout: WorktreeLayout

        var project: String { fixture.repository.path(percentEncoded: false) }

        /// Places `agentID` in `folder`; launched, as a client starts the agent of an agent pane, on `session`.
        func place(_ agentID: String, in folder: String, launchedOn session: String?) async throws {
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(agentID: agentID, workspace: AgentWorkspace(project: project, folder: folder))
            )
            guard let session else { return }
            _ = try await client.call(
                .agentTurn,
                AgentTurnParams(agentID: agentID, fact: .launched(withPrompt: false, session: session))
            )
        }

        /// Posts a hook of `agent` on `session` and waits until the engine took it and what it queued after it.
        func hook(_ name: String, agent: String, session: String, _ extra: String = "") async {
            _ = await host.engine.receiveHook(TestHooks.request(name, agent: agent, session: session, extra))
            await host.engine.waitForQueued()
        }

        func status(of agentID: String) async -> AgentStatus? {
            await host.engine.turn(ofAgent: agentID)?.displayStatus
        }

        func reportWait(of agentID: String) async -> Task<WorkspaceReportsAnswer?, Never> {
            let longerThanABusyMachineTakes = Duration.seconds(600)
            await host.engine.setReportWakeGrace(longerThanABusyMachineTakes)
            let wait = Task { await host.engine.waitForReports(ofAgent: agentID) }
            #expect(await eventually { await host.engine.turn(ofAgent: agentID)?.hold.waitOpen == true })
            return wait
        }

        /// Makes a workspace `creator` asked for, all the way; `name` is its folder's, `nil` for the next free one.
        func child(named name: String? = nil) async throws -> URL {
            var options = options()
            options.name = name
            let made = try await maker.create(
                options,
                in: fixture.repository,
                layout: layout,
                preferences: ProjectPreferences(root: fixture.repository),
                events: { _ in }
            )
            return made.workspace.path
        }

        func options() -> WorkspaceOptions {
            WorkspaceOptions(
                base: "main",
                task: "Add it",
                createdBy: .agent,
                paneID: "creator",
                sessionID: HostSuites.HostConformanceTests.firstSession
            )
        }
    }

    private func family() async throws -> Family {
        let host = InProcessHost()
        let client = client(of: host)
        try await client.connect(over: await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let family = Family(host: host, client: client, fixture: fixture, maker: maker, layout: layout)
        try await family.place("creator", in: family.project, launchedOn: Self.firstSession)
        await family.hook("UserPromptSubmit", agent: "creator", session: Self.firstSession, #","prompt":"Split it""#)
        return family
    }

    @Test func workspaceBeingMadeHoldsItsAgentBeforeItsListHasIt() async throws {
        let family = try await family()
        let (added, tell) = AsyncStream.makeStream(of: Void.self)
        let creation = Task {
            try await family.maker.create(
                family.options(),
                in: family.fixture.repository,
                layout: family.layout,
                preferences: ProjectPreferences(root: family.fixture.repository),
                events: { event in
                    if case .added = event { tell.yield() }
                }
            )
        }
        var events = added.makeAsyncIterator()
        await events.next()
        // The agent's tool call answers once the workspace is added: its end of turn may come at once, before the
        // engine reads the project's list again.
        await family.hook(
            "Stop",
            agent: "creator",
            session: Self.firstSession,
            #","last_assistant_message":"Made it.""#
        )
        #expect(await family.status(of: "creator") == .waiting(agents: 0, workspaces: 1))
        _ = try await creation.value
        await family.client.disconnect()
    }

    @Test func workspaceMadeWaitsForItsAgentsStartBeforeItReports() async throws {
        let family = try await family()
        let workspace = try await family.child().path(percentEncoded: false)
        // Made at once, its agent not started yet: no client told its setup, it is still made ready.
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        #expect(await family.status(of: "creator") == .waiting(agents: 0, workspaces: 1))
        #expect(await family.host.engine.isolated { $0.childWork.kept.reports.isEmpty })
        // The client tells it ready, its agent's start gone out: with no agent there, it was stopped.
        _ = try await family.client.call(.agentChildSetup, AgentChildSetupParams(workspace: workspace, setup: nil))
        await family.host.engine.waitForQueued()
        #expect(await family.status(of: "creator") == .done)
        await family.client.disconnect()
    }

    @Test func renameIsAnsweredOnceTheWorkCountsTheWorkspaceUnderIt() async throws {
        let family = try await family()
        let workspace = try await family.child()
        await family.host.engine.waitForQueued()
        let renamed = "blocks-constructor"
        let name = { await family.host.engine.isolated { $0.childWork.kept.busy.values.map(\.name) } }
        #expect(await name().count == 1)
        #expect(await name() != [renamed])

        let held = Latch()
        _ = family.host.engine.hooks.order.enqueue { await held.wait() }
        let storage = HostProjectPreferences(client: family.client, delay: .zero)
        let before = ProjectPreferences(root: family.fixture.repository)
        var after = before
        after.workspaceNames[PathKey.normalized(workspace)] = renamed
        let nameAtAnswer = Task {
            storage.keep(after, previous: before)
            await storage.flush()
            return await name()
        }
        let reader = HostProjectPreferences(client: family.client, delay: .zero)
        #expect(
            await eventually {
                await reader.load()?.contains { $0.workspaceNames.values.contains(renamed) } == true
            }
        )
        held.open()
        #expect(await nameAtAnswer.value == [renamed])
        await family.client.disconnect()
    }

    @Test func agentTypedInAShellPaneIsAnAgentOfItsWorkspaceUntilItLeaves() async throws {
        let family = try await family()
        let workspace = try await family.child().path(percentEncoded: false)
        // Ready, as the client tells once its agent's start went out.
        _ = try await family.client.call(.agentChildSetup, AgentChildSetupParams(workspace: workspace, setup: nil))
        // A shell pane before its user typed an agent there is no agent of the workspace.
        try await family.place("shell", in: workspace, launchedOn: nil)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        #expect(await family.status(of: "creator") == .done)
        // The agent typed there works: the window counts it, as an agent a pane launched.
        await family.hook("UserPromptSubmit", agent: "creator", session: Self.firstSession, #","prompt":"More""#)
        await family.hook("UserPromptSubmit", agent: "shell", session: Self.secondSession, #","prompt":"Look""#)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        #expect(await family.status(of: "creator") == .waiting(agents: 0, workspaces: 1))
        // Its agent left: the shell is no agent of the workspace any more.
        _ = try await family.client.call(.agentTurn, AgentTurnParams(agentID: "shell", fact: .shellLeft))
        // A told fact reaches the engine's queue after a hop.
        #expect(await eventually { await family.status(of: "creator") == .done })
        // The agent of an agent pane there holds it.
        try await family.place("child", in: workspace, launchedOn: Self.thirdSession)
        await family.hook("UserPromptSubmit", agent: "child", session: Self.thirdSession, #","prompt":"Add it""#)
        #expect(await family.status(of: "creator") == .waiting(agents: 0, workspaces: 1))
        await family.client.disconnect()
    }

    @Test func endOfTurnWhileWorkspacesHoldTheAgentIsNoNotice() async throws {
        let family = try await family()
        let workspace = try await family.child().path(percentEncoded: false)
        try await family.place("child", in: workspace, launchedOn: Self.secondSession)
        await family.hook("UserPromptSubmit", agent: "child", session: Self.secondSession, #","prompt":"Add it""#)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        #expect(await family.status(of: "creator") == .waiting(agents: 0, workspaces: 1))
        #expect(await doneNotices(of: "creator", on: family.host).isEmpty)
        // The answer to the user's prompt while the workspace still holds it is news.
        await family.hook("UserPromptSubmit", agent: "creator", session: Self.firstSession, #","prompt":"Status?""#)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Busy""#)
        #expect(await doneNotices(of: "creator", on: family.host).map(\.body) == ["Busy"])
        // The workspace's end releases it: its own notice tells of it, the release is none.
        await family.hook("Stop", agent: "child", session: Self.secondSession, #","last_assistant_message":"Added""#)
        #expect(await family.status(of: "creator") == .done)
        #expect(await doneNotices(of: "creator", on: family.host).map(\.body) == ["Busy"])
        #expect(await doneNotices(of: "child", on: family.host).map(\.body) == ["Added"])
        await family.client.disconnect()
    }

    @Test func endOfTurnWokenByReportsIsNoNotice() async throws {
        let family = try await family()
        let workspace = try await family.child().path(percentEncoded: false)
        try await family.place("child", in: workspace, launchedOn: Self.secondSession)
        await family.hook("UserPromptSubmit", agent: "child", session: Self.secondSession, #","prompt":"Add it""#)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        let reports = await family.reportWait(of: "creator")
        await family.hook("Stop", agent: "child", session: Self.secondSession, #","last_assistant_message":"Added""#)
        let answer = try #require(await reports.value)
        answer.settle(true)
        // Woken with the report, the agent answers it: each workspace told of its own end.
        await family.hook(
            "UserPromptSubmit",
            agent: "creator",
            session: Self.firstSession,
            #","prompt":"Report","source":"system""#
        )
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Seen""#)
        #expect(await family.status(of: "creator") == .done)
        #expect(await doneNotices(of: "creator", on: family.host).isEmpty)
        await family.client.disconnect()
    }

    @Test func reportsNoOneTookInTimeWakeTheAgentAtItsNextWait() async throws {
        let family = try await family()
        let workspace = try await family.child().path(percentEncoded: false)
        try await family.place("child", in: workspace, launchedOn: Self.secondSession)
        await family.hook("UserPromptSubmit", agent: "child", session: Self.secondSession, #","prompt":"Add it""#)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        let request = HookRequest(route: .reports, agent: .claude, agentID: "creator", body: [])
        let engine = family.host.engine
        #expect(await engine.receiveHook(request, limits: HookLimits(reportWait: .milliseconds(200))) == .empty)
        let hungUp = Task { await engine.receiveHook(request) }
        hungUp.cancel()
        #expect(await hungUp.value == .empty)

        await family.hook("Stop", agent: "child", session: Self.secondSession, #","last_assistant_message":"Added""#)
        let unwritten = await engine.receiveHook(request)
        #expect(String(bytes: unwritten.body, encoding: .utf8)?.contains("Added") == true)
        unwritten.settle?(false)
        #expect(await eventually { await engine.receiveHook(request).body == unwritten.body })
        await family.client.disconnect()
    }

    @Test func projectsListTellsHowFarTheWorkOfItsAgentsWorkspacesIs() async throws {
        let family = try await family()
        let lists = HostWorktrees(client: family.client)
        let workspace = try await family.child()
        let folder = PathKey.normalized(workspace)
        func status() async throws -> WorkspaceWorkStatus? {
            await family.host.engine.waitForQueued()
            let list = try await lists.list(of: family.fixture.repository, layout: family.layout)
            return list.work?.first { PathKey.normalized($0.workspace) == folder }
        }
        // Its agent's start has not gone out: made ready.
        #expect(await eventually { (try? await status())?.phase == .preparing })
        // Its agent starts, then the client tells it ready.
        try await family.place("child", in: workspace.path(percentEncoded: false), launchedOn: Self.secondSession)
        _ = try await family.client.call(
            .agentChildSetup,
            AgentChildSetupParams(workspace: workspace.path(percentEncoded: false), setup: nil)
        )
        await family.hook("UserPromptSubmit", agent: "child", session: Self.secondSession, #","prompt":"Add it""#)
        let working = try await status()
        #expect(working?.phase == .working)
        #expect(working?.holding == "creator")
        #expect(working?.report == nil)
        await family.hook("Stop", agent: "child", session: Self.secondSession, #","last_assistant_message":"Added""#)
        let done = try await status()
        #expect(done?.phase == .idle)
        #expect(done?.holding == nil)
        #expect(done?.report == .done)
        await family.client.disconnect()
    }

    @Test func aWorkspaceGoneLetsGoOfTheSetupToldOfIt() async throws {
        let family = try await family()
        let first = try await family.child(named: "form").path(percentEncoded: false)
        _ = try await family.client.call(.agentChildSetup, AgentChildSetupParams(workspace: first, setup: .preparing))
        let engine = family.host.engine
        let counted = { await engine.isolated { $0.childWork.waits.count.children.count } }
        #expect(await eventually { await counted() == 1 })
        // Deleted with its branch, as Delete does.
        let branch = try await family.fixture.git("-C", first, "branch", "--show-current")
        try await family.fixture.git("worktree", "remove", "--force", first)
        try await family.fixture.git("branch", "-D", branch)
        #expect(await eventually { await counted() == 0 })
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Gone""#)
        #expect(await family.status(of: "creator") == .done)
        // Ready, told late of the workspace gone.
        _ = try await family.client.call(.agentChildSetup, AgentChildSetupParams(workspace: first, setup: nil))
        await family.hook("UserPromptSubmit", agent: "creator", session: Self.firstSession, #","prompt":"Again""#)
        // Another workspace in its folder, whose agent did not start: it is made ready, not stopped.
        let again = try await family.child(named: "form").path(percentEncoded: false)
        #expect(again == first)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        #expect(await family.status(of: "creator") == .waiting(agents: 0, workspaces: 1))
        await family.client.disconnect()
    }

    @Test func endOfTurnAWorkspaceFailedInIsAFailureNotice() async throws {
        let family = try await family()
        let workspace = try await family.child().path(percentEncoded: false)
        try await family.place("child", in: workspace, launchedOn: Self.secondSession)
        await family.hook("UserPromptSubmit", agent: "child", session: Self.secondSession, #","prompt":"Add it""#)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        let reports = await family.reportWait(of: "creator")
        await family.hook("StopFailure", agent: "child", session: Self.secondSession, #","error":"server_error""#)
        let answer = try #require(await reports.value)
        answer.settle(true)
        // Woken with the failure, the agent's end of turn is an error: a failure, not done.
        await family.hook(
            "UserPromptSubmit",
            agent: "creator",
            session: Self.firstSession,
            #","prompt":"Report","source":"system""#
        )
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Seen""#)
        #expect(await family.status(of: "creator") == .error)
        #expect(await doneNotices(of: "creator", on: family.host).isEmpty)
        #expect(await notices(of: "creator", on: family.host).map(\.kind) == [.failed])
        await family.client.disconnect()
    }

    @Test func endOfTurnAtTheLimitAWorkspaceBroughtIsNoDoneNotice() async throws {
        let family = try await family()
        let workspace = try await family.child().path(percentEncoded: false)
        try await family.place("child", in: workspace, launchedOn: Self.secondSession)
        await family.hook("UserPromptSubmit", agent: "child", session: Self.secondSession, #","prompt":"Add it""#)
        // The workspace runs into the usage limit while its creator still works: the creator's Stop ends at it.
        await family.hook("StopFailure", agent: "child", session: Self.secondSession, #","error":"rate_limit""#)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        #expect(await family.status(of: "creator")?.isLimit == true)
        // The workspace told of its own limit.
        #expect(await notices(of: "creator", on: family.host).isEmpty)
        #expect(await notices(of: "child", on: family.host).map(\.kind) == [.limit])
        await family.client.disconnect()
    }

    @Test func workspaceOfSeveralRepositoriesMadeWaitsForItsAgentsStartBeforeItReports() async throws {
        let host = InProcessHost()
        let client = client(of: host)
        try await client.connect(over: await host.connect())
        let fixture = try await GitFixture(on: host.disk)
        // A folder without git holding the repositories `api` and `web`, each with one commit.
        let root = fixture.root.appending(path: "folder", directoryHint: .isDirectory)
        let location = fixture.root.appending(path: "workspaces", directoryHint: .isDirectory)
        let maker = HostWorkspaceMaker(client: client)
        var projects: [GroupProjectOptions] = []
        for name in ["api", "web"] {
            let project = root.appending(path: name, directoryHint: .isDirectory)
            try await host.disk.makeFolders(project)
            _ = try await host.disk.run(["git", "init", "--quiet", "--initial-branch=main"], in: project)
            _ = try await host.disk.run(["git", "commit", "--quiet", "--allow-empty", "-m", "init"], in: project)
            let layout = try await maker.layout(
                for: project,
                root: location,
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
            let preferences = ProjectPreferences(root: project)
            projects.append(
                GroupProjectOptions(project: project, layout: layout, base: "main", preferences: preferences)
            )
        }
        var options = GroupWorkspaceOptions(
            root: root,
            layout: try await maker.layout(
                for: root,
                root: location,
                inRepositoryFolder: ".worktrees",
                isRepository: false
            ),
            rootPreferences: ProjectPreferences(root: root),
            projects: projects,
            allProjects: projects.map(\.project)
        )
        options.createdBy = .agent
        options.paneID = "creator"
        options.sessionID = Self.firstSession
        let path = root.path(percentEncoded: false)
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(agentID: "creator", workspace: AgentWorkspace(project: path, folder: path))
        )
        _ = try await client.call(
            .agentTurn,
            AgentTurnParams(agentID: "creator", fact: .launched(withPrompt: false, session: Self.firstSession))
        )
        func hook(_ name: String, _ extra: String) async {
            _ = await host.engine.receiveHook(
                TestHooks.request(name, agent: "creator", session: Self.firstSession, extra)
            )
            await host.engine.waitForQueued()
        }
        func status() async -> AgentStatus? {
            await host.engine.turn(ofAgent: "creator")?.displayStatus
        }
        await hook("UserPromptSubmit", #","prompt":"Split it""#)
        let made = try await maker.createGroup(options, events: { _ in })
        // Made, before the client put it among the host's groups: it is made ready.
        await hook("Stop", #","last_assistant_message":"Made""#)
        #expect(await status() == .waiting(agents: 0, workspaces: 1))
        // Put there, its agent not started yet and no setup told: still made ready, not stopped.
        let members = zip(projects, made.members).map { project, member in
            WorkspaceGroup.Member(project: project.project, worktree: member.workspace.path, base: "main")
        }
        let groups = HostWorkspaceGroups(client: client)
        groups.keep(
            WorkspaceGroup(
                name: made.name,
                branch: made.branch,
                root: root,
                folder: made.folder,
                members: members,
                createdBy: .agent
            )
        )
        await groups.flush()
        await host.engine.isolated { $0.childWork.scheduleCount(on: $0) }
        await host.engine.waitForQueued()
        #expect(await status() == .waiting(agents: 0, workspaces: 1))
        #expect(await host.engine.isolated { $0.childWork.kept.reports.isEmpty })
        // The client tells it ready, its agent's start gone out: with no agent there, it was stopped.
        let folder = made.folder.path(percentEncoded: false)
        _ = try await client.call(.agentChildSetup, AgentChildSetupParams(workspace: folder, setup: nil))
        #expect(await eventually { await status() == .done })
        let texts = await host.engine.isolated { $0.childWork.kept.reports.values.map(\.report.text) }
        #expect(texts == [WorkspaceWork.stoppedNote])
        await client.disconnect()
    }

    /// The done notices standing of the agent `agentID`.
    private func doneNotices(of agentID: String, on host: InProcessHost) async -> [HostNotice] {
        await notices(of: agentID, on: host).filter { $0.kind == .done }
    }

    /// The notices standing of the agent `agentID`.
    private func notices(of agentID: String, on host: InProcessHost) async -> [HostNotice] {
        await host.engine.notices.page(after: nil).notices.filter { $0.agentID == agentID }
    }
}

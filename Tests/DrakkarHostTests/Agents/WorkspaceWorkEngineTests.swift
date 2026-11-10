import DrakkarModel
import DrakkarProtocol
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

        /// Makes a workspace `creator` asked for, all the way.
        func child() async throws -> URL {
            let made = try await maker.create(
                options(),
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
            legacyFolder: ".worktrees",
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
        #expect(await family.host.engine.work.reports.isEmpty)
        // The client tells it ready, its agent's start gone out: with no agent there, it was stopped.
        _ = try await family.client.call(.agentChildSetup, AgentChildSetupParams(workspace: workspace, setup: nil))
        await family.host.engine.waitForQueued()
        #expect(await family.status(of: "creator") == .done)
        await family.client.disconnect()
    }

    @Test func agentTypedInAShellPaneIsNoAgentOfItsWorkspace() async throws {
        let family = try await family()
        let workspace = try await family.child().path(percentEncoded: false)
        // Ready, as the client tells once its agent's start went out.
        _ = try await family.client.call(.agentChildSetup, AgentChildSetupParams(workspace: workspace, setup: nil))
        // A shell pane whose user typed an agent that works: the window counts no such agent.
        try await family.place("shell", in: workspace, launchedOn: nil)
        await family.hook("UserPromptSubmit", agent: "shell", session: Self.secondSession, #","prompt":"Look""#)
        await family.hook("Stop", agent: "creator", session: Self.firstSession, #","last_assistant_message":"Made""#)
        #expect(await family.status(of: "creator") == .done)
        // Its agent left: the shell is no agent of the workspace either.
        _ = try await family.client.call(.agentTurn, AgentTurnParams(agentID: "shell", fact: .shellLeft))
        await family.host.engine.waitForQueued()
        #expect(await family.status(of: "creator") == .done)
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
        let reports = Task { await family.host.engine.waitForReports(ofAgent: "creator") }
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

    /// The done notices standing of the agent `agentID`.
    private func doneNotices(of agentID: String, on host: InProcessHost) async -> [HostNotice] {
        await host.engine.notices.page(after: nil).notices.filter { $0.kind == .done && $0.agentID == agentID }
    }
}

import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// The work of the workspaces an agent created, with no client connected: every host holds the agent while its child
/// works, wakes its end of turn with the child's report (`/reports`) and tells a session it starts again what it
/// missed, from the hooks alone.
extension HostSuites.HostConformanceTests {
    /// A project with a workspace the agent `creator` created, its agent `child` placed there, the client gone.
    ///
    /// - Returns: The project's folder, which goes with the value: the test keeps it to its end, or the host lists the
    ///   workspace gone while the child still works.
    private func childAtWork(on host: any HostUnderTest) async throws -> GitFixture {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let made = try await maker.create(
            WorkspaceOptions(
                base: "main",
                task: "Add it",
                createdBy: .agent,
                paneID: "creator",
                sessionID: Self.firstSession
            ),
            in: fixture.repository,
            layout: layout,
            preferences: ProjectPreferences(root: fixture.repository),
            events: { _ in }
        )
        let project = fixture.repository.path(percentEncoded: false)
        let workspace = made.workspace.path
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(agentID: "creator", workspace: AgentWorkspace(project: project, folder: project))
        )
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(
                agentID: "child",
                workspace: AgentWorkspace(project: project, folder: workspace.path(percentEncoded: false))
            )
        )
        // Agents of agent panes, as a client launches them: an agent typed in a shell holds nobody.
        for (agentID, session) in [("creator", Self.firstSession), ("child", Self.secondSession)] {
            _ = try await client.call(
                .agentTurn,
                AgentTurnParams(agentID: agentID, fact: .launched(withPrompt: false, session: session))
            )
        }
        await client.disconnect()
        try await postHook(
            "UserPromptSubmit",
            agent: "creator",
            session: Self.firstSession,
            #","prompt":"Split it""#,
            to: host
        )
        try await postHook(
            "UserPromptSubmit",
            agent: "child",
            session: Self.secondSession,
            #","prompt":"Add it""#,
            to: host
        )
        try await postHook(
            "Stop",
            agent: "creator",
            session: Self.firstSession,
            #","last_assistant_message":"Made ws-1.""#,
            to: host
        )
        return fixture
    }

    @Test(arguments: HostKind.allCases)
    func childsReportWakesTheAgentThatCreatedIt(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let project = try await childAtWork(on: host)
            defer { withExtendedLifetime(project) {} }
            if let local = host as? InProcessHost {
                await local.engine.waitForQueued()
                #expect(
                    await local.engine.turn(ofAgent: "creator")?.displayStatus == .waiting(agents: 0, workspaces: 1)
                )
            }
            async let reports = postReports(agent: "creator", to: host)
            try await postHook(
                "Stop",
                agent: "child",
                session: Self.secondSession,
                #","last_assistant_message":"Added it.""#,
                to: host
            )
            let text = try await reports
            #expect(text.contains("Workspace ws-1 finished"), "\(text)")
            #expect(text.contains("Added it."), "\(text)")
            if let local = host as? InProcessHost {
                await local.engine.waitForQueued()
                let creator = await local.engine.turn(ofAgent: "creator")
                // Its reports are on their way: it waits for the wake they bring.
                #expect(creator?.hold.awaitedWake != nil)
            }
        }
    }

    @Test(arguments: HostKind.allCases)
    func sessionStartedAgainGetsTheReportsItMissed(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let project = try await childAtWork(on: host)
            defer { withExtendedLifetime(project) {} }
            try await postHook(
                "Stop",
                agent: "child",
                session: Self.secondSession,
                #","last_assistant_message":"Added it.""#,
                to: host
            )
            if let local = host as? InProcessHost {
                await local.engine.waitForQueued()
                #expect(await local.engine.turn(ofAgent: "creator")?.displayStatus == .done)
            }
            let start = try await postHookReply(
                "SessionStart",
                agent: "creator",
                session: Self.thirdSession,
                #","source":"clear""#,
                to: host
            )
            #expect(start.contains(#""hookEventName":"SessionStart""#), "\(start)")
            #expect(start.contains("Workspace ws-1 finished"), "\(start)")
            #expect(start.contains("Added it."), "\(start)")
            // Given once: the next start has nothing to tell.
            let again = try await postHookReply(
                "SessionStart",
                agent: "creator",
                session: Self.thirdSession,
                #","source":"compact""#,
                to: host
            )
            #expect(!again.contains("Workspace ws-1"), "\(again)")
        }
    }

    @Test(arguments: HostKind.allCases)
    func reportsOfAWaitWhoseHookWentAwayStayForTheNextStart(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let project = try await childAtWork(on: host)
            defer { withExtendedLifetime(project) {} }
            // The agent's hook gives up on its wait, as when the user stops the agent during its Stop hook.
            switch host {
            case let local as InProcessHost:
                let wait = Task { await local.engine.waitForReports(ofAgent: "creator") }
                await local.engine.waitForQueued()
                wait.cancel()
                #expect(await wait.value == nil)
            case let linux as FreshLinuxHost:
                let home = linux.home
                let endpoint = try JSONDecoder().decode(
                    HostSuites.HostDaemonTests.Endpoint.self,
                    from: Data(try await home.run("cat \(home.hooksFile)").output.utf8)
                )
                let headers = "X-Drakkar-Token: \(endpoint.token)\\r\\nX-Drakkar-Agent: creator"
                // curl where the machine has it, bash's /dev/tcp where it has none: either gives up after two
                // seconds without an answer and closes the connection.
                let reply = try await home.run(
                    "if command -v curl >/dev/null; then curl -s -m 2 -X POST "
                        + "-H 'X-Drakkar-Token: \(endpoint.token)' -H 'X-Drakkar-Agent: creator' --data-binary '{}' "
                        + "http://127.0.0.1:\(endpoint.port)/reports; [ $? = 28 ] && echo ' gave up'; "
                        + "else LC_ALL=C bash -c 'exec 3<>/dev/tcp/127.0.0.1/\(endpoint.port) && printf \""
                        + "POST /reports HTTP/1.1\\r\\nHost: 127.0.0.1\\r\\n\(headers)\\r\\nContent-Length: 2\\r\\n"
                        + "Connection: close\\r\\n\\r\\n{}\" >&3 && s=0 && while [ $s = 0 ]; do "
                        + "IFS= read -r -t 2 line <&3; s=$?; done; [ $s -gt 128 ] && echo \" gave up\"'; fi"
                )
                #expect(reply.output.contains("gave up"), "\(reply.output)")
            default:
                Issue.record("No hooks for \(host)")
            }
            try await postHook(
                "Stop",
                agent: "child",
                session: Self.secondSession,
                #","last_assistant_message":"Added it.""#,
                to: host
            )
            let start = try await postHookReply(
                "SessionStart",
                agent: "creator",
                session: Self.thirdSession,
                #","source":"resume""#,
                to: host
            )
            #expect(start.contains("Added it."), "\(start)")
        }
    }

    static let thirdSession = "55555555-5555-4555-8555-555555555555"

    /// Waits for the reports of the workspaces `agent` created at the hook listener's `/reports`, as its `Stop` hook
    /// does, and returns their text: empty when there are none.
    func postReports(agent: String, to host: any HostUnderTest) async throws -> String {
        switch host {
        case let local as InProcessHost:
            let reports = HookRequest(route: .reports, agent: .claude, agentID: agent, body: [])
            let answer = await local.engine.receiveHook(reports)
            answer.settle?(true)
            #expect(answer.status == 200)
            return String(bytes: answer.body, encoding: .utf8) ?? ""
        case let linux as FreshLinuxHost:
            let home = linux.home
            let endpoint = try JSONDecoder().decode(
                HostSuites.HostDaemonTests.Endpoint.self,
                from: Data(try await home.run("cat \(home.hooksFile)").output.utf8)
            )
            let headers = "X-Drakkar-Token: \(endpoint.token)\\r\\nX-Drakkar-Agent: \(agent)"
            // curl where the machine has it; bash's /dev/tcp where it has none, the answer's head cut off.
            let reply = try await home.run(
                "if command -v curl >/dev/null; then curl -s -f -m 60 -X POST "
                    + "-H 'X-Drakkar-Token: \(endpoint.token)' -H 'X-Drakkar-Agent: \(agent)' --data-binary '{}' "
                    + "http://127.0.0.1:\(endpoint.port)/reports; else LC_ALL=C bash -c '"
                    + "exec 3<>/dev/tcp/127.0.0.1/\(endpoint.port) && printf \"POST /reports HTTP/1.1\\r\\nHost: 127.0.0.1"
                    + "\\r\\n\(headers)\\r\\nContent-Length: 2\\r\\nConnection: close\\r\\n\\r\\n{}\" >&3 "
                    + "&& sed \"1,/^\\r\\$/d\" <&3'; fi"
            )
            #expect(reply.status == 0, "\(reply.errors)")
            return reply.output
        default:
            Issue.record("No hooks for \(host)")
            return ""
        }
    }
}

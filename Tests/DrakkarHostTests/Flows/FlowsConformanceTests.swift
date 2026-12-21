import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// The flows of a host's agents with no client connected: every host checks their lines (`/flow`) and gives their
/// Always rules from the last copy of the Mac's flows it was sent, keeps it when it starts again, and keeps an agent's
/// change of them waiting for the Mac, never applied to its copy.
extension HostSuites.HostConformanceTests {
    /// A check before each Bash call that blocks with `word` and the folder it ran in; no single quote, as a shell
    /// line of the tests quotes it.
    private static func guardLine(_ word: String) -> FlowLine {
        FlowLine(
            id: "guard",
            title: "Guard",
            kind: .toolCheck(
                FlowToolCheck(
                    timing: .before,
                    tools: "Bash",
                    action: .command(#"printf "\#(word) in %s" "$(basename "$PWD")"; exit 1"#)
                )
            )
        )
    }

    private static let rule = FlowLine(
        id: "tests-first",
        title: "Tests first",
        kind: .rule(text: "Write the test first.")
    )

    /// The Mac's flows with `lines` in its `Default`.
    private static func copy(_ lines: [FlowLine]) -> FlowsCopy {
        FlowsCopy(flows: [Flow(slug: "default", name: "Default", lines: lines)], awaiting: [], defaultFlow: nil)
    }

    private static let bash = #"{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Bash"}"#

    /// A project on the host, the pane `pane-1` placed in its main checkout, and `copy` sent; the client gone.
    private func placedWithFlows(_ copies: [FlowsCopy], on host: any HostUnderTest) async throws -> GitFixture {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let project = fixture.repository.path(percentEncoded: false)
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(agentID: "pane-1", workspace: AgentWorkspace(project: project, folder: project))
        )
        for copy in copies { try await HostFlows(client: client).sync(copy) }
        await client.disconnect()
        return fixture
    }

    @Test(arguments: HostKind.allCases)
    func flowCheckWithNoClientRunsTheLastFlowsSent(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = Self.guardLine("first")
            let second = Self.guardLine("second")
            let fixture = try await placedWithFlows([Self.copy([first]), Self.copy([second])], on: host)
            let folder = fixture.repository.lastPathComponent

            let reply = try await postFlowCheck(second, agent: "pane-1", body: Self.bash, to: host)
            #expect(reply.contains(#""permissionDecision":"deny""#), "\(reply)")
            #expect(reply.contains("second in \(folder)"), "\(reply)")
            // The hooks written for the copy before run nothing: the line no longer reads as they were written.
            #expect(try await postFlowCheck(first, agent: "pane-1", body: Self.bash, to: host).isEmpty)
            // A pane the host does not know gets nothing.
            #expect(try await postFlowCheck(second, agent: "pane-nowhere", body: Self.bash, to: host).isEmpty)
        }
    }

    @Test(arguments: HostKind.allCases)
    func sessionStartWithNoClientGetsTheRulesOfTheLastFlowsSent(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            _ = try await placedWithFlows([Self.copy([Self.rule])], on: host)
            let start = try await postHookReply(
                "SessionStart",
                agent: "pane-1",
                session: Self.firstSession,
                #","source":"startup""#,
                to: host
            )
            #expect(start.contains("Write the test first."), "\(start)")
            #expect(start.contains(FlowRulesContext.toolsLine), "\(start)")
        }
    }

    @Test(arguments: HostKind.allCases)
    func pluginWithNoClientIsBuiltFromTheLastFlowsSent(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            // This Mac's host learns its hooks' address from the app; a server's daemon gives its own.
            if let local = host as? InProcessHost { await local.engine.useFlowHookURL("http://127.0.0.1:4711/hook") }
            let skill = { (name: String) in
                FlowLine(
                    id: name,
                    title: name,
                    kind: .skill(FlowSkill(name: name, when: "Always", body: "Do \(name)."))
                )
            }
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let project = fixture.repository
            _ = try await HostWorkspaceMaker(client: client).layout(
                for: project,
                root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
            let flows = HostFlows(client: client)
            try await flows.sync(Self.copy([skill("first")]))
            try await flows.sync(Self.copy([skill("second"), Self.guardLine("second")]))
            await client.disconnect()

            // With no client, the folder of the project laid out points at the plugin of the last copy.
            let folder = try await pluginFolder(of: project, on: host)
            let skillFile = folder.appending(path: "drakkar/skills/second/SKILL.md")
            #expect(await eventually { (try? await host.disk.read(skillFile)) != nil })
            #expect(String(bytes: try await host.disk.read(skillFile), encoding: .utf8)?.contains("Do second.") == true)
            #expect((try? await host.disk.read(folder.appending(path: "drakkar/skills/first/SKILL.md"))) == nil)
            // Its checks post to this machine's hooks.
            let hooks =
                String(
                    bytes: try await host.disk.read(folder.appending(path: "drakkar/hooks/hooks.json")),
                    encoding: .utf8
                ) ?? ""
            #expect(hooks.contains("127.0.0.1:\(try await hookPort(of: host))/flow?line=guard&"), "\(hooks)")

            // An agent's start takes that folder for `--plugin-dir`.
            let later = self.client(of: host)
            try await later.connect(over: try await host.connect())
            let path = project.path(percentEncoded: false)
            #expect(
                try await HostFlows(client: later).plugins(roots: [path]) == [path: folder.path(percentEncoded: false)]
            )
            await later.disconnect()
        }
    }

    /// The plugin folder the host's agents in `project` load: in this Mac's data folder, or this server's `support/`.
    private func pluginFolder(of project: URL, on host: any HostUnderTest) async throws -> URL {
        let key = ClaudeFlowPlugin.projectKey(
            for: URL(filePath: PathKey.normalized(project), directoryHint: .isDirectory)
        )
        switch host {
        case let local as InProcessHost:
            let root = try #require(local.flowPlugins)
            return root.appending(path: "projects/\(key)", directoryHint: .isDirectory)
        case let linux as FreshLinuxHost:
            let support = try await linux.home.run("printf '%s' \(linux.home.machineFolder)/support").output
            return ClaudeFlowPlugin.root(in: URL(filePath: support, directoryHint: .isDirectory))
                .appending(path: "projects/\(key)", directoryHint: .isDirectory)
        default:
            throw FixtureError(description: "No plugins on \(host)")
        }
    }

    /// The port of the hooks of the host's agents.
    private func hookPort(of host: any HostUnderTest) async throws -> Int {
        guard let linux = host as? FreshLinuxHost else { return 4711 }
        let home = linux.home
        return try JSONDecoder().decode(
            HostSuites.HostDaemonTests.Endpoint.self,
            from: Data(try await home.run("cat \(home.hooksFile)").output.utf8)
        ).port
    }

    @Test(arguments: HostKind.allCases)
    func agentsChangeOfTheFlowsWaitsForTheMac(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let line = Self.guardLine("proposed")
            let proposal = FlowProposal(
                agent: .claude,
                agentID: "pane-1",
                workspace: nil,
                at: Timestamp(Date()),
                change: .saveLine(flow: "default", line: line)
            )
            // An agent asks with no client connected; the daemon's is kept on its disk here, as its flow tools keep it.
            if let linux = host as? FreshLinuxHost {
                try await linux.keepProposals([proposal])
            }
            _ = try await placedWithFlows([Self.copy([])], on: host)
            var waiting = proposal
            if let local = host as? InProcessHost {
                waiting = await local.engine.propose(proposal.change, by: .claude, agentID: "pane-1")
            }
            // Never applied to the host's copy: the line does not run.
            #expect(try await postFlowCheck(line, agent: "pane-1", body: Self.bash, to: host).isEmpty)

            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let flows = HostFlows(client: client)
            #expect(try await flows.proposals().map(\.change) == [waiting.change])
            var told = flows.waiting().makeAsyncIterator()
            #expect(await told.next()?.map(\.id) == [waiting.id])
            try await flows.take([waiting.id])
            #expect(try await flows.proposals().isEmpty)
            // Taking again changes nothing.
            try await flows.take([waiting.id])
            await client.disconnect()
        }
    }

    @Test(arguments: HostKind.allCases)
    func aServersAgentsFlowToolsReadTheCopyAndProposeTheirChangesToTheMac(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            // The project's own flow, added to an empty Default: the only flow its agent reaches.
            let copy = FlowsCopy(
                flows: [Flow(slug: "default", name: "Default"), Flow(slug: "own", name: "Own", lines: [Self.rule])],
                awaiting: [],
                defaultFlow: nil
            )
            let fixture = try await placedWithFlows([copy], on: host)
            try await choose("own", forProject: fixture.repository, on: host)
            let call = { (tool: String, arguments: String) in
                let params = #"{"name":"\#(tool)","arguments":\#(arguments)}"#
                let body = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":\#(params)}"#
                let reply = try await self.postMCP(body, agent: "pane-1", to: host)
                let result = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(reply.utf8))["result"])
                let text = result["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
                return (text: text, isError: result["isError"] == true)
            }
            let listed = try await self.postMCP(
                #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
                agent: "pane-1",
                to: host
            )
            #expect(listed.contains(#""name":"flow_line_save""#), "\(listed)")
            let flow = try await call(FlowMCPTools.flowGet, "{}")
            #expect(flow.text.contains(#""id":"tests-first""#), "\(flow.text)")
            #expect(flow.text.contains(#""this_project":true"#), "\(flow.text)")

            let saved = try await call(FlowMCPTools.flowLineSave, #"{"id":"tests-first","enabled":false}"#)
            #expect(!saved.isError, "\(saved.text)")
            let answer = try JSONDecoder().decode(JSONValue.self, from: Data(saved.text.utf8))
            #expect(answer["note"]?.stringValue == FlowToolAnswers.waitsForMac)
            #expect(answer["waiting_for_mac"] == true)
            let refused = try await call(FlowMCPTools.flowLineSave, #"{"id":"tests-first","set":"nope"}"#)
            #expect(refused.isError)
            #expect(refused.text == "Flow own has no set nope; flow_get lists its sets, flow_set_save creates one.")
            let hidden = try await call(FlowMCPTools.flowGet, #"{"flow":"default"}"#)
            #expect(hidden.isError && hidden.text == FlowToolAnswers.noFlow("default"), "\(hidden.text)")
            // The copy stays as the Mac sent it until the Mac takes the change.
            #expect(try await call(FlowMCPTools.flowGet, "{}").text.contains(#""enabled":true"#))

            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            var off = Self.rule
            off.enabled = false
            let proposed = try await HostFlows(client: client).proposals().map(\.change)
            #expect(proposed == [.saveLine(flow: "own", line: off)])
            await client.disconnect()
        }
    }

    /// Makes `slug` the own flow of the project at `root` in the host's preferences, as the user's Mac does.
    private func choose(_ slug: String, forProject root: URL, on host: any HostUnderTest) async throws {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let storage = HostProjectPreferences(client: client, delay: .zero)
        let previous = ProjectPreferences(root: root)
        var chosen = previous
        chosen.flow = slug
        storage.keep(chosen, previous: previous)
        await storage.flush()
        await client.disconnect()
    }

    /// Posts the hook of flow line `line`, as written for it, as the agent on the host's machine does, and returns the
    /// body of the answer.
    func postFlowCheck(_ line: FlowLine, agent: String, body: String, to host: any HostUnderTest) async throws
        -> String
    {
        let check = line.checkFingerprint ?? ""
        let limit = (line.checkBudget ?? FlowLine.defaultTimeLimit).components.seconds
        switch host {
        case let local as InProcessHost:
            let answer = await local.engine.receiveHook(
                HookRequest(
                    route: .flow,
                    agent: .claude,
                    agentID: agent,
                    body: Array(body.utf8),
                    flow: FlowCheckCall(uri: "/flow?line=\(line.id)&check=\(check)&limit=\(limit)")
                )
            )
            #expect(answer.status == 200)
            return String(bytes: answer.body, encoding: .utf8) ?? ""
        case let linux as FreshLinuxHost:
            let home = linux.home
            let endpoint = try JSONDecoder().decode(
                HostSuites.HostDaemonTests.Endpoint.self,
                from: Data(try await home.run("cat \(home.hooksFile)").output.utf8)
            )
            let path = "/flow?line=\(line.id)&check=\(check)&limit=\(limit)"
            let headers = "X-Drakkar-Token: \(endpoint.token)\\r\\nX-Drakkar-Agent: \(agent)"
            // curl where the machine has it; bash's /dev/tcp where it has none, the answer's head cut off.
            let reply = try await home.run(
                "if command -v curl >/dev/null; then printf '%s' '\(body)' | curl -s -f "
                    + "-H 'X-Drakkar-Token: \(endpoint.token)' -H 'X-Drakkar-Agent: \(agent)' --data-binary @- "
                    + "'http://127.0.0.1:\(endpoint.port)\(path)'; else HOOK_BODY='\(body)' LC_ALL=C bash -c '"
                    + "exec 3<>/dev/tcp/127.0.0.1/\(endpoint.port) && printf \"POST \(path) HTTP/1.1\\r\\nHost: 127.0.0.1"
                    + "\\r\\n\(headers)\\r\\nContent-Length: %d\\r\\nConnection: close\\r\\n\\r\\n%s\" "
                    + "\"${#HOOK_BODY}\" \"$HOOK_BODY\" >&3 && sed \"1,/^\\r\\$/d\" <&3'; fi"
            )
            #expect(reply.status == 0, "\(reply.errors)")
            return reply.output
        default:
            Issue.record("No hooks for \(host)")
            return ""
        }
    }
}

extension FreshLinuxHost {
    /// Keeps `proposals` in the host's data folder before its daemon starts, as one keeps those its agents made.
    func keepProposals(_ proposals: [FlowProposal]) async throws {
        struct File: Encodable {
            var version = 1
            var proposals: [FlowProposal]
        }
        let json = String(bytes: try JSONEncoder().encode(File(proposals: proposals)), encoding: .utf8) ?? ""
        let state = home.hostFolder + "/state"
        let result = try await home.run(
            "install -d -m 700 '\(state)' && printf '%s' '\(json)' >'\(state)/flow-proposals.json'"
        )
        guard result.status == 0 else { throw FixtureError(description: "No proposals kept: \(result.errors)") }
    }
}

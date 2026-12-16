import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// Drakkar's backlog tools answered by the engine of the agent's machine (`/mcp`): a server's agent keeps its project's
/// backlog with no Mac connected, and a client that connects later reads what it did.
extension HostSuites.HostConformanceTests {
    /// A message of Drakkar's MCP server for `tool` with `arguments`, as an agent's MCP client sends it.
    private static func toolCall(_ tool: String, _ arguments: String = "{}") -> String {
        #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#
    }

    /// Posts `body` to the host's `/mcp` as the agent of the pane `agent` does on its machine, and returns the body of
    /// the answer.
    func postMCP(_ body: String, agent: String, to host: any HostUnderTest) async throws -> String {
        switch host {
        case let local as InProcessHost:
            let request = HookRequest(route: .mcp, agent: .claude, agentID: agent, body: Array(body.utf8))
            let answer = await local.engine.receiveHook(request)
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
                "if command -v curl >/dev/null; then printf '%s' '\(body)' | curl -s -f "
                    + "-H 'X-Drakkar-Token: \(endpoint.token)' -H 'X-Drakkar-Agent: \(agent)' --data-binary @- "
                    + "http://127.0.0.1:\(endpoint.port)/mcp; else MCP_BODY='\(body)' LC_ALL=C bash -c '"
                    + "exec 3<>/dev/tcp/127.0.0.1/\(endpoint.port) && printf \"POST /mcp HTTP/1.1\\r\\nHost: 127.0.0.1"
                    + "\\r\\n\(headers)\\r\\nContent-Length: %d\\r\\nConnection: close\\r\\n\\r\\n%s\" "
                    + "\"${#MCP_BODY}\" \"$MCP_BODY\" >&3 && sed \"1,/^\\r\\$/d\" <&3'; fi"
            )
            #expect(reply.status == 0, "\(reply.errors)")
            return reply.output
        default:
            Issue.record("No MCP for \(host)")
            return ""
        }
    }

    /// The text and error mark of the tool result in the JSON-RPC answer `body`.
    private static func result(_ body: String) throws -> (text: String, isError: Bool) {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
        let result = try #require(json["result"], "\(body)")
        let text = result["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        return (text, result["isError"] == true)
    }

    @Test(arguments: HostKind.allCases)
    func aServersAgentKeepsItsProjectsBacklogWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let repository = fixture.repository
            _ = try await HostWorkspaceMaker(client: client).layout(
                for: repository,
                root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
            let main = AgentWorkspace(
                project: repository.path(percentEncoded: false),
                folder: repository.path(percentEncoded: false)
            )
            _ = try await client.call(.agentPlace, AgentPlacement(agentID: "pane-main", workspace: main))
            await client.disconnect()

            let listed = try await postMCP(
                #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
                agent: "pane-main",
                to: host
            )
            #expect(listed.contains(#""name":"backlog_add""#), "\(listed)")
            let added = try Self.result(
                try await postMCP(
                    Self.toolCall(BacklogMCPTools.backlogAdd, #"{"title":"Show the count","label":"bug"}"#),
                    agent: "pane-main",
                    to: host
                )
            )
            #expect(!added.isError, "\(added.text)")
            #expect(added.text.hasPrefix("Added task #1 to the top of Todo."), "\(added.text)")
            let taken = try Self.result(
                try await postMCP(
                    Self.toolCall(BacklogMCPTools.backlogUpdate, #"{"number":1,"status":"in_progress"}"#),
                    agent: "pane-main",
                    to: host
                )
            )
            #expect(taken.text.contains(#""where":"main""#), "\(taken.text)")
            let list = try Self.result(
                try await postMCP(Self.toolCall(BacklogMCPTools.backlogList), agent: "pane-main", to: host)
            )
            let name = repository.standardizedFileURL.lastPathComponent
            #expect(list.text.contains(#""project":"\#(name)""#), "\(list.text)")
            #expect(list.text.contains(#""status":"in_progress""#), "\(list.text)")
            let named = try Self.result(
                try await postMCP(
                    Self.toolCall(BacklogMCPTools.backlogList, #"{"backlog_of":"other"}"#),
                    agent: "pane-main",
                    to: host
                )
            )
            #expect(named.isError && named.text == BacklogToolAnswers.ownBacklogOnly)
            let stranger = try Self.result(
                try await postMCP(Self.toolCall(BacklogMCPTools.backlogList), agent: "pane-nowhere", to: host)
            )
            #expect(stranger.isError)
            #expect(stranger.text == "Drakkar has no pane pane-nowhere; this agent cannot use Drakkar's tools.")

            // A client that connects reads what the agent did.
            let again = self.client(of: host)
            try await again.connect(over: try await host.connect())
            let backlog = await HostBacklogStorage(client: again).load(project: PathKey.normalized(repository))
            #expect(backlog?.task(1)?.title == "Show the count")
            #expect(backlog?.task(1)?.status == .inProgress)
            await again.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func aTaskInProgressInAWorkspaceStaysWhileTheHostCannotReadTheProjectsWorkspaces(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            // A project never laid out, as after the host restarted with no client: its workspaces are unknown.
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let project = fixture.repository.path(percentEncoded: false)
            let folder = fixture.root.appending(path: "ws-1", directoryHint: .isDirectory).path(percentEncoded: false)
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(agentID: "pane-ws", workspace: AgentWorkspace(project: project, folder: folder))
            )
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(agentID: "pane-main", workspace: AgentWorkspace(project: project, folder: project))
            )
            await client.disconnect()
            let call = { (tool: String, arguments: String, agent: String) in
                try Self.result(try await self.postMCP(Self.toolCall(tool, arguments), agent: agent, to: host))
            }
            _ = try await call(BacklogMCPTools.backlogAdd, #"{"title":"Show the count"}"#, "pane-ws")
            let taken = try await call(
                BacklogMCPTools.backlogUpdate,
                #"{"number":1,"status":"in_progress"}"#,
                "pane-ws"
            )
            #expect(!taken.isError, "\(taken.text)")
            let moved = try await call(BacklogMCPTools.backlogUpdate, #"{"number":1,"status":"todo"}"#, "pane-main")
            #expect(moved.isError, "\(moved.text)")
            #expect(moved.text.hasPrefix("The task is in progress in workspace ws-1"), "\(moved.text)")
            let deleted = try await call(BacklogMCPTools.backlogDelete, #"{"number":1}"#, "pane-main")
            #expect(deleted.isError, "\(deleted.text)")
            withExtendedLifetime(fixture) {}
        }
    }
}

import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// The edit check of a workspace's agent: every host answers its `PreToolUse` with the refusal itself.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func editOutsideThePanesWorkspaceIsRefused(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let layout = WorktreeLayout(root: nil, repoKey: "repo", inRepositoryFolder: ".worktrees")
            let workspace = fixture.root.appending(path: "ws-1", directoryHint: .isDirectory)
            try await fixture.git("worktree", "add", "-b", "ws-1", workspace.path(percentEncoded: false))
            _ = try await HostWorktrees(client: client).workspaces(of: fixture.repository, layout: layout)
            let project = fixture.repository.path(percentEncoded: false)
            let placed = AgentWorkspace(project: project, folder: workspace.path(percentEncoded: false))
            _ = try await client.call(.agentPlace, AgentPlacement(agentID: "pane-ws", workspace: placed))
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(agentID: "pane-main", workspace: AgentWorkspace(project: project, folder: project))
            )

            func edit(_ file: URL, as agent: String) async throws -> String {
                let extra = #","tool_name":"Write","tool_input":{"file_path":"\#(file.path(percentEncoded: false))"}"#
                return try await postHookReply("PreToolUse", agent: agent, session: Self.firstSession, extra, to: host)
            }
            let outside = fixture.repository.appending(path: "README.md")
            let refusal = try await edit(outside, as: "pane-ws")
            #expect(refusal.contains(#""permissionDecision":"deny""#), "\(refusal)")
            #expect(refusal.contains("is outside workspace ws-1"), "\(refusal)")
            #expect(try await edit(workspace.appending(path: "README.md"), as: "pane-ws").isEmpty)
            #expect(try await edit(outside, as: "pane-main").isEmpty)
            #expect(try await edit(outside, as: "pane-nowhere").isEmpty)
            await client.disconnect()
        }
    }

    #if DEBUG
        @Test("An edit of several files is refused when any of them is outside, and names that one")
        func editOfSeveralFiles() async throws {
            let host = InProcessHost(agent: .fake)
            let client = client(of: host)
            try await client.connect(over: await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let workspace = fixture.root.appending(path: "ws-1", directoryHint: .isDirectory)
            try await fixture.git("worktree", "add", "-b", "ws-1", workspace.path(percentEncoded: false))
            let layout = WorktreeLayout(root: nil, repoKey: "repo", inRepositoryFolder: ".worktrees")
            _ = try await HostWorktrees(client: client).workspaces(of: fixture.repository, layout: layout)
            let placed = AgentWorkspace(
                project: fixture.repository.path(percentEncoded: false),
                folder: workspace.path(percentEncoded: false)
            )
            _ = try await client.call(.agentPlace, AgentPlacement(agentID: "pane-ws", workspace: placed))
            func refusal(ofEditing files: [URL]) async -> String? {
                let body = AgentUnderTest.fakeEdit(
                    of: files.map { $0.path(percentEncoded: false) },
                    session: Self.firstSession
                )
                let request = HookRequest(route: .hook, agent: .fake, agentID: "pane-ws", body: body)
                return AgentUnderTest.fake.refusalReason(in: await host.engine.receiveHook(request))
            }
            let inside = workspace.appending(path: "README.md")
            let outside = fixture.repository.appending(path: "OUTSIDE.md")
            #expect(await refusal(ofEditing: [inside, workspace.appending(path: "a.txt")]) == nil)
            let reason = try #require(await refusal(ofEditing: [inside, outside]))
            #expect(reason.contains("OUTSIDE.md") && reason.contains("is outside workspace ws-1"), "\(reason)")
            await client.disconnect()
        }
    #endif

    /// Posts a hook as ``postHook(_:agent:session:_:to:)`` does and returns the body of the answer.
    func postHookReply(_ name: String, agent: String, session: String, _ extra: String, to host: any HostUnderTest)
        async throws -> String
    {
        switch host {
        case let local as InProcessHost:
            let answer = await local.engine.receiveHook(TestHooks.request(name, agent: agent, session: session, extra))
            #expect(answer.status == 200)
            return String(bytes: answer.body, encoding: .utf8) ?? ""
        case let linux as FreshLinuxHost:
            let home = linux.home
            let endpoint = try JSONDecoder().decode(
                HostSuites.HostDaemonTests.Endpoint.self,
                from: Data(try await home.run("cat \(home.hooksFile)").output.utf8)
            )
            let body = TestHooks.body(name, session: session, extra)
            let headers = "X-Drakkar-Token: \(endpoint.token)\\r\\nX-Drakkar-Agent: \(agent)"
            // curl where the machine has it; bash's /dev/tcp where it has none, the answer's head cut off.
            let reply = try await home.run(
                "if command -v curl >/dev/null; then printf '%s' '\(body)' | curl -s -f "
                    + "-H 'X-Drakkar-Token: \(endpoint.token)' -H 'X-Drakkar-Agent: \(agent)' --data-binary @- "
                    + "http://127.0.0.1:\(endpoint.port)/hook; else HOOK_BODY='\(body)' LC_ALL=C bash -c '"
                    + "exec 3<>/dev/tcp/127.0.0.1/\(endpoint.port) && printf \"POST /hook HTTP/1.1\\r\\nHost: 127.0.0.1"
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

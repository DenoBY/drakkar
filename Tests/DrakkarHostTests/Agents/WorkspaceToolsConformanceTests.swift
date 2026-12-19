import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// Drakkar's workspace tools answered by the engine of the agent's machine (`/mcp`): a server's agent reads, merges and
/// deletes its project's workspaces with no Mac connected, and the backlog notes what went in.
extension HostSuites.HostConformanceTests {
    /// A message of Drakkar's MCP server for `tool` with `arguments`, as an agent's MCP client sends it.
    private static func workspaceCall(_ tool: String, _ arguments: String = "{}") -> String {
        #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#
    }

    /// The text and error mark of the tool result in the JSON-RPC answer `body`.
    private static func toolResult(_ body: String) throws -> (text: String, isError: Bool) {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
        let result = try #require(json["result"], "\(body)")
        let text = result["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        return (text, result["isError"] == true)
    }

    @Test(arguments: HostKind.allCases)
    func aServersAgentReadsMergesAndDeletesWorkspacesWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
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
                WorkspaceOptions(base: "main"),
                in: fixture.repository,
                layout: layout,
                preferences: ProjectPreferences(root: fixture.repository),
                events: { _ in }
            ).workspace
            let project = fixture.repository.path(percentEncoded: false)
            let folder = made.path.path(percentEncoded: false)
            // A worktree that is no workspace, as an agent's copy outside the workspace's folder.
            let copy = fixture.root.appending(path: "copy", directoryHint: .isDirectory).path(percentEncoded: false)
            try await fixture.git("worktree", "add", "-q", "-b", "copy", copy)
            for (agentID, place) in [("pane-main", project), ("pane-ws", folder), ("pane-copy", copy)] {
                _ = try await client.call(
                    .agentPlace,
                    AgentPlacement(agentID: agentID, workspace: AgentWorkspace(project: project, folder: place))
                )
            }
            // The Mac's window saves its own agents' workspace settings; of the rest, it tells facts.
            let save = WorkspaceSettingsMCPTools.saveWorkspaceSettings
            let asked = try await client.agentTool(AgentToolParams(agentID: "pane-ws", tool: save, arguments: [:]))
            #expect(asked.isError && asked.text == DrakkarMCPTools.noTool(save))
            for tool in [DrakkarMCPTools.mergeWorkspace, DrakkarMCPTools.deleteWorkspace] {
                let unheld = try await client.agentTool(AgentToolParams(agentID: "pane-ws", tool: tool, arguments: [:]))
                #expect(unheld.isError && unheld.text == AgentDelete.reviewNotReady && unheld.change == nil)
            }
            let told = try await client.agentTool(
                AgentToolParams(
                    agentID: "pane-ws",
                    tool: DrakkarMCPTools.workspaceInfo,
                    arguments: [:],
                    context: .pane(.workspaceInfo(WorkspaceInfoFacts(syncsFiles: false)))
                )
            )
            #expect(!told.isError && told.text.contains(#""parent":"main""#), "\(told.text)")
            // What the window shows of a workspace goes first: its row's note, the agents of its tabs, its strips and
            // Review's mark; a workspace it shows no row of, the main checkout here, gets the engine's words.
            let rows = WorkspaceRowsFacts(
                rows: [
                    WorkspaceRowsFacts.Row(
                        path: PathKey.normalized(made.path),
                        note: "needs you · 2 tabs",
                        agent: .needsYou,
                        agentDetail: "Asks you · Which database?",
                        setup: .failed,
                        setupError: "broke",
                        fullSetup: .stopped,
                        merged: true
                    )
                ],
                creating: [WorkspaceRowsFacts.Creating(name: "Pending", createdBy: .agent, copiedFiles: 3)]
            )
            let shown = try await client.agentTool(
                AgentToolParams(
                    agentID: "pane-main",
                    tool: DrakkarMCPTools.listWorkspaces,
                    arguments: [:],
                    context: .pane(.rows(rows))
                )
            )
            let facts = [
                #""agent":"\#(WorkspaceToolFacts.agentState(.needsYou))""#, #""agent_status":"needs you · 2 tabs""#,
                #""agent_detail":"Asks you · Which database?""#, #""setup":"failed""#, #""setup_error":"broke""#,
                #""full_setup":"stopped""#, #""merged":true"#, #""agent_status":"not running""#,
            ]
            for fact in facts { #expect(!shown.isError && shown.text.contains(fact), "\(fact) in \(shown.text)") }
            let creating = try await client.agentTool(
                AgentToolParams(
                    agentID: "pane-main",
                    tool: DrakkarMCPTools.workspaceStatus,
                    arguments: ["workspace": "pending"],
                    context: .pane(.rows(rows))
                )
            )
            let setUp = WorkspaceToolFacts.creating("Pending", createdBy: .agent, copiedFiles: 3)
            #expect(!creating.isError && creating.text == BacklogToolAnswers.text(of: setUp), "\(creating.text)")
            let untold = try await client.agentTool(
                AgentToolParams(
                    agentID: "pane-main",
                    tool: DrakkarMCPTools.workspaceStatus,
                    arguments: ["workspace": "pending"]
                )
            )
            #expect(untold.isError && untold.text.hasPrefix("No workspace pending in "), "\(untold.text)")
            await client.disconnect()
            try await host.disk.write("work\n", to: made.path.appending(path: "work.txt"))
            try await fixture.git("-C", folder, "add", "work.txt")
            try await fixture.git("-C", folder, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "Work")
            let name = WorkspaceTitle.shown(renamed: nil, branch: made.branch, folderName: made.path.lastPathComponent)
            let call = { (tool: String, arguments: String, agent: String) in
                try Self.toolResult(try await self.postMCP(Self.workspaceCall(tool, arguments), agent: agent, to: host))
            }

            let started = try await postMCP(
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
                agent: "pane-ws",
                to: host
            )
            #expect(started.contains("in workspace \(name) of project"), "\(started)")
            #expect(started.contains("Its parent is the main checkout (main) on branch main"), "\(started)")
            let listed = try await postMCP(
                #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
                agent: "pane-ws",
                to: host
            )
            // It sends the agent to the guides of the tools it has, and names none it lacks.
            #expect(started.contains("workspace_setup_guide") && listed.contains(#""name":"workspace_setup_guide""#))
            let automations = listed.contains(#""name":"automation_guide""#)
            #expect(started.contains("automation_guide") == automations, "\(started)")
            #expect(listed.contains(#""name":"merge_workspace""#), "\(listed)")
            #expect(listed.contains(#""name":"create_workspaces""#), "\(listed)")

            let info = try await call(DrakkarMCPTools.workspaceInfo, "{}", "pane-ws")
            #expect(info.text.contains(#""parent":"main""#), "\(info.text)")
            #expect(info.text.contains(#""workspace":"\#(name)""#), "\(info.text)")
            #expect(info.text.contains(#""workspace_key":"#), "\(info.text)")
            let copyInfo = try await call(DrakkarMCPTools.workspaceInfo, "{}", "pane-copy")
            #expect(copyInfo.text.contains(#""workspace":"copy""#), "\(copyInfo.text)")
            #expect(!copyInfo.text.contains("workspace_key"), "\(copyInfo.text)")
            let workspaces = try await call(DrakkarMCPTools.listWorkspaces, "{}", "pane-main")
            #expect(workspaces.text.contains(#""relation":"child""#), "\(workspaces.text)")
            #expect(workspaces.text.contains(#""commits_ahead":1"#), "\(workspaces.text)")
            #expect(workspaces.text.contains(#""agent_status":"not running""#), "\(workspaces.text)")
            let status = try await call(DrakkarMCPTools.workspaceStatus, #"{"workspace":"\#(name)"}"#, "pane-main")
            #expect(status.text.contains(#""diff":"1 file, +1 -0""#), "\(status.text)")
            let missing = try await call(DrakkarMCPTools.workspaceStatus, #"{"workspace":"nowhere"}"#, "pane-main")
            #expect(
                missing.isError
                    && missing.text == WorkspaceToolAction.notFound("nowhere", in: fixture.repository.lastPathComponent)
            )

            // A task taken in the workspace is done once its branch went into main.
            _ = try await call(BacklogMCPTools.backlogAdd, #"{"title":"Show the count"}"#, "pane-ws")
            _ = try await call(BacklogMCPTools.backlogUpdate, #"{"number":1,"status":"in_progress"}"#, "pane-ws")
            let notYours = try await call(DrakkarMCPTools.deleteWorkspace, #"{"workspace":"main"}"#, "pane-ws")
            #expect(notYours.isError && notYours.text == WorkspaceToolAction.delete.mainRefusal)
            let fromCopy = try await call(DrakkarMCPTools.deleteWorkspace, #"{"workspace":"\#(name)"}"#, "pane-copy")
            #expect(
                fromCopy.isError && fromCopy.text.hasPrefix("Only the agent in the main checkout"),
                "\(fromCopy.text)"
            )
            let ownCopy = try await call(DrakkarMCPTools.mergeWorkspace, "{}", "pane-copy")
            #expect(ownCopy.isError && ownCopy.text.hasSuffix("is not a workspace: only workspaces merge."))
            let merged = try await call(DrakkarMCPTools.mergeWorkspace, #"{"workspace":"\#(name)"}"#, "pane-main")
            #expect(!merged.isError, "\(merged.text)")
            #expect(merged.text.hasPrefix("Merged \(name) into main: 1 commit, 1 file."), "\(merged.text)")
            let deleted = try await call(DrakkarMCPTools.deleteWorkspace, #"{"workspace":"\#(name)"}"#, "pane-main")
            #expect(!deleted.isError, "\(deleted.text)")
            #expect(deleted.text.hasPrefix("Deleted \(name) with its branch; the user can undo it"), "\(deleted.text)")
            #expect(
                await eventually {
                    (try? await host.disk.size(of: made.path.appending(path: "work.txt"))) == .some(nil)
                }
            )

            let again = self.client(of: host)
            try await again.connect(over: try await host.connect())
            let storage = HostBacklogStorage(client: again)
            let key = PathKey.normalized(fixture.repository)
            #expect(await eventually { await storage.load(project: key)?.task(1)?.status == .done })
            await again.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }
}

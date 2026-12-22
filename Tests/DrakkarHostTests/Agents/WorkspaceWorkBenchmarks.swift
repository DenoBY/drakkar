import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// Times the engine's count of what holds its agents, which follows every hook, in a project with tens of workspaces
/// agents created and an agent at work in each.
///
/// Run with `DRAKKAR_BENCH=1 swift test --no-parallel --filter WorkspaceWorkBenchmarks`.
@Suite("Workspace work benchmarks", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil))
struct WorkspaceWorkBenchmarks {
    private static let session = "66666666-6666-4666-8666-666666666666"
    private static let childSession = "77777777-7777-4777-8777-777777777777"

    @Test("A count, and a hook with its count, with 10 and 40 workspaces of agents at work")
    func count() async throws {
        let host = InProcessHost()
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "bench", name: "Bench"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.connect())
        let fixture = try await GitFixture(on: LocalDisk())
        let git = HostGitClient(client: client)
        try await git.initRepository(at: fixture.repository)
        try await fixture.git("symbolic-ref", "HEAD", "refs/heads/main")
        try await fixture.write("README.md", "hello\n")
        try await git.add(paths: ["README.md"], in: fixture.repository)
        _ = try await git.commit(message: "First", paths: [], amend: false, in: fixture.repository)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let project = fixture.repository.path(percentEncoded: false)
        try await place("creator", in: project, project: project, client: client)
        var made = 0
        for target in [10, 40] {
            while made < target {
                let workspace = try await maker.create(
                    WorkspaceOptions(base: "main", createdBy: .agent, paneID: "creator", sessionID: Self.session),
                    in: fixture.repository,
                    layout: layout,
                    preferences: ProjectPreferences(root: fixture.repository),
                    events: { _ in }
                )
                let agentID = "child-\(made)"
                try await place(
                    agentID,
                    in: workspace.workspace.path.path(percentEncoded: false),
                    project: project,
                    client: client
                )
                _ = await host.engine.receiveHook(
                    TestHooks.request(
                        "UserPromptSubmit",
                        agent: agentID,
                        session: Self.childSession,
                        #","prompt":"Go""#
                    )
                )
                made += 1
            }
            await host.engine.waitForQueued()
            #expect(await host.engine.turn(ofAgent: "creator")?.hold.workspaces == target)
            let counts = 200
            let countTime = await ContinuousClock().measure {
                for _ in 0..<counts { await host.engine.isolated { await $0.childWork.countWork(on: $0) } }
            }
            let hookTime = await ContinuousClock().measure {
                for _ in 0..<counts {
                    _ = await host.engine.receiveHook(
                        TestHooks.request(
                            "PreToolUse",
                            agent: "child-0",
                            session: Self.childSession,
                            #","tool_name":"Bash""#
                        )
                    )
                    await host.engine.waitForQueued()
                }
            }
            print(
                "BENCH \(target) workspaces of agents at work: count \(countTime / counts), hook with its count \(hookTime / counts)"
            )
        }
        await client.disconnect()
    }

    private func place(_ agentID: String, in folder: String, project: String, client: HostClient) async throws {
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(agentID: agentID, workspace: AgentWorkspace(project: project, folder: folder))
        )
        _ = try await client.call(
            .agentTurn,
            AgentTurnParams(agentID: agentID, fact: .launched(withPrompt: false, session: nil))
        )
    }
}

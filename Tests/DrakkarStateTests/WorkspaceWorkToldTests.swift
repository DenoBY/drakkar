import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarState

/// What the window tells this Mac's host of the work of the workspaces its agents created: how far each is from its
/// agent's start, and the Always rules of the open projects' flows.
@MainActor
@Suite("Workspace work told to the host", .hangGuard)
struct WorkspaceWorkToldTests {
    /// A project whose workspaces' setup asks "Run this setup?" first.
    private func folderWithSetup() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-told-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
        return root
    }

    /// The setups told of the workspace at `folder`, in order; `nil` for "ready".
    private func setups(of folder: String, in log: HostCallLog) -> [ChildSetupState?] {
        log.sent.compactMap { call in
            guard call.method == RPCMethod.agentChildSetup.name,
                let params = try? call.params.decode(AgentChildSetupParams.self), params.workspace == folder
            else { return nil }
            return .some(params.setup)
        }
    }

    @Test("A child is told made ready while its setup waits and runs, and ready only after its agent's start went out")
    func readyAfterTheAgentsStart() async throws {
        let log = HostCallLog()
        let harness = Harness(root: try folderWithSetup(), transport: log.wrap)
        let project = await harness.open()
        let commands = try #require(project.workspaceSettings().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        let results = await project.newChildWorkspaces(
            parent: project.main,
            requests: [ChildWorkspaceRequest(task: "One", name: "one", type: "feature")]
        )
        guard case .success(let child) = try #require(results.first) else {
            Issue.record("Not created: \(results)")
            return
        }
        let folder = child.workspace.path.path(percentEncoded: false)
        #expect(await eventually { setups(of: folder, in: log) == [.preparing] })

        await project.approveSetup(hash: try #require(project.setupApproval).hash)
        let tab = try #require(project.tab(for: child.workspace))
        #expect(await eventually { tab.agentPane?.command != nil })
        #expect(await eventually { setups(of: folder, in: log) == [.preparing, nil] })
        let calls = log.sent
        let start = calls.firstIndex { call in
            guard call.method == RPCMethod.agentStart.name,
                let params = try? call.params.decode(AgentStartParams.self)
            else { return false }
            return params.placement?.workspace?.folder == folder
        }
        let ready = calls.lastIndex { call in
            call.method == RPCMethod.agentChildSetup.name
                && (try? call.params.decode(AgentChildSetupParams.self))
                    == AgentChildSetupParams(
                        workspace: folder,
                        setup: nil
                    )
        }
        // Told ready before the host had its agent, the workspace would hold nobody for a moment: a false "stopped".
        #expect(try #require(start) < (try #require(ready)))
    }

    @Test("A child whose setup failed is told so with the end of its output")
    func setupFailed() async throws {
        let log = HostCallLog()
        let harness = Harness(root: try folderWithSetup(), transport: log.wrap)
        let project = await harness.open()
        harness.worktrees.createSetup.withLock {
            $0 = .finished(ProcessResult(status: 2, stdout: Data(), stderr: Data("make: *** [up] Error 2\n".utf8)))
        }
        let results = await project.newChildWorkspaces(
            parent: project.main,
            requests: [ChildWorkspaceRequest(task: "One", name: "one", type: "feature")]
        )
        guard case .success(let child) = try #require(results.first) else {
            Issue.record("Not created: \(results)")
            return
        }
        let folder = child.workspace.path.path(percentEncoded: false)
        #expect(
            await eventually {
                guard case .failed(let output)? = setups(of: folder, in: log).last else { return false }
                return output.contains("make: *** [up] Error 2")
            }
        )
    }

    @Test("The Always rules of an open project's flow are told for its agents' sessions")
    func flowRules() async throws {
        let log = HostCallLog()
        let harness = Harness(transport: log.wrap)
        let project = await harness.open()
        let root = project.project.root.path(percentEncoded: false)
        #expect(
            await eventually {
                log.sent.contains { call in
                    call.method == RPCMethod.agentFlowRules.name
                        && (try? call.params.decode(AgentFlowRulesParams.self))?.project == root
                }
            }
        )
    }
}

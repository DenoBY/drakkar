import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct AgentWorktreesTests {
    private static let machines: [HostEngine.Role] = [.userMac, .server]

    private static func add(_ name: String, under folder: URL, of stand: WorkspaceOnDevice) async throws -> URL {
        let copy = stand.repository.sibling("copies").appending(path: name, directoryHint: .isDirectory)
        let branch = "agent/\(name)"
        try await stand.repository.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            branch,
            copy.path(percentEncoded: false),
            in: folder
        )
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: PathKey.plain(stand.repository.url),
            name: name,
            branch: branch,
            base: "main",
            root: PathKey.plain(folder),
            createdBy: .subagent,
            paneID: WorkspaceOnDevice.agent
        )
        try await TestMarkers(git: TempRepository.client).write(marker, in: copy)
        return copy
    }

    private static func commit(_ text: String, as message: String, in folder: URL, of stand: WorkspaceOnDevice)
        async throws
    {
        try Data(text.utf8).write(to: folder.appending(path: "README.md"))
        try await stand.repository.git("commit", "--quiet", "-am", message, in: folder)
    }

    @Test(arguments: machines)
    func worktreesOfAgentsShowUnderTheirWorkspaceWithTheirWork(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        _ = try await Self.add("clean", under: stand.folder, of: stand)
        let working = try await Self.add("working", under: stand.folder, of: stand)
        try Data("shop\nmore\nlines\n".utf8).write(to: working.appending(path: "README.md"))
        let merged = try await Self.add("merged", under: stand.folder, of: stand)
        try await Self.commit("new\n", as: "Of the agent", in: merged, of: stand)
        try await Self.commit("new\n", as: "Squashed", in: stand.folder, of: stand)
        _ = try await Self.add("ofMain", under: stand.repository.url, of: stand)

        let listed = try await stand.projects.workspaces(of: stand.shop)
        #expect(listed.map(\.agentWorktrees) == [1, 3])
        let shown = try await stand.projects.agentWorktrees(under: stand.address)
        let byName = Dictionary(uniqueKeysWithValues: shown.map { ($0.name, $0) })
        #expect(byName.keys.sorted() == ["clean", "merged", "working"])
        #expect(byName["clean"]?.state == .clean)
        #expect(byName["merged"]?.state == .merged)
        let work = try #require(byName["working"])
        #expect([AgentWorktree.State.unmerged, .noAgentRunning].contains(work.state))
        #expect(work.additions == 2 && work.deletions == 0 && work.branch == "agent/working" && work.agentID == nil)
        let ofMain = try await stand.projects.agentWorktrees(under: .main(project: stand.shop))
        #expect(ofMain.map(\.name) == ["ofMain"])

        let address = WorkspaceAddress.agentWorktree(project: stand.shop, id: work.id)
        let files = try await HostChanges(client: stand.phone).list(of: address).files
        #expect(files.map(\.path) == ["README.md"])
        for change in [
            { try await stand.projects.rename(address, to: "x") },
            { _ = try await stand.projects.deleteFacts(of: address) },
        ] as [() async throws -> Void] {
            await #expect(throws: HostError.notFound) { try await change() }
        }
        let foreign: [WorkspaceAddress] = [
            .agentWorktree(project: stand.shop, id: "nobody"), .agentWorktree(project: ProjectID(), id: work.id),
        ]
        for address in foreign {
            await #expect(throws: HostError.notFound) {
                _ = try await HostChanges(client: stand.phone).list(of: address)
            }
        }
        await #expect(throws: HostError.notFound) {
            _ = try await stand.projects.agentWorktrees(under: .workspace(project: stand.shop, id: UUID()))
        }
    }

    @Test func worktreeWithATabOfAnAgentWorksAndAGoneOneIsMissing() async throws {
        let stand = try await WorkspaceOnDevice(role: .server)
        let copy = try await Self.add("busy", under: stand.folder, of: stand)
        let gone = try await Self.add("gone", under: stand.folder, of: stand)
        try FileManager.default.removeItem(at: gone)
        let workspace = AgentWorkspace(project: PathKey.plain(stand.repository.url), folder: PathKey.plain(copy))
        _ = try await stand.window.call(
            .agentPlace,
            AgentPlacement(agentID: WorkspaceOnDevice.agent, workspace: workspace)
        )
        let shown = try await stand.projects.agentWorktrees(under: stand.address)
        let states = Dictionary(uniqueKeysWithValues: shown.map { ($0.name, $0.state) })
        #expect(states == ["busy": .working, "gone": .missing])
        #expect(shown.first { $0.name == "busy" }?.agentID == WorkspaceOnDevice.agent)
    }

    @Test func manyAsksAtOnceReadOnce() async throws {
        let processes = RecordingProcesses()
        let stand = try await WorkspaceOnDevice(role: .server, processes: processes)
        _ = try await Self.add("one", under: stand.folder, of: stand)
        func counted() -> Int { processes.requests.count { $0.arguments.contains("--numstat") } }
        let before = counted()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask { _ = try await stand.projects.agentWorktrees(under: stand.address) }
            }
            try await group.waitForAll()
        }
        #expect(counted() - before == 1)
    }
}

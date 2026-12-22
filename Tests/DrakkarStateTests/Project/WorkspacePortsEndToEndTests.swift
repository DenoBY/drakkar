import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A port probe whose busy ports the test sets, so the blocks given depend only on the markers and it.
private final class BusyPorts: PortProbe, Sendable {
    let busy = Mutex<Set<Int>>([])

    func isFree(_ block: PortBlock) -> Bool {
        busy.withLock { busy in block.ports.allSatisfy { !busy.contains($0) } }
    }
}

/// Workspaces' blocks of ports on real repositories: given out by the real worktree manager through
/// `ProjectStore`, kept in the markers, read back after a relaunch and handed to panes, setup,
/// teardown and Drakkar's MCP tools.
@Suite("Workspace ports end to end", .serialized)
@MainActor
struct WorkspacePortsEndToEndTests {
    private static let block = PortBlockAllocator.standard.blockSize

    private func disk(
        _ repositories: [String] = ["alpha", "beta"],
        probe: BusyPorts = BusyPorts(),
        allocator: PortBlockAllocator = .standard
    ) async throws -> DiskWorkspaces {
        try await DiskWorkspaces(repositories: repositories, portProbe: probe, portAllocator: allocator)
    }

    private func marker(_ workspace: URL, _ disk: DiskWorkspaces) async throws -> DrakkarWorktreeMarker? {
        try await TestMarkers(git: disk.client).read(in: workspace)
    }

    /// The variables a new shell pane in `folder` starts with.
    private func paneEnvironment(in folder: URL, of project: ProjectStore) -> [String: String] {
        project.tabState.addTab(in: folder, kind: .shell, start: nil).orderedPanes.first?.command?.environment ?? [:]
    }

    /// A shell command that writes the workspace's name and ports into `file`.
    private static func record(into file: URL) -> String {
        #"printf '%s %s %s %s' "$DRAKKAR_WORKSPACE" "$PORT" "$DRAKKAR_PORT_BASE" "$DRAKKAR_PORT_COUNT" > '\#(file.path(percentEncoded: false))'"#
    }

    private static func expectApart(_ blocks: [PortBlock?], sourceLocation: SourceLocation = #_sourceLocation) {
        let given = blocks.compactMap(\.self)
        #expect(given.count == blocks.count, "every workspace holds a block", sourceLocation: sourceLocation)
        for (index, block) in given.enumerated() {
            #expect(PortBlockAllocator.standard.range.contains(block.base), sourceLocation: sourceLocation)
            #expect(PortBlockAllocator.standard.range.contains(block.last), sourceLocation: sourceLocation)
            #expect(block.base % Self.block == 0 && block.count == Self.block, sourceLocation: sourceLocation)
            for other in given[(index + 1)...] {
                #expect(!block.overlaps(other), "\(block.label) and \(other.label)", sourceLocation: sourceLocation)
            }
        }
    }

    // MARK: - Never overlapping

    @Test("Workspaces made at once in two projects hold blocks that never overlap, each kept in its marker")
    func parallelAcrossProjects() async throws {
        let disk = try await disk()
        let alpha = await disk.open(disk.repo("alpha"))
        let beta = await disk.open(disk.repo("beta"))
        async let inAlpha = alpha.creations.createWorkspaces(
            Array(repeating: NewWorkspaceRequest(agent: .shell), count: 4)
        )
        async let inBeta = beta.creations.createWorkspaces(
            Array(repeating: NewWorkspaceRequest(agent: .shell), count: 3)
        )
        let made = try (await inAlpha + inBeta).map { try $0.get() }
        #expect(made.count == 7)
        Self.expectApart(made.map(\.record.ports))
        #expect(Set(made.compactMap(\.record.ports?.base)) == Set((0..<7).map { 41000 + $0 * Self.block }))
        for workspace in made {
            #expect(try await marker(workspace.path, disk)?.ports == workspace.record.ports)
        }
        #expect(alpha.main.record.ports == nil && beta.main.record.ports == nil)
    }

    // MARK: - Occupied ports

    @Test("A block with a port in use is skipped, by a new workspace and by one made before ports")
    func occupiedPortsSkipped() async throws {
        let probe = BusyPorts()
        probe.busy.withLock { $0 = [41003] }
        let disk = try await disk(["alpha"], probe: probe)
        let alpha = await disk.open(disk.repo("alpha"))
        let first = try await disk.newWorkspace(in: alpha)
        #expect(first.record.ports == PortBlock(base: 41010, count: 10))

        let legacy = try await disk.newWorkspace(in: alpha)
        #expect(legacy.record.ports?.base == 41020)
        try await stripPorts(of: legacy.path, disk)
        probe.busy.withLock { $0 = [41003, 41029] }
        await disk.relaunch()
        let reopened = await disk.open(disk.repo("alpha"))
        let again = try #require(reopened.workspaces.first { $0.path == legacy.path })
        #expect(again.record.ports == PortBlock(base: 41030, count: 10))
        #expect(try await marker(legacy.path, disk)?.ports == again.record.ports)
    }

    // MARK: - Restart

    @Test("Blocks come back from the markers after a relaunch; a workspace made then takes none of them")
    func stableAcrossRelaunch() async throws {
        let disk = try await disk()
        let alpha = await disk.open(disk.repo("alpha"))
        let beta = await disk.open(disk.repo("beta"))
        _ = try await disk.newWorkspace(in: alpha)
        _ = try await disk.newWorkspace(in: beta)
        _ = try await disk.newWorkspace(in: alpha)
        let before = Dictionary(
            uniqueKeysWithValues: (alpha.workspaces + beta.workspaces).map {
                (PathKey.normalized($0.path), $0.record.ports)
            }
        )

        await disk.relaunch()
        let alphaAgain = await disk.open(disk.repo("alpha"))
        let betaAgain = await disk.open(disk.repo("beta"))
        let after = Dictionary(
            uniqueKeysWithValues: (alphaAgain.workspaces + betaAgain.workspaces).map {
                (PathKey.normalized($0.path), $0.record.ports)
            }
        )
        #expect(after == before)
        let next = try await disk.newWorkspace(in: betaAgain)
        Self.expectApart(Array(after.values) + [next.record.ports])
        #expect(next.record.ports?.base == 41030)
    }

    @Test("With workspaces inside the repositories, a project made after a relaunch skips another project's blocks")
    func inRepositoryAcrossRelaunch() async throws {
        let disk = try await disk()
        var settings = Settings()
        settings.worktreesFolder = ".worktrees"
        await disk.app.appSettings.save(settings)
        let alpha = await disk.open(disk.repo("alpha"))
        _ = await disk.open(disk.repo("beta"))
        let first = try await disk.newWorkspace(in: alpha)
        #expect(first.record.ports?.base == 41000)

        await disk.relaunch()
        _ = await disk.open(disk.repo("alpha"))
        let beta = await disk.open(disk.repo("beta"))
        let other = try await disk.newWorkspace(in: beta)
        Self.expectApart([first.record.ports, other.record.ports])
    }

    // MARK: - Workspaces made before ports

    @Test("A workspace made before ports gets a block once, kept across refreshes and a relaunch")
    func legacyGetsBlockOnce() async throws {
        let disk = try await disk(["alpha", "beta"])
        let alpha = await disk.open(disk.repo("alpha"))
        let beta = await disk.open(disk.repo("beta"))
        let kept = try await disk.newWorkspace(in: alpha)
        let legacy = try await disk.newWorkspace(in: alpha)
        let elsewhere = try await disk.newWorkspace(in: beta)
        try await stripPorts(of: legacy.path, disk)
        try await stripPorts(of: elsewhere.path, disk)

        await disk.relaunch()
        let alphaAgain = await disk.open(disk.repo("alpha"))
        let betaAgain = await disk.open(disk.repo("beta"))
        let given = try #require(alphaAgain.workspaces.first { $0.path == legacy.path }?.record.ports)
        let givenElsewhere = try #require(betaAgain.workspaces.first { $0.path == elsewhere.path }?.record.ports)
        Self.expectApart([kept.record.ports, given, givenElsewhere])
        #expect(try await marker(legacy.path, disk)?.ports == given)
        #expect(try await marker(elsewhere.path, disk)?.ports == givenElsewhere)

        await alphaAgain.refreshGit()
        #expect(alphaAgain.workspaces.first { $0.path == legacy.path }?.record.ports == given)
        await disk.relaunch()
        let third = await disk.open(disk.repo("alpha"))
        #expect(third.workspaces.first { $0.path == legacy.path }?.record.ports == given)
        #expect(try await marker(legacy.path, disk)?.ports == given)
    }

    @Test("A worktree without Drakkar's marker never gets a block; the main checkout neither")
    func noMarkerNoBlock() async throws {
        let disk = try await disk(["alpha"])
        let repo = disk.repo("alpha")
        try await disk.git("worktree", "add", "--quiet", "-b", "old-ws", ".worktrees/ws-7", in: repo)
        let alpha = await disk.open(repo)
        let old = try #require(alpha.workspaces.first { $0.folderName == "ws-7" })
        #expect(old.isWorkspace)
        await alpha.refreshGit()
        #expect(old.record.ports == nil)
        #expect(alpha.main.record.ports == nil)
        #expect(paneEnvironment(in: old.path, of: alpha)["PORT"] == nil)
        let next = try await disk.newWorkspace(in: alpha)
        #expect(next.record.ports?.base == 41000)
    }

    // MARK: - Panes, setup, teardown, MCP

    @Test("PORT, DRAKKAR_PORT_BASE and DRAKKAR_PORT_COUNT reach panes, setup, teardown and workspace_info")
    func environmentEverywhere() async throws {
        let disk = try await disk(["alpha"])
        let alpha = await disk.open(disk.repo("alpha"))
        let setupFile = disk.base.appending(path: "setup.txt")
        let teardownFile = disk.base.appending(path: "teardown.txt")
        #expect(
            alpha.settings.saveWorkspaceSettings(
                setup: Self.record(into: setupFile),
                teardown: Self.record(into: teardownFile),
                copy: []
            )
        )
        _ = try await disk.newWorkspace(in: alpha)
        let workspace = try await disk.newWorkspace(in: alpha)
        let ports = try #require(workspace.record.ports)
        #expect(ports.base == 41010)
        #expect(try String(contentsOf: setupFile, encoding: .utf8) == "ws-2 41010 41010 10")

        let environment = paneEnvironment(in: workspace.path, of: alpha)
        #expect(environment["PORT"] == "41010")
        #expect(environment["DRAKKAR_PORT_BASE"] == "41010")
        #expect(environment["DRAKKAR_PORT_COUNT"] == "10")
        let main = paneEnvironment(in: alpha.main.path, of: alpha)
        #expect(main["PORT"] == nil && main["DRAKKAR_PORT_BASE"] == nil && main["DRAKKAR_PORT_COUNT"] == nil)

        let broker = AgentWorkspaceBroker(app: disk.app)
        let agent = try #require(
            alpha.tabState.addTab(in: workspace.path, kind: .shell, start: nil).orderedPanes.first?.agentID
        )
        let info = try decode(await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent))
        #expect(info["ports"]?["base"]?.intValue == 41010)
        #expect(info["ports"]?["count"]?.intValue == 10)
        #expect(await disk.app.toolList(forAgent: agent).instructions?.contains("Its ports are 41010–41019") == true)
        let mainAgent = try #require(alpha.tabState.newTab(.shell).orderedPanes.first?.agentID)
        let mainInfo = try decode(
            await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: mainAgent)
        )
        #expect(mainInfo["ports"] == nil)
        let list = await broker.call(tool: DrakkarMCPTools.listWorkspaces, arguments: [:], agentID: mainAgent)
        #expect(list.text.contains(#""ports":"41010–41019""#))

        let review = disk.center.store(for: alpha)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        #expect(try String(contentsOf: teardownFile, encoding: .utf8) == "ws-2 41010 41010 10")
    }

    // MARK: - Exhaustion

    @Test("When no block is left a workspace is still made, without ports; a deleted workspace's block is given again")
    func exhaustion() async throws {
        let disk = try await disk(["alpha"], allocator: PortBlockAllocator(range: 41000...41019, blockSize: 10))
        let alpha = await disk.open(disk.repo("alpha"))
        let setupFile = disk.base.appending(path: "setup.txt")
        #expect(alpha.settings.saveWorkspaceSettings(setup: Self.record(into: setupFile), teardown: nil, copy: []))
        let first = try await disk.newWorkspace(in: alpha)
        let second = try await disk.newWorkspace(in: alpha)
        #expect([first.record.ports?.base, second.record.ports?.base] == [41000, 41010])

        let portless = try await disk.newWorkspace(in: alpha)
        #expect(portless.record.ports == nil)
        #expect(alpha.creations.error == nil)
        #expect(try await marker(portless.path, disk)?.ports == nil)
        #expect(try String(contentsOf: setupFile, encoding: .utf8) == "ws-3   ")
        #expect(paneEnvironment(in: portless.path, of: alpha)["PORT"] == nil)
        let broker = AgentWorkspaceBroker(app: disk.app)
        let agent = try #require(
            alpha.tabState.addTab(in: portless.path, kind: .shell, start: nil).orderedPanes.first?.agentID
        )
        let info = try decode(await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent))
        #expect(info["ports"] == nil)
        #expect(info["workspace"] == "ws-3")

        let review = disk.center.store(for: alpha)
        await review.finish.beginDelete(first)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        await alpha.refreshGit()
        #expect(!alpha.workspaces.contains { $0.path == first.path })
        let reused = try await disk.newWorkspace(in: alpha)
        #expect(reused.record.ports == PortBlock(base: 41000, count: 10))
        Self.expectApart([reused.record.ports, second.record.ports])
    }

    @Test("A deleted workspace waiting for Undo keeps its block: one made meanwhile takes another, Undo brings it back")
    func trashedKeepsBlock() async throws {
        let disk = try await disk(["alpha"])
        let alpha = await disk.open(disk.repo("alpha"))
        let deleted = try await disk.newWorkspace(in: alpha)
        let ports = try #require(deleted.record.ports)
        let review = disk.center.store(for: alpha)
        await review.finish.beginDelete(deleted)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            return
        }
        await alpha.refreshGit()
        let meanwhile = try await disk.newWorkspace(in: alpha)
        Self.expectApart([ports, meanwhile.record.ports])

        await review.finish.undoDelete(undo)
        await alpha.refreshGit()
        let back = try #require(
            alpha.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(deleted.path) }
        )
        #expect(back.record.ports == ports)
        #expect(try await marker(deleted.path, disk)?.ports == ports)
    }

    // MARK: - Helpers

    private func stripPorts(of workspace: URL, _ disk: DiskWorkspaces) async throws {
        let store = TestMarkers(git: disk.client)
        var marker = try #require(try await store.read(in: workspace))
        marker.ports = nil
        try await store.write(marker, in: workspace)
    }

    private func decode(_ result: MCPToolResult) throws -> JSONValue {
        #expect(!result.isError)
        return try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
    }
}

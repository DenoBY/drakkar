import DrakkarCore
import DrakkarServices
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
        try await WorktreeMarkerStore(git: disk.client).read(in: workspace)
    }

    /// The variables a new shell pane in `folder` starts with.
    private func paneEnvironment(in folder: URL, of project: ProjectStore) -> [String: String] {
        project.addTab(in: folder, kind: .shell, start: nil).orderedPanes.first?.command?.environment ?? [:]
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
        async let inAlpha = alpha.createWorkspaces(Array(repeating: NewWorkspaceRequest(agent: .shell), count: 4))
        async let inBeta = beta.createWorkspaces(Array(repeating: NewWorkspaceRequest(agent: .shell), count: 3))
        let made = try (await inAlpha + inBeta).map { try $0.get() }
        #expect(made.count == 7)
        Self.expectApart(made.map(\.ports))
        #expect(Set(made.compactMap(\.ports?.base)) == Set((0..<7).map { 41000 + $0 * Self.block }))
        for workspace in made {
            #expect(try await marker(workspace.path, disk)?.ports == workspace.ports)
        }
        #expect(alpha.main.ports == nil && beta.main.ports == nil)
    }

    @Test("A linked pair made beside an ordinary workspace gives each half its own block, seen in its panes and setup")
    func linkedPair() async throws {
        let disk = try await disk(["backend", "frontend"])
        let backend = await disk.open(disk.repo("backend"))
        let frontend = await disk.open(disk.repo("frontend"))
        let setups = disk.base.appending(path: "setups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: setups, withIntermediateDirectories: true)
        // One file per worktree folder: `backend` and `frontend` for the pair's halves, `ws-N` for the other.
        let command = #"""
            printf '%s %s %s %s %s' "$DRAKKAR_WORKSPACE" "$PORT" "$DRAKKAR_PORT_BASE" "$DRAKKAR_PORT_COUNT" \
            "${DRAKKAR_LINKED_BACKEND:-}${DRAKKAR_LINKED_FRONTEND:-}" > '\#(setups.path(percentEncoded: false))'"$(basename "$PWD")"
            """#
        let teardown = command.replacingOccurrences(of: #""$(basename"#, with: #"down-"$(basename"#)
        #expect(backend.saveWorkspaceSettings(setup: command, teardown: teardown, copy: []))
        #expect(frontend.saveWorkspaceSettings(setup: command, teardown: teardown, copy: []))
        let linkedRequest = NewWorkspaceRequest(
            branchType: "feature",
            branchName: "login",
            agent: .shell,
            alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"))]
        )
        async let linkedResult = backend.createLinkedWorkspace(linkedRequest)
        async let ordinaryResult = frontend.createWorkspace(NewWorkspaceRequest(agent: .shell))
        let (linked, ordinary) = (try await linkedResult.get(), try await ordinaryResult.get())
        await frontend.refreshGit()
        let otherHalf = try #require(frontend.workspaces.first { $0.linkID != nil })
        let link = try #require(disk.app.links.first)
        #expect(otherHalf.linkID == linked.linkID)
        Self.expectApart([linked.ports, otherHalf.ports, ordinary.ports])
        #expect(try await marker(linked.path, disk)?.ports == linked.ports)
        #expect(try await marker(otherHalf.path, disk)?.ports == otherHalf.ports)

        for (half, project) in [(linked, backend), (otherHalf, frontend)] {
            let ports = try #require(half.ports)
            let environment = paneEnvironment(in: half.path, of: project)
            #expect(environment["PORT"] == String(ports.base))
            #expect(environment["DRAKKAR_PORT_BASE"] == String(ports.base))
            #expect(environment["DRAKKAR_PORT_COUNT"] == String(ports.count))
            #expect(environment["DRAKKAR_WORKSPACE"] == link.name)
        }
        let read = { (name: String) in try String(contentsOf: setups.appending(path: name), encoding: .utf8) }
        let (backendPorts, frontendPorts) = (try #require(linked.ports), try #require(otherHalf.ports))
        let ordinaryPorts = try #require(ordinary.ports)
        let backendPath = WorkspaceEnvironment.path(of: link.members[0].worktree)
        let frontendPath = WorkspaceEnvironment.path(of: link.members[1].worktree)
        #expect(try read("backend") == "\(link.name) \(backendPorts.base) \(backendPorts.base) 10 \(frontendPath)")
        #expect(try read("frontend") == "\(link.name) \(frontendPorts.base) \(frontendPorts.base) 10 \(backendPath)")
        #expect(
            try read(ordinary.folderName) == "\(ordinary.folderName) \(ordinaryPorts.base) \(ordinaryPorts.base) 10 "
        )

        let review = disk.center.store(for: backend)
        await review.beginDelete(linked)
        await review.runLinkedDelete(.deleteBoth, choice: try review.deleteDialog().defaultChoice)
        #expect(!disk.exists(setups.appending(path: "down-backend")))
        await disk.app.trash.purgeWaiting()
        // Delete both drops the link before the first step, so teardown names no other member; at the purge
        // each runs in its own repository's folder, still named after it.
        let (backendDown, frontendDown) = (try read("down-backend"), try read("down-frontend"))
        #expect(backendDown == "\(link.name) \(backendPorts.base) \(backendPorts.base) 10 ")
        #expect(frontendDown == "\(link.name) \(frontendPorts.base) \(frontendPorts.base) 10 ")
    }

    @Test("An approved repository setup in a linked pair sees the link's name, the other half and its own ports")
    func linkedApprovedSetup() async throws {
        let disk = try await disk(["backend", "frontend"])
        let setups = disk.base.appending(path: "setups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: setups, withIntermediateDirectories: true)
        let command = #"""
            printf '%s %s %s' "$DRAKKAR_WORKSPACE" "$PORT" "${DRAKKAR_LINKED_BACKEND:-}${DRAKKAR_LINKED_FRONTEND:-}" > '\#(setups.path(percentEncoded: false))'"$(basename "$PWD")"
            """#
        let json = try #require(String(bytes: try JSONEncoder().encode(["setup": command]), encoding: .utf8))
        for name in ["backend", "frontend"] {
            try disk.write(".drakkar/workspace.json", json, in: disk.repo(name))
        }
        let backend = await disk.open(disk.repo("backend"))
        let frontend = await disk.open(disk.repo("frontend"))
        let linked = try await backend.createLinkedWorkspace(
            NewWorkspaceRequest(agent: .shell, alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"))])
        ).get()
        await frontend.refreshGit()
        let otherHalf = try #require(frontend.workspaces.first { $0.linkID != nil })
        let link = try #require(disk.app.links.first)
        #expect(!disk.exists(setups.appending(path: "backend")))
        await backend.approveSetup(hash: try #require(backend.setupApproval).hash)
        await frontend.approveSetup(hash: try #require(frontend.setupApproval).hash)

        let read = { (name: String) in try String(contentsOf: setups.appending(path: name), encoding: .utf8) }
        let (backendPorts, frontendPorts) = (try #require(linked.ports), try #require(otherHalf.ports))
        let (backendSetup, frontendSetup) = (try read("backend"), try read("frontend"))
        #expect(
            backendSetup
                == "\(link.name) \(backendPorts.base) \(WorkspaceEnvironment.path(of: link.members[1].worktree))"
        )
        #expect(
            frontendSetup
                == "\(link.name) \(frontendPorts.base) \(WorkspaceEnvironment.path(of: link.members[0].worktree))"
        )
    }

    // MARK: - Occupied ports

    @Test("A block with a port in use is skipped, by a new workspace and by one made before ports")
    func occupiedPortsSkipped() async throws {
        let probe = BusyPorts()
        probe.busy.withLock { $0 = [41003] }
        let disk = try await disk(["alpha"], probe: probe)
        let alpha = await disk.open(disk.repo("alpha"))
        let first = try await disk.newWorkspace(in: alpha)
        #expect(first.ports == PortBlock(base: 41010, count: 10))

        let legacy = try await disk.newWorkspace(in: alpha)
        #expect(legacy.ports?.base == 41020)
        try await stripPorts(of: legacy.path, disk)
        probe.busy.withLock { $0 = [41003, 41029] }
        await disk.relaunch()
        let reopened = await disk.open(disk.repo("alpha"))
        let again = try #require(reopened.workspaces.first { $0.path == legacy.path })
        #expect(again.ports == PortBlock(base: 41030, count: 10))
        #expect(try await marker(legacy.path, disk)?.ports == again.ports)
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
            uniqueKeysWithValues: (alpha.workspaces + beta.workspaces).map { (PathKey.normalized($0.path), $0.ports) }
        )

        await disk.relaunch()
        let alphaAgain = await disk.open(disk.repo("alpha"))
        let betaAgain = await disk.open(disk.repo("beta"))
        let after = Dictionary(
            uniqueKeysWithValues: (alphaAgain.workspaces + betaAgain.workspaces).map {
                (PathKey.normalized($0.path), $0.ports)
            }
        )
        #expect(after == before)
        let next = try await disk.newWorkspace(in: betaAgain)
        Self.expectApart(Array(after.values) + [next.ports])
        #expect(next.ports?.base == 41030)
    }

    @Test("With workspaces inside the repositories, a project made after a relaunch skips another project's blocks")
    func inRepositoryAcrossRelaunch() async throws {
        let disk = try await disk()
        var settings = Settings()
        settings.worktreesFolder = ".worktrees"
        await disk.app.saveSettings(settings)
        let alpha = await disk.open(disk.repo("alpha"))
        _ = await disk.open(disk.repo("beta"))
        let first = try await disk.newWorkspace(in: alpha)
        #expect(first.ports?.base == 41000)

        await disk.relaunch()
        _ = await disk.open(disk.repo("alpha"))
        let beta = await disk.open(disk.repo("beta"))
        let other = try await disk.newWorkspace(in: beta)
        Self.expectApart([first.ports, other.ports])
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
        let given = try #require(alphaAgain.workspaces.first { $0.path == legacy.path }?.ports)
        let givenElsewhere = try #require(betaAgain.workspaces.first { $0.path == elsewhere.path }?.ports)
        Self.expectApart([kept.ports, given, givenElsewhere])
        #expect(try await marker(legacy.path, disk)?.ports == given)
        #expect(try await marker(elsewhere.path, disk)?.ports == givenElsewhere)

        await alphaAgain.refreshGit()
        #expect(alphaAgain.workspaces.first { $0.path == legacy.path }?.ports == given)
        await disk.relaunch()
        let third = await disk.open(disk.repo("alpha"))
        #expect(third.workspaces.first { $0.path == legacy.path }?.ports == given)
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
        #expect(old.ports == nil)
        #expect(alpha.main.ports == nil)
        #expect(paneEnvironment(in: old.path, of: alpha)["PORT"] == nil)
        let next = try await disk.newWorkspace(in: alpha)
        #expect(next.ports?.base == 41000)
    }

    // MARK: - Panes, setup, teardown, MCP

    @Test("PORT, DRAKKAR_PORT_BASE and DRAKKAR_PORT_COUNT reach panes, setup, teardown and workspace_info")
    func environmentEverywhere() async throws {
        let disk = try await disk(["alpha"])
        let alpha = await disk.open(disk.repo("alpha"))
        let setupFile = disk.base.appending(path: "setup.txt")
        let teardownFile = disk.base.appending(path: "teardown.txt")
        #expect(
            alpha.saveWorkspaceSettings(
                setup: Self.record(into: setupFile),
                teardown: Self.record(into: teardownFile),
                copy: []
            )
        )
        _ = try await disk.newWorkspace(in: alpha)
        let workspace = try await disk.newWorkspace(in: alpha)
        let ports = try #require(workspace.ports)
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
            alpha.addTab(in: workspace.path, kind: .shell, start: nil).orderedPanes.first?.agentID
        )
        let info = try decode(await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent))
        #expect(info["ports"]?["base"]?.intValue == 41010)
        #expect(info["ports"]?["count"]?.intValue == 10)
        #expect(await broker.instructions(forAgent: agent)?.contains("Its ports are 41010–41019") == true)
        let mainAgent = try #require(alpha.newTab(.shell).orderedPanes.first?.agentID)
        let mainInfo = try decode(
            await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: mainAgent)
        )
        #expect(mainInfo["ports"] == nil)
        let list = await broker.call(tool: DrakkarMCPTools.listWorkspaces, arguments: [:], agentID: mainAgent)
        #expect(list.text.contains(#""ports":"41010–41019""#))

        let review = disk.center.store(for: alpha)
        await review.beginDelete(workspace)
        await review.runDelete(choice: try review.deleteDialog().defaultChoice)
        await disk.app.trash.purgeWaiting()
        #expect(try String(contentsOf: teardownFile, encoding: .utf8) == "ws-2 41010 41010 10")
    }

    // MARK: - Exhaustion

    @Test("When no block is left a workspace is still made, without ports; a deleted workspace's block is given again")
    func exhaustion() async throws {
        let disk = try await disk(["alpha"], allocator: PortBlockAllocator(range: 41000...41019, blockSize: 10))
        let alpha = await disk.open(disk.repo("alpha"))
        let setupFile = disk.base.appending(path: "setup.txt")
        #expect(alpha.saveWorkspaceSettings(setup: Self.record(into: setupFile), teardown: nil, copy: []))
        let first = try await disk.newWorkspace(in: alpha)
        let second = try await disk.newWorkspace(in: alpha)
        #expect([first.ports?.base, second.ports?.base] == [41000, 41010])

        let portless = try await disk.newWorkspace(in: alpha)
        #expect(portless.ports == nil)
        #expect(alpha.workspaceError == nil)
        #expect(try await marker(portless.path, disk)?.ports == nil)
        #expect(try String(contentsOf: setupFile, encoding: .utf8) == "ws-3   ")
        #expect(paneEnvironment(in: portless.path, of: alpha)["PORT"] == nil)
        let broker = AgentWorkspaceBroker(app: disk.app)
        let agent = try #require(
            alpha.addTab(in: portless.path, kind: .shell, start: nil).orderedPanes.first?.agentID
        )
        let info = try decode(await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: agent))
        #expect(info["ports"] == nil)
        #expect(info["workspace"] == "ws-3")

        let review = disk.center.store(for: alpha)
        await review.beginDelete(first)
        await review.runDelete(choice: try review.deleteDialog().defaultChoice)
        await disk.app.trash.purgeWaiting()
        await alpha.refreshGit()
        #expect(!alpha.workspaces.contains { $0.path == first.path })
        let reused = try await disk.newWorkspace(in: alpha)
        #expect(reused.ports == PortBlock(base: 41000, count: 10))
        Self.expectApart([reused.ports, second.ports])
    }

    @Test("A deleted workspace waiting for Undo keeps its block: one made meanwhile takes another, Undo brings it back")
    func trashedKeepsBlock() async throws {
        let disk = try await disk(["alpha"])
        let alpha = await disk.open(disk.repo("alpha"))
        let deleted = try await disk.newWorkspace(in: alpha)
        let ports = try #require(deleted.ports)
        let review = disk.center.store(for: alpha)
        await review.beginDelete(deleted)
        await review.runDelete(choice: try review.deleteDialog().defaultChoice)
        guard case .deleted(_, _, _, _, let undo?) = review.notice else {
            Issue.record("expected a deleted notice with Undo, got \(String(describing: review.notice))")
            return
        }
        await alpha.refreshGit()
        let meanwhile = try await disk.newWorkspace(in: alpha)
        Self.expectApart([ports, meanwhile.ports])

        await review.undoDelete(undo)
        await alpha.refreshGit()
        let back = try #require(
            alpha.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(deleted.path) }
        )
        #expect(back.ports == ports)
        #expect(try await marker(deleted.path, disk)?.ports == ports)
    }

    // MARK: - Helpers

    private func stripPorts(of workspace: URL, _ disk: DiskWorkspaces) async throws {
        let store = WorktreeMarkerStore(git: disk.client)
        var marker = try #require(try await store.read(in: workspace))
        marker.ports = nil
        try await store.write(marker, in: workspace)
    }

    private func decode(_ result: MCPToolResult) throws -> LSPAny {
        #expect(!result.isError)
        return try JSONDecoder().decode(LSPAny.self, from: Data(result.text.utf8))
    }
}

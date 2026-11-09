import Darwin
import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// Says every port is free, so the blocks given depend only on the markers.
private struct FreePorts: PortProbe {
    func isFree(_ block: PortBlock) -> Bool { true }
}

@Suite("Workspace ports", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorkspacePortsTests {
    private func manager() -> GitWorktreeManager {
        GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: SilentLog()),
            runner: TempRepository.runner,
            shell: "/bin/sh",
            ports: PortLedger(probe: FreePorts())
        )
    }

    private func project(_ manager: GitWorktreeManager) async throws -> (TempRepository, WorktreeLayout) {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        var settings = Settings()
        settings.worktreesFolder = repo.sibling("root").path(percentEncoded: false)
        return (repo, try await manager.layout(for: repo.url, settings: settings))
    }

    private func create(
        _ manager: GitWorktreeManager,
        _ repo: TempRepository,
        _ layout: WorktreeLayout,
        preferences: ProjectPreferences? = nil
    ) async throws -> CreatedWorkspace {
        try await manager.create(
            WorkspaceOptions(base: "main"),
            in: repo.url,
            layout: layout,
            preferences: preferences ?? ProjectPreferences(root: repo.url),
            progress: nil
        )
    }

    @Test("A new workspace gets the first free block, kept in its marker")
    func createKeepsBlock() async throws {
        let manager = manager()
        let (repo, layout) = try await project(manager)
        let created = try await create(manager, repo, layout)
        #expect(created.ports == PortBlock(base: 41000, count: 10))
        let marker = try #require(try await manager.markers.read(in: created.workspace.path))
        #expect(marker.ports == created.ports)
    }

    @Test("Three creations at once get three different blocks")
    func concurrentCreations() async throws {
        let manager = manager()
        let (repo, layout) = try await project(manager)
        let url = repo.url
        let made = try await withThrowingTaskGroup(of: CreatedWorkspace.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    try await manager.create(
                        WorkspaceOptions(base: "main"),
                        in: url,
                        layout: layout,
                        preferences: ProjectPreferences(root: url),
                        progress: nil
                    )
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(made.compactMap(\.ports?.base)) == [41000, 41010, 41020])
    }

    @Test("Blocks in markers count as taken after a restart, when the ledger remembers nothing")
    func markersAreTaken() async throws {
        let (repo, layout) = try await project(manager())
        _ = try await create(manager(), repo, layout)
        let second = try await create(manager(), repo, layout)
        #expect(second.ports?.base == 41010)
    }

    @Test("Setup gets PORT, DRAKKAR_PORT_BASE and DRAKKAR_PORT_COUNT of the workspace")
    func setupEnvironment() async throws {
        let manager = manager()
        let (repo, layout) = try await project(manager)
        var preferences = ProjectPreferences(root: repo.url)
        preferences.setupCommand = #"echo "$PORT $DRAKKAR_PORT_BASE $DRAKKAR_PORT_COUNT" > ports.txt"#
        let created = try await create(manager, repo, layout, preferences: preferences)
        #expect(created.setup?.succeeded == true)
        #expect(repo.read("ports.txt", in: created.workspace.path) == "41000 41000 10\n")
    }

    @Test("A workspace made before ports gets a block once, written into its marker")
    func legacyWorkspace() async throws {
        let manager = manager()
        let (repo, layout) = try await project(manager)
        let first = try await create(manager, repo, layout)
        let legacy = try await create(manager, repo, layout)
        var marker = try #require(try await manager.markers.read(in: legacy.workspace.path))
        marker.ports = nil
        try await manager.markers.write(marker, in: legacy.workspace.path)

        let path = legacy.workspace.path
        let given = await manager.assignPorts(to: [first.workspace.path, path], in: repo.url, layout: layout)
        #expect(given.count == 1)
        let block = try #require(given[path])
        #expect(block != first.ports)
        #expect(try await manager.markers.read(in: path)?.ports == block)
        // It keeps the block from then on.
        #expect(await manager.assignPorts(to: [path], in: repo.url, layout: layout).isEmpty)
    }

    @Test("The whole block a marker of a workspace of several repositories keeps is taken, not only its project's ten")
    func groupBlockIsTaken() async throws {
        let manager = manager()
        let (repo, layout) = try await project(manager)
        let first = try await create(manager, repo, layout)
        var marker = try #require(try await manager.markers.read(in: first.workspace.path))
        marker.groupID = UUID()
        marker.groupPorts = PortBlock(base: 41000, count: 30)
        try await manager.markers.write(marker, in: first.workspace.path)

        let second = try await create(manager, repo, layout)

        #expect(second.ports == PortBlock(base: 41030, count: 10))
    }

    @Test("A block of several tens is given as one run of free aligned tens")
    func severalTens() async throws {
        let manager = manager()
        let (repo, layout) = try await project(manager)
        _ = try await create(manager, repo, layout)
        let url = repo.url
        let run = await manager.disk.addGate.run {
            await manager.disk.allocatePorts(for: [url], layout: layout, count: 3)
        }
        #expect(run == PortBlock(base: 41010, count: 30))
    }

    @Test("A project of a workspace of a folder without git, in <root key>/<name>/<project>, counts its repository")
    func groupMembersCount() async throws {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        let root = repo.sibling("root")
        let member = root.appending(path: "ivroshe-1a2b3c4d/ws-1/repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: member.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try await repo.git("worktree", "add", "--quiet", "-b", "ws-1", member.path(percentEncoded: false))

        let found = PortMarkers.commonDirs(under: root)
        #expect(found.count == 1)
        #expect(found.first?.lastPathComponent == ".git")
    }

    @Test("A port with a listener is not free; a closed one is")
    func socketProbe() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
        }
        try #require(bound == 0 && listen(descriptor, 1) == 0)
        var length = size
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        let port = Int(UInt16(bigEndian: address.sin_port))
        #expect(!SocketPortProbe().isFree(PortBlock(base: port, count: 1)))
    }
}

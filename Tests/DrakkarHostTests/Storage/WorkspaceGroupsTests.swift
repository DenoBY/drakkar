import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The workspaces of several repositories a host keeps: changed record by record, kept in a server's own file, and
/// told to the other clients.
@Suite("The workspace groups of a host", .hangGuard)
struct WorkspaceGroupsTests {
    private static func group(_ name: String, id: UUID = UUID()) -> WorkspaceGroup {
        WorkspaceGroup(
            id: id,
            name: name,
            branch: "drakkar/\(name)",
            root: URL(filePath: "/srv/shop/", directoryHint: .isDirectory),
            folder: URL(filePath: "/srv/shop/.worktrees/\(name)/", directoryHint: .isDirectory),
            members: []
        )
    }

    private static func client(of host: InProcessHost, id: String) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: id, name: id),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        return client
    }

    @Test("A change puts a record in place of its own or after the rest, and drops what it removes")
    func applied() {
        let first = Self.group("ws-1")
        let second = Self.group("ws-2")
        var renamed = first
        renamed.name = "cart"
        let groups = WorkspaceGroupsChange(put: [second, renamed]).applied(to: [first])
        #expect(groups.map(\.name) == ["cart", "ws-2"])
        #expect(WorkspaceGroupsChange(removed: [first.id]).applied(to: groups) == [second])
        #expect(WorkspaceGroupsChange(put: [first], removed: [first.id]).applied(to: []).isEmpty)
    }

    @Test("A server keeps them in a file of its own, 0600, read again by the next host; none left removes it")
    func serverFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "groups-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = WorkspaceGroupsFile(folder: folder, log: DrakkarLog.silent)
        let kept = [Self.group("ws-1"), Self.group("ws-2")]
        await file.saveGroups(kept)
        let path = folder.appending(path: WorkspaceGroupsFile.fileName).path(percentEncoded: false)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(await WorkspaceGroupsFile(folder: folder, log: DrakkarLog.silent).loadGroups() == kept)
        await file.saveGroups([])
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test("A broken file is set aside, one of a newer build left as it is")
    func brokenAndNewer() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "groups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: WorkspaceGroupsFile.fileName)
        try Data("{ broken".utf8).write(to: file)
        #expect(await WorkspaceGroupsFile(folder: folder, log: DrakkarLog.silent).loadGroups().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        let newer = Data(#"{"version": 99, "workspaceGroups": []}"#.utf8)
        try newer.write(to: file)
        let store = WorkspaceGroupsFile(folder: folder, log: DrakkarLog.silent)
        #expect(await store.loadGroups().isEmpty)
        await store.saveGroups([Self.group("ws-1")])
        #expect(try Data(contentsOf: file) == newer)
    }

    @Test("A client's change is the host's and is told to another client by the record's id")
    func toldToOthers() async throws {
        let host = InProcessHost()
        let mine = try await Self.client(of: host, id: "mine")
        let other = try await Self.client(of: host, id: "other")
        let groups = HostWorkspaceGroups(client: mine)
        let theirs = HostWorkspaceGroups(client: other)
        var told = theirs.changes().makeAsyncIterator()
        // Following starts with "anything may have changed".
        #expect(await told.next() == .some(nil))
        let group = Self.group("ws-1")
        groups.keep(group)
        await groups.flush()
        #expect(await told.next() == .some(group.id))
        #expect(await theirs.load() == [group])
        groups.forget(group.id)
        await groups.flush()
        #expect(await told.next() == .some(group.id))
        #expect(await theirs.load() == [])
        await mine.disconnect()
        await other.disconnect()
    }
}

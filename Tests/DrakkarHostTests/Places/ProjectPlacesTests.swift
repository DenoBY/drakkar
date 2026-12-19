import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// A path a window names lies in its project's places by its text with `..` taken out, whichever way it is written;
/// a host just started knows the places it keeps on its disk.
@Suite(.hangGuard)
struct ProjectPlacesTests {
    @Test func aPathCountsByItsTextAndDotDotThroughALinkByWhereTheSystemClimbs() async throws {
        let temp = try TempFolder()
        let project = try temp.folder("project")
        let elsewhere = try temp.folder("elsewhere")
        try FileManager.default.createSymbolicLink(
            at: project.appending(path: "linked"),
            withDestinationURL: elsewhere
        )
        let places = ProjectPlaces(layout: { _ in nil }, worktrees: { _ in [] }, groups: { _ in [] })
        let root = PathKey.plain(project)
        let inside = [
            root, root + "/", root + "/linked/secret.txt", root + "/linked", root + "//a//b.txt", root + "/a/",
            root + "/./a", root + "/a/../b.txt",
        ]
        let outside = [
            root + "/..", root + "/../", root + "/a/../..", root + "/a/../../elsewhere/x", root + "//..//elsewhere",
            root + "/linked/..", root + "/linked/../x", root + "-other/x", "project/a.txt", "./a", "~/a", "",
        ]

        #expect(try await places.inside(inside, of: root) == inside.map { _ in true })
        for path in outside {
            #expect(try await places.inside([path], of: root) == [false], "\(path)")
        }
        #expect(try await places.inside([root + "/a"], of: nil) == [false])
    }

    @Test func aHostJustStartedServesTheWorkspacesOfSeveralRepositoriesItKeepsForAFolder() async throws {
        let temp = try TempFolder()
        let data = temp.url.appending(path: "data", directoryHint: .isDirectory)
        let root = try temp.folder("shop")
        let folder = try temp.folder("worktrees/shop-1a2b/ws-1")
        let readme = try temp.write("api\n", to: "worktrees/shop-1a2b/ws-1/api/README.md")
        let beside = try temp.write("beside\n", to: "worktrees/shop-1a2b/beside.txt")
        let group = WorkspaceGroup(
            name: "ws-1",
            branch: "ws-1",
            root: root,
            folder: folder,
            members: [
                WorkspaceGroup.Member(
                    project: root.appending(path: "api", directoryHint: .isDirectory),
                    worktree: folder.appending(path: "api", directoryHint: .isDirectory),
                    base: "main"
                )
            ]
        )
        let before = InProcessHost(storage: .inFolder(data, log: .silent))
        let keeper = try await Self.client(of: before)
        let records = HostWorkspaceGroups(client: keeper)
        records.keep(group)
        await records.flush()
        await keeper.disconnect()
        let kept = WorkspaceGroupsFile(folder: data, log: .silent)
        #expect(await eventually { await kept.loadGroups() == [group] })

        // Started again over the same data folder, and told of no layout.
        let after = InProcessHost(storage: .inFolder(data, log: .silent))
        let client = try await Self.client(of: after)
        let files = HostProjectFiles(client: client).serving(project: root)
        let project = PathKey.plain(root)

        #expect(try await files.read(readme) == Data("api\n".utf8))
        let member = PathKey.plain(folder) + "/api"
        let servers = HostLanguageServers(client: client)
        _ = try await servers.hasProjectIndex(language: "fake", root: member, project: project)
        await #expect(throws: ProjectFilesError.outsideProject(beside.path(percentEncoded: false))) {
            try await files.read(beside)
        }
        await client.disconnect()
    }

    private static func client(of host: InProcessHost) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "places", name: "places"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        return client
    }
}

import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// `sessions.list` on a server lists a workspace's sessions in the folder named after its id, where a move lays them,
/// as running in the workspace where it is now.
@Suite("Sessions a move laid by a workspace's id")
struct MovedSessionsTests {
    private static let session = "7a1d2c3e-0000-4000-8000-000000000002"

    /// A workspace at `root/ws` whose `.git` names a gitdir with its marker, and a transcript of it in the folder of
    /// its id, written on the Mac it came from.
    private struct Machine {
        let root: URL
        let workspace: URL
        let claude: ClaudeFolders
        let id = UUID()

        init() throws {
            root = try LocalDisk().makeFolder(named: "drakkar-moved-sessions")
            workspace = root.appending(path: "ws", directoryHint: .isDirectory)
            claude = ClaudeFolders(root: root.appending(path: "claude", directoryHint: .isDirectory))
            let gitdir = root.appending(path: "repo/.git/worktrees/ws", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: gitdir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try Data("gitdir: \(gitdir.path(percentEncoded: false))\n".utf8)
                .write(to: workspace.appending(path: ".git"))
            let marker = DrakkarWorktreeMarker(
                id: id,
                projectRoot: root.appending(path: "repo").path(percentEncoded: false),
                name: "ws",
                branch: "ws",
                base: "main"
            )
            try marker.encoded().write(to: gitdir.appending(path: DrakkarWorktreeMarker.fileName))
            let folder = claude.projects.appending(path: ProjectFolderName.workspace(id), directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let line =
                #"{"type":"user","uuid":"u1","timestamp":"2026-11-09T10:00:00.000Z","cwd":"/Users/me/sundial-ws/ws","#
                + #""sessionId":"\#(MovedSessionsTests.session)","message":{"role":"user","content":"Move me"}}"#
                + "\n"
            try Data(line.utf8).write(to: folder.appending(path: "\(MovedSessionsTests.session).jsonl"))
        }

        func sessions(byWorkspaceID: Bool) async -> [SessionSummary] {
            let store = ClaudeSessions(
                home: claude,
                watcher: NoFolderWatcher(),
                follower: WatchedFileFollower(watcher: NoFolderWatcher()),
                byWorkspaceID: byWorkspaceID
            )
            return await store.sessions(in: SessionScope(directories: [workspace]))
        }
    }

    @Test("A server lists them in the workspace; a Mac, whose agents name folders by path, does not look there")
    func listedOnAServer() async throws {
        let machine = try Machine()
        defer { try? FileManager.default.removeItem(at: machine.root) }
        let listed = await machine.sessions(byWorkspaceID: true)
        #expect(listed.map(\.id) == [Self.session])
        #expect(listed.first?.cwd == machine.workspace)
        #expect(await machine.sessions(byWorkspaceID: false).isEmpty)
    }
}

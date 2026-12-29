import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The modes of moved session files", .hangGuard)
struct SessionMoverModeTests {
    private static let session = "7a1d2c3e-0000-4000-8000-000000000003"

    private struct Fixture {
        let temp: TempFolder
        let folders: MoveFolders
        let platform = InProcessHost.systemPlatform
        let workspaceID = UUID()

        init() throws {
            temp = try TempFolder()
            folders = MoveFolders(root: temp.url.appending(path: "moves", directoryHint: .isDirectory))
        }

        var claude: ClaudeFolders {
            ClaudeFolders(root: temp.url.appending(path: "claude", directoryHint: .isDirectory))
        }

        var sessionsFolder: URL {
            claude.projects.appending(path: ProjectFolderName.workspace(workspaceID), directoryHint: .isDirectory)
        }

        var mover: SessionMover {
            SessionMover(
                agents: [(.claude, ClaudeSessionMoving(home: claude, byWorkspaceID: true) { [] })],
                folders: folders,
                gates: TurnGates<UUID>(),
                platform: platform
            )
        }

        var workspace: URL { temp.url.appending(path: "ws", directoryHint: .isDirectory) }
    }

    private static func mode(of file: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        return try #require(attributes[.posixPermissions] as? Int)
    }

    @Test("A transcript is packed without its setuid, setgid and sticky bits")
    func exportDropsSpecialBits() async throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.sessionsFolder, withIntermediateDirectories: true)
        let transcript = fixture.sessionsFolder.appending(path: "\(Self.session).jsonl")
        try Data("{}\n".utf8).write(to: transcript)
        try FileManager.default.setAttributes([.posixPermissions: 0o4755], ofItemAtPath: transcript.path)
        let move = UUID()

        _ = try await fixture.mover.export(move, workspace: fixture.workspace, workspaceID: fixture.workspaceID)

        let reader = try MovePackReader(at: fixture.folders.part(.sessions, of: move))
        let entry = try #require(try reader.next())
        #expect(entry.mode == 0o755)
    }

    @Test("A transcript from the other machine is laid without its setuid, setgid and sticky bits")
    func importDropsSpecialBits() async throws {
        let fixture = try Fixture()
        let source = fixture.temp.url.appending(path: "source.jsonl")
        try Data("{}\n".utf8).write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
        let entry = try #require(try MoveSnapshot.fileEntry(source, sha256: fixture.platform.sha256))
        let move = UUID()
        try fixture.folders.make(move)
        let writer = try MovePackWriter(at: fixture.folders.part(.sessions, of: move), sha256: fixture.platform.sha256)
        try writer.add(.file, path: "claude/\(Self.session).jsonl", mode: 0o6755, file: source)
        _ = writer.finish()

        let laid = try await fixture.mover.import(
            move,
            workspace: fixture.workspace,
            workspaceID: fixture.workspaceID,
            parts: [
                MovedAgentSessions(
                    agent: .claude,
                    sessions: [MovedSession(id: Self.session)],
                    files: ["\(Self.session).jsonl": entry]
                )
            ]
        )

        let transcript = try #require(laid.transcripts[Self.session])
        #expect(try Self.mode(of: transcript) == 0o755)
    }
}

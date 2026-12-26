import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Codex on a host")
struct CodexHostAdapterTests {
    @Test("A session can go on while its file is there")
    func transcript() async throws {
        let folder = try TempFolder()
        let session = CodexHookSamples.session
        try folder.write("{}", to: "sessions/2026/12/26/rollout-2026-12-26T03-06-15-\(session).jsonl")
        let sessions = Self.sessions(in: folder.url)
        #expect(await sessions.hasTranscript(ofSession: session) == true)
        #expect(await sessions.hasTranscript(ofSession: CodexHookSamples.subagent) == false)
        let none = Self.sessions(in: folder.url.appending(path: "none"))
        #expect(await none.hasTranscript(ofSession: session) == false)
    }

    private static func sessions(in folder: URL) -> CodexSessions {
        let server = CodexShortServer(program: { nil }, processes: NoProgramRunner())
        return CodexSessions(
            folders: CodexFolders(root: folder),
            threads: CodexThreads(server: server, log: nil),
            watcher: nil,
            follower: WatchedFileFollower(watcher: PollingWatcher())
        )
    }

    @Test("The adapter follows only the socket its own start of the pane makes")
    func address() {
        let sockets = CodexSockets(
            temporary: FileManager.default.temporaryDirectory,
            support: FileManager.default.temporaryDirectory
        )
        let adapter = CodexHostAdapter(
            folders: CodexFolders(environment: [:], home: "/Users/dev"),
            sockets: sockets,
            dialer: NoServer(),
            processes: NoProgramRunner(),
            program: { nil }
        )
        #expect(adapter.liveSource(at: "/tmp/other.sock", ofPane: "pane-1") == nil)
        #expect(adapter.liveSource(at: sockets.path(forPane: "pane-2"), ofPane: "pane-1") == nil)
        #expect(adapter.liveSource(at: sockets.path(forPane: "pane-1"), ofPane: "pane-1") != nil)
        #expect(adapter.liveSourceAddress(ofPane: "pane-1") == sockets.path(forPane: "pane-1"))
    }

    private struct NoServer: CodexServerDialing {
        func connect(to path: String) async throws -> any CodexByteLink { throw CodexWireError.closed }
    }
}

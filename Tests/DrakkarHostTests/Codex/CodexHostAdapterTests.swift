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

    @Test("Its models are those of Codex's own picker, by all pages, and its default; a silent one tells none")
    func modelsToldByProgram() async throws {
        let folder = try TempFolder()
        let program = try folder.writeProgram(
            #"""
            #!/bin/bash
            while IFS= read -r line; do
              id=$(sed -nE 's/.*"id":([0-9]+).*/\1/p' <<<"$line")
              case "$line" in
                *'"cursor":"1"'*) told='{"data":[{"model":"m-1","isDefault":true}],"nextCursor":null}' ;;
                *'"includeLayers":true'*) told='{"config":{},"layers":[]}' ;;
                *'"cursor"'*)
                  shown='{"model":"m-2","displayName":"M 2","hidden":false}'
                  told='{"data":['$shown',{"model":"m-0","displayName":"Old","hidden":true}],"nextCursor":"1"}' ;;
                *) told='{}' ;;
              esac
              [ -z "$id" ] || printf '{"id":%s,"result":%s}\n' "$id" "$told"
            done
            """#,
            to: "codex"
        )
        let silent = try folder.writeProgram("#!/bin/sh\nexit 1\n", to: "silent")
        for (executable, expected) in [
            (
                program,
                ToldAgentModels(
                    models: [AgentModel(id: "m-2", label: "M 2"), AgentModel(id: "m-1", label: "m-1")],
                    defaultModel: AgentModel(id: "m-1", label: "m-1")
                )
            ), (silent, nil),
        ] {
            let adapter = CodexHostAdapter(
                folders: CodexFolders(root: folder.url),
                sockets: CodexSockets(temporary: folder.url, support: folder.url),
                dialer: NoServer(),
                processes: TestProcesses(),
                program: { CodexProgram(executable: executable, environment: ["PATH": "/usr/bin:/bin"]) }
            )
            #expect(await adapter.modelsToldByProgram() == expected)
        }
    }

    @Test("A question of Ask goes on in a tab in its own frame; any other session starts as the user's Codex does")
    func question() async throws {
        let folder = try TempFolder()
        let (question, other) = (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
        for (id, profile) in [(question, "drakkar"), (other, "own")] {
            try folder.write(
                #"{"type":"turn_context","payload":{"active_permission_profile":{"id":"\#(profile)"}}}"#,
                to: "home/.codex/sessions/2026/12/26/rollout-2026-12-26T03-06-15-\(id).jsonl"
            )
        }
        let copy = PathKey.real(try folder.folder("copy"))
        let program = try folder.writeProgram("#!/bin/sh\n", to: "codex/codex")
        let home = folder.url.appending(path: "home")
        let sockets = CodexSockets(temporary: folder.url, support: folder.url)
        let adapter = CodexHostAdapter(
            folders: CodexFolders(root: home.appending(path: ".codex")),
            sockets: sockets,
            dialer: NoServer(),
            processes: NoProgramRunner(),
            program: { CodexProgram(executable: program, environment: ["HOME": PathKey.plain(home)]) }
        )
        let files = AgentOwnValue(CodexLaunchFiles(tab: URL(filePath: "/tab"), sockets: sockets))
        let framed = await adapter.files(files, goingOnWith: question, in: copy, besides: ["/flow"])
        let options = try #require(framed.read(as: CodexLaunchFiles.self)?.question?.options.joined(separator: "\n"))
        #expect(options.contains("\"\(copy)\"=\"read\"") && options.contains("\"/flow\"=\"read\""), "\(options)")
        #expect(await adapter.files(files, goingOnWith: other, in: copy, besides: []) == files)
    }

    private struct NoServer: CodexServerDialing {
        func connect(to path: String) async throws -> any CodexByteLink { throw CodexWireError.closed }
    }
}

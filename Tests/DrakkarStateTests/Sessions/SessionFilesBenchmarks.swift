import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Times the first read of 2000 transcripts on disk, the way the Sessions list and the session count of
/// a project read them after a launch, without the index of a previous launch and with it.
///
/// Run with `DRAKKAR_BENCH=1 swift test --filter SessionFilesBenchmarks`.
@MainActor
@Suite("Session files benchmarks", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil))
struct SessionFilesBenchmarks {
    /// Files by messages each: most sessions are short, a few run for thousands of messages.
    private static let shapes: [(count: Int, messages: Int)] = [(1500, 40), (440, 400), (60, 4000)]

    @Test("Cold read of 2000 transcripts")
    func coldRead() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let base = URL(filePath: DiskWorkspaces.realPath(folder), directoryHint: .isDirectory)
        let root = base.appending(path: "project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let home = ClaudeHome(root: base.appending(path: "home/claude", directoryHint: .isDirectory))
        let transcripts = try #require(home.projectFolders(for: root).first)
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        var bytes = 0
        var index = 0
        for shape in Self.shapes {
            for _ in 0..<shape.count {
                let data = Self.transcript(index: index, cwd: root, messages: shape.messages)
                try data.write(to: transcripts.appending(path: "\(Self.sessionID(index)).jsonl"))
                bytes += data.count
                index += 1
            }
        }
        print("BENCH Transcripts: \(index) files, \(bytes / 1_048_576) MB")
        let scope = SessionScope(directories: [root])

        let indexFile = SessionIndexFile(
            url: base.appending(path: "support/\(SessionIndexFile.fileName)"),
            build: "bench"
        )
        let cold = ClaudeSessions(
            home: ClaudeFolders(root: home.root),
            watcher: FakeWatcher(),
            follower: FakeWatcher(),
            index: indexFile
        )
        var found = 0
        let first = await LoadSample.measure { found = await cold.sessions(in: scope).count }
        #expect(found == index)
        print("BENCH Sessions cold read, 2000 transcripts: \(first.line)")
        let saved = await LoadSample.measure { await cold.saveIndex() }
        let indexBytes = (try? indexFile.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        print("BENCH Sessions index written, \(indexBytes / 1024) KB: \(saved.line)")
        // A launch after the index was written: nothing changed since.
        let indexed = ClaudeSessions(
            home: ClaudeFolders(root: home.root),
            watcher: FakeWatcher(),
            follower: FakeWatcher(),
            index: indexFile
        )
        let launch = await LoadSample.measure { found = await indexed.sessions(in: scope).count }
        #expect(found == index)
        print("BENCH Sessions cold start with the index, 2000 transcripts: \(launch.line)")
        let warm = await LoadSample.measure { found = await cold.sessions(in: scope).count }
        print("BENCH Sessions warm read, nothing changed, 2000 transcripts: \(warm.line)")
        let grown = transcripts.appending(path: "\(Self.sessionID(index - 1)).jsonl")
        let handle = try FileHandle(forWritingTo: grown)
        try handle.seekToEnd()
        try handle.write(contentsOf: Self.transcript(index: index - 1, cwd: root, messages: 2, prompt: false))
        try handle.close()
        let append = await LoadSample.measure { found = await cold.sessions(in: scope).count }
        print("BENCH Sessions read after one big transcript grew, 2000 transcripts: \(append.line)")

        // A launch: the project's session count and the Sessions list both ask a store that has read nothing.
        let twice = ClaudeSessions(
            home: ClaudeFolders(root: home.root),
            watcher: FakeWatcher(),
            follower: FakeWatcher()
        )
        let both = await LoadSample.measure {
            async let count = twice.sessions(in: scope)
            async let list = twice.sessions(in: scope)
            _ = await (count, list)
        }
        print("BENCH Sessions two cold reads at once, 2000 transcripts: \(both.line)")

        let app = Self.app(
            root: root,
            sessions: ClaudeSessions(
                home: ClaudeFolders(root: home.root),
                watcher: FakeWatcher(),
                follower: FakeWatcher()
            )
        )
        await app.start(launchDirectory: nil)
        let project = await app.opened(root)
        // The project's own session count reads them first, as on a launch.
        let store = SessionsStore(project: project)
        let shown = await LoadSample.measure {
            store.resume()
            for _ in 0..<12_000 where store.summaries.count < index {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(store.summaries.count == index)
        print("BENCH Sessions list first shown after opening, 2000 transcripts: \(shown.line)")
        SearchBenchmarks.measure("Sessions rows on the main actor, 2000 real transcripts", steps: 10) {
            _ = store.untimedRows()
        }
        store.pause()
    }

    private static func app(root: URL, sessions: any SessionStore) -> AppStore {
        let files = FakeFiles()
        files.add(root, .folder)
        let fake = FakeGit(root: root, repository: FakeRepository(workspaces: []))
        let worktrees = FakeWorktrees(git: fake)
        return AppStore(
            services: StoreServices(
                git: fake,
                fetcher: RepositoryFetcher(git: fake),
                worktrees: worktrees,
                adapters: AgentAdapterSet([
                    ClaudeAdapter(
                        locator: FakeLocator(),
                        writeHookFiles: { _, _ in HookFiles(settings: URL(filePath: "/hooks.json")) }
                    )
                ]),
                hookServer: FakeHookServer(),
                sessions: sessions,
                settings: FakeSettings(),
                appState: FakeAppState(),
                notifier: FakeNotifier(),
                fileWatcher: FakeWatcher(),
                folderWatcher: FakeWatcher(),
                files: files,
                workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
                agentFiles: AgentFilesSync.onThisMac,
                environment: [:],
                inventory: FakeInventory(worktrees: worktrees),
                occupancy: FakeOccupancy(),
                commandLines: DarwinProcessTable(),
                leftBehind: MachineProcesses.onThisMac(),
                workspaceFiles: LocalWorkspaceFileTools(
                    git: fake,
                    settings: WorkspaceSettingsDisk(log: DrakkarLog.silent)
                ),
                createFolder: { try FolderMaker().make(at: $0) }
            ),
            thisMac: .inProcess()
        )
    }

    private static func sessionID(_ index: Int) -> String {
        String(format: "5f0c2a8e-1b7d-4c3e-9a61-%012d", index)
    }

    /// A transcript shaped like Claude Code's: a prompt, then tool calls and results with some long reads,
    /// a title at the end.
    private static func transcript(index: Int, cwd: URL, messages: Int, prompt: Bool = true) -> Data {
        let session = sessionID(index)
        let path = cwd.path(percentEncoded: false)
        let common =
            #""userType":"external","entrypoint":"cli","cwd":"\#(path)","sessionId":"\#(session)","version":"2.1.296","gitBranch":"feature/billing-\#(index % 40)""#
        let filler = String(repeating: "The order total applies the coupon once per invoice line. ", count: 8)
        let longRead = String(repeating: "    let total = lines.reduce(0) { $0 + $1.amount }\\n", count: 120)
        var lines: [String] = []
        lines.reserveCapacity(messages + 2)
        var parent = "null"
        for message in 0..<messages {
            let uuid = "\(session)-\(message)-\(prompt ? "a" : "b")"
            let time = String(format: "2026-10-12T14:%02d:%02d.000Z", (message / 60) % 60, message % 60)
            let line: String
            if message == 0 && prompt {
                line =
                    #"{"parentUuid":null,"isSidechain":false,"promptId":"p-1","type":"user","message":{"role":"user","content":"Refactor the billing service and its tests, step \#(index)"},"uuid":"\#(uuid)","timestamp":"\#(time)",\#(common)}"#
            } else if message % 2 == 1 {
                line =
                    #"{"parentUuid":\#(parent),"isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_\#(message)","type":"message","role":"assistant","content":[{"type":"text","text":"\#(filler)"},{"type":"tool_use","id":"toolu_\#(message)","name":"Read","input":{"file_path":"\#(path)/app/Services/Billing/Invoice\#(message).php"}}]},"requestId":"req_\#(message)","type":"assistant","uuid":"\#(uuid)","timestamp":"\#(time)",\#(common)}"#
            } else {
                let content = message % 10 == 0 ? longRead : filler
                line =
                    #"{"parentUuid":\#(parent),"isSidechain":false,"promptId":"p-1","type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_\#(message - 1)","type":"tool_result","content":"\#(content)"}]},"uuid":"\#(uuid)","timestamp":"\#(time)","toolUseResult":{"type":"text"},\#(common)}"#
            }
            lines.append(line)
            parent = "\"\(uuid)\""
        }
        if prompt {
            lines.append(#"{"type":"ai-title","aiTitle":"Refactor billing \#(index)","sessionId":"\#(session)"}"#)
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }
}

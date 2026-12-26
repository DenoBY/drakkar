import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarModel
@testable import DrakkarServices

@Suite("Claude's projects on the host")
struct ClaudeProjectsTests {
    /// Writes a transcript of one prompt in `cwd` and dates it `age` seconds back.
    private func transcript(_ folder: TempFolder, _ name: String, cwd: String, age: TimeInterval) throws {
        let line = TranscriptLines.user(UUID().uuidString, "hi", cwd: cwd) + "\n"
        let file = try folder.write(line, to: "claude/projects/\(ProjectFolderName.encode(cwd))/\(name).jsonl")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)],
            ofItemAtPath: file.path(percentEncoded: false)
        )
    }

    private func path(_ url: URL) -> String {
        PathKey.plain(url)
    }

    private func projects(of home: ClaudeFolders, worktreesRoot: URL?) async -> [AgentProject] {
        await ClaudeProjects(home: home).folders().merged().toOpen(worktreesRoot: worktreesRoot)
    }

    @Test("Folders come from the transcripts' cwd, newest first, with their session counts")
    func listsProjects() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/my-app")
        let notes = try folder.folder("Projects/notes")
        try transcript(folder, "a", cwd: path(app), age: 60)
        try transcript(folder, "b", cwd: path(app), age: 600)
        try transcript(folder, "c", cwd: path(notes), age: 30)
        let home = ClaudeFolders(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let found = await projects(of: home, worktreesRoot: nil)
        #expect(found.map(\.folder.lastPathComponent) == ["notes", "my-app"])
        #expect(found.map(\.sessions) == [1, 2])
    }

    @Test("Workspaces and folders that are gone are skipped")
    func skipsWorkspacesAndMissing() async throws {
        let folder = try TempFolder()
        let workspace = try folder.folder("Projects/app/.worktrees/ws-1")
        try transcript(folder, "a", cwd: path(workspace), age: 10)
        try transcript(folder, "b", cwd: folder.url.path(percentEncoded: false) + "gone", age: 10)
        let home = ClaudeFolders(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        #expect(await projects(of: home, worktreesRoot: nil).isEmpty)
    }

    @Test("Copies under the configured workspace root are not projects")
    func skipsConfiguredRoot() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        let copy = try folder.folder("elsewhere/worktrees/app-1a2b/ws-1")
        try transcript(folder, "a", cwd: path(app), age: 10)
        try transcript(folder, "b", cwd: path(copy), age: 5)
        let home = ClaudeFolders(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let root = folder.url.appending(path: "elsewhere/worktrees", directoryHint: .isDirectory)
        let found = await projects(of: home, worktreesRoot: root)
        #expect(found.map(\.folder.lastPathComponent) == ["app"])
        #expect(await projects(of: home, worktreesRoot: nil).count == 2)
    }

    @Test("A newest transcript without a cwd falls back to an older one")
    func retriesOlderTranscripts() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        try transcript(folder, "old", cwd: path(app), age: 600)
        let name = ProjectFolderName.encode(path(app))
        try folder.write(#"{"type":"summary","summary":"no cwd here"}"# + "\n", to: "claude/projects/\(name)/new.jsonl")
        let home = ClaudeFolders(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let found = await projects(of: home, worktreesRoot: nil)
        #expect(found.map(\.folder.lastPathComponent) == ["app"])
        #expect(found.first?.sessions == 2)
    }

    @Test("Two transcript folders of one directory make one project")
    func mergesDuplicates() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        try transcript(folder, "a", cwd: path(app), age: 60)
        // The same directory under another folder name, as an older Claude Code may have written it.
        let line = TranscriptLines.user("u", "hi", cwd: path(app)) + "\n"
        try folder.write(line, to: "claude/projects/other-name/b.jsonl")
        let home = ClaudeFolders(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let found = await projects(of: home, worktreesRoot: nil)
        #expect(found.count == 1)
        #expect(found.first?.sessions == 2)
    }

    @Test("No projects folder means no projects")
    func noFolder() async throws {
        let folder = try TempFolder()
        let home = ClaudeFolders(root: folder.url.appending(path: "missing", directoryHint: .isDirectory))
        #expect(await projects(of: home, worktreesRoot: nil).isEmpty)
    }

    @Test("Welcome's finder lists through the host what the host reads on its disk, the workspace root left out")
    func overTheHost() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        let copy = try folder.folder("elsewhere/worktrees/app-1a2b/ws-1")
        try transcript(folder, "a", cwd: path(app), age: 10)
        try transcript(folder, "b", cwd: path(copy), age: 5)
        let home = ClaudeFolders(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let root = folder.url.appending(path: "elsewhere/worktrees", directoryHint: .isDirectory)
        let engine = HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
            platform: ProjectsPlatform(),
            storage: .inMemory,
            adapters: HostAgentAdapters([ClaudeHostAdapter(folders: home)], registry: AgentRegistry([]))
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        let found = await HostProjectFinder(client: client, worktreesRoot: { root }).projects()
        // The wire carries dates to the millisecond.
        let direct = await projects(of: home, worktreesRoot: root)
        #expect(found.map(\.folder) == direct.map(\.folder))
        #expect(found.map(\.sessions) == direct.map(\.sessions))
        let milliseconds = { (date: Date) in (date.timeIntervalSince1970 * 1000).rounded() }
        #expect(found.map { milliseconds($0.lastActivity) } == direct.map { milliseconds($0.lastActivity) })
        #expect(found.map(\.folder.lastPathComponent) == ["app"])
        #expect(try await HostProjectFinder(client: client).agents(in: [copy]) == [.claude])
        #expect(try await HostProjectFinder(client: client).agents(in: [folder.url.appending(path: "none")]).isEmpty)
        await client.disconnect()
    }
}

/// The engine's platform for these tests: nothing it runs or watches is used.
private struct ProjectsPlatform: HostPlatform {
    var system: HostSystem { HostSystem(os: "macos", arch: "aarch64") }
    var log: DrakkarLog { DrakkarLog.silent }
    var processes: any ProcessRunner { SystemProcessRunner() }
    var watcher: (any FolderWatcher)? { FakeFileWatcher() }

    func trash(_ item: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}

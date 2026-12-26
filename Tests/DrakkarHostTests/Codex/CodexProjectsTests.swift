import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Codex's projects on the host")
struct CodexProjectsTests {
    private static let day = "sessions/2026/12/26"

    /// Writes a conversation started in `cwd` and dates it `age` seconds back.
    @discardableResult
    private func conversation(
        _ folder: TempFolder,
        _ name: String,
        cwd: URL,
        source: String = #""cli""#,
        in day: String = day,
        age: TimeInterval = 10
    ) throws -> URL {
        // As long as Codex's own: the instructions of the conversation are in the line.
        let instructions = String(repeating: "Be brief. ", count: 5_000)
        let payload =
            #"{"id":"\#(name)","cwd":"\#(PathKey.plain(cwd))","source":\#(source),"#
            + #""base_instructions":"\#(instructions)"}"#
        let text = #"{"type":"session_meta","payload":\#(payload)}"# + "\n" + #"{"type":"turn_context"}"# + "\n"
        let file = try folder.write(text, to: "\(day)/rollout-2026-12-26T03-06-15-\(name).jsonl")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)],
            ofItemAtPath: file.path(percentEncoded: false)
        )
        return file
    }

    private func reader(_ folder: TempFolder) -> CodexProjects {
        CodexProjects(home: CodexFolders(root: folder.url))
    }

    @Test("Folders come from the first lines of the conversations of every day, with their counts and the newest date")
    func listsFolders() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        let notes = try folder.folder("Projects/notes")
        try conversation(folder, "a", cwd: app, age: 600)
        try conversation(folder, "b", cwd: app, source: #""vscode""#, in: "sessions/2025/01/02", age: 60)
        try conversation(folder, "c", cwd: notes, age: 30)
        let found = await reader(folder).folders().merged()
        #expect(found.map(\.folder.lastPathComponent) == ["notes", "app"])
        #expect(found.flatMap(\.work).map(\.agent) == [.codex, .codex])
        #expect(found.map(\.sessions) == [1, 2])
        let age = try #require(found.last).lastActivity.timeIntervalSinceNow
        #expect((-90 ... -50).contains(age))
    }

    @Test("Subagents' conversations, other files and broken first lines are not counted")
    func skipsOthers() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        try conversation(folder, "own", cwd: app)
        try conversation(folder, "sub", cwd: app, source: #"{"subagent":{"thread_spawn":{"depth":1}}}"#)
        try folder.write("not json\n", to: "\(Self.day)/rollout-broken.jsonl")
        try folder.write(#"{"type":"session_meta","payload":{"cwd":"/x"#, to: "\(Self.day)/rollout-cut.jsonl")
        try folder.write("{}\n", to: "\(Self.day)/notes.jsonl")
        #expect(await reader(folder).folders().map(\.sessions) == [1])
    }

    @Test("A second look counts what was written, added and removed since the first")
    func looksAgain() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        let old = try conversation(folder, "a", cwd: app, age: 600)
        let reader = reader(folder)
        #expect(await reader.folders().map(\.sessions) == [1])
        try conversation(folder, "b", cwd: app, age: 5)
        #expect(await reader.folders().map(\.sessions) == [2])
        try FileManager.default.removeItem(at: old)
        let left = await reader.folders()
        #expect(left.map(\.sessions) == [1])
        #expect(try #require(left.first).lastActivity.timeIntervalSinceNow > -60)
    }

    @Test("Copies of a repository and gone folders are no projects to open, but their sessions are there")
    func copies() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        let inside = try folder.folder("Projects/app/.worktrees/ws-1")
        let own = try folder.folder(".codex/worktrees/1a2b/app")
        let workspace = try folder.folder("worktrees/app-1a2b/ws-2")
        for (index, cwd) in [app, inside, own, workspace, folder.url.appending(path: "gone")].enumerated() {
            try conversation(folder, "s\(index)", cwd: cwd)
        }
        let found = await reader(folder).folders().merged()
        let projects = found.toOpen(worktreesRoot: folder.url.appending(path: "worktrees"))
        #expect(projects.map(\.folder.lastPathComponent) == ["app"])
        #expect(found.agents(in: [workspace]) == [.codex])
        #expect(found.agents(in: [folder.url.appending(path: "gone")]) == [.codex])
        #expect(found.agents(in: [folder.url.appending(path: "Projects/ap")]).isEmpty)
    }

    @Test("No folder of sessions means no projects")
    func noFolder() async throws {
        #expect(await reader(try TempFolder()).folders().isEmpty)
    }
}

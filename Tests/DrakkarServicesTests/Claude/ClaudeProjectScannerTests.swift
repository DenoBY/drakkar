import Foundation
import Testing

@testable import DrakkarModel
@testable import DrakkarServices

@Suite("Claude project scanner")
struct ClaudeProjectScannerTests {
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
        FilePaths.plainPath(of: url)
    }

    @Test("Folders come from the transcripts' cwd, newest first, with their session counts")
    func listsProjects() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/my-app")
        let notes = try folder.folder("Projects/notes")
        try transcript(folder, "a", cwd: path(app), age: 60)
        try transcript(folder, "b", cwd: path(app), age: 600)
        try transcript(folder, "c", cwd: path(notes), age: 30)
        let home = ClaudeHome(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let found = await ClaudeProjectScanner(home: home).projects()
        #expect(found.map(\.folder.lastPathComponent) == ["notes", "my-app"])
        #expect(found.map(\.sessions) == [1, 2])
    }

    @Test("Workspaces and folders that are gone are skipped")
    func skipsWorkspacesAndMissing() async throws {
        let folder = try TempFolder()
        let workspace = try folder.folder("Projects/app/.worktrees/ws-1")
        try transcript(folder, "a", cwd: path(workspace), age: 10)
        try transcript(folder, "b", cwd: folder.url.path(percentEncoded: false) + "gone", age: 10)
        let home = ClaudeHome(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        #expect(await ClaudeProjectScanner(home: home).projects().isEmpty)
    }

    @Test("Copies under the configured workspace root are not projects")
    func skipsConfiguredRoot() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        let copy = try folder.folder("elsewhere/worktrees/app-1a2b/ws-1")
        try transcript(folder, "a", cwd: path(app), age: 10)
        try transcript(folder, "b", cwd: path(copy), age: 5)
        let home = ClaudeHome(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let root = folder.url.appending(path: "elsewhere/worktrees", directoryHint: .isDirectory)
        let found = await ClaudeProjectScanner(home: home, worktreesRoot: { root }).projects()
        #expect(found.map(\.folder.lastPathComponent) == ["app"])
        #expect(await ClaudeProjectScanner(home: home).projects().count == 2)
    }

    @Test("A newest transcript without a cwd falls back to an older one")
    func retriesOlderTranscripts() async throws {
        let folder = try TempFolder()
        let app = try folder.folder("Projects/app")
        try transcript(folder, "old", cwd: path(app), age: 600)
        let name = ProjectFolderName.encode(path(app))
        try folder.write(#"{"type":"summary","summary":"no cwd here"}"# + "\n", to: "claude/projects/\(name)/new.jsonl")
        let home = ClaudeHome(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let found = await ClaudeProjectScanner(home: home).projects()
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
        let home = ClaudeHome(root: folder.url.appending(path: "claude", directoryHint: .isDirectory))
        let found = await ClaudeProjectScanner(home: home).projects()
        #expect(found.count == 1)
        #expect(found.first?.sessions == 2)
    }

    @Test("No projects folder means no projects")
    func noFolder() async throws {
        let folder = try TempFolder()
        let home = ClaudeHome(root: folder.url.appending(path: "missing", directoryHint: .isDirectory))
        #expect(await ClaudeProjectScanner(home: home).projects().isEmpty)
    }
}

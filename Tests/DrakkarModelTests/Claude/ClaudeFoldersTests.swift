import DrakkarModel
import Foundation
import Testing

struct ClaudeFoldersTests {
    @Test(arguments: [
        ([:], "/home/dev/.claude"),
        (["CLAUDE_CONFIG_DIR": "/srv/claude"], "/srv/claude"),
        (["CLAUDE_CONFIG_DIR": "~/agents"], "/home/dev/agents"),
        (["CLAUDE_CONFIG_DIR": "relative"], "/home/dev/.claude"),
    ])
    func folderIsFoundAsClaudeCodeFindsIt(environment: [String: String], root: String) {
        let folders = ClaudeFolders(environment: environment, home: "/home/dev")
        #expect(
            folders.root.path(percentEncoded: false).trimmingCharacters(in: ["/"]) == root.trimmingCharacters(in: ["/"])
        )
    }

    @Test("The folders and files inside follow CLAUDE_CONFIG_DIR, Claude Code's own MCP servers too")
    func insideTheFolder() {
        let custom = ClaudeFolders(environment: ["CLAUDE_CONFIG_DIR": "/Volumes/x/claude"], home: "/Users/dev")
        #expect(custom.projects.path(percentEncoded: false) == "/Volumes/x/claude/projects/")
        #expect(custom.sessions.path(percentEncoded: false) == "/Volumes/x/claude/sessions/")
        #expect(custom.settingsFile.path(percentEncoded: false) == "/Volumes/x/claude/settings.json")
        let home = URL(filePath: "/Users/dev", directoryHint: .isDirectory)
        let moved = ClaudeFolders.userSettingsFile(environment: ["CLAUDE_CONFIG_DIR": "~/agents"], home: home)
        #expect(moved.path(percentEncoded: false) == "/Users/dev/agents/.claude.json")
        let plain = ClaudeFolders.userSettingsFile(environment: [:], home: home)
        #expect(plain.path(percentEncoded: false) == "/Users/dev/.claude.json")
    }

    @Test("Project folders cover the real path and the path as given")
    func projectFolders() throws {
        let home = ClaudeFolders(root: URL(filePath: "/c", directoryHint: .isDirectory))
        let plain = home.projectFolders(for: URL(filePath: "/nonexistent/a_b", directoryHint: .isDirectory))
        #expect(plain.map(\.lastPathComponent) == ["-nonexistent-a-b"])
        #if os(macOS)
            let folders = home.projectFolders(for: URL(filePath: "/tmp/", directoryHint: .isDirectory))
            #expect(folders.map(\.lastPathComponent) == ["-private-tmp", "-tmp"])
        #endif
    }

    @Test("A folder inside a missing one keeps its name on the resolved parent; its prefix ends where names begin")
    func prefixes() {
        let folder = URL(filePath: "/nonexistent/proj/.worktrees", directoryHint: .isDirectory)
        #expect(ClaudeFolders.spellings(ofFolder: folder) == ["/nonexistent/proj/.worktrees"])
        let home = ClaudeFolders(root: URL(filePath: "/c", directoryHint: .isDirectory))
        #expect(home.projectFolderPrefixes(inside: folder) == ["-nonexistent-proj--worktrees-"])
    }
}

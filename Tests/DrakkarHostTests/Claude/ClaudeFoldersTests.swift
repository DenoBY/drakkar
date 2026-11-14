import DrakkarHost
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
}

import DrakkarModel
import DrakkarServices
import Foundation
import Testing

struct ClaudeInstructionsReadTests {
    @Test func readsTheInstructionsAndLeavesTheRestOfClaudesFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "dci-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        for folder in ["skills/review/scripts", "agents", "projects/x", "commands"] {
            try manager.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        let files = [
            "CLAUDE.md": "Be brief.",
            "skills/review/SKILL.md": "# Review",
            "skills/review/scripts/run.sh": "#!/bin/sh",
            "skills/review/.DS_Store": "litter",
            "agents/fixer.md": "fixer",
            "projects/x/session.jsonl": "{}",
            ".credentials.json": "secret",
        ]
        for (path, text) in files { try Data(text.utf8).write(to: root.appending(path: path)) }
        try manager.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: root.appending(path: "skills/review/scripts/run.sh").path
        )
        try Data(#"{"model":"opus","hooks":{}}"#.utf8).write(to: root.appending(path: "settings.json"))

        let home = ClaudeFolders(root: root)
        let read = try await home.instructionFiles()
        #expect(
            read.map(\.path) == [
                "CLAUDE.md", "agents/fixer.md", "skills/review/SKILL.md", "skills/review/scripts/run.sh",
            ]
        )
        #expect(read.map(\.executable) == [false, false, false, true])
        #expect(read.first?.content == Data("Be brief.".utf8))
        // `printf 'Be brief.' | shasum -a 256`
        #expect(read.first?.sha256 == "213c22ed7234eb11116e1e88f314c73cb3a019b5c87fe224b6ce5665bd9ec50e")
        #expect(try await home.settings()?.objectValue?["model"] == .string("opus"))
        #expect(try await ClaudeFolders(root: root.appending(path: "none")).settings() == nil)
        #expect(try await ClaudeFolders(root: root.appending(path: "none")).instructionFiles().isEmpty)
    }
}

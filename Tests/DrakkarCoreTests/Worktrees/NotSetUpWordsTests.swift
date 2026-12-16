import DrakkarCore
import DrakkarModel
import Foundation
import Testing

struct NotSetUpWordsTests {
    @Test(
        "The line of a project never set up writes sizes as the Mac writes them elsewhere",
        arguments: [
            0, 1, 6, 998, 1000, 1499, 1500, 2500, 3500, 9_999, 99_499, 99_500, 999_000, 1_000_000, 1_049_999,
            1_050_000, 1_150_000, 1_350_000, 133_000_000, 999_499_999, 999_950_000, 1_005_000_000, 1_015_000_000,
            1_234_567_890, 12_345_678_901, 999_995_000_000, 1_234_567_890_123, 1_500_000_000_000,
        ] as [Int64]
    )
    func sizes(bytes: Int64) {
        let line = WorkspaceCreationWords.notSetUp(
            "repo",
            notCopied: [NotCopiedEntry(name: "vendor", isFolder: true, bytes: bytes)],
            inFolder: false
        )
        #expect(line.contains("; not copied: vendor (\(UnreadableText.size(Int(bytes))))."), "\(line)")
    }

    @Test("A project of a folder is named for the save, and what could not be counted is named alone")
    func inFolder() {
        let line = WorkspaceCreationWords.notSetUp(
            "api",
            notCopied: [NotCopiedEntry(name: ".env", isFolder: false, bytes: nil)],
            inFolder: true
        )
        #expect(
            line
                == "Workspaces of api aren't set up: they get only the branch and synced files; not copied: .env. The "
                + "user sets them up in Drakkar's Workspace settings, or asks you to with save_workspace_settings and "
                + "project api."
        )
    }
}

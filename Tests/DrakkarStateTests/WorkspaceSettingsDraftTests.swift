import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Workspace settings card and the file on disk")
struct WorkspaceSettingsDraftTests {
    private static func drakkar(setup: String? = "make") -> WorkspaceSettingsSnapshot {
        WorkspaceSettingsSnapshot(
            source: .drakkar,
            setup: setup,
            teardown: nil,
            copy: [".env"],
            copyFromRepository: false,
            repositoryCommands: nil,
            isApproved: true,
            isSkipped: false
        )
    }

    private static func file(setup: String) -> WorkspaceSettingsSnapshot {
        WorkspaceSettingsSnapshot(
            source: .repoFile,
            setup: setup,
            teardown: "make down",
            copy: [".env.local"],
            copyFromRepository: true,
            repositoryCommands: WorkspaceCommands(setup: setup, teardown: "make down"),
            isApproved: false,
            isSkipped: false
        )
    }

    @Test("A file that appears while edits wait keeps them in view, unsaved, until Reload shows the file")
    func fileTakesOverEdits() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        draft.setup = "make setup"
        let changed = draft.diskChanged(to: Self.file(setup: "make up"))
        #expect(changed)
        #expect(draft.isOverridden)
        #expect(!draft.isFromRepository)
        #expect(draft.setup == "make setup")
        #expect(draft.snapshot == Self.drakkar())

        // A later change of the file is what Reload shows.
        let changedAgain = draft.diskChanged(to: Self.file(setup: "make all"))
        #expect(changedAgain)
        #expect(draft.setup == "make setup")

        draft.reloadFromFile()
        #expect(!draft.isOverridden)
        #expect(draft.isFromRepository)
        #expect(draft.setup == "make all")
        #expect(draft.teardown == "make down")
        #expect(draft.copy == [".env.local"])
        #expect(!draft.isEdited)
    }

    @Test("Without edits the card just shows the file")
    func noEditsShowsFile() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        let changed = draft.diskChanged(to: Self.file(setup: "make up"))
        #expect(changed)
        #expect(!draft.isOverridden)
        #expect(draft.isFromRepository)
        #expect(draft.setup == "make up")
    }

    @Test("A file gone again before Reload lets the edits be saved after all")
    func fileGoneAgain() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        draft.setup = "make setup"
        draft.diskChanged(to: Self.file(setup: "make up"))
        let changed = draft.diskChanged(to: Self.drakkar())
        #expect(changed)
        #expect(!draft.isOverridden)
        #expect(draft.setup == "make setup")
        #expect(draft.isEdited)
    }

    @Test("An edit of the copy list leaves the commands unedited, so Allow stays possible")
    func copyEditKeepsCommands() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        draft.addRow("vendor/", mode: .copied)
        #expect(draft.isEdited)
        #expect(!draft.areCommandsEdited)
        draft.teardown = "make down"
        #expect(draft.areCommandsEdited)
    }

    @Test("A preset synced without a line becomes one when its mode changes; removed, it is remembered until added")
    func presetLines() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        #expect(draft.row(".claude/") == CopyRow(path: ".claude", mode: .synced))
        #expect(draft.row("vendor/") == nil)

        draft.setMode(.copied, of: ".claude")
        #expect(draft.rows == [CopyRow(path: ".env", mode: .copied), CopyRow(path: ".claude", mode: .copied)])
        #expect(draft.list.syncedRoots == ["CLAUDE.md", "CLAUDE.local.md"])
        #expect(draft.isEdited)

        draft.removeRow("CLAUDE.md")
        draft.removeRow(".claude")
        #expect(draft.removedPresets == ["CLAUDE.md", ".claude"])
        #expect(draft.list.syncedRoots == ["CLAUDE.local.md"])
        #expect(draft.row("CLAUDE.md") == nil)

        draft.addRow("CLAUDE.md", mode: .synced)
        #expect(draft.removedPresets == [".claude"])
        #expect(draft.list.syncedRoots == ["CLAUDE.md", "CLAUDE.local.md"])
    }

    @Test("A copied folder switched to synced is one path; back to copied it keeps it")
    func switchesMode() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        draft.addRow("docs/notes/", mode: .copied)
        draft.setMode(.synced, of: "docs/notes/")
        #expect(draft.list.synced == ["docs/notes"])
        #expect(draft.copy == [".env"])
        draft.setMode(.copied, of: "docs/notes")
        #expect(draft.copy == [".env", "docs/notes"])
        #expect(draft.list.synced.isEmpty)
    }

    @Test("Saved in Drakkar changed elsewhere keeps the fields typed and takes the others")
    func drakkarChangeKeepsTyped() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        draft.setup = "make setup"
        var other = Self.drakkar(setup: "npm i")
        other.teardown = "npm run down"
        let changed = draft.diskChanged(to: other)
        #expect(changed)
        #expect(!draft.isOverridden)
        #expect(draft.setup == "make setup")
        #expect(draft.teardown == "npm run down")
        let unchanged = draft.diskChanged(to: other)
        #expect(!unchanged)
    }
}

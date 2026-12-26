import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Workspace settings card and the file on disk")
struct WorkspaceSettingsDraftTests {
    private static let otherRoots = ["AGENTS.md", ".codex", ".agents", "AGENTS.override.md"]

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

    @Test("A full setup typed counts as a command edit and stays through a change on disk; an untouched one follows it")
    func fullSetupEdits() {
        var shown = Self.drakkar()
        shown.fullSetup = "make full"
        var draft = WorkspaceSettingsDraft(shown)
        #expect(draft.fullSetup == "make full" && !draft.isEdited)

        var fresh = shown
        fresh.fullSetup = "make fuller"
        draft.diskChanged(to: fresh)
        #expect(draft.fullSetup == "make fuller" && !draft.areCommandsEdited)

        draft.fullSetup = "make mine"
        #expect(draft.areCommandsEdited && draft.isEdited)
        fresh.fullSetup = nil
        draft.diskChanged(to: fresh)
        #expect(draft.fullSetup == "make mine")

        var file = Self.file(setup: "make up")
        file.fullSetup = "make from file"
        draft.diskChanged(to: file)
        draft.reloadFromFile()
        #expect(draft.fullSetup == "make from file")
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

    @Test("An edit of the copy list leaves the commands unedited")
    func copyEditKeepsCommands() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        draft.addRow("vendor/", mode: .copy)
        #expect(draft.isEdited)
        #expect(!draft.areCommandsEdited)
        draft.teardown = "make down"
        #expect(draft.areCommandsEdited)
    }

    @Test("A preset synced without a line becomes one when its mode changes; removed, it is remembered until added")
    func presetLines() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        #expect(draft.row(".claude/") == CopyRow(path: ".claude", mode: .sync))
        #expect(draft.row("vendor/") == nil)

        draft.setMode(.copy, of: ".claude")
        #expect(draft.rows == [CopyRow(path: ".env", mode: .copy), CopyRow(path: ".claude", mode: .copy)])
        #expect(draft.list.syncedRoots == ["CLAUDE.md", "CLAUDE.local.md"] + Self.otherRoots)
        #expect(draft.isEdited)

        draft.removeRow("CLAUDE.md")
        draft.removeRow(".claude")
        #expect(draft.removedPresets == ["CLAUDE.md", ".claude"])
        #expect(draft.list.syncedRoots == ["CLAUDE.local.md"] + Self.otherRoots)
        #expect(draft.row("CLAUDE.md") == nil)

        draft.addRow("CLAUDE.md", mode: .sync)
        #expect(draft.removedPresets == [".claude"])
        #expect(draft.list.syncedRoots == ["CLAUDE.md", "CLAUDE.local.md"] + Self.otherRoots)
    }

    @Test("A copied folder switched to synced is one path; back to copied it keeps it")
    func switchesMode() {
        var draft = WorkspaceSettingsDraft(Self.drakkar())
        draft.addRow("docs/notes/", mode: .copy)
        draft.setMode(.sync, of: "docs/notes/")
        #expect(draft.list.synced == ["docs/notes"])
        #expect(draft.copy == [".env"])
        draft.setMode(.copy, of: "docs/notes")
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

    @Test("The edits of waiting commands are what the Allow box shows; once Allow saved them they are no edits")
    func allowSavesEdits() {
        var shown = Self.drakkar(setup: "make up")
        shown.teardown = "make down"
        shown.pending = WorkspaceCommandsAwaitingAllow(
            by: .agent(.claude),
            commands: WorkspaceCommands(setup: "make up", teardown: "make down"),
            waiting: [.setup]
        )
        var draft = WorkspaceSettingsDraft(shown)
        draft.setup = "make up \n"
        // Blanks around the text change nothing, and the teardown does not wait.
        draft.teardown = "make mine-down"
        #expect(draft.editedWaitingCommands.isEmpty)
        draft.setup = "make up --build\n"
        draft.addRow("vendor/", mode: .copy)
        #expect(draft.editedWaitingCommands == [.setup: "make up --build\n"])

        var fresh = Self.drakkar(setup: "make up --build")
        fresh.teardown = "make down"
        draft.allowSaved([.setup: "make up --build\n"], fresh: fresh)
        #expect(draft.setup == "make up --build" && draft.editedWaitingCommands.isEmpty)
        // The edits Allow did not save stay edits for Done.
        #expect(draft.teardown == "make mine-down" && draft.copy == [".env", "vendor/"] && draft.isEdited)
        draft.teardown = "make down"
        draft.removeRow("vendor/")
        #expect(!draft.isEdited)
    }

    @Test("A field typed over while Allow ran keeps the new text and stays an edit")
    func allowSavedKeepsNewTyping() {
        var shown = Self.drakkar(setup: "make up")
        shown.pending = WorkspaceCommandsAwaitingAllow(
            by: .agent(.claude),
            commands: WorkspaceCommands(setup: "make up", teardown: nil),
            waiting: [.setup]
        )
        var draft = WorkspaceSettingsDraft(shown)
        draft.setup = "make newer"
        draft.allowSaved([.setup: "make new"], fresh: Self.drakkar(setup: "make new"))
        #expect(draft.setup == "make newer" && draft.areCommandsEdited)
    }
}

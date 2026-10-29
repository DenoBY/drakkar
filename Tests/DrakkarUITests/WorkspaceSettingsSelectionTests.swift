import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: the project list of a folder of several repositories")
struct WorkspaceSettingsSelectionTests {
    /// The folder `xyz` and its projects `xyz-backend` and `xyz-admin`, each a store of its own folder.
    private struct Fixture {
        let benches: [BenchProject]

        var folder: ProjectStore { benches[0].store }
        var backend: ProjectStore { benches[1].store }
        var admin: ProjectStore { benches[2].store }

        var choices: [WorkspaceSettingsChoice] {
            [
                WorkspaceSettingsChoice(name: "xyz", store: folder, kind: .folder),
                WorkspaceSettingsChoice(name: "xyz-backend", store: backend, kind: .project(hasSetup: true)),
                WorkspaceSettingsChoice(name: "xyz-admin", store: admin, kind: .project(hasSetup: false)),
            ]
        }

        func selection(showing project: ProjectStore) -> WorkspaceSettingsSelection {
            WorkspaceSettingsSelection(project: project, root: folder, choices: choices)
        }

        func remove() { benches.forEach { $0.remove() } }
    }

    private func fixture() throws -> Fixture {
        Fixture(benches: try ["xyz", "xyz-backend", "xyz-admin"].map { try BenchProject(name: $0) })
    }

    @Test("The list names the folder over a divider, then its projects, each marked folder, setup or no setup")
    func options() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = fixture.selection(showing: fixture.folder)
        let options = selection.options
        #expect(options.map(\.label) == ["xyz", "xyz-backend", "xyz-admin"])
        #expect(options.map(\.note) == ["folder", "setup", "no setup"])
        #expect(options.map(\.isSeparated) == [true, false, false])
        #expect(selection.selected == 0)
        #expect(selection.form.place == .folder)
        #expect(selection.askTarget == "all projects")
        #expect(selection.projectsWithSetup.map(\.name) == ["xyz-backend"])
    }

    @Test("A project opened from elsewhere shows picked in the folder's list, its file under its own folder")
    func opensOnProject() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = fixture.selection(showing: fixture.backend)
        #expect(selection.selected == 1)
        #expect(selection.form.project === fixture.backend)
        #expect(selection.form.place == .member(folder: "xyz"))
        #expect(selection.askTarget == "xyz-backend")
    }

    @Test("Picking a project shows its form, moves the open count to it and keeps the edits of the one left")
    func pickKeepsEdits() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = fixture.selection(showing: fixture.folder)
        selection.startCounting()
        #expect(fixture.folder.workspaceSettingsOpenCount == 1)
        selection.select(2)
        #expect(selection.form.project === fixture.admin)
        #expect(fixture.folder.workspaceSettingsOpenCount == 0)
        #expect(fixture.admin.workspaceSettingsOpenCount == 1)
        selection.form.setup = "npm ci"
        #expect(selection.mark(of: 2) == "setup")
        #expect(selection.projectsWithSetup.map(\.name) == ["xyz-backend", "xyz-admin"])
        let admin = selection.form
        selection.select(fixture.backend)
        #expect(selection.form.project === fixture.backend)
        #expect(fixture.admin.workspaceSettingsOpenCount == 0)
        #expect(fixture.backend.workspaceSettingsOpenCount == 1)
        selection.select(2)
        #expect(selection.form === admin)
        #expect(selection.form.setup == "npm ci")
        #expect(selection.shownForms.count == 3)
        #expect(selection.shownForms.first === admin)
        selection.stopCounting()
        #expect([fixture.folder, fixture.backend, fixture.admin].allSatisfy { $0.workspaceSettingsOpenCount == 0 })
    }

    @Test("Outside a folder of several repositories the card has no list and Ask claude names no project")
    func noList() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = WorkspaceSettingsSelection(project: fixture.backend)
        #expect(selection.choices.isEmpty)
        #expect(selection.selected == nil)
        #expect(selection.askTarget == nil)
        #expect(selection.form.place == .project)
        selection.select(1)
        #expect(selection.form.project === fixture.backend)
    }

    /// The agent's setup waiting for Allow in a project.
    private static func agentSetup(_ setup: String) throws -> WorkspaceCommandsAwaitingAllow {
        let pending = try #require(
            PendingWorkspaceCommands(authors: [.setup: .agent(.claude)], setup: setup, teardown: nil, fullSetup: nil)
        )
        return WorkspaceCommandsAwaitingAllow(
            by: pending.by,
            commands: WorkspaceCommands(setup: setup, teardown: ""),
            waiting: pending.waiting
        )
    }

    @Test("A project that waits for the user is marked waits in needs you, yet stays in the line about setups")
    func waitsMark() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = fixture.selection(showing: fixture.folder)
        selection.show(ProjectWaits(commands: try Self.agentSetup("make up")), of: 1)
        selection.show(ProjectWaits(sync: [".env"]), of: 2)
        #expect(selection.options.map(\.note) == ["folder", "waits", "waits"])
        #expect(selection.options.map(\.noteColor) == [nil, Theme.Color.statusWaiting, Theme.Color.statusWaiting])
        #expect(selection.projectsWithSetup.map(\.name) == ["xyz-backend"])
        // Allowed, a project is marked by its setup again.
        selection.show(ProjectWaits(), of: 2)
        #expect(selection.options.map(\.note) == ["folder", "waits", "no setup"])
        #expect(selection.waitingProjects.map(\.name) == ["xyz-backend"])
    }

    @Test("The folder's boxes: one per waiting project in the list's order, Allow or Ignore on this Mac each")
    func waitingProjects() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = fixture.selection(showing: fixture.folder)
        #expect(selection.waitingProjects.isEmpty)
        let docs = ProjectWaits(sync: [".env"])
        let backend = ProjectWaits(commands: try Self.agentSetup("make up"), sync: [".env.local"])
        selection.show(docs, of: 2)
        selection.show(backend, of: 1)
        // The folder itself waits for nothing.
        selection.show(docs, of: 0)
        #expect(selection.waitingProjects.map(\.name) == ["xyz-backend", "xyz-admin"])
        #expect(selection.waitingProjects.map(\.waits) == [backend, docs])
        #expect(selection.waitingProjects.map(\.canAllow) == [true, true])
        #expect(
            selection.waitingProjects.map { WorkspaceSettingsForm.waitingAllowTitle($0.waits) } == [
                "Allow", "Ignore on this Mac",
            ]
        )
        #expect(WorkspaceSettingsForm.waitingHead(2) == "2 projects wait for you")
        #expect(WorkspaceSettingsForm.waitingHead(1) == "1 project waits for you")
        #expect(WorkspaceSettingsForm.waitingNote == "Synced files go to .git/info/exclude on this Mac.")
        #expect(WorkspaceSettingsForm.removedCommandLine("Teardown") == "Teardown · removed")
        #expect(WorkspaceSettingsForm.syncCaption == "Sync")
        #expect(WorkspaceSettingsForm.allowAllTitle == "Allow all")
    }

    @Test("While a waiting project's commands are edited in its item its Allow and Allow all are off")
    func editedCommands() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = fixture.selection(showing: fixture.folder)
        selection.show(ProjectWaits(commands: try Self.agentSetup("make up")), of: 1)
        selection.show(ProjectWaits(commands: try Self.agentSetup("npm ci")), of: 2)
        #expect(selection.canAllowAll)
        selection.select(1)
        selection.form.setup = "make up --build"
        selection.select(0)
        #expect(selection.waitingProjects.map(\.canAllow) == [false, true])
        #expect(!selection.canAllowAll)
        // A project with only synced lines has no commands to edit: its Ignore on this Mac stays on.
        selection.show(ProjectWaits(sync: [".env"]), of: 1)
        #expect(selection.waitingProjects.map(\.canAllow) == [true, true])
        #expect(selection.canAllowAll)
        // One project alone has no Allow all.
        selection.show(ProjectWaits(), of: 2)
        #expect(!selection.canAllowAll)
    }
}

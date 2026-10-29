import AppKit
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
}

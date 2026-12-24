import AppKit
import DrakkarModel
import DrakkarTestSupport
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

    /// - Parameter inApp: Opens the projects in one app, made on the folder's services.
    /// - Returns: The three projects.
    /// - Throws: An error of the file system when a project cannot be made.
    private func fixture(inApp: Bool = false) throws -> Fixture {
        let names = ["xyz", "xyz-backend", "xyz-admin"]
        let benches = inApp ? try BenchProject.sharingApp(names) : try names.map { try BenchProject(name: $0) }
        return Fixture(benches: benches)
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
        #expect(selection.shownStore === fixture.backend)
        #expect(selection.form.place == .member(folder: "xyz"))
        #expect(selection.askTarget == "xyz-backend")
    }

    @Test("Picking a project shows its form, moves the open count to it and keeps the edits of the one left")
    func pickKeepsEdits() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = fixture.selection(showing: fixture.folder)
        selection.startCounting()
        #expect(fixture.folder.settings.openCount == 1)
        selection.select(2)
        #expect(selection.shownStore === fixture.admin)
        #expect(fixture.folder.settings.openCount == 0)
        #expect(fixture.admin.settings.openCount == 1)
        selection.form.setup = "npm ci"
        #expect(selection.mark(of: 2) == "setup")
        #expect(selection.projectsWithSetup.map(\.name) == ["xyz-backend", "xyz-admin"])
        let admin = selection.form
        selection.select(fixture.backend)
        #expect(selection.shownStore === fixture.backend)
        #expect(fixture.admin.settings.openCount == 0)
        #expect(fixture.backend.settings.openCount == 1)
        selection.select(2)
        #expect(selection.form === admin)
        #expect(selection.form.setup == "npm ci")
        #expect(selection.shownForms.count == 3)
        #expect(selection.shownForms.first === admin)
        selection.stopCounting()
        #expect([fixture.folder, fixture.backend, fixture.admin].allSatisfy { $0.settings.openCount == 0 })
    }

    @Test("The form read at first has its list whole: a preset that exists shows")
    func firstReadShowsWholeList() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let root = fixture.backend.project.root
        try await fixture.benches[1].run(["init", "-q", "-b", "main"])
        try Data("CLAUDE.local.md\n".utf8).write(to: root.appending(path: ".gitignore"))
        try Data().write(to: root.appending(path: "CLAUDE.local.md"))
        let form = WorkspaceSettingsForm(project: fixture.backend)
        #expect(!form.copyRows.contains { $0.title == "CLAUDE.local.md" })
        await form.firstRead()
        #expect(form.copyRows.contains { $0.title == "CLAUDE.local.md" })
    }

    @Test("An entry picked shows once its form has read, and a later pick takes over")
    func pickShowsOnceRead() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let selection = fixture.selection(showing: fixture.folder)
        selection.selectOnceRead(1)
        #expect(selection.selected == 0)
        selection.selectOnceRead(2)
        #expect(await eventually { selection.selected == 2 })
        #expect(selection.shownStore === fixture.admin)
        for form in selection.shownForms { await form.firstRead() }
        #expect(selection.selected == 2)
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
        #expect(selection.shownStore === fixture.backend)
    }

    /// A setup moved from the project's file waiting for Allow in a project.
    private static func movedSetup(_ setup: String) throws -> WorkspaceCommandsAwaitingAllow {
        let pending = try #require(
            PendingWorkspaceCommands(authors: [.setup: .projectFile], setup: setup, teardown: nil, fullSetup: nil)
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
        selection.show(ProjectWaits(commands: try Self.movedSetup("make up")), of: 1)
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
        let backend = ProjectWaits(commands: try Self.movedSetup("make up"), sync: [".env.local"])
        selection.show(docs, of: 2)
        selection.show(backend, of: 1)
        // The folder itself waits for nothing.
        selection.show(docs, of: 0)
        #expect(selection.waitingProjects.map(\.name) == ["xyz-backend", "xyz-admin"])
        #expect(selection.waitingProjects.map(\.waits) == [backend, docs])
        #expect(
            selection.waitingProjects.map { WorkspaceSettingsForm.waitingAllowTitle($0.waits) } == [
                "Allow", "Ignore on this Mac",
            ]
        )
        #expect(WorkspaceSettingsForm.waitingHead(2) == "2 projects wait for you")
        #expect(WorkspaceSettingsForm.waitingHead(1) == "1 project waits for you")
        #expect(WorkspaceSettingsForm.waitingNote == "Synced and copied files go to .git/info/exclude on this Mac.")
        #expect(WorkspaceSettingsForm.removedCommandLine("Teardown") == "Teardown · removed")
        #expect(WorkspaceSettingsForm.syncCaption == "Sync")
        #expect(WorkspaceSettingsForm.copyCaption == "Copy")
        #expect(WorkspaceSettingsForm.allowAllTitle == "Allow all")
    }

    @Test("A box shows the edits of its project's item; Allow all saves them and approves the rest as shown")
    func editedCommands() async throws {
        let fixture = try fixture(inApp: true)
        defer { fixture.remove() }
        let app = try #require(fixture.benches[0].app)
        fixture.backend.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .projectFile,
                setup: "make up",
                teardown: "make down"
            )
        }
        fixture.admin.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(by: .projectFile, setup: "npm ci", teardown: nil)
        }
        let selection = fixture.selection(showing: fixture.folder)
        selection.select(1)
        selection.form.setup = "make up --build"
        selection.select(0)
        await selection.readWaits(of: 1)
        await selection.readWaits(of: 2)
        let waiting = selection.waitingProjects
        #expect(waiting.map(\.edited) == [[.setup: "make up --build"], [:]])
        let backendBox = try #require(waiting.first?.waits.commands)
        #expect(
            WorkspaceSettingsForm.allowCommands(backendBox, edited: waiting[0].edited).map(\.isEdited) == [true, false]
        )

        await selection.allowNow(waiting)
        let backend = app.preferences.preferences(for: fixture.backend.project.root)
        #expect(backend.setupCommand == "make up --build" && backend.teardownCommand == "make down")
        #expect(backend.pendingCommands == nil && fixture.backend.settings.snapshot().isApproved)
        let admin = app.preferences.preferences(for: fixture.admin.project.root)
        #expect(admin.setupCommand == "npm ci" && admin.pendingCommands == nil)
        #expect(fixture.admin.settings.snapshot().isApproved)
        #expect(selection.waitingProjects.isEmpty)

        // Allow saved the edit: Done saves nothing again, and Cancel, which saves nothing, keeps it.
        let revision = fixture.backend.settings.revision
        #expect(selection.save())
        #expect(fixture.backend.settings.revision == revision)
        #expect(app.preferences.preferences(for: fixture.backend.project.root).setupCommand == "make up --build")
    }

    @Test("An agent's request about a project's commands waits on the folder; Allow all makes it, Decline forgets it")
    func agentRequests() async throws {
        let fixture = try fixture(inApp: true)
        defer { fixture.remove() }
        let app = try #require(fixture.benches[0].app)
        fixture.backend.updatePreferences { entry in
            entry.setupCommand = "make up"
            entry.ask([.setup: "npm ci"])
        }
        fixture.admin.updatePreferences { $0.ask([.teardown: "make down"]) }
        let selection = fixture.selection(showing: fixture.folder)
        for index in [1, 2] { await selection.readWaits(of: index) }
        #expect(selection.options.map(\.note) == ["folder", "waits", "waits"])
        let waiting = selection.waitingProjects
        #expect(waiting.map(\.waits.hasOwnBox) == [false, false])
        #expect(waiting.map { $0.waits.asked?.names } == ["Setup", "Teardown"])

        selection.decline(try #require(waiting[1].waits.asked), of: waiting[1])
        await selection.readWaits(of: 2)
        #expect(app.preferences.preferences(for: fixture.admin.project.root).commandsRequest == nil)

        await selection.allowNow(selection.waitingProjects)
        #expect(app.preferences.preferences(for: fixture.backend.project.root).setupCommand == "npm ci")
        #expect(selection.waitingProjects.isEmpty)
    }

    @Test("A project whose allowed commands' script changed since waits, its box naming the script; Allow clears it")
    func changedScripts() async throws {
        let fixture = try fixture(inApp: true)
        defer { fixture.remove() }
        let scripts = fixture.benches[1].root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try Data("echo one\n".utf8).write(to: scripts.appending(path: "setup.sh"))
        await fixture.backend.settings.reload()
        fixture.backend.updatePreferences {
            $0.pendingCommands = PendingWorkspaceCommands(
                by: .projectFile,
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: nil
            )
        }
        let allowed = try #require(fixture.backend.settings.snapshot().pending).commands
        #expect(await fixture.backend.settings.allowWorkspaceCommands(shown: allowed))
        let selection = fixture.selection(showing: fixture.folder)
        await selection.readWaits(of: 1)
        #expect(selection.mark(of: 1) == "setup")

        try Data("echo two\n".utf8).write(to: scripts.appending(path: "setup.sh"))
        await fixture.backend.settings.reload()
        await selection.readWaits(of: 1)
        #expect(selection.mark(of: 1) == "waits")
        let waits = try #require(selection.waitingProjects.first?.waits)
        let changed = try #require(waits.changedScripts)
        #expect(waits.commands == nil)
        #expect(changed.files == [".drakkar/workspace/setup.sh"])
        #expect(changed.commands.setup == "sh .drakkar/workspace/setup.sh")
        #expect(WorkspaceSettingsForm.waitingAllowTitle(waits) == "Allow")

        await selection.allowNow(selection.waitingProjects)
        #expect(selection.waitingProjects.isEmpty)
        #expect(selection.mark(of: 1) == "setup")
        let settings = fixture.backend.settings.snapshot()
        #expect(settings.isApproved && settings.changedScripts.isEmpty)
    }

    @Test("A box shows the files git sees of a project's waiting copied lines under Copy; Allow hides them")
    func waitingCopy() async throws {
        let fixture = try fixture(inApp: true)
        defer { fixture.remove() }
        let app = try #require(fixture.benches[0].app)
        let bench = fixture.benches[1]
        try await bench.run(["init", "-q", "-b", "main"])
        for name in [".env.testing", ".env.local"] {
            FileManager.default.createFile(
                atPath: bench.root.appending(path: name).path(percentEncoded: false),
                contents: Data("KEY=1\n".utf8)
            )
        }
        fixture.backend.updatePreferences { entry in
            entry.copyPaths = [".env*", "/.env.testing"]
            entry.pendingLines = [".env*", "/.env.testing"]
        }
        let selection = fixture.selection(showing: fixture.folder)
        await selection.readWaits(of: 1)
        let waits = try #require(selection.waitingProjects.first?.waits)
        #expect(
            waits.copy == [
                CopyLinePaths(line: ".env*", paths: [".env.local", ".env.testing"]),
                CopyLinePaths(line: "/.env.testing", paths: [".env.testing"]),
            ]
        )
        #expect(waits.copiedPaths == [".env.local", ".env.testing"])
        #expect(WorkspaceSettingsForm.waitingAllowTitle(waits) == "Ignore on this Mac")
        #expect(selection.mark(of: 1) == "waits")

        await selection.allowNow(selection.waitingProjects)
        let exclude = try String(contentsOf: bench.root.appending(path: ".git/info/exclude"), encoding: .utf8)
        let lines = exclude.split(separator: "\n").filter { $0.hasPrefix("/.env") }
        #expect(lines == ["/.env.local", "/.env.testing"])
        #expect(selection.waitingProjects.isEmpty)
        #expect(app.preferences.preferences(for: fixture.backend.project.root).pendingLines.isEmpty)
    }
}

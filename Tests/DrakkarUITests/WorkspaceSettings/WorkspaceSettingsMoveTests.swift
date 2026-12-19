import AppKit
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: Stored in This Mac ↔ Project keeps what the user does meanwhile", .hangGuard)
struct WorkspaceSettingsMoveTests {
    /// The project `shop` on a git repository with `notes.md`, its store in an app of its own.
    private struct Fixture {
        let bench: BenchProject
        let app: AppStore

        var project: ProjectStore { bench.store }

        func remove() { bench.remove() }
    }

    private func fixture() async throws -> Fixture {
        let bench = try BenchProject(name: "shop")
        try await bench.run(["init", "-q", "-b", "main"])
        FileManager.default.createFile(
            atPath: bench.root.appending(path: "notes.md").path(percentEncoded: false),
            contents: Data("notes\n".utf8)
        )
        let app = AppStore(
            services: bench.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        bench.store.app = app
        return Fixture(bench: bench, app: app)
    }

    @Test("A command typed while This Mac → Project writes the file stays in view: the file took over, Reload")
    func typedWhileMovingToProject() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let form = WorkspaceSettingsForm(project: fixture.project)
        await form.firstRead()

        form.saveToRepository()
        form.setup = "npm ci"
        #expect(await eventually { form.isOverridden || form.isFromRepository })
        #expect(form.isOverridden)
        #expect(form.setup == "npm ci")
        #expect(fixture.project.settings.snapshot().source == .repoFile)
    }

    @Test("A shared line added while Project → This Mac moves the file back stays in the card")
    func addedWhileMovingToThisMac() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        let form = WorkspaceSettingsForm(project: fixture.project)
        await form.firstRead()
        form.saveToRepository()
        #expect(await eventually { form.isFromRepository })

        form.moveToThisMac()
        form.addCopy([fixture.bench.root.appending(path: "notes.md")], shared: true)
        #expect(form.isSharedLine("/notes.md"))
        #expect(await eventually { !form.isFromRepository })
        #expect(form.isSharedLine("/notes.md"))
        #expect(form.hasEdits)
    }
}

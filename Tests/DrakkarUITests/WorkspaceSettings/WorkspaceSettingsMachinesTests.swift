import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: the Machine select of a project on several machines")
struct WorkspaceSettingsMachinesTests {
    /// sundial on this Mac, on dev-1 and on home-server, each a store of its own folder with the same app.
    private struct Fixture {
        let benches: [BenchProject]
        let app: AppStore

        var mac: ProjectStore { benches[0].store }
        var dev: ProjectStore { benches[1].store }
        var home: ProjectStore { benches[2].store }

        var machines: [WorkspaceSettingsMachine] {
            [
                WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: mac),
                WorkspaceSettingsMachine(name: "dev-1", isThisMac: false, store: dev),
                WorkspaceSettingsMachine(name: "home-server", isThisMac: false, store: home),
            ]
        }

        /// The card opened on `project`, home-server offline.
        func card(showing project: ProjectStore) -> WorkspaceSettingsMachines {
            let card = WorkspaceSettingsMachines(project: project, machines: machines)
            card.isReachable = { $0 != "home-server" }
            return card
        }

        func remove() { benches.forEach { $0.remove() } }
    }

    private func fixture() throws -> Fixture {
        let benches = try (0..<3).map { _ in try BenchProject(name: "sundial") }
        let app = AppStore(services: benches[0].store.services, thisMac: .inProcess())
        for bench in benches { bench.store.app = app }
        return Fixture(benches: benches, app: app)
    }

    @Test("The select lists every machine with its icon, opens on the card's own, and an offline one is grey")
    func options() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.dev)
        #expect(card.showsMachines)
        #expect(card.selected == 1)
        #expect(card.machine?.name == "dev-1" && card.machine?.inSentence == "dev-1")
        #expect(card.form.project === fixture.dev)
        let options = card.options
        #expect(options.map(\.label) == ["This Mac", "dev-1", "home-server"])
        #expect(options.map(\.icon) == [.mac, .server, .server])
        #expect(options.map(\.note) == [nil, nil, "offline"])
        #expect(options.map(\.isEnabled) == [true, true, false])
        #expect(options[2].noteColor == Theme.Color.textDisabled)
        #expect(fixture.machines[0].inSentence == "this Mac")
    }

    @Test("A project on one machine has no select, nor one the card does not know the machine of")
    func noSelect() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let one = WorkspaceSettingsMachines(project: fixture.mac, machines: [fixture.machines[0]])
        #expect(!one.showsMachines)
        #expect(one.machine?.name == "This Mac")
        let unknown = WorkspaceSettingsMachines(project: fixture.mac, machines: [])
        #expect(!unknown.showsMachines && unknown.machine == nil)
        #expect(unknown.form.project === fixture.mac)
    }

    @Test("Each machine keeps its edits until Done, which saves every machine shown; an offline one is not picked")
    func switchKeepsEdits() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        card.startCounting()
        #expect(fixture.mac.workspaceSettingsOpenCount == 1)
        card.form.setup = "make mac"
        let mac = card.form
        card.select(1)
        #expect(card.form.project === fixture.dev)
        #expect(card.form.setup.isEmpty)
        #expect(fixture.mac.workspaceSettingsOpenCount == 0 && fixture.dev.workspaceSettingsOpenCount == 1)
        card.form.setup = "make dev"
        card.select(2)
        #expect(card.selected == 1)
        card.select(0)
        #expect(card.form === mac)
        #expect(card.form.setup == "make mac")
        #expect(card.shownForms.count == 2)
        #expect(card.save())
        #expect(fixture.app.preferences(for: fixture.mac.project.root).setupCommand == "make mac")
        #expect(fixture.app.preferences(for: fixture.dev.project.root).setupCommand == "make dev")
        #expect(fixture.app.preferences(for: fixture.home.project.root).setupCommand == nil)
        card.stopCounting()
        #expect([fixture.mac, fixture.dev, fixture.home].allSatisfy { $0.workspaceSettingsOpenCount == 0 })
    }

    @Test("Picking another machine saves nothing: only Done does")
    func pickSavesNothing() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        card.form.setup = "make mac"
        card.select(1)
        card.form.setup = "make dev"
        card.select(0)
        #expect(fixture.app.preferences(for: fixture.mac.project.root).setupCommand == nil)
        #expect(fixture.app.preferences(for: fixture.dev.project.root).setupCommand == nil)
    }

    @Test("The copy list is one for all machines: an edit on the one left shows on the one picked")
    func copyListFollows() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        let env = fixture.mac.project.root.appending(path: ".env.local")
        try Data("KEY=1\n".utf8).write(to: env)
        card.form.addCopy([env])
        let edited = card.form.copyRows.map(\.title)
        #expect(edited.contains(".env.local"))
        card.select(1)
        #expect(card.form.copyRows.map(\.title) == edited)
        // The setup of the machine picked stays its own.
        #expect(card.form.setup.isEmpty)
    }

    @Test("The line under Stored in names the machine while the card offers several")
    func storedInLine() {
        let folder = DrakkarFolderFiles()
        #expect(
            WorkspaceSettingsForm.storedInLine(
                isFromRepository: false,
                sharing: .committed,
                folder: folder,
                machine: "dev-1"
            ) == "Only you see these settings, on dev-1."
        )
        #expect(
            WorkspaceSettingsForm.storedInLine(
                isFromRepository: false,
                sharing: .committed,
                folder: folder,
                machine: "this Mac"
            ) == "Only you see these settings, on this Mac."
        )
        #expect(
            WorkspaceSettingsForm.storedInLine(
                isFromRepository: true,
                sharing: .committed,
                folder: DrakkarFolderFiles(hasFiles: true, isTracked: true),
                machine: "dev-1"
            ) == "In .drakkar/workspace/workspace.json on dev-1 — commit it to share."
        )
        #expect(
            WorkspaceSettingsForm.storedInLine(
                isFromRepository: true,
                sharing: .committed,
                folder: DrakkarFolderFiles(hasFiles: true, isTracked: true),
                name: "api",
                place: .member(folder: "ivroshe"),
                machine: "dev-1"
            ) == "In api/.drakkar/workspace/workspace.json on dev-1 — commit it in api."
        )
    }
}

import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: the Machine select of a project on several machines", .hangGuard)
struct WorkspaceSettingsMachinesTests {
    /// sundial on this Mac, on dev-1 and on home-server, each a store of its own folder with the same app.
    private struct Fixture {
        let benches: [BenchProject]
        let app: AppStore
        /// Where each machine keeps its entry, the shared settings replicated between them.
        let kept: ReplicatedPreferences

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

        /// Brings the replicas of the shared settings of every machine together.
        func sync() { kept.sync(benches.map(\.store.project.root)) }

        func remove() { benches.forEach { $0.remove() } }
    }

    private func fixture() throws -> Fixture {
        let benches = try (0..<3).map { _ in try BenchProject(name: "sundial") }
        let kept = ReplicatedPreferences()
        var services = benches[0].store.services
        services.preferences = kept
        let thisMac = LocalHost.inProcess()
        // Send goes through this Mac's host, whose calls wait for this first handshake.
        Task { _ = try? await thisMac.client.connect(over: await thisMac.connect()) }
        let app = AppStore(services: services, thisMac: thisMac)
        for bench in benches { bench.store.app = app }
        return Fixture(benches: benches, app: app, kept: kept)
    }

    /// Adds a file named `name` in the folder of `project` to the copy list the card shows.
    private func addCopy(_ name: String, of project: ProjectStore, in card: WorkspaceSettingsMachines) throws {
        let file = project.project.root.appending(path: name)
        try Data("KEY=1\n".utf8).write(to: file)
        card.form.addCopy([file])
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

    @Test("The copy list is the same whichever machine is picked: a line shows while any machine has it")
    func listAcrossMachines() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let dev = fixture.dev.project.root
        try FileManager.default.createDirectory(at: dev.appending(path: ".claude"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dev.appending(path: ".claude/settings.local.json"))
        let card = fixture.card(showing: fixture.mac)
        await card.firstRead()
        let titles = card.form.copyRows.map(\.title)
        // A default line shows only where it finds something; this Mac lacks it, dev-1 has it.
        let settings = try #require(card.form.copyRows.first { $0.title == ".claude/settings.local.json" })
        #expect(card.absenceText(of: settings) == "not on this Mac")
        card.select(1)
        await card.form.firstRead()
        #expect(card.form.project === fixture.dev)
        #expect(card.form.copyRows.map(\.title) == titles)
        card.select(0)
        #expect(card.form.copyRows.map(\.title) == titles)
        // On one machine the list shows only what that machine has.
        let one = WorkspaceSettingsMachines(project: fixture.mac, machines: [fixture.machines[0]])
        await one.firstRead()
        #expect(!one.form.copyRows.map(\.title).contains(".claude/settings.local.json"))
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

    @Test("The copy list edited on this Mac reaches a machine the card never showed once Done saved it")
    func copyListReachesMachineNotShown() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        try addCopy(".env.local", of: fixture.mac, in: card)
        #expect(card.save())
        #expect(fixture.kept.entry(of: fixture.mac.project.root)?.copyPaths?.contains(".env.local") == true)
        #expect(fixture.kept.entry(of: fixture.dev.project.root)?.copyPaths == nil)
        fixture.sync()
        let mac = fixture.kept.entry(of: fixture.mac.project.root)
        let dev = fixture.kept.entry(of: fixture.dev.project.root)
        #expect(dev?.copyPaths?.contains(".env.local") == true)
        #expect(dev?.copyPaths == mac?.copyPaths)
    }

    @Test("Edited on two machines, the copy list as last edited is the one every machine keeps after Done")
    func lastCopyListEditWins() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        try addCopy(".env.local", of: fixture.mac, in: card)
        card.select(1)
        try addCopy(".secrets", of: fixture.dev, in: card)
        #expect(card.save())
        let saved = { (project: ProjectStore) in fixture.app.preferences(for: project.project.root).copyPaths ?? [] }
        #expect(saved(fixture.dev).contains(".env.local") && saved(fixture.dev).contains(".secrets"))
        #expect(saved(fixture.mac) == saved(fixture.dev))
        fixture.sync()
        for project in [fixture.mac, fixture.dev, fixture.home] {
            #expect(fixture.kept.entry(of: project.project.root)?.copyPaths == saved(fixture.dev))
        }
    }

    @Test("An edit that takes the copy list back on another machine shows on the first, and Done keeps it as it was")
    func copyListTakenBack() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        let before = card.form.copyRows.map(\.title)
        try addCopy(".env.local", of: fixture.mac, in: card)
        card.select(1)
        let row = try #require(card.form.copyRows.first { $0.title == ".env.local" })
        card.form.removeCopy(row)
        card.select(0)
        #expect(card.form.copyRows.map(\.title) == before)
        #expect(card.save())
        #expect(fixture.app.preferences(for: fixture.mac.project.root).copyPaths == nil)
        #expect(fixture.app.preferences(for: fixture.dev.project.root).copyPaths == nil)
    }

    @Test("A line lacking on some machines names them, Send taking it from the one shown, else the first that has it")
    func absence() {
        let has: [String: CopyMatch] = [".env.testing": .file, ".env*": .files(2), "!secret": .unknown]
        let lacks: [String: CopyMatch] = [".env.testing": .notFound, ".env*": .notFound, "!secret": .unknown]
        // This Mac has it, dev-1 and nas lack it.
        let several = WorkspaceSettingsMachines.absence(
            of: ".env.testing",
            found: [0: has, 1: lacks, 2: lacks],
            shown: 0
        )
        #expect(several == CopyLineAbsence(machines: [1, 2], source: 0))
        #expect(
            WorkspaceSettingsMachines.absenceText(several ?? CopyLineAbsence(machines: []), names: ["dev-1", "nas"])
                == "not on 2 machines"
        )
        #expect(
            WorkspaceSettingsMachines.absenceText(CopyLineAbsence(machines: [1], source: 0), names: ["dev-1"])
                == "not on dev-1"
        )
        #expect(WorkspaceSettingsForm.notOnHint(["dev-1", "nas"]) == "Not on dev-1, nas")
        // nas offline tells nothing: only dev-1 lacks it.
        #expect(
            WorkspaceSettingsMachines.absence(of: ".env*", found: [0: has, 1: lacks], shown: 1)
                == CopyLineAbsence(machines: [1], source: 0)
        )
        // This Mac shown lacks it: Send takes it from the first machine that has it.
        #expect(
            WorkspaceSettingsMachines.absence(of: "/.env.testing", found: [0: lacks, 1: lacks, 2: has], shown: 0)
                == CopyLineAbsence(machines: [0, 1], source: 2)
        )
        // No machine that answers has it: no Send.
        let nowhere = WorkspaceSettingsMachines.absence(of: ".env.testing", found: [0: lacks, 1: lacks], shown: 0)
        #expect(nowhere == CopyLineAbsence(machines: [0, 1], source: nil))
        #expect(
            WorkspaceSettingsMachines.absenceText(
                nowhere ?? CopyLineAbsence(machines: []),
                names: ["this Mac", "dev-1"]
            )
                == "not on any machine"
        )
        // Everywhere, a line no machine can check, and one not read yet: nothing to say.
        #expect(WorkspaceSettingsMachines.absence(of: ".env.testing", found: [0: has, 1: has], shown: 0) == nil)
        #expect(WorkspaceSettingsMachines.absence(of: "!secret", found: [0: has, 1: lacks], shown: 0) == nil)
        #expect(WorkspaceSettingsMachines.absence(of: "vendor/", found: [0: has, 1: lacks], shown: 0) == nil)
        #expect(
            WorkspaceSettingsForm.sendHint(from: "this Mac", to: ["dev-1", "nas"])
                == "Sends it from this Mac to dev-1 and nas now"
        )
    }

    @Test("Send under a line puts the file on the machine that lacks it at once, with a notice, and the line goes")
    func sendToMachineThatLacksIt() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        try addCopy(".env.testing", of: fixture.mac, in: card)
        await card.readCopyPresence()
        let row = try #require(card.form.copyRows.first { $0.title == ".env.testing" })
        // home-server is offline: it says nothing.
        #expect(card.absenceText(of: row) == "not on dev-1")
        #expect(card.absence(of: row)?.source == 0)

        await card.send(row)
        let sent = fixture.dev.project.root.appending(path: ".env.testing")
        #expect(try String(contentsOf: sent, encoding: .utf8) == "KEY=1\n")
        #expect(card.absenceText(of: row) == nil)
        guard case .filesSent(let notice) = fixture.mac.notice else {
            Issue.record("no notice of the send: \(String(describing: fixture.mac.notice))")
            return
        }
        #expect(notice.title == "Sent .env.testing to dev-1")
        #expect(notice.text == "1 file")
        #expect(notice.origin == "Workspace settings")
        #expect(notice.show?.machine == "dev-1" && notice.show?.item.path == ".env.testing")
        // Sent at once: nothing waits for Done.
        #expect(fixture.app.preferences(for: fixture.dev.project.root).copyPaths == nil)
    }

    @Test("A line this Mac lacks comes from the machine that has it, and one Send goes to every machine lacking it")
    func sendFromAnotherMachineToSeveral() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        try Data("PRIVATE\n".utf8).write(to: fixture.dev.project.root.appending(path: "oauth.key"))
        // Picked on this Mac, which lacks it.
        card.form.addCopy([fixture.mac.project.root.appending(path: "oauth.key")])
        await card.readCopyPresence()
        let row = try #require(card.form.copyRows.first { $0.title == "oauth.key" })
        #expect(card.absenceText(of: row) == "not on 2 machines")
        #expect(card.absenceHint(of: row) == "Not on this Mac, home-server")
        #expect(card.absence(of: row)?.source == 1)
        #expect(
            card.sendChoices(of: row) == [
                CopySendChoice(
                    title: "Send to This Mac",
                    targets: [0],
                    hint: "Sends it from dev-1 to this Mac now"
                ),
                CopySendChoice(
                    title: "Send to home-server",
                    targets: [2],
                    hint: "Sends it from dev-1 to home-server now"
                ),
                CopySendChoice(
                    title: "Send to all of them",
                    targets: [0, 2],
                    hint: "Sends it from dev-1 to this Mac and home-server now"
                ),
            ]
        )
        // What the line finds where it is, not `not found`.
        #expect(card.meta(of: row).isEmpty)

        await card.send(row)
        for project in [fixture.mac, fixture.home] {
            let file = project.project.root.appending(path: "oauth.key")
            #expect(try String(contentsOf: file, encoding: .utf8) == "PRIVATE\n")
        }
        #expect(card.absenceText(of: row) == nil)
        guard case .filesSent(let notice) = fixture.mac.notice else {
            Issue.record("no notice of the send: \(String(describing: fixture.mac.notice))")
            return
        }
        #expect(notice.title == "Sent oauth.key to This Mac, home-server")
    }

    @Test("Send to one machine of a line several lack puts it there only; the line then names the one still lacking it")
    func sendToOnePicked() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        try addCopy(".env.testing", of: fixture.mac, in: card)
        await card.readCopyPresence()
        let row = try #require(card.form.copyRows.first { $0.title == ".env.testing" })
        #expect(card.absenceText(of: row) == "not on 2 machines")

        await card.send(row, to: [1])
        let sent = { (project: ProjectStore) in
            FileManager.default.fileExists(atPath: project.project.root.appending(path: ".env.testing").path())
        }
        #expect(sent(fixture.dev) && !sent(fixture.home))
        #expect(card.absenceText(of: row) == "not on home-server")
        #expect(card.absenceHint(of: row) == nil)
        #expect(card.sendChoices(of: row)?.map(\.title) == ["Send to home-server"])

        await card.send(row, to: [2])
        #expect(card.absenceText(of: row) == nil)
        // Everywhere: the menu of a right click says why it has nothing to send.
        #expect(
            card.sendChoices(of: row) == [CopySendChoice(title: "Send", targets: [], note: "on every machine")]
        )
        // `.drakkar/workspace/` has no menu.
        let scripts = WorkspaceCopyRow(pattern: ".drakkar/workspace/", title: ".drakkar/workspace/", kind: .scripts)
        #expect(card.sendChoices(of: scripts) == nil)
    }

    @Test("On two machines the grey item of a right click names the other machine and why")
    func greySendOnTwoMachines() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: Array(fixture.machines.prefix(2)))
        try addCopy(".env.testing", of: fixture.mac, in: card)
        try Data("KEY=1\n".utf8).write(to: fixture.dev.project.root.appending(path: ".env.testing"))
        card.form.addCopy([fixture.mac.project.root.appending(path: "gone.txt")])
        await card.readCopyPresence()
        let everywhere = try #require(card.form.copyRows.first { $0.title == ".env.testing" })
        #expect(
            card.sendChoices(of: everywhere)
                == [CopySendChoice(title: "Send to dev-1", targets: [], note: "on every machine")]
        )
        let nowhere = try #require(card.form.copyRows.first { $0.title == "gone.txt" })
        #expect(
            card.sendChoices(of: nowhere)
                == [CopySendChoice(title: "Send to dev-1", targets: [], note: "not on any machine")]
        )
        #expect(card.sendChoices(of: nowhere)?.first?.isEnabled == false)
    }

    @Test("Send of a pattern sends the files it finds; a line no machine has says so, without Send")
    func sendPatternAndNowhere() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        try Data("A=1\n".utf8).write(to: fixture.mac.project.root.appending(path: ".env.local"))
        try Data("B=1\n".utf8).write(to: fixture.mac.project.root.appending(path: ".env.testing"))
        let root = fixture.mac.project.root
        card.form.addCopy([root.appending(path: "gone.txt")])
        await card.readCopyPresence()
        let gone = try #require(card.form.copyRows.first { $0.title == "gone.txt" })
        #expect(card.absenceText(of: gone) == "not on any machine")
        #expect(card.absence(of: gone)?.source == nil)
        #expect(card.meta(of: gone).isEmpty)

        let pattern = WorkspaceCopyRow(pattern: ".env*", title: ".env*", kind: .line)
        card.found[0]?[".env*"] = .files(2)
        card.found[1]?[".env*"] = .notFound
        #expect(card.absenceText(of: pattern) == "not on dev-1")
        await card.send(pattern)
        let dev = fixture.dev.project.root
        #expect(try String(contentsOf: dev.appending(path: ".env.local"), encoding: .utf8) == "A=1\n")
        #expect(try String(contentsOf: dev.appending(path: ".env.testing"), encoding: .utf8) == "B=1\n")
        guard case .filesSent(let notice) = fixture.mac.notice else {
            Issue.record("no notice of the send: \(String(describing: fixture.mac.notice))")
            return
        }
        #expect(notice.title == "Sent .env* to dev-1" && notice.text == "2 files")
    }

    @Test("Send of a pattern whose folder the machine cannot list says why, and nothing goes")
    func sendPatternReadFails() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        // The machine may not read `config`: it cannot list it.
        let config = fixture.mac.project.root.appending(path: "config", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: config.path(percentEncoded: false))
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: config.path(percentEncoded: false)
            )
        }
        card.form.addCopy([fixture.mac.project.root.appending(path: "gone.txt")])
        await card.readCopyPresence()
        let pattern = WorkspaceCopyRow(pattern: "config/*.env", title: "config/*.env", kind: .line)
        card.found[0]?["config/*.env"] = .files(1)
        card.found[1]?["config/*.env"] = .notFound

        await card.send(pattern)
        guard case .filesSent(let notice) = fixture.mac.notice else {
            Issue.record("no notice of the send: \(String(describing: fixture.mac.notice))")
            return
        }
        #expect(notice.tone == .error)
        #expect(notice.title == "Couldn’t send config/*.env to dev-1")
        #expect(!notice.text.isEmpty)
        #expect(notice.origin == "Workspace settings")
        #expect(!FileManager.default.fileExists(atPath: fixture.dev.project.root.appending(path: "config").path()))
    }

    @Test("A project on one machine reads nothing and keeps `not found`")
    func oneMachineKeepsNotFound() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: [fixture.machines[0]])
        card.form.addCopy([fixture.mac.project.root.appending(path: "gone.txt")])
        await card.readCopyPresence()
        #expect(card.found.isEmpty)
        let row = WorkspaceCopyRow(pattern: "gone.txt", title: "gone.txt", kind: .line, meta: "not found")
        #expect(card.absenceText(of: row) == nil)
        #expect(card.meta(of: row) == "not found")
    }

    @Test("Each note is a sentence under its name, and the ports and variables wait behind ⓘ")
    func help() {
        #expect(
            WorkspaceSettingsForm.noteSentence("runs when a deleted workspace is erased")
                == "Runs when a deleted workspace is erased."
        )
        #expect(
            WorkspaceSettingsForm.commandsHelp(place: .project, name: "sundial") == [
                "Each workspace gets 10 ports: `$PORT`, `$DRAKKAR_PORT_BASE`…`$DRAKKAR_PORT_BASE+9`.",
                "Setup, full setup and teardown get `$DRAKKAR_WORKSPACE` (ws-4), `$DRAKKAR_WORKSPACE_INDEX` (4) and "
                    + "`$DRAKKAR_WORKSPACE_KEY` (ws_4) for database names; ports come from `$DRAKKAR_PORT_BASE`.",
            ]
        )
        let member = WorkspaceSettingsForm.commandsHelp(place: .member(folder: "ivroshe"), name: "api")
        #expect(member.first?.hasPrefix("Each project of a workspace gets 10 ports") == true)
        #expect(
            member.last?.hasSuffix(
                "In a workspace of ivroshe they run in its `api/` folder; `$DRAKKAR_PROJECTS` lists the projects in it."
            ) == true
        )
        let shown = InfoPopover(title: "Ports and variables", paragraphs: member, width: 320)
        #expect(
            shown.texts.first
                == "Each project of a workspace gets 10 ports: $PORT, $DRAKKAR_PORT_BASE…$DRAKKAR_PORT_BASE+9."
        )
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

/// The entries of the projects' places, each root a machine of its own with its replica of the shared settings, as
/// the hosts keep them: a change records the shared settings it names, and ``sync()`` brings the replicas together,
/// the latest write of each winning, as the replica runner does.
private final class ReplicatedPreferences: ProjectPreferencesStorage {
    private struct Machine {
        var entry: ProjectPreferences
        var replica: PreferencesReplica
    }

    private let machines = Mutex<[String: Machine]>([:])
    /// The clock of the writes: each later than the one before.
    private let clock = Mutex<Int64>(1_000)

    func load() async -> [ProjectPreferences]? { machines.withLock { $0.values.map(\.entry) } }

    func keep(_ entry: ProjectPreferences, previous: ProjectPreferences) {
        guard let change = try? ProjectPreferencesChange(from: previous, to: entry) else { return }
        let now = clock.withLock { now in
            now += 1
            return now
        }
        let key = ProjectPreferencesChange.key(of: entry.root)
        machines.withLock { machines in
            var machine =
                machines[key]
                ?? Machine(entry: ProjectPreferences(root: entry.root), replica: PreferencesReplica(id: key))
            if let changed = try? change.applied(to: [machine.entry]).first { machine.entry = changed }
            machine.replica.record(machine.entry, keys: Array(change.values.keys) + change.removed, now: now)
            machines[key] = machine
        }
    }

    func flush() async {}

    /// Brings the replicas of the machines of `roots` together and lays what each took over its entry.
    func sync(_ roots: [URL]) {
        machines.withLock { machines in
            let keys = roots.map(ProjectPreferencesChange.key(of:))
            for (key, root) in zip(keys, roots) where machines[key] == nil {
                machines[key] = Machine(entry: ProjectPreferences(root: root), replica: PreferencesReplica(id: key))
            }
            for _ in 0..<2 {
                for from in keys {
                    for to in keys where to != from {
                        guard let source = machines[from], let target = machines[to] else { continue }
                        machines[to]?.replica.apply(source.replica.changes(since: target.replica.position))
                    }
                }
            }
            for key in keys {
                guard let machine = machines[key], let change = machine.replica.change(of: machine.entry),
                    let entry = try? change.applied(to: [machine.entry]).first
                else { continue }
                machines[key]?.entry = entry
            }
        }
    }

    /// The entry the machine of `root` keeps.
    func entry(of root: URL) -> ProjectPreferences? {
        machines.withLock { $0[ProjectPreferencesChange.key(of: root)]?.entry }
    }
}

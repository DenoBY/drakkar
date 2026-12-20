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
        let kept = ReplicatedPreferences()
        let thisMac = LocalHost.inProcess()
        // Send goes through this Mac's host, whose calls wait for this first handshake.
        Task { _ = try? await thisMac.client.connect(over: await thisMac.connect()) }
        let benches = try BenchProject.sharingApp(["sundial", "sundial", "sundial"]) { services in
            var services = services
            services.preferences = kept
            return AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        }
        let app = try #require(benches[0].app)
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

    @Test("The files on every machine are the same whichever machine is picked; each machine shows its own")
    func listAcrossMachines() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        for store in [fixture.mac, fixture.dev, fixture.home] {
            store.settings.saveSharedCopyList(SharedCopyList(sync: ["notes.md"]))
        }
        let shown = fixture.mac.settings.snapshot()
        fixture.mac.settings.saveWorkspaceSettings(
            setup: nil,
            teardown: nil,
            copy: shown.copy + [".env.local"],
            shown: shown
        )
        let card = fixture.card(showing: fixture.mac)
        await card.firstRead()
        #expect(card.form.sharedRows.map(\.title) == ["notes.md"])
        #expect(card.form.ownRows.contains { $0.title == ".env.local" })
        card.select(1)
        await card.form.firstRead()
        #expect(card.form.project === fixture.dev)
        #expect(card.form.sharedRows.map(\.title) == ["notes.md"])
        #expect(!card.form.ownRows.contains { $0.title == ".env.local" })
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
        #expect(fixture.mac.settings.openCount == 1)
        card.form.setup = "make mac"
        let mac = card.form
        card.select(1)
        #expect(card.form.project === fixture.dev)
        #expect(card.form.setup.isEmpty)
        #expect(fixture.mac.settings.openCount == 0 && fixture.dev.settings.openCount == 1)
        card.form.setup = "make dev"
        card.select(2)
        #expect(card.selected == 1)
        card.select(0)
        #expect(card.form === mac)
        #expect(card.form.setup == "make mac")
        #expect(card.shownForms.count == 2)
        #expect(card.save())
        #expect(fixture.app.preferences.preferences(for: fixture.mac.project.root).setupCommand == "make mac")
        #expect(fixture.app.preferences.preferences(for: fixture.dev.project.root).setupCommand == "make dev")
        #expect(fixture.app.preferences.preferences(for: fixture.home.project.root).setupCommand == nil)
        card.stopCounting()
        #expect([fixture.mac, fixture.dev, fixture.home].allSatisfy { $0.settings.openCount == 0 })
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
        #expect(fixture.app.preferences.preferences(for: fixture.mac.project.root).setupCommand == nil)
        #expect(fixture.app.preferences.preferences(for: fixture.dev.project.root).setupCommand == nil)
    }

    @Test("The files on every machine are one list: an edit on the one left shows on the one picked; its own do not")
    func copyListFollows() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        let env = fixture.mac.project.root.appending(path: ".env.local")
        try Data("KEY=1\n".utf8).write(to: env)
        card.form.addCopy([env], shared: true)
        try addCopy(".env.mac", of: fixture.mac, in: card)
        #expect(card.form.sharedRows.map(\.title) == ["/.env.local"])
        card.select(1)
        #expect(card.form.sharedRows.map(\.title) == ["/.env.local"])
        #expect(!card.form.ownRows.contains { $0.title == "/.env.mac" })
        // The setup of the machine picked stays its own.
        #expect(card.form.setup.isEmpty)
    }

    @Test("The files on every machine edited on this Mac reach a machine the card never showed once Done saved them")
    func copyListReachesMachineNotShown() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        let env = fixture.mac.project.root.appending(path: ".env.local")
        try Data("KEY=1\n".utf8).write(to: env)
        card.form.addCopy([env], shared: true)
        try addCopy(".env.mac", of: fixture.mac, in: card)
        #expect(card.save())
        let mac = fixture.kept.entry(of: fixture.mac.project.root)
        #expect(mac?.sharedCopyList?.copy == ["/.env.local"])
        #expect(mac?.copyPaths?.contains("/.env.mac") == true)
        fixture.sync()
        for project in [fixture.dev, fixture.home] {
            let entry = fixture.kept.entry(of: project.project.root)
            #expect(entry?.sharedCopyList == mac?.sharedCopyList)
            // A machine's own list is never replicated.
            #expect(entry?.copyPaths == nil)
        }
    }

    @Test("Edited on two machines, the files on every machine as last edited are the ones every machine keeps")
    func lastCopyListEditWins() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        let mac = fixture.mac.project.root.appending(path: ".env.local")
        try Data("KEY=1\n".utf8).write(to: mac)
        card.form.addCopy([mac], shared: true)
        card.select(1)
        let dev = fixture.dev.project.root.appending(path: ".secrets")
        try Data("KEY=1\n".utf8).write(to: dev)
        card.form.addCopy([dev], shared: true)
        #expect(card.save())
        let saved = { (project: ProjectStore) in
            fixture.app.preferences.preferences(for: project.project.root).sharedCopyList?.copy ?? []
        }
        #expect(saved(fixture.dev) == ["/.env.local", "/.secrets"])
        #expect(saved(fixture.mac) == saved(fixture.dev))
    }

    @Test("An edit that takes the files on every machine back on another machine shows on the first; Done keeps them")
    func copyListTakenBack() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        let env = fixture.mac.project.root.appending(path: ".env.local")
        try Data("KEY=1\n".utf8).write(to: env)
        card.form.addCopy([env], shared: true)
        card.select(1)
        let row = try #require(card.form.sharedRows.first { $0.title == "/.env.local" })
        card.form.removeCopy(row)
        card.select(0)
        #expect(card.form.sharedRows.isEmpty)
        #expect(card.save())
        #expect(fixture.app.preferences.preferences(for: fixture.mac.project.root).sharedCopyList == nil)
        #expect(fixture.app.preferences.preferences(for: fixture.dev.project.root).sharedCopyList == nil)
    }

    @Test("A right click on a line of a machine's own files offers Send to each other machine that answers, then all")
    func sendChoices() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        try addCopy(".env.testing", of: fixture.mac, in: card)
        let row = try #require(card.form.ownRows.first { $0.title == "/.env.testing" })
        #expect(
            card.sendChoices(of: row) == [
                CopySendChoice(title: "Send to dev-1", targets: [1], hint: "Sends it from this Mac to dev-1 now"),
                CopySendChoice(
                    title: "Send to home-server",
                    targets: [2],
                    hint: "Sends it from this Mac to home-server now"
                ),
                CopySendChoice(
                    title: "Send to all of them",
                    targets: [1, 2],
                    hint: "Sends it from this Mac to dev-1 and home-server now"
                ),
            ]
        )
        // home-server offline: only dev-1.
        let offline = fixture.card(showing: fixture.mac)
        #expect(offline.sendChoices(of: row)?.map(\.title) == ["Send to dev-1"])
        // A shared line has no Send: Drakkar keeps it the same itself.
        var shared = row
        shared.isShared = true
        #expect(card.sendChoices(of: shared) == nil)
    }

    @Test("Send to of a line of a machine's own files puts it on that machine at once, with a notice")
    func sendToOne() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        try addCopy(".env.testing", of: fixture.mac, in: card)
        let row = try #require(card.form.ownRows.first { $0.title == "/.env.testing" })
        await card.send(row, to: [1])
        let sent = { (project: ProjectStore) in
            FileManager.default.fileExists(atPath: project.project.root.appending(path: ".env.testing").path())
        }
        #expect(sent(fixture.dev) && !sent(fixture.home))
        guard case .filesSent(let notice) = fixture.mac.notice else {
            Issue.record("no notice of the send: \(String(describing: fixture.mac.notice))")
            return
        }
        #expect(notice.title == "Sent .env.testing to dev-1")
        #expect(notice.text == "1 file")
        #expect(notice.origin == "Workspace settings")
        #expect(notice.show?.machine == "dev-1" && notice.show?.item.path == ".env.testing")
        // Sent at once: nothing waits for Done.
        #expect(fixture.app.preferences.preferences(for: fixture.dev.project.root).copyPaths == nil)
    }

    @Test("Send of a pattern sends the files it finds")
    func sendPattern() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = fixture.card(showing: fixture.mac)
        try Data("A=1\n".utf8).write(to: fixture.mac.project.root.appending(path: ".env.local"))
        try Data("B=1\n".utf8).write(to: fixture.mac.project.root.appending(path: ".env.testing"))
        let pattern = WorkspaceCopyRow(pattern: ".env*", title: ".env*", kind: .line)
        await card.send(pattern, to: [1])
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
        let pattern = WorkspaceCopyRow(pattern: "config/*.env", title: "config/*.env", kind: .line)
        await card.send(pattern, to: [1])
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

    // MARK: - Ignore

    /// The lines of `.git/info/exclude` of the repository of `project`; none while it has no such file.
    private func excluded(in project: ProjectStore) -> [String] {
        let file = project.project.root.appending(path: ".git/info/exclude")
        return ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    @Test("Ignore everywhere under a shared line git sees writes it on every machine that answers, not an offline one")
    func ignoreEverywhere() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        for bench in fixture.benches { try await bench.run(["init", "-q", "-b", "main"]) }
        for store in [fixture.mac, fixture.dev, fixture.home] {
            try Data("notes\n".utf8).write(to: store.project.root.appending(path: "notes.md"))
            // Copied: the bench's settings disk has no git to tell a synced line's facts.
            store.settings.saveSharedCopyList(SharedCopyList(copy: ["notes.md"]))
        }
        let card = fixture.card(showing: fixture.mac)
        await card.firstRead()
        let row = try #require(card.form.sharedRows.first { $0.title == "notes.md" })
        #expect(row.isVisibleToGit)
        #expect(card.ignoreTitle(for: row) == "Ignore everywhere")
        #expect(
            card.ignoreHint(for: row)
                == "Adds it to .git/info/exclude on This Mac and dev-1, not on home-server, which is offline; "
                + "nothing is committed"
        )
        await card.ignore(row)
        #expect(excluded(in: fixture.mac).contains("/notes.md"))
        #expect(excluded(in: fixture.dev).contains("/notes.md"))
        #expect(!excluded(in: fixture.home).contains("/notes.md"))
        #expect(card.form.sharedRows.first { $0.title == "notes.md" }?.isVisibleToGit == false)
    }

    @Test("Ignore under a line of a machine's own files names that machine and writes only there")
    func ignoreOnOneMachine() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        for bench in fixture.benches { try await bench.run(["init", "-q", "-b", "main"]) }
        for store in [fixture.mac, fixture.dev] {
            try Data("todo\n".utf8).write(to: store.project.root.appending(path: "todo.txt"))
            let shown = store.settings.snapshot()
            store.settings.saveWorkspaceSettings(
                setup: nil,
                teardown: nil,
                copy: shown.copy + ["todo.txt"],
                shown: shown
            )
        }
        let card = fixture.card(showing: fixture.dev)
        await card.firstRead()
        let row = try #require(card.form.ownRows.first { $0.title == "todo.txt" })
        #expect(row.isVisibleToGit && !row.isShared)
        #expect(card.ignoreTitle(for: row) == "Ignore on dev-1")
        #expect(card.ignoreHint(for: row) == "Adds it to .git/info/exclude on dev-1; nothing is committed")
        await card.ignore(row)
        #expect(excluded(in: fixture.dev).contains("/todo.txt"))
        #expect(!excluded(in: fixture.mac).contains("/todo.txt"))

        let mac = fixture.card(showing: fixture.mac)
        await mac.firstRead()
        let own = try #require(mac.form.ownRows.first { $0.title == "todo.txt" })
        #expect(mac.ignoreTitle(for: own) == "Ignore on This Mac")
        // A project only on this Mac keeps its words; one only on a server names the server.
        let alone = WorkspaceSettingsMachines(project: fixture.mac, machines: [fixture.machines[0]])
        #expect(alone.ignoreTitle(for: own) == "Ignore on this Mac")
        #expect(alone.ignoreHint(for: own) == "Adds it to .git/info/exclude on this Mac; nothing is committed")
        let server = WorkspaceSettingsMachines(project: fixture.dev, machines: [fixture.machines[1]])
        #expect(server.ignoreTitle(for: own) == "Ignore on dev-1")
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

import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import SwiftUI
import Testing

@testable import DrakkarState
@testable import DrakkarUI

private struct NoLaunchControl: LaunchControl {
    func bootstrap(plist: URL) async -> Int32 { 0 }
    func bootout(label: String) async -> Int32 { 0 }
    func kickstart(label: String) async -> Int32 { 0 }
    func status(label: String) async -> LaunchJobStatus { .notLoaded }
}

private struct NoKeychain: KeychainStore {
    func value(of account: String) async throws(KeychainError) -> String? { nil }
    func contains(_ account: String) async throws(KeychainError) -> Bool { false }
    func store(_ value: String, for account: String) async throws(KeychainError) {}
    func remove(_ account: String) async throws(KeychainError) {}
    func accounts() async throws(KeychainError) -> [String] { [] }
}

/// The page's actions on a real automation folder, with its files read.
///
/// A row picked right after an action comes before the action's first `await`: its queued work only starts once the
/// test waits.
@MainActor
private struct PageRig {
    let bench: BenchProject
    let app: AppStore
    let ui: AutomationsPageUI
    let slug: String
    /// The host of the automations, which lives as long as the rig: the services keep only its client.
    let automationHost: LocalHost

    var state: AutomationsPageState { ui.state }
    var automations: AutomationsStore { app.automations }

    init() async throws {
        bench = try BenchProject(name: "automations-actions")
        let folder = AppSupportFolder(url: bench.base.appending(path: "automations", directoryHint: .isDirectory))
        let agent = AutomationLaunchAgent(
            bundleID: "dev.drakkar.tests",
            launchAgents: bench.base.appending(path: "LaunchAgents", directoryHint: .isDirectory),
            program: "/usr/bin/false",
            control: NoLaunchControl()
        )
        var services = bench.store.services
        let host = LocalHost.inProcess(
            automations: .serving(
                folder,
                trash: FileFlowStore.trash(into: bench.base.appending(path: "Trash", directoryHint: .isDirectory))
            )
        )
        try await host.client.connect(over: await host.connect())
        automationHost = host
        let processes = SystemProcessRunner()
        let connections = ConnectionServices(
            folder: folder,
            keychain: NoKeychain(),
            client: MCPClient(),
            processes: processes
        )
        services.automations = AutomationServices(
            folder: folder,
            host: HostAutomations(client: host.client),
            inbox: HostInbox(client: host.client),
            connections: connections,
            background: AutomationBackgroundControl(
                agent: agent,
                ownsJob: false,
                processes: processes,
                program: "/usr/bin/false"
            ),
            launchAgent: agent,
            isFromApp: false,
            usesStandardFolder: false,
            agentChanges: AgentChangeLog(folder: folder),
            toldChanges: folder.automationToldLog,
            sessionFolder: AutomationSessionFolder(folder: folder),
            home: bench.base
        )
        let thisMac = LocalHost.inProcess(
            connections: MacConnectionsBook(services: connections, folder: folder, removesLeftValues: false)
        )
        try await thisMac.client.connect(over: await thisMac.connect())
        app = AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        ui = AutomationsPageUI(
            model: SettingsModel(
                app: app,
                updates: AppUpdates(updater: NoUpdates(), currentVersion: "0.1.0", app: app),
                languages: LanguageServersStore(scanner: NoLanguageServers()),
                settingsPath: "settings.json"
            )
        )
        slug = try await app.automations.create(Automation(id: UUID(), name: "Logs"), prompt: "Read.").slug
        await ui.actions.reload()
        state.select(slug: slug)
    }

    func write(_ path: String, _ text: String = "") async throws {
        try await automations.apply([.write(path: path, data: Data(text.utf8))], in: slug)
        await ui.actions.reload()
    }

    func text(_ path: String) async -> String? {
        (try? await automations.read(path, in: slug)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Types `name` in a naming opened by `start` and presses ↵.
    func give(_ name: String, start: () -> Void) throws {
        start()
        state.typeName(name)
        ui.actions.applyNaming(try #require(state.naming?.id))
    }

    func hasRow(_ path: String) -> Bool {
        state.files[slug]?.contains { $0.path == path } == true
    }

    /// The file `path` as its editor saves it.
    func file(_ path: String) -> AutomationEditedFile {
        AutomationEditedFile(slug: slug, path: path)
    }

    /// The file `path` on disk, written there by another program.
    func onDisk(_ path: String) throws -> URL {
        let folder = try #require(automations.entry(slug: slug)?.folder)
        return folder.appending(path: path, directoryHint: .notDirectory)
    }

    /// What the bar over the editor of `path` shows, `nil` without one.
    func conflict(_ path: String) -> ExternalChange? {
        state.conflicts[AutomationsPageState.textKey(slug, path)]
    }
}

@MainActor
@Suite("What the actions of Settings › Automations leave shown", .hangGuard)
struct AutomationsPageActionsTests {
    @Test("A new file opens, unless another row was picked while it was saved")
    func newFile() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }

        try rig.give("notes.md") { rig.state.startNaming(in: rig.slug, skill: nil) }
        #expect(await eventually { rig.state.openFile == "notes.md" })
        #expect(rig.state.selection == .automation(slug: rig.slug))

        try rig.give("later.md") { rig.state.startNaming(in: rig.slug, skill: nil) }
        rig.state.select(slug: "other")
        #expect(await eventually { rig.hasRow("later.md") })
        #expect(rig.state.selection == .automation(slug: "other"))
        #expect(rig.state.openFile == nil)

        rig.state.select(slug: rig.slug)
        try rig.give("third.md") { rig.state.startNaming(in: rig.slug, skill: nil) }
        rig.state.open(file: "notes.md", in: rig.slug)
        #expect(await eventually { rig.hasRow("third.md") })
        #expect(rig.state.openFile == "notes.md")
    }

    @Test("A file renamed stays open under its new name, unless another row was picked while it moved")
    func renamedFile() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        try await rig.write("notes.md")

        rig.state.open(file: "notes.md", in: rig.slug)
        try rig.give("renamed.md") { rig.state.startNaming(in: rig.slug, skill: nil, path: "notes.md") }
        #expect(await eventually { rig.state.openFile == "renamed.md" })

        try rig.give("again.md") { rig.state.startNaming(in: rig.slug, skill: nil, path: "renamed.md") }
        rig.state.open(file: AutomationsPage.promptFile, in: rig.slug)
        #expect(await eventually { rig.hasRow("again.md") })
        #expect(rig.state.openFile == AutomationsPage.promptFile)
    }

    @Test("A skill renamed keeps what it showed under the new name, unless another row was picked while it moved")
    func renamedSkill() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        try await rig.write("skills/one/\(AutomationSkillFile.fileName)", AutomationSkillFile(name: "one").text)
        try await rig.write("skills/one/notes.md")

        rig.state.open(file: "notes.md", ofSkill: "one", in: rig.slug)
        rig.ui.actions.renameSkill("one", to: "two", in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "two") })
        #expect(rig.state.openFile == "notes.md")

        rig.state.select(skill: "two", in: rig.slug)
        rig.ui.actions.renameSkill("two", to: "three", in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "three") })
        #expect(rig.state.openFile == nil)

        rig.state.open(file: "notes.md", ofSkill: "three", in: rig.slug)
        rig.ui.actions.renameSkill("three", to: "four", in: rig.slug)
        rig.state.select(slug: "other")
        #expect(await eventually { rig.hasRow("skills/four/notes.md") })
        #expect(rig.state.selection == .automation(slug: "other"))
        #expect(rig.state.openFile == nil)
    }

    @Test("A new skill and a copy of a skill show their form with their files under an expanded row")
    func newSkillExpanded() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let key = { (name: String) in AutomationsPageState.skillKey(rig.slug, name) }

        rig.ui.actions.newSkill(in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "new-skill") })
        #expect(rig.state.expanded.isSuperset(of: [rig.slug, key("new-skill")]))
        #expect(rig.state.openFile == nil)
        #expect(rig.hasRow("skills/new-skill/\(AutomationSkillFile.fileName)"))

        rig.state.toggle(key("new-skill"))
        rig.ui.actions.duplicateSkill("new-skill", in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "new-skill-copy") })
        #expect(rig.state.expanded.contains(key("new-skill-copy")))
        #expect(!rig.state.expanded.contains(key("new-skill")))
        #expect(rig.state.openFile == nil)
    }

    @Test("Text saved before a Delete comes back with Undo; a save after the file went does not bring it back")
    func saveAndDelete() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        try await rig.write("notes.md", "on disk")

        rig.ui.actions.saveText("typed", base: "on disk", of: rig.file("notes.md"))
        rig.ui.actions.deleteFile("notes.md", in: rig.slug)
        #expect(await eventually { !rig.hasRow("notes.md") })

        rig.ui.actions.saveText("late", base: "typed", of: rig.file("notes.md"))
        // The queue runs in turn: once this one is written, a write queued before it would have been too.
        rig.ui.actions.saveText("after", base: "Read.", of: rig.file(AutomationsPage.promptFile))
        var prompt: String?
        for _ in 0..<1000 where prompt != "after" {
            prompt = await rig.text(AutomationsPage.promptFile)
        }
        #expect(prompt == "after")
        #expect(await rig.text("notes.md") == nil)

        let notice = rig.app.noticeCenter.firstNotice {
            if case .automation(.filesDeleted) = $0 { true } else { false }
        }
        guard case .automation(.filesDeleted(let deletion)) = notice?.content else {
            Issue.record("No notice of the deletion")
            return
        }
        try await rig.automations.undoDelete(deletion)
        #expect(await rig.text("notes.md") == "typed")
    }

    @Test("A save over a file changed on disk since the editor took it writes nothing, and the bar names the change")
    func saveOverChangedFile() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        await rig.ui.actions.loadText(prompt, in: rig.slug)
        rig.state.note(edited: true, at: rig.file(prompt).key)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        await rig.ui.actions.loadText(prompt, in: rig.slug)
        #expect(rig.state.texts[rig.file(prompt).key] == Data("Read.".utf8))

        rig.ui.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })
        #expect(rig.conflict(prompt)?.kind == .changed("Theirs."))
        #expect(await rig.text(prompt) == "Theirs.")

        // While the bar stands, the editor's saves write nothing.
        rig.ui.actions.saveText("Mine again.", base: "Mine.", of: rig.file(prompt))
        #expect(rig.conflict(prompt)?.kind == .changed("Theirs."))
        #expect(await rig.text(prompt) == "Theirs.")
    }

    @Test("Keep mine writes the editor's text over the version the bar showed, and nothing over a newer one")
    func keepMine() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        rig.ui.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })

        try Data("Newer.".utf8).write(to: try rig.onDisk(prompt))
        rig.ui.actions.keepMine("Mine.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt)?.kind == .changed("Newer.") })
        #expect(await rig.text(prompt) == "Newer.")

        rig.ui.actions.keepMine("Mine.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) == nil })
        #expect(await rig.text(prompt) == "Mine.")
        #expect(rig.automations.entry(slug: rig.slug)?.isRunnable == false)
    }

    @Test("Take the disk version clicked while Keep mine reads the disk wins: nothing is written over it")
    func takeDuringKeepMine() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        rig.ui.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })

        rig.ui.actions.keepMine("Mine.", of: rig.file(prompt))
        // Keep mine's turn starts and waits for the disk.
        await Task.yield()
        rig.ui.actions.takeDiskVersion(of: rig.file(prompt))
        #expect(await eventually { !rig.state.holdsText(at: rig.file(prompt).key) })
        #expect(rig.conflict(prompt) == nil)
        #expect(rig.state.texts[rig.file(prompt).key] == Data("Theirs.".utf8))
        #expect(await rig.text(prompt) == "Theirs.")
    }

    @Test("Take the disk version shows the file on disk and writes nothing")
    func takeDiskVersion() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        rig.ui.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })

        rig.ui.actions.takeDiskVersion(of: rig.file(prompt))
        #expect(rig.conflict(prompt) == nil)
        #expect(rig.state.texts[rig.file(prompt).key] == Data("Theirs.".utf8))
        #expect(!rig.state.holdsText(at: rig.file(prompt).key))
        #expect(await rig.text(prompt) == "Theirs.")
    }

    @Test("A save of a file unchanged on disk writes it, and the automation stays allowed")
    func saveKeepsAllow() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let prompt = AutomationsPage.promptFile
        #expect(rig.automations.entry(slug: rig.slug)?.isRunnable == true)

        rig.ui.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { await rig.text(prompt) == "Mine." })
        #expect(rig.conflict(prompt) == nil)
        #expect(await eventually { rig.automations.entry(slug: rig.slug)?.isRunnable == true })
    }

    @Test("An open file deleted on disk under typed text stays open with the bar; Close lets it go unwritten")
    func deletedUnderTypedText() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        try await rig.write("notes.md", "on disk")
        rig.state.open(file: "notes.md", in: rig.slug)
        rig.state.note(edited: true, at: rig.file("notes.md").key)

        try FileManager.default.removeItem(at: try rig.onDisk("notes.md"))
        await rig.automations.refresh()
        await rig.ui.actions.reload()
        #expect(!rig.hasRow("notes.md"))
        #expect(rig.state.openFile == "notes.md")
        #expect(rig.conflict("notes.md")?.kind == .deleted)

        rig.ui.actions.closeConflicted(rig.file("notes.md"))
        #expect(rig.state.openFile == nil)
        #expect(rig.conflict("notes.md") == nil)
        #expect(await rig.text("notes.md") == nil)
    }

    @Test("An open file deleted on disk with nothing typed closes as before")
    func deletedWithoutTypedText() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        try await rig.write("notes.md", "on disk")
        rig.state.open(file: "notes.md", in: rig.slug)

        try FileManager.default.removeItem(at: try rig.onDisk("notes.md"))
        await rig.automations.refresh()
        await rig.ui.actions.reload()
        #expect(rig.state.openFile == nil)
        #expect(rig.conflict("notes.md") == nil)
    }

    @Test("Taking a folder from a project whose automations use it asks first; adding a project binds at once")
    func bindingAsks() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let model = rig.ui.model
        let store = rig.app.connections
        let drakkar = "/Users/dev/Projects/drakkar"
        let primrose = "/Users/dev/Projects/primrose"
        try await store.save(try Connection.secret(name: "API_KEY"), replacing: nil)
        try await store.addFolder("primrose", moving: "API_KEY")
        _ = try await rig.automations.create(
            Automation(id: UUID(), name: "Morning logs", projectPath: drakkar, tools: ["secret(primrose.API_KEY)"]),
            prompt: "Read."
        )

        let own = ConnectionBinding(projects: [drakkar])
        model.toggleBinding(project: drakkar, of: .folder("primrose"))
        #expect(await eventually { store.snapshot.bindings.folder("primrose") == own })
        #expect(model.connectionsPage.dialog == nil)

        // Another project beside it takes nothing from the automation.
        let shop = "/Users/dev/Projects/shop"
        model.toggleBinding(project: shop, of: .folder("primrose"))
        let withShop = ConnectionBinding(projects: [drakkar, shop])
        #expect(await eventually { store.snapshot.bindings.folder("primrose") == withShop })
        #expect(model.connectionsPage.dialog == nil)

        model.bind(.folder("primrose"), to: ConnectionBinding(projects: [primrose]))
        let question = ConnectionBindQuestion(
            target: .folder("primrose"),
            binding: ConnectionBinding(projects: [primrose]),
            names: ["primrose"],
            count: 1,
            users: [ConnectionBindQuestion.User(name: "Morning logs", project: "drakkar")]
        )
        #expect(model.connectionsPage.dialog == .bind(question))
        #expect(store.snapshot.bindings.folder("primrose") == withShop)

        // Bound to no one, only automations of no project take it.
        model.connectionsPage.dialog = nil
        model.bind(.folder("primrose"), to: .none)
        let unbind = ConnectionBindQuestion(
            target: .folder("primrose"),
            binding: .none,
            names: [],
            count: 1,
            users: [ConnectionBindQuestion.User(name: "Morning logs", project: "drakkar")]
        )
        #expect(model.connectionsPage.dialog == .bind(unbind))
        #expect(store.snapshot.bindings.folder("primrose") == withShop)
    }

    @Test("A move into a folder bound to another project asks while automations of its project use it, with Undo")
    func moveIntoBoundAsks() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let model = rig.ui.model
        let store = rig.app.connections
        let primrose = "/Users/dev/Projects/primrose"
        let shop = "/Users/dev/Projects/shop"
        try await store.save(try Connection.secret(name: "API_KEY"), replacing: nil)
        try await store.save(try Connection.secret(name: "FREE"), replacing: nil)
        try await store.addFolder("primrose")
        try await store.bind(folder: "primrose", to: ConnectionBinding(projects: [primrose]), notifying: false)
        try await store.addFolder("shop", moving: "API_KEY")
        try await store.bind(folder: "shop", to: ConnectionBinding(projects: [shop]), notifying: false)
        _ = try await rig.automations.create(
            Automation(id: UUID(), name: "Morning logs", projectPath: shop, tools: ["secret(shop.API_KEY)"]),
            prompt: "Read."
        )

        model.moveConnection("FREE", to: "primrose")
        #expect(await eventually { store.entry(named: "primrose.FREE") != nil })
        #expect(model.connectionsPage.dialog == nil)

        model.moveConnection("shop.API_KEY", to: "primrose")
        guard case .moveIntoBound(let question) = model.connectionsPage.dialog else {
            Issue.record("No question: \(String(describing: model.connectionsPage.dialog))")
            return
        }
        #expect(question.users == [ConnectionBindQuestion.User(name: "Morning logs", project: "shop")])
        #expect(store.entry(named: "shop.API_KEY") != nil)

        // Move: the secret goes in the same variable in the folder, so nothing else asks.
        model.connectionsPage.dialog = nil
        model.askOrMove(question.move, stopping: question.users.map(\.name))
        #expect(model.connectionsPage.dialog == nil)
        let isMove = { (content: NoticeContent) in
            if case .automation(.movedIntoBound) = content { true } else { false }
        }
        #expect(await eventually { rig.app.noticeCenter.firstNotice(where: isMove) != nil })
        let notice = rig.app.noticeCenter.firstNotice(where: isMove)
        guard case .automation(.movedIntoBound(let move)) = notice?.content else {
            Issue.record("No notice of the move")
            return
        }
        #expect(move.stopped == ["Morning logs"])
        try await store.move(.connection(move.connection), to: move.back)
        #expect(store.entry(named: "shop.API_KEY") != nil)
    }

    @Test("Stop all that fails says why in the panel's head")
    func stopAllFailureShows() async throws {
        let bench = try BenchProject(name: "automations-stop-all")
        defer { bench.remove() }
        let app = AppStore(
            services: bench.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        let model = SettingsModel(
            app: app,
            updates: AppUpdates(updater: NoUpdates(), currentVersion: "0.1.0", app: app),
            languages: LanguageServersStore(scanner: NoLanguageServers()),
            settingsPath: "settings.json"
        )
        await AutomationsPageActions.stopAll(of: model.app.automations, telling: model.automationsPage)
        #expect(model.automationsPage.problem == AutomationActionError.noSuchAutomation.description)
    }
}

@MainActor
@Suite("⌘S in the editor of a file of Settings › Automations", .hangGuard)
struct AutomationFileSaveKeyTests {
    @Test("⌘S saves the typed text at once, the editor keeping the keys; over a file changed on disk it writes nothing")
    func commandSSaves() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let prompt = AutomationsPage.promptFile
        let entry = try #require(rig.automations.entry(slug: rig.slug))
        rig.state.open(file: prompt, in: rig.slug)
        let host = NSHostingView(
            rootView: AutomationFileEditor(model: rig.ui.model, ui: rig.ui, entry: entry, path: prompt)
        )
        let window = Bench.window(with: host, size: NSSize(width: 620, height: 400))
        let editor = await eventuallyRead { () -> CodeTextView? in
            Bench.settle(window)
            return FlowCodeEditorRig.find(CodeTextView.self, in: host).flatMap { $0.string == "Read." ? $0 : nil }
        }
        let text = try #require(editor)
        window.makeFirstResponder(text)

        text.insertText("Mine. ", replacementRange: NSRange(location: 0, length: 0))
        #expect(window.performKeyEquivalent(with: try Self.commandS()))
        #expect(await eventually { await rig.text(prompt) == "Mine. Read." })
        #expect(window.firstResponder === text)

        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        text.insertText("More. ", replacementRange: NSRange(location: 0, length: 0))
        #expect(window.performKeyEquivalent(with: try Self.commandS()))
        #expect(await eventually { rig.conflict(prompt) != nil })
        #expect(rig.conflict(prompt)?.kind == .changed("Theirs."))
        let barShown = await eventually {
            Bench.settle(window)
            return FlowCodeEditorRig.find(ConflictBanner.self, in: host).map { !$0.isHidden } == true
        }
        #expect(barShown)
        #expect(await rig.text(prompt) == "Theirs.")
        #expect(text.string == "More. Mine. Read.")
    }

    private static func commandS() throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "s",
                charactersIgnoringModifiers: "s",
                isARepeat: false,
                keyCode: 1
            )
        )
    }
}

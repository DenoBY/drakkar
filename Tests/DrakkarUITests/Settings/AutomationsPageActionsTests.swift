import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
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

private struct NoReleases: ReleaseFeed {
    func latest() async throws(ReleaseFeedError) -> Release {
        Release(version: "0.1.0", page: URL(filePath: "/"))
    }
}

private struct NoLanguageServers: LanguageServerScanning {
    let userConfigPath = "/nowhere/lsp.json"
    func scan() async -> LanguageServerScan { LanguageServerScan(entries: [], found: [:], homeDirectory: "/") }
    func createUserConfigIfMissing() async throws {}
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
        services.automations = AutomationServices(
            folder: folder,
            host: HostAutomations(client: host.client),
            inbox: HostInbox(client: host.client),
            connections: ConnectionsConfig(folder: folder, keychain: NoKeychain()),
            background: AutomationBackgroundControl(
                agent: agent,
                ownsJob: false,
                processes: SystemProcessRunner(),
                program: "/usr/bin/false"
            ),
            launchAgent: agent,
            isFromApp: false,
            usesStandardFolder: false,
            client: MCPClient(),
            processes: SystemProcessRunner(),
            home: bench.base
        )
        app = AppStore(services: services, thisMac: .inProcess())
        ui = AutomationsPageUI(
            model: SettingsModel(
                app: app,
                updates: UpdateChecker(feed: NoReleases(), currentVersion: "0.1.0", app: app),
                languages: LanguageServersStore(scanner: NoLanguageServers()),
                settingsPath: "settings.json"
            )
        )
        slug = try await app.automations.create(Automation(id: UUID(), name: "Logs"), prompt: "Read.").slug
        await ui.reload()
        state.select(slug: slug)
    }

    func write(_ path: String, _ text: String = "") async throws {
        try await automations.apply([.write(path: path, data: Data(text.utf8))], in: slug)
        await ui.reload()
    }

    func text(_ path: String) async -> String? {
        (try? await automations.read(path, in: slug)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Types `name` in a naming opened by `start` and presses ↵.
    func give(_ name: String, start: () -> Void) throws {
        start()
        state.typeName(name)
        ui.applyNaming(try #require(state.naming?.id))
    }

    func hasRow(_ path: String) -> Bool {
        state.files[slug]?.contains { $0.path == path } == true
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
        rig.ui.renameSkill("one", to: "two", in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "two") })
        #expect(rig.state.openFile == "notes.md")

        rig.state.select(skill: "two", in: rig.slug)
        rig.ui.renameSkill("two", to: "three", in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "three") })
        #expect(rig.state.openFile == nil)

        rig.state.open(file: "notes.md", ofSkill: "three", in: rig.slug)
        rig.ui.renameSkill("three", to: "four", in: rig.slug)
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

        rig.ui.newSkill(in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "new-skill") })
        #expect(rig.state.expanded.isSuperset(of: [rig.slug, key("new-skill")]))
        #expect(rig.state.openFile == nil)
        #expect(rig.hasRow("skills/new-skill/\(AutomationSkillFile.fileName)"))

        rig.state.toggle(key("new-skill"))
        rig.ui.duplicateSkill("new-skill", in: rig.slug)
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

        rig.ui.saveText("typed", path: "notes.md", in: rig.slug)
        rig.ui.deleteFile("notes.md", in: rig.slug)
        #expect(await eventually { !rig.hasRow("notes.md") })

        rig.ui.saveText("late", path: "notes.md", in: rig.slug)
        // The queue runs in turn: once this one is written, a write queued before it would have been too.
        rig.ui.saveText("after", path: AutomationsPage.promptFile, in: rig.slug)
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

    @Test("Binding a folder that automations of other projects use asks first; one nobody else uses binds at once")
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
            Automation(id: UUID(), name: "Morning logs", projectPath: drakkar, secretFrom: "primrose.API_KEY"),
            prompt: "Read."
        )

        model.bindConnectionFolder("primrose", to: drakkar)
        #expect(await eventually { store.snapshot.project(ofFolder: "primrose") == drakkar })
        #expect(model.connectionsPage.dialog == nil)

        model.bindConnectionFolder("primrose", to: primrose)
        let question = ConnectionFolderBindQuestion(
            folder: "primrose",
            project: primrose,
            projectName: "primrose",
            count: 1,
            users: [ConnectionFolderBindQuestion.User(name: "Morning logs", project: "drakkar")]
        )
        #expect(model.connectionsPage.dialog == .bindFolder(question))
        #expect(store.snapshot.project(ofFolder: "primrose") == drakkar)

        model.connectionsPage.dialog = nil
        model.bindConnectionFolder("primrose", to: nil)
        #expect(await eventually { store.snapshot.project(ofFolder: "primrose") == nil })
        #expect(model.connectionsPage.dialog == nil)
    }

    @Test("A move into a folder bound to a project asks while automations of others use it, and tells it with Undo")
    func moveIntoBoundAsks() async throws {
        let rig = try await PageRig()
        defer { rig.bench.remove() }
        let model = rig.ui.model
        let store = rig.app.connections
        let primrose = "/Users/dev/Projects/primrose"
        try await store.save(try Connection.secret(name: "API_KEY"), replacing: nil)
        try await store.save(try Connection.secret(name: "FREE"), replacing: nil)
        try await store.addFolder("primrose")
        try await store.bind(folder: "primrose", to: primrose, notifying: false)
        _ = try await rig.automations.create(
            Automation(id: UUID(), name: "Morning logs", secretFrom: "API_KEY"),
            prompt: "Read."
        )

        model.moveConnection("FREE", to: "primrose")
        #expect(await eventually { store.entry(named: "primrose.FREE") != nil })
        #expect(model.connectionsPage.dialog == nil)

        model.moveConnection("API_KEY", to: "primrose")
        guard case .moveIntoBound(let question) = model.connectionsPage.dialog else {
            Issue.record("No question: \(String(describing: model.connectionsPage.dialog))")
            return
        }
        #expect(question.users == [ConnectionFolderBindQuestion.User(name: "Morning logs", project: "No project")])
        #expect(store.entry(named: "API_KEY") != nil)

        // Move: the secret's env name changes too, which asks next; its yes moves it.
        model.connectionsPage.dialog = nil
        model.askOrMove(question.move, stopping: question.users.map(\.name))
        guard case .moveSecret(let secret) = model.connectionsPage.dialog else {
            Issue.record("No question about the env name")
            return
        }
        model.performMove(secret)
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
        #expect(store.entry(named: "API_KEY") != nil)
    }

}

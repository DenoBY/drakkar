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

/// Settings › Automations on a real automation folder, with its files read.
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
                settingsPath: "settings.json",
                actions: .quiet()
            )
        )
        slug = try await app.automations.create(Automation(id: UUID(), name: "Logs"), prompt: "Read.").slug
        await ui.actions.reload()
        state.select(slug: slug)
    }

    func text(_ path: String) async -> String? {
        (try? await automations.read(path, in: slug)).flatMap { String(bytes: $0, encoding: .utf8) }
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
@Suite("What Settings asks before a folder or a move takes a connection from automations", .hangGuard)
struct AutomationConnectionQuestionTests {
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

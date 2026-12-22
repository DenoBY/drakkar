import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("A language server's start in the corner of the status bar", .hangGuard)
struct ServerStartActivityTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let servers = RestartingServers()
    /// A server no tab is on, whose events reach no tab.
    let key = LanguageServerKey(language: "python", root: "/other")
    /// The stores opened, which nothing else keeps while the test runs.
    let opened = Opened()

    final class Opened {
        var stores: [FilesStore] = []
    }

    struct Tab {
        let store: FilesStore
        let project: ProjectStore
        let document: EditorDocument
    }

    /// A project with a tab of `a.py` on a ready server, which names the python server `pyright`.
    private func open(quiet: Duration = .zero) async -> Tab {
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = servers
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers }, serverRestartPause: .zero)
        )
        store.languages.serverStartQuiet = quiet
        opened.stores.append(store)
        files.put(project.main.path.appending(path: "a.py"), "x = 1\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        return Tab(store: store, project: project, document: document)
    }

    private var activities: [Activity] { harness.store.activities.activities }

    /// Waits until the store handled every event sent before: they are handled in order.
    private func handled(_ document: EditorDocument) async {
        document.languageServer.diagnostics = []
        servers.publishDiagnostic(for: document.url)
        #expect(await eventually { !document.languageServer.diagnostics.isEmpty })
    }

    private func send(_ state: LanguageServerState, serial: Int = 1, key: LanguageServerKey? = nil) {
        servers.sink.yield(.state(key ?? self.key, serial: serial, state))
    }

    @Test("Indexing shows with the server's words and share, and goes once the server is ready")
    func indexingShowsAndGoes() async throws {
        let project = await open().project
        send(.starting)
        #expect(await eventually { activities.map(\.title) == ["pyright · Starting"] })
        let started = try #require(activities.first)
        #expect(started.progress == nil)
        #expect(started.starter == .automatic)
        #expect(started.afterQuit == .catchesUpOnLaunch)
        #expect(!started.asksBeforeQuit)
        #expect(started.cancel == nil)
        #expect(started.machine == .thisMac)
        #expect(started.place == project.project.name)

        send(.indexing(percent: 42, title: "Indexing workspace", message: "3/7 files"))
        #expect(await eventually { activities.first?.progress == .share(0.42) })
        let indexing = try #require(activities.first)
        #expect(indexing.id == started.id)
        #expect(indexing.summary == "pyright · Indexing workspace · 42%")
        #expect(indexing.detail == "3/7 files")

        send(.ready)
        #expect(await eventually { activities.isEmpty })
    }

    @Test("Indexing without words says Indexing, without a share")
    func indexingWithoutWords() async {
        _ = await open()
        send(.starting)
        send(.indexing(percent: nil, title: "", message: ""))
        #expect(await eventually { activities.first?.title == "pyright · Indexing" })
        #expect(activities.first?.progress == nil)
        #expect(activities.first?.detail == "")
    }

    @Test("A server that tells no progress shows from its start until it is ready, once its start ran past the quiet")
    func silentServerShowsLate() async {
        _ = await open(quiet: .milliseconds(50))
        send(.starting)
        send(.indexing(percent: nil, title: "", message: ""))
        #expect(await eventually { activities.map(\.title) == ["pyright · Indexing"] })
        send(.ready)
        #expect(await eventually { activities.isEmpty })
    }

    @Test("A quick start that tells no progress never begins an activity")
    func quickStartNeverShows() async {
        let document = await open(quiet: .seconds(600)).document
        send(.starting)
        send(.indexing(percent: nil, title: "", message: ""))
        send(.ready)
        await handled(document)
        #expect(activities.isEmpty)
    }

    @Test("Progress told during the quiet shows at once")
    func progressCutsTheQuietShort() async {
        _ = await open(quiet: .seconds(600))
        send(.starting)
        send(.indexing(percent: 5, title: "Indexing", message: ""))
        #expect(await eventually { activities.first?.summary == "pyright · Indexing · 5%" })
    }

    @Test("A crash mid-index ends it; the late crash of the server before leaves the next one's start alone")
    func crashEndsOnlyItsOwnStart() async {
        let document = await open().document
        send(.starting)
        send(.indexing(percent: 10, title: "Indexing", message: ""))
        #expect(await eventually { activities.count == 1 })
        servers.sink.yield(.failed(key, serial: 1, reason: "exited"))
        #expect(await eventually { activities.isEmpty })

        send(.starting, serial: 2)
        #expect(await eventually { activities.count == 1 })
        servers.sink.yield(.failed(key, serial: 1, reason: "exited"))
        servers.sink.yield(.stopped(key, serial: 1))
        send(.indexing(percent: 90, title: "Indexing", message: ""), serial: 1)
        await handled(document)
        #expect(activities.map(\.title) == ["pyright · Starting"])

        send(.ready, serial: 2)
        #expect(await eventually { activities.isEmpty })
    }

    @Test("A newer server's start takes the place of the one before: one activity for a server at a time")
    func newerStartReplaces() async {
        let document = await open().document
        send(.starting)
        send(.indexing(percent: 10, title: "Indexing", message: ""))
        send(.starting, serial: 2)
        send(.starting, serial: 1)
        await handled(document)
        #expect(activities.map(\.summary) == ["pyright · Starting"])
    }

    @Test("A server the pool stops, or finds not installed, ends its start")
    func stopEnds() async {
        _ = await open()
        send(.starting)
        #expect(await eventually { activities.count == 1 })
        servers.sink.yield(.stopped(key, serial: 1))
        #expect(await eventually { activities.isEmpty })

        send(.starting, serial: 2)
        #expect(await eventually { activities.count == 1 })
        send(.notInstalled(message: "missing"), serial: 2)
        #expect(await eventually { activities.isEmpty })
    }

    @Test("The servers of a copy that is gone end their starts; the others' stay")
    func goneCopyEnds() async {
        let store = await open().store
        let gone = URL(filePath: "/work/gone", directoryHint: .isDirectory)
        send(.starting, key: LanguageServerKey(language: "python", root: "/work/gone/api"))
        send(.starting, key: LanguageServerKey(language: "python", root: "/work/kept"))
        #expect(await eventually { activities.count == 2 })
        store.languages.stopLanguageServers(in: gone)
        #expect(activities.count == 1)
    }

    @Test("Revoke and the project's close end every start; no start begins after Revoke")
    func revokeAndCloseEnd() async {
        let tab = await open()
        let store = tab.store
        let project = tab.project
        send(.starting)
        #expect(await eventually { activities.count == 1 })
        await project.revokeLanguageServers()
        #expect(activities.isEmpty)
        store.languages.followServerStart(key, serial: 2, state: .starting)
        #expect(activities.isEmpty)

        project.allowLanguageServers()
        send(.starting, serial: 3)
        #expect(await eventually { activities.count == 1 })
        await store.languages.stopLanguageServers()
        #expect(activities.isEmpty)
    }

    @Test("Review's ⌘-link tells that its server is still starting or indexing, and nothing once it is ready")
    func reviewTellsTheWait() async throws {
        let tab = await open()
        let store = tab.store
        let project = tab.project
        let file = ReviewedFile(copy: project.main.path, path: "b.py", text: "y = 2\n")
        await store.languages.holdInReview(file)
        #expect(store.languages.reviewServerStatus == .ready("pyright"))
        #expect(store.languages.definitionsWait(in: file) == nil)
        let reviewKey = RestartingServers.key

        send(.starting, key: reviewKey)
        #expect(await eventually { store.languages.reviewServerStatus == .starting("pyright") })
        #expect(store.languages.definitionsWait(in: file)?.message == "pyright is still starting")
        #expect(!store.languages.canAskDefinitions(in: file))

        send(.indexing(percent: 30, title: "Indexing", message: ""), key: reviewKey)
        #expect(await eventually { store.languages.reviewServerStatus == .indexing("pyright") })
        #expect(store.languages.definitionsWait(in: file) == DefinitionsWait(server: "pyright", isIndexing: true))
        #expect(store.languages.definitionsWait(in: file)?.message == "pyright is still indexing")

        let other = ReviewedFile(copy: project.main.path, path: "c.py", text: "")
        #expect(store.languages.definitionsWait(in: other) == nil)

        send(.ready, key: reviewKey)
        #expect(await eventually { store.languages.reviewServerStatus == .ready("pyright") })
        #expect(store.languages.definitionsWait(in: file) == nil)
        #expect(store.languages.canAskDefinitions(in: file))
    }
}

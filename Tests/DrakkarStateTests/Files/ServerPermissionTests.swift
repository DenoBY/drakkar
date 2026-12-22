import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A python server pool that counts the servers it starts and stops them all on `stopAll`.
private final class CountingServers: LanguageServerProvider, Sendable {
    static let key = LanguageServerKey(language: "python", root: "/")
    let installed: Bool
    let sessions = Mutex<[FakeSession]>([])
    let stops = Mutex(0)

    init(installed: Bool = true) {
        self.installed = installed
    }

    let message = "pyright-langserver not installed — run: brew install pyright"

    var started: Int { sessions.withLock { $0.count } }

    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { "python" }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        installed
            ? .available(language: "python", executable: "/opt/homebrew/bin/pyright-langserver")
            : .notInstalled(language: "python", message: message)
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        sessions.withLock { sessions in
            if let last = sessions.last, last.alive.withLock({ $0 }) { return last }
            let session = FakeSession(key: Self.key, serial: sessions.count + 1)
            sessions.append(session)
            return session
        }
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    { nil }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {
        stops.withLock { $0 += 1 }
        for session in sessions.withLock({ $0 }) { await session.stop() }
    }

    func stopServers(in copy: String) async {}
}

/// A python server pool whose start waits for ``release()`` and then fails, as a start that
/// Revoke cancelled does in the real pool.
private final class StalledServers: LanguageServerProvider, Sendable {
    private let gate = Mutex<CheckedContinuation<Void, Never>?>(nil)
    let failed = Mutex(false)

    var isWaiting: Bool { gate.withLock { $0 != nil } }

    func release() {
        gate.withLock { gate in
            gate?.resume()
            gate = nil
        }
    }

    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { "python" }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        .available(language: "python", executable: "/opt/homebrew/bin/pyright-langserver")
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        await withCheckedContinuation { continuation in gate.withLock { $0 = continuation } }
        failed.withLock { $0 = true }
        throw LSPError.serverExited("initialize cancelled")
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    { nil }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {}
    func stopServers(in copy: String) async {}
}

@MainActor
@Suite("Permission for language servers", .hangGuard)
struct ServerPermissionTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    private let servers = CountingServers()

    /// A project with one Python file open in Files.
    private struct Opened {
        let project: ProjectStore
        let store: FilesStore
        let document: EditorDocument
    }

    private func open(servers: (any LanguageServerProvider)? = nil) async -> Opened {
        let project = await harness.open()
        let servers = servers ?? self.servers
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers })
        )
        files.put(project.main.path.appending(path: "a.py"), "x = 1\n")
        return Opened(project: project, store: store, document: store.open("a.py", in: project.main.path))
    }

    private func allowed(_ project: ProjectStore) -> Bool {
        harness.store.preferences.preferences(for: project.project.root).languageServersAllowed
    }

    @Test("A project not asked yet starts no server: the tab says off and Files asks")
    func asksFirst() async {
        let opened = await open()
        let project = opened.project
        let store = opened.store
        let document = opened.document
        #expect(await eventually { document.languageServer.status == .off("pyright") })
        #expect(servers.started == 0)
        #expect(project.languageServerTrust == .undecided)
        #expect(store.languages.asksToStartServers)
    }

    @Test("Start runs the server of every waiting tab, a workspace's too, and is kept for the project")
    func startCoversCopies() async {
        let opened = await open()
        let project = opened.project
        let store = opened.store
        let document = opened.document
        let copy = URL(filePath: "/home/.drakkar/worktrees/\(UUID().uuidString)/ws-1/", directoryHint: .isDirectory)
        project.workspaces.append(WorkspaceModel(path: copy, isMain: false, branch: "ws-1", folderName: "ws-1"))
        files.put(copy.appending(path: "b.py"), "y = 2\n")
        let other = store.open("b.py", in: copy)
        #expect(await eventually { document.languageServer.status.isOff && other.languageServer.status.isOff })

        project.allowLanguageServers()
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        #expect(await eventually { other.languageServer.status == .ready("pyright") })
        #expect(!store.languages.asksToStartServers)
        #expect(allowed(project))
    }

    @Test("A project allowed before starts its servers without asking")
    func allowedBefore() async {
        let entry = ProjectPreferences(root: harness.root, languageServersAllowed: true)
        harness.preferences.entries.withLock { $0 = [entry] }
        let opened = await open()
        let store = opened.store
        let document = opened.document
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        #expect(!store.languages.asksToStartServers)
    }

    @Test("Not now asks no more and keeps the servers off, unsaved; a click on off starts them")
    func notNowThenClick() async {
        let opened = await open()
        let project = opened.project
        let store = opened.store
        let document = opened.document
        #expect(await eventually { document.languageServer.status.isOff })
        project.postponeLanguageServers()
        #expect(project.languageServerTrust == .postponed)
        #expect(!store.languages.asksToStartServers)
        #expect(document.languageServer.status == .off("pyright"))
        #expect(!allowed(project))

        await store.languages.startServer(of: document)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        #expect(project.languageServerTrust == .allowed)
        #expect(allowed(project))
    }

    @Test("Revoke stops the servers; the tabs say off and Files asks again")
    func revoke() async throws {
        let opened = await open()
        let project = opened.project
        let store = opened.store
        let document = opened.document
        project.allowLanguageServers()
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        let session = try #require(servers.sessions.withLock { $0.last })

        await project.revokeLanguageServers()
        #expect(document.languageServer.status == .off("pyright"))
        #expect(document.languageServer.current == nil)
        #expect(servers.stops.withLock { $0 } == 1)
        #expect(!session.alive.withLock { $0 })
        #expect(store.languages.asksToStartServers)
        #expect(!allowed(project))
    }

    @Test("Revoke while a server starts wins over the error the cancelled start ends in")
    func revokeDuringStart() async {
        let stalled = StalledServers()
        let opened = await open(servers: stalled)
        let project = opened.project
        let store = opened.store
        let document = opened.document
        #expect(await eventually { document.languageServer.status.isOff })
        project.allowLanguageServers()
        #expect(await eventually { stalled.isWaiting })
        #expect(document.languageServer.status == .starting("pyright"))

        await project.revokeLanguageServers()
        stalled.release()
        #expect(await eventually { stalled.failed.withLock { $0 } })
        // The store's catch runs on the main actor after the throw.
        for _ in 0..<10 { await Task.yield() }
        #expect(document.languageServer.status == .off("pyright"))
        #expect(store.languages.asksToStartServers)
        #expect(document.languageServer.current == nil)
    }

    @Test("A server that is not installed asks nothing")
    func missingServerAsksNothing() async {
        let missing = CountingServers(installed: false)
        let opened = await open(servers: missing)
        let store = opened.store
        let document = opened.document
        #expect(
            await eventually { document.languageServer.status == .notInstalled("pyright", message: missing.message) }
        )
        #expect(!store.languages.asksToStartServers)
    }
}

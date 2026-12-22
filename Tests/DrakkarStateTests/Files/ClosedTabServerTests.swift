import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A python server pool that starts a new session on every request and can run a step of the test
/// while it answers, as the user would close a tab while a server starts.
private final class SteppedServers: LanguageServerProvider, Sendable {
    let sessions = Mutex<[SteppedSession]>([])
    let duringAvailability = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)
    let duringCapabilities = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)

    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { "python" }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        if let step = duringAvailability.withLock({ $0.take() }) { await step() }
        return .available(language: "python", executable: "/opt/homebrew/bin/pyright-langserver")
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        let during = duringCapabilities.withLock { $0.take() }
        return sessions.withLock { sessions in
            let session = SteppedSession(serial: sessions.count + 1, during: during)
            sessions.append(session)
            return session
        }
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    { nil }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {}
    func stopServers(in copy: String) async {}
}

private final class SteppedSession: LanguageServerSession, Sendable {
    let key = LanguageServerKey(language: "python", root: "/")
    let serial: Int
    let opened = Mutex<[String]>([])
    private let during: Mutex<(@MainActor @Sendable () async -> Void)?>

    init(serial: Int, during: (@MainActor @Sendable () async -> Void)?) {
        self.serial = serial
        self.during = Mutex(during)
    }

    func capabilities() async -> ServerCapabilities {
        if let step = during.withLock({ $0.take() }) { await step() }
        return ServerCapabilities()
    }

    func findsProjectReferences() async -> Bool { true }
    func state() async -> LanguageServerState { .ready }
    func isAlive() async -> Bool { true }
    func synchronize(path: String, text: String) async throws { opened.withLock { $0.append(path) } }
    func save(path: String) async throws {}
    func close(path: String) async throws {}
    func completion(path: String, at position: BufferPosition, trigger: CompletionTriggerKind, character: String?)
        async throws -> CompletionList
    { CompletionList(items: [], isIncomplete: false) }
    func resolve(_ item: CompletionItem) async throws -> CompletionItem { item }
    func definition(path: String, at position: BufferPosition) async throws -> [LSPLocation] { [] }
    func signatureHelp(
        path: String,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?,
        isRetrigger: Bool
    ) async throws -> SignatureHint? { nil }
    func semanticTokens(path: String) async throws -> SemanticTokensResult? { nil }
    func memberDeclarations(path: String) async throws -> MemberDeclarationsResult? { nil }
    func references(path: String, at position: BufferPosition) async throws -> [LSPLocation] { [] }
    func implementations(path: String, at position: BufferPosition) async throws -> [LSPLocation]? { nil }
    func workspaceSymbols(matching query: String) async throws -> [WorkspaceSymbol]? { nil }
    func willRenameFiles(_ renames: [FileRename]) async throws -> WorkspaceEdit { WorkspaceEdit() }
    func didRenameFiles(_ renames: [FileRename]) async throws {}
    func stop() async {}
}

@MainActor
@Suite("Language servers of closed tabs", .hangGuard)
struct ClosedTabServerTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    private let servers = SteppedServers()

    private func openReady() async throws -> (FilesStore, EditorDocument) {
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = servers
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers })
        )
        files.put(project.main.path.appending(path: "a.py"), "x = 1\n")
        let document = store.open("a.py", in: project.main.path)
        try #require(await eventually { document.languageServer.status == .ready("pyright") })
        return (store, document)
    }

    @Test("A tab closed while its server is looked up starts no server")
    func closedDuringLookup() async throws {
        let (store, document) = try await openReady()
        servers.duringAvailability.withLock { $0 = { store.closeTab(document) } }
        await store.languages.openLanguageServer(for: document)
        #expect(!store.tabs.contains { $0 === document })
        #expect(servers.sessions.withLock { $0.count } == 1)
    }

    @Test("A tab closed while its server starts is not opened on it")
    func closedDuringStart() async throws {
        let (store, document) = try await openReady()
        servers.duringCapabilities.withLock { $0 = { store.closeTab(document) } }
        await store.languages.openLanguageServer(for: document)
        let started = try #require(servers.sessions.withLock { $0.last })
        #expect(servers.sessions.withLock { $0.count } == 2)
        #expect(started.opened.withLock { $0 }.isEmpty)
    }

    @Test("A tab renamed while its server starts gets a server under its new name")
    func renamedDuringStart() async throws {
        let (store, document) = try await openReady()
        servers.duringCapabilities.withLock { $0 = { await store.rename("a.py", to: "b.py") } }
        await store.languages.openLanguageServer(for: document)
        #expect(document.path == "b.py")
        #expect(document.languageServer.status == .ready("pyright"))
        let started = try #require(servers.sessions.withLock { $0.last })
        #expect(servers.sessions.withLock { $0.count } == 3)
        #expect(started.opened.withLock { $0 }.allSatisfy { $0.hasSuffix("/b.py") })
        #expect(started.opened.withLock { $0 }.count == 1)
    }
}

import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A server that answers completions until the test stops it.
final class FakeSession: LanguageServerSession, Sendable {
    let key: LanguageServerKey
    let alive = Mutex(true)
    let opened = Mutex<[String]>([])

    init(key: LanguageServerKey) {
        self.key = key
    }

    func capabilities() async -> ServerCapabilities {
        var capabilities = ServerCapabilities()
        capabilities.hasCompletion = true
        capabilities.hasDefinition = true
        return capabilities
    }
    func state() async -> LanguageServerState { .ready }
    func isAlive() async -> Bool { alive.withLock { $0 } }
    func synchronize(path: String, text: String) async throws {
        guard alive.withLock({ $0 }) else { throw LSPError.notRunning }
        opened.withLock { $0.append(path) }
    }
    func save(path: String) async throws {}
    func close(path: String) async throws {}
    func completion(path: String, at position: BufferPosition, trigger: CompletionTriggerKind, character: String?)
        async throws -> CompletionList
    {
        guard alive.withLock({ $0 }) else { throw LSPError.notRunning }
        return CompletionList(items: [], isIncomplete: false)
    }
    func resolve(_ item: CompletionItem) async throws -> CompletionItem { item }
    func definition(path: String, at position: BufferPosition) async throws -> [LSPLocation] { [] }
    func signatureHelp(
        path: String,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?,
        isRetrigger: Bool
    ) async throws -> SignatureHint? { nil }
    func stop() async { alive.withLock { $0 = false } }
}

/// A pool of one python server that hands out a new session after the last one stopped.
final class RestartingServers: LanguageServerProvider, Sendable {
    static let key = LanguageServerKey(language: "python", root: "/")
    let events: AsyncStream<LanguageServerEvent>
    let sink: AsyncStream<LanguageServerEvent>.Continuation
    let sessions = Mutex<[FakeSession]>([])
    let used = Mutex(0)

    init() {
        (events, sink) = AsyncStream.makeStream(of: LanguageServerEvent.self)
    }

    var current: FakeSession? { sessions.withLock { $0.last } }

    func language(forFile path: String, firstLine: String) async -> String? { "python" }
    func availability(forFile path: String, firstLine: String) async -> LanguageServerAvailability {
        .available(language: "python", executable: "/opt/homebrew/bin/pyright-langserver")
    }
    func session(forFile path: String, firstLine: String) async throws -> any LanguageServerSession {
        sessions.withLock { sessions in
            if let last = sessions.last, last.alive.withLock({ $0 }) { return last }
            let session = FakeSession(key: Self.key)
            sessions.append(session)
            return session
        }
    }
    func runningSession(forFile path: String, firstLine: String) async -> (any LanguageServerSession)? { current }
    func markUsed(_ key: LanguageServerKey) async { used.withLock { $0 += 1 } }
    func stopAll() async {}

    /// Stops the running server the way the pool does when it starts a fifth one.
    func evict() async {
        await current?.stop()
        sink.yield(.stopped(Self.key))
    }

    /// Kills the running server the way a crash does.
    func crash() async {
        await current?.stop()
        sink.yield(.state(Self.key, .failed(reason: "exited")))
    }

    /// Kills the running server, which reports the exit twice with different reasons, as its
    /// readiness watch and its connection can.
    func crashTwice() async {
        await current?.stop()
        sink.yield(.state(Self.key, .failed(reason: "exited")))
        sink.yield(.state(Self.key, .failed(reason: "language server exited\nTraceback")))
    }
}

@MainActor
@Suite("Stopped language servers")
struct StoppedServerTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let servers = RestartingServers()

    private func openReady(restartPause: Duration = .milliseconds(10)) async -> (FilesStore, EditorDocument) {
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = servers
        let store = FilesStore(
            project: project,
            services: FilesServices(
                files: files,
                languageServers: { _ in servers },
                serverRestartPause: restartPause
            )
        )
        files.put(project.main.path.appending(path: "a.py"), "x = 1\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageStatus == .ready("pyright") })
        return (store, document)
    }

    @Test("A server the pool stopped says so; the next request opens the file on a new one")
    func evictedServerComesBack() async {
        let (store, document) = await openReady()
        await servers.evict()
        #expect(await eventually { document.languageStatus == .stoppedByPool("pyright") })
        let list = await store.completions(
            for: document,
            at: BufferPosition(line: 0, column: 0),
            trigger: .invoked,
            character: nil
        )
        #expect(list != nil)
        #expect(servers.sessions.withLock { $0.count } == 2)
        #expect(servers.current?.opened.withLock { $0 }.isEmpty == false)
        #expect(document.languageStatus == .ready("pyright"))
    }

    @Test("A reload from disk does not bring back a stopped server; typing does")
    func reloadLeavesStoppedServer() async {
        let (store, document) = await openReady()
        await servers.evict()
        #expect(await eventually { document.languageStatus == .stoppedByPool("pyright") })
        files.put(document.url, "x = 2\n")
        await store.checkDisk(document)
        #expect(document.buffer == "x = 2\n")
        // The editor hands the reloaded text back, as its text view reports every change.
        store.edited(document, text: "x = 2\n")
        try? await Task.sleep(for: FilesStore.syncDelay * 3)
        #expect(servers.sessions.withLock { $0.count } == 1)
        store.edited(document, text: "x = 3\n")
        #expect(await eventually { servers.sessions.withLock { $0.count } == 2 })
    }

    @Test("A click on a server the pool stopped starts it")
    func clickStartsStoppedServer() async {
        let (store, document) = await openReady()
        await servers.evict()
        #expect(await eventually { document.languageStatus == .stoppedByPool("pyright") })
        await store.startServer(of: document)
        #expect(servers.sessions.withLock { $0.count } == 2)
        #expect(document.languageStatus == .ready("pyright"))
    }

    @Test("Requests count as use of the server")
    func requestsMarkUse() async {
        let (store, document) = await openReady()
        let before = servers.used.withLock { $0 }
        _ = await store.completions(
            for: document,
            at: BufferPosition(line: 0, column: 0),
            trigger: .invoked,
            character: nil
        )
        #expect(servers.used.withLock { $0 } > before)
    }

    @Test("A crashed server starts again by itself after a pause")
    func crashedServerRestarts() async {
        let (store, document) = await openReady()
        await servers.crash()
        #expect(await eventually { servers.sessions.withLock { $0.count } == 2 })
        #expect(await eventually { document.languageStatus == .ready("pyright") })
        withExtendedLifetime(store) {}
    }

    @Test("The fifth crash in a row ends the restarts; a click starts the server and forgets the crashes")
    func repeatedCrashesGiveUp() async {
        let (store, document) = await openReady()
        for crash in 1...ServerCrashes.limit {
            #expect(await eventually { servers.sessions.withLock { $0.count } == crash })
            #expect(await eventually { document.languageStatus == .ready("pyright") })
            await servers.crash()
        }
        let crashed = LanguageStatus.crashedRepeatedly("pyright", reason: "exited")
        #expect(await eventually { document.languageStatus == crashed })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(servers.sessions.withLock { $0.count } == ServerCrashes.limit)
        #expect(document.languageStatus == crashed)
        // Typing and showing the tab leave it alone; only the click on the status starts it.
        store.edited(document, text: "x = 2\n")
        store.activate(document)
        try? await Task.sleep(for: FilesStore.syncDelay * 3)
        #expect(servers.sessions.withLock { $0.count } == ServerCrashes.limit)

        await store.startServer(of: document)
        #expect(servers.sessions.withLock { $0.count } == ServerCrashes.limit + 1)
        #expect(document.languageStatus == .ready("pyright"))
        await servers.crash()
        #expect(await eventually { servers.sessions.withLock { $0.count } == ServerCrashes.limit + 2 })
        #expect(await eventually { document.languageStatus == .ready("pyright") })
    }

    @Test("Typing, showing a tab or Go to definition do not cut the pause after a crash short")
    func requestsWaitForThePause() async throws {
        let (store, first) = await openReady(restartPause: .seconds(1))
        let project = try #require(store.project)
        files.put(project.main.path.appending(path: "b.py"), "y = 1\n")
        let second = store.open("b.py", in: project.main.path)
        #expect(await eventually { second.languageStatus == .ready("pyright") })
        await servers.crash()
        #expect(await eventually { second.languageStatus == .starting("pyright") })
        store.edited(second, text: "y = 2\n")
        store.activate(first)
        await store.goToDefinition(in: first, at: BufferPosition(line: 0, column: 0), quietly: true)
        try await Task.sleep(for: FilesStore.syncDelay * 3)
        #expect(servers.sessions.withLock { $0.count } == 1)
        #expect(await eventually { servers.sessions.withLock { $0.count } == 2 })
        #expect(await eventually { first.languageStatus == .ready("pyright") })
        #expect(await eventually { second.languageStatus == .ready("pyright") })
        #expect(servers.sessions.withLock { $0.count } == 2)
    }

    @Test("A server that reports its exit twice counts one crash")
    func oneCrashPerProcess() async {
        let (store, document) = await openReady()
        // Twice the reports of three crashes would pass the limit of five; three crashes do not.
        for crash in 1...3 {
            #expect(await eventually { servers.sessions.withLock { $0.count } == crash })
            #expect(await eventually { document.languageStatus == .ready("pyright") })
            await servers.crashTwice()
        }
        #expect(await eventually { servers.sessions.withLock { $0.count } == 4 })
        #expect(await eventually { document.languageStatus == .ready("pyright") })
        withExtendedLifetime(store) {}
    }

    @Test("No restart once the project's servers stop")
    func noRestartAfterStop() async {
        let (store, document) = await openReady(restartPause: .milliseconds(300))
        await servers.crash()
        #expect(await eventually { document.languageStatus == .starting("pyright") })
        await store.stopLanguageServers()
        try? await Task.sleep(for: .milliseconds(600))
        #expect(servers.sessions.withLock { $0.count } == 1)
    }
}

@MainActor
@Suite("Language server crashes")
struct ServerCrashesTests {
    static let key = LanguageServerKey(language: "python", root: "/")

    @Test("The pause doubles with each crash, and the fifth within three minutes gives up")
    func doublesThenGivesUp() {
        var crashes = ServerCrashes()
        let start = ContinuousClock.now
        let pauses = (0..<5).map { crashes.record(Self.key, at: start + .seconds($0), firstPause: .seconds(1)) }
        #expect(pauses == [.seconds(1), .seconds(2), .seconds(4), .seconds(8), nil])
    }

    @Test("Crashes older than three minutes no longer count")
    func windowSlides() {
        var crashes = ServerCrashes()
        let start = ContinuousClock.now
        for minute in 0..<4 {
            _ = crashes.record(Self.key, at: start + .seconds(minute * 60), firstPause: .seconds(1))
        }
        // The first crash is over three minutes old by now: four count, not five.
        #expect(crashes.record(Self.key, at: start + .seconds(181), firstPause: .seconds(1)) == .seconds(8))
        #expect(crashes.record(Self.key, at: start + .seconds(182), firstPause: .seconds(1)) == nil)
    }

    @Test("A reset forgets the crashes; other servers count on their own")
    func resetAndKeys() {
        var crashes = ServerCrashes()
        let now = ContinuousClock.now
        let other = LanguageServerKey(language: "php", root: "/")
        for _ in 0..<4 { _ = crashes.record(Self.key, at: now, firstPause: .seconds(1)) }
        #expect(crashes.record(other, at: now, firstPause: .seconds(1)) == .seconds(1))
        crashes.reset(Self.key)
        #expect(crashes.record(Self.key, at: now, firstPause: .seconds(1)) == .seconds(1))
    }
}

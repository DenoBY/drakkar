import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A server that answers completions until the test stops it.
final class FakeSession: LanguageServerSession, Sendable {
    let key: LanguageServerKey
    let serial: Int
    let alive = Mutex(true)
    let opened = Mutex<[String]>([])
    /// Whether the server colours documents: the last word of the first line as a declared function.
    let coloursDocuments: Bool
    /// The text last synchronized, by path.
    let texts = Mutex<[String: String]>([:])
    /// Requests for semantic tokens.
    let colourRequests = Mutex(0)
    /// Requests for semantic tokens answered.
    let colourAnswers = Mutex(0)
    /// While true, colour requests wait for ``releaseColours()``, each with the text it was asked for.
    let holdsColours = Mutex(false)
    let heldColours = Mutex<[CheckedContinuation<Void, Never>]>([])
    /// The declarations the server lists for every document; with any, it finds references.
    let declarations = Mutex<[MemberDeclaration]>([])
    /// Names of the declarations something in the project uses.
    let used = Mutex<Set<String>>([])
    /// The names references were asked for, in order.
    let referenceRequests = Mutex<[String]>([])
    /// While true, reference requests wait for ``releaseReferences()`` before they answer.
    let holdsReferences = Mutex(false)
    let heldReferences = Mutex<[CheckedContinuation<Void, Never>]>([])
    /// What `textDocument/implementation` answers; `nil` for a server without it.
    let implementationAnswer = Mutex<[LSPLocation]?>(nil)
    /// What `workspace/symbol` answers; `nil` for a server without it.
    let symbolAnswer = Mutex<[WorkspaceSymbol]?>(nil)
    /// What the server wants to be asked about before a rename.
    let willRenameFilters = Mutex<[FileOperationFilter]>([])
    /// What the server wants to be told about after a rename.
    let didRenameFilters = Mutex<[FileOperationFilter]>([])
    /// What `workspace/willRenameFiles` answers.
    let willRenameAnswer = Mutex(WorkspaceEdit())
    /// The renames the server was asked about, in order.
    let willRenames = Mutex<[[FileRename]]>([])
    /// The renames the server was told about, in order.
    let didRenames = Mutex<[[FileRename]]>([])
    /// While true, `workspace/willRenameFiles` waits for ``willRenamePause`` or its task's cancel.
    let holdsWillRename = Mutex(false)
    let willRenamePause = HeldPauses()
    /// Questions about a rename whose task was cancelled, as `$/cancelRequest` goes out.
    let cancelledWillRenames = Mutex(0)
    /// Where the server says it is in its life.
    let stateAnswer = Mutex(LanguageServerState.ready)
    /// How many times it was asked where it is in its life.
    let stateRequests = Mutex(0)
    /// The paths closed on the server, in order.
    let closed = Mutex<[String]>([])
    /// What `textDocument/definition` answers.
    let definitionAnswer = Mutex<[LSPLocation]>([])
    /// The paths definitions were asked in, in order.
    let definitionRequests = Mutex<[String]>([])

    /// Whether its machine said the project has what the server needs to find references.
    let findsReferences: Bool

    init(key: LanguageServerKey, serial: Int, coloursDocuments: Bool = false, findsReferences: Bool = true) {
        self.key = key
        self.serial = serial
        self.coloursDocuments = coloursDocuments
        self.findsReferences = findsReferences
    }

    func findsProjectReferences() async -> Bool { findsReferences }

    func capabilities() async -> ServerCapabilities {
        var capabilities = ServerCapabilities()
        capabilities.hasCompletion = true
        capabilities.hasDefinition = true
        if !declarations.withLock({ $0.isEmpty }) {
            capabilities.hasReferences = true
            capabilities.hasDocumentSymbol = true
        }
        if coloursDocuments {
            capabilities.semanticTokensLegend = SemanticTokensLegend(
                tokenTypes: ["function"],
                tokenModifiers: ["declaration"]
            )
        }
        capabilities.willRenameFilters = willRenameFilters.withLock { $0 }
        capabilities.didRenameFilters = didRenameFilters.withLock { $0 }
        return capabilities
    }
    func state() async -> LanguageServerState {
        stateRequests.withLock { $0 += 1 }
        return stateAnswer.withLock { $0 }
    }
    func isAlive() async -> Bool { alive.withLock { $0 } }
    func synchronize(path: String, text: String) async throws {
        guard alive.withLock({ $0 }) else { throw LSPError.notRunning }
        opened.withLock { $0.append(path) }
        texts.withLock { $0[path] = text }
    }
    func save(path: String) async throws {}
    func close(path: String) async throws { closed.withLock { $0.append(path) } }
    func completion(path: String, at position: BufferPosition, trigger: CompletionTriggerKind, character: String?)
        async throws -> CompletionList
    {
        guard alive.withLock({ $0 }) else { throw LSPError.notRunning }
        return CompletionList(items: [], isIncomplete: false)
    }
    func resolve(_ item: CompletionItem) async throws -> CompletionItem { item }
    func definition(path: String, at position: BufferPosition) async throws -> [LSPLocation] {
        guard alive.withLock({ $0 }) else { throw LSPError.notRunning }
        definitionRequests.withLock { $0.append(path) }
        return definitionAnswer.withLock { $0 }
    }
    func signatureHelp(
        path: String,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?,
        isRetrigger: Bool
    ) async throws -> SignatureHint? { nil }
    func semanticTokens(path: String) async throws -> SemanticTokensResult? {
        colourRequests.withLock { $0 += 1 }
        defer { colourAnswers.withLock { $0 += 1 } }
        guard coloursDocuments, let text = texts.withLock({ $0[path] }) else { return nil }
        if holdsColours.withLock({ $0 }) {
            await withCheckedContinuation { continuation in heldColours.withLock { $0.append(continuation) } }
        }
        let line = Array(text.prefix { $0 != "\n" }.utf16)
        let isLetter = { (unit: UInt16) in (65...90).contains(unit) || (97...122).contains(unit) }
        var end = line.count
        while end > 0, !isLetter(line[end - 1]) { end -= 1 }
        var start = end
        while start > 0, isLetter(line[start - 1]) { start -= 1 }
        return SemanticTokensResult(tokens: [SyntaxToken(range: start..<end, role: .function)], text: text)
    }
    func memberDeclarations(path: String) async throws -> MemberDeclarationsResult? {
        guard let text = texts.withLock({ $0[path] }) else { return nil }
        return MemberDeclarationsResult(declarations: declarations.withLock { $0 }, text: text)
    }
    func references(path: String, at position: BufferPosition) async throws -> [LSPLocation] {
        guard let name = declarations.withLock({ $0.first { $0.start == position }?.name }) else { return [] }
        referenceRequests.withLock { $0.append(name) }
        await withCheckedContinuation { continuation in
            // Checked under the lock ``releaseReferences()`` takes, so no request waits after it.
            let waits = heldReferences.withLock { held in
                guard holdsReferences.withLock({ $0 }) else { return false }
                held.append(continuation)
                return true
            }
            if !waits { continuation.resume() }
        }
        guard used.withLock({ $0.contains(name) }) else { return [] }
        let place = LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 0, character: 1))
        return [LSPLocation(uri: DocumentURI(path: "/other.py"), range: place)]
    }
    func implementations(path: String, at position: BufferPosition) async throws -> [LSPLocation]? {
        implementationAnswer.withLock { $0 }
    }
    func workspaceSymbols(matching query: String) async throws -> [WorkspaceSymbol]? {
        symbolAnswer.withLock { $0 }
    }
    func willRenameFiles(_ renames: [FileRename]) async throws -> WorkspaceEdit {
        guard alive.withLock({ $0 }) else { throw LSPError.notRunning }
        willRenames.withLock { $0.append(renames) }
        if holdsWillRename.withLock({ $0 }) { await willRenamePause.wait(.zero) }
        if Task.isCancelled {
            cancelledWillRenames.withLock { $0 += 1 }
            throw CancellationError()
        }
        return willRenameAnswer.withLock { $0 }
    }
    func didRenameFiles(_ renames: [FileRename]) async throws {
        guard alive.withLock({ $0 }) else { throw LSPError.notRunning }
        didRenames.withLock { $0.append(renames) }
    }
    func stop() async { alive.withLock { $0 = false } }

    /// Lets the held reference requests answer, and the next ones answer at once.
    func releaseReferences() {
        let held = heldReferences.withLock { held in
            holdsReferences.withLock { $0 = false }
            defer { held = [] }
            return held
        }
        for continuation in held { continuation.resume() }
    }

    /// Lets the held colour requests answer.
    func releaseColours() {
        let held = heldColours.withLock { held in
            defer { held = [] }
            return held
        }
        for continuation in held { continuation.resume() }
    }
}

/// How a start of ``RestartingServers`` fails.
enum StartFailure {
    /// The failure reaches the store before the start throws.
    case reportedFirst
    /// The start throws first, and its failure waits for ``RestartingServers/reportFailedStart()``.
    case reportedLater
}

/// Pauses before restarts that wait until the test lets each go.
final class HeldPauses: Sendable {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var requested: [Duration] = []
        var waiting: [Waiter] = []
        var cancelled: Set<UUID> = []
    }

    private let state = Mutex(State())

    /// The pauses asked for, in order.
    var requested: [Duration] { state.withLock { $0.requested } }

    /// True while a pause waits for ``release()``.
    var isWaiting: Bool { state.withLock { !$0.waiting.isEmpty } }

    /// Returns once the test lets this pause go, or its restart is cancelled.
    func wait(_ pause: Duration) async {
        let id = UUID()
        state.withLock { $0.requested.append(pause) }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let goes = state.withLock { state in
                    if state.cancelled.remove(id) != nil { return true }
                    state.waiting.append(Waiter(id: id, continuation: continuation))
                    return false
                }
                if goes { continuation.resume() }
            }
        } onCancel: {
            let waiter = state.withLock { state -> Waiter? in
                guard let index = state.waiting.firstIndex(where: { $0.id == id }) else {
                    state.cancelled.insert(id)
                    return nil
                }
                return state.waiting.remove(at: index)
            }
            waiter?.continuation.resume()
        }
    }

    /// Lets the oldest waiting pause go.
    func release() {
        let waiter = state.withLock { $0.waiting.isEmpty ? nil : $0.waiting.removeFirst() }
        waiter?.continuation.resume()
    }
}

/// A pool of one python server that hands out a new session after the last one stopped.
final class RestartingServers: LanguageServerProvider, Sendable {
    static let key = LanguageServerKey(language: "python", root: "/")
    let key: LanguageServerKey
    let events: AsyncStream<LanguageServerEvent>
    let sink: AsyncStream<LanguageServerEvent>.Continuation
    let sessions = Mutex<[FakeSession]>([])
    /// Whether the servers it starts colour documents.
    let coloursDocuments = Mutex(false)
    /// Whether the machine of the servers it starts says their project has what they need to find references.
    let findsReferences = Mutex(true)
    /// What the servers it starts list as declarations, and the names of those the project uses.
    let declarations = Mutex<[MemberDeclaration]>([])
    let usedNames = Mutex<Set<String>>([])
    let used = Mutex(0)
    /// Calls of `session`, the failed ones included.
    let starts = Mutex(0)
    /// A step of the test run while the next start is in flight, before it picks its session.
    let duringStart = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)
    /// How the next start fails, if it does: as a server that exits during `initialize`.
    let failsNextStart = Mutex<StartFailure?>(nil)
    /// A step of the test run after a failed start reported its failure, before it throws.
    let afterReport = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)
    /// The serial of a failed start whose report waits for ``reportFailedStart()``.
    let unreportedStart = Mutex<Int?>(nil)

    init(key: LanguageServerKey = RestartingServers.key) {
        self.key = key
        (events, sink) = AsyncStream.makeStream(of: LanguageServerEvent.self)
    }

    var current: FakeSession? { sessions.withLock { $0.last } }

    func language(forFile path: String, firstLine: String) async -> String? { "python" }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        .available(language: "python", executable: "/opt/homebrew/bin/pyright-langserver")
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        let serial = starts.withLock { starts in
            starts += 1
            return starts
        }
        if let step = duringStart.withLock({ $0.take() }) { await step() }
        switch failsNextStart.withLock({ $0.take() }) {
        case .reportedFirst:
            sink.yield(.failed(key, serial: serial, reason: "exited"))
            if let step = afterReport.withLock({ $0.take() }) { await step() }
            throw LSPError.serverExited("exited")
        case .reportedLater:
            unreportedStart.withLock { $0 = serial }
            throw LSPError.serverExited("exited")
        case nil: break
        }
        return sessions.withLock { sessions in
            if let last = sessions.last, last.alive.withLock({ $0 }) { return last }
            let session = FakeSession(
                key: key,
                serial: serial,
                coloursDocuments: coloursDocuments.withLock { $0 },
                findsReferences: findsReferences.withLock { $0 }
            )
            session.declarations.withLock { $0 = declarations.withLock { $0 } }
            session.used.withLock { $0 = usedNames.withLock { $0 } }
            sessions.append(session)
            return session
        }
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    { current }
    func markUsed(_ key: LanguageServerKey) async { used.withLock { $0 += 1 } }
    func stopAll() async {}
    func stopServers(in copy: String) async {}

    /// Stops the running server the way the pool does when it starts a fifth one.
    func evict() async {
        guard let current else { return }
        await current.stop()
        sink.yield(.stopped(key, serial: current.serial))
    }

    /// Kills the running server the way a crash does.
    func crash() async {
        guard let current else { return }
        await current.stop()
        reportCrash(of: current)
    }

    /// Kills the running server, which reports the exit twice with different reasons, as its
    /// readiness watch and its connection can.
    func crashTwice() async {
        guard let current else { return }
        await current.stop()
        reportCrash(of: current)
        sink.yield(.failed(key, serial: current.serial, reason: "language server exited\nTraceback"))
    }

    /// Reports the failure of the start that threw before it said so.
    func reportFailedStart() {
        guard let serial = unreportedStart.withLock({ $0.take() }) else { return }
        sink.yield(.failed(key, serial: serial, reason: "exited"))
    }

    /// Reports the crash of `session` now, as a server reports it after it waited for its stderr.
    func reportCrash(of session: FakeSession) {
        sink.yield(.failed(key, serial: session.serial, reason: "exited"))
    }

    /// Publishes one squiggle for the file at `url`; the store handles events in order, so the
    /// squiggle shows once every earlier event was handled.
    func publishDiagnostic(for url: URL) {
        let start = LSPPosition(line: 0, character: 0)
        let diagnostic = LSPDiagnostic(
            range: LSPRange(start: start, end: LSPPosition(line: 0, character: 1)),
            severity: .error,
            message: "marker"
        )
        let params = PublishDiagnosticsParams(
            uri: DocumentURI(path: url.path(percentEncoded: false)),
            version: nil,
            diagnostics: [diagnostic]
        )
        sink.yield(.diagnostics(key, params, text: "x = 1\n"))
    }
}

@MainActor
@Suite("Stopped language servers", .hangGuard)
struct StoppedServerTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let servers = RestartingServers()

    private func openReady(
        restartPause: Duration = .milliseconds(10),
        pauses: HeldPauses? = nil
    ) async -> (FilesStore, EditorDocument) {
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = servers
        var services = FilesServices(files: files, languageServers: { _ in servers }, serverRestartPause: restartPause)
        if let pauses { services.waitBeforeRestart = { await pauses.wait($0) } }
        let store = FilesStore(project: project, services: services)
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

    @Test("A server that crashes again while it starts after a crash starts again after a pause")
    func crashWhileRestarting() async {
        let (store, document) = await openReady()
        servers.failsNextStart.withLock { $0 = .reportedFirst }
        await servers.crash()
        #expect(await eventually { servers.starts.withLock { $0 } == 3 })
        #expect(await eventually { document.languageStatus == .ready("pyright") })
        withExtendedLifetime(store) {}
    }

    /// A second tab of the server, ready, beside the first of `store`.
    private func openSecond(in store: FilesStore) async throws -> EditorDocument {
        let project = try #require(store.project)
        files.put(project.main.path.appending(path: "b.py"), "y = 1\n")
        let second = store.open("b.py", in: project.main.path)
        #expect(await eventually { second.languageStatus == .ready("pyright") })
        return second
    }

    /// Crashes the server and lets the pause go, returning once the restart after it is over.
    private func crashAndRestart(_ store: FilesStore, pauses: HeldPauses) async throws {
        await servers.crash()
        #expect(await eventually { pauses.requested.count == 1 })
        let restart = try #require(store.serverRestarts[RestartingServers.key])
        pauses.release()
        await restart.value
    }

    @Test("A crash while a restart starts the server leaves the other tabs to the next restart")
    func otherTabsWaitForTheNextRestart() async throws {
        let pauses = HeldPauses()
        let (store, first) = await openReady(pauses: pauses)
        let second = try await openSecond(in: store)
        servers.failsNextStart.withLock { $0 = .reportedFirst }
        servers.afterReport.withLock { $0 = { #expect(await eventually { pauses.requested.count == 2 }) } }
        try await crashAndRestart(store, pauses: pauses)
        // One start for each file and one for the restart that failed; the second tab waits.
        #expect(servers.starts.withLock { $0 } == 3)
        #expect(second.languageStatus == .starting("pyright"))

        pauses.release()
        #expect(await eventually { first.languageStatus == .ready("pyright") })
        #expect(await eventually { second.languageStatus == .ready("pyright") })
        #expect(servers.sessions.withLock { $0.count } == 2)
        #expect(pauses.requested == [.milliseconds(10), .milliseconds(20)])
    }

    @Test("A restart that fails before its crash report comes starts no other tab without a pause")
    func failedStartReportedLate() async throws {
        let pauses = HeldPauses()
        let (store, first) = await openReady(pauses: pauses)
        let second = try await openSecond(in: store)
        servers.failsNextStart.withLock { $0 = .reportedLater }
        try await crashAndRestart(store, pauses: pauses)
        #expect(servers.starts.withLock { $0 } == 3)

        servers.reportFailedStart()
        #expect(await eventually { pauses.requested.count == 2 })
        pauses.release()
        #expect(await eventually { first.languageStatus == .ready("pyright") })
        #expect(await eventually { second.languageStatus == .ready("pyright") })
        #expect(servers.sessions.withLock { $0.count } == 2)
    }

    @Test("A late crash report of a server a request replaced leaves the new one alone, whose crash still counts")
    func lateReportOfReplacedServer() async throws {
        // The restart pause outlasts the test: a crash counted shows as Starting until the end.
        let (store, document) = await openReady(restartPause: .seconds(600))
        let first = try #require(servers.current)
        await first.stop()
        let list = await store.completions(
            for: document,
            at: BufferPosition(line: 0, column: 0),
            trigger: .invoked,
            character: nil
        )
        #expect(list != nil)
        #expect(servers.sessions.withLock { $0.count } == 2)
        #expect(document.languageStatus == .ready("pyright"))

        servers.reportCrash(of: first)
        servers.publishDiagnostic(for: document.url)
        #expect(await eventually { !document.diagnostics.isEmpty })
        #expect(document.languageStatus == .ready("pyright"))

        await servers.crash()
        #expect(await eventually { document.languageStatus == .starting("pyright") })
        await store.stopLanguageServers()
    }

    @Test("A request while a click starts the server starts no second one")
    func requestDuringClickStart() async {
        let (store, document) = await openReady()
        await servers.evict()
        #expect(await eventually { document.languageStatus == .stoppedByPool("pyright") })
        servers.duringStart.withLock {
            $0 = {
                _ = await store.completions(
                    for: document,
                    at: BufferPosition(line: 0, column: 0),
                    trigger: .invoked,
                    character: nil
                )
            }
        }
        await store.startServer(of: document)
        // One start to open the file, one for the click.
        #expect(servers.starts.withLock { $0 } == 2)
        #expect(document.languageStatus == .ready("pyright"))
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

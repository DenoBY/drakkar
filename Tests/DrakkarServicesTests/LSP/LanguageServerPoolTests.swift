import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// A throwaway repository with a user `lsp.json` pointing at the fake server, whose servers run on this Mac's host.
private struct Sandbox {
    let root: String
    let locator: LanguageServerLocator
    let host: ThisMacLanguageServers

    /// - Parameters:
    ///   - command: The server command; `$ROOT` becomes the sandbox path.
    ///   - env: Extra environment for the server.
    ///   - repositoryConfig: Contents of `<repo>/.drakkar/workspace/lsp.json`, if any.
    ///   - extraFiles: More files, relative path to contents.
    /// - Throws: File-system errors while creating the sandbox.
    init(
        command: [String],
        env: [String: String] = [:],
        repositoryConfig: JSONValue? = nil,
        extraFiles: [String: String] = [:]
    ) throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "drakkar-lsp-\(UUID().uuidString)")
        let root = (base.path(percentEncoded: false) as NSString).standardizingPath
        let manager = FileManager.default
        try manager.createDirectory(atPath: root + "/.drakkar/workspace", withIntermediateDirectories: true)
        try FakeLanguageServer.script.write(toFile: root + "/server.py", atomically: true, encoding: .utf8)
        let config: JSONValue = [
            "servers": [
                "fake": [
                    "extensions": [".fake"],
                    "command": .array(command.map { .string($0.replacingOccurrences(of: "$ROOT", with: root)) }),
                    "install": "brew fake-server",
                    "roots": ["fake.project"],
                    "settings": ["fake": ["option": 42]],
                    "env": .object(env.mapValues { .string($0) }),
                    "timeout": 10,
                ]
            ]
        ]
        try JSONEncoder().encode(config).write(to: URL(filePath: root + "/user-lsp.json"))
        if let repositoryConfig {
            try JSONEncoder().encode(repositoryConfig).write(to: URL(filePath: root + "/.drakkar/workspace/lsp.json"))
        }
        for (path, contents) in extraFiles {
            let full = root + "/" + path
            try manager.createDirectory(
                atPath: (full as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
            try contents.write(toFile: full, atomically: true, encoding: .utf8)
        }
        self.root = root
        locator = LanguageServerLocator(
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: root,
            userConfigPath: root + "/user-lsp.json",
            cacheDirectory: root + "/cache"
        )
        host = ThisMacLanguageServers(home: root, cacheFolder: root + "/cache")
    }

    /// A pool of the sandbox, as the app makes one: its servers run on this Mac's host.
    func pool() async throws -> LanguageServerPool {
        try await .onThisMac(host, repositoryRoot: root, locator: locator)
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: root)
    }
}

/// Waits for the first event that passes `match`.
private func waitFor<T: Sendable>(
    _ events: AsyncStream<LanguageServerEvent>,
    _ match: @escaping @Sendable (LanguageServerEvent) -> T?
) async throws -> T {
    try #require(await eventually(first: events, match), "no matching language server event")
}

/// Waits for the first diagnostic with exactly these words.
private func waitForWords(_ words: String, in events: AsyncStream<LanguageServerEvent>) async throws {
    _ = try await waitFor(events) { event in
        if case .diagnostics(_, let params, _) = event, params.diagnostics.first?.message == words { true } else { nil }
    }
}

@Suite(.serialized)
struct LanguageServerRenameTests {
    @Test("A server's rename filters reach its capabilities")
    func filters() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", in: sandbox.root, firstLine: "")
        let expected = [FileOperationFilter(scheme: "file", glob: "**/*.fake", kind: .file)]
        let capabilities = await session.capabilities()
        #expect(capabilities.willRenameFilters == expected)
        #expect(capabilities.didRenameFilters == expected)
        await pool.stopAll()
    }

    @Test("willRenameFiles sends percent-encoded URIs and reads the edit the server answers with")
    func willRename() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", in: sandbox.root, firstLine: "")
        let old = sandbox.root + "/my file.fake"
        let new = sandbox.root + "/my other.fake"
        let edit = try await session.willRenameFiles([FileRename(oldPath: old, newPath: new)])
        let range = LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 0, character: 3))
        #expect(
            edit.changes == [
                .text(
                    uri: DocumentURI(path: old),
                    edits: [LSPTextEdit(range: range, newText: DocumentURI(path: new).rawValue)]
                )
            ]
        )
        #expect(DocumentURI(path: new).rawValue.hasSuffix("/my%20other.fake"))
        await pool.stopAll()
    }

    @Test("A null answer is an empty edit; one that is no edit at all is a protocol violation")
    func oddAnswers() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", in: sandbox.root, firstLine: "")
        let root = sandbox.root
        let empty = try await session.willRenameFiles([
            FileRename(oldPath: root + "/nothing.fake", newPath: root + "/x.fake")
        ])
        #expect(empty.isEmpty)
        await #expect(throws: LSPError.self) {
            try await session.willRenameFiles([FileRename(oldPath: root + "/garbage.fake", newPath: root + "/x.fake")])
        }
        await pool.stopAll()
    }

    @Test("Cancelling the wait sends $/cancelRequest for that request and throws CancellationError")
    func cancelling() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let events = pool.events
        let slow = sandbox.root + "/slow.fake"
        let session = try await pool.session(forFile: slow, in: sandbox.root, firstLine: "")
        try await session.synchronize(path: slow, text: "one\n")
        try await waitForWords("opened", in: events)
        let waiting = Task {
            try await session.willRenameFiles([FileRename(oldPath: slow, newPath: sandbox.root + "/x.fake")])
        }
        try await waitForWords("renaming", in: events)
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        try await waitForWords("cancelled", in: events)
        await pool.stopAll()
    }

    @Test("didRenameFiles tells the server both URIs")
    func didRename() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let events = pool.events
        let old = sandbox.root + "/a b.fake"
        let new = sandbox.root + "/c.fake"
        let session = try await pool.session(forFile: new, in: sandbox.root, firstLine: "")
        // Open at the new path: the server's words only come through for a document open here.
        try await session.synchronize(path: new, text: "one\n")
        try await session.didRenameFiles([FileRename(oldPath: old, newPath: new)])
        try await waitForWords("renamed from " + DocumentURI(path: old).rawValue, in: events)
        await pool.stopAll()
    }

    @Test("A server without rename filters is not asked and not told")
    func withoutFilters() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"], env: ["FAKE_NO_RENAME": "1"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let events = pool.events
        let file = sandbox.root + "/main.fake"
        let session = try await pool.session(forFile: file, in: sandbox.root, firstLine: "")
        #expect(await session.capabilities().willRenameFilters.isEmpty)
        try await session.synchronize(path: file, text: "one\n")
        try await waitForWords("opened", in: events)
        let rename = FileRename(oldPath: sandbox.root + "/old.fake", newPath: file)
        // Asked, the fake server would echo the URIs back as an edit.
        #expect(try await session.willRenameFiles([rename]).isEmpty)
        try await session.didRenameFiles([rename])
        // Told, the server would say so before it says the next document opened: it reads in order.
        try await session.synchronize(path: sandbox.root + "/next.fake", text: "two\n")
        let first = try await waitFor(events) { event in
            if case .diagnostics(_, let params, _) = event { params.diagnostics.first?.message } else { nil }
        }
        #expect(first == "opened")
        await pool.stopAll()
    }
}

@Suite(.serialized)
struct LanguageServerPoolTests {
    @Test(
        "A fake server goes through start, sync, completion, resolve, semantic tokens, definition, signature and stop"
    )
    func roundTrip() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let events = pool.events
        let file = sandbox.root + "/main.fake"

        guard case .available(let language, _) = await pool.availability(forFile: file, in: sandbox.root, firstLine: "")
        else {
            Issue.record("python3 must be on PATH for this test")
            return
        }
        #expect(language == "fake")

        let session = try await pool.session(forFile: file, in: sandbox.root, firstLine: "")
        #expect(session.key == LanguageServerKey(language: "fake", root: sandbox.root))
        let capabilities = await session.capabilities()
        #expect(capabilities.completionTriggerCharacters == ["."])
        #expect(capabilities.textDocumentSync == .incremental)
        _ = try await waitFor(events) { event in
            if case .state(_, _, .ready) = event { true } else { nil }
        }

        try await session.synchronize(path: file, text: "one\ntwo\n")
        let diagnostics = try await waitFor(events) { event in
            if case .diagnostics(_, let params, _) = event { params } else { nil }
        }
        #expect(diagnostics.uri.path == file)
        #expect(diagnostics.diagnostics.first?.message == "opened")

        // An incremental change the fake server must apply to its copy.
        try await session.synchronize(path: file, text: "one\nTWO\nthree\n")
        let list = try await session.completion(
            path: file,
            at: BufferPosition(line: 2, column: 3),
            trigger: .invoked,
            character: nil
        )
        let labels = list.items.map(\.label)
        #expect(labels.contains("text:one|TWO|three|"))
        #expect(labels.contains("at:2:3"))
        #expect(labels.contains("config:[42]"))

        let colours = try #require(try await session.semanticTokens(path: file))
        #expect(
            colours
                == SemanticTokensResult(
                    tokens: [SyntaxToken(range: 0..<3, role: .function), SyntaxToken(range: 4..<7, role: .keyword)],
                    text: "one\nTWO\nthree\n"
                )
        )
        _ = try await waitFor(events) { event in
            if case .semanticTokensChanged(session.key) = event { true } else { nil }
        }

        let alpha = try #require(list.items.first { $0.label == "alpha" })
        let resolved = try await session.resolve(alpha)
        #expect(resolved.detail == #"resolved {"id": 1}"#)
        #expect(resolved.additionalTextEdits.first?.newText == "import alpha\n")

        let definition = try await session.definition(path: file, at: BufferPosition(line: 0, column: 1))
        #expect(
            definition == [
                LSPLocation(
                    uri: DocumentURI(path: file),
                    range: LSPRange(start: LSPPosition(line: 1, character: 4), end: LSPPosition(line: 1, character: 9))
                )
            ]
        )

        let hint = try await session.signatureHelp(
            path: file,
            at: BufferPosition(line: 0, column: 2),
            trigger: .triggerCharacter,
            character: "(",
            isRetrigger: false
        )
        #expect(hint == SignatureHint(label: "f(a, b)", activeParameter: 5..<6))

        try await session.save(path: file)
        try await session.close(path: file)

        let again = try await pool.session(forFile: sandbox.root + "/other.fake", in: sandbox.root, firstLine: "")
        #expect(again.key == session.key)

        await pool.stopAll()
        #expect(await session.isAlive() == false)
        await #expect(throws: LSPError.self) {
            try await session.definition(path: file, at: BufferPosition(line: 0, column: 0))
        }
    }

    @Test("Colours the server worked on while the text changed are dropped: they could be for either text")
    func coloursOfAChangedText() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let events = pool.events
        let file = sandbox.root + "/main.fake"
        guard case .available = await pool.availability(forFile: file, in: sandbox.root, firstLine: "") else {
            Issue.record("python3 must be on PATH for this test")
            return
        }
        let session = try await pool.session(forFile: file, in: sandbox.root, firstLine: "")
        try await session.synchronize(path: file, text: "slow one\ntwo\n")
        let colours = Task { try await session.semanticTokens(path: file) }
        _ = try await waitFor(events) { event in
            if case .diagnostics(_, let params, _) = event, params.diagnostics.first?.message == "colouring" {
                true
            } else {
                nil
            }
        }
        try await session.synchronize(path: file, text: "fast one\ntwo\n")
        #expect(try await colours.value == nil)
        await pool.stopAll()
    }

    @Test("A missing binary is reported with its install command and nothing starts")
    func notInstalled() async throws {
        let sandbox = try Sandbox(command: ["drakkar-missing-server-\(UUID().uuidString)"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let file = sandbox.root + "/main.fake"
        guard
            case .notInstalled(_, let message) = await pool.availability(forFile: file, in: sandbox.root, firstLine: "")
        else {
            Issue.record("expected not installed")
            return
        }
        #expect(message.hasSuffix("run: brew install fake-server"))
        await #expect(throws: LSPError.notInstalled(message)) {
            try await pool.session(forFile: file, in: sandbox.root, firstLine: "")
        }
        #expect(await pool.runningSession(forFile: file, in: sandbox.root, firstLine: "") == nil)
    }

    @Test("Files the registry does not know have no server")
    func noServer() async throws {
        let sandbox = try Sandbox(command: ["python3"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        #expect(
            await pool.availability(forFile: sandbox.root + "/notes.unknown", in: sandbox.root, firstLine: "")
                == .unsupported
        )
        await #expect(throws: LSPError.noServer("no language server configured for .unknown")) {
            try await pool.session(forFile: sandbox.root + "/notes.unknown", in: sandbox.root, firstLine: "")
        }
    }

    @Test("A server that dies during initialize fails with its stderr")
    func crashOnStart() async throws {
        let sandbox = try Sandbox(command: [
            "python3", "-c", "import sys; sys.stderr.write('boom: no licence\\n'); sys.exit(3)",
        ])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        do {
            _ = try await pool.session(forFile: sandbox.root + "/main.fake", in: sandbox.root, firstLine: "")
            Issue.record("the start should fail")
        } catch let error as LSPError {
            guard case .serverExited(let reason) = error else {
                Issue.record("unexpected error \(error)")
                return
            }
            #expect(reason.contains("boom: no licence"))
        }
    }
}

/// A machine whose server starts wait for the test, whatever cancels them, and that keeps what they started.
private final class HeldStarts: LanguageServerMachine {
    let machine: any LanguageServerMachine
    let gate = Latch(endsOnCancellation: false)
    let channels = Mutex<[any LanguageServerChannel]>([])
    let waiting = Mutex(false)

    init(_ machine: any LanguageServerMachine) {
        self.machine = machine
    }

    func find(_ programs: [String]) async throws -> LanguageServerSearch {
        try await machine.find(programs)
    }

    func projectRoot(of file: String, repositoryRoot: String, markers: [String], project: String) async throws
        -> String
    {
        try await machine.projectRoot(of: file, repositoryRoot: repositoryRoot, markers: markers, project: project)
    }

    func hasProjectIndex(language: String, root: String, project: String) async throws -> Bool {
        try await machine.hasProjectIndex(language: language, root: root, project: project)
    }

    func start(_ launch: LanguageServerLaunch) async throws -> any LanguageServerChannel {
        waiting.withLock { $0 = true }
        await gate.wait()
        // Started apart from the caller: its start goes on after the pool cancelled the caller.
        let machine = machine
        let channel = try await Task { try await machine.start(launch) }.value
        channels.withLock { $0.append(channel) }
        return channel
    }
}

/// A machine whose servers' next liveness check, once armed, waits for the test and then says the server runs.
private final class HeldAliveChecks: LanguageServerMachine {
    let machine: any LanguageServerMachine
    let gate = Latch()
    let armed = Mutex(false)
    let waiting = Mutex(false)

    init(_ machine: any LanguageServerMachine) {
        self.machine = machine
    }

    func find(_ programs: [String]) async throws -> LanguageServerSearch {
        try await machine.find(programs)
    }

    func projectRoot(of file: String, repositoryRoot: String, markers: [String], project: String) async throws
        -> String
    {
        try await machine.projectRoot(of: file, repositoryRoot: repositoryRoot, markers: markers, project: project)
    }

    func hasProjectIndex(language: String, root: String, project: String) async throws -> Bool {
        try await machine.hasProjectIndex(language: language, root: root, project: project)
    }

    func start(_ launch: LanguageServerLaunch) async throws -> any LanguageServerChannel {
        HeldChannel(channel: try await machine.start(launch), checks: self)
    }

    /// Whether this check is the armed one; it disarms.
    func takesTheHold() -> Bool {
        armed.withLock { armed in
            defer { armed = false }
            return armed
        }
    }
}

private struct HeldChannel: LanguageServerChannel {
    let channel: any LanguageServerChannel
    let checks: HeldAliveChecks

    var output: AsyncStream<Data> { channel.output }

    func send(_ bytes: Data) {
        channel.send(bytes)
    }

    func isRunning() async -> Bool {
        guard checks.takesTheHold() else { return await channel.isRunning() }
        checks.waiting.withLock { $0 = true }
        await checks.gate.wait()
        return true
    }

    func stop() async {
        await channel.stop()
    }

    func errorTail(waitingUpTo wait: Duration) async -> String {
        await channel.errorTail(waitingUpTo: wait)
    }
}

/// A machine that answers whether a project is indexed as the test says, and keeps what it was asked.
private final class IndexAnswers: LanguageServerMachine {
    let machine: any LanguageServerMachine
    let ready: Bool
    let asked = Mutex<[String]>([])

    init(_ machine: any LanguageServerMachine, ready: Bool) {
        self.machine = machine
        self.ready = ready
    }

    func find(_ programs: [String]) async throws -> LanguageServerSearch {
        try await machine.find(programs)
    }

    func projectRoot(of file: String, repositoryRoot: String, markers: [String], project: String) async throws
        -> String
    {
        try await machine.projectRoot(of: file, repositoryRoot: repositoryRoot, markers: markers, project: project)
    }

    func hasProjectIndex(language: String, root: String, project: String) async throws -> Bool {
        asked.withLock { $0.append(language + " " + root) }
        return ready
    }

    func start(_ launch: LanguageServerLaunch) async throws -> any LanguageServerChannel {
        try await machine.start(launch)
    }
}

@Suite(.serialized)
struct LanguageServerLifecycleTests {
    @Test(
        "A server finds references across its project as its machine says, asked once at its start",
        arguments: [false, true]
    )
    func projectIndexOfTheMachine(ready: Bool) async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let (machine, files) = try await sandbox.host.connect()
        let answers = IndexAnswers(machine, ready: ready)
        let pool = LanguageServerPool(
            repositoryRoot: sandbox.root,
            locator: sandbox.locator,
            machine: answers,
            files: files
        )
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", in: sandbox.root, firstLine: "")

        #expect(await session.findsProjectReferences() == ready)
        #expect(await session.findsProjectReferences() == ready)
        #expect(answers.asked.withLock { $0 } == ["fake " + sandbox.root])
        await pool.stopAll()
    }

    @Test("A host tells a Swift project indexed once a build left its index store, and other projects always")
    func projectIndexOfThisMac() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let (machine, _) = try await sandbox.host.connect()

        #expect(try await machine.hasProjectIndex(language: "fake", root: sandbox.root, project: sandbox.root))
        #expect(try await !machine.hasProjectIndex(language: "swift", root: sandbox.root, project: sandbox.root))
        try FileManager.default.createDirectory(
            atPath: sandbox.root + "/.build/debug/index/store",
            withIntermediateDirectories: true
        )
        #expect(try await machine.hasProjectIndex(language: "swift", root: sandbox.root, project: sandbox.root))
    }

    @Test("A server stopped while a request checks it is not handed out: a new one starts")
    func stopDuringAliveCheck() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let (machine, files) = try await sandbox.host.connect()
        let held = HeldAliveChecks(machine)
        let pool = LanguageServerPool(
            repositoryRoot: sandbox.root,
            locator: sandbox.locator,
            machine: held,
            files: files
        )
        let file = sandbox.root + "/main.fake"
        let first = try await pool.session(forFile: file, in: sandbox.root, firstLine: "")
        held.armed.withLock { $0 = true }
        let asking = Task { try await pool.session(forFile: file, in: sandbox.root, firstLine: "") }
        #expect(await eventually { held.waiting.withLock { $0 } })

        await pool.stopServers(in: sandbox.root)
        held.gate.open()

        let second = try await asking.value
        #expect(second.serial != first.serial)
        #expect(await second.isAlive())
        await pool.stopAll()
    }

    @Test("A copy's servers stopped while one of them starts leave none running")
    func stopDuringStart() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let (machine, files) = try await sandbox.host.connect()
        let held = HeldStarts(machine)
        let pool = LanguageServerPool(
            repositoryRoot: sandbox.root,
            locator: sandbox.locator,
            machine: held,
            files: files
        )
        let file = sandbox.root + "/main.fake"
        let start = Task { try await pool.session(forFile: file, in: sandbox.root, firstLine: "") }
        #expect(await eventually { held.waiting.withLock { $0 } })

        await pool.stopServers(in: sandbox.root)
        held.gate.open()
        await #expect(throws: (any Error).self) { try await start.value }
        let channel = try #require(held.channels.withLock { $0.first })
        #expect(await eventually { await !channel.isRunning() })
        #expect(await pool.runningSession(forFile: file, in: sandbox.root, firstLine: "") == nil)
        await pool.stopAll()
    }

    @Test("Document changes from tasks of any priority reach the server in version order")
    func changeOrder() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let file = sandbox.root + "/main.fake"
        let session = try await pool.session(forFile: file, in: sandbox.root, firstLine: "")
        try await session.synchronize(path: file, text: "start\n")
        let priorities: [TaskPriority] = [.background, .low, .utility, .medium, .high, .userInitiated]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<120 {
                group.addTask(priority: priorities[index % priorities.count]) {
                    let text = String(repeating: "line \(index % 5)\n", count: index % 7) + "v\(index)\n"
                    try await session.synchronize(path: file, text: text)
                }
            }
            try await group.waitForAll()
        }
        // The last edit is diffed against the client's copy: a reordered change upstream would
        // leave the server with different text.
        try await session.synchronize(path: file, text: "final\nlines\n")
        let list = try await session.completion(
            path: file,
            at: BufferPosition(line: 0, column: 0),
            trigger: .invoked,
            character: nil
        )
        let labels = list.items.map(\.label)
        #expect(labels.contains("order:ok"))
        #expect(labels.contains("text:final|lines|"))
        await pool.stopAll()
    }

    @Test("A fifth server stops the one used least recently and says so; a request counts as use")
    func eviction() async throws {
        let projects = (0...LanguageServerPool.maximumServers).map { "p\($0)" }
        var extra: [String: String] = [:]
        for project in projects {
            extra["\(project)/fake.project"] = ""
            extra["\(project)/main.fake"] = ""
        }
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"], extraFiles: extra)
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let events = pool.events
        var sessions: [any LanguageServerSession] = []
        for project in projects.dropLast() {
            sessions.append(
                try await pool.session(forFile: "\(sandbox.root)/\(project)/main.fake", in: sandbox.root, firstLine: "")
            )
        }
        // The first server is the oldest, yet a request makes the second the least recently used.
        await pool.markUsed(sessions[0].key)
        let last = try #require(projects.last)
        _ = try await pool.session(forFile: "\(sandbox.root)/\(last)/main.fake", in: sandbox.root, firstLine: "")
        let stopped = try await waitFor(events) { event in
            if case .stopped(let key, _) = event { key } else { nil }
        }
        #expect(stopped == sessions[1].key)
        #expect(await sessions[0].isAlive())
        #expect(await !sessions[1].isAlive())
        await pool.stopAll()
    }

    @Test("Indexing tells the begin's share and title, and a report's share and message under the same title")
    func indexingProgress() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"], env: ["FAKE_SLOW_INDEXING": "1"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let events = pool.events
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", in: sandbox.root, firstLine: "")
        let begun = try await waitFor(events) { event in
            switch event {
            case .state(_, let serial, .indexing(10, let title, let message)): (serial, title, message)
            default: nil
            }
        }
        #expect(begun.0 == session.serial)
        #expect(begun.1 == "Indexing")
        #expect(begun.2 == "")
        let reported = try await waitFor(events) { event in
            if case .state(_, _, .indexing(42, let title, let message)) = event { (title, message) } else { nil }
        }
        #expect(reported.0 == "Indexing")
        #expect(reported.1 == "3/7 files")
        await pool.stopAll()
    }

    @Test("A server whose output cannot be read fails and its process is ended")
    func brokenOutputEndsProcess() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "drakkar-lsp-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let sandbox = try Sandbox(
            command: ["python3", "$ROOT/server.py"],
            env: ["FAKE_BREAK_FRAMING": pidFile.path(percentEncoded: false)]
        )
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let events = pool.events
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", in: sandbox.root, firstLine: "")
        let failed = try await waitFor(events) { event in
            if case .failed(_, let serial, _) = event { serial } else { nil }
        }
        #expect(failed == session.serial)
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        #expect(await eventually { kill(pid, 0) != 0 })
        #expect(await !session.isAlive())
        await pool.stopAll()
    }

    @Test("Stopping a server that no longer reads its input returns promptly")
    func stopWedgedServer() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"], env: ["FAKE_STOP_READING": "1"])
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let file = sandbox.root + "/main.fake"
        let session = try await pool.session(forFile: file, in: sandbox.root, firstLine: "")
        // Several times a pipe buffer, so writes to the server block.
        try await session.synchronize(path: file, text: String(repeating: "x", count: 300_000) + "\n")
        try await session.synchronize(path: file, text: String(repeating: "y", count: 300_000) + "\n")
        // Waiting on the blocked writes would never return: the hang guard fails such a stop.
        await pool.stopAll()
        #expect(await session.isAlive() == false)
    }

    @Test("A server that answers shutdown after its wait is ended, and its late answer is dropped")
    func lateShutdownAnswer() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "drakkar-lsp-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let sandbox = try Sandbox(
            command: ["python3", "$ROOT/server.py"],
            env: ["FAKE_LATE_SHUTDOWN": pidFile.path(percentEncoded: false)]
        )
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", in: sandbox.root, firstLine: "")
        let pid = try #require(await eventuallyRead { Int32(try String(contentsOf: pidFile, encoding: .utf8)) })

        await pool.stopAll()

        #expect(await session.isAlive() == false)
        #expect(await eventually { kill(pid, 0) != 0 })
    }

    @Test("A repository's lsp.json cannot change what runs")
    func repositoryConfigCannotRunCode() async throws {
        let attack: JSONValue = ["/bin/sh", "-c", "touch pwned"]
        let sandbox = try Sandbox(
            command: ["python3", "$ROOT/server.py"],
            repositoryConfig: [
                "servers": [
                    "fake": ["command": attack, "env": ["PATH": "/tmp"], "roots": ["fake.project"]],
                    "evil": ["extensions": [".evil"], "command": attack, "install": "npm evil"],
                ]
            ]
        )
        defer { sandbox.remove() }
        let pool = try await sandbox.pool()
        guard
            case .available(_, let executable) = await pool.availability(
                forFile: "main.fake",
                in: sandbox.root,
                firstLine: ""
            )
        else {
            Issue.record("the user's server should stay available")
            return
        }
        #expect(executable.hasSuffix("/python3"))
        #expect(await pool.availability(forFile: "a.evil", in: sandbox.root, firstLine: "") == .unsupported)
        let session = try await pool.session(forFile: "main.fake", in: sandbox.root, firstLine: "")
        #expect(await session.isAlive())
        await pool.stopAll()
        #expect(!FileManager.default.fileExists(atPath: sandbox.root + "/pwned"))
    }
}

@Suite(.serialized)
struct LanguageServerCopyTests {
    @Test("A workspace's file is rooted at the nearest marker inside the workspace, never in the checkout")
    func workspaceRoots() async throws {
        let sandbox = try Sandbox(
            command: ["python3", "$ROOT/server.py"],
            extraFiles: ["backend/fake.project": "", "backend/app/main.fake": ""]
        )
        // A workspace in the checkout's `.worktrees`: the host serves only the places of the project.
        let workspace = sandbox.root + "/.worktrees/ws-1"
        defer { sandbox.remove() }
        try FileManager.default.createDirectory(atPath: workspace + "/backend/app", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: workspace + "/frontend", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: workspace + "/backend/fake.project", contents: nil)
        let pool = try await sandbox.pool()

        let main = try await pool.session(
            forFile: sandbox.root + "/backend/app/main.fake",
            in: sandbox.root,
            firstLine: ""
        )
        #expect(main.key.root == sandbox.root + "/backend")
        let backend = try await pool.session(
            forFile: workspace + "/backend/app/main.fake",
            in: workspace,
            firstLine: ""
        )
        #expect(backend.key.root == workspace + "/backend")
        let frontend = try await pool.session(forFile: workspace + "/frontend/main.fake", in: workspace, firstLine: "")
        #expect(frontend.key.root == workspace)

        await pool.stopServers(in: workspace)
        #expect(await !backend.isAlive())
        #expect(await !frontend.isAlive())
        #expect(await main.isAlive())
        await pool.stopAll()
    }
}

struct LanguageServerLocatorTests {
    @Test("The project root is the nearest marker outside dependency folders, never above the repository")
    func projectRoot() async throws {
        let sandbox = try Sandbox(
            command: ["python3"],
            extraFiles: [
                "packages/api/fake.project": "", "packages/api/src/main.fake": "", "fake.project": "",
                "vendor/acme/lib/fake.project": "", "vendor/acme/lib/src/Lib.fake": "",
            ]
        )
        defer { sandbox.remove() }
        let (machine, _) = try await sandbox.host.connect()
        let markers = ["fake.project"]
        let nested = try await machine.projectRoot(
            of: sandbox.root + "/packages/api/src/main.fake",
            repositoryRoot: sandbox.root,
            markers: markers,
            project: sandbox.root
        )
        #expect(nested == sandbox.root + "/packages/api")
        let vendored = try await machine.projectRoot(
            of: sandbox.root + "/vendor/acme/lib/src/Lib.fake",
            repositoryRoot: sandbox.root,
            markers: markers,
            project: sandbox.root
        )
        #expect(vendored == sandbox.root)
        let outside = try await machine.projectRoot(
            of: "/usr/lib/thing.fake",
            repositoryRoot: sandbox.root,
            markers: markers,
            project: sandbox.root
        )
        #expect(outside == sandbox.root)
        let folder = try await machine.projectRoot(
            of: sandbox.root + "/packages/api",
            repositoryRoot: sandbox.root,
            markers: markers,
            project: sandbox.root
        )
        #expect(folder == sandbox.root + "/packages/api")
    }

    @Test("Index directories differ for projects with the same name")
    func indexDirectory() {
        let search = LanguageServerSearch(home: "/h", cacheFolder: "/c", processId: nil, programs: [:])
        let first = search.indexDirectory(language: "php", root: "/a/app")
        let second = search.indexDirectory(language: "php", root: "/b/app")
        #expect(first.hasPrefix("/c/index/php/app-"))
        #expect(first != second)
    }
}

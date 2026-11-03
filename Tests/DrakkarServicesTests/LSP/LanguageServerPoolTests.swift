import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

/// A throwaway repository with a user `lsp.json` pointing at the fake server.
private struct Sandbox {
    let root: String
    let locator: LanguageServerLocator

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
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: root)
    }
}

/// Waits for the first event that passes `match`, failing after a deadline.
private func waitFor<T: Sendable>(
    _ events: AsyncStream<LanguageServerEvent>,
    timeout: Duration = .seconds(10),
    _ match: @escaping @Sendable (LanguageServerEvent) -> T?
) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask {
            for await event in events {
                if let found = match(event) { return found }
            }
            return nil
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            return nil
        }
        let first = try await group.next() ?? nil
        group.cancelAll()
        return try #require(first, "no matching language server event")
    }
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let events = pool.events
        let slow = sandbox.root + "/slow.fake"
        let session = try await pool.session(forFile: slow, firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let events = pool.events
        let old = sandbox.root + "/a b.fake"
        let new = sandbox.root + "/c.fake"
        let session = try await pool.session(forFile: new, firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let events = pool.events
        let file = sandbox.root + "/main.fake"
        let session = try await pool.session(forFile: file, firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let events = pool.events
        let file = sandbox.root + "/main.fake"

        guard case .available(let language, _) = await pool.availability(forFile: file, firstLine: "") else {
            Issue.record("python3 must be on PATH for this test")
            return
        }
        #expect(language == "fake")

        let session = try await pool.session(forFile: file, firstLine: "")
        #expect(session.key == LanguageServerKey(language: "fake", root: sandbox.root))
        let capabilities = await session.capabilities()
        #expect(capabilities.completionTriggerCharacters == ["."])
        #expect(capabilities.textDocumentSync == .incremental)
        _ = try await waitFor(events) { event in
            if case .state(_, .ready) = event { true } else { nil }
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

        let again = try await pool.session(forFile: sandbox.root + "/other.fake", firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let events = pool.events
        let file = sandbox.root + "/main.fake"
        guard case .available = await pool.availability(forFile: file, firstLine: "") else {
            Issue.record("python3 must be on PATH for this test")
            return
        }
        let session = try await pool.session(forFile: file, firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let file = sandbox.root + "/main.fake"
        guard case .notInstalled(_, let message) = await pool.availability(forFile: file, firstLine: "") else {
            Issue.record("expected not installed")
            return
        }
        #expect(message.hasSuffix("run: brew install fake-server"))
        await #expect(throws: LSPError.notInstalled(message)) {
            try await pool.session(forFile: file, firstLine: "")
        }
        #expect(await pool.runningSession(forFile: file, firstLine: "") == nil)
    }

    @Test("Files the registry does not know have no server")
    func noServer() async throws {
        let sandbox = try Sandbox(command: ["python3"])
        defer { sandbox.remove() }
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        #expect(await pool.availability(forFile: sandbox.root + "/notes.unknown", firstLine: "") == .unsupported)
        await #expect(throws: LSPError.noServer("no language server configured for .unknown")) {
            try await pool.session(forFile: sandbox.root + "/notes.unknown", firstLine: "")
        }
    }

    @Test("A server that dies during initialize fails with its stderr")
    func crashOnStart() async throws {
        let sandbox = try Sandbox(command: [
            "python3", "-c", "import sys; sys.stderr.write('boom: no licence\\n'); sys.exit(3)",
        ])
        defer { sandbox.remove() }
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        do {
            _ = try await pool.session(forFile: sandbox.root + "/main.fake", firstLine: "")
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

@Suite(.serialized)
struct LanguageServerLifecycleTests {
    @Test("Document changes from tasks of any priority reach the server in version order")
    func changeOrder() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"])
        defer { sandbox.remove() }
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let file = sandbox.root + "/main.fake"
        let session = try await pool.session(forFile: file, firstLine: "")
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let events = pool.events
        var sessions: [any LanguageServerSession] = []
        for project in projects.dropLast() {
            sessions.append(try await pool.session(forFile: "\(sandbox.root)/\(project)/main.fake", firstLine: ""))
        }
        // The first server is the oldest, yet a request makes the second the least recently used.
        await pool.markUsed(sessions[0].key)
        let last = try #require(projects.last)
        _ = try await pool.session(forFile: "\(sandbox.root)/\(last)/main.fake", firstLine: "")
        let stopped = try await waitFor(events) { event in
            if case .stopped(let key) = event { key } else { nil }
        }
        #expect(stopped == sessions[1].key)
        #expect(await sessions[0].isAlive())
        #expect(await !sessions[1].isAlive())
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let events = pool.events
        let session = try await pool.session(forFile: sandbox.root + "/main.fake", firstLine: "")
        let failed = try await waitFor(events) { event in
            if case .failed(_, let serial, _) = event { serial } else { nil }
        }
        #expect(failed == session.serial)
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        let deadline = ContinuousClock.now + .seconds(10)
        while kill(pid, 0) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(kill(pid, 0) != 0)
        #expect(await !session.isAlive())
        await pool.stopAll()
    }

    @Test("Stopping a server that no longer reads its input returns promptly")
    func stopWedgedServer() async throws {
        let sandbox = try Sandbox(command: ["python3", "$ROOT/server.py"], env: ["FAKE_STOP_READING": "1"])
        defer { sandbox.remove() }
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        let file = sandbox.root + "/main.fake"
        let session = try await pool.session(forFile: file, firstLine: "")
        // Several times a pipe buffer, so writes to the server block.
        try await session.synchronize(path: file, text: String(repeating: "x", count: 300_000) + "\n")
        try await session.synchronize(path: file, text: String(repeating: "y", count: 300_000) + "\n")
        let elapsed = await ContinuousClock().measure { await pool.stopAll() }
        // Waiting on the blocked writes would never return; the bound only allows for a loaded machine.
        #expect(elapsed < .seconds(10))
        #expect(await session.isAlive() == false)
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
        let pool = LanguageServerPool(repositoryRoot: sandbox.root, locator: sandbox.locator)
        guard case .available(_, let executable) = await pool.availability(forFile: "main.fake", firstLine: "") else {
            Issue.record("the user's server should stay available")
            return
        }
        #expect(executable.hasSuffix("/python3"))
        #expect(await pool.availability(forFile: "a.evil", firstLine: "") == .unsupported)
        let session = try await pool.session(forFile: "main.fake", firstLine: "")
        #expect(await session.isAlive())
        await pool.stopAll()
        #expect(!FileManager.default.fileExists(atPath: sandbox.root + "/pwned"))
    }
}

struct LanguageServerLocatorTests {
    @Test("The project root is the nearest marker outside dependency folders, never above the repository")
    func projectRoot() throws {
        let sandbox = try Sandbox(
            command: ["python3"],
            extraFiles: [
                "packages/api/fake.project": "", "packages/api/src/main.fake": "", "fake.project": "",
                "vendor/acme/lib/fake.project": "", "vendor/acme/lib/src/Lib.fake": "",
            ]
        )
        defer { sandbox.remove() }
        let spec = try #require(
            LanguageServerRegistry(levels: [
                LanguageServerConfigFile(servers: [
                    "fake": LanguageServerConfig(command: ["x"], roots: ["fake.project"])
                ])
            ]).spec(for: "fake", placeholders: sandbox.locator.placeholders(language: "fake", root: sandbox.root))
        )
        let locator = sandbox.locator
        let nested = locator.projectRoot(
            for: sandbox.root + "/packages/api/src/main.fake",
            spec: spec,
            repositoryRoot: sandbox.root
        )
        #expect(nested == sandbox.root + "/packages/api")
        let vendored = locator.projectRoot(
            for: sandbox.root + "/vendor/acme/lib/src/Lib.fake",
            spec: spec,
            repositoryRoot: sandbox.root
        )
        #expect(vendored == sandbox.root)
        let outside = locator.projectRoot(for: "/usr/lib/thing.fake", spec: spec, repositoryRoot: sandbox.root)
        #expect(outside == sandbox.root)
        var gitMode = spec
        gitMode.rootsMode = .git
        #expect(
            locator.projectRoot(
                for: sandbox.root + "/packages/api/src/main.fake",
                spec: gitMode,
                repositoryRoot: sandbox.root
            ) == sandbox.root
        )
    }

    @Test("PATH drops empty and relative entries and gains the Homebrew and toolchain folders that exist")
    func searchPath() {
        let locator = LanguageServerLocator(
            environment: ["PATH": "/usr/bin::.:node_modules/.bin:/bin:~/bin:"],
            homeDirectory: "/nonexistent-home",
            userConfigPath: "",
            cacheDirectory: ""
        )
        let path = locator.searchPath()
        #expect(path.prefix(2) == ["/usr/bin", "/bin"])
        #expect(path.allSatisfy { $0.hasPrefix("/") })
        #expect(!path.contains("/nonexistent-home/.cargo/bin"))
        #expect(locator.serverEnvironment(extra: ["A": "1"])["A"] == "1")
        #expect(locator.executable(named: "/bin/sh") == "/bin/sh")
        #expect(locator.executable(named: "sh") == "/bin/sh")
    }

    @Test("Index directories differ for projects with the same name")
    func indexDirectory() {
        let locator = LanguageServerLocator(
            environment: [:],
            homeDirectory: "/h",
            userConfigPath: "",
            cacheDirectory: "/c"
        )
        let first = locator.indexDirectory(language: "php", root: "/a/app")
        let second = locator.indexDirectory(language: "php", root: "/b/app")
        #expect(first.hasPrefix("/c/index/php/app-"))
        #expect(first != second)
    }
}

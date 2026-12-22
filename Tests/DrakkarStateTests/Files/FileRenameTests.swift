import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Language servers by file extension: one session per language, started on request, that the test can hold,
/// fail and set up.
private final class RenameServers: LanguageServerProvider, Sendable {
    let sessions = Mutex<[String: FakeSession]>([:])
    /// Calls of `session`.
    let starts = Mutex(0)
    /// Sets up a session as it starts.
    let setUp = Mutex<(@Sendable (FakeSession) -> Void)?>(nil)
    /// While true, a start waits for ``startPause``, or for its task's cancel.
    let holdsStarts = Mutex(false)
    let startPause = HeldPauses()
    /// True once a start saw its task cancelled, as the real pool then stops the server it started.
    let startWasCancelled = Mutex(false)
    let failsStarts = Mutex(false)
    let stops = Mutex(0)
    /// The root of the servers it starts.
    let root = Mutex("/")

    static func language(of path: String) -> String? {
        switch (path as NSString).pathExtension {
        case "py": "python"
        case "rs": "rust"
        default: nil
        }
    }

    func session(of language: String) -> FakeSession? {
        sessions.withLock { $0[language] }
    }

    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { Self.language(of: path) }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        switch Self.language(of: path) {
        case "python": .available(language: "python", executable: "/opt/homebrew/bin/pyright-langserver")
        case "rust": .available(language: "rust", executable: "/opt/homebrew/bin/rust-analyzer")
        default: .unsupported
        }
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        guard let language = Self.language(of: path) else { throw LSPError.noServer(path) }
        let serial = starts.withLock { starts in
            starts += 1
            return starts
        }
        if holdsStarts.withLock({ $0 }) {
            await startPause.wait(.zero)
            if Task.isCancelled { startWasCancelled.withLock { $0 = true } }
        }
        if failsStarts.withLock({ $0 }) { throw LSPError.serverExited("exited") }
        let setUp = setUp.withLock { $0 }
        return sessions.withLock { sessions in
            if let session = sessions[language], session.alive.withLock({ $0 }) { return session }
            let session = FakeSession(
                key: LanguageServerKey(language: language, root: root.withLock { $0 }),
                serial: serial
            )
            setUp?(session)
            sessions[language] = session
            return session
        }
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    {
        guard let language = Self.language(of: path), let session = session(of: language),
            session.alive.withLock({ $0 })
        else { return nil }
        return session
    }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {
        stops.withLock { $0 += 1 }
        for session in sessions.withLock({ Array($0.values) }) { await session.stop() }
    }

    func stopServers(in copy: String) async {}
}

/// A server that wants to hear of every rename.
private nonisolated func hearsEverything(_ session: FakeSession) {
    session.willRenameFilters.withLock { $0 = [FileOperationFilter(glob: "**")] }
    session.didRenameFilters.withLock { $0 = [FileOperationFilter(glob: "**")] }
}

@MainActor
@Suite("Rename in the Files tree", .hangGuard)
struct FileRenameTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    private let servers = RenameServers()
    /// The wait for the servers, which ends when the test says.
    let budget = HeldPauses()
    /// The wait before `Updating references…`, which ends when the test says.
    let indicator = HeldPauses()

    private func makeStore(harness: Harness? = nil, allowed: Bool = true) async -> (FilesStore, ProjectStore) {
        let project = await (harness ?? self.harness).open()
        if allowed { project.allowLanguageServers() }
        let servers = servers
        let budget = budget
        let indicator = indicator
        let store = FilesStore(
            project: project,
            services: FilesServices(
                files: files,
                languageServers: { _ in servers },
                waitDuringRename: { pause in
                    await (pause == FileLanguageServers.referencesBudget ? budget : indicator).wait(pause)
                }
            )
        )
        return (store, project)
    }

    private func url(_ project: ProjectStore, _ path: String) -> URL {
        project.main.path.appending(path: path)
    }

    private func uri(_ project: ProjectStore, _ path: String) -> DocumentURI {
        DocumentURI(path: url(project, path).path(percentEncoded: false))
    }

    /// A replacement of the first line's characters `from..<to`.
    private func edit(_ from: Int, _ to: Int, _ text: String) -> LSPTextEdit {
        LSPTextEdit(
            range: LSPRange(start: LSPPosition(line: 0, character: from), end: LSPPosition(line: 0, character: to)),
            newText: text
        )
    }

    /// `import b` pointing at `c` in the file at `path`.
    private func importEdit(_ project: ProjectStore, _ path: String) -> WorkspaceEdit.Change {
        .text(uri: uri(project, path), edits: [edit(7, 8, "c")])
    }

    /// Opens a tab with `text` on its running server.
    private func openTab(
        _ store: FilesStore,
        _ project: ProjectStore,
        _ path: String,
        _ text: String
    ) async throws -> EditorDocument {
        files.put(url(project, path), text)
        let document = store.open(path, in: project.main.path)
        // A start sets the status last: a test that sets it earlier would see it overwritten.
        try #require(
            await eventually {
                if case .ready = document.languageServer.status {
                    document.languageServer.current != nil
                } else {
                    false
                }
            }
        )
        return document
    }

    /// A project with `b.py` and a tab of `a.py` that imports it, on a server that wants to hear of renames.
    private struct Imported {
        let store: FilesStore
        let project: ProjectStore
        let document: EditorDocument
        let session: FakeSession
    }

    private func imported() async throws -> Imported {
        servers.setUp.withLock { $0 = hearsEverything }
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x = 1\n")
        let document = try await openTab(store, project, "a.py", "import b\n")
        let session = try #require(servers.session(of: "python"))
        return Imported(store: store, project: project, document: document, session: session)
    }

    /// The form of Rename… with `name` typed.
    private func typed(_ store: FilesStore, _ path: String, _ name: String, isFolder: Bool = false) throws
        -> FileNameForm
    {
        store.beginRename(path, isFolder: isFolder)
        let form = try #require(store.fileNameForm)
        form.name = name
        return form
    }

    private func renamed(
        _ store: FilesStore,
        _ path: String,
        to name: String,
        isFolder: Bool = false
    ) async throws {
        let form = try typed(store, path, name, isFolder: isFolder)
        await form.apply()
    }

    private func outcome(_ project: ProjectStore) -> FileRenameOutcome? {
        if case .fileRename(let outcome)? = project.notice { outcome } else { nil }
    }

    // MARK: - The table of outcomes

    @Test("Edits that went in: green, three seconds")
    func edited() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        try await renamed(store, "b.py", to: "c.py")
        let result = try #require(outcome(project))
        #expect(result.tone == .done)
        #expect(result.title == "Updated 1 reference in 1 file")
        #expect(result.text == "b.py → c.py")
        #expect(result.note == nil && result.alert == nil)
        #expect(result.lifetime == .reply)
        let asked = try #require(session.willRenames.withLock { $0.first?.first })
        #expect(asked == FileRename(oldUri: uri(project, "b.py"), newUri: uri(project, "c.py")))
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
        #expect(files.text(url(project, "b.py")) == nil)
    }

    @Test("Several edits and files count in plural")
    func pluralCounts() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        files.put(url(project, "d.py"), "import b, b\n")
        let closed = WorkspaceEdit.Change.text(uri: uri(project, "d.py"), edits: [edit(7, 8, "c"), edit(10, 11, "c")])
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py"), closed]) }
        try await renamed(store, "b.py", to: "c.py")
        #expect(outcome(project)?.title == "Updated 3 references in 2 files")
        #expect(files.text(url(project, "d.py")) == "import c, c\n")
    }

    @Test("No edits and everyone answered: silence")
    func noEdits() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        try await renamed(store, "b.py", to: "c.py")
        #expect(session.willRenames.withLock { $0.count } == 1)
        #expect(project.notice == nil)
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
    }

    @Test("No edit went in: red, eight seconds, the reason named")
    func allFailed() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        files.put(url(project, "d.py"), "import b\n")
        let path = url(project, "d.py").path(percentEncoded: false)
        files.modificationDates.withLock { $0[path] = .distantFuture }
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "d.py")]) }
        try await renamed(store, "b.py", to: "c.py")
        let result = try #require(outcome(project))
        #expect(result.tone == .error)
        #expect(result.title == "Renamed b.py, references not updated")
        #expect(result.text == "b.py → c.py")
        #expect(result.alert == "Could not apply the edits: d.py changed on disk")
        #expect(result.lifetime == .standard)
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
    }

    @Test("Some edits went in: red, eight seconds, the files and the reasons named")
    func partlyFailed() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        files.put(url(project, "d.py"), "import b\n")
        let path = url(project, "d.py").path(percentEncoded: false)
        files.modificationDates.withLock { $0[path] = .distantFuture }
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [importEdit(project, "a.py"), importEdit(project, "d.py")])
        }
        try await renamed(store, "b.py", to: "c.py")
        let result = try #require(outcome(project))
        #expect(result.tone == .error)
        #expect(result.title == "Updated 1 reference in 1 file, 1 file failed")
        #expect(result.alert == "d.py: changed on disk")
        #expect(result.lifetime == .standard)
    }

    @Test("Nobody answered in time: yellow, eight seconds, the file renamed")
    func nobodyAnswered() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        session.holdsWillRename.withLock { $0 = true }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { budget.isWaiting && session.willRenamePause.isWaiting })
        budget.release()
        await applying.value
        let result = try #require(outcome(project))
        #expect(result.tone == .waiting)
        #expect(result.title == "Renamed b.py, references not updated")
        #expect(result.note == "pyright did not answer in 5 s")
        #expect(result.lifetime == .standard)
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
        #expect(await eventually { session.cancelledWillRenames.withLock { $0 } == 1 })
    }

    @Test("A server that starts for the rename and cannot update references: yellow, the file renamed")
    func coldServerCannot() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x = 1\n")
        let form = try typed(store, "b.py", "c.py")
        #expect(await eventually { form.referencesUnavailable == nil })
        await form.apply()
        let result = try #require(outcome(project))
        #expect(result.tone == .waiting)
        #expect(result.title == "Renamed b.py, references not updated")
        #expect(result.note == "pyright cannot update references on rename")
        #expect(result.lifetime == .standard)
        #expect(servers.starts.withLock { $0 } == 1)
        #expect(files.text(url(project, "c.py")) == "x = 1\n")

        // The next rename knows from the running server, before anything is applied.
        store.beginRename("c.py", isFolder: false)
        let next = try #require(store.fileNameForm)
        #expect(await eventually { next.referencesUnavailable == "pyright cannot update references on rename" })
        #expect(!next.updatesReferences)
    }

    /// Renames a folder with a tab on the python server, which answers with `answer`, and one on the rust server,
    /// which does not answer before the budget ends.
    private func renameFolderWithSlowServer(
        answer: (ProjectStore) -> [WorkspaceEdit.Change]
    ) async throws -> ProjectStore {
        servers.setUp.withLock { $0 = hearsEverything }
        let (store, project) = await makeStore()
        files.put(url(project, "d.py"), "import b\n")
        _ = try await openTab(store, project, "src/a.py", "x = 1\n")
        _ = try await openTab(store, project, "src/m.rs", "y\n")
        let python = try #require(servers.session(of: "python"))
        let rust = try #require(servers.session(of: "rust"))
        let changes = answer(project)
        python.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: changes) }
        rust.holdsWillRename.withLock { $0 = true }
        let form = try typed(store, "src", "lib", isFolder: true)
        let applying = Task { await form.apply() }
        #expect(await eventually { rust.willRenamePause.isWaiting && budget.isWaiting })
        #expect(await eventually { !python.willRenames.withLock { $0.isEmpty } })
        budget.release()
        await applying.value
        return project
    }

    @Test("One server answered with edits, another not in time: yellow, eight seconds, the count and the reason")
    func partAnsweredWithEdits() async throws {
        let project = try await renameFolderWithSlowServer { [self] project in [importEdit(project, "d.py")] }
        let result = try #require(outcome(project))
        #expect(result.tone == .waiting)
        #expect(result.title == "Updated 1 reference in 1 file")
        #expect(result.text == "src → lib")
        #expect(result.note == "rust-analyzer did not answer in 5 s")
        #expect(result.lifetime == .standard)
        #expect(files.text(url(project, "d.py")) == "import c\n")
    }

    @Test("One server answered without edits, another not in time: yellow, eight seconds, not updated")
    func answeredWithoutEdits() async throws {
        let project = try await renameFolderWithSlowServer { _ in [] }
        let result = try #require(outcome(project))
        #expect(result.tone == .waiting)
        #expect(result.title == "Renamed src, references not updated")
        #expect(result.note == "rust-analyzer did not answer in 5 s")
        #expect(result.lifetime == .standard)
        #expect(files.text(url(project, "lib/a.py")) == "x = 1\n")
    }

    @Test("A server that starts for the rename and fails: yellow, the file renamed")
    func coldServerDidNotStart() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x = 1\n")
        servers.failsStarts.withLock { $0 = true }
        try await renamed(store, "b.py", to: "c.py")
        let result = try #require(outcome(project))
        #expect(result.tone == .waiting)
        #expect(result.title == "Renamed b.py, references not updated")
        #expect(result.note == "pyright did not start")
        #expect(result.lifetime == .standard)
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
    }

    @Test("A server that crashed too often is not started for a rename: only a click on its status starts it")
    func crashedServerStaysStopped() async throws {
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        await session.stop()
        let crashed = LanguageStatus.crashedRepeatedly("pyright", reason: "exited")
        document.languageServer.status = crashed
        let starts = servers.starts.withLock { $0 }

        let form = try typed(store, "b.py", "c.py")
        #expect(form.updatesReferences)
        await form.apply()
        #expect(servers.starts.withLock { $0 } == starts)
        let result = try #require(outcome(project))
        #expect(result.tone == .waiting)
        #expect(result.title == "Renamed b.py, references not updated")
        #expect(result.note == "pyright did not start")
        #expect(result.lifetime == .standard)
        #expect(files.text(url(project, "c.py")) == "x = 1\n")

        // The tab's own file goes the same way, and the tab keeps saying so.
        try await renamed(store, "a.py", to: "z.py")
        #expect(servers.starts.withLock { $0 } == starts)
        #expect(outcome(project)?.note == "pyright did not start")
        #expect(document.path == "z.py")
        #expect(document.languageServer.status == crashed)
    }

    @Test("A server whose restart waits out its pause is not started for a rename")
    func restartingServerWaits() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        await session.stop()
        store.languages.serverRestarts[session.key] = Task {}
        let starts = servers.starts.withLock { $0 }
        try await renamed(store, "b.py", to: "c.py")
        #expect(servers.starts.withLock { $0 } == starts)
        let result = try #require(outcome(project))
        #expect(result.tone == .waiting)
        #expect(result.title == "Renamed b.py, references not updated")
        #expect(result.note == "pyright did not start")
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
    }

    @Test("A server that crashed too often does not hold back a server of another language")
    func crashedServerOfAnotherLanguage() async throws {
        let fixture = try await imported()
        let (store, document, session) = (fixture.store, fixture.document, fixture.session)
        await session.stop()
        document.languageServer.status = .crashedRepeatedly("pyright", reason: "exited")
        files.put(url(fixture.project, "m.rs"), "y\n")
        let starts = servers.starts.withLock { $0 }
        try await renamed(store, "m.rs", to: "n.rs")
        #expect(servers.starts.withLock { $0 } == starts + 1)
    }

    @Test("A server that starts for the rename is asked, and its edits go in")
    func coldServerAnswers() async throws {
        let (store, project) = await makeStore()
        let change = importEdit(project, "d.py")
        servers.setUp.withLock {
            $0 = { session in
                hearsEverything(session)
                session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [change]) }
            }
        }
        files.put(url(project, "b.py"), "x = 1\n")
        files.put(url(project, "d.py"), "import b\n")
        try await renamed(store, "b.py", to: "c.py")
        #expect(outcome(project)?.title == "Updated 1 reference in 1 file")
        #expect(files.text(url(project, "d.py")) == "import c\n")
        #expect(servers.session(of: "python")?.didRenames.withLock { $0.count } == 1)
    }

    // MARK: - Esc and the wait

    @Test("Updating references… shows only once the wait has run; Esc takes everything back")
    func escapeWhileWaiting() async throws {
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        session.holdsWillRename.withLock { $0 = true }
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { session.willRenamePause.isWaiting && indicator.isWaiting })
        #expect(form.isBusy && !form.canApply)
        #expect(!form.showsUpdatingReferences)
        indicator.release()
        #expect(await eventually { form.showsUpdatingReferences })

        form.cancel()
        #expect(store.fileNameForm == nil)
        await applying.value
        #expect(await eventually { session.cancelledWillRenames.withLock { $0 } == 1 })
        #expect(files.text(url(project, "b.py")) == "x = 1\n")
        #expect(files.text(url(project, "c.py")) == nil)
        #expect(document.buffer == "import b\n")
        #expect(project.notice == nil)
        #expect(session.closed.withLock { $0 }.isEmpty)
        #expect(session.didRenames.withLock { $0 }.isEmpty)
    }

    @Test("A quick answer never says Updating references…")
    func quickAnswer() async throws {
        let store = try await imported().store
        let form = try typed(store, "b.py", "c.py")
        await form.apply()
        #expect(!form.showsUpdatingReferences)
        #expect(!indicator.requested.isEmpty)
    }

    @Test("A server indexing is not asked: when the budget ends it did not answer")
    func serverIndexing() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        session.stateAnswer.withLock { $0 = .indexing(percent: nil, title: "", message: "") }
        let looks = session.stateRequests.withLock { $0 }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { budget.isWaiting })
        #expect(await eventually { session.stateRequests.withLock { $0 } >= looks + 3 })
        budget.release()
        await applying.value
        #expect(session.willRenames.withLock { $0 }.isEmpty)
        #expect(outcome(project)?.note == "pyright did not answer in 5 s")
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
    }

    @Test("A server that gets ready within the budget is asked, and its edits go in")
    func serverGetsReady() async throws {
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        session.stateAnswer.withLock { $0 = .indexing(percent: nil, title: "", message: "") }
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        let looks = session.stateRequests.withLock { $0 }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { budget.isWaiting })
        #expect(await eventually { session.stateRequests.withLock { $0 } >= looks + 3 })
        #expect(session.willRenames.withLock { $0 }.isEmpty)
        session.stateAnswer.withLock { $0 = .ready }
        await applying.value
        #expect(session.willRenames.withLock { $0.count } == 1)
        #expect(outcome(project)?.title == "Updated 1 reference in 1 file")
        #expect(document.buffer == "import c\n")
    }

    @Test("When the budget ends, a server still starting is not cancelled: its start goes on")
    func budgetLeavesStart() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x = 1\n")
        servers.holdsStarts.withLock { $0 = true }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { servers.startPause.isWaiting && budget.isWaiting })
        budget.release()
        await applying.value
        #expect(outcome(project)?.note == "pyright did not answer in 5 s")
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
        #expect(!servers.startWasCancelled.withLock { $0 })
        servers.startPause.release()
        #expect(await eventually { servers.session(of: "python") != nil })
        #expect(!servers.startWasCancelled.withLock { $0 })
    }

    @Test("Esc leaves a server still starting alone: the next rename finds it running")
    func escapeLeavesStart() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x = 1\n")
        servers.holdsStarts.withLock { $0 = true }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { servers.startPause.isWaiting && budget.isWaiting })
        form.cancel()
        await applying.value
        #expect(files.text(url(project, "b.py")) == "x = 1\n")
        servers.startPause.release()
        #expect(await eventually { servers.session(of: "python") != nil })
        #expect(!servers.startWasCancelled.withLock { $0 })
        #expect(servers.session(of: "python")?.alive.withLock { $0 } == true)
        #expect(servers.starts.withLock { $0 } == 1)
    }

    @Test("Revoke during the wait drops the servers and their answers: the file is renamed, nothing said")
    func revokeWhileWaiting() async throws {
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        session.holdsWillRename.withLock { $0 = true }
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { session.willRenamePause.isWaiting && budget.isWaiting })
        await project.revokeLanguageServers()
        await applying.value
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
        #expect(document.buffer == "import b\n")
        #expect(project.notice == nil)
        #expect(session.didRenames.withLock { $0 }.isEmpty)
    }

    @Test("A server whose start ends after Revoke is stopped again")
    func revokeWhileStarting() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x = 1\n")
        servers.holdsStarts.withLock { $0 = true }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { servers.startPause.isWaiting && budget.isWaiting })
        await project.revokeLanguageServers()
        await applying.value
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
        #expect(project.notice == nil)
        servers.startPause.release()
        #expect(await eventually { servers.session(of: "python")?.alive.withLock { $0 } == false })
    }

    // MARK: - The disk and the tabs

    /// A rename of the tab's file whose move has done its part on disk and is held before it returns.
    private func renameHeldInMove(_ store: FilesStore, document: EditorDocument) async throws -> Task<Void, Never> {
        files.movesHeld.withLock { $0 = true }
        let form = try typed(store, document.path, "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { files.moves.withLock { $0 } == 1 })
        return applying
    }

    @Test("An autosave that fires while the file moves waits and writes under the new name")
    func saveDuringMove() async throws {
        let fixture = try await imported()
        let (store, project) = (fixture.store, fixture.project)
        let tab = try await openTab(store, project, "b.py", "x = 1\n")
        store.edited(tab, text: "x = 2\n")
        // The save below stands for the timer, which on a busy machine could fire before the move.
        tab.saveTask?.cancel()
        let applying = try await renameHeldInMove(store, document: tab)
        let saving = Task { await store.save(tab) }
        files.movesHeld.withLock { $0 = false }
        await applying.value
        await saving.value
        #expect(files.text(url(project, "b.py")) == nil)
        #expect(files.text(url(project, "c.py")) == "x = 2\n")
        #expect(files.writeTargets.withLock { $0 } == [url(project, "c.py").path(percentEncoded: false)])
        #expect(tab.conflict == nil)
        #expect(!tab.isDirty && tab.saveState == .saved)
    }

    @Test("An edit waiting for its autosave when the file moves still reaches the disk, under the new name")
    func autosaveAfterMove() async throws {
        let fixture = try await imported()
        let (store, project) = (fixture.store, fixture.project)
        let tab = try await openTab(store, project, "b.py", "x = 1\n")
        store.edited(tab, text: "x = 2\n")
        try await renamed(store, "b.py", to: "c.py")
        #expect(await eventually { files.text(url(project, "c.py")) == "x = 2\n" })
        #expect(await eventually { !tab.isDirty && tab.saveState == .saved })
        #expect(files.text(url(project, "b.py")) == nil)
        #expect(tab.conflict == nil)
    }

    @Test("A write in flight lands before the file moves, and nothing stays under the old name")
    func writeBeforeMove() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        let tab = try await openTab(store, project, "b.py", "x = 1\n")
        store.edited(tab, text: "x = 2\n")
        files.writesHeld.withLock { $0 = true }
        let saving = Task { await store.save(tab) }
        #expect(await eventually { !files.writeTargets.withLock { $0 }.isEmpty })
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { form.stage == .applying })
        #expect(session.willRenames.withLock { $0.count } == 1)
        #expect(files.moves.withLock { $0 } == 0)
        files.writesHeld.withLock { $0 = false }
        await saving.value
        await applying.value
        #expect(files.moves.withLock { $0 } == 1)
        #expect(files.text(url(project, "b.py")) == nil)
        #expect(files.text(url(project, "c.py")) == "x = 2\n")
        #expect(tab.conflict == nil)
        #expect(!tab.isDirty)
    }

    @Test("A save during a move the disk refuses writes under the old name")
    func saveDuringRefusedMove() async throws {
        let fixture = try await imported()
        let (store, project) = (fixture.store, fixture.project)
        let tab = try await openTab(store, project, "b.py", "x = 1\n")
        store.edited(tab, text: "x = 2\n")
        files.failMoves.withLock { $0 = .failed("permission denied") }
        let applying = try await renameHeldInMove(store, document: tab)
        let saving = Task { await store.save(tab) }
        files.movesHeld.withLock { $0 = false }
        await applying.value
        await saving.value
        #expect(files.text(url(project, "b.py")) == "x = 2\n")
        #expect(tab.path == "b.py")
        #expect(tab.conflict == nil)
    }

    @Test("A look at the disk while the file moves finds it under the new name, with no conflict")
    func diskCheckDuringMove() async throws {
        let fixture = try await imported()
        let (store, project) = (fixture.store, fixture.project)
        let tab = try await openTab(store, project, "b.py", "x = 1\n")
        let applying = try await renameHeldInMove(store, document: tab)
        let checking = Task { await store.checkDisk(tab) }
        files.movesHeld.withLock { $0 = false }
        await applying.value
        await checking.value
        #expect(tab.conflict == nil)
        #expect(tab.path == "c.py")
    }

    @Test("A refused move applies nothing, says why under the field and puts the tabs back on the server")
    func moveRefused() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        let moved = try await openTab(store, project, "b.py", "x = 1\n")
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        files.failMoves.withLock { $0 = .failed("permission denied") }
        let form = try typed(store, "b.py", "c.py")
        session.opened.withLock { $0 = [] }
        await form.apply()
        #expect(store.fileNameForm === form)
        #expect(!form.isBusy)
        #expect(form.problem?.text == "Could not rename b.py: permission denied")
        #expect(form.problem?.parts.contains(.name("b.py")) == true)
        #expect(files.text(url(project, "a.py")) == "import b\n")
        #expect(moved.path == "b.py")
        let path = url(project, "b.py").path(percentEncoded: false)
        #expect(session.closed.withLock { $0 } == [path])
        #expect(session.opened.withLock { $0.last } == path)
        #expect(session.didRenames.withLock { $0 }.isEmpty)
        #expect(project.notice == nil)

        form.name = "d.py"
        #expect(form.problem == nil)
        #expect(form.canApply)
    }

    @Test("A name taken on disk since the form opened is refused before the servers are asked")
    func nameTakenMeanwhile() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        let form = try typed(store, "b.py", "c.py")
        #expect(await eventually { form.canApply })
        files.put(url(project, "C.PY"), "taken\n")
        await form.apply()
        #expect(form.problem?.text == "c.py already exists")
        #expect(!form.isBusy)
        #expect(session.willRenames.withLock { $0 }.isEmpty)
        #expect(files.text(url(project, "b.py")) == "x = 1\n")
    }

    @Test("A tab whose text changed after the question is left alone and named")
    func tabChanged() async throws {
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        session.holdsWillRename.withLock { $0 = true }
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        #expect(await eventually { session.willRenamePause.isWaiting })
        store.edited(document, text: "import b  # typed\n")
        session.willRenamePause.release()
        await applying.value
        #expect(document.buffer == "import b  # typed\n")
        let result = try #require(outcome(project))
        #expect(result.tone == .error)
        #expect(result.alert == "Could not apply the edits: a.py changed in its tab")
    }

    @Test("A tab in conflict with the disk is left alone and named")
    func tabInConflict() async throws {
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        store.edited(document, text: "import b  # mine\n")
        files.put(document.url, "import b  # theirs\n")
        await store.checkDisk(document)
        #expect(document.conflict != nil)
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        try await renamed(store, "b.py", to: "c.py")
        #expect(document.buffer == "import b  # mine\n")
        #expect(files.text(document.url) == "import b  # theirs\n")
        #expect(outcome(project)?.alert == "Could not apply the edits: a.py has a conflict to resolve")
    }

    @Test("A tab in Merge… or that shows no text is left alone and named")
    func tabNotEditable() async throws {
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        store.edited(document, text: "import b  # mine\n")
        files.put(document.url, "import b  # theirs\n")
        await store.checkDisk(document)
        _ = try #require(store.openDiskMerge(document))
        files.putData(url(project, "bin.py"), Data([0, 1, 2]))
        let binary = store.open("bin.py", in: project.main.path)
        #expect(await eventually { binary.content != .loading })
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [importEdit(project, "a.py"), importEdit(project, "bin.py")])
        }
        try await renamed(store, "b.py", to: "c.py")
        #expect(document.buffer == "import b  # mine\n")
        #expect(
            outcome(project)?.alert
                == "Could not apply the edits:\na.py: has a conflict to resolve\nbin.py: could not be read"
        )
    }

    @Test("An edit in a tab is one undo step, and with autosave reaches the disk")
    func tabEditReachesDisk() async throws {
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        try await renamed(store, "b.py", to: "c.py")
        #expect(document.buffer == "import c\n")
        #expect(document.replacement?.text == "import c\n")
        #expect(document.replacement?.isUndoable == true)
        #expect(files.text(document.url) == "import c\n")
        #expect(!document.isDirty)
        #expect(document.saveState == .saved)
        #expect(session.texts.withLock { $0[document.url.path(percentEncoded: false)] } == "import c\n")
    }

    @Test("Without autosave an edit in a tab waits in the tab, unsaved")
    func tabEditWithoutAutosave() async throws {
        harness.settings.current.withLock { $0.autosave = false }
        let fixture = try await imported()
        let (store, project, document, session) = (fixture.store, fixture.project, fixture.document, fixture.session)
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        try await renamed(store, "b.py", to: "c.py")
        #expect(document.buffer == "import c\n")
        #expect(document.isDirty)
        #expect(document.saveState == .unsaved)
        #expect(files.text(document.url) == "import b\n")
        #expect(outcome(project)?.title == "Updated 1 reference in 1 file")
    }

    @Test("An edit inside the renamed file follows it to its new name, in a tab and closed")
    func editsInRenamedFile() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        let tab = try await openTab(store, project, "b.py", "b = 1\n")
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.text(uri: uri(project, "b.py"), edits: [edit(0, 1, "c")])])
        }
        try await renamed(store, "b.py", to: "c.py")
        #expect(tab.path == "c.py")
        #expect(tab.buffer == "c = 1\n")
        #expect(files.text(url(project, "c.py")) == "c = 1\n")

        store.closeTab(tab)
        #expect(await eventually { !store.tabs.contains { $0 === tab } })
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.text(uri: uri(project, "c.py"), edits: [edit(0, 1, "d")])])
        }
        try await renamed(store, "c.py", to: "d.py")
        #expect(files.text(url(project, "d.py")) == "d = 1\n")
    }

    @Test("Two tabs of one file close it once and both follow")
    func twoTabsOfOneFile() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        let first = try await openTab(store, project, "b.py", "x = 1\n")
        let second = store.open("b.py", in: project.main.path, mode: .newTab)
        #expect(await eventually { second.languageServer.current != nil })
        try await renamed(store, "b.py", to: "c.py")
        #expect(first.path == "c.py" && second.path == "c.py")
        #expect(session.closed.withLock { $0 } == [url(project, "b.py").path(percentEncoded: false)])
    }

    @Test("A closed file changed since the question is left alone; a position past its line ends the line")
    func closedFile() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        files.put(url(project, "d.py"), "import b\n")
        files.put(url(project, "e.py"), "import b\n")
        let path = url(project, "d.py").path(percentEncoded: false)
        files.modificationDates.withLock { $0[path] = .now + 3600 }
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [
                importEdit(project, "d.py"),
                .text(uri: uri(project, "e.py"), edits: [edit(7, 99, "c")]),
            ])
        }
        try await renamed(store, "b.py", to: "c.py")
        #expect(files.text(url(project, "d.py")) == "import b\n")
        #expect(files.text(url(project, "e.py")) == "import c\n")
        #expect(outcome(project)?.title == "Updated 1 reference in 1 file, 1 file failed")
    }

    @Test("A closed file changed between its read and its write is left alone")
    func closedFileChangedWhileWriting() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        files.put(url(project, "d.py"), "import b\n")
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "d.py")]) }
        files.writesHeld.withLock { $0 = true }
        let form = try typed(store, "b.py", "c.py")
        let applying = Task { await form.apply() }
        let path = url(project, "d.py").path(percentEncoded: false)
        #expect(await eventually { files.writeTargets.withLock { $0 }.contains(path) })
        files.put(url(project, "d.py"), "import b  # theirs\n")
        files.writesHeld.withLock { $0 = false }
        await applying.value
        #expect(files.text(url(project, "d.py")) == "import b  # theirs\n")
        #expect(outcome(project)?.alert == "Could not apply the edits: d.py changed on disk")
    }

    @Test("A closed file keeps its line endings and byte order mark")
    func closedFileFormat() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        files.putData(url(project, "d.py"), Data([0xEF, 0xBB, 0xBF]) + Data("import b\r\nx\r\n".utf8))
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "d.py")]) }
        try await renamed(store, "b.py", to: "c.py")
        let written = try #require(files.contents.withLock { $0[url(project, "d.py").path(percentEncoded: false)] })
        #expect(written == Data([0xEF, 0xBB, 0xBF]) + Data("import c\r\nx\r\n".utf8))
    }

    @Test("A path that leads out of the copy through a link is left alone and named, a new one's too")
    func linkOutOfCopy() async throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-rename-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appending(path: "project", directoryHint: .isDirectory)
        let outside = base.appending(path: "outside", directoryHint: .isDirectory)
        for folder in [root, outside] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("import b\n".utf8).write(to: outside.appending(path: "x.py"))
        try FileManager.default.createSymbolicLink(at: root.appending(path: ".claude"), withDestinationURL: outside)

        servers.setUp.withLock { $0 = hearsEverything }
        let (store, project) = await makeStore(harness: Harness(root: root))
        files.put(url(project, "b.py"), "x = 1\n")
        files.put(url(project, "a.py"), "import b\n")
        files.put(url(project, ".claude/x.py"), "import b\n")
        _ = try await openTab(store, project, "a.py", "import b\n")
        let session = try #require(servers.session(of: "python"))
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [
                importEdit(project, ".claude/x.py"),
                .rename(
                    FileRename(oldUri: uri(project, "a.py"), newUri: uri(project, ".claude/new.py")),
                    overwrite: false,
                    ignoreIfExists: false
                ),
            ])
        }
        try await renamed(store, "b.py", to: "c.py")
        #expect(files.text(url(project, ".claude/x.py")) == "import b\n")
        #expect(files.text(url(project, ".claude/new.py")) == nil)
        #expect(files.text(url(project, "a.py")) == "import b\n")
        let result = try #require(outcome(project))
        #expect(result.tone == .error)
        #expect(result.title == "Renamed b.py, references not updated")
        let lines = [
            "Could not apply the edits:", ".claude/x.py: is outside this copy", ".claude/new.py: is outside this copy",
        ]
        #expect(result.alert == lines.joined(separator: "\n"))
    }

    @Test("A renamed link stays a link: an edit of its target goes to the target's tab, by the tab's text")
    func renamedLink() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-rename-\(UUID().uuidString)/project", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let real = root.appending(path: "real.py")
        try Data("import b\n".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link.py"), withDestinationURL: real)

        let harness = Harness(root: root)
        harness.settings.current.withLock { $0.autosave = false }
        servers.setUp.withLock { $0 = hearsEverything }
        let (store, project) = await makeStore(harness: harness)
        files.put(url(project, "link.py"), "import b\n")
        let tab = try await openTab(store, project, "real.py", "import b\n")
        let session = try #require(servers.session(of: "python"))
        store.edited(tab, text: "\nimport b\n")
        let change = LSPTextEdit(
            range: LSPRange(start: LSPPosition(line: 1, character: 7), end: LSPPosition(line: 1, character: 8)),
            newText: "c"
        )
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.text(uri: uri(project, "real.py"), edits: [change])])
        }
        try await renamed(store, "link.py", to: "alias.py")
        #expect(tab.path == "real.py")
        #expect(tab.buffer == "\nimport c\n")
        #expect(tab.isDirty)
        #expect(files.text(url(project, "real.py")) == "import b\n")
        #expect(files.text(url(project, "alias.py")) == "import b\n")
        #expect(outcome(project)?.title == "Updated 1 reference in 1 file")
    }

    @Test("A server's rename goes in order with the tab, and later edits use the new name")
    func serverRename() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        let tab = try await openTab(store, project, "t_b.py", "import b\n")
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [
                .rename(
                    FileRename(oldUri: uri(project, "t_b.py"), newUri: uri(project, "t_c.py")),
                    overwrite: false,
                    ignoreIfExists: false
                ),
                importEdit(project, "t_c.py"),
            ])
        }
        try await renamed(store, "b.py", to: "c.py")
        #expect(tab.path == "t_c.py")
        #expect(tab.buffer == "import c\n")
        #expect(files.text(url(project, "t_b.py")) == nil)
        #expect(files.text(url(project, "t_c.py")) == "import c\n")
        #expect(outcome(project)?.title == "Updated 1 reference in 1 file")
        let old = url(project, "t_b.py").path(percentEncoded: false)
        #expect(session.closed.withLock { $0 }.contains(old))
        let told = session.didRenames.withLock { $0.flatMap(\.self) }
        #expect(told.map(\.oldUri) == [uri(project, "b.py"), uri(project, "t_b.py")])
    }

    @Test("A server's rename onto a taken path fails unless it may overwrite or leave it")
    func serverRenameTaken() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        files.put(url(project, "t_b.py"), "one\n")
        files.put(url(project, "t_c.py"), "two\n")
        let rename = FileRename(oldUri: uri(project, "t_b.py"), newUri: uri(project, "t_c.py"))
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.rename(rename, overwrite: false, ignoreIfExists: false)])
        }
        try await renamed(store, "b.py", to: "c.py")
        #expect(outcome(project)?.alert == "Could not apply the edits: t_c.py already exists")
        #expect(files.text(url(project, "t_b.py")) == "one\n")

        project.notice = nil
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.rename(rename, overwrite: false, ignoreIfExists: true)])
        }
        try await renamed(store, "c.py", to: "d.py")
        #expect(project.notice == nil)
        #expect(files.text(url(project, "t_c.py")) == "two\n")

        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.rename(rename, overwrite: true, ignoreIfExists: true)])
        }
        try await renamed(store, "d.py", to: "e.py")
        #expect(files.text(url(project, "t_c.py")) == "one\n")
        #expect(files.trashed.withLock { $0 } == [url(project, "t_c.py").path(percentEncoded: false)])
    }

    @Test("A server's rename with overwrite between a folder and what it holds trashes nothing and fails")
    func serverRenameOverlap() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        files.put(url(project, "pkg/a.py"), "one\n")
        files.put(url(project, "pkg/sub/b.py"), "two\n")
        let ontoFolder = FileRename(oldUri: uri(project, "pkg/a.py"), newUri: uri(project, "pkg"))
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.rename(ontoFolder, overwrite: true, ignoreIfExists: true)])
        }
        try await renamed(store, "b.py", to: "c.py")
        #expect(files.trashed.withLock { $0 }.isEmpty)
        #expect(files.text(url(project, "pkg/a.py")) == "one\n")
        #expect(outcome(project)?.tone == .error)
        #expect(outcome(project)?.alert == "Could not apply the edits: pkg already exists")

        let intoItself = FileRename(oldUri: uri(project, "pkg"), newUri: uri(project, "pkg/sub"))
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.rename(intoItself, overwrite: true, ignoreIfExists: false)])
        }
        try await renamed(store, "c.py", to: "d.py")
        #expect(files.trashed.withLock { $0 }.isEmpty)
        #expect(files.text(url(project, "pkg/sub/b.py")) == "two\n")
        #expect(outcome(project)?.alert == "Could not apply the edits: pkg/sub already exists")
    }

    @Test("A create or delete from a server is not applied and is named")
    func unsupportedSteps() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        session.willRenameAnswer.withLock {
            $0 = WorkspaceEdit(changes: [.unsupported(kind: "create", uri: uri(project, "n.py"))])
        }
        try await renamed(store, "b.py", to: "c.py")
        #expect(outcome(project)?.alert == "Could not apply the edits: n.py needs a create, which is not supported")
        #expect(files.text(url(project, "n.py")) == nil)
    }

    // MARK: - The box

    @Test("The box cleared asks nothing and says nothing; the server still hears the file moved")
    func boxCleared() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        let tab = try await openTab(store, project, "b.py", "x = 1\n")
        let form = try typed(store, "b.py", "c.py")
        #expect(await eventually { form.updatesReferences })
        form.setUpdatesReferences(false)
        #expect(!form.updatesReferences)
        await form.apply()
        #expect(session.willRenames.withLock { $0 }.isEmpty)
        #expect(project.notice == nil)
        #expect(tab.path == "c.py")
        let old = url(project, "b.py").path(percentEncoded: false)
        let new = url(project, "c.py").path(percentEncoded: false)
        #expect(session.closed.withLock { $0 } == [old])
        #expect(session.opened.withLock { $0.last } == new)
        #expect(session.didRenames.withLock { $0.count } == 1)
        #expect(indicator.requested.isEmpty)
    }

    @Test("A server told only what its filter asks for")
    func didRenameFilter() async throws {
        servers.setUp.withLock {
            $0 = { session in
                hearsEverything(session)
                session.didRenameFilters.withLock { $0 = [FileOperationFilter(glob: "**/*.rs")] }
            }
        }
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x = 1\n")
        _ = try await openTab(store, project, "a.py", "import b\n")
        let session = try #require(servers.session(of: "python"))
        try await renamed(store, "b.py", to: "c.py")
        #expect(session.willRenames.withLock { $0.count } == 1)
        #expect(session.didRenames.withLock { $0 }.isEmpty)
    }

    @Test("Without the project's permission no server starts, and the box says why")
    func noPermission() async throws {
        let (store, project) = await makeStore(allowed: false)
        files.put(url(project, "b.py"), "x = 1\n")
        let form = try typed(store, "b.py", "c.py")
        #expect(form.referencesUnavailable == "Language servers are not started for this project")
        #expect(!form.updatesReferences)
        form.setUpdatesReferences(false)
        await form.apply()
        #expect(servers.starts.withLock { $0 } == 0)
        #expect(project.notice == nil)
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
        #expect(harness.settings.current.withLock { $0.updateReferencesOnRename })
    }

    @Test("A file no server serves says so; its rename starts nothing")
    func noServerForFile() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "notes.md"), "x\n")
        let form = try typed(store, "notes.md", "n.md")
        #expect(await eventually { form.referencesUnavailable == "No language server for this file" })
        await form.apply()
        #expect(servers.starts.withLock { $0 } == 0)
        #expect(project.notice == nil)
        #expect(files.text(url(project, "n.md")) == "x\n")
    }

    @Test("A running server without the filter says so before anything is applied")
    func runningServerCannot() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x = 1\n")
        _ = try await openTab(store, project, "a.py", "import b\n")
        let form = try typed(store, "b.py", "c.py")
        #expect(await eventually { form.referencesUnavailable == "pyright cannot update references on rename" })
        await form.apply()
        #expect(servers.session(of: "python")?.willRenames.withLock { $0 }.isEmpty == true)
        #expect(project.notice == nil)
    }

    @Test("A folder without running servers starts none and says so")
    func folderWithoutServers() async throws {
        servers.setUp.withLock { $0 = hearsEverything }
        let (store, project) = await makeStore()
        files.put(url(project, "src/a.py"), "x = 1\n")
        let form = try typed(store, "src", "lib", isFolder: true)
        #expect(await eventually { form.referencesUnavailable == "No running language server for this folder" })
        await form.apply()
        #expect(servers.starts.withLock { $0 } == 0)
        #expect(project.notice == nil)
        #expect(files.text(url(project, "lib/a.py")) == "x = 1\n")
    }

    @Test("A folder asks the running servers of its copy, and tabs and edits under it follow")
    func folderWithServer() async throws {
        servers.setUp.withLock { $0 = hearsEverything }
        let (store, project) = await makeStore()
        let tab = try await openTab(store, project, "src/a.py", "import b\n")
        let session = try #require(servers.session(of: "python"))
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "src/a.py")]) }
        let starts = servers.starts.withLock { $0 }
        try await renamed(store, "src", to: "lib", isFolder: true)
        #expect(servers.starts.withLock { $0 } == starts)
        #expect(tab.path == "lib/a.py")
        #expect(tab.buffer == "import c\n")
        #expect(files.text(url(project, "lib/a.py")) == "import c\n")
        let rename = FileRename(oldUri: uri(project, "src"), newUri: uri(project, "lib"))
        #expect(session.willRenames.withLock { $0 } == [[rename]])
        #expect(session.didRenames.withLock { $0 } == [[rename]])
        #expect(outcome(project)?.text == "src → lib")
        let old = url(project, "src/a.py").path(percentEncoded: false)
        #expect(session.closed.withLock { $0 } == [old])
    }

    @Test("A tab whose server's root moved away with its folder goes on a server of the new place")
    func serverRootMoved() async throws {
        servers.setUp.withLock { $0 = hearsEverything }
        let (store, project) = await makeStore()
        servers.root.withLock { $0 = url(project, "src").path(percentEncoded: false) }
        let tab = try await openTab(store, project, "src/a.py", "x = 1\n")
        let starts = servers.starts.withLock { $0 }
        try await renamed(store, "src", to: "lib", isFolder: true)
        #expect(await eventually { servers.starts.withLock { $0 } == starts + 1 })
        #expect(await eventually { tab.languageServer.current != nil })
        #expect(tab.path == "lib/a.py")
    }

    @Test("A folder whose running servers have no filter says so")
    func folderServersCannot() async throws {
        let (store, project) = await makeStore()
        _ = try await openTab(store, project, "src/a.py", "x\n")
        _ = try await openTab(store, project, "src/m.rs", "y\n")
        let form = try typed(store, "src", "lib", isFolder: true)
        #expect(
            await eventually {
                form.referencesUnavailable == "pyright, rust-analyzer cannot update references on rename"
            }
        )
    }

    @Test("A new language puts the tab on its own server, and the syntax follows")
    func languageChange() async throws {
        let fixture = try await imported()
        let (store, project, python) = (fixture.store, fixture.project, fixture.session)
        let tab = try await openTab(store, project, "conn.py", "x\n")
        try await renamed(store, "conn.py", to: "conn.rs")
        #expect(await eventually { tab.languageServer.current?.key.language == "rust" })
        let rust = try #require(servers.session(of: "rust"))
        let old = url(project, "conn.py").path(percentEncoded: false)
        let new = url(project, "conn.rs").path(percentEncoded: false)
        #expect(python.closed.withLock { $0.first } == old)
        #expect(await eventually { rust.opened.withLock { $0 } == [new] })
        #expect(python.opened.withLock { !$0.contains(new) })
        #expect(tab.language == SyntaxLanguage.forPath("conn.rs"))
        #expect(await eventually { tab.languageServer.status == .ready("rust-analyzer") })
    }

    @Test("A new language with the box cleared moves the tab the same, and a tab without a server gets one")
    func languageChangeBoxCleared() async throws {
        let fixture = try await imported()
        let (store, project, python) = (fixture.store, fixture.project, fixture.session)
        let tab = try await openTab(store, project, "conn.py", "x\n")
        let plain = store.open("notes.txt", in: project.main.path)
        files.put(plain.url, "y\n")
        var form = try typed(store, "conn.py", "conn.rs")
        form.setUpdatesReferences(false)
        await form.apply()
        #expect(python.willRenames.withLock { $0 }.isEmpty)
        #expect(await eventually { tab.languageServer.current?.key.language == "rust" })

        form = try typed(store, "notes.txt", "notes.py")
        await form.apply()
        #expect(await eventually { plain.languageServer.current?.key.language == "python" })
        #expect(project.notice == nil)
    }

    @Test("The choice of the box is remembered for the whole app")
    func choiceRemembered() async throws {
        let fixture = try await imported()
        let (store, session) = (fixture.store, fixture.session)
        store.beginRename("b.py", isFolder: false)
        var form = try #require(store.fileNameForm)
        #expect(form.updatesReferences)
        form.setUpdatesReferences(false)
        #expect(await eventually { !harness.settings.current.withLock { $0.updateReferencesOnRename } })
        form.cancel()
        store.beginRename("b.py", isFolder: false)
        form = try #require(store.fileNameForm)
        #expect(!form.updatesReferences)
        form.name = "c.py"
        await form.apply()
        #expect(session.willRenames.withLock { $0 }.isEmpty)
        store.beginRename("c.py", isFolder: false)
        form = try #require(store.fileNameForm)
        form.setUpdatesReferences(true)
        #expect(await eventually { harness.settings.current.withLock { $0.updateReferencesOnRename } })
    }

    @Test("The outcome shows in the window with every category of notices off, a reply to the user's own action")
    func shownWithCategoriesOff() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        let app = harness.store
        let window = try #require(app.appWindows.window(of: project))
        var settings = app.settings
        for category in NoticeCategory.allCases { settings.notifications.setShown(false, for: category) }
        await app.appSettings.save(settings)
        session.willRenameAnswer.withLock { $0 = WorkspaceEdit(changes: [importEdit(project, "a.py")]) }
        try await renamed(store, "b.py", to: "c.py")
        await project.noticeRelay.sending?.value
        let shown = app.noticeCenter.stack(in: .project(window.id))
        let notice = try #require(shown.first { if case .project(.fileRename) = $0.content { true } else { false } })
        #expect(notice.category == nil)
        #expect(notice.lifetime == .reply)
    }

    // MARK: - Rename without the form

    @Test("store.rename asks nothing, and a refusal is a failure notice")
    func plainRename() async throws {
        let fixture = try await imported()
        let (store, project, session) = (fixture.store, fixture.project, fixture.session)
        await store.rename("b.py", to: " c.py ")
        #expect(session.willRenames.withLock { $0 }.isEmpty)
        #expect(session.didRenames.withLock { $0.count } == 1)
        #expect(files.text(url(project, "c.py")) == "x = 1\n")
        files.failMoves.withLock { $0 = .failed("permission denied") }
        await store.rename("c.py", to: "d.py")
        #expect(project.notice == .failure(title: "Could not rename c.py", detail: "permission denied"))
    }

    // MARK: - The name

    @Test("A taken name is seen while typing, in any case; the file's own name in another case is fine")
    func namesWhileTyping() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "src/conn.py"), "x\n")
        files.put(url(project, "src/session.py"), "y\n")
        store.beginRename("src/conn.py", isFolder: false)
        let form = try #require(store.fileNameForm)
        #expect(form.name == "conn.py" && form.currentName == "conn.py" && form.folder == "src")
        #expect(form.check == .incomplete && !form.canApply)
        #expect(await eventually { form.names.all == ["conn.py", "session.py"] })
        form.name = "SESSION.py"
        #expect(form.problem?.text == "SESSION.py already exists in src")
        #expect(!form.canApply)
        form.name = "a/b"
        #expect(form.problem?.text == "A name cannot contain /")
        form.name = "CONN.py"
        #expect(form.problem == nil && form.canApply)
        form.name = "  link.py  "
        #expect(form.targetPath == "src/link.py")
        await form.apply()
        #expect(files.text(url(project, "src/link.py")) == "x\n")
    }

    @Test("Esc closes the form and changes nothing")
    func cancelClosesForm() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "b.py"), "x\n")
        store.beginRename("b.py", isFolder: false)
        try #require(store.fileNameForm).cancel()
        #expect(store.fileNameForm == nil)
        #expect(files.text(url(project, "b.py")) == "x\n")
    }

    // MARK: - New file

    @Test("New file makes the file and its folders, opens it and only then the folder, without a word")
    func newFile() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "src/x.py"), "x\n")
        await store.refresh(project.main.path)
        store.beginNewFile(in: "src")
        let form = try #require(store.fileNameForm)
        #expect(form.kind == .new && form.folder == "src" && form.name.isEmpty)
        #expect(!form.offersReferences && !form.updatesReferences)
        #expect(form.check == .incomplete && !form.canApply)
        #expect(store.expanded[project.main.path]?.contains("src") != true)
        form.name = " a/b.py "
        #expect(form.targetPath == "src/a/b.py")
        await form.apply()
        #expect(store.fileNameForm == nil)
        #expect(files.text(url(project, "src/a/b.py")) == "")
        #expect(store.active?.path == "src/a/b.py")
        #expect(store.expanded[project.main.path]?.contains("src") == true)
        #expect(project.notice == nil)
        #expect(servers.starts.withLock { $0 } == 0)
    }

    @Test("Esc in New file changes nothing in the tree")
    func newFileCancelled() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "src/x.py"), "x\n")
        store.beginNewFile(in: "src")
        try #require(store.fileNameForm).cancel()
        #expect(store.fileNameForm == nil)
        #expect(store.expanded[project.main.path]?.contains("src") != true)
    }

    @Test("New file sees a taken name while typing, and goes inside a folder that exists")
    func newFileNames() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "src/x.py"), "x\n")
        files.put(url(project, "readme.md"), "y\n")
        store.beginNewFile(in: "")
        let form = try #require(store.fileNameForm)
        #expect(await eventually { form.names.folders == ["src"] })
        form.name = "README.MD"
        #expect(form.problem?.text == "README.MD already exists")
        form.name = "src"
        #expect(form.problem?.text == "src already exists")
        form.name = "src/new.py"
        #expect(form.problem == nil && form.canApply)
        await form.apply()
        #expect(files.text(url(project, "src/new.py")) == "")
    }

    @Test("A disk that refuses a new file says so under the field; the form stays")
    func newFileRefused() async throws {
        let (store, project) = await makeStore()
        store.beginNewFile(in: "")
        let form = try #require(store.fileNameForm)
        form.name = "n.py"
        files.failCreates.withLock { $0 = .failed("disk full") }
        await form.apply()
        #expect(store.fileNameForm === form)
        #expect(!form.isBusy)
        #expect(form.problem?.text == "Could not create n.py: disk full")
        #expect(project.notice == nil)
        #expect(store.tabs.isEmpty)
    }
}

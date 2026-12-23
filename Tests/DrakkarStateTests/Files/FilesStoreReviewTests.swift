import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Definitions in Review's files", .hangGuard)
struct FilesStoreReviewTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let servers = RestartingServers()

    private let text = "from b import run\nrun()\n"
    private let position = BufferPosition(line: 1, column: 1)

    private func makeStore(allowed: Bool = true, pauses: HeldPauses? = nil) async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        if allowed { project.allowLanguageServers() }
        let servers = servers
        var services = FilesServices(files: files, languageServers: { _ in servers }, serverRestartPause: .zero)
        if let pauses { services.waitBeforeRestart = { await pauses.wait($0) } }
        let store = FilesStore(project: project, services: services)
        files.put(project.main.path.appending(path: "a.py"), text)
        files.put(project.main.path.appending(path: "b.py"), "def run():\n    pass\n")
        return (store, project)
    }

    private func reviewed(_ project: ProjectStore, text: String? = nil) -> ReviewedFile {
        ReviewedFile(copy: project.main.path, path: "a.py", text: text ?? self.text)
    }

    private func path(_ project: ProjectStore, _ name: String) -> String {
        project.main.path.appending(path: name).path(percentEncoded: false)
    }

    /// Makes the server say `run` is defined on the first line of `b.py`.
    private func answerRun(_ project: ProjectStore) {
        let start = LSPPosition(line: 0, character: 4)
        let location = LSPLocation(
            uri: DocumentURI(path: path(project, "b.py")),
            range: LSPRange(start: start, end: LSPPosition(line: 0, character: 7))
        )
        servers.current?.definitionAnswer.withLock { $0 = [location] }
    }

    @Test("Review asks the server about a file no tab shows, with the text it shows")
    func asksWithoutTab() async throws {
        let (store, project) = await makeStore()
        await store.languages.holdInReview(reviewed(project))
        #expect(store.languages.reviewServerStatus == .ready("pyright"))
        let session = try #require(servers.current)
        #expect(session.texts.withLock { $0[path(project, "a.py")] } == text)
        answerRun(project)

        #expect(store.languages.canAskDefinitions(in: reviewed(project)))
        #expect(await store.languages.hasDefinition(in: reviewed(project), at: position))
        let target = try #require(await store.languages.definition(in: reviewed(project), at: position, quietly: false))
        #expect(target.copy == project.main.path)
        #expect(target.path == "b.py")
        #expect(target.start == LSPPosition(line: 0, character: 4))
        #expect(store.tabs.isEmpty)
        #expect(servers.used.withLock { $0 } > 0)
    }

    @Test("Without the project's Start Review starts no server and asks; Start starts it")
    func waitsForPermission() async {
        let (store, project) = await makeStore(allowed: false)
        await store.languages.holdInReview(reviewed(project))
        #expect(store.languages.reviewServerStatus == .off("pyright"))
        #expect(store.languages.reviewAsksToStartServers)
        #expect(!store.languages.canAskDefinitions(in: reviewed(project)))
        #expect(!(await store.languages.hasDefinition(in: reviewed(project), at: position)))
        #expect(await store.languages.definition(in: reviewed(project), at: position, quietly: true) == nil)
        #expect(servers.starts.withLock { $0 } == 0)

        project.allowLanguageServers()
        #expect(await eventually { store.languages.reviewServerStatus == .ready("pyright") })
        #expect(!store.languages.reviewAsksToStartServers)
        #expect(servers.starts.withLock { $0 } == 1)
    }

    @Test("A tab of the file with edits not saved gives no link; a clean tab is asked through")
    func tabOfTheFile() async throws {
        let (store, project) = await makeStore()
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        await store.languages.holdInReview(reviewed(project))
        answerRun(project)
        let session = try #require(servers.current)

        #expect(await store.languages.hasDefinition(in: reviewed(project), at: position))
        #expect(store.languages.reviewHold?.opened == nil)

        let edited = "from b import run\n\nrun()\n"
        store.edited(document, text: edited)
        #expect(!store.languages.canAskDefinitions(in: reviewed(project)))
        #expect(await eventually { session.texts.withLock { $0[path(project, "a.py")] } == edited })
        let asked = session.definitionRequests.withLock { $0.count }
        #expect(!(await store.languages.hasDefinition(in: reviewed(project), at: position)))
        #expect(await store.languages.definition(in: reviewed(project), at: position, quietly: true) == nil)
        #expect(session.definitionRequests.withLock { $0.count } == asked)
        #expect(session.texts.withLock { $0[path(project, "a.py")] } == edited)
    }

    @Test("A definition that comes once Review shows another file goes nowhere, also through a tab of the file")
    func lateAnswer() async throws {
        let (store, project) = await makeStore()
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        let file = reviewed(project)
        await store.languages.holdInReview(file)
        answerRun(project)
        let session = try #require(servers.current)
        let pauses = HeldPauses()
        session.definitionPause.withLock { $0 = pauses }

        let answer = Task { await store.languages.definition(in: file, at: position, quietly: false) }
        #expect(await eventually { pauses.isWaiting })
        await store.languages.holdInReview(
            ReviewedFile(copy: project.main.path, path: "b.py", text: "def run():\n    pass\n")
        )
        session.definitionPause.withLock { $0 = nil }
        pauses.release()
        #expect(await answer.value == nil)
    }

    @Test("Leaving Review's file closes it on the server unless a tab has it open")
    func releaseCloses() async throws {
        let (store, project) = await makeStore()
        await store.languages.holdInReview(reviewed(project))
        let session = try #require(servers.current)
        await store.languages.releaseReviewedFile(reviewed(project))
        #expect(session.closed.withLock { $0 } == [path(project, "a.py")])
        #expect(store.languages.reviewServerStatus == .none)

        await store.languages.holdInReview(reviewed(project))
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        await store.languages.releaseReviewedFile(reviewed(project))
        #expect(session.closed.withLock { $0 } == [path(project, "a.py")])

        // A tab that closes under Review leaves the file to the next question, which opens it again.
        await store.languages.holdInReview(reviewed(project))
        store.activate(document)
        store.closeActiveTab()
        #expect(await eventually { session.closed.withLock { $0.count } == 2 })
        answerRun(project)
        #expect(await store.languages.hasDefinition(in: reviewed(project), at: position))
        #expect(session.texts.withLock { $0[path(project, "a.py")] } == text)
    }

    @Test("Another file of Review lets go of the one before")
    func anotherFileReleases() async throws {
        let (store, project) = await makeStore()
        await store.languages.holdInReview(reviewed(project))
        let session = try #require(servers.current)
        let other = ReviewedFile(copy: project.main.path, path: "b.py", text: "def run():\n    pass\n")
        await store.languages.holdInReview(other)
        #expect(session.closed.withLock { $0 } == [path(project, "a.py")])
        #expect(store.languages.reviewHold?.file.path == "b.py")
    }

    @Test("⌘-hover in Review does not start a crashed server again; its restart waits out the pause")
    func hoverLeavesCrashedServer() async {
        let pauses = HeldPauses()
        let (store, project) = await makeStore(pauses: pauses)
        await store.languages.holdInReview(reviewed(project))
        await servers.crash()
        #expect(await eventually { store.languages.reviewServerStatus == .starting("pyright") })
        #expect(await eventually { pauses.isWaiting })
        #expect(!(await store.languages.hasDefinition(in: reviewed(project), at: position)))
        #expect(await store.languages.definition(in: reviewed(project), at: position, quietly: true) == nil)
        #expect(servers.starts.withLock { $0 } == 1)

        pauses.release()
        #expect(await eventually { store.languages.reviewServerStatus == .ready("pyright") })
        #expect(servers.starts.withLock { $0 } == 2)
    }

    @Test("The crashes of a server only Review holds count: the fifth in a row ends the restarts until the menu asks")
    func reviewCrashesCount() async throws {
        let (store, project) = await makeStore()
        await crashForGood(store, project)
        #expect(await store.languages.definition(in: reviewed(project), at: position, quietly: true) == nil)
        #expect(servers.sessions.withLock { $0.count } == RestartPolicy.limit)

        _ = await store.languages.definition(in: reviewed(project), at: position, quietly: false)
        #expect(servers.sessions.withLock { $0.count } == RestartPolicy.limit + 1)
        #expect(store.languages.reviewServerStatus == .ready("pyright"))
        answerRun(project)
        let target = try #require(await store.languages.definition(in: reviewed(project), at: position, quietly: false))
        #expect(target.path == "b.py")
        // The crashes are forgotten: another one is restarted again.
        await servers.crash()
        #expect(await eventually { servers.sessions.withLock { $0.count } == RestartPolicy.limit + 2 })
        #expect(await eventually { store.languages.reviewServerStatus == .ready("pyright") })
    }

    /// Holds `a.py` and crashes its server until it is not started again on its own.
    private func crashForGood(_ store: FilesStore, _ project: ProjectStore) async {
        await store.languages.holdInReview(reviewed(project))
        for crash in 1...RestartPolicy.limit {
            #expect(await eventually { servers.sessions.withLock { $0.count } == crash })
            #expect(await eventually { store.languages.reviewServerStatus == .ready("pyright") })
            await servers.crash()
        }
        let crashed = LanguageStatus.crashedRepeatedly("pyright", reason: "exited")
        #expect(await eventually { store.languages.reviewServerStatus == crashed })
    }

    @Test("Letting go of a file leaves another one held meanwhile")
    func releaseLeavesAnotherFile() async throws {
        let (store, project) = await makeStore()
        let other = ReviewedFile(copy: project.main.path, path: "b.py", text: "def run():\n    pass\n")
        await store.languages.holdInReview(reviewed(project))
        await store.languages.holdInReview(other)
        await store.languages.releaseReviewedFile(reviewed(project))
        #expect(store.languages.reviewHold?.file == other)
        #expect(store.languages.reviewServerStatus == .ready("pyright"))
    }

    // MARK: - Why a ⌘-click cannot go

    @Test("A ⌘-click is not refused while the server answers, nor for a file Review does not hold")
    func noRefusal() async {
        let (store, project) = await makeStore()
        await store.languages.holdInReview(reviewed(project))
        #expect(store.languages.definitionRefusal(in: reviewed(project)) == nil)
        await servers.crash()
        let other = ReviewedFile(copy: project.main.path, path: "b.py", text: "")
        #expect(store.languages.definitionRefusal(in: other) == nil)
    }

    @Test("Without an installed server the refusal names the language and what to install")
    func refusedWithoutServer() async {
        let project = await harness.open()
        project.allowLanguageServers()
        let missing = CountingServers(installed: false)
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in missing })
        )
        files.put(project.main.path.appending(path: "a.py"), text)
        await store.languages.holdInReview(reviewed(project))
        let refusal = store.languages.definitionRefusal(in: reviewed(project))
        #expect(refusal == .noServer(server: "pyright", language: "Python"))
        #expect(refusal?.title == "No language server for Python")
        #expect(refusal?.detail == "Install pyright: Settings › Languages")
        #expect(refusal?.passes == false)
    }

    @Test("A server that failed to start is refused as stopped")
    func refusedAfterFailedStart() async {
        let (store, project) = await makeStore()
        servers.failsNextStart.withLock { $0 = .reportedLater }
        await store.languages.holdInReview(reviewed(project))
        #expect(store.languages.definitionRefusal(in: reviewed(project)) == .stopped(server: "pyright"))
        #expect(store.languages.definitionRefusal(in: reviewed(project))?.title == "pyright stopped")
        #expect(store.languages.definitionRefusal(in: reviewed(project))?.passes == false)
    }

    @Test("Crashed for good, the server is refused as stopped")
    func refusedAfterCrashes() async {
        let (store, project) = await makeStore()
        await crashForGood(store, project)
        #expect(store.languages.definitionRefusal(in: reviewed(project)) == .stopped(server: "pyright"))
    }

    @Test("Stopped by the pool, the server is refused as stopped")
    func refusedAfterPoolStop() async {
        let (store, project) = await makeStore()
        await store.languages.holdInReview(reviewed(project))
        await servers.evict()
        #expect(await eventually { store.languages.reviewServerStatus == .stoppedByPool("pyright") })
        #expect(store.languages.definitionRefusal(in: reviewed(project)) == .stopped(server: "pyright"))
    }

    @Test("While a crashed server waits out its pause the refusal says it is starting")
    func refusedWhileRestarting() async {
        let pauses = HeldPauses()
        let (store, project) = await makeStore(pauses: pauses)
        await store.languages.holdInReview(reviewed(project))
        await servers.crash()
        #expect(await eventually { pauses.isWaiting })
        let refusal = store.languages.definitionRefusal(in: reviewed(project))
        #expect(refusal == .waits(server: "pyright", isIndexing: false))
        #expect(refusal?.passes == true)
        pauses.release()
        #expect(await eventually { store.languages.definitionRefusal(in: reviewed(project)) == nil })
    }

    @Test("A tab of the file with edits not saved is the reason, by its name; saved, there is none")
    func refusedWhileUnsaved() async {
        let (store, project) = await makeStore()
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        await store.languages.holdInReview(reviewed(project))
        #expect(store.languages.definitionRefusal(in: reviewed(project)) == nil)
        store.edited(document, text: "from b import run\n\nrun()\n")
        let refusal = store.languages.definitionRefusal(in: reviewed(project))
        #expect(refusal == .unsaved(file: "a.py"))
        #expect(refusal?.title == "Save a.py first")
        store.edited(document, text: text)
        #expect(await eventually { store.languages.definitionRefusal(in: reviewed(project)) == nil })
    }

    @Test("A file no server serves and a project that has not allowed its servers refuse nothing")
    func silentRefusals() async {
        let (waiting, project) = await makeStore(allowed: false)
        await waiting.languages.holdInReview(reviewed(project))
        #expect(waiting.languages.reviewServerStatus.isOff)
        #expect(waiting.languages.definitionRefusal(in: reviewed(project)) == nil)

        let services = FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        let unserved = FilesStore(project: project, services: services)
        await unserved.languages.holdInReview(reviewed(project))
        #expect(unserved.languages.reviewServerStatus == .none)
        #expect(unserved.languages.definitionRefusal(in: reviewed(project)) == nil)
    }
}

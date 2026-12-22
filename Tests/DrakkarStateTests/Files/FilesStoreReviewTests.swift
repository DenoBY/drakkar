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

    @Test("Leaving Review's file closes it on the server unless a tab has it open")
    func releaseCloses() async throws {
        let (store, project) = await makeStore()
        await store.languages.holdInReview(reviewed(project))
        let session = try #require(servers.current)
        await store.languages.releaseReviewedFile()
        #expect(session.closed.withLock { $0 } == [path(project, "a.py")])
        #expect(store.languages.reviewServerStatus == .none)

        await store.languages.holdInReview(reviewed(project))
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        await store.languages.releaseReviewedFile()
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

    @Test("The crashes of a server only Review holds count: the fifth in a row ends the restarts")
    func reviewCrashesCount() async {
        let (store, project) = await makeStore()
        await store.languages.holdInReview(reviewed(project))
        for crash in 1...RestartPolicy.limit {
            #expect(await eventually { servers.sessions.withLock { $0.count } == crash })
            #expect(await eventually { store.languages.reviewServerStatus == .ready("pyright") })
            await servers.crash()
        }
        let crashed = LanguageStatus.crashedRepeatedly("pyright", reason: "exited")
        #expect(await eventually { store.languages.reviewServerStatus == crashed })
        #expect(await store.languages.definition(in: reviewed(project), at: position, quietly: false) == nil)
        #expect(servers.sessions.withLock { $0.count } == RestartPolicy.limit)
    }
}

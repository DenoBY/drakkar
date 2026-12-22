import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Semantic colours", .hangGuard)
struct SemanticColoursTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let servers = RestartingServers()

    private func open(_ text: String, coloured: Bool) async -> (FilesStore, EditorDocument) {
        servers.coloursDocuments.withLock { $0 = coloured }
        // Autosave would ask for colours once more when its delay passes, which a loaded machine reaches
        // before the checks: the requests counted must come from typing and saves the test makes.
        harness.settings.current.withLock { $0.autosave = false }
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = servers
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers })
        )
        files.put(project.main.path.appending(path: "a.py"), text)
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        return (store, document)
    }

    @Test("A server's colours lie on the tab; typing moves them until its next answer replaces them")
    func coloursFollowTyping() async {
        let (store, document) = await open("a = run\n", coloured: true)
        #expect(
            await eventually { document.languageServer.semanticTokens == [SyntaxToken(range: 4..<7, role: .function)] }
        )
        store.edited(document, text: "abc = run\n")
        #expect(document.languageServer.semanticTokens == [SyntaxToken(range: 6..<9, role: .function)])
        // Typing at the end of the name makes another name: its colour goes until the server's answer.
        store.edited(document, text: "abc = runner\n")
        #expect(document.languageServer.semanticTokens.isEmpty)
        #expect(
            await eventually { document.languageServer.semanticTokens == [SyntaxToken(range: 6..<12, role: .function)] }
        )
    }

    @Test("A save that cuts a pending change short still brings the colours of the saved text")
    func saveAsksAgain() async {
        let (store, document) = await open("a = run\n", coloured: true)
        #expect(
            await eventually { document.languageServer.semanticTokens == [SyntaxToken(range: 4..<7, role: .function)] }
        )
        store.edited(document, text: "a = runner\n")
        await store.save(document)
        #expect(
            await eventually { document.languageServer.semanticTokens == [SyntaxToken(range: 4..<10, role: .function)] }
        )
    }

    @Test("An answer that comes after a newer one is dropped")
    func olderAnswerDropped() async throws {
        let (store, document) = await open("a = run\n", coloured: true)
        #expect(await eventually { !document.languageServer.semanticTokens.isEmpty })
        let session = try #require(servers.current)
        session.holdsColours.withLock { $0 = true }
        store.edited(document, text: "a = ran\n")
        #expect(await eventually { session.heldColours.withLock { $0.count } == 1 })
        session.holdsColours.withLock { $0 = false }
        let answered = session.colourAnswers.withLock { $0 }
        // A letter after the name: the older answer, moved onto this text, would take the colour away.
        store.edited(document, text: "a = rant\n")
        let newer = [SyntaxToken(range: 4..<8, role: .function)]
        // The fake counts an answer before the store has it: wait for the colours themselves.
        #expect(await eventually { document.languageServer.semanticTokens == newer })
        session.releaseColours()
        #expect(await eventually { session.colourAnswers.withLock { $0 } > answered + 1 })
        #expect(document.languageServer.semanticTokens == newer)
    }

    @Test("An answer from a server the tab no longer has is dropped")
    func previousServersAnswerDropped() async throws {
        let (store, document) = await open("a = run\n", coloured: true)
        #expect(await eventually { !document.languageServer.semanticTokens.isEmpty })
        let first = try #require(servers.current)
        first.holdsColours.withLock { $0 = true }
        store.edited(document, text: "a = ran\n")
        #expect(await eventually { first.heldColours.withLock { $0.count } == 1 })
        await servers.evict()
        #expect(await eventually { document.languageServer.status == .stoppedByPool("pyright") })
        // Typing brings a new server, which colours the new text.
        store.edited(document, text: "a = rune\n")
        #expect(
            await eventually { document.languageServer.semanticTokens == [SyntaxToken(range: 4..<8, role: .function)] }
        )
        first.releaseColours()
        #expect(await eventually { first.colourAnswers.withLock { $0 } >= 2 })
        #expect(document.languageServer.semanticTokens == [SyntaxToken(range: 4..<8, role: .function)])
    }

    @Test("A server that says its colours changed is asked again")
    func refreshAsksAgain() async {
        let (store, document) = await open("a = run\n", coloured: true)
        #expect(await eventually { !document.languageServer.semanticTokens.isEmpty })
        let asked = servers.current?.colourRequests.withLock { $0 } ?? 0
        servers.sink.yield(.semanticTokensChanged(RestartingServers.key))
        #expect(await eventually { (servers.current?.colourRequests.withLock { $0 } ?? 0) > asked })
        withExtendedLifetime(store) {}
    }

    @Test("A server without semantic tokens is not asked, and the tab keeps tree-sitter's colours alone")
    func serverWithoutColours() async {
        let (store, document) = await open("run = 1\n", coloured: false)
        store.edited(document, text: "run = 2\n")
        #expect(await eventually { servers.current?.texts.withLock { $0.values.first } == "run = 2\n" })
        #expect(servers.current?.colourRequests.withLock { $0 } == 0)
        #expect(document.languageServer.semanticTokens.isEmpty)
    }

    @Test("Revoke takes the server's colours away with the server")
    func revokeTakesColours() async throws {
        let (store, document) = await open("a = run\n", coloured: true)
        #expect(await eventually { !document.languageServer.semanticTokens.isEmpty })
        let project = try #require(store.project as? ProjectStore)
        await project.revokeLanguageServers()
        #expect(document.languageServer.semanticTokens.isEmpty)
        withExtendedLifetime(store) {}
    }
}

import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Semantic colours", .timeLimit(.minutes(2)))
struct SemanticColoursTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let servers = RestartingServers()

    private func open(_ text: String, coloured: Bool) async -> (FilesStore, EditorDocument) {
        servers.coloursDocuments.withLock { $0 = coloured }
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = servers
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers })
        )
        files.put(project.main.path.appending(path: "a.py"), text)
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageStatus == .ready("pyright") })
        return (store, document)
    }

    @Test("A server's colours lie on the tab; typing moves them until its next answer replaces them")
    func coloursFollowTyping() async {
        let (store, document) = await open("a = run\n", coloured: true)
        #expect(await eventually { document.semanticTokens == [SyntaxToken(range: 4..<7, role: .function)] })
        store.edited(document, text: "abc = run\n")
        #expect(document.semanticTokens == [SyntaxToken(range: 6..<9, role: .function)])
        // Typing at the end of the name makes another name: its colour goes until the server's answer.
        store.edited(document, text: "abc = runner\n")
        #expect(document.semanticTokens.isEmpty)
        #expect(await eventually { document.semanticTokens == [SyntaxToken(range: 6..<12, role: .function)] })
    }

    @Test("A server without semantic tokens is not asked, and the tab keeps tree-sitter's colours alone")
    func serverWithoutColours() async {
        let (store, document) = await open("run = 1\n", coloured: false)
        store.edited(document, text: "run = 2\n")
        #expect(await eventually { servers.current?.texts.withLock { $0.values.first } == "run = 2\n" })
        #expect(servers.current?.colourRequests.withLock { $0 } == 0)
        #expect(document.semanticTokens.isEmpty)
    }

    @Test("Revoke takes the server's colours away with the server")
    func revokeTakesColours() async throws {
        let (store, document) = await open("a = run\n", coloured: true)
        #expect(await eventually { !document.semanticTokens.isEmpty })
        let project = try #require(store.project)
        await project.revokeLanguageServers()
        #expect(document.semanticTokens.isEmpty)
        withExtendedLifetime(store) {}
    }
}

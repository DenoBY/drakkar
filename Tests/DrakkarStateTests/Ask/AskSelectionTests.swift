import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Ask's live selection")
struct AskSelectionTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private struct Opened {
        var project: ProjectStore
        var store: FilesStore
        var document: EditorDocument
    }

    private func open(_ path: String, _ text: String) async -> Opened {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        files.put(project.main.path.appending(path: path), text)
        let document = store.open(path, in: project.main.path)
        #expect(await eventually { document.content == .text })
        document.replacement.map(document.replacementLoaded)
        return Opened(project: project, store: store, document: document)
    }

    @Test("A selection in the editor is the live chip with its whole lines; with a caret the file is")
    func editorSelection() async {
        let opened = await open("daemon/conn.py", "one\ntwo\nthree\nfour")
        let (project, store, document) = (opened.project, opened.store, opened.document)
        let main = project.main.path
        #expect(project.activeTabID == document.id)
        store.caretMoved(document, to: BufferPosition(line: 1, column: 1), selection: 0)
        #expect(project.askStore == nil)

        store.caretMoved(
            document,
            to: BufferPosition(line: 1, column: 1),
            selection: 8,
            end: BufferPosition(line: 2, column: 3)
        )
        #expect(
            project.ask.liveCode(in: main) == AskCode(path: "daemon/conn.py", lines: 2...3, text: "two\nthree")
        )

        store.caretMoved(
            document,
            to: BufferPosition(line: 2, column: 0),
            selection: 9,
            end: BufferPosition(line: 4, column: 0)
        )
        #expect(project.ask.liveCode(in: main) == AskCode(path: "daemon/conn.py", lines: 3...4, text: "three\nfour"))

        let file = AskCode(path: "daemon/conn.py")
        store.caretMoved(document, to: BufferPosition(line: 2, column: 2), selection: 0)
        #expect(project.ask.liveCode(in: main) == file)
        store.caretMoved(document, to: BufferPosition(line: 3, column: 1), selection: 0)
        #expect(project.ask.liveCode(in: main) == file)
    }

    @Test("The file's chip once dismissed stays away as the caret moves, until a new conversation")
    func dismissedFile() async {
        let opened = await open("a.py", "one\ntwo\n")
        let (project, store, document) = (opened.project, opened.store, opened.document)
        let main = project.main.path
        #expect(project.ask.liveCode(in: main) == AskCode(path: "a.py"))
        project.ask.dismissLiveCode()
        store.caretMoved(document, to: BufferPosition(line: 1, column: 0), selection: 0)
        #expect(project.ask.liveCode(in: main) == nil)

        store.caretMoved(document, to: BufferPosition(line: 0, column: 0), selection: 3, end: .init(line: 0, column: 3))
        #expect(project.ask.liveCode(in: main)?.lines == 1...1)
        store.caretMoved(document, to: BufferPosition(line: 0, column: 3), selection: 0)
        #expect(project.ask.liveCode(in: main) == nil)

        project.ask.startNew(in: main)
        #expect(project.ask.liveCode(in: main) == AskCode(path: "a.py"))
    }

    @Test("The live chip goes while what showed it is not in front, and comes back with it")
    func frontOnly() async {
        let opened = await open("a.py", "one\ntwo\n")
        let (project, store, document) = (opened.project, opened.store, opened.document)
        let main = project.main.path
        store.caretMoved(document, to: BufferPosition(line: 0, column: 0), selection: 3, end: .init(line: 0, column: 3))
        let code = AskCode(path: "a.py", lines: 1...1, text: "one")
        #expect(project.ask.liveCode(in: main) == code)
        project.viewState.pick(.sessions)
        #expect(project.ask.liveCode(in: main) == nil)
        project.viewState.pick(.workspaces)
        #expect(project.ask.liveCode(in: main) == code)
    }

    @Test("Ask about lines or file shows its chip even when the same was dismissed, and opens the panel")
    func askAboutAfterDismiss() async {
        let project = await harness.open()
        let main = project.main.path
        let code = AskCode(path: "a.py", lines: 2...4, text: "x")
        project.ask.select(code, in: main)
        project.ask.dismissLiveCode()
        #expect(project.ask.liveCode(in: main) == nil)
        let requests = project.viewState.askFieldRequests
        project.askInPanel(about: code, in: main)
        #expect(project.ask.liveCode(in: main) == code)
        #expect(project.viewState.isAskPanelShown)
        #expect(project.viewState.askFieldRequests == requests + 1)
    }

    @Test("The code of lines is their text, without the break after the last")
    func linesOfText() {
        let text = "a\nbb\nccc\n"
        #expect(AskCode(path: "f", lines: 1...1, of: text).text == "a")
        #expect(AskCode(path: "f", lines: 2...3, of: text).text == "bb\nccc")
        #expect(AskCode(path: "f", lines: 3...3, of: "a\nbb\nccc").text == "ccc")
        #expect(AskCode(path: "f", lines: 7...8, of: text).text == "")
    }
}

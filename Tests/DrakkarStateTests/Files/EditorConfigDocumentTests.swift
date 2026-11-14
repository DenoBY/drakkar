import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Editor and .editorconfig")
struct EditorConfigDocumentTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private struct Opened {
        var store: FilesStore
        var document: EditorDocument
        var file: URL
        var config: URL
    }

    private func open(_ path: String, _ text: String, config: String) async -> Opened {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        let file = project.main.path.appending(path: path)
        let configFile = project.main.path.appending(path: ".editorconfig")
        files.put(file, text)
        files.put(configFile, "root = true\n[*]\n" + config)
        let document = store.open(path, in: project.main.path)
        #expect(await eventually { document.content == .text })
        // No editor is on screen to take the text that was read.
        document.replacement.map(document.replacementLoaded)
        return Opened(store: store, document: document, file: file, config: configFile)
    }

    @Test("Opening a file takes the indentation from .editorconfig, not from the guess")
    func indentOnOpen() async {
        let opened = await open("a.py", "def f():\n    pass\n", config: "indent_size = 2\n")
        #expect(opened.document.format.indentUnit == "  ")
        #expect(opened.document.format.summary == "UTF-8 · LF · 2 spaces")
    }

    @Test("A file above the section's mask keeps the guess")
    func maskLeavesGuess() async {
        let opened = await open("a.py", "def f():\n    pass\n", config: "[*.js]\nindent_size = 2\n")
        #expect(opened.document.format.indentUnit == "    ")
    }

    @Test("Opening alone writes nothing, also a file that .editorconfig would change")
    func openingWritesNothing() async {
        let opened = await open("a.txt", "no line break", config: "insert_final_newline = true\n")
        #expect(files.writes.withLock { $0 } == 0)
        #expect(!opened.document.isDirty)
    }

    @Test("⌘S on a tab without edits writes nothing")
    func cleanTabWritesNothing() async {
        let opened = await open("a.txt", "no line break", config: "insert_final_newline = true\n")
        await opened.store.save(opened.document)
        #expect(files.writes.withLock { $0 } == 0)
        #expect(files.text(opened.file) == "no line break")
    }

    @Test("Saving adds the final line break on disk and on screen, and the tab is saved")
    func finalLineBreak() async {
        let opened = await open("a.txt", "one", config: "insert_final_newline = true\n")
        opened.store.edited(opened.document, text: "two")
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "two\n")
        #expect(opened.document.buffer == "two\n")
        #expect(opened.document.replacement?.text == "two\n")
        #expect(opened.document.replacement?.isUndoable == true)
        #expect(opened.document.replacement?.cleanup?.base == "two")
        #expect(!opened.document.isDirty && opened.document.saveState == .saved)
    }

    @Test("insert_final_newline = false leaves a final line break alone")
    func falseKeepsLineBreak() async {
        let opened = await open("a.txt", "one\n", config: "insert_final_newline = false\n")
        opened.store.edited(opened.document, text: "two\n")
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "two\n")
    }

    @Test("Saving trims line ends, except the line with the caret")
    func trims() async {
        let opened = await open("a.txt", "one\n", config: "trim_trailing_whitespace = true\n")
        opened.store.edited(opened.document, text: "one  \ntwo  \nthree  \n")
        opened.store.caretMoved(opened.document, to: BufferPosition(line: 1, column: 5), selection: 0)
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "one\ntwo  \nthree\n")
        #expect(opened.document.buffer == "one\ntwo  \nthree\n")
    }

    @Test("A trim that takes back the whole edit writes nothing and leaves the tab saved")
    func trimBackToDisk() async {
        let opened = await open("a.txt", "one\ntwo\n", config: "trim_trailing_whitespace = true\n")
        opened.store.edited(opened.document, text: "one  \ntwo\n")
        opened.store.caretMoved(opened.document, to: BufferPosition(line: 1, column: 0), selection: 0)
        await opened.store.save(opened.document)
        #expect(files.writes.withLock { $0 } == 0)
        #expect(opened.document.buffer == "one\ntwo\n")
        #expect(!opened.document.isDirty && opened.document.saveState == .saved)
    }

    @Test("A save that writes nothing leaves the format as the file on disk has it")
    func nothingWrittenKeepsFormat() async {
        let opened = await open(
            "a.txt",
            "one\r\ntwo\r\n",
            config: "trim_trailing_whitespace = true\nend_of_line = lf\n"
        )
        opened.store.edited(opened.document, text: "one  \ntwo\n")
        opened.store.caretMoved(opened.document, to: BufferPosition(line: 1, column: 0), selection: 0)
        await opened.store.save(opened.document)
        #expect(files.writes.withLock { $0 } == 0)
        #expect(opened.document.format.lineEnding == .crlf)
    }

    @Test("end_of_line rewrites every line, a file of mixed endings too")
    func endOfLine() async {
        let opened = await open("a.txt", "one\r\ntwo\nthree\r\n", config: "end_of_line = crlf\n")
        #expect(opened.document.format.mixedEndings != nil)
        opened.store.edited(opened.document, text: "one\ntwo\nfour\n")
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "one\r\ntwo\r\nfour\r\n")
        #expect(opened.document.format.lineEnding == .crlf)
        #expect(opened.document.format.mixedEndings == nil)
    }

    @Test("end_of_line = cr is left out: the editor could not read the file back as lines")
    func endOfLineCR() async {
        let opened = await open("a.txt", "one\ntwo\n", config: "end_of_line = cr\n")
        opened.store.edited(opened.document, text: "one\nthree\n")
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "one\nthree\n")
    }

    @Test("A charset other than UTF-8 changes nothing in what is written")
    func otherCharset() async {
        let opened = await open("a.txt", "é\n", config: "charset = latin1\n")
        opened.store.edited(opened.document, text: "éa\n")
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "éa\n")
    }

    @Test("After Undo a save writes the text as it is, until the next typed edit")
    func undoIsNotCleanedAgain() async {
        let opened = await open("a.txt", "one", config: "insert_final_newline = true\n")
        opened.store.edited(opened.document, text: "two")
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "two\n")
        let writes = files.writes.withLock { $0 }

        opened.store.edited(opened.document, text: "two", fromHistory: true)
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "two")
        #expect(opened.document.buffer == "two")
        #expect(files.writes.withLock { $0 } == writes + 1)

        opened.store.edited(opened.document, text: "two!")
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "two!\n")
    }

    @Test("Undo told after the text is known still saves it as it is")
    func undoToldLate() async {
        let opened = await open("a.txt", "one", config: "insert_final_newline = true\n")
        opened.store.edited(opened.document, text: "two")
        opened.store.edited(opened.document, text: "two", fromHistory: true)
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "two")
    }

    @Test("An edit of .editorconfig counts from the next save")
    func configReadAgain() async {
        let opened = await open("a.txt", "one\n", config: "indent_size = 2\n")
        files.put(opened.config, "root = true\n[*]\nindent_size = 3\ninsert_final_newline = true\n")
        opened.store.edited(opened.document, text: "two")
        await opened.store.save(opened.document)
        #expect(files.text(opened.file) == "two\n")
        #expect(opened.document.format.indentUnit == "   ")
    }

    @Test("A reload from disk keeps .editorconfig's indentation and does not clean the agent's text")
    func reload() async {
        let opened = await open("a.py", "x = 1\n", config: "indent_size = 2\ninsert_final_newline = true\n")
        files.put(opened.file, "def f():\n    pass")
        await opened.store.checkDisk(opened.document)
        #expect(opened.document.buffer == "def f():\n    pass")
        #expect(opened.document.format.indentUnit == "  ")
        #expect(files.text(opened.file) == "def f():\n    pass")
        #expect(!opened.document.isDirty)
    }

    @Test("A replacement the editor has not loaded yet is not lost to the cleanup")
    func pendingReplacement() async {
        let opened = await open("a.txt", "one\n", config: "insert_final_newline = true\n")
        opened.document.replace(with: "merged", undoable: true)
        await opened.store.save(opened.document)
        #expect(opened.document.replacement?.text == "merged\n")
        #expect(opened.document.replacement?.cleanup == nil)
        #expect(opened.document.replacement?.isUndoable == true)
    }
}

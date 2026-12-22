import AppKit
import DrakkarHost
import DrakkarServices
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("The store's text in a read-only editor")
struct EditorReadOnlyReplaceTests {
    @Test("Take the agent's while the server is offline puts its text in the read-only editor, undoable")
    func replacesWhileReadOnly() async throws {
        let project = try BenchProject(name: "offline")
        defer { project.remove() }
        try Data("mine\n".utf8).write(to: project.root.appending(path: "a.txt"))
        let files = FilesStore(
            project: project.store,
            services: FilesServices(
                files: DiskFiles(runner: SystemProcessRunner()),
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: LanguageServerLocator.standard(),
                        machine: NoLanguageServerMachine(),
                        files: DiskFiles(runner: SystemProcessRunner())
                    )
                }
            )
        )
        let document = files.open("a.txt", in: project.root)
        #expect(await eventually { document.content == .text })
        let pane = EditorPane(document: document, store: files, project: project.store)
        let window = Bench.window(with: pane, size: NSSize(width: 900, height: 500))
        defer { window.close() }
        Bench.settle(window)
        await Bench.drain()
        #expect(await eventually { pane.codeView.string == "mine\n" })

        pane.codeView.isEditable = false
        document.replace(with: "theirs\n", undoable: true)

        #expect(await eventually { pane.codeView.string == "theirs\n" })
        #expect(document.replacement == nil)
        #expect(!pane.codeView.isEditable)
        #expect(pane.codeView.undoManager?.canUndo == true)
    }
}

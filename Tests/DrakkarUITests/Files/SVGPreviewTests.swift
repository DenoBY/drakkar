import AppKit
import DrakkarCore
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("SVG preview in the editor")
struct SVGPreviewTests {
    private let mark =
        #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 56 40"><rect width="9" height="9"/></svg>"#

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<250 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private struct Opened {
        let project: BenchProject
        let pane: EditorPane
        let window: NSWindow
        let document: EditorDocument
    }

    private func open() async throws -> Opened {
        let project = try BenchProject(name: "icons")
        try Data(mark.utf8).write(to: project.root.appending(path: "mark.svg"))
        let files = FilesStore(
            project: project.store,
            services: FilesServices(
                files: SystemProjectFiles(runner: SystemProcessRunner()),
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: LanguageServerLocator.standard()
                    )
                }
            )
        )
        let document = files.open("mark.svg", in: project.root)
        #expect(await eventually { document.content == .text })
        let pane = EditorPane(document: document, store: files)
        let window = Bench.window(with: pane, size: NSSize(width: 900, height: 500))
        Bench.settle(window)
        await Bench.drain()
        Bench.settle(window)
        return Opened(project: project, pane: pane, window: window, document: document)
    }

    private func type(_ text: String, in pane: EditorPane) {
        let whole = NSRange(location: 0, length: (pane.codeView.string as NSString).length)
        pane.codeView.insertText(text, replacementRange: whole)
    }

    @Test("An SVG opens in Preview as its picture, which reports its size")
    func opensInPreview() async throws {
        let opened = try await open()
        defer {
            opened.window.close()
            opened.project.remove()
        }
        let viewer = try #require(opened.pane.svgViewer)
        #expect(opened.pane.markdownMode == .preview)
        #expect(await eventually { viewer.showsPicture })
        #expect(opened.document.viewerFacts == .size(width: 56, height: 40))
        #expect(opened.pane.keyView === viewer.keyView)
    }

    @Test("Typing broken XML in Split keeps the last picture, then says why after a pause; fixing it brings it back")
    func brokenWhileTyping() async throws {
        let opened = try await open()
        defer {
            opened.window.close()
            opened.project.remove()
        }
        opened.pane.store.setMarkdownMode(.split, for: opened.document)
        await Bench.drain()
        Bench.settle(opened.window)
        #expect(opened.pane.markdownMode == .split)
        let viewer = try #require(opened.pane.svgViewer)
        #expect(await eventually { viewer.showsPicture })
        type(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 56 40"><rect width="9">"#, in: opened.pane)
        // The broken text is read and the pause before the words runs: the last picture stays meanwhile.
        #expect(await eventually { opened.pane.svgProblemWaits })
        #expect(viewer.showsPicture)
        #expect(await eventually { !viewer.showsPicture })
        #expect(!opened.pane.svgProblemWaits)
        #expect(opened.document.viewerFacts == nil)
        type(mark, in: opened.pane)
        #expect(await eventually { viewer.showsPicture })
    }

    @Test("⌘F in Preview shows the code beside the picture, Split, from its first column")
    func findShowsCode() async throws {
        let opened = try await open()
        defer {
            opened.window.close()
            opened.project.remove()
        }
        opened.pane.revealCodeForFind()
        #expect(opened.pane.markdownMode == .split)
        #expect(opened.pane.store.markdownMode(of: opened.document) == .split)
        #expect(!opened.pane.searchesPreview)
        let clip = opened.pane.scroll.contentView
        #expect(clip.bounds.minX == -clip.contentInsets.left)
    }
}

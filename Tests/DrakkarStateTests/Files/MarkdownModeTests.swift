import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Markdown preview modes")
struct MarkdownModeTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private func makeStore() async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        for path in ["README.md", "docs/decisions.md", "main.swift", "assets/mark.svg"] {
            files.put(project.main.path.appending(path: path), "text\n")
        }
        await store.refresh(project.main.path)
        return (store, project)
    }

    @Test("A Markdown file starts in Editor and ⌥⌘P cycles Split, Preview, Editor")
    func cycle() async {
        let (store, project) = await makeStore()
        let readme = store.open("README.md", in: project.main.path)
        #expect(readme.isMarkdown)
        #expect(store.markdownMode(of: readme) == .editor)
        store.cycleMarkdownMode(of: readme)
        #expect(store.markdownMode(of: readme) == .split)
        store.cycleMarkdownMode(of: readme)
        #expect(store.markdownMode(of: readme) == .preview)
        store.cycleMarkdownMode(of: readme)
        #expect(store.markdownMode(of: readme) == .editor)
    }

    @Test("The mode is per file and survives closing and reopening the tab; other files stay in Editor")
    func perFile() async {
        let (store, project) = await makeStore()
        let readme = store.open("README.md", in: project.main.path)
        store.setMarkdownMode(.preview, for: readme)
        let decisions = store.open("docs/decisions.md", in: project.main.path)
        #expect(store.markdownMode(of: decisions) == .editor)
        let code = store.open("main.swift", in: project.main.path)
        store.setMarkdownMode(.split, for: code)
        #expect(store.markdownMode(of: code) == .editor)
        store.closeTab(readme)
        #expect(!store.tabs.contains { $0 === readme })
        let reopened = store.open("README.md", in: project.main.path)
        #expect(reopened !== readme)
        #expect(store.markdownMode(of: reopened) == .preview)
    }

    @Test("An SVG starts in Preview and keeps the mode it was switched to, as Markdown does")
    func svgStartsInPreview() async {
        let (store, project) = await makeStore()
        let mark = store.open("assets/mark.svg", in: project.main.path)
        #expect(mark.isSVG && mark.hasPreview && !mark.isMarkdown)
        #expect(await eventually { mark.content == .text })
        #expect(store.markdownMode(of: mark) == .preview)
        store.cycleMarkdownMode(of: mark)
        #expect(store.markdownMode(of: mark) == .editor)
        store.setMarkdownMode(.split, for: mark)
        store.closeTab(mark)
        let reopened = store.open("assets/mark.svg", in: project.main.path)
        #expect(store.markdownMode(of: reopened) == .split)
    }

    @Test("A preview reads images of its copy and nothing above it")
    func previewResources() async {
        let (store, project) = await makeStore()
        let copy = project.main.path
        files.put(copy.appending(path: "docs/my logo.png"), "png")
        files.put(copy.deletingLastPathComponent().appending(path: "secret.png"), "secret")
        #expect(await store.previewResource("docs/my%20logo.png", in: copy) == Data("png".utf8))
        #expect(await store.previewResource("docs/../docs/my%20logo.png", in: copy) == Data("png".utf8))
        #expect(await store.previewResource("../secret.png", in: copy) == nil)
        #expect(await store.previewResource("docs/missing.png", in: copy) == nil)
    }

    @Test("A link to another .md opens it in the mode you read in; its own mode wins; a missing file opens nothing")
    func links() async {
        let (store, project) = await makeStore()
        let readme = store.open("README.md", in: project.main.path)
        store.setMarkdownMode(.split, for: readme)
        #expect(store.openMarkdownLink(to: "docs/decisions.md", from: readme))
        let decisions = store.active
        #expect(decisions?.path == "docs/decisions.md")
        if let decisions {
            #expect(store.markdownMode(of: decisions) == .split)
            store.setMarkdownMode(.preview, for: decisions)
            #expect(store.openMarkdownLink(to: "README.md", from: decisions))
            #expect(store.active === readme)
            #expect(store.markdownMode(of: readme) == .split)
        }
        let count = store.tabs.count
        #expect(!store.openMarkdownLink(to: "docs/missing.md", from: readme))
        #expect(store.tabs.count == count)
    }

    @Test("A file-line link opens its file at the line in the first copy that has it; a missing file opens nothing")
    func fileLineLinks() async {
        let (store, project) = await makeStore()
        let gone = project.main.path.deletingLastPathComponent().appending(path: "gone-workspace")
        let reference = FileReference(path: "docs/decisions.md", line: 3)
        #expect(await store.open(reference, inFirstOf: [gone, project.main.path]))
        #expect(store.active?.path == "docs/decisions.md")
        #expect(store.active?.copy == project.main.path)
        #expect(store.active?.reveal?.place == .line(3, column: 0, length: 0))
        let count = store.tabs.count
        #expect(!(await store.open(FileReference(path: "docs/missing.md", line: 1), inFirstOf: [project.main.path])))
        #expect(store.tabs.count == count)
    }
}

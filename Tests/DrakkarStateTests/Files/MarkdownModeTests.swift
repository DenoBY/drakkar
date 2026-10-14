import DrakkarCore
import DrakkarServices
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
        for path in ["README.md", "docs/decisions.md", "main.swift"] {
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
}

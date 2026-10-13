import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Files in memory, by absolute path.
final class FakeProjectFiles: ProjectFiles, Sendable {
    let contents = Mutex<[String: Data]>([:])
    let trashed = Mutex<[String]>([])

    func put(_ url: URL, _ text: String) {
        contents.withLock { $0[url.path(percentEncoded: false)] = Data(text.utf8) }
    }

    func text(_ url: URL) -> String? {
        contents.withLock { $0[url.path(percentEncoded: false)] }.flatMap { String(data: $0, encoding: .utf8) }
    }

    func list(in root: URL, isRepository: Bool) async throws -> FileListing {
        let prefix =
            root.path(percentEncoded: false).hasSuffix("/")
            ? root.path(percentEncoded: false) : root.path(percentEncoded: false) + "/"
        let files = contents.withLock {
            $0.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
        return FileListing(files: files.sorted())
    }

    func entries(of folder: URL) async throws -> [FolderEntry] { [] }

    func read(_ file: URL) async throws -> Data {
        guard let data = contents.withLock({ $0[file.path(percentEncoded: false)] }) else {
            throw ProjectFilesError.failed("missing")
        }
        return data
    }

    func write(_ data: Data, to file: URL) async throws {
        contents.withLock { $0[file.path(percentEncoded: false)] = data }
    }

    func createFile(_ file: URL) async throws {
        let path = file.path(percentEncoded: false)
        try contents.withLock {
            guard $0[path] == nil else { throw ProjectFilesError.alreadyExists(file.lastPathComponent) }
            $0[path] = Data()
        }
    }

    func move(_ source: URL, to destination: URL) async throws {
        contents.withLock { files in
            files[destination.path(percentEncoded: false)] = files.removeValue(
                forKey: source.path(percentEncoded: false)
            )
        }
    }

    func trash(_ item: URL) async throws {
        let path = item.path(percentEncoded: false)
        trashed.withLock { $0.append(path) }
        contents.withLock { _ = $0.removeValue(forKey: path) }
    }

    func search(_ request: TextSearchRequest, in root: URL, isRepository: Bool, limit: Int) async throws -> [GrepLine] {
        []
    }
}

/// No language server for any file.
struct NoLanguageServers: LanguageServerProvider {
    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { nil }
    func availability(forFile path: String, firstLine: String) async -> LanguageServerAvailability { .unsupported }
    func session(forFile path: String, firstLine: String) async throws -> any LanguageServerSession {
        throw LSPError.noServer("none")
    }
    func runningSession(forFile path: String, firstLine: String) async -> (any LanguageServerSession)? { nil }
    func stopAll() async {}
}

@MainActor
@Suite("Files store")
struct FilesStoreTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private func makeStore() async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        return (store, project)
    }

    private func url(_ project: ProjectStore, _ path: String) -> URL {
        project.main.path.appending(path: path)
    }

    @Test("Opening a file loads it; ⌘S writes the edit and the tab is saved")
    func openAndSave() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.py"), "one\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(project.mode == .files)
        #expect(await eventually { document.content == .text })
        #expect(document.replacement?.text == "one\n")
        store.edited(document, text: "two\n")
        #expect(document.isDirty && document.saveState == .unsaved)
        await store.save(document)
        #expect(files.text(url(project, "a.py")) == "two\n")
        #expect(!document.isDirty && document.saveState == .saved)
    }

    @Test("A change on disk reloads a clean tab and raises the banner over unsaved edits")
    func externalChange() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.py"), "base\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.content == .text })
        files.put(url(project, "a.py"), "agent\n")
        await store.checkDisk(document)
        #expect(document.buffer == "agent\n" && document.conflict == nil)
        store.edited(document, text: "mine\n")
        files.put(url(project, "a.py"), "agent again\n")
        await store.checkDisk(document)
        #expect(document.conflict?.text == "agent again\n")
        // Saving is paused: the agent's version stays on disk.
        await store.save(document)
        #expect(files.text(url(project, "a.py")) == "agent again\n")
        store.keepMyVersion(document)
        #expect(await eventually { files.text(url(project, "a.py")) == "mine\n" })
        #expect(document.conflict == nil)
    }

    @Test("Saving over an unseen change on disk raises the banner instead of overwriting")
    func saveChecksDisk() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.py"), "base\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.content == .text })
        store.edited(document, text: "mine\n")
        files.put(url(project, "a.py"), "agent\n")
        await store.save(document)
        #expect(files.text(url(project, "a.py")) == "agent\n")
        #expect(document.conflict?.text == "agent\n")
        store.takeDiskVersion(document)
        #expect(document.buffer == "agent\n" && !document.isDirty && document.conflict == nil)
    }

    @Test("Show difference takes the agent's places at once; Apply writes the chosen result")
    func comparison() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.py"), "a\nb\nc\nd\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.content == .text })
        store.edited(document, text: "a\nB mine\nc\nd\n")
        files.put(url(project, "a.py"), "A\nB agent\nc\nd\n")
        await store.checkDisk(document)
        store.compareWithDisk(document)
        guard let merge = document.merge else {
            Issue.record("no comparison")
            return
        }
        #expect(merge.merge.differences.count == 1)
        #expect(merge.openCount == 1)
        store.applyComparison(document)
        #expect(document.merge != nil)
        store.choose(.mine, at: 0, in: document)
        store.applyComparison(document)
        #expect(document.merge == nil && document.conflict == nil)
        #expect(await eventually { files.text(url(project, "a.py")) == "a\nB mine\nc\nd\n" })
    }

    @Test("Rename moves the file and its tab; Delete asks, trashes and closes the tab")
    func treeActions() async {
        let (store, project) = await makeStore()
        files.put(url(project, "dir/a.py"), "x\n")
        let document = store.open("dir/a.py", in: project.main.path)
        #expect(await eventually { document.content == .text })
        await store.rename("dir/a.py", to: "b.py")
        #expect(document.path == "dir/b.py")
        #expect(files.text(url(project, "dir/b.py")) == "x\n")
        let row = FileTreeRow(id: "dir/b.py", name: "b.py", depth: 1, isFolder: false, isExpanded: false, mark: nil)
        store.requestDelete(row)
        #expect(store.deleteRequest?.closesTabs == true)
        await store.answerDelete(true)
        #expect(files.trashed.withLock { $0 } == [url(project, "dir/b.py").path(percentEncoded: false)])
        #expect(store.tabs.isEmpty)
    }

    @Test("Closing tabs picks the neighbour; Go to definition history walks back")
    func tabs() async {
        let (store, project) = await makeStore()
        for name in ["a.py", "b.py", "c.py"] { files.put(url(project, name), "\(name)\n") }
        let first = store.open("a.py", in: project.main.path)
        let second = store.open("b.py", in: project.main.path)
        store.open("c.py", in: project.main.path)
        store.activate(second)
        store.closeActiveTab()
        #expect(store.tabs.map(\.path) == ["a.py", "c.py"])
        #expect(store.active?.path == "c.py")
        store.jump(
            to: EditorLocation(copy: project.main.path, path: "a.py", position: BufferPosition(line: 0, column: 0)),
            from: store.currentLocation
        )
        #expect(store.active === first)
        store.navigate(back: true)
        #expect(store.active?.path == "c.py")
    }
}

import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

extension String {
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}

@MainActor
@Suite("Files tree read from disk")
struct DiskTreeTests {
    let files = FakeProjectFiles()

    private func makeStore(git: Bool = true) async -> (FilesStore, ProjectStore) {
        let harness = Harness(repository: FakeRepository(isGit: git))
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        return (store, project)
    }

    /// Puts files on the fake disk; `ignored` are the entries git would report.
    private func disk(_ project: ProjectStore, _ paths: [String], ignored: [String] = []) {
        for path in paths { files.put(project.main.path.appending(path: path), "x\n") }
        files.ignored.withLock { $0 = ignored }
    }

    private func row(_ store: FilesStore, _ path: String) -> FileTreeRow? {
        store.rows.first { $0.path == path }
    }

    @Test("Opening a folder reads it from disk, a level at a time; an ignored folder opens like any other")
    func opensLevelByLevel() async throws {
        let (store, project) = await makeStore()
        store.toggleExcludedShown()
        disk(project, ["vendor/autoload.php", "vendor/laravel/framework/src.php", "app.php"], ignored: ["vendor/"])
        await store.refresh(project.main.path)
        #expect(store.rows.map(\.name) == ["vendor", "app.php"])
        #expect(row(store, "vendor")?.mark == .ignored)

        store.toggle(try #require(row(store, "vendor")))
        #expect(await eventually { row(store, "vendor/autoload.php") != nil })
        #expect(row(store, "vendor/laravel")?.mark == .ignored)
        #expect(row(store, "vendor/laravel/framework") == nil)
        // The read is per folder: the closed subfolder was not read.
        #expect(store.listings[project.main.path]?.contents["vendor/laravel"] == nil)
    }

    @Test("A folder holding one folder opens it too, as one row")
    func chainOpens() async throws {
        let (store, project) = await makeStore()
        disk(project, ["Sources/Drakkar/App.swift", "Sources/Drakkar/Pane.swift", "README.md"])
        await store.refresh(project.main.path)
        store.toggle(try #require(row(store, "Sources")))
        #expect(
            await eventually { store.rows.map(\.name) == ["Sources/Drakkar", "App.swift", "Pane.swift", "README.md"] }
        )
        #expect(row(store, "Sources/Drakkar")?.isExpanded == true)
        store.toggle(try #require(row(store, "Sources/Drakkar")))
        #expect(store.expanded[project.main.path]?.isEmpty == true)
        #expect(store.rows.map(\.name) == ["Sources/Drakkar", "README.md"])
    }

    @Test("A slow first read shows Loading… until the contents arrive; a quick one never does")
    func loading() async throws {
        let (store, project) = await makeStore()
        store.toggleExcludedShown()
        disk(project, ["node_modules/x/index.js", "a.js"], ignored: ["node_modules/"])
        await store.refresh(project.main.path)
        files.entriesHeld.withLock { $0 = true }
        store.toggle(try #require(row(store, "node_modules")))
        #expect(store.treeListings.loadingFolders[project.main.path]?.contains("node_modules") != true)
        #expect(
            await eventually { store.treeListings.loadingFolders[project.main.path]?.contains("node_modules") == true }
        )
        files.entriesHeld.withLock { $0 = false }
        #expect(await eventually { row(store, "node_modules/x") != nil })
        #expect(store.treeListings.loadingFolders[project.main.path]?.isEmpty != false)
    }

    @Test("A change on disk reads the open folders it touched; a closed folder is read when it opens")
    func followsDisk() async throws {
        let (store, project) = await makeStore()
        let copy = project.main.path
        disk(project, ["src/a.py", "docs/a.md"])
        store.expanded[copy] = ["src"]
        await store.refresh(copy)
        let reads = files.folderReads.withLock { $0 }

        disk(project, ["src/b.py", "docs/b.md"])
        await store.refresh(copy, change: .folders(["src", "docs"]))
        #expect(row(store, "src/b.py") != nil)
        // Only the shown folder was read: docs is closed.
        #expect(files.folderReads.withLock { $0 } == reads + 1)
        #expect(store.listings[copy]?.contents["docs"] == nil)

        store.toggle(try #require(row(store, "docs")))
        #expect(await eventually { row(store, "docs/b.md") != nil })
    }

    @Test("Events become the folders to read: a new item's folder and the one above it")
    func eventFolders() async {
        let root = URL(filePath: "/tmp/drakkar-tree-events", directoryHint: .isDirectory)
        let events = [
            FileEvent(path: "/tmp/drakkar-tree-events/src/a.py", flags: .modified),
            FileEvent(path: "/tmp/drakkar-tree-events/new", flags: [.created, .isDirectory]),
            FileEvent(path: "/tmp/drakkar-tree-events/lib/util/b.py", flags: .created),
        ]
        let affected = await TreeListings.affected(by: events, documents: [], copies: [root])
        // `lib` reads whether `util` holds anything now.
        #expect(affected.copies[root] == .folders(["src", "", "new", "lib/util", "lib"]))
        let rescan = await TreeListings.affected(
            by: [FileEvent(path: "/tmp/drakkar-tree-events", flags: .mustRescan)],
            documents: [],
            copies: [root]
        )
        #expect(rescan.copies[root] == .all)
    }

    @Test("A server's events count by its paths as written: a link this Mac has at the same path leads nowhere")
    func serverPathsAsWritten() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "drakkar-server-paths-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appending(path: "copy", directoryHint: .isDirectory)
        let elsewhere = base.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        // This Mac's own link where the server has a folder.
        try FileManager.default.createSymbolicLink(at: root.appending(path: "src"), withDestinationURL: elsewhere)
        try Data("print()".utf8).write(to: elsewhere.appending(path: "a.py"))
        let event = FileEvent(path: root.appending(path: "src/a.py").path(percentEncoded: false), flags: .modified)

        let onServer = await TreeListings.affected(by: [event], documents: [], copies: [root], onThisMac: false)
        let onThisMac = await TreeListings.affected(by: [event], documents: [], copies: [root], onThisMac: true)

        #expect(onServer.copies[root] != nil)
        #expect(onThisMac.copies[root] == nil)
    }

    @Test("A file removed under /var is matched by FSEvents' /private/var path, and the root stays /")
    func removedFileByRealPath() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "drakkar-real-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appending(path: "copy", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let real = PathKey.real(root)
        try #require(real.hasPrefix("/private/") && !PathKey.plain(root).hasPrefix("/private/"))
        let gone = (id: UUID(), path: root.appending(path: "gone.py").path(percentEncoded: false))
        let event = FileEvent(path: real + "/gone.py", flags: .removed)

        let affected = await TreeListings.affected(by: [event], documents: [gone], copies: [root])

        #expect(affected.documents == [gone.id])
        #expect(affected.copies[root] == .folders([""]))
        #expect(FilesStore.normalized("/", onThisMac: true) == "/")
        #expect(FilesStore.normalized("/", onThisMac: false) == "/")
    }

    @Test("A folder renamed or removed touches the open files inside it, not those beside it")
    func movedFolderTouchesTabs() async {
        let root = URL(filePath: "/tmp/drakkar-tree-moves", directoryHint: .isDirectory)
        let inside = (id: UUID(), path: "/tmp/drakkar-tree-moves/src/deep/a.py")
        let beside = (id: UUID(), path: "/tmp/drakkar-tree-moves/srcs/b.py")
        let renamed = await TreeListings.affected(
            by: [
                FileEvent(path: "/tmp/drakkar-tree-moves/src", flags: [.renamed, .isDirectory]),
                FileEvent(path: "/tmp/drakkar-tree-moves/lib", flags: [.renamed, .isDirectory]),
            ],
            documents: [inside, beside],
            copies: [root]
        )
        #expect(renamed.documents == [inside.id])
        let modified = await TreeListings.affected(
            by: [FileEvent(path: "/tmp/drakkar-tree-moves/src", flags: [.modified, .isDirectory])],
            documents: [inside],
            copies: [root]
        )
        #expect(modified.documents.isEmpty)
    }

    @Test("The eye shows excluded folders in the shown copy only, while Drakkar runs; ignored files show anyway")
    func eye() async throws {
        let (store, project) = await makeStore()
        disk(project, [".env", "app.py", "node_modules/x.js"], ignored: [".env", "node_modules/"])
        await store.refresh(project.main.path)
        #expect(!store.showsExcluded)
        #expect(store.rows.map(\.name) == [".env", "app.py"])
        store.toggleExcludedShown()
        #expect(store.showsExcluded)
        #expect(store.rows.map(\.name) == ["node_modules", ".env", "app.py"])
        #expect(!store.showsExcluded(in: project.main.path.appending(path: "other")))
        store.toggleExcludedShown()
        #expect(store.rows.count == 2)
    }

    @Test("A folder that cannot be read opens to a note; an empty one has no row")
    func unreadableAndEmpty() async throws {
        let (store, project) = await makeStore()
        let copy = project.main.path
        let key = { (url: URL) in url.path(percentEncoded: false).trimmingSuffix("/") }
        disk(project, ["private/secret.txt", "app.py"])
        files.folders.withLock {
            $0[key(copy.appending(path: "empty"))] = []
            $0[key(copy)] = [
                FolderEntry(name: "private", isFolder: true), FolderEntry(name: "empty", isFolder: true),
                FolderEntry(name: "app.py", isFolder: false),
            ]
        }
        files.unreadable.withLock { $0 = [key(copy.appending(path: "private"))] }
        await store.refresh(copy)
        store.toggle(try #require(row(store, "private")))
        #expect(await eventually { row(store, "private")?.isUnreadable == true })
        #expect(row(store, "empty") == nil)
        #expect(store.folds(of: store.rows).canExpand == false)
    }

    @Test("Without git: Changes is unavailable and tool folders count as ignored")
    func plainFolder() async throws {
        let (store, project) = await makeStore(git: false)
        store.toggleExcludedShown()
        disk(project, ["node_modules/x.js", "index.html"], ignored: ["node_modules/"])
        await store.refresh(project.main.path)
        store.filter = .changes
        #expect(store.shownFilter == .project)
        #expect(row(store, "node_modules")?.mark == .ignored)
        #expect(row(store, "index.html")?.mark == nil)
    }

    @Test("The ignored files are read once the copy is listed; Include excluded reads them again either way")
    func includeExcluded() async {
        let (store, project) = await makeStore()
        let copy = project.main.path
        disk(project, ["app.py", ".claude/notes.md", ".venv/lib/conn.py"], ignored: [".claude/", ".venv/"])
        files.ignoredList.withLock { $0 = [".claude/notes.md"] }
        await store.refresh(copy)
        #expect(await eventually { store.ignoredFiles[copy] == [".claude/notes.md"] })
        #expect(files.ignoredReads.withLock { $0 } == [false])
        // Listed again with the same ignored entries, the copy keeps its list.
        await store.refresh(copy)
        files.ignoredList.withLock { $0 = [".claude/notes.md", ".venv/lib/conn.py"] }
        store.setQuickOpenIncludesExcluded(true, in: copy)
        #expect(await eventually { store.ignoredFiles[copy]?.count == 2 })
        store.setQuickOpenIncludesExcluded(false, in: copy)
        #expect(!store.quickOpenIncludesExcluded)
        #expect(await eventually { files.ignoredReads.withLock { $0 } == [false, true, false] })
        #expect(store.isIgnored(".venv/lib/conn.py", in: copy))
    }

    @Test("Expand all stays on while an ignored folder opened by hand has a closed subfolder")
    func expandAllAfterHandOpened() async throws {
        let (store, project) = await makeStore()
        let copy = project.main.path
        disk(project, ["app.py", ".claude/skills/feature/SKILL.md"], ignored: [".claude/"])
        files.ignoredList.withLock { $0 = [".claude/skills/feature/SKILL.md"] }
        await store.refresh(copy)
        store.toggle(try #require(row(store, ".claude")))
        #expect(await eventually { row(store, ".claude/skills") != nil && store.ignoredFiles[copy] != nil })
        #expect(store.folds(of: store.rows).canExpand)
    }

    @Test("Expand all waits for the list of ignored files a new listing reads again, then opens their subfolders")
    func expandAllWhileIgnoredReadReplaced() async {
        let (store, project) = await makeStore()
        let copy = project.main.path
        // Only on disk, not in git's list: their folders come from the list of ignored files alone.
        let ignored = [".claude/settings.json", ".claude/skills/feature/SKILL.md", ".claude/skills/README.md"]
        disk(project, ["app.py"], ignored: [".claude/"])
        files.folders.withLock {
            $0[copy.path(percentEncoded: false).trimmingSuffix("/")] = [
                FolderEntry(name: ".claude", isFolder: true), FolderEntry(name: "app.py", isFolder: false),
            ]
        }
        files.ignoredList.withLock { $0 = ignored }
        files.ignoredHeld.withLock { $0 = true }
        await store.refresh(copy)
        store.expandAll()
        // Listed again with another ignored entry while the read runs: the read starts over.
        files.ignored.withLock { $0 = [".claude/", ".env"] }
        await store.refresh(copy)
        #expect(await eventually { files.ignoredReads.withLock { $0.count } == 2 })
        files.ignoredHeld.withLock { $0 = false }
        #expect(await eventually { store.ignoredFiles[copy] != nil })
        #expect(await eventually { store.expanded[copy] == [".claude", ".claude/skills", ".claude/skills/feature"] })
    }
}

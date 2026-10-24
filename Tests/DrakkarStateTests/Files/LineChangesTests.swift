import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Gutter change bars")
struct LineChangesTests {
    private let base = ChangeBase.text(lines: ["one", "two", "three", "four"], against: "uncommitted")

    @Test("A changed, an added and a removed run, numbered in the buffer as git -U0 numbers them")
    func runs() {
        let summary = LineChanges.summary(base, buffer: "one\nTWO\nthree\nnew\n")
        #expect(
            summary.lines == [
                LineChange(lines: 2...2, kind: .changed),
                LineChange(lines: 4...4, kind: .changed),
            ]
        )
        #expect(summary.additions == 2 && summary.deletions == 2)

        let inserted = LineChanges.summary(base, buffer: "zero\none\ntwo\nthree\nfour\n")
        #expect(inserted.lines == [LineChange(lines: 1...1, kind: .added)])

        let removed = LineChanges.summary(base, buffer: "one\nfour\n")
        #expect(removed.lines == [LineChange(lines: 2...2, kind: .removed)])
        #expect(removed.deletions == 2 && removed.additions == 0)

        #expect(LineChanges.summary(base, buffer: "one\ntwo\nthree\nfour\n").lines.isEmpty)
    }

    @Test("A file the revision lacks is all new; an untracked one counts its lines without bars")
    func newFiles() {
        let absent = LineChanges.summary(.text(lines: [], against: "uncommitted"), buffer: "a\nb\n")
        #expect(absent.lines == [LineChange(lines: 1...2, kind: .added)] && absent.additions == 2)

        let untracked = LineChanges.summary(.untracked, buffer: "a\nb\nc")
        #expect(untracked.isNew && untracked.additions == 3 && untracked.lines.isEmpty)
    }

    @Test("Only the newest ticket publishes; an earlier run is stale")
    func latestWins() {
        var gate = LatestWins()
        let first = gate.start()
        let second = gate.start()
        #expect(!gate.isNewest(first))
        #expect(gate.isNewest(second))
    }

    @Test("Typing moves the bars against the base read once at open, with no save or git run")
    func followsTyping() async {
        let harness = Harness()
        let files = FakeProjectFiles()
        harness.git.repository.withLock { $0.blobs = ["a.py": "one\ntwo\nthree\n"] }
        // Autosave would write the buffer once its delay passes, which a loaded machine reaches before the
        // checks: the bars must come from the buffer, not from a save.
        harness.settings.current.withLock { $0.autosave = false }
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        let url = project.main.path.appending(path: "a.py")
        files.put(url, "one\ntwo\nthree\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.changes?.against == "uncommitted" })
        #expect(document.changes?.lines.isEmpty == true)
        let reads = harness.git.repository.withLock { $0.blobReads }

        store.edited(document, text: "one\nTWO\nthree\n")
        store.edited(document, text: "one\nTWO\nthree\nfour\n")
        #expect(await eventually { document.changes?.additions == 2 })
        #expect(
            document.changes?.lines == [
                LineChange(lines: 2...2, kind: .changed),
                LineChange(lines: 4...4, kind: .added),
            ]
        )
        #expect(files.text(url) == "one\ntwo\nthree\n")
        #expect(harness.git.repository.withLock { $0.blobReads } == reads)

        // A stale run started before the last edit must not bring back its older bars.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(document.changes?.additions == 2)
    }

    @Test("An ignored file compares with nothing: no count and no bars, even when HEAD lacks it")
    func ignoredFileHasNoChanges() async {
        let harness = Harness()
        let files = FakeProjectFiles()
        harness.settings.current.withLock { $0.autosave = false }
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        files.put(project.main.path.appending(path: "vendor/a.php"), "one\ntwo\n")
        files.ignored.withLock { $0 = ["vendor/"] }
        await store.refresh(project.main.path)

        let ignored = store.open("vendor/a.php", in: project.main.path)
        #expect(await eventually { ignored.changeBase == .ignored })
        store.edited(ignored, text: "one\ntwo\nthree\n")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(ignored.changes == nil)
    }

    @Test("A refresh of the tree reads a tab's base again only when the commit moves; a rewrite lists no files")
    func refreshKeepsBase() async throws {
        let harness = Harness()
        let files = FakeProjectFiles()
        harness.git.repository.withLock { $0.blobs = ["a.py": "one\n"] }
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        let copy = project.main.path
        files.put(copy.appending(path: "a.py"), "one\n")
        await store.refresh(copy)
        let document = store.open("a.py", in: copy)
        try #require(await eventually { document.changes?.against == "uncommitted" })
        let reads = harness.git.repository.withLock { $0.blobReads }
        // The base read at open counts for the tree: its next refresh, on the same commit, reads none.
        await store.refresh(copy)
        #expect(harness.git.repository.withLock { $0.blobReads } == reads)
        let lists = files.lists.withLock { $0 }

        await store.refresh(copy, names: false)
        #expect(harness.git.repository.withLock { $0.blobReads } == reads)
        #expect(files.lists.withLock { $0 } == lists)

        harness.git.repository.withLock {
            $0.head = "def"
            $0.blobs = ["a.py": "one\ntwo\n"]
        }
        await store.refresh(copy, names: false)
        #expect(harness.git.repository.withLock { $0.blobReads } == reads + 1)
        #expect(document.changes?.deletions == 1)
        withExtendedLifetime(harness) {}
    }

    @Test("A workspace tab compares with the new fork point once the main checkout's commit moves")
    func mainMoveReadsWorkspaceBase() async throws {
        let harness = Harness()
        let files = FakeProjectFiles()
        harness.git.repository.withLock {
            $0.blobs = ["a.py": "one\n"]
            $0.mergeBase = "fork"
        }
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        let copy = harness.root.appending(path: ".worktrees/ws-1/", directoryHint: .isDirectory)
        project.workspaces.append(WorkspaceModel(path: copy, isMain: false, branch: "ws-1", folderName: "ws-1"))
        harness.git.repository.withLock { $0.heads["ws-1"] = "ws" }
        files.put(copy.appending(path: "a.py"), "one\n")
        await store.refresh(project.main.path)
        await store.refresh(copy)
        let document = store.open("a.py", in: copy)
        try #require(await eventually { document.changes != nil && document.changeBaseCommits != nil })
        let reads = harness.git.repository.withLock { $0.blobReads }

        harness.git.repository.withLock {
            $0.head = "def"
            $0.mergeBase = "fork2"
            $0.blobs = ["a.py": "one\ntwo\n"]
        }
        // The workspace refreshes first, while the main listing still has the old commit.
        await store.refresh(copy, names: false)
        #expect(harness.git.repository.withLock { $0.blobReads } == reads)
        await store.refresh(project.main.path, names: false)
        #expect(harness.git.repository.withLock { $0.blobReads } == reads + 1)
        #expect(document.changes?.deletions == 1)
        withExtendedLifetime(harness) {}
    }

    @Test("Only a rewrite of a file that was there leaves git's file lists alone")
    func eventsThatChangeNames() {
        #expect(!FilesStore.changesNames("src/a.py", flags: .modified))
        #expect(FilesStore.changesNames("src/a.py", flags: [.created, .modified]))
        #expect(FilesStore.changesNames("src/a.py", flags: .renamed))
        #expect(FilesStore.changesNames("src/a.py", flags: .removed))
        #expect(FilesStore.changesNames("src/.gitignore", flags: .modified))
        #expect(FilesStore.changesNames(".git/index", flags: .modified))
        #expect(FilesStore.changesNames("src/a.py", flags: []))
    }
}

import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Merge… on a file a merge or rebase stopped on, from Files and Commit")
struct ConflictMergeTests {
    private let stop = GitOperation(
        kind: .rebase(step: 2, total: 5),
        branch: "main",
        incoming: "origin/main",
        incomingCommit: "onto",
        origHead: "start",
        headName: "refs/heads/main",
        replayed: ReplayedCommit(hash: "a1b2c3d4e5", subject: "Retry attach"),
        unmergedPaths: ["a.py"],
        conflictedPaths: ["a.py"]
    )
    /// The rebased branch's commit changed two, four and six; what it is replayed onto changed two and six.
    private let base = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n"
    private let onto = "one\nTWO-o\nthree\nfour\nfive\nSIX-o\nseven\n"
    private let commit = "one\nTWO-c\nthree\nfour-c\nfive\nSIX-c\nseven\n"
    private let marked =
        "one\n<<<<<<< HEAD\nTWO-o\n=======\nTWO-c\n>>>>>>> a1b2c3d (Retry attach)\nthree\nfour-c\nfive\n"
        + "<<<<<<< HEAD\nSIX-o\n=======\nSIX-c\n>>>>>>> a1b2c3d (Retry attach)\nseven\n"

    private let harness = Harness(repository: FakeRepository(changes: 0, unmerged: ["a.py"]))
    private let files = FakeProjectFiles()

    /// Opens `path` holding the markers while the rebase is stopped on `a.py`; git's ours (stage 2) is what
    /// the rebase replays onto, its theirs (stage 3) the branch's commit.
    private func open(_ path: String = "a.py", stages: [Int: [String: String]]? = nil) async
        -> (FilesStore, EditorDocument)
    {
        harness.git.repository.withLock {
            $0.operation = stop
            $0.stageBlobs = stages ?? [1: ["a.py": base], 2: ["a.py": onto], 3: ["a.py": commit]]
        }
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        files.put(project.main.path.appending(path: path), marked)
        let document = store.open(path, in: project.main.path)
        #expect(await eventually { document.content == .text })
        await store.refresh(project.main.path)
        return (store, document)
    }

    private var calls: [String] { harness.git.repository.withLock { $0.operationCalls } }

    @Test("A file git could not merge shows its conflict regions while they last")
    func regionsFollowTheBuffer() async {
        let (store, document) = await open()
        #expect(document.conflictStarts == [1, 9])
        store.edited(document, text: "one\nTWO-o\nthree\n")
        #expect(document.conflictStarts.isEmpty)
        store.edited(document, text: marked)
        #expect(document.conflictStarts == [1, 9])
    }

    @Test("A file with markers that git did not stop on shows none and opens no Merge…")
    func onlyUnmergedFiles() async {
        let (store, document) = await open("notes.md")
        #expect(document.conflictStarts.isEmpty)
        #expect(store.conflictOperation(of: document) == nil)
        #expect(await store.openConflictMerge(document) == nil)
    }

    @Test("Merge… puts the branch's commit on the left and what the rebase replays onto on the right")
    func sidesOfARebase() async throws {
        let (store, document) = await open()
        let merge = try #require(await store.openConflictMerge(document))
        #expect(merge.input.base == base.split(separator: "\n").map(String.init))
        #expect(merge.input.left == commit.split(separator: "\n").map(String.init))
        #expect(merge.input.right == onto.split(separator: "\n").map(String.init))
        #expect(merge.left == .init(name: "main", role: "commit 2 of 5"))
        #expect(merge.right == .init(name: "origin/main", role: "onto"))
        #expect(merge.result == "main after the rebase")
        #expect(merge.operation == stop)
    }

    @Test("A merge keeps HEAD on the left and the incoming branch on the right")
    func sidesOfAMerge() async throws {
        var merging = stop
        merging.kind = .merge
        merging.replayed = nil
        harness.git.repository.withLock { $0.operation = merging }
        let project = await harness.open()
        harness.git.repository.withLock {
            $0.operation = merging
            $0.stageBlobs = [1: ["a.py": base], 2: ["a.py": onto], 3: ["a.py": commit]]
        }
        let merge = try await project.conflictMerge("a.py", of: merging, in: project.main.path)
        #expect(merge.input.left.contains("TWO-o"))
        #expect(merge.input.right.contains("TWO-c"))
        #expect(merge.left == .init(name: "main", role: "current"))
        #expect(merge.right == .init(name: "origin/main", role: "incoming"))
    }

    @Test("Apply writes the result with the file's line endings and byte order mark, stages it, and the bar goes")
    func applyKeepsTheFormat() async throws {
        let (store, document) = await open(
            stages: [
                1: ["a.py": "one\r\ntwo\r\n"],
                2: ["a.py": "one\r\nonto\r\n"],
                3: ["a.py": "\u{FEFF}one\r\ncommit\r\n"],
            ]
        )
        let merge = try #require(await store.openConflictMerge(document))
        #expect(merge.input.format.lineEnding == .crlf)
        #expect(merge.input.format.hasByteOrderMark)
        await store.applyConflictMerge(merge, text: "one\ncommit\nonto")
        #expect(calls.last == "resolve a.py")
        let written = harness.git.repository.withLock { $0.resolvedContents["a.py"] }
        #expect(written == Data([0xEF, 0xBB, 0xBF]) + Data("one\r\ncommit\r\nonto\r\n".utf8))
        #expect(store.conflictOperation(of: document) == nil)
        #expect(document.conflictStarts.isEmpty)
    }

    @Test("Edits still in the buffer go to disk before Merge… reads the file's versions")
    func savesFirst() async throws {
        let (store, document) = await open()
        let edited = marked + "eight\n"
        store.edited(document, text: edited)
        #expect(document.isDirty)
        _ = try #require(await store.openConflictMerge(document))
        #expect(!document.isDirty)
        #expect(files.text(document.url) == edited)
    }

    @Test("A side without text opens no Merge…, and says why")
    func binaryRefused() async throws {
        let (store, document) = await open(
            stages: [1: ["a.py": base], 2: ["a.py": "bin\u{0}ary"], 3: ["a.py": commit]]
        )
        #expect(await store.openConflictMerge(document) == nil)
        #expect(
            store.project?.notice == .failure(title: "Merge… not opened", detail: "a.py is not text Merge… can open.")
        )
    }

    @Test("Apply after the stop moved on resolves nothing and says why")
    func stopMovedOn() async throws {
        let (store, document) = await open()
        let merge = try #require(await store.openConflictMerge(document))
        var next = stop
        next.kind = .rebase(step: 3, total: 5)
        harness.git.repository.withLock { $0.operation = next }
        await store.applyConflictMerge(merge, text: commit)
        #expect(harness.git.repository.withLock { $0.resolvedContents.isEmpty })
        guard case .failure(let title, _) = store.project?.notice else {
            Issue.record("expected a notice, got \(String(describing: store.project?.notice))")
            return
        }
        #expect(title == "Not resolved")
    }

    @Test("Apply over a file changed on disk since Merge… opened, as by its agent, writes nothing and says why")
    func changedOnDisk() async throws {
        harness.git.repository.withLock { $0.workTree["a.py"] = Data(marked.utf8) }
        let (store, document) = await open()
        let merge = try #require(await store.openConflictMerge(document))
        #expect(merge.input.onDisk == Data(marked.utf8))
        harness.git.repository.withLock { $0.workTree["a.py"] = Data("the agent's edit\n".utf8) }
        await store.applyConflictMerge(merge, text: commit)
        #expect(harness.git.repository.withLock { $0.resolvedContents.isEmpty })
        #expect(harness.git.repository.withLock { $0.workTree["a.py"] } == Data("the agent's edit\n".utf8))
        #expect(
            store.project?.notice
                == .failure(
                    title: "Not resolved",
                    detail: "a.py changed on disk since Merge… opened, so nothing was written. Open Merge… again."
                )
        )
        #expect(store.conflictOperation(of: document) != nil)
    }

    // MARK: - Commit

    @Test("Commit's Resolve… opens Merge… on a text conflict only, and Apply reads the window again")
    func commitResolve() async throws {
        var stopped = stop
        stopped.unmergedPaths = ["a.py", "logo.png"]
        stopped.conflictedPaths = ["a.py", "logo.png"]
        stopped.terminalPaths = ["logo.png"]
        harness.git.repository.withLock {
            $0.unmerged = ["a.py", "logo.png"]
            $0.operation = stopped
            $0.stageBlobs = [1: ["a.py": base], 2: ["a.py": onto], 3: ["a.py": commit]]
        }
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: "fix")
        await store.load()
        #expect(store.opensMerge("a.py"))
        #expect(!store.opensMerge("logo.png"))
        #expect(await store.openMerge("logo.png") == nil)
        let merge = try #require(await store.openMerge("a.py"))
        #expect(merge.input.left.contains("TWO-c"))
        await store.applyMerge(merge, text: commit)
        #expect(calls.last == "resolve a.py")
        #expect(store.error == nil)
        #expect(store.operation?.conflictedPaths == ["logo.png"])
        #expect(!store.opensMerge("a.py"))
    }

    @Test("Commit's Apply over a file changed on disk since Merge… opened writes nothing; the reason shows")
    func commitChangedOnDisk() async throws {
        harness.git.repository.withLock {
            $0.unmerged = ["a.py"]
            $0.operation = stop
            $0.stageBlobs = [1: ["a.py": base], 2: ["a.py": onto], 3: ["a.py": commit]]
            $0.workTree["a.py"] = Data(marked.utf8)
        }
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: "fix")
        await store.load()
        let merge = try #require(await store.openMerge("a.py"))
        harness.git.repository.withLock { $0.workTree["a.py"] = Data("the agent's edit\n".utf8) }
        await store.applyMerge(merge, text: commit)
        #expect(harness.git.repository.withLock { $0.resolvedContents.isEmpty })
        #expect(store.error == "a.py changed on disk since Merge… opened, so nothing was written. Open Merge… again.")
        #expect(store.opensMerge("a.py"))
    }
}

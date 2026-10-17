import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Compare HEAD | incoming")
struct ConflictComparisonTests {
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
    /// HEAD changed two, four and six; the incoming commit two and six: two conflicts, one change of HEAD's.
    private let base = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n"
    private let head = "one\nTWO-h\nthree\nfour-h\nfive\nSIX-h\nseven\n"
    private let incoming = "one\nTWO-i\nthree\nfour\nfive\nSIX-i\nseven\n"
    private let marked =
        "one\n<<<<<<< HEAD\nTWO-h\n=======\nTWO-i\n>>>>>>> a1b2c3d (Retry attach)\nthree\nfour-h\nfive\n"
        + "<<<<<<< HEAD\nSIX-h\n=======\nSIX-i\n>>>>>>> a1b2c3d (Retry attach)\nseven\n"

    private let harness = Harness(repository: FakeRepository(changes: 0, unmerged: ["a.py"]))

    /// Opens `path` holding the markers while the rebase is stopped on `a.py`.
    private func open(_ path: String = "a.py") async -> (FilesStore, EditorDocument) {
        harness.git.repository.withLock {
            $0.operation = stop
            $0.stageBlobs = [1: ["a.py": base], 2: ["a.py": head], 3: ["a.py": incoming]]
        }
        let files = FakeProjectFiles()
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

    @Test("A file git could not merge shows its conflict regions while they last")
    func regionsFollowTheBuffer() async {
        let (store, document) = await open()
        #expect(document.conflictStarts == [1, 9])
        store.edited(document, text: "one\nTWO-h\nthree\n")
        #expect(document.conflictStarts.isEmpty)
        store.edited(document, text: marked)
        #expect(document.conflictStarts == [1, 9])
    }

    @Test("A file with markers that git did not stop on shows none")
    func onlyUnmergedFiles() async {
        let (store, document) = await open("notes.md")
        #expect(document.conflictStarts.isEmpty)
        #expect(store.conflictOperation(of: document) == nil)
        await store.compareConflicts(document)
        #expect(document.conflictComparison == nil)
    }

    @Test("The comparison puts HEAD's stage beside the incoming one; only places both changed are conflicts")
    func comparison() async throws {
        let (store, document) = await open()
        await store.compareConflicts(document)
        let comparison = try #require(document.conflictComparison)
        #expect(comparison.operation == stop)
        #expect(comparison.merge.differences.count == 3)
        #expect(comparison.conflicts == [0, 2])
        #expect(comparison.current == 0)
        #expect(comparison.merge.differences[0].mine == ["TWO-h"])
        #expect(comparison.merge.differences[0].theirs == ["TWO-i"])
        #expect(comparison.merge.differences[1].origin == .mine)

        store.moveConflict(by: 1, in: document)
        #expect(document.conflictComparison?.current == 1)
        store.moveConflict(by: 1, in: document)
        #expect(document.conflictComparison?.current == 0)
        store.moveConflict(by: -1, in: document)

        store.closeConflictComparison(document)
        #expect(document.conflictComparison == nil)
        #expect(document.reveal?.place == .line(10, column: 0, length: 0))
    }

    @Test("The comparison closes once the stop is over")
    func closesWithTheStop() async {
        let (store, document) = await open()
        await store.compareConflicts(document)
        #expect(document.conflictComparison != nil)
        harness.git.repository.withLock {
            $0.operation = nil
            $0.unmerged = []
        }
        await store.refresh(document.copy)
        #expect(document.conflictComparison == nil)
        #expect(document.conflictStarts.isEmpty)
    }

    @Test("The comparison closes once the file has no text to resolve")
    func closesWithoutText() async {
        let (store, document) = await open()
        await store.compareConflicts(document)
        #expect(document.conflictComparison != nil)
        document.content = .unreadable("a.py is not on disk")
        #expect(document.conflictComparison == nil)
    }

    @Test("The bars and the side titles say what stopped and what each side holds, as the board writes it")
    func texts() {
        #expect(
            OperationText.fileBar(stop, conflicts: 2) == "Rebase stopped at commit 2 of 5 · 2 conflicts in this file"
        )
        let bar = OperationText.compareBar(stop, conflicts: 1)
        #expect(
            bar.lead + bar.incoming + bar.tail
                == "Rebase onto origin/main stopped at commit 2 of 5 · 1 conflict in this file"
        )
        #expect(OperationText.compareHead(stop) == .init(title: "HEAD", note: "(origin/main + commit 1)"))
        #expect(
            OperationText.compareIncoming(stop)
                == .init(title: "Incoming", hash: "a1b2c3d", note: "(commit 2 of 5: Retry attach)")
        )

        var merge = stop
        merge.kind = .merge
        merge.replayed = nil
        #expect(OperationText.fileBar(merge, conflicts: 1) == "Merge in progress · 1 conflict in this file")
        #expect(OperationText.compareHead(merge) == .init(title: "HEAD", note: "(main)"))
        #expect(OperationText.compareIncoming(merge) == .init(title: "Incoming", note: "(origin/main)"))
        var later = stop
        later.kind = .rebase(step: 4, total: 5)
        #expect(OperationText.compareHead(later).note == "(origin/main + commits 1–3)")
    }
}

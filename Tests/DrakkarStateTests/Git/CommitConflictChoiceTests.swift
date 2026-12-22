import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Commit: Resolve conflict on a conflict no edit of the file resolves")
struct CommitConflictChoiceTests {
    private let merge = GitOperation(
        kind: .merge,
        branch: "main",
        incoming: "feature/pty",
        incomingCommit: "abc",
        unmergedPaths: ["daemon/helper.py", "assets/Drakkar.icns", "docs/CHANGELOG.md", "l", "l~HEAD", "a.py"],
        conflictedPaths: ["daemon/helper.py", "assets/Drakkar.icns", "docs/CHANGELOG.md", "l", "l~HEAD", "a.py"],
        terminalPaths: ["daemon/helper.py", "assets/Drakkar.icns", "docs/CHANGELOG.md", "l", "l~HEAD"],
        conflictKinds: [
            "daemon/helper.py": .deletedOnOneSide(.branch),
            "assets/Drakkar.icns": .whole,
            "docs/CHANGELOG.md": .unmarkedText,
            "l": .fileAgainstLink(name: "l", fileSide: .branch),
            "l~HEAD": .fileAgainstLink(name: "l", fileSide: .branch),
        ]
    )

    private let harness: Harness

    init() {
        harness = Harness(repository: FakeRepository(changes: 0, unmerged: merge.unmergedPaths, operation: merge))
    }

    private var calls: [String] { harness.git.repository.withLock { $0.operationCalls } }

    private func opened() async -> CommitStore {
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: "fix")
        await store.load()
        return store
    }

    @Test("Resolve… names the choices of each kind; text without markers opens Merge…, the rest Resolve conflict")
    func hints() async {
        let store = await opened()
        #expect(
            store.resolveHints == [
                "daemon/helper.py": "Keep or delete it",
                "assets/Drakkar.icns": "Choose a side",
                "docs/CHANGELOG.md": "Open in Merge…",
                "l": "Keep the file or the link",
                "l~HEAD": "Keep the file or the link",
                "a.py": "Opens Merge…: both versions beside the result",
            ]
        )
        #expect(store.opensMerge("docs/CHANGELOG.md"))
        #expect(store.opensMerge("a.py"))
        #expect(!store.opensMerge("assets/Drakkar.icns"))
        #expect(await store.openConflict("docs/CHANGELOG.md") == nil)
        #expect(await store.openConflict("a.py") == nil)
    }

    @Test("Merge… opens a text file git merged without markers, and no other conflict no edit resolves")
    func mergeOpensUnmarkedText() {
        #expect(ConflictMerge.opens("docs/CHANGELOG.md", of: merge))
        #expect(!ConflictMerge.opens("assets/Drakkar.icns", of: merge))
        #expect(!ConflictMerge.opens("daemon/helper.py", of: merge))
    }

    @Test("A choice that loses nothing resolves the conflict at once, and the window reads the copy again")
    func choiceResolves() async throws {
        let store = await opened()
        let pick = try #require(await store.openConflict("daemon/helper.py"))
        #expect(pick.choices == [.keep, .delete])
        #expect(pick.question(choosing: .delete) == nil)
        await store.resolveConflict(pick, choosing: .delete)
        #expect(calls == ["choose delete daemon/helper.py"])
        #expect(store.error == nil)
        #expect(store.phase == .ready)
        #expect(store.operation?.conflictedPaths.contains("daemon/helper.py") == false)
        #expect(store.resolveHints["daemon/helper.py"] == nil)
    }

    @Test("Either path of a file against a link opens the pair, and its choice resolves both")
    func pairIsOneConflict() async throws {
        let store = await opened()
        let fromLink = try #require(await store.openConflict("l"))
        let fromFile = try #require(await store.openConflict("l~HEAD"))
        #expect(fromLink.details.paths == ["l", "l~HEAD"])
        #expect(fromFile.details == fromLink.details)
        #expect(fromFile.path == "l")
        #expect(fromFile.choices == [.keepFile, .keepLink])
        await store.resolveConflict(fromFile, choosing: .keepLink)
        #expect(calls == ["choose keepLink l,l~HEAD"])
        #expect(store.operation?.conflictedPaths.contains("l") == false)
        #expect(store.operation?.conflictedPaths.contains("l~HEAD") == false)
    }

    @Test("A choice over files changed since the window read them changes nothing, and says why under the message")
    func changedOnDiskRefused() async throws {
        let store = await opened()
        let pick = try #require(await store.openConflict("daemon/helper.py"))
        harness.git.repository.withLock { $0.choiceFailure = .changedOnDisk(path: "daemon/helper.py") }
        await store.resolveConflict(pick, choosing: .keep)
        #expect(calls == ["refused keep"])
        #expect(
            store.error
                == "daemon/helper.py changed on disk since Resolve conflict opened, so nothing was changed. Open it again."
        )
        #expect(store.operation?.conflictedPaths.contains("daemon/helper.py") == true)

        harness.git.repository.withLock { $0.choiceFailure = .holdsRepository(folder: "config") }
        await store.resolveConflict(pick, choosing: .keep)
        #expect(store.error == "config/ holds a git repository: move it out first.")
        harness.git.repository.withLock {
            $0.choiceFailure = .trashFailed(path: "daemon/helper.py", message: "No Trash")
        }
        await store.resolveConflict(pick, choosing: .delete)
        #expect(store.error == "daemon/helper.py could not be moved to the Trash: No Trash")
    }

    @Test("A submodule whose folder stays where it was is told in the project's notice, in plain words")
    func submoduleLeft() async throws {
        var stop = merge
        stop.conflictKinds["assets/Drakkar.icns"] = .submodule
        harness.git.repository.withLock {
            $0.operation = stop
            $0.choiceOutcome = .submoduleLeft(path: "assets/Drakkar.icns", reason: .changed)
        }
        let project = await harness.open()
        let store = CommitStore(project: project, services: .fake, allFiles: false, message: "fix")
        await store.load()
        let pick = try #require(await store.openConflict("assets/Drakkar.icns"))
        #expect(pick.question(choosing: .accept(.incoming)) == nil)
        await store.resolveConflict(pick, choosing: .accept(.incoming))
        #expect(store.error == nil)
        #expect(
            project.notice
                == .done(
                    title: "assets/Drakkar.icns records feature/pty’s commit",
                    detail: "Its folder holds changes or new files, so it stays at the commit it was on."
                )
        )
    }

    // MARK: - The question

    /// A conflict at `path` of `kind` whose work tree holds `object` there.
    private func pick(_ kind: ConflictKind, path: String, onDisk object: String, disk: ConflictDisk? = nil)
        -> ConflictPick
    {
        let entry = UnmergedEntry(
            path: path,
            code: "UU",
            baseObject: "base",
            oursObject: "ours",
            theirsObject: "theirs"
        )
        var onDisk = disk ?? ConflictDisk(workTree: [:])
        onDisk.workTree[path] = IndexEntry(mode: "100644", object: object, stage: 0, path: path)
        return ConflictPick(
            details: ConflictDetails(
                kind: kind,
                entries: [entry],
                branch: .whole(bytes: 21),
                incoming: .whole(bytes: 18),
                onDisk: onDisk
            ),
            operation: merge,
            copy: URL(filePath: "/repo")
        )
    }

    @Test("Only a choice that loses work asks, naming it; Keep never asks")
    func questionOnlyWhenWorkIsLost() {
        let untouched = pick(.deletedOnOneSide(.branch), path: "daemon/helper.py", onDisk: "theirs")
        #expect(untouched.question(choosing: .delete) == nil)
        let edited = pick(.deletedOnOneSide(.branch), path: "daemon/helper.py", onDisk: "edited")
        #expect(edited.question(choosing: .keep) == nil)
        #expect(
            edited.question(choosing: .delete)
                == ConflictQuestion(
                    title: "Delete daemon/helper.py?",
                    lead: "It was changed after the merge stopped. The changes are lost.",
                    button: "Delete"
                )
        )
        let binary = pick(.whole, path: "assets/Drakkar.icns", onDisk: "edited")
        #expect(
            binary.question(choosing: .accept(.branch))
                == ConflictQuestion(
                    title: "Replace assets/Drakkar.icns?",
                    lead: "It was changed after the merge stopped. Accept main writes main’s version over it.",
                    button: "Accept main"
                )
        )
    }

    @Test("Keep file asks before it deletes a folder with files git does not keep, and lists them")
    func folderQuestion() {
        let kind = ConflictKind.fileAgainstFolder(name: "config", fileSide: .branch)
        let clean = pick(kind, path: "config~HEAD", onDisk: "ours")
        #expect(clean.question(choosing: .keepFile) == nil)
        #expect(clean.question(choosing: .keepFolder) == nil)
        let untracked = pick(
            kind,
            path: "config~HEAD",
            onDisk: "ours",
            disk: ConflictDisk(workTree: [:], folderUntracked: ["config/local.toml", "config/cache/session.json"])
        )
        #expect(
            untracked.question(choosing: .keepFile)
                == ConflictQuestion(
                    title: "Delete folder config/?",
                    lead: "It holds files that are not in git. Keep file deletes them with the folder:",
                    files: ["config/cache/session.json", "config/local.toml"],
                    button: "Delete folder"
                )
        )
        let many = pick(
            kind,
            path: "config~HEAD",
            onDisk: "ours",
            disk: ConflictDisk(workTree: [:], folderEdited: (1...12).map { "config/\($0 + 10).toml" })
        )
        let question = many.question(choosing: .keepFile)
        #expect(
            question?.lead == "It holds files changed after the merge stopped. Keep file deletes them with the folder:"
        )
        #expect(question?.files.count == 10)
        #expect(question?.more == "and 2 more files")
    }

    @Test("Resolve conflict names the conflict and what each side holds, as the window writes it")
    func texts() {
        let folder = pick(.fileAgainstFolder(name: "config", fileSide: .branch), path: "config~HEAD", onDisk: "ours")
        #expect(folder.path == "config")
        #expect(
            OperationText.conflictLead(folder.details, of: merge)
                == [
                    .words("main has a file "), .name("config"), .words(", feature/pty a folder "), .name("config/"),
                    .words(". Only one can stay."),
                ]
        )
        #expect(
            OperationText.sideContent(.folder(files: 1), in: folder.details.kind)
                == [.words("folder "), .name("config/"), .words(" · 1 file")]
        )
        #expect(
            OperationText.sideContent(.file(lines: 1, bytes: 12), in: folder.details.kind)
                == [.words("file "), .name("config"), .words(" · 1 line")]
        )
        #expect(OperationText.sideContent(.whole(bytes: 21), in: .whole) == [.words("binary · "), .name("21 B")])
        #expect(
            OperationText.sideContent(
                .commit(hash: "6b1d9510abc", subject: "Drop the legacy socket path"),
                in: .submodule
            )
                == [.words("commit "), .hash("6b1d951"), .words(" Drop the legacy socket path")]
        )
        #expect(
            OperationText.conflictLead(pick(.deletedOnOneSide(.branch), path: "a", onDisk: "x").details, of: merge)
                == [.words("main deleted it; feature/pty changed it.")]
        )
        #expect(
            [ConflictChoice.keep, .delete, .accept(.incoming), .keepFile, .keepFolder, .keepLink].map {
                OperationText.choiceTitle($0, names: OperationText.SideNames(merge))
            } == ["Keep", "Delete", "Accept feature/pty", "Keep file", "Keep folder", "Keep link"]
        )
    }
}

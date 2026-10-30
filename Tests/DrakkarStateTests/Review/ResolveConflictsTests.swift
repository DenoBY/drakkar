import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Synced files whose snapshot, copy and base versions a test sets, by path; it records what Commit and merge
/// writes and writes it the way the real sync does: the choice into the copy, the base's as the agreed one.
final class FakeAgentFiles: AgentFilesSyncing {
    struct State {
        var versions: [String: AgentFileVersions] = [:]
        /// The choices written, in order.
        var written: [[AgentFileResolution]] = []
    }

    let state = Mutex(State())

    func record(of copy: URL) async -> AgentFilesRecord? { nil }

    func check(_ copy: URL, base: AgentFilesBase, mergedTip: String?) async -> AgentFilesCheck {
        copy.lastPathComponent == "fix" ? .unchanged([]) : .notSynced
    }

    func carry(_ direction: AgentFilesDirection, copy: URL, base: AgentFilesBase) async throws(AgentFilesError)
        -> AgentFilesCarry
    {
        AgentFilesCarry(direction: direction)
    }

    func resolve(_ conflict: AgentFileConflict, choice: AgentFileChoice, copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> AgentFilesCarry
    {
        AgentFilesCarry(direction: conflict.direction)
    }

    func joinIntoCopy(_ paths: [String], copy: URL, base: AgentFilesBase) async throws(AgentFilesError)
        -> AgentFilesCarry
    {
        AgentFilesCarry(direction: .toBase)
    }

    func summary(of copy: URL) async -> AgentFilesReading {
        let versions = state.withLock { $0.versions }
        let changes = { (side: KeyPath<AgentFileVersions, Data?>) in
            versions.filter { $0.value[keyPath: side] != $0.value.snapshot }.keys.sorted()
                .map { AgentFileChange(path: $0, kind: .modified) }
        }
        return .read(
            AgentFilesSummary(
                base: copy,
                roots: ["CLAUDE.md"],
                copyChanges: changes(\.copy),
                baseChanges: changes(\.base),
                conflicts: []
            )
        )
    }

    func copyChanges(of copy: URL) async throws(AgentFilesError) -> [AgentFileChange]? { [] }

    func versions(of path: String, copy: URL) async -> AgentFileVersions? {
        state.withLock { $0.versions[path] }
    }

    func resolveForMerge(_ resolutions: [AgentFileResolution], copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> [String]
    {
        state.withLock { state in
            let changed = resolutions.filter { resolution in
                let now = state.versions[resolution.path]
                return now?.copy != resolution.copy || now?.base != resolution.base
            }
            guard changed.isEmpty else { return changed.map(\.path) }
            state.written.append(resolutions)
            for resolution in resolutions {
                let base = state.versions[resolution.path]?.base
                state.versions[resolution.path] = AgentFileVersions(
                    snapshot: base,
                    copy: resolution.contents,
                    base: base
                )
            }
            return []
        }
    }
}

extension ReviewStore {
    /// Accept of `side` on the selected `paths`, as its button runs it when it asks nothing.
    func acceptConflicts(_ side: ConflictSide, paths: [String]) async {
        guard let choice = await conflictsChoice(.accept(side), paths: paths) else { return }
        await resolveConflicts(choice)
    }
}

@MainActor
@Suite("Resolve myself and the Conflicts dialog", .timeLimit(.minutes(2)))
struct ResolveConflictsTests {
    /// A project on the fakes with the `fix` workspace in Review; keep it while the test runs.
    struct Opened {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
        let workspace: WorkspaceModel
        let agentFiles: FakeAgentFiles

        var calls: [String] { harness.git.state.withLock { $0.operationCalls } }

        func change(_ body: (inout ReviewRepository) -> Void) {
            harness.git.state.withLock { body(&$0) }
        }
    }

    func open(
        synced: [String: AgentFileVersions] = [:],
        _ change: (inout ReviewRepository) -> Void = { _ in }
    ) async throws -> Opened {
        var repository = ReviewRepository()
        repository.mergeOutcome = .conflicted(paths: ["a.py", "b.py"], withUncommittedChanges: false)
        change(&repository)
        let agentFiles = FakeAgentFiles()
        agentFiles.state.withLock { $0.versions = synced }
        let harness = ReviewHarness(repository, agentFiles: synced.isEmpty ? nil : agentFiles)
        let (project, review) = await harness.open()
        let workspace = try #require(project.workspaces.first { $0.folderName == "fix" })
        if !synced.isEmpty { #expect(await eventually { workspace.syncsAgentFiles }) }
        review.review(workspace)
        _ = await eventually { !review.isLoading }
        return Opened(harness: harness, project: project, review: review, workspace: workspace, agentFiles: agentFiles)
    }

    /// Opens Merge for the workspace and runs it `way`, which stops on the conflict.
    func mergeIntoConflict(_ opened: Opened, way: MergeWay = .mergeCommit, deleteAfter: Bool = false)
        async throws -> ConflictFacts
    {
        await opened.review.beginMerge(opened.workspace)
        await opened.review.runMerge(way, deleteAfter: deleteAfter)
        guard case .conflict(let facts) = opened.review.dialog else {
            Issue.record("expected Can't merge cleanly, got \(String(describing: opened.review.dialog))")
            throw CancellationError()
        }
        return facts
    }

    func conflicts(_ review: ReviewStore) throws -> ConflictsFacts {
        guard case .conflicts(let facts) = review.dialog else {
            Issue.record("expected Conflicts, got \(String(describing: review.dialog))")
            throw CancellationError()
        }
        return facts
    }

    static func mergeStop(_ paths: [String]) -> GitOperation {
        GitOperation(
            kind: .merge,
            branch: "worktree-fix",
            incoming: "main",
            incomingCommit: "m1",
            unmergedPaths: paths,
            conflictedPaths: paths
        )
    }

    static func rebaseStop(_ step: Int, of total: Int, _ paths: [String]) -> GitOperation {
        GitOperation(
            kind: .rebase(step: step, total: total),
            branch: "worktree-fix",
            incoming: "main",
            incomingCommit: "m1",
            origHead: "o1",
            headName: "refs/heads/worktree-fix",
            replayed: ReplayedCommit(hash: "c\(step)000000", subject: "Commit \(step)"),
            unmergedPaths: paths,
            conflictedPaths: paths
        )
    }

    private static let clashing = AgentFileVersions(
        snapshot: Data("rules\n".utf8),
        copy: Data("rules in fix\n".utf8),
        base: Data("rules in main\n".utf8)
    )

    // MARK: - Starting

    @Test("Resolve myself merges main into the workspace and lists the files git stopped on")
    func startsMerge() async throws {
        let opened = try await open { $0.operationAfterStart = Self.mergeStop(["a.py", "b.py"]) }
        let status = opened.project.status(of: opened.workspace)
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        #expect(opened.calls == ["merge main in fix"])
        let facts = try conflicts(opened.review)
        #expect(facts.stage == .merge(Self.mergeStop(["a.py", "b.py"])))
        #expect(facts.open.map(\.path) == ["a.py", "b.py"])
        #expect(facts.open.allSatisfy { $0.branch == .modified && $0.incoming == .modified && !$0.isSynced })
        #expect(facts.mainAction == nil)
        #expect(facts.into.name == "main")
        #expect(opened.workspace.stoppedOperation == Self.mergeStop(["a.py", "b.py"]))
        #expect(opened.project.rowNote(for: opened.workspace) == "merging · 2 conflicts")
        // Review's header and agents keep the agent's word.
        #expect(!opened.project.note(for: opened.workspace).contains("merging"))
        #expect(opened.project.status(of: opened.workspace) == status)
    }

    @Test("Resolve myself does nothing while only the target's uncommitted changes are in the way")
    func notWithUncommittedTarget() async throws {
        let opened = try await open {
            $0.mergeOutcome = .conflicted(paths: ["a.py"], withUncommittedChanges: true)
            $0.operationAfterStart = Self.mergeStop(["a.py"])
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        #expect(opened.calls.isEmpty)
        guard case .conflict = opened.review.dialog else {
            Issue.record("expected Can't merge cleanly to stay")
            return
        }
    }

    @Test("A merge already stopped in the workspace opens as it is: nothing new starts")
    func opensExistingStop() async throws {
        let opened = try await open()
        _ = try await mergeIntoConflict(opened)
        opened.change { $0.operations["fix"] = Self.mergeStop(["a.py"]) }
        await opened.review.resolveMyself()
        #expect(opened.calls.isEmpty)
        #expect(try conflicts(opened.review).open.map(\.path) == ["a.py"])
    }

    @Test("Uncommitted changes in the workspace ask for a commit first; Cancel goes back")
    func uncommittedAsksCommit() async throws {
        let opened = try await open {
            $0.operationAfterStart = Self.mergeStop(["a.py"])
            $0.untrackedByCopy = ["fix": ["notes.txt"]]
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        #expect(opened.calls.isEmpty)
        guard case .conflict(let facts) = opened.review.dialog else {
            Issue.record("expected Can't merge cleanly")
            return
        }
        #expect(facts.resolveFirst == .uncommitted(["notes.txt"]))
        opened.review.cancelResolveFirst()
        guard case .conflict(let back) = opened.review.dialog else {
            Issue.record("expected Can't merge cleanly")
            return
        }
        #expect(back.resolveFirst == nil)
    }

    @Test("A working agent asks first; Resolve myself anyway starts the merge")
    func busyAgentAsks() async throws {
        let opened = try await open { $0.operationAfterStart = Self.mergeStop(["a.py"]) }
        _ = opened.project.addTab(in: opened.workspace.path, kind: .claude, start: .new(sessionID: UUID()))
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        guard case .conflict(let facts) = opened.review.dialog else {
            Issue.record("expected Can't merge cleanly")
            return
        }
        #expect(facts.resolveFirst == .agentBusy)
        #expect(opened.calls.isEmpty)
        await opened.review.resolveMyself(anyway: true)
        #expect(opened.calls == ["merge main in fix"])
        #expect(try conflicts(opened.review).open.count == 1)
    }

    @Test("git refusing to start leaves Can't merge cleanly with its reason")
    func gitRefuses() async throws {
        let opened = try await open {
            $0.startError = .commandFailed(
                command: "merge",
                status: 2,
                message: "error: The following untracked working tree files would be overwritten by merge:",
                output: ""
            )
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        #expect(
            opened.review.notice
                == .failure(
                    title: "Nothing started",
                    detail: "error: The following untracked working tree files would be overwritten by merge:"
                )
        )
        guard case .conflict = opened.review.dialog else {
            Issue.record("expected Can't merge cleanly to stay")
            return
        }
        #expect(opened.workspace.stoppedOperation == nil)
    }

    @Test("A merge git says was started meanwhile but is gone by the time it is read: a notice says so")
    func stopGoneMeanwhile() async throws {
        let opened = try await open { $0.startError = .mergeInProgress }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        #expect(
            opened.review.notice
                == .failure(
                    title: "Nothing started",
                    detail: "A merge started in fix meanwhile and was finished or aborted outside Review. Try again."
                )
        )
        guard case .conflict = opened.review.dialog else {
            Issue.record("expected Can't merge cleanly to stay")
            return
        }
    }

    // MARK: - Accept and Merge…

    @Test("Accept takes a side for every selected file; once none is left, Commit and merge is next")
    func acceptSelected() async throws {
        let opened = try await open { $0.operationAfterStart = Self.mergeStop(["a.py", "b.py"]) }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        await opened.review.acceptConflicts(.incoming, paths: ["a.py", "b.py"])
        #expect(opened.calls.last == "accept incoming a.py,b.py")
        let facts = try conflicts(opened.review)
        #expect(facts.open.isEmpty)
        #expect(facts.resolved == ["a.py": .accepted(.incoming), "b.py": .accepted(.incoming)])
        #expect(facts.mainAction == .commitAndMerge)
        #expect(facts.mainActionBlock == nil)
        #expect(opened.project.rowNote(for: opened.workspace) == "merging")
    }

    @Test("Merge… opens one text file: binary, deleted and several selected say why not")
    func mergeRefusals() async throws {
        let opened = try await open {
            $0.operationAfterStart = Self.mergeStop(["a.py", "b.py", "logo.png"])
            $0.unmergedFiles = ["b.py": UnmergedFile(path: "b.py", branch: .modified, incoming: .deleted)]
            $0.stageBlobs = [
                2: ["a.py": Data("mine\n".utf8), "logo.png": Data([0x89, 0, 1])],
                3: ["a.py": Data("theirs\n".utf8), "logo.png": Data([0x89, 0, 2])],
            ]
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        let facts = try conflicts(opened.review)
        let accept: [ConflictsResolve] = [.accept(.branch), .accept(.incoming)]
        #expect(facts.actions(for: ["a.py"]) == ConflictsActions(resolves: accept, merge: true, line: nil))
        #expect(
            facts.actions(for: ["b.py"])
                == ConflictsActions(
                    resolves: accept,
                    merge: false,
                    line: "Deleted on main: Accept main deletes it, Accept fix keeps it."
                )
        )
        #expect(
            facts.actions(for: ["logo.png"])
                == ConflictsActions(resolves: accept, merge: false, line: "Binary file: accept one side.")
        )
        #expect(
            facts.actions(for: ["a.py", "b.py"])
                == ConflictsActions(resolves: accept, merge: false, line: "Merge… takes one file at a time.")
        )
        await opened.review.openMergeEditor("logo.png")
        #expect(try conflicts(opened.review).editor == nil)
    }

    @Test("Merge… gets the base and both sides; Apply writes the result with the file's line endings")
    func mergeEditorApply() async throws {
        let opened = try await open {
            $0.operationAfterStart = Self.mergeStop(["a.py", "b.py"])
            $0.stageBlobs = [
                1: ["a.py": Data("one\r\ntwo\r\n".utf8)],
                2: ["a.py": Data("one\r\nmine\r\n".utf8)],
                3: ["a.py": Data("one\r\ntheirs\r\n".utf8)],
            ]
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        await opened.review.openMergeEditor("a.py")
        let editor = try #require(try conflicts(opened.review).editor)
        #expect(editor.base == ["one", "two"])
        #expect(editor.left == ["one", "mine"])
        #expect(editor.right == ["one", "theirs"])
        #expect(editor.format.lineEnding == .crlf)
        #expect(editor.endsWithNewline)
        await opened.review.applyMerge("one\nmine\ntheirs")
        #expect(opened.calls.last == "resolve a.py")
        let written = opened.harness.git.state.withLock { $0.resolvedContents["a.py"] }
        #expect(written == Data("one\r\nmine\r\ntheirs\r\n".utf8))
        let facts = try conflicts(opened.review)
        #expect(facts.editor == nil)
        #expect(facts.resolved["a.py"] == .merged)
        #expect(facts.open.map(\.path) == ["b.py"])
    }

    @Test("Apply over a file changed on disk since Merge… opened writes nothing, closes Merge… and keeps it open")
    func mergeEditorChangedOnDisk() async throws {
        let marked = Data("<<<<<<< HEAD\nmine\n=======\ntheirs\n>>>>>>> main\n".utf8)
        let opened = try await open {
            $0.operationAfterStart = Self.mergeStop(["a.py"])
            $0.stageBlobs = [
                1: ["a.py": Data("one\n".utf8)],
                2: ["a.py": Data("mine\n".utf8)],
                3: ["a.py": Data("theirs\n".utf8)],
            ]
            $0.workTree = ["a.py": marked]
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        await opened.review.openMergeEditor("a.py")
        #expect(try conflicts(opened.review).editor?.onDisk == marked)
        opened.change { $0.workTree["a.py"] = Data("the agent's edit\n".utf8) }
        await opened.review.applyMerge("mine\ntheirs")
        #expect(
            opened.review.notice
                == .failure(
                    title: "Not resolved",
                    detail: "a.py changed on disk since Merge… opened, so nothing was written. Open Merge… again."
                )
        )
        #expect(opened.harness.git.state.withLock { $0.resolvedContents.isEmpty })
        #expect(opened.harness.git.state.withLock { $0.workTree["a.py"] } == Data("the agent's edit\n".utf8))
        let facts = try conflicts(opened.review)
        #expect(facts.editor == nil)
        #expect(facts.open.map(\.path) == ["a.py"])
    }

    @Test("Close keeps what was resolved: Resolve… opens Conflicts on the same stop as it was left")
    func closeAndReopen() async throws {
        let opened = try await open { $0.operationAfterStart = Self.mergeStop(["a.py", "b.py"]) }
        _ = try await mergeIntoConflict(opened, deleteAfter: true)
        await opened.review.resolveMyself()
        await opened.review.acceptConflicts(.branch, paths: ["a.py"])
        opened.review.closeDialog()
        #expect(opened.review.conflictsSession(of: opened.workspace)?.open.map(\.path) == ["b.py"])
        await opened.review.openConflicts(of: opened.workspace)
        let facts = try conflicts(opened.review)
        #expect(facts.open.map(\.path) == ["b.py"])
        #expect(facts.resolved["a.py"] == .accepted(.branch))
        #expect(facts.deleteAfter)
    }

    @Test("A stop that changed under Conflicts is told and read again")
    func stopChanged() async throws {
        let opened = try await open { $0.operationAfterStart = Self.mergeStop(["a.py", "b.py"]) }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        var other = Self.mergeStop(["c.py"])
        other.incomingCommit = "m2"
        opened.change { $0.operations["fix"] = other }
        await opened.review.acceptConflicts(.branch, paths: ["a.py"])
        #expect(
            opened.review.notice
                == .failure(title: "Not resolved", detail: "The merge changed since you looked; open it again.")
        )
        let facts = try conflicts(opened.review)
        #expect(facts.open.map(\.path) == ["c.py"])
        #expect(facts.resolved.isEmpty)
    }

    // MARK: - Abort

    @Test("Abort asks only once a file is resolved, names those files, and puts the branch back")
    func abortMerge() async throws {
        let opened = try await open {
            $0.operationAfterStart = Self.mergeStop(["a.py", "b.py"])
            $0.changesSinceStop = ["notes.txt"]
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        #expect(await opened.review.conflictsAbortQuestion() == nil)
        await opened.review.acceptConflicts(.branch, paths: ["a.py"])
        let question = try #require(await opened.review.conflictsAbortQuestion())
        #expect(question.operation.unmergedPaths == ["a.py"])
        #expect(question.changes == 1)
        #expect(OperationText.confirmTitle(question.operation) == "Abort the merge?")
        #expect(OperationText.confirmLoss(question.operation) == "Resolutions in 1 file are lost.")
        await opened.review.abortConflicts()
        #expect(opened.calls.last == "abort")
        #expect(opened.review.dialog == nil)
        #expect(opened.workspace.stoppedOperation == nil)
        #expect(opened.review.conflictsSession(of: opened.workspace) == nil)
    }

    @Test("Abort on the bar over Review, Conflicts closed: asks as Conflicts would, and puts the branch back")
    func abortFromTheBar() async throws {
        let opened = try await open {
            $0.operationAfterStart = Self.mergeStop(["a.py", "b.py"])
            $0.changesSinceStop = ["notes.txt"]
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        opened.review.closeDialog()
        #expect(opened.workspace.stoppedOperation != nil)
        #expect(await opened.review.stoppedAbortQuestion(of: opened.workspace) == nil)
        await opened.review.openConflicts(of: opened.workspace)
        await opened.review.acceptConflicts(.branch, paths: ["a.py"])
        opened.review.closeDialog()
        let question = try #require(await opened.review.stoppedAbortQuestion(of: opened.workspace))
        #expect(question.operation.unmergedPaths == ["a.py"])
        #expect(question.changes == 1)
        await opened.review.abortStopped(opened.workspace, operation: question.operation)
        #expect(opened.calls.last == "abort")
        #expect(opened.workspace.stoppedOperation == nil)
        #expect(opened.review.conflictsSession(of: opened.workspace) == nil)
    }

    @Test("Abort on the bar over a stop Conflicts never read asks as Abort in Commit does")
    func abortFromTheBarUnread() async throws {
        let stop = Self.mergeStop(["a.py"])
        let opened = try await open {
            $0.operations["fix"] = stop
            $0.changesSinceStop = ["notes.txt"]
        }
        await opened.project.refreshGit()
        let question = try #require(await opened.review.stoppedAbortQuestion(of: opened.workspace))
        #expect(question.operation == stop)
        #expect(question.changes == 1)
        await opened.review.abortStopped(opened.workspace, operation: question.operation)
        #expect(opened.calls.last == "abort")
    }

    @Test("Abort on the bar undoes only the stop it asked about: a rebase the agent moved on meanwhile stays")
    func abortFromTheBarKeepsAnotherStop() async throws {
        let opened = try await open { $0.operations["fix"] = Self.rebaseStop(2, of: 3, ["a.py"]) }
        await opened.project.refreshGit()
        let question = try #require(await opened.review.stoppedAbortQuestion(of: opened.workspace))
        // The agent continued the rebase while the question was open.
        opened.change { $0.operations["fix"] = Self.rebaseStop(3, of: 3, ["b.py"]) }
        await opened.project.refreshGit()
        await opened.review.abortStopped(opened.workspace, operation: question.operation)
        #expect(
            opened.review.notice
                == .failure(title: "Not aborted", detail: "The rebase changed since you looked; open it again.")
        )
        #expect(opened.harness.git.state.withLock { $0.operations["fix"] } == Self.rebaseStop(3, of: 3, ["b.py"]))
        #expect(opened.workspace.stoppedOperation == Self.rebaseStop(3, of: 3, ["b.py"]))
    }

    // MARK: - Rebase

    @Test("Rebase stopping after a clean check opens Can't merge cleanly; Resolve myself rebases the workspace")
    func rebaseFromCleanCheck() async throws {
        let opened = try await open {
            $0.mergeOutcome = .conflicted(paths: ["a.py"], withUncommittedChanges: false)
            $0.operationAfterStart = Self.rebaseStop(2, of: 3, ["a.py"])
        }
        let conflict = try await mergeIntoConflict(opened, way: .rebase)
        #expect(conflict.way == .rebase)
        await opened.review.resolveMyself()
        #expect(opened.calls == ["rebase main in fix"])
        let facts = try conflicts(opened.review)
        #expect(facts.mainAction == .continueRebase)
        #expect(facts.mainActionBlock == "Resolve the file with conflicts first")
        #expect(opened.project.rowNote(for: opened.workspace) == "rebasing · 1 conflict")
    }

    @Test("Rebase: Abort always asks, Skip asks once a file is resolved and goes on with the next stop")
    func rebaseAbortAndSkip() async throws {
        let opened = try await open {
            $0.mergeOutcome = .conflicted(paths: ["a.py"], withUncommittedChanges: false)
            $0.operationAfterStart = Self.rebaseStop(2, of: 3, ["a.py"])
            $0.operationAfterSkip = Self.rebaseStop(3, of: 3, ["c.py"])
            $0.stageBlobs = [
                2: ["a.py": Data("main's\n".utf8)],
                3: ["a.py": Data("fix's\n".utf8)],
            ]
        }
        _ = try await mergeIntoConflict(opened, way: .rebase)
        await opened.review.resolveMyself()
        let abort = try #require(await opened.review.conflictsAbortQuestion())
        #expect(OperationText.confirmLoss(abort.operation) == nil)
        #expect(OperationText.confirmEffect(abort.operation).contains("commit 1 replayed so far is dropped"))
        #expect(await opened.review.conflictsSkipQuestion() == nil)
        await opened.review.openMergeEditor("a.py")
        // At a rebase stop git's theirs is the workspace's commit: the left side.
        #expect(try conflicts(opened.review).editor?.left == ["fix's"])
        #expect(try conflicts(opened.review).editor?.right == ["main's"])
        await opened.review.acceptConflicts(.branch, paths: ["a.py"])
        let skip = try #require(await opened.review.conflictsSkipQuestion())
        #expect(OperationText.skipTitle(skip.operation) == "Skip commit 2 of 3?")
        #expect(OperationText.skipLoss(skip.operation, changes: 0).contains("the resolutions in 1 file"))
        await opened.review.skipConflictsCommit()
        #expect(opened.calls.suffix(2) == ["accept branch a.py", "skip"])
        let facts = try conflicts(opened.review)
        #expect(facts.open.map(\.path) == ["c.py"])
        #expect(facts.resolved.isEmpty)
        #expect(facts.skipped == 1)
        #expect(facts.mainAction == .continueAndMerge)
    }

    @Test("Continue replays the next commits; a rebase that finishes leaves Merge into main")
    func rebaseContinues() async throws {
        let opened = try await open {
            $0.mergeOutcome = .conflicted(paths: ["a.py"], withUncommittedChanges: false)
            $0.operationAfterStart = Self.rebaseStop(1, of: 3, ["a.py"])
        }
        _ = try await mergeIntoConflict(opened, way: .rebase)
        await opened.review.resolveMyself()
        await opened.review.acceptConflicts(.incoming, paths: ["a.py"])
        await opened.review.finishConflicts()
        #expect(opened.calls.last == "continue")
        let facts = try conflicts(opened.review)
        #expect(facts.stage == .rebased)
        #expect(facts.mainAction == .merge)
        #expect(opened.workspace.stoppedOperation == nil)
        // Only the merge that found the conflict.
        #expect(opened.harness.git.state.withLock { $0.merges.count } == 1)
    }

    @Test("Continue and merge into main finishes the rebase and merges by Rebase")
    func rebaseContinueAndMerge() async throws {
        let opened = try await open {
            $0.mergeOutcome = .conflicted(paths: ["a.py"], withUncommittedChanges: false)
            $0.operationAfterStart = Self.rebaseStop(3, of: 3, ["a.py"])
        }
        _ = try await mergeIntoConflict(opened, way: .rebase)
        await opened.review.resolveMyself()
        await opened.review.acceptConflicts(.branch, paths: ["a.py"])
        opened.change { $0.mergeOutcome = .merged(head: "merged", uncommitted: .nothingToRestore) }
        await opened.review.finishConflicts()
        #expect(opened.calls.last == "continue")
        let merges = opened.harness.git.state.withLock { $0.merges }
        // The merge that found the conflict, then the one after the rebase.
        #expect(merges.map(\.strategy).dropFirst() == [.rebase(branchWorktree: opened.workspace.path)])
        #expect(opened.review.dialog == nil)
        #expect(opened.workspace.isMerged)
    }

    // MARK: - Commit and merge

    @Test("Commit and merge commits the merge, then merges the way chosen with the dialog's message, and deletes")
    func commitAndMerge() async throws {
        let opened = try await open { $0.operationAfterStart = Self.mergeStop(["a.py", "b.py"]) }
        await opened.review.beginMerge(opened.workspace)
        opened.review.mergeMessage = "Merge fix: the login form"
        await opened.review.runMerge(.mergeCommit, deleteAfter: true)
        await opened.review.resolveMyself()
        await opened.review.acceptConflicts(.branch, paths: ["a.py", "b.py"])
        opened.change { $0.mergeOutcome = .merged(head: "merged", uncommitted: .nothingToRestore) }
        #expect(try conflicts(opened.review).deleteAfter)
        await opened.review.finishConflicts()
        #expect(opened.calls.last == "continue")
        let merges = opened.harness.git.state.withLock { $0.merges }
        // The merge that found the conflict, then the one after the commit.
        #expect(merges.map(\.strategy).dropFirst() == [.mergeCommit(message: "Merge fix: the login form")])
        #expect(opened.harness.git.state.withLock { $0.removed.map(\.path.lastPathComponent) } == ["fix"])
        #expect(opened.review.dialog == nil)
        #expect(opened.review.conflictsSession(of: opened.workspace) == nil)
    }

    // MARK: - Synced files

    @Test("Only synced files in conflict: git is not started, and Merge into main writes the choice first")
    func syncedOnly() async throws {
        let opened = try await open(synced: ["CLAUDE.md": Self.clashing]) {
            $0.mergeOutcome = .merged(head: "merged", uncommitted: .nothingToRestore)
        }
        let conflict = try await mergeIntoConflict(opened)
        #expect(conflict.files.map(\.path) == ["CLAUDE.md"])
        await opened.review.resolveMyself()
        #expect(opened.calls.isEmpty)
        var facts = try conflicts(opened.review)
        #expect(facts.stage == .syncedOnly)
        #expect(facts.synced.map(\.path) == ["CLAUDE.md"])
        #expect(facts.mainAction == .merge)
        #expect(facts.mainActionBlock == "Resolve the file with conflicts first")
        await opened.review.acceptConflicts(.branch, paths: ["CLAUDE.md"])
        #expect(opened.agentFiles.state.withLock { $0.written.isEmpty })
        facts = try conflicts(opened.review)
        #expect(facts.mainActionBlock == nil)
        await opened.review.finishConflicts()
        let written = opened.agentFiles.state.withLock { $0.written }
        #expect(
            written == [
                [
                    AgentFileResolution(
                        path: "CLAUDE.md",
                        contents: Self.clashing.copy,
                        copy: Self.clashing.copy,
                        base: Self.clashing.base
                    )
                ]
            ]
        )
        #expect(opened.calls.isEmpty)
        // The check that found the synced conflict merged nothing: this is the only merge.
        #expect(opened.harness.git.state.withLock { $0.merges.count } == 1)
        #expect(opened.review.dialog == nil)
    }

    @Test("A synced file changed since its choice is refused: open again, nothing written, nothing merged")
    func syncedChangedMeanwhile() async throws {
        let opened = try await open(synced: ["CLAUDE.md": Self.clashing]) {
            $0.mergeOutcome = .merged(head: "merged", uncommitted: .nothingToRestore)
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        await opened.review.acceptConflicts(.incoming, paths: ["CLAUDE.md"])
        opened.agentFiles.state.withLock {
            $0.versions["CLAUDE.md"]?.copy = Data("rules in fix, edited again\n".utf8)
        }
        await opened.review.finishConflicts()
        #expect(
            opened.review.notice
                == .failure(title: "Nothing merged", detail: "CLAUDE.md changed since you chose. Resolve it again.")
        )
        #expect(opened.agentFiles.state.withLock { $0.written.isEmpty })
        #expect(opened.harness.git.state.withLock { $0.merges.isEmpty })
        let facts = try conflicts(opened.review)
        #expect(facts.open.map(\.path) == ["CLAUDE.md"])
    }

    @Test("Synced choices are written only once Merge's checks passed: a Rebase refused for its agent writes none")
    func syncedNotWrittenWhenMergeRefuses() async throws {
        let opened = try await open(synced: ["CLAUDE.md": Self.clashing]) {
            $0.mergeOutcome = .merged(head: "merged", uncommitted: .nothingToRestore)
        }
        _ = try await mergeIntoConflict(opened, way: .rebase)
        await opened.review.resolveMyself()
        await opened.review.acceptConflicts(.branch, paths: ["CLAUDE.md"])
        _ = opened.project.addTab(in: opened.workspace.path, kind: .claude, start: .new(sessionID: UUID()))
        await opened.review.finishConflicts()
        #expect(
            opened.review.notice
                == .failure(
                    title: "Nothing merged",
                    detail: "Its agent is working — a rebase rewrites the branch under it. Try again when it stops."
                )
        )
        #expect(opened.agentFiles.state.withLock { $0.written.isEmpty })
        #expect(opened.harness.git.state.withLock { $0.merges.isEmpty })
        #expect(try conflicts(opened.review).syncedChoices["CLAUDE.md"] != nil)
    }

    @Test("A merge that fails after the synced choices were written: trying again merges, not calling them changed")
    func syncedWrittenThenMergeFails() async throws {
        let opened = try await open(synced: ["CLAUDE.md": Self.clashing]) {
            $0.mergeOutcome = .merged(head: "merged", uncommitted: .nothingToRestore)
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        await opened.review.acceptConflicts(.incoming, paths: ["CLAUDE.md"])
        opened.change {
            $0.mergeError = .commandFailed(command: "merge", status: 128, message: "fatal: cannot lock ref", output: "")
        }
        await opened.review.finishConflicts()
        #expect(opened.review.notice == .failure(title: "Merge failed", detail: "fatal: cannot lock ref"))
        #expect(opened.agentFiles.state.withLock { $0.written.count } == 1)
        #expect(opened.review.conflictsSession(of: opened.workspace)?.syncedChoices.isEmpty == true)

        opened.change { $0.mergeError = nil }
        await opened.review.openConflicts(of: opened.workspace)
        await opened.review.finishConflicts()
        #expect(opened.agentFiles.state.withLock { $0.written.count } == 1)
        #expect(opened.harness.git.state.withLock { $0.merges.count } == 1)
        #expect(opened.review.dialog == nil)
        #expect(opened.workspace.isMerged)
    }

    @Test("Synced files are written only by Commit and merge: Abort leaves them as they are")
    func syncedNotWrittenByAbort() async throws {
        let opened = try await open(synced: ["CLAUDE.md": Self.clashing]) {
            $0.trialConflicts = ["a.py"]
            $0.operationAfterStart = Self.mergeStop(["a.py"])
        }
        let conflict = try await mergeIntoConflict(opened)
        #expect(conflict.files.map(\.path) == ["a.py", "CLAUDE.md"])
        await opened.review.resolveMyself()
        #expect(try conflicts(opened.review).entries.map(\.path) == ["a.py", "CLAUDE.md"])
        await opened.review.acceptConflicts(.incoming, paths: ["a.py", "CLAUDE.md"])
        #expect(try conflicts(opened.review).mainAction == .commitAndMerge)
        await opened.review.abortConflicts()
        #expect(opened.calls.last == "abort")
        #expect(opened.agentFiles.state.withLock { $0.written.isEmpty })
        #expect(opened.agentFiles.state.withLock { $0.versions["CLAUDE.md"] } == Self.clashing)
    }

    // MARK: - The workspace while it waits

    @Test("A stop in the workspace: yellow row note, Merge, Push and pull request say why not; status stays")
    func workspaceWhileStopped() async throws {
        let opened = try await open()
        let status = opened.project.status(of: opened.workspace)
        let stop = Self.mergeStop(["a.py", "b.py"])
        opened.change { $0.operations["fix"] = stop }
        await opened.project.refreshGit()
        #expect(opened.workspace.stoppedOperation == stop)
        #expect(opened.project.rowNote(for: opened.workspace) == "merging · 2 conflicts")
        #expect(opened.project.status(of: opened.workspace) == status)
        #expect(opened.workspace.mergeBlock == .stopped(stop))
        #expect(opened.workspace.mergeBlock?.reason == "Finish or abort the merge of main first")
        #expect(opened.workspace.mergeBlock?.note == "Merge in progress")
        #expect(opened.workspace.pushBlock?.reason == "Finish or abort the merge of main first")
        await opened.review.push(opened.workspace)
        #expect(
            opened.review.notice
                == .failure(title: "Not pushed", detail: "Finish or abort the merge of main first.")
        )
        #expect(opened.harness.git.state.withLock { $0.pushes.isEmpty })
        opened.change { $0.operations["fix"] = Self.rebaseStop(2, of: 5, ["a.py"]) }
        await opened.project.refreshGit()
        #expect(opened.project.rowNote(for: opened.workspace) == "rebasing · 1 conflict")
        #expect(opened.workspace.mergeBlock?.reason == "Finish or abort the rebase onto main first")
        #expect(opened.workspace.pushBlock?.note == "Rebase in progress")
        opened.change { $0.operations["fix"] = nil }
        await opened.project.refreshGit()
        #expect(opened.workspace.stoppedOperation == nil)
        #expect(opened.workspace.mergeBlock != .stopped(stop))
    }

    @Test("merge_workspace refuses while a stop waits, before it asks to commit what is uncommitted")
    func agentMergeRefusedWhileStopped() async throws {
        let opened = try await open {
            $0.operations["fix"] = Self.mergeStop(["a.py"])
            $0.uncommitted = [FileChange(path: "a.py", kind: .conflicted)]
        }
        let report = await opened.review.mergeForAgent(opened.workspace, deleteAfter: false, title: nil, caller: "x")
        #expect(
            report.outcome
                == .refused(
                    "A merge of main is stopped halfway in fix: the user finishes or aborts it in Review. "
                        + "Try again once it is done."
                )
        )
        #expect(opened.harness.git.state.withLock { $0.merges.isEmpty })
    }

    @Test("While Conflicts is open an agent can neither merge nor delete the workspace")
    func agentRefusedWhileConflictsOpen() async throws {
        let opened = try await open { $0.operationAfterStart = Self.mergeStop(["a.py"]) }
        _ = try await mergeIntoConflict(opened)
        await opened.review.resolveMyself()
        _ = try conflicts(opened.review)
        let merge = await opened.review.mergeForAgent(opened.workspace, deleteAfter: false, title: nil, caller: "x")
        #expect(merge.outcome == .refused("fix is open in Review's Conflicts dialog."))
        let delete = await opened.review.deleteForAgent(opened.workspace, caller: "x")
        #expect(delete.outcome == .refused("fix is open in Review's Conflicts dialog."))
    }

    @Test("Rollback of a block is off while its file is still in conflict")
    func rollbackOffInConflict() async throws {
        var repository = ReviewRepository()
        repository.diffs = [modifiedDiff("daemon/conn.py")]
        repository.fileText = "one\nnew\n"
        repository.operations = ["project": Self.mergeStop(["daemon/conn.py"])]
        let harness = ReviewHarness(repository)
        let (project, review) = await harness.open()
        defer { withExtendedLifetime(harness) {} }
        review.review(project.main, file: "daemon/conn.py")
        #expect(await eventually { !review.isLoading && review.selection?.file.path == "daemon/conn.py" })
        #expect(project.inProgress != nil)
        #expect(review.rollsBackBlocks)
        #expect(review.blockRollbackRefusal == "Resolve the conflict first")
        let block = try #require(review.selection?.diff.changeBlocks.first)
        await review.rollBack([block])
        #expect(harness.git.state.withLock { $0.blockRollbacks.isEmpty })
    }
}

import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(
    "CLIGitClient Merge and Rebase of a branch's menu",
    .enabled(if: TempRepository.gitAvailable, "git is not installed")
)
struct GitIntegrateTests {
    let git = TempRepository.client

    /// Returns a repository whose `main` and `topic` fork from `init`.
    ///
    /// `topic` adds `t.txt`, `main` adds `m.txt`; with `clash`, both change `a.txt`.
    private func forked(clash: Bool = false) async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try repo.write("notes.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try repo.write("t.txt", "topic\n")
        if clash { try repo.write("a.txt", "topic\n") }
        try await repo.commitAll("topic")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("m.txt", "main\n")
        if clash { try repo.write("a.txt", "main\n") }
        try await repo.commitAll("main")
        return repo
    }

    @Test("Merge makes a merge commit that names the branch, and keeps uncommitted changes it does not meet in place")
    func mergeCommit() async throws {
        let repo = try await forked()
        try repo.write("notes.txt", "mine\n")
        let outcome = try await git.integrate(.merge, "topic", in: repo.url)
        #expect(outcome == .done(uncommitted: .nothingToRestore))
        let subject = try await repo.git("log", "-1", "--format=%s %P")
        #expect(subject.hasPrefix("Merge branch 'topic'"))
        #expect(subject.split(separator: " ").count == 5)
        #expect(try String(contentsOf: repo.url.appending(path: "notes.txt"), encoding: .utf8) == "mine\n")
        #expect(try await git.operationInProgress(in: repo.url) == nil)
    }

    @Test("Rebase replays the branch's commits onto the other one; changes it meets go aside and come back")
    func rebaseWithStash() async throws {
        let repo = try await forked()
        try repo.write("notes.txt", "mine\n")
        let outcome = try await git.integrate(.rebase, "topic", in: repo.url)
        #expect(outcome == .done(uncommitted: .restored))
        #expect(try await repo.git("log", "--format=%s", "-3").split(separator: "\n") == ["main", "topic", "init"])
        #expect(try await git.status(in: repo.url).branch == "main")
        #expect(try String(contentsOf: repo.url.appending(path: "notes.txt"), encoding: .utf8) == "mine\n")
    }

    @Test("Rebase onto a branch ahead moves forward past an unstaged change it does not meet, which stays in place")
    func rebaseFastForwardKeepsChanges() async throws {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try repo.write("notes.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try repo.write("t.txt", "topic\n")
        try await repo.commitAll("topic")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("notes.txt", "mine\n")
        let outcome = try await git.integrate(.rebase, "topic", in: repo.url)
        #expect(outcome == .done(uncommitted: .nothingToRestore))
        #expect(try await git.revision("HEAD", in: repo.url) == git.revision("topic", in: repo.url))
        #expect(try await git.status(in: repo.url).branch == "main")
        #expect(try String(contentsOf: repo.url.appending(path: "notes.txt"), encoding: .utf8) == "mine\n")
    }

    @Test("A branch already in the history is up to date for both, and nothing moves")
    func upToDate() async throws {
        let repo = try await forked()
        try await repo.git("merge", "--quiet", "--no-edit", "topic")
        let head = try await git.revision("HEAD", in: repo.url)
        #expect(try await git.integrate(.merge, "topic", in: repo.url) == .upToDate)
        #expect(try await git.integrate(.rebase, "topic", in: repo.url) == .upToDate)
        #expect(try await git.revision("HEAD", in: repo.url) == head)
    }

    @Test("A merge on conflicts stops and stays, its stashed changes back once it is aborted")
    func mergeStops() async throws {
        let repo = try await forked(clash: true)
        // Staged: a merge only runs over an index that matches HEAD, so they go aside.
        try repo.write("notes.txt", "mine\n")
        try await repo.git("add", "notes.txt")
        guard case .stopped(let stop) = try await git.integrate(.merge, "topic", in: repo.url) else {
            Issue.record("expected a stop")
            return
        }
        #expect(stop.kind == .merge)
        #expect(stop.incoming == "topic")
        #expect(stop.conflictedPaths == ["a.txt"])
        try await git.abort(stop, in: repo.url)
        #expect(try await git.operationInProgress(in: repo.url) == nil)
        #expect(try String(contentsOf: repo.url.appending(path: "notes.txt"), encoding: .utf8) == "mine\n")
    }

    @Test("A rebase on conflicts stops at its commit and waits")
    func rebaseStops() async throws {
        let repo = try await forked(clash: true)
        guard case .stopped(let stop) = try await git.integrate(.rebase, "topic", in: repo.url) else {
            Issue.record("expected a stop")
            return
        }
        #expect(stop.kind == .rebase(step: 1, total: 1))
        #expect(stop.branch == "main")
        #expect(stop.conflictedPaths == ["a.txt"])
    }

    @Test("git's refusal throws with its lines and leaves the branch and the changes as they were")
    func refusal() async throws {
        let repo = try await forked()
        // An untracked file the merge would overwrite.
        try repo.write("t.txt", "untracked\n")
        let head = try await git.revision("HEAD", in: repo.url)
        await #expect(throws: GitError.self) { try await git.integrate(.merge, "topic", in: repo.url) }
        #expect(try await git.revision("HEAD", in: repo.url) == head)
        #expect(try await git.operationInProgress(in: repo.url) == nil)
        #expect(try String(contentsOf: repo.url.appending(path: "t.txt"), encoding: .utf8) == "untracked\n")
    }

    @Test("A stop already in progress is refused")
    func refusedDuringStop() async throws {
        let repo = try await forked(clash: true)
        _ = try await git.integrate(.merge, "topic", in: repo.url)
        await #expect(throws: GitError.mergeInProgress) { try await git.integrate(.rebase, "topic", in: repo.url) }
    }
}

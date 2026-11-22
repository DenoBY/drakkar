import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("CLIGitClient Cherry-pick of the Git log", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitCherryPickTests {
    let git = TempRepository.client

    /// A repository with its commits to pick.
    private struct Picking {
        let repo: TempRepository
        let pick: String
        let clash: String
    }

    /// `topic` has `pick` (adds `p.txt`) and `clash` (changes `a.txt`, which main changes too); main is checked out.
    private func picking() async throws -> Picking {
        let repo = try await TempRepository()
        try repo.write("a.txt", "base\n")
        try await repo.commitAll("init")
        try await repo.git("switch", "--quiet", "-c", "topic")
        try repo.write("p.txt", "pick\n")
        let pick = try await repo.commitAll("pick")
        try repo.write("a.txt", "topic\n")
        let clash = try await repo.commitAll("clash")
        try await repo.git("switch", "--quiet", "main")
        try repo.write("a.txt", "main\n")
        try await repo.commitAll("main work")
        return Picking(repo: repo, pick: pick, clash: clash)
    }

    @Test("A pick applies the commit as a new one on main with its message; uncommitted changes it misses stay")
    func picked() async throws {
        let picking = try await picking()
        let (repo, pick) = (picking.repo, picking.pick)
        try repo.write("notes.txt", "mine\n")
        guard case .done(let head) = try await git.cherryPick(pick, in: repo.url) else {
            Issue.record("expected a pick")
            return
        }
        #expect(head == (try await git.revision("HEAD", in: repo.url)))
        #expect(try await repo.git("log", "-1", "--format=%s") == "pick")
        #expect(try String(contentsOf: repo.url.appending(path: "notes.txt"), encoding: .utf8) == "mine\n")
    }

    @Test("A commit whose changes main has already leaves nothing to apply, and nothing changes")
    func empty() async throws {
        let picking = try await picking()
        let (repo, pick) = (picking.repo, picking.pick)
        _ = try await git.cherryPick(pick, in: repo.url)
        let head = try await git.revision("HEAD", in: repo.url)
        #expect(try await git.cherryPick(pick, in: repo.url) == .empty)
        #expect(try await git.revision("HEAD", in: repo.url) == head)
        #expect(try await git.operationInProgress(in: repo.url) == nil)
    }

    @Test("A pick on conflicts stops as a cherry-pick, which Continue commits and Abort undoes")
    func stops() async throws {
        let picking = try await picking()
        let (repo, clash) = (picking.repo, picking.clash)
        let head = try await git.revision("HEAD", in: repo.url)
        guard case .stopped(let stop) = try await git.cherryPick(clash, in: repo.url) else {
            Issue.record("expected a stop")
            return
        }
        #expect(stop.kind == .cherryPick)
        #expect(stop.branch == "main")
        #expect(stop.incoming == String(clash.prefix(7)))
        #expect(stop.conflictedPaths == ["a.txt"])
        #expect(!stop.canSkip)
        await #expect(throws: GitError.cherryPickInProgress) { try await git.integrate(.merge, "topic", in: repo.url) }
        try await git.abort(stop, in: repo.url)
        #expect(try await git.operationInProgress(in: repo.url) == nil)
        #expect(try await git.revision("HEAD", in: repo.url) == head)

        guard case .stopped(let again) = try await git.cherryPick(clash, in: repo.url) else {
            Issue.record("expected a stop")
            return
        }
        try repo.write("a.txt", "both\n")
        #expect(try await git.continueOperation(again, in: repo.url) == nil)
        #expect(try await repo.git("log", "-1", "--format=%s") == "clash")
    }

    @Test("A range picked in a terminal goes on past its stop: Continue picks the rest, Abort ends it")
    func range() async throws {
        let picking = try await picking()
        let repo = picking.repo
        try await repo.git("switch", "--quiet", "topic")
        try repo.write("q.txt", "after\n")
        let after = try await repo.commitAll("after")
        try await repo.git("switch", "--quiet", "main")
        let head = try await git.revision("HEAD", in: repo.url)
        let range = "\(picking.pick)^..\(after)"
        // git stops on the conflicts of the second pick and exits with an error.
        _ = try? await repo.git("cherry-pick", range)
        guard let stop = try await git.operationInProgress(in: repo.url) else {
            Issue.record("expected a stop")
            return
        }
        #expect(stop.kind == .cherryPick)
        try repo.write("a.txt", "both\n")
        #expect(try await git.continueOperation(stop, in: repo.url) == nil)
        let subjects = try await repo.git("log", "--format=%s", "-4").split(separator: "\n")
        #expect(subjects == ["after", "clash", "pick", "main work"])

        // Resolved and committed by hand, the range still waits: a stop between its picks.
        try await repo.git("reset", "--quiet", "--hard", head ?? "HEAD")
        _ = try? await repo.git("cherry-pick", range)
        try repo.write("a.txt", "both\n")
        try await repo.git("commit", "--quiet", "-a", "--no-edit")
        guard let between = try await git.operationInProgress(in: repo.url) else {
            Issue.record("expected the range to wait")
            return
        }
        #expect(between.kind == .cherryPick)
        #expect(between.conflictedPaths.isEmpty)
        // git does not rewind past a commit made by hand: Abort ends the range and keeps what was committed.
        let committed = try await git.revision("HEAD", in: repo.url)
        try await git.abort(between, in: repo.url)
        #expect(try await git.operationInProgress(in: repo.url) == nil)
        #expect(try await git.revision("HEAD", in: repo.url) == committed)
    }
}

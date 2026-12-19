import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Cherry-pick of the Git log", .serialized)
struct CommitCherryPickTests {
    /// An opened repository and its commits to pick.
    private struct Picking {
        let pushed: Pushed
        let pick: String
        let clash: String
    }

    /// Returns an opened repository whose `topic` has `pick`, adding a file, and `clash`, changing `a.txt` as main does.
    private func picking() async throws -> Picking {
        let pushed = try await Pushed()
        let repo = pushed.repo
        try await pushed.disk.git("switch", "--quiet", "-c", "topic", in: repo)
        try pushed.disk.write("p.txt", "pick\n", in: repo)
        try await pushed.disk.commitAll("pick", in: repo)
        let pick = try await pushed.disk.git("rev-parse", "HEAD", in: repo)
        try pushed.disk.write("a.txt", "topic\n", in: repo)
        try await pushed.disk.commitAll("clash", in: repo)
        let clash = try await pushed.disk.git("rev-parse", "HEAD", in: repo)
        try await pushed.disk.git("switch", "--quiet", "main", in: repo)
        try pushed.disk.write("a.txt", "main\n", in: repo)
        try await pushed.disk.commitAll("main work", in: repo)
        await pushed.project.refreshGit()
        return Picking(pushed: pushed, pick: pick, clash: clash)
    }

    @Test("A pick tells what it applied with View commits; again it is nothing to cherry-pick")
    func picked() async throws {
        let picking = try await picking()
        let (pushed, pick) = (picking.pushed, picking.pick)
        let short = String(pick.prefix(7))
        let outcome = await CommitCherryPick.run(pick, in: pushed.project, details: pushed.disk.client)
        #expect(
            outcome
                == .done(
                    GitActionReport(title: "Cherry-picked \(short) into main", detail: "1 file", showsCommits: true)
                )
        )
        let again = await CommitCherryPick.run(pick, in: pushed.project, details: pushed.disk.client)
        #expect(
            again == .done(GitActionReport(title: "Nothing to cherry-pick", detail: "main already has these changes"))
        )
    }

    @Test("A pick on conflicts stays in the main checkout as a cherry-pick, named so")
    func stopped() async throws {
        let picking = try await picking()
        let (pushed, clash) = (picking.pushed, picking.clash)
        let outcome = await CommitCherryPick.run(clash, in: pushed.project, details: pushed.disk.client)
        guard case .stopped(let stop) = outcome else {
            Issue.record("expected a stop, got \(outcome)")
            return
        }
        #expect(pushed.project.gitState.inProgress?.kind == .cherryPick)
        #expect(OperationText.stopTitle(stop) == "Cherry-pick stopped on conflicts")
        #expect(OperationText.sentence(stop) == "Cherry-picking \(clash.prefix(7)) · 1 file with conflicts")
        #expect(OperationText.branchState(stop) == "· cherry-picking")
        #expect(OperationText.abortTitle(stop) == "Abort cherry-pick")
        #expect(
            OperationText.stoppedHint(stop)
                == "A cherry-pick is stopped in your main checkout. Continue or abort it first"
        )
    }
}

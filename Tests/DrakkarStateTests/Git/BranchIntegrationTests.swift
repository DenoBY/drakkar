import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Merge and Rebase of a branch's menu", .serialized)
struct BranchIntegrationTests {
    /// `main` of an opened repository and `topic` forked from it; with `clash` both change `a.txt`.
    private func forked(clash: Bool = false, gitThroughHost: Bool = false) async throws -> Pushed {
        let pushed = try await Pushed(gitThroughHost: gitThroughHost)
        try await pushed.disk.git("switch", "--quiet", "-c", "topic", in: pushed.repo)
        try pushed.disk.write("t1.txt", "1\n", in: pushed.repo)
        try await pushed.disk.commitAll("topic one", in: pushed.repo)
        try pushed.disk.write("t2.txt", "2\n", in: pushed.repo)
        if clash { try pushed.disk.write("a.txt", "topic\n", in: pushed.repo) }
        try await pushed.disk.commitAll("topic two", in: pushed.repo)
        try await pushed.disk.git("switch", "--quiet", "main", in: pushed.repo)
        try pushed.disk.write("m.txt", "main\n", in: pushed.repo)
        if clash { try pushed.disk.write("a.txt", "main\n", in: pushed.repo) }
        try await pushed.disk.commitAll("main work", in: pushed.repo)
        await pushed.project.refreshGit()
        return pushed
    }

    @Test("Merge tells what came in, with View commits")
    func merged() async throws {
        let pushed = try await forked()
        let outcome = await BranchIntegration.run(.merge, "topic", in: pushed.project, details: pushed.disk.client)
        #expect(
            outcome
                == .done(
                    GitActionReport(title: "Merged topic into main", detail: "2 commits, 2 files", showsCommits: true)
                )
        )
    }

    @Test("Rebase tells how many commits it replayed, through this Mac's host too", arguments: [false, true])
    func rebased(gitThroughHost: Bool) async throws {
        let pushed = try await forked(gitThroughHost: gitThroughHost)
        let outcome = await BranchIntegration.run(.rebase, "topic", in: pushed.project, details: pushed.disk.client)
        #expect(
            outcome
                == .done(
                    GitActionReport(title: "Rebased main onto topic", detail: "1 commit replayed", showsCommits: true)
                )
        )
    }

    @Test("A branch already in is up to date, with no View commits")
    func upToDate() async throws {
        let pushed = try await forked()
        _ = await BranchIntegration.run(.merge, "topic", in: pushed.project, details: pushed.disk.client)
        let again = await BranchIntegration.run(.merge, "topic", in: pushed.project, details: pushed.disk.client)
        #expect(
            again == .done(GitActionReport(title: "main is up to date", detail: "It already has everything of topic"))
        )
    }

    @Test("A stop on conflicts stays in the main checkout, where the project sees it")
    func stopped() async throws {
        let pushed = try await forked(clash: true)
        let outcome = await BranchIntegration.run(.merge, "topic", in: pushed.project, details: pushed.disk.client)
        guard case .stopped(let stop) = outcome else {
            Issue.record("expected a stop, got \(outcome)")
            return
        }
        #expect(stop.conflictedPaths == ["a.txt"])
        #expect(pushed.project.gitState.inProgress?.isSameStop(as: stop) == true)
        #expect(OperationText.stopTitle(stop) == "Merge stopped on conflicts")
    }

    @Test("git's refusal is Merge failed with git's lines, and nothing changes")
    func refused() async throws {
        let pushed = try await forked()
        try pushed.disk.write("t1.txt", "untracked\n", in: pushed.repo)
        let outcome = await BranchIntegration.run(.merge, "topic", in: pushed.project, details: pushed.disk.client)
        guard case .failed(let message) = outcome else {
            Issue.record("expected a failure, got \(outcome)")
            return
        }
        #expect(message.title == "Merge failed")
        #expect(message.alert?.contains("t1.txt") == true)
        #expect(pushed.project.gitState.inProgress == nil)
    }
}

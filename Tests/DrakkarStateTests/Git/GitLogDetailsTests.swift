import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Git details whose messages and branches are set per commit; reads of a held commit wait.
private final class CommitDetailsFake: GitDetails {
    let messages = Mutex<[String: String]>([:])
    let branches = Mutex<[String: [String]]>([:])
    /// Reads of commits by hash, held until released.
    let holds = HeldReads()
    /// Reads that came back, held ones too.
    let finished = Mutex(0)

    func commitMessage(of commit: String, in repository: URL) async throws -> String {
        await holds.pass(commit)
        defer { finished.withLock { $0 += 1 } }
        return messages.withLock { $0[commit] } ?? commit
    }

    func branches(containing commit: String, in repository: URL) async throws -> [String] {
        await holds.pass(commit)
        defer { finished.withLock { $0 += 1 } }
        return branches.withLock { $0[commit] } ?? []
    }

    func userName(in repository: URL) async throws -> String? { "me" }
    func trackedFiles(in repository: URL) async throws -> [String] { [] }
    func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat] { [] }
    func unpushedNumstat(of tip: String, in repository: URL) async throws -> [DiffStat] { [] }
    func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef? { nil }
    func remotes(in repository: URL) async throws -> [String] { ["origin"] }
    func pushRemote(of branch: String, in repository: URL) async throws -> String? { nil }
    func pushDefault(in repository: URL) async throws -> String? { nil }
    func createdFrom(_ branch: String, in repository: URL) async throws -> String? { nil }
}

@MainActor
@Suite("Git log details", .timeLimit(.minutes(1)))
struct GitLogDetailsTests {
    private func open(_ hashes: [String]) async -> (harness: Harness, project: ProjectStore) {
        var repository = FakeRepository()
        repository.commits = hashes.map { commit($0, "Subject of \($0)") }
        let harness = Harness(repository: repository)
        return (harness, await harness.open())
    }

    @Test("Selecting a commit reads its message without the subject and the branches that hold it")
    func bodyAndBranches() async {
        let details = CommitDetailsFake()
        details.messages.withLock {
            $0["a1"] = "Add the order page\nacross two lines\n\nWhy it is needed,\nin two lines.\n\nRefs: #12"
        }
        details.branches.withLock { $0["a1"] = ["HEAD", "feature", "main", "origin/main"] }
        let (harness, project) = await open(["a1"])
        let log = GitLogStore(project: project, services: GitScreenServices(details: details, files: NoFiles()))
        await log.reload()
        #expect(await eventually { !log.selectedBranches.isEmpty })
        #expect(log.selectedBody == "Why it is needed, in two lines.\n\nRefs: #12")
        #expect(log.selectedBranches == ["HEAD", "feature", "main", "origin/main"])
        withExtendedLifetime(harness) {}
    }

    @Test("HEAD comes first, then the default branch, then the others in git's order")
    func branchOrder() {
        let branches = ["feature", "main", "origin/main", "HEAD"]
        #expect(GitLogStore.ordered(branches, defaultBranch: "main") == ["HEAD", "main", "feature", "origin/main"])
        #expect(GitLogStore.ordered(branches, defaultBranch: "gone") == ["HEAD", "feature", "main", "origin/main"])
        #expect(GitLogStore.ordered(branches, defaultBranch: nil) == ["HEAD", "feature", "main", "origin/main"])
    }

    @Test("A commit selected while the one before is still read shows only its own message and branches")
    func quickReselection() async {
        let details = CommitDetailsFake()
        details.messages.withLock {
            $0["a1"] = "Old\n\nbody of a1"
            $0["b2"] = "New\n\nbody of b2"
        }
        details.branches.withLock {
            $0["a1"] = ["a1-branch"]
            $0["b2"] = ["b2-branch"]
        }
        details.holds.hold("a1")
        let (harness, project) = await open(["a1", "b2"])
        let log = GitLogStore(project: project, services: GitScreenServices(details: details, files: NoFiles()))
        await log.reload()
        #expect(log.selectedHash == "a1")
        #expect(await eventually { details.holds.waiting == 2 })
        log.select("b2")
        #expect(await eventually { log.selectedBranches == ["b2-branch"] })
        #expect(await eventually { log.selectedBody == "body of b2" })
        // The held reads of a1 come back now and must not land.
        details.holds.release()
        #expect(await eventually { details.finished.withLock { $0 } == 4 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(log.selectedBody == "body of b2")
        #expect(log.selectedBranches == ["b2-branch"])
        withExtendedLifetime(harness) {}
    }

    @Test("A reload that keeps the selection reads the branches that hold it again")
    func reloadRereadsBranches() async {
        let details = CommitDetailsFake()
        details.branches.withLock { $0["a1"] = ["main"] }
        let (harness, project) = await open(["a1"])
        let log = GitLogStore(project: project, services: GitScreenServices(details: details, files: NoFiles()))
        await log.reload()
        #expect(await eventually { log.selectedBranches == ["main"] })
        details.branches.withLock { $0["a1"] = ["main", "origin/main"] }
        await log.reload()
        #expect(log.selectedHash == "a1")
        #expect(await eventually { log.selectedBranches == ["main", "origin/main"] })
        withExtendedLifetime(harness) {}
    }

    @Test(
        "The body leaves out the subject, joins the lines of a paragraph and keeps lists, trailers and blank lines",
        arguments: [
            ("Subject only", ""),
            ("Subject\n\n", ""),
            ("Subject\non two lines\n\nBody", "Body"),
            ("S\n\nOne\ntwo\n\n\nthree", "One two\n\n\nthree"),
            ("S\n\nList:\n- one\n  on\n* two\n1. three\n2) four", "List:\n- one on\n* two\n1. three\n2) four"),
            ("S\n\nText\nCo-authored-by: A <a@b.c>\nRefs: #1", "Text\nCo-authored-by: A <a@b.c>\nRefs: #1"),
            ("S\r\n\r\nWindows\r\nlines", "Windows lines"),
        ]
    )
    func body(message: String, body: String) {
        #expect(GitLogStore.body(of: message) == body)
    }
}

import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The real git details that count the spans whose diffs are read.
private final class CountedDetails: GitDetails {
    let git: CLIGitClient
    let spansRead = Mutex(0)

    init(_ git: CLIGitClient) { self.git = git }

    func changedFiles(over spans: [CommitSpan: [String]], in repository: URL) async throws
        -> [CommitSpan: [FileChange]]
    {
        spansRead.withLock { $0 += spans.count }
        return try await git.changedFiles(over: spans, in: repository)
    }

    func commitMessage(of commit: String, in repository: URL) async throws -> String {
        try await git.commitMessage(of: commit, in: repository)
    }
    func branches(containing commit: String, in repository: URL) async throws -> [String] {
        try await git.branches(containing: commit, in: repository)
    }
    func userName(in repository: URL) async throws -> String? { try await git.userName(in: repository) }
    func userEmail(in repository: URL) async throws -> String? { try await git.userEmail(in: repository) }
    func trackedFiles(in repository: URL) async throws -> [String] { try await git.trackedFiles(in: repository) }
    func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat] {
        try await git.numstat(from: base, to: tip, in: repository)
    }
    func unpushedChangedFiles(of tip: String, in repository: URL) async throws -> [FileChange]? {
        try await git.unpushedChangedFiles(of: tip, in: repository)
    }
    func unpushedCommits(of tip: String, in repository: URL) async throws -> [String] {
        try await git.unpushedCommits(of: tip, in: repository)
    }
    func changedFiles(ofCommits commits: [String], in repository: URL) async throws -> [String: CommitChanges] {
        try await git.changedFiles(ofCommits: commits, in: repository)
    }
    func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef? {
        try await git.upstream(of: branch, in: repository)
    }
    func remotes(in repository: URL) async throws -> [String] { try await git.remotes(in: repository) }
    func pushRemote(of branch: String, in repository: URL) async throws -> String? {
        try await git.pushRemote(of: branch, in: repository)
    }
    func pushDefault(in repository: URL) async throws -> String? { try await git.pushDefault(in: repository) }
    func createdFrom(_ branch: String, in repository: URL) async throws -> String? {
        try await git.createdFrom(branch, in: repository)
    }
}

@Suite("Push selection", .serialized, .hangGuard)
@MainActor
struct PushStoreSelectionTests {
    /// Commits a change to `path` in the repository and returns the commit.
    @discardableResult
    private func commit(_ path: String, _ content: String, in pushed: Pushed) async throws -> String {
        try pushed.disk.write(path, content, in: pushed.repo)
        return try await pushed.disk.commitAll("change \(path)", in: pushed.repo)
    }

    /// Push of the repository's branch, loaded.
    private func loaded(_ pushed: Pushed) async -> PushStore {
        let store = pushed.pushStore()
        await store.load()
        return store
    }

    /// Waits until the files of the selected commits are read.
    private func filesRead(_ store: PushStore) async -> Bool {
        await eventually { store.selectedCommits.allSatisfy { store.files[$0.hash] != nil } }
    }

    @Test("Push opens on all changes: a deleted file is marked deleted, and only someone else's author is shown")
    func opensOnAllChanges() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("config", "user.name", "Test Author", in: pushed.repo)
        try await pushed.disk.git("rm", "--quiet", "shared.txt", in: pushed.repo)
        try await commit("new.txt", "new\n", in: pushed)
        try await pushed.disk.git(
            "commit",
            "--quiet",
            "--allow-empty",
            "--author=Anna <anna@example.com>",
            "-m",
            "Anna's",
            in: pushed.repo
        )

        let store = await loaded(pushed)
        #expect(store.selection == .allChanges)
        #expect(store.anchor == nil)
        #expect(store.selectedCommits.isEmpty)
        #expect(
            store.selectedFiles == [
                GitFileEntry(path: "new.txt", kind: .added, additions: 1, deletions: 0),
                GitFileEntry(path: "shared.txt", kind: .deleted, additions: 0, deletions: 1),
            ]
        )
        #expect(store.outgoing.map(\.author) == ["Anna", "Test Author"])
        #expect(store.outgoing.map(store.showsAuthor(of:)) == [true, false])
    }

    @Test("⌘-click adds and takes out, the last taken out shows all changes; ⇧-click spans from the anchor")
    func clicks() async throws {
        let pushed = try await Pushed()
        for index in 1...4 { try await commit("f\(index).txt", "\(index)\n", in: pushed) }
        let store = await loaded(pushed)
        let hashes = store.outgoing.map(\.hash)
        try #require(hashes.count == 4)

        store.toggle(hashes[1])
        #expect(store.selection == .commits([hashes[1]]))
        store.toggle(hashes[3])
        #expect(store.selection == .commits([hashes[1], hashes[3]]))
        #expect(store.anchor == hashes[3])
        #expect(await filesRead(store))
        #expect(store.selectedFiles.map(\.path) == ["f1.txt", "f3.txt"])
        store.toggle(hashes[3])
        #expect(store.selection == .commits([hashes[1]]))
        store.toggle(hashes[1])
        #expect(store.selection == .allChanges)
        #expect(store.anchor == nil)

        store.select(hashes[0])
        store.extendSelection(to: hashes[2])
        #expect(store.selection == .commits(Set(hashes[0...2])))
        #expect(store.anchor == hashes[0])
        store.extendSelection(to: hashes[1])
        #expect(store.selection == .commits(Set(hashes[0...1])))
        #expect(await filesRead(store))
        #expect(store.selectedFiles.map(\.path) == ["f3.txt", "f4.txt"])
    }

    @Test("↑↓ go one commit from the anchor; ↑ from the first shows all changes, ↓ from it the first commit")
    func arrows() async throws {
        let pushed = try await Pushed()
        for index in 1...3 { try await commit("f\(index).txt", "\(index)\n", in: pushed) }
        let store = await loaded(pushed)
        let hashes = store.outgoing.map(\.hash)
        try #require(hashes.count == 3)

        store.step(by: -1)
        #expect(store.selection == .allChanges)
        store.step(by: 1)
        #expect(store.selection == .commits([hashes[0]]))
        store.step(by: -1)
        #expect(store.selection == .allChanges)

        store.select(hashes[1])
        store.extendSelection(to: hashes[2])
        store.step(by: 1)
        #expect(store.selection == .commits([hashes[2]]))
        store.step(by: 1)
        #expect(store.selection == .commits([hashes[2]]))
        store.step(by: -1)
        store.step(by: -1)
        #expect(store.selection == .commits([hashes[0]]))
        #expect(await filesRead(store))
        #expect(store.selectedFiles.map(\.path) == ["f3.txt"])
    }

    /// Lines `git diff --numstat` counts in `paths` from `base` to `tip`.
    private func gitCounts(_ pushed: Pushed, _ base: String, _ tip: String, _ paths: String...) async throws -> [Int] {
        let line = try await pushed.disk.git(
            ["diff", "--numstat", "--find-renames", base, tip, "--"] + paths,
            in: pushed.repo
        )
        return line.split(separator: "\t").prefix(2).compactMap { Int($0) }
    }

    /// Selects every outgoing commit.
    private func selectAll(_ store: PushStore) {
        guard let first = store.outgoing.first, let last = store.outgoing.last else { return }
        store.select(first.hash)
        store.extendSelection(to: last.hash)
    }

    @Test(
        "A file several selected commits change is one, with the counts of git's diff; added and then deleted is left out"
    )
    func zippedCommits() async throws {
        let pushed = try await Pushed()
        try pushed.disk.write("tmp.txt", "for a while\n", in: pushed.repo)
        try pushed.disk.write("f.txt", "a\n", in: pushed.repo)
        try pushed.disk.write("shared.txt", "one\ntwo\n", in: pushed.repo)
        try await pushed.disk.commitAll("add", in: pushed.repo)
        try await pushed.disk.git("rm", "--quiet", "tmp.txt", in: pushed.repo)
        try pushed.disk.write("f.txt", "a\nb\n", in: pushed.repo)
        try pushed.disk.write("shared.txt", "three\n", in: pushed.repo)
        try await pushed.disk.commitAll("change", in: pushed.repo)

        let store = await loaded(pushed)
        let hashes = store.outgoing.map(\.hash)
        try #require(hashes.count == 2)
        store.select(hashes[0])
        store.toggle(hashes[1])
        #expect(await filesRead(store))
        #expect(try await gitCounts(pushed, "origin/main", "HEAD", "shared.txt") == [1, 1])
        let zipped = [
            GitFileEntry(path: "f.txt", kind: .added, additions: 2, deletions: 0),
            GitFileEntry(path: "shared.txt", kind: .modified, additions: 1, deletions: 1),
        ]
        #expect(await eventually { store.selectedFiles == zipped })
    }

    @Test("A merge selected with the commits it merged has their files once, with the counts of git's diff")
    func mergeWithItsCommits() async throws {
        let pushed = try await Pushed()
        try await pushed.disk.git("switch", "--quiet", "-c", "side", in: pushed.repo)
        try await commit("x.txt", "one\n", in: pushed)
        try await commit("x.txt", "one\ntwo\n", in: pushed)
        try await commit("shared.txt", "one\nmore\n", in: pushed)
        try await pushed.disk.git("switch", "--quiet", "main", in: pushed.repo)
        try await pushed.disk.git("merge", "--quiet", "--no-ff", "--no-edit", "side", in: pushed.repo)

        let store = await loaded(pushed)
        #expect(store.outgoing.count == 4)
        selectAll(store)
        #expect(await filesRead(store))
        #expect(try await gitCounts(pushed, "origin/main", "HEAD", "x.txt") == [2, 0])
        #expect(try await gitCounts(pushed, "origin/main", "HEAD", "shared.txt") == [1, 0])
        let once = [
            GitFileEntry(path: "x.txt", kind: .added, additions: 2, deletions: 0),
            GitFileEntry(path: "shared.txt", kind: .modified, additions: 1, deletions: 0),
        ]
        #expect(await eventually { store.selectedFiles == once })
    }

    @Test("A file changed three times, a line put back among them, has the counts of git's diff, not their sum")
    func lineEditedBack() async throws {
        let pushed = try await Pushed()
        try await commit("f.txt", "a\nb\nc\n", in: pushed)
        try await pushed.disk.git("push", "--quiet", "origin", "main", in: pushed.repo)
        try await commit("f.txt", "a\nB\nc\n", in: pushed)
        try await commit("f.txt", "a\nB\nc\nd\n", in: pushed)
        try await commit("f.txt", "a\nb\nc\nd\n", in: pushed)

        let store = await loaded(pushed)
        #expect(store.outgoing.count == 3)
        selectAll(store)
        #expect(await filesRead(store))
        #expect(try await gitCounts(pushed, "origin/main", "HEAD", "f.txt") == [1, 0])
        let edited = [GitFileEntry(path: "f.txt", kind: .modified, additions: 1, deletions: 0)]
        #expect(await eventually { store.selectedFiles == edited })
    }

    @Test("A ⇧-range of commits that follow one another reads every file's counts with one diff")
    func chainReadOnce() async throws {
        let pushed = try await Pushed()
        try await commit("f.txt", "f\n", in: pushed)
        try await commit("g.txt", "g\n", in: pushed)
        try await pushed.disk.git("push", "--quiet", "origin", "main", in: pushed.repo)
        try await commit("f.txt", "f\nF\n", in: pushed)
        try pushed.disk.write("g.txt", "g\nG\n", in: pushed.repo)
        try await commit("f.txt", "f\n", in: pushed)
        try await commit("g.txt", "g\nH\n", in: pushed)
        try await commit("h.txt", "h\n", in: pushed)

        let details = CountedDetails(pushed.disk.client)
        let store = PushStore(project: pushed.project, details: details)
        await store.load()
        #expect(store.outgoing.count == 4)
        selectAll(store)
        #expect(await filesRead(store))
        let hashes = store.outgoing.map(\.hash)
        #expect(try await gitCounts(pushed, "\(hashes[3])^", hashes[2], "f.txt") == [])
        #expect(try await gitCounts(pushed, "\(hashes[2])^", hashes[1], "g.txt") == [1, 0])
        let counted = [
            GitFileEntry(path: "f.txt", kind: .modified, additions: 0, deletions: 0),
            GitFileEntry(path: "g.txt", kind: .modified, additions: 1, deletions: 0),
            GitFileEntry(path: "h.txt", kind: .added, additions: 1, deletions: 0),
        ]
        #expect(await eventually { store.selectedFiles == counted })
        #expect(details.spansRead.withLock { $0 } == 1)
    }

    @Test("A file renamed and then changed is one, under its new name")
    func renamedThenChanged() async throws {
        let pushed = try await Pushed()
        let lines = (1...10).map { "line \($0)\n" }.joined()
        try await commit("old.txt", lines, in: pushed)
        try await pushed.disk.git("push", "--quiet", "origin", "main", in: pushed.repo)
        try await pushed.disk.git("mv", "old.txt", "new.txt", in: pushed.repo)
        try await pushed.disk.commitAll("move", in: pushed.repo)
        try await commit("new.txt", lines + "eleven\n", in: pushed)

        let store = await loaded(pushed)
        selectAll(store)
        #expect(await filesRead(store))
        #expect(try await gitCounts(pushed, "origin/main", "HEAD", "old.txt", "new.txt") == [1, 0])
        let renamed = [GitFileEntry(path: "new.txt", oldPath: "old.txt", kind: .renamed, additions: 1, deletions: 0)]
        #expect(await eventually { store.selectedFiles == renamed })
    }

    /// Makes `feature` from `main` that deletes `shared.txt` and adds `mine.txt`, then gets `emptyCommits`, merges
    /// two pushed branches with nothing in common and adds a line to `mine.txt`.
    private func mergedTwoPushedBranches(_ pushed: Pushed, emptyCommits: Int = 0) async throws {
        for side in ["left", "right"] {
            try await pushed.disk.git("switch", "--quiet", "--orphan", side, in: pushed.repo)
            try await commit("\(side).txt", "\(side)\n", in: pushed)
            try await pushed.disk.git("push", "--quiet", "origin", side, in: pushed.repo)
        }
        try await pushed.disk.git("switch", "--quiet", "-c", "feature", "main", in: pushed.repo)
        try await pushed.disk.git("rm", "--quiet", "shared.txt", in: pushed.repo)
        try await commit("mine.txt", "mine\n", in: pushed)
        if emptyCommits > 0 { try await addEmptyCommits(emptyCommits, in: pushed) }
        for side in ["left", "right"] {
            try await pushed.disk.git(
                "merge",
                "--quiet",
                "--no-edit",
                "--allow-unrelated-histories",
                "origin/\(side)",
                in: pushed.repo
            )
        }
        try await commit("mine.txt", "mine\nmore\n", in: pushed)
    }

    /// Adds `count` commits that change nothing to the checked-out `feature`, with one git process.
    private func addEmptyCommits(_ count: Int, in pushed: Pushed) async throws {
        let commit = "commit refs/heads/feature\ncommitter Test <test@example.com> 1700000000 +0000\ndata 5\nempty\n"
        let stream = (0..<count).map { $0 == 0 ? commit + "from refs/heads/feature^0\n\n" : commit + "\n" }.joined()
        let result = try await pushed.disk.runner.run(
            ProcessRequest(
                executable: "git",
                arguments: ["fast-import", "--quiet"],
                currentDirectory: pushed.repo,
                input: Data(stream.utf8)
            )
        )
        try #require(result.succeeded, "\(result.stderrText)")
    }

    @Test("A branch without upstream that merged two pushed branches of their own zips its commits, not theirs")
    func independentStarts() async throws {
        let pushed = try await Pushed()
        try await mergedTwoPushedBranches(pushed)

        let store = await loaded(pushed)
        #expect(store.redirect == nil)
        #expect(store.outgoing.count == 4)
        #expect(
            store.totals == [
                GitFileEntry(path: "mine.txt", kind: .added, additions: 2, deletions: 0),
                GitFileEntry(path: "shared.txt", kind: .deleted, additions: 0, deletions: 1),
            ]
        )
        let first = try #require(store.outgoing.last?.hash)
        #expect(store.files[first]?.map(\.path) == ["mine.txt", "shared.txt"])
    }

    @Test("Of independent starts, a file the merge of a pushed commit also changed counts only the branch's lines")
    func independentStartsMergedLines() async throws {
        let pushed = try await Pushed()
        let lines = (1...20).map { "\($0)\n" }.joined()
        try await commit("f.txt", lines, in: pushed)
        try await pushed.disk.git("push", "--quiet", "origin", "main", in: pushed.repo)
        try await pushed.disk.git("switch", "--quiet", "-c", "side", in: pushed.repo)
        try await commit("f.txt", lines + (1...10).map { "side \($0)\n" }.joined(), in: pushed)
        try await pushed.disk.git("push", "--quiet", "origin", "side", in: pushed.repo)
        try await pushed.disk.git("switch", "--quiet", "main", in: pushed.repo)
        try await commit("g.txt", "g\n", in: pushed)
        try await pushed.disk.git("push", "--quiet", "origin", "main", in: pushed.repo)
        try await pushed.disk.git("switch", "--quiet", "-c", "feature", in: pushed.repo)
        try await commit("f.txt", "a1\n" + lines, in: pushed)
        try await pushed.disk.git("merge", "--quiet", "--no-edit", "origin/side", in: pushed.repo)
        let merged = try await pushed.disk.git("show", "HEAD:f.txt", in: pushed.repo)
        try await commit("f.txt", merged.replacingOccurrences(of: "a1\n", with: "a1\na2\n") + "\n", in: pushed)

        let store = await loaded(pushed)
        #expect(store.outgoing.count == 3)
        #expect(store.totals == [GitFileEntry(path: "f.txt", kind: .modified, additions: 2, deletions: 0)])
    }

    @Test("Of independent starts, all changes zip every commit of the branch, also the ones past those listed")
    func independentStartsPastListed() async throws {
        let pushed = try await Pushed()
        try await mergedTwoPushedBranches(pushed, emptyCommits: 500)
        let first = try await pushed.disk.git("rev-parse", "feature~503", in: pushed.repo)

        let store = await loaded(pushed)
        #expect(store.outgoing.count == 500)
        #expect(!store.outgoing.contains { $0.hash == first })
        #expect(
            store.totals == [
                GitFileEntry(path: "mine.txt", kind: .added, additions: 2, deletions: 0),
                GitFileEntry(path: "shared.txt", kind: .deleted, additions: 0, deletions: 1),
            ]
        )
        #expect(store.files[first] == nil)
        #expect(store.files[store.outgoing[0].hash]?.map(\.path) == ["mine.txt"])
    }
}

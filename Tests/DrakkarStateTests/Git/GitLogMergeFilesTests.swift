import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git log files of a merge commit", .serialized)
struct GitLogMergeFilesTests {
    /// `main` merged `topic`: clean, or with `a.txt` resolved by hand; the log read and the merge selected.
    private func selectedMerge(clash: Bool) async throws -> (Pushed, GitLogStore) {
        let pushed = try await Pushed()
        let repo = pushed.repo
        try await pushed.disk.git("switch", "--quiet", "-c", "topic", in: repo)
        try pushed.disk.write("t.txt", "topic\n", in: repo)
        if clash { try pushed.disk.write("a.txt", "topic\n", in: repo) }
        try await pushed.disk.commitAll("topic work", in: repo)
        try await pushed.disk.git("switch", "--quiet", "main", in: repo)
        try pushed.disk.write("m.txt", "main\n", in: repo)
        if clash { try pushed.disk.write("a.txt", "main\n", in: repo) }
        try await pushed.disk.commitAll("main work", in: repo)
        if clash {
            _ = try? await pushed.disk.git("merge", "--quiet", "topic", in: repo)
            try pushed.disk.write("a.txt", "both\n", in: repo)
            try await pushed.disk.git("add", "a.txt", in: repo)
            try await pushed.disk.git("commit", "--quiet", "--no-edit", in: repo)
        } else {
            try await pushed.disk.git("merge", "--quiet", "--no-edit", "topic", in: repo)
        }
        await pushed.project.refreshGit()
        let log = GitLogStore(
            project: pushed.project,
            services: GitScreenServices(details: pushed.disk.client, files: DiskFiles(runner: SystemProcessRunner()))
        )
        await log.reload()
        log.select(try #require(log.commits.first))
        #expect(await eventually { !log.selectedParents.isEmpty })
        return (pushed, log)
    }

    @Test("A clean merge has no files of its own, a group per parent, and says it merged cleanly")
    func clean() async throws {
        let (_, log) = try await selectedMerge(clash: false)
        #expect(log.selectedFiles.isEmpty)
        #expect(log.selectedParents.map(\.subject) == ["main work", "topic work"])
        #expect(log.selectedParents.map { $0.files.map(\.path) } == [["t.txt"], ["m.txt"]])
        #expect(log.selectedMergeLine == "Merge of topic · merged cleanly")
    }

    @Test("A merge resolved by hand has those files on top and says how many")
    func resolvedByHand() async throws {
        let (_, log) = try await selectedMerge(clash: true)
        #expect(log.selectedFiles.map(\.path) == ["a.txt"])
        #expect(log.selectedMergeLine == "Merge of topic · 1 file resolved by hand")
    }

    @Test("A file of the first parent's group compares against the first parent; of another, against its own")
    func parentToCompare() async throws {
        let (_, log) = try await selectedMerge(clash: false)
        let state = GitLogPanelState(store: log)
        #expect(state.parentToCompare(group: 0) == nil)
        #expect(state.parentToCompare(group: 1) == log.selectedParents[1].hash)
        #expect(state.parentToCompare(group: 2) == nil)
    }
}

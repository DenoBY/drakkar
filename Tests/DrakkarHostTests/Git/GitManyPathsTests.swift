import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("git with more paths than a command line holds", .enabled(if: TempRepository.gitAvailable))
struct GitManyPathsTests {
    @Test("A diff and a numstat of 3000 paths run in batches and come back whole, in git's order")
    func diffAndNumstatInBatches() async throws {
        let repo = try await TempRepository()
        let folder = String(repeating: "a-folder-with-a-rather-long-name-", count: 2)
        let paths = (0..<3000).map { String(format: "\(folder)/file-of-the-diff-number-%05d.txt", $0) }
        for path in paths { try repo.write(path, "x\n") }
        _ = try await repo.commitAll("Many")
        for path in paths { try repo.write(path, "x\ny\n") }
        let runner = RecordingProcesses()
        let git = CLIGitClient(runner: runner)
        // The paths come in no order: the batches run them sorted and join their output.
        let shuffled = Array(paths.reversed())
        let diffs = try await git.diff(.workingTree, paths: shuffled, contextLines: 3, in: repo.url)
        #expect(diffs.map(\.change.path) == paths)
        let stats = try await git.numstat(.workingTree, paths: shuffled, in: repo.url)
        #expect(stats.map(\.path) == paths)
        #expect(stats.allSatisfy { $0.additions == 1 && $0.deletions == 0 })
        let diffRuns = runner.requests.filter { $0.arguments.contains("diff") }
        #expect(diffRuns.count == 6)
        #expect(diffRuns.allSatisfy { $0.arguments.count < CLIGitClient.pathsOnCommandLine + 20 })
    }
}

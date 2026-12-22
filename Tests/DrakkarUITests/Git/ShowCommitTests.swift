import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Commit… while other git work starts", .hangGuard)
struct ShowCommitTests {
    /// Runs git, holding `git commit` until the test opens ``commits``.
    private final class HeldCommits: ProcessRunner, Sendable {
        let commits = Latch()
        let commitStarted: AsyncStream<Void>
        private let started: AsyncStream<Void>.Continuation
        private let runner = SystemProcessRunner()

        init() {
            (commitStarted, started) = AsyncStream.makeStream()
        }

        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            if request.arguments.contains("commit") {
                started.yield()
                await commits.wait()
            }
            return try await runner.run(request)
        }

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            runner.stream(request)
        }
    }

    /// Reads files, holding each read until the test opens ``reads``.
    private final class HeldReads: FileReader {
        let reads = Latch()
        let readStarted: AsyncStream<Void>
        private let started: AsyncStream<Void>.Continuation

        init() {
            (readStarted, started) = AsyncStream.makeStream()
        }

        func read(_ file: URL, limit: Int) async -> Data? {
            started.yield()
            await reads.wait()
            return try? Data(contentsOf: file).prefix(limit)
        }
    }

    @Test("A commit that starts while Commit… reads the changes keeps its place: the window does not open over it")
    func commitStartsWhileReading() async throws {
        let runner = HeldCommits()
        let bench = try BenchProject(name: "commit", runner: runner)
        defer { bench.remove() }
        try await bench.run(["init", "-q", "-b", "main"])
        try await bench.run(["commit", "-q", "--allow-empty", "-m", "initial"])
        try Data("new\n".utf8).write(to: bench.root.appending(path: "new.txt"))
        await bench.store.refreshRepository()
        await bench.store.refreshGit()
        let reads = HeldReads()
        let feature = GitFeature(services: GitScreenServices(details: bench.git, files: reads), hooks: WindowHooks())
        let project = bench.store

        let answers = Mutex<[Bool]>([])
        let request = CommitRequest(copy: project.main, allFiles: false, message: nil) { committed in
            answers.withLock { $0.append(committed) }
        }
        let opening = Task { await feature.showCommit(project, request: request) }
        var readStarted = reads.readStarted.makeAsyncIterator()
        await readStarted.next()

        let running = CommitStore(
            project: project,
            services: GitScreenServices(details: bench.git, files: DiskFiles(runner: SystemProcessRunner())),
            allFiles: true,
            message: "work"
        )
        await running.load()
        let committing = Task { await running.commit() }
        var commitStarted = runner.commitStarted.makeAsyncIterator()
        await commitStarted.next()
        let git = feature.state(of: project)
        git.actions.commit = running
        #expect(git.isBusy)

        reads.reads.open()
        #expect(await opening.value == nil)
        #expect(answers.withLock { $0 } == [false])
        #expect(git.actions.commit === running)
        #expect(git.isBusy)

        runner.commits.open()
        _ = await committing.value
    }
}

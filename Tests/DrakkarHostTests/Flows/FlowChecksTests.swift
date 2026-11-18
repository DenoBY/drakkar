import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The runner of the flows' checks on a check on the files a reply changed: it compares the trees of the pane's
/// folders from the user's message to the finish.
@Suite("Flow checks on changed files", .hangGuard)
struct FlowChecksTests {
    /// Runs nothing: counts the commands and fails each.
    private final class FailingCommands: ProcessRunner, Sendable {
        let count = Mutex(0)

        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            count.withLock { $0 += 1 }
            return ProcessResult(status: 1, stdout: Data("fail".utf8))
        }

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            AsyncThrowingStream { $0.finish() }
        }
    }

    /// The tree of each folder by name, and how long reading one takes.
    private final class Trees: Sendable {
        let trees = Mutex<[String: String]>([:])
        let delay = Mutex<Duration?>(nil)

        func tree(of folder: URL) async throws -> String {
            if let delay = delay.withLock({ $0 }) { try await Task.sleep(for: delay) }
            return trees.withLock { $0[folder.lastPathComponent] } ?? ""
        }
    }

    private static let tests = FlowLine(
        id: "tests",
        title: "Tests",
        kind: .finishCheck(
            FlowFinishCheck(condition: .filesChanged, action: .command("swift test"), timeLimit: .seconds(30))
        )
    )
    private static let folder = URL(filePath: "/projects/app", directoryHint: .isDirectory)

    private func reply(_ checks: FlowChecks, _ input: String) async -> String? {
        let target = FlowCheckTarget(line: Self.tests, folder: Self.folder, folders: [Self.folder])
        let reply = await checks.reply(to: Data(input.utf8), dialect: ClaudeFlowChecks()) { target }
        return reply.flatMap { String(bytes: $0, encoding: .utf8) }
    }

    private static let prompt = #"{"hook_event_name":"UserPromptSubmit","session_id":"s"}"#
    private static let stop = #"{"hook_event_name":"Stop","session_id":"s"}"#

    @Test("Files changed in this reply: no change since the message, no check; a change runs it")
    func filesChanged() async throws {
        let trees = Trees()
        let commands = FailingCommands()
        let checks = FlowChecks(
            tree: { try await trees.tree(of: $0) },
            commands: commands,
            log: DrakkarLog.silent,
            snapshotLimit: FlowLine.snapshotLimit
        )
        trees.trees.withLock { $0["app"] = "t1" }
        #expect(await reply(checks, Self.prompt) == nil)
        #expect(await reply(checks, Self.stop) == nil)
        #expect(commands.count.withLock { $0 } == 0)

        trees.trees.withLock { $0["app"] = "t2" }
        let output = try #require(await reply(checks, Self.stop))
        #expect(output.contains(#""decision":"block""#), "\(output)")
        #expect(commands.count.withLock { $0 } == 1)
    }

    // A snapshot that waited for git would outlast the hang guard: the guard, not the clock, tells it was given up.
    @Test("A snapshot slower than its limit is given up: the message goes on, and the reply counts as changed")
    func slowSnapshot() async throws {
        let trees = Trees()
        let commands = FailingCommands()
        let checks = FlowChecks(
            tree: { try await trees.tree(of: $0) },
            commands: commands,
            log: DrakkarLog.silent,
            snapshotLimit: .milliseconds(200)
        )
        trees.delay.withLock { $0 = .seconds(3600) }
        #expect(await reply(checks, Self.prompt) == nil)
        let output = try #require(await reply(checks, Self.stop))
        #expect(output.contains(#""decision":"block""#), "\(output)")
        #expect(commands.count.withLock { $0 } == 1)
    }
}

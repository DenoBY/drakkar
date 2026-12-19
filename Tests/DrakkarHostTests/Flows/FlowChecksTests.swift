import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The runner of the flows' checks: how a line's command runs, and, on a check on the files a reply changed, the trees
/// of the pane's folders from the user's message to the finish.
@Suite("Flow checks", .hangGuard)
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

    /// Records the requests and fails each with the output it is given.
    private final class RecordingCommands: ProcessRunner, Sendable {
        let requests = Mutex<[ProcessRequest]>([])
        let output = Mutex("fail")

        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            requests.withLock { $0.append(request) }
            return ProcessResult(status: 1, stdout: Data(output.withLock { $0 }.utf8))
        }

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            AsyncThrowingStream { $0.finish() }
        }
    }

    /// Fails each command with the same output, holding the first until the test opens ``firstGate``.
    private final class HeldFirstCommand: ProcessRunner, Sendable {
        let firstGate = Latch()
        let firstStarted: AsyncStream<Void>
        private let started: AsyncStream<Void>.Continuation
        private let count = Mutex(0)

        init() {
            (firstStarted, started) = AsyncStream.makeStream()
        }

        func run(_ request: ProcessRequest) async throws -> ProcessResult {
            let call = count.withLock { count in
                count += 1
                return count
            }
            if call == 1 {
                started.yield()
                await firstGate.wait()
            }
            return ProcessResult(status: 1, stdout: Data("a.swift:3: new comment".utf8))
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

    // MARK: - Commands

    private static func editCheck(_ command: String) -> FlowLine {
        FlowLine(
            id: "no-comments",
            title: "No comments",
            kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Edit", action: .command(command)))
        )
    }

    private static func edit(session: String = "s") -> String {
        #"{"hook_event_name":"PreToolUse","session_id":"\#(session)","tool_name":"Edit","tool_input":{}}"#
    }

    private func checks(_ commands: any ProcessRunner) -> FlowChecks {
        FlowChecks(tree: { _ in "" }, commands: commands, log: DrakkarLog.silent, snapshotLimit: FlowLine.snapshotLimit)
    }

    private func reply(_ checks: FlowChecks, line: FlowLine, _ input: String) async -> String? {
        let target = FlowCheckTarget(line: line, folder: Self.folder, folders: [Self.folder])
        let reply = await checks.reply(to: Data(input.utf8), dialect: ClaudeFlowChecks()) { target }
        return reply.flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Whether `python3` is on `PATH`: the Linux image of the shared check has none.
    private static let hasPython = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains {
        FileManager.default.isExecutableFile(atPath: "\($0)/python3")
    }

    @Test(
        "A command that starts with #! runs by that line: a failing Python check blocks with its output",
        .enabled(if: hasPython)
    )
    func shebangCommand() async throws {
        let folder = try TempFolder()
        let line = Self.editCheck("#!/usr/bin/env python3\nimport sys\nprint('Comment on line 3')\nsys.exit(1)")
        let target = FlowCheckTarget(line: line, folder: folder.url, folders: [folder.url])
        let checks = checks(TestProcesses())
        let reply = await checks.reply(to: Data(Self.edit().utf8), dialect: ClaudeFlowChecks()) { target }
        let output = try #require(reply.flatMap { String(bytes: $0, encoding: .utf8) })
        #expect(output.contains(#""permissionDecision":"deny""#), "\(output)")
        #expect(output.contains("exit status 1"), "\(output)")
        #expect(output.contains("Comment on line 3"), "\(output)")
    }

    @Test("A command runs as its own program only with #! first; any other goes to /bin/sh as a script")
    func shellOrProgram() async throws {
        let commands = RecordingCommands()
        let checks = checks(commands)
        _ = await reply(checks, line: Self.editCheck("#!/usr/bin/python3 -I\nprint(1)"), Self.edit())
        _ = await reply(checks, line: Self.editCheck("grep -q x\n#!/usr/bin/python3"), Self.edit())
        let requests = commands.requests.withLock { $0 }
        try #require(requests.count == 2)
        #expect(requests[0].scriptIsProgram)
        #expect(requests[0].executable == "/usr/bin/python3")
        #expect(requests[0].script == "#!/usr/bin/python3 -I\nprint(1)")
        #expect(!requests[1].scriptIsProgram)
        #expect(requests[1].executable == "/bin/sh")
        #expect(requests[1].script == "grep -q x\n#!/usr/bin/python3")
    }

    // MARK: - Blocking once

    private static func onceCheck(_ command: String = "lint") -> FlowLine {
        var line = editCheck(command)
        line.setBlocking(.once)
        return line
    }

    private static func denies(_ reply: String?) -> Bool {
        reply?.contains(#""permissionDecision":"deny""#) == true
    }

    @Test("Block once: the first failure blocks, the same objections pass, a new one blocks again")
    func blockOnce() async {
        let commands = RecordingCommands()
        let checks = checks(commands)
        let line = Self.onceCheck()
        commands.output.withLock { $0 = "a.swift:3: new comment\n\nb.swift:9: new comment\n" }
        #expect(Self.denies(await reply(checks, line: line, Self.edit())))
        #expect(await reply(checks, line: line, Self.edit()) == nil)

        commands.output.withLock { $0 = "  b.swift:9: new comment  " }
        #expect(await reply(checks, line: line, Self.edit()) == nil)

        commands.output.withLock { $0 = "b.swift:9: new comment\nc.swift:1: new comment" }
        let blocked = await reply(checks, line: line, Self.edit())
        #expect(Self.denies(blocked))
        #expect(blocked?.contains("c.swift:1") == true)
        #expect(await reply(checks, line: line, Self.edit()) == nil)
    }

    @Test("Block once remembers per session and per line, and forgets when the line's check changes")
    func blockOnceScope() async {
        let commands = RecordingCommands()
        let checks = checks(commands)
        let line = Self.onceCheck()
        #expect(Self.denies(await reply(checks, line: line, Self.edit(session: "one"))))
        #expect(Self.denies(await reply(checks, line: line, Self.edit(session: "two"))))
        #expect(await reply(checks, line: line, Self.edit(session: "one")) == nil)

        var other = Self.onceCheck()
        other.id = "other-check"
        #expect(Self.denies(await reply(checks, line: other, Self.edit(session: "one"))))

        let changed = Self.onceCheck("lint --strict")
        #expect(Self.denies(await reply(checks, line: changed, Self.edit(session: "one"))))
        #expect(await reply(checks, line: changed, Self.edit(session: "one")) == nil)
    }

    @Test("Block once: a silent failure blocks once too; a check that always blocks blocks each time")
    func blockOnceEdges() async {
        let commands = RecordingCommands()
        let checks = checks(commands)
        commands.output.withLock { $0 = "" }
        #expect(Self.denies(await reply(checks, line: Self.onceCheck(), Self.edit())))
        #expect(await reply(checks, line: Self.onceCheck(), Self.edit()) == nil)

        commands.output.withLock { $0 = "same" }
        let always = Self.editCheck("lint")
        #expect(Self.denies(await reply(checks, line: always, Self.edit())))
        #expect(Self.denies(await reply(checks, line: always, Self.edit())))
    }

    @Test("Block once on a finish check: the same objections let the next reply finish")
    func blockOnceFinish() async throws {
        let commands = RecordingCommands()
        let checks = checks(commands)
        var line = FlowLine(id: "tests", title: "Tests", kind: .finishCheck(FlowFinishCheck(action: .command("test"))))
        line.setBlocking(.once)
        let blocked = try #require(await reply(checks, line: line, Self.stop))
        #expect(blocked.contains(#""decision":"block""#), "\(blocked)")
        #expect(await reply(checks, line: line, Self.stop) == nil)
    }

    @Test("Block once: a call whose check started before the agent got the same objections blocks too")
    func blockOnceConcurrentCalls() async {
        let commands = HeldFirstCommand()
        let checks = checks(commands)
        let line = Self.onceCheck()
        let first = Task { await reply(checks, line: line, Self.edit()) }
        var started = commands.firstStarted.makeAsyncIterator()
        await started.next()
        #expect(Self.denies(await reply(checks, line: line, Self.edit())))
        commands.firstGate.open()
        #expect(Self.denies(await first.value))
        #expect(await reply(checks, line: line, Self.edit()) == nil)
    }

    @Test("Block once: objections whose reply was dropped, as the line changed meanwhile, still block")
    func blockOnceDroppedReply() async {
        let commands = RecordingCommands()
        let checks = checks(commands)
        let line = Self.onceCheck()
        let renamed = FlowLine(id: line.id, title: "Renamed", kind: line.kind)
        let calls = Mutex(0)
        let dropped = await checks.reply(to: Data(Self.edit().utf8), dialect: ClaudeFlowChecks()) {
            let call = calls.withLock { count in
                count += 1
                return count
            }
            return FlowCheckTarget(line: call == 1 ? line : renamed, folder: Self.folder, folders: [Self.folder])
        }
        #expect(dropped == nil)
        #expect(Self.denies(await reply(checks, line: line, Self.edit())))
    }
}

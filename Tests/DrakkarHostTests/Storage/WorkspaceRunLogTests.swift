import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The workspace run log the host keeps and a client reads from memory.
@Suite("Workspace run log")
struct WorkspaceRunLogTests {
    private let folder: URL
    private let workspace: URL
    /// The hosts the test's logs reach, held while it runs: a host nothing holds answers no more.
    private let hosts = Hosts()

    private final class Hosts: Sendable {
        let all = Mutex<[InProcessHost]>([])
    }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(
            path: "drakkar-runs-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        workspace = folder.appending(path: "ws-1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    private var file: URL { folder.appending(path: WorkspaceRunFile.fileName) }
    private var key: String { workspace.path(percentEncoded: false) }
    /// A second workspace whose folder exists.
    private var other: String { folder.path(percentEncoded: false) }

    private func run(_ result: WorkspaceCommandRun.Result, at started: Date = Date()) -> WorkspaceCommandRun {
        WorkspaceCommandRun(command: "make setup", started: started, duration: 2.5, result: result, output: "done")
    }

    /// The log of a new host keeping its data in ``folder``, as after a relaunch; it starts loading.
    private func open() async throws -> HostWorkspaceRunLog {
        let host = InProcessHost(storage: .inFolder(folder, log: DrakkarLog.silent))
        hosts.all.withLock { $0.append(host) }
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "runs", name: "Runs"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        return HostWorkspaceRunLog(client: client) { method, error in Issue.record("\(method) failed: \(error)") }
    }

    /// A new log on the same folder, once it has read it.
    private func reload() async throws -> HostWorkspaceRunLog {
        let log = try await open()
        await log.saved()
        return log
    }

    @Test("What is recorded or forgotten before the file is read wins over the file; the file is 0600")
    func beforeLoad() async throws {
        let first = try await open()
        first.record(run(.failed(status: 1)), as: .setup, in: key)
        first.record(run(.succeeded), as: .setup, in: other)
        await first.saved()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? Int) == 0o600)

        let second = try await open()
        second.record(run(.succeeded), as: .setup, in: key)
        second.forget(other)
        await second.saved()
        #expect(second.lastRuns(in: key)?.setup?.result == .succeeded)
        #expect(second.lastRuns(in: other) == nil)
        #expect(try await reload().lastRuns(in: key)?.setup?.result == .succeeded)
    }

    @Test("The last setup and teardown survive a reload; a later run replaces the earlier")
    func survivesReload() async throws {
        let log = try await open()
        log.record(run(.failed(status: 1)), as: .setup, in: key)
        log.record(run(.succeeded), as: .setup, in: key)
        log.record(run(.cancelled), as: .teardown, in: key)
        await log.saved()

        let reloaded = try await reload().lastRuns(in: key)
        #expect(reloaded?.setup?.result == .succeeded)
        #expect(reloaded?.setup?.duration == 2.5 && reloaded?.setup?.output == "done")
        #expect(reloaded?.teardown?.result == .cancelled)
    }

    @Test("A full setup is a third run beside the setup and teardown; it survives a reload and counts as latest")
    func fullSetupRun() async throws {
        let log = try await open()
        let start = Date(timeIntervalSince1970: 1_000_000)
        log.record(run(.succeeded, at: start), as: .setup, in: key)
        log.record(run(.failed(status: 2), at: start + 60), as: .fullSetup, in: key)
        await log.saved()

        let reloaded = try #require(try await reload().lastRuns(in: key))
        #expect(reloaded.setup?.result == .succeeded)
        #expect(reloaded.fullSetup?.result == .failed(status: 2))
        #expect(reloaded.teardown == nil)
        #expect(reloaded.latest == start + 60)

        let old = try JSONDecoder().decode(
            WorkspaceLastRuns.self,
            from: JSONEncoder().encode(WorkspaceLastRuns(setup: run(.succeeded, at: start)))
        )
        #expect(old.fullSetup == nil && old.latest == start)
    }

    @Test("Forgetting a workspace removes its runs from the file too")
    func forgetGoesToFile() async throws {
        let log = try await open()
        log.record(run(.succeeded), as: .setup, in: key)
        log.forget(key)
        #expect(log.lastRuns(in: key) == nil)
        await log.saved()
        #expect(try await reload().lastRuns(in: key) == nil)
    }

    @Test("A workspace whose folder is gone is dropped on reading; so is a project's")
    func goneFolders() async throws {
        let log = try await open()
        log.record(run(.succeeded), as: .setup, in: key)
        log.recordRemoved(RemovedWorkspaceRun(workspace: "ws-2", run: run(.succeeded)), in: key)
        await log.saved()
        try FileManager.default.removeItem(at: workspace)
        let reloaded = try await reload()
        #expect(reloaded.lastRuns(in: key) == nil)
        #expect(reloaded.lastRemoved(in: key) == nil)
    }

    @Test("At most 50 workspaces are kept; those run longest ago go first")
    func capped() {
        let log = WorkspaceRunCache(send: nil)
        let start = Date(timeIntervalSince1970: 1_000_000)
        for index in 0...WorkspaceRuns.keptWorkspaces {
            log.record(run(.succeeded, at: start + Double(index)), as: .setup, in: "/ws-\(index)")
        }
        #expect(log.lastRuns(in: "/ws-0") == nil)
        #expect(log.lastRuns(in: "/ws-1") != nil)
        #expect(log.lastRuns(in: "/ws-\(WorkspaceRuns.keptWorkspaces)") != nil)
    }

    @Test("A file that is not the log starts empty and is replaced by the next save")
    func brokenFile() async throws {
        try Data("not json".utf8).write(to: file)
        let log = try await open()
        #expect(log.lastRuns(in: key) == nil)
        log.record(run(.succeeded), as: .setup, in: key)
        await log.saved()
        #expect(try await reload().lastRuns(in: key)?.setup?.result == .succeeded)
    }

    @Test("A finished command keeps its output, stdout then stderr, and its duration; one not run keeps none")
    func fromOutcome() {
        let started = Date()
        let failed = WorkspaceCommandRun(
            .finished(ProcessResult(status: 3, stdout: Data("out\n".utf8), stderr: Data("err\n".utf8))),
            command: "make",
            started: started,
            duration: .milliseconds(1500)
        )
        #expect(failed.result == .failed(status: 3))
        #expect(failed.output == "out\nerr")
        #expect(failed.duration == 1.5)
        let waiting = WorkspaceCommandRun(
            .needsApproval(command: "npm ci", commands: WorkspaceCommands(setup: "npm ci", teardown: nil)),
            command: "",
            started: started,
            duration: .seconds(1)
        )
        #expect(waiting.result == .notApproved && waiting.command == "npm ci" && waiting.duration == nil)
    }

    /// A sample run as the samples were made: the n-th started at `started + n`.
    private static func sample(
        _ result: WorkspaceCommandRun.Result,
        _ offset: Double,
        output: String = "",
        duration: Double? = 2.5
    ) -> WorkspaceCommandRun {
        WorkspaceCommandRun(
            command: RunLogSamples.command,
            started: RunLogSamples.started + offset,
            duration: duration,
            result: result,
            output: output
        )
    }

    private func text(of file: URL) throws -> String? {
        String(bytes: try Data(contentsOf: file), encoding: .utf8)
    }

    @Test("The host writes workspace-runs.json from the same steps as the app wrote it, and reads what the app wrote")
    func samples() async throws {
        let log = WorkspaceRunFile(folder: folder, log: DrakkarLog.silent)
        let changes: [WorkspaceRunChange] = [
            .record(
                Self.sample(.succeeded, 1, output: "ok\nпривет / é \"quoted\"\n\ttab"),
                as: .setup,
                workspace: "/usr"
            ),
            .record(Self.sample(.failed(status: 2), 2, output: "boom"), as: .teardown, workspace: "/usr"),
            .record(Self.sample(.cancelled, 3, output: "half"), as: .fullSetup, workspace: "/usr"),
            .record(
                Self.sample(.couldNotStart(reason: "zsh was not found."), 4, duration: nil),
                as: .setup,
                workspace: "/bin"
            ),
            .record(
                Self.sample(.keptChanges(path: ".drakkar/workspace/setup.sh"), 5, duration: nil),
                as: .teardown,
                workspace: "/bin"
            ),
            .record(Self.sample(.notApproved, 6, duration: nil), as: .setup, workspace: "/tmp"),
            .record(Self.sample(.succeeded, 7), as: .setup, workspace: "/drakkar-sample-gone"),
            .recordRemoved(
                RemovedWorkspaceRun(workspace: "login-form", run: Self.sample(.failed(status: 1), 8, output: "x")),
                project: "/usr"
            ),
        ]
        for change in changes { await log.change(change) }
        #expect(try text(of: file) == RunLogSamples.original)

        try await relaunches(on: RunLogSamples.original)

        try Data("not json".utf8).write(to: file)
        let fresh = WorkspaceRunFile(folder: folder, log: DrakkarLog.silent)
        await fresh.change(.record(Self.sample(.succeeded, 11, output: "fresh"), as: .fullSetup, workspace: "/tmp"))
        #expect(try text(of: file) == RunLogSamples.afterUnreadable)
    }

    @Test("A workspace-runs.json of version 1 reads to the fraction of a second and is written as version 2")
    func versionOne() async throws {
        #expect(RunLogSamples.originalOfVersionOne.contains(#""started" : 800000008.25"#))
        try await relaunches(on: RunLogSamples.originalOfVersionOne)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: other).sorted() == [file.lastPathComponent, "ws-1"]
        )
    }

    private func relaunches(on original: String) async throws {
        try Data(original.utf8).write(to: file)
        let relaunched = WorkspaceRunFile(folder: folder, log: DrakkarLog.silent)
        #expect(await relaunched.load().workspaces["/usr"]?.setup?.started == RunLogSamples.started + 1)
        #expect(await relaunched.load().workspaces["/drakkar-sample-gone"] == nil)
        await relaunched.change(
            .record(Self.sample(.failed(status: 3), 9, output: "again"), as: .setup, workspace: "/bin")
        )
        await relaunched.change(
            .recordRemoved(RemovedWorkspaceRun(workspace: "ws-2", run: Self.sample(.succeeded, 10)), project: "/tmp")
        )
        await relaunched.change(.forget(workspace: "/usr"))
        #expect(try text(of: file) == RunLogSamples.changed)
    }
}

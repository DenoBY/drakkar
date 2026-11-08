import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Workspace run log")
struct WorkspaceRunLogTests {
    private let folder: URL
    private let workspace: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(
            path: "drakkar-runs-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        workspace = folder.appending(path: "ws-1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    private var file: URL { folder.appending(path: WorkspaceRunLog.fileName) }
    private var key: String { workspace.path(percentEncoded: false) }
    /// A second workspace whose folder exists.
    private var other: String { folder.path(percentEncoded: false) }

    private func run(_ result: WorkspaceCommandRun.Result, at started: Date = Date()) -> WorkspaceCommandRun {
        WorkspaceCommandRun(command: "make setup", started: started, duration: 2.5, result: result, output: "done")
    }

    /// A new log on the same file, once it has read it, as after a relaunch.
    private func reload() async -> WorkspaceRunLog {
        let log = WorkspaceRunLog(file: file)
        await log.saved()
        return log
    }

    @Test("What is recorded or forgotten before the file is read wins over the file; the file is 0600")
    func beforeLoad() async throws {
        let first = WorkspaceRunLog(file: file)
        first.record(run(.failed(status: 1)), as: .setup, in: key)
        first.record(run(.succeeded), as: .setup, in: other)
        await first.saved()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? Int) == 0o600)

        let second = WorkspaceRunLog(file: file)
        second.record(run(.succeeded), as: .setup, in: key)
        second.forget(other)
        await second.saved()
        #expect(second.lastRuns(in: key)?.setup?.result == .succeeded)
        #expect(second.lastRuns(in: other) == nil)
        #expect(await reload().lastRuns(in: key)?.setup?.result == .succeeded)
    }

    @Test("The last setup and teardown survive a reload; a later run replaces the earlier")
    func survivesReload() async {
        let log = WorkspaceRunLog(file: file)
        log.record(run(.failed(status: 1)), as: .setup, in: key)
        log.record(run(.succeeded), as: .setup, in: key)
        log.record(run(.cancelled), as: .teardown, in: key)
        await log.saved()

        let reloaded = await reload().lastRuns(in: key)
        #expect(reloaded?.setup?.result == .succeeded)
        #expect(reloaded?.setup?.duration == 2.5 && reloaded?.setup?.output == "done")
        #expect(reloaded?.teardown?.result == .cancelled)
    }

    @Test("A full setup is a third run beside the setup and teardown; it survives a reload and counts as latest")
    func fullSetupRun() async throws {
        let log = WorkspaceRunLog(file: file)
        let start = Date(timeIntervalSince1970: 1_000_000)
        log.record(run(.succeeded, at: start), as: .setup, in: key)
        log.record(run(.failed(status: 2), at: start + 60), as: .fullSetup, in: key)
        await log.saved()

        let reloaded = try #require(await reload().lastRuns(in: key))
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
    func forgetGoesToFile() async {
        let log = WorkspaceRunLog(file: file)
        log.record(run(.succeeded), as: .setup, in: key)
        log.forget(key)
        #expect(log.lastRuns(in: key) == nil)
        await log.saved()
        #expect(await reload().lastRuns(in: key) == nil)
    }

    @Test("A workspace whose folder is gone is dropped on reading; so is a project's")
    func goneFolders() async throws {
        let log = WorkspaceRunLog(file: file)
        log.record(run(.succeeded), as: .setup, in: key)
        log.recordRemoved(RemovedWorkspaceRun(workspace: "ws-2", run: run(.succeeded)), in: key)
        await log.saved()
        try FileManager.default.removeItem(at: workspace)
        let reloaded = await reload()
        #expect(reloaded.lastRuns(in: key) == nil)
        #expect(reloaded.lastRemoved(in: key) == nil)
    }

    @Test("At most 50 workspaces are kept; those run longest ago go first")
    func capped() {
        let log = WorkspaceRunLog(file: nil)
        let start = Date(timeIntervalSince1970: 1_000_000)
        for index in 0...WorkspaceRunLog.keptWorkspaces {
            log.record(run(.succeeded, at: start + Double(index)), as: .setup, in: "/ws-\(index)")
        }
        #expect(log.lastRuns(in: "/ws-0") == nil)
        #expect(log.lastRuns(in: "/ws-1") != nil)
        #expect(log.lastRuns(in: "/ws-\(WorkspaceRunLog.keptWorkspaces)") != nil)
    }

    @Test("A file that is not the log starts empty and is replaced by the next save")
    func brokenFile() async throws {
        try Data("not json".utf8).write(to: file)
        let log = WorkspaceRunLog(file: file)
        #expect(log.lastRuns(in: key) == nil)
        log.record(run(.succeeded), as: .setup, in: key)
        await log.saved()
        #expect(await reload().lastRuns(in: key)?.setup?.result == .succeeded)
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
}

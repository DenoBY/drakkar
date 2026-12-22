import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The Mac's answer to "Run this setup?" that reaches the engine while a child's setup reads the project's workspace
/// settings: the child goes on by it rather than waiting for the question again.
@Suite("A child's setup and the Mac's answer told while it reads", .hangGuard)
struct ChildSetupAnswerTests {
    private static let config = #"{"setup":"echo ready > setup-ran.txt"}"#
    private static let changed = #"{"setup":"echo changed > setup-ran.txt"}"#
    private static let task = #"[{"task":"Fix it.","name":"fix-it"}]"#
    private static let groupTask = #"[{"task":"Add the endpoint.","name":"endpoint","projects":["api"]}]"#

    @Test("Commands approved while the child's setup is read run: the child does not wait")
    func approvedWhileSetupIsRead() async throws {
        let reads = HeldSettingsReads()
        let server = try await ToolServer(setupFile: Self.config, settingsFiles: reads)
        try await server.tell()
        let commands = try await Self.commands(of: server.repository, on: server)
        reads.hold(when: Self.childRead(of: server.repository, by: server.engine, running: false))
        let answer = await server.create(Self.task)
        #expect(answer.text.contains(#""status":"waiting_for_setup_approval""#), "\(answer.text)")
        _ = await reads.held.first { _ in true }
        var approved = ProjectPreferences(root: server.repository)
        approved.approvedCommands = [commands]
        try await server.tell(preferences: approved)
        reads.release()
        #expect(await Self.settled(server))
        #expect(
            await server.engine.isolated { $0.creations.starts.waiting.isEmpty },
            "The child waits for the answer the Mac told"
        )
        let started = try #require(await server.engine.isolated { $0.creations.starts.started.values.first })
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect(FileManager.default.fileExists(atPath: ran.path(percentEncoded: false)))
        await server.finish()
    }

    @Test("Changed commands approved while the child's setup run reads them run: the child does not wait")
    func approvedWhileSetupRunReads() async throws {
        let reads = HeldSettingsReads()
        let server = try await ToolServer(setupFile: Self.config, settingsFiles: reads)
        var approved = ProjectPreferences(root: server.repository)
        approved.approvedCommands = [try await Self.commands(of: server.repository, on: server)]
        try await server.tell(preferences: approved)
        reads.hold(when: Self.childRead(of: server.repository, by: server.engine, running: true))
        let answer = await server.create(Self.task)
        #expect(answer.text.contains(#""status":"setting_up""#), "\(answer.text)")
        _ = await reads.held.first { _ in true }
        try Self.write(Self.changed, in: server.repository)
        approved.approvedCommands = [try await Self.commands(of: server.repository, on: server)]
        try await server.tell(preferences: approved)
        reads.release()
        #expect(await Self.settled(server))
        #expect(
            await server.engine.isolated { $0.creations.starts.waiting.isEmpty },
            "The child waits for the answer the Mac told"
        )
        let started = try #require(await server.engine.isolated { $0.creations.starts.started.values.first })
        let ran = URL(filePath: started.workspace.folder).appending(path: "setup-ran.txt")
        #expect((try? String(contentsOf: ran, encoding: .utf8)) == "changed\n")
        await server.finish()
    }

    @Test("Commands approved while a project's setup of a workspace of several repositories is read run")
    func groupApprovedWhileSetupIsRead() async throws {
        let reads = HeldSettingsReads()
        let server = try await ToolServer(projects: ["api": Self.config, "web": nil], settingsFiles: reads)
        let api = server.repository.appending(path: "api", directoryHint: .isDirectory)
        try await server.tell(also: [ProjectPreferences(root: api)])
        let commands = try await Self.commands(of: api, on: server)
        reads.hold(when: Self.childRead(of: api, by: server.engine, running: false))
        let answer = await server.create(Self.groupTask)
        #expect(answer.text.contains(#""status":"waiting_for_setup_approval""#), "\(answer.text)")
        _ = await reads.held.first { _ in true }
        var approved = ProjectPreferences(root: api)
        approved.approvedCommands = [commands]
        try await server.tell(also: [approved])
        reads.release()
        #expect(await Self.settled(server))
        #expect(
            await server.engine.isolated { $0.creations.starts.waiting.isEmpty },
            "The workspace waits for the answer the Mac told"
        )
        let group = try #require(await server.engine.groups.load().first)
        let ran = group.members[0].worktree.appending(path: "setup-ran.txt")
        #expect(FileManager.default.fileExists(atPath: ran.path(percentEncoded: false)))
        await server.finish()
    }

    @Test("Changed commands approved while a project's setup run of a workspace of several repositories reads them run")
    func groupApprovedWhileSetupRunReads() async throws {
        let reads = HeldSettingsReads()
        let server = try await ToolServer(projects: ["api": Self.config, "web": nil], settingsFiles: reads)
        let api = server.repository.appending(path: "api", directoryHint: .isDirectory)
        var approved = ProjectPreferences(root: api)
        approved.approvedCommands = [try await Self.commands(of: api, on: server)]
        try await server.tell(also: [approved])
        reads.hold(when: Self.childRead(of: api, by: server.engine, running: true))
        let answer = await server.create(Self.groupTask)
        #expect(answer.text.contains(#""status":"setting_up""#), "\(answer.text)")
        _ = await reads.held.first { _ in true }
        try Self.write(Self.changed, in: api)
        approved.approvedCommands = [try await Self.commands(of: api, on: server)]
        try await server.tell(also: [approved])
        reads.release()
        #expect(await Self.settled(server))
        #expect(
            await server.engine.isolated { $0.creations.starts.waiting.isEmpty },
            "The workspace waits for the answer the Mac told"
        )
        let group = try #require(await server.engine.groups.load().first)
        let ran = group.members[0].worktree.appending(path: "setup-ran.txt")
        #expect((try? String(contentsOf: ran, encoding: .utf8)) == "changed\n")
        await server.finish()
    }

    /// The commands of the workspace settings of `project` on the disk now, which the user approves.
    private static func commands(of project: URL, on server: ToolServer) async throws -> WorkspaceCommands {
        let settings = await server.engine.maker.settings(of: project, preferences: ProjectPreferences(root: project))
        return try #require(settings.commandSource.approvable)
    }

    /// Picks the read of `project` the child's setup makes once `engine` made the child: inside its setup's run when
    /// `running`, else before it runs.
    private static func childRead(of project: URL, by engine: HostEngine, running: Bool) -> HeldSettingsReads.Pick {
        let key = PathKey.normalized(project)
        return { read in
            guard PathKey.normalized(read) == key else { return false }
            guard await !engine.isolated({ $0.creations.starts.made.isEmpty }) else { return false }
            return await engine.isolated { $0.tools.settings.runningSetups() }.isEmpty != running
        }
    }

    /// Writes `config` as the main checkout's `.drakkar/workspace/workspace.json` of `project`.
    private static func write(_ config: String, in project: URL) throws {
        try Data(config.utf8).write(to: project.appending(path: WorkspaceConfig.relativePath))
    }

    /// True once the child's agent started or the child waits for "Run this setup?".
    private static func settled(_ server: ToolServer) async -> Bool {
        await eventually {
            let started = await server.engine.isolated { $0.creations.starts.started }
            let waiting = await server.engine.isolated { $0.creations.starts.waiting }
            return !started.isEmpty || !waiting.isEmpty
        }
    }
}

/// The projects' workspace settings read from the disk, but for the first read the test picks, which waits until the
/// test lets it go.
final class HeldSettingsReads: WorkspaceSettingsReading {
    /// Tells whether the read of the project at the URL is the one to hold.
    typealias Pick = @Sendable (URL) async -> Bool

    private let disk = WorkspaceSettingsDisk(log: DrakkarLog.silent)
    private let pick = Mutex<Pick?>(nil)
    private let released = Latch()
    /// The project of the read held, once it waits.
    let held: AsyncStream<URL>
    private let holding: AsyncStream<URL>.Continuation

    init() {
        (held, holding) = AsyncStream.makeStream()
    }

    /// Holds the first read from now on that `picks`.
    func hold(when picks: @escaping Pick) {
        pick.withLock { $0 = picks }
    }

    /// Lets the held read go on, and the reads after it.
    func release() {
        released.open()
    }

    func files(of project: URL, copyListFiles: [String]) async -> WorkspaceSettingsFiles {
        if let picks = pick.withLock({ $0 }), await picks(project), pick.withLock({ $0.take() }) != nil {
            holding.yield(project)
            await released.wait()
        }
        return await disk.files(of: project, copyListFiles: copyListFiles)
    }
}

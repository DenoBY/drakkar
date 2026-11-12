import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A machine's host in this process keeping its data in a folder of its own, as this Mac's and a server's do, and a
/// client of it as the app has.
@MainActor
struct ReplicaMachine {
    let folder: URL
    let host: LocalHost
    let hostId: HostID

    struct Link: ServerLink {
        let client: HostClient
        func start() async {}
        func reconnectNow() async {}
        func stop() async {}
    }

    /// A machine whose data folder holds `backlog` as the backlog of `project`, when given.
    init(backlog: String? = nil, of project: String) async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "replica-\(UUID().uuidString)")
        if let backlog {
            let file = folder.appending(path: "backlog/\(Self.fileName(of: project))")
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(backlog.utf8).write(to: file)
        }
        host = LocalHost.inProcess(storage: .inFolder(folder, log: SilentLog()))
        // The client the app has: this Mac's store calls its own machine through it.
        hostId = try await host.client.connect(over: await host.connect()).hostId
    }

    var client: HostClient { host.client }

    var backlog: HostBacklogStorage { HostBacklogStorage(client: client, delay: .zero) }
    var preferences: HostProjectPreferences { HostProjectPreferences(client: client, delay: .zero) }

    /// The name the host gives the files of `project`.
    static func fileName(of project: String) -> String {
        SHA256Digest.digest(of: Data(project.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    /// The text of the backlog file of `project`; with `version`, of the file of that older layout kept beside it.
    func backlogText(of project: String, version: Int? = nil) -> String? {
        var name = Self.fileName(of: project)
        if let version { name = name.replacingOccurrences(of: ".json", with: ".v\(version).json") }
        let data = FileManager.default.contents(atPath: folder.appending(path: "backlog/\(name)").path)
        return data.flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Changes the backlog of `project` as a client of the machine does, as an agent there, and returns once the
    /// host has it.
    func change(_ project: String, _ body: (inout Backlog) throws -> Void) async throws {
        let storage = backlog
        let before = try #require(await storage.load(project: project))
        var after = before
        try body(&after)
        storage.keep(after, project: project, previous: before)
        await storage.flush()
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// How many syncs a runner started and how many debounces it waited out: a sync of a kind flushes this Mac's window
/// first.
final class ReplicaCounts: Sendable {
    private let state = Mutex<(flushes: [ReplicatedData], waits: Int)>(([], 0))
    let gate = DebounceGate()

    var flushes: [ReplicatedData] { state.withLock { $0.flushes } }
    var waits: Int { state.withLock { $0.waits } }

    func flushed(_ data: ReplicatedData) { state.withLock { $0.flushes.append(data) } }

    func wait() async {
        state.withLock { $0.waits += 1 }
        await gate.pass()
    }
}

/// The backlogs and shared settings of a project on this Mac and a server, brought together by the runner: when the
/// server answers, after a change on either, never while no server answers.
@MainActor
@Suite(.hangGuard)
struct ReplicaRunnerTests {
    private static let onMac = "/Users/me/Projects/sundial"
    private static let onServer = "/home/dev/sundial"

    /// The project on this Mac, before any replica, as the app wrote it.
    private static let macBacklog = """
        {
          "nextNumber" : 3,
          "root" : "/Users/me/Projects/sundial",
          "tasks" : [
            { "body" : "", "createdAt" : 800000000, "number" : 2, "projects" : [ ], "status" : "todo",
              "title" : "Written on the Mac second" },
            { "body" : "", "createdAt" : 800000000, "label" : "bug", "number" : 1, "projects" : [ ],
              "status" : "todo", "title" : "Written on the Mac first" }
          ],
          "version" : 1
        }
        """

    /// The project on the server, before any replica, as an older host wrote it: its numbers clash with the Mac's.
    private static let serverBacklog = """
        {
          "nextNumber" : 3,
          "root" : "/home/dev/sundial",
          "tasks" : [
            { "body" : "", "createdAt" : 800000000, "number" : 2, "projects" : [ ], "status" : "todo",
              "title" : "Written on the server second" },
            { "body" : "", "createdAt" : 800000000, "number" : 1, "projects" : [ ], "status" : "done",
              "doneAt" : 800000000, "title" : "Written on the server first" }
          ],
          "version" : 1
        }
        """

    private let counts = ReplicaCounts()

    /// A runner over `machines` and the project with its place on `server`, counting its flushes and waits.
    private func runner(_ machines: MachineStore, server: (hostId: HostID, name: String)?) -> ReplicaRunner {
        let counts = counts
        let runner = ReplicaRunner(machines: machines, debounce: .milliseconds(20)) { _ in await counts.wait() }
        let places = server.map { [$0.hostId: Self.onServer + "/"] } ?? [:]
        runner.projects = { [ReplicatedProject(root: Self.onMac, places: places)] }
        runner.flush = { counts.flushed($0) }
        machines.onReachChange = { [weak runner] in runner?.refresh() }
        return runner
    }

    /// Adds the server `machine` to `machines` as `dev-1`.
    private func add(_ machine: ReplicaMachine, to machines: MachineStore) async throws -> HostID {
        let id = machine.hostId
        var saved = SavedServer(name: "dev-1", address: "dev@dev-1", setupFinished: true)
        saved.hostId = id.rawValue
        machines.add(saved, link: ReplicaMachine.Link(client: machine.client))
        return id
    }

    private func answer(_ id: HostID, _ machines: MachineStore) {
        machines.noteReached("dev-1", ServerReach(hostId: id, home: URL(filePath: "/home/dev")))
    }

    @Test func backlogsOfAnOlderLayoutComeTogetherOnTheFirstSyncAndKeepTheirFilesAsTheyWere() async throws {
        let mac = try await ReplicaMachine(backlog: Self.macBacklog, of: Self.onMac)
        let server = try await ReplicaMachine(backlog: Self.serverBacklog, of: Self.onServer)
        defer {
            mac.remove()
            server.remove()
        }
        let machines = MachineStore(thisMac: mac.host)
        let id = try await add(server, to: machines)
        let runner = runner(machines, server: (id, "dev-1"))
        counts.gate.open()
        runner.start()

        // No server answers: nothing syncs, and the files stay as an older Drakkar reads them.
        #expect(await mac.backlog.load(project: Self.onMac)?.tasks.count == 2)
        #expect(counts.flushes.isEmpty)
        #expect(mac.backlogText(of: Self.onMac) == Self.macBacklog)

        answer(id, machines)
        #expect(
            await eventually {
                let together = await mac.backlog.load(project: Self.onMac)
                let there = await server.backlog.load(project: Self.onServer)
                return together?.tasks.count == 4 && together == there && runner.isIdle
            }
        )
        let together = try #require(await mac.backlog.load(project: Self.onMac))
        // Each number is one task's; the two that lost theirs take the next free ones.
        #expect(Set(together.tasks.map(\.number)) == [1, 2, 3, 4])
        #expect(together.nextNumber == 5)
        #expect(
            Set(together.tasks.map(\.title)) == [
                "Written on the Mac first", "Written on the Mac second", "Written on the server first",
                "Written on the server second",
            ]
        )
        #expect(together.tasks.first { $0.title == "Written on the Mac first" }?.label == .bug)
        #expect(together.tasks.first { $0.title == "Written on the server first" }?.status == .done)
        // Both files are replicas now, the files as they were kept beside them byte for byte.
        #expect(mac.backlogText(of: Self.onMac)?.contains(#""version" : 2"#) == true)
        #expect(server.backlogText(of: Self.onServer)?.contains(#""version" : 2"#) == true)
        #expect(mac.backlogText(of: Self.onMac, version: 1) == Self.macBacklog)
        #expect(server.backlogText(of: Self.onServer, version: 1) == Self.serverBacklog)
        runner.stop()
    }

    @Test func changesMadeApartWhileTheServerWasAwayComeTogetherFieldByField() async throws {
        let mac = try await ReplicaMachine(of: Self.onMac)
        let server = try await ReplicaMachine(of: Self.onServer)
        defer {
            mac.remove()
            server.remove()
        }
        let created = Date(timeIntervalSinceReferenceDate: 800_000_000)
        try await mac.change(Self.onMac) { try $0.add(title: "Login form", at: created) }
        let machines = MachineStore(thisMac: mac.host)
        let id = try await add(server, to: machines)
        let runner = runner(machines, server: (id, "dev-1"))
        counts.gate.open()
        runner.start()
        answer(id, machines)
        #expect(await eventually { await server.backlog.load(project: Self.onServer)?.task(1)?.title == "Login form" })

        // Apart, the Mac edits the title and an agent on the server sets the label.
        machines.noteUnreached("dev-1")
        try await mac.change(Self.onMac) { try $0.edit(1, title: "Login form, on the Mac", body: "") }
        try await server.change(Self.onServer) { try $0.setLabel(.feature, of: 1) }
        #expect(await mac.backlog.load(project: Self.onMac)?.task(1)?.label == nil)

        answer(id, machines)
        #expect(
            await eventually {
                let task = await mac.backlog.load(project: Self.onMac)?.task(1)
                let there = await server.backlog.load(project: Self.onServer)?.task(1)
                return task?.title == "Login form, on the Mac" && task?.label == .feature && task == there
            }
        )

        // While it answers, a change on either reaches the other.
        try await server.change(Self.onServer) { try $0.add(title: "Added by the server's agent", at: created) }
        #expect(await eventually { await mac.backlog.load(project: Self.onMac)?.task(2) != nil })
        try await mac.change(Self.onMac) { try $0.edit(2, title: "Renamed on the Mac", body: "") }
        #expect(
            await eventually {
                await server.backlog.load(project: Self.onServer)?.task(2)?.title == "Renamed on the Mac"
            }
        )
        runner.stop()
    }

    @Test func sharedSettingsReachTheServerAndItsOwnStayThere() async throws {
        let mac = try await ReplicaMachine(of: Self.onMac)
        let server = try await ReplicaMachine(of: Self.onServer)
        defer {
            mac.remove()
            server.remove()
        }
        let macRoot = URL(filePath: Self.onMac, directoryHint: .isDirectory)
        let serverRoot = URL(filePath: Self.onServer, directoryHint: .isDirectory)
        let machines = MachineStore(thisMac: mac.host)
        let id = try await add(server, to: machines)
        let runner = runner(machines, server: (id, "dev-1"))
        counts.gate.open()
        runner.start()
        answer(id, machines)

        var onServer = ProjectPreferences(root: serverRoot)
        onServer.setupCommand = "make server"
        server.preferences.keep(onServer, previous: ProjectPreferences(root: serverRoot))
        var onMac = ProjectPreferences(root: macRoot)
        onMac.favouriteBranches = ["main", "release"]
        onMac.setupCommand = "make mac"
        mac.preferences.keep(onMac, previous: ProjectPreferences(root: macRoot))
        await mac.preferences.flush()
        await server.preferences.flush()

        #expect(
            await eventually {
                let entry = await server.preferences.load()?.first
                return entry?.favouriteBranches == ["main", "release"] && entry?.setupCommand == "make server"
            }
        )
        #expect(await mac.preferences.load()?.first?.setupCommand == "make mac")
        runner.stop()
    }

    @Test func changesCloseTogetherGoAsOneAndASyncsOwnWritesStartOneMoreThatWritesNothing() async throws {
        let mac = try await ReplicaMachine(of: Self.onMac)
        let server = try await ReplicaMachine(of: Self.onServer)
        defer {
            mac.remove()
            server.remove()
        }
        let created = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let machines = MachineStore(thisMac: mac.host)
        let id = try await add(server, to: machines)
        let runner = runner(machines, server: (id, "dev-1"))
        counts.gate.open()
        runner.start()
        answer(id, machines)
        // Both machines' followings told their first word, two kinds each, and every sync it started ended.
        #expect(await eventually { runner.heard >= 4 && counts.flushes.count >= 2 && runner.isIdle })
        let heard = runner.heard

        // An agent on the server adds five tasks one by one while the debounce holds: each change waits anew.
        counts.gate.close()
        let waits = counts.waits
        let flushes = counts.flushes.count
        for index in 1...5 {
            try await server.change(Self.onServer) { try $0.add(title: "Task \(index)", at: created) }
        }
        #expect(await eventually { counts.waits == waits + 5 })
        #expect(counts.flushes.count == flushes)
        counts.gate.open()
        #expect(await eventually { await mac.backlog.load(project: Self.onMac)?.tasks.count == 5 })
        // The sync wrote this Mac's replica, which told of a change: one more sync, which finds nothing to send.
        // Five changes there and the one sync's write here are all the runner hears; it hears nothing after.
        #expect(await eventually { runner.heard == heard + 6 && runner.isIdle })
        #expect(counts.flushes.count == flushes + 2)
        #expect(counts.flushes.suffix(2) == [.backlog, .backlog])
        #expect(runner.isIdle)
        runner.stop()
    }

    @Test func aProjectWithoutAPlaceOnAServerThatAnswersIsNeverSynced() async throws {
        let mac = try await ReplicaMachine(backlog: Self.macBacklog, of: Self.onMac)
        defer { mac.remove() }
        let machines = MachineStore(thisMac: mac.host)
        let runner = runner(machines, server: nil)
        counts.gate.open()
        runner.start()
        try await mac.change(Self.onMac) { try $0.edit(1, title: "Edited alone", body: "") }
        // The following's first word, two kinds, and the change: heard, and none waits for a sync.
        #expect(await eventually { runner.heard >= 3 })
        #expect(runner.isIdle)
        #expect(counts.waits == 0)
        #expect(counts.flushes.isEmpty)
        #expect(mac.backlogText(of: Self.onMac)?.contains(#""version" : 1"#) == true)
        #expect(mac.backlogText(of: Self.onMac, version: 1) == nil)
        runner.stop()
    }
}

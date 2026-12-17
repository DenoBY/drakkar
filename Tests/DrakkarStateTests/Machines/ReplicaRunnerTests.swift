import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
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

    /// A machine with a data folder of its own.
    init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "replica-\(UUID().uuidString)")
        host = LocalHost.inProcess(storage: .inFolder(folder, log: DrakkarLog.silent))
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

    /// The text of the backlog file of `project`.
    func backlogText(of project: String) -> String? {
        let name = Self.fileName(of: project)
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

    private static let created = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A machine whose backlog of `project` holds two tasks its clients wrote there, numbered 1 and 2 as on any other
    /// machine that wrote two apart.
    private static func machine(writing project: String, on name: String, firstDone: Bool = false) async throws
        -> ReplicaMachine
    {
        let machine = try await ReplicaMachine()
        try await machine.change(project) { backlog in
            try backlog.add(title: "Written on the \(name) first", label: firstDone ? nil : .bug, at: created)
            try backlog.add(title: "Written on the \(name) second", at: created)
            if firstDone { _ = try backlog.move(1, to: .done, listed: { _ in false }, at: created) }
        }
        return machine
    }

    private let counts = ReplicaCounts()
    private let app = ReplicaApp()

    /// A runner over `machines` and the project with its place on `server`, counting its flushes and waits.
    private func runner(_ machines: MachineStore, server: (hostId: HostID, name: String)?) -> ReplicaRunner {
        let counts = counts
        let runner = ReplicaRunner(machines: machines, debounce: .milliseconds(20)) { _ in await counts.wait() }
        let places = server.map { [$0.hostId: Self.onServer + "/"] } ?? [:]
        app.projects = [ReplicatedProject(root: Self.onMac, places: places)]
        app.counts = counts
        app.runner = runner
        runner.delegate = app
        machines.delegate = app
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

    @Test func backlogsWrittenApartComeTogetherOnTheFirstSync() async throws {
        let mac = try await Self.machine(writing: Self.onMac, on: "Mac")
        let server = try await Self.machine(writing: Self.onServer, on: "server", firstDone: true)
        let macText = mac.backlogText(of: Self.onMac)
        defer {
            mac.remove()
            server.remove()
        }
        let machines = MachineStore(thisMac: mac.host)
        let id = try await add(server, to: machines)
        let runner = runner(machines, server: (id, "dev-1"))
        counts.gate.open()
        runner.start()

        // No server answers: nothing syncs.
        #expect(await mac.backlog.load(project: Self.onMac)?.tasks.count == 2)
        #expect(counts.flushes.isEmpty)
        #expect(mac.backlogText(of: Self.onMac) == macText)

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
        #expect(mac.backlogText(of: Self.onMac)?.contains("Written on the server first") == true)
        #expect(server.backlogText(of: Self.onServer)?.contains("Written on the Mac first") == true)
        runner.stop()
    }

    @Test func changesMadeApartWhileTheServerWasAwayComeTogetherFieldByField() async throws {
        let mac = try await ReplicaMachine()
        let server = try await ReplicaMachine()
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
        let mac = try await ReplicaMachine()
        let server = try await ReplicaMachine()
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

    @Test func aRepositoryOfAFolderSyncsItsSettingsAndNoBacklog() async throws {
        let mac = try await Self.machine(writing: Self.onMac, on: "Mac")
        let server = try await ReplicaMachine()
        defer {
            mac.remove()
            server.remove()
        }
        let serverRoot = URL(filePath: Self.onServer, directoryHint: .isDirectory)
        let machines = MachineStore(thisMac: mac.host)
        let id = try await add(server, to: machines)
        let runner = runner(machines, server: (id, "dev-1"))
        let member = ReplicatedProject(root: Self.onMac, places: [id: Self.onServer], data: [.sharedPreferences])
        app.projects = [member]
        counts.gate.open()
        runner.start()
        answer(id, machines)

        var onServer = ProjectPreferences(root: serverRoot)
        onServer.sharedCopyList = SharedCopyList(copy: [".env.testing"])
        server.preferences.keep(onServer, previous: ProjectPreferences(root: serverRoot))
        await server.preferences.flush()
        #expect(
            await eventually { await mac.preferences.load()?.first?.sharedCopyList?.copy == [".env.testing"] }
        )
        #expect(await eventually { runner.isIdle })
        // Its backlog is its folder's: none goes either way.
        #expect(!counts.flushes.contains(.backlog))
        #expect(server.backlogText(of: Self.onServer) == nil)
        runner.stop()
    }

    @Test func changesCloseTogetherGoAsOneAndASyncsOwnWritesStartOneMoreThatWritesNothing() async throws {
        let mac = try await ReplicaMachine()
        let server = try await ReplicaMachine()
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
        let mac = try await Self.machine(writing: Self.onMac, on: "Mac")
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
        #expect(mac.backlogText(of: Self.onMac)?.contains("Edited alone") == true)
        runner.stop()
    }
}

/// The open projects and the flushes of a runner, and the machines' changes of reach it follows, as the app has them.
@MainActor
private final class ReplicaApp: ReplicaRunnerDelegate, MachineStoreDelegate {
    var projects: [ReplicatedProject] = []
    var counts: ReplicaCounts?
    weak var runner: ReplicaRunner?

    func replicatedProjects() -> [ReplicatedProject] { projects }
    func flushReplicated(_ data: ReplicatedData) async { counts?.flushed(data) }

    func reachChanged() { runner?.refresh() }
    func syncConnectionsChanged(of name: String) {}
    func serverRenamed(_ old: String, to new: String) {}
    func serverRemoved(_ server: SavedServer) {}
    func hostReplaced(_ old: HostID) {}
}

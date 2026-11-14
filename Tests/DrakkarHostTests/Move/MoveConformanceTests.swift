import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

/// `move.*` and the move's `sessions.*`: what every host does the same when a workspace leaves it or comes to it.
extension HostSuites.HostConformanceTests {
    /// Runs `body` with a host of its own on the machine of `kind`, behind a connected client.
    static func withMoveSide(_ kind: HostKind, _ body: (MoveSide) async throws -> Void) async throws {
        try await kind.withFreshHost { host, claude in
            try await body(try await MoveSide.connect(host, claude: claude, keepsSessionsByID: kind != .inProcess))
        }
    }

    /// Runs `body` with a host of its own of each kind, in their order.
    static func withMoveSides(_ kinds: [HostKind], _ body: ([MoveSide]) async throws -> Void) async throws {
        guard let kind = kinds.first else { return try await body([]) }
        try await withMoveSide(kind) { side in
            try await withMoveSides(Array(kinds.dropFirst())) { rest in try await body([side] + rest) }
        }
    }

    @Test(arguments: HostKind.allCases)
    func workspaceMovesBetweenTwoHostsOfOneMachine(kind: HostKind) async throws {
        try await Self.withMoveSides([kind, kind]) { sides in
            let (first, second) = (sides[0], sides[1])
            let moving = try await MoveWorkspace.make(on: first, bigBytes: 200_000)
            let before = try await MovedState.read(moving.workspace, on: first)
            let place = try await moving.place(on: second)
            let plan = MovePlan(
                id: UUID(),
                workspace: moving.workspace,
                copy: MoveWorkspace.copy,
                project: place.project,
                layout: place.layout,
                from: "one",
                to: "two"
            )
            let result = try await WorkspaceMove(
                source: first.client,
                target: second.client,
                sourceClaude: nil,
                targetClaude: nil
            )
            .run(plan) { _ in }
            let arrived = result.arrival.workspace.path
            #expect(try await MovedState.read(arrived, on: second) == before)
            #expect(try await !first.disk.exists(moving.workspace))
            let transcript = try #require(result.transcripts[MoveWorkspace.session])
            let folder = second.sessionsFolder(of: arrived, id: moving.id)
            #expect(transcript.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent)
            let text = try await second.disk.text(of: transcript)
            #expect(text == MoveWorkspace.transcript(cwd: moving.workspace.path(percentEncoded: false)))
            if second.keepsSessionsByID {
                // Sessions and resume-latest of the workspace find it there, running where the workspace is now.
                let listed = await HostSessionStore(client: second.client).sessions(in: [arrived])
                #expect(listed.map(\.id) == [MoveWorkspace.session])
                #expect(listed.first?.cwd.path(percentEncoded: false) == arrived.path(percentEncoded: false))
            }
            #expect(
                try await !first.disk.exists(
                    first.sessionsFolder(of: moving.workspace, id: moving.id).appending(
                        path: "\(MoveWorkspace.session).jsonl"
                    )
                )
            )
            let marker = try await second.git(["rev-parse", "--git-path", DrakkarWorktreeMarker.fileName], in: arrived)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let markerFile = marker.hasPrefix("/") ? URL(filePath: marker) : arrived.appending(path: marker)
            let moved = try #require(DrakkarWorktreeMarker.decode(try await second.disk.read(markerFile)))
            #expect(moved.id == moving.id)
            #expect(moved.ports != nil)
            #expect(try await HostWorkspaceMove(client: first.client).list().isEmpty)
            #expect(try await HostWorkspaceMove(client: second.client).list().isEmpty)
        }
    }

    @Test(arguments: HostKind.allCases)
    func moveStepsKeepTheirOrderOnTheHost(kind: HostKind) async throws {
        try await Self.withMoveSide(kind) { side in
            let moves = HostWorkspaceMove(client: side.client)
            let id = UUID()
            #expect(try await moves.status(id) == nil)
            await #expect(throws: HostError.move(.unknownMove)) { try await moves.pack(id, known: []) }
            await #expect(throws: HostError.move(.unknownMove)) { try await moves.verify(id) }
            try await moves.abort(id)
            let moving = try await MoveWorkspace.make(on: side, bigBytes: 1000)
            // The main checkout is no workspace.
            await #expect(throws: HostError.move(.notAWorkspace)) {
                try await moves.prepare(id, workspace: moving.project, copy: [])
            }
            let source = try await moves.prepare(id, workspace: moving.workspace, copy: MoveWorkspace.copy)
            #expect(source.marker.id == moving.id)
            #expect(
                source.fingerprint.files.keys.sorted() == [
                    ".env", "big.bin", "link", "notes/todo.md", "src/app.txt", "tool.sh",
                ]
            )
            #expect(try await moves.status(id)?.step == .prepared)
            await #expect(throws: HostError.move(.outOfOrder)) { try await moves.recheck(id) }
            let package = try await moves.pack(id, known: [])
            #expect(try await moves.pack(id, known: []) == package)
            try await moves.recheck(id)
            // Its bytes, from any offset.
            let tail = try await StreamedBytes.read(
                try await moves.export(id, part: .workspace, from: package.size - 10)
            )
            #expect(tail.count == 10)
            // The session and its subagent's transcript are packed.
            let exported = try await moves.exportSessions(id, workspace: moving.workspace, workspaceID: moving.id)
            #expect(exported.sessions == [MoveWorkspace.session])
            #expect(
                exported.files.keys.sorted() == [
                    "\(MoveWorkspace.session).jsonl", "\(MoveWorkspace.session)/subagents/agent-1.jsonl",
                ]
            )
            try await side.disk.write("late\n", to: moving.workspace.appending(path: "late.txt"))
            await #expect(throws: HostError.move(.changed(["late.txt"]))) { try await moves.release(id) }
            #expect(try await side.disk.exists(moving.workspace.appending(path: "big.bin")))
            try await moves.abortSessions(id)
            try await moves.abort(id)
            #expect(try await moves.status(id) == nil)
            #expect(
                try await side.disk.exists(
                    side.sessionsFolder(of: moving.workspace, id: moving.id).appending(
                        path: "\(MoveWorkspace.session).jsonl"
                    )
                )
            )
        }
    }

    @Test(arguments: HostKind.allCases)
    func movedSessionsAgentReadsTheNoteWithItsFirstPromptThere(kind: HostKind) async throws {
        try await Self.withMoveSides([kind, kind]) { sides in
            let (first, second) = (sides[0], sides[1])
            let moving = try await MoveWorkspace.make(on: first, bigBytes: 1000)
            let place = try await moving.place(on: second)
            let plan = MovePlan(
                id: UUID(),
                workspace: moving.workspace,
                copy: MoveWorkspace.copy,
                project: place.project,
                layout: place.layout,
                from: "one",
                to: "two"
            )
            let result = try await WorkspaceMove(
                source: first.client,
                target: second.client,
                sourceClaude: nil,
                targetClaude: nil
            )
            .run(plan) { _ in }
            func prompt(_ session: String) async throws -> String {
                try await postHookReply("UserPromptSubmit", agent: "pane-1", session: session, "", to: second.host)
            }
            #expect(try await prompt(Self.firstSession).isEmpty)
            if let linux = second.host as? FreshLinuxHost {
                // The note waits on the disk: the next daemon has it.
                await second.client.disconnect()
                try await Self.restartDaemon(of: linux)
            }
            let reply = try await prompt(MoveWorkspace.session)
            #expect(reply.contains(#""hookEventName":"UserPromptSubmit""#), "\(reply)")
            #expect(reply.contains("This workspace moved from one to two."), "\(reply)")
            #expect(reply.contains(result.arrival.workspace.path.path(percentEncoded: false)), "\(reply)")
            #expect(try await prompt(MoveWorkspace.session).isEmpty)
        }
    }

    /// Stops the daemon of `host` and starts the next through a proxy: its hooks listen before it answers.
    static func restartDaemon(of host: FreshLinuxHost) async throws {
        let home = host.home
        let program = home.machine.hostProgram
        try await home.shutDown()
        let gone = await eventually { (try? await home.processes(of: program, running: "daemon"))?.isEmpty == true }
        guard gone else { throw FixtureError(description: "The daemon in \(home.path) did not stop") }
        _ = try await home.handshake()
    }

    /// The machines a workspace moves through: this Mac's host, then each Linux machine, then this Mac again.
    static var moveRoute: [HostKind] {
        [.inProcess] + LinuxMachines.names.map { .linuxStdio($0) }
    }

    @Test
    func workspaceMovesFromMachineToMachineAndBackThroughDrops() async throws {
        try await Self.withMoveSides(Self.moveRoute) { sides in
            let mac = sides[0]
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1_100_000)
            let before = try await MovedState.read(moving.workspace, on: mac)
            var places: [MovePlace] = []
            for side in sides.dropFirst() {
                places.append(try await moving.place(on: side))
            }
            places.append(MovePlace(project: moving.project, layout: moving.layout))
            var workspace = moving.workspace
            var from = 0
            for (step, place) in places.enumerated() {
                let to = (step + 1) % sides.count
                let (source, target) = (sides[from], sides[to])
                // The first leg loses its target midway, the next its source: each goes on where it was.
                let dropping = step % 2 == 0 ? target : source
                let dropped = Mutex(false)
                let plan = MovePlan(
                    id: UUID(),
                    workspace: workspace,
                    copy: MoveWorkspace.copy,
                    project: place.project,
                    layout: place.layout,
                    from: "\(from)",
                    to: "\(to)"
                )
                let result = try await WorkspaceMove(
                    source: source.client,
                    target: target.client,
                    sourceClaude: nil,
                    targetClaude: nil
                )
                .run(plan) { progress in
                    guard case .sending(.workspace, _, _) = progress else { return }
                    let first = dropped.withLock { was in
                        defer { was = true }
                        return !was
                    }
                    guard first else { return }
                    Task {
                        await dropping.client.disconnect()
                        try? await Task.sleep(for: .milliseconds(300))
                        try? await dropping.reconnect()
                    }
                }
                #expect(dropped.withLock { $0 })
                workspace = result.arrival.workspace.path
                #expect(try await MovedState.read(workspace, on: target) == before, "leg \(step)")
                #expect(try await !source.disk.exists(plan.workspace), "leg \(step)")
                let transcript = try #require(result.transcripts[MoveWorkspace.session])
                let text = try await target.disk.text(of: transcript)
                #expect(
                    text == MoveWorkspace.transcript(cwd: moving.workspace.path(percentEncoded: false)),
                    "leg \(step)"
                )
                from = to
            }
            #expect(workspace == moving.workspace)
            #expect(
                try await mac.disk.exists(
                    mac.sessionsFolder(of: moving.workspace, id: moving.id).appending(
                        path: "\(MoveWorkspace.session).jsonl"
                    )
                )
            )
        }
    }
}

/// The bytes of a stream a host sends, read to its end.
enum StreamedBytes {
    static func read(_ stream: InboundStream) async throws -> [UInt8] {
        var bytes: [UInt8] = []
        for try await chunk in stream {
            bytes += chunk.bytes
            await stream.processed(chunk)
            if chunk.flags.contains(.end) { break }
        }
        return bytes
    }
}

import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// The moves a window left in the journals, ended once it meets both machines again (``MoveCleanup``), and the
/// estimate of a move before it starts (`move.estimate`).
extension WorkspaceMoveTests {
    /// What `move.list` answers on each of the two machines.
    private func lists(_ mac: MoveSide, _ server: MoveSide) async throws -> [HostID: [MoveStatus]] {
        [
            mac.host.identity.hostId: try await HostWorkspaceMove(client: mac.client).list(),
            server.host.identity.hostId: try await HostWorkspaceMove(client: server.client).list(),
        ]
    }

    private func clients(_ mac: MoveSide, _ server: MoveSide) -> [HostID: HostClient] {
        [mac.host.identity.hostId: mac.client, server.host.identity.hostId: server.client]
    }

    @Test
    func aMoveTheTargetTookEndsThereAndLeavesTheSource() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let place = try await moving.place(on: server)
            let plan = Self.plan(moving, to: place)
            // A window took the move as far as the target's commit, then went away.
            let source = HostWorkspaceMove(client: mac.client)
            let target = HostWorkspaceMove(client: server.client)
            let facts = try await source.prepare(plan.id, workspace: moving.workspace, copy: plan.copy)
            let check = try await target.check(plan.id, source: facts, project: place.project, layout: place.layout)
            let package = try await source.pack(plan.id, known: check.known)
            let bytes = try await StreamedBytes.read(try await source.export(plan.id, part: .workspace, from: 0))
            let upload = try await target.import(plan.id, part: .workspace, package: package, from: 0)
            for start in stride(from: 0, to: bytes.count, by: DataChunk.maximumBytes) {
                let piece = Array(bytes[start..<min(start + DataChunk.maximumBytes, bytes.count)])
                try await upload.outbound.write(piece, at: UInt64(start))
            }
            try await upload.outbound.write([], at: UInt64(bytes.count), flags: .end)
            _ = try await StreamedBytes.read(upload.inbound)
            try await target.verify(plan.id)
            try await source.recheck(plan.id)
            _ = try await target.commit(plan.id, from: plan.from, to: plan.to)
            #expect(try await mac.disk.exists(moving.workspace))
            let found = try await lists(mac, server)
            #expect(found.values.flatMap { $0 }.map(\.id) == [plan.id, plan.id])
            // Without the target listed, the source's copy waits: the move may still be the target's to take.
            let alone = await MoveCleanup.run(
                lists: [mac.host.identity.hostId: found[mac.host.identity.hostId] ?? []],
                clients: clients(mac, server),
                everyMachine: false
            )
            #expect(alone == [plan.id: .waiting])
            // A move the window runs is left to it.
            #expect(
                await MoveCleanup.run(
                    lists: found,
                    clients: clients(mac, server),
                    everyMachine: true,
                    excluding: [plan.id]
                ).isEmpty
            )

            let outcomes = await MoveCleanup.run(lists: found, clients: clients(mac, server), everyMachine: true)
            #expect(outcomes == [plan.id: .finished])
            #expect(try await !mac.disk.exists(moving.workspace))
            #expect(try await server.disk.exists(place.layout.workspacesFolder(project: place.project)))
            #expect(try await lists(mac, server).values.allSatisfy(\.isEmpty))
        }
    }

    @Test
    func workDoneInADraftACutShortCommitPlacedStaysAndTheMoveGoesOnToItsEnd() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let place = try await moving.place(on: server)
            let plan = Self.plan(moving, to: place)
            let source = HostWorkspaceMove(client: mac.client)
            let target = HostWorkspaceMove(client: server.client)
            let facts = try await source.prepare(plan.id, workspace: moving.workspace, copy: plan.copy)
            let check = try await target.check(plan.id, source: facts, project: place.project, layout: place.layout)
            let package = try await source.pack(plan.id, known: check.known)
            let bytes = try await StreamedBytes.read(try await source.export(plan.id, part: .workspace, from: 0))
            let upload = try await target.import(plan.id, part: .workspace, package: package, from: 0)
            for start in stride(from: 0, to: bytes.count, by: DataChunk.maximumBytes) {
                let piece = Array(bytes[start..<min(start + DataChunk.maximumBytes, bytes.count)])
                try await upload.outbound.write(piece, at: UInt64(start))
            }
            try await upload.outbound.write([], at: UInt64(bytes.count), flags: .end)
            _ = try await StreamedBytes.read(upload.inbound)
            try await target.verify(plan.id)
            try await source.recheck(plan.id)
            // A folder where the commit writes the marker: the commit fails once the draft is in its place.
            let marker = place.project.appending(
                path: ".git/worktrees/ws-1/\(DrakkarWorktreeMarker.fileName)",
                directoryHint: .isDirectory
            )
            try await server.disk.write("", to: marker.appending(path: "held"))
            await #expect(throws: HostError.self) { try await target.commit(plan.id, from: plan.from, to: plan.to) }
            let placed = place.layout.workspacesFolder(project: place.project).appending(path: "ws-1")
            try await server.disk.write("done on dev-1\n", to: placed.appending(path: "work.txt"))
            try await server.disk.remove(marker)

            let outcomes = await MoveCleanup.run(
                lists: try await lists(mac, server),
                clients: clients(mac, server),
                everyMachine: true
            )
            #expect(outcomes == [plan.id: .finished])
            #expect(try await server.disk.read(placed.appending(path: "work.txt")) == Data("done on dev-1\n".utf8))
            // The commit was taken on: the marker is written.
            let written = place.project.appending(path: ".git/worktrees/ws-1/\(DrakkarWorktreeMarker.fileName)")
            #expect(try await server.disk.exists(written))
            #expect(try await !mac.disk.exists(moving.workspace))
            #expect(try await lists(mac, server).values.allSatisfy(\.isEmpty))
        }
    }

    @Test
    func aMoveNothingTookIsTakenBackOnBoth() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1_100_000)
            let before = try await MovedState.read(moving.workspace, on: mac)
            let place = try await moving.place(on: server)
            let plan = Self.plan(moving, to: place)
            server.cut.arm(after: 500_000)
            await #expect(throws: MoveFailure.interrupted) {
                try await WorkspaceMove(
                    source: mac.client,
                    target: server.client,
                    sourceAgent: nil,
                    targetAgent: nil,
                    reconnectWait: .seconds(1)
                )
                .run(plan) { _ in }
            }
            try await server.reconnect()
            let found = try await lists(mac, server)
            #expect(Set(found.values.flatMap { $0 }.map(\.role)) == [.source, .target])

            // The target alone can take back what it made whoever else was listed: nothing of it was taken.
            let target = [server.host.identity.hostId: found[server.host.identity.hostId] ?? []]
            #expect(
                await MoveCleanup.run(lists: target, clients: clients(mac, server), everyMachine: false) == [
                    plan.id: .takenBack
                ]
            )
            // Then the source alone, once every machine was listed.
            let source = try await lists(mac, server)
            #expect(
                await MoveCleanup.run(lists: source, clients: clients(mac, server), everyMachine: false) == [
                    plan.id: .waiting
                ]
            )
            #expect(
                await MoveCleanup.run(lists: source, clients: clients(mac, server), everyMachine: true) == [
                    plan.id: .takenBack
                ]
            )
            #expect(try await lists(mac, server).values.allSatisfy(\.isEmpty))
            #expect(try await MovedState.read(moving.workspace, on: mac) == before)
        }
    }

    @Test
    func theEstimateTellsWhatAMoveWouldCarryAndWritesNothing() async throws {
        try await withTwoHosts { mac, _ in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 300_000)
            let moves = HostWorkspaceMove(client: mac.client)
            let estimate = try await moves.estimate(workspace: moving.workspace, copy: MoveWorkspace.copy)
            // `big.bin` and the few small files beside it; the session's transcript and its subagent's.
            #expect(estimate.bytes >= 300_000 && estimate.bytes < 301_000, "\(estimate.bytes)")
            let folder = mac.sessionsFolder(of: moving.workspace, id: moving.id)
            let transcript = try await mac.disk.text(of: folder.appending(path: "\(MoveWorkspace.session).jsonl"))
            #expect(estimate.sessions == UInt64(transcript.utf8.count + "{\"type\":\"user\"}\n".utf8.count))
            #expect(estimate.left.isEmpty)
            #expect(WorkspaceMove.room(for: estimate) == 2 * Int64(estimate.bytes + estimate.sessions) + 64 << 20)
            #expect(try await moves.list().isEmpty)
            await #expect(throws: HostError.move(.notAWorkspace)) {
                try await moves.estimate(workspace: moving.project, copy: [])
            }
        }
    }
}

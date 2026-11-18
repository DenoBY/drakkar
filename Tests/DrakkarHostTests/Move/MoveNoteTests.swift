import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// The note of a move the agent of a moved session reads with its first prompt on the machine it moved to, from the
/// host there: the same path for this Mac's hook server and a server's listener (``HostEngine/readHook(_:)``).
@Suite(.hangGuard)
struct MoveNoteTests {
    /// A machine of the test whose engine can stop and start again on the same data and Claude Code's folders.
    private struct Machine {
        let folder: URL

        var data: URL { folder.appending(path: "data", directoryHint: .isDirectory) }
        var claude: URL { folder.appending(path: "claude", directoryHint: .isDirectory) }

        /// A new engine on the machine's folders, as after a restart, behind a connected client.
        func start() async throws -> MoveSide {
            let host = InProcessHost(
                storage: .inFolder(data, log: DrakkarLog.silent),
                claude: ClaudeFolders(root: claude)
            )
            return try await MoveSide.connect(host, claude: claude, keepsSessionsByID: false)
        }
    }

    private func withTwoMachines(_ body: (Machine, Machine) async throws -> Void) async throws {
        let disk = LocalDisk()
        let folders = try [disk.makeFolder(named: "drakkar-note-a"), disk.makeFolder(named: "drakkar-note-b")]
        defer { for folder in folders { try? FileManager.default.removeItem(at: folder) } }
        let machines = folders.map(Machine.init(folder:))
        for machine in machines { try disk.makeFolders(machine.claude) }
        try await body(machines[0], machines[1])
    }

    /// The context a prompt of `session` from the pane `pane-1` gets on the host, `nil` for none.
    private func promptContext(of session: String, on side: MoveSide) async throws -> String? {
        let engine = try #require((side.host as? InProcessHost)?.engine)
        let answer = await engine.receiveHook(TestHooks.request("UserPromptSubmit", agent: "pane-1", session: session))
        #expect(answer.status == 200)
        guard !answer.body.isEmpty else { return nil }
        let output = try JSONDecoder().decode(JSONValue.self, from: Data(answer.body))
        #expect(output["hookSpecificOutput"]?["hookEventName"] == "UserPromptSubmit")
        return output["hookSpecificOutput"]?["additionalContext"]?.stringValue
    }

    @Test
    func theFirstPromptAfterTheMoveGetsTheNoteEvenAfterARestart() async throws {
        try await withTwoMachines { first, second in
            let mac = try await first.start()
            var server = try await second.start()
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let place = try await moving.place(on: server)
            let result = try await WorkspaceMove(
                source: mac.client,
                target: server.client,
                sourceClaude: nil,
                targetClaude: nil
            )
            .run(WorkspaceMoveTests.plan(moving, to: place)) { _ in }
            let arrived = result.arrival.workspace.path.path(percentEncoded: false)
            // A session that did not move gets nothing, nor does the one that moved on the machine it left.
            #expect(try await promptContext(of: HostSuites.HostConformanceTests.firstSession, on: server) == nil)
            #expect(try await promptContext(of: MoveWorkspace.session, on: mac) == nil)

            await server.client.disconnect()
            server = try await second.start()
            let note = try #require(try await promptContext(of: MoveWorkspace.session, on: server))
            #expect(
                note
                    == "This workspace moved from This Mac to dev-1. The project is now at \(arrived) (was "
                    + "\(moving.workspace.path(percentEncoded: false))); \(moving.workspace.path(percentEncoded: false)) "
                    + "and \(result.arrival.source.home) don't exist here. Re-read files before editing."
            )
            #expect(try await promptContext(of: MoveWorkspace.session, on: server) == nil)
        }
    }

    @Test
    func aNoteNotReadGoesWithTheSessionWhenItMovesOn() async throws {
        try await withTwoMachines { first, second in
            let mac = try await first.start()
            let server = try await second.start()
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let place = try await moving.place(on: server)
            let there = try await WorkspaceMove(
                source: mac.client,
                target: server.client,
                sourceClaude: nil,
                targetClaude: nil
            )
            .run(WorkspaceMoveTests.plan(moving, to: place)) { _ in }
            let back = MovePlan(
                id: UUID(),
                workspace: there.arrival.workspace.path,
                copy: MoveWorkspace.copy,
                project: moving.project,
                layout: moving.layout,
                from: "dev-1",
                to: "This Mac"
            )
            _ = try await WorkspaceMove(source: server.client, target: mac.client, sourceClaude: nil, targetClaude: nil)
                .run(back) { _ in }
            #expect(try await promptContext(of: MoveWorkspace.session, on: server) == nil)
            let note = try #require(try await promptContext(of: MoveWorkspace.session, on: mac))
            #expect(note.hasPrefix("This workspace moved from dev-1 to This Mac. The project is now at "))
            #expect(note.contains("(was \(there.arrival.workspace.path.path(percentEncoded: false)))"))
        }
    }
}

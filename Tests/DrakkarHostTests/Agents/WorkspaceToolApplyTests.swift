import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The agents' tools whose effect only this Mac's window applies: the engine decides and has the window apply, then
/// words what the window reports; a repeated report gets the same answer, and a gone client's applies are forgotten.
@Suite("Workspace tools this Mac's window applies")
struct WorkspaceToolApplyTests {
    /// A server whose project's commands the user allowed on this Mac, with its workspace `fix-it`.
    private struct Fixture {
        let server: ToolServer
        /// The folder of `fix-it`.
        let folder: URL

        var key: String { PathKey.normalized(folder) }

        /// The window's row of `fix-it`, idle with a shell open.
        func row(setup: WorkspaceToolFacts.Setup = .ok, busy: WorkspaceRowsFacts.Busy? = nil) -> WorkspaceRowsFacts {
            WorkspaceRowsFacts(
                rows: [
                    WorkspaceRowsFacts.Row(
                        path: key,
                        note: "shell",
                        agent: nil,
                        agentDetail: nil,
                        setup: setup,
                        setupError: nil,
                        fullSetup: nil,
                        merged: false,
                        busy: busy
                    )
                ],
                creating: [WorkspaceRowsFacts.Creating(name: "draft", createdBy: .agent, copiedFiles: nil)]
            )
        }

        /// `run_workspace_setup` from this Mac's window, as it asks for the main checkout's agent.
        func run(
            _ arguments: [String: JSONValue],
            rows: WorkspaceRowsFacts? = nil,
            applied: WorkspaceToolApplied? = nil,
            origin: String = "mac"
        ) async -> AgentToolAnswer {
            await server.engine.answerTool(
                AgentToolParams(
                    agentID: "main",
                    tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
                    arguments: arguments,
                    settings: SettingsToolFacts(projects: [PathKey.normalized(server.repository): .init()]),
                    rows: rows ?? row(),
                    applied: applied
                ),
                origin: origin
            )
        }
    }

    private func fixture() async throws -> Fixture {
        let server = try await ToolServer(ignored: ["*.txt"])
        try await server.tell()
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let started = try #require(await eventuallyRead { await server.engine.childStarts.started.values.first })
        #expect(
            await eventually {
                await server.call(DrakkarMCPTools.listWorkspaces).text.contains(#""workspace":"fix-it""#)
            }
        )
        var preferences = ProjectPreferences(root: server.repository)
        preferences.setupCommand = "echo ran >> setup-ran.txt"
        preferences.fullSetupCommand = "echo full"
        preferences.workspaceSetupAnswered = true
        try await server.engine.preferences.apply(
            ProjectPreferencesChange(from: ProjectPreferences(root: server.repository), to: preferences)
        )
        return Fixture(server: server, folder: URL(filePath: started.workspace.folder, directoryHint: .isDirectory))
    }

    private static func ran(_ output: String, result: WorkspaceCommandRun.Result = .succeeded) -> WorkspaceCommandRun {
        WorkspaceCommandRun(command: "echo ran", started: Date(), duration: 1, result: result, output: output)
    }

    @Test("The window's call has it start the setup; the engine runs nothing and words the window's report")
    func appliesThenWords() async throws {
        let fixture = try await fixture()
        let asked = await fixture.run(["workspace": "fix-it"])
        let apply = try #require(asked.apply, "\(asked.text)")
        guard case .runSetup(let run) = apply else {
            Issue.record("expected a setup to run")
            return
        }
        #expect(!asked.isError && run.workspace == fixture.key && !run.full && run.projects == nil)
        #expect(run.wait == .seconds(100))
        #expect(await fixture.server.engine.runningSetups().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.appending(path: "setup-ran.txt").path()))

        let answer = await fixture.run(
            ["workspace": "fix-it"],
            applied: WorkspaceToolApplied(id: run.id, outcome: .setupRan(Self.ran("ok")))
        )
        #expect(!answer.isError && answer.apply == nil)
        #expect(answer.text.contains(#""output":"ok""#) && answer.text.contains(#""workspace":"fix-it""#))

        let full = try #require(await fixture.run(["workspace": "fix-it", "full": true]).apply)
        let stillRuns = await fixture.run([:], applied: WorkspaceToolApplied(id: full.id, outcome: .stillRuns))
        #expect(
            stillRuns.text == WorkspaceSettingsWords.stillRuns("fix-it's full setup", seconds: 100, onRow: true)
        )
        let gone = try #require(await fixture.run(["workspace": "fix-it"]).apply)
        let wentAway = await fixture.run([:], applied: WorkspaceToolApplied(id: gone.id, outcome: .setupRan(nil)))
        #expect(wentAway.isError && wentAway.text == WorkspaceSettingsWords.wentAway("fix-it", full: false))
        await fixture.server.finish()
    }

    @Test("A report sent again gets the first answer; a report of no apply the engine keeps is no answer")
    func repeatedReport() async throws {
        let fixture = try await fixture()
        let apply = try #require(await fixture.run(["workspace": "fix-it"]).apply)
        let first = await fixture.run(
            [:],
            applied: WorkspaceToolApplied(id: apply.id, outcome: .setupRan(Self.ran("first")))
        )
        let again = await fixture.run(
            [:],
            applied: WorkspaceToolApplied(id: apply.id, outcome: .setupRan(Self.ran("second")))
        )
        #expect(again == first && first.text.contains(#""output":"first""#), "\(again.text)")
        let elsewhere = await fixture.run(
            [:],
            applied: WorkspaceToolApplied(id: apply.id, outcome: .stillRuns),
            origin: "other"
        )
        #expect(elsewhere.isError && elsewhere.text == WorkspaceToolAction.callForgotten)
        let unknown = await fixture.run([:], applied: WorkspaceToolApplied(id: UUID(), outcome: .stillRuns))
        #expect(unknown.isError && unknown.text == WorkspaceToolAction.callForgotten)
        await fixture.server.finish()
    }

    @Test("An apply whose client went is forgotten: its report gets no answer")
    func clientGone() async throws {
        let fixture = try await fixture()
        let window = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "window", name: "Window"),
                requiresExactBuild: true
            )
        )
        _ = try await window.connect(over: await fixture.server.engine.connectInMemory())
        let asked = try await window.agentTool(
            AgentToolParams(
                agentID: "main",
                tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
                arguments: ["workspace": "fix-it"],
                settings: SettingsToolFacts(projects: [PathKey.normalized(fixture.server.repository): .init()]),
                rows: fixture.row()
            )
        )
        let apply = try #require(asked.apply, "\(asked.text)")
        let origin = try #require(await fixture.server.engine.applies.pending[apply.id]?.origin)
        await window.disconnect()
        #expect(await eventually { await fixture.server.engine.applies.pending.isEmpty })
        let answer = await fixture.run(
            [:],
            applied: WorkspaceToolApplied(id: apply.id, outcome: .stillRuns),
            origin: origin
        )
        #expect(answer.isError && answer.text == WorkspaceToolAction.callForgotten)
        await fixture.server.finish()
    }

    @Test("For the window the engine refuses by what its row shows, and by a workspace it still creates")
    func refusesByTheRow() async throws {
        let fixture = try await fixture()
        let refused = { (arguments: [String: JSONValue], rows: WorkspaceRowsFacts) in
            let answer = await fixture.run(arguments, rows: rows)
            #expect(answer.isError && answer.apply == nil, "\(answer.text)")
            return answer.text
        }
        let name: [String: JSONValue] = ["workspace": "fix-it"]
        #expect(await refused(name, fixture.row(busy: .creating)) == WorkspaceSettingsWords.stillCreating("fix-it"))
        #expect(await refused(name, fixture.row(busy: .deleting)) == WorkspaceSettingsWords.beingDeleted("fix-it"))
        #expect(
            await refused(name, fixture.row(setup: .running))
                == WorkspaceSettingsWords.alreadyRunning("fix-it", full: false)
        )
        #expect(
            await refused(name, fixture.row(setup: .waitingForApproval))
                == WorkspaceSettingsWords.waitsForAnswer("fix-it")
        )
        #expect(
            await refused(["workspace": "fix-it", "full": true], fixture.row(setup: .failed))
                == WorkspaceSettingsWords.fullSetupRefusal("fix-it", .setupFailed)
        )
        #expect(await refused(["workspace": "Draft"], fixture.row()) == WorkspaceSettingsWords.stillCreating("Draft"))
        await fixture.server.finish()
    }

    @Test("A full setup not allowed as it is when it ran is refused by the commands now; a setup is told as it ran")
    func notApprovedMeanwhile() async throws {
        let fixture = try await fixture()
        let full = try #require(await fixture.run(["workspace": "fix-it", "full": true]).apply)
        let refused = await fixture.run(
            [:],
            applied: WorkspaceToolApplied(id: full.id, outcome: .setupRan(Self.ran("", result: .notApproved)))
        )
        #expect(refused.isError && refused.text == WorkspaceSettingsWords.notRun(.usersOwn), "\(refused.text)")
        let setup = try #require(await fixture.run(["workspace": "fix-it"]).apply)
        let told = await fixture.run(
            [:],
            applied: WorkspaceToolApplied(id: setup.id, outcome: .setupRan(Self.ran("", result: .notApproved)))
        )
        #expect(!told.isError && told.text.contains("not run: waiting for the user's Allow"), "\(told.text)")
        await fixture.server.finish()
    }
}

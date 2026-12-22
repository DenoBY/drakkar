import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// `workspace_settings` and `run_workspace_setup` on real repositories: what an agent asked to check the
/// workspace setup sees, and the setup it may run again.
@Suite("Workspace settings read and run tools", .serialized, .hangGuard)
@MainActor
struct WorkspaceSettingsReadToolTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the agent in the main checkout.
        let mainAgent: String

        var root: URL { project.project.root }

        func call(_ tool: String, _ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(tool: tool, arguments: arguments, agentID: agent ?? mainAgent)
        }

        func read() async throws -> JSONValue {
            let result = await call(WorkspaceSettingsMCPTools.workspaceSettings)
            #expect(!result.isError, "\(result.text)")
            return try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        }

        func run(_ workspace: String? = nil, agent: String? = nil) async -> MCPToolResult {
            await call(
                WorkspaceSettingsMCPTools.runWorkspaceSetup,
                workspace.map { ["workspace": .string($0)] } ?? [:],
                agent: agent
            )
        }

        /// A shell pane in `workspace`, standing for its agent.
        func agent(in workspace: WorkspaceModel) throws -> String {
            try #require(project.tabState.addTab(in: workspace.path, kind: .shell, start: nil).orderedPanes.first)
                .agentID
        }
    }

    private func fixture(prepare: (DiskWorkspaces) async throws -> Void = { _ in }) async throws -> Fixture {
        let disk = try await DiskWorkspaces(hostPreferences: true, hostRunLog: true)
        try await prepare(disk)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        return Fixture(disk: disk, project: project, tools: DrakkarTools(app: disk.app), mainAgent: pane.agentID)
    }

    private func setUp(_ fixture: Fixture, setup: String?, teardown: String? = nil, copy: [String]? = nil) {
        fixture.project.updatePreferences { entry in
            entry.setupCommand = setup
            entry.teardownCommand = teardown
            entry.copyPaths = copy
            entry.workspaceSetupAnswered = true
        }
    }

    // MARK: - workspace_settings

    @Test("On this Mac: the commands, the copy list with its modes and presets, what Drakkar brings itself; no rules")
    func thisMac() async throws {
        let fixture = try await fixture { disk in
            try disk.write(".gitignore", "CLAUDE.md\n", in: disk.repo())
            try await disk.commitAll("ignore", in: disk.repo())
            try disk.write("CLAUDE.md", "rules\n", in: disk.repo())
        }
        setUp(fixture, setup: "echo ok", teardown: "echo bye", copy: [".env", "CLAUDE.md", "vendor/"])
        fixture.project.updatePreferences { entry in
            entry.syncPaths = ["CLAUDE.md", "notes"]
            entry.removedPresets = ["CLAUDE.local.md"]
        }
        let answer = try await fixture.read()
        let settings = try #require(answer["settings"])
        #expect(settings["stored_in"]?.stringValue?.hasPrefix("This Mac") == true)
        #expect(settings["setup"] == "echo ok" && settings["teardown"] == "echo bye")
        #expect(
            settings["copy"] == [
                ["path": "CLAUDE.md", "mode": "sync"],
                [
                    "path": "notes", "mode": "sync",
                    "note": "git does not ignore it here, so new workspaces do not sync it",
                ],
                ["path": ".env", "mode": "copy"], ["path": "vendor/", "mode": "copy"],
            ]
        )
        let presets = settings["presets"]?.arrayValue ?? []
        #expect(presets.map { $0["path"] } == [".claude", "CLAUDE.local.md"])
        #expect(presets.first?["state"]?.stringValue?.hasPrefix("synced without an entry") == true)
        #expect(presets.last?["state"]?.stringValue?.hasPrefix("removed by the user") == true)
        #expect(settings["copy_read_from"] == "this Mac")
        #expect(settings["brought_by_drakkar"] == [])
        #expect(settings["commands"] == "the user's own: they run without asking")
        #expect(settings["waiting_for_allow"] == nil)
        #expect(answer["workspaces"] == [])
        // The rules are workspace_setup_guide's.
        #expect(answer["guide"] == nil)
        #expect(answer.objectValue?.keys.sorted() == ["settings", "workspaces"])
    }

    @Test("A setup the agent saved waits for Allow, and the answer says which command and who saved it")
    func waitingForAllow() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo mine")
        let saved = await fixture.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, ["setup": "npm ci"])
        #expect(!saved.isError, "\(saved.text)")
        let settings = try #require(try await fixture.read()["settings"])
        #expect(settings["setup"] == "npm ci")
        #expect(settings["waiting_for_allow"]?["commands"] == ["setup"])
        // The calling pane is a shell here; a claude pane reads "claude, with save_workspace_settings".
        #expect(settings["waiting_for_allow"]?["by"] == "shell, with save_workspace_settings")
        #expect(settings["commands"]?.stringValue?.hasPrefix("waiting for the user's Allow") == true)
    }

    @Test("A removal on this Mac: the answer gives the command still running and names it apart; it runs on")
    func removalWaiting() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo mine")
        let saved = await fixture.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, ["setup": ""])
        #expect(!saved.isError, "\(saved.text)")
        #expect(saved.text.contains("keeps running until the user's Allow"))
        let settings = try #require(try await fixture.read()["settings"])
        #expect(settings["setup"] == "echo mine")
        #expect(settings["waiting_for_allow"]?["commands"] == ["setup"])
        #expect(settings["waiting_for_allow"]?["removed"] == ["setup"])
        #expect(settings["commands"] == "the user's own: they run without asking")
    }

    @Test("A removal refuses no run_workspace_setup: the setup that still runs runs; beside a new text it is refused")
    func removalRuns() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo mine", teardown: "echo down")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let run = {
            await fixture.call(WorkspaceSettingsMCPTools.runWorkspaceSetup, ["workspace": .string(workspace.name)])
        }

        _ = await fixture.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, ["teardown": ""])
        let ran = await run()
        #expect(!ran.isError, "\(ran.text)")
        #expect(ran.text.contains("mine"))

        _ = await fixture.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, ["setup": "echo agent"])
        let refused = await run()
        #expect(refused.isError && refused.text.contains("waiting for the user's Allow"), "\(refused.text)")
    }

    @Test("A removal in the project's file: the same, with the mix's new text saying the commands do not run")
    func removalWaitingInFile() async throws {
        let fixture = try await fixture { disk in
            let config = #"{"setup": "true", "teardown": "true --down"}"#
            try disk.write(WorkspaceConfig.relativePath, config, in: disk.repo())
        }
        let running = try #require(fixture.project.settings.snapshot().approvable)
        fixture.project.updatePreferences { $0.approvedCommands = [running] }

        let saved = await fixture.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, ["teardown": ""])
        #expect(!saved.isError, "\(saved.text)")
        let settings = try #require(try await fixture.read()["settings"])
        #expect(settings["teardown"] == "true --down")
        #expect(settings["waiting_for_allow"]?["commands"] == ["teardown"])
        #expect(settings["waiting_for_allow"]?["removed"] == ["teardown"])
        let note = settings["waiting_for_allow"]?["removed_note"]?.stringValue
        #expect(note?.contains("keeps running") == true && note?.contains("stays in the file") == true)
        #expect(settings["commands"]?.stringValue?.hasPrefix("allowed by the user") == true)

        _ = await fixture.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, ["setup": "true --new"])
        let mix = try #require(try await fixture.read()["settings"])
        #expect(mix["waiting_for_allow"]?["commands"] == ["setup", "teardown"])
        #expect(mix["waiting_for_allow"]?["removed"] == ["teardown"])
        #expect(mix["commands"]?.stringValue?.hasPrefix("waiting for the user's Allow") == true)
        let mixed = mix["waiting_for_allow"]?["removed_note"]?.stringValue
        #expect(mixed?.contains("do not run until then") == true && mixed?.contains("keeps running") == false)
    }

    @Test("A synced path the agent saved while git sees it waits for Allow beside the commands, until ignored")
    func syncWaitingForAllow() async throws {
        let fixture = try await fixture { disk in try disk.write(".env", "text\n", in: disk.repo()) }
        let saved = await fixture.call(
            WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            ["setup": "npm ci", "copy": [["path": ".env", "mode": "sync"]]]
        )
        #expect(!saved.isError, "\(saved.text)")
        let settings = try #require(try await fixture.read()["settings"])
        #expect(settings["waiting_for_allow"]?["sync"] == [".env"])
        #expect(settings["waiting_for_allow"]?["commands"] == ["setup"])
        let line = settings["copy"]?.arrayValue?.first { $0["path"] == ".env" }
        #expect(line?["note"]?.stringValue?.hasPrefix("waits for the user's Allow") == true)

        #expect(await fixture.project.settings.ignoreOnThisMac(".env"))
        let after = try #require(try await fixture.read()["settings"])
        #expect(after["waiting_for_allow"]?["sync"] == nil)
        #expect(after["waiting_for_allow"]?["commands"] == ["setup"])
    }

    @Test("In the project's file Kept local: stored in Project, the scripts carried by Drakkar, not allowed yet")
    func projectKeptLocal() async throws {
        let fixture = try await fixture { disk in
            try disk.write(
                WorkspaceConfig.relativePath,
                #"{"setup": "sh .drakkar/workspace/setup.sh"}"#,
                in: disk.repo()
            )
            try disk.write(".drakkar/workspace/setup.sh", "echo set\n", in: disk.repo())
        }
        #expect(await fixture.project.settings.setWorkspaceFileSharing(.keptLocal))
        let settings = try #require(try await fixture.read()["settings"])
        #expect(
            settings["stored_in"]
                == "Project: .drakkar/workspace/workspace.json, Kept local (.drakkar/workspace/ is kept out of git)"
        )
        #expect(settings["copy_read_from"] == .string(WorkspaceConfig.relativePath))
        let brought = settings["brought_by_drakkar"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(
            brought.contains(
                ".drakkar/workspace/ (setup.sh): kept out of git, copied into every workspace and agent copy"
            )
        )
        #expect(
            settings["commands"]?.stringValue
                == "not allowed yet: Workspace settings has no Allow for this: Drakkar asks the user (Run this setup?) "
                + "when a new workspace is made"
        )
    }

    @Test("In the project's file Committed: stored in Project, Committed")
    func projectCommitted() async throws {
        let fixture = try await fixture { disk in
            try disk.write(WorkspaceConfig.relativePath, #"{"setup": "true"}"#, in: disk.repo())
            try await disk.commitAll("settings", in: disk.repo())
        }
        let settings = try #require(try await fixture.read()["settings"])
        #expect(
            settings["stored_in"] == "Project: .drakkar/workspace/workspace.json, Committed (goes to git with the code)"
        )
    }

    @Test("A failed setup shows its command, exit status, start, duration and the end of its output")
    func failedSetup() async throws {
        let fixture = try await fixture()
        let command = "echo step one; echo bad thing >&2; exit 7"
        setUp(fixture, setup: command)
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let entry = try #require(try await fixture.read()["workspaces"]?.arrayValue?.first)
        #expect(entry["workspace"] == .string(workspace.name))
        let setup = try #require(entry["setup"])
        #expect(setup["command"] == .string(command))
        #expect(setup["result"] == "failed with exit status 7")
        #expect(setup["exit_status"] == 7)
        #expect(setup["output"] == "step one\nbad thing")
        #expect(setup["duration_seconds"]?.doubleValue != nil)
        #expect(setup["started"]?.stringValue?.isEmpty == false)
        #expect(setup["output_cut"] == nil)
        #expect(entry["teardown"] == nil)
    }

    @Test("Only the end of a long output is kept, and the answer says so")
    func cappedOutput() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "seq 1 100")
        _ = try await fixture.disk.newWorkspace(in: fixture.project)
        let setup = try #require(try await fixture.read()["workspaces"]?.arrayValue?.first?["setup"])
        let output = try #require(setup["output"]?.stringValue)
        #expect(output.split(separator: "\n").count == WorkspaceCommandRun.outputLines)
        #expect(output.hasPrefix("41\n") && output.hasSuffix("\n100"))
        #expect(setup["output_cut"]?.stringValue?.hasPrefix("only the last 60 lines") == true)
        #expect(setup["result"] == "succeeded" && setup["exit_status"] == 0)
    }

    @Test("A deleted workspace's runs go with it; its teardown stays as the project's last")
    func goesWithWorkspace() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo up", teardown: "echo down")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let key = PathKey.normalized(workspace.path)
        #expect(fixture.project.services.workspaceRuns.lastRuns(in: key)?.setup?.output == "up")

        let review = fixture.disk.center.store(for: fixture.project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(await eventually { fixture.project.workspaces.isEmpty })
        #expect(fixture.project.services.workspaceRuns.lastRuns(in: key) == nil)
        // The teardown runs when the trash is purged.
        #expect(try await fixture.read()["last_teardown_of_a_deleted_workspace"] == nil)
        await fixture.disk.app.workspaceTrash.trash.purgeWaiting()
        let answer = try await fixture.read()
        #expect(answer["workspaces"] == [])
        let teardown = try #require(answer["last_teardown_of_a_deleted_workspace"])
        #expect(teardown["workspace"] == .string(workspace.name))
        #expect(teardown["command"] == "echo down" && teardown["output"] == "down")
    }

    @Test("Each workspace and a deleted one's teardown go by name, never by their ws-N")
    func namesNoFolders() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo up", teardown: "echo down")
        _ = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "search")
        let deleted = try await fixture.disk.newWorkspace(in: fixture.project, type: "fix", name: "billing")
        let review = fixture.disk.center.store(for: fixture.project)
        await review.finish.beginDelete(deleted)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        #expect(await eventually { fixture.project.workspaces.count == 1 })
        await fixture.disk.app.workspaceTrash.trash.purgeWaiting()

        let result = await fixture.call(WorkspaceSettingsMCPTools.workspaceSettings)
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        #expect(answer["workspaces"]?.arrayValue?.map { $0["workspace"] } == ["search"])
        #expect(answer["last_teardown_of_a_deleted_workspace"]?["workspace"] == "billing")
        let text = fixture.project.withoutFolders(result.text)
            .replacingOccurrences(of: WorkspaceEnvironment.path(of: deleted.path), with: "")
        #expect(!text.contains("ws-"), "\(result.text)")
    }

    // MARK: - run_workspace_setup

    @Test(
        "run_workspace_setup takes a workspace by its name, not its ws-N folder or full branch; the answer names no ws-N"
    )
    func runByNameOnly() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "search")
        let key = PathKey.normalized(workspace.path)
        let first = fixture.project.services.workspaceRuns.lastRuns(in: key)?.setup?.started

        for wrong in [workspace.folderName, "feature/search"] {
            let refused = await fixture.run(wrong)
            #expect(refused.isError)
            #expect(refused.text == "No workspace \(wrong) in repo; list_workspaces shows the workspaces by name.")
        }
        #expect(fixture.project.services.workspaceRuns.lastRuns(in: key)?.setup?.started == first)

        let result = await fixture.run("Search")
        #expect(!result.isError, "\(result.text)")
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        #expect(answer["workspace"] == "search" && answer["result"] == "succeeded")
        #expect(!fixture.project.withoutFolders(result.text).contains("ws-"), "\(result.text)")
    }

    @Test("A name two workspaces share is refused with both, and neither runs its setup")
    func runAmbiguousName() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let feature = try await fixture.disk.newWorkspace(in: fixture.project, type: "feature", name: "search")
        let fix = try await fixture.disk.newWorkspace(in: fixture.project, type: "fix", name: "search")
        setUp(fixture, setup: "echo again")

        let result = await fixture.run("search")
        #expect(result.isError)
        let listed = [feature, fix].map {
            "search on branch \($0.branch ?? "") in \(WorkspaceEnvironment.path(of: $0.path))"
        }
        #expect(
            result.text
                == "search names 2 workspaces of repo: \(listed.joined(separator: "; ")). Drakkar's tools take a "
                + "workspace only by its name: ask the user to rename all but one in Drakkar's sidebar, then call again."
        )
        #expect(fixture.project.setups.running.isEmpty)
        for workspace in [feature, fix] {
            let runs = fixture.project.services.workspaceRuns.lastRuns(in: PathKey.normalized(workspace.path))
            #expect(runs?.setup?.output == "ok")
        }
    }

    @Test("Run again gets the workspace's environment, answers with the run and keeps it for workspace_settings")
    func runsWithEnvironment() async throws {
        let fixture = try await fixture()
        // Told apart by output: both runs can start within one second, the precision of `started`.
        setUp(fixture, setup: "echo created")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let ports = try #require(workspace.record.ports)
        let first = try #require(
            fixture.project.services.workspaceRuns.lastRuns(in: PathKey.normalized(workspace.path))
        )
        #expect(first.setup?.output == "created")
        setUp(fixture, setup: #"echo "$DRAKKAR_WORKSPACE_KEY $PORT $DRAKKAR_PORT_BASE""#)

        let result = await fixture.run(workspace.name)
        #expect(!result.isError, "\(result.text)")
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        let key = workspace.folderName.replacingOccurrences(of: "-", with: "_")
        #expect(answer["output"] == .string("\(key) \(ports.base) \(ports.base)"))
        #expect(answer["result"] == "succeeded" && answer["workspace"] == .string(workspace.name))
        #expect(fixture.project.setups.running.isEmpty)

        let recorded = try #require(try await fixture.read()["workspaces"]?.arrayValue?.first?["setup"])
        #expect(recorded["output"] == answer["output"])
    }

    @Test("A setup waiting for the user's Allow is refused, and nothing asks the user")
    func refusedWithoutAllow() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo mine")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        _ = await fixture.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, ["setup": "echo agent"])
        let result = await fixture.run(workspace.name)
        #expect(result.isError && result.text.contains("waiting for the user's Allow"), "\(result.text)")
        #expect(fixture.project.setups.approvals.isEmpty)
        let runs = fixture.project.services.workspaceRuns.lastRuns(in: PathKey.normalized(workspace.path))
        #expect(runs?.setup?.output == "mine")
    }

    @Test("A setup the repository's file holds and the user never approved is refused")
    func refusedNotApproved() async throws {
        let fixture = try await fixture { disk in
            try disk.write(WorkspaceConfig.relativePath, #"{"setup": "echo repo"}"#, in: disk.repo())
            try await disk.commitAll("settings", in: disk.repo())
        }
        setUp(fixture, setup: nil)
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        #expect(!fixture.project.setups.approvals.isEmpty)
        fixture.project.setups.skipSetup(hash: try #require(fixture.project.setups.approval).hash)
        let result = await fixture.run(workspace.name)
        #expect(result.isError && result.text.contains("skipped: the user answered"), "\(result.text)")
        #expect(fixture.project.setups.approvals.isEmpty)
    }

    @Test("A setup already running in the workspace is not started twice")
    func refusedWhileRunning() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        fixture.project.setups.running[PathKey.normalized(workspace.path)] = "echo ok"
        let result = await fixture.run(workspace.name)
        #expect(result.isError && result.text.contains("already running"), "\(result.text)")
    }

    @Test("A workspace still being created or being deleted does not run its setup again")
    func refusedWhileCreatedOrRemoved() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let key = PathKey.normalized(workspace.path)

        // A refresh lists the worktree before its creation ends.
        fixture.project.creations.pending.append(PendingWorkspace(name: workspace.folderName, agent: .claude))
        let creating = await fixture.run(workspace.name)
        #expect(creating.isError && creating.text.contains("still being created"), "\(creating.text)")
        fixture.project.creations.pending.removeAll()

        fixture.project.removals.removingWorktrees.insert(key)
        let removing = await fixture.run(workspace.name)
        #expect(removing.isError && removing.text.contains("is being deleted"), "\(removing.text)")
        fixture.project.removals.removingWorktrees.remove(key)
        #expect(fixture.project.setups.running.isEmpty)
    }

    @Test("A setup that starts after the Delete dialog opened shows the dialog again with it; nothing goes")
    func deleteSeesNewSetup() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let review = fixture.disk.center.store(for: fixture.project)
        await review.finish.beginDelete(workspace)
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedBusy = true
        fixture.project.setups.running[PathKey.normalized(workspace.path)] = "echo ok"
        await review.finish.runDelete(choice: choice)
        #expect(fixture.disk.exists(workspace.path))
        #expect(fixture.project.workspaces.contains { $0 === workspace })
        #expect(try review.deleteDialog().removed.busy == [.setup(command: "echo ok")])
        guard case .failure(let title, _) = review.notice else {
            Issue.record("expected a failure notice, got \(String(describing: review.notice))")
            return
        }
        #expect(title == "\(workspace.name) not deleted: it changed")
    }

    @Test(
        "Delete during a setup names it in the dialog, stops it first and deletes; the agent hears the user stopped it"
    )
    func deleteStopsSetup() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let marker = fixture.disk.base.appending(path: "started-\(UUID().uuidString)")
        setUp(fixture, setup: "touch '\(marker.path(percentEncoded: false))'\nsleep 60")
        let run = Task { await fixture.run(workspace.name) }
        #expect(await eventually { FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) })

        let review = fixture.disk.center.store(for: fixture.project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.removed.busy.contains(.setup(command: "touch '\(marker.path(percentEncoded: false))'")))
        var choice = facts.defaultChoice
        choice.confirmedBusy = true
        await review.finish.runDelete(choice: choice)
        #expect(!fixture.disk.exists(workspace.path))
        #expect(!fixture.project.workspaces.contains { $0 === workspace })

        let answer = await run.value
        #expect(!answer.isError && answer.text.contains("stopped by the user"), "\(answer.text)")
    }

    @Test("full: true runs the full setup with the workspace's environment; workspace_settings shows it and its run")
    func runsFullSetup() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo light")
        fixture.project.updatePreferences { $0.fullSetupCommand = #"echo "full $DRAKKAR_WORKSPACE_KEY $PORT""# }
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let ports = try #require(workspace.record.ports)

        let result = await fixture.call(
            WorkspaceSettingsMCPTools.runWorkspaceSetup,
            ["workspace": .string(workspace.name), "full": true]
        )
        #expect(!result.isError, "\(result.text)")
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        let key = workspace.folderName.replacingOccurrences(of: "-", with: "_")
        #expect(answer["output"] == .string("full \(key) \(ports.base)"))
        #expect(answer["result"] == "succeeded" && answer["full_setup"] == true)
        #expect(fixture.project.setups.runningFull.isEmpty && fixture.project.setups.status(at: workspace.path) == nil)

        let read = try await fixture.read()
        #expect(read["settings"]?["full_setup"] == .string(#"echo "full $DRAKKAR_WORKSPACE_KEY $PORT""#))
        let runs = try #require(read["workspaces"]?.arrayValue?.first)
        #expect(runs["full_setup"]?["output"] == answer["output"])
        #expect(runs["setup"]?["output"] == "light")
    }

    @Test("full: true is refused after the workspace's setup failed; the full setup does not run")
    func fullSetupAfterFailedSetup() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "exit 4")
        let marker = fixture.disk.base.appending(path: "full-\(UUID().uuidString)")
        fixture.project.updatePreferences { $0.fullSetupCommand = "touch '\(marker.path(percentEncoded: false))'" }
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let result = await fixture.call(
            WorkspaceSettingsMCPTools.runWorkspaceSetup,
            ["workspace": .string(workspace.name), "full": true]
        )
        #expect(result.isError && result.text.contains("setup failed"), "\(result.text)")
        // After a restart only the log knows the setup failed.
        fixture.project.setups.dismissSetupStatus(at: workspace.path)
        #expect(fixture.project.setups.fullSetupBlock(at: workspace.path) == .setupFailed)
        #expect(!FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
    }

    @Test("Delete during a full setup names it as one in the dialog, stops it first and deletes the workspace")
    func deleteStopsFullSetup() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let marker = fixture.disk.base.appending(path: "started-\(UUID().uuidString)")
        let touch = "touch '\(marker.path(percentEncoded: false))'"
        fixture.project.updatePreferences { $0.fullSetupCommand = "\(touch)\nsleep 60" }
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let run = Task { await fixture.project.setups.runFullSetup(in: workspace.path) }
        #expect(await eventually { FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) })
        #expect(fixture.project.setups.runsFullSetup(at: workspace.path))

        let review = fixture.disk.center.store(for: fixture.project)
        await review.finish.beginDelete(workspace)
        let facts = try review.deleteDialog()
        #expect(facts.removed.busy.contains(.setup(command: touch, isFull: true)))
        var choice = facts.defaultChoice
        choice.confirmedBusy = true
        await review.finish.runDelete(choice: choice)
        await run.value
        #expect(!fixture.disk.exists(workspace.path))
        #expect(!fixture.project.workspaces.contains { $0 === workspace })
        #expect(fixture.project.setups.runningFull.isEmpty)
    }

    @Test("A setup the user stops answers run_workspace_setup and workspace_settings with stopped by the user")
    func stoppedByUser() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let marker = fixture.disk.base.appending(path: "started-\(UUID().uuidString)")
        setUp(fixture, setup: "touch '\(marker.path(percentEncoded: false))'; sleep 60")
        let run = Task { await fixture.run(workspace.name) }
        #expect(await eventually { FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) })
        await fixture.project.setups.stopSetup(at: workspace.path)
        let result = await run.value
        #expect(!result.isError, "\(result.text)")
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
        #expect(answer["result"] == "stopped by the user in Drakkar before it ended")
        let recorded = try #require(try await fixture.read()["workspaces"]?.arrayValue?.first?["setup"])
        #expect(recorded["result"] == "stopped by the user in Drakkar before it ended")
        guard case .stopped(let stop) = fixture.project.setups.status(at: workspace.path) else {
            Issue.record("expected Setup stopped")
            return
        }
        #expect(stop.agentRuns)
    }

    @Test("An agent in a folder that is no listed workspace is not taken for main's agent")
    func unlistedCaller() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        let elsewhere = fixture.disk.base.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let tab = fixture.project.tabState.addTab(in: elsewhere, kind: .shell, start: nil)
        let agent = try #require(tab.orderedPanes.first).agentID
        #expect(fixture.project.workspace(of: tab).isMain)

        let result = await fixture.run(workspace.name, agent: agent)
        #expect(result.isError && result.text.contains("is not a workspace of"), "\(result.text)")
        #expect(fixture.project.setups.running.isEmpty)
    }

    @Test("Two calls at once run the setup once: the second is refused while the first runs")
    func concurrentCalls() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        setUp(fixture, setup: "sleep 0.3; echo again")
        async let first = fixture.run(workspace.name)
        async let second = fixture.run(workspace.name)
        let results = await [first, second]
        #expect(results.filter(\.isError).count == 1, "\(results.map(\.text))")
        #expect(results.contains { $0.isError && $0.text.contains("already running") })
        #expect(results.contains { !$0.isError && $0.text.contains(#""output":"again""#) })
    }

    @Test("A workspace's agent runs its own setup only; main's agent names any workspace, never main")
    func permissions() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let first = try await fixture.disk.newWorkspace(in: fixture.project)
        let second = try await fixture.disk.newWorkspace(in: fixture.project)
        let firstAgent = try fixture.agent(in: first)

        let other = await fixture.run(second.name, agent: firstAgent)
        #expect(other.isError && other.text.hasPrefix("Only the agent in the main checkout"), "\(other.text)")
        let own = await fixture.run(agent: firstAgent)
        #expect(!own.isError, "\(own.text)")

        let unnamed = await fixture.run()
        #expect(unnamed.isError && unnamed.text.hasPrefix("`workspace` is required in the main checkout"))
        let main = await fixture.run("main")
        #expect(main.isError && main.text.hasPrefix("main is the project's main checkout"))
        let missing = await fixture.run("ws-99")
        #expect(missing.isError && missing.text.hasPrefix("No workspace ws-99"))
        let byMain = await fixture.run(second.name)
        #expect(!byMain.isError, "\(byMain.text)")
    }

    @Test("A setup longer than the answer may wait goes on; the answer says it still runs")
    func stillRunning() async throws {
        let fixture = try await fixture()
        setUp(fixture, setup: "echo ok")
        let workspace = try await fixture.disk.newWorkspace(in: fixture.project)
        setUp(fixture, setup: "sleep 1; echo slow")
        try await #require(fixture.disk.played.engine.withLock { $0 }).setSetupAnswerLimit(.milliseconds(100))
        let result = await fixture.run(workspace.name)
        #expect(!result.isError && result.text.contains("setup still runs"), "\(result.text)")
        let key = PathKey.normalized(workspace.path)
        #expect(await eventually { fixture.project.setups.running[key] == nil })
        #expect(fixture.project.services.workspaceRuns.lastRuns(in: key)?.setup?.output == "slow")
    }
}

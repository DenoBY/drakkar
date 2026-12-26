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
            let rows = rows ?? row()
            let settings = SettingsToolFacts(projects: [PathKey.normalized(server.repository): .init()])
            return await server.engine.answerClientTool(
                AgentToolParams(
                    agentID: "main",
                    tool: WorkspaceSettingsMCPTools.runWorkspaceSetup,
                    arguments: arguments,
                    context: applied.map { .applied($0, rows: rows) } ?? .pane(.settings(settings, rows: rows))
                ),
                origin: origin
            )
        }
    }

    /// What this Mac's window tells of the settings of the fixture's project.
    private static func settings(_ fixture: Fixture) -> SettingsToolFacts {
        SettingsToolFacts(projects: [PathKey.normalized(fixture.server.repository): .init()])
    }

    /// `try_workspace_setup` from this Mac's window for the main checkout's agent, which shows the workspace `draft`
    /// being made.
    private static func trial(
        _ fixture: Fixture,
        applied: WorkspaceToolApplied? = nil,
        origin: String = "mac"
    ) async -> AgentToolAnswer {
        let rows = WorkspaceRowsFacts(
            rows: [],
            creating: [WorkspaceRowsFacts.Creating(name: "setup-trial-1", createdBy: .user, copiedFiles: nil)]
        )
        return await fixture.server.engine.answerClientTool(
            AgentToolParams(
                agentID: "main",
                tool: WorkspaceSettingsMCPTools.tryWorkspaceSetup,
                arguments: [:],
                context: applied.map { .applied($0, rows: rows) }
                    ?? .pane(.settings(Self.settings(fixture), rows: rows))
            ),
            origin: origin
        )
    }

    private func fixture() async throws -> Fixture {
        let server = try await ToolServer(ignored: ["*.txt"])
        try await server.tell()
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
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
        #expect(await fixture.server.engine.isolated { $0.tools.settings.runningSetups() }.isEmpty)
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
                context: .pane(.settings(Self.settings(fixture), rows: fixture.row()))
            )
        )
        let apply = try #require(asked.apply, "\(asked.text)")
        let origin = try #require(await fixture.server.engine.isolated { $0.tools.applies.pending[apply.id]?.origin })
        await window.disconnect()
        #expect(await eventually { await fixture.server.engine.isolated { $0.tools.applies.pending.isEmpty } })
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

    @Test("A setup or full setup not allowed as it is when it ran is refused by the commands now, as on a server")
    func notApprovedMeanwhile() async throws {
        let fixture = try await fixture()
        let notRun = WorkspaceSettingsWords.notRun(.usersOwn)
        for full in [true, false] {
            let apply = try #require(await fixture.run(["workspace": "fix-it", "full": .bool(full)]).apply)
            let refused = await fixture.run(
                [:],
                applied: WorkspaceToolApplied(id: apply.id, outcome: .setupRan(Self.ran("", result: .notApproved)))
            )
            #expect(refused.isError && refused.text == notRun, "\(refused.text)")
            let words = RunSetupWords(
                name: "fix-it",
                full: full,
                projects: nil,
                project: fixture.server.repository,
                preferences: nil,
                wait: .seconds(1),
                onRow: false
            )
            let ran = Self.ran("", result: .notApproved)
            let onServer = await fixture.server.engine.isolated {
                await $0.tools.settings.runSetupAnswer(words, .setupRan(ran), on: $0)
            }
            #expect(onServer == refused)
        }
        await fixture.server.finish()
    }

    @Test("A project of a folder whose setup or full setup was not allowed as it is when it ran did not run, as alone")
    func groupNotApprovedMeanwhile() async throws {
        let fixture = try await fixture()
        for full in [true, false] {
            let words = RunSetupWords(
                name: "fix-it",
                full: full,
                projects: ["api", "web"],
                project: fixture.server.repository,
                preferences: nil,
                wait: .seconds(1),
                onRow: !full
            )
            let ran = [
                WorkspaceToolApplied.ProjectRun(project: "api", run: Self.ran("", result: .notApproved)),
                WorkspaceToolApplied.ProjectRun(project: "web", run: Self.ran("done")),
            ]
            let answer = await fixture.server.engine.isolated {
                await $0.tools.settings.runSetupAnswer(words, .groupRan(ran), on: $0)
            }
            let reply = try JSONDecoder().decode(JSONValue.self, from: Data(answer.text.utf8))
            let projects = reply.objectValue?["projects"]?.arrayValue
            #expect(!answer.isError)
            #expect(projects?.first == WorkspaceSettingsWords.groupRunNotRun("api", notAllowed: true), "\(answer.text)")
            #expect(projects?.last?.objectValue?["project"] == "web")
        }
        await fixture.server.finish()
    }

    @Test("For the window the engine decides an Add project, adds nothing itself and words the window's report")
    func addsProjectThroughTheWindow() async throws {
        let server = try await ToolServer(projects: ["api": nil, "web": nil])
        let api = server.repository.appending(path: "api", directoryHint: .isDirectory)
        let web = server.repository.appending(path: "web", directoryHint: .isDirectory)
        try await server.tell(also: [ProjectPreferences(root: api), ProjectPreferences(root: web)])
        let created = await server.create(#"[{"task":"Add the endpoint.","name":"endpoint","projects":["api"]}]"#)
        #expect(!created.isError, "\(created.text)")
        let group = try #require(await server.engine.groups.load().first)
        let add = { (arguments: [String: JSONValue], applied: WorkspaceToolApplied?) in
            await server.engine.answerClientTool(
                AgentToolParams(
                    agentID: "main",
                    tool: DrakkarMCPTools.addWorkspaceProject,
                    arguments: arguments,
                    context: applied.map { .applied($0, rows: WorkspaceRowsFacts(rows: [], creating: [])) }
                        ?? .pane(.rows(WorkspaceRowsFacts(rows: [], creating: [])))
                ),
                origin: "mac"
            )
        }
        let named: [String: JSONValue] = ["project": "web", "workspace": "endpoint"]
        let asked = await add(named, nil)
        guard case .addProject(let apply)? = asked.apply else {
            Issue.record("expected a project to add, got \(asked.text)")
            return
        }
        #expect(!asked.isError && apply.workspace == PathKey.normalized(group.folder))
        #expect(PathKey.normalized(apply.project) == PathKey.normalized(web))
        #expect(await server.engine.groups.load().first?.members.count == 1)
        #expect(
            !FileManager.default.fileExists(atPath: group.folder.appending(path: "web").path(percentEncoded: false))
        )

        let worktree = group.folder.appending(path: "web", directoryHint: .isDirectory)
        let added = WorkspaceToolApplied.AddedProject(worktree: worktree, base: "main", setup: nil)
        let answer = await add([:], WorkspaceToolApplied(id: apply.id, outcome: .projectAdded(added)))
        #expect(!answer.isError && answer.apply == nil)
        #expect(
            answer.text
                == AddedProjectWords.added(
                    "web",
                    to: "endpoint",
                    at: worktree,
                    branch: group.branch,
                    base: "main",
                    isCaller: false
                )
                + "\n" + AddedProjectWords.setup(nil, project: "web")
        )

        let failing = try #require(await add(named, nil).apply)
        let failed = await add([:], WorkspaceToolApplied(id: failing.id, outcome: .addFailed("web is being added.")))
        #expect(
            failed.isError && failed.text == AddedProjectWords.notAdded("web", to: "endpoint", "web is being added.")
        )
        let going = try #require(await add(named, nil).apply)
        let gone = await add([:], WorkspaceToolApplied(id: going.id, outcome: .projectAdded(nil)))
        #expect(
            gone.isError
                && gone.text
                    == AddedProjectWords.notAdded("web", to: "endpoint", AddedProjectWords.wentAway("endpoint"))
        )

        var joined = group
        joined.members.append(WorkspaceGroup.Member(project: web, worktree: worktree, base: "main"))
        await server.engine.groups.apply(WorkspaceGroupsChange(put: [joined]))
        let again = await add(named, nil)
        #expect(again.isError && again.apply == nil)
        #expect(again.text == AddedProjectWords.alreadyIn("web", "endpoint", at: worktree))
        await server.finish()
    }

    @Test("For the window the engine decides a trial past the names it makes, holds it until reported, words it")
    func trialThroughTheWindow() async throws {
        let fixture = try await fixture()
        let engine = fixture.server.engine
        await engine.setSetupAnswerLimit(.milliseconds(100))
        let asked = await Self.trial(fixture)
        guard case .createTrial(let trial)? = asked.apply else {
            Issue.record("expected a trial to make, got \(asked.text)")
            return
        }
        #expect(!asked.isError && trial.name == "setup-trial-2" && trial.branchType == "test")
        #expect(trial.projects.isEmpty && trial.wait == .milliseconds(100))
        let stillRuns = WorkspaceSettingsWords.trialStillRuns(seconds: 0)
        let joined = await Self.trial(fixture)
        #expect(joined.apply == nil && joined.text == stillRuns, "\(joined.text)")
        let outlasted = await Self.trial(fixture, applied: WorkspaceToolApplied(id: trial.id, outcome: .stillRuns))
        #expect(!outlasted.isError && outlasted.text == stillRuns)

        let folder = fixture.folder.deletingLastPathComponent().appending(path: trial.name, directoryHint: .isDirectory)
        let kept = WorkspaceToolApplied.TrialMade(
            workspace: folder,
            delete: .kept("setup-trial-2 is open in Review's Delete dialog.")
        )
        let made = await Self.trial(fixture, applied: WorkspaceToolApplied(id: trial.id, outcome: .trialMade(kept)))
        #expect(!made.isError && made.change == nil)
        #expect(
            made.text
                == #"{"deleted":"Not deleted: setup-trial-2 is open in Review's Delete dialog.","setup":"no run recorded","#
                + #""workspace":"setup-trial-2"}"#
        )
        #expect(await engine.isolated { $0.tools.settings.runs.trials.count } == 1)
        let told = await Self.trial(fixture)
        #expect(told.text == made.text && told.apply == nil)
        #expect(await engine.isolated { $0.tools.settings.runs.trials.isEmpty })

        let next = try #require(await Self.trial(fixture).apply)
        let failed = await Self.trial(
            fixture,
            applied: WorkspaceToolApplied(id: next.id, outcome: .trialFailed("busy"))
        )
        #expect(failed.isError && failed.text == WorkspaceSettingsWords.trialNotMade("setup-trial-2", "busy"))
        #expect(await engine.isolated { $0.tools.settings.runs.trials.isEmpty })
        await fixture.server.finish()
    }

    @Test("A trial's Delete the window asks for of a workspace other than the trial deletes nothing")
    func trialDeleteOfAnotherWorkspace() async throws {
        let fixture = try await fixture()
        let repository = fixture.server.repository
        let trial = try #require(await Self.trial(fixture).apply)
        let layout = try await HostWorkspaceMaker(client: fixture.server.client).layout(
            for: repository,
            root: fixture.server.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let told = DeleteTold(
            name: "fix-it",
            toolName: "fix-it",
            mergedTip: nil,
            agentFilesBaseName: nil,
            preferences: ProjectPreferences(root: repository),
            branchChoice: .ifMerged
        )
        let request = WorkspaceDeleteRequest(
            project: repository,
            layout: layout,
            workspace: fixture.folder,
            caller: "main",
            told: told
        )
        let facts = WorkspaceChangeFacts(
            workspace: fixture.key,
            delete: .workspace(WorkspaceDeleteParams(request: request, id: UUID()))
        )
        let made = WorkspaceToolApplied.TrialMade(workspace: fixture.folder, delete: .asked(facts))
        let answer = await Self.trial(fixture, applied: WorkspaceToolApplied(id: trial.id, outcome: .trialMade(made)))
        #expect(answer.change == nil)
        let kept = #""deleted":"Not deleted: \#(RemovalSnapshot.changedMeanwhile)""#
        #expect(answer.text.contains(kept), "\(answer.text)")
        #expect(FileManager.default.fileExists(atPath: fixture.folder.path(percentEncoded: false)))
        await fixture.server.finish()
    }

    @Test("A trial the window shows no more being made is let go after an apply's lifetime: the next call starts one")
    func lostTrialLetGo() async throws {
        let fixture = try await fixture()
        let engine = fixture.server.engine
        await engine.setSetupAnswerLimit(.milliseconds(100))
        await engine.setApplyLifetime(.milliseconds(300))
        let first = try #require(await Self.trial(fixture).apply)
        let shown = await fixture.server.engine.answerClientTool(
            AgentToolParams(
                agentID: "main",
                tool: WorkspaceSettingsMCPTools.tryWorkspaceSetup,
                arguments: [:],
                context: .pane(
                    .settings(
                        Self.settings(fixture),
                        rows: WorkspaceRowsFacts(
                            rows: [],
                            creating: [
                                WorkspaceRowsFacts.Creating(name: "setup-trial-2", createdBy: .user, copiedFiles: nil)
                            ]
                        )
                    )
                )
            ),
            origin: "mac"
        )
        #expect(shown.apply == nil && shown.text == WorkspaceSettingsWords.trialStillRuns(seconds: 0))
        let held = await Self.trial(fixture)
        #expect(held.apply == nil && held.text == WorkspaceSettingsWords.trialStillRuns(seconds: 0))

        try await Task.sleep(for: .milliseconds(300))
        let next = try #require(await Self.trial(fixture).apply)
        #expect(next.id != first.id)
        let late = await Self.trial(fixture, applied: WorkspaceToolApplied(id: first.id, outcome: .trialFailed("busy")))
        #expect(late.isError && late.text == WorkspaceToolAction.callForgotten)
        await fixture.server.finish()
    }

    @Test("A trial whose window went ends: the next call starts another")
    func trialClientGone() async throws {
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
                tool: WorkspaceSettingsMCPTools.tryWorkspaceSetup,
                arguments: [:],
                context: .pane(.settings(Self.settings(fixture), rows: WorkspaceRowsFacts(rows: [], creating: [])))
            )
        )
        #expect(asked.apply != nil, "\(asked.text)")
        #expect(await fixture.server.engine.isolated { $0.tools.settings.runs.trials.count } == 1)
        await window.disconnect()
        #expect(await eventually { await fixture.server.engine.isolated { $0.tools.settings.runs.trials.isEmpty } })
        #expect(await Self.trial(fixture).apply != nil)
        await fixture.server.finish()
    }

    // MARK: - create_workspaces

    /// `create_workspaces` from this Mac's window for the main checkout's agent, which shows the workspace `draft`
    /// being made, and `rows` besides.
    private static func create(
        _ fixture: Fixture,
        _ tasks: [JSONValue],
        rows: [WorkspaceRowsFacts.Row] = [],
        applied: WorkspaceToolApplied? = nil,
        origin: String = "mac"
    ) async -> AgentToolAnswer {
        let rows = WorkspaceRowsFacts(
            rows: rows,
            creating: [WorkspaceRowsFacts.Creating(name: "draft", createdBy: .user, copiedFiles: nil)]
        )
        let creation = CreationToolFacts(canCreate: true, branchTypes: ["feature", "fix"], names: [])
        return await fixture.server.engine.answerClientTool(
            AgentToolParams(
                agentID: "main",
                tool: DrakkarMCPTools.createWorkspaces,
                arguments: ["tasks": .array(tasks)],
                context: applied.map { .applied($0, rows: rows) } ?? .pane(.creation(creation, rows: rows))
            ),
            origin: origin
        )
    }

    private static func task(_ name: String, type: String = "feature") -> JSONValue {
        ["task": .string("Do \(name)"), "name": .string(name), "type": .string(type)]
    }

    /// The window's row of the child at `folder`.
    private static func childRow(_ folder: URL, setup: WorkspaceToolFacts.Setup) -> WorkspaceRowsFacts.Row {
        WorkspaceRowsFacts.Row(
            path: PathKey.normalized(folder),
            note: "working",
            agent: nil,
            agentDetail: nil,
            setup: setup,
            setupError: nil,
            fullSetup: nil,
            merged: false
        )
    }

    @Test("For the window the engine checks the names past what it makes, makes nothing itself and words its report")
    func createsThroughTheWindow() async throws {
        let fixture = try await fixture()
        let engine = fixture.server.engine
        let tasks = [Self.task("fix-it", type: "fix"), Self.task("form"), Self.task("draft"), Self.task("Main")]
        let asked = await Self.create(fixture, tasks)
        guard case .createChildren(let create)? = asked.apply else {
            Issue.record("expected children to make, got \(asked.text)")
            return
        }
        #expect(!asked.isError && create.parent == PathKey.normalized(fixture.server.repository))
        #expect(create.children == [WorkspaceTaskArguments(task: "Do form", name: "form", type: "feature")])
        #expect(await engine.isolated { $0.creations.starts.reserved.isEmpty })
        #expect(await engine.isolated { $0.creations.starts.started.count } == 1)

        let folder = fixture.folder.deletingLastPathComponent().appending(path: "form", directoryHint: .isDirectory)
        let added = WorkspaceToolApplied.AddedChild(name: "form", branch: "feature/form", path: folder, waits: true)
        let answer = await Self.create(
            fixture,
            tasks,
            rows: [Self.childRow(folder, setup: .waitingForApproval)],
            applied: WorkspaceToolApplied(id: create.id, outcome: .children([.added(added)]))
        )
        #expect(!answer.isError && answer.apply == nil)
        let entries = try JSONDecoder().decode(
            JSONValue.self,
            from: Data(try #require(answer.text.split(separator: "\n").first).utf8)
        )
        #expect(
            entries.arrayValue?.map { $0["error"]?.stringValue ?? $0["status"]?.stringValue } == [
                ChildNameConflict.workspace(project: "shop").message(for: "fix-it"),
                "waiting_for_setup_approval",
                ChildNameConflict.workspace(project: "shop").message(for: "draft"),
                ChildNameConflict.mainCheckout.message(for: "main"),
            ]
        )
        #expect(answer.text.hasSuffix(WorkspaceCreationWords.reportsNote))

        let refused = await Self.create(fixture, [Self.task("main")])
        #expect(refused.isError && refused.apply == nil)
        #expect(await engine.isolated { $0.creations.starts.calls.values.count { $0.origin == "mac" } } == 1)
        await fixture.server.finish()
    }

    @Test("The same call again waits for the window's report, then tells each child's status by the window's rows")
    func repeatedCreation() async throws {
        let fixture = try await fixture()
        let tasks = [Self.task("form")]
        let asked = await Self.create(fixture, tasks)
        let apply = try #require(asked.apply, "\(asked.text)")
        let joined = Task { await Self.create(fixture, tasks) }
        try await Task.sleep(for: .milliseconds(50))

        let folder = fixture.folder.deletingLastPathComponent().appending(path: "form", directoryHint: .isDirectory)
        let added = WorkspaceToolApplied.AddedChild(name: "form", branch: "feature/form", path: folder, waits: false)
        let first = await Self.create(
            fixture,
            tasks,
            rows: [Self.childRow(folder, setup: .running)],
            applied: WorkspaceToolApplied(id: apply.id, outcome: .children([.added(added)]))
        )
        #expect(
            first.text.contains(#""status":"setting_up""#) && first.text.contains(WorkspaceCreationWords.inProgressNote)
        )
        let repeated = await joined.value
        #expect(repeated.text == first.text && repeated.apply == nil)

        let made = await Self.create(fixture, tasks, rows: [Self.childRow(folder, setup: .ok)])
        #expect(made.apply == nil && made.text.contains(#""status":"created""#), "\(made.text)")
        #expect(!made.text.contains(WorkspaceCreationWords.inProgressNote))
        let stopped = await Self.create(fixture, tasks, rows: [Self.childRow(folder, setup: .stopped)])
        #expect(stopped.text.contains(#""status":"setup_stopped""#))
        let removed = await Self.create(fixture, tasks)
        #expect(removed.apply == nil && removed.text.contains(#""status":"removed""#) && !removed.isError)
        await fixture.server.finish()
    }

    @Test("A child whose creation failed after the window reported it added is failed with why on the repeat")
    func childFailedAfterTheReport() async throws {
        let fixture = try await fixture()
        let tasks = [Self.task("form")]
        let apply = try #require(await Self.create(fixture, tasks).apply)
        let folder = fixture.folder.deletingLastPathComponent().appending(path: "form", directoryHint: .isDirectory)
        let added = WorkspaceToolApplied.AddedChild(name: "form", branch: "feature/form", path: folder, waits: false)
        _ = await Self.create(
            fixture,
            tasks,
            rows: [Self.childRow(folder, setup: .running)],
            applied: WorkspaceToolApplied(id: apply.id, outcome: .children([.added(added)]))
        )
        let told = await Self.create(
            fixture,
            tasks,
            applied: WorkspaceToolApplied(id: apply.id, outcome: .childFailed(path: folder, reason: "Git broke."))
        )
        #expect(!told.isError && told.text.isEmpty && told.apply == nil)
        let again = await Self.create(fixture, tasks)
        #expect(again.text == #"[{"error":"Git broke.","status":"failed","workspace":"form"}]"#, "\(again.text)")
        #expect(again.isError && again.apply == nil)
        await fixture.server.finish()
    }

    @Test("A window's call over for longer than the retry window is forgotten by the next call, not while it goes")
    func oldWindowCallForgotten() async throws {
        let fixture = try await fixture()
        let engine = fixture.server.engine
        let tasks = [Self.task("form")]
        let apply = try #require(await Self.create(fixture, tasks).apply)
        let folder = fixture.folder.deletingLastPathComponent().appending(path: "form", directoryHint: .isDirectory)
        let added = WorkspaceToolApplied.AddedChild(name: "form", branch: "feature/form", path: folder, waits: false)
        _ = await Self.create(
            fixture,
            tasks,
            rows: [Self.childRow(folder, setup: .ok)],
            applied: WorkspaceToolApplied(id: apply.id, outcome: .children([.added(added)]))
        )
        let call = try #require(await engine.isolated { $0.creations.starts.calls.values.first { $0.origin == "mac" } })
        call.answered(at: .now - EngineChildStarts.retryWindow - .seconds(1))

        _ = await Self.create(fixture, [Self.task("other")], rows: [Self.childRow(folder, setup: .running)])
        #expect(await engine.isolated { $0.creations.starts.calls.values.contains { $0 === call } })
        _ = await Self.create(fixture, [Self.task("third")], rows: [Self.childRow(folder, setup: .ok)])
        #expect(await !engine.isolated { $0.creations.starts.calls.values.contains { $0 === call } })
        await fixture.server.finish()
    }

    @Test("A call whose window went before it reported made nothing: a joined call says so, the next one starts again")
    func creationClientGone() async throws {
        let fixture = try await fixture()
        let window = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "window", name: "Window"),
                requiresExactBuild: true
            )
        )
        _ = try await window.connect(over: await fixture.server.engine.connectInMemory())
        let params = AgentToolParams(
            agentID: "main",
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [Self.task("form")]],
            context: .pane(
                .creation(
                    CreationToolFacts(canCreate: true, branchTypes: ["feature"], names: []),
                    rows: WorkspaceRowsFacts(rows: [], creating: [])
                )
            )
        )
        let engine = fixture.server.engine
        let asked = try await window.agentTool(params)
        let apply = try #require(asked.apply, "\(asked.text)")
        let origin = try #require(await engine.isolated { $0.tools.applies.pending[apply.id]?.origin })
        let joined = Task { await engine.answerClientTool(params, origin: origin) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await engine.isolated { $0.creations.starts.calls.values.contains { $0.origin == origin } })
        await window.disconnect()
        let answer = await joined.value
        #expect(answer.isError && answer.text.contains("The workspace was not created."), "\(answer.text)")
        #expect(await !engine.isolated { $0.creations.starts.calls.values.contains { $0.origin == origin } })
        #expect(await Self.create(fixture, [Self.task("form")]).apply != nil)
        await fixture.server.finish()
    }

    @Test(
        "The window's names stand for the tasks', and @main and main without such a branch start at the main checkout"
    )
    func windowNamesAndBases() async throws {
        let fixture = try await fixture()
        let engine = fixture.server.engine
        let tasks: [JSONValue] = [
            ["task": "Форма входа", "name": "Форма входа", "base": "@main"],
            ["task": "Do cart", "name": "cart", "base": "main", "type": "chore"],
            ["task": "Do list", "name": "list", "base": "feature/fix-it"],
        ]
        let asked = await engine.answerClientTool(
            AgentToolParams(
                agentID: "main",
                tool: DrakkarMCPTools.createWorkspaces,
                arguments: ["tasks": .array(tasks)],
                context: .pane(
                    .creation(
                        CreationToolFacts(
                            canCreate: true,
                            branchTypes: ["feature"],
                            names: ["forma-vkhoda", "cart", "list"]
                        ),
                        rows: WorkspaceRowsFacts(rows: [], creating: [], reservedBranches: ["feature/list"])
                    )
                )
            ),
            origin: "mac"
        )
        guard case .createChildren(let create)? = asked.apply else {
            Issue.record("expected children to make, got \(asked.text)")
            return
        }
        #expect(
            create.children == [
                WorkspaceTaskArguments(task: "Форма входа", name: "forma-vkhoda", type: "feature", base: .main),
                WorkspaceTaskArguments(task: "Do cart", name: "cart", type: "feature", base: .main),
            ]
        )
        let off = await engine.answerClientTool(
            AgentToolParams(
                agentID: "main",
                tool: DrakkarMCPTools.createWorkspaces,
                arguments: ["tasks": .array(tasks)],
                context: .pane(
                    .creation(
                        CreationToolFacts(canCreate: false, branchTypes: [], names: []),
                        rows: WorkspaceRowsFacts(rows: [], creating: [])
                    )
                )
            ),
            origin: "mac"
        )
        #expect(off.isError && off.text == WorkspaceCreationWords.creationOff)
        await fixture.server.finish()
    }

    @Test("An agent the window says cannot start gets no workspace, and the caller is told why")
    func unavailableAgent() async throws {
        let fixture = try await fixture()
        let facts = CreationToolFacts(
            canCreate: true,
            branchTypes: ["feature"],
            names: [],
            unavailable: CreationToolFacts.UnavailableAgent(agent: .claude, reason: .notSignedIn)
        )
        let answer = await fixture.server.engine.answerClientTool(
            AgentToolParams(
                agentID: "main",
                tool: DrakkarMCPTools.createWorkspaces,
                arguments: ["tasks": [Self.task("cart")]],
                context: .pane(.creation(facts, rows: WorkspaceRowsFacts(rows: [], creating: [])))
            ),
            origin: "mac"
        )
        #expect(answer.isError && answer.apply == nil)
        #expect(
            answer.text.hasPrefix("Claude Code is not signed in on this machine (`claude /login`), so no workspace")
        )
        await fixture.server.finish()
    }

    #if DEBUG
        @Test("A server refuses an agent it has not installed, and asks nothing of the caller's own")
        func agentNotOnServer() async {
            let host = InProcessHost(role: .server, agent: .fake)
            func refusal(_ agent: AgentKind?) async -> String? {
                let task = WorkspaceTaskArguments(task: "Do it", name: "cart", agent: agent)
                return await host.engine.isolated {
                    await $0.creations.agentRefusal(of: [task], askedBy: "main", on: $0)
                }
            }
            #expect(await refusal(.fake)?.hasPrefix("Fake Agent is not installed on this machine") == true)
            #expect(await refusal(.claude) == nil)
            #expect(await refusal(nil) == nil)
        }
    #endif
}

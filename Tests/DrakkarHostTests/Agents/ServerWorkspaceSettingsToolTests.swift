import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// The workspace settings tools of a server's agent: the engine reads the settings as the project's files and the Mac's
/// preferences make them, runs a setup or a trial the user allowed, and has the Mac save what the agent saves.
@Suite("Workspace settings tools of a server's agent")
struct ServerWorkspaceSettingsToolTests {
    private static let setup = #"{"setup":"echo ran >> setup-ran.txt","fullSetup":"echo full > full-ran.txt"}"#

    /// The commands of ``setup`` as the engine reads them now, for the user's approval.
    private static func commands(of server: ToolServer) async -> WorkspaceCommands? {
        let preferences = ProjectPreferences(root: server.repository)
        return await server.engine.maker.settings(of: server.repository, preferences: preferences).commandSource
            .approvable
    }

    /// Tells the engine the user approved the project's commands as they are.
    private static func approve(on server: ToolServer, branch: BranchChoice? = nil) async throws {
        var preferences = ProjectPreferences(root: server.repository)
        preferences.approvedCommands = [try #require(await commands(of: server))]
        try await server.tell(preferences: preferences, branch: branch)
    }

    /// Waits until the engine's list of the project has the workspace `name`, as an agent's next call finds it.
    ///
    /// create_workspaces answers once the worktree is added, and the list follows the disk a moment later: a call
    /// made at once, while a busy machine has not read the list again yet, would not find the workspace by name.
    private static func listed(_ name: String, on server: ToolServer) async -> Bool {
        await eventually { await server.call(DrakkarMCPTools.listWorkspaces).text.contains(#""\#(name)""#) }
    }

    @Test("The guide answers at once; the other tools wait until the Mac told the project's settings")
    func guideAndUntold() async throws {
        let server = try await ToolServer(setupFile: Self.setup, ignored: ["*.txt"])
        let guide = await server.call(WorkspaceSettingsMCPTools.workspaceSetupGuide)
        #expect(!guide.isError && guide.text.contains(WorkspaceSettingsMCPTools.tryWorkspaceSetup), "\(guide.text)")
        let wrong = await server.call(WorkspaceSettingsMCPTools.workspaceSetupGuide, #"{"project":"shop"}"#)
        #expect(wrong.isError && wrong.text.contains("takes none"))
        let untold = await server.call(WorkspaceSettingsMCPTools.workspaceSettings)
        #expect(untold.isError && untold.text == WorkspaceCreationWords.settingsNotTold)
        // An argument it does not take is refused first, as the Mac's window refuses it.
        let unknown = await server.call(WorkspaceSettingsMCPTools.workspaceSettings, #"{"x":1}"#)
        #expect(unknown.isError && unknown.text == "`x` is not an argument: workspace_settings takes only project.")
        _ = try await server.client.call(
            .agentSettings,
            MacAgentSettings(canCreateWorkspaces: true, branchTypes: ["feature"], projects: [])
        )
        let project = await server.call(WorkspaceSettingsMCPTools.runWorkspaceSetup, #"{"workspace":"x"}"#)
        #expect(project.isError && project.text == WorkspaceCreationWords.projectSettingsNotTold("shop"))
        // The instructions now send the agent to the guide.
        let listed = await server.engine.toolList(forAgent: "main", agent: .claude)
        let instructions = try #require(listed.instructions)
        #expect(instructions.contains(WorkspaceToolInstructions.guideLine))
        await server.finish()
    }

    @Test("workspace_settings tells the file's commands, whether they run, and each workspace's last runs")
    func readsSettings() async throws {
        let server = try await ToolServer(setupFile: Self.setup, ignored: ["*.txt"])
        try await server.tell()
        let before = await server.call(WorkspaceSettingsMCPTools.workspaceSettings)
        #expect(!before.isError, "\(before.text)")
        #expect(
            before.text.contains(
                #""stored_in":"Project: .drakkar/workspace/workspace.json, Committed (goes to git with the code)""#
            ),
            "\(before.text)"
        )
        #expect(before.text.contains(WorkspaceSettingsWords.Commands.notAllowedYet.text), "\(before.text)")
        try await Self.approve(on: server)
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        #expect(await eventually { await !server.engine.isolated { $0.creations.starts.started.isEmpty } })
        #expect(await Self.listed("fix-it", on: server))
        let after = await server.call(WorkspaceSettingsMCPTools.workspaceSettings)
        #expect(after.text.contains(WorkspaceSettingsWords.Commands.allowed.text), "\(after.text)")
        #expect(after.text.contains(#""workspace":"fix-it""#), "\(after.text)")
        #expect(after.text.contains(#""command":"echo ran >> setup-ran.txt""#), "\(after.text)")
        let named = await server.call(WorkspaceSettingsMCPTools.workspaceSettings, #"{"project":"web"}"#)
        #expect(named.isError && named.text.contains("leave it out"), "\(named.text)")
        await server.finish()
    }

    @Test("run_workspace_setup runs only an allowed setup, and the full setup only after the setup passed")
    func runsSetup() async throws {
        let server = try await ToolServer(setupFile: Self.setup, ignored: ["*.txt"])
        try await Self.approve(on: server)
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let folder = URL(filePath: started.workspace.folder)
        #expect(await Self.listed("fix-it", on: server))
        let again = await server.call(WorkspaceSettingsMCPTools.runWorkspaceSetup, #"{"workspace":"fix-it"}"#)
        #expect(!again.isError && again.text.contains(#""exit_status":0"#), "\(again.text)")
        let log = try String(contentsOf: folder.appending(path: "setup-ran.txt"), encoding: .utf8)
        #expect(log == "ran\nran\n")
        let full = await server.call(
            WorkspaceSettingsMCPTools.runWorkspaceSetup,
            #"{"workspace":"fix-it","full":true}"#
        )
        #expect(!full.isError && full.text.contains(#""full_setup":true"#), "\(full.text)")
        #expect(
            FileManager.default.fileExists(atPath: folder.appending(path: "full-ran.txt").path(percentEncoded: false))
        )
        // From its own workspace an agent runs only its own.
        let main = await server.call(WorkspaceSettingsMCPTools.runWorkspaceSetup)
        #expect(main.isError && main.text == WorkspaceSettingsWords.workspaceRequired)
        let own = await server.call(
            WorkspaceSettingsMCPTools.runWorkspaceSetup,
            #"{"workspace":"main"}"#,
            as: started.agentID
        )
        #expect(own.isError && own.text == WorkspaceSettingsWords.mainRunsNoSetup, "\(own.text)")
        // Commands the user has not allowed as they are do not run.
        try await server.tell()
        let refused = await server.call(WorkspaceSettingsMCPTools.runWorkspaceSetup, #"{"workspace":"fix-it"}"#)
        #expect(refused.isError && refused.text == WorkspaceSettingsWords.notRun(.notAllowedYet), "\(refused.text)")
        await server.finish()
    }

    @Test("A setup a client runs counts on the engine; one the engine runs is told to the clients")
    func setupsKnownBothWays() async throws {
        let server = try await ToolServer(setupFile: Self.setup, ignored: ["*.txt"])
        try await Self.approve(on: server)
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let folder = URL(filePath: started.workspace.folder, directoryHint: .isDirectory)
        let client = server.client
        let told = AsyncStream<Bool>.makeStream()
        let following = Task {
            for await delivery in client.follow([.agentStarts], afterLag: .fromSnapshots, retryDelay: .seconds(1)) {
                guard case .event(let event) = delivery else { continue }
                switch event.body {
                case .setupRunning: told.continuation.yield(true)
                case .setupEnded: told.continuation.yield(false)
                default: continue
                }
            }
        }
        #expect(await eventually { await !server.engine.subscribers(of: .agentStarts).isEmpty })
        let again = await server.call(WorkspaceSettingsMCPTools.runWorkspaceSetup, #"{"workspace":"fix-it"}"#)
        #expect(!again.isError, "\(again.text)")
        var running = told.stream.makeAsyncIterator()
        #expect(await running.next() == true)
        #expect(await running.next() == false)
        // The Mac's window runs the setup there: the engine's tools and Delete see it running.
        let request = ScriptRequest(
            script: .setup,
            workspace: folder,
            project: server.repository,
            preferences: ProjectPreferences(root: server.repository),
            variables: .marker(projects: nil)
        )
        await server.engine.clientScript(request, running: true)
        let busy = await server.call(WorkspaceSettingsMCPTools.runWorkspaceSetup, #"{"workspace":"fix-it"}"#)
        #expect(
            busy.isError && busy.text == WorkspaceSettingsWords.alreadyRunning("fix-it", full: false),
            "\(busy.text)"
        )
        let delete = await server.call(DrakkarMCPTools.deleteWorkspace, #"{"workspace":"fix-it"}"#)
        #expect(delete.isError, "\(delete.text)")
        await server.engine.clientScript(request, running: false)
        #expect(await server.engine.isolated { $0.tools.settings.runningSetups() }.isEmpty)
        following.cancel()
        await server.finish()
    }

    @Test("A client's Stop setup stops a setup the engine runs itself")
    func clientStopsTheEnginesSetup() async throws {
        let slow = #"{"setup":"sleep 60"}"#
        let server = try await ToolServer(setupFile: slow, ignored: ["*.txt"])
        try await Self.approve(on: server)
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        // The new workspace's setup runs on the engine, for its agent: a client's Stop ends it there.
        let running = { await server.engine.isolated { $0.tools.settings.runningSetups() } }
        let key = try #require(await eventuallyRead { await running().keys.first })
        _ = try await server.client.call(.agentSetupStop, AgentSetupStopParams(workspace: key))
        #expect(await eventually { await running().isEmpty })
        await server.finish()
    }

    @Test("try_workspace_setup makes a trial workspace, runs its setup and deletes it with its branch")
    func triesSetup() async throws {
        let server = try await ToolServer(setupFile: Self.setup, ignored: ["*.txt"])
        try await server.tell()
        let refused = await server.call(WorkspaceSettingsMCPTools.tryWorkspaceSetup)
        #expect(refused.isError && refused.text == WorkspaceSettingsWords.notTried("shop", .notAllowedYet))
        try await Self.approve(on: server, branch: .keep)
        let tried = await server.call(WorkspaceSettingsMCPTools.tryWorkspaceSetup)
        #expect(!tried.isError, "\(tried.text)")
        #expect(tried.text.contains(#""workspace":"setup-trial-1""#), "\(tried.text)")
        #expect(tried.text.contains(#""exit_status":0"#), "\(tried.text)")
        #expect(tried.text.contains(WorkspaceSettingsWords.trialTeardown.trimming(.whitespaces)), "\(tried.text)")
        #expect(tried.text.contains("Deleted setup-trial-1 with its branch"), "\(tried.text)")
        #expect(await server.engine.isolated { $0.tools.settings.runs.trials.isEmpty })
        await server.finish()
    }

    @Test("save_workspace_settings is made by the Mac that shows the agent, and refused with none")
    func savesOnTheMac() async throws {
        let server = try await ToolServer()
        try await server.tell()
        let save = #"{"setup":"npm ci"}"#
        let none = await server.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, save)
        #expect(none.isError && none.text.hasPrefix("Nothing was saved"), "\(none.text)")
        let bad = await server.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, #"{"setup":1}"#)
        #expect(bad.isError && !bad.text.hasPrefix("Nothing was saved"), "\(bad.text)")
        // A client of the Mac makes the save and answers.
        let client = server.client
        let asked = AsyncStream<AgentSettingsSave>.makeStream()
        let following = Task {
            for await delivery in client.follow([.agentStarts], afterLag: .fromSnapshots, retryDelay: .seconds(1)) {
                guard case .event(let event) = delivery, case .settingsSave(let save) = event.body else { continue }
                asked.continuation.yield(save)
                let answer = AgentToolAnswer(text: "Saved on this Mac.")
                _ = try? await client.call(.agentSettingsSaved, AgentSettingsSaved(id: save.id, answer: answer))
            }
        }
        #expect(await eventually { await !server.engine.subscribers(of: .agentStarts).isEmpty })
        let saved = await server.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, save)
        #expect(!saved.isError && saved.text == "Saved on this Mac.", "\(saved.text)")
        var told = asked.stream.makeAsyncIterator()
        let sent = await told.next()
        #expect(sent?.agentID == "main" && sent?.arguments["setup"] == "npm ci")
        following.cancel()
        await server.finish()
    }

    @Test("With two Macs, one is asked at a time: only one saves, the next is asked when one does not show the agent")
    func savesOnOneMac() async throws {
        let server = try await ToolServer()
        try await server.tell()
        let second = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "second", name: "Second"),
                requiresExactBuild: true
            )
        )
        _ = try await second.connect(over: await server.engine.connectInMemory())
        let made = AskedClients()
        let following = [Self.makeSaves(on: server.client, noting: made), Self.makeSaves(on: second, noting: made)]
        #expect(await eventually { await server.engine.subscribers(of: .agentStarts).count == 2 })
        let saved = await server.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, #"{"setup":"npm ci"}"#)
        let asked = made.asked.withLock { $0 }
        #expect(asked.count == 2 && Set(asked).count == 2, "\(asked)")
        #expect(!saved.isError && saved.text == "Saved on \(asked.last ?? "").", "\(saved.text)")
        for task in following { task.cancel() }
        await second.disconnect()
        await server.finish()
    }

    /// The clients asked to save, in order.
    private final class AskedClients: Sendable {
        let asked = Mutex<[String]>([])
    }

    /// Makes the saves the host names `client` for, as a Mac does, noting each in `made`: the first one asked of all
    /// shows no such pane and answers `nil`.
    private static func makeSaves(on client: HostClient, noting made: AskedClients) -> Task<Void, Never> {
        Task {
            let own = client.connectionID.uuidString
            for await delivery in client.follow([.agentStarts], afterLag: .fromSnapshots, retryDelay: .seconds(1)) {
                guard case .event(let event) = delivery, case .settingsSave(let save) = event.body, save.client == own
                else { continue }
                let first = made.asked.withLock { asked in
                    asked.append(own)
                    return asked.count == 1
                }
                let answer = first ? nil : AgentToolAnswer(text: "Saved on \(own).")
                _ = try? await client.call(.agentSettingsSaved, AgentSettingsSaved(id: save.id, answer: answer))
            }
        }
    }

    @Test("A save no client shows the agent of is refused")
    func saveNobodyShows() async throws {
        let server = try await ToolServer()
        try await server.tell()
        let client = server.client
        let following = Task {
            for await delivery in client.follow([.agentStarts], afterLag: .fromSnapshots, retryDelay: .seconds(1)) {
                guard case .event(let event) = delivery, case .settingsSave(let save) = event.body else { continue }
                _ = try? await client.call(.agentSettingsSaved, AgentSettingsSaved(id: save.id, answer: nil))
            }
        }
        #expect(await eventually { await !server.engine.subscribers(of: .agentStarts).isEmpty })
        let refused = await server.call(WorkspaceSettingsMCPTools.saveWorkspaceSettings, #"{"setup":"npm ci"}"#)
        #expect(refused.isError && refused.text.hasPrefix("Nothing was saved"), "\(refused.text)")
        #expect(await server.engine.isolated { $0.tools.settings.runs.saves.isEmpty })
        following.cancel()
        await server.finish()
    }
}

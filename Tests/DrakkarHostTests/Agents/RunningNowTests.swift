import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// What runs in each workspace as the engine's tools tell it: the runs its clients ask for from the moment their call
/// comes, its creations and Deletes, a project's run in its workspace of several repositories, and what a client's
/// window tells it runs.
@Suite("What runs in a workspace now, as the engine knows it")
struct RunningNowTests {
    @Test("A client's setup or teardown runs from the moment its call came until the run ended")
    func clientRunFromItsCall() async throws {
        let server = try await ToolServer()
        try await server.tell()
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let folder = URL(filePath: started.workspace.folder, directoryHint: .isDirectory)
        let key = PathKey.normalized(folder)
        #expect(
            await eventually {
                await server.call(WorkspaceSettingsMCPTools.workspaceSettings).text.contains(#""workspace":"fix-it""#)
            }
        )
        var preferences = ProjectPreferences(root: server.repository)
        preferences.setupCommand = "sleep 30"
        preferences.teardownCommand = "sleep 30"
        preferences.workspaceSetupAnswered = true
        for script in [WorkspaceScript.setup, .teardown] {
            let request = ScriptRequest(
                script: script,
                workspace: folder,
                project: server.repository,
                preferences: preferences,
                variables: .marker(projects: nil)
            )
            let run = WorkspaceCall.runScript(request: request)
            let method = RPCMethod<WorkspaceCall, StreamedAnswer>(run.method, changesState: run.changesState)
            _ = try await server.client.open(method, run)
            #expect(await server.engine.runningNow().at(key) == .command, "\(script)")
            let answer = await server.call(WorkspaceSettingsMCPTools.workspaceSettings)
            #expect(answer.text.contains(#""now":"a setup or teardown is running""#), "\(answer.text)")
            let stop = WorkspaceCall.stopScript(id: request.id)
            let _: Empty = try await server.client.call(
                RPCMethod<WorkspaceCall, Empty>(stop.method, changesState: stop.changesState),
                stop
            )
            #expect(await eventually { await server.engine.runningNow().at(key) == nil }, "\(script)")
        }
        await server.finish()
    }

    @Test("delete_workspace refuses a workspace a client's setup or full setup runs in, in the window's words")
    func deleteRefusedWhileAClientRuns() async throws {
        let server = try await ToolServer()
        try await server.tell()
        _ = await server.create(#"[{"task":"Fix it.","name":"fix-it"}]"#)
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let folder = URL(filePath: started.workspace.folder, directoryHint: .isDirectory)
        #expect(
            await eventually {
                await server.call(WorkspaceSettingsMCPTools.workspaceSettings).text.contains(#""workspace":"fix-it""#)
            }
        )
        for script in [WorkspaceScript.setup, .fullSetup] {
            let request = ScriptRequest(
                script: script,
                workspace: folder,
                project: server.repository,
                preferences: ProjectPreferences(root: server.repository),
                variables: .marker(projects: nil)
            )
            let run = WorkspaceCall.runScript(request: request)
            let frame = try RPCCoding.encode(RPCRequest(id: RequestID(rawValue: 7), method: run.method, params: run))
            await server.engine.isolated { $0.tools.settings.noteScriptRun(run.method, frame) }
            // Its own agent, still at work, asks: another agent at work there would refuse first.
            let delete = await server.call(DrakkarMCPTools.deleteWorkspace, as: started.agentID)
            #expect(delete.isError)
            let refusal = WorkspaceHold.setupRunning.sentence(of: "fix-it")
            #expect(delete.text == "Not deleted: \(refusal)", "\(delete.text)")
            await server.engine.clientScript(request, running: false)
        }
        #expect(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        await server.finish()
    }

    @Test("The setup a client's creation runs on the host counts as running until it ended")
    func clientCreationUntilItsSetupEnded() async throws {
        let server = try await ToolServer()
        let maker = HostWorkspaceMaker(client: server.client)
        let layout = try await maker.layout(
            for: server.repository,
            root: server.root.appending(path: "workspaces", directoryHint: .isDirectory),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        var preferences = ProjectPreferences(root: server.repository)
        preferences.setupCommand = "sleep 30"
        let engine = server.engine
        let started = Mutex(false)
        let creating = Task {
            try await maker.createAndSetUp(
                WorkspaceOptions(base: "main"),
                in: server.repository,
                layout: layout,
                preferences: preferences
            ) { event in
                if case .setupStarted = event { started.withLock { $0 = true } }
            }
        }
        let key = try #require(
            await eventuallyRead { () -> String? in
                guard started.withLock({ $0 }) else { return nil }
                return await engine.isolated { $0.tools.settings.runningSetups() }.keys.first
            }
        )
        #expect(await engine.runningNow().at(key) == .command)
        #expect(await engine.isolated { $0.tools.settings.runningSetups() }[key]?.command == "sleep 30")
        creating.cancel()
        let made = try await creating.value
        #expect(PathKey.normalized(made.prepared.workspace.path) == key)
        #expect(await engine.runningNow().at(key) == nil)
        #expect(await engine.isolated { $0.tools.settings.runningSetups() }.isEmpty)
        await server.finish()
    }

    @Test("A client's run counts as the frame of its call comes, before any task of the call runs")
    func clientRunAsItsFrameComes() async throws {
        let server = try await ToolServer()
        let workspace = server.root.appending(path: "workspaces/fix", directoryHint: .isDirectory)
        let request = ScriptRequest(
            script: .teardown,
            workspace: workspace,
            project: server.repository,
            preferences: ProjectPreferences(root: server.repository),
            variables: .marker(projects: nil)
        )
        let run = WorkspaceCall.runScript(request: request)
        let frame = try RPCCoding.encode(RPCRequest(id: RequestID(rawValue: 7), method: run.method, params: run))
        await server.engine.isolated { $0.tools.settings.noteScriptRun(WorkspaceCall.runsLoad.method, frame) }
        #expect(await server.engine.runningNow().at(PathKey.normalized(workspace)) == nil)
        await server.engine.isolated { $0.tools.settings.noteScriptRun(run.method, frame) }
        #expect(await server.engine.runningNow().at(PathKey.normalized(workspace)) == .command)
        #expect(await server.engine.isolated { $0.tools.settings.runningSetups() }.isEmpty)
        await server.finish()
    }

    @Test("A client's call the engine refuses before it runs counts no run")
    func refusedCallCountsNoRun() async throws {
        let server = try await ToolServer()
        let workspace = server.root.appending(path: "workspaces/fix", directoryHint: .isDirectory)
        let request = ScriptRequest(
            script: .setup,
            workspace: workspace,
            project: server.repository,
            preferences: ProjectPreferences(root: server.repository),
            variables: .marker(projects: nil)
        )
        let connection = FrameConnection(
            transport: await server.engine.connectInMemory(),
            role: .client,
            configuration: HostClient.Configuration().connection
        )
        await connection.start()
        var replies = connection.rpcMessages.makeAsyncIterator()
        let hello = InitializeParams(
            protocolVersion: ProtocolVersion.current,
            build: "test-build",
            client: ClientInfo(kind: .mac, id: "raw", name: "Raw"),
            capabilities: Capability.current
        )
        try connection.sendRPC(
            try RPCCoding.encode(RPCRequest(id: RequestID(rawValue: 1), method: "host.initialize", params: hello))
        )
        _ = await replies.next()
        let run = WorkspaceCall.runScript(request: request)
        let key = UUID()
        let frame = try RPCCoding.encode(
            RPCRequest(id: RequestID(rawValue: 2), method: run.method, params: run, requestKey: key)
        )
        let unreadableKey = try #require(String(bytes: frame, encoding: .utf8))
            .replacingOccurrences(of: key.uuidString, with: "not-a-key")
        try connection.sendRPC(Array(unreadableKey.utf8))
        let answer = try #require(await replies.next())
        #expect(try RPCCoding.decode(RPCFailure.self, from: answer).id == RequestID(rawValue: 2))
        #expect(await server.engine.runningNow().at(PathKey.normalized(workspace)) == nil)
        await connection.close()
        await server.finish()
    }

    @Test("A repeat of a client's call the engine answers from its first run counts no run, however many ended since")
    func repeatAnsweredFromItsRunCountsNoRun() async throws {
        let server = try await ToolServer()
        let workspace = server.root.appending(path: "workspaces/fix", directoryHint: .isDirectory)
        let key = PathKey.normalized(workspace)
        let request = ScriptRequest(
            script: .teardown,
            workspace: workspace,
            project: server.repository,
            preferences: ProjectPreferences(root: server.repository),
            variables: .marker(projects: nil)
        )
        let run = WorkspaceCall.runScript(request: request)
        let method = RPCMethod<WorkspaceCall, StreamedAnswer>(run.method, changesState: run.changesState)
        let requestKey = UUID()
        _ = try await server.client.open(method, run, requestKey: requestKey)
        #expect(await eventually { await server.engine.runningNow().at(key) == nil })
        let elsewhere = server.root.appending(path: "workspaces/other", directoryHint: .isDirectory)
        for _ in 0..<100 {
            let other = ScriptRequest(
                script: .setup,
                workspace: elsewhere,
                project: server.repository,
                preferences: ProjectPreferences(root: server.repository),
                variables: .marker(projects: nil)
            )
            await server.engine.clientScript(other, running: false)
        }
        _ = try await server.client.open(method, run, requestKey: requestKey)
        #expect(await server.engine.runningNow().at(key) == nil)
        await server.finish()
    }

    @Test("A project's run in a workspace of several repositories runs in its folder too; a repeat after its end, not")
    func memberRunInItsFolder() async throws {
        let server = try await ToolServer()
        let folder = server.root.appending(path: "workspaces/ws-1", directoryHint: .isDirectory)
        let worktree = folder.appending(path: "shop", directoryHint: .isDirectory)
        let group = WorkspaceGroup(
            name: "ws-1",
            branch: "ws-1",
            root: server.repository,
            folder: folder,
            members: [WorkspaceGroup.Member(project: server.repository, worktree: worktree, base: "main")]
        )
        await server.engine.groups.apply(WorkspaceGroupsChange(put: [group]))
        let request = ScriptRequest(
            script: .fullSetup,
            workspace: worktree,
            project: server.repository,
            preferences: ProjectPreferences(root: server.repository),
            variables: .marker(projects: ["shop"])
        )
        await server.engine.clientScriptCame(request)
        #expect(await server.engine.runningNow().at(PathKey.normalized(folder)) == .fullSetup)
        await server.engine.clientScript(request, running: false)
        #expect(await server.engine.runningNow().at(PathKey.normalized(folder)) == nil)
        await server.engine.clientScriptCame(request)
        #expect(await server.engine.runningNow().at(PathKey.normalized(worktree)) == nil)
        await server.finish()
    }

    @Test("A workspace a creation still makes, or a Delete removes with what is inside it, runs a command")
    func creationsAndRemovals() async throws {
        let server = try await ToolServer()
        let made = server.root.appending(path: "workspaces/made", directoryHint: .isDirectory)
        server.engine.editScopes.creating(made)
        #expect(await server.engine.runningNow().at(PathKey.normalized(made)) == .command)
        server.engine.editScopes.created(made)
        #expect(await server.engine.runningNow().at(PathKey.normalized(made)) == nil)
        let removed = server.root.appending(path: "workspaces/ws-2", directoryHint: .isDirectory)
        let removedKey = PathKey.normalized(removed)
        #expect(await server.engine.isolated { $0.removals.claimRemoval(of: removedKey) })
        #expect(await server.engine.runningNow().at(PathKey.normalized(removed)) == .command)
        let inside = removed.appending(path: "api", directoryHint: .isDirectory)
        #expect(await server.engine.runningNow().at(PathKey.normalized(inside)) == .command)
        await server.finish()
    }

    @Test("What a client's window tells it runs counts until the window tells otherwise or leaves")
    func toldByTheWindow() async throws {
        let server = try await ToolServer()
        let key = PathKey.normalized(server.root.appending(path: "workspaces/fix", directoryHint: .isDirectory))
        let deletes = HostWorkspaceDeletes(client: server.client)
        try await deletes.tell(dialogs: [:], running: [key: .fullSetup])
        #expect(await server.engine.runningNow().at(key) == .fullSetup)
        try await deletes.tell(dialogs: [:])
        #expect(await server.engine.runningNow().at(key) == nil)
        try await deletes.tell(dialogs: [:], running: [key: .command])
        #expect(await server.engine.runningNow().at(key) == .command)
        await server.client.disconnect()
        #expect(await eventually { await server.engine.runningNow().at(key) == nil })
        await server.finish()
    }
}

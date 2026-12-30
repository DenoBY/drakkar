import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension WorkspaceCreations {
    /// Runs the child's setup as the Mac allowed it, then starts its agent; a setup the user has not approved waits
    /// for the answer, one the user skipped does not run unless a question about it is open, which it joins.
    func setUp(_ start: ChildStart, on engine: isolated some CreationsEngine) async {
        if start.group != nil { return await setUpGroup(start, on: engine) }
        let key = PathKey.normalized(start.workspace.path)
        let told = engine.macSettings
        let preferences = told?.preferences(of: start.project) ?? ProjectPreferences(root: start.project)
        let settings = await engine.maker.settings(of: start.project, preferences: preferences)
        // Re-check after await: Mac settings told meanwhile may answer the question; a wait would miss them.
        guard engine.macSettings == told else { return await setUp(start, on: engine) }
        let setup = settings.start(.setup)
        if let setup, await waitsOrStartsWithout(setup, of: start, preferences, on: engine) { return }
        let request = ScriptRequest(
            script: .setup,
            workspace: start.workspace.path,
            project: start.project,
            preferences: preferences,
            variables: .marker(projects: nil)
        )
        // Running from now on for the settings tools: no second setup starts there meanwhile.
        engine.markRunning(key, RunningSetup(isFull: false, command: setup?.text ?? ""))
        if setup != nil { note(WorkspaceSetup(.running, agent: .comes, actions: [.stop]), of: start, on: engine) }
        let ran = await engine.runStoppable(as: [key]) { [maker = engine.maker] in
            await maker.run(request, started: { _ in })
        }
        engine.markRunning(key, nil)
        // Re-check after await: the workspace may have been deleted while its setup ran.
        guard Self.isThere(start) else { return forgetSetup(at: key, on: engine) }
        guard let ran else {
            note(WorkspaceSetup(.preparing, agent: .comes), of: start, on: engine)
            await startAgent(start, on: engine)
            return
        }
        await engine.runLog.change(.record(ran.run, as: .setup, workspace: key))
        switch ran.outcome {
        case .needsApproval(_, let commands, let origin):
            // The commands or their approval changed since they were read.
            guard engine.macSettings == told else { return await setUp(start, on: engine) }
            wait(start, commands: commands, origin: origin, preferences, on: engine)
        case let outcome where outcome.succeeded:
            note(WorkspaceSetup(.succeeded, agent: .comes), of: start, on: engine)
            await startAgent(start, on: engine)
        default:
            note(WorkspaceSetup(endedWith: ran.run.result, holdsAgent: true), of: start, on: engine)
            // Its agent does not start: the failed setup is the child's report to its creator.
            let output = WorkspaceToolFacts.lastLines(of: ran.run.failureText)
            engine.queueWork(
                ToldWork(
                    change: .setup(workspace: start.workspace.path.path(percentEncoded: false), .failed(output: output))
                ) {}
            )
        }
    }

    private func waitsOrStartsWithout(
        _ setup: WorkspaceCommandStart,
        of start: ChildStart,
        _ preferences: ProjectPreferences,
        on engine: isolated some CreationsEngine
    ) async -> Bool {
        let gate = setupGate(of: setup, for: start.project, preferences: preferences)
        guard let commands = setup.approvable, gate != .runs else { return false }
        guard gate == .skips else {
            wait(start, commands: commands, origin: setup.origin, preferences, on: engine)
            return true
        }
        let skipped = WorkspaceCommandRun(
            .needsApproval(command: setup.text, commands: commands, origin: setup.origin),
            command: setup.text,
            started: Date(),
            duration: .zero
        )
        let key = PathKey.normalized(start.workspace.path)
        await engine.runLog.change(.record(skipped, as: .setup, workspace: key))
        note(WorkspaceSetup(.skipped, agent: .comes), of: start, on: engine)
        await startAgent(start, on: engine)
        return true
    }

    /// Keeps the child waiting for "Run this setup?" and tells the clients.
    private func wait(
        _ start: ChildStart,
        commands: WorkspaceCommands,
        origin: SetupOrigin,
        _ preferences: ProjectPreferences,
        on engine: isolated some CreationsEngine
    ) {
        let key = PathKey.normalized(start.workspace.path)
        let wait = HostSetupWait(
            workspace: start.workspace.path.path(percentEncoded: false),
            project: start.project.path(percentEncoded: false),
            commands: commands,
            origin: origin,
            request: Self.request(adding: commands, origin, preferences)
        )
        starts.waiting[key] = WaitingChild(wait: wait, start: start)
        note(WorkspaceSetup(.waitsForApproval, agent: .comes), of: start, on: engine)
        engine.publish(.setupWaiting(wait), key: wait.workspace)
    }

    /// The agent's request whose Allow the commands of a waiting setup need; `nil` for commands that need only their
    /// approval.
    static func request(adding commands: WorkspaceCommands, _ origin: SetupOrigin, _ preferences: ProjectPreferences)
        -> UUID?
    {
        guard case .agent = origin, let request = preferences.commandsRequest,
            request.change.edits.contains(where: { $0.value.applied(to: nil) == commands.text(of: $0.key) })
        else { return nil }
        return request.id
    }

    /// Keeps the Mac's settings a client told in place of the last ones (`agent.settings`), and goes on with the
    /// children whose setup the user answered since.
    func keepMacSettings(_ settings: MacAgentSettings, on engine: isolated some CreationsEngine) {
        guard engine.keepSettings(settings) else { return }
        settleWaitingSetups(on: engine)
    }

    /// Goes on with the children whose setup waits, after the Mac told its settings again: each whose commands the
    /// user approved or skipped since, or whose agent's request was answered or replaced, runs its setup or goes
    /// without, and its agent starts.
    private func settleWaitingSetups(on engine: isolated some CreationsEngine) {
        guard let settings = engine.macSettings else { return }
        for (key, child) in starts.waiting {
            // The project whose commands wait: a project of the folder for a workspace of several repositories.
            let project = URL(filePath: child.wait.project, directoryHint: .isDirectory)
            let preferences = settings.preferences(of: project) ?? ProjectPreferences(root: project)
            let commands = child.wait.commands
            // A setup the user typed meanwhile is the project's: the one an agent asked to add no longer holds.
            let isAnswered =
                child.wait.request.map { $0 != preferences.commandsRequest?.id || preferences.setupCommand != nil }
                ?? preferences.approvedCommands.contains(commands)
            guard isAnswered || preferences.skippedCommands.contains(commands) else { continue }
            // Out of the wait at once: settings told again while its setup runs start nothing more.
            starts.waiting[key] = nil
            engine.publish(.setupSettled, key: child.wait.workspace)
            // A workspace of several repositories goes on once none of its projects waits.
            let folder = child.start.workspace.path
            if child.start.group != nil,
                starts.waiting.values.contains(where: { $0.start.workspace.path == folder })
            {
                continue
            }
            engine.background.run { await engine.isolated { await $0.creations.setUp(child.start, on: $0) } }
        }
    }

    /// True while the child's workspace is on disk: a Delete moves it away at once, while the project's list may not
    /// have the workspace yet.
    static func isThere(_ start: ChildStart) -> Bool {
        FileManager.default.fileExists(atPath: start.workspace.path.path(percentEncoded: false))
    }

    /// Forgets the child at `folder` whose setup waits, and the agent the engine started there no client showed yet, as
    /// when its workspace went.
    func forgetWaitingSetup(at folder: URL, on engine: isolated some CreationsEngine) {
        let key = PathKey.normalized(folder)
        let started = starts.started.values.filter {
            PathKey.normalized($0.workspace.folder) == key
        }
        for agent in started { forgetStartedAgent(agent.agentID, on: engine) }
        forgetSetup(at: key, on: engine)
        // The projects of a workspace of several repositories wait by their worktrees.
        let gone = starts.waiting.filter { waiting, child in
            waiting == key || PathKey.normalized(child.start.workspace.path) == key
        }
        for (waiting, child) in gone {
            starts.waiting[waiting] = nil
            engine.publish(.setupSettled, key: child.wait.workspace)
        }
    }
}

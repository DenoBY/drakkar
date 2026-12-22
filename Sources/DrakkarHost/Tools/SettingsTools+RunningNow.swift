import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What runs in the workspaces of the machine at one moment, as the engine's tools tell it.
struct RunningNow: Sendable {
    /// By the normalized path of a workspace, or of a project's worktree in a workspace of several repositories.
    var byPath: [String: WorkspaceRunning] = [:]
    /// The normalized paths of the workspaces being removed: what is inside one goes with it.
    var removing: Set<String> = []
    /// The normalized paths of the workspaces creations still make.
    var creating: Set<String> = []

    /// What runs in the workspace or worktree at the normalized path `key`, `nil` for nothing.
    func at(_ key: String) -> WorkspaceRunning? {
        if let running = byPath[key] { return running }
        if creating.contains(key) || removing.contains(where: { PathKey.isWithin(key, $0) }) { return .command }
        return nil
    }

    /// What runs in the workspace at the normalized path `key` that keeps a Delete from it, `nil` for nothing.
    func keepingDelete(of key: String) -> WorkspaceHold? {
        if creating.contains(key) { return .beingCreated }
        if removing.contains(where: { PathKey.isWithin(key, $0) }) { return .beingDeleted }
        return byPath[key] == nil ? nil : .setupRunning
    }

    /// Notes `running` at `key`; a full setup noted there stays.
    mutating func note(_ running: WorkspaceRunning, at key: String) {
        if byPath[key] != .fullSetup { byPath[key] = running }
    }
}

// What runs in each workspace now, from the calls the engine gets: its own setups, those its clients run
// (`workspace.script.run`, counted as the call comes, and the setup of `workspace.create`, counted before the creation
// ends), the creations it makes, the Deletes it runs, and what each client's window told it runs before the host hears
// of it and until the window saw it end (`workspace.dialogs`).
extension SettingsTools {
    /// What runs in the workspaces of the machine now.
    func runningNow(on engine: isolated some SettingsToolsEngine) async -> RunningNow {
        let groups = await engine.groups.load()
        var now = RunningNow(removing: engine.foldersBeingRemoved, creating: engine.editScopes.creatingKeys())
        for (key, run) in runs.byClients { now.note(run.script == .fullSetup ? .fullSetup : .command, at: key) }
        for (key, run) in runs.running { now.note(run.isFull ? .fullSetup : .command, at: key) }
        for told in runs.toldRunning.values {
            for (key, running) in told { now.note(running, at: key) }
        }
        // A workspace of several repositories runs its setups in its projects' worktrees, one after another.
        for group in groups {
            for member in group.members {
                guard let running = now.byPath[PathKey.normalized(member.worktree)] else { continue }
                now.note(running, at: PathKey.normalized(group.folder))
            }
        }
        return now
    }

    func tellRunning(_ running: [String: WorkspaceRunning]?, by origin: String) {
        runs.toldRunning[origin] = running
    }

    /// Counts the setup, full setup or teardown a client asks to run with `workspace.script.run` as running as its
    /// call comes, before the call's task starts: a tool call the client sends after it is answered with it running.
    ///
    /// The engine calls it only for a call it runs: one it refuses never ran.
    func noteScriptRun(_ method: String, _ message: [UInt8]) {
        guard method == Self.scriptRunMethod,
            let call = try? RPCCoding.decode(RPCRequest<WorkspaceCall>.self, from: message).params,
            case .runScript(let request) = call
        else { return }
        clientScriptCame(request)
    }

    private static let scriptRunMethod = WorkspaceCall.runScript(
        request: ScriptRequest(
            script: .setup,
            workspace: URL(filePath: "/"),
            project: URL(filePath: "/"),
            preferences: ProjectPreferences(root: URL(filePath: "/")),
            variables: .marker(projects: nil)
        )
    ).method
}

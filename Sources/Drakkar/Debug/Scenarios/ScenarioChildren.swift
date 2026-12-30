#if DEBUG
import DrakkarCore
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization

/// Programs a scenario starts itself, outside the app's panes: another launch of the app, a lock keeper.
///
/// They must not outlive the run, however it ends. Each is on the list before it runs (``start(_:environment:root:files:)``
/// starts it stopped). A run that ends on its own ends them first
/// (``ScenarioRun/quit(_:)``); one that crashed or was killed leaves them in `<root>/children`, one
/// `pid<TAB>program` a line, where `Scripts/scenarios.sh` and the next run's ``ScenarioRoot/prepare(_:)``
/// find and end them. A pid is ended only while it still runs the program written next to it: a pid
/// the system gave to another program since is left alone.
nonisolated final class ScenarioChildren: Sendable {
    /// The children of this process's run.
    static let shared = ScenarioChildren()
    /// The file in the root that lists them.
    static let fileName = "children"

    private struct Child: Sendable {
        let pid: pid_t
        let program: String
    }

    private let state = Mutex<(file: URL?, children: [Child])>((nil, []))

    /// Starts `arguments` (the program first) as a child of the run, listed in `root` before it runs
    /// a single instruction: it starts stopped and goes on once it is on the list.
    ///
    /// - Parameters:
    ///   - arguments: The program's path, then its arguments.
    ///   - environment: Its whole environment.
    ///   - root: The scenario's root, where the list is.
    ///   - files: What its descriptors are: only those these actions set up go along.
    /// - Returns: Its pid.
    /// - Throws: ``ScenarioCheckFailure`` when it cannot start.
    func start(
        _ arguments: [String],
        environment: [String: String] = [:],
        root: URL,
        files: (inout posix_spawn_file_actions_t?) -> Void
    ) throws(ScenarioCheckFailure) -> pid_t {
        guard let program = arguments.first else {
            throw ScenarioCheckFailure(expected: "a program to start", actual: "none")
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        files(&actions)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_START_SUSPENDED))
        let variables = environment.map { "\($0.key)=\($0.value)" }
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = variables.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, program, &actions, &attributes, &argv, &envp)
        guard result == 0 else {
            throw ScenarioCheckFailure(expected: "\(program) started", actual: String(cString: strerror(result)))
        }
        add(pid, program: program, root: root)
        kill(pid, SIGCONT)
        return pid
    }

    /// Reaps child `pid` once it has ended and takes it off the list; its wait status, `nil` while it runs.
    ///
    /// A child is reaped once: the caller keeps the status.
    func reap(_ pid: pid_t) -> Int32? {
        var status: Int32 = 0
        guard waitpid(pid, &status, WNOHANG) == pid else { return nil }
        remove(pid)
        return status
    }

    /// Lists `pid`, which runs `program` but is no child of the run: a process a child left behind on
    /// purpose, such as one that must not descend from the app.
    func adopt(_ pid: pid_t, program: String, root: URL) {
        add(pid, program: program, root: root)
    }

    /// Records `pid`, which runs `program`, in the list in `root`.
    private func add(_ pid: pid_t, program: String, root: URL) {
        state.withLock { state in
            state.file = root.appending(path: Self.fileName, directoryHint: .notDirectory)
            state.children.append(Child(pid: pid, program: program))
            Self.write(state.children, to: state.file)
        }
    }

    /// Takes `pid` off the list once it has ended.
    private func remove(_ pid: pid_t) {
        state.withLock { state in
            state.children.removeAll { $0.pid == pid }
            Self.write(state.children, to: state.file)
        }
    }

    /// Ends every child still listed at once, the newest first; any thread may call it.
    func endAll() {
        let children = state.withLock { $0.children }
        for child in children.reversed() where Self.runs(child) { kill(child.pid, SIGKILL) }
    }

    /// Ends the children a run under `root` listed and left behind.
    static func endLeftBehind(in root: URL) {
        let file = root.appending(path: fileName, directoryHint: .notDirectory)
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let children = text.split(separator: "\n").compactMap { line -> Child? in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let pid = pid_t(parts[0]), pid > 1 else { return nil }
            return Child(pid: pid, program: String(parts[1]))
        }
        for child in children.reversed() where runs(child) { kill(child.pid, SIGKILL) }
        endBackgroundPrograms(under: root)
    }

    /// Ends the background programs (`schedule:run`) on the data folder of the run under `root`, and all they started.
    ///
    /// The app starts one apart from itself, so that its runs outlive a quit; a scenario's must end with the scenario,
    /// or it would go on over an emptied root and start its runs' agents again.
    static func endBackgroundPrograms(under root: URL) {
        let table = DarwinProcessTable()
        let folder = LaunchEnvironment.scenarioFolder(root: root).url.path(percentEncoded: false)
        let command = [BackgroundCommands.program] + AutomationCommand.scheduleRun.arguments
        let parents = table.snapshot().parents
        let programs = parents.keys.filter { pid in
            table.arguments(of: pid) == command
                && table.environmentValue(DrakkarEnvironment.supportFolder, of: pid) == .value(folder)
        }
        for program in programs {
            let descendants = Self.descendants(of: program, parents: parents)
            kill(program, SIGKILL)
            for pid in descendants { kill(pid, SIGKILL) }
        }
    }

    static func endPrograms(workingIn root: URL) {
        let folder = PathKey.real(standardizing: root)
        for process in DarwinProcessTable().snapshot().processes
        where process.directory != folder && PathKey.isWithin(process.directory, folder) && process.pid != getpid() {
            kill(process.pid, SIGKILL)
        }
    }

    private static func descendants(of pid: pid_t, parents: [pid_t: pid_t]) -> [pid_t] {
        let children = parents.filter { $0.value == pid }.map(\.key)
        return children + children.flatMap { descendants(of: $0, parents: parents) }
    }

    private static func runs(_ child: Child) -> Bool {
        DarwinProcessTable().arguments(of: child.pid)?.first == child.program
    }

    private static func write(_ children: [Child], to file: URL?) {
        guard let file else { return }
        let text = children.map { "\($0.pid)\t\($0.program)\n" }.joined()
        try? Data(text.utf8).write(to: file, options: .atomic)
    }
}
#endif

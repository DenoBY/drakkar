import DrakkarServices
import Foundation
import Synchronization

/// Programs a scenario starts itself, outside the app's panes: another launch of the app, a lock keeper.
///
/// They must not outlive the run, however it ends. A run that ends on its own ends them first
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

    /// Records `pid`, which runs `program`, in the list in `root`.
    func add(_ pid: pid_t, program: String, root: URL) {
        state.withLock { state in
            state.file = root.appending(path: Self.fileName, directoryHint: .notDirectory)
            state.children.append(Child(pid: pid, program: program))
            Self.write(state.children, to: state.file)
        }
    }

    /// Takes `pid` off the list once it has ended.
    func remove(_ pid: pid_t) {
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
    }

    private static func runs(_ child: Child) -> Bool {
        SystemProcessCommandLines().arguments(of: child.pid)?.first == child.program
    }

    private static func write(_ children: [Child], to file: URL?) {
        guard let file else { return }
        let text = children.map { "\($0.pid)\t\($0.program)\n" }.joined()
        try? Data(text.utf8).write(to: file, options: .atomic)
    }
}

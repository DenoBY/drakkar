#if DEBUG
import DrakkarCore
import DrakkarModel
import Foundation
import Synchronization

/// The folder a scenario owns: everything the run writes stays in it.
///
/// `support/` is the data folder, `home/` the home folder and `~/.claude`, `bin/` the stand-in `claude`, `repos/` the
/// repositories the scenario makes, `shots/` the screenshot requests and pictures, `report.json` the report.
nonisolated struct ScenarioRoot: Sendable {
    /// The file that marks a folder a harness may empty.
    static let marker = ".drakkar-harness"
    /// The longest path a Unix socket takes; the data folder's `instance.sock` must fit.
    private static let socketPathLimit = 103

    let url: URL

    /// The folder of the stand-in `claude` that the launch's `PATH` finds first.
    var programs: URL { LaunchEnvironment.scenarioPrograms(root: url) }
    /// The scenario's home folder, ``LaunchEnvironment/scenario(root:fakeClaude:)`` sets it.
    var home: URL { url.appending(path: "home", directoryHint: .isDirectory) }
    var repos: URL { url.appending(path: "repos", directoryHint: .isDirectory) }
    var gitConfig: URL { url.appending(path: "gitconfig", directoryHint: .notDirectory) }
    var shots: URL { url.appending(path: "shots", directoryHint: .isDirectory) }
    var report: URL { url.appending(path: "report.json", directoryHint: .notDirectory) }

    /// The `.zshenv` of the scenario's home, which zsh reads through `ZDOTDIR`.
    ///
    /// libghostty starts a pane's shell through `login(1)`, which sets `HOME` from the user database
    /// whatever the app's environment says; this puts the scenario's home back before anything else runs.
    func shellStartup() -> String {
        let path = url.appending(path: "home", directoryHint: .notDirectory).path(percentEncoded: false)
        let quoted = "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        return "# Written by the scenario run: the shell's home is the scenario's, not the user's.\n"
            + "export HOME=\(quoted)\n"
    }

    /// Prepares the root at `path`: empties it for a run's first launch, only a folder that is empty or carries
    /// ``marker``; takes it as the launch before left it for a later one.
    ///
    /// - Parameters:
    ///   - path: The root.
    ///   - emptying: False for a later launch of the run, which takes the root as the launch before left it.
    /// - Returns: The root.
    /// - Throws: ``ScenarioSetupError`` when the folder is someone else's or cannot be emptied.
    static func prepare(_ path: String?, emptying: Bool = true) throws(ScenarioSetupError) -> ScenarioRoot {
        guard let path, let url = URL(absolutePath: path, isDirectory: true) else { throw .noRoot }
        let socket = url.appending(path: "support/instance.sock").path(percentEncoded: false)
        guard socket.utf8.count <= socketPathLimit else { throw .rootTooLong(path) }
        let manager = FileManager.default
        let markerPath = url.appending(path: marker).path(percentEncoded: false)
        guard emptying else { return try taken(url, marker: markerPath) }
        let contents = try contents(of: url)
        guard contents.isEmpty || manager.fileExists(atPath: markerPath) else { throw .notAHarnessFolder(path) }
        // Before the folder goes: a second launch left by a run that crashed would take it anew.
        ScenarioChildren.endLeftBehind(in: url)
        do {
            // The folder itself stays: the script that made it may be standing in it.
            for item in contents { try manager.removeItem(at: item) }
            let root = ScenarioRoot(url: url)
            for folder in [url, root.home, root.repos, root.shots] {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            guard manager.createFile(atPath: markerPath, contents: nil) else {
                throw ScenarioSetupError.rootNotPrepared("\(marker) not written")
            }
            try root.shellStartup().write(
                to: root.home.appending(path: ".zshenv", directoryHint: .notDirectory),
                atomically: true,
                encoding: .utf8
            )
            return root
        } catch let error as ScenarioSetupError {
            throw error
        } catch {
            throw .rootNotPrepared(String(describing: error))
        }
    }

    /// Puts `claude` in ``programs``, standing for `fakeClaude`.
    func linkClaude(to fakeClaude: URL) throws(ScenarioSetupError) {
        let link = programs.appending(path: "claude", directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fakeClaude)
        } catch {
            throw .rootNotPrepared("no stand-in claude in \(programs.path(percentEncoded: false)): \(error)")
        }
    }

    /// What the folder at `url` holds; nothing when there is no folder.
    ///
    /// - Throws: ``ScenarioSetupError/rootNotPrepared(_:)`` when it does not read: unreadable is not empty, it may
    ///   hold someone's files.
    private static func contents(of url: URL) throws(ScenarioSetupError) -> [URL] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path(percentEncoded: false)) else { return [] }
        do {
            return try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        } catch {
            throw .rootNotPrepared("not readable: \(error.localizedDescription)")
        }
    }

    /// The root at `url` as the launch before left it, for a later launch of the run.
    ///
    /// - Throws: ``ScenarioSetupError/notLeftByLaunch(_:)`` when the folder carries no marker.
    private static func taken(_ url: URL, marker: String) throws(ScenarioSetupError) -> ScenarioRoot {
        guard FileManager.default.fileExists(atPath: marker) else {
            throw .notLeftByLaunch(url.path(percentEncoded: false))
        }
        // What the launch before started itself never outlives it, however it ended.
        ScenarioChildren.endLeftBehind(in: url)
        return ScenarioRoot(url: url)
    }
}

/// The report of the run, written to `report.json` on every change.
///
/// Its own lock, not the main actor: the watchdog fails the run from another thread when the main
/// thread stops answering.
nonisolated final class ScenarioRecorder: Sendable {
    private let state: Mutex<ScenarioReport>
    private let file: URL

    init(scenario: String, file: URL) {
        state = Mutex(ScenarioReport(scenario: scenario, startedAt: Date()))
        self.file = file
        write(state.withLock { $0 })
    }

    /// The report as it stands.
    var report: ScenarioReport {
        state.withLock { $0 }
    }

    /// Title of the step still running, if any.
    var runningStep: String? {
        state.withLock { $0.runningStep }
    }

    /// Starts a step; the index goes to ``pass(_:file:)``, ``fail(_:message:)`` or ``miss(_:message:)``.
    func begin(_ title: String, kind: ScenarioStepRecord.Kind) -> Int {
        change { $0.begin(title, kind: kind, at: Date()) }
    }

    func pass(_ index: Int, file: String? = nil) {
        change { $0.pass(index, file: file, at: Date()) }
    }

    func fail(_ index: Int, message: String) {
        change { $0.fail(index, message: message, at: Date()) }
    }

    func miss(_ index: Int, message: String) {
        change { $0.miss(index, message: message, at: Date()) }
    }

    func note(_ text: String) {
        change { $0.notes.append(text) }
    }

    func failRun(step: String, message: String) {
        change { $0.failRun(step: step, message: message, at: Date()) }
    }

    /// Ends the run and returns the final report.
    func finish() -> ScenarioReport {
        change { report in
            report.finish(at: Date())
            return report
        }
    }

    /// Changes the report and writes it under the lock, so the file never goes back to an older one.
    private func change<Result: Sendable>(_ body: (inout ScenarioReport) -> Result) -> Result {
        state.withLock { report in
            let result = body(&report)
            write(report)
            return result
        }
    }

    private func write(_ report: ScenarioReport) {
        // A report that cannot be written leaves the stdout line, which is what the script reads first.
        try? report.encoded().write(to: file, options: .atomic)
    }
}
#endif

import DrakkarCore
import Foundation
import Synchronization

/// The folder a scenario owns: everything the run writes stays in it.
///
/// `support/` is the data folder, `home/` the home folder and `~/.claude`, `repos/` the repositories
/// the scenario makes, `shots/` the screenshot requests and pictures, `report.json` the report.
nonisolated struct ScenarioRoot: Sendable {
    /// The file that marks a folder a harness may empty.
    static let marker = ".drakkar-harness"
    /// The longest path a Unix socket takes; the data folder's `instance.sock` must fit.
    private static let socketPathLimit = 103

    let url: URL

    var repos: URL { url.appending(path: "repos", directoryHint: .isDirectory) }
    var shots: URL { url.appending(path: "shots", directoryHint: .isDirectory) }
    var report: URL { url.appending(path: "report.json", directoryHint: .notDirectory) }

    /// Empties the root at `path` for a new run: only a folder that is empty or carries ``marker``.
    ///
    /// - Throws: ``ScenarioSetupError`` when the folder is someone else's or cannot be emptied.
    static func prepare(_ path: String?) throws(ScenarioSetupError) -> ScenarioRoot {
        guard let path, let url = URL(absolutePath: path, isDirectory: true) else { throw .noRoot }
        let socket = url.appending(path: "support/instance.sock").path(percentEncoded: false)
        guard socket.utf8.count <= socketPathLimit else { throw .rootTooLong(path) }
        let manager = FileManager.default
        let markerPath = url.appending(path: marker).path(percentEncoded: false)
        let contents = (try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        guard contents.isEmpty || manager.fileExists(atPath: markerPath) else { throw .notAHarnessFolder(path) }
        do {
            // The folder itself stays: the script that made it may be standing in it.
            for item in contents { try manager.removeItem(at: item) }
            let root = ScenarioRoot(url: url)
            for folder in [url, root.repos, root.shots] {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            guard manager.createFile(atPath: markerPath, contents: nil) else {
                throw ScenarioSetupError.rootNotPrepared("\(marker) not written")
            }
            return root
        } catch let error as ScenarioSetupError {
            throw error
        } catch {
            throw .rootNotPrepared(String(describing: error))
        }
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

#if DEBUG
import DrakkarCore
import DrakkarServices
import Foundation

extension ScenarioRun {
    /// Takes the scenario's data folder as the user's launch takes its own, so a later launch on that
    /// folder hands its folders over to this Drakkar; `nil`, after the FAIL line, when it cannot.
    ///
    /// The folder is `<root>/support`, which only this run uses: the user's own Drakkar never meets it.
    func holdFolder(variables: [String: String] = ProcessInfo.processInfo.environment) -> InstanceLock? {
        let problem: String
        do {
            switch try InstanceLock.claim(environment.folder) {
            case .owner(let lock): return lock
            case .taken(let pid):
                problem = "the scenario's data folder is held by pid \(pid.map(String.init) ?? "unknown")"
            }
        } catch {
            problem = "the scenario's data folder could not be held: \(ScenarioOutput.describe(error))"
        }
        var report = ScenarioReport(scenario: variables["DRAKKAR_SCENARIO"] ?? "unnamed", startedAt: Date())
        report.failRun(step: "launch", message: problem, at: Date())
        ScenarioOutput.line(report.outcomeLine)
        return nil
    }
}
#endif

import DrakkarModel
import DrakkarProtocol

extension HostEngine {
    /// Sets how long `run_workspace_setup` and `try_workspace_setup` wait for the setup before they answer that it still
    /// runs.
    package func setSetupAnswerLimit(_ limit: Duration) {
        tools.settings.runs.answerLimit = limit
    }

    /// Sets how long an apply waits for its window's report, and an answer is kept for a repeat of the report.
    package func setApplyLifetime(_ lifetime: Duration) {
        tools.applies.lifetime = lifetime
    }

    func settingsSaved(_ saved: AgentSettingsSaved, by origin: String) {
        tools.settings.settingsSaved(saved, by: origin, on: self)
    }

    func stopSetup(at key: String) {
        tools.settings.stopSetup(at: key)
    }

    func clientScriptCame(_ request: ScriptRequest) {
        tools.settings.clientScriptCame(request)
    }

    func clientScript(_ request: ScriptRequest, running: Bool) async {
        await tools.settings.clientScript(request, running: running, on: self)
    }

    func runningNow() async -> RunningNow {
        await tools.settings.runningNow(on: self)
    }
}

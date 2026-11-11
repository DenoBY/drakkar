import DrakkarModel
import DrakkarProtocol

// The machine's automations on the engine.
extension HostEngine {
    /// What a scheduler of automations on this machine tells the engine: a run keeps the machine awake from its start
    /// to its end, and what it leaves goes to the journal of notices for the clients that were away.
    package nonisolated var automationNews: AutomationRunnerNews {
        AutomationRunnerNews(
            running: { [weak self] run, isRunning in
                await self?.automationRun(run.uuidString.lowercased(), running: isRunning)
            },
            post: { [weak self] notice in await self?.post(notice) },
            dismiss: { [weak self] subject in await self?.dismissNotice(subject: subject) }
        )
    }
}

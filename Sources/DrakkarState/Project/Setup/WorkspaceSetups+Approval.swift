import DrakkarModel
import Foundation

extension WorkspaceSetups {
    /// Answers "Run this setup?" with Run: approves the exact commands that question showed.
    ///
    /// The setup runs now in every workspace waiting on the question, side by side, and each one's
    /// agent starts once its setup passed; a workspace that asked with Run full setup runs its full
    /// setup instead, unless one may not run there now (``WorkspaceSetups/fullSetupBlock(at:)``). A workspace whose
    /// removal began or whose setup started another way while the question waited runs nothing
    /// (``WorkspaceSetups/markRunning(at:)``). The teardown of the same file may run from now on. An answer to a
    /// question no longer pending approves nothing, nor does one about a text replaced since it was asked
    /// (``WorkspaceSettingsState/holdsTexts(of:)``).
    ///
    /// - Parameter hash: ``SetupApproval/hash`` of the question answered.
    package func approveSetup(hash: String) async {
        // Whether the question still holds is told by the files as they are now.
        await settings.reload()
        guard let index = approvals.firstIndex(where: { $0.hash == hash }) else { return }
        let pending = approvals.remove(at: index)
        let commands = pending.commands
        if settings.holdsTexts(of: commands) {
            updatePreferences { entry in
                entry.skippedCommands.removeAll { $0 == commands }
                if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
            }
        }
        await startWaiters(pending.waiting)
    }

    /// Answers the "Run this setup?" about exactly `commands`, if one asks, with Run (``approveSetup(hash:)``).
    func approveSetup(asking commands: WorkspaceCommands) async {
        guard let question = approvals.first(where: { $0.commands == commands }) else { return }
        await approveSetup(hash: question.hash)
    }

    /// Closes each "Run this setup?" a change of the commands left behind and starts the workspaces that waited on it.
    func settleSetupQuestions() async {
        await startWaiters(takeSettledSetupQuestions())
    }

    /// Closes each "Run this setup?" a change of the commands left behind and starts the workspaces that waited on it
    /// in the background.
    func settleSetupQuestionsSoon() {
        let waiters = takeSettledSetupQuestions()
        // Done returns at once: the setups it lets go may take long.
        if !waiters.isEmpty { Task { await startWaiters(waiters) } }
    }

    /// Takes out of line every "Run this setup?" when the commands now run without asking, else those about any
    /// other set than the one that now needs approval: a question about that set stays.
    ///
    /// Nothing is approved here. The workspaces returned go through the check every start goes through, so an
    /// unapproved set asks again about what would really run, and without a command they go on as without a setup.
    ///
    /// - Returns: The workspaces that waited on the questions taken.
    private func takeSettledSetupQuestions() -> [SetupWaiter] {
        let settings = settings.snapshot()
        let settled = approvals.filter { settings.runsWithoutAsking || $0.commands != settings.approvable }
        approvals.removeAll(where: settled.contains)
        return settled.flatMap(\.waiting)
    }

    /// Starts what each workspace that waited on a "Run this setup?" asked for, side by side.
    private func startWaiters(_ waiters: [SetupWaiter]) async {
        await withTaskGroup(of: Void.self) { group in
            // The machine of a workspace whose agent it starts itself goes on once the Mac's settings reach it.
            for waiter in waiters where !waiter.startsOnHost {
                // Marked before the task starts: a removal or a second run may have begun while the question waited.
                let marked =
                    waiter.runs == .fullSetup
                    ? markFullSetupRunning(at: waiter.workspace) : markRunning(at: waiter.workspace)
                guard marked else { continue }
                group.addTask { [self] in
                    if waiter.runs == .fullSetup {
                        await runFullSetup(in: waiter.workspace, asksApproval: true)
                    } else {
                        await runSetup(in: waiter.workspace, agent: waiter.agent, agentRuns: !waiter.startsAgent)
                    }
                }
            }
        }
    }

    /// Answers "Run this setup?" with Skip: skips the exact commands that question showed.
    ///
    /// Every workspace waiting on it starts its agent without the setup, and the teardown from the same
    /// file does not run either until the commands are approved. New workspaces skip the same commands
    /// without asking until they change; Run setup now asks again. A workspace that asked with Run full
    /// setup stays as it is; a question only such workspaces asked is not remembered as skipped. An answer
    /// to a question no longer pending skips nothing.
    ///
    /// - Parameter hash: ``SetupApproval/hash`` of the question answered.
    package func skipSetup(hash: String) {
        guard let index = approvals.firstIndex(where: { $0.hash == hash }) else { return }
        let pending = approvals.remove(at: index)
        let skipped = pending.waiting.filter { $0.runs == .setup }
        guard !skipped.isEmpty else { return }
        updatePreferences { entry in
            if !entry.skippedCommands.contains(pending.commands) { entry.skippedCommands.append(pending.commands) }
        }
        for waiter in skipped {
            setStatus(.skipped(SkippedSetup(command: pending.command)), at: waiter.workspace)
            if waiter.startsAgent, !waiter.startsOnHost {
                agentTabs?.startAgent(at: waiter.workspace, agent: waiter.agent, replacing: nil)
            }
        }
    }
}

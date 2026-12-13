import DrakkarModel
import DrakkarProtocol

// Keeping the host's machine awake while its agents and automations work.
extension HostEngine {
    /// Follows what an agent's event changes in the machine's work.
    func followWork(of event: AgentEvent) {
        awake.work.read(event)
        settleAwake()
    }

    /// Counts an automation run of this machine from its start to its end: while one runs, the machine stays awake.
    ///
    /// - Parameters:
    ///   - id: The run.
    ///   - running: True at its start, false at its end.
    package func automationRun(_ id: String, running: Bool) {
        awake.work.run(id, running: running)
        settleAwake()
    }

    /// Forgets an agent that is gone without its session's end, such as one whose pane closed: it no longer keeps the
    /// machine awake, and its turn is followed no more.
    ///
    /// - Parameter key: The agent's pane, or its session outside one.
    package func agentGone(_ key: String) {
        awake.work.forget(agent: key)
        turns.forget(key)
        scratchAgents.remove(key)
        // Its pane closed: a Delete waiting for the end of its turn goes with it, without a word.
        dropDeferredDelete(of: key, tells: false)
        endReportWait(of: key)
        workWaits.wokenByReports.remove(key)
        workWaits.answeringUser.remove(key)
        settleAwake()
        scheduleCount()
    }

    /// Stops counting the work of the agent in the pane `agentID` after a fact that tells its process is gone or never
    /// ran, while its pane stays: an agent that died in its turn tells no end of it, and the host may know no turn of
    /// it.
    func followWork(of agentID: String, after fact: AgentTurnFact) {
        switch fact {
        case .exited, .launchFailed, .programMissing, .retired, .shellLeft:
            awake.work.forget(agent: agentID)
            settleAwake()
        default:
            break
        }
    }

    /// Follows the status of the turn of the pane `agentID` that a fact changed rather than an event of the agent: its
    /// session registry telling it went idle with no `Stop`, as after Esc, or busy again, a wait that ran out.
    func followWork(of agentID: String, from before: AgentStatus, to after: AgentStatus) {
        guard before != after else { return }
        awake.work.follow(after, of: agentID)
        settleAwake()
    }

    /// Turns the user's setting on or off: keep the machine awake while its agents and automations work.
    package func keepAwake(_ enabled: Bool) {
        awake.setEnabled(enabled)
        settleAwake()
    }

    /// Whether the host keeps its machine awake, and why, with what closing its lid does.
    package var awakeStatus: AwakeStatus {
        var status = awake.status
        status.lid = platform.lid?.current
        return status
    }

    /// Tells the `machine` topic what closing the lid does again each time a display or power comes or goes, until
    /// the task is cancelled; a machine that tells nothing of a lid ends at once.
    package func followLid() async {
        guard let lid = platform.lid else { return }
        for await _ in lid.changes() { tellAwake() }
    }

    /// Holds or lets go of the machine after a change, and tells the `machine` topic what changed.
    private func settleAwake() {
        if let due = awake.settle() {
            Task { [weak self] in
                try? await Task.sleep(for: due.delay)
                await self?.releaseAwake(due.ticket)
            }
        }
        tellAwake()
    }

    private func releaseAwake(_ ticket: Int) {
        guard awake.release(ticket) else { return }
        tellAwake()
    }

    private func tellAwake() {
        let status = awakeStatus
        guard status != toldAwake, let payload = try? JSONValue(encoding: status) else { return }
        toldAwake = status
        publish(.machine, key: AwakeStatus.eventKey, kind: PowerCall.status.method, payload: payload)
    }

    // MARK: - Calls

    /// Answers `power.*` on the engine, which keeps the machine's work.
    func answerPower(_ id: RequestID, _ method: String, _ message: [UInt8], on connection: FrameConnection) {
        do throws(RPCErrorObject) {
            let methods = [PowerCall.status, .keepAwake(enabled: false)].map(\.method)
            switch try Self.decode(PowerCall.self, method, methods, named: \.method, from: message) {
            case .status:
                break
            case .keepAwake(let enabled):
                keepAwake(enabled)
            }
            reply(id, awakeStatus, on: connection)
        } catch {
            send(RPCFailure(id: id, error: error), on: connection)
        }
    }
}

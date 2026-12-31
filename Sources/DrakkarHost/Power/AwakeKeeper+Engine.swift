import DrakkarModel
import DrakkarProtocol

extension AwakeKeeper {
    /// Follows what an agent's event changes in the machine's work.
    func follow(_ event: AgentEvent, on engine: isolated some AwakeEngine) {
        work.read(event)
        update(on: engine)
    }

    /// Counts an automation run of this machine from its start to its end: while one runs, the machine stays awake.
    ///
    /// - Parameters:
    ///   - id: The run.
    ///   - running: True at its start, false at its end.
    ///   - engine: The engine.
    func count(run id: String, running: Bool, on engine: isolated some AwakeEngine) {
        work.run(id, running: running)
        update(on: engine)
    }

    /// Stops counting the work of the agent in the pane `agentID` after a fact that tells its process is gone or never
    /// ran, while its pane stays: an agent that died in its turn tells no end of it, and the host may know no turn of
    /// it.
    func follow(_ agentID: String, after fact: AgentTurnFact, on engine: isolated some AwakeEngine) {
        switch fact {
        case .exited, .launchFailed, .programMissing, .retired, .shellLeft:
            work.forget(agent: agentID)
            update(on: engine)
        default:
            break
        }
    }

    /// Follows the status of the turn of the pane `agentID` that a fact changed rather than an event of the agent: its
    /// session registry telling it went idle with no `Stop`, as after Esc, or busy again, a wait that ran out.
    func follow(
        _ agentID: String,
        from before: AgentStatus,
        to after: AgentStatus,
        on engine: isolated some AwakeEngine
    ) {
        guard before != after else { return }
        work.follow(after, of: agentID)
        update(on: engine)
    }

    /// Follows whether the turn of the pane `agentID` waits for the user.
    func follow(_ agentID: String, asks: Bool, on engine: isolated some AwakeEngine) {
        guard work.follow(asks: asks, of: agentID) else { return }
        update(on: engine)
    }

    /// Follows whether a phone is paired with the machine; once the last one is gone, agents that wait for the user
    /// alone hold the machine no more, without the pause after work.
    func follow(hasDevice: Bool, on engine: isolated some AwakeEngine) {
        guard work.hasDevice != hasDevice else { return }
        work.hasDevice = hasDevice
        if let due = settle() { _ = release(due.ticket) }
        tell(on: engine)
    }

    /// Changes the user's setting: keep the machine awake while its agents and automations work.
    func keepAwake(_ setting: KeepAwake, on engine: isolated some AwakeEngine) {
        set(setting)
        update(on: engine)
    }

    /// Holds or lets go of the machine by the power it runs from now.
    func powerChanged(on engine: isolated some AwakeEngine) {
        update(on: engine)
    }

    func forget(_ key: String, on engine: isolated some AwakeEngine) {
        work.forget(agent: key)
        update(on: engine)
    }

    /// Holds or lets go of the machine after a change, and tells the `machine` topic what changed.
    private func update(on engine: isolated some AwakeEngine) {
        if let due = settle() {
            engine.background.follow { [weak engine] in
                guard (try? await Task.sleep(for: due.delay)) != nil else { return }
                await engine?.isolated { $0.awake.letGo(due.ticket, on: $0) }
            }
        }
        tell(on: engine)
    }

    private func letGo(_ ticket: Int, on engine: isolated some AwakeEngine) {
        guard release(ticket) else { return }
        tell(on: engine)
    }

    func tell(on engine: isolated some AwakeEngine) {
        let status = status
        guard status != told else { return }
        told = status
        engine.publish(.awake(status), key: AwakeStatus.eventKey)
    }

    // MARK: - Calls

    func answer(
        _ id: RequestID,
        _ method: String,
        _ message: [UInt8],
        on connection: FrameConnection,
        of engine: isolated some AwakeEngine
    ) {
        do throws(RPCErrorObject) {
            let methods = [PowerCall.status, .keepAwake(enabled: false)].map(\.method)
            switch try EngineCall.decode(PowerCall.self, method, methods, named: \.method, from: message) {
            case .status:
                break
            case .keepAwake(let enabled, let onBattery):
                keepAwake(KeepAwake(enabled: enabled, onBattery: onBattery ?? setting.onBattery), on: engine)
            }
            engine.reply(id, status, on: connection)
        } catch {
            engine.send(RPCFailure(id: id, error: error), on: connection)
        }
    }
}

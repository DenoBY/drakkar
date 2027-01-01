import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The host's notices for clients that were away.
extension NoticeBook {
    /// Posts and dismisses the notices of an agent's event, after its turn took it and the subscribers of `agents`
    /// heard it: a client's pane shows the status its notice tells.
    ///
    /// - Parameters:
    ///   - event: The event.
    ///   - before: The status the agent showed before it, `nil` when it changed no turn.
    ///   - engine: The engine.
    func notify(of event: AgentEvent, from before: AgentStatus?, on engine: isolated some NoticesEngine) {
        // A subagent's question changes its agent's status too, as the window shows it.
        if let agentID = event.paneID, let before {
            notifyTurn(of: agentID, from: before, event: event, on: engine)
        }
        apply(AgentNotices.machineOutcome(of: event, at: Date()), on: engine)
    }

    /// Posts and dismisses the notice of the agent in the pane `agentID` after its turn changed.
    ///
    /// As the window tells its pane's: the answer to the user's prompt is news whatever still holds the agent, once. An
    /// end of turn nobody but its background work or its workspaces started is none while any of them hold it: each
    /// workspace tells of its own end, and their release posts nothing either; nor is the end of a turn their reports
    /// woke, nor the usage limit they brought it. An end of turn a workspace that failed in it made an error is, as a
    /// failure.
    ///
    /// - Parameters:
    ///   - agentID: The pane.
    ///   - before: The status the agent showed before the change.
    ///   - event: The event that changed it, `nil` for a fact the engine found.
    ///   - engine: The engine.
    func notifyTurn(
        of agentID: String,
        from before: AgentStatus,
        event: AgentEvent?,
        on engine: isolated some NoticesEngine
    ) {
        var marks = engine.answerMarks(of: agentID)
        let told = engine.updateTurn(agentID) { entry in
            (AgentNotices.told(from: before, to: &entry.turn, marks: &marks), entry.kind, entry.turn)
        }
        engine.keepAnswerMarks(marks, of: agentID)
        guard let (told, kind, turn) = told else { return }
        apply(AgentNotices.outcome(of: told, agent: (agentID, kind), turn: turn, event: event, at: Date()), on: engine)
    }

    private func apply(_ outcome: AgentNotices.Outcome, on engine: isolated some NoticesEngine) {
        for subject in outcome.dismissed {
            if let change = dismiss(subject: subject) { tell(change, on: engine) }
        }
        for notice in outcome.posted {
            for change in post(notice) { tell(change, on: engine) }
        }
    }

    /// Posts a notice, such as an automation's record for the Inbox or work waiting for Allow, and tells the clients;
    /// it replaces the one standing of its subject.
    func post(_ notice: HostNotice, on engine: isolated some NoticesEngine) {
        for change in post(notice) { tell(change, on: engine) }
    }

    /// Dismisses the notice standing of `subject`, such as trouble of the machine that is over, on every client.
    func dismiss(subject: String, on engine: isolated some NoticesEngine) {
        if let change = dismiss(subject: subject) { tell(change, on: engine) }
    }

    private func tell(_ change: NoticeChange, on engine: isolated some NoticesEngine) {
        let key =
            switch change {
            case .posted(let notice): notice.id.uuidString.lowercased()
            case .dismissed(let ids, _): ids.map { $0.uuidString.lowercased() }.joined(separator: ",")
            }
        engine.publish(.notice(change), key: key)
    }

    /// Posts the machine's `diskSpace` notice when the disk turns low, and dismisses it once there is room again.
    ///
    /// A notice the user dismissed while the disk stays low is not posted again.
    ///
    /// - Parameters:
    ///   - free: The bytes free now.
    ///   - wasLow: Whether the disk was low at the last look; `nil` at the first, which goes by the notice standing
    ///     from before the host started.
    ///   - mark: The free space the disk is low below.
    ///   - engine: The engine.
    /// - Returns: Whether the disk is low now.
    func noteDiskSpace(
        free: Int64,
        wasLow: Bool?,
        lowBelow mark: Int64,
        on engine: isolated some NoticesEngine
    ) -> Bool {
        let subject = HostNotice.subject(of: .diskSpace)
        let was = wasLow ?? stands(subject: subject)
        let low = DiskSpace.isLow(free: free, wasLow: was, below: mark)
        if low, !was {
            post(
                HostNotice(at: Timestamp(Date()), kind: .machine, subject: subject, trouble: .diskSpace),
                on: engine
            )
        } else if !low, was {
            dismiss(subject: subject, on: engine)
        }
        return low
    }

    // MARK: - Calls

    /// Answers `notices.*` on the engine, so a dismissal and its event take their places in one step.
    func answer(
        _ id: RequestID,
        _ method: String,
        _ message: [UInt8],
        on connection: FrameConnection,
        of engine: isolated some NoticesEngine
    ) {
        do throws(RPCErrorObject) {
            let methods = [NoticesCall.list(after: nil), .dismiss(ids: [])].map(\.method)
            switch try EngineCall.decode(NoticesCall.self, method, methods, named: \.method, from: message) {
            case .list(let position):
                engine.reply(id, page(after: position), on: connection)
            case .dismiss(let ids):
                // A repeat finds them gone: dismissing twice changes nothing.
                if let change = dismissByClient(ids) { tell(change, on: engine) }
                engine.reply(id, Empty(), on: connection)
            }
        } catch {
            engine.send(RPCFailure(id: id, error: error), on: connection)
        }
    }
}

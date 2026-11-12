import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The host's notices for clients that were away.
extension HostEngine {
    /// Posts and dismisses the notices of an agent's event, after its turn took it and the subscribers of `agents`
    /// heard it: a client's pane shows the status its notice tells.
    ///
    /// - Parameters:
    ///   - event: The event.
    ///   - before: The status the agent showed before it, `nil` when it changed no turn.
    func notify(of event: AgentEvent, from before: AgentStatus?) {
        // A subagent's question changes its agent's status too, as the window shows it.
        if let agentID = event.paneID, let before {
            notifyTurn(of: agentID, from: before, event: event)
        }
        apply(AgentNotices.machineOutcome(of: event, at: Date()))
    }

    /// Posts and dismisses the notice of the agent in the pane `agentID` after its turn changed.
    ///
    /// As the window tells its pane's: an end of turn while workspaces the agent created hold it is no news, each of them tells of its own
    /// end, and their release posts nothing either; nor is the end of a turn their reports woke, nor the usage limit
    /// they brought it. The answer to the user's prompt while they held it is; so is an end of turn a workspace that
    /// failed in it made an error, as a failure.
    ///
    /// - Parameters:
    ///   - agentID: The pane.
    ///   - before: The status the agent showed before the change.
    ///   - event: The event that changed it, `nil` for a fact the engine found.
    func notifyTurn(of agentID: String, from before: AgentStatus, event: AgentEvent?) {
        var marks = AgentNotices.Marks(
            answersUser: workWaits.answeringUser.contains(agentID),
            wokenByReports: workWaits.wokenByReports.contains(agentID)
        )
        let told = turns.update(agentID) { entry in
            (AgentNotices.told(from: before, to: &entry.turn, marks: &marks), entry.kind, entry.turn)
        }
        if !marks.answersUser { workWaits.answeringUser.remove(agentID) }
        if !marks.wokenByReports { workWaits.wokenByReports.remove(agentID) }
        guard let (told, kind, turn) = told else { return }
        apply(AgentNotices.outcome(of: told, agent: (agentID, kind), turn: turn, event: event, at: Date()))
    }

    private func apply(_ outcome: AgentNotices.Outcome) {
        for subject in outcome.dismissed {
            if let change = notices.dismiss(subject: subject) { publish(change) }
        }
        for notice in outcome.posted {
            for change in notices.post(notice) { publish(change) }
        }
    }

    /// Keeps whose turn the agent in the pane `agentID` answers before its turn takes `event`, its own: a prompt the
    /// reports of its workspaces woke it with, or the user's while they held it, which `hold` tells.
    func followAnswer(_ event: AgentEvent, of agentID: String, hold: AgentHold) {
        if event.endsSession || event.isUserPrompt {
            if event.isUserPrompt, hold.workspaces > 0 {
                workWaits.answeringUser.insert(agentID)
            } else {
                workWaits.answeringUser.remove(agentID)
            }
        }
        guard event.isPrompt else { return }
        if event.isUserPrompt {
            workWaits.wokenByReports.remove(agentID)
        } else if hold.awaitedWake != nil {
            workWaits.wokenByReports.insert(agentID)
        }
    }

    /// Posts a notice, such as an automation's record for the Inbox or work waiting for Allow, and tells the clients;
    /// it replaces the one standing of its subject.
    package func post(_ notice: HostNotice) {
        for change in notices.post(notice) { publish(change) }
    }

    /// Dismisses the notice standing of `subject`, such as trouble of the machine that is over, on every client.
    package func dismissNotice(subject: String) {
        if let change = notices.dismiss(subject: subject) { publish(change) }
    }

    private func publish(_ change: NoticeChange) {
        guard let payload = try? JSONValue(encoding: change) else { return }
        switch change {
        case .posted(let notice):
            publish(.notices, key: notice.id.uuidString.lowercased(), kind: "posted", payload: payload)
        case .dismissed(let ids, _):
            let key = ids.map { $0.uuidString.lowercased() }.joined(separator: ",")
            publish(.notices, key: key, kind: "dismissed", payload: payload)
        }
    }

    // MARK: - Calls

    /// Answers `notices.*` on the engine, so a dismissal and its event take their places in one step.
    func answerNotices(_ id: RequestID, _ method: String, _ message: [UInt8], on connection: FrameConnection) {
        do throws(RPCErrorObject) {
            let methods = [NoticesCall.list(after: nil), .dismiss(ids: [])].map(\.method)
            switch try Self.decode(NoticesCall.self, method, methods, named: \.method, from: message) {
            case .list(let position):
                reply(id, notices.page(after: position), on: connection)
            case .dismiss(let ids):
                // A repeat finds them gone: dismissing twice changes nothing.
                if let change = notices.dismiss(ids) { publish(change) }
                reply(id, Empty(), on: connection)
            }
        } catch {
            send(RPCFailure(id: id, error: error), on: connection)
        }
    }

    /// Decodes the params of a call the engine answers itself.
    ///
    /// - Parameters:
    ///   - type: The group's call.
    ///   - method: The method called.
    ///   - methods: The group's methods: another gets `methodNotFound`, as a host of another build would.
    ///   - name: The method of a call.
    ///   - message: The request.
    /// - Returns: The call.
    /// - Throws: `methodNotFound` for a method of no call, `invalidParams` for params that do not fit it.
    static func decode<Call: Codable & Sendable>(
        _ type: Call.Type,
        _ method: String,
        _ methods: [String],
        named name: (Call) -> String,
        from message: [UInt8]
    ) throws(RPCErrorObject) -> Call {
        guard methods.contains(method) else {
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
        }
        let call = try RPCCoding.decode(RPCRequest<Call>.self, from: message).params
        guard name(call) == method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        return call
    }
}

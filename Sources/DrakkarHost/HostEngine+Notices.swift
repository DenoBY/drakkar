import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The host's notices for clients that were away.
extension HostEngine {
    /// Posts and dismisses the notices of an agent's event.
    func notify(of event: AgentEvent) {
        let outcome = AgentNotices.outcome(of: event, at: Date())
        for subject in outcome.dismissed {
            if let change = notices.dismiss(subject: subject) { publish(change) }
        }
        for notice in outcome.posted {
            for change in notices.post(notice) { publish(change) }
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

import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    func answerConnectionBook(_ call: ConnectionBookCall, origin: String) async throws(ConnectionsBookError)
        -> CallReply
    {
        try await connections.answer(call, origin: origin, on: self)
    }

    @discardableResult
    func deleteConnection(_ name: String, by author: AgentChangeAuthor?, origin: String?)
        async throws(ConnectionsBookError) -> Date
    {
        try await connections.delete(name, by: author, origin: origin, on: self)
    }

    func undoConnectionDelete(_ name: String, origin: String?) async throws(ConnectionsBookError) {
        try await connections.undoDelete(name, origin: origin, on: self)
    }
}

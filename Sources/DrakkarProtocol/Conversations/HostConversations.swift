import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct HostConversations: Sendable {
    package struct Followed: Sendable {
        /// The conversation as it stands, the latest only; ends with ``ConversationCopy/failure`` when it cannot be read.
        package let updates: AsyncStream<ConversationCopy>
        fileprivate let id: UUID
        fileprivate let client: HostClient

        /// Asks for the items before those of the last update; they come in one of the next.
        package func askEarlier() async throws(HostError) {
            let call = ConversationsCall.earlier(id: id)
            let _: Empty = try await client.call(RPCMethod(call.method, changesState: false), call)
        }

        /// All of an item that came cut, up to ``ListLimits/ofOneItem``.
        ///
        /// - Throws: `HostError.conflict` once its number may be another's since `revision`.
        package func item(_ number: Int, of revision: Int) async throws(HostError) -> ConversationItem {
            let call = ConversationsCall.item(id: id, revision: revision, number: number)
            let method = RPCMethod<ConversationsCall, StreamedAnswer>(call.method, changesState: false)
            return try await StreamedAnswer.readOutcome(
                ConversationItem.self,
                from: try await client.open(method, call).stream
            )
        }
    }

    private final class Refusal: Sendable {
        let error = Mutex<HostError?>(nil)
    }

    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    package func list(_ scope: ConversationScope) async throws(HostError) -> [Conversation] {
        let call = ConversationsCall.list(scope)
        let method = RPCMethod<ConversationsCall, StreamedAnswer>(call.method, changesState: false)
        let stream = try await client.open(method, call).stream
        // One of an agent of a newer host costs only itself.
        return try await StreamedAnswer.readOutcome([Lossy<Conversation>].self, from: stream).compactMap(\.value)
    }

    package func rename(_ address: ConversationAddress, to title: String) async throws(HostError) {
        let call = ConversationsCall.rename(address, title: title)
        let _: Empty = try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    package func follow(_ address: ConversationAddress) -> Followed {
        let id = UUID()
        let refusal = Refusal()
        let lines = HostLiveLines.lines(
            of: ConversationsCall.follow(address, id: id),
            stop: .stop(id: id),
            as: ReadConversationLine.self,
            on: client,
            buffering: .everyLine,
            gaveUp: { error in refusal.error.withLock { $0 = error } }
        )
        let updates = AsyncStream<ConversationCopy>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                var copy = ConversationCopy()
                for await read in lines {
                    guard let line = read.line else { continue }
                    guard copy.take(line) else {
                        _ = copy.take(.failed(ErrorText.of(HostError.internal)))
                        break
                    }
                    continuation.yield(copy)
                }
                if let error = refusal.error.withLock({ $0 }) { _ = copy.take(.failed(ErrorText.of(error))) }
                if copy.failure != nil { continuation.yield(copy) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return Followed(updates: updates, id: id, client: client)
    }
}

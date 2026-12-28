import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How the answer to one ask reaches its agent; what the agent itself sent stays in the closures.
package struct PendingAskDelivery: Sendable {
    /// True once the agent has the answer, false when it never got it.
    package var answer: @Sendable (PendingAskAnswer) async -> Bool
    /// Stops waiting and leaves the ask to the agent's terminal; called once, unless an answer went out first.
    package var release: @Sendable () -> Void
    /// Whether nothing the agent tells by itself says soon that it goes on by the answer.
    package var goesOnInSilence: Bool

    package init(
        goesOnInSilence: Bool = false,
        answer: @escaping @Sendable (PendingAskAnswer) async -> Bool,
        release: @escaping @Sendable () -> Void
    ) {
        self.goesOnInSilence = goesOnInSilence
        self.answer = answer
        self.release = release
    }
}

package enum PendingAskNews: Sendable {
    case appeared(PendingAsk, PendingAskDelivery)
    /// The ask was answered elsewhere, or the agent went past it.
    case closed(PendingAsk.ID)
}

/// Where an agent tells its asks of itself, such as its own server.
package protocol PendingAskSource: Sendable {
    /// Read once, by the engine; an ask closed before it appeared does not appear.
    var news: AsyncStream<PendingAskNews> { get }

    /// Told whether somebody answers away from the terminal, first when the engine starts and then at each change: while
    /// nobody does, the source tells no asks and holds nothing.
    func setAnswerable(_ isAnswerable: Bool)

    /// Told what a client shows of a pane, whether or not anybody answers.
    func take(_ view: AgentViewParams)
}

extension PendingAskSource {
    package func take(_ view: AgentViewParams) {}
}

/// Reads the hook an agent waits at for the user's answer.
package protocol PendingAskHookReader: Sendable {
    /// Read once, by the engine: the asks the agent went past, as its other hooks tell.
    var closed: AsyncStream<PendingAsk.ID> { get }

    /// Asked only while somebody answers and the pane's agent runs; `nil` leaves the ask to the agent's terminal.
    ///
    /// What the agent did after `receivedAt` may close the ask before this returns.
    func read(_ request: HookRequest, receivedAt: Date) async -> PendingAskHook?
}

package struct PendingAskHook: Sendable {
    package var ask: PendingAsk
    package var output: @Sendable (PendingAskAnswer) -> [UInt8]

    package init(ask: PendingAsk, output: @escaping @Sendable (PendingAskAnswer) -> [UInt8]) {
        self.ask = ask
        self.output = output
    }
}

/// What the machine's agents tell their asks by, taken from the adapters once: each is the one the engine reads.
struct PendingAskSources: Sendable {
    let own: [any PendingAskSource]
    let hooks: [AgentKind: any PendingAskHookReader]

    init(_ adapters: HostAgentAdapters) {
        own = adapters.all.compactMap { $0.pendingAskSource() }
        hooks = Dictionary(
            uniqueKeysWithValues: adapters.all.compactMap { adapter in
                adapter.pendingAskHookReader().map { (adapter.kind, $0) }
            }
        )
    }
}

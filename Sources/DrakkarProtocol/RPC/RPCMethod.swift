/// A host method: its name, params and result types.
package struct RPCMethod<Params: Codable & Sendable, Result: Codable & Sendable>: Sendable {
    /// `group.action`, such as `git.status`.
    package let name: String
    /// Whether the call changes something on the host: such a call carries a `requestKey`, so a
    /// repeat after a reconnect does not run it twice.
    package let changesState: Bool

    package init(_ name: String, changesState: Bool) {
        self.name = name
        self.changesState = changesState
    }

    /// The part of the name before the first dot.
    package var group: Substring { name.prefix { $0 != "." } }
}

/// How long a host remembers the result of a change by its `requestKey`.
package enum RequestKeyMemory {
    /// The span; a repeat after it may run the change again.
    package static let lifetime: Duration = .seconds(10 * 60)
}

/// The result of a method that opens a stream the host sends.
///
/// A client that gives up on such a call before its answer comes discards the stream the late
/// answer names, so the host's bytes do not wait for a reader who is gone.
package protocol OpensStream {
    /// The stream the host sends the bytes on.
    var streamId: UInt32 { get }
}

/// A notification: a message that gets no response.
package struct RPCNotificationMethod<Params: Codable & Sendable>: Sendable {
    package let name: String

    package init(_ name: String) {
        self.name = name
    }
}

extension RPCMethod where Params == InitializeParams, Result == InitializeResult {
    /// The handshake: the first call of every connection.
    package static var initialize: Self { Self("host.initialize", changesState: false) }
}

extension RPCMethod where Params == EventsSubscribeParams, Result == EventsSubscribeResult {
    /// Starts the live events of topics and replays what the client missed.
    package static var eventsSubscribe: Self { Self("events.subscribe", changesState: false) }
}

extension RPCMethod where Params == EventsUnsubscribeParams, Result == Empty {
    /// Stops the live events of topics.
    package static var eventsUnsubscribe: Self { Self("events.unsubscribe", changesState: false) }
}

extension RPCNotificationMethod where Params == HostEvent {
    /// One event of the host's journal, sent to a client subscribed to its topic.
    package static var event: Self { Self("event") }
}

extension RPCNotificationMethod where Params == CancelParams {
    /// Asks the host to stop a call; long calls (search, transfers, installs) listen to it.
    package static var cancel: Self { Self("$/cancel") }
}

/// The params of `$/cancel`.
package struct CancelParams: Codable, Hashable, Sendable {
    package var id: RequestID

    package init(id: RequestID) {
        self.id = id
    }
}

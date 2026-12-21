import Synchronization

package final class MCPToolSource: Sendable {
    private struct State {
        var handler: (any MCPToolHandler)?
        var waiting: [AsyncStream<Void>.Continuation] = []
    }

    private let state: Mutex<State>

    package init(_ handler: (any MCPToolHandler)? = nil) {
        state = Mutex(State(handler: handler))
    }

    package func set(_ handler: any MCPToolHandler) {
        let waiting = state.withLock { state in
            state.handler = handler
            defer { state.waiting = [] }
            return state.waiting
        }
        for wait in waiting { wait.finish() }
    }

    package var current: (any MCPToolHandler)? {
        state.withLock { $0.handler }
    }

    package func readyUnlessCancelled() async -> (any MCPToolHandler)? {
        let (stream, wait) = AsyncStream.makeStream(of: Void.self)
        let handler = state.withLock { state in
            if state.handler == nil { state.waiting.append(wait) }
            return state.handler
        }
        if let handler { return handler }
        for await _ in stream {}
        return current
    }
}

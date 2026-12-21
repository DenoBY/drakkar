/// Runs the reading of a machine's agent hooks one at a time, in the order their listener queued them.
///
/// A listener queues a request the moment it has read it whole, before any task of its own starts: a large
/// `PostToolUse` read before a small `PermissionRequest` reaches the engine first even when its task starts later,
/// so the agent's status is the later hook's. What is answered after the read (context, an edit check) runs in
/// parallel. This Mac's hook server and a server's listener both queue here.
package final class HookOrder: Sendable {
    /// What a queued job gives once it ran.
    package struct Pending<Value: Sendable>: Sendable {
        fileprivate let stream: AsyncStream<Value>

        /// Starts `work` at once, outside the order, for a request that waits on nothing before it.
        ///
        /// A caller cancelled while it waits cancels `work`, such as a wait for reports whose hook went away.
        package static func now(
            _ work: @escaping @Sendable () async -> Value,
            givenTooLate: @escaping @Sendable (Value) -> Void = { _ in }
        ) -> Pending {
            let (stream, done) = AsyncStream.makeStream(of: Value.self)
            let task = Task {
                let value = await work()
                if case .terminated = done.yield(value) { givenTooLate(value) }
                done.finish()
            }
            done.onTermination = { termination in
                if case .cancelled = termination { task.cancel() }
            }
            return Pending(stream: stream)
        }

        /// Waits until the job ran.
        ///
        /// - Returns: What it gave; `fallback` when the order ended before it got there.
        package func value(or fallback: Value) async -> Value {
            for await value in stream { return value }
            return fallback
        }
    }

    private let jobs: AsyncStream<@Sendable () async -> Void>.Continuation

    /// Starts the one task that runs the queued jobs; it ends with the order.
    package init() {
        let (stream, jobs) = AsyncStream.makeStream(of: (@Sendable () async -> Void).self)
        self.jobs = jobs
        Task {
            for await job in stream { await job() }
        }
    }

    deinit {
        jobs.finish()
    }

    /// Queues `work` after everything queued before.
    package func enqueue<Value: Sendable>(_ work: @escaping @Sendable () async -> Value) -> Pending<Value> {
        let (stream, done) = AsyncStream.makeStream(of: Value.self)
        jobs.yield {
            done.yield(await work())
            done.finish()
        }
        return Pending(stream: stream)
    }
}

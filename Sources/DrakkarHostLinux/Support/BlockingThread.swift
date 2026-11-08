import NIOPosix

/// Blocking work on a thread of its own, such as `waitpid` or a blocking `read`: off Swift's cooperative threads,
/// which a blocked call would hold from every other task.
enum BlockingThread {
    /// Runs `body` on a new thread and waits for it.
    ///
    /// - Returns: What `body` returns, `nil` when no thread could be had.
    static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T? {
        let pool = NIOThreadPool(numberOfThreads: 1)
        pool.start()
        let result = try? await pool.runIfActive(body)
        try? await pool.shutdownGracefully()
        return result
    }

    /// Starts `body` on a new thread and returns at once.
    static func start(_ body: @escaping @Sendable () -> Void) {
        Task { _ = await run(body) }
    }
}

import CDrakkarPTY

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The pipe the signal handler writes each signal's number to: a handler may do little more than `write`.
///
/// Set once, before any handler is installed, and never changed.
nonisolated(unsafe) private var signalPipeInput: Int32 = -1

/// Signals a long-lived process of the host handles itself, for as long as the process lives.
///
/// A plain handler that writes to a pipe, read by a thread of its own: a `signalfd` sees only signals blocked in
/// every thread, and the threads of Swift's runtime may start before `main` could block them.
package enum Signals {
    /// Calls `handler` with each of `signals` as it comes, in place of what the signal would do; once a process.
    package static func handle(_ signals: [Int32], handler: @escaping @Sendable (Int32) -> Void) {
        var ends: [Int32] = [-1, -1]
        guard signalPipeInput < 0, drakkar_pipe(&ends) == 0 else { return }
        signalPipeInput = ends[1]
        let output = ends[0]
        BlockingThread.start {
            var number: UInt8 = 0
            while true {
                let count = read(output, &number, 1)
                if count == 1 { handler(Int32(number)) } else if count < 0, errno == EINTR { continue } else { return }
            }
        }
        for number in signals {
            signal(number) { received in
                var byte = UInt8(truncatingIfNeeded: received)
                _ = write(signalPipeInput, &byte, 1)
            }
        }
    }

    /// Makes a write to a pipe or socket whose reader is gone fail with `EPIPE` rather than end the process.
    ///
    /// An empty handler, not `SIG_IGN`: a program this process becomes (`execve`) gets SIGPIPE's default back, where
    /// an ignored one would stay ignored in it.
    package static func outliveClosedPipes() {
        signal(SIGPIPE) { _ in }
    }
}

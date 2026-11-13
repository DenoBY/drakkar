#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// This process's stdin, for a subcommand that serves a stdio MCP server (`MCPStdio`).
package enum StandardInput {
    /// The bytes of stdin as they come; the stream ends at the end of stdin.
    ///
    /// They are read on a thread of their own: a blocking read on Swift's threads would hold one from every other task.
    package static func chunks() -> AsyncStream<[UInt8]> {
        AsyncStream { continuation in
            BlockingThread.start {
                var buffer = [UInt8](repeating: 0, count: POSIX.readSize)
                while true {
                    let count = buffer.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
                    if count > 0 {
                        continuation.yield(Array(buffer.prefix(count)))
                    } else if count < 0, errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                continuation.finish()
            }
        }
    }
}

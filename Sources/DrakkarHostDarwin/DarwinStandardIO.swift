import Darwin
import DrakkarHost
import DrakkarModel
import Foundation

/// This process's stdin and stdout, for a subcommand that serves a stdio MCP server (`MCPStdio`).
package enum DarwinStandardIO {
    /// The bytes of `descriptor`, stdin unless a test gives its own, as they come; the stream ends at its end.
    ///
    /// They are read on a thread of their own: a blocking read on Swift's threads would hold one from every other task.
    /// A plain `read`, not `FileHandle.read(upToCount:)`: that one waits for the whole count or the end, and the
    /// agent's request, far shorter, would wait for the next ones.
    package static func input(from descriptor: Int32 = STDIN_FILENO) -> AsyncStream<[UInt8]> {
        AsyncStream { continuation in
            let reader = Thread {
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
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
            reader.start()
        }
    }

    /// Writes `bytes` to `descriptor`, stdout unless a test gives its own; `false` once the reader went away.
    package static func write(_ bytes: [UInt8], to descriptor: Int32 = STDOUT_FILENO) -> Bool {
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        return (try? handle.write(contentsOf: Data(bytes))) != nil
    }

    /// Serves `responder` on stdin and stdout, or the descriptors a test gives, until the agent closes stdin.
    package static func serve(
        _ responder: MCPStdioResponder,
        input: Int32 = STDIN_FILENO,
        output: Int32 = STDOUT_FILENO
    ) async {
        await MCPStdio.serve(responder, input: Self.input(from: input)) { write($0, to: output) }
    }
}

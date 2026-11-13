import DrakkarHost
import DrakkarModel
import Foundation

/// This process's stdin and stdout, for a subcommand that serves a stdio MCP server (`MCPStdio`).
package enum DarwinStandardIO {
    /// The bytes of stdin as they come; the stream ends at the end of stdin.
    ///
    /// They are read on a thread of their own: a blocking read on Swift's threads would hold one from every other task.
    package static func input() -> AsyncStream<[UInt8]> {
        AsyncStream { continuation in
            let reader = Thread {
                let handle = FileHandle.standardInput
                while let data = try? handle.read(upToCount: 64 * 1024), !data.isEmpty {
                    continuation.yield([UInt8](data))
                }
                continuation.finish()
            }
            reader.start()
        }
    }

    /// Writes `bytes` to stdout; `false` once the reader went away.
    package static func write(_ bytes: [UInt8]) -> Bool {
        (try? FileHandle.standardOutput.write(contentsOf: Data(bytes))) != nil
    }

    /// Serves `responder` on stdin and stdout until the agent closes stdin.
    package static func serve(_ responder: MCPStdioResponder) async {
        await MCPStdio.serve(responder, input: input(), write: write)
    }
}

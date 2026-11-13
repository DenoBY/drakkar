import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A stdio MCP server's lines: messages in, one per line, answers out the same way.
///
/// The process that serves gives its stdin as it reads it and writes the answers to its stdout: each machine reads
/// its own way, as Foundation's `FileHandle` is not on a server.
package enum MCPStdio {
    /// Serves `responder` until `input` ends; a line longer than `MCPStdioResponder.lineLimit` is dropped whole.
    ///
    /// - Parameters:
    ///   - responder: What answers the messages.
    ///   - input: The bytes of stdin as they are read; it ends when the agent closes stdin.
    ///   - write: Writes an answer with its newline; `false` once the agent went away, which ends the serving.
    package static func serve(
        _ responder: MCPStdioResponder,
        input: AsyncStream<[UInt8]>,
        write: @Sendable ([UInt8]) -> Bool
    ) async {
        var line: [UInt8] = []
        var isTooLong = false
        for await chunk in input {
            var start = chunk.startIndex
            while start < chunk.endIndex {
                guard let newline = chunk[start...].firstIndex(of: 0x0A) else {
                    append(chunk[start...], to: &line, isTooLong: &isTooLong)
                    break
                }
                append(chunk[start..<newline], to: &line, isTooLong: &isTooLong)
                start = chunk.index(after: newline)
                if !isTooLong, !line.isEmpty, let answer = await responder.reply(to: Data(line)) {
                    guard write(Array(answer) + [0x0A]) else { return }
                }
                line.removeAll(keepingCapacity: true)
                isTooLong = false
            }
        }
    }

    private static func append(_ bytes: ArraySlice<UInt8>, to line: inout [UInt8], isTooLong: inout Bool) {
        guard !isTooLong else { return }
        guard line.count + bytes.count <= MCPStdioResponder.lineLimit else {
            isTooLong = true
            line.removeAll()
            return
        }
        line.append(contentsOf: bytes)
    }
}

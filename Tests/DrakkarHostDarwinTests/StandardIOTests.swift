import Darwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostDarwin

/// The stdio of an automation's MCP server on the Mac (`mcp:run`, `mcp:ssh`): Claude Code keeps stdin open between
/// its requests and waits for each answer, so a request must be answered as soon as its line is in.
@Suite("Darwin standard IO", .hangGuard)
struct StandardIOTests {
    private static let responder = MCPStdioResponder(
        knownTools: ["echo"],
        serverVersion: "1",
        tools: { [MCPTool(name: "echo", description: "Echo.", inputSchema: ["type": "object"])] },
        instructions: { nil },
        call: { _, arguments in MCPToolResult(text: arguments["text"]?.stringValue ?? "") }
    )

    private static func call(_ id: Int, _ text: String) throws -> [UInt8] {
        let message: JSONValue = [
            "jsonrpc": "2.0", "id": .number(Double(id)), "method": "tools/call",
            "params": ["name": "echo", "arguments": ["text": .string(text)]],
        ]
        return Array(try JSONEncoder().encode(message)) + [0x0A]
    }

    /// A pipe whose writer fails with EPIPE instead of ending the tests with SIGPIPE once its reader is gone.
    private static func pipe() -> Pipe {
        let pipe = ProcessStarts.pipe()
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return pipe
    }

    /// Writes `bytes` on a thread of its own, closing the writer after when `closing`: a pipe holds 64 KiB, and a
    /// longer write waits for the reader.
    private static func feed(_ pipe: Pipe, _ bytes: [UInt8], closing: Bool) {
        let writer = pipe.fileHandleForWriting
        Thread {
            try? writer.write(contentsOf: Data(bytes))
            if closing { try? writer.close() }
        }
        .start()
    }

    @Test("What is written to stdin comes as it is written, while stdin stays open")
    func chunkBeforeEnd() async throws {
        let stdin = Self.pipe()
        var chunks = DarwinStandardIO.input(from: stdin.fileHandleForReading.fileDescriptor).makeAsyncIterator()
        try stdin.fileHandleForWriting.write(contentsOf: Data("{\"id\":1}\n".utf8))
        #expect(await chunks.next() == Array("{\"id\":1}\n".utf8))
        // The reader's thread is done only at the end: the pipe must outlive it, or it reads a reused descriptor.
        try stdin.fileHandleForWriting.close()
        #expect(await chunks.next() == nil)
        withExtendedLifetime(stdin) {}
    }

    @Test("A message far longer than one read comes whole and in order; the stream ends at the end of stdin")
    func longMessage() async throws {
        let stdin = Self.pipe()
        let bytes = (0..<(3 << 20) + 17).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ $0 >> 9) }
        let input = DarwinStandardIO.input(from: stdin.fileHandleForReading.fileDescriptor)
        Self.feed(stdin, bytes, closing: true)
        var read: [UInt8] = []
        for await chunk in input { read += chunk }
        #expect(read.count == bytes.count)
        #expect(read == bytes)
        withExtendedLifetime(stdin) {}
    }

    @Test("A request split over two writes is answered while stdin stays open; the end of stdin ends the serving")
    func serveOverPipes() async throws {
        let stdin = Self.pipe()
        let stdout = Self.pipe()
        let serving = Task {
            await DarwinStandardIO.serve(
                Self.responder,
                input: stdin.fileHandleForReading.fileDescriptor,
                output: stdout.fileHandleForWriting.fileDescriptor
            )
        }
        let request = try Self.call(7, "hello")
        try stdin.fileHandleForWriting.write(contentsOf: Data(request[..<10]))
        try stdin.fileHandleForWriting.write(contentsOf: Data(request[10...]))
        var lines = stdout.fileHandleForReading.bytes.lines.makeAsyncIterator()
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(try #require(try await lines.next()).utf8))
        #expect(answer["id"]?.intValue == 7)
        #expect(answer["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue == "hello")
        try stdin.fileHandleForWriting.close()
        await serving.value
        withExtendedLifetime((stdin, stdout)) {}
    }

    @Test("A write to a stdout nobody reads any more fails instead of ending the process")
    func closedReader() async throws {
        let stdout = Self.pipe()
        #expect(DarwinStandardIO.write(Array("one\n".utf8), to: stdout.fileHandleForWriting.fileDescriptor))
        #expect(try stdout.fileHandleForReading.read(upToCount: 4) == Data("one\n".utf8))
        try stdout.fileHandleForReading.close()
        let output = stdout.fileHandleForWriting.fileDescriptor
        // A program another test starts holds a copy of the reader until its exec, close-on-exec or not.
        #expect(await eventually { !DarwinStandardIO.write(Array("two\n".utf8), to: output) })
        withExtendedLifetime(stdout) {}
    }
}

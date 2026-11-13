import DrakkarModel
import Synchronization
import Testing

@testable import DrakkarHost

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

@Suite("A stdio MCP server's lines")
struct MCPStdioTests {
    private static let responder = MCPStdioResponder(
        knownTools: ["echo"],
        serverVersion: "1",
        tools: { [MCPTool(name: "echo", description: "Echo.", inputSchema: ["type": "object"])] },
        instructions: { nil },
        call: { _, arguments in MCPToolResult(text: arguments["text"]?.stringValue ?? "") }
    )

    private static func line(_ message: JSONValue) throws -> [UInt8] {
        Array(try JSONEncoder().encode(message)) + [0x0A]
    }

    /// Serves `chunks` and returns the answers, each line read as JSON.
    private static func serve(_ chunks: [[UInt8]], writes: Int = .max) async throws -> [JSONValue] {
        let written = Mutex<[[UInt8]]>([])
        let input = AsyncStream<[UInt8]> { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
        await MCPStdio.serve(responder, input: input) { bytes in
            written.withLock { written in
                guard written.count < writes else { return false }
                written.append(bytes)
                return true
            }
        }
        return try written.withLock { $0 }.map { bytes in
            #expect(bytes.last == 0x0A)
            return try JSONDecoder().decode(JSONValue.self, from: Data(bytes.dropLast()))
        }
    }

    private static func call(_ id: Int, _ text: String) -> JSONValue {
        [
            "jsonrpc": "2.0", "id": .number(Double(id)), "method": "tools/call",
            "params": ["name": "echo", "arguments": ["text": .string(text)]],
        ]
    }

    @Test("Messages split over reads and several in one read are each answered, in order, a line each")
    func lines() async throws {
        let first = try Self.line(Self.call(1, "one"))
        let second = try Self.line(Self.call(2, "two"))
        let list = try Self.line(["jsonrpc": "2.0", "id": 3, "method": "tools/list"])
        let bytes = first + second + list
        let answers = try await Self.serve([
            Array(bytes[..<5]), Array(bytes[5..<(first.count + 3)]), Array(bytes[(first.count + 3)...]),
        ])
        #expect(answers.map { $0["id"]?.intValue } == [1, 2, 3])
        #expect(answers[1]["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue == "two")
        #expect(answers[2]["result"]?["tools"]?.arrayValue?.count == 1)
    }

    @Test("A notification and an empty line get no answer; a line past the limit is dropped whole, the next served")
    func dropped() async throws {
        let notification = try Self.line(["jsonrpc": "2.0", "method": "notifications/initialized"])
        let long = [UInt8](repeating: 0x20, count: MCPStdioResponder.lineLimit) + [0x7B, 0x0A]
        let answers = try await Self.serve([notification, [0x0A], long, try Self.line(Self.call(4, "after"))])
        #expect(answers.map { $0["id"]?.intValue } == [4])
    }

    @Test("A write that fails ends the serving, with stdin still open: the agent went away")
    func agentGone() async throws {
        let (input, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        continuation.yield(try Self.line(Self.call(1, "a")))
        // stdin stays open: only the failed write can end it.
        await MCPStdio.serve(Self.responder, input: input) { _ in false }
        continuation.finish()
    }
}

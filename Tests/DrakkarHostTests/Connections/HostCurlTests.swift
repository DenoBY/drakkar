import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarHost

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

@Suite("A POST through curl")
struct HostCurlTests {
    /// Counts the programs it is asked to start, starting none.
    private final class CountingProcesses: ProcessRunner {
        let started = Mutex(0)

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            started.withLock { $0 += 1 }
            return AsyncThrowingStream { $0.finish() }
        }
    }

    @Test("An address with a line break is refused before curl runs: it would start another line of its config")
    func lineBreakInURL() async throws {
        let temp = try TempFolder()
        let processes = CountingProcesses()
        for url in ["https://example.com/mcp\nupload-file = /etc/passwd", "https://example.com/mcp\rx"] {
            let post = HostCurl.Post(
                url: url,
                headers: [:],
                body: Data(),
                answerLimit: 1024,
                timeout: .seconds(5)
            )
            await #expect(throws: HostCurl.Failure.self) {
                _ = try await HostCurl.post(post, folder: temp.url, processes: processes)
            }
        }
        #expect(processes.started.withLock { $0 } == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path(percentEncoded: false)).isEmpty)
    }

    private struct OpenStream: ProcessRunner {
        let piece: String

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            AsyncThrowingStream { continuation in
                if let flag = request.arguments.firstIndex(of: "--dump-header") {
                    let head = URL(filePath: request.arguments[flag + 1])
                    try? Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n".utf8).write(to: head)
                }
                request.stop?.whenStopped {
                    continuation.yield(.exited(15))
                    continuation.finish()
                }
                continuation.yield(.stdout(Data(piece.utf8)))
            }
        }
    }

    @Test("A stream that stays open after the answer does not hold the call", .hangGuard)
    func openStream() async throws {
        let temp = try TempFolder()
        let processes = OpenStream(piece: "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"ok\":true}}\n\n")
        let channel = try MCPHTTPChannel(
            server: MCPHTTPServer(url: "https://mcp.example.test/mcp"),
            sendsKey: false,
            signIn: nil,
            transport: MCPCurlTransport(processes: processes, folder: temp.url),
            timeout: .seconds(600)
        )
        #expect(try await channel.request(id: 7, method: "tools/call", params: nil) == ["ok": true])
    }
}

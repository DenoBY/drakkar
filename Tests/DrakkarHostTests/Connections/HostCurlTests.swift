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
                failsWithBody: true,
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
}

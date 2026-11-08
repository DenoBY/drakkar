import DrakkarModel
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// A runner whose `git ls-tree` never ends: it prints a chunk of records each time one is read.
private final class EndlessTreeRunner: ProcessRunner {
    /// Chunks read so far.
    let chunks = Mutex(0)
    let timeout = Mutex<Duration?>(nil)

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        timeout.withLock { $0 = request.timeout }
        let record = Data("100644 blob 3b18e512dba79e4c8300dd08aeb37f8e728b8dad      10\tsub/file\0".utf8)
        // A record split across chunks, as a pipe may deliver it.
        let first = record + record + record.prefix(20)
        let next = record.dropFirst(20) + record + record.prefix(20)
        return AsyncThrowingStream(unfolding: { [self] in
            let count = chunks.withLock { value in
                value += 1
                return value
            }
            return .stdout(count == 1 ? first : next)
        })
    }
}

@Suite("Git tree size")
struct TreeSizeTests {
    @Test("The listing of a huge tree is stopped right past the limit, with the network time limit")
    func stopsPastLimit() async throws {
        let runner = EndlessTreeRunner()
        let client = CLIGitClient(runner: runner)
        let size = try await client.treeSize(
            in: URL(filePath: "/tmp"),
            stoppingPast: GitTreeSize(files: 100, bytes: 1 << 30)
        )
        #expect(size == GitTreeSize(files: 101, bytes: 1010))
        #expect(runner.chunks.withLock { $0 } == 51)
        #expect(runner.timeout.withLock { $0 } == CLIGitClient.networkTimeout)
    }

    @Test("Bytes past the limit stop it too")
    func stopsPastBytes() async throws {
        let size = try await CLIGitClient(runner: EndlessTreeRunner()).treeSize(
            in: URL(filePath: "/tmp"),
            stoppingPast: GitTreeSize(files: 1000, bytes: 25)
        )
        #expect(size == GitTreeSize(files: 3, bytes: 30))
    }
}

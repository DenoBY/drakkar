import Foundation
import Synchronization

@testable import DrakkarServices

/// Runner that records requests and answers them without starting processes.
final class FakeProcessRunner: ProcessRunner {
    private let requestLog = Mutex<[ProcessRequest]>([])
    private let respond: @Sendable (ProcessRequest) throws -> ProcessResult

    init(respond: @escaping @Sendable (ProcessRequest) throws -> ProcessResult = { _ in ProcessResult(status: 0) }) {
        self.respond = respond
    }

    var requests: [ProcessRequest] {
        requestLog.withLock { $0 }
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        requestLog.withLock { $0.append(request) }
        return AsyncThrowingStream { continuation in
            do {
                let result = try respond(request)
                continuation.yield(.stdout(result.stdout))
                continuation.yield(.stderr(result.stderr))
                continuation.yield(.exited(result.status))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }
}

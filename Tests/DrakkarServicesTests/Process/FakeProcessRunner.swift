import DrakkarModel
import Foundation
import Synchronization

@testable import DrakkarServices

/// Runner that records requests and answers them without starting processes.
final class FakeProcessRunner: ProcessRunner {
    private let requestLog = Mutex<[ProcessRequest]>([])
    private let respond: @Sendable (ProcessRequest) async throws -> ProcessResult

    init(
        respond: @escaping @Sendable (ProcessRequest) async throws -> ProcessResult = { _ in ProcessResult(status: 0) }
    ) {
        self.respond = respond
    }

    var requests: [ProcessRequest] {
        requestLog.withLock { $0 }
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        requestLog.withLock { $0.append(request) }
        let respond = self.respond
        return AsyncThrowingStream { continuation in
            let answer = Task {
                do {
                    let result = try await respond(request)
                    continuation.yield(.stdout(result.stdout))
                    continuation.yield(.stderr(result.stderr))
                    continuation.yield(.exited(result.status))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in answer.cancel() }
        }
    }
}

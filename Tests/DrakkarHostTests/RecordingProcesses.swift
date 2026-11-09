import DrakkarModel
import Foundation
import Synchronization

/// ``TestProcesses`` that remembers what it ran and how many bytes each program wrote to its stdout.
final class RecordingProcesses: ProcessRunner {
    private let inner = TestProcesses()
    private let ran = Mutex<[ProcessRequest]>([])
    private let printed = Mutex(0)

    /// What was run, in the order it started.
    var requests: [ProcessRequest] { ran.withLock { $0 } }

    /// The bytes the programs wrote to their stdout, all together.
    var stdoutBytes: Int { printed.withLock { $0 } }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        ran.withLock { $0.append(request) }
        let events = inner.stream(request)
        return AsyncThrowingStream { continuation in
            let task = Task { [self] in
                do {
                    for try await event in events {
                        if case .stdout(let data) = event { self.printed.withLock { $0 += data.count } }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

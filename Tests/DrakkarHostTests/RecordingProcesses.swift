import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization

/// ``TestProcesses`` that remembers what it ran and how many bytes of their stdout the caller read.
///
/// Its streams are read as the caller asks for the next event, never ahead: a caller that stops reading is seen
/// to stop.
final class RecordingProcesses: ProcessRunner {
    private let inner = TestProcesses()
    private let ran = Mutex<[ProcessRequest]>([])
    private let read = Mutex(0)

    /// What was run, in the order it started.
    var requests: [ProcessRequest] { ran.withLock { $0 } }

    /// The bytes of the programs' stdout the callers read, all together.
    var stdoutBytes: Int { read.withLock { $0 } }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        ran.withLock { $0.append(request) }
        let events = Events(inner.stream(request).makeAsyncIterator())
        return AsyncThrowingStream { [self] in
            let event = try await events.next()
            if case .stdout(let data)? = event { read.withLock { $0 += data.count } }
            return event
        }
    }

    /// The iterator of a program's events, taken one at a time.
    private final class Events: @unchecked Sendable {
        // Only the stream that owns it calls next, one call at a time.
        private var iterator: AsyncThrowingStream<ProcessEvent, any Error>.Iterator

        init(_ iterator: AsyncThrowingStream<ProcessEvent, any Error>.Iterator) {
            self.iterator = iterator
        }

        func next() async throws -> ProcessEvent? {
            try await iterator.next()
        }
    }
}

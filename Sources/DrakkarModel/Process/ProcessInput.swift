import Synchronization

/// The stdin of a program that runs for long, such as a language server: its caller writes as it goes, and a write
/// returns once the runner has put the bytes into the pipe, so a program that reads slowly holds its writer back
/// rather than piling bytes up in memory.
///
/// The caller closes it to close the program's stdin after what it wrote; the runner ends it once the program is
/// gone, and every write left, or made after, returns at once. Neither waits on the task's cancellation: the runner
/// reads until ``next()`` gives `nil`.
package final class ProcessInput: Sendable, Hashable {
    /// Bytes for the pipe, and the wait of the writer that gave them.
    package struct Piece: Sendable {
        package let bytes: [UInt8]
        fileprivate let written: CheckedContinuation<Void, Never>

        /// Lets the writer go on: the bytes are in the pipe, or will never be.
        package func done() {
            written.resume()
        }
    }

    private struct State {
        var queued: [Piece] = []
        var reader: CheckedContinuation<Piece?, Never>?
        var closed = false
    }

    private let state = Mutex(State())

    package init() {}

    /// Writes `bytes` after what was written before, and returns once the runner wrote them, or once the program
    /// cannot take them any more.
    package func write(_ bytes: [UInt8]) async {
        guard !bytes.isEmpty else { return }
        await withCheckedContinuation { written in
            let piece = Piece(bytes: bytes, written: written)
            enum Step {
                case refused, handed(CheckedContinuation<Piece?, Never>), queued
            }
            let step: Step = state.withLock { state in
                if state.closed { return .refused }
                if let reader = state.reader {
                    state.reader = nil
                    return .handed(reader)
                }
                state.queued.append(piece)
                return .queued
            }
            switch step {
            case .refused: piece.done()
            case .handed(let reader): reader.resume(returning: piece)
            case .queued: break
            }
        }
    }

    /// The next bytes for the pipe, `nil` once the input is closed and what was written before it is given, or once
    /// the runner ended it: for the runner, which writes them and calls ``Piece/done()``.
    package func next() async -> Piece? {
        await withCheckedContinuation { reader in
            let next: Piece?? = state.withLock { state in
                if !state.queued.isEmpty { return .some(state.queued.removeFirst()) }
                if state.closed { return .some(nil) }
                state.reader = reader
                return nil
            }
            if let next { reader.resume(returning: next) }
        }
    }

    /// Closes the program's stdin once what was written before is in the pipe.
    package func close() {
        let reader = state.withLock { state in
            state.closed = true
            defer { state.reader = nil }
            return state.queued.isEmpty ? state.reader : nil
        }
        reader?.resume(returning: nil)
    }

    /// Ends the input of a program that is gone, or never started: what waits to be written never will be, and its
    /// writers go on.
    package func end() {
        let (queued, reader) = state.withLock { state in
            state.closed = true
            defer {
                state.queued = []
                state.reader = nil
            }
            return (state.queued, state.reader)
        }
        for piece in queued { piece.done() }
        reader?.resume(returning: nil)
    }

    package static func == (lhs: ProcessInput, rhs: ProcessInput) -> Bool { lhs === rhs }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

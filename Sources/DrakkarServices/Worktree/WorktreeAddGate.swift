import Foundation

/// Lets one piece of work run at a time, in the order they asked, such as the writes of one file that read it first.
package actor WorktreeAddGate {
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    package init() {}

    /// Runs `body` once every earlier caller has left the gate.
    ///
    /// - Returns: What `body` returns.
    /// - Throws: What `body` throws.
    package func run<T: Sendable, Failure: Error>(
        _ body: @Sendable () async throws(Failure) -> T
    ) async throws(Failure) -> T {
        await enter()
        defer { leave() }
        return try await body()
    }

    private func enter() async {
        guard isBusy else {
            isBusy = true
            return
        }
        // Not cancellable: an add takes a moment, and the caller still has to hear how it ended.
        await withCheckedContinuation { waiting.append($0) }
    }

    private func leave() {
        guard !waiting.isEmpty else {
            isBusy = false
            return
        }
        // The gate stays busy: it passes straight to the next caller in line.
        waiting.removeFirst().resume()
    }
}

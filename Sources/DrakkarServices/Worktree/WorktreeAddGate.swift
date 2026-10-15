import Foundation

/// Lets one `git worktree add` run at a time, in the order they asked.
///
/// Worktrees of a repository share its refs and `<common dir>/worktrees`: two adds at once can take
/// the same name or trip over git's lock files. Copying files and running setups do not touch them,
/// so they run outside the gate.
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

/// Lets one piece of work run at a time, the others waiting in the order they came.
actor TurnGate {
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Runs `body` once every work that came before it has run.
    func run<T: Sendable, Failure: Error>(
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
        // Not cancellable: the work takes a moment, and its caller still has to hear how it ended.
        await withCheckedContinuation { waiting.append($0) }
    }

    private func leave() {
        guard !waiting.isEmpty else {
            isBusy = false
            return
        }
        // The gate stays busy: it passes straight to the next one in line.
        waiting.removeFirst().resume()
    }
}

actor TurnGates<Key: Hashable & Sendable> {
    private var gates: [Key: (gate: TurnGate, users: Int)] = [:]

    func run<T: Sendable, Failure: Error>(
        _ key: Key,
        _ body: @Sendable () async throws(Failure) -> T
    ) async throws(Failure) -> T {
        let gate = gates[key]?.gate ?? TurnGate()
        gates[key] = (gate, (gates[key]?.users ?? 0) + 1)
        defer {
            let left = (gates[key]?.users ?? 1) - 1
            gates[key] = left > 0 ? (gate, left) : nil
        }
        return try await gate.run(body)
    }
}

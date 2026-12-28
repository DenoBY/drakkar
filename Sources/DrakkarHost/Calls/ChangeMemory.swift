import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The outcomes of changes by their `requestKey`, so a repeat is answered without running the change
/// again: the client resends a change whose answer it did not get, on the same connection or the next.
///
/// A repeat that comes while the change still runs waits for that run, whichever connection either came
/// on. An outcome is forgotten `RequestKeyMemory.lifetime` after it was ready, and only then; a change
/// still running is never forgotten.
actor ChangeMemory {
    /// A device's key counts for its own repeats of the same call only: another's must not give it another's answer.
    struct Key: Hashable {
        private struct DeviceCall: Hashable {
            let device: HostEngine.DeviceID
            let method: String
        }

        private let requestKey: UUID
        private let deviceCall: DeviceCall?

        init(_ requestKey: UUID, of method: String, from peer: HostEngine.Peer) {
            self.requestKey = requestKey
            deviceCall = peer.device.map { DeviceCall(device: $0, method: method) }
        }
    }

    private var entries: [Key: Entry] = [:]
    private let lifetime: Duration
    private let now: @Sendable () -> ContinuousClock.Instant

    init(
        lifetime: Duration = RequestKeyMemory.lifetime,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.lifetime = lifetime
        self.now = now
    }

    /// The outcome of the change `key` names: run now by `run`, or the one its first run had.
    func outcome(of key: Key, run: @escaping @Sendable () async -> CallOutcome) async -> CallOutcome {
        forgetOld()
        if let entry = entries[key] {
            waiting += 1
            defer { waiting -= 1 }
            return await entry.run.value
        }
        let task = Task {
            let outcome = await run()
            self.finished(key)
            return outcome
        }
        entries[key] = Entry(run: task)
        return await task.value
    }

    /// How many outcomes it keeps, finished or not.
    var count: Int { entries.count }

    /// How many repeats wait for a run still going.
    private(set) var waiting = 0

    private func finished(_ key: Key) {
        entries[key]?.readyAt = now()
    }

    private func forgetOld() {
        let now = now()
        entries = entries.filter { _, entry in
            guard let readyAt = entry.readyAt else { return true }
            return now - readyAt < lifetime
        }
    }

    private struct Entry {
        let run: Task<CallOutcome, Never>
        var readyAt: ContinuousClock.Instant?
    }
}

/// What a call came to, ready to send on any connection.
enum CallOutcome: Sendable {
    case value(any Codable & Sendable)
    /// The result's JSON, for a stream.
    case streamed([UInt8])
    /// A stream that stays open, written by its run.
    case live(@Sendable (LiveStream) async -> Void)
    case failure(RPCErrorObject)
}

extension CallOutcome {
    /// Whether the call did what it was asked.
    var succeeded: Bool {
        if case .failure = self { false } else { true }
    }
}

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
/// on. An outcome is forgotten `RequestKeyMemory.lifetime` after it was ready, a device's also for its newer ones;
/// a change still running is never forgotten while its device is paired.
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

        var device: HostEngine.DeviceID? { deviceCall?.device }
    }

    private var entries: [Key: Entry] = [:]
    private var nextNumber = 0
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
    func outcome(of key: Key, run: @escaping @Sendable () async -> CallOutcome?) async -> CallOutcome? {
        forgetOld()
        while let entry = entries[key] {
            waiting += 1
            let outcome = await entry.run.value
            waiting -= 1
            if let outcome { return outcome }
        }
        guard makeRoom(for: key) else { return .failure(RPCErrorObject(.refused(.tooMuchAtOnce))) }
        let number = nextNumber
        nextNumber += 1
        let task = Task {
            let outcome = await run()
            self.finished(key, number, isKept: outcome != nil)
            return outcome
        }
        entries[key] = Entry(number: number, run: task)
        return await task.value
    }

    func forget(_ device: HostEngine.DeviceID) {
        entries = entries.filter { $0.key.device != device }
    }

    /// How many outcomes it keeps, finished or not.
    var count: Int { entries.count }

    /// How many repeats wait for a run still going.
    private(set) var waiting = 0

    private func finished(_ key: Key, _ number: Int, isKept: Bool) {
        // Forgotten meanwhile, it may have given way to another run of the same key.
        guard entries[key]?.number == number else { return }
        if isKept { entries[key]?.readyAt = now() } else { entries[key] = nil }
    }

    private func makeRoom(for key: Key) -> Bool {
        guard let device = key.device else { return true }
        let own = entries.filter { $0.key.device == device }
        guard own.count >= DeviceRights.mostKeptChanges else { return true }
        let finished = own.filter { $0.value.readyAt != nil }
        guard let oldest = finished.min(by: { $0.value.number < $1.value.number }) else { return false }
        entries[oldest.key] = nil
        return true
    }

    private func forgetOld() {
        let now = now()
        entries = entries.filter { _, entry in
            guard let readyAt = entry.readyAt else { return true }
            return now - readyAt < lifetime
        }
    }

    private struct Entry {
        let number: Int
        let run: Task<CallOutcome?, Never>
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

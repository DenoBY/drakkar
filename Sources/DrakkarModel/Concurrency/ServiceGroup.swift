/// Work that runs until its owner stops, the app at its quit or a host's daemon, where a ``ServiceGroup`` stops it in
/// its place in the group's order.
///
/// Modelled on swift-service-lifecycle's `Service` without its `run()`: each service starts where its owner needs it;
/// only the stop is in one place.
package protocol Service: Sendable {
    /// Ends the work; what it still had to write has landed when it returns.
    func stop() async
}

/// The services of an owner in the order they stop: the app's at its quit, a host engine's and its daemon's.
package struct ServiceGroup: Sendable {
    /// How long the group waits for a service's stop.
    package enum Wait: Sendable, Hashable {
        /// To its end, however long it takes: a write of the user's data, which a cut would lose.
        case toEnd
        /// At most this long; then the stop is cancelled and the next one starts.
        case within(Duration)

        /// The wait for a stop of the owner's own work, such as its tasks.
        package static let ownWork = Wait.within(.seconds(2))
        /// The wait for a stop of processes, connections or a machine, or for work under way to end.
        package static let processes = Wait.within(.seconds(10))
    }

    /// One service of the group.
    package struct Entry: Sendable {
        /// What the log calls it, in Drakkar's own words.
        package let name: String
        package let wait: Wait
        package let service: any Service

        package init(_ name: String, waits wait: Wait, _ service: any Service) {
            self.name = name
            self.wait = wait
            self.service = service
        }

        /// An entry whose stop is `stop`, for work that is no service of its own.
        package init(_ name: String, waits wait: Wait, stop: @escaping @Sendable () async -> Void) {
            self.init(name, waits: wait, StopWork(work: stop))
        }
    }

    package let entries: [Entry]
    private let log: DrakkarLog

    package init(_ entries: [Entry], log: DrakkarLog = DrakkarLog(.app)) {
        self.entries = entries
        self.log = log
    }

    /// Stops the services one after another, in order: one that waits to its end is awaited however long it takes;
    /// one that outlasts its limit is cancelled and logged, and the next starts.
    package func stop() async {
        for entry in entries {
            let service = entry.service
            switch entry.wait {
            case .toEnd:
                await service.stop()
            case .within(let limit):
                let stopped = await TimeLimit.run(within: limit) { () async -> Bool in
                    await service.stop()
                    return true
                }
                if stopped == nil { log.error("The stop of \(entry.name) was cancelled after \(limit)") }
            }
        }
    }
}

private struct StopWork: Service {
    let work: @Sendable () async -> Void

    func stop() async {
        await work()
    }
}

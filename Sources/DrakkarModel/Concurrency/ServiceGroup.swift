/// Work that runs until its program quits, where a ``ServiceGroup`` stops it in its place in the group's order.
///
/// Modelled on swift-service-lifecycle's `Service` without its `run()`: each service starts where its owner needs it;
/// only the quit is in one place.
package protocol Service: Sendable {
    /// Ends the work; what it still had to write has landed when it returns.
    func stop() async
}

/// The services of a program in the order they stop at its quit, each within a time limit of its own.
package struct ServiceGroup: Sendable {
    /// One service of the group.
    package struct Entry: Sendable {
        /// What the log calls it, in Drakkar's own words.
        package let name: String
        /// How long its stop may take before the next one starts.
        package let limit: Duration
        package let service: any Service

        package init(_ name: String, within limit: Duration, _ service: any Service) {
            self.name = name
            self.limit = limit
            self.service = service
        }

        /// An entry whose stop is `stop`, for work that is no service of its own.
        package init(_ name: String, within limit: Duration, stop: @escaping @Sendable () async -> Void) {
            self.init(name, within: limit, StopWork(work: stop))
        }
    }

    package let entries: [Entry]
    private let log: DrakkarLog

    package init(_ entries: [Entry], log: DrakkarLog = DrakkarLog(.app)) {
        self.entries = entries
        self.log = log
    }

    /// Stops the services one after another, in order; one that outlasts its limit is logged, and the next starts.
    package func stop() async {
        for entry in entries {
            let service = entry.service
            let stopped = await TimeLimit.run(within: entry.limit) { () async -> Bool in
                await service.stop()
                return true
            }
            if stopped == nil { log.error("Quit stopped waiting for \(entry.name) after \(entry.limit)") }
        }
    }
}

private struct StopWork: Service {
    let work: @Sendable () async -> Void

    func stop() async {
        await work()
    }
}

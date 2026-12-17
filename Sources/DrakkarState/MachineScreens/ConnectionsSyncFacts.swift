import DrakkarCore

/// Where the connections go: this Mac is the source, every machine with Sync connections on gets them all.
package struct ConnectionsSyncFacts: Hashable, Sendable {
    /// A machine the connections go to.
    package struct Target: Hashable, Sendable {
        package var machine: String
        /// Offline since a time as the user reads it: it gets the changes when it connects.
        package var offlineSince: String?
        /// Its host id, which an SSH connection's key path there goes by; `nil` before its host first answered.
        package var hostId: String?

        package init(_ machine: String, offlineSince: String? = nil, hostId: String? = nil) {
            self.machine = machine
            self.offlineSince = offlineSince
            self.hostId = hostId
        }
    }

    /// A sync that did not reach a machine.
    package struct Failure: Hashable, Sendable {
        package var machine: String
        /// `connection dropped at 14:20`.
        package var reason: String

        package init(machine: String, reason: String) {
            self.machine = machine
            self.reason = reason
        }
    }

    /// A connection of a project's folder a machine does not get, as the project has no place there.
    package struct LeftOut: Hashable, Sendable {
        package var machine: String
        package var connection: String
        /// The project's name.
        package var project: String

        package init(machine: String, connection: String, project: String) {
            self.machine = machine
            self.connection = connection
            self.project = project
        }

    }

    package var targets: [Target]
    package var failure: Failure?
    /// The connections each machine does not get, in the machines' order.
    package var leftOut: [LeftOut]

    package init(targets: [Target], failure: Failure? = nil, leftOut: [LeftOut] = []) {
        self.targets = targets
        self.failure = failure
        self.leftOut = leftOut
    }

    /// The line shows while the connections go somewhere or a sync failed.
    package var isShown: Bool { !targets.isEmpty || failure != nil }

    /// `Synced to dev-1, dev-2, home-server (offline)`: the words before Manage, each offline machine marked.
    package var parts: [(text: String, isMuted: Bool)] {
        var parts: [(String, Bool)] = [("Synced to ", false)]
        for (index, target) in targets.enumerated() {
            if index > 0 { parts.append((", ", false)) }
            parts.append((target.machine, false))
            if target.offlineSince != nil {
                parts.append((" (offline)", true))
            }
        }
        return parts
    }

    /// The tooltip of the line: the offline machines and when they get the changes.
    package var tip: String? {
        let tips = targets.compactMap { target in
            target.offlineSince.map { "\(target.machine): offline since \($0) — gets the changes when it connects" }
        }
        return tips.isEmpty ? nil : tips.joined(separator: "\n")
    }
}

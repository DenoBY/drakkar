// The calls only a host that runs as a daemon of its own answers: a server's `drakkar-host daemon`, not the
// host inside the app.

extension RPCMethod where Params == HandoverParams, Result == Empty {
    /// Asks the daemon to give way to a newer one.
    ///
    /// It lets go of its socket and hook port, stops taking connections and ends once the caller hangs up. Its
    /// sessions keep running for the newer daemon.
    package static var handover: Self { Self("host.handover", changesState: true) }
}

extension RPCMethod where Params == HostShutdownParams, Result == Empty {
    /// Stops the daemon; refused with `busy(sessionsRunning)` while a session runs, unless it ends them first.
    package static var shutdown: Self { Self("host.shutdown", changesState: true) }
}

/// The params of `host.shutdown`.
package struct HostShutdownParams: Codable, Hashable, Sendable {
    /// Whether the daemon first ends its sessions and automation runs, and stays off at the machine's next start.
    ///
    /// Remove machine with Stop drakkar-host asks it: the agents and shells end with the host. Without it a running
    /// session refuses the stop.
    package var endingSessions: Bool

    package init(endingSessions: Bool = false) {
        self.endingSessions = endingSessions
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        endingSessions = try container.decodeIfPresent(Bool.self, forKey: .endingSessions) ?? false
    }
}

/// The params of `host.handover`.
package struct HandoverParams: Codable, Hashable, Sendable {
    /// The build of the daemon that takes over.
    package var build: String

    package init(build: String) {
        self.build = build
    }
}

extension HostError.BusyReason {
    /// A session of the host, an agent or a shell, still runs.
    package static let sessionsRunning = HostError.BusyReason(rawValue: "sessionsRunning")
}

extension HostError.RefusalReason {
    /// The host runs inside the app, not as a daemon of its own: it neither hands over nor stops on a call.
    package static let notADaemon = HostError.RefusalReason(rawValue: "notADaemon")
    /// The daemon is already giving way to another or stopping.
    package static let stopping = HostError.RefusalReason(rawValue: "stopping")
}

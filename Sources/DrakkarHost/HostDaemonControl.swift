import DrakkarProtocol

/// What only a host that runs as a daemon of its own does, such as a server's `drakkar-host daemon`.
///
/// It gives way to a newer daemon and stops. The host inside the app has none, and refuses both calls.
package protocol HostDaemonControl: Sendable {
    func isTakingOver(_ pid: Int32) async -> Bool

    /// Lets go of what a newer daemon takes over, the daemon's socket and hook port, and stops taking
    /// connections; sessions keep running.
    ///
    /// - Parameter build: The build of the daemon that takes over.
    /// - Throws: `refused(.stopping)` when the daemon already gives way or stops.
    func handOver(to build: String) async throws(HostError)

    /// Lets go of the same as `handOver(to:)`, for no daemon after this one.
    ///
    /// - Parameter endingSessions: Whether it ends its sessions and automation runs first and stays off with the
    ///   machine's next start, as Remove machine with Stop drakkar-host; without it a running session refuses.
    /// - Throws: `busy(.sessionsRunning)` while a session runs and `endingSessions` is false; `refused(.stopping)`
    ///   when the daemon already gives way or stops.
    func shutDown(endingSessions: Bool) async throws(HostError)

    /// Ends the process, once the caller of `handOver(to:)` or `shutDown(endingSessions:)` has its answer.
    func exit() async
}

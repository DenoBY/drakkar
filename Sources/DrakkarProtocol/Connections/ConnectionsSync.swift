import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The Mac's connections as the machines that sync them keep them: the allowed connections and their secrets'
/// values.
package struct ConnectionsSource: Sendable, Hashable {
    package var connections: [SyncedConnection]
    /// The values of the connections' secrets, by key.
    package var secrets: [SecretKey: String]

    package init(connections: [SyncedConnection], secrets: [SecretKey: String]) {
        self.connections = connections
        self.secrets = secrets
    }

    /// No connections: what a machine keeps once its sync is turned off.
    package static let none = ConnectionsSource(connections: [], secrets: [:])
}

/// What a sync changed on a machine.
package struct ConnectionsSyncReport: Sendable, Hashable {
    /// The connections it kept anew or in place of another version.
    package var put: [String] = []
    /// The connections it removed.
    package var removed: [String] = []
    /// The secrets whose values it kept.
    package var secretsPut: [SecretKey] = []
    /// The secrets whose values it removed.
    package var secretsRemoved: [SecretKey] = []

    package init() {}

    /// True when the machine already held the source.
    package var isEmpty: Bool { put.isEmpty && removed.isEmpty && secretsPut.isEmpty && secretsRemoved.isEmpty }
}

/// Brings the copies of the Mac's connections on machines to what the Mac holds: every change reaches each machine
/// that syncs them, a removal too.
///
/// Nothing is kept between runs: each run compares the machine's copy with the source, so a machine that was away
/// catches up on its next run, its removed connections removed then. A run cut short is finished by the next.
package enum ConnectionsSync {
    /// Brings one machine's copy to `source`.
    ///
    /// - Returns: What changed on the machine.
    /// - Throws: `HostError`; what was done before it stays.
    @discardableResult
    package static func bring(_ host: HostConnections, to source: ConnectionsSource) async throws(HostError)
        -> ConnectionsSyncReport
    {
        var report = ConnectionsSyncReport()
        let kept = Dictionary(try await host.list().map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let wanted = Set(source.connections.map(\.name))
        let gone = kept.keys.filter { !wanted.contains($0) }.sorted()
        if !gone.isEmpty {
            try await host.delete(gone)
            report.removed = gone
        }
        for connection in source.connections.sorted(by: { $0.name < $1.name }) where kept[connection.name] != connection
        {
            try await host.put(connection)
            report.put.append(connection.name)
        }
        let stamps = Dictionary(
            try await host.secrets().map { ($0.key, $0.stamp) },
            uniquingKeysWith: { first, _ in first }
        )
        let unwanted = stamps.keys.filter { source.secrets[$0] == nil }.sorted()
        if !unwanted.isEmpty {
            try await host.deleteSecrets(unwanted)
            report.secretsRemoved = unwanted
        }
        for (key, value) in source.secrets.sorted(by: { $0.key < $1.key }) {
            if let stamp = stamps[key], SecretStamp.matches(stamp, value) { continue }
            try await host.putSecret(key, value: value, stamp: SecretStamp.make(of: value))
            report.secretsPut.append(key)
        }
        return report
    }

    /// Brings every machine's copy to `source` at once.
    ///
    /// - Parameters:
    ///   - hosts: The machines whose user agreed to sync connections to them.
    ///   - source: What the Mac holds.
    /// - Returns: The error of each machine not brought up to date, in the order of `hosts`; `nil` for one that is.
    package static func bring(_ hosts: [HostConnections], to source: ConnectionsSource) async -> [HostError?] {
        await withTaskGroup(of: (Int, HostError?).self) { group in
            for (index, host) in hosts.enumerated() {
                group.addTask {
                    do throws(HostError) {
                        try await bring(host, to: source)
                        return (index, nil)
                    } catch {
                        return (index, error)
                    }
                }
            }
            var failures = [HostError?](repeating: nil, count: hosts.count)
            for await (index, failure) in group { failures[index] = failure }
            return failures
        }
    }
}

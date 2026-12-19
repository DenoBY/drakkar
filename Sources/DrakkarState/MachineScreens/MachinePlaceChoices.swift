import Foundation

/// A line of a project's menu that puts it on a server or takes it off one.
package enum MachinePlaceChoice: Hashable, Sendable {
    /// Add to <machine>…; off while the server is out of reach.
    case addTo(machine: String, isEnabled: Bool)
    /// Remove from <machine>…; off while the server is out of reach, or while the project lives only there.
    case removeFrom(machine: String, isEnabled: Bool)
    /// Why the lines above are off, greyed under them: `home is offline since 14:02`.
    case reason(String)
}

extension MachinesModel {
    /// The lines of a project's menu that put it on a server or take it off one.
    ///
    /// Add to <machine>… for each server without its place, Remove from <machine>… for each of `removable`; those of
    /// a server out of reach off, the reason under them once. A project that lives only on servers keeps its only
    /// place: its Remove from is off, and why. Empty while there are no servers.
    ///
    /// - Parameters:
    ///   - root: The project's root on this Mac.
    ///   - removable: The servers whose place of it the menu may remove.
    /// - Returns: The lines on, then those off, then the reasons.
    package func placeChoices(forProjectAt root: URL, removable: [String]) -> [MachinePlaceChoice] {
        guard hasServers else { return [] }
        let placed = Set(serverPlaces(of: root).map(\.machine.name)).union(removable)
        var live: [MachinePlaceChoice] = []
        var greyed: [MachinePlaceChoice] = []
        var away: [MachineSummary] = []
        var lonelyReason: MachinePlaceChoice?
        func add(_ choice: (Bool) -> MachinePlaceChoice, of server: MachineSummary) {
            guard !server.health.isReachable else {
                live.append(choice(true))
                return
            }
            greyed.append(choice(false))
            if !away.contains(server) { away.append(server) }
        }
        for server in servers where !placed.contains(server.name) {
            add({ .addTo(machine: server.name, isEnabled: $0) }, of: server)
        }
        let lonely = serverOnly[root.standardizedFileURL]
        for name in removable {
            guard let server = machine(named: name), server.kind == .server else { continue }
            if let lonely, lonely.machine == name {
                guard serverPlaces(of: root).count == 1 else { continue }
                greyed.append(.removeFrom(machine: name, isEnabled: false))
                lonelyReason = .reason("\(lonely.name) lives only on \(name)")
                continue
            }
            add({ .removeFrom(machine: name, isEnabled: $0) }, of: server)
        }
        let reasons = away.map { MachinePlaceChoice.reason("\($0.name) is \($0.health.word)") }
        return live + greyed + (lonelyReason.map { [$0] } ?? []) + reasons
    }
}

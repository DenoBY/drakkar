import DrakkarState
import Foundation

extension MachinesModel {
    /// The items of a project's menu that put it on a server or take it off one.
    ///
    /// Add to <machine>… for each server without its place, Remove from <machine>… for each of `removable`; those of a
    /// server out of reach greyed, the reason under them. Empty while there are no servers.
    ///
    /// - Parameters:
    ///   - root: The project's root on this Mac.
    ///   - removable: The servers whose place of it the menu may remove.
    /// - Returns: The items, without dividers around them.
    package func placeEntries(forProjectAt root: URL, removable: [String]) -> [MenuEntry] {
        guard hasServers else { return [] }
        let placed = Set(serverPlaces(of: root).map(\.machine.name)).union(removable)
        var live: [MenuEntry] = []
        var greyed: [MenuEntry] = []
        var away: [MachineSummary] = []
        var lonelyReason: MenuEntry?
        func add(_ item: MenuItem, of server: MachineSummary) {
            guard !server.health.isReachable else {
                live.append(.item(item))
                return
            }
            var item = item
            item.isEnabled = false
            greyed.append(.item(item))
            if !away.contains(server) { away.append(server) }
        }
        for server in servers where !placed.contains(server.name) {
            add(
                MenuItem("Add to \(server.name)…", icon: .plus) { [weak self] in
                    self?.perform(.addTo(project: root, machine: server.name))
                },
                of: server
            )
        }
        // The root of a project that lives only on servers is not taken away: its only place shows Remove from grey,
        // and why.
        let lonely = serverOnly[root.standardizedFileURL]
        for name in removable {
            guard let server = machine(named: name), server.kind == .server else { continue }
            if let lonely, lonely.machine == name {
                guard serverPlaces(of: root).count == 1 else { continue }
                var item = MenuItem("Remove from \(name)…", icon: .trash)
                item.isEnabled = false
                greyed.append(.item(item))
                var reason = MenuItem("\(lonely.name) lives only on \(name)")
                reason.isEnabled = false
                reason.disabledColor = Theme.Color.textMuted
                lonelyReason = .item(reason)
                continue
            }
            add(
                MenuItem("Remove from \(name)…", icon: .trash) { [weak self] in
                    self?.perform(.removeFrom(project: root, machine: name))
                },
                of: server
            )
        }
        let reasons: [MenuEntry] = away.map { server in
            var reason = MenuItem("\(server.name) is \(server.health.word)")
            reason.isEnabled = false
            reason.disabledColor = Theme.Color.textMuted
            return .item(reason)
        }
        return live + greyed + (lonelyReason.map { [$0] } ?? []) + reasons
    }
}

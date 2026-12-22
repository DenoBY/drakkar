import DrakkarCore
import DrakkarModel
import DrakkarServices
import Observation

/// What the MCP servers of connections offer, each listed once, for an automation's Tools.
@Observable
package final class ConnectionListings {
    /// How listing each MCP server's tools last went, for an automation's Tools tab; `.connecting` while it runs.
    package private(set) var statuses: [String: MCPServerStatus] = [:]
    /// The tools each server last listed, to a test or to Tools; they stay while a later one fails.
    package private(set) var tools: [String: [MCPTool]] = [:]

    @ObservationIgnored weak var list: (any ConnectionList)?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    /// The MCP servers whose tools were listed since the app started, which ``listOnce()`` leaves alone.
    @ObservationIgnored private var listed: Set<String> = []

    init(services: AutomationServices?) {
        self.services = services
    }

    /// Lists once every MCP server's tools, which are what an automation's Tools can turn on.
    ///
    /// SSH offers its tool unasked. It is no test: a card shows only what the user's own test found.
    package func listOnce() {
        guard let services, let list else { return }
        for entry in list.snapshot.entries where !listed.contains(entry.name) && checks[entry.name] == nil {
            switch entry.allowed?.kind {
            case .mcpStdio, .mcpHTTP: break
            case .ssh, .secret, nil: continue
            }
            let name = entry.name
            listed.insert(name)
            let updates = services.connections.statuses(ofConnectionNamed: name, client: services.client)
            checks[name] = Task { [weak self] in
                for await status in updates {
                    // A cancelled listing may still get what was on its way.
                    guard !Task.isCancelled else { return }
                    self?.note(status, of: name)
                }
                // A cancelled listing's place may be another's by now.
                guard !Task.isCancelled else { return }
                self?.checks[name] = nil
            }
        }
    }

    /// Takes how listing the tools of the connection `name` went, or what a test of it listed.
    func note(_ status: MCPServerStatus, of name: String) {
        statuses[name] = status
        if case .connected(let listed) = status { tools[name] = listed }
    }

    /// Shows `status` as if a listing had ended, for a screen of a state no server can be asked for.
    package func show(_ status: MCPServerStatus, of name: String) {
        note(status, of: name)
    }

    /// Forgets the listing of a deleted connection: one under way would write the status of a name that is gone.
    func forget(_ name: String) {
        checks.removeValue(forKey: name)?.cancel()
        statuses[name] = nil
        tools[name] = nil
        listed.remove(name)
    }

    func rename(_ name: String, to newName: String) {
        checks.removeValue(forKey: name)?.cancel()
        listed.remove(name)
        // A listing that ended carries over. One stopped here will never report, so the new name is still to be
        // listed.
        if let status = statuses.removeValue(forKey: name), status != .connecting {
            statuses[newName] = status
            listed.insert(newName)
        }
        if let offered = tools.removeValue(forKey: name) { tools[newName] = offered }
    }

    func stop() {
        checks.values.forEach { $0.cancel() }
        checks = [:]
    }
}

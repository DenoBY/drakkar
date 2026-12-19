import DrakkarModel
import Foundation

extension Connection {
    /// Reads the `mcpServers` block people paste from a server's README, names folded to Latin
    /// (``parseMCPServers(_:folding:)``).
    package static func parseMCPServers(_ text: String) throws(ConnectionConfigError) -> [Connection] {
        try parseMCPServers(text, folding: FlowSlug.folded)
    }

    /// Makes an SSH connection, its name folded to Latin
    /// (``ssh(name:host:port:user:key:machineKeys:folding:)``).
    package static func ssh(
        name: String,
        host: String,
        port: Int = 22,
        user: String,
        key: SSHServer.Key,
        machineKeys: [String: String] = [:]
    ) throws(ConnectionConfigError) -> Connection {
        try ssh(
            name: name,
            host: host,
            port: port,
            user: user,
            key: key,
            machineKeys: machineKeys,
            folding: FlowSlug.folded
        )
    }
}

extension ConnectionFolder {
    /// Returns the name a folder takes for what was typed, folded to Latin, `nil` for one that is blank.
    package static func cleanName(_ name: String) -> String? {
        cleanName(name, folding: FlowSlug.folded)
    }
}

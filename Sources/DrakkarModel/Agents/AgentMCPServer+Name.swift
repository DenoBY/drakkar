extension AgentMCPServer {
    /// `primrose.landing` is `primrose_landing` in an agent's settings and in a tool's name.
    package static func namePart(_ name: String) -> String {
        let allowed = ScalarSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return String(String.UnicodeScalarView(name.unicodeScalars.map { allowed.contains($0) ? $0 : "_" }))
    }

    package static func names(of servers: some Sequence<String>) -> [String: String] {
        // Sorted, so that names a run refuses to hold together still read back the same way each time.
        Dictionary(servers.sorted().map { (namePart($0), $0) }) { first, _ in first }
    }

    package static func byNamePart(_ servers: [AgentMCPServer], agent: String) throws(MCPServerNameClash)
        -> [String: AgentMCPServer]
    {
        var named: [String: AgentMCPServer] = [:]
        for server in servers {
            let key = namePart(server.name)
            if let other = named[key] {
                throw MCPServerNameClash(names: [other.name, server.name], spelled: key, agent: agent)
            }
            named[key] = server
        }
        return named
    }
}

package struct MCPServerNameClash: Error, UserFacingError, CustomStringConvertible {
    package var names: [String]
    package var spelled: String
    package var agent: String

    package var description: String {
        "\(names.joined(separator: " and ")) are both \(spelled) for \(agent): rename one of them."
    }
}

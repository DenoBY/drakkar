/// How the Mac reaches a server: a `Host` of `~/.ssh/config` or an address, and the key file the
/// user chose for this machine.
///
/// The chosen key file is the machine's own setting: `~/.ssh/config` is never changed.
package struct SSHTarget: Sendable, Hashable {
    /// A `Host` of `~/.ssh/config`, a host name or an address.
    package let host: String
    /// The login name; `nil` leaves it to `~/.ssh/config` and the local user name.
    package let user: String?
    /// The port; `nil` leaves it to `~/.ssh/config` and 22.
    package let port: Int?
    /// The key file chosen with "Use another key file…": the only key ssh offers this machine.
    package let identityFile: String?

    /// Creates a target from its parts.
    ///
    /// - Throws: `SSHTargetError` for a part ssh would read as an option or split.
    package init(host: String, user: String? = nil, port: Int? = nil, identityFile: String? = nil)
        throws(SSHTargetError)
    {
        guard Self.isWord(host) else { throw .invalidHost(host) }
        if let user, !Self.isWord(user) { throw .invalidUser(user) }
        if let port, !(1...65535).contains(port) { throw .invalidPort(String(port)) }
        // ssh expands `${NAME}` in key file paths and has no escape for it.
        if let identityFile,
            identityFile.isEmpty || identityFile.contains(where: \.isNewline) || identityFile.contains("${")
        {
            throw .invalidIdentityFile
        }
        self.host = host
        self.user = user
        self.port = port
        self.identityFile = identityFile
    }

    /// Parses what the user typed: `host`, `user@host`, `host:port`, `user@[v6 address]:port`.
    ///
    /// - Throws: `SSHTargetError` for an address that has no host or a part ssh would misread.
    package init(address: String) throws(SSHTargetError) {
        var rest = Substring(address.trimmingWhitespace)
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }
        var port: Int?
        if rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { throw .invalidHost(String(rest)) }
            let after = rest[rest.index(after: close)...]
            if after.hasPrefix(":") {
                guard let number = Int(after.dropFirst()) else { throw .invalidPort(String(after.dropFirst())) }
                port = number
            } else if !after.isEmpty {
                throw .invalidHost(String(rest))
            }
            rest = rest[rest.index(after: rest.startIndex)..<close]
        } else if let colon = rest.firstIndex(of: ":"), rest[rest.index(after: colon)...].allSatisfy(\.isNumber) {
            // One colon followed by digits is a port; more colons are an IPv6 address without brackets.
            guard rest.filter({ $0 == ":" }).count == 1 else { throw .invalidHost(String(rest)) }
            guard let number = Int(rest[rest.index(after: colon)...]) else { throw .invalidPort("") }
            port = number
            rest = rest[..<colon]
        }
        try self.init(host: String(rest), user: user, port: port)
    }

    /// Whether ssh takes `text` as one argument that is not an option.
    private static func isWord(_ text: String) -> Bool {
        !text.isEmpty && !text.hasPrefix("-")
            && !text.unicodeScalars.contains { $0.properties.isWhitespace || $0.value < 0x20 || $0.value == 0x7F }
    }
}

/// What is wrong with a server's address.
package enum SSHTargetError: Error, Sendable, Hashable {
    case invalidHost(String)
    case invalidUser(String)
    case invalidPort(String)
    case invalidIdentityFile
}

extension String {
    var trimmingWhitespace: Substring {
        let start = firstIndex { !$0.isWhitespace } ?? endIndex
        let end = lastIndex { !$0.isWhitespace }.map(index(after:)) ?? start
        return self[start..<end]
    }
}

/// What ssh will use for a target after `~/.ssh/config`, as `ssh -G` prints it.
///
/// `ssh -G` applies the config the way a connection would (`Host`, `Match`, `Include`) without
/// connecting, so a host of the user's config needs no parser of Drakkar's own.
package struct ResolvedSSHConfig: Sendable, Hashable {
    /// The host name ssh connects to.
    package var hostName: String
    package var user: String
    package var port: Int
    /// The control socket of the user's own master; `nil` when the config has none.
    package var controlPath: String?
    /// The config's connect timeout in seconds; `nil` when it sets none.
    package var connectTimeout: Int?
    /// The jump hosts, as the config names them; `nil` when there are none.
    package var proxyJump: String?
    /// The command ssh reaches the server through, as the config has it; `nil` when there is none.
    package var proxyCommand: String?
    package var identityFiles: [String]

    /// Reads the output of `ssh -G`.
    ///
    /// `nil` for output without a host name, which `ssh -G` always prints.
    ///
    /// - Parameter output: One `keyword value` per line, keywords in lower case.
    package init?(parsing output: String) {
        var values: [Substring: Substring] = [:]
        var identityFiles: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            guard let space = line.firstIndex(of: " ") else { continue }
            let key = line[..<space]
            let value = line[line.index(after: space)...]
            if key == "identityfile" {
                identityFiles.append(String(value))
            } else if values[key] == nil {
                values[key] = value
            }
        }
        guard let hostName = values["hostname"] else { return nil }
        self.hostName = String(hostName)
        user = values["user"].map(String.init) ?? ""
        port = values["port"].flatMap { Int($0) } ?? 22
        controlPath = values["controlpath"].flatMap { $0 == "none" ? nil : String($0) }
        connectTimeout = values["connecttimeout"].flatMap { Int($0) }
        proxyJump = values["proxyjump"].flatMap { $0 == "none" ? nil : String($0) }
        proxyCommand = values["proxycommand"].flatMap { $0 == "none" ? nil : String($0) }
        self.identityFiles = identityFiles
    }
}

import Foundation

/// The hosts of the user's ssh config that Connect a server offers: each `Host` name without a pattern, as ssh
/// resolves it.
///
/// The file is only read: Drakkar never writes the user's ssh config.
package enum SSHConfigHosts {
    /// A host of the config.
    package struct Host: Sendable, Hashable {
        /// The `Host` name.
        package var name: String
        /// `user@host` ssh connects to.
        package var address: String
        /// The port ssh connects to: the config's, which stays the config's to change.
        package var port: Int
        /// The jump host, when it goes through one.
        package var jump: String?

        package init(name: String, address: String, port: Int = 22, jump: String? = nil) {
            self.name = name
            self.address = address
            self.port = port
            self.jump = jump
        }
    }

    /// The hosts of the config file ssh reads, as `ssh -G` resolves each; one that does not resolve is left out.
    ///
    /// - Parameter options: The ssh program and the config file; `nil` config reads `~/.ssh/config`.
    /// - Returns: The hosts in the file's order.
    package static func read(_ options: SSHOptions = SSHOptions()) async -> [Host] {
        let file = options.configFile ?? NSHomeDirectory() + "/.ssh/config"
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        let names = names(in: text)
        return await withTaskGroup(of: (Int, Host?).self) { group in
            var hosts: [(Int, Host)] = []
            // A few at a time: a config of many hosts would start an ssh for each at once.
            for (index, name) in names.enumerated() {
                if index >= Self.resolvedAtOnce, let (done, host) = await group.next(), let host {
                    hosts.append((done, host))
                }
                group.addTask { (index, await resolve(name, options)) }
            }
            for await (index, host) in group {
                if let host { hosts.append((index, host)) }
            }
            return hosts.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// How many `ssh -G` run at once.
    static let resolvedAtOnce = 8

    /// The `Host` names of a config, in order and each once: the patterns (`*`, `?`, `!`) are not hosts.
    ///
    /// - Parameter text: The config file.
    /// - Returns: The names.
    package static func names(in text: String) -> [String] {
        var names: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
            guard let keyword = words.first, keyword.lowercased() == "host" else { continue }
            for word in words.dropFirst() {
                if word.hasPrefix("#") { break }
                let name = String(word).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                guard !name.isEmpty, !name.contains(where: { "*?!".contains($0) }), !names.contains(name) else {
                    continue
                }
                names.append(name)
            }
        }
        return names
    }

    private static func resolve(_ name: String, _ options: SSHOptions) async -> Host? {
        guard let target = try? SSHTarget(host: name),
            let run = try? await SSHConnection.run(options.executable, SSHArguments.resolve(target, options)),
            run.status == 0, let resolved = ResolvedSSHConfig(parsing: run.output)
        else { return nil }
        let address = resolved.user.isEmpty ? resolved.hostName : "\(resolved.user)@\(resolved.hostName)"
        return Host(name: name, address: address, port: resolved.port, jump: resolved.proxyJump)
    }
}

import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a server's host keeps the Claude Code it installs for its agents, apart from the user's own.
///
/// ```
/// <claude>/versions/<v>/<platform>/claude  the versions installed, by platform: machines of one HOME may differ
/// <claude>/marks/<v>-<platform>@<machine>  touched while a machine of the HOME runs that version
/// <claude>/config/               CLAUDE_CONFIG_DIR of the agents: their sign-in, settings, instructions, sessions
/// <claude>/instructions.json     the user's instructions the client sent, path → SHA-256
/// <claude>/settings-carried.json the keys of settings.json the client carried the last time
/// <secrets>/claude-token.json    the token or API key the agents sign in with, 0600
/// <secrets>/claude-proxy.json    the proxy the client gave the agents, its password in, 0600
/// ```
package struct ClaudeSetupFolders: Sendable, Hashable {
    /// `~/.drakkar-host/claude`.
    package var root: URL
    /// `~/.drakkar-host/secrets`, 0700.
    package var secrets: URL
    /// The user's home on the server, the agents' `HOME`.
    package var home: String
    /// The key of this machine among those sharing the home, as its own folder `machines/<key>/` is named.
    package var machine: String

    /// Folders under `root`, the secrets in `secrets`, for the user of `home` on machine `machine`.
    package init(root: URL, secrets: URL, home: String, machine: String) {
        self.root = root
        self.secrets = secrets
        self.home = home
        self.machine = machine
    }

    /// The agents' `CLAUDE_CONFIG_DIR`.
    package var config: URL { root.appending(path: "config", directoryHint: .isDirectory) }
    /// `~/.drakkar-host/scratch`, where the Scratch agent starts its new sessions: the name its folder has in the
    /// Mac's data folder.
    package var scratch: URL {
        root.deletingLastPathComponent().appending(path: "scratch", directoryHint: .isDirectory)
    }
    /// The folder of the installed versions.
    var versions: URL { root.appending(path: "versions", directoryHint: .isDirectory) }
    /// The marks of the versions the machines of the home run.
    var marks: URL { root.appending(path: HostMarks.folder, directoryHint: .isDirectory) }
    /// The binary of `version` for `platform`, such as `linux-arm64`.
    func binary(of version: ClaudeVersion, for platform: String) -> URL {
        versions.appending(path: version.description, directoryHint: .isDirectory)
            .appending(path: platform, directoryHint: .isDirectory)
            .appending(path: "claude", directoryHint: .notDirectory)
    }
    /// The list of the instructions the client sent.
    var instructionsList: URL { root.appending(path: "instructions.json", directoryHint: .notDirectory) }
    /// The keys of `settings.json` the client carried.
    var carriedSettings: URL { root.appending(path: "settings-carried.json", directoryHint: .notDirectory) }
    /// The agents' `settings.json`.
    var settings: URL { config.appending(path: "settings.json", directoryHint: .notDirectory) }
    /// The sign-in the agents get by a variable.
    var token: URL { secrets.appending(path: "claude-token.json", directoryHint: .notDirectory) }
    /// The proxy the client gave the agents.
    var proxy: URL { secrets.appending(path: "claude-proxy.json", directoryHint: .notDirectory) }

    /// The host's own file at `url`, one of the above, of `versions`: version 1, which it does not state, 0600.
    func stored<Content, Versions: DataFileVersions>(_ url: URL, versions: Versions.Type) -> VersionedFile<Content> {
        VersionedFile(url: url, versions: versions, stamp: .implied, mode: 0o600)
    }

    /// The folders of the agents' Claude Code, for its sessions.
    package var claudeFolders: ClaudeFolders { ClaudeFolders(root: config) }
}

/// The environment of the Claude Code a server's host runs, built from nothing: a variable of the server's shell,
/// such as an `ANTHROPIC_API_KEY` in `~/.bashrc`, must not change how the agents sign in or pay.
package enum HostClaudeEnvironment {
    /// The proxy variables taken from the host's own environment when the client gave no proxy.
    static let proxyVariables = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "NO_PROXY", "no_proxy"]
    /// What `PATH` the programs get: the system's folders; the agents add Drakkar's own in front.
    static let systemPath = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    /// Claude Code's own updater writes the user's `~/.local/bin/claude`; the host updates its own versions instead.
    static let noUpdater = "DISABLE_AUTOUPDATER"

    /// The variables of a Claude Code the host runs.
    ///
    /// - Parameters:
    ///   - folders: The host's folders of Claude Code.
    ///   - proxy: The proxy variables to pass, ``proxy(settings:host:)``.
    ///   - signIn: The variable of the sign-in by token or key, `nil` for an account's or none.
    ///   - language: `LANG` of the host, `C.UTF-8` when it has none.
    /// - Returns: The whole environment of the agents' Claude Code.
    package static func variables(
        folders: ClaudeSetupFolders,
        proxy: [String: String],
        signIn: (name: String, value: String)?,
        language: String?
    ) -> [String: String] {
        var variables = proxy
        variables["HOME"] = folders.home
        variables["PATH"] = systemPath
        variables["LANG"] = language ?? "C.UTF-8"
        variables["CLAUDE_CONFIG_DIR"] = folders.config.path(percentEncoded: false)
        variables[noUpdater] = "1"
        if let signIn { variables[signIn.name] = signIn.value }
        // Drakkar's hooks go to 127.0.0.1: a proxy must not take them.
        for name in ["NO_PROXY", "no_proxy"] {
            if let given = variables[name] {
                variables[name] = NoProxy.adding(NoProxy.loopbackHosts, to: [given])
            }
        }
        if variables["NO_PROXY"] == nil {
            variables["NO_PROXY"] = NoProxy.loopbackHosts.joined(separator: ",")
        }
        return variables
    }

    /// The proxy variables: those of the proxy the client gave, else the host's own.
    ///
    /// - Parameters:
    ///   - given: The proxy the client gave (``ClaudeProxy``), `nil` for none.
    ///   - host: The host's environment.
    /// - Returns: The proxy variables to pass, by name.
    static func proxy(given: AgentProxy?, host: [String: String]) -> [String: String] {
        if let given, case let variables = given.variables, !variables.isEmpty { return variables }
        return host.filter { proxyVariables.contains($0.key) }
    }

    /// The proxy variables of the agents' environment: none when the client gave a proxy, which their settings file
    /// carries, else the host's own.
    ///
    /// - Parameters:
    ///   - given: The proxy the client gave, `nil` for none.
    ///   - host: The host's environment.
    /// - Returns: The proxy variables to pass, by name.
    static func agentProxy(given: AgentProxy?, host: [String: String]) -> [String: String] {
        guard given?.variables.isEmpty ?? true else { return [:] }
        return host.filter { proxyVariables.contains($0.key) }
    }
}

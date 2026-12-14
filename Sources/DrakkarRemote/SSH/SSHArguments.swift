/// How Drakkar runs the system ssh: the program, the config and the timings of its own masters.
package struct SSHOptions: Sendable, Hashable {
    /// The system ssh: `~/.ssh/config`, ProxyJump, the agent, 2FA and `known_hosts` come with it.
    package var executable = "/usr/bin/ssh"
    /// A config file read in place of `~/.ssh/config` (`-F`); `nil` reads the user's.
    package var configFile: String?
    /// Seconds a master waits for the server to answer, unless the config sets its own.
    package var connectTimeout = 15
    /// Seconds between keepalives of a master Drakkar starts.
    package var serverAliveInterval = 5
    /// Keepalives a master may miss before it exits: a network gone during sleep ends it, and its
    /// channels with it, instead of leaving a master that answers locally and reaches nothing.
    package var serverAliveCountMax = 3
    /// How long `ssh -G` or `ssh -O` may take: neither connects, so a slow one is stuck.
    package var shortRunLimit: Duration = .seconds(5)
    /// How long a command run without a limit, as an upload, may go without a byte to it or from it: a network that
    /// stopped moving fails it, to be tried again, rather than holding it for good.
    package var idleLimit: Duration = .seconds(60)

    package init() {}
}

/// The argument lists of the ssh runs Drakkar makes; the host always comes after `--`.
enum SSHArguments {
    /// `ssh -G`: the configuration ssh would use, without connecting.
    static func resolve(_ target: SSHTarget, _ options: SSHOptions) -> [String] {
        common(target, options) + ["-G", "--", target.host]
    }

    /// A master of Drakkar's own: in the foreground (`-N`, `ControlPersist=no`, no fork after
    /// sign-in), so Drakkar holds its process and stops it with the machine's link, and on quit.
    ///
    /// Its watcher closes it when the app goes without stopping it (`SSHConnection.watcher(of:ssh:)`).
    static func controlConnection(
        _ target: SSHTarget,
        _ options: SSHOptions,
        controlPath: String,
        resolved: ResolvedSSHConfig
    ) -> [String] {
        var arguments = common(target, options) + ["-N"]
        arguments += option("ControlMaster", "yes") + option("ControlPersist", "no")
        arguments += option("ForkAfterAuthentication", "no")
        arguments += option("ControlPath", quotedPath(controlPath))
        arguments += sessionOptions
        arguments += option("ServerAliveInterval", String(options.serverAliveInterval))
        arguments += option("ServerAliveCountMax", String(options.serverAliveCountMax))
        if resolved.connectTimeout == nil {
            arguments += option("ConnectTimeout", String(options.connectTimeout))
        }
        return arguments + ["--", target.host]
    }

    /// `ssh -O <command>` to a master: `check` or `exit`.
    static func control(_ command: String, _ target: SSHTarget, _ options: SSHOptions, controlPath: String) -> [String]
    {
        common(target, options) + option("ControlPath", quotedPath(controlPath)) + ["-O", command, "--", target.host]
    }

    /// `ssh -O <command>` to a master by its socket alone, with no config: the master needs nothing else, and
    /// the host only fills the command line.
    static func control(_ command: String, controlPath: String) -> [String] {
        ["-F", "/dev/null"] + option("ControlPath", quotedPath(controlPath)) + option("BatchMode", "yes")
            + ["-O", command, "--", "drakkar"]
    }

    /// A channel over a live master that runs `command`, its stdio the transport.
    ///
    /// `BatchMode` keeps a channel whose master is gone from asking for a password itself: prompts
    /// belong to the master, which Drakkar restarts.
    static func channel(
        _ target: SSHTarget,
        _ options: SSHOptions,
        controlPath: String,
        command: RemoteCommand
    ) -> [String] {
        var arguments = common(target, options) + ["-T"]
        arguments += option("ControlMaster", "no") + option("ControlPath", quotedPath(controlPath))
        arguments += option("BatchMode", "yes") + option("RequestTTY", "no")
        // The config may make sessions read nothing or run no command: the channel needs both.
        arguments += option("StdinNull", "no") + option("SessionType", "default")
        arguments += sessionOptions
        return arguments + ["--", target.host, command.line]
    }

    /// What every run shares: the config file, login, port and the machine's own key file.
    private static func common(_ target: SSHTarget, _ options: SSHOptions) -> [String] {
        var arguments: [String] = []
        if let configFile = options.configFile { arguments += ["-F", configFile] }
        if let user = target.user { arguments += ["-l", user] }
        if let port = target.port { arguments += ["-p", String(port)] }
        if let identityFile = target.identityFile {
            // The key the user chose is the only one offered: an agent full of keys would use up
            // the server's attempts first.
            arguments += ["-i", escapedPercent(identityFile)] + option("IdentitiesOnly", "yes")
        }
        return arguments
    }

    /// No forwarding of the agent, X11 or the config's ports, and no `RemoteCommand` of the config:
    /// the channel runs Drakkar's command and nothing else.
    private static var sessionOptions: [String] {
        option("ForwardAgent", "no") + option("ForwardX11", "no") + option("ClearAllForwardings", "yes")
            + option("RemoteCommand", "none")
    }

    private static func option(_ name: String, _ value: String) -> [String] {
        ["-o", "\(name)=\(value)"]
    }

    /// A path as one token of an ssh config line, its `%` kept literal.
    static func quotedPath(_ path: String) -> String {
        "\"" + escapedPercent(path).replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }

    /// `%` doubled: ssh expands `%` tokens in key files and control paths.
    private static func escapedPercent(_ path: String) -> String {
        path.replacing("%", with: "%%")
    }
}

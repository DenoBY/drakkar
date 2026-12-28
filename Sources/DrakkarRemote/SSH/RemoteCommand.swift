import DrakkarModel

/// A command line for the server's shell, built on the Mac from Mac-side values only.
///
/// ssh joins its command words with spaces and hands them to the remote user's shell, so every
/// word is quoted here; nothing a host sent goes into it.
package struct RemoteCommand: Sendable, Hashable {
    /// The line the remote shell runs.
    package let line: String

    /// Quotes each word for a POSIX shell.
    package init(_ words: [String]) {
        line = words.map(ShellQuote.quoted).joined(separator: " ")
    }

    /// `drakkar-host proxy --stdio` of one build: the bridge between this ssh channel and the
    /// server's daemon.
    ///
    /// - Parameter build: The Mac's build, which its hosts match exactly.
    /// - Returns: The command.
    /// - Throws: `RemoteCommandError` for a build that is not a plain version string.
    package static func hostProxy(build: String) throws(RemoteCommandError) -> RemoteCommand {
        guard HostBuildName.isValid(build) else { throw RemoteCommandError(build: build) }
        return host(build: build, ["proxy", "--stdio"])
    }

    /// `drakkar-host daemon --replace --detach` of one build: Restart host.
    ///
    /// A daemon in the background takes over from the one running by the daemons' handover, so sessions and automation
    /// runs go on. Under systemd the next proxy moves it under its unit, by another handover.
    ///
    /// - Parameter build: The Mac's build, whose binary is on the server.
    /// - Returns: The command.
    /// - Throws: `RemoteCommandError` for a build that is not a plain version string.
    package static func hostRestart(build: String) throws(RemoteCommandError) -> RemoteCommand {
        guard HostBuildName.isValid(build) else { throw RemoteCommandError(build: build) }
        return host(build: build, ["daemon", "--replace", "--detach"])
    }

    package static func hostDevices(
        build: String,
        owner: String,
        forgetting: Bool = false
    ) throws(RemoteCommandError) -> RemoteCommand {
        guard HostBuildName.isValid(build) else { throw RemoteCommandError(build: build) }
        return host(build: build, ["devices", forgetting ? "--forget" : "--owner", owner])
    }

    /// `drakkar-host` of `build` with `arguments`, through `/bin/sh` whatever the login shell: a binary missing from
    /// the build's folder exits 127, which tells the Mac to install it, where csh and tcsh exit 1.
    private static func host(build: String, _ arguments: [String]) -> RemoteCommand {
        let script = #"p=$HOME/.drakkar-host/bin/$1/drakkar-host; shift; [ -x "$p" ] || exit 127; exec "$p" "$@""#
        return RemoteCommand(["/bin/sh", "-c", script, "sh", build] + arguments)
    }

    /// A POSIX shell script as one line: its lines joined by `; `, each a whole statement.
    ///
    /// The script goes in single quotes through the user's login shell, and csh takes no line break inside them.
    ///
    /// - Parameter script: The script, a statement or a whole `if`, `case`, `for` or function on each line.
    /// - Returns: The line.
    package static func oneLine(_ script: String) -> String {
        script.split(whereSeparator: \.isNewline).joined(separator: "; ")
    }
}

/// The build is not a plain version string, so it cannot name a folder on the server.
package struct RemoteCommandError: Error, Sendable, Hashable {
    package let build: String
}

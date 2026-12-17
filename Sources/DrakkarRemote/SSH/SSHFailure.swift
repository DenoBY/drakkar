import DrakkarModel

/// Why ssh did not give a working channel to a machine.
package enum SSHFailure: Error, Sendable, Hashable {
    /// The user dismissed a prompt: a password, a code or the host key.
    case cancelled
    /// The server's host key is not in `known_hosts` and was not accepted.
    case hostKeyNotTrusted
    /// The server's host key differs from the one in `known_hosts`.
    case hostKeyChanged
    /// The server took none of the keys, passwords or codes offered.
    case authenticationFailed
    /// The server could not be reached; ssh's words, for the details.
    case unreachable(String)
    /// The server has no such command: `drakkar-host` is not installed in this build's folder.
    case commandNotFound
    /// The channel stopped answering and was closed, or ssh did not answer in time while signing in.
    case timedOut
    /// An automatic reconnect would have to ask for a password, a code or a host key: the user signs
    /// in with Reconnect.
    case signInNeeded
    /// Something on this Mac: the private folder, the askpass socket, starting ssh.
    case local(SSHError)
    /// Anything else, with ssh's last lines.
    case failed(String)

    /// Whether trying again without the user can help: a dropped network can, a refused key cannot.
    ///
    /// A failure that needs the user stops reconnecting, so a password prompt does not come back
    /// every few seconds.
    package var retriesOnItsOwn: Bool {
        switch self {
        case .unreachable, .timedOut, .failed: true
        case .cancelled, .hostKeyNotTrusted, .hostKeyChanged, .authenticationFailed, .commandNotFound, .signInNeeded,
            .local:
            false
        }
    }

    /// Reads why ssh exited from its status and what it wrote to stderr.
    ///
    /// OpenSSH's messages are not translated, so the words are stable.
    ///
    /// - Parameters:
    ///   - status: The exit status: 255 is ssh's own error, anything else is the remote command's or a
    ///     signal's.
    ///   - stderr: The last lines ssh wrote.
    ///   - promptCancelled: Whether the user dismissed one of this launch's prompts.
    /// - Returns: The failure.
    package static func classify(status: Int32, stderr: String, promptCancelled: Bool) -> SSHFailure {
        let lastLines = stderr.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
        if status == 127 { return .commandNotFound }
        if stderr.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") { return .hostKeyChanged }
        // A dismissed prompt stops ssh with a signal before it prints why.
        if promptCancelled { return .cancelled }
        guard status == 255 else { return .failed(lastLines) }
        if stderr.contains("Host key verification failed") { return .hostKeyNotTrusted }
        if stderr.contains("Permission denied") || stderr.contains("Too many authentication failures") {
            return .authenticationFailed
        }
        let unreachable = [
            "Could not resolve hostname", "Connection refused", "Connection timed out", "Operation timed out",
            "No route to host", "Network is unreachable", "Connection closed by", "Connection reset by",
            "kex_exchange_identification", "Broken pipe", "Timeout, server", "Host is down",
        ]
        if unreachable.contains(where: stderr.contains) { return .unreachable(lastLines) }
        return .failed(lastLines)
    }
}

/// A problem on this Mac that keeps ssh from starting.
package enum SSHError: Error, Sendable, Hashable {
    /// The private folder is a link, not a folder, someone else's or could not be made.
    case unsafeDirectory(String)
    /// A socket in the folder would not fit `sun_path`.
    case socketPathTooLong(String)
    /// The askpass socket or helper could not be set up.
    case askpassUnavailable(String)
    /// `ssh` could not be started.
    case launchFailed(String)
    /// `ssh -G` did not print a configuration.
    case unreadableConfig(String)
}

extension SSHFailure: UserFacingError {
    package var sentence: String {
        switch self {
        case .cancelled: "The question was dismissed."
        case .hostKeyNotTrusted: "The server's host key was not trusted."
        case .hostKeyChanged:
            "The server's host key changed since it was trusted: ssh refuses to connect. If you expect the change, "
                + "remove the old key with ssh-keygen -R."
        case .authenticationFailed: "The server took none of the keys or passwords offered."
        case .unreachable(let words), .failed(let words): words
        case .commandNotFound: "drakkar-host of this build is not on the server."
        case .timedOut: "The server stopped answering."
        case .signInNeeded: "ssh needs a password, a code or a host key: connect again to answer."
        case .local(let error): ErrorText.of(error)
        }
    }
}

extension SSHError: UserFacingError {
    package var sentence: String {
        switch self {
        case .unsafeDirectory(let path): "Drakkar's folder for ssh is not safe: \(path)."
        case .socketPathTooLong(let path): "The path of ssh's socket is too long: \(path)."
        case .askpassUnavailable(let words): "ssh's questions can't reach Drakkar: \(words)"
        case .launchFailed(let words): "ssh did not start: \(words)"
        case .unreadableConfig(let words): "ssh can't read its config: \(words)"
        }
    }
}

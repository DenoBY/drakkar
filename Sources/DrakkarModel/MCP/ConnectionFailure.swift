#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a connection was not reached, by the user's test or by a call: a few words for the line beside the test link,
/// the whole story and what to do for the box under it.
package struct ConnectionFailure: Error, Sendable, Hashable, Codable {
    /// What went wrong.
    package enum Cause: Sendable, Hashable, Codable {
        /// A stdio server's program is not there.
        case notFound(program: String)
        /// A stdio server's program ended before it answered.
        case exited(code: Int32)
        /// An MCP server said nothing within the limit.
        case noAnswer(seconds: Int)
        /// An SSH host did not answer within the limit.
        case timedOut(seconds: Int)
        /// An HTTP server answered 401 and the config holds no key.
        case needsSignIn
        /// The server refused the key: SSH's public key, or a 401 of a server that has one.
        case keyNotAccepted
        /// Something answered, but not as an MCP server.
        case notMCP
        /// The SSH host shows a key other than the one the user trusted.
        case keyChanged
        /// Nobody trusted the SSH host's key yet.
        case notTrusted
        /// Anything else, in a few words.
        case other(String)
    }

    package var cause: Cause
    /// What happened, as a sentence, secrets hidden.
    package var detail: String
    /// What to do about it; empty when there is nothing to say.
    package var fix: String
    /// The last lines a stdio server wrote to stderr, shown as they are; empty when it wrote none.
    package var output: String

    package init(_ cause: Cause, detail: String, fix: String = "", output: String = "") {
        self.cause = cause
        self.detail = detail
        self.fix = fix
        self.output = output
    }

    /// The reason in a few words, for the line beside the test link: `Key not accepted`.
    package var short: String {
        switch cause {
        case .notFound(let program): "Didn't start: \(program) not found"
        case .exited(let code): "Exited with code \(code)"
        case .noAnswer(let seconds): "No answer in \(seconds) s"
        case .timedOut(let seconds): "Timed out after \(seconds) s"
        case .needsSignIn: "Needs sign-in"
        case .keyNotAccepted: "Key not accepted"
        case .notMCP: "Not an MCP server"
        case .keyChanged: "Server key changed"
        case .notTrusted: "Server not trusted"
        case .other(let words): words
        }
    }
}

extension ConnectionFailure {
    /// Where an SSH connection signs in, as its failure names it.
    package struct SSHPlace: Sendable, Hashable {
        package var user: String
        package var host: String
        package var port: Int
        /// The key as the user knows it: its path, or `the pasted key`.
        package var key: String
        /// The machine that runs `ssh`, as a firewall sees it: `this Mac`, `this server`.
        package var machine: String

        package init(user: String, host: String, port: Int, key: String, machine: String = "this Mac") {
            self.user = user
            self.host = host
            self.port = port
            self.key = key
            self.machine = machine
        }
    }

    /// Reads why `ssh` did not sign in from what it wrote to stderr.
    ///
    /// - Parameters:
    ///   - stderr: What `ssh` wrote.
    ///   - place: Where it signed in.
    ///   - answerSeconds: How long the host had to answer.
    /// - Returns: The failure.
    package static func ssh(stderr: String, place: SSHPlace, answerSeconds: Int) -> ConnectionFailure {
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimming(.whitespaces) }
        let text = lines.joined(separator: "\n")
        let address = "\(place.host):\(place.port)"
        if text.contains("Permission denied") {
            return ConnectionFailure(
                .keyNotAccepted,
                detail: "Permission denied: \(place.user) can't sign in with \(place.key).",
                fix: "Check the user, and that the key's .pub is in the server's ~/.ssh/authorized_keys."
            )
        }
        if text.contains("Host key verification failed") || text.contains("HOST IDENTIFICATION HAS CHANGED") {
            return keyChanged
        }
        if text.lowercased().contains("timed out") {
            return timedOut(place, seconds: answerSeconds)
        }
        if text.contains("Connection refused") {
            return ConnectionFailure(
                .other("Connection refused"),
                detail: "\(address) refused the connection.",
                fix: "Check the port, and that the server runs sshd."
            )
        }
        if text.contains("Could not resolve hostname") || text.contains("nodename nor servname") {
            return ConnectionFailure(
                .other("Host not found"),
                detail: "\(place.host) was not found.",
                fix: "Check the host."
            )
        }
        if text.contains("Connection closed by") || text.contains("Connection reset by peer") {
            return ConnectionFailure(
                .other("Connection closed"),
                detail: "\(address) closed the connection before \(place.user) signed in.",
                fix: "Check the port, and that the server lets \(place.machine) in."
            )
        }
        if text.contains("No route to host") || text.contains("Network is unreachable") {
            return ConnectionFailure(
                .other("Host unreachable"),
                detail: "\(address) can't be reached from \(place.machine).",
                fix: "Check the host, and the network."
            )
        }
        var last = lines.last { !$0.isEmpty } ?? "the server refused"
        if last.hasPrefix("ssh: ") { last.removeFirst("ssh: ".count) }
        if last.hasSuffix(".") { last.removeLast() }
        return ConnectionFailure(
            .other("Couldn't sign in"),
            detail: "Could not sign in to \(place.user)@\(address): \(last).",
            fix: "Check Host, User and Port, and that this key is on the server."
        )
    }

    /// Reads whether a command run over `ssh` failed to sign in, rather than ran and failed on its own.
    ///
    /// `ssh` ends with 255 when it could not sign in, and says why on stderr; a command that ends with 255 itself
    /// leaves no such words.
    ///
    /// - Parameters:
    ///   - status: How `ssh` ended.
    ///   - stderr: What it wrote.
    ///   - place: Where it signed in.
    ///   - answerSeconds: How long the host had to answer.
    /// - Returns: The failure; `nil` when the command ran.
    package static func sshCall(
        status: Int32,
        stderr: String,
        place: SSHPlace,
        answerSeconds: Int
    ) -> ConnectionFailure? {
        guard sshDidNotSignIn(status: status, stderr: stderr) else { return nil }
        return ssh(stderr: stderr, place: place, answerSeconds: answerSeconds)
    }

    private static let signInFailureSigns = [
        "ssh: ", "Permission denied", "Host key verification failed", "HOST IDENTIFICATION HAS CHANGED",
        "Connection closed by", "Connection timed out", "kex_exchange_identification",
    ]

    /// Returns whether `ssh` ended with `status` and `stderr` because it could not sign in: 255 and its own words.
    package static func sshDidNotSignIn(status: Int32, stderr: String) -> Bool {
        status == 255 && signInFailureSigns.contains { stderr.contains($0) }
    }

    /// Returns why `ssh` did not start on the machine that runs it, from what starting it threw.
    package static func sshNotStarted(_ error: any Error) -> ConnectionFailure {
        let detail = "ssh could not run: \(error)"
        if case .executableNotFound? = error as? ProcessError {
            return ConnectionFailure(.notFound(program: "ssh"), detail: detail, fix: "Install OpenSSH's ssh.")
        }
        return ConnectionFailure(.other("ssh didn't start"), detail: detail)
    }

    /// An SSH host that did not answer within `seconds`.
    package static func timedOut(_ place: SSHPlace, seconds: Int) -> ConnectionFailure {
        ConnectionFailure(
            .timedOut(seconds: seconds),
            detail: "Timed out: \(place.host):\(place.port) did not answer in \(seconds) s.",
            fix: "Check the host and port, and that a firewall lets \(place.machine) through."
        )
    }

    /// An SSH host whose key is not the one the user trusted.
    package static let keyChanged = ConnectionFailure(
        .keyChanged,
        detail: "This server's key changed: it is not the one you trusted.",
        fix: "If the server was reinstalled, trust the new key. If not, someone may be in the way: do not connect, "
            + "and ask whoever runs the server."
    )

    /// An SSH host whose key nobody trusted yet.
    package static let notTrusted = ConnectionFailure(
        .notTrusted,
        detail: "Not connected: this server's key is not trusted yet.",
        fix: "Check its fingerprint and trust it to connect."
    )

    /// What to do about an MCP server over HTTP that was not reached.
    package static let httpServerFix = "Check \"url\" in the config, or that the server is running."
    /// What to do about a stdio MCP server that was not reached.
    package static let stdioServerFix = "Install the server, or check \"command\" in the config."

    /// The first sentence of `text`, or what comes before its colon, without the full stop: a few words for a line.
    package static func firstWords(of text: String) -> String {
        var words = text.split(separator: "\n").first.map(String.init) ?? text
        if let colon = words.firstRange(of: ": ") { words = String(words[..<colon.lowerBound]) }
        if let stop = words.firstRange(of: ". ") { words = String(words[..<stop.lowerBound]) }
        if words.hasSuffix(".") { words.removeLast() }
        return words
    }

    /// The failure with each of `values` hidden in its words, for words that come from outside, such as a server's
    /// stderr.
    package func hiding(_ values: [String]) -> ConnectionFailure {
        let secrets = AutomationScriptSecrets(hidden: values)
        var hidden = self
        switch cause {
        case .other(let words): hidden.cause = .other(secrets.hiding(in: words))
        case .notFound(let program): hidden.cause = .notFound(program: secrets.hiding(in: program))
        default: break
        }
        hidden.detail = secrets.hiding(in: detail)
        hidden.output = secrets.hiding(in: output)
        return hidden
    }
}

extension ConnectionFailure: CustomStringConvertible, LogKindNaming {
    /// The reason in a few words, then the whole story, as a log line's detail keeps it.
    package var description: String {
        "\(short): \(detail)"
    }

    /// The name of its cause: `timedOut`, `other`.
    package var logKind: String {
        switch cause {
        case .notFound: "notFound"
        case .exited: "exited"
        case .noAnswer: "noAnswer"
        case .timedOut: "timedOut"
        case .needsSignIn: "needsSignIn"
        case .keyNotAccepted: "keyNotAccepted"
        case .notMCP: "notMCP"
        case .keyChanged: "keyChanged"
        case .notTrusted: "notTrusted"
        case .other: "other"
        }
    }
}

extension ConnectionCaller {
    /// Who calls, as the box of a failed call names them: `claude in radar-reports`, `an automation`.
    ///
    /// - Parameter agent: The agent's name, for a caller that is an agent.
    /// - Returns: The words.
    package func label(agent: String) -> String {
        switch self {
        case .agent(.project(let root), _):
            let name = root.split(separator: "/").last.map(String.init) ?? root
            return "\(agent) in \(name)"
        case .agent(.scratch, _): return "\(agent) in Scratch"
        case .automation: return "an automation"
        }
    }
}

/// How the last call of a connection went, as a machine's journal keeps it.
package struct ConnectionCallRecord: Sendable, Hashable, Codable {
    /// When the call ended.
    package var at: Date
    /// Why it did not reach the connection; `nil` when it did.
    package var failure: ConnectionFailure?
    /// When the calls began to fail without one reaching it since: a failure after a success starts anew.
    package var failingSince: Date?
    /// Who called, such as `claude in radar-reports`; `nil` when unknown.
    package var caller: String?

    package init(at: Date, failure: ConnectionFailure?, failingSince: Date? = nil, caller: String? = nil) {
        self.at = at
        self.failure = failure
        self.failingSince = failingSince
        self.caller = caller
    }

    /// The record of a call that ended at `at`, after `previous`: a failure keeps the start of the failures before it.
    package static func after(
        _ previous: ConnectionCallRecord?,
        at: Date,
        failure: ConnectionFailure?,
        caller: String?
    ) -> ConnectionCallRecord {
        guard failure != nil else { return ConnectionCallRecord(at: at, failure: nil, caller: caller) }
        let since = previous?.failure == nil ? at : previous?.failingSince ?? at
        return ConnectionCallRecord(at: at, failure: failure, failingSince: since, caller: caller)
    }
}

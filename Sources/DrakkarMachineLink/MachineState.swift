import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation

/// What a server's host tells beyond its connection: the troubles it keeps as notices, its agents' sign-ins, the setup.
package struct MachineConcerns: Hashable, Sendable {
    /// The troubles of the host's `machine` notices that were not dismissed.
    package var troubles: Set<MachineTrouble>
    package var signIns: [AgentKind: AgentAuthStatus]
    /// When a token was given: it lasts a year.
    package var tokenSince: [AgentKind: Date]
    /// The agents whose turn failed for their sign-in there since it last worked.
    package var signedOut: Set<AgentKind>
    /// The agents the user left without a sign-in there: that they have none is no trouble.
    package var unsigned: Set<AgentKind>
    /// The setup went to its end.
    package var setupFinished: Bool
    /// Whether automations' commands can run in Claude Code's sandbox there, as `host.check` told; `nil` before it
    /// told, or on a machine that needs nothing for it.
    package var sandbox: SandboxCheck?

    package init(
        troubles: Set<MachineTrouble> = [],
        signIns: [AgentKind: AgentAuthStatus] = [:],
        tokenSince: [AgentKind: Date] = [:],
        signedOut: Set<AgentKind> = [],
        unsigned: Set<AgentKind> = [],
        setupFinished: Bool = true,
        sandbox: SandboxCheck? = nil
    ) {
        self.troubles = troubles
        self.signIns = signIns
        self.tokenSince = tokenSince
        self.signedOut = signedOut
        self.unsigned = unsigned
        self.setupFinished = setupFinished
        self.sandbox = sandbox
    }

    var signing: [AgentKind] {
        AgentKind.agents.filter { (signIns[$0] != nil || signedOut.contains($0)) && !unsigned.contains($0) }
    }

    func signInEnd(of agent: AgentKind) -> Date? {
        guard let signIn = signIns[agent] else { return nil }
        return MachineState.method(of: signIn.method) == .token
            ? tokenSince[agent]?.addingTimeInterval(MachineState.tokenLifetime) : signIn.expiresAt
    }

    func isExpired(_ agent: AgentKind, now: Date) -> Bool {
        signedOut.contains(agent) || signIns[agent]?.signedIn == false
            || signInEnd(of: agent).map { MachineState.daysLeft(until: $0, now: now) <= 0 } == true
    }

    /// The troubles of `notices`: those of the host's `machine` notices.
    package static func troubles(of notices: [HostNotice]) -> Set<MachineTrouble> {
        Set(notices.filter { $0.kind == .machine }.compactMap(\.trouble))
    }
}

/// How a server's status reads on the screens: its health on labels, Settings › Machines and the bell, and how its
/// panes reach their agents.
package enum MachineState {
    /// How long a setup-token lasts.
    static let tokenLifetime: TimeInterval = 365 * 24 * 3600
    /// How many days before its end a sign-in turns the label yellow.
    static let expiryWarningDays = 3

    /// The health of a server.
    ///
    /// - Parameters:
    ///   - status: Where its client is.
    ///   - concerns: What its host tells beyond the connection.
    ///   - lastSeen: When it last answered, for a machine that does not.
    ///   - now: The moment of the reading.
    ///   - calendar: How moments read.
    /// - Returns: The health.
    package static func health(
        of status: RemoteHostClient.Status,
        concerns: MachineConcerns = MachineConcerns(),
        lastSeen: Date? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> MachineHealth {
        let since = MachineTime.words(lastSeen ?? now, now: now, calendar: calendar)
        switch status {
        case .stopped: return lastSeen == nil ? .connecting : .offline(since: since)
        case .connecting, .reconnecting: return .connecting
        case .offline(let date): return .offline(since: MachineTime.words(date, now: now, calendar: calendar))
        case .updating: return .updating
        // ssh needs the user: the machine is out of reach until the user acts and Reconnects.
        case .needsAttention(.ssh): return .offline(since: since)
        case .needsAttention(.wrongHost): return .failed(.reinstalled)
        case .needsAttention(.install(.serverIsNewer(let newer))): return .failed(.serverIsNewer(newer))
        case .needsAttention(let problem): return .failed(.host(hostProblem(of: problem)))
        case .online: return health(of: concerns, now: now)
        }
    }

    static func daysLeft(until end: Date, now: Date) -> Int {
        Int((end.timeIntervalSince(now) / 86_400).rounded(.up))
    }

    /// The health of a server that answers, by what its host tells: an expired sign-in fails it once none of its agents
    /// can work.
    static func health(of concerns: MachineConcerns, now: Date) -> MachineHealth {
        guard concerns.setupFinished else { return .attention(.setupUnfinished) }
        let expired = concerns.signing.filter { concerns.isExpired($0, now: now) }
        guard expired.isEmpty else {
            return expired == concerns.signing ? .failed(.signInExpired(expired)) : .attention(.signInExpired(expired))
        }
        let endings = concerns.signing.compactMap { agent -> (days: Int, attention: MachineAttention)? in
            guard let method = concerns.signIns[agent].flatMap({ method(of: $0.method) }),
                let end = concerns.signInEnd(of: agent), case let days = daysLeft(until: end, now: now),
                days <= expiryWarningDays
            else { return nil }
            return (days, .signInExpiring(agent, days: days, method: method))
        }
        if let first = endings.min(by: { $0.days < $1.days }) { return .attention(first.attention) }
        if concerns.troubles.contains(.gitAccess) { return .attention(.noGitAccess) }
        if concerns.troubles.contains(.diskSpace) { return .attention(.lowDisk) }
        if let reason = concerns.sandbox.flatMap(SandboxWords.reason) { return .attention(.noSandbox(reason: reason)) }
        return .online
    }

    /// How the panes of a server's workspaces reach their agents: `nil` when plainly.
    ///
    /// A session that ended with the machine (`PaneLink.lost`) is the terminal's to tell, not the status's.
    package static func link(
        of status: RemoteHostClient.Status,
        concerns: MachineConcerns = MachineConcerns(),
        lastSeen: Date? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> PaneLink? {
        let since = MachineTime.words(lastSeen ?? now, now: now, calendar: calendar)
        switch status {
        case .connecting, .reconnecting: return .reconnecting
        case .offline(let date): return .detached(since: MachineTime.words(date, now: now, calendar: calendar))
        case .needsAttention(.install(.serverIsNewer(let newer))): return .serverIsNewer(newer)
        case .stopped, .needsAttention: return .detached(since: since)
        case .updating: return .updating
        case .online:
            let agents = health(of: concerns, now: now).signedOut
            return agents.isEmpty ? nil : .signInExpired(agents)
        }
    }

    /// Why the server's host does not work, what to do about it and what the server printed, for its panel.
    package static func hostProblem(of problem: RemoteHostClient.Problem) -> MachineHostProblem {
        let reinstall = "then reconnect: Drakkar installs drakkar-host again."
        switch problem {
        case .install(.failed(let lines)) where !lines.isEmpty:
            return MachineHostProblem("Couldn't install drakkar-host", output: lines)
        case .install(.doesNotRun(let words)) where !words.isEmpty:
            return MachineHostProblem("drakkar-host doesn't start", output: words)
        case .install(.missingTools):
            return MachineHostProblem(words(of: problem), advice: "Install them on the server, \(reinstall)")
        case .install(.notEnoughSpace):
            return MachineHostProblem(words(of: problem), advice: "Free up space on the server, \(reinstall)")
        case .install(.noHome), .install(.hostFolderUnwritable):
            return MachineHostProblem(words(of: problem), advice: "Fix it on the server, \(reinstall)")
        case .refused:
            return MachineHostProblem(words(of: problem), advice: "Reconnect to start it again.")
        default:
            return MachineHostProblem(words(of: problem))
        }
    }

    /// What the user has to act on, in a few words.
    package static func words(of problem: RemoteHostClient.Problem) -> String {
        switch problem {
        case .ssh(let failure): ErrorText.of(failure)
        case .refused(let error): "drakkar-host refused: \(ErrorText.of(error))"
        case .wrongHost: "Drakkar was installed again on the server"
        case .install(let failure): ErrorText.of(failure)
        }
    }

    /// What ssh said last, for the banner of a machine out of reach; `nil` for one that is not.
    ///
    /// - Parameters:
    ///   - status: Where its client is.
    ///   - tries: How its attempts go: a failure it retries on its own counts too, in plain words.
    ///   - address: How it is reached, for those words.
    /// - Returns: The words; `nil` while it answers or nothing told why not.
    package static func lastError(
        of status: RemoteHostClient.Status,
        tries: RemoteHostClient.Tries? = nil,
        address: String = ""
    ) -> String? {
        switch status {
        case .needsAttention(.ssh(let failure)): return ErrorText.of(failure)
        case .reconnecting, .offline: return tries?.failure.map { reason(of: $0, address: address) }
        default: return nil
        }
    }

    /// How the attempts to reach a server go, as its strip tells them; `nil` before any told anything.
    ///
    /// - Parameters:
    ///   - tries: How its client's attempts go.
    ///   - address: How it is reached, such as `root@203.0.113.148`.
    ///   - now: The moment of the reading.
    ///   - calendar: How moments read.
    /// - Returns: The retry the strip reads.
    package static func retry(
        of tries: RemoteHostClient.Tries?,
        address: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> MachineRetry? {
        guard let tries, tries != RemoteHostClient.Tries() else { return nil }
        return MachineRetry(
            reason: tries.failure.map { reason(of: $0, address: address) },
            triedAt: tries.failedAt.map { MachineTime.words($0, now: now, calendar: calendar) },
            nextAt: tries.nextAt,
            attempt: tries.attempt.map { $0 == .user ? .user : .automatic },
            host: host(of: address),
            waitSeconds: SSHOptions().connectTimeout
        )
    }

    /// Why an attempt failed, in plain words: `203.0.113.148 doesn't answer`, `SSH refused the connection`.
    ///
    /// - Parameters:
    ///   - failure: What ssh told.
    ///   - address: How the server is reached; its host names it.
    /// - Returns: The words.
    package static func reason(of failure: SSHFailure, address: String) -> String {
        let host = host(of: address)
        switch failure {
        case .unreachable(let words):
            if words.contains("Could not resolve hostname") { return "Host not found: \(host)" }
            if words.contains("Connection refused") { return "SSH refused the connection" }
            if words.contains("No route to host") || words.contains("Network is unreachable") {
                return "No network route to \(host)"
            }
            if ["Connection closed by", "Connection reset by", "kex_exchange_identification", "Broken pipe"]
                .contains(where: words.contains)
            {
                return "\(host) closed the connection"
            }
            return "\(host) doesn't answer"
        case .timedOut: return "\(host) doesn't answer"
        case .authenticationFailed: return "Sign-in key rejected"
        // ssh would ask for a password, a code or a host key, which only Reconnect may.
        case .signInNeeded: return "Sign-in needed"
        default:
            // One sentence among others: the strip puts its own full stop.
            let words = ErrorText.of(failure)
            return words.hasSuffix(".") ? String(words.dropLast()) : words
        }
    }

    /// The host of an address: `root@203.0.113.148:2222` → `203.0.113.148`.
    static func host(of address: String) -> String {
        var host = Substring(address)
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        // A bracketed IPv6 address keeps its colons.
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") {
            return String(host[host.index(after: host.startIndex)..<end])
        }
        if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") { host = host[..<colon] }
        return String(host)
    }

    /// The way of signing in the screens name for the host's.
    package static func method(of method: AgentAuthStatus.Method) -> AgentSignInMethod? {
        switch method {
        case .account: .account
        case .oauthToken: .token
        case .apiKey: .apiKey
        case .none: nil
        }
    }
}

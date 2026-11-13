import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarUI
import Foundation

/// What a server's host tells beyond its connection: the troubles it keeps as notices, its Claude sign-in, the setup.
package struct MachineConcerns: Hashable, Sendable {
    /// The troubles of the host's `machine` notices that were not dismissed.
    package var troubles: Set<MachineTrouble>
    /// How the host's Claude Code is signed in, `nil` before it was asked.
    package var claude: ClaudeAuthStatus?
    /// When the setup-token was given: it lasts a year.
    package var tokenSince: Date?
    /// The setup went to its end.
    package var setupFinished: Bool
    /// Whether automations' commands can run in Claude Code's sandbox there, as `host.check` told; `nil` before it
    /// told, or on a machine that needs nothing for it.
    package var sandbox: SandboxCheck?

    package init(
        troubles: Set<MachineTrouble> = [],
        claude: ClaudeAuthStatus? = nil,
        tokenSince: Date? = nil,
        setupFinished: Bool = true,
        sandbox: SandboxCheck? = nil
    ) {
        self.troubles = troubles
        self.claude = claude
        self.tokenSince = tokenSince
        self.setupFinished = setupFinished
        self.sandbox = sandbox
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
        case .needsAttention(let problem): return .failed(.host(words(of: problem)))
        case .online: return health(of: concerns, now: now)
        }
    }

    /// The health of a server that answers, by what its host tells.
    static func health(of concerns: MachineConcerns, now: Date) -> MachineHealth {
        guard concerns.setupFinished else { return .attention(.setupUnfinished) }
        if concerns.troubles.contains(.claudeLogin) || concerns.claude.map({ !$0.signedIn }) == true {
            return .failed(.signInExpired)
        }
        if let claude = concerns.claude, let method = method(of: claude.method),
            let end = method == .token ? concerns.tokenSince?.addingTimeInterval(tokenLifetime) : claude.expiresAt
        {
            let days = Int((end.timeIntervalSince(now) / 86_400).rounded(.up))
            if days <= 0 { return .failed(.signInExpired) }
            if days <= expiryWarningDays { return .attention(.signInExpiring(days: days, method: method)) }
        }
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
        case .stopped, .needsAttention: return .detached(since: since)
        case .updating: return .updating
        case .online:
            guard case .failed(.signInExpired) = health(of: concerns, now: now) else { return nil }
            return .signInExpired
        }
    }

    /// What the user has to act on, in a few words.
    package static func words(of problem: RemoteHostClient.Problem) -> String {
        switch problem {
        case .ssh(let failure): failure.words
        case .refused(let error): "drakkar-host refused: \(error.words)"
        case .wrongHost: "another drakkar-host answers at this address"
        case .install(let failure): failure.words
        }
    }

    /// What ssh said last, for the banner of a machine out of reach; `nil` for one that is not.
    package static func lastError(of status: RemoteHostClient.Status) -> String? {
        guard case .needsAttention(.ssh(let failure)) = status else { return nil }
        return failure.words
    }

    /// The way of signing in the screens name for the host's.
    package static func method(of method: ClaudeAuthStatus.Method) -> ClaudeSignInMethod? {
        switch method {
        case .account: .account
        case .oauthToken: .token
        case .apiKey: .apiKey
        case .none: nil
        }
    }
}

import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `claude.*` group: the Claude Code a server's host installs, signs in and sets up for its agents.
///
/// Only a server's host answers it: on a Mac the agents run the user's own Claude Code. The method is
/// `claude.<name>`; its params are the call itself. Values of secrets go only from the client to the host.
package enum ClaudeCall: Codable, Hashable, Sendable {
    /// What is installed, ``ClaudeSetupStatus``.
    case status
    /// Installs `version`, the newest one released when `nil`, beside those installed: a live stream of
    /// ``ClaudeInstallLine``s until it is in or failed, or `stop` with `id`. A version already in ends it at once.
    case install(version: ClaudeVersion?, id: UUID)
    /// The files of the user's instructions the host has from the client, ``ClaudeInstructionsList``.
    case instructionsList
    /// Makes the host's instructions the client's `files`, the whole set: a file of the host not among them goes,
    /// one without content keeps the host's bytes when they have its hash. ``ClaudeInstructionsSyncResult``.
    case instructionsSync(files: [ClaudeInstructionFile])
    /// Takes what of the Mac's `settings.json` a server takes (``ClaudeSettingsTransfer``) into the host's
    /// Claude Code; ``ClaudeSettingsSyncResult`` lists what stayed.
    case settingsSync(settings: JSONValue)
    /// How the host's Claude Code is signed in, ``ClaudeAuthStatus``.
    case authStatus
    /// Signs in with a claude.ai account: a live stream of ``ClaudeLoginLine``s, ended by the sign-in, a failure or
    /// `stop` with `id`. The code the browser shows goes back with `authSubmitCode`.
    case authLogin(id: UUID)
    /// The code of the sign-in `id`.
    case authSubmitCode(id: UUID, code: String)
    /// Signs in with a token of `claude setup-token` or a Console API key, kept in the host's secrets.
    case authSetToken(kind: ClaudeTokenKind, value: String)
    /// Signs out, the account's and a kept token alike.
    case authLogout
    /// Ends the live stream the client named `id`.
    case stop(id: UUID)
    /// Makes `proxy` the one the host's agents and downloads of Claude Code go through, kept in its secrets; `nil`
    /// leaves them the host's own environment. Agents at work keep the proxy they started with.
    case proxySet(proxy: AgentProxy?)
    /// Asks the Anthropic API through the proxy the host's agents get, ``AgentProxyCheck``.
    case proxyCheck

    /// The method's name.
    package var method: String {
        switch self {
        case .status: "claude.status"
        case .install: "claude.install"
        case .instructionsList: "claude.instructions.list"
        case .instructionsSync: "claude.instructions.sync"
        case .settingsSync: "claude.settings.sync"
        case .authStatus: "claude.auth.status"
        case .authLogin: "claude.auth.login"
        case .authSubmitCode: "claude.auth.submitCode"
        case .authSetToken: "claude.auth.setToken"
        case .authLogout: "claude.auth.logout"
        case .stop: "claude.stop"
        case .proxySet: "claude.proxy.set"
        case .proxyCheck: "claude.proxy.check"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .instructionsSync, .settingsSync, .authSetToken, .authLogout, .proxySet: true
        case .status, .install, .instructionsList, .authStatus, .authLogin, .authSubmitCode, .stop, .proxyCheck: false
        }
    }
}

/// The Claude Code a host has installed.
package struct ClaudeSetupStatus: Codable, Hashable, Sendable {
    /// The versions installed, oldest first.
    package var installed: [ClaudeVersion]
    /// The version new agents start with: the newest installed, `nil` when none is.
    package var current: ClaudeVersion? { installed.last }

    package init(installed: [ClaudeVersion]) {
        self.installed = installed
    }
}

/// A line of `claude.install`.
package enum ClaudeInstallLine: Codable, Hashable, Sendable {
    /// The binary of `version` comes: `received` of `total` bytes.
    case downloading(version: ClaudeVersion, received: Int, total: Int)
    /// It is in, and new agents start with it once it is the newest; the stream ends after it.
    case installed(ClaudeVersion)
    /// It could not be installed; the stream ends after it.
    case failed(ClaudeSetupFailure)
}

/// Why the host could not do what a `claude.*` call asked.
package enum ClaudeSetupFailure: Error, Codable, Hashable, Sendable {
    /// The machine lacks a program the step runs, such as `curl`.
    case missingProgram(String)
    /// Claude Code has no build for the machine's system and CPU.
    case unsupportedPlatform(String)
    /// The release server could not be reached or refused, in curl's words.
    case downloadFailed(String)
    /// The release server names no such version.
    case unknownVersion(String)
    /// The binary that came is not the one the release names.
    case checksumMismatch
    /// The host's disk refused, in the system's words.
    case diskFailed(String)
    /// Claude Code itself failed, in its words.
    case claudeFailed(String)
    /// No Claude Code is installed yet.
    case notInstalled
    /// A sign-in that is not under way, or ended.
    case noSignIn
}

extension ClaudeSetupFailure: UserFacingError {
    package var sentence: String {
        switch self {
        case .missingProgram(let program): "The server lacks \(program)."
        case .unsupportedPlatform(let platform): "Claude Code has no build for \(platform)."
        case .downloadFailed(let words): "The download failed: \(words)"
        case .unknownVersion(let version): "Claude Code \(version) is not released."
        case .checksumMismatch: "The download is not the release's binary."
        case .diskFailed(let words): "The server's disk refused: \(words)"
        case .claudeFailed(let words): words
        case .notInstalled: "Claude Code is not installed on the server yet."
        case .noSignIn: "The sign-in ended; start it again."
        }
    }
}

/// The files of the user's instructions a host has from the client: path → SHA-256.
package struct ClaudeInstructionsList: Codable, Hashable, Sendable {
    package var files: [String: String]

    package init(files: [String: String]) {
        self.files = files
    }
}

/// What `claude.instructions.sync` did.
package struct ClaudeInstructionsSyncResult: Codable, Hashable, Sendable {
    /// Files written.
    package var written: Int
    /// Files removed.
    package var removed: Int
    /// Files sent without content whose bytes the host lacks: the client sends them again with their content.
    package var missing: [String]
    /// Paths refused, outside the instructions (``ClaudeInstructions/holds(_:)``).
    package var refused: [String]

    package init(written: Int, removed: Int, missing: [String], refused: [String]) {
        self.written = written
        self.removed = removed
        self.missing = missing
        self.refused = refused
    }
}

/// What `claude.settings.sync` left on the Mac.
package struct ClaudeSettingsSyncResult: Codable, Hashable, Sendable {
    package var skipped: [ClaudeSettingsSkip]

    package init(skipped: [ClaudeSettingsSkip]) {
        self.skipped = skipped
    }
}

/// What kind of secret `claude.auth.setToken` keeps.
package enum ClaudeTokenKind: String, Codable, Hashable, Sendable {
    /// A token of `claude setup-token`, a year of a subscription: `CLAUDE_CODE_OAUTH_TOKEN`.
    case oauthToken
    /// A Console API key, paid by use: `ANTHROPIC_API_KEY`.
    case apiKey
}

/// How a host's Claude Code is signed in.
package struct ClaudeAuthStatus: Codable, Hashable, Sendable {
    /// The way it signs in.
    package enum Method: String, Codable, Hashable, Sendable {
        /// A claude.ai account, signed in on the machine.
        case account
        /// A token of `claude setup-token`.
        case oauthToken
        /// A Console API key.
        case apiKey
        case none
    }

    package var method: Method
    /// Whether Claude Code says it is signed in.
    package var signedIn: Bool
    /// When the sign-in ends: an account's as Claude Code tells it, a token's a year after it was set; `nil` when
    /// it does not end or nobody tells.
    package var expiresAt: Date?
    /// The account, when Claude Code names it.
    package var email: String?

    package init(method: Method, signedIn: Bool, expiresAt: Date? = nil, email: String? = nil) {
        self.method = method
        self.signedIn = signedIn
        self.expiresAt = expiresAt
        self.email = email
    }
}

/// A line of `claude.auth.login`.
package enum ClaudeLoginLine: Codable, Hashable, Sendable {
    /// The page the user signs in on, opened by a click on the client.
    case signInPage(String)
    /// The sign-in waits for the code the page shows.
    case waitingForCode
    /// Signed in; the stream ends after it.
    case signedIn
    /// The sign-in failed; the stream ends after it.
    case failed(ClaudeSetupFailure)
}

import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The versions of an agent a host has installed.
package struct AgentSetupStatus: Codable, Hashable, Sendable {
    /// The versions installed, oldest first.
    package var installed: [AgentVersion]
    /// The version new agents start with: the newest installed, `nil` when none is.
    package var current: AgentVersion? { installed.last }

    package init(installed: [AgentVersion]) {
        self.installed = installed
    }
}

/// A line of `agentSetup.install`.
package enum AgentInstallLine: Codable, Hashable, Sendable {
    /// The binary of `version` comes: `received` of `total` bytes.
    case downloading(version: AgentVersion, received: Int, total: Int)
    /// It is in, and new agents start with it once it is the newest; the stream ends after it.
    case installed(AgentVersion)
    /// It could not be installed; the stream ends after it.
    case failed(AgentSetupFailure)
}

/// Why the host could not do what an `agentSetup.*` call asked of its agent.
package enum AgentSetupFailure: Error, Codable, Hashable, Sendable {
    /// The machine lacks a program the step runs, such as `curl`.
    case missingProgram(String)
    /// The agent has no build for the machine's system and CPU.
    case unsupportedPlatform(String)
    /// The release server could not be reached or refused, in curl's words.
    case downloadFailed(String)
    /// The release server names no such version.
    case unknownVersion(String)
    /// The binary that came is not the one the release names.
    case checksumMismatch
    /// The host's disk refused, in the system's words.
    case diskFailed(String)
    /// The agent's program itself failed, in its words.
    case programFailed(String)
    /// The agent is not installed yet.
    case notInstalled
    /// A sign-in that is not under way, or ended.
    case noSignIn
}

extension AgentSetupFailure: UserFacingError {
    private static var program: String { AgentKind.serverAgent.productName }

    package var sentence: String {
        switch self {
        case .missingProgram(let program): "The server lacks \(program)."
        case .unsupportedPlatform(let platform): "\(Self.program) has no build for \(platform)."
        case .downloadFailed(let words): "The download failed: \(words)"
        case .unknownVersion(let version): "\(Self.program) \(version) is not released."
        case .checksumMismatch: "The download is not the release's binary."
        case .diskFailed(let words): "The server's disk refused: \(words)"
        case .programFailed(let words): words
        case .notInstalled: "\(Self.program) is not installed on the server yet."
        case .noSignIn: "The sign-in ended; start it again."
        }
    }
}

/// The files of the user's instructions a host has from the client: path → SHA-256.
package struct AgentInstructionsList: Codable, Hashable, Sendable {
    package var files: [String: String]

    package init(files: [String: String]) {
        self.files = files
    }
}

/// What `agentSetup.instructions.sync` did.
package struct AgentInstructionsSyncResult: Codable, Hashable, Sendable {
    /// Files written.
    package var written: Int
    /// Files removed.
    package var removed: Int
    /// Files sent without content whose bytes the host lacks: the client sends them again with their content.
    package var missing: [String]
    /// Paths refused, outside the agent's instructions.
    package var refused: [String]

    package init(written: Int, removed: Int, missing: [String], refused: [String]) {
        self.written = written
        self.removed = removed
        self.missing = missing
        self.refused = refused
    }
}

/// What `agentSetup.settings.sync` left on the Mac.
package struct AgentSettingsSyncResult: Codable, Hashable, Sendable {
    package var skipped: [AgentSettingsSkip]

    package init(skipped: [AgentSettingsSkip]) {
        self.skipped = skipped
    }
}

/// What kind of secret `agentSetup.auth.setToken` keeps.
package enum AgentTokenKind: String, Codable, Hashable, Sendable {
    /// A token of `claude setup-token`, a year of a subscription: `CLAUDE_CODE_OAUTH_TOKEN`.
    case oauthToken
    /// A Console API key, paid by use: `ANTHROPIC_API_KEY`.
    case apiKey
}

/// How a host's agent is signed in.
package struct AgentAuthStatus: Codable, Hashable, Sendable {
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
    /// Whether the agent says it is signed in.
    package var signedIn: Bool
    /// When the sign-in ends: an account's as the agent tells it, a token's a year after it was set; `nil` when
    /// it does not end or nobody tells.
    package var expiresAt: Date?
    /// The account, when the agent names it.
    package var email: String?

    package init(method: Method, signedIn: Bool, expiresAt: Date? = nil, email: String? = nil) {
        self.method = method
        self.signedIn = signedIn
        self.expiresAt = expiresAt
        self.email = email
    }
}

/// A line of `agentSetup.auth.login`.
package enum AgentLoginLine: Codable, Hashable, Sendable {
    /// The page the user signs in on, opened by a click on the client.
    case signInPage(String)
    /// The sign-in waits for the code the page shows.
    case waitingForCode
    /// Signed in; the stream ends after it.
    case signedIn
    /// The sign-in failed; the stream ends after it.
    case failed(AgentSetupFailure)
}

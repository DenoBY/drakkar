/// A way an agent signs in on a server, by the name the machine list keeps it.
package enum AgentSignInMethod: String, CaseIterable, Codable, Hashable, Sendable {
    case account, token, apiKey
}

package struct AgentSignInWay: Hashable, Sendable {
    package struct Paste: Hashable, Sendable {
        package var label: String
        package var prompt: String
        /// Whether what is pasted is a secret that lasts, rather than a code good once.
        package var isSecret: Bool
        /// The command of this Mac that prints it, such as `claude setup-token`.
        package var command: String?

        package init(label: String, prompt: String, isSecret: Bool, command: String? = nil) {
            self.label = label
            self.prompt = prompt
            self.isSecret = isSecret
            self.command = command
        }
    }

    package var method: AgentSignInMethod
    package var title: String
    package var note: String
    /// `nil` for a way whose page takes a code the server's agent shows: nothing comes back to paste.
    package var paste: Paste?

    package init(_ method: AgentSignInMethod, title: String, note: String, paste: Paste?) {
        self.method = method
        self.title = title
        self.note = note
        self.paste = paste
    }
}

package struct AgentServerSetup: Hashable, Sendable {
    /// The ways to sign in, the recommended one first.
    package var signInWays: [AgentSignInWay]
    /// The agent's own command that tells how it is signed in, such as `claude auth status`.
    package var statusCommand: String
    /// Where the host downloads it from, in words: `claude.ai`.
    package var source: String
    /// The programs it needs there, and those of a system with musl, such as Alpine.
    package var tools: [String]
    package var muslTools: [String]
    package var muslPackages: [String]

    package init(
        signInWays: [AgentSignInWay],
        statusCommand: String,
        source: String,
        tools: [String],
        muslTools: [String],
        muslPackages: [String] = []
    ) {
        self.signInWays = signInWays
        self.statusCommand = statusCommand
        self.source = source
        self.tools = tools
        self.muslTools = muslTools
        self.muslPackages = muslPackages
    }

    package func way(_ method: AgentSignInMethod) -> AgentSignInWay? {
        signInWays.first { $0.method == method }
    }
}

extension AgentKind {
    package var serverSetup: AgentServerSetup? { definition?.serverSetup }

    /// The way's name on the screens, such as `Claude account`.
    package func title(of method: AgentSignInMethod) -> String {
        serverSetup?.way(method)?.title ?? method.rawValue
    }
}

extension [AgentKind] {
    /// The products in a sentence: `Claude Code`, `Claude Code and Codex`.
    package var productNames: String { map(\.productName).joinedInSentence }
    package var displayNames: String { map(\.displayName).joinedInSentence }
}

extension [String] {
    fileprivate var joinedInSentence: String {
        guard let last, count > 1 else { return first ?? "" }
        return dropLast().joined(separator: ", ") + " and " + last
    }
}

/// A question ssh asks while it connects: shown in Drakkar's window, answered once, never stored.
package struct AskpassPrompt: Sendable, Hashable {
    /// What ssh asks for.
    package enum Kind: Sendable, Hashable {
        /// Whether to trust a host key seen for the first time; the answer is `yes` or `no`.
        case hostKey
        /// The account's password.
        case password
        /// The passphrase of a key file.
        case passphrase
        /// A one-time code of two-factor sign-in, or another keyboard-interactive question.
        case verificationCode
        /// A yes-or-no confirmation (`SSH_ASKPASS_PROMPT=confirm`): an agent key asks to be used.
        case confirmation
        /// A notice with nothing to answer (`SSH_ASKPASS_PROMPT=none`), such as "touch your security
        /// key"; ssh takes it down itself.
        case notice
    }

    package let kind: Kind
    /// ssh's own text, shown as it is: it names the host, the key and the fingerprint.
    package let text: String

    /// Whether what the user types is hidden.
    package var isSecret: Bool {
        switch kind {
        case .password, .passphrase, .verificationCode: true
        case .hostKey, .confirmation, .notice: false
        }
    }

    package init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }

    /// Reads a prompt the askpass helper received.
    ///
    /// - Parameters:
    ///   - text: ssh's text, the helper's first argument.
    ///   - hint: `SSH_ASKPASS_PROMPT`: `confirm`, `none` or empty.
    package init(text: String, hint: String) {
        self.text = text
        switch hint {
        case "confirm":
            kind = .confirmation
        case "none":
            kind = .notice
        default:
            kind = Self.kind(of: text)
        }
    }

    /// The kind of a prompt by the fixed words ssh itself prints.
    ///
    /// A server writes the text of keyboard-interactive questions, which ssh prefixes with
    /// `(user@host) `: such a text is a code whatever it says, so a server cannot pass for ssh's host
    /// key question or a key's passphrase. Anything that fills an answer in by itself, as a keychain
    /// would, must match ssh's text exactly too.
    private static func kind(of text: String) -> Kind {
        if text.hasPrefix("(") { return .verificationCode }
        if text.hasPrefix("The authenticity of host ") { return .hostKey }
        if text.hasPrefix("Enter passphrase for key '") { return .passphrase }
        // `user@host's password: `, ssh's own question for password sign-in.
        if text.hasSuffix("'s password: "), let at = text.firstIndex(of: "@"),
            !text[..<at].contains(where: { $0.isWhitespace || $0 == "'" })
        {
            return .password
        }
        return .verificationCode
    }
}

/// The user's answer to a prompt.
package enum AskpassAnswer: Sendable, Hashable {
    /// The text for ssh: a password, a code, `yes` for a host key.
    case text(String)
    /// The user dismissed the prompt; ssh stops this sign-in.
    case cancel
}

/// Shows a prompt and waits for the user; a cancelled task means ssh no longer waits for the answer.
package typealias AskpassHandler = @Sendable (AskpassPrompt) async -> AskpassAnswer

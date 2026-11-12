#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeSetupFailure {
    /// Why the server's Claude Code did not do what was asked, in a sentence for the screens.
    package var words: String {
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

extension HostError {
    /// What the host answered, in a sentence for the screens.
    package var words: String {
        switch self {
        case .claude(let failure): failure.words
        case .offline: "The server is not connected."
        case .cancelled: "Cancelled."
        case .refused(let reason): Self.words(of: reason)
        default: String(describing: self)
        }
    }

    private static func words(of reason: RefusalReason) -> String {
        switch reason {
        case .noSSHKeygen: "The server has no ssh-keygen to make its key with."
        case .noGit: "The server has no git."
        case .invalidRemote: "The origin is not an address of a git hosting."
        case .keyWithPassphrase: "The server's ~/.ssh/id_ed25519 needs a passphrase: Drakkar leaves it to you."
        case .invalidIdentity: "The name and the email must not be empty."
        default: "The server refused: \(reason.rawValue)."
        }
    }
}

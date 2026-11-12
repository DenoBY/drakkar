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
        case .move(let refusal): Self.words(of: refusal)
        default: String(describing: self)
        }
    }

    private static func words(of refusal: MoveRefusal) -> String {
        workspaceWords(of: refusal) ?? stepWords(of: refusal) ?? sessionWords(of: refusal)
    }

    /// Why the workspace cannot move, or not there.
    private static func workspaceWords(of refusal: MoveRefusal) -> String? {
        switch refusal {
        case .notAWorkspace: "It is not a workspace of Drakkar's."
        case .detachedHead: "The workspace has no branch checked out."
        case .operationInProgress(let operation): "A \(operation) is under way in the workspace."
        case .otherProject: "The project there shares no first commit with the workspace's branch."
        case .nameTaken(let name): "There is a workspace or folder named \(name) there already."
        case .branchTaken(let branch): "There is a branch \(branch) at another commit there already."
        default: nil
        }
    }

    /// Why a step of the move did not go.
    private static func stepWords(of refusal: MoveRefusal) -> String? {
        switch refusal {
        case .unknownMove: "The machine knows no such move."
        case .outOfOrder: "A step before this one has not finished there."
        case .damaged: "The bytes arrived damaged."
        case .unpackFailed(let words): "The workspace could not be laid out there: \(words)."
        case .mismatch(let paths): "\(paths.joined(separator: ", ")) came out different there."
        case .changed(let paths): "\(paths.joined(separator: ", ")) changed during the move."
        case .committed: "The move went too far to be taken back."
        case .notRemoved(let words): "The workspace could not be removed there: \(words)."
        default: nil
        }
    }

    /// Why its sessions or its files could not go.
    private static func sessionWords(of refusal: MoveRefusal) -> String {
        switch refusal {
        case .sessionRunning: "A session of the workspace is still running."
        case .sessionTaken: "The machine has this session already."
        case .unreadableName: "A file name in the workspace is not UTF-8."
        default: String(describing: refusal)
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

import DrakkarModel

extension HostError: UserFacingError {
    /// What the host answered, in words that name no machine: this Mac's own host needs no name.
    package var sentence: String {
        switch self {
        case .offline: "The server is not connected."
        case .outcomeUnknown: "The result is unknown — check the repository."
        case .cancelled: "Cancelled."
        case .versionMismatch: "The machine's drakkar-host is another build: it can't do this until Drakkar updates it."
        case .unauthorized: "The machine's host did not take the call: reconnect and try again."
        case .refused(let reason): Self.sentence(of: reason)
        case .move(let refusal): refusal.sentence
        case .agentSetup(let agent, let failure): failure.sentence(of: agent)
        default: carried.map(ErrorText.of) ?? ErrorText.unknown
        }
    }

    /// The error of a layer of the host that the case carries, `nil` for a case that carries none.
    private var carried: (any Error)? {
        switch self {
        case .git(let error): error
        case .files(let error): error
        case .rollback(let error): error
        case .sessions(let error): error
        case .workspaceFiles(let error): error
        case .worktree(let error): error
        case .agentFiles(let error): error
        case .automation(let error): error
        case .place(let refusal): refusal
        case .automationMove(let refusal): refusal
        case .connections(let error): error
        default: nil
        }
    }

    private static func sentence(of reason: RefusalReason) -> String {
        switch reason {
        case .noSSHKeygen: "The server has no ssh-keygen to make its key with."
        case .noGit: "The server has no git."
        case .invalidRemote: "The origin is not an address of a git hosting."
        case .keyWithPassphrase: "The server's ~/.ssh/id_ed25519 needs a passphrase: Drakkar leaves it to you."
        case .invalidIdentity: "The name and the email must not be empty."
        case .tooLarge: "It is too large to send between the machines."
        case .askNotReadWhole: "Open the whole request before you allow it."
        case .answerNotTaken: "The agent doesn't take this answer."
        default: deviceSentence(of: reason) ?? "The server refused: \(reason.rawValue)."
        }
    }

    private static func deviceSentence(of reason: RefusalReason) -> String? {
        switch reason {
        case .devicesFileUnreadable: "Drakkar can't read its list of devices."
        case .devicesNotSaved: "Drakkar could not save its list of devices."
        case .deviceKeysRefused: "Keychain did not give the keys for devices."
        case .deviceKeysLost: "The keys of the paired devices are gone. Remove the devices and pair them again."
        case .relayNotReached: "Drakkar can't reach its relay. Check the network and try again."
        case .drakkarTooOld: "Update Drakkar to keep your devices connected."
        case .requestIsOver: "This code is over. Show a new one."
        case .devicesNotTaken: "The server did not take the list of devices."
        case .noDevicesFolder: "The server has no folder for the list of devices."
        default: deviceLimitSentence(of: reason)
        }
    }

    private static func deviceLimitSentence(of reason: RefusalReason) -> String? {
        switch reason {
        case .tooMuchAtOnce: "Too many requests at once. Try again in a moment."
        case .noRoom: "There is no room for more files. Try again in a few days."
        case .modelNotOffered: "The agent doesn't offer this model any more."
        case .notSentNow: "The agent can't take it now. It reads it once it finishes."
        case .uploadStalled: "The connection stalled. Try again."
        case .tooManyDevices: "This Mac has \(DeviceLimits.devices) devices already. Remove one to pair another."
        default: nil
        }
    }
}

import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import Foundation

/// A moment as the machine screens say it: `14:02` today, `3 Sep 14:02` before.
package enum MachineTime {
    /// The words of `date` seen at `now`.
    package static func words(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
        return formatter.string(from: date)
    }
}

/// Failures of the machines in sentences for the screens.
package enum MachineWords {
    /// The sentence of `error`, whichever layer it comes from.
    package static func of(_ error: any Error) -> String {
        switch error {
        case let failure as SSHFailure: failure.words
        case let failure as HostInstallFailure: failure.words
        case let failure as HostError: failure.words
        case let failure as ClaudeSetupFailure: failure.words
        default: String(describing: error)
        }
    }
}

extension SSHFailure {
    /// Why ssh did not connect, in a sentence for the screens.
    package var words: String {
        switch self {
        case .cancelled: "The question was dismissed."
        case .hostKeyNotTrusted: "The server's host key was not trusted."
        case .hostKeyChanged:
            "The server's host key changed since it was trusted: ssh refuses to connect. If you expect the change, "
                + "remove the old key with ssh-keygen -R."
        case .authenticationFailed: "The server took none of the keys or passwords offered."
        case .unreachable(let words), .failed(let words): words
        case .commandNotFound: "drakkar-host of this build is not on the server."
        case .timedOut: "The server stopped answering."
        case .signInNeeded: "ssh needs a password, a code or a host key: connect again to answer."
        case .local(let error): error.words
        }
    }
}

extension SSHError {
    /// What on this Mac keeps ssh from starting.
    package var words: String {
        switch self {
        case .unsafeDirectory(let path): "Drakkar's folder for ssh is not safe: \(path)."
        case .socketPathTooLong(let path): "The path of ssh's socket is too long: \(path)."
        case .askpassUnavailable(let words): "ssh's questions can't reach Drakkar: \(words)"
        case .launchFailed(let words): "ssh did not start: \(words)"
        case .unreadableConfig(let words): "ssh can't read its config: \(words)"
        }
    }
}

extension HostInstallFailure {
    /// Why drakkar-host was not installed, in a sentence for the screens.
    package var words: String {
        switch self {
        case .ssh(let failure): failure.words
        case .unsupportedSystem(let os, let architecture):
            "\(os) \(architecture): drakkar-host runs on Linux x86_64 and aarch64."
        case .noHome: "The user has no home folder on the server."
        case .hostFolderUnwritable(let path): "\(path) can't be written."
        case .missingTools(let tools): "The server lacks \(tools.joined(separator: " and "))."
        case .notEnoughSpace(let free, let needed):
            "\(ServerRequirements.size(free)) free on the server; drakkar-host needs \(ServerRequirements.size(needed))."
        case .invalidBuild(let build): "This build, \(build), can't name a folder on the server."
        case .noBinary(let architecture): "This app carries no drakkar-host for \(architecture)."
        case .unreadableBinary(let path): "drakkar-host in the app does not read: \(path)."
        case .damagedOnTheWay: "drakkar-host was damaged on the way; it is sent again."
        case .wrongBuild(let build): "The app carries drakkar-host of another build: \(build)."
        case .doesNotRun(let words): "drakkar-host does not start on the server: \(words)"
        case .notTakenUp: "The server still runs another build of drakkar-host after the install."
        case .failed(let words): words
        }
    }
}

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

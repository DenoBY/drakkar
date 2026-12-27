import DrakkarModel
import Foundation

/// Why this build's `drakkar-host` could not be put on a server.
package enum HostInstallFailure: Error, Sendable, Hashable {
    /// The way to the server failed.
    case ssh(SSHFailure)
    /// The server is not a Linux of a CPU the app carries a host for: its `uname -s` and `uname -m`.
    case unsupportedSystem(os: String, architecture: String)
    /// The user has no home folder on the server, or it is not a folder.
    case noHome
    /// `~/.drakkar-host` cannot be created or written: the path on the server.
    case hostFolderUnwritable(String)
    /// The server lacks programs the install runs, such as `gzip` or `sha256sum`.
    case missingTools([String])
    /// Too little space for the binary in the user's home: what is free and what it takes, in bytes.
    case notEnoughSpace(free: UInt64, needed: UInt64)
    /// The app's build cannot name a folder on the server (`HostBuildName.isValid`).
    case invalidBuild(String)
    /// The app carries no host for this CPU.
    case noBinary(String)
    /// The app's binary does not read or decompress: its path on this Mac.
    case unreadableBinary(String)
    /// The copy that arrived is not the binary that left: cut off or damaged on the way.
    case damagedOnTheWay
    /// The binary reports another build than the app's: the app carries the wrong one.
    case wrongBuild(String)
    /// The binary does not start on the server, such as from a home mounted `noexec`: the server's words.
    case doesNotRun(String)
    /// The host of this build is still not what answers after it was installed.
    case notTakenUp
    case serverIsNewer(NewerServer)
    /// Anything else, with the server's last lines.
    case failed(String)

    /// Whether trying again without the user can help: a dropped network can, a full disk cannot.
    package var retriesOnItsOwn: Bool {
        switch self {
        case .ssh(let failure): failure.retriesOnItsOwn
        case .damagedOnTheWay, .failed: true
        case .invalidBuild, .unsupportedSystem, .noHome, .hostFolderUnwritable, .missingTools, .notEnoughSpace,
            .noBinary,
            .unreadableBinary, .wrongBuild, .doesNotRun, .notTakenUp, .serverIsNewer:
            false
        }
    }
}

extension HostInstallFailure: UserFacingError {
    package var sentence: String {
        switch self {
        case .ssh(let failure): ErrorText.of(failure)
        case .unsupportedSystem(let os, let architecture):
            "\(os) \(architecture): drakkar-host runs on Linux x86_64 and aarch64."
        case .noHome: "The user has no home folder on the server."
        case .hostFolderUnwritable(let path): "\(path) can't be written."
        case .missingTools(let tools): "The server lacks \(tools.joined(separator: " and "))."
        case .notEnoughSpace(let free, let needed):
            "\(Self.size(free)) free on the server; drakkar-host needs \(Self.size(needed))."
        case .invalidBuild(let build): "This build, \(build), can't name a folder on the server."
        case .noBinary(let architecture): "This app carries no drakkar-host for \(architecture)."
        case .unreadableBinary(let path): "drakkar-host in the app does not read: \(path)."
        case .damagedOnTheWay: "drakkar-host was damaged on the way; it is sent again."
        case .wrongBuild(let build): "The app carries drakkar-host of another build: \(build)."
        case .doesNotRun(let words): "drakkar-host does not start on the server: \(words)"
        case .notTakenUp: "The server still runs another build of drakkar-host after the install."
        case .serverIsNewer(let newer): "\(newer.versions) \(NewerServer.advice)"
        case .failed(let words): words
        }
    }

    /// `41 GB`, `512 MB`: in units of 1024, as `df -h` and `free -h` on the server count them.
    package static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }
}

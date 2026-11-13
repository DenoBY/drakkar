#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `gitAccess.*` group: how a server's git reaches the projects' remotes by itself, with a key of its
/// own and the user's name and email, so its agents push while the Mac is off.
///
/// Only a server's host answers it: a Mac's git is the user's own. The method is `gitAccess.<name>`; its params are
/// the call itself.
package enum GitAccessCall: Codable, Hashable, Sendable {
    /// The host's key and identity, and with a `remote`, whether `git ls-remote` reaches it: ``GitAccessStatus``.
    case status(remote: String?)
    /// Makes the host's ed25519 key in its `~/.ssh` when it has none, and gives its public part: ``GitAccessKey``.
    case createKey
    /// Gives the host's git the commits' name and email where its global config has none, or in place of what it has
    /// with `replacing`, as Change… of Settings › Machines: ``GitIdentity``, as it is after the call.
    case identitySet(name: String, email: String, replacing: Bool? = nil)
    /// Whether one of ``greetingHostings`` takes the host's key, by its ssh greeting rather than a repository's
    /// `ls-remote`: ``GitRemoteAccess``, `reachable` once the hosting greets the key's account.
    case hostingCheck(host: String)

    /// The hostings whose ssh greets the account of a key it knows, so a check needs none of their repositories.
    package static let greetingHostings = ["github.com", "gitlab.com", "bitbucket.org"]

    /// The method's name.
    package var method: String {
        switch self {
        case .status: "gitAccess.status"
        case .createKey: "gitAccess.createKey"
        case .identitySet: "gitAccess.identity.set"
        case .hostingCheck: "gitAccess.hosting.check"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .createKey, .identitySet: true
        case .status, .hostingCheck: false
        }
    }
}

/// The public part of the host's key for git, which the user adds to a git hosting.
package struct GitAccessKey: Codable, Hashable, Sendable {
    /// The line of `id_ed25519.pub`: type, key and comment.
    package var publicKey: String

    package init(publicKey: String) {
        self.publicKey = publicKey
    }
}

/// The name and email the host's git gives commits; a part it has not got is `nil`.
package struct GitIdentity: Codable, Hashable, Sendable {
    package var name: String?
    package var email: String?

    package init(name: String?, email: String?) {
        self.name = name
        self.email = email
    }
}

/// What `gitAccess.status` found.
package struct GitAccessStatus: Codable, Hashable, Sendable {
    /// The host's key, `nil` while it has none.
    package var key: GitAccessKey?
    package var identity: GitIdentity
    /// Whether the remote asked about answers, `nil` when none was.
    package var remote: GitRemoteAccess?

    package init(key: GitAccessKey?, identity: GitIdentity, remote: GitRemoteAccess?) {
        self.key = key
        self.identity = identity
        self.remote = remote
    }
}

/// Whether the host's git reaches a remote, as `git ls-remote` from the host tells.
package enum GitRemoteAccess: Codable, Hashable, Sendable {
    /// It lists the remote's refs.
    case reachable
    /// The remote refuses the host: its key is not added there, or the repository is private or absent.
    case denied(message: String)
    /// The remote's server cannot be reached from the host: its name, the network, a proxy.
    case unreachable(message: String)
    /// Git failed otherwise, in its words.
    case failed(message: String)
}

extension HostError.RefusalReason {
    /// The host's machine has no `ssh-keygen` to make its key with.
    package static let noSSHKeygen = HostError.RefusalReason(rawValue: "noSSHKeygen")
    /// The host's machine has no git.
    package static let noGit = HostError.RefusalReason(rawValue: "noGit")
    /// A remote that is not an address of a git hosting: empty, an option, or a path on the host's disk.
    package static let invalidRemote = HostError.RefusalReason(rawValue: "invalidRemote")
    /// The host's `~/.ssh/id_ed25519` is there and does not open without a passphrase: it stays the user's.
    package static let keyWithPassphrase = HostError.RefusalReason(rawValue: "keyWithPassphrase")
    /// A name or email that is empty or holds a line break.
    package static let invalidIdentity = HostError.RefusalReason(rawValue: "invalidIdentity")
}

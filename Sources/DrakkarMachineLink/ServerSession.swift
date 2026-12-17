import DrakkarRemote
import DrakkarState
import Foundation

/// The ssh of one server as Connect a server and its setup use it: sign in with the user's answers, run short
/// commands, and later carry the host's channel.
nonisolated package protocol ServerSession: RemoteShell, RemoteLink {
    /// Signs in, asking the user through the session's prompts; a master already up is reused.
    ///
    /// - Throws: `SSHFailure` when the server cannot be reached or signed in to.
    func ensureSignedIn() async throws(SSHFailure)

    /// How ssh reaches the server, as `ssh -G` resolves it.
    ///
    /// - Throws: `SSHFailure` when `ssh -G` does not tell.
    func route() async throws(SSHFailure) -> SSHRoute
}

/// How ssh reaches a server: straight, through a jump host, or through a proxy command.
package enum SSHRoute: Hashable, Sendable {
    case direct
    /// Through the jump hosts the config names.
    case jump(String)
    /// Through a command of the config, which may sign in to a host of its own.
    case proxyCommand
}

extension ServerSession {
    package func route() async throws(SSHFailure) -> SSHRoute { .direct }
}

extension SSHConnection: ServerSession {
    package func ensureSignedIn() async throws(SSHFailure) {
        _ = try await signIn(interactive: true)
    }

    package func route() async throws(SSHFailure) -> SSHRoute {
        let resolved = try await resolve()
        if let jump = resolved.proxyJump { return .jump(jump) }
        return resolved.proxyCommand == nil ? .direct : .proxyCommand
    }
}

/// The first look at a server before its host is there.
nonisolated package protocol ServerChecking: Sendable {
    /// What the server has and lacks.
    ///
    /// - Throws: `HostInstallFailure` when the check could not run there.
    func check() async throws(HostInstallFailure) -> ServerCheck
}

extension HostInstaller: ServerChecking {}

/// Makes the ssh of a server: what the composition root builds over `SSHConnection`, with the app's askpass and
/// private folder.
///
/// - Parameters:
///   - target: The server.
///   - keyFile: The key file chosen for it with Use another key file…, `nil` for ssh's own choice.
///   - prompts: Shows ssh's questions of this server and waits for the user.
/// - Returns: The session; nothing runs until it signs in.
/// - Throws: `SSHTargetError` for an address ssh would misread.
package typealias ServerSessionMaker =
    @MainActor (_ target: ConnectTarget, _ keyFile: String?, _ prompts: @escaping AskpassHandler) throws(SSHTargetError)
    -> any ServerSession

extension SSHTarget {
    /// How ssh reaches the server Connect a server picked: by its `Host` of `~/.ssh/config`, so its port, jump host
    /// and options apply as the config has them now, or by the address and port typed.
    ///
    /// - Parameters:
    ///   - target: The server picked.
    ///   - keyFile: The key file chosen for it, `nil` for none.
    /// - Throws: `SSHTargetError` for an address ssh would misread.
    package init(_ target: ConnectTarget, keyFile: String?) throws(SSHTargetError) {
        if let host = target.configHost {
            try self.init(host: host, identityFile: keyFile)
        } else {
            let address = try SSHTarget(address: target.address)
            let port = target.port == 22 ? nil : target.port
            try self.init(host: address.host, user: address.user, port: port ?? address.port, identityFile: keyFile)
        }
    }
}

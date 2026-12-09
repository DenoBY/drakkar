import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The `connection.*` group: the copy of the Mac's connections a server keeps (``ConnectionStore``).
struct ConnectionService: CallService {
    let store: ConnectionStore
    /// Runs `curl` for the revocations of a Sign out and of a deletion.
    let processes: any ProcessRunner
    /// The host's home folder, which a key's `~/` names, as `drakkar-host mcp-ssh` reads it.
    var home: String = SSHKeyPath.home

    var group: String { "connection" }

    private var revocations: CurlSignInPoster {
        CurlSignInPoster(processes: processes, folder: FileManager.default.temporaryDirectory)
    }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(ConnectionCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .list:
            return .value(try await store.list())
        case .put(let connection):
            try await store.put(connection)
        case .delete(let names):
            try await store.delete(names, poster: revocations)
        case .secretList:
            return .value(try await store.secrets())
        case .secretPut(let key, let value, let stamp):
            try await store.putSecret(key, value: value, stamp: stamp)
        case .secretDelete(let keys):
            try await store.deleteSecrets(keys)
        case .checkKey(let path):
            return .value(Self.checkKey(at: path, home: home))
        case .signInList, .signInPut, .signInDelete, .signInRename:
            return try await answerSignIn(request)
        }
        return .value(Empty())
    }

    /// Answers a call of the server's own sign-ins.
    private func answerSignIn(_ request: ConnectionCall) async throws(HostError) -> CallReply {
        switch request {
        case .signInList:
            return .value(await store.signInStates())
        case .signInPut(let connection, let record):
            try await store.signIns.put(record, of: connection)
        case .signInDelete(let connection):
            try await store.signIns.signOut(of: connection, poster: revocations)
        case .signInRename(let from, let to):
            try await store.signIns.rename(from: from, to: to)
        default:
            break
        }
        return .value(Empty())
    }

    /// Looks at the file at `path`, `~/` being `home`, as `ssh` takes a key: a plain file its group and others don't
    /// read; nothing of it is read.
    static func checkKey(at path: String, home: String) -> SSHKeyCheck {
        let full = SSHKeyPath.expanded(path, home: home)
        var info = stat()
        guard stat(full, &info) == 0 else { return .missing }
        guard info.st_mode & S_IFMT == S_IFREG else { return .notAFile }
        return info.st_mode & 0o077 == 0 ? .ok : .readableByOthers
    }
}

/// The path of an SSH connection's key on a server, as the user wrote it there.
package enum SSHKeyPath {
    /// The home folder a key's `~/` names: `HOME`, as `ssh` itself reads it.
    package static var home: String {
        ProcessInfo.processInfo.environment["HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.path(
                percentEncoded: false
            )
    }

    /// `path` with a leading `~/` as `home`.
    package static func expanded(_ path: String, home: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        let rest = path.dropFirst(path == "~" ? 1 : 2)
        let base = home.hasSuffix("/") ? String(home.dropLast()) : home
        return rest.isEmpty ? base : "\(base)/\(rest)"
    }
}

import DrakkarModel
import DrakkarProtocol

/// The `gitAccess.*` group: a server's own way to its projects' remotes (``GitAccess``).
struct GitAccessService: CallService {
    let access: GitAccess

    var group: String { "gitAccess" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(GitAccessCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .status(let remote):
            return .value(try await access.status(remote: remote))
        case .createKey:
            return .value(try await access.createKey())
        case .identitySet(let name, let email, let replacing):
            return .value(try await access.setIdentity(name: name, email: email, replacing: replacing == true))
        case .hostingCheck(let host):
            return .value(try await access.checkHosting(host))
        }
    }
}

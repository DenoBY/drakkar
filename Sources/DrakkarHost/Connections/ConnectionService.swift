import DrakkarModel
import DrakkarProtocol

/// The `connection.*` group: the copy of the Mac's connections a server keeps (``ConnectionStore``).
struct ConnectionService: CallService {
    let store: ConnectionStore

    var group: String { "connection" }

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
            try await store.delete(names)
        case .secretList:
            return .value(try await store.secrets())
        case .secretPut(let key, let value, let stamp):
            try await store.putSecret(key, value: value, stamp: stamp)
        case .secretDelete(let keys):
            try await store.deleteSecrets(keys)
        }
        return .value(Empty())
    }
}

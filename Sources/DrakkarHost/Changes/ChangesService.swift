import DrakkarModel
import DrakkarProtocol

struct ChangesService: CallService {
    let reader: ChangesReader

    var group: String { "changes" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(ChangesCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        do {
            switch request {
            case .summary(let address): return .streamed(try await reader.summary(of: address))
            case .list(let address): return .streamed(try await reader.list(of: address))
            case .diff(let address, let path): return .streamed(try await reader.diff(of: path, in: address))
            case .content(let address, let path): return .streamed(try await reader.content(of: path, in: address))
            }
        } catch let error as GitError {
            throw HostError.git(error)
        }
    }
}

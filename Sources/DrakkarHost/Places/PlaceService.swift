import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `places.*` group: the projects' main checkouts on the host's machine, through ``PlaceKeeper``.
struct PlaceService: CallService {
    let keeper: PlaceKeeper

    var group: String { "places" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(PlaceCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        do {
            if let reply = await streams(request, call: call) { return reply }
            let reply = try await value(request)
            switch request {
            case .open, .remove, .restore: call.changed(.workspaces, key: "")
            default: break
            }
            return reply
        } catch let error as RPCErrorObject {
            throw error
        } catch {
            throw PlaceKeeper.hostError(error)
        }
    }

    /// The answer to a call whose answer goes on a stream that stays open; `nil` for any other.
    private func streams(_ request: PlaceCall, call: HostCall) async -> CallReply? {
        let keeper = keeper
        switch request {
        case .clone(let project, let origin, let path):
            return .live { stream in await keeper.clone(project, origin: origin, at: path, stream: stream) }
        case .bundleBytes(let id, let from):
            return .live { stream in await keeper.bundleBytes(id, from: from, to: stream) }
        case .receiveBundle(let id, let project, let path, let origin, let bundle, let upload):
            // Opened before the answer: the first bytes may come before it.
            let bytes = await call.connection.inboundStream(upload)
            let receipt = PlaceReceipt(id: id, project: project, path: path, origin: origin, bundle: bundle)
            return .live { stream in await keeper.receiveBundle(receipt, bytes: bytes, stream: stream) }
        default:
            return nil
        }
    }

    /// The answer to any other call.
    private func value(_ request: PlaceCall) async throws -> CallReply {
        switch request {
        case .info(let path): return .value(try await keeper.info(path))
        case .list: return .streamed(await keeper.list())
        case .open(let project, let path): return .value(try await keeper.adopt(project, at: path))
        case .sendBundle(let id, let path): return .value(try await keeper.sendBundle(id, from: path))
        case .remove(let path): return .value(try await keeper.remove(path))
        case .restore(let id): return .value(try await keeper.restore(id))
        case .cancel(let path): await keeper.cancel(path)
        case .dropBundle(let id): await keeper.dropBundle(id)
        case .purge(let id): try await keeper.purge(id)
        case .clone, .bundleBytes, .receiveBundle: break
        }
        return .value(Empty())
    }
}

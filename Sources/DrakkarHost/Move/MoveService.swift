import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `move.*` group: the host's side of a workspace moving between machines, through ``WorkspaceMover``.
struct MoveService: CallService {
    let mover: WorkspaceMover
    /// The sessions that move with a workspace, which an estimate counts.
    let sessions: SessionMover

    var group: String { "move" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(MoveCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        do {
            if let reply = try await bytes(request, call: call) { return reply }
            if let reply = try await source(request) { return reply }
            return try await target(request)
        } catch let refusal as MoveRefusal {
            throw HostError.move(refusal)
        } catch let error as GitError {
            throw HostError.git(error)
        } catch let error as WorktreeError {
            throw HostError.worktree(error)
        }
    }

    /// The answer to a call that sends or takes a part's bytes; `nil` for any other.
    private func bytes(_ request: MoveCall, call: HostCall) async throws -> CallReply? {
        let mover = mover
        switch request {
        case .export(let id, let part, let from):
            return .live { stream in await mover.export(id, part: part, from: from, to: stream) }
        case .import(let id, let part, let package, let from, let upload):
            // Opened before the answer: the first bytes may come before it.
            let incoming = MoveUpload(
                part: part,
                package: package,
                offset: from,
                bytes: await call.connection.inboundStream(upload)
            )
            return .live { stream in await mover.receive(id, incoming, stream: stream) }
        default:
            return nil
        }
    }

    /// The answer to a step of the machine the workspace leaves, or to one of either; `nil` for one of the target.
    private func source(_ request: MoveCall) async throws -> CallReply? {
        switch request {
        case .estimate(let workspace, let copy):
            var (estimate, id) = try await mover.estimate(workspace: workspace, copyLines: copy)
            estimate.sessions = try await sessions.size(of: workspace, workspaceID: id)
            estimate.agentsLeft = await sessions.agentsLeavingSessions(of: workspace)
            return .value(estimate)
        case .prepare(let id, let workspace, let copy):
            return .streamed(try await mover.prepare(id, workspace: workspace, copyLines: copy))
        case .pack(let id, let known):
            return .value(try await mover.pack(id, known: known))
        case .recheck(let id):
            try await mover.recheck(id)
        case .release(let id):
            try await mover.release(id)
        case .abort(let id):
            try await mover.abort(id)
        case .finish(let id):
            try await mover.finish(id)
        case .status(let id):
            return .value(mover.status(id))
        case .list:
            return .streamed(mover.list())
        default:
            return nil
        }
        return .value(Empty())
    }

    /// The answer to a step of the machine the workspace moves to.
    private func target(_ request: MoveCall) async throws -> CallReply {
        switch request {
        case .check(let id, let source, let project, let layout):
            return .streamed(try await mover.check(id, source: source, project: project, layout: layout))
        case .verify(let id):
            try await mover.verify(id)
            return .value(Empty())
        case .commit(let id, let from, let to):
            return .value(try await mover.commit(id, from: from, to: to))
        default:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a step of a move")
        }
    }
}

import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct ProjectsService: CallService {
    let projects: EngineProjects
    let addresses: WorkspaceAddresses

    var group: String { "projects" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(ProjectsCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .list:
            return .streamed(await projects.list())
        case .workspaces(let project):
            return .streamed(try await workspaces(of: project))
        case .tell(let told):
            guard call.peer == .window else { throw HostError.unauthorized }
            if projects.changed(to: told) { call.changed(.workspaces, key: "") }
            return .value(Empty())
        }
    }

    private func workspaces(of id: ProjectID) async throws(HostError) -> [ProjectWorkspace] {
        let project = try await addresses.read(id)
        return ([project.main] + project.workspaces).map { ProjectWorkspace($0, of: project) }
    }
}

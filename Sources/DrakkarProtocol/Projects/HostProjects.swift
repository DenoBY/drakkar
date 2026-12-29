import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct HostProjects: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    package func list() async throws(HostError) -> HostProjectList {
        try await read(.list)
    }

    package func workspaces(of project: ProjectID) async throws(HostError) -> [ProjectWorkspace] {
        try await read(.workspaces(project: project))
    }

    package func tell(_ projects: WindowProjects) async throws(HostError) {
        let call = ProjectsCall.tell(projects)
        let _: Empty = try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    private func read<Value: Decodable>(_ call: ProjectsCall) async throws(HostError) -> Value {
        let method = RPCMethod<ProjectsCall, StreamedAnswer>(call.method, changesState: call.changesState)
        let opened = try await client.open(method, call)
        return try await StreamedAnswer.readOutcome(Value.self, from: opened.stream)
    }
}

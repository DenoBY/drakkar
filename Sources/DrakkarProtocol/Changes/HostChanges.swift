import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct HostChanges: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    package func summary(of address: WorkspaceAddress) async throws(HostError) -> ChangeSummary {
        try await read(.summary(address: address))
    }

    package func list(of address: WorkspaceAddress) async throws(HostError) -> ChangeList {
        try await read(.list(address: address))
    }

    package func diff(of path: String, in address: WorkspaceAddress) async throws(HostError) -> ChangedFileDiff {
        try await read(.diff(address: address, path: path))
    }

    package func content(of path: String, in address: WorkspaceAddress) async throws(HostError) -> ChangedFileContent {
        try await read(.content(address: address, path: path))
    }

    private func read<Value: Decodable>(_ call: ChangesCall) async throws(HostError) -> Value {
        let method = RPCMethod<ChangesCall, StreamedAnswer>(call.method, changesState: call.changesState)
        let opened = try await client.open(method, call)
        return try await StreamedAnswer.readOutcome(Value.self, from: opened.stream)
    }
}

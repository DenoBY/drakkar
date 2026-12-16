import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// The in-repository folder and workspace keep their former wire names, so hosts and clients of other builds read them.
@Suite("In-repository names on the wire")
struct InRepositoryWireTests {
    private static let project = URL(filePath: "/projects/app/", directoryHint: .isDirectory)

    private func text(_ value: some Encodable) throws -> String {
        try #require(String(bytes: try RPCCoding.encode(value), encoding: .utf8))
    }

    @Test("Layout and inventory calls carry the folder as legacyFolder")
    func callsCarryLegacyFolder() throws {
        let calls: [WorkspaceCall] = [
            .layout(project: Self.project, root: nil, inRepositoryFolder: ".worktrees", isRepository: true),
            .inventory(repository: Self.project, inRepositoryFolder: ".worktrees", drakkarRoot: nil),
        ]
        for call in calls {
            let encoded = try text(call)
            #expect(encoded.contains("\"legacyFolder\""))
            #expect(!encoded.contains("inRepositoryFolder"))
            #expect(try RPCCoding.decode(WorkspaceCall.self, from: Array(encoded.utf8)) == call)
        }
    }

    @Test("An in-repository workspace goes out as legacyWorkspace")
    func kindCarriesLegacyWorkspace() throws {
        let encoded = try text(WorktreeKind.inRepositoryWorkspace)
        #expect(encoded.contains("\"legacyWorkspace\""))
        #expect(!encoded.contains("inRepositoryWorkspace"))
        #expect(try RPCCoding.decode(WorktreeKind.self, from: Array(encoded.utf8)) == .inRepositoryWorkspace)
    }
}

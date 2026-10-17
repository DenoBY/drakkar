import DrakkarCore
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Ask claude to set up: the request")
struct SetupAssistantPromptTests {
    private let prompt = SetupAssistant.prompt

    @Test("The request asks for the workspace file with the keys Drakkar reads")
    func workspaceFile() {
        #expect(prompt.contains("Write \(WorkspaceConfig.relativePath)"))
        for key in ["setup", "teardown", "copy"] {
            #expect(prompt.contains("\"\(key)\""), "missing key \(key)")
        }
    }

    @Test("The request shares the main checkout's services and gives each workspace its own database")
    func servicesAndDatabase() {
        #expect(prompt.contains("Reuse the services the main checkout already runs"))
        #expect(prompt.contains("do not start a second copy of the stack"))
        #expect(prompt.contains("its own database and test database on the shared server"))
        #expect(prompt.contains("<app>_$\(WorkspaceEnvironment.key)"))
        #expect(prompt.contains("<app>_test_$\(WorkspaceEnvironment.key)"))
        #expect(prompt.contains("Teardown drops only databases whose names contain $\(WorkspaceEnvironment.key)"))
    }

    @Test("The request takes ports from the workspace's block, never from its index")
    func ports() {
        let block = PortBlockAllocator.standard.blockSize
        #expect(prompt.contains("$\(WorkspaceEnvironment.portCount) (\(block)) free ports"))
        #expect(prompt.contains("starting at $\(WorkspaceEnvironment.portBase)"))
        #expect(prompt.contains("$\(WorkspaceEnvironment.port) is the same first port"))
        #expect(prompt.contains("never compute ports from $\(WorkspaceEnvironment.index)"))
    }

    @Test("The request says teardown of a linked workspace gets no DRAKKAR_LINKED_ paths")
    func linkedTeardown() {
        #expect(prompt.contains("$\(WorkspaceEnvironment.linkedPrefix)<PROJECT>"))
        #expect(prompt.contains("teardown runs after the link is gone and does not"))
    }

    @Test("The request asks before editing code and puts helper scripts in .drakkar/")
    func asksBeforeEditing() {
        #expect(prompt.contains("list the exact changes and ask before editing application code"))
        #expect(prompt.contains("Put helper scripts in .drakkar/."))
        #expect(prompt.contains("idempotent"))
    }

    @Test("Every variable the request names is one Drakkar sets for a workspace")
    func variablesExist() throws {
        let known: Set<String> = [
            WorkspaceEnvironment.workspace, WorkspaceEnvironment.index, WorkspaceEnvironment.key,
            WorkspaceEnvironment.port, WorkspaceEnvironment.portBase, WorkspaceEnvironment.portCount,
            WorkspaceEnvironment.linkedPrefix,
        ]
        let named = Set(prompt.matches(of: /\$([A-Z_]+)/).map { String($0.output.1) })
        #expect(!named.isEmpty)
        #expect(named.subtracting(known).isEmpty, "unknown: \(named.subtracting(known).sorted())")
    }
}

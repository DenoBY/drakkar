import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Ask claude to set up: one guide with workspace_settings")
struct SetupGuideTests {
    @Test("The request is the guide's request, then the current settings; workspace_settings gives its rules")
    func requestIsTheGuide() {
        let snapshot = WorkspaceSettingsSnapshot(
            source: .drakkar,
            setup: nil,
            teardown: nil,
            copy: [],
            copyFromRepository: false,
            repositoryCommands: nil,
            isApproved: true,
            isSkipped: false
        )
        let prompt = SetupAssistant.prompt(current: snapshot, agents: AgentDefinitions.known.registry)
        #expect(
            prompt.hasPrefix(
                WorkspaceSetupGuide.request(agents: AgentDefinitions.known.registry) + "\n\nCurrent settings: {"
            )
        )
        #expect(
            prompt.contains(
                "\n\n" + WorkspaceSetupGuide.rules(agents: AgentDefinitions.known.registry) + "\n\nCurrent settings: "
            )
        )
    }

    @Test("A folder's requests are the guide's rules, then the folder's; workspace_settings of a project keeps its own")
    func folderRequestsAddFolderRules() {
        for request in [
            WorkspaceSetupGuide.request(project: "xyz-backend", folder: "xyz", agents: AgentDefinitions.known.registry),
            WorkspaceSetupGuide.request(allProjectsOf: "xyz", agents: AgentDefinitions.known.registry),
        ] {
            #expect(request.hasPrefix("Set up Drakkar workspaces for "))
            #expect(
                request.hasSuffix(
                    ".\n\n" + WorkspaceSetupGuide.rules(agents: AgentDefinitions.known.registry) + "\n\n"
                        + WorkspaceSetupGuide.folderRules
                )
            )
        }
        #expect(
            !WorkspaceSetupGuide.request(agents: AgentDefinitions.known.registry).contains(
                WorkspaceSetupGuide.folderRules
            )
        )
        #expect(!WorkspaceSetupGuide.rules(agents: AgentDefinitions.known.registry).contains("Projects of a folder"))
    }
}

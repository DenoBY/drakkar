import DrakkarCore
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
        let prompt = SetupAssistant.prompt(current: snapshot)
        #expect(prompt.hasPrefix(WorkspaceSetupGuide.request + "\n\nCurrent settings: {"))
        #expect(prompt.contains("\n\n" + WorkspaceSetupGuide.rules + "\n\nCurrent settings: "))
    }
}

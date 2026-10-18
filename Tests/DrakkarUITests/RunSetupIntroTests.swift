import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Run this setup?: the intro")
struct RunSetupIntroTests {
    private static let workspace = URL(filePath: "/tmp/ws-1")
    private static let commands = WorkspaceCommands(setup: "make up", teardown: nil)

    @Test("Commands allowed on this Mac whose scripts changed name no file and no author, as an agent's do")
    func thisMacNamesNoFile() {
        let thisMac = SetupApproval(
            workspace: Self.workspace,
            command: "make up",
            commands: Self.commands,
            agent: .claude,
            origin: .thisMac
        )
        let agent = SetupApproval(
            workspace: Self.workspace,
            command: "make up",
            commands: Self.commands,
            agent: .claude,
            origin: .agent(.claude)
        )
        #expect(
            RunSetupDialog.introText(for: thisMac, runs: " Then.").string
                == "Check these commands before they run. Then."
        )
        #expect(RunSetupDialog.introText(for: agent, runs: "").string == "Check these commands before they run.")
    }

    @Test("The repository's commands name the file they come from")
    func repositoryNamesFile() {
        let repository = SetupApproval(
            workspace: Self.workspace,
            command: "make up",
            commands: Self.commands,
            agent: .claude,
            origin: .repository
        )
        #expect(
            RunSetupDialog.introText(for: repository, runs: "").string
                == "These commands come from .drakkar/workspace.json in the repository, not from you."
        )
    }
}

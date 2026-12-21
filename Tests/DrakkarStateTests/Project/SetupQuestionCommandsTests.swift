import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Run this setup?: the commands it shows")
struct SetupQuestionCommandsTests {
    private static let workspace = URL(filePath: "/tmp/ws-1")

    private static func approval(
        command: String,
        _ commands: WorkspaceCommands,
        runs: PendingWorkspaceCommands.Command = .setup
    ) -> SetupApproval {
        SetupApproval(workspace: workspace, command: command, commands: commands, agent: .claude, runs: runs)
    }

    @Test("Setup, full setup and teardown are shown in that order, each under its label, blank ones left out")
    func orderAndLabels() {
        let commands = WorkspaceCommands(setup: "make up", teardown: "make down", fullSetup: "  \n")
        let shown = Self.approval(command: "make up", commands).shownCommands
        #expect(shown.map(\.kind) == [.setup, .teardown])
        #expect(shown.map(\.label) == ["Setup", "Teardown"])
        #expect(shown.map(\.text) == ["make up", "make down"])
        let full = WorkspaceCommands(setup: "make up", teardown: "make down", fullSetup: "make full")
        let labels = Self.approval(command: "make up", full).shownCommands.map(\.label)
        #expect(labels == ["Setup", "Full setup", "Teardown"])
    }

    @Test("A question about the setup shows the command that runs when the set names none")
    func setupFromTheCommandThatRuns() {
        let commands = WorkspaceCommands(setup: nil, teardown: "make down")
        #expect(Self.approval(command: "make up", commands).shownCommands.map(\.text) == ["make up", "make down"])
    }

    @Test("A question of Run full setup shows no setup when there is none")
    func fullSetupWithoutSetup() {
        let commands = WorkspaceCommands(setup: nil, teardown: nil, fullSetup: "make full")
        let approval = Self.approval(command: "make full", commands, runs: .fullSetup)
        #expect(approval.shownCommands == [SetupQuestionCommand(kind: .fullSetup, text: "make full")])
        #expect(!approval.hasSetup)
        #expect(approval.hasFullSetup)
    }

    private static func project(_ name: String, _ commands: WorkspaceCommands, origin: SetupOrigin)
        -> GroupSetupQuestionProject
    {
        GroupSetupQuestionProject(
            name: name,
            root: URL(filePath: "/tmp/shop/\(name)"),
            commands: commands,
            origin: origin,
            changedFiles: []
        )
    }

    @Test("A folder's question shows each project's commands by one rule; all must come from files to name them")
    func group() {
        let api = Self.project("api", WorkspaceCommands(setup: "make up", teardown: " "), origin: .repository)
        let web = Self.project(
            "web",
            WorkspaceCommands(setup: nil, teardown: "make down", fullSetup: "make full"),
            origin: .agent(.claude)
        )
        #expect(api.shownCommands.map(\.label) == ["Setup"])
        #expect(web.shownCommands.map(\.label) == ["Full setup", "Teardown"])
        let fromFiles = GroupSetupApproval(workspace: Self.workspace, agent: .claude, projects: [api])
        #expect(fromFiles.comesFromRepositoryFiles)
        #expect(!fromFiles.hasFullSetup)
        let mixed = GroupSetupApproval(workspace: Self.workspace, agent: .claude, projects: [api, web])
        #expect(!mixed.comesFromRepositoryFiles)
        #expect(mixed.hasFullSetup)
    }
}

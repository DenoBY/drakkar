import DrakkarModel
import DrakkarServices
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
                == "These commands come from .drakkar/workspace/workspace.json in the repository, not from you."
        )
    }

    @Test("A full setup is named between the setup and the teardown, for a workspace and for a batch")
    func namesFullSetup() {
        let commands = WorkspaceCommands(setup: "make up", teardown: "make down", fullSetup: "make full")
        let approval = SetupApproval(workspace: Self.workspace, command: "make up", commands: commands, agent: .claude)
        #expect(
            RunSetupDialog.runsText(for: approval, in: "ws-4")
                == " Drakkar runs them in ws-4 before claude starts, the full setup only when you or claude ask,"
                + " and the teardown before Delete."
        )
        #expect(
            RunSetupDialog.runsText(for: approval, in: nil)
                == " Drakkar runs them in each new workspace before its claude starts, the full setup only when you"
                + " or claude ask, and the teardown before Delete."
        )
        let light = SetupApproval(
            workspace: Self.workspace,
            command: "make up",
            commands: Self.commands,
            agent: .claude
        )
        #expect(
            RunSetupDialog.runsText(for: light, in: "ws-4")
                == " Drakkar runs them in ws-4 before claude starts, and the teardown before Delete."
        )
    }

    @Test("Run full setup's question says the full setup runs now, and names the setup only when there is one")
    func fullSetupQuestion() {
        var approval = SetupApproval(
            workspace: Self.workspace,
            command: "make full",
            commands: WorkspaceCommands(setup: "make up", teardown: nil, fullSetup: "make full"),
            agent: .claude,
            startsAgent: false,
            runs: .fullSetup
        )
        #expect(
            RunSetupDialog.runsText(for: approval, in: "ws-4")
                == " Drakkar runs the full setup in ws-4 now, while claude runs, the setup in each new"
                + " workspace before its claude starts, and the teardown before Delete."
        )
        approval.commands.setup = nil
        #expect(
            RunSetupDialog.runsText(for: approval, in: "ws-4")
                == " Drakkar runs the full setup in ws-4 now, while claude runs, and the teardown before Delete."
        )
    }

    private static func project(_ name: String, origin: SetupOrigin) -> GroupSetupQuestionProject {
        GroupSetupQuestionProject(
            name: name,
            root: URL(filePath: "/tmp/xyz/\(name)"),
            commands: commands,
            origin: origin,
            changedFiles: []
        )
    }

    @Test("A folder's workspace names each project's file when every project's commands come from it")
    func groupNamesFiles() {
        let approval = GroupSetupApproval(
            workspace: Self.workspace,
            agent: .claude,
            projects: [Self.project("xyz-backend", origin: .repository), Self.project("admin", origin: .repository)]
        )
        #expect(
            RunSetupDialog.groupIntroText(for: approval, workspace: "auth").string
                == "These commands come from .drakkar/workspace/workspace.json in these projects, not from you. Drakkar runs "
                + "each in its project's folder of auth before claude starts, and the teardown before Delete."
        )
        #expect(RunSetupDialog.file(of: approval.projects[0]) == "xyz-backend/.drakkar/workspace/workspace.json")
    }

    @Test("Both questions end with one note, naming the project or each project")
    func rememberedNote() {
        #expect(
            RunSetupDialog.rememberedNote(for: "shop").stringValue
                == "Remembered for shop. Ask again when the commands or the files in .drakkar/workspace/ change."
        )
        #expect(
            RunSetupDialog.rememberedNote(for: "each project").stringValue
                == "Remembered for each project. Ask again when the commands or the files in .drakkar/workspace/ change."
        )
    }

    @Test("Both questions are one card: ↵ runs, Esc skips")
    func questionCard() {
        var answers: [String] = []
        let dialog = RunSetupDialog.question(
            accessory: RunSetupDialog.accessoryLabel("shop · ws-1"),
            body: SetupDialogBody([RunSetupDialog.rememberedNote(for: "shop")]),
            onRun: { answers.append("run") },
            onSkip: { answers.append("skip") }
        )
        dialog.onDefault?()
        dialog.onCancel?()
        #expect(answers == ["run", "skip"])
    }

    @Test("A folder's workspace with an agent's commands among them names no file for them")
    func groupAgentNamesNoFile() {
        let approval = GroupSetupApproval(
            workspace: Self.workspace,
            agent: .claude,
            projects: [
                Self.project("xyz-backend", origin: .repository), Self.project("admin", origin: .agent(.claude)),
            ]
        )
        #expect(
            RunSetupDialog.groupIntroText(for: approval, workspace: "auth").string.hasPrefix(
                "Check these commands before they run. Drakkar runs each in its project's folder of auth"
            )
        )
        #expect(RunSetupDialog.file(of: approval.projects[1]) == nil)
    }
}

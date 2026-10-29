import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: the box over commands waiting for Allow")
struct WorkspaceSettingsAllowBoxTests {
    private static let commands = WorkspaceCommands(setup: "make up", teardown: "make down", fullSetup: "make full")

    private func pending(
        _ authors: [PendingWorkspaceCommands.Command: PendingWorkspaceCommands.Author],
        commands: WorkspaceCommands = commands
    ) throws -> WorkspaceCommandsAwaitingAllow {
        let pending = try #require(
            PendingWorkspaceCommands(authors: authors, setup: "make up", teardown: "make down", fullSetup: "make full")
        )
        return WorkspaceCommandsAwaitingAllow(by: pending.by, commands: commands, waiting: pending.waiting)
    }

    private func head(_ authors: [PendingWorkspaceCommands.Command: PendingWorkspaceCommands.Author]) throws -> String {
        WorkspaceSettingsForm.allowHead(try pending(authors))
    }

    @Test("The agent changed what waits, named in the order of the fields")
    func agentHead() throws {
        #expect(
            try head([.setup: .agent(.claude), .teardown: .agent(.claude)])
                == "The agent changed the setup and teardown. They run only after you allow them:"
        )
        #expect(try head([.setup: .agent(.claude)]) == "The agent changed the setup. It runs only after you allow it:")
        #expect(
            try head([.teardown: .agent(.claude)]) == "The agent changed the teardown. It runs only after you allow it:"
        )
        #expect(
            try head([.teardown: .agent(.claude), .fullSetup: .agent(.claude), .setup: .agent(.claude)])
                == "The agent changed the setup, full setup and teardown. They run only after you allow them:"
        )
    }

    @Test("Moved from the file only while every command that waits moved from it")
    func movedOnlyWhenAllMoved() throws {
        #expect(
            try head([.setup: .projectFile])
                == "The setup moved from .drakkar/workspace.json. It runs only after you allow it:"
        )
        #expect(
            try head([.setup: .projectFile, .teardown: .projectFile])
                == "The setup and teardown moved from .drakkar/workspace.json. They run only after you allow them:"
        )
        #expect(
            try head([.setup: .projectFile, .teardown: .agent(.claude)])
                == "The agent changed the setup and teardown. They run only after you allow them:"
        )
        #expect(
            try head([.fullSetup: .projectFile])
                == "The full setup moved from .drakkar/workspace.json. It runs only after you allow it:"
        )
    }

    @Test("The box lists only what waits, with labels, above the first field it is about")
    func commandsAndPlace() throws {
        let both = try pending([.setup: .agent(.claude), .teardown: .agent(.claude)])
        #expect(
            WorkspaceSettingsForm.allowCommands(both) == [
                AllowCommand(command: .setup, label: "Setup", text: "make up"),
                AllowCommand(command: .teardown, label: "Teardown", text: "make down"),
            ]
        )
        #expect(WorkspaceSettingsForm.allowBoxField(both) == .setup)
        let teardown = try pending([.teardown: .agent(.claude)])
        #expect(WorkspaceSettingsForm.allowCommands(teardown).map(\.label) == ["Teardown"])
        #expect(WorkspaceSettingsForm.allowBoxField(teardown) == .teardown)
        #expect(WorkspaceSettingsForm.allowBoxField(try pending([.fullSetup: .agent(.claude)])) == .fullSetup)
        // A command that clears the user's shows as removed, not as an empty line.
        let cleared = try pending(
            [.setup: .agent(.claude)],
            commands: WorkspaceCommands(setup: "", teardown: "make down")
        )
        #expect(
            WorkspaceSettingsForm.allowCommands(cleared) == [AllowCommand(command: .setup, label: "Setup", text: nil)]
        )
    }

    @Test("A command the user edited shows their text with Your edit, and the head names only the agent's left")
    func editedCommands() throws {
        let all = try pending([.setup: .agent(.claude), .fullSetup: .agent(.claude), .teardown: .agent(.claude)])
        #expect(
            WorkspaceSettingsForm.allowHead(all, edited: [.setup])
                == "The agent changed the full setup and teardown. They run only after you allow them:"
        )
        #expect(
            WorkspaceSettingsForm.allowHead(all, edited: [.setup, .teardown])
                == "The agent changed the full setup. It runs only after you allow it:"
        )
        // With every command edited the head still says what the agent changed.
        #expect(
            WorkspaceSettingsForm.allowHead(all, edited: [.setup, .fullSetup, .teardown])
                == "The agent changed the setup, full setup and teardown. They run only after you allow them:"
        )
        #expect(
            WorkspaceSettingsForm.allowCommands(all, edited: [.setup: "make up --build", .teardown: " "]) == [
                AllowCommand(command: .setup, label: "Setup", text: "make up --build", isEdited: true),
                AllowCommand(command: .fullSetup, label: "Full setup", text: "make full"),
                AllowCommand(command: .teardown, label: "Teardown", text: nil, isEdited: true),
            ]
        )
        #expect(WorkspaceSettingsForm.yourEditCaption == "Your edit: Allow saves it")
    }
}

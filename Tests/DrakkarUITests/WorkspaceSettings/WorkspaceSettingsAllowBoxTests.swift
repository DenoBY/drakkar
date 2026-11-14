import DrakkarModel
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
                == "The setup moved from .drakkar/workspace/workspace.json. It runs only after you allow it:"
        )
        #expect(
            try head([.setup: .projectFile, .teardown: .projectFile])
                == "The setup and teardown moved from .drakkar/workspace/workspace.json. They run only after you allow them:"
        )
        #expect(
            try head([.setup: .projectFile, .teardown: .agent(.claude)])
                == "The agent changed the setup and teardown. They run only after you allow them:"
        )
        #expect(
            try head([.fullSetup: .projectFile])
                == "The full setup moved from .drakkar/workspace/workspace.json. It runs only after you allow it:"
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
            WorkspaceSettingsForm.allowHead(all, edited: [.setup: "mine"])
                == "The agent changed the full setup and teardown. They run only after you allow them:"
        )
        #expect(
            WorkspaceSettingsForm.allowHead(all, edited: [.setup: "mine", .teardown: "my down"])
                == "The agent changed the full setup. It runs only after you allow it:"
        )
        // With every command edited the head still says what the agent changed.
        #expect(
            WorkspaceSettingsForm.allowHead(all, edited: [.setup: "a", .fullSetup: "b", .teardown: "c"])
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

    /// `waiting` with `removed` among them going, the rest with new text.
    private func removal(
        _ waiting: Set<PendingWorkspaceCommands.Command>,
        removed: Set<PendingWorkspaceCommands.Command>,
        by author: PendingWorkspaceCommands.Author = .agent(.claude)
    ) -> WorkspaceCommandsAwaitingAllow {
        WorkspaceCommandsAwaitingAllow(
            by: author,
            commands: WorkspaceCommands(
                setup: removed.contains(.setup) ? nil : "make up",
                teardown: removed.contains(.teardown) ? nil : "make down",
                fullSetup: removed.contains(.fullSetup) ? nil : "make full"
            ),
            waiting: waiting
        )
    }

    @Test("Only removals: the head says it applies after Allow and the box lists nothing")
    func onlyRemovalsHead() {
        let one = removal([.fullSetup], removed: [.fullSetup])
        #expect(
            WorkspaceSettingsForm.allowHead(one)
                == "The agent removed the full setup. This applies only after you allow it."
        )
        #expect(WorkspaceSettingsForm.allowBoxCommands(one).isEmpty)

        let two = removal([.setup, .teardown], removed: [.setup, .teardown])
        #expect(
            WorkspaceSettingsForm.allowHead(two)
                == "The agent removed the setup and teardown. This applies only after you allow it."
        )
        #expect(WorkspaceSettingsForm.allowBoxCommands(two).isEmpty)
    }

    @Test("A change and a removal: the head names both, the removal is one line of the box")
    func mixHead() {
        let mix = removal([.setup, .teardown], removed: [.teardown])
        #expect(
            WorkspaceSettingsForm.allowHead(mix)
                == "The agent changed the setup and removed the teardown. This applies only after you allow it:"
        )
        #expect(
            WorkspaceSettingsForm.allowBoxCommands(mix) == [
                AllowCommand(command: .setup, label: "Setup", text: "make up"),
                AllowCommand(command: .teardown, label: "Teardown", text: nil),
            ]
        )
    }

    @Test("Moved from the file: a removal says it was removed from the file")
    func fileHeads() {
        #expect(
            WorkspaceSettingsForm.allowHead(removal([.fullSetup], removed: [.fullSetup], by: .projectFile))
                == "The full setup was removed from .drakkar/workspace/workspace.json. This applies only after you allow it."
        )
        #expect(
            WorkspaceSettingsForm.allowHead(removal([.setup, .teardown], removed: [.teardown], by: .projectFile))
                == "The setup moved from .drakkar/workspace/workspace.json and the teardown was removed from it. "
                + "This applies only after you allow it:"
        )
        #expect(
            WorkspaceSettingsForm.allowHead(
                removal([.setup, .teardown], removed: [.setup, .teardown], by: .projectFile)
            )
                == "The setup and teardown were removed from .drakkar/workspace/workspace.json. "
                + "This applies only after you allow it."
        )
    }

    @Test("The user's edits: a cleared field over a change, over a removal, and their text over a removal")
    func editHeads() {
        let changed = removal([.setup], removed: [])
        #expect(
            WorkspaceSettingsForm.allowHead(changed, edited: [.setup: ""])
                == "The agent changed the setup. Your edit removes it. This applies only after you allow it:"
        )
        #expect(
            WorkspaceSettingsForm.allowBoxCommands(changed, edited: [.setup: ""]) == [
                AllowCommand(command: .setup, label: "Setup", text: nil, isEdited: true)
            ]
        )

        let other = removal([.setup, .fullSetup], removed: [])
        #expect(
            WorkspaceSettingsForm.allowHead(other, edited: [.setup: ""])
                == "The agent changed the full setup. This applies only after you allow it:"
        )

        // Clearing the field says what the agent said: no edit, as the folder's box shows too.
        let removed = removal([.fullSetup], removed: [.fullSetup])
        #expect(
            WorkspaceSettingsForm.allowHead(removed, edited: [.fullSetup: " "])
                == "The agent removed the full setup. This applies only after you allow it."
        )
        #expect(WorkspaceSettingsForm.allowBoxCommands(removed, edited: [.fullSetup: " "]).isEmpty)
        #expect(
            WorkspaceSettingsForm.allowCommands(removed, edited: [.fullSetup: " "]) == [
                AllowCommand(command: .fullSetup, label: "Full setup", text: nil, isEdited: false)
            ]
        )

        #expect(
            WorkspaceSettingsForm.allowHead(removed, edited: [.fullSetup: "make mine"])
                == "The agent removed the full setup. Your edit replaces it. This applies only after you allow it:"
        )
        #expect(
            WorkspaceSettingsForm.allowBoxCommands(removed, edited: [.fullSetup: "make mine"]) == [
                AllowCommand(command: .fullSetup, label: "Full setup", text: "make mine", isEdited: true)
            ]
        )

        let both = removal([.setup, .teardown], removed: [.setup, .teardown])
        #expect(
            WorkspaceSettingsForm.allowHead(both, edited: [.setup: "a", .teardown: "b"])
                == "The agent removed the setup and teardown. Your edits replace them. "
                + "This applies only after you allow it:"
        )
        let mix = removal([.setup, .teardown], removed: [.teardown])
        #expect(
            WorkspaceSettingsForm.allowHead(mix, edited: [.setup: "", .teardown: "b"])
                == "The agent changed the setup and removed the teardown. Your edits change them. "
                + "This applies only after you allow it:"
        )
    }

    @Test("Text typed over a new text alone keeps the head as it was")
    func typedOverChangeKeepsHead() {
        #expect(
            WorkspaceSettingsForm.allowHead(removal([.setup], removed: []), edited: [.setup: "mine"])
                == "The agent changed the setup. It runs only after you allow it:"
        )
    }
}

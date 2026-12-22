import DrakkarModel
import Foundation

/// A command "Run this setup?" shows: Run approves exactly the text shown.
package struct SetupQuestionCommand: Sendable, Hashable {
    package var kind: PendingWorkspaceCommands.Command
    package var text: String

    package var label: String { Self.label(of: kind) }

    package static let order: [PendingWorkspaceCommands.Command] = [.setup, .fullSetup, .teardown]

    package static func label(of kind: PendingWorkspaceCommands.Command) -> String {
        kind.pick(setup: "Setup", teardown: "Teardown", fullSetup: "Full setup")
    }

    /// Returns `command` as written, `nil` when it is blank.
    package static func nonEmpty(_ command: String?) -> String? {
        let trimmed = command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : command
    }

    static func shown(_ commands: WorkspaceCommands) -> [SetupQuestionCommand] {
        order.compactMap { kind in
            nonEmpty(kind.pick(setup: commands.setup, teardown: commands.teardown, fullSetup: commands.fullSetup))
                .map { SetupQuestionCommand(kind: kind, text: $0) }
        }
    }
}

extension SetupApproval {
    package var shownCommands: [SetupQuestionCommand] {
        var commands = commands
        // The commands Run approves, not ones read later: the file may have changed since. A question
        // of Run full setup may have no setup.
        if commands.setup == nil, runs == .setup { commands.setup = command }
        return SetupQuestionCommand.shown(commands)
    }

    package var hasSetup: Bool { SetupQuestionCommand.nonEmpty(commands.setup) != nil }

    package var hasFullSetup: Bool { SetupQuestionCommand.nonEmpty(commands.fullSetup) != nil }
}

extension GroupSetupQuestionProject {
    package var shownCommands: [SetupQuestionCommand] { SetupQuestionCommand.shown(commands) }
}

extension GroupSetupApproval {
    package var hasFullSetup: Bool {
        projects.contains { SetupQuestionCommand.nonEmpty($0.commands.fullSetup) != nil }
    }

    package var comesFromRepositoryFiles: Bool {
        projects.allSatisfy { $0.origin == .repository }
    }
}

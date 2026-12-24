import DrakkarModel
import Foundation

extension AskedWorkspaceCommands {
    package var text: AgentRequestText { AgentRequestText(verb, "command", isPlural: changed.count > 1) }

    package var names: String {
        let names = ordered.map { SetupQuestionCommand.label(of: $0).lowercased() }
        let joined =
            names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1] : names[0]
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    package var field: Command { ordered[0] }

    private var ordered: [Command] { SetupQuestionCommand.order.filter(changed.contains) }

    /// The whole text each command gets and the one that goes, named when the box is about several.
    ///
    /// - Parameter overField: True when the box stands over the fields, which show what works now: one command needs no
    ///   name there, and one that only goes no rows.
    /// - Returns: What comes in Added and what goes in Removed, command by command.
    package func rows(overField: Bool) -> [AllowRow] {
        let isOne = overField && changed.count == 1
        if isOne, verb == .remove { return [] }
        return ordered.flatMap { command in
            let label = isOne ? nil : SetupQuestionCommand.label(of: command)
            return [
                commands.text(of: command).map { AllowRow($0, in: .added, of: label) },
                WorkspaceConfig.normalizedCommand(working.text(of: command)).map {
                    AllowRow($0, in: .removed, of: label)
                },
            ].compactMap(\.self)
        }
    }
}

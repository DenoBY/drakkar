import Foundation

extension FlowLine {
    /// Whether the line runs something on this Mac and so needs the user's Allow before Drakkar runs it.
    ///
    /// Commands (on each message, when a role finishes, around tools, before finishing) and raw hooks
    /// run. So does a skill (or a "when the task fits" rule, which claude loads as a skill) whose text
    /// runs a command as it loads (`` !`cmd` ``, a ` ```! ` block), or whose folder holds an
    /// executable file. Other rules and skills, roles, reminders and plugin references do not.
    package var needsApproval: Bool {
        approvalParts != nil
    }

    /// The exact text the user approves for this line in `flow`, `nil` when it runs nothing.
    ///
    /// It covers the flow, the line id, the kind and everything that decides what runs and when: a
    /// changed command, hook or trigger gives a different text and needs Allow again. The title,
    /// `enabled` and time limit are not part of it. Fields are length-prefixed, so text moved from
    /// one field to the next does not give the same result.
    ///
    /// - Parameter flow: The slug of the flow the line belongs to.
    /// - Returns: The text an approval is keyed by.
    package func approvalText(inFlow flow: String) -> String? {
        guard let parts = approvalParts else { return nil }
        return ([flow, id, FlowFile.kindName(of: kind)] + parts).map { "\($0.utf8.count):\($0)" }.joined(
            separator: "\n"
        )
    }

    /// The fields that decide what the line runs and when, `nil` when it runs nothing.
    private var approvalParts: [String]? {
        switch kind {
        case .rule, .role, .plugin:
            return nil
        case .ruleWhenFits(let when, let text):
            guard FlowPluginContents.runs(body: text) != nil else { return nil }
            return [when, text]
        case .skill(let skill):
            guard skill.runsSomething else { return nil }
            // Every file of the folder by path, permission and content: any change asks again.
            let files = skill.files.flatMap { [$0.path, $0.executable ? "executable" : "", $0.digest] }
            return [skill.name, skill.when, skill.body] + files
        case .roleDone(let done):
            return [done.role, done.command]
        case .messageCommand(let command):
            return [command.command]
        case .toolCheck(let check):
            guard case .command(let command) = check.action else { return nil }
            return [check.timing.rawValue, check.tools, command]
        case .finishCheck(let check):
            guard case .command(let command) = check.action else { return nil }
            return [check.condition.rawValue, command]
        case .rawHook(let hook):
            return [hook.event, hook.matcher, hook.handler]
        }
    }
}

/// A line of a flow, by the flow's slug and the line's id.
package struct FlowLineRef: Sendable, Hashable {
    package var flow: String
    package var line: String

    package init(flow: String, line: String) {
        self.flow = flow
        self.line = line
    }
}

import DrakkarModel
import DrakkarServices
import Foundation

/// A yellow line under a line's name: what stands between it and working as it was meant to.
package enum FlowLineNote: Sendable, Hashable {
    /// It came over off from the format before, without what no agent has.
    case lost(String)
    case leftBehind(String)
    case cannotRun(String)

    package var text: String {
        switch self {
        case .lost(let text), .leftBehind(let text), .cannotRun(let text): text
        }
    }
}

extension FlowsPage {
    package static func kindLabel(of line: FlowLine) -> String {
        kindLabel(of: line.kind)
    }

    package static func kindLabel(of kind: FlowPlace.Kind) -> String {
        switch kind {
        case .rule: "Rule"
        case .skill: "Skill"
        case .subagent: "Subagent"
        case .hook: "Hook"
        }
    }

    /// The names of the files of `line` as its tabs go: a hook's scripts before the `hook.json` that calls them, of any
    /// other line the file with its text first.
    package static func files(of line: FlowLine) -> [String] {
        let main = line.place.mainFileName
        let others = line.files.map(\.path)
        return line.kind == .hook ? others + [main] : [main] + others
    }

    /// The notes of line `line` of `flow`, `missing` being the programs its scripts need that a machine lacks.
    package static func notes(of line: FlowLine, inFlow flow: String, missing: [String] = []) -> [FlowLineNote] {
        let lost = line.enabled ? nil : line.lost.map { FlowLineNote.lost(lostNote($0, agent: line.agent)) }
        let left = line.leftBehind.map { files in
            FlowLineNote.leftBehind(
                "Left out as the flow moved to files: \(files.joined(separator: ", ")). They are only in "
                    + "\(FileFlowStore.historyFolderName)/\(flow)."
            )
        }
        return [lost, left].compactMap(\.self) + missing.map { .cannotRun("A script of it can’t run: \($0).") }
    }

    private static func lostNote(_ loss: FlowLoss, agent: AgentKind?) -> String {
        let agent = agent?.displayName ?? "The agent"
        return switch loss {
        case .filesChanged:
            "It ran only when files changed, and \(agent) has no such hook. Turned on, it runs before every reply ends."
        case .handTo:
            "It handed the reply to a subagent, and \(agent) can’t do that by itself. Turned on, it only reminds the "
                + "agent to."
        case .blockOnce:
            "It stopped the agent once for each objection, and \(agent) has no such setting. Turned on, each failure "
                + "stops the agent."
        case .plugin: "Flows no longer load plugins: \(agent) installs them itself."
        case .unanswered: "An agent added it, and it was not answered before the flow became files."
        case .unreadable: "Its file could not be read as the flow moved to files. The text is as it was."
        }
    }

    package static func refusalReason(of line: FlowLine) -> String {
        let agent = line.agent?.displayName ?? "The agent"
        return line.kind == .hook
            ? "\(agent) refused this hook, so its tabs start without any \(agent) hooks of this flow"
            : "\(agent) refused this \(kindLabel(of: line).lowercased()), so its tabs start without it"
    }

    package static func refusedHooksReason(of agent: AgentKind) -> String {
        "\(agent.displayName) refused the hooks of this flow, so its tabs start without them"
    }

    package static func cutNote(_ cut: FlowRulesCut) -> String {
        "\(cut.agent.displayName) takes at most \(cut.limit.formatted(.number.locale(english))) characters of rules, and a "
            + "session gets more than that here: the last \(cut.omitted.formatted(.number.locale(english))) are left out."
    }

    private static let english = Locale(identifier: "en_US")

    /// What Ask agent to change… types for the agent, which the user finishes: `In my flow Default, rules/tone.md: `.
    package static func question(about line: FlowLine, in flow: Flow) -> String {
        // A name from someone else's flow.json: a line break in it would send the prompt.
        let name = flow.name.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
        return "In my flow \(name), \(line.place.mainPath): "
    }

    // MARK: - Editor

    /// What the editor of an empty line shows in grey: `What the agent should always keep in mind`.
    package static func placeholder(of line: FlowLine) -> String {
        line.kind == .rule ? "What the agent should always keep in mind" : ""
    }

    /// Whether the line's own text reads as prose, with the Markdown preview in its editor.
    package static func hasMarkdownPreview(_ line: FlowLine) -> Bool {
        line.place.mainFileName.hasSuffix(".md")
    }

    /// The text of a file of a line's folder for the editor; `nil` when it can't be shown, not UTF-8
    /// or binary, so it is read only.
    package static func editorText(of file: FlowLineFile) -> String? {
        guard !file.data.contains(0), let text = String(data: file.data, encoding: .utf8) else { return nil }
        return text
    }
}

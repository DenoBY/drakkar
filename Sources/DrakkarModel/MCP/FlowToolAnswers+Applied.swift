#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// What a flow tool answers once the Mac changed its flows as the agent asked.
extension FlowToolAnswers {
    /// `flow_line_save`: a line saved.
    ///
    /// - Parameters:
    ///   - flow: The flow's slug.
    ///   - line: The line's id.
    ///   - created: Whether the line is new.
    ///   - waiting: Whether it runs something and waits for the user's Allow.
    ///   - allowOnNotice: Whether the notice of the change offers Allow too.
    /// - Returns: The answer.
    package static func lineSaved(flow: String, line: String, created: Bool, waiting: Bool, allowOnNotice: Bool)
        -> JSONValue
    {
        let note =
            waiting
            ? "Saved, but it runs a command, so it waits for the user's Allow in Drakkar and does not run until then. "
                + "Tell the user to click Allow \(allowOnNotice ? "on the notice or " : "")in Settings › Flows."
            : "Saved. Sessions in projects on this flow follow it; Always rules from their next start."
        return [
            "flow": .string(flow),
            "line": .string(line),
            "created": .bool(created),
            "waiting_for_allow": .bool(waiting),
            "note": .string(note),
        ]
    }

    /// `flow_line_delete`: the line `line` of the flow `flow` removed.
    package static func lineDeleted(flow: String, line: String) -> JSONValue {
        ["flow": .string(flow), "deleted": .string(line)]
    }

    /// `flow_save`: the flow `flow`, named `name` as the flows keep it, made or renamed by `action`; an agent of a
    /// project, `inProject`, hears what it is to its project.
    package static func flowSaved(_ action: FlowSaveArguments.Action, flow: String, name: String, inProject: Bool)
        -> JSONValue
    {
        var answer: [String: JSONValue] = ["flow": .string(flow), "name": .string(name)]
        if inProject {
            switch action {
            case .create: answer["this_project"] = true
            case .duplicate: answer["note"] = .string(duplicateNote)
            case .rename: break
            }
        }
        return .object(answer)
    }

    /// `flow_set_save`: the set `set` of the flow `flow` saved, `created` when it is new.
    package static func setSaved(flow: String, set: FlowSet, created: Bool) -> JSONValue {
        [
            "flow": .string(flow),
            "set": .string(set.id),
            "created": .bool(created),
            "enabled": .bool(set.enabled),
            "note": .string(created ? "Created. Put lines in it with flow_line_save `set`." : "Saved."),
        ]
    }
}

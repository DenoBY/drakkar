#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// What a flow tool answers once the Mac changed its flows as the agent asked.
extension FlowToolAnswers {
    /// - Parameters:
    ///   - flow: The flow's slug.
    ///   - line: The line's id.
    ///   - created: Whether the line is new.
    ///   - allowOnNotice: Whether the notice of the change offers Allow too.
    /// - Returns: The answer.
    package static func lineAdded(flow: String, line: String, created: Bool, allowOnNotice: Bool)
        -> JSONValue
    {
        let note =
            "Saved, but it waits for the user's Allow in Drakkar and does not work until then. "
            + "Tell the user to click Allow \(allowOnNotice ? "on the notice or " : "")in Settings › Flows."
        return [
            "flow": .string(flow),
            "line": .string(line),
            "created": .bool(created),
            "waiting_for_allow": true,
            "note": .string(note),
        ]
    }

    package static func lineAsked(flow: String, line: String) -> JSONValue {
        let note =
            "Not changed yet: the change waits for the user's Allow, and the line works as it was until then. "
            + "Tell the user to click Allow in Settings › Flows."
        return [
            "flow": .string(flow), "line": .string(line), "waiting_for_allow": true, "note": .string(note),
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

    // MARK: - What the Mac did not change

    /// A change the flow tools refuse once the Mac applies it: `reason` names what it would change.
    package static func notChanged(_ reason: String) -> String {
        "Drakkar did not change the flows: \(reason)."
    }

    /// A line or set the change names that the flow lacks now.
    package static func noLine(flow: String, line: String) -> String {
        "Flow \(flow) has no line \(line)."
    }

    /// An id of a line or set that is no kebab-case.
    package static func invalidLineID(_ id: String) -> String {
        "\(id) is not a valid line id: use kebab-case."
    }

    /// A flow's name that is empty.
    package static let emptyName = "The name is empty."

    /// A flow whose `flow.json` the Mac cannot read.
    package static func brokenManifest(flow: String) -> String {
        "flow.json of flow \(flow) cannot be read; the user has to fix it in Settings › Flows first."
    }

    /// A file of the flows the Mac could not write.
    package static func writeFailed(path: String, reason: String) -> String {
        "Could not write \(path): \(reason)"
    }

    /// A flow the user changed while the change was on its way.
    package static func changedSince(flow: String) -> String {
        "Flow \(flow) changed meanwhile; read it again with flow_get."
    }

    /// A path a file of a skill cannot have.
    package static func invalidFilePath(_ path: String) -> String {
        "\(path) cannot be a file of a skill."
    }

    /// A path a skill has already.
    package static func fileTaken(_ path: String) -> String {
        "The skill already has \(path)."
    }

    /// A file a skill lacks.
    package static func noSuchFile(line: String, path: String) -> String {
        "Skill \(line) has no file \(path)."
    }
}

extension FlowStoreError {
    /// The failure in the words of the flow tools, for the agent whose change it refused.
    package var toolAnswer: String {
        switch self {
        case .noSuchFlow(let flow): FlowToolAnswers.noFlow(flow)
        case .noSuchLine(let flow, let line): FlowToolAnswers.noLine(flow: flow, line: line)
        case .invalidLineID(let id): FlowToolAnswers.invalidLineID(id)
        case .emptyName: FlowToolAnswers.emptyName
        case .brokenManifest(let flow): FlowToolAnswers.brokenManifest(flow: flow)
        case .writeFailed(let path, let reason): FlowToolAnswers.writeFailed(path: path, reason: reason)
        case .changedSince(let flow, _): FlowToolAnswers.changedSince(flow: flow)
        // The flow tools never change the files of a skill folder.
        case .invalidFilePath(let path): FlowToolAnswers.invalidFilePath(path)
        case .fileTaken(let path): FlowToolAnswers.fileTaken(path)
        case .noSuchFile(_, let line, let path): FlowToolAnswers.noSuchFile(line: line, path: path)
        }
    }
}

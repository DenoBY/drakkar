import DrakkarModel
import Foundation

/// Lines of flows as tests write them, in the agents' own files.
extension FlowLine {
    static func rule(_ name: String, _ title: String, group: String? = nil, _ text: String) -> FlowLine {
        FlowLine(FlowPlace(kind: .rule, name: name), title: title, group: group, text: text)
    }

    static func skill(
        _ name: String,
        title: String? = nil,
        group: String? = nil,
        when: String = "Only when asked",
        _ body: String,
        files: [FlowLineFile] = []
    ) -> FlowLine {
        FlowLine(
            FlowPlace(kind: .skill, name: name),
            title: title,
            group: group,
            text: "---\nname: \(name)\ndescription: \(when)\n---\n\n\(body)\n",
            files: files
        )
    }

    static func subagent(
        _ name: String,
        title: String? = nil,
        group: String? = nil,
        header: String = "description: Reviewing the diff\nmodel: sonnet",
        _ body: String
    ) -> FlowLine {
        FlowLine(
            FlowPlace(agent: .claude, kind: .subagent, name: name),
            title: title,
            group: group,
            text: "---\nname: \(name)\n\(header)\n---\n\n\(body)\n"
        )
    }

    /// One hook at `event` that runs `command`.
    static func hook(
        _ name: String,
        title: String? = nil,
        group: String? = nil,
        at event: String = "Stop",
        matcher: String? = nil,
        _ command: String,
        timeout: Int? = nil,
        files: [FlowLineFile] = []
    ) -> FlowLine {
        FlowLine(
            FlowPlace(agent: .claude, kind: .hook, name: name),
            title: title,
            group: group,
            text: hookText(at: event, matcher: matcher, command, timeout: timeout),
            files: files
        )
    }

    static func hookText(at event: String, matcher: String? = nil, _ command: String, timeout: Int? = nil) -> String {
        let matched = matcher.map { "\"matcher\": \(JSONText.quoted($0)), " } ?? ""
        let limit = timeout.map { ", \"timeout\": \($0)" } ?? ""
        return "{\"hooks\": {\"\(event)\": [{\(matched)\"hooks\": "
            + "[{\"type\": \"command\", \"command\": \(JSONText.quoted(command))\(limit)}]}]}}\n"
    }
}

extension FlowLineFile {
    /// A file of text; not executable unless it says so or starts with `#!`.
    static func text(_ path: String, _ text: String = "text\n", executable: Bool = false) -> FlowLineFile {
        FlowLineFile(path: path, data: Data(text.utf8), executable: executable)
    }
}

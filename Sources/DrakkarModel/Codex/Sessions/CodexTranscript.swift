#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct CodexTurn: Sendable, Hashable {
    package let id: String
    /// Another server than the tab's own tells the turn that runs there as interrupted, without an end.
    package let mayStillRun: Bool
    private let work: [TranscriptItem]
    private let interruption: [TranscriptItem]
    private let end: [TranscriptItem]

    package init(_ turn: JSONValue) {
        let (status, hasEnded) = (turn["status"]?.stringValue, turn["completedAt"]?.doubleValue != nil)
        id = turn["id"]?.stringValue ?? ""
        mayStillRun = status == "inProgress" || status == "interrupted" && !hasEnded
        work = (turn["items"]?.arrayValue ?? []).flatMap(CodexTranscript.items)
        interruption = status == "interrupted" ? [.interruption] : []
        end = CodexTranscript.failure(of: turn) + CodexTranscript.duration(of: turn)
    }

    package func items(isLast: Bool) -> [TranscriptItem] {
        work + (isLast && mayStillRun ? [] : interruption) + end
    }
}

package enum CodexTranscript {
    package static func items(ofTurns turns: [JSONValue]) -> [TranscriptItem] {
        items(ofEach: turns.map(CodexTurn.init)).flatMap(\.self)
    }

    package static func items(ofEach turns: [CodexTurn]) -> [[TranscriptItem]] {
        turns.enumerated().map { $1.items(isLast: $0 == turns.count - 1) }
    }

    fileprivate static func failure(of turn: JSONValue) -> [TranscriptItem] {
        guard turn["status"]?.stringValue == "failed" else { return [] }
        let reason = turn["error"]?["message"]?.stringValue ?? "The turn failed"
        return [.notice(text: TranscriptText.sanitize(reason), isError: true)]
    }

    fileprivate static func duration(of turn: JSONValue) -> [TranscriptItem] {
        turn["durationMs"]?.doubleValue.map { [.turnEnd(took: .milliseconds($0))] } ?? []
    }

    fileprivate static func items(of item: JSONValue) -> [TranscriptItem] {
        guard let type = item["type"]?.stringValue, let id = item["id"]?.stringValue else { return [] }
        return said(item, ofType: type, id: id) ?? work(item, ofType: type, id: id)
    }

    private static func said(_ item: JSONValue, ofType type: String, id: String) -> [TranscriptItem]? {
        switch type {
        case "userMessage": return prompt(item)
        case "agentMessage": return answer(item["text"])
        case "exitedReviewMode": return answer(item["review"])
        case "enteredReviewMode": return [.notice(text: "Review started", isError: false)]
        case "contextCompaction": return [.notice(text: "Conversation compacted", isError: false)]
        case "plan":
            return [call(id, "plan", argument: item["text"], in: item, title: "Proposed plan", role: .plan)]
        case "imageGeneration":
            return [.attachment(label: "[Generated image]")]
        default: return nil
        }
    }

    private static func work(_ item: JSONValue, ofType type: String, id: String) -> [TranscriptItem] {
        switch type {
        case "commandExecution": return [.toolCall(command(item, id: id))]
        case "fileChange": return changes(item, id: id)
        case "mcpToolCall":
            let tool = item["tool"]?.stringValue ?? ""
            let title = MCPToolName(server: item["server"]?.stringValue ?? "", tool: tool).title
            return [call(id, title ?? tool, argument: item["arguments"]?.meaning, output: mcpOutput(item), in: item)]
        case "dynamicToolCall":
            let (tool, output) = (item["tool"]?.stringValue ?? "", text(ofContent: item["contentItems"]))
            return [call(id, tool, argument: item["arguments"]?.meaning, output: output, in: item)]
        case "collabAgentToolCall":
            let name = CodexTools.hookName(ofCollaboration: item["tool"]?.stringValue ?? "")
            return [call(id, name, argument: item["prompt"], in: item)]
        case "subAgentActivity":
            guard item["kind"]?.stringValue == "started" else { return [] }
            return [call(id, "spawn_agent", argument: item["agentPath"], in: item)]
        case "webSearch":
            return [call(id, "web_search", argument: item["query"], in: item, category: .search)]
        case "imageView":
            return [call(id, "view_image", argument: item["path"], in: item, category: .read)]
        default: return []
        }
    }

    // MARK: - Messages

    private static func prompt(_ item: JSONValue) -> [TranscriptItem] {
        var typed: [String] = []
        var attached: [TranscriptItem] = []
        for part in item["content"]?.arrayValue ?? [] {
            switch part["type"]?.stringValue {
            case "text":
                let text = part["text"]?.stringValue ?? ""
                typed.append(CodexQuestionReply(text)?.words ?? text)
            case "image", "localImage":
                attached.append(.attachment(label: "[Image]", path: part["path"]?.stringValue))
            case "audio", "localAudio": attached.append(.attachment(label: "[Audio]"))
            case "skill", "mention": attached.append(.attachment(label: part["name"]?.stringValue ?? ""))
            default: break
            }
        }
        let text = TranscriptText.sanitize(typed.joined(separator: "\n")).trimming(.whitespacesAndNewlines)
        guard !text.isEmpty || !attached.isEmpty else { return [] }
        let date = item["startedAtMs"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) }
        return [.prompt(text: text, date: date)] + attached
    }

    private static func answer(_ value: JSONValue?) -> [TranscriptItem] {
        let text = TranscriptText.sanitize(value?.stringValue ?? "").trimming(.whitespacesAndNewlines)
        return text.isEmpty ? [] : [.answer(markdown: text)]
    }

    // MARK: - Tools

    private static func command(_ item: JSONValue, id: String) -> ToolCall {
        let actions = item["commandActions"]?.arrayValue ?? []
        let line = ShellLine.inner(of: item["command"]?.stringValue ?? "")
        let categories = actions.map { category(ofAction: $0["type"]?.stringValue) }
        let isExploring = !categories.isEmpty && categories.allSatisfy(\.isExploration)
        let subject = actions.count == 1 ? (actions[0]["query"] ?? actions[0]["path"])?.stringValue : nil
        return ToolCall(
            id: id,
            name: CodexTools.shell,
            argument: line,
            subject: isExploring ? subject : nil,
            output: ToolOutput.clean(item["aggregatedOutput"]?.stringValue ?? ""),
            state: state(of: item),
            category: isExploring ? categories[0] : ShellLine.category(of: line),
            role: .shell
        )
    }

    private static func category(ofAction type: String?) -> ToolCategory {
        switch type {
        case "read": .read
        case "search": .search
        case "listFiles": .list
        default: .command
        }
    }

    private static func changes(_ item: JSONValue, id: String) -> [TranscriptItem] {
        let state = state(of: item)
        return (item["changes"]?.arrayValue ?? []).enumerated().map { index, change in
            let path = change["path"]?.stringValue ?? ""
            let diff = change["diff"]?.stringValue ?? ""
            let id = index == 0 ? id : "\(id)-\(index)"
            let kind = change["kind"]?["type"]?.stringValue
            let title = CodexTools.editTitle(ofChange: kind)
            let patch = kind == "add" ? EditPatch(created: diff) : EditPatch(unified: diff)
            guard state == .succeeded, kind != "delete", !patch.hunks.isEmpty else {
                return .toolCall(
                    ToolCall(
                        id: id,
                        name: CodexTools.patch,
                        argument: path,
                        summary: state == .succeeded && kind == "delete" ? "Deleted" : nil,
                        state: state,
                        displayName: title,
                        role: .fileWrite
                    )
                )
            }
            return .edit(
                FileEdit(
                    id: id,
                    displayName: title,
                    path: path,
                    hunks: patch.hunks,
                    additions: patch.additions,
                    deletions: patch.deletions,
                    createsFile: kind == "add"
                )
            )
        }
    }

    private static func call(
        _ id: String,
        _ name: String,
        argument: JSONValue?,
        output: String = "",
        in item: JSONValue,
        title: String? = nil,
        category: ToolCategory = .command,
        role: ToolCall.Role = .other
    ) -> TranscriptItem {
        .toolCall(
            ToolCall(
                id: id,
                name: name,
                argument: (argument?.stringValue ?? "").trimming(.whitespacesAndNewlines),
                output: ToolOutput.clean(output),
                state: state(of: item),
                displayName: title ?? CodexTools.title(name),
                category: category,
                role: role
            )
        )
    }

    private static func state(of item: JSONValue) -> ToolCall.State {
        switch item["status"]?.stringValue {
        case "inProgress": .pending
        case "failed": .failed
        case "declined": .rejected
        default: item["success"]?.boolValue == false ? .failed : .succeeded
        }
    }

    private static func mcpOutput(_ item: JSONValue) -> String {
        item["error"]?["message"]?.stringValue ?? text(ofContent: item["result"]?["content"])
    }

    private static func text(ofContent content: JSONValue?) -> String {
        (content?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }
}

extension JSONValue {
    fileprivate var meaning: JSONValue? {
        guard let arguments = objectValue else { return nil }
        return ToolArguments.meaning(of: arguments).map(JSONValue.string)
    }
}

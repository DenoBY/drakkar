#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One line of a session `.jsonl`, reduced to the fields Drakkar reads.
///
/// Heavy fields (file snapshots, pasted images, original file contents) are never requested,
/// so the decoder skips them without building strings. Tool inputs and outputs, a written file's content too, are
/// cut while decoding, so a parsed transcript does not keep whole files that were read or written.
struct TranscriptRecord: Sendable, Decodable {
    var type: String?
    var uuid: String?
    var parentUUID: String?
    /// Parent across a compaction boundary, where `parentUuid` is `null`.
    var logicalParentUUID: String?
    var subtype: String?
    var timestamp: String?
    var isSidechain = false
    var isMeta = false
    var isCompactSummary = false
    var isAPIError = false
    var originKind: String?
    /// The agent id of a background agent whose final report this message carries.
    var handbackSender: String?
    /// A message another agent or session sent, other than a final report.
    var peerMessage: PeerMessage?
    var content: TranscriptContent?
    /// Text of a system record.
    var systemContent: String?
    /// `info`, `notice`, `warning` or `error` of a system record.
    var level: String?
    var toolUseResult: ToolUseResult?
    var attachment: TranscriptAttachment?
    var cwd: String?
    var gitBranch: String?
    var entrypoint: String?
    var customTitle: String?
    var aiTitle: String?

    init(from decoder: any Decoder) throws {
        let record = try decoder.container(keyedBy: AnyKey.self)
        type = record.lenient(String.self, "type")
        uuid = record.lenient(String.self, "uuid")
        parentUUID = record.lenient(String.self, "parentUuid")
        logicalParentUUID = record.lenient(String.self, "logicalParentUuid")
        timestamp = record.lenient(String.self, "timestamp")
        isSidechain = record.lenient(Bool.self, "isSidechain") ?? false
        cwd = record.lenient(String.self, "cwd")
        gitBranch = record.lenient(String.self, "gitBranch")
        entrypoint = record.lenient(String.self, "entrypoint")
        switch type {
        case "user", "assistant":
            isMeta = record.lenient(Bool.self, "isMeta") ?? false
            isCompactSummary = record.lenient(Bool.self, "isCompactSummary") ?? false
            isAPIError = record.lenient(Bool.self, "isApiErrorMessage") ?? false
            let origin = record.lenient(Origin.self, "origin")
            originKind = origin?.kind
            if origin?.kind == "peer", origin?.handback == true {
                handbackSender = origin?.from
            } else if origin?.kind == "peer" {
                peerMessage = origin.flatMap(PeerMessage.init)
            }
            content = record.lenient(Message.self, "message")?.content
            toolUseResult = record.lenient(ToolUseResult.self, "toolUseResult")
        case "attachment":
            attachment = record.lenient(TranscriptAttachment.self, "attachment")
        case "system":
            subtype = record.lenient(String.self, "subtype")
            systemContent = record.lenient(String.self, "content")
            level = record.lenient(String.self, "level")
        case "custom-title":
            customTitle = record.lenient(String.self, "customTitle")
        case "ai-title":
            aiTitle = record.lenient(String.self, "aiTitle")
        default:
            break
        }
    }

    private struct Message: Decodable {
        var content: TranscriptContent?
    }

    /// Text blocks of the message joined by `separator`; tool results and images are left out.
    func text(separator: String = " ") -> String {
        content?.text(separator: separator) ?? ""
    }
}

/// Message content: a plain string or a list of blocks.
enum TranscriptContent: Sendable, Decodable {
    case text(String)
    case blocks([ContentBlock])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .text(text)
        } else {
            let blocks = try container.decode([Lenient<ContentBlock>].self)
            self = .blocks(blocks.compactMap(\.value))
        }
    }

    var blocks: [ContentBlock] {
        switch self {
        case .text(let text): [ContentBlock(type: "text", text: text)]
        case .blocks(let blocks): blocks
        }
    }

    /// Text blocks joined by `separator` and trimmed.
    func text(separator: String) -> String {
        let text =
            switch self {
            case .text(let text): text
            case .blocks(let blocks):
                blocks.filter { $0.type == "text" }.compactMap(\.text).joined(separator: separator)
            }
        return text.trimming(.whitespacesAndNewlines)
    }

    /// Text of tool output blocks, one block per line.
    var outputText: String {
        switch self {
        case .text(let text):
            text
        case .blocks(let blocks):
            blocks.filter { $0.type == "text" || $0.type == "tool_reference" }
                .compactMap(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }
}

/// One content block: text, tool use, tool result, image, thinking.
struct ContentBlock: Sendable, Decodable {
    var type: String?
    var text: String?
    var id: String?
    var name: String?
    /// The meaningful input value of a tool use.
    var argument = ""
    /// The diff of the content a `Write` call wrote, should it make a new file.
    var createdFile: EditPatch?
    /// What a task-list call does to the list.
    var taskEffect: TaskListEffect?
    var toolUseID: String?
    var isError = false
    /// Output of a tool result, cleaned and cut.
    var resultText = ""

    init(type: String?, text: String?) {
        self.type = type
        self.text = text
    }

    init(from decoder: any Decoder) throws {
        let block = try decoder.container(keyedBy: AnyKey.self)
        type = block.lenient(String.self, "type")
        switch type {
        case "text":
            text = block.lenient(String.self, "text")
        case "tool_use":
            id = block.lenient(String.self, "id")
            let name = block.lenient(String.self, "name") ?? ""
            let input = block.lenient([String: JSONValue].self, "input")
            self.name = name
            argument = ToolNames.argument(name: name, input: input)
            if name == "Write" {
                createdFile = input?["content"]?.stringValue.map(EditPatch.init(created:))
            }
            taskEffect = TaskListEffect(name: name, input: input)
        case "tool_result":
            toolUseID = block.lenient(String.self, "tool_use_id")
            isError = block.lenient(Bool.self, "is_error") ?? false
            resultText = ToolOutput.clean(block.lenient(TranscriptContent.self, "content")?.outputText ?? "")
        case "tool_reference":
            // ToolSearch answers with references to tools instead of text.
            text = block.lenient(String.self, "tool_name")
        default:
            break
        }
    }
}

/// Limits and cleanup of tool output.
enum ToolOutput {
    /// Output can be tens of megabytes (dumps, logs); an unfolded block scrolls anyway.
    static let maxLines = 200
    static let maxCharacters = 20_000

    /// The output without ANSI codes, `<tool_use_error>` tags and system reminders, cut to the limits.
    static func clean(_ raw: String) -> String {
        var cut = String(raw.prefix(maxCharacters))
            .replacing("<tool_use_error>", with: "")
            .replacing("</tool_use_error>", with: "")
        // Claude Code appends reminders for the model to some outputs (Read, MCP tools).
        cut = TranscriptText.removingElements("system-reminder", from: cut)
        if let open = cut.firstRange(of: "<system-reminder>") {
            // A reminder cut by the character limit.
            cut.removeSubrange(open.lowerBound...)
        }
        let lines = TranscriptText.sanitize(cut).split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(maxLines)
            .map { trimmingTrailingWhitespace($0) }
        return lines.joined(separator: "\n").trimming(ScalarSet(charactersIn: "\n"))
    }

    private static func trimmingTrailingWhitespace(_ line: Substring) -> Substring {
        guard let last = line.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return line[...last]
    }

    /// The report of a subagent without the frame Claude Code puts around it for the model:
    /// the hand-back preamble and its indent, the agent id with how to resume it, the usage counters.
    static func agentReport(_ output: String) -> String {
        var report = output
        let preamble = "[Subagent hand-back]"
        let follows = "The report follows:"
        if report.hasPrefix(preamble), let start = report.firstRange(of: follows) {
            report = report[start.upperBound...].split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.hasPrefix("  ") ? $0.dropFirst(2) : $0 }
                .joined(separator: "\n")
        }
        report = TranscriptText.removingElements("usage", from: report)
        var lines = report.split(separator: "\n", omittingEmptySubsequences: false)
        while let last = lines.last, last.allSatisfy(\.isWhitespace) || last.hasPrefix("agentId: ") {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimming(ScalarSet(charactersIn: "\n"))
    }

    /// True for the paragraph of instructions Claude Code logs when the user refuses a call.
    static func isRejection(_ text: String) -> Bool {
        text.hasPrefix("The user doesn't want to ")
    }
}

/// The `toolUseResult` field: structured output of a tool, or a bare string.
struct ToolUseResult: Sendable, Decodable {
    var message: String?
    var resultType: String?
    var status: String?
    var isAsync = false
    /// The id of a background agent the call launched.
    var agentID: String?
    var filePath: String?
    var patch: EditPatch?
    var numLines: Int?
    var answers: [(question: String, answer: String)] = []
    var totalToolUseCount: Int?
    var totalTokens: Int?
    var totalDurationMs: Int?
    /// The task a `TaskCreate` call created.
    var createdTask: (id: String, subject: String)?
    /// The list a `TaskList` call printed.
    var tasks: [TaskListEntry]?
    /// The status a `TaskUpdate` call set.
    var newStatus: String?

    init(from decoder: any Decoder) throws {
        if let message = try? decoder.singleValueContainer().decode(String.self) {
            self.message = message
            return
        }
        guard let result = try? decoder.container(keyedBy: AnyKey.self) else { return }
        resultType = result.lenient(String.self, "type")
        status = result.lenient(String.self, "status")
        isAsync = result.lenient(Bool.self, "isAsync") ?? false
        agentID = result.lenient(String.self, "agentId")
        filePath = result.lenient(String.self, "filePath")
        if let hunks = result.lenient([Lenient<PatchHunk>].self, "structuredPatch") {
            patch = EditPatch(hunks.compactMap(\.value))
        }
        numLines = result.lenient(FileInfo.self, "file")?.numLines
        totalToolUseCount = result.lenient(Int.self, "totalToolUseCount")
        totalTokens = result.lenient(Int.self, "totalTokens")
        totalDurationMs = result.lenient(Int.self, "totalDurationMs")
        if let answers = result.lenient([String: JSONValue].self, "answers") {
            let questions = result.lenient([Lenient<Question>].self, "questions")?.compactMap(\.value?.question) ?? []
            self.answers = Self.ordered(answers, by: questions)
        }
        readTaskList(result)
    }

    private mutating func readTaskList(_ result: KeyedDecodingContainer<AnyKey>) {
        if let task = result.lenient(ListedTask.self, "task") {
            createdTask = (task.id, task.subject ?? "")
        }
        tasks = result.lenient([Lenient<ListedTask>].self, "tasks")?.compactMap { listed in
            guard let task = listed.value, let status = task.status.flatMap(TaskListEntry.Status.init) else {
                return nil
            }
            return TaskListEntry(id: task.id, subject: task.subject ?? "", status: status)
        }
        newStatus = result.lenient(StatusChange.self, "statusChange")?.to
    }

    private struct ListedTask: Decodable, Sendable {
        var id: String
        var subject: String?
        var status: String?
    }

    private struct StatusChange: Decodable {
        var to: String?
    }

    /// Answers in the order the questions were asked; JSON objects decode without order.
    private static func ordered(
        _ answers: [String: JSONValue],
        by questions: [String]
    ) -> [(question: String, answer: String)] {
        let asked = questions.filter { answers[$0] != nil }
        let rest = answers.keys.filter { !asked.contains($0) }.sorted()
        return (asked + rest).map { ($0, answers[$0]?.text ?? "") }
    }

    private struct FileInfo: Decodable {
        var numLines: Int?
    }

    private struct Question: Decodable {
        var question: String
    }
}

/// One hunk of `structuredPatch`, the diff Claude Code records for an edit.
struct PatchHunk: Sendable, Decodable {
    var oldStart: Int
    var oldLines: Int
    var newStart: Int
    var newLines: Int
    var lines: [String]
}

/// An edit's diff as hunks with line numbers, cut to the limits of tool output; counters cover the whole patch.
struct EditPatch: Sendable {
    var hunks: [Hunk] = []
    var additions = 0
    var deletions = 0

    /// The diff of a new file: all of `content` added, its lines cut to the limits of tool output.
    init(created content: String) {
        let lineCount = Self.lineCount(of: content)
        let kept = Self.lines(of: String(content.prefix(ToolOutput.maxCharacters))).prefix(ToolOutput.maxLines)
        let hunk = PatchHunk(
            oldStart: 0,
            oldLines: 0,
            newStart: 1,
            newLines: lineCount,
            lines: kept.map { "+" + $0 }
        )
        self.init(lineCount == 0 ? [] : [hunk])
        additions = lineCount
    }

    /// Lines of a file's content; a trailing newline ends the last line rather than starting another.
    static func lines(of content: String) -> [String] {
        // Split on bytes: `\r\n` is one `Character`, so a character split would miss it.
        var lines = content.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { line in
            String(Substring(line.last == UInt8(ascii: "\r") ? line.dropLast() : line))
        }
        if lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    /// How many lines ``lines(of:)`` finds in `content`, without making them.
    static func lineCount(of content: String) -> Int {
        let newlines = content.utf8.count { $0 == UInt8(ascii: "\n") }
        return content.utf8.last == UInt8(ascii: "\n") || content.isEmpty ? newlines : newlines + 1
    }

    init(_ patch: [PatchHunk]) {
        var kept = 0
        for raw in patch {
            var old = raw.oldStart
            var new = raw.newStart
            var lines: [DiffLine] = []
            for line in raw.lines {
                guard let sign = line.first else { continue }
                let text = TranscriptText.sanitize(String(line.dropFirst()))
                let diffLine: DiffLine
                switch sign {
                case "-":
                    diffLine = DiffLine(kind: .removed, text: text, oldNumber: old, newNumber: nil)
                    deletions += 1
                    old += 1
                case "+":
                    diffLine = DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: new)
                    additions += 1
                    new += 1
                case " ":
                    diffLine = DiffLine(kind: .context, text: text, oldNumber: old, newNumber: new)
                    old += 1
                    new += 1
                default:
                    // `\ No newline at end of file` and anything unknown.
                    continue
                }
                if kept < ToolOutput.maxLines {
                    lines.append(diffLine)
                    kept += 1
                }
            }
            if !lines.isEmpty {
                hunks.append(
                    Hunk(
                        oldStart: raw.oldStart,
                        oldCount: raw.oldLines,
                        newStart: raw.newStart,
                        newCount: raw.newLines,
                        header: "",
                        lines: lines
                    )
                )
            }
        }
    }
}

/// The `attachment` of an attachment record.
struct TranscriptAttachment: Sendable, Decodable {
    var type: String?
    var prompt: TranscriptContent?
    var commandMode: String?
    var originKind: String?
    var isHumanTurn = false
    /// A message from another agent or session queued while Claude worked, other than a final report.
    var peerMessage: PeerMessage?

    init(from decoder: any Decoder) throws {
        let attachment = try decoder.container(keyedBy: AnyKey.self)
        type = attachment.lenient(String.self, "type")
        prompt = attachment.lenient(TranscriptContent.self, "prompt")
        commandMode = attachment.lenient(String.self, "commandMode")
        let origin = attachment.lenient(Origin.self, "origin")
        originKind = origin?.kind
        isHumanTurn = attachment.lenient(Bool.self, "humanTurn") ?? false
        if origin?.kind == "peer", origin?.handback != true {
            peerMessage = origin.flatMap(PeerMessage.init)
        }
    }
}

/// The `origin` of a message: the user, a task notification or another agent.
struct Origin: Decodable {
    var kind: String?
    /// The agent id or socket of a peer.
    var from: String?
    /// The peer's name: an agent type such as `general-purpose` or a session name.
    var name: String?
    /// The text a peer sent, without the frame Claude Code puts around it for the model.
    var body: String?
    var handback: Bool?
}

/// A message another agent or session sent.
struct PeerMessage: Sendable {
    var sender: String
    var text: String

    init?(_ origin: Origin) {
        let text = TranscriptText.sanitize(origin.body ?? "").trimming(.whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        sender = origin.name ?? origin.from ?? "peer"
        self.text = text
    }
}

/// Decodes an element of a list, `nil` instead of failing the whole list.
struct Lenient<T: Decodable & Sendable>: Decodable, Sendable {
    var value: T?

    init(from decoder: any Decoder) throws {
        // One malformed element drops that element, not the list around it.
        value = try? T(from: decoder)
    }
}

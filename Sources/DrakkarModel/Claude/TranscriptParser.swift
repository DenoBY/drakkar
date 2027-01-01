#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Parses a Claude Code session `.jsonl` into the blocks of its transcript.
///
/// Feed bytes as they are read (`append`) or lines one by one (`consume(line:)`); every line is
/// decoded on its own and reduced at once, so a large file is never held whole. `items()` can be
/// called at any time, for example after new lines were appended to a live session.
///
/// The format is not stable: unknown record types are skipped and a line that does not decode
/// is ignored without failing the rest.
///
/// - Complexity: `items()` after an append builds only the new records while they carry the
///   active branch on; a new branch, such as an edited prompt, builds everything again. So do the
///   results of parallel tool calls read one per append: each hangs under its own call, off the
///   tip the record before it left.
package struct TranscriptParser: Sendable {
    private var records: [TranscriptRecord] = []
    private var splitter = JSONLineSplitter()
    /// Parent of each uuid: `parentUuid`, or `logicalParentUuid` across a compaction.
    private var parents: [String: String] = [:]
    /// Index in `records` of the record with each uuid.
    private var positions: [String: Int] = [:]
    /// The uuid of the last record that has one: the tip of the active branch.
    private var leaf: String?
    /// Parents named before their record came.
    private var unresolved: Set<String> = []
    /// Set when a record came that may change what was built: a parent named earlier, a repeated uuid.
    private var needsRebuild = false
    private var built: Built?
    private let start: Start
    private var recordsBeforeEnd: Int?

    package enum Start: Sendable {
        case ofFile
        case midway
    }

    /// The items of the first `count` records, ready to take the next ones.
    private struct Built: Sendable {
        var builder: TranscriptBuilder
        var count = 0
        var chain: Set<String>
        var leaf: String?
    }

    package init(from start: Start = .ofFile) {
        self.start = start
    }

    /// Parses a whole transcript.
    package static func parse(_ data: Data) -> [TranscriptItem] {
        var parser = TranscriptParser()
        parser.append(data)
        parser.finish()
        return parser.items()
    }

    /// Feeds bytes read from the file; lines are decoded as soon as they are complete.
    package mutating func append(_ chunk: Data) {
        for line in splitter.append(chunk) {
            consume(line: line)
        }
    }

    /// Decodes the last line when the data did not end with a newline.
    ///
    /// Call it only at the real end of the file: a live session may still be writing that line.
    package mutating func finish() {
        if let line = splitter.finish() {
            consume(line: line)
        }
    }

    /// Feeds one complete line.
    package mutating func consume(line: Data) {
        guard let record = JSONDecoder.decodeLine(TranscriptRecord.self, from: line) else { return }
        // Subagent records live in their own files; older Claude Code versions mixed them into the main one.
        guard !record.isSidechain else { return }
        if let uuid = record.uuid {
            if positions[uuid] != nil || unresolved.remove(uuid) != nil {
                needsRebuild = true
            }
            positions[uuid] = records.count
            parents[uuid] = record.parentUUID ?? record.logicalParentUUID
            leaf = uuid
        }
        for parent in [record.parentUUID, record.logicalParentUUID].compactMap(\.self) where positions[parent] == nil {
            unresolved.insert(parent)
        }
        records.append(record)
    }

    /// The transcript of the active branch, in file order.
    package mutating func items() -> [TranscriptItem] {
        build().finish().items.compactMap(\.self)
    }

    package mutating func reading() -> TranscriptReading {
        let (items, records) = build().finish()
        guard let before = start == .midway ? 0 : recordsBeforeEnd else { return TranscriptReading(items: items) }
        return TranscriptReading(items: items, records: records.map { $0 - before })
    }

    package mutating func countRecordsFromHere() {
        recordsBeforeEnd = records.count
    }

    private mutating func build() -> TranscriptBuilder {
        var next: Built
        // Taken, not copied: while `built` shares its storage, the first change copies every item.
        if !needsRebuild, let previous = built.take(), let carried = carriedOn(consume previous) {
            next = carried
        } else {
            built = nil
            next = Built(builder: TranscriptBuilder(from: start), chain: activeChain(), leaf: leaf)
        }
        needsRebuild = false
        for (position, record) in zip(next.count..., records[next.count...])
        where next.chain.isEmpty || isShown(record, chain: next.chain) {
            next.builder.add(record, at: position)
        }
        next.count = records.count
        built = next
        return next.builder
    }

    /// `built` with its branch carried on to the current leaf through new records only; `nil` when
    /// the branch turned off before its old tip, and records built as hidden may now be shown.
    private func carriedOn(_ built: consuming Built) -> Built? {
        guard leaf != built.leaf else { return built }
        // Records without a uuid were all shown while no record had one.
        guard let tip = built.leaf, !built.chain.isEmpty else { return nil }
        var uuid = leaf
        while let current = uuid, current != tip {
            guard let position = positions[current], position >= built.count, built.chain.insert(current).inserted
            else { return nil }
            uuid = parents[current]
        }
        guard uuid == tip else { return nil }
        built.leaf = leaf
        return built
    }

    /// True for records on the active branch and for results of parallel tool calls.
    ///
    /// Claude Code writes each call of a parallel batch as its own record, one after another,
    /// and hangs each result under its own call: the branch goes on from the last result only,
    /// so the other results are side branches that the walk from the leaf never visits.
    private func isShown(_ record: TranscriptRecord, chain: Set<String>) -> Bool {
        if record.uuid.map(chain.contains) == true { return true }
        guard record.type == "user", let parent = record.parentUUID, chain.contains(parent),
            let blocks = record.content?.blocks, !blocks.isEmpty
        else { return false }
        return blocks.allSatisfy { $0.type == "tool_result" }
    }

    /// UUIDs on the path from the last record back to the root.
    ///
    /// The file is a tree, not a log: a cancelled or edited prompt stays behind as a dead branch.
    /// Claude Code shows only the branch of the last record. A compaction boundary has no
    /// `parentUuid`; the walk goes on through `logicalParentUuid` so the history before it stays.
    private func activeChain() -> Set<String> {
        var chain = Set<String>()
        var next = leaf
        while let uuid = next, chain.insert(uuid).inserted {
            next = parents[uuid]
        }
        return chain
    }
}

/// Builds transcript items from the records of the active branch.
private struct TranscriptBuilder: Sendable {
    private var items: [TranscriptItem?] = []
    private var recordOfItem: [Int] = []
    private let isMidway: Bool
    /// Unanswered calls: `tool_use` id → index in `items`.
    private var pending: [String: Int] = [:]
    /// Every call seen, kept after its result: background task reports refer to calls by id.
    private var calls: [String: ToolCall] = [:]
    /// The diffs of what `Write` calls awaiting their result wrote, by call id.
    private var createdFiles: [String: EditPatch] = [:]
    /// Background agents: agent id → id of the call that launched it.
    private var agentCalls: [String: String] = [:]
    /// Reports shown before their task notification: call id → index in `items`.
    private var reported: [String: Int] = [:]
    /// What task-list calls do to the list, by index of the call in `items`.
    private var taskEffects: [Int: TaskListEffect] = [:]

    /// System records Claude Code prints in the transcript: a fallback model, a usage limit wait.
    private static let noticeSubtypes: Set<String> = ["informational", "model_refusal_fallback"]

    init(from start: TranscriptParser.Start) {
        isMidway = start == .midway
    }

    mutating func add(_ record: TranscriptRecord, at position: Int) {
        defer { recordOfItem += repeatElement(position, count: items.count - recordOfItem.count) }
        switch record.type {
        case "user", "assistant":
            addMessage(record)
        case "attachment":
            addAttachment(record)
        case "system" where record.subtype == "compact_boundary":
            items.append(.notice(text: "Conversation compacted", isError: false))
        case "system" where record.subtype == "turn_duration":
            if let milliseconds = record.turnMilliseconds {
                items.append(.turnEnd(took: .milliseconds(milliseconds)))
            }
        case "system" where record.subtype == "away_summary":
            let text = cleanText(record.systemContent)
            if !text.isEmpty {
                items.append(.recap(text))
            }
        case "system" where Self.noticeSubtypes.contains(record.subtype ?? ""):
            let text = cleanText(record.systemContent)
            if !text.isEmpty {
                items.append(.notice(text: text, isError: record.level == "error"))
            }
        default:
            break
        }
    }

    /// Items with consecutive task-list calls folded into the tasks they touched.
    func finish() -> (items: [TranscriptItem?], records: [Int]) {
        var folded: [TranscriptItem?] = []
        var places: [Int] = []
        // The list is replayed from the start: an update names its task only by id.
        var taskList = TaskListState(isKnown: !isMidway)
        var touchedTasks: Set<String>?
        func closeTasks() {
            guard let touched = touchedTasks else { return }
            touchedTasks = nil
            let mayHaveBegunBeforeTheStart = isMidway && folded.isEmpty
            if mayHaveBegunBeforeTheStart {
                places = []
            } else {
                folded.append(taskList.isKnown ? .tasks(taskList.change(touching: touched)) : nil)
            }
        }
        for (index, item) in items.enumerated() {
            if case .toolCall(let call) = item, call.state != .failed, call.state != .rejected,
                let effect = taskEffects[index]
            {
                if touchedTasks == nil { places.append(recordOfItem[index]) }
                touchedTasks = (touchedTasks ?? []).union(taskList.apply(effect))
                continue
            }
            closeTasks()
            folded.append(item)
            places.append(recordOfItem[index])
        }
        closeTasks()
        return (folded, places)
    }

    // MARK: - Records

    private mutating func addMessage(_ record: TranscriptRecord) {
        if record.isMeta {
            if let agent = record.handbackSender {
                addHandback(from: agent)
            }
            if let peer = record.peerMessage {
                items.append(.peerMessage(sender: peer.sender, text: peer.text))
            }
            addImageAttachments(record.text())
            return
        }
        // The summary written after a compaction is for the model, not something the user typed.
        guard !record.isCompactSummary, let content = record.content else { return }
        if record.type == "user" {
            addUserMessage(record, blocks: content.blocks)
        } else {
            addAssistantMessage(record, blocks: content.blocks)
        }
    }

    private mutating func addAssistantMessage(_ record: TranscriptRecord, blocks: [ContentBlock]) {
        for block in blocks {
            switch block.type {
            case "text":
                let text = cleanText(block.text)
                if isInterruption(text) {
                    items.append(.interruption)
                } else if !text.isEmpty {
                    items.append(record.isAPIError ? .notice(text: text, isError: true) : .answer(markdown: text))
                }
            case "tool_use":
                addToolUse(block)
            default:
                break
            }
        }
    }

    private mutating func addUserMessage(_ record: TranscriptRecord, blocks: [ContentBlock]) {
        addTaskReports(record.text())
        var promptParts: [String] = []
        var interrupted = false
        for block in blocks {
            switch block.type {
            case "text":
                let text = cleanText(block.text)
                if isInterruption(text) {
                    // Claude Code writes the interruption as user text, though the user never typed it.
                    interrupted = true
                } else {
                    promptParts.append(text)
                }
            case "tool_result":
                addToolResult(block, result: record.toolUseResult)
            default:
                break
            }
        }
        let text = promptParts.joined(separator: "\n")
        addPrompt(text, at: record.timestamp)
        addLocalCommandOutput(text)
        if interrupted {
            items.append(.interruption)
        }
    }

    private mutating func addAttachment(_ record: TranscriptRecord) {
        guard let attachment = record.attachment, attachment.type == "queued_command" else { return }
        if let peer = attachment.peerMessage {
            items.append(.peerMessage(sender: peer.sender, text: peer.text))
            return
        }
        let text = attachment.prompt?.text(separator: "\n") ?? ""
        addTaskReports(text)
        // A message the user typed while Claude was working; peers and task reports are not prompts.
        let isHuman = attachment.originKind == "human" || (attachment.originKind == nil && attachment.isHumanTurn)
        guard attachment.commandMode == "prompt", isHuman else { return }
        addPrompt(TranscriptText.sanitize(text), at: record.timestamp)
    }

    /// The prompt with the pastes it carried.
    private mutating func addPrompt(_ text: String, at timestamp: String?) {
        let typed = TranscriptText.typedDisplay(text)
        let pastes = TranscriptText.splitPastes(text).pastes
        guard !typed.isEmpty || !pastes.isEmpty else { return }
        items.append(.prompt(text: typed, date: TranscriptDate.parse(timestamp), pastes: pastes))
    }

    // MARK: - Tool calls

    private mutating func addToolUse(_ block: ContentBlock) {
        let call = ToolNames.call(
            id: block.id ?? "",
            name: block.name ?? "",
            argument: block.argument,
            purpose: block.purpose
        )
        taskEffects[items.count] = block.taskEffect
        if let id = block.id {
            pending[id] = items.count
            calls[id] = call
            createdFiles[id] = block.createdFile
        }
        items.append(.toolCall(call))
    }

    private mutating func addToolResult(_ block: ContentBlock, result: ToolUseResult?) {
        let id = block.toolUseID ?? ""
        guard let index = pending.removeValue(forKey: id), case .toolCall(var call) = items[index] else {
            // The call is in an earlier session or was compacted away: show the output alone.
            if !isMidway, !block.resultText.isEmpty {
                let state: ToolCall.State = block.isError ? .failed : .succeeded
                items.append(
                    .toolCall(ToolCall(id: id, name: "", argument: "", output: block.resultText, state: state))
                )
            }
            return
        }
        call.output = block.resultText
        call.state = block.isError ? .failed : .succeeded
        if ToolOutput.isRejection(block.resultText) {
            call.state = .rejected
            call.output = ""
        }
        if call.name == ToolNames.askUserQuestion {
            if block.isError || result?.message?.hasPrefix("User rejected") == true {
                call.state = .rejected
                call.output = ""
            } else if let answers = result?.answers, !answers.isEmpty {
                call.output = answers.map { "· \(oneLine($0.question)) → \(oneLine($0.answer))" }
                    .joined(separator: "\n")
            }
        }
        if call.name == ToolNames.askUserQuestion, call.state == .rejected {
            // The common header would claim the user answered.
            call.displayName = ToolNames.rejectedQuestions
        }
        readAgentResult(of: &call, result: result)
        taskEffects[index] = taskEffects[index]?.completed(by: result)
        call.summary = ToolNames.resultSummary(name: call.name, result: result)
        calls[id] = call

        let created = createdFiles.removeValue(forKey: id)
        // Claude Code records a new file with an empty patch; its lines are the content the call wrote.
        if call.state == .succeeded, call.name == "Write", result?.resultType == "create", let patch = created {
            items[index] = .edit(
                FileEdit(
                    id: id,
                    displayName: ToolNames.displayName(call.name),
                    path: result?.filePath ?? call.argument,
                    hunks: patch.hunks,
                    additions: patch.additions,
                    deletions: 0,
                    createsFile: true
                )
            )
            return
        }
        if call.state == .succeeded, ToolNames.editTools.contains(call.name),
            let patch = result?.patch, !patch.hunks.isEmpty
        {
            let path = result?.filePath ?? call.argument
            items[index] = .edit(
                FileEdit(
                    id: id,
                    displayName: ToolNames.displayName(call.name),
                    path: path,
                    hunks: patch.hunks,
                    additions: patch.additions,
                    deletions: patch.deletions
                )
            )
            return
        }
        if call.state == .succeeded, call.name == "Write", let created {
            call.summary = "Wrote \(plural(created.additions, "line"))"
        }
        items[index] = .toolCall(call)
    }

    /// The report of an agent without its frame; a background launch has none yet.
    private mutating func readAgentResult(of call: inout ToolCall, result: ToolUseResult?) {
        if result?.isAsync == true {
            // Launch metadata (agent id, how to resume it) tells the reader nothing.
            call.output = ""
            if let agent = result?.agentID {
                agentCalls[agent] = call.id
            }
        } else if ToolNames.agentTools.contains(call.name), call.state == .succeeded {
            call.output = ToolOutput.agentReport(call.output)
        }
    }

    private func oneLine(_ text: String) -> String {
        TranscriptText.sanitize(text).trimming(.whitespacesAndNewlines)
    }

    // MARK: - Notices and reports

    private func cleanText(_ text: String?) -> String {
        TranscriptText.sanitize(text ?? "").trimming(.whitespacesAndNewlines)
    }

    private func isInterruption(_ text: String) -> Bool {
        text.hasPrefix("[Request interrupted by user") && text.hasSuffix("]") && !text.dropLast().contains("]")
    }

    /// `[Image: source: …/12.png]` in a meta record is how Claude Code logs an image of the prompt above; the sizes of
    /// a large one follow its path after a comma.
    private mutating func addImageAttachments(_ text: String) {
        for match in text.matches(of: /\[Image: source: ([^,\]]+)[,\]]/) {
            let path = String(match.output.1)
            items.append(.attachment(label: "[Image #\(TranscriptParser.imageName(path))]", path: path))
        }
    }

    /// Adds a report for every `<task-notification>` in `text`.
    private mutating func addTaskReports(_ text: String) {
        guard text.contains("<task-notification>") else { return }
        for match in text.matches(of: /(?s)<task-notification>(.*?)<\/task-notification>/) {
            let body = String(match.output.1)
            let field = { (name: String) in TranscriptText.sanitize(TranscriptText.element(name, in: body) ?? "") }
            let id = field("tool-use-id")
            let task = BackgroundTask(
                call: calls[id],
                status: BackgroundTask.Status(field("status")),
                summary: field("summary")
            )
            // The agent handed its report back earlier and Claude answered it there: the report stays there.
            if let index = reported.removeValue(forKey: id) {
                items[index] = .task(task)
            } else {
                items.append(isMidway && task.call == nil ? nil : .task(task))
            }
        }
    }

    /// A background agent's final report: it comes as a message, before the task notification.
    private mutating func addHandback(from agent: String) {
        guard let id = agentCalls[agent] else {
            if isMidway { items.append(nil) }
            return
        }
        guard reported[id] == nil else { return }
        reported[id] = items.count
        items.append(.task(BackgroundTask(call: calls[id], status: .completed, summary: "")))
    }

    /// What a local command such as `/model` printed, under the command as Claude Code shows it.
    private mutating func addLocalCommandOutput(_ text: String) {
        for (tag, isError) in [("local-command-stdout", false), ("local-command-stderr", true)] {
            guard let raw = TranscriptText.element(tag, in: text) else { continue }
            // `/compact` points at a key of Claude Code's own window.
            let output = raw.replacing(/\s*\(ctrl\+o[^)]*\)/, with: "")
                .trimming(.whitespacesAndNewlines)
            guard !output.isEmpty, output != "(no content)" else { continue }
            items.append(.notice(text: output, isError: isError))
        }
    }
}

extension TranscriptParser {
    /// The file name of `path` without its extension: `12` for `…/12.png`.
    package static func imageName(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        // A name that starts with its only dot has no extension, as a hidden file's; one that ends with it, an
        // empty one that stays.
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex
        else { return name }
        return String(name[..<dot])
    }
}

extension BackgroundTask.Status {
    /// The status of a `<task-notification>`; an empty one is a task that completed.
    init(_ raw: String) {
        switch raw {
        case "completed", "": self = .completed
        case "failed": self = .failed
        case "stopped": self = .stopped
        default: self = .other(raw)
        }
    }
}

/// Timestamps of transcript records.
enum TranscriptDate {
    private static let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let withoutFraction = Date.ISO8601FormatStyle()

    /// The date of an ISO 8601 timestamp such as `2026-10-12T18:49:22.360Z`.
    static func parse(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? withFraction.parse(text)) ?? (try? withoutFraction.parse(text))
    }
}

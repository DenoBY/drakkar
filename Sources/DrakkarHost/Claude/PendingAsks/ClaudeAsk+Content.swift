import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeAsk {
    /// Tools whose input tells all they are to do; one Drakkar does not know is asked in the terminal alone.
    private static let toldByInput: Set<String> = [
        "Agent", "Bash", "Edit", "Glob", "Grep", "LS", "Monitor", "MultiEdit", "NotebookEdit", "PowerShell", "Read",
        "Skill", "SlashCommand", "Task", "WebFetch", "WebSearch", "Write",
    ]

    func content() async -> PendingAsk.Content? {
        switch tool {
        case "AskUserQuestion": return questions.map { .questions($0) }
        case "ExitPlanMode": return plan.map { .plan($0) }
        default: break
        }
        guard Self.toldByInput.contains(tool) || tool.hasPrefix("mcp__") else { return nil }
        return .permission(
            PendingAsk.Permission(
                tool: VisibleText.of(MCPToolName.titleOrName(of: tool)),
                purpose: tool == "Bash" ? input["description"]?.stringValue.map(VisibleText.of) : nil,
                subject: await subject(),
                suggestions: suggestions.map(\.shown)
            )
        )
    }

    private func subject() async -> PendingAsk.Subject {
        if let command { return .command(command) }
        if let file = await edit() { return .edits(PendingAsk.Edits([file])) }
        return .text(PendingAsk.Text(Self.text(of: input)))
    }

    private var command: PendingAsk.Text? {
        guard tool == "Bash", let line = input["command"]?.stringValue, !line.isEmpty,
            holdsOnly("command", "description", "timeout", "run_in_background")
        else { return nil }
        return PendingAsk.Text(VisibleText.of(line))
    }

    /// False when showing these fields alone would leave something of the input unsaid.
    private func holdsOnly(_ keys: String...) -> Bool {
        input.allSatisfy { key, value in keys.contains(key) || value == .null || value == .bool(false) }
    }

    private static func text(of input: [String: JSONValue]) -> String {
        if input.count == 1, let only = input.values.first?.stringValue { return VisibleText.of(only) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = input.sorted { $0.key < $1.key }.map { key, value in
            let json = (try? encoder.encode(value)).flatMap { String(bytes: $0, encoding: .utf8) }
            return "\(key): \(value.stringValue ?? json ?? "")"
        }
        return VisibleText.of(lines.joined(separator: "\n"))
    }

    // MARK: - Questions and plans

    private var questions: [PendingAsk.Question]? {
        guard let list = input["questions"]?.arrayValue, !list.isEmpty else { return nil }
        let questions = list.compactMap(Self.question)
        // Claude Code takes the answers by the questions' texts.
        guard questions.count == list.count, Set(list.map { $0["question"] }).count == list.count else { return nil }
        return questions
    }

    private static func question(_ value: JSONValue) -> PendingAsk.Question? {
        guard let text = value["question"]?.stringValue, !text.isEmpty else { return nil }
        let list = value["options"]?.arrayValue ?? []
        let options = list.compactMap { option in
            option["label"]?.stringValue.map {
                PendingAsk.Option(
                    title: VisibleText.of($0),
                    explanation: option["description"]?.stringValue.map(VisibleText.of)
                )
            }
        }
        guard options.count == list.count else { return nil }
        return PendingAsk.Question(
            header: value["header"]?.stringValue.map(VisibleText.of),
            text: VisibleText.of(text),
            options: options,
            takesSeveral: value["multiSelect"]?.boolValue ?? false,
            takesOwnText: true
        )
    }

    /// The plan, and what else its start allows, such as commands Claude Code then runs without asking.
    private var plan: PendingAsk.Text? {
        guard let plan = input["plan"]?.stringValue, !plan.trimming(.whitespacesAndNewlines).isEmpty else { return nil }
        let rest = input.filter { key, value in
            !["plan", "planFilePath"].contains(key) && value != .null && value != .array([])
        }
        return PendingAsk.Text(VisibleText.of(plan) + (rest.isEmpty ? "" : "\n\n" + Self.text(of: rest)))
    }

    // MARK: - Edits

    private func edit() async -> FileEdit? {
        switch tool {
        case "Edit":
            guard holdsOnly("file_path", "old_string", "new_string", "replace_all"),
                let replacement = Self.replacement(.object(input))
            else { return nil }
            return await replacing([replacement])
        case "MultiEdit":
            guard holdsOnly("file_path", "edits"), let list = input["edits"]?.arrayValue, !list.isEmpty else {
                return nil
            }
            let replacements = list.compactMap(Self.replacement)
            let known: Set = ["old_string", "new_string", "replace_all"]
            guard replacements.count == list.count,
                list.allSatisfy({ known.isSuperset(of: ($0.objectValue ?? [:]).keys) })
            else { return nil }
            return await replacing(replacements)
        case "Write":
            guard holdsOnly("file_path", "content"), let content = input["content"]?.stringValue else { return nil }
            return await writing(content)
        case "NotebookEdit":
            return await cellEdit()
        default:
            return nil
        }
    }

    private static func replacement(_ value: JSONValue) -> EditPatch.Replacement? {
        guard let old = value["old_string"]?.stringValue, let new = value["new_string"]?.stringValue else { return nil }
        return EditPatch.Replacement(old: old, new: new, isEverywhere: value["replace_all"]?.boolValue ?? false)
    }

    private func path(_ key: String) -> String? {
        guard let path = input[key]?.stringValue, !path.isEmpty else { return nil }
        if path.hasPrefix("/") { return path }
        return event.cwd?.appending(path: path, directoryHint: .notDirectory).path(percentEncoded: false)
    }

    private func edit(of path: String, _ patch: EditPatch, createsFile: Bool = false) -> FileEdit {
        FileEdit(
            id: tool,
            displayName: createsFile ? "Write" : "Update",
            path: VisibleText.of(path),
            hunks: patch.hunks,
            additions: patch.additions,
            deletions: patch.deletions,
            createsFile: createsFile
        )
    }

    private func replacing(_ replacements: [EditPatch.Replacement]) async -> FileEdit? {
        guard let path = path("file_path") else { return nil }
        let file = await ClaudeAskedFile.read(path)
        if file == .missing, replacements.count == 1, replacements[0].old.isEmpty {
            return edit(of: path, EditPatch(writing: replacements[0].new, over: nil), createsFile: true)
        }
        // Claude Code edits a file with `\r\n` as one with `\n`.
        if case .text(let content) = file,
            let patch = EditPatch(replacing: replacements, in: content.replacing("\r\n", with: "\n"))
        {
            return edit(of: path, patch)
        }
        return edit(of: path, EditPatch(unplaced: replacements, everywhere: "Every match in the file"))
    }

    private func writing(_ content: String) async -> FileEdit? {
        guard let path = path("file_path") else { return nil }
        switch await ClaudeAskedFile.read(path) {
        case .missing:
            return edit(of: path, EditPatch(writing: content, over: nil), createsFile: true)
        case .text(let old):
            return edit(of: path, EditPatch(writing: content, over: old))
        case .unread:
            let whole = EditPatch.Replacement(old: "", new: content, isEverywhere: true)
            return edit(of: path, EditPatch(unplaced: [whole], everywhere: "In place of the whole file"))
        }
    }

    private func cellEdit() async -> FileEdit? {
        guard holdsOnly("notebook_path", "new_source", "cell_id", "cell_type", "edit_mode"),
            let path = path("notebook_path"), let source = input["new_source"]?.stringValue
        else { return nil }
        let (mode, cell) = (input["edit_mode"]?.stringValue ?? "replace", input["cell_id"]?.stringValue)
        guard ["replace", "insert", "delete"].contains(mode) else { return nil }
        var old = ""
        if mode != "insert" {
            guard case .text(let notebook) = await ClaudeAskedFile.read(path), let cell,
                let found = Self.source(ofCell: cell, in: notebook)
            else { return nil }
            old = found
        }
        let kind = input["cell_type"]?.stringValue.map { "\($0) cell" } ?? "cell"
        let words =
            switch mode {
            case "insert": "New \(kind) " + (cell.map { "after \($0)" } ?? "at the start")
            case "delete": "Delete \(kind) \(cell ?? "")"
            default: "Replace \(kind) \(cell ?? "")"
            }
        let change = EditPatch.Replacement(old: old, new: mode == "delete" ? "" : source, isEverywhere: true)
        return edit(of: path, EditPatch(unplaced: [change], everywhere: VisibleText.of(words)))
    }

    private static func source(ofCell id: String, in notebook: String) -> String? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(notebook.utf8)),
            let cells = json["cells"]?.arrayValue,
            // Claude Code calls a cell without an id by its place.
            let cell = cells.first(where: { $0["id"]?.stringValue == id })
                ?? cells.enumerated().first(where: { "cell-\($0.offset)" == id })?.element
        else { return nil }
        return cell["source"]?.stringValue ?? cell["source"]?.arrayValue?.compactMap(\.stringValue).joined()
    }
}

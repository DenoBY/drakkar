import DrakkarModel

/// A question of Codex with its options as they came: the answer names them so.
struct CodexQuestionForm: Sendable, Hashable {
    let id: String
    let asked: String
    let options: [String]
    let shown: PendingAsk.Question

    /// One of `request_user_input`.
    init?(_ value: JSONValue) {
        let fields = (value.objectValue ?? [:]).filter { $0.value != .null }
        guard Set(["id", "header", "question", "isOther", "isSecret", "options"]).isSuperset(of: fields.keys),
            // A secret would be shown as it is typed, and kept with the answer.
            fields["isSecret"] != true,
            let id = fields["id"]?.stringValue, !Self.isToolApproval(id),
            let text = fields["question"]?.stringValue, !text.isEmpty,
            let list = fields["options"]?.arrayValue, !list.isEmpty
        else { return nil }
        let options = list.compactMap { $0["label"]?.stringValue }
        guard options.count == list.count else { return nil }
        self.id = id
        asked = text
        self.options = options
        shown = PendingAsk.Question(
            header: fields["header"]?.stringValue.map(VisibleText.of),
            text: VisibleText.of(text),
            options: list.map { option in
                PendingAsk.Option(
                    title: VisibleText.of(option["label"]?.stringValue ?? ""),
                    explanation: option["description"]?.stringValue.map(VisibleText.of)
                )
            },
            takesOwnText: fields["isOther"] == true
        )
    }

    /// One of `request_user_input_async`, which has no id: it is named by its place in the call.
    init?(leftInWindow value: JSONValue, at place: Int) {
        let fields = (value.objectValue ?? [:]).filter { $0.value != .null }
        guard Set(["title", "options"]).isSuperset(of: fields.keys), let text = fields["title"]?.stringValue,
            !text.isEmpty
        else { return nil }
        let list = fields["options"]?.arrayValue ?? []
        options = list.compactMap(\.stringValue)
        guard options.count == list.count else { return nil }
        id = String(place)
        asked = text
        shown = PendingAsk.Question(
            text: VisibleText.of(text),
            options: options.map { PendingAsk.Option(title: VisibleText.of($0)) },
            takesOwnText: true
        )
    }

    /// Codex asks for leave to use a tool of an MCP server by such a question, without all the tool gets.
    private static func isToolApproval(_ id: String) -> Bool { id.hasPrefix("mcp_tool_call_approval") }

    /// As Codex's window sends the same choice.
    func words(of reply: PendingAskAnswer.Reply) -> [String]? {
        guard let picked = picked(by: reply) else { return nil }
        let own = Self.ownText(of: reply)
        return own.isEmpty ? picked : (picked.isEmpty ? ["None of the above"] : picked) + ["user_note: \(own)"]
    }

    func word(of reply: PendingAskAnswer.Reply) -> String? {
        guard let picked = picked(by: reply) else { return nil }
        let own = Self.ownText(of: reply)
        return own.isEmpty ? picked.first : own
    }

    private func picked(by reply: PendingAskAnswer.Reply) -> [String]? {
        guard reply.options.allSatisfy(options.indices.contains) else { return nil }
        return reply.options.map { options[$0] }
    }

    private static func ownText(of reply: PendingAskAnswer.Reply) -> String {
        reply.text?.trimming(.whitespacesAndNewlines) ?? ""
    }
}

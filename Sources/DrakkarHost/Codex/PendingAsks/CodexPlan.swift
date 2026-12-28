import DrakkarModel

/// The plan a conversation's last turn ended with: Codex makes an item of a plan in its Plan mode alone, and asks no
/// client whether to start on it.
struct CodexPlan: Sendable, Hashable {
    static let start = "Implement the plan."
    /// What chooses or closes in the window's `Implement this plan?`: it has three answers, and tells no client which.
    static let menuKeys: [TerminalKey] = [.enter, .escape, .controlC] + (1...3).map(TerminalKey.digit)

    let turn: String
    let text: String

    static func question(of session: String) -> CodexQuestion {
        CodexQuestion(
            method: "thread/turns/list",
            parameters: ["threadId": .string(session), "limit": 1, "sortDirection": "desc", "itemsView": "full"]
        )
    }

    init?(_ answer: JSONValue) {
        guard let last = answer["data"]?.arrayValue?.first, last["status"]?.stringValue == "completed",
            let turn = last["id"]?.stringValue,
            let plan = last["items"]?.arrayValue?.last(where: { $0["type"]?.stringValue == "plan" }),
            let text = plan["text"]?.stringValue, !text.trimming(.whitespacesAndNewlines).isEmpty
        else { return nil }
        self.turn = turn
        self.text = text
    }

    /// Starts on the plan as the window does: in the Default mode, with the user's own effort in place of Plan mode's.
    ///
    /// False when the conversation went on since.
    static func begin(_ plan: CodexPlan, in session: String, over link: CodexTabLink)
        async throws(CodexQuestionError) -> Bool
    {
        let thread = try await link.ask(.thread(session, withTurns: false))["thread"]
        guard CodexThreadStatus(thread?["status"]) == .idle, let model = thread?["model"]?.stringValue else {
            return false
        }
        let config = try await link.ask(.config(in: thread?["cwd"]?.stringValue ?? "/"))["config"]
        // Last: a turn that began meanwhile would take the message in.
        guard CodexPlan(try await link.ask(question(of: session))) == plan else { return false }
        let mode: JSONValue = [
            "mode": "default",
            "settings": [
                "model": .string(model), "reasoning_effort": config?["model_reasoning_effort"] ?? .null,
                "developer_instructions": .null,
            ],
        ]
        _ = try await link.ask(
            CodexQuestion(
                method: "turn/start",
                parameters: ["threadId": .string(session), "input": .codexInput(start), "collaborationMode": mode]
            )
        )
        return true
    }
}

import DrakkarModel

/// The questions of one `request_user_input_async`: Codex puts them in its window and works on, and no request tells
/// its clients of them.
struct CodexLeftQuestions: Sendable, Hashable {
    let session: String
    let turn: String
    let call: String
    private let forms: [CodexQuestionForm]

    init?(_ event: CodexHookEvent) {
        guard event.name == .postToolUse, event.toolName == CodexTools.questionPastTurn, event.subagentID == nil,
            let turn = event.turnID, let call = event.toolUseID, !event.questionInput.isEmpty
        else { return nil }
        forms = event.questionInput.enumerated().compactMap {
            CodexQuestionForm(leftInWindow: $0.element, at: $0.offset)
        }
        guard forms.count == event.questionInput.count else { return nil }
        session = event.sessionID
        self.turn = turn
        self.call = call
    }

    var content: PendingAsk.Content { .questions(forms.map(\.shown)) }

    func reply(_ answer: PendingAskAnswer) -> String? {
        guard case .replies(let replies) = answer, replies.count == forms.count else { return nil }
        var answers: [CodexQuestionReply.Answer] = []
        for (place, (form, reply)) in zip(forms, replies).enumerated() {
            guard let word = form.word(of: reply) else { return nil }
            answers.append(CodexQuestionReply.Answer(question: form.asked, answer: word, call: call, place: place))
        }
        return CodexQuestionReply(answers).message
    }

    /// Codex refuses it once the turn that asked is over.
    func steer(_ text: String) -> CodexQuestion {
        CodexQuestion(
            method: "turn/steer",
            parameters: [
                "threadId": .string(session), "expectedTurnId": .string(turn), "input": .codexInput(text),
            ]
        )
    }
}

extension JSONValue {
    static func codexInput(_ text: String) -> JSONValue {
        [["type": "text", "text": .string(text), "text_elements": []]]
    }
}

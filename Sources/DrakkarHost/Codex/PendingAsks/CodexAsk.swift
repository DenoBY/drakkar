import DrakkarModel

/// What Codex's server asks of its clients for the user's leave or answer, kept as it came: an answer hands parts of it
/// back.
///
/// `nil` for whatever is not understood to its last field: that stays in the window.
struct CodexAsk: Sendable {
    enum Request: Sendable {
        case command([CodexDecision])
        case edits
        case questions([CodexQuestionForm])
    }

    let request: Request
    let content: PendingAsk.Content

    var offers: [PendingAskAnswer.Kind] {
        switch request {
        case .command(let decisions):
            (decisions.contains { $0.value == "accept" } ? [.allow] : [])
                + (decisions.contains { $0.shown != nil } ? [.allowSuggested] : []) + [.deny]
        case .edits: [.allow, .allowSuggested, .deny]
        case .questions: [.replies]
        }
    }

    func result(of answer: PendingAskAnswer) -> JSONValue? {
        switch (request, answer) {
        case (.command, .allow), (.edits, .allow): return ["decision": "accept"]
        // The "No" of the window, which ends the turn of the thread that asked; after `decline` it would go on.
        case (.command, .deny), (.edits, .deny): return ["decision": "cancel"]
        case (.command(let decisions), .allowSuggested(let id)):
            return decisions.first { $0.shown?.id == id }.map { ["decision": $0.value] }
        case (.edits, .allowSuggested(let id)) where id == CodexDecision.editsForSession.shown?.id:
            return ["decision": CodexDecision.editsForSession.value]
        case (.questions(let forms), .replies(let replies)):
            guard forms.count == replies.count else { return nil }
            var answers: [String: JSONValue] = [:]
            for (form, reply) in zip(forms, replies) {
                guard let words = form.words(of: reply) else { return nil }
                answers[form.id] = ["answers": .array(words.map(JSONValue.string))]
            }
            return ["answers": .object(answers)]
        default: return nil
        }
    }
}

/// One of the decisions Codex lets a client present, given back to it exactly as it came.
struct CodexDecision: Sendable, Hashable {
    let value: JSONValue
    /// `nil` for the plain ones and for one whose words would not say all it allows.
    let shown: PendingAsk.Suggestion?

    init(id: String, _ value: JSONValue) {
        self.value = value
        shown = Self.words(of: value).map { words in
            PendingAsk.Suggestion(id: id, title: VisibleText.of(words.title), scope: words.scope)
        }
    }

    static let editsForSession = CodexDecision(
        value: "acceptForSession",
        shown: PendingAsk.Suggestion(
            id: "session",
            title: "Yes, and don't ask again for these files",
            scope: "For this session"
        )
    )

    private init(value: JSONValue, shown: PendingAsk.Suggestion) {
        self.value = value
        self.shown = shown
    }

    private static func words(of value: JSONValue) -> (title: String, scope: String)? {
        if value == "acceptForSession" {
            return ("Yes, and don't ask again for this command in this session", "For this session")
        }
        guard let fields = value.objectValue, fields.count == 1,
            let amendment = fields["acceptWithExecpolicyAmendment"]?.objectValue, amendment.count == 1,
            let prefix = amendment["execpolicy_amendment"]?.arrayValue, !prefix.isEmpty
        else { return nil }
        let words = prefix.compactMap(\.stringValue)
        guard words.count == prefix.count else { return nil }
        // Codex keeps the rule in the user's own `rules/`, for every folder; of a line with more than words it makes a rule
        // for that line alone, as its shell gets it.
        let command = words.map(ShellQuote.word).joined(separator: " ")
        let line = CodexAsk.line(of: command)
        let isOneLine = words.count == 3 && line != command
        let what = isOneLine ? "`\(line)`" : "commands that start with `\(command)`"
        return ("Yes, and don't ask again for \(what)", "In all projects")
    }
}

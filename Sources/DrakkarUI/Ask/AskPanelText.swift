import DrakkarModel
import DrakkarState

/// The words of the Ask panel: its header, chips, field and the lines about an answer.
enum AskPanelText {
    /// The header's word while the panel shows a new conversation.
    static let newTitle = "ASK"
    static let emptyTitle = "No conversations"
    static let emptyMessage =
        "Select code in a file to ask about it, or just ask about the project. Type below and press ↵."
    /// Whether the empty panel says ``emptyTitle``: not beside the copy's other conversations, where it is untrue.
    static func showsEmptyTitle(hasOtherConversations: Bool) -> Bool {
        !hasOtherConversations
    }

    /// What the live chip says before its place.
    static let selection = "Selection ·"

    /// The header's title: the conversation's first question; ``newTitle`` for a new one.
    static func title(of conversation: AskConversation?) -> String {
        conversation?.title ?? newTitle
    }

    /// Where a chip's code is: the file's name, then its lines, `conn.py:43–44`, `conn.py:7`, `conn.py`.
    static func place(of chip: AskChip) -> String {
        let name = chip.path.split(separator: "/").last.map(String.init) ?? chip.path
        guard let lines = chip.lines else { return name }
        return lines.count == 1 ? "\(name):\(lines.lowerBound)" : "\(name):\(lines.lowerBound)–\(lines.upperBound)"
    }

    /// The live chip's words before its place: ``selection`` for selected lines, none for a whole file.
    static func liveLead(of code: AskCode) -> String? {
        code.lines == nil ? nil : selection
    }

    static func liveToolTip(of code: AskCode) -> String {
        code.lines == nil
            ? "The file open now: goes with the question" : "The code selected now: goes with the question"
    }

    /// The field's placeholder: a follow-up in a conversation, else a question about the live chip or the project.
    static func placeholder(hasConversation: Bool, liveCode: AskCode?) -> String {
        if hasConversation { return "Ask a follow-up…" }
        guard let liveCode else { return "Ask about the project…" }
        return liveCode.lines == nil ? "Ask about this file…" : "Ask about the selection…"
    }

    static let defaultModel = "Default"

    static func name(of model: AgentModel?) -> String { model?.label ?? "Default model" }

    static func agentToolTip(_ agent: AgentKind) -> String { "Who answers this conversation: \(agent.displayName)" }
    static func modelToolTip(_ model: AgentModel?) -> String { "Model for the next question: \(name(of: model))" }

    static func askInstead(_ agent: AgentKind) -> String { "Ask \(agent.displayName) instead" }

    static func words(of activity: AskActivity) -> String {
        switch activity {
        case .thinking: "Thinking…"
        case .readingFiles: "Reading files…"
        }
    }

    /// The menu item that asks about code: `Ask about lines 43–44`, `Ask about line 7`, `Ask about file`.
    static func askAbout(_ lines: ClosedRange<Int>?) -> String {
        guard let lines else { return "Ask about file" }
        return lines.count == 1
            ? "Ask about line \(lines.lowerBound)" : "Ask about lines \(lines.lowerBound)–\(lines.upperBound)"
    }

    /// The red box of an agent whose program is not on the copy's machine.
    static func notFound(_ agent: AgentKind) -> String {
        "\(agent.displayName) not found in your PATH"
    }
}

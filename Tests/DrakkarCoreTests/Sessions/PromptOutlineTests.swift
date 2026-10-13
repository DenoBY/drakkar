import DrakkarCore
import Foundation
import Testing

private func call(_ name: String, _ argument: String, state: ToolCall.State = .succeeded) -> TranscriptItem {
    .toolCall(ToolCall(id: UUID().uuidString, name: name, argument: argument, state: state))
}

private func edit(_ path: String) -> TranscriptItem {
    .edit(FileEdit(id: UUID().uuidString, path: path, hunks: [], additions: 1, deletions: 0))
}

@Suite("Prompt outline")
struct PromptOutlineTests {
    @Test("Each prompt gets the result of the items up to the next prompt")
    func results() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let outline = PromptOutline.outline(of: [
            .prompt(text: "Plan it", date: date),
            call("ExitPlanMode", "# Plan"),
            .prompt(text: "Go", date: nil),
            edit("/p/a.py"),
            edit("/p/a.py"),
            call("Write", "/p/b.py"),
            call("Bash", "pytest -q"),
            .prompt(text: "Why?", date: nil),
            .answer(markdown: "Because."),
            .prompt(text: "Add a test", date: nil),
            call("Write", "/p/t.py", state: .pending),
            .interruption,
            .prompt(text: "Commit it", date: nil),
            call("Bash", "git add -A && git -c core.quotepath=off commit -m x"),
            .prompt(text: "Look around", date: nil),
            .exploration(Exploration(calls: [ToolCall(id: "r", name: "Read", argument: "/p/a.py")])),
            .notice(text: "API Error: overloaded", isError: true),
            .prompt(text: "Hello?", date: nil),
        ])
        #expect(outline.map(\.text) == ["Plan it", "Go", "Why?", "Add a test", "Commit it", "Look around", "Hello?"])
        #expect(outline.first?.date == date)
        #expect(
            outline.map(\.result) == [
                "plan", "2 files", "answer", "interrupted", "1 commit", "1 tool call · error", "no answer",
            ]
        )
        #expect(outline.map(\.isProblem) == [false, false, false, true, false, true, false])
    }

    @Test("Items before the first prompt belong to no prompt")
    func leadingItems() {
        let outline = PromptOutline.outline(of: [.answer(markdown: "Resumed"), .prompt(text: "Next", date: nil)])
        #expect(outline.map(\.result) == ["no answer"])
    }

    @Test("A failed commit or a mention of commit in a message is not a commit")
    func commitDetection() {
        let outline = PromptOutline.outline(of: [
            .prompt(text: "Commit", date: nil),
            call("Bash", "git commit -m x", state: .failed),
            call("Bash", "echo 'git committed'"),
        ])
        #expect(outline.first?.result == "2 tool calls")
    }
}

import DrakkarModel
import Foundation
import Testing

@Suite("Transcript entries")
struct TranscriptEntryTests {
    private func call(
        _ argument: String,
        state: ToolCall.State = .succeeded,
        category: ToolCategory = .command,
        role: ToolCall.Role = .shell
    ) -> ToolCall {
        ToolCall(id: argument, name: "tool", argument: argument, state: state, category: category, role: role)
    }

    private let edit = TranscriptItem.edit(FileEdit(id: "e", path: "/p/a", hunks: [], additions: 1, deletions: 0))

    @Test("The calls between words fold under one line; an edit and a question stand by themselves")
    func folding() {
        let (first, second, third) = (call("a"), call("b"), call("c"))
        let question = TranscriptItem.toolCall(call("Which?", role: .question))
        let items: [TranscriptItem] = [
            .answer(markdown: "Look."), .toolCall(first), .toolCall(second), edit, .toolCall(third), question,
        ]
        #expect(
            TranscriptEntry.entries(of: items) == [
                .item(items[0]), .steps(TranscriptSteps([first, second])), .step(first), .step(second), .item(edit),
                .steps(TranscriptSteps([third])), .step(third), .item(question),
            ]
        )
    }

    @Test("A written file stands by itself; one that was not written is a step")
    func writes() {
        let (done, failed) = (call("a", role: .fileWrite), call("b", state: .failed, role: .fileWrite))
        #expect(
            TranscriptEntry.entries(of: [.toolCall(done), .toolCall(failed)])
                == [.item(.toolCall(done)), .steps(TranscriptSteps([failed])), .step(failed)]
        )
    }

    @Test("The line counts what the calls did, one file read twice once, and what went wrong")
    func summary() {
        let steps = TranscriptSteps([
            call("cart", category: .search), call("a", category: .read, role: .other),
            call("a", category: .read, role: .other), call("make"), call("test", state: .failed),
            call("Agent", role: .other), call("rm", state: .rejected),
        ])
        #expect(steps.summary == "Ran 3 commands, used 1 tool, searched for 1 pattern, read 1 file")
        #expect(steps.problem == "1 failed, 1 rejected")
        #expect(TranscriptSteps([call("make")]).problem == nil)
    }

    @Test("A turn that is over ends with what it changed and its time; one that may still run does not")
    func turnEnds() {
        let ends = { (items: [TranscriptItem]) in
            TranscriptEntry.entries(of: items).compactMap { if case .turnEnd(let words) = $0 { words } else { nil } }
        }
        let prompt = TranscriptItem.prompt(text: "Go", date: nil)
        let edit = edit
        #expect(ends([prompt, edit]).isEmpty)
        #expect(ends([prompt, edit, prompt]) == ["1 file"])
        #expect(
            ends([prompt, edit, .turnEnd(took: .seconds(200)), .turnEnd(took: .seconds(50))]) == ["1 file · 4 min"]
        )
        #expect(ends([prompt, .answer(markdown: "Yes"), .turnEnd(took: .seconds(9))]).isEmpty)
        #expect(ends([prompt, .answer(markdown: "Yes"), .turnEnd(took: .seconds(3900))]) == ["1 h 5 min"])
    }

    @Test(
        "A move into a folder before the command is not the command",
        arguments: [
            ("cd /a/b; make", "make"), ("cd '/a b' && make && cd c", "make && cd c"), ("cd /a", "cd /a"),
            ("make; cd /a", "make; cd /a"),
        ]
    )
    func withoutMove(command: String, expected: String) {
        #expect(ShellLine.withoutMove(command) == expected)
    }
}
